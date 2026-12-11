import AppKit
import Quartz

/// What the file list needs from its window.
protocol FileListHost: AnyObject {
    func navigate(to url: URL, select: [URL])
    func goUp()
    func openInNewTab(_ url: URL)
    func focusPathField(typing text: String?)
    func clearFilter()
    func folderVanished()
}

/// The file list: a sortable table of one folder, plus a status bar.
final class FileListController: NSViewController {
    weak var host: FileListHost?
    let tableView = FileTableView()
    let contextMenu = NSMenu()

    private(set) var folder: URL?
    private(set) var allItems: [FileItem] = []
    private(set) var items: [FileItem] = []
    var filterText = "" {
        didSet { if filterText != oldValue { apply(allItems, select: selectedURLs) } }
    }

    private let scrollView = NSScrollView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let busyLabel = NSTextField(labelWithString: "")
    private let spaceLabel = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let watcher = DirectoryWatcher()
    private var loadGeneration = 0
    private(set) var loadError: String?
    private var sizeToken: CancelToken?
    /// Row to select after the selected items disappear (e.g. after Move to Trash).
    var rowToSelectAfterReload: Int?

    final class Renaming {
        let url: URL
        let field: NSTextField
        var cancelled = false
        init(url: URL, field: NSTextField) { self.url = url; self.field = field }
    }
    var renaming: Renaming?

    // MARK: View

    override func loadView() {
        let root = NSView()
        configureTable()
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true

        messageLabel.alignment = .center
        messageLabel.textColor = .tertiaryLabelColor
        messageLabel.font = .systemFont(ofSize: 13)
        messageLabel.isHidden = true

        let bar = NSView()
        let line = NSBox()
        line.boxType = .separator
        for label in [statusLabel, busyLabel, spaceLabel] {
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
        }
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        for v in [scrollView, messageLabel, bar, line, statusLabel, busyLabel, spaceLabel, spinner] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        root.addSubview(scrollView)
        root.addSubview(messageLabel)
        root.addSubview(bar)
        bar.addSubview(line)
        bar.addSubview(statusLabel)
        bar.addSubview(spinner)
        bar.addSubview(busyLabel)
        bar.addSubview(spaceLabel)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: root.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bar.topAnchor),

            messageLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            messageLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            messageLabel.widthAnchor.constraint(lessThanOrEqualTo: scrollView.widthAnchor, constant: -60),

            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            bar.heightAnchor.constraint(equalToConstant: 24),

            line.topAnchor.constraint(equalTo: bar.topAnchor),
            line.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: bar.trailingAnchor),

            statusLabel.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 12),
            statusLabel.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            spinner.leadingAnchor.constraint(greaterThanOrEqualTo: statusLabel.trailingAnchor, constant: 12),
            spinner.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            busyLabel.leadingAnchor.constraint(equalTo: spinner.trailingAnchor, constant: 6),
            busyLabel.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            spaceLabel.leadingAnchor.constraint(equalTo: busyLabel.trailingAnchor, constant: 12),
            spaceLabel.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -12),
            spaceLabel.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
        ])
        view = root
    }

    private func configureTable() {
        tableView.style = .inset
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.allowsMultipleSelection = true
        tableView.allowsColumnReordering = true
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.rowHeight = 22
        tableView.focusRingType = .none
        tableView.dataSource = self
        tableView.delegate = self
        tableView.keyHandler = self
        tableView.target = self
        tableView.doubleAction = #selector(doubleClicked(_:))
        contextMenu.delegate = self
        tableView.menu = contextMenu
        tableView.registerForDraggedTypes([.fileURL])
        tableView.setDraggingSourceOperationMask([.copy, .move, .link, .generic], forLocal: false)
        tableView.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        tableView.draggingDestinationFeedbackStyle = .regular

        addColumn(.nameColumn, "Name", width: 340, min: 140, sort: .name, ascending: true)
        addColumn(.sizeColumn, "Size", width: 80, min: 60, sort: .size, ascending: false, alignment: .right)
        addColumn(.modifiedColumn, "Date Modified", width: 180, min: 110, sort: .modified, ascending: false)
        addColumn(.kindColumn, "Kind", width: 150, min: 80, sort: .kind, ascending: true)
        tableView.autosaveName = "BurrowFileColumns"
        tableView.autosaveTableColumns = true
        tableView.sortDescriptors = [NSSortDescriptor(key: Settings.sortKey.rawValue, ascending: Settings.sortAscending)]
    }

    private func addColumn(_ id: NSUserInterfaceItemIdentifier, _ title: String, width: CGFloat, min: CGFloat,
                           sort: SortKey, ascending: Bool, alignment: NSTextAlignment = .left) {
        let column = NSTableColumn(identifier: id)
        column.title = title
        column.width = width
        column.minWidth = min
        column.resizingMask = [.autoresizingMask, .userResizingMask]
        column.sortDescriptorPrototype = NSSortDescriptor(key: sort.rawValue, ascending: ascending)
        column.headerCell.alignment = alignment
        tableView.addTableColumn(column)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        watcher.onChange = { [weak self] in self?.folderChanged() }
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(hiddenSettingChanged), name: .showHiddenChanged, object: nil)
        nc.addObserver(self, selector: #selector(clipboardChanged), name: .clipboardChanged, object: nil)
        nc.addObserver(self, selector: #selector(busyChanged), name: .busyChanged, object: nil)
        nc.addObserver(self, selector: #selector(appBecameActive), name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    // MARK: Loading

    func load(_ url: URL, select: [URL] = []) {
        let isNew = folder.map { !$0.isSameFile(as: url) } ?? true
        folder = url
        if isNew {
            watcher.watch(url)
            if QLPreviewPanel.sharedPreviewPanelExists() { QLPreviewPanel.shared().orderOut(nil) }
        }
        reload(select: select, scroll: true)
    }

    /// Re-reads the folder off the main thread. Keeps the selection unless `select` is given.
    func reload(select: [URL]? = nil, scroll: Bool = false, then: (() -> Void)? = nil) {
        guard let folder else { return }
        loadGeneration += 1
        let generation = loadGeneration
        let keep = select ?? selectedURLs
        let showHidden = Settings.showHidden
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try DirectoryLoader.load(folder, showHidden: showHidden) }
            let space = FileListController.freeSpace(on: folder)
            DispatchQueue.main.async { [weak self] in
                guard let self, generation == self.loadGeneration else { return }
                switch result {
                case .success(let list):
                    self.loadError = nil
                    self.apply(list, select: keep, scroll: scroll)
                case .failure(let error):
                    self.loadError = FileListController.describe(error)
                    self.apply([], select: [])
                }
                self.spaceLabel.stringValue = space
                if scroll && self.tableView.selectedRowIndexes.isEmpty && !self.items.isEmpty {
                    self.tableView.scrollRowToVisible(0)
                }
                then?()
            }
        }
    }

    private func apply(_ list: [FileItem], select: [URL], scroll: Bool = false) {
        allItems = list
        let shown = filterText.isEmpty ? list : list.filter { $0.name.localizedCaseInsensitiveContains(filterText) }
        items = shown.sorted(by: Settings.sortKey, ascending: Settings.sortAscending)
        tableView.reloadData()

        let wanted = Set(select.map { $0.standardizedFileURL.path })
        var rows = IndexSet(items.indices.filter { wanted.contains(items[$0].url.standardizedFileURL.path) })
        if rows.isEmpty, let row = rowToSelectAfterReload, !items.isEmpty {
            rows = [min(row, items.count - 1)]
        }
        rowToSelectAfterReload = nil
        tableView.selectRowIndexes(rows, byExtendingSelection: false)
        if scroll, let first = rows.first { tableView.scrollRowToVisible(first) }
        updateMessage()
        updateStatus()
    }

    private func folderChanged() {
        guard let folder else { return }
        if folder.isExistingFolder { reload() } else { host?.folderVanished() }
    }

    @objc private func hiddenSettingChanged() { reload() }
    @objc private func clipboardChanged() { reloadVisibleRows() }
    @objc private func busyChanged() { updateBusy() }
    @objc private func appBecameActive() {
        if view.window?.isVisible == true, renaming == nil { folderChanged() }
    }

    private func reloadVisibleRows() {
        let visible = tableView.rows(in: tableView.visibleRect)
        guard visible.length > 0 else { return }
        tableView.reloadData(forRowIndexes: IndexSet(integersIn: visible.location..<(visible.location + visible.length)),
                             columnIndexes: IndexSet(integersIn: 0..<tableView.numberOfColumns))
    }

    private static func describe(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoPermissionError {
            return "Burrow isn't allowed to read this folder.\n\nTo fix it, turn on Burrow in System Settings > Privacy & Security > Full Disk Access."
        }
        return ns.localizedDescription
    }

    private static func freeSpace(on url: URL) -> String {
        guard let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let bytes = v.volumeAvailableCapacityForImportantUsage else { return "" }
        return Format.bytes(bytes) + " available"
    }

    // MARK: Selection and status

    var selectedItems: [FileItem] {
        tableView.selectedRowIndexes.compactMap { $0 < items.count ? items[$0] : nil }
    }

    var selectedURLs: [URL] { selectedItems.map(\.url) }

    /// The selection, or the current folder when nothing is selected.
    var targetURLs: [URL] {
        let urls = selectedURLs
        if urls.isEmpty, let folder { return [folder] }
        return urls
    }

    func selectFirstRowIfNone() {
        if tableView.selectedRowIndexes.isEmpty && !items.isEmpty {
            tableView.selectRowIndexes([0], byExtendingSelection: false)
            tableView.scrollRowToVisible(0)
        }
    }

    private func updateMessage() {
        if let loadError {
            messageLabel.stringValue = loadError
        } else if items.isEmpty {
            messageLabel.stringValue = filterText.isEmpty ? "This folder is empty" : "Nothing here matches \"\(filterText)\""
        }
        messageLabel.isHidden = loadError == nil && !items.isEmpty
    }

    func updateStatus() {
        sizeToken?.cancelled = true
        sizeToken = nil
        var text = filterText.isEmpty
            ? Format.count(allItems.count, "item")
            : "\(items.count) of \(Format.count(allItems.count, "item")) match"
        let selected = selectedItems
        if !selected.isEmpty {
            text = "\(selected.count) of \(items.count) selected"
            let fileBytes = selected.compactMap(\.size).reduce(0, +)
            let folders = selected.filter { $0.size == nil }.map(\.url)
            if folders.isEmpty {
                text += ", " + Format.bytes(fileBytes)
            } else {
                measure(folders, plus: fileBytes, prefix: text)
                text += ", measuring..."
            }
        }
        statusLabel.stringValue = text
        updateBusy()
    }

    /// Adds up folder sizes in the background; cancelled when the selection changes.
    private func measure(_ folders: [URL], plus base: Int64, prefix: String) {
        let token = CancelToken()
        sizeToken = token
        DispatchQueue.global(qos: .utility).async {
            var total = base
            for url in folders {
                total += FolderSize.compute(url, token: token)
                if token.cancelled { return }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, !token.cancelled else { return }
                self.statusLabel.stringValue = prefix + ", " + Format.bytes(total)
            }
        }
    }

    private func updateBusy() {
        if let text = Busy.text {
            busyLabel.stringValue = text
            spinner.startAnimation(nil)
        } else {
            busyLabel.stringValue = ""
            spinner.stopAnimation(nil)
        }
    }

    // MARK: Quick Look (the panel asks the responder chain who controls it)

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }

    func toggleQuickLook() {
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible {
            QLPreviewPanel.shared().orderOut(nil)
        } else if !selectedItems.isEmpty {
            QLPreviewPanel.shared().makeKeyAndOrderFront(nil)
        }
    }

    func refreshQuickLook() {
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible {
            QLPreviewPanel.shared().reloadData()
        }
    }
}

// MARK: - Table data

extension FileListController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier, row < items.count else { return nil }
        let item = items[row]
        let dimmed = item.isHidden || Clipboard.cutPaths.contains(item.url.standardizedFileURL.path)
        let cell: NSTableCellView
        switch id {
        case .nameColumn:
            cell = tableView.makeView(withIdentifier: id, owner: self) as? NameCell ?? NameCell(delegate: self)
            cell.imageView?.image = item.icon
            cell.textField?.stringValue = item.name
        case .sizeColumn:
            cell = textCell(id, alignment: .right, digits: true)
            cell.textField?.stringValue = item.size.map(Format.bytes) ?? "--"
        case .modifiedColumn:
            cell = textCell(id, alignment: .left, digits: true)
            cell.textField?.stringValue = item.modified.map { Format.date.string(from: $0) } ?? "--"
        default:
            cell = textCell(id, alignment: .left, digits: false)
            cell.textField?.stringValue = item.kind
        }
        cell.alphaValue = dimmed ? 0.5 : 1
        return cell
    }

    private func textCell(_ id: NSUserInterfaceItemIdentifier, alignment: NSTextAlignment, digits: Bool) -> NSTableCellView {
        tableView.makeView(withIdentifier: id, owner: self) as? TextCell
            ?? TextCell(identifier: id, alignment: alignment, monospacedDigits: digits)
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        tableColumn?.identifier == .nameColumn ? items[row].name : nil
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let d = tableView.sortDescriptors.first, let key = SortKey(rawValue: d.key ?? "") else { return }
        Settings.sortKey = key
        Settings.sortAscending = d.ascending
        apply(allItems, select: selectedURLs, scroll: true)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateStatus()
        refreshQuickLook()
    }
}

// MARK: - Keyboard

extension FileListController: FileTableKeyHandler {
    func fileTable(_ table: FileTableView, handle event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if mods.subtracting(.shift).isEmpty, let ch = event.characters, ch == "/" || ch == "~" {
            host?.focusPathField(typing: ch)
            return true
        }
        guard mods.isEmpty else { return false }
        switch event.keyCode {
        case 36, 76:                       // Return, Enter: open
            openSelection(nil)
        case 49:                           // Space: Quick Look
            toggleQuickLook()
        case 51, 123:                      // Backspace, Left arrow: up a folder
            host?.goUp()
        case 124:                          // Right arrow: into the selected folder
            if selectedItems.count == 1, selectedItems[0].isFolder { openSelection(nil) }
        case 117:                          // Forward delete: Trash
            moveToTrash(nil)
        case 120:                          // F2: rename
            renameSelection(nil)
        case 53:                           // Escape: clear the filter
            guard !filterText.isEmpty else { return false }
            host?.clearFilter()
        default:
            return false
        }
        return true
    }
}

// MARK: - Rename editing

extension FileListController: NSTextFieldDelegate {
    func beginRename(_ url: URL, wholeName: Bool = false) {
        guard let row = items.firstIndex(where: { $0.url.isSameFile(as: url) }) else { return }
        let column = tableView.column(withIdentifier: .nameColumn)
        guard column >= 0 else { return }
        tableView.selectRowIndexes([row], byExtendingSelection: false)
        tableView.scrollRowToVisible(row)
        guard let cell = tableView.view(atColumn: column, row: row, makeIfNecessary: true) as? NSTableCellView,
              let field = cell.textField else { return }
        renaming = Renaming(url: url, field: field)
        field.isEditable = true
        field.drawsBackground = true
        field.backgroundColor = .textBackgroundColor
        guard view.window?.makeFirstResponder(field) == true, let editor = field.currentEditor() else { return }
        let name = items[row].name as NSString
        let keepExtension = !wholeName && !items[row].isFolder && !name.pathExtension.isEmpty
        editor.selectedRange = NSRange(location: 0, length: keepExtension ? (name.deletingPathExtension as NSString).length : name.length)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard let r = renaming, control === r.field else { return false }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            r.cancelled = true
            view.window?.makeFirstResponder(tableView)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let r = renaming, (notification.object as? NSTextField) === r.field else { return }
        renaming = nil
        let newName = r.field.stringValue
        r.field.isEditable = false
        r.field.drawsBackground = false
        r.field.stringValue = r.url.lastPathComponent
        if !r.cancelled, let newURL = FileOps.rename(r.url, to: newName, window: view.window) {
            reload(select: [newURL])
        }
        // Hand the keyboard back to the list, unless the user clicked into another field.
        let field = r.field
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.view.window else { return }
            let responder = window.firstResponder
            let editorDelegate = (responder as? NSTextView)?.delegate as AnyObject?
            if responder == nil || responder === window || responder === field || editorDelegate === field {
                window.makeFirstResponder(self.tableView)
            }
        }
    }
}
