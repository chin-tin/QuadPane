import Foundation

/// One row in a pane: a file or a folder.
struct FileItem {
    let url: URL
    let name: String
    let isDirectory: Bool
    let isPackage: Bool
    let size: Int64
    let modified: Date?
    let kind: String

    /// A folder that can be browsed into (packages such as .app count as files).
    var isFolder: Bool { isDirectory && !isPackage }

    init(url: URL) {
        let values = try? url.resourceValues(forKeys: [
            .isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey,
            .localizedTypeDescriptionKey,
        ])
        self.url = url
        self.name = url.lastPathComponent
        self.isDirectory = values?.isDirectory ?? false
        self.isPackage = values?.isPackage ?? false
        self.size = Int64(values?.fileSize ?? 0)
        self.modified = values?.contentModificationDate
        self.kind = values?.localizedTypeDescription ?? ""
    }
}
