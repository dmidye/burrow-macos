import AppKit

private extension NSToolbarItem.Identifier {
    static let back = NSToolbarItem.Identifier("back")
    static let forward = NSToolbarItem.Identifier("forward")
    static let up = NSToolbarItem.Identifier("up")
    static let path = NSToolbarItem.Identifier("path")
    static let filter = NSToolbarItem.Identifier("filter")
}

/// One browser window (or tab): toolbar with back/forward/up, a typeable path and a filter;
/// sidebar on the left, file list on the right.
final class BrowserWindowController: NSWindowController, NSWindowDelegate {
    let sidebar = SidebarController()
    let fileList = FileListController()
    private let split = NSSplitViewController()
    private let pathField = NSTextField()
    private let filterField = NSSearchField()

    private(set) var current: URL
    private var backStack: [URL] = []
    private var forwardStack: [URL] = []
    /// Still showing the folder it opened with. Reveal requests reuse such a window.
    private(set) var isPristine = true

    private static var didAutosaveFrame = false

    init(url: URL, select: [URL] = []) {
        current = url.standardizedFileURL
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 680),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.delegate = self
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        window.tabbingIdentifier = "BurrowBrowser"
        window.isRestorable = false
        window.minSize = NSSize(width: 620, height: 360)

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 150
        sidebarItem.maximumThickness = 340
        sidebarItem.canCollapse = true
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(NSSplitViewItem(viewController: fileList))
        split.splitView.autosaveName = "BurrowSplit"
        window.contentViewController = split
        window.setContentSize(NSSize(width: 1100, height: 680))
        if !Self.didAutosaveFrame {
            Self.didAutosaveFrame = true
            window.setFrameAutosaveName("BurrowWindow")
            if window.frame.origin == .zero { window.center() }
        }

        let toolbar = NSToolbar(identifier: "BurrowToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar

        fileList.host = self
        sidebar.onSelect = { [weak self] url in self?.navigate(to: url, select: []) }
        sidebar.onOpenInNewTab = { [weak self] url in self?.openInNewTab(url) }

        pathField.delegate = self
        pathField.target = self
        pathField.action = #selector(pathEntered(_:))
        filterField.delegate = self
        filterField.placeholderString = "Filter"
        filterField.target = self
        filterField.action = #selector(filterChanged(_:))

        show(current, select: select)
        isPristine = true
        window.initialFirstResponder = fileList.tableView
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Navigation

    func navigate(to url: URL, select: [URL]) {
        let url = url.standardizedFileURL
        guard url.isExistingFolder else { return NSSound.beep() }
        if !url.isSameFile(as: current) {
            backStack.append(current)
            forwardStack.removeAll()
        }
        show(url, select: select)
    }

    private func show(_ url: URL, select: [URL]) {
        current = url
        isPristine = false
        clearFilter()
        fileList.load(url, select: select)
        sidebar.highlight(url)
        window?.title = FileManager.default.displayName(atPath: url.path)
        pathField.stringValue = url.displayPath
        Settings.lastFolder = url
        window?.toolbar?.validateVisibleItems()
        if window?.firstResponder !== pathField.currentEditor() {
            window?.makeFirstResponder(fileList.tableView)
        }
    }

    func goUp() {
        let parent = current.parentFolder
        guard parent.path != current.path else { return NSSound.beep() }
        navigate(to: parent, select: [current])
    }

    @objc func goBack(_ sender: Any?) {
        while let previous = backStack.popLast() {
            guard previous.isExistingFolder else { continue }
            forwardStack.append(current)
            return show(previous, select: [])
        }
        NSSound.beep()
    }

    @objc func goForward(_ sender: Any?) {
        while let next = forwardStack.popLast() {
            guard next.isExistingFolder else { continue }
            backStack.append(current)
            return show(next, select: [])
        }
        NSSound.beep()
    }

    @objc func goUpAction(_ sender: Any?) { goUp() }

    @objc func goHome(_ sender: Any?) {
        navigate(to: FileManager.default.homeDirectoryForCurrentUser, select: [])
    }

    @objc func goToFavorite(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { navigate(to: url, select: []) }
    }

    @objc func focusPath(_ sender: Any?) { focusPathField(typing: nil) }

    @objc func focusFilter(_ sender: Any?) { window?.makeFirstResponder(filterField) }

    @objc func newTab(_ sender: Any?) { openInNewTab(current) }

    override func newWindowForTab(_ sender: Any?) { openInNewTab(current) }

    // MARK: Path field

    @objc private func pathEntered(_ sender: Any?) {
        let text = pathField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        var path = (text as NSString).expandingTildeInPath
        if !path.hasPrefix("/") { path = current.appendingPathComponent(path).path }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        if url.isExistingFolder {
            navigate(to: url, select: [])
        } else if FileOps.exists(url) {
            navigate(to: url.parentFolder, select: [url])
        } else {
            NSSound.beep()
            return
        }
        window?.makeFirstResponder(fileList.tableView)
    }

    /// Tab in the path field completes the folder name, like a shell.
    private func completePath(in textView: NSTextView) {
        let text = textView.string
        let endsWithSlash = text.hasSuffix("/") || text == "~"
        var absolute = (text as NSString).expandingTildeInPath
        if !absolute.hasPrefix("/") { absolute = (current.path as NSString).appendingPathComponent(absolute) }
        let parent = endsWithSlash ? absolute : (absolute as NSString).deletingLastPathComponent
        let partial = endsWithSlash ? "" : (absolute as NSString).lastPathComponent
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: parent)) ?? [])
            .filter { name in
                (partial.hasPrefix(".") || !name.hasPrefix("."))
                    && name.lowercased().hasPrefix(partial.lowercased())
                    && URL(fileURLWithPath: parent).appendingPathComponent(name).isExistingFolder
            }
            .sorted()
        guard let first = names.first else { return NSSound.beep() }
        var common = first
        for name in names.dropFirst() {
            while !name.lowercased().hasPrefix(common.lowercased()) { common.removeLast() }
        }
        guard names.count == 1 || common.count > partial.count else { return NSSound.beep() }
        var shown = URL(fileURLWithPath: (parent as NSString).appendingPathComponent(common)).displayPath
        if names.count == 1 && !shown.hasSuffix("/") { shown += "/" }
        textView.string = shown
        textView.setSelectedRange(NSRange(location: (shown as NSString).length, length: 0))
    }

    // MARK: Filter

    @objc private func filterChanged(_ sender: Any?) {
        fileList.filterText = filterField.stringValue
    }

    func setFilter(_ text: String) {
        filterField.stringValue = text
        fileList.filterText = text
    }

    func clearFilter() {
        filterField.stringValue = ""
        fileList.filterText = ""
    }

    // MARK: Window

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { FileOps.undoManager }

    func windowWillClose(_ notification: Notification) {
        AppDelegate.shared.controllerClosed(self)
    }
}

// MARK: - FileListHost

extension BrowserWindowController: FileListHost {
    func openInNewTab(_ url: URL) {
        AppDelegate.shared.openTab(at: url, nextTo: window)
    }

    func focusPathField(typing text: String?) {
        guard let window, window.makeFirstResponder(pathField), let editor = pathField.currentEditor() else { return }
        if let text {
            editor.string = text
            editor.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        } else {
            editor.selectAll(nil)
        }
    }

    func folderVanished() {
        var url = current
        while !url.isExistingFolder && url.path != "/" { url = url.parentFolder }
        navigate(to: url, select: [])
    }
}

// MARK: - Text fields (path + filter)

extension BrowserWindowController: NSTextFieldDelegate, NSSearchFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
        if (notification.object as? NSSearchField) === filterField { filterChanged(nil) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if control === pathField {
            switch selector {
            case #selector(NSResponder.insertTab(_:)):
                completePath(in: textView)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                pathField.stringValue = current.displayPath
                window?.makeFirstResponder(fileList.tableView)
                return true
            default:
                return false
            }
        }
        if control === filterField {
            switch selector {
            case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertNewline(_:)):
                window?.makeFirstResponder(fileList.tableView)
                fileList.selectFirstRowIfNone()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                clearFilter()
                window?.makeFirstResponder(fileList.tableView)
                return true
            default:
                return false
            }
        }
        return false
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        // Leaving the path field without pressing Return puts the real path back.
        let movement = notification.userInfo?["NSTextMovement"] as? Int
        if (notification.object as? NSTextField) === pathField, movement != NSTextMovement.return.rawValue {
            pathField.stringValue = current.displayPath
        }
    }
}

// MARK: - Toolbar

extension BrowserWindowController: NSToolbarDelegate, NSToolbarItemValidation {
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .back, .forward, .up, .path, .filter]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.flexibleSpace, .space]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case .back: return button(id, "chevron.left", "Back", #selector(goBack(_:)))
        case .forward: return button(id, "chevron.right", "Forward", #selector(goForward(_:)))
        case .up: return button(id, "arrow.up", "Enclosing Folder", #selector(goUpAction(_:)))
        case .filter:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Filter"
            filterField.translatesAutoresizingMaskIntoConstraints = false
            filterField.widthAnchor.constraint(equalToConstant: 180).isActive = true
            item.view = filterField
            item.visibilityPriority = .high
            return item
        case .path:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Path"
            pathField.placeholderString = "Type a path. Tab completes."
            pathField.bezelStyle = .roundedBezel
            pathField.usesSingleLineMode = true
            // Long paths lose their start, not the folder you're in. Editing still scrolls.
            pathField.cell?.isScrollable = false
            pathField.cell?.wraps = false
            pathField.lineBreakMode = .byTruncatingHead
            // A min/max width range makes the toolbar treat the path box as flexible.
            pathField.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                pathField.widthAnchor.constraint(greaterThanOrEqualToConstant: 220),
                pathField.widthAnchor.constraint(lessThanOrEqualToConstant: 1600),
            ])
            item.view = pathField
            item.visibilityPriority = .high
            return item
        default:
            return nil
        }
    }

    private func button(_ id: NSToolbarItem.Identifier, _ symbol: String, _ label: String, _ action: Selector) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = label
        item.toolTip = label
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.isBordered = true
        item.target = self
        item.action = action
        return item
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        switch item.itemIdentifier {
        case .back: return !backStack.isEmpty
        case .forward: return !forwardStack.isEmpty
        case .up: return current.path != "/"
        default: return true
        }
    }
}
