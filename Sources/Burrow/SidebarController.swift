import AppKit

/// Left column: Favorites (editable) and Locations (mounted disks).
final class SidebarController: NSViewController {
    final class Section {
        let title: String
        var entries: [Entry] = []
        init(_ title: String) { self.title = title }
    }

    final class Entry {
        enum Kind { case favorite, volume }
        let url: URL
        let title: String
        let symbol: String
        let kind: Kind
        let ejectable: Bool
        init(url: URL, title: String, symbol: String, kind: Kind, ejectable: Bool = false) {
            self.url = url; self.title = title; self.symbol = symbol; self.kind = kind; self.ejectable = ejectable
        }
    }

    var onSelect: ((URL) -> Void)?
    var onOpenInNewTab: ((URL) -> Void)?

    private let outline = NSOutlineView()
    private let favorites = Section("Favorites")
    private let locations = Section("Locations")
    private var sections: [Section] { [favorites, locations] }
    private var highlighted: URL?
    private var suppressSelection = false

    override func loadView() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .sourceList
        outline.floatsGroupRows = false
        outline.rowSizeStyle = .default
        outline.focusRingType = .none
        outline.dataSource = self
        outline.delegate = self
        outline.registerForDraggedTypes([.fileURL])
        outline.setDraggingSourceOperationMask(.link, forLocal: true)
        outline.setDraggingSourceOperationMask(.link, forLocal: false)
        let menu = NSMenu()
        menu.delegate = self
        outline.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        view = scroll
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        rebuild()
        NotificationCenter.default.addObserver(self, selector: #selector(rebuild), name: .favoritesChanged, object: nil)
        let wnc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            wnc.addObserver(self, selector: #selector(rebuild), name: name, object: nil)
        }
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    @objc private func rebuild() {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        favorites.entries = Settings.favorites.map { url in
            let symbol: String
            switch url.standardizedFileURL.path {
            case home.path: symbol = "house"
            case home.appendingPathComponent("Desktop").path: symbol = "menubar.dock.rectangle"
            case home.appendingPathComponent("Documents").path: symbol = "doc"
            case home.appendingPathComponent("Downloads").path: symbol = "arrow.down.circle"
            case "/Applications": symbol = "square.grid.2x2"
            case let p where p.hasSuffix("com~apple~CloudDocs"): symbol = "icloud"
            default: symbol = "folder"
            }
            return Entry(url: url, title: fm.displayName(atPath: url.path), symbol: symbol, kind: .favorite)
        }

        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsEjectableKey, .volumeIsRemovableKey,
                                      .volumeIsInternalKey, .volumeIsLocalKey, .volumeIsBrowsableKey]
        let volumes = fm.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        locations.entries = volumes.compactMap { url in
            let v = try? url.resourceValues(forKeys: Set(keys))
            if v?.volumeIsBrowsable == false { return nil }
            let ejectable = (v?.volumeIsEjectable ?? false) || (v?.volumeIsRemovable ?? false)
            let symbol = v?.volumeIsLocal == false ? "network" : (v?.volumeIsInternal == false || ejectable ? "externaldrive" : "internaldrive")
            let title = v?.volumeName ?? fm.displayName(atPath: url.path)
            return Entry(url: url, title: title, symbol: symbol, kind: .volume,
                         ejectable: ejectable || v?.volumeIsLocal == false)
        }

        outline.reloadData()
        sections.forEach { outline.expandItem($0) }
        if let highlighted { highlight(highlighted) }
    }

    /// Selects the entry for `url` (or nothing) without navigating.
    func highlight(_ url: URL) {
        highlighted = url
        suppressSelection = true
        defer { suppressSelection = false }
        let entry = sections.flatMap(\.entries).first { $0.url.isSameFile(as: url) }
        let row = entry.map { outline.row(forItem: $0) } ?? -1
        if row >= 0 {
            outline.selectRowIndexes([row], byExtendingSelection: false)
        } else {
            outline.deselectAll(nil)
        }
    }

    private var clickedEntry: Entry? { outline.item(atRow: outline.clickedRow) as? Entry }

    @objc private func openClickedInNewTab(_ sender: Any?) {
        if let entry = clickedEntry { onOpenInNewTab?(entry.url) }
    }

    @objc private func removeClicked(_ sender: Any?) {
        if let entry = clickedEntry { Settings.removeFavorite(entry.url) }
    }

    @objc private func ejectClicked(_ sender: Any?) {
        guard let entry = clickedEntry else { return }
        let window = view.window
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: entry.url)
            } catch {
                DispatchQueue.main.async {
                    FileOps.showErrors([error.localizedDescription], title: "Couldn't eject \"\(entry.title)\".", window: window)
                }
            }
        }
    }
}

extension SidebarController: NSOutlineViewDataSource, NSOutlineViewDelegate {
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if item == nil { return sections.count }
        return (item as? Section)?.entries.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if item == nil { return sections[index] }
        return (item as! Section).entries[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { item is Section }
    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { item is Section }
    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { item is Entry }
    func outlineView(_ outlineView: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool { false }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        if let section = item as? Section {
            let id = NSUserInterfaceItemIdentifier("header")
            let cell = outlineView.makeView(withIdentifier: id, owner: self) as? NSTableCellView ?? makeCell(id, withIcon: false)
            cell.textField?.stringValue = section.title
            cell.textField?.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
            cell.textField?.textColor = .secondaryLabelColor
            return cell
        }
        guard let entry = item as? Entry else { return nil }
        let id = NSUserInterfaceItemIdentifier("entry")
        let cell = outlineView.makeView(withIdentifier: id, owner: self) as? NSTableCellView ?? makeCell(id, withIcon: true)
        cell.textField?.stringValue = entry.title
        cell.imageView?.image = NSImage(systemSymbolName: entry.symbol, accessibilityDescription: nil)
        cell.imageView?.contentTintColor = .controlAccentColor
        return cell
    }

    private func makeCell(_ id: NSUserInterfaceItemIdentifier, withIcon: Bool) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = id
        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        cell.textField = label
        var constraints = [
            label.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ]
        if withIcon {
            let icon = NSImageView()
            icon.symbolConfiguration = .init(pointSize: 14, weight: .regular)
            icon.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(icon)
            cell.imageView = icon
            constraints += [
                icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 18),
                label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            ]
        } else {
            constraints.append(label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2))
        }
        NSLayoutConstraint.activate(constraints)
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !suppressSelection, let entry = outline.item(atRow: outline.selectedRow) as? Entry else { return }
        onSelect?(entry.url)
    }

    // MARK: Drag and drop

    /// Favorites can be dragged to reorder them (or into Terminal for the path). Never moves the folder.
    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let entry = item as? Entry, entry.kind == .favorite else { return nil }
        return entry.url as NSURL
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?,
                     proposedChildIndex index: Int) -> NSDragOperation {
        let urls = DropRules.fileURLs(info)
        guard !urls.isEmpty else { return [] }
        // Between favorites: pin folders there.
        if let section = item as? Section, section === favorites, index >= 0 {
            return urls.allSatisfy(\.isExistingFolder) ? .link : []
        }
        // Onto a favorite or disk: copy/move into it.
        if let entry = item as? Entry, index == NSOutlineViewDropOnItemIndex {
            return DropRules.operation(for: urls, into: entry.url, mask: info.draggingSourceOperationMask)
        }
        return []
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        let urls = DropRules.fileURLs(info)
        if let section = item as? Section, section === favorites, index >= 0 {
            var list = Settings.favorites
            var insertAt = index
            for url in urls {
                if let old = list.firstIndex(where: { $0.isSameFile(as: url) }) {
                    list.remove(at: old)
                    if old < insertAt { insertAt -= 1 }
                }
                list.insert(url, at: min(insertAt, list.count))
                insertAt += 1
            }
            Settings.favorites = list
            return true
        }
        guard let entry = item as? Entry else { return false }
        let op = DropRules.operation(for: urls, into: entry.url, mask: info.draggingSourceOperationMask)
        guard !op.isEmpty else { return false }
        FileOps.transfer(urls, into: entry.url, mode: op == .copy ? .copy : .move, window: view.window)
        return true
    }
}

extension SidebarController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let entry = clickedEntry else { return }
        func add(_ title: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        add("Open in New Tab", #selector(openClickedInNewTab(_:)))
        if entry.kind == .favorite { add("Remove from Sidebar", #selector(removeClicked(_:))) }
        if entry.ejectable { add("Eject \"\(entry.title)\"", #selector(ejectClicked(_:))) }
    }
}
