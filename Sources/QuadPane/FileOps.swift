import Foundation

/// A flag a running background operation checks so it can stop early.
final class CancelToken: @unchecked Sendable {
    var cancelled = false
}

/// Moving and copying files via FileManager. Never overwrites an existing item.
enum FileOps {
    /// One completed move or copy: where the item came from and where it ended up.
    struct Transfer {
        let from: URL
        let to: URL
    }

    /// If the name is taken, appends " 2", " 3", … instead of overwriting.
    static func uniqueDestination(for source: URL, in folder: URL) -> URL {
        let fm = FileManager.default
        let original = folder.appendingPathComponent(source.lastPathComponent)
        if !fm.fileExists(atPath: original.path) { return original }

        let ext = source.pathExtension
        let base = source.deletingPathExtension().lastPathComponent
        var n = 2
        while true {
            let name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            let candidate = folder.appendingPathComponent(name)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }

    /// Runs the move or copy in the background, then reports errors on the main thread.
    /// `progress` is called on the main thread before each item with (position, total).
    /// Cancelling stops before the next item; an item already being copied is finished first.
    static func transfer(_ urls: [URL], to folder: URL, move: Bool, token: CancelToken,
                         progress: @escaping (Int, Int) -> Void,
                         completion: @escaping ([Transfer], [String]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            var errors: [String] = []
            var done: [Transfer] = []
            let folderPath = folder.standardizedFileURL.path

            let total = urls.count
            for (position, source) in urls.enumerated() {
                if token.cancelled {
                    errors.append(tr("Stopped. The remaining items were left where they were."))
                    break
                }
                let step = position + 1
                DispatchQueue.main.async { progress(step, total) }

                let sourcePath = source.standardizedFileURL.path
                if folderPath == sourcePath || folderPath.hasPrefix(sourcePath + "/") {
                    errors.append(trf("Cannot put “%@” inside itself", source.lastPathComponent))
                    continue
                }
                let parentPath = source.deletingLastPathComponent().standardizedFileURL.path
                if move && parentPath == folderPath { continue }  // already there

                let destination = uniqueDestination(for: source, in: folder)
                do {
                    if move {
                        try fm.moveItem(at: source, to: destination)
                    } else {
                        try fm.copyItem(at: source, to: destination)
                    }
                    done.append(Transfer(from: source, to: destination))
                } catch {
                    errors.append("\(source.lastPathComponent): \(error.localizedDescription)")
                }
            }
            DispatchQueue.main.async { completion(done, errors) }
        }
    }

    /// Total size in bytes of every file inside a folder, however deep.
    static func folderSize(_ folder: URL, token: CancelToken) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }
        ) else { return 0 }

        var total: Int64 = 0
        while let next = enumerator.nextObject() {
            if token.cancelled { break }
            guard let file = next as? URL else { continue }
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]) else { continue }
            if values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }

    /// Undoes earlier moves by moving each item back to where it came from.
    /// Never overwrites: if something now occupies the original location, that item is skipped.
    static func moveBack(_ transfers: [Transfer], completion: @escaping ([String]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            var errors: [String] = []
            for item in transfers.reversed() {
                let name = item.from.lastPathComponent
                if fm.fileExists(atPath: item.from.path) {
                    errors.append("\(name): " + tr("an item with this name already exists at the original location; not moved back"))
                    continue
                }
                do {
                    try fm.moveItem(at: item.to, to: item.from)
                } catch {
                    errors.append("\(name): \(error.localizedDescription)")
                }
            }
            DispatchQueue.main.async { completion(errors) }
        }
    }

    /// Repeats earlier moves or copies exactly (same source, same destination). Used by Redo.
    /// Never overwrites: an item whose destination is taken, or whose source is gone, is skipped.
    static func replay(_ transfers: [Transfer], copy: Bool, completion: @escaping ([Transfer], [String]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            var done: [Transfer] = []
            var errors: [String] = []
            for item in transfers {
                let name = item.from.lastPathComponent
                if fm.fileExists(atPath: item.to.path) {
                    errors.append("\(name): " + tr("an item with this name already exists at the destination; skipped"))
                    continue
                }
                do {
                    if copy {
                        try fm.copyItem(at: item.from, to: item.to)
                    } else {
                        try fm.moveItem(at: item.from, to: item.to)
                    }
                    done.append(item)
                } catch {
                    errors.append("\(name): \(error.localizedDescription)")
                }
            }
            DispatchQueue.main.async { completion(done, errors) }
        }
    }

    /// Runs a command-line tool and waits for it. Returns nil on success, otherwise what went wrong.
    static func run(_ tool: String, _ arguments: [String], in directory: URL?) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        if let directory = directory {
            process.currentDirectoryURL = directory
        }
        let pipe = Pipe()
        process.standardError = pipe
        process.standardOutput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return error.localizedDescription
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus == 0 { return nil }
        let text = String(data: data, encoding: .utf8) ?? ""
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "exit code \(process.terminationStatus)" : trimmed
    }

    /// Compresses items that share a parent folder into one zip archive next to them.
    /// A single item gives "name.zip"; several give "Archive.zip". Completion: (archive, error).
    static func compress(_ urls: [URL], archiveName: String, completion: @escaping (URL?, String?) -> Void) {
        guard let first = urls.first else {
            completion(nil, nil)
            return
        }
        let parent = first.deletingLastPathComponent()
        let wanted = parent.appendingPathComponent(archiveName)
        DispatchQueue.global(qos: .userInitiated).async {
            let archive = uniqueDestination(for: wanted, in: parent)
            var arguments = ["-r", "-q", "-y", archive.path, "--"]
            arguments.append(contentsOf: urls.map { $0.lastPathComponent })
            let failure = run("/usr/bin/zip", arguments, in: parent)
            DispatchQueue.main.async {
                if let failure = failure {
                    completion(nil, failure)
                } else {
                    completion(archive, nil)
                }
            }
        }
    }

    /// Extracts a zip archive next to itself, always into something new so nothing is overwritten.
    /// Completion: (the extracted item, error).
    static func extract(_ archive: URL, completion: @escaping (URL?, String?) -> Void) {
        let parent = archive.deletingLastPathComponent()
        let baseName = archive.deletingPathExtension().lastPathComponent
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            let folder = uniqueDestination(for: parent.appendingPathComponent(baseName), in: parent)
            var result: URL? = nil
            var failure: String? = nil
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: false)
                failure = run("/usr/bin/ditto", ["-x", "-k", archive.path, folder.path], in: nil)
                if failure == nil {
                    result = folder
                    // An archive holding a single item: lift that item out instead of nesting it.
                    let names = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
                    let real = names.filter { $0 != "__MACOSX" && $0 != ".DS_Store" }
                    if real.count == 1 {
                        let inner = folder.appendingPathComponent(real[0])
                        let holding = uniqueDestination(for: parent.appendingPathComponent(".extract-" + real[0]), in: parent)
                        try fm.moveItem(at: inner, to: holding)
                        try fm.removeItem(at: folder)
                        let lifted = uniqueDestination(for: parent.appendingPathComponent(real[0]), in: parent)
                        try fm.moveItem(at: holding, to: lifted)
                        result = lifted
                    }
                } else {
                    try? fm.removeItem(at: folder)
                }
            } catch {
                failure = error.localizedDescription
            }
            let finalResult = result
            let finalFailure = failure
            DispatchQueue.main.async { completion(finalFailure == nil ? finalResult : nil, finalFailure) }
        }
    }

    /// Finds items under `root`, however deep, whose names contain `needle`. Stops at `limit`.
    static func search(_ root: URL, needle: String, includeHidden: Bool, limit: Int,
                       token: CancelToken, completion: @escaping ([URL], Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
            if !includeHidden { options.insert(.skipsHiddenFiles) }
            var found: [URL] = []
            var hitLimit = false
            if let enumerator = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: nil, options: options, errorHandler: { _, _ in true }) {
                while let next = enumerator.nextObject() {
                    if token.cancelled { break }
                    guard let url = next as? URL else { continue }
                    if url.lastPathComponent.localizedCaseInsensitiveContains(needle) {
                        found.append(url)
                        if found.count >= limit {
                            hitLimit = true
                            break
                        }
                    }
                }
            }
            let results = found
            let limited = hitLimit
            DispatchQueue.main.async { completion(results, limited) }
        }
    }
}
