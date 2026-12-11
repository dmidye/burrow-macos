import AppKit

/// Menu and keyboard actions on the file list. The main menu reaches these through the responder chain.
extension FileListController: NSMenuItemValidation, NSMenuDelegate {

    // MARK: Open

    @objc func doubleClicked(_ sender: Any?) {
        guard tableView.clickedRow >= 0 else { return }
        openSelection(sender)
    }

    @objc func openSelection(_ sender: Any?) {
        let selected = selectedItems
        let folders = selected.filter(\.isFolder)
        selected.filter { !$0.isFolder }.forEach(openFile)
        if folders.count == 1 {
            host?.navigate(to: folders[0].url, select: [])
        } else {
            folders.forEach { host?.openInNewTab($0.url) }
        }
    }

    private func openFile(_ item: FileItem) {
        var url = item.url
        if item.isAlias, let target = try? URL(resolvingAliasFileAt: url) {
            url = target
            let isPackage = (try? target.resourceValues(forKeys: [.isPackageKey]))?.isPackage ?? false
            if target.isExistingFolder && !isPackage {
                host?.navigate(to: target, select: [])
                return
            }
        }
        NSWorkspace.shared.open(url)
    }

    @objc func openInNewTab(_ sender: Any?) {
        selectedItems.filter(\.isFolder).forEach { host?.openInNewTab($0.url) }
    }

    @objc func showPackageContents(_ sender: Any?) {
        guard let item = selectedItems.first, item.isPackage else { return }
        host?.navigate(to: item.url, select: [])
    }

    @objc func quickLook(_ sender: Any?) { toggleQuickLook() }

    @objc func openWithApp(_ sender: NSMenuItem) {
        guard let app = sender.representedObject as? URL else { return }
        NSWorkspace.shared.open(selectedURLs, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    @objc func openWithOther(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.prompt = "Open"
        let urls = selectedURLs
        guard let window = view.window else { return }
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let app = panel.url else { return }
            NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    // MARK: Change files

    @objc func renameSelection(_ sender: Any?) {
        guard selectedItems.count == 1 else { return }
        beginRename(selectedItems[0].url)
    }

    @objc func newFolder(_ sender: Any?) {
        guard let folder, let url = FileOps.newFolder(in: folder, window: view.window) else { return }
        reload(select: [url]) { [weak self] in self?.beginRename(url, wholeName: true) }
    }

    @objc func newFile(_ sender: Any?) {
        guard let folder, let url = FileOps.newFile(in: folder, window: view.window) else { return }
        reload(select: [url]) { [weak self] in self?.beginRename(url, wholeName: true) }
    }

    @objc func duplicateSelection(_ sender: Any?) {
        guard let folder, !selectedURLs.isEmpty else { return }
        FileOps.transfer(selectedURLs, into: folder, mode: .copy, window: view.window) { [weak self] new in
            self?.reload(select: new)
        }
    }

    @objc func compressSelection(_ sender: Any?) {
        guard let folder, !selectedURLs.isEmpty else { return }
        FileOps.compress(selectedURLs, in: folder, window: view.window) { [weak self] zip in
            self?.reload(select: [zip])
        }
    }

    @objc func moveToTrash(_ sender: Any?) {
        let urls = selectedURLs
        guard !urls.isEmpty else { return }
        rowToSelectAfterReload = tableView.selectedRowIndexes.first
        FileOps.trash(urls, window: view.window)
        reload()
    }

    // MARK: Clipboard

    @objc func copy(_ sender: Any?) {
        guard !selectedURLs.isEmpty else { return }
        Clipboard.write(selectedURLs, cut: false)
    }

    @objc func cut(_ sender: Any?) {
        guard !selectedURLs.isEmpty else { return }
        Clipboard.write(selectedURLs, cut: true)
    }

    /// Pastes into this folder. After Cut it moves, otherwise it copies.
    @objc func paste(_ sender: Any?) {
        pasteFiles(move: Clipboard.isCut)
    }

    /// Finder's Cmd+Opt+V: move whatever is on the clipboard here.
    @objc func moveItemHere(_ sender: Any?) {
        pasteFiles(move: true)
    }

    private func pasteFiles(move: Bool) {
        guard let folder else { return }
        let urls = Clipboard.fileURLs
        guard !urls.isEmpty else { return NSSound.beep() }
        FileOps.transfer(urls, into: folder, mode: move ? .move : .copy, window: view.window) { [weak self] new in
            if move { Clipboard.clearCut() }
            self?.reload(select: new)
        }
    }

    @objc func copyPath(_ sender: Any?) {
        Clipboard.writePaths(targetURLs)
    }

    // MARK: Elsewhere

    @objc func openTerminalHere(_ sender: Any?) {
        let selectedFolder = selectedItems.count == 1 && selectedItems[0].isFolder ? selectedItems[0].url : nil
        guard let target = selectedFolder ?? folder else { return }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Settings.terminalBundleID)
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return NSSound.beep() }
        NSWorkspace.shared.open([target], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    @objc func showInFinder(_ sender: Any?) {
        let items = targetURLs.map { "POSIX file \(appleScriptString($0.path))" }.joined(separator: ", ")
        runFinderScript("reveal {\(items)}")
    }

    @objc func getInfo(_ sender: Any?) {
        let lines = targetURLs.map { "open information window of (POSIX file \(appleScriptString($0.path)) as alias)" }
        runFinderScript(lines.joined(separator: "\n"))
    }

    private func runFinderScript(_ body: String) {
        let source = "tell application \"Finder\"\n\(body)\nactivate\nend tell"
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error {
            let message = error[NSAppleScript.errorMessage] as? String ?? "Finder didn't respond."
            FileOps.showErrors([message, "Allow Burrow to control Finder in System Settings > Privacy & Security > Automation."],
                               title: "Couldn't talk to Finder.", window: view.window)
        }
    }

    private func appleScriptString(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    @objc func addToSidebar(_ sender: Any?) {
        let selectedFolder = selectedItems.count == 1 && selectedItems[0].isFolder ? selectedItems[0].url : nil
        guard let target = selectedFolder ?? folder else { return }
        Settings.addFavorite(target)
    }

    @objc func refresh(_ sender: Any?) {
        reload()
    }

    // MARK: Menu state

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let selected = selectedItems
        switch item.action {
        case #selector(openSelection(_:)), #selector(quickLook(_:)), #selector(duplicateSelection(_:)),
             #selector(compressSelection(_:)), #selector(moveToTrash(_:)), #selector(copy(_:)), #selector(cut(_:)):
            return !selected.isEmpty
        case #selector(renameSelection(_:)):
            return selected.count == 1
        case #selector(openInNewTab(_:)):
            return selected.contains(where: \.isFolder)
        case #selector(showPackageContents(_:)):
            return selected.count == 1 && selected[0].isPackage
        case #selector(paste(_:)), #selector(moveItemHere(_:)):
            return folder != nil && Clipboard.hasFiles
        case #selector(newFolder(_:)), #selector(newFile(_:)):
            return folder != nil && loadError == nil
        default:
            return true
        }
    }

    // MARK: Right-click menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === contextMenu else { return }
        menu.removeAllItems()
        let selected = selectedItems
        if selected.isEmpty {
            menu.addItem(entry("New Folder", #selector(newFolder(_:))))
            menu.addItem(entry("New File", #selector(newFile(_:))))
            menu.addItem(.separator())
            menu.addItem(entry("Paste", #selector(paste(_:))))
            menu.addItem(.separator())
            menu.addItem(entry("Open Terminal Here", #selector(openTerminalHere(_:))))
            menu.addItem(entry("Copy Path", #selector(copyPath(_:))))
            menu.addItem(entry("Add to Sidebar", #selector(addToSidebar(_:))))
            menu.addItem(entry("Show in Finder", #selector(showInFinder(_:))))
            menu.addItem(.separator())
            let hidden = entry("Show Hidden Files", #selector(AppDelegate.toggleHiddenFiles(_:)))
            hidden.target = nil
            hidden.state = Settings.showHidden ? .on : .off
            menu.addItem(hidden)
            return
        }

        let one = selected.count == 1 ? selected[0] : nil
        menu.addItem(entry("Open", #selector(openSelection(_:))))
        if selected.contains(where: \.isFolder) {
            menu.addItem(entry("Open in New Tab", #selector(openInNewTab(_:))))
        }
        if !selected.contains(where: \.isFolder) {
            let openWith = NSMenuItem(title: "Open With", action: nil, keyEquivalent: "")
            openWith.submenu = openWithMenu(for: selected[0].url)
            menu.addItem(openWith)
        }
        if one?.isPackage == true {
            menu.addItem(entry("Show Package Contents", #selector(showPackageContents(_:))))
        }
        menu.addItem(entry("Quick Look", #selector(quickLook(_:))))
        menu.addItem(.separator())
        if one != nil { menu.addItem(entry("Rename", #selector(renameSelection(_:)))) }
        menu.addItem(entry("Duplicate", #selector(duplicateSelection(_:))))
        menu.addItem(entry("Compress", #selector(compressSelection(_:))))
        menu.addItem(entry("Move to Trash", #selector(moveToTrash(_:))))
        menu.addItem(.separator())
        menu.addItem(entry("Copy", #selector(copy(_:))))
        menu.addItem(entry("Cut", #selector(cut(_:))))
        menu.addItem(entry("Copy Path", #selector(copyPath(_:))))
        menu.addItem(.separator())
        if one?.isFolder == true {
            menu.addItem(entry("Open Terminal Here", #selector(openTerminalHere(_:))))
            menu.addItem(entry("Add to Sidebar", #selector(addToSidebar(_:))))
        }
        menu.addItem(entry("Show in Finder", #selector(showInFinder(_:))))
        menu.addItem(entry("Get Info (Finder)", #selector(getInfo(_:))))
    }

    private func entry(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    private func openWithMenu(for url: URL) -> NSMenu {
        let menu = NSMenu()
        let workspace = NSWorkspace.shared
        let defaultApp = workspace.urlForApplication(toOpen: url)
        var seen = Set<String>()
        func add(_ app: URL, suffix: String = "") {
            guard seen.insert(app.path).inserted else { return }
            let name = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
            let item = NSMenuItem(title: name + suffix, action: #selector(openWithApp(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = app
            let icon = workspace.icon(forFile: app.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            menu.addItem(item)
        }
        if let defaultApp {
            add(defaultApp, suffix: " (default)")
            menu.addItem(.separator())
        }
        let others = workspace.urlsForApplications(toOpen: url)
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        others.forEach { add($0) }
        menu.addItem(.separator())
        menu.addItem(entry("Other...", #selector(openWithOther(_:))))
        return menu
    }
}
