import AppKit
import Darwin
import Quartz

/// A table view that reports activation and key presses.
final class PaneTableView: NSTableView {
    var onActivate: (() -> Void)?
    var onKey: ((NSEvent) -> Bool)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onActivate?() }
        return accepted
    }

    override func keyDown(with event: NSEvent) {
        if let handler = onKey, handler(event) { return }
        super.keyDown(with: event)
    }
}

/// One pane: path bar, file list, status line.
final class PaneViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate,
    NSTextFieldDelegate, NSSearchFieldDelegate, NSMenuItemValidation, NSMenuDelegate,
    QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    let index: Int
    weak var host: AppDelegate?
    private(set) var currentURL: URL

    var showHidden = false {
        didSet { if isViewLoaded { reload() } }
    }

    private var items: [FileItem] = []
    private var history: [URL] = []
    private var sortKey = "name"
    private var ascending = true
    private var loadError: String?
    private var isReloading = false
    private var watcher: DispatchSourceFileSystemObject?

    private let pathField = NSTextField()
    private let tableView = PaneTableView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let badge = NSTextField(labelWithString: "")
    private let filterField = NSSearchField()
    private var backButton: NSButton?

    /// The item being renamed in place, if any. The list is not reloaded while this is set.
    private var renamingURL: URL?

    /// Folder sizes are computed in the background and cached until the pane shows another folder.
    var showFolderSizes = false {
        didSet {
            invalidateSizes()
            if isViewLoaded { reload() }
        }
    }
    private var folderSizes: [String: Int64] = [:]
    private var sizingInFlight = Set<String>()
    private var sizeToken = CancelToken()
    private var upButton: NSButton?
    private var filterText = ""
    private var totalCount = 0

    /// Results of a search through subfolders (Return in the filter field), or nil when the
    /// pane is showing a folder's own contents.
    private var searchResults: [FileItem]?
    private var searchHitLimit = false
    private var isSearching = false
    private var searchToken = CancelToken()
    private let openWithMenu = NSMenu()
    private let strip = NSView()

    private static let sizeFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()

    init(index: Int, url: URL) {
        self.index = index
        self.currentURL = url.standardizedFileURL
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: - View

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        root.wantsLayer = true

        let back = NSButton(title: "◀", target: self, action: #selector(goBack(_:)))
        back.toolTip = tr("Back")
        backButton = back
        let up = NSButton(title: "▲", target: self, action: #selector(goUp(_:)))
        up.toolTip = tr("Enclosing folder")
        upButton = up
        back.setContentHuggingPriority(.required, for: .horizontal)
        up.setContentHuggingPriority(.required, for: .horizontal)

        pathField.delegate = self
        pathField.target = self
        pathField.action = #selector(pathEntered(_:))
        pathField.lineBreakMode = .byTruncatingHead
        pathField.usesSingleLineMode = true
        pathField.cell?.sendsActionOnEndEditing = false

        // Live filter: narrows the list to names containing the typed text.
        filterField.placeholderString = tr("Filter")
        filterField.delegate = self
        filterField.target = self
        filterField.action = #selector(filterChanged(_:))
        filterField.sendsSearchStringImmediately = true
        filterField.controlSize = .small
        filterField.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let filterWidth = filterField.widthAnchor.constraint(equalToConstant: 120)
        filterWidth.priority = NSLayoutConstraint.Priority(700)
        filterWidth.isActive = true

        // Pane number and link role, tinted with the colour of the link group.
        badge.drawsBackground = true
        badge.backgroundColor = NSColor.systemGray
        badge.textColor = NSColor.white
        badge.font = NSFont.boldSystemFont(ofSize: 11)
        badge.alignment = .center
        badge.stringValue = " \(index + 1) "
        badge.setContentHuggingPriority(.required, for: .horizontal)
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)

        strip.wantsLayer = true
        strip.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(strip)

        let bar = NSStackView(views: [badge, back, up, pathField, filterField])
        bar.orientation = .horizontal
        bar.spacing = 4

        setupTable()
        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder

        statusLabel.font = NSFont.systemFont(ofSize: 11)
        statusLabel.textColor = NSColor.secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail

        // Nothing inside a pane may have an opinion about how wide the pane is. Left at their
        // defaults, the status line and the path bar "hug" their text more strongly than the
        // split view holds a dragged divider, so the pane slides back after the mouse is released.
        let yielding = NSLayoutConstraint.Priority(1)
        statusLabel.setContentHuggingPriority(yielding, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(yielding, for: .horizontal)
        pathField.setContentHuggingPriority(yielding, for: .horizontal)
        pathField.setContentCompressionResistancePriority(yielding, for: .horizontal)
        filterField.setContentHuggingPriority(NSLayoutConstraint.Priority(2), for: .horizontal)
        bar.setHuggingPriority(yielding, for: .horizontal)
        scroll.setContentHuggingPriority(yielding, for: .horizontal)
        scroll.setContentCompressionResistancePriority(yielding, for: .horizontal)

        let parts: [NSView] = [bar, scroll, statusLabel]
        for part in parts {
            part.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(part)
        }

        // These yield when the pane is collapsed to zero, avoiding constraint conflicts.
        let barTrailing = bar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -6)
        let scrollTrailing = scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -2)
        let statusBottom = statusLabel.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -4)
        let statusTrailing = statusLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8)
        let stripTrailing = strip.trailingAnchor.constraint(equalTo: root.trailingAnchor)
        for soft in [barTrailing, scrollTrailing, statusBottom, statusTrailing, stripTrailing] {
            soft.priority = NSLayoutConstraint.Priority(999)
        }

        NSLayoutConstraint.activate([
            strip.topAnchor.constraint(equalTo: root.topAnchor),
            strip.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stripTrailing,
            strip.heightAnchor.constraint(equalToConstant: 3),
            bar.topAnchor.constraint(equalTo: root.topAnchor, constant: 7),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 6),
            barTrailing,
            scroll.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 2),
            scrollTrailing,
            statusLabel.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 3),
            statusLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            statusTrailing,
            statusBottom,
        ])

        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        reload()
        startWatching()
    }

    private func setupTable() {
        addColumn("name", title: tr("Name"), width: 280, minWidth: 120)
        addColumn("size", title: tr("Size"), width: 80, minWidth: 60)
        addColumn("kind", title: tr("Kind"), width: 110, minWidth: 60)
        addColumn("date", title: tr("Date Modified"), width: 140, minWidth: 90)

        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(doubleClicked(_:))
        tableView.allowsMultipleSelection = true
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.rowHeight = 20
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.registerForDraggedTypes([.fileURL])
        tableView.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        tableView.setDraggingSourceOperationMask([.copy, .move], forLocal: false)

        tableView.onActivate = { [weak self] in
            guard let self = self else { return }
            self.host?.paneDidActivate(self)
        }
        tableView.onKey = { [weak self] event in
            guard let self = self else { return false }
            return self.handleKey(event)
        }

        tableView.menu = makeContextMenu()
    }

    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        addMenuItem(to: menu, tr("Open"), #selector(openSelection(_:)))
        let openWith = NSMenuItem(title: tr("Open With"), action: nil, keyEquivalent: "")
        openWithMenu.delegate = self
        openWithMenu.supermenu?.items.forEach { if $0.submenu === openWithMenu { $0.submenu = nil } }
        openWith.submenu = openWithMenu
        menu.addItem(openWith)
        addMenuItem(to: menu, tr("Quick Look"), #selector(quickLookFromMenu(_:)))
        addMenuItem(to: menu, tr("Get Info"), #selector(showInfo(_:)))
        addMenuItem(to: menu, tr("Show in Finder"), #selector(revealSelection(_:)))
        menu.addItem(NSMenuItem.separator())
        addMenuItem(to: menu, tr("Rename"), #selector(renameSelection(_:)))
        addMenuItem(to: menu, tr("Copy Path"), #selector(copyPath(_:)))
        addMenuItem(to: menu, tr("Move to Trash"), #selector(trashSelection(_:)))
        menu.addItem(NSMenuItem.separator())
        addMenuItem(to: menu, tr("Compress"), #selector(compressSelection(_:)))
        addMenuItem(to: menu, tr("Extract Here"), #selector(extractSelection(_:)))
        menu.addItem(NSMenuItem.separator())
        addMenuItem(to: menu, tr("New Folder…"), #selector(newFolder(_:)))
        addMenuItem(to: menu, tr("New File…"), #selector(newFile(_:)))
        menu.addItem(NSMenuItem.separator())
        addMenuItem(to: menu, tr("Add to Favorites"), #selector(addToFavorites(_:)))
        return menu
    }

    /// Re-applies every piece of text in this pane after the language changes.
    func applyLanguage() {
        guard isViewLoaded else { return }
        backButton?.toolTip = tr("Back")
        upButton?.toolTip = tr("Enclosing folder")
        filterField.placeholderString = tr("Filter")
        let titles = ["name": "Name", "size": "Size", "kind": "Kind", "date": "Date Modified"]
        for column in tableView.tableColumns {
            if let title = titles[column.identifier.rawValue] {
                column.title = tr(title)
            }
        }
        tableView.headerView?.needsDisplay = true
        tableView.menu = makeContextMenu()
        reload()
    }

    /// Puts the columns back in their original order and widths, sorted by name.
    func resetColumns() {
        guard isViewLoaded else { return }
        let standard: [(id: String, width: CGFloat)] = [
            ("name", 280), ("size", 80), ("kind", 110), ("date", 140),
        ]
        for (position, entry) in standard.enumerated() {
            let current = tableView.column(withIdentifier: NSUserInterfaceItemIdentifier(entry.id))
            if current < 0 { continue }
            if current != position {
                tableView.moveColumn(current, toColumn: position)
            }
            tableView.tableColumns[position].width = entry.width
        }
        tableView.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
        sortKey = "name"
        ascending = true
        reload()
    }

    private func addColumn(_ id: String, title: String, width: CGFloat, minWidth: CGFloat) {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
        column.title = title
        column.width = width
        column.minWidth = minWidth
        column.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: true)
        tableView.addTableColumn(column)
    }

    private func addMenuItem(to menu: NSMenu, _ title: String, _ action: Selector) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
    }

    func setActive(_ active: Bool) {
        view.layer?.borderWidth = active ? 2 : 0
        view.layer?.borderColor = NSColor.controlAccentColor.cgColor
    }

    /// Shows this pane's number and link role. `color` is the link group's colour, or nil when unlinked.
    func setLinkBadge(text: String, color: NSColor?, tip: String) {
        _ = view
        badge.stringValue = text
        badge.backgroundColor = color ?? NSColor.systemGray
        badge.toolTip = tip
        strip.layer?.backgroundColor = (color ?? NSColor.clear).cgColor
    }

    func focus() {
        view.window?.makeFirstResponder(tableView)
    }

    // MARK: - Loading and navigation

    func reload() {
        if renamingURL != nil { return }
        isReloading = true
        defer { isReloading = false }
        let previouslySelected = Set(selectedURLs().map { $0.lastPathComponent })
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey]
        var options: FileManager.DirectoryEnumerationOptions = []
        if !showHidden { options.insert(.skipsHiddenFiles) }

        if let found = searchResults {
            // Showing search results: keep them, dropping any that no longer exist.
            items = found.filter { FileManager.default.fileExists(atPath: $0.url.path) }
            totalCount = items.count
            loadError = nil
            sortItems()
        } else {
            do {
                let urls = try FileManager.default.contentsOfDirectory(
                    at: currentURL, includingPropertiesForKeys: keys, options: options)
                items = urls.map { FileItem(url: $0) }
                totalCount = items.count
                if !filterText.isEmpty {
                    let needle = filterText
                    items = items.filter { $0.name.localizedCaseInsensitiveContains(needle) }
                }
                loadError = nil
                sortItems()
            } catch {
                items = []
                loadError = trf("Cannot read folder: %@", error.localizedDescription)
            }
        }

        tableView.reloadData()
        var restored = IndexSet()
        if searchResults == nil {
            for (row, item) in items.enumerated() where previouslySelected.contains(item.name) {
                restored.insert(row)
            }
        }
        tableView.selectRowIndexes(restored, byExtendingSelection: false)
        pathField.stringValue = currentURL.path
        updateStatus()
        startSizing()
    }

    // MARK: - Folder sizes

    /// Forgets cached sizes and stops any size calculation in progress.
    func invalidateSizes() {
        sizeToken.cancelled = true
        sizeToken = CancelToken()
        folderSizes = [:]
        sizingInFlight = []
    }

    private func startSizing() {
        guard showFolderSizes else { return }
        var pending: [URL] = []
        for item in items where item.isFolder {
            let path = item.url.path
            if folderSizes[path] == nil && !sizingInFlight.contains(path) {
                pending.append(item.url)
                sizingInFlight.insert(path)
            }
        }
        guard !pending.isEmpty else { return }

        let token = sizeToken
        DispatchQueue.global(qos: .utility).async { [weak self] in
            for folder in pending {
                if token.cancelled { return }
                let size = FileOps.folderSize(folder, token: token)
                if token.cancelled { return }
                DispatchQueue.main.async {
                    self?.sizeArrived(size, for: folder, token: token)
                }
            }
        }
    }

    private func sizeArrived(_ size: Int64, for folder: URL, token: CancelToken) {
        guard token === sizeToken else { return }
        sizingInFlight.remove(folder.path)
        folderSizes[folder.path] = size
        guard let row = items.firstIndex(where: { $0.url.path == folder.path }) else { return }
        let column = tableView.column(withIdentifier: NSUserInterfaceItemIdentifier("size"))
        guard column >= 0 else { return }
        tableView.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: column))
    }

    func navigate(to url: URL, recordHistory: Bool = true) {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        guard exists, isDirectory.boolValue else {
            NSSound.beep()
            pathField.stringValue = currentURL.path
            return
        }
        let target = url.standardizedFileURL
        if recordHistory && target.path != currentURL.path {
            history.append(currentURL)
        }
        currentURL = target
        invalidateSizes()
        endSearch()
        filterText = ""
        filterField.stringValue = ""
        tableView.deselectAll(nil)
        reload()
        startWatching()
        UserDefaults.standard.set(currentURL.path, forKey: "pane\(index).path")
        host?.paneDidNavigate(self)
    }

    private func select(name: String) {
        guard let row = items.firstIndex(where: { $0.name == name }) else { return }
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        tableView.scrollRowToVisible(row)
    }

    private func startWatching() {
        watcher?.cancel()
        watcher = nil
        let descriptor = Darwin.open(currentURL.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .delete, .rename], queue: DispatchQueue.main)
        source.setEventHandler { [weak self] in
            DispatchQueue.main.async { self?.reload() }
        }
        source.setCancelHandler {
            Darwin.close(descriptor)
        }
        source.resume()
        watcher = source
    }

    private func sortItems() {
        let key = sortKey
        let up = ascending
        let sizes = folderSizes
        items.sort { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }

            var primary = ComparisonResult.orderedSame
            if key == "size" {
                let sa = a.isFolder ? (sizes[a.url.path] ?? -1) : a.size
                let sb = b.isFolder ? (sizes[b.url.path] ?? -1) : b.size
                if sa != sb { primary = sa < sb ? .orderedAscending : .orderedDescending }
            } else if key == "kind" {
                primary = a.kind.localizedStandardCompare(b.kind)
            } else if key == "date" {
                let da = a.modified ?? Date.distantPast
                let db = b.modified ?? Date.distantPast
                if da != db { primary = da < db ? .orderedAscending : .orderedDescending }
            }

            if primary == .orderedSame {
                let byName = a.name.localizedStandardCompare(b.name)
                if key == "name" {
                    return up ? byName == .orderedAscending : byName == .orderedDescending
                }
                return byName == .orderedAscending
            }
            return up ? primary == .orderedAscending : primary == .orderedDescending
        }
    }

    private func updateStatus() {
        if let message = loadError {
            statusLabel.stringValue = message
            return
        }
        if isSearching {
            statusLabel.stringValue = tr("Searching subfolders…")
            return
        }
        let selected = tableView.selectedRowIndexes.count
        if selected > 0 {
            statusLabel.stringValue = trf("%ld of %ld selected", selected, items.count)
        } else if searchResults != nil {
            let format = searchHitLimit ? "First %ld matches in subfolders (Esc to go back)" : "%ld found in subfolders (Esc to go back)"
            statusLabel.stringValue = trf(format, items.count)
        } else if !filterText.isEmpty {
            statusLabel.stringValue = trf("%ld of %ld shown", items.count, totalCount)
        } else {
            statusLabel.stringValue = items.count == 1 ? tr("1 item") : trf("%ld items", items.count)
        }
    }

    // MARK: - Selection

    func selectedURLs() -> [URL] {
        return tableView.selectedRowIndexes.compactMap { $0 < items.count ? items[$0].url : nil }
    }

    /// A right-click on an unselected row acts on that row only; otherwise on the selection.
    private func actionURLs() -> [URL] {
        let clicked = tableView.clickedRow
        var rows = tableView.selectedRowIndexes
        if clicked >= 0 && !rows.contains(clicked) {
            rows = IndexSet(integer: clicked)
        }
        return rows.compactMap { $0 < items.count ? items[$0].url : nil }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let command = event.modifierFlags.contains(.command)
        switch event.keyCode {
        case 36, 76:  // Return / Enter: rename in place, as in Finder
            beginInlineRename()
            return true
        case 125 where command:  // ⌘↓: open
            openSelection(nil)
            return true
        case 51 where command:  // ⌘⌫
            trashSelection(nil)
            return true
        case 49:  // Space
            toggleQuickLook()
            return true
        case 53 where searchResults != nil || isSearching:  // Esc: leave search results
            clearFilter()
            return true
        default:
            return false
        }
    }

    private func openItem(_ url: URL) {
        let item = FileItem(url: url)
        if item.isFolder {
            navigate(to: url)
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Actions

    @objc func doubleClicked(_ sender: Any?) {
        let row = tableView.clickedRow
        guard row >= 0, row < items.count else { return }
        let item = items[row]
        // Linked panes: a double-clicked folder opens in the pane this one drives,
        // so this pane keeps showing the parent. Return still opens it in place.
        if item.isFolder, let target = host?.linkedPane(for: self) {
            target.navigate(to: item.url)
            return
        }
        openItem(item.url)
    }

    @objc func openSelection(_ sender: Any?) {
        let urls = actionURLs()
        if urls.count == 1 {
            openItem(urls[0])
            return
        }
        for url in urls where !FileItem(url: url).isFolder {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func revealSelection(_ sender: Any?) {
        let urls = actionURLs()
        NSWorkspace.shared.activateFileViewerSelecting(urls.isEmpty ? [currentURL] : urls)
    }

    @objc func renameSelection(_ sender: Any?) {
        let clicked = tableView.clickedRow
        if clicked >= 0 && !tableView.selectedRowIndexes.contains(clicked) {
            tableView.selectRowIndexes(IndexSet(integer: clicked), byExtendingSelection: false)
        }
        beginInlineRename()
    }

    /// Makes the selected row's name editable. Return commits, Esc cancels.
    private func beginInlineRename() {
        let rows = tableView.selectedRowIndexes
        guard rows.count == 1, let row = rows.first, row < items.count else { return }
        let column = tableView.column(withIdentifier: NSUserInterfaceItemIdentifier("name"))
        guard column >= 0 else { return }
        tableView.scrollRowToVisible(row)
        guard let cell = tableView.view(atColumn: column, row: row, makeIfNecessary: true) as? NSTableCellView,
              let field = cell.textField else { return }

        let item = items[row]
        renamingURL = item.url
        field.stringValue = item.name
        field.isEditable = true
        field.delegate = self
        view.window?.makeFirstResponder(field)

        // Preselect the name without its extension.
        let name = item.name as NSString
        var length = name.length
        if !item.isFolder && !name.pathExtension.isEmpty {
            length = (name.deletingPathExtension as NSString).length
        }
        field.currentEditor()?.selectedRange = NSRange(location: 0, length: length)
    }

    private func endInlineRename(_ field: NSTextField) {
        renamingURL = nil
        field.isEditable = false
        field.isSelectable = false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, field !== pathField, field !== filterField,
              let url = renamingURL else { return }
        let typed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        endInlineRename(field)
        performRename(url, to: typed)
        // 16 is NSTextMovement.return: keep the keyboard in the list after pressing Return.
        if (obj.userInfo?["NSTextMovement"] as? Int) == 16 { focus() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if control === filterField {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                searchSubfolders()
                return true
            }
            return false
        }
        guard renamingURL != nil, let field = control as? NSTextField,
              field !== pathField, field !== filterField else { return false }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            field.abortEditing()
            endInlineRename(field)
            reload()
            focus()
            return true
        }
        return false
    }

    private func performRename(_ url: URL, to name: String) {
        if name.isEmpty || name == url.lastPathComponent {
            reload()
            return
        }
        if name.contains("/") {
            host?.showErrors([tr("A name cannot contain “/”.")])
            reload()
            return
        }
        let destination = url.deletingLastPathComponent().appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: destination.path) {
            host?.showErrors([trf("“%@” already exists", name)])
            reload()
            return
        }
        do {
            try FileManager.default.moveItem(at: url, to: destination)
            host?.recordUndo(name: "Rename", kind: .move, transfers: [FileOps.Transfer(from: url, to: destination)])
            reload()
            select(name: name)
        } catch {
            host?.showErrors([error.localizedDescription])
            reload()
        }
    }

    /// Adds the right-clicked or selected folders to the sidebar's favorites.
    /// With nothing selected, adds the folder this pane is showing.
    @objc func addToFavorites(_ sender: Any?) {
        let urls = actionURLs()
        if urls.isEmpty {
            host?.addFavorite(path: currentURL.path)
            return
        }
        for url in urls where FileItem(url: url).isFolder {
            host?.addFavorite(path: url.path)
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(addToFavorites(_:)) {
            let urls = actionURLs()
            return urls.isEmpty || urls.contains { FileItem(url: $0).isFolder }
        }
        if menuItem.action == #selector(compressSelection(_:)) {
            return !actionURLs().isEmpty
        }
        if menuItem.action == #selector(extractSelection(_:)) {
            let urls = actionURLs()
            return !urls.isEmpty && urls.allSatisfy { $0.pathExtension.lowercased() == "zip" }
        }
        return true
    }

    // MARK: - Open With

    /// Fills the Open With submenu for the file that was right-clicked.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === openWithMenu else { return }
        menu.removeAllItems()
        guard let url = actionURLs().first, !FileItem(url: url).isFolder else {
            let none = NSMenuItem(title: tr("No file selected"), action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
            return
        }

        let workspace = NSWorkspace.shared
        let preferred = workspace.urlForApplication(toOpen: url)
        var apps = workspace.urlsForApplications(toOpen: url)
        if let preferred = preferred {
            apps.removeAll { $0.path == preferred.path }
            apps.insert(preferred, at: 0)
        }

        for (position, app) in apps.prefix(20).enumerated() {
            var title = FileManager.default.displayName(atPath: app.path)
            if title.hasSuffix(".app") { title = String(title.dropLast(4)) }
            if position == 0 && preferred != nil { title += tr(" (default)") }
            let item = NSMenuItem(title: title, action: #selector(openWithApplication(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = app
            let icon = workspace.icon(forFile: app.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            menu.addItem(item)
            if position == 0 && preferred != nil && apps.count > 1 {
                menu.addItem(NSMenuItem.separator())
            }
        }

        if !apps.isEmpty { menu.addItem(NSMenuItem.separator()) }
        let other = NSMenuItem(title: tr("Other…"), action: #selector(openWithOther(_:)), keyEquivalent: "")
        other.target = self
        menu.addItem(other)
    }

    private func openFiles(_ urls: [URL], with application: URL) {
        let files = urls.filter { !FileItem(url: $0).isFolder }
        guard !files.isEmpty else { return }
        NSWorkspace.shared.open(files, withApplicationAt: application,
                                configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }

    @objc func openWithApplication(_ sender: NSMenuItem) {
        guard let application = sender.representedObject as? URL else { return }
        openFiles(actionURLs(), with: application)
    }

    @objc func openWithOther(_ sender: Any?) {
        let files = actionURLs()
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = tr("Open")
        guard panel.runModal() == .OK, let application = panel.url else { return }
        openFiles(files, with: application)
    }

    // MARK: - Info, archives, new file

    @objc func showInfo(_ sender: Any?) {
        let urls = actionURLs()
        host?.showInfo(for: urls.first ?? currentURL)
    }

    @objc func compressSelection(_ sender: Any?) {
        let urls = actionURLs()
        guard let first = urls.first else { return }
        let archiveName = urls.count == 1 ? first.lastPathComponent + ".zip" : tr("Archive") + ".zip"
        let token = host?.beginActivity(tr("Compressing…")) ?? CancelToken()
        FileOps.compress(urls, archiveName: archiveName) { [weak self] archive, failure in
            self?.host?.endActivity(token)
            if let archive = archive {
                self?.host?.recordUndo(name: "Compress", kind: .create, created: [archive])
                self?.host?.reloadAllPanes()
                self?.select(name: archive.lastPathComponent)
            }
            if let failure = failure { self?.host?.showErrors([failure]) }
        }
    }

    @objc func extractSelection(_ sender: Any?) {
        let archives = actionURLs().filter { $0.pathExtension.lowercased() == "zip" }
        for archive in archives {
            let token = host?.beginActivity(tr("Extracting…")) ?? CancelToken()
            FileOps.extract(archive) { [weak self] extracted, failure in
                self?.host?.endActivity(token)
                if let extracted = extracted {
                    self?.host?.recordUndo(name: "Extract", kind: .create, created: [extracted])
                    self?.host?.reloadAllPanes()
                    self?.select(name: extracted.lastPathComponent)
                }
                if let failure = failure { self?.host?.showErrors([failure]) }
            }
        }
    }

    @objc func newFile(_ sender: Any?) {
        guard let name = host?.promptText(title: tr("New File"), initial: tr("untitled.txt")), !name.isEmpty else { return }
        if name.contains("/") {
            host?.showErrors([tr("A name cannot contain “/”.")])
            return
        }
        let destination = currentURL.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: destination.path) {
            host?.showErrors([trf("“%@” already exists", name)])
            return
        }
        if FileManager.default.createFile(atPath: destination.path, contents: nil) {
            host?.recordUndo(name: "New File", kind: .create, created: [destination])
            reload()
            select(name: name)
        } else {
            host?.showErrors([trf("Could not create “%@”.", name)])
        }
    }

    @objc func copyPath(_ sender: Any?) {
        let urls = actionURLs()
        let text = (urls.isEmpty ? [currentURL] : urls).map { $0.path }.joined(separator: "\n")
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    @objc func trashSelection(_ sender: Any?) {
        let urls = actionURLs()
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.recycle(urls) { [weak self] trashed, error in
            let message = error?.localizedDescription
            let moved = trashed.map { FileOps.Transfer(from: $0.key, to: $0.value) }
            DispatchQueue.main.async {
                self?.host?.recordUndo(name: "Move to Trash", kind: .trash, transfers: moved)
                if let message = message { self?.host?.showErrors([message]) }
                self?.host?.reloadAllPanes()
            }
        }
    }

    @objc func newFolder(_ sender: Any?) {
        guard let name = host?.promptText(title: tr("New Folder"), initial: tr("untitled folder")), !name.isEmpty else { return }
        let destination = currentURL.appendingPathComponent(name, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
            host?.recordUndo(name: "New Folder", kind: .create, created: [destination])
            reload()
            select(name: name)
        } catch {
            host?.showErrors([error.localizedDescription])
        }
    }

    @objc func goBack(_ sender: Any?) {
        guard let previous = history.popLast() else { return }
        navigate(to: previous, recordHistory: false)
    }

    @objc func goUp(_ sender: Any?) {
        let parent = currentURL.deletingLastPathComponent()
        guard parent.path != currentURL.path else { return }
        let cameFrom = currentURL.lastPathComponent
        navigate(to: parent)
        select(name: cameFrom)
    }

    @objc func pathEntered(_ sender: Any?) {
        let typed = pathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let expanded = (typed as NSString).expandingTildeInPath
        navigate(to: URL(fileURLWithPath: expanded))
        focus()
    }

    /// ⌘C: puts the selected files on the pasteboard.
    @objc func copy(_ sender: Any?) {
        let urls = selectedURLs()
        guard !urls.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(urls.map { $0 as NSURL })
        host?.clearCut()
    }

    /// ⌘X: marks the selected files to be moved by the next paste. Nothing moves until then.
    @objc func cut(_ sender: Any?) {
        let urls = selectedURLs()
        guard !urls.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(urls.map { $0 as NSURL })
        host?.markCut(urls)
    }

    /// ⌘V: copies the files on the pasteboard into this pane, or moves them if they were cut.
    @objc func paste(_ sender: Any?) {
        let urls = fileURLs(from: NSPasteboard.general)
        guard !urls.isEmpty else { return }
        let move = host?.consumeCut() ?? false
        transfer(urls, to: currentURL, move: move)
    }

    func transfer(_ urls: [URL], to folder: URL, move: Bool) {
        let token = host?.beginActivity(move ? tr("Moving…") : tr("Copying…")) ?? CancelToken()
        let format = move ? "Moving %ld of %ld…" : "Copying %ld of %ld…"
        FileOps.transfer(urls, to: folder, move: move, token: token, progress: { [weak self] step, total in
            self?.host?.updateActivity(trf(format, step, total))
        }) { [weak self] done, errors in
            self?.host?.endActivity(token)
            if move {
                self?.host?.recordUndo(name: "Move", kind: .move, transfers: done)
            } else {
                self?.host?.recordUndo(name: "Copy", kind: .copy, transfers: done)
            }
            self?.host?.reloadAllPanes()
            if !errors.isEmpty { self?.host?.showErrors(errors) }
        }
    }

    private func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: options) ?? []
        return objects.compactMap { $0 as? URL }
    }

    // MARK: - Table data

    func numberOfRows(in tableView: NSTableView) -> Int {
        return items.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let column = tableColumn, row < items.count else { return nil }
        let item = items[row]
        let id = column.identifier
        let cell = makeCell(id: id, withIcon: id.rawValue == "name")

        switch id.rawValue {
        case "name":
            cell.textField?.stringValue = searchResults == nil ? item.name : relativePath(of: item.url)
            cell.imageView?.image = NSWorkspace.shared.icon(forFile: item.url.path)
            // Files waiting to be moved by a paste are shown dimmed.
            let dimmed = host?.isCut(item.url) ?? false
            cell.textField?.alphaValue = dimmed ? 0.4 : 1
            cell.imageView?.alphaValue = dimmed ? 0.4 : 1
        case "size":
            if !item.isFolder {
                cell.textField?.stringValue = Self.sizeFormatter.string(fromByteCount: item.size)
            } else if !showFolderSizes {
                cell.textField?.stringValue = "--"
            } else if let size = folderSizes[item.url.path] {
                cell.textField?.stringValue = Self.sizeFormatter.string(fromByteCount: size)
            } else {
                cell.textField?.stringValue = "…"
            }
            cell.textField?.alignment = .right
        case "kind":
            cell.textField?.stringValue = item.kind
            cell.textField?.textColor = NSColor.secondaryLabelColor
        default:
            if let date = item.modified {
                cell.textField?.stringValue = Self.dateFormatter.string(from: date)
            } else {
                cell.textField?.stringValue = ""
            }
        }
        return cell
    }

    private func makeCell(id: NSUserInterfaceItemIdentifier, withIcon: Bool) -> NSTableCellView {
        if let reused = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView {
            return reused
        }
        let cell = NSTableCellView()
        cell.identifier = id

        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingMiddle
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        cell.textField = label

        var constraints: [NSLayoutConstraint] = [
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ]

        if withIcon {
            let icon = NSImageView()
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(icon)
            cell.imageView = icon
            constraints.append(contentsOf: [
                icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 16),
                icon.heightAnchor.constraint(equalToConstant: 16),
                label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5),
            ])
        } else {
            constraints.append(label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2))
        }
        NSLayoutConstraint.activate(constraints)
        return cell
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let descriptor = tableView.sortDescriptors.first, let key = descriptor.key else { return }
        sortKey = key
        ascending = descriptor.ascending
        reload()
    }

    /// Typing in the list jumps to the first item whose name starts with the typed text.
    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        guard row < items.count else { return nil }
        return items[row].name
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateStatus()
        if !isReloading, QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible {
            panel.reloadData()
        }
    }

    // MARK: - Filter

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField, field === filterField else { return }
        applyFilter()
    }

    @objc func filterChanged(_ sender: Any?) {
        applyFilter()
    }

    private func applyFilter() {
        let typed = filterField.stringValue.trimmingCharacters(in: .whitespaces)
        if typed == filterText { return }
        filterText = typed
        endSearch()
        reload()
    }

    /// Leaves search-results mode and stops a search in progress. Does not reload.
    private func endSearch() {
        searchToken.cancelled = true
        searchToken = CancelToken()
        searchResults = nil
        searchHitLimit = false
        isSearching = false
    }

    /// Return in the filter field: look for the typed text in every subfolder.
    func searchSubfolders() {
        let needle = filterField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return }
        filterText = needle
        endSearch()
        isSearching = true
        updateStatus()

        let token = searchToken
        FileOps.search(currentURL, needle: needle, includeHidden: showHidden, limit: 2000, token: token) { [weak self] urls, limited in
            guard let self = self, token === self.searchToken else { return }
            self.isSearching = false
            self.searchHitLimit = limited
            self.searchResults = urls.map { FileItem(url: $0) }
            self.tableView.deselectAll(nil)
            self.reload()
            self.focus()
        }
    }

    /// The path of a search result relative to the folder that was searched.
    private func relativePath(of url: URL) -> String {
        let base = currentURL.path.hasSuffix("/") ? currentURL.path : currentURL.path + "/"
        let full = url.path
        return full.hasPrefix(base) ? String(full.dropFirst(base.count)) : full
    }

    /// Empties the filter and goes back to the folder's own contents.
    func clearFilter() {
        filterField.stringValue = ""
        filterText = ""
        endSearch()
        reload()
    }

    func focusFilter() {
        view.window?.makeFirstResponder(filterField)
    }

    // MARK: - Quick Look

    @objc func quickLookFromMenu(_ sender: Any?) {
        let clicked = tableView.clickedRow
        if clicked >= 0 && !tableView.selectedRowIndexes.contains(clicked) {
            tableView.selectRowIndexes(IndexSet(integer: clicked), byExtendingSelection: false)
        }
        toggleQuickLook()
    }

    func toggleQuickLook() {
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible {
            panel.orderOut(nil)
        } else if !selectedURLs().isEmpty {
            view.window?.makeFirstResponder(tableView)
            panel.makeKeyAndOrderFront(nil)
        }
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        return true
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        return selectedURLs().count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        let urls = selectedURLs()
        guard index >= 0, index < urls.count else { return nil }
        return urls[index] as NSURL
    }

    /// Arrow keys and Space pressed while the preview is in front still drive the file list.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard let event = event, event.type == .keyDown else { return false }
        let forwarded: Set<UInt16> = [49, 125, 126]  // Space, Down, Up
        guard forwarded.contains(event.keyCode) else { return false }
        tableView.keyDown(with: event)
        return true
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
        host?.paneDidActivate(self)
    }

    // MARK: - Drag and drop

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard row < items.count else { return nil }
        return items[row].url as NSURL
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        let ontoFolder = dropOperation == .on && row >= 0 && row < items.count && items[row].isFolder
        if !ontoFolder {
            tableView.setDropRow(-1, dropOperation: .on)  // the whole pane is the target
        }
        let destination = ontoFolder ? items[row].url : currentURL
        return shouldMove(info, to: destination) ? .move : .copy
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        let urls = fileURLs(from: info.draggingPasteboard)
        guard !urls.isEmpty else { return false }
        let ontoFolder = row >= 0 && row < items.count && items[row].isFolder
        let destination = ontoFolder ? items[row].url : currentURL
        transfer(urls, to: destination, move: shouldMove(info, to: destination))
        return true
    }

    /// Like Finder: move within a volume, copy across volumes; Option always copies.
    private func shouldMove(_ info: NSDraggingInfo, to destination: URL) -> Bool {
        let mask = info.draggingSourceOperationMask
        if mask == .copy { return false }
        guard mask.contains(.move) else { return false }
        guard let first = fileURLs(from: info.draggingPasteboard).first else { return false }
        return volumeName(of: first) == volumeName(of: destination)
    }

    private func volumeName(of url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.volumeURLKey])
        return values?.volume?.path ?? ""
    }
}
