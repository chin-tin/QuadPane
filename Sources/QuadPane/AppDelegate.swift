import AppKit

/// A window layout. The root split holds `groups.count` children, stacked top to bottom when
/// `rows` is true and placed side by side otherwise; a child with more than one pane is split
/// the other way. Panes are numbered in reading order of the groups.
struct PaneLayout {
    let name: String
    let rows: Bool
    let groups: [Int]
    let key: String

    var count: Int { return groups.reduce(0, +) }

    static let all: [PaneLayout] = [
        PaneLayout(name: "Single Pane", rows: false, groups: [1], key: "1"),
        PaneLayout(name: "Two Columns", rows: false, groups: [1, 1], key: "2"),
        PaneLayout(name: "Two Rows", rows: true, groups: [1, 1], key: ""),
        PaneLayout(name: "Three Columns", rows: false, groups: [1, 1, 1], key: "3"),
        PaneLayout(name: "Three Rows", rows: true, groups: [1, 1, 1], key: ""),
        PaneLayout(name: "One Left, Two Right", rows: false, groups: [1, 2], key: ""),
        PaneLayout(name: "Two Left, One Right", rows: false, groups: [2, 1], key: ""),
        PaneLayout(name: "One Top, Two Bottom", rows: true, groups: [1, 2], key: ""),
        PaneLayout(name: "Two Top, One Bottom", rows: true, groups: [2, 1], key: ""),
        PaneLayout(name: "Four Panes (Grid)", rows: true, groups: [2, 2], key: "4"),
        PaneLayout(name: "Four Columns", rows: false, groups: [1, 1, 1, 1], key: ""),
    ]
}

/// One undoable file operation.
struct UndoRecord {
    enum Kind {
        /// Moved or renamed: undo moves each item back; redo moves it again.
        case move
        /// Copied: undo moves the copies to the Trash; redo copies again.
        case copy
        /// Moved to the Trash: undo takes the items back out; redo trashes them again.
        case trash
        /// Newly made (folder, file, archive, extracted item): undo moves it to the Trash. No redo.
        case create
    }

    let name: String
    let kind: Kind
    /// For move, copy and trash: where each item was and where it went.
    let transfers: [FileOps.Transfer]
    /// For create: the items that were made.
    let created: [URL]
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation, NSSplitViewDelegate {
    private var window: NSWindow!
    private var panes: [PaneViewController] = []
    private weak var activePane: PaneViewController?

    private let rootSplit = NSSplitView()

    /// Sidebar on the left, panes on the right.
    private let mainSplit = NSSplitView()
    private let sidebar = SidebarViewController()
    private var sidebarHidden = false
    private var sidebarItem: NSMenuItem?
    private var sidebarButton: NSButton?
    private var sidebarMinWidth: NSLayoutConstraint?
    private var sidebarWidth: CGFloat = 215
    /// False until the saved width has been applied, so layout passes at launch do not overwrite it.
    private var sidebarWidthReady = false
    private var innerSplits: [NSSplitView] = []

    private let layouts = PaneLayout.all
    private var layoutIndex = 9
    private var paneCount = 4
    private var showHidden = false
    private var undoStack: [UndoRecord] = []
    private var redoStack: [UndoRecord] = []

    private let favoritesMenu = NSMenu(title: "Favorites")
    private var hiddenFilesItem: NSMenuItem?
    private var layoutItems: [NSMenuItem] = []

    /// Link mode: 0 independent, 1 paired (left drives right), 2 chained (each pane drives the next).
    private var linkMode = 0
    private var linkItems: [NSMenuItem] = []
    private let linkNames = ["Independent", "Paired", "Chained"]

    // Controls in the bar at the top of the window
    private var layoutControl: NSSegmentedControl?
    private var linkControl: NSSegmentedControl?
    private var hiddenCheckbox: NSButton?
    private var settingsWindow: NSWindow?

    // Background activity shown in the toolbar while files are being moved or copied.
    private var activeTokens: [CancelToken] = []
    private var activityMessage = ""
    private var activityStack: NSStackView?
    private var activityLabel: NSTextField?
    private var activitySpinner: NSProgressIndicator?

    // Files marked by Cut, valid only while the pasteboard still holds them.
    private var cutPaths = Set<String>()
    private var cutChangeCount = -1

    private var folderSizes = false
    private var folderSizesItem: NSMenuItem?
    private var volumesMenu: NSMenu?

    private let defaults = UserDefaults.standard

    // MARK: - Launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let fallbacks: [URL] = [
            home,
            home.appendingPathComponent("Downloads", isDirectory: true),
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            home,
        ]

        for index in 0..<4 {
            var start = fallbacks[index]
            if let saved = defaults.string(forKey: "pane\(index).path") {
                var isDirectory: ObjCBool = false
                if fm.fileExists(atPath: saved, isDirectory: &isDirectory), isDirectory.boolValue {
                    start = URL(fileURLWithPath: saved, isDirectory: true)
                }
            }
            let pane = PaneViewController(index: index, url: start)
            pane.host = self
            panes.append(pane)
        }

        if defaults.object(forKey: "layoutIndex") != nil {
            let saved = defaults.integer(forKey: "layoutIndex")
            if saved >= 0 && saved < layouts.count { layoutIndex = saved }
        } else {
            // Settings from before layouts were configurable stored only a pane count.
            let oldCount = defaults.integer(forKey: "paneCount")
            if oldCount == 1 { layoutIndex = 0 }
            if oldCount == 2 { layoutIndex = 1 }
        }
        paneCount = layouts[layoutIndex].count
        showHidden = defaults.bool(forKey: "showHidden")
        folderSizes = defaults.bool(forKey: "folderSizes")
        sidebarHidden = defaults.bool(forKey: "sidebarHidden")
        let savedWidth = defaults.double(forKey: "sidebarWidth")
        if savedWidth >= 130 && savedWidth <= 360 { sidebarWidth = CGFloat(savedWidth) }

        // The standard folders start out as favorites, so they can be removed like any other.
        if !defaults.bool(forKey: "favoritesSeeded") {
            var seeded = [
                home.path,
                home.appendingPathComponent("Desktop").path,
                home.appendingPathComponent("Documents").path,
                home.appendingPathComponent("Downloads").path,
                "/Applications",
            ]
            for path in favorites where !seeded.contains(path) {
                seeded.append(path)
            }
            favorites = seeded
            defaults.set(true, forKey: "favoritesSeeded")
        }
        let savedLink = defaults.integer(forKey: "linkMode")
        if savedLink >= 0 && savedLink <= 2 { linkMode = savedLink }

        buildWindow()
        buildMenu()

        for pane in panes {
            pane.showHidden = showHidden
            pane.showFolderSizes = folderSizes
        }
        applyLayout(layoutIndex)
        paneDidActivate(panes[0])

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async {
            if !self.sidebarHidden {
                self.mainSplit.setPosition(self.sidebarWidth, ofDividerAt: 0)
            }
            self.sidebarWidthReady = true
            self.equalizePanes()
            self.panes[0].focus()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }

    private func buildWindow() {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false)
        window.title = "QuadPane"
        window.minSize = NSSize(width: 980, height: 420)
        window.isReleasedWhenClosed = false

        rootSplit.dividerStyle = .thin

        sidebar.host = self
        mainSplit.isVertical = true
        mainSplit.dividerStyle = .thin
        mainSplit.delegate = self
        rootSplit.delegate = self
        mainSplit.addArrangedSubview(sidebar.view)
        mainSplit.addArrangedSubview(rootSplit)
        // When the window is resized, the panes take the change and the sidebar keeps its width.
        mainSplit.setHoldingPriority(NSLayoutConstraint.Priority(420), forSubviewAt: 0)
        mainSplit.setHoldingPriority(NSLayoutConstraint.Priority(400), forSubviewAt: 1)
        let minWidth = sidebar.view.widthAnchor.constraint(greaterThanOrEqualToConstant: 130)
        let maxWidth = sidebar.view.widthAnchor.constraint(lessThanOrEqualToConstant: 360)
        minWidth.priority = NSLayoutConstraint.Priority(900)
        maxWidth.priority = NSLayoutConstraint.Priority(900)
        minWidth.isActive = !sidebarHidden
        maxWidth.isActive = true
        sidebarMinWidth = minWidth
        sidebar.view.isHidden = sidebarHidden

        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
                     NSWorkspace.didRenameVolumeNotification] {
            workspace.addObserver(self, selector: #selector(volumesChanged(_:)), name: name, object: nil)
        }

        window.contentView = buildContent()
        window.center()
        window.setFrameAutosaveName("QuadPaneMainWindow")
    }

    /// Builds one icon segmented control; falls back to text if a symbol is unavailable.
    private func makeSegments(_ specs: [(symbol: String, title: String, tip: String)],
                              selected: Int, action: Selector) -> NSSegmentedControl {
        let control = NSSegmentedControl()
        control.segmentCount = specs.count
        control.trackingMode = .selectOne
        control.target = self
        control.action = action
        for (index, spec) in specs.enumerated() {
            if let image = NSImage(systemSymbolName: spec.symbol, accessibilityDescription: spec.title) {
                control.setImage(image, forSegment: index)
                control.setWidth(38, forSegment: index)
            } else {
                control.setLabel(spec.title, forSegment: index)
            }
            control.setToolTip(spec.tip, forSegment: index)
        }
        control.selectedSegment = selected
        return control
    }

    /// Draws a small diagram of a layout, used as its toolbar icon.
    private func layoutIcon(_ layout: PaneLayout) -> NSImage {
        let rows = layout.rows
        let groups = layout.groups
        let image = NSImage(size: NSSize(width: 20, height: 15), flipped: true) { rect in
            let frame = rect.insetBy(dx: 1, dy: 1)
            let outline = NSBezierPath(roundedRect: frame, xRadius: 2.5, yRadius: 2.5)
            outline.lineWidth = 1.2
            NSColor.black.setStroke()
            outline.stroke()

            let lines = NSBezierPath()
            lines.lineWidth = 1.2
            let groupCount = CGFloat(groups.count)
            for (g, inner) in groups.enumerated() {
                let innerCount = CGFloat(inner)
                if rows {
                    let height = frame.height / groupCount
                    let top = frame.minY + height * CGFloat(g)
                    if g > 0 {
                        lines.move(to: NSPoint(x: frame.minX, y: top))
                        lines.line(to: NSPoint(x: frame.maxX, y: top))
                    }
                    for k in stride(from: 1, to: inner, by: 1) {
                        let x = frame.minX + frame.width * CGFloat(k) / innerCount
                        lines.move(to: NSPoint(x: x, y: top))
                        lines.line(to: NSPoint(x: x, y: top + height))
                    }
                } else {
                    let width = frame.width / groupCount
                    let left = frame.minX + width * CGFloat(g)
                    if g > 0 {
                        lines.move(to: NSPoint(x: left, y: frame.minY))
                        lines.line(to: NSPoint(x: left, y: frame.maxY))
                    }
                    for k in stride(from: 1, to: inner, by: 1) {
                        let y = frame.minY + frame.height * CGFloat(k) / innerCount
                        lines.move(to: NSPoint(x: left, y: y))
                        lines.line(to: NSPoint(x: left + width, y: y))
                    }
                }
            }
            lines.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Window content: a row of clickable controls on top, the panes below.
    private func buildContent() -> NSView {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800))

        let layout = NSSegmentedControl()
        layout.segmentCount = layouts.count
        layout.trackingMode = .selectOne
        layout.target = self
        layout.action = #selector(layoutSegmentChanged(_:))
        for (index, item) in layouts.enumerated() {
            layout.setImage(layoutIcon(item), forSegment: index)
            layout.setWidth(34, forSegment: index)
            let shortcut = item.key.isEmpty ? "" : " (⌘\(item.key))"
            layout.setToolTip(tr(item.name) + shortcut, forSegment: index)
        }
        layout.selectedSegment = layoutIndex
        layoutControl = layout

        let link = makeSegments([
            ("slash.circle", tr("Off"), tr("Independent: panes do not affect each other")),
            ("arrow.right", tr("Pair"), tr("Paired: double-click a folder in pane 1 to open it in pane 2 (and 3 in 4)")),
            ("link", tr("Chain"), tr("Chained: double-click a folder in any pane to open it in the next pane")),
        ], selected: linkMode, action: #selector(linkSegmentChanged(_:)))
        linkControl = link

        let hidden: NSButton
        if let eye = NSImage(systemSymbolName: "eye", accessibilityDescription: tr("Show hidden files")) {
            hidden = NSButton(image: eye, target: self, action: #selector(toggleHidden(_:)))
        } else {
            hidden = NSButton(title: tr("Hidden"), target: self, action: #selector(toggleHidden(_:)))
        }
        hidden.setButtonType(.pushOnPushOff)
        hidden.toolTip = tr("Show hidden files (⇧⌘.)")
        hidden.state = showHidden ? .on : .off
        hiddenCheckbox = hidden

        let undo: NSButton
        if let arrow = NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: tr("Undo")) {
            undo = NSButton(image: arrow, target: self, action: #selector(undoLast(_:)))
        } else {
            undo = NSButton(title: tr("Undo"), target: self, action: #selector(undoLast(_:)))
        }
        undo.toolTip = tr("Undo the last file operation (⌘Z)")

        let side: NSButton
        if let symbol = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: tr("Show Sidebar")) {
            side = NSButton(image: symbol, target: self, action: #selector(toggleSidebar(_:)))
        } else {
            side = NSButton(title: tr("Sidebar"), target: self, action: #selector(toggleSidebar(_:)))
        }
        side.setButtonType(.pushOnPushOff)
        side.toolTip = tr("Show or hide the sidebar (⌥⌘S)")
        side.state = sidebarHidden ? .off : .on
        sidebarButton = side

        let left = NSStackView(views: [side, layout, link, hidden, undo])
        left.orientation = .horizontal
        left.spacing = 16
        left.setHuggingPriority(.required, for: .vertical)
        left.setHuggingPriority(.required, for: .horizontal)
        rootSplit.setContentHuggingPriority(.defaultLow, for: .vertical)
        rootSplit.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        let settings: NSButton
        if let gear = NSImage(systemSymbolName: "gearshape", accessibilityDescription: tr("Settings")) {
            settings = NSButton(image: gear, target: self, action: #selector(showSettings(_:)))
        } else {
            settings = NSButton(title: tr("Settings"), target: self, action: #selector(showSettings(_:)))
        }
        settings.toolTip = tr("Settings (⌘,)")

        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        activitySpinner = spinner

        let activityText = NSTextField(labelWithString: "")
        activityText.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        activityText.textColor = NSColor.secondaryLabelColor
        activityLabel = activityText

        let stop = NSButton(title: tr("Stop"), target: self, action: #selector(stopActivities(_:)))
        stop.controlSize = .small
        stop.toolTip = tr("Stop after the item currently being processed")

        let activity = NSStackView(views: [spinner, activityText, stop])
        activity.orientation = .horizontal
        activity.spacing = 6
        activityStack = activity

        let parts: [NSView] = [left, activity, settings, mainSplit]
        for part in parts {
            part.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(part)
        }

        NSLayoutConstraint.activate([
            left.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
            left.heightAnchor.constraint(equalToConstant: 28),
            left.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            settings.centerYAnchor.constraint(equalTo: left.centerYAnchor),
            settings.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            activity.centerYAnchor.constraint(equalTo: left.centerYAnchor),
            activity.trailingAnchor.constraint(equalTo: settings.leadingAnchor, constant: -12),
            activity.leadingAnchor.constraint(greaterThanOrEqualTo: left.trailingAnchor, constant: 12),
            mainSplit.topAnchor.constraint(equalTo: left.bottomAnchor, constant: 8),
            mainSplit.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            mainSplit.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            mainSplit.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        refreshActivity()
        return container
    }

    @objc func layoutSegmentChanged(_ sender: NSSegmentedControl) {
        applyLayout(sender.selectedSegment)
        activePane?.focus()
    }

    @objc func linkSegmentChanged(_ sender: NSSegmentedControl) {
        applyLinkMode(sender.selectedSegment)
        activePane?.focus()
    }

    // MARK: - Layout

    /// Rebuilds the split view tree for the chosen layout.
    private func applyLayout(_ index: Int) {
        guard index >= 0, index < layouts.count else { return }
        let layout = layouts[index]
        layoutIndex = index
        paneCount = layout.count
        defaults.set(index, forKey: "layoutIndex")

        for pane in panes { pane.view.removeFromSuperview() }
        for child in rootSplit.arrangedSubviews {
            rootSplit.removeArrangedSubview(child)
            child.removeFromSuperview()
        }
        innerSplits = []

        rootSplit.isVertical = !layout.rows
        var next = 0
        for group in layout.groups {
            if group == 1 {
                rootSplit.addArrangedSubview(panes[next].view)
                next += 1
            } else {
                let inner = NSSplitView()
                inner.isVertical = layout.rows
                inner.dividerStyle = .thin
                inner.delegate = self
                for _ in 0..<group {
                    inner.addArrangedSubview(panes[next].view)
                    next += 1
                }
                rootSplit.addArrangedSubview(inner)
                innerSplits.append(inner)
            }
        }

        // Hold dragged divider positions firmly, so nothing inside a pane can pull them back.
        let holding = NSLayoutConstraint.Priority(400)
        for split in [rootSplit] + innerSplits {
            for position in 0..<split.arrangedSubviews.count {
                split.setHoldingPriority(holding, forSubviewAt: position)
            }
        }

        for item in layoutItems {
            item.state = item.tag == index ? .on : .off
        }
        layoutControl?.selectedSegment = index
        updateLinkBadges()

        if let active = activePane, active.index >= paneCount {
            paneDidActivate(panes[0])
        }
        DispatchQueue.main.async {
            self.equalizePanes()
            self.activePane?.focus()
        }
    }

    /// Colours each pane by link group and marks who drives whom:
    /// "1 ▸" drives the next pane, "▸ 2" follows the previous one, a grey number is unlinked.
    private func updateLinkBadges() {
        for pane in panes {
            let i = pane.index
            let number = i + 1
            var text = " \(number) "
            var color: NSColor? = nil
            var tip = trf("Pane %ld: independent", number)

            if i < paneCount && linkMode == 1 {
                let drives = i % 2 == 0
                let partner = drives ? i + 1 : i - 1
                if partner < paneCount {
                    color = i < 2 ? NSColor.systemOrange : NSColor.systemPurple
                    if drives {
                        text = " \(number) ▸ "
                        tip = trf("Pane %ld: double-click a folder here to open it in pane %ld", number, partner + 1)
                    } else {
                        text = " ▸ \(number) "
                        tip = trf("Pane %ld: follows pane %ld", number, partner + 1)
                    }
                }
            } else if i < paneCount && linkMode == 2 && paneCount > 1 {
                color = NSColor.systemTeal
                let hasPrevious = i > 0
                let hasNext = i + 1 < paneCount
                var label = "\(number)"
                if hasPrevious { label = "▸ " + label }
                if hasNext { label += " ▸" }
                text = " \(label) "
                if hasPrevious && hasNext {
                    tip = trf("Pane %ld: follows pane %ld and drives pane %ld", number, number - 1, number + 1)
                } else if hasNext {
                    tip = trf("Pane %ld: double-click a folder here to open it in pane %ld", number, number + 1)
                } else {
                    tip = trf("Pane %ld: follows pane %ld", number, number - 1)
                }
            }
            pane.setLinkBadge(text: text, color: color, tip: tip)
        }
    }

    /// Dividers are drawn one pixel wide; this makes them easier to grab by widening the area
    /// that responds to the mouse to four points on each side.
    func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect,
                   forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int) -> NSRect {
        if splitView.isVertical {
            return drawnRect.insetBy(dx: -4, dy: 0)
        }
        return drawnRect.insetBy(dx: 0, dy: -4)
    }

    /// Remembers the sidebar width whenever the user drags its divider.
    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard let split = notification.object as? NSSplitView, split === mainSplit else { return }
        guard sidebarWidthReady, !sidebarHidden else { return }
        let width = sidebar.view.frame.width
        guard width >= 130, width <= 360, abs(width - sidebarWidth) >= 1 else { return }
        sidebarWidth = width
        defaults.set(Double(width), forKey: "sidebarWidth")
    }

    private func equalizePanes() {
        window.contentView?.layoutSubtreeIfNeeded()
        distribute(rootSplit)
        rootSplit.layoutSubtreeIfNeeded()
        for inner in innerSplits { distribute(inner) }
    }

    private func distribute(_ split: NSSplitView) {
        let count = split.arrangedSubviews.count
        guard count > 1 else { return }
        let total = split.isVertical ? split.bounds.width : split.bounds.height
        for divider in 0..<(count - 1) {
            split.setPosition(total * CGFloat(divider + 1) / CGFloat(count), ofDividerAt: divider)
        }
    }

    // MARK: - Called by panes

    func paneDidActivate(_ pane: PaneViewController) {
        activePane = pane
        for other in panes {
            other.setActive(other === pane)
        }
        updateTitle()
    }

    func paneDidNavigate(_ pane: PaneViewController) {
        if pane === activePane { updateTitle() }
    }

    private func updateTitle() {
        let path = activePane?.currentURL.path ?? ""
        let mode = linkMode == 0 ? "" : " [\(tr(linkNames[linkMode]))]"
        window.title = "QuadPane\(mode) — \(path)"
    }

    /// The pane that should show a folder opened in `pane`, or nil if `pane` drives no one.
    func linkedPane(for pane: PaneViewController) -> PaneViewController? {
        var target = -1
        if linkMode == 1 {
            // Paired: pane 1 drives pane 2, pane 3 drives pane 4.
            if pane.index % 2 == 0 { target = pane.index + 1 }
        } else if linkMode == 2 {
            // Chained: 1 → 2 → 3 → 4.
            target = pane.index + 1
        }
        guard target >= 0, target < paneCount, target < panes.count else { return nil }
        return panes[target]
    }

    // MARK: - Activity (move / copy in progress)

    func beginActivity(_ message: String) -> CancelToken {
        let token = CancelToken()
        activeTokens.append(token)
        activityMessage = message
        refreshActivity()
        return token
    }

    func updateActivity(_ message: String) {
        activityMessage = message
        refreshActivity()
    }

    func endActivity(_ token: CancelToken) {
        activeTokens.removeAll { $0 === token }
        refreshActivity()
    }

    @objc func stopActivities(_ sender: Any?) {
        for token in activeTokens { token.cancelled = true }
    }

    private func refreshActivity() {
        let busy = !activeTokens.isEmpty
        activityStack?.isHidden = !busy
        activityLabel?.stringValue = busy ? activityMessage : ""
        if busy {
            activitySpinner?.startAnimation(nil)
        } else {
            activitySpinner?.stopAnimation(nil)
        }
    }

    // MARK: - Cut and paste

    func markCut(_ urls: [URL]) {
        cutPaths = Set(urls.map { $0.path })
        cutChangeCount = NSPasteboard.general.changeCount
        reloadAllPanes()
    }

    func clearCut() {
        if cutPaths.isEmpty { return }
        cutPaths = []
        cutChangeCount = -1
        reloadAllPanes()
    }

    func isCut(_ url: URL) -> Bool {
        if cutPaths.isEmpty { return false }
        return cutChangeCount == NSPasteboard.general.changeCount && cutPaths.contains(url.path)
    }

    /// True if the pasteboard still holds files marked by Cut; the mark is used up either way.
    func consumeCut() -> Bool {
        let valid = !cutPaths.isEmpty && cutChangeCount == NSPasteboard.general.changeCount
        cutPaths = []
        cutChangeCount = -1
        return valid
    }

    /// Remembers a finished operation so Edit > Undo can reverse it. A new operation clears Redo.
    func recordUndo(name: String, kind: UndoRecord.Kind, transfers: [FileOps.Transfer] = [], created: [URL] = []) {
        if transfers.isEmpty && created.isEmpty { return }
        redoStack = []
        pushUndo(UndoRecord(name: name, kind: kind, transfers: transfers, created: created))
    }

    private func pushUndo(_ record: UndoRecord) {
        undoStack.append(record)
        if undoStack.count > 50 { undoStack.removeFirst() }
    }

    private func finishUndoStep(_ errors: [String]) {
        reloadAllPanes()
        showErrors(errors)
    }

    private func recycle(_ urls: [URL], then: @escaping ([FileOps.Transfer], [String]) -> Void) {
        NSWorkspace.shared.recycle(urls) { trashed, error in
            let message = error?.localizedDescription
            let moved = trashed.map { FileOps.Transfer(from: $0.key, to: $0.value) }
            DispatchQueue.main.async {
                then(moved, message.map { [$0] } ?? [])
            }
        }
    }

    @objc func undoLast(_ sender: Any?) {
        // While a path or name is being typed, ⌘Z belongs to the text field.
        if let editor = window.firstResponder as? NSTextView {
            editor.undoManager?.undo()
            return
        }
        guard let record = undoStack.popLast() else {
            NSSound.beep()
            return
        }

        switch record.kind {
        case .move, .trash:
            FileOps.moveBack(record.transfers) { [weak self] errors in
                self?.redoStack.append(record)
                self?.finishUndoStep(errors)
            }
        case .copy:
            recycle(record.transfers.map { $0.to }) { [weak self] _, errors in
                self?.redoStack.append(record)
                self?.finishUndoStep(errors)
            }
        case .create:
            recycle(record.created) { [weak self] _, errors in
                self?.finishUndoStep(errors)
            }
        }
    }

    @objc func redoLast(_ sender: Any?) {
        if let editor = window.firstResponder as? NSTextView {
            editor.undoManager?.redo()
            return
        }
        guard let record = redoStack.popLast() else {
            NSSound.beep()
            return
        }

        switch record.kind {
        case .move:
            FileOps.replay(record.transfers, copy: false) { [weak self] done, errors in
                if !done.isEmpty {
                    self?.pushUndo(UndoRecord(name: record.name, kind: .move, transfers: done, created: []))
                }
                self?.finishUndoStep(errors)
            }
        case .copy:
            FileOps.replay(record.transfers, copy: true) { [weak self] done, errors in
                if !done.isEmpty {
                    self?.pushUndo(UndoRecord(name: record.name, kind: .copy, transfers: done, created: []))
                }
                self?.finishUndoStep(errors)
            }
        case .trash:
            recycle(record.transfers.map { $0.from }) { [weak self] moved, errors in
                if !moved.isEmpty {
                    self?.pushUndo(UndoRecord(name: record.name, kind: .trash, transfers: moved, created: []))
                }
                self?.finishUndoStep(errors)
            }
        case .create:
            break
        }
    }

    func reloadAllPanes() {
        for pane in panes { pane.reload() }
    }

    func showErrors(_ errors: [String]) {
        guard !errors.isEmpty else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = tr("Some items could not be completed")
        var lines = Array(errors.prefix(12))
        if errors.count > 12 { lines.append(trf("…and %ld more", errors.count - 12)) }
        alert.informativeText = lines.joined(separator: "\n")
        alert.addButton(withTitle: tr("OK"))
        alert.runModal()
    }

    func promptText(title: String, initial: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.addButton(withTitle: tr("OK"))
        alert.addButton(withTitle: tr("Cancel"))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = initial
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Menus

    private func menuItem(_ title: String, _ action: Selector?, key: String = "",
                          modifiers: NSEvent.ModifierFlags = [.command], tag: Int = 0) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.tag = tag
        // Actions implemented here target self; the rest (copy, paste, quit…) use the responder chain.
        if let action = action, self.responds(to: action) {
            item.target = self
        }
        return item
    }

    private func addSubmenu(_ title: String, to main: NSMenu, items: [NSMenuItem]) -> NSMenu {
        let menu = NSMenu(title: title)
        for item in items { menu.addItem(item) }
        let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        top.submenu = menu
        main.addItem(top)
        return menu
    }

    private func placeItem(_ title: String, _ url: URL, key: String = "",
                           modifiers: NSEvent.ModifierFlags = [.command, .shift]) -> NSMenuItem {
        let item = menuItem(title, #selector(goToPlace(_:)), key: key, modifiers: modifiers)
        item.representedObject = url
        return item
    }

    private func buildMenu() {
        // Menus are rebuilt when the language changes; release submenus from the old menu bar first.
        if let old = NSApp.mainMenu {
            for item in old.items { item.submenu = nil }
        }
        favoritesMenu.title = tr("Favorites")

        let main = NSMenu()
        let home = FileManager.default.homeDirectoryForCurrentUser
        let upArrow = String(Character(UnicodeScalar(NSUpArrowFunctionKey)!))
        let backspace = String(Character(UnicodeScalar(NSBackspaceCharacter)!))

        _ = addSubmenu("QuadPane", to: main, items: [
            menuItem(tr("About QuadPane"), #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            NSMenuItem.separator(),
            menuItem(tr("Settings…"), #selector(showSettings(_:)), key: ","),
            menuItem(tr("Open Full Disk Access Settings…"), #selector(openFullDiskAccess(_:))),
            NSMenuItem.separator(),
            menuItem(tr("Hide QuadPane"), #selector(NSApplication.hide(_:)), key: "h"),
            menuItem(tr("Quit QuadPane"), #selector(NSApplication.terminate(_:)), key: "q"),
        ])

        _ = addSubmenu(tr("File"), to: main, items: [
            menuItem(tr("New Folder…"), #selector(newFolder(_:)), key: "n", modifiers: [.command, .shift]),
            menuItem(tr("New File…"), #selector(newFile(_:)), key: "n", modifiers: [.command, .option]),
            menuItem(tr("Open"), #selector(openSelection(_:)), key: "o"),
            menuItem(tr("Quick Look"), #selector(quickLook(_:)), key: "y"),
            menuItem(tr("Get Info"), #selector(showInfoForSelection(_:)), key: "i"),
            menuItem(tr("Rename"), #selector(renameSelection(_:))),
            NSMenuItem.separator(),
            menuItem(tr("Show in Finder"), #selector(revealSelection(_:)), key: "r", modifiers: [.command, .shift]),
            menuItem(tr("Copy Path"), #selector(copyPath(_:)), key: "c", modifiers: [.command, .option]),
            NSMenuItem.separator(),
            menuItem(tr("Move to Trash"), #selector(trashSelection(_:)), key: backspace),
            NSMenuItem.separator(),
            menuItem(tr("Compress"), #selector(compressSelection(_:))),
            menuItem(tr("Extract Here"), #selector(extractSelection(_:))),
        ])

        _ = addSubmenu(tr("Edit"), to: main, items: [
            menuItem(tr("Undo"), #selector(undoLast(_:)), key: "z"),
            menuItem(tr("Redo"), #selector(redoLast(_:)), key: "z", modifiers: [.command, .shift]),
            NSMenuItem.separator(),
            menuItem(tr("Cut"), #selector(NSText.cut(_:)), key: "x"),
            menuItem(tr("Copy"), #selector(NSText.copy(_:)), key: "c"),
            menuItem(tr("Paste"), #selector(NSText.paste(_:)), key: "v"),
            menuItem(tr("Select All"), #selector(NSResponder.selectAll(_:)), key: "a"),
        ])

        let layoutMenu = NSMenu(title: tr("Layout"))
        layoutItems = []
        for (index, item) in layouts.enumerated() {
            let entry = menuItem(tr(item.name), #selector(setLayout(_:)), key: item.key, tag: index)
            entry.image = layoutIcon(item)
            entry.state = index == layoutIndex ? .on : .off
            layoutMenu.addItem(entry)
            layoutItems.append(entry)
        }
        let layoutTop = NSMenuItem(title: tr("Layout"), action: nil, keyEquivalent: "")
        layoutTop.submenu = layoutMenu
        let sideItem = menuItem(tr("Show Sidebar"), #selector(toggleSidebar(_:)), key: "s", modifiers: [.command, .option])
        sideItem.state = sidebarHidden ? .off : .on
        sidebarItem = sideItem
        let hidden = menuItem(tr("Show Hidden Files"), #selector(toggleHidden(_:)), key: ".", modifiers: [.command, .shift])
        hidden.state = showHidden ? .on : .off
        hiddenFilesItem = hidden
        let linkOff = menuItem(tr("Link: Independent"), #selector(setLinkMode(_:)), tag: 0)
        let linkPair = menuItem(tr("Link: Paired (Left Drives Right)"), #selector(setLinkMode(_:)), tag: 1)
        let linkChain = menuItem(tr("Link: Chained (Each Drives Next)"), #selector(setLinkMode(_:)), tag: 2)
        linkItems = [linkOff, linkPair, linkChain]
        for item in linkItems { item.state = item.tag == linkMode ? .on : .off }
        let sizesItem = menuItem(tr("Calculate Folder Sizes"), #selector(toggleFolderSizes(_:)))
        sizesItem.state = folderSizes ? .on : .off
        folderSizesItem = sizesItem
        _ = addSubmenu(tr("View"), to: main, items: [
            layoutTop,
            NSMenuItem.separator(),
            menuItem(tr("Equalize Panes"), #selector(equalize(_:)), key: "0"),
            menuItem(tr("Reset Sizes to Defaults"), #selector(resetSizes(_:))),
            NSMenuItem.separator(),
            linkOff, linkPair, linkChain,
            menuItem(tr("Cycle Link Mode"), #selector(cycleLinkMode(_:)), key: "l"),
            NSMenuItem.separator(),
            sideItem,
            hidden,
            sizesItem,
            menuItem(tr("Filter"), #selector(focusFilter(_:)), key: "f"),
            menuItem(tr("Refresh"), #selector(refresh(_:)), key: "r"),
        ])

        // Filled in each time it opens, so newly connected disks appear.
        let volumes = NSMenu(title: tr("Volumes"))
        volumes.delegate = self
        volumesMenu = volumes
        let volumesTop = NSMenuItem(title: tr("Volumes"), action: nil, keyEquivalent: "")
        volumesTop.submenu = volumes

        _ = addSubmenu(tr("Go"), to: main, items: [
            menuItem(tr("Back"), #selector(goBack(_:)), key: "["),
            menuItem(tr("Enclosing Folder"), #selector(goUp(_:)), key: upArrow),
            menuItem(tr("Go to Folder…"), #selector(goToFolder(_:)), key: "g", modifiers: [.command, .shift]),
            NSMenuItem.separator(),
            placeItem(tr("Home"), home, key: "h"),
            placeItem(tr("Desktop"), home.appendingPathComponent("Desktop", isDirectory: true), key: "d"),
            placeItem(tr("Documents"), home.appendingPathComponent("Documents", isDirectory: true), key: "o"),
            placeItem(tr("Downloads"), home.appendingPathComponent("Downloads", isDirectory: true),
                      key: "l", modifiers: [.command, .option]),
            placeItem(tr("Applications"), URL(fileURLWithPath: "/Applications", isDirectory: true), key: "a"),
            NSMenuItem.separator(),
            volumesTop,
        ])

        favoritesMenu.delegate = self
        let favoritesTop = NSMenuItem(title: tr("Favorites"), action: nil, keyEquivalent: "")
        favoritesTop.submenu = favoritesMenu
        main.addItem(favoritesTop)

        let windowMenu = addSubmenu(tr("Window"), to: main, items: [
            menuItem(tr("Minimize"), #selector(NSWindow.performMiniaturize(_:)), key: "m"),
            menuItem(tr("Zoom"), #selector(NSWindow.performZoom(_:))),
        ])
        NSApp.windowsMenu = windowMenu
        NSApp.mainMenu = main
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(redoLast(_:)) {
            if window.firstResponder is NSTextView {
                menuItem.title = tr("Redo")
                return true
            }
            if let last = redoStack.last {
                menuItem.title = trf("Redo %@", tr(last.name))
                return true
            }
            menuItem.title = tr("Redo")
            return false
        }
        if menuItem.action == #selector(undoLast(_:)) {
            if window.firstResponder is NSTextView {
                menuItem.title = tr("Undo")
                return true
            }
            if let last = undoStack.last {
                menuItem.title = trf("Undo %@", tr(last.name))
                return true
            }
            menuItem.title = tr("Undo")
            return false
        }
        return true
    }

    // MARK: - Favorites

    private var favorites: [String] {
        get { return defaults.stringArray(forKey: "favorites") ?? [] }
        set { defaults.set(newValue, forKey: "favorites") }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === volumesMenu {
            fillVolumesMenu(menu)
            return
        }
        guard menu === favoritesMenu else { return }
        menu.removeAllItems()
        menu.addItem(menuItem(tr("Add Current Folder to Favorites"), #selector(addFavorite(_:)), key: "d"))
        menu.addItem(menuItem(tr("Remove Current Folder from Favorites"), #selector(removeFavorite(_:))))
        let list = favorites
        if !list.isEmpty { menu.addItem(NSMenuItem.separator()) }
        for path in list {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            let item = menuItem(url.lastPathComponent, #selector(goToPlace(_:)))
            item.representedObject = url
            item.toolTip = path
            menu.addItem(item)
        }
    }

    // MARK: - Volumes

    private func fillVolumesMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsLocalKey]
        let mounted = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []

        var ejectable: [(name: String, url: URL)] = []
        for url in mounted {
            let values = try? url.resourceValues(forKeys: [.volumeNameKey, .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsLocalKey])
            let name = values?.volumeName ?? url.lastPathComponent
            let item = menuItem(name, #selector(goToPlace(_:)))
            item.representedObject = url
            item.toolTip = url.path
            menu.addItem(item)

            let removable = values?.volumeIsEjectable == true || values?.volumeIsRemovable == true
            let network = values?.volumeIsLocal == false
            if url.path != "/" && (removable || network) {
                ejectable.append((name, url))
            }
        }

        if !ejectable.isEmpty {
            menu.addItem(NSMenuItem.separator())
            for entry in ejectable {
                let item = menuItem(trf("Eject “%@”", entry.name), #selector(ejectVolume(_:)))
                item.representedObject = entry.url
                menu.addItem(item)
            }
        }
    }

    @objc func ejectVolume(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        // A pane still showing the volume would keep it busy, so move those panes away first.
        let home = FileManager.default.homeDirectoryForCurrentUser
        let prefix = url.path.hasSuffix("/") ? url.path : url.path + "/"
        for pane in panes {
            let path = pane.currentURL.path
            if path == url.path || path.hasPrefix(prefix) {
                pane.navigate(to: home)
            }
        }
        do {
            try NSWorkspace.shared.unmountAndEjectDevice(at: url)
        } catch {
            showErrors([error.localizedDescription])
        }
    }

    /// Read by the sidebar.
    var favoritePaths: [String] {
        return favorites
    }

    @objc func addFavorite(_ sender: Any?) {
        guard let path = activePane?.currentURL.path else { return }
        addFavorite(path: path)
    }

    func addFavorite(path: String) {
        var list = favorites
        if !list.contains(path) {
            list.append(path)
            favorites = list
        }
        sidebar.reload()
    }

    @objc func removeFavorite(_ sender: Any?) {
        guard let path = activePane?.currentURL.path else { return }
        removeFavorite(path: path)
    }

    /// Moves a favorite to a new position. `to` is the gap index before the move.
    func moveFavorite(from: Int, to: Int) {
        var list = favorites
        guard from >= 0, from < list.count else { return }
        let item = list.remove(at: from)
        var target = from < to ? to - 1 : to
        target = max(0, min(target, list.count))
        list.insert(item, at: target)
        favorites = list
        sidebar.reload()
    }

    /// Adds folders as favorites starting at `index`; ones already in the list are skipped.
    func insertFavorites(_ paths: [String], at index: Int) {
        var list = favorites
        var position = max(0, min(index, list.count))
        for path in paths where !list.contains(path) {
            list.insert(path, at: position)
            position += 1
        }
        favorites = list
        sidebar.reload()
    }

    func removeFavorite(path: String) {
        favorites = favorites.filter { $0 != path }
        sidebar.reload()
    }

    // MARK: - Sidebar

    func showInActivePane(_ url: URL) {
        let pane = activePane ?? panes[0]
        pane.navigate(to: url)
        pane.focus()
    }

    /// Moves or copies files on behalf of the sidebar, with the same progress and undo as a pane.
    func transfer(_ urls: [URL], to folder: URL, move: Bool) {
        let pane = activePane ?? panes[0]
        pane.transfer(urls, to: folder, move: move)
    }

    @objc func volumesChanged(_ notification: Notification) {
        DispatchQueue.main.async { self.sidebar.reload() }
    }

    /// Undoes manual resizing: column widths and order, sort order, sidebar width and pane sizes.
    /// The chosen layout, link mode and favorites are left alone.
    @objc func resetSizes(_ sender: Any?) {
        for pane in panes { pane.resetColumns() }
        sidebarWidth = 215
        defaults.set(Double(sidebarWidth), forKey: "sidebarWidth")
        if !sidebarHidden {
            mainSplit.setPosition(sidebarWidth, ofDividerAt: 0)
        }
        equalizePanes()
    }

    @objc func toggleSidebar(_ sender: Any?) {
        sidebarWidthReady = false
        sidebarHidden.toggle()
        defaults.set(sidebarHidden, forKey: "sidebarHidden")
        sidebarMinWidth?.isActive = !sidebarHidden
        sidebar.view.isHidden = sidebarHidden
        mainSplit.adjustSubviews()
        sidebarItem?.state = sidebarHidden ? .off : .on
        sidebarButton?.state = sidebarHidden ? .off : .on
        DispatchQueue.main.async {
            if !self.sidebarHidden {
                self.mainSplit.setPosition(self.sidebarWidth, ofDividerAt: 0)
            }
            self.sidebarWidthReady = true
            self.equalizePanes()
        }
    }

    // MARK: - Menu actions (forwarded to the active pane)

    @objc func newFolder(_ sender: Any?) { activePane?.newFolder(nil) }
    @objc func openSelection(_ sender: Any?) { activePane?.openSelection(nil) }
    @objc func renameSelection(_ sender: Any?) { activePane?.renameSelection(nil) }
    @objc func revealSelection(_ sender: Any?) { activePane?.revealSelection(nil) }
    @objc func copyPath(_ sender: Any?) { activePane?.copyPath(nil) }
    @objc func trashSelection(_ sender: Any?) { activePane?.trashSelection(nil) }
    @objc func goBack(_ sender: Any?) { activePane?.goBack(nil) }
    @objc func goUp(_ sender: Any?) { activePane?.goUp(nil) }
    @objc func quickLook(_ sender: Any?) { activePane?.toggleQuickLook() }
    @objc func newFile(_ sender: Any?) { activePane?.newFile(nil) }
    @objc func showInfoForSelection(_ sender: Any?) { activePane?.showInfo(nil) }
    @objc func compressSelection(_ sender: Any?) { activePane?.compressSelection(nil) }
    @objc func extractSelection(_ sender: Any?) { activePane?.extractSelection(nil) }

    @objc func goToFolder(_ sender: Any?) {
        guard let pane = activePane else { return }
        guard let typed = promptText(title: tr("Go to Folder"), initial: pane.currentURL.path), !typed.isEmpty else { return }
        let expanded = (typed as NSString).expandingTildeInPath
        pane.navigate(to: URL(fileURLWithPath: expanded))
        pane.focus()
    }

    // MARK: - Get Info

    /// Shows a file's or folder's details. A folder's size is added up in the background first.
    func showInfo(for url: URL) {
        let item = FileItem(url: url)
        if !item.isFolder {
            presentInfo(url: url, item: item, size: item.size)
            return
        }
        let token = beginActivity(tr("Calculating size…"))
        DispatchQueue.global(qos: .userInitiated).async {
            let size = FileOps.folderSize(url, token: token)
            DispatchQueue.main.async {
                self.endActivity(token)
                self.presentInfo(url: url, item: item, size: size)
            }
        }
    }

    private func permissionText(_ mode: Int) -> String {
        let symbols = ["r", "w", "x"]
        var text = ""
        for shift in stride(from: 8, through: 0, by: -1) {
            let bit = (mode >> shift) & 1
            text += bit == 1 ? symbols[(8 - shift) % 3] : "-"
        }
        return text
    }

    private func presentInfo(url: URL, item: FileItem, size: Int64) {
        let attributes = (try? FileManager.default.attributesOfItem(atPath: url.path)) ?? [:]
        let dates = DateFormatter()
        dates.dateStyle = .medium
        dates.timeStyle = .short
        let numbers = NumberFormatter()
        numbers.numberStyle = .decimal

        var created = "—"
        if let date = attributes[.creationDate] as? Date { created = dates.string(from: date) }
        var modified = "—"
        if let date = attributes[.modificationDate] as? Date { modified = dates.string(from: date) }
        let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
        let owner = (attributes[.ownerAccountName] as? String) ?? "—"
        let sizeText = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        let exact = numbers.string(from: NSNumber(value: size)) ?? "\(size)"

        var lines: [String] = []
        lines.append(tr("Kind") + ": " + item.kind)
        lines.append(tr("Size") + ": " + trf("%@ (%@ bytes)", sizeText, exact))
        lines.append(tr("Where") + ": " + url.deletingLastPathComponent().path)
        lines.append(tr("Created") + ": " + created)
        lines.append(tr("Modified") + ": " + modified)
        lines.append(tr("Permissions") + ": " + permissionText(mode))
        lines.append(tr("Owner") + ": " + owner)

        let alert = NSAlert()
        alert.messageText = url.lastPathComponent
        alert.informativeText = lines.joined(separator: "\n")
        alert.icon = NSWorkspace.shared.icon(forFile: url.path)
        alert.addButton(withTitle: tr("OK"))
        alert.runModal()
    }
    @objc func focusFilter(_ sender: Any?) { activePane?.focusFilter() }
    @objc func refresh(_ sender: Any?) {
        for pane in panes { pane.invalidateSizes() }
        reloadAllPanes()
    }

    @objc func toggleFolderSizes(_ sender: Any?) {
        folderSizes.toggle()
        defaults.set(folderSizes, forKey: "folderSizes")
        folderSizesItem?.state = folderSizes ? .on : .off
        for pane in panes { pane.showFolderSizes = folderSizes }
        rebuildSettingsContent()
    }
    @objc func equalize(_ sender: Any?) { equalizePanes() }

    @objc func goToPlace(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        activePane?.navigate(to: url)
    }

    @objc func setLayout(_ sender: NSMenuItem) {
        applyLayout(sender.tag)
    }

    @objc func setLinkMode(_ sender: NSMenuItem) {
        applyLinkMode(sender.tag)
    }

    @objc func cycleLinkMode(_ sender: Any?) {
        applyLinkMode((linkMode + 1) % 3)
    }

    private func applyLinkMode(_ mode: Int) {
        guard mode >= 0, mode < linkNames.count else { return }
        linkMode = mode
        defaults.set(mode, forKey: "linkMode")
        for item in linkItems { item.state = item.tag == mode ? .on : .off }
        linkControl?.selectedSegment = mode
        updateLinkBadges()
        updateTitle()
    }

    @objc func toggleHidden(_ sender: Any?) {
        showHidden.toggle()
        defaults.set(showHidden, forKey: "showHidden")
        hiddenFilesItem?.state = showHidden ? .on : .off
        hiddenCheckbox?.state = showHidden ? .on : .off
        for pane in panes { pane.showHidden = showHidden }
    }

    // MARK: - Settings

    @objc func showSettings(_ sender: Any?) {
        if settingsWindow == nil {
            let panel = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 420, height: 290),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false)
            panel.isReleasedWhenClosed = false
            panel.center()
            settingsWindow = panel
        }
        rebuildSettingsContent()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    private func rebuildSettingsContent() {
        guard let panel = settingsWindow else { return }
        panel.title = tr("Settings")

        let label = NSTextField(labelWithString: tr("Language"))
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 200, height: 26), pullsDown: false)
        let languages = L10n.Language.allCases
        for language in languages {
            popup.addItem(withTitle: language.displayName)
        }
        if let selected = languages.firstIndex(of: L10n.current) {
            popup.selectItem(at: selected)
        }
        popup.target = self
        popup.action = #selector(languageChanged(_:))

        let note = NSTextField(labelWithString: tr("Changes apply immediately."))
        note.textColor = NSColor.secondaryLabelColor
        note.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)

        let row = NSStackView(views: [label, popup])
        row.orientation = .horizontal
        row.spacing = 10
        let sizes = NSButton(
            checkboxWithTitle: tr("Calculate folder sizes (slower in large folders)"),
            target: self, action: #selector(toggleFolderSizesFromSettings(_:)))
        sizes.state = folderSizes ? .on : .off

        // One switch in System Settings replaces the separate prompts macOS shows for the
        // Desktop, Documents, Downloads, removable disks and network volumes.
        let accessNote = NSTextField(wrappingLabelWithString: tr(
            "macOS asks separately for each protected folder. To stop the prompts, turn on Full Disk Access for QuadPane, then reopen the app."))
        accessNote.textColor = NSColor.secondaryLabelColor
        accessNote.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        accessNote.preferredMaxLayoutWidth = 372
        let accessButton = NSButton(
            title: tr("Open Full Disk Access Settings…"),
            target: self, action: #selector(openFullDiskAccess(_:)))

        let resetButton = NSButton(
            title: tr("Reset Sizes to Defaults"), target: self, action: #selector(resetSizes(_:)))
        resetButton.toolTip = tr("Restores column widths, sort order, sidebar width and pane sizes")

        let column = NSStackView(views: [row, note, sizes, resetButton, accessNote, accessButton])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 10
        column.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 22, right: 24)
        panel.contentView = column
    }

    @objc func openFullDiskAccess(_ sender: Any?) {
        let address = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
        if let url = URL(string: address) {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func toggleFolderSizesFromSettings(_ sender: Any?) {
        // Rebuild after the checkbox has finished sending its action.
        DispatchQueue.main.async { self.toggleFolderSizes(nil) }
    }

    @objc func languageChanged(_ sender: NSPopUpButton) {
        let languages = L10n.Language.allCases
        let index = sender.indexOfSelectedItem
        guard index >= 0, index < languages.count else { return }
        L10n.setLanguage(languages[index])
        // Rebuild after the popup has finished sending its action.
        DispatchQueue.main.async { self.applyLanguage() }
    }

    /// Rebuilds everything that shows text so a language change takes effect without a restart.
    private func applyLanguage() {
        buildMenu()
        window.contentView = buildContent()
        for pane in panes { pane.applyLanguage() }
        sidebar.reload()
        updateLinkBadges()
        updateTitle()
        rebuildSettingsContent()
    }
}
