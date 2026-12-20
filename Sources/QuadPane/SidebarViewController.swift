import AppKit

/// The sidebar: favorite folders and mounted volumes. Clicking an entry shows it in the
/// active pane; dropping files on an entry moves or copies them there.
final class SidebarViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    weak var host: AppDelegate?

    /// One line of the sidebar. A row without a URL is a section heading.
    private struct Row {
        let title: String
        let url: URL?
        let isFavorite: Bool
        let isEjectable: Bool
    }

    /// Pasteboard type used while a favorite is dragged to a new position inside the sidebar.
    private static let favoriteRowType = NSPasteboard.PasteboardType("io.github.quadpane.favorite-row")

    private var rows: [Row] = []
    private let tableView = NSTableView()

    override func loadView() {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 180, height: 400))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("entry"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = 24
        tableView.style = .sourceList
        tableView.floatsGroupRows = false
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(rowClicked(_:))
        tableView.registerForDraggedTypes([.fileURL, Self.favoriteRowType])
        tableView.setDraggingSourceOperationMask(.move, forLocal: true)
        tableView.setDraggingSourceOperationMask([], forLocal: false)

        let menu = NSMenu()
        menu.delegate = self
        tableView.menu = menu

        scroll.documentView = tableView
        view = scroll
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        reload()
    }

    /// Keeps the single column as wide as the sidebar, so names are only cut off when the
    /// sidebar itself is too narrow for them.
    override func viewDidLayout() {
        super.viewDidLayout()
        tableView.sizeLastColumnToFit()
    }

    // MARK: - Content

    /// Rebuilds the list. Called when favorites, volumes or the language change.
    func reload() {
        guard isViewLoaded else { return }
        var list: [Row] = []
        let home = FileManager.default.homeDirectoryForCurrentUser

        list.append(Row(title: tr("Favorites"), url: nil, isFavorite: false, isEjectable: false))
        // Standard folders are ordinary favorites, shown under their localized names.
        let standardNames: [String: String] = [
            home.path: "Home",
            home.appendingPathComponent("Desktop").path: "Desktop",
            home.appendingPathComponent("Documents").path: "Documents",
            home.appendingPathComponent("Downloads").path: "Downloads",
            "/Applications": "Applications",
        ]
        let favorites = host?.favoritePaths ?? []
        for path in favorites {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            var title = url.lastPathComponent
            if let standard = standardNames[path] { title = tr(standard) }
            list.append(Row(title: title, url: url, isFavorite: true, isEjectable: false))
        }

        list.append(Row(title: tr("Volumes"), url: nil, isFavorite: false, isEjectable: false))
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsLocalKey]
        let mounted = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        for url in mounted {
            let values = try? url.resourceValues(forKeys: [.volumeNameKey, .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsLocalKey])
            let name = values?.volumeName ?? url.lastPathComponent
            let removable = values?.volumeIsEjectable == true || values?.volumeIsRemovable == true
            let network = values?.volumeIsLocal == false
            let ejectable = url.path != "/" && (removable || network)
            list.append(Row(title: name, url: url, isFavorite: false, isEjectable: ejectable))
        }

        rows = list
        tableView.reloadData()
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int {
        return rows.count
    }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        return row < rows.count && rows[row].url == nil
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        return row < rows.count && rows[row].url != nil
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < rows.count else { return nil }
        let entry = rows[row]

        if entry.url == nil {
            let cell = makeCell(id: "heading", withIcon: false)
            cell.textField?.stringValue = entry.title
            cell.textField?.font = NSFont.boldSystemFont(ofSize: 11)
            cell.textField?.textColor = NSColor.secondaryLabelColor
            return cell
        }

        let cell = makeCell(id: "entry", withIcon: true)
        cell.textField?.stringValue = entry.title
        cell.textField?.toolTip = entry.url?.path
        if let path = entry.url?.path {
            cell.imageView?.image = NSWorkspace.shared.icon(forFile: path)
        }
        return cell
    }

    private func makeCell(id: String, withIcon: Bool) -> NSTableCellView {
        let identifier = NSUserInterfaceItemIdentifier(id)
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
            return reused
        }
        let cell = NSTableCellView()
        cell.identifier = identifier

        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        cell.textField = label

        var constraints: [NSLayoutConstraint] = [
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ]
        if withIcon {
            let icon = NSImageView()
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(icon)
            cell.imageView = icon
            constraints.append(contentsOf: [
                icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 16),
                icon.heightAnchor.constraint(equalToConstant: 16),
                label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            ])
        } else {
            constraints.append(label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4))
        }
        NSLayoutConstraint.activate(constraints)
        return cell
    }

    // MARK: - Actions

    @objc func rowClicked(_ sender: Any?) {
        let row = tableView.clickedRow
        guard row >= 0, row < rows.count, let url = rows[row].url else { return }
        host?.showInActivePane(url)
        tableView.deselectAll(nil)
    }

    /// The context menu is rebuilt for the row that was right-clicked.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = tableView.clickedRow
        guard row >= 0, row < rows.count, let url = rows[row].url else { return }
        let entry = rows[row]

        if entry.isFavorite {
            let item = NSMenuItem(title: tr("Remove from Favorites"),
                                  action: #selector(removeClickedFavorite(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            menu.addItem(item)
        }
        if entry.isEjectable {
            let item = NSMenuItem(title: trf("Eject “%@”", entry.title),
                                  action: #selector(AppDelegate.ejectVolume(_:)), keyEquivalent: "")
            item.target = host
            item.representedObject = url
            menu.addItem(item)
        }
    }

    @objc func removeClickedFavorite(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        host?.removeFavorite(path: url.path)
    }

    // MARK: - Drag and drop

    /// Number of favorites; they occupy rows 1...count, right after the "Favorites" heading.
    private var favoriteCount: Int {
        return rows.filter { $0.isFavorite }.count
    }

    /// True if `row` is a gap where a favorite can be inserted: anywhere from just below the
    /// heading to just below the last favorite.
    private func isFavoriteGap(_ row: Int) -> Bool {
        return row >= 1 && row <= favoriteCount + 1
    }

    /// The row a favorite is being dragged from, if this drag is a reorder.
    private func draggedFavoriteRow(_ info: NSDraggingInfo) -> Int? {
        guard let text = info.draggingPasteboard.string(forType: Self.favoriteRowType) else { return nil }
        return Int(text)
    }

    private func draggedFolders(_ info: NSDraggingInfo) -> [URL] {
        return fileURLs(from: info.draggingPasteboard).filter { FileItem(url: $0).isFolder }
    }

    /// Favorites can be dragged to reorder them.
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard row < rows.count, rows[row].isFavorite else { return nil }
        let item = NSPasteboardItem()
        item.setString(String(row), forType: Self.favoriteRowType)
        return item
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        // Reordering a favorite: only into a gap between favorites.
        if draggedFavoriteRow(info) != nil {
            guard isFavoriteGap(row) else { return [] }
            tableView.setDropRow(row, dropOperation: .above)
            return .move
        }

        // Files dropped on an entry are moved or copied into it.
        if dropOperation == .on {
            guard row >= 0, row < rows.count, let destination = rows[row].url else { return [] }
            return shouldMove(info, to: destination) ? .move : .copy
        }

        // Folders dropped between favorites become favorites.
        // (.copy because panes only offer move and copy; nothing is copied, a favorite is added.)
        if isFavoriteGap(row) && !draggedFolders(info).isEmpty {
            return .copy
        }
        return []
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        if let sourceRow = draggedFavoriteRow(info) {
            guard isFavoriteGap(row) else { return false }
            host?.moveFavorite(from: sourceRow - 1, to: row - 1)
            return true
        }

        if dropOperation == .on {
            guard row >= 0, row < rows.count, let destination = rows[row].url else { return false }
            let urls = fileURLs(from: info.draggingPasteboard)
            guard !urls.isEmpty else { return false }
            host?.transfer(urls, to: destination, move: shouldMove(info, to: destination))
            return true
        }

        let folders = draggedFolders(info)
        guard isFavoriteGap(row), !folders.isEmpty else { return false }
        host?.insertFavorites(folders.map { $0.path }, at: row - 1)
        return true
    }

    private func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: options) ?? []
        return objects.compactMap { $0 as? URL }
    }

    /// Like Finder: move within a volume, copy across volumes; Option always copies.
    private func shouldMove(_ info: NSDraggingInfo, to destination: URL) -> Bool {
        let mask = info.draggingSourceOperationMask
        if mask == .copy { return false }
        guard mask.contains(.move) else { return false }
        guard let first = fileURLs(from: info.draggingPasteboard).first else { return false }
        return volumePath(of: first) == volumePath(of: destination)
    }

    private func volumePath(of url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.volumeURLKey])
        return values?.volume?.path ?? ""
    }
}
