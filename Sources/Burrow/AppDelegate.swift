import AppKit
import UniformTypeIdentifiers

private func fourCC(_ s: String) -> FourCharCode {
    s.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) }
}

private func functionKey(_ code: Int) -> String {
    String(Character(UnicodeScalar(UInt32(code))!))
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {
    static var shared: AppDelegate { NSApp.delegate as! AppDelegate }

    private var controllers: [BrowserWindowController] = []
    private var keyMonitor: Any?
    private let goMenu = NSMenu(title: "Go")
    private let favoritesStart = 1000
    private var bundleID: String { Bundle.main.bundleIdentifier ?? "com.dmidye.burrow" }

    // MARK: Launch

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = buildMainMenu()
        // "Show in Finder" from other apps arrives as Finder's reveal event when Burrow is the default file viewer.
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleReveal(_:withReplyEvent:)),
            forEventClass: fourCC("misc"), andEventID: fourCC("mvis"))
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Cmd+Shift+. (Finder's shortcut) toggles hidden files, whatever has focus.
            let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
            if mods == [.command, .shift] && event.keyCode == 47 {
                Settings.showHidden.toggle()
                return nil
            }
            return event
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.main.async { [self] in
            if controllers.isEmpty { newWindow(at: DevHooks.startFolder ?? startFolder()) }
            NSApp.activate(ignoringOtherApps: true)
            DevHooks.afterLaunch(controllers.first)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { newWindow(at: startFolder()) }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        DevHooks.log("open: " + urls.map(\.path).joined(separator: ", "))
        for url in urls {
            if url.isExistingFolder && !isPackage(url) {
                openLocation(url, select: [])
            } else {
                openLocation(url.parentFolder, select: [url])
            }
        }
    }

    @objc private func handleReveal(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        guard let direct = event.paramDescriptor(forKeyword: fourCC("----")) else { return }
        var urls: [URL] = []
        if direct.descriptorType == fourCC("list") {
            if direct.numberOfItems > 0 {
                for i in 1...direct.numberOfItems {
                    if let url = direct.atIndex(i)?.fileURLValue { urls.append(url) }
                }
            }
        } else if let url = direct.fileURLValue {
            urls.append(url)
        }
        DevHooks.log("reveal: " + urls.map(\.path).joined(separator: ", "))
        reveal(urls)
    }

    /// Opens each item's folder with the item selected.
    func reveal(_ urls: [URL]) {
        let groups = Dictionary(grouping: urls.map(\.standardizedFileURL)) { $0.parentFolder.path }
        for (parent, items) in groups.sorted(by: { $0.key < $1.key }) {
            openLocation(URL(fileURLWithPath: parent, isDirectory: true), select: items)
        }
    }

    private func isPackage(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage ?? false
    }

    private func startFolder() -> URL {
        if let last = Settings.lastFolder, last.isExistingFolder { return last }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    // MARK: Windows and tabs

    private var frontController: BrowserWindowController? {
        ((NSApp.keyWindow ?? NSApp.mainWindow)?.windowController as? BrowserWindowController) ?? controllers.last
    }

    @discardableResult
    func newWindow(at url: URL, select: [URL] = []) -> BrowserWindowController {
        let controller = BrowserWindowController(url: url, select: select)
        if let front = frontController?.window, let window = controller.window {
            let f = front.frame
            window.setFrame(NSRect(x: f.minX + 26, y: f.minY - 26, width: f.width, height: f.height), display: false)
        }
        controllers.append(controller)
        controller.showWindow(nil)
        return controller
    }

    func openTab(at url: URL, select: [URL] = [], nextTo window: NSWindow?) {
        guard let window else {
            newWindow(at: url, select: select)
            return
        }
        let controller = BrowserWindowController(url: url, select: select)
        controllers.append(controller)
        guard let tab = controller.window else { return }
        window.addTabbedWindow(tab, ordered: .above)
        tab.makeKeyAndOrderFront(nil)
    }

    /// Reuses the untouched startup window, otherwise opens a new tab.
    private func openLocation(_ folder: URL, select: [URL]) {
        if controllers.count == 1, let only = controllers.first, only.isPristine {
            only.navigate(to: folder, select: select)
            only.showWindow(nil)
        } else if let front = frontController, front.window?.isVisible == true {
            openTab(at: folder, select: select, nextTo: front.window)
        } else {
            newWindow(at: folder, select: select)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func controllerClosed(_ controller: BrowserWindowController) {
        DispatchQueue.main.async { self.controllers.removeAll { $0 === controller } }
    }

    @objc func newWindowAction(_ sender: Any?) {
        newWindow(at: frontController?.current ?? startFolder())
    }

    // MARK: Settings actions

    @objc func toggleHiddenFiles(_ sender: Any?) {
        Settings.showHidden.toggle()
    }

    private var isDefaultFileViewer: Bool {
        (CFPreferencesCopyAppValue("NSFileViewer" as CFString, kCFPreferencesAnyApplication) as? String) == bundleID
    }

    /// Makes "Show in Finder" in other apps (and opening folders) use Burrow, or puts Finder back.
    @objc func toggleDefaultFileViewer(_ sender: Any?) {
        let makeDefault = !isDefaultFileViewer
        let appURL = Bundle.main.bundleURL
        if makeDefault && !appURL.path.hasPrefix("/Applications/") {
            FileOps.showErrors(["Move Burrow.app into /Applications first."], title: "Burrow isn't installed yet.",
                               window: NSApp.keyWindow)
            return
        }
        CFPreferencesSetAppValue("NSFileViewer" as CFString, makeDefault ? bundleID as CFString : nil,
                                 kCFPreferencesAnyApplication)
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        let folderApp = makeDefault ? appURL : NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder")
        if let folderApp {
            NSWorkspace.shared.setDefaultApplication(at: folderApp, toOpen: .folder) { error in
                guard let error else { return }
                DispatchQueue.main.async {
                    FileOps.showErrors([error.localizedDescription], title: "Couldn't change the app for folders.",
                                       window: NSApp.keyWindow)
                }
            }
        }
        let alert = NSAlert()
        alert.messageText = makeDefault ? "Burrow is now your file viewer." : "Finder is your file viewer again."
        alert.informativeText = makeDefault
            ? "\"Show in Finder\" in most apps now opens Burrow, and so do folders opened from other apps. The desktop, the Trash and Open/Save dialogs still belong to Finder. Apps that are already open may need a restart."
            : "\"Show in Finder\" and opening folders go to Finder again."
        alert.runModal()
    }

    @objc func showShortcuts(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = "Burrow keyboard shortcuts"
        alert.informativeText = """
        Return - open        F2 - rename
        Space - Quick Look   Backspace or Left - up a folder
        Right - into folder  Cmd+[ / Cmd+] - back / forward
        Cmd+L or type / or ~ - type a path (Tab completes)
        Cmd+F - filter this folder (Esc clears)
        Cmd+C / Cmd+X / Cmd+V - copy / cut / paste files
        Cmd+Opt+C - copy path   Cmd+Z - undo any file change
        Cmd+Backspace or Fn+Delete - move to Trash
        Cmd+Shift+N - new folder   Cmd+Opt+N - new file
        Cmd+Shift+. - show hidden files
        Cmd+T - new tab   Cmd+1...9 - sidebar favorites
        Cmd+Opt+T - open Terminal here
        """
        alert.runModal()
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleHiddenFiles(_:)):
            item.state = Settings.showHidden ? .on : .off
        case #selector(toggleDefaultFileViewer(_:)):
            item.title = isDefaultFileViewer ? "Make Finder the Default File Viewer" : "Make Burrow the Default File Viewer"
        default:
            break
        }
        return true
    }

    // MARK: Go menu favorites (Cmd+1 ... Cmd+9)

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === goMenu else { return }
        while let last = menu.items.last, last.tag >= favoritesStart { menu.removeItem(last) }
        for (i, url) in Settings.favorites.enumerated() {
            let key = i < 9 ? "\(i + 1)" : ""
            let item = NSMenuItem(title: FileManager.default.displayName(atPath: url.path),
                                  action: #selector(BrowserWindowController.goToFavorite(_:)), keyEquivalent: key)
            item.representedObject = url
            item.tag = favoritesStart + i
            menu.addItem(item)
        }
    }
}

// MARK: - Main menu

extension AppDelegate {
    private func item(_ title: String, _ action: Selector?, _ key: String = "",
                      _ mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = mods
        item.target = target
        return item
    }

    /// Works from the keyboard without showing in the menu.
    private func hidden(_ item: NSMenuItem) -> NSMenuItem {
        item.isHidden = true
        item.allowsKeyEquivalentWhenHidden = true
        return item
    }

    private func submenu(_ title: String, _ items: [NSMenuItem], menu: NSMenu? = nil) -> NSMenuItem {
        let m = menu ?? NSMenu(title: title)
        m.title = title
        items.forEach(m.addItem)
        let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        holder.submenu = m
        return holder
    }

    func buildMainMenu() -> NSMenu {
        let main = NSMenu()
        let list = FileListController.self
        let browser = BrowserWindowController.self
        let up = functionKey(NSUpArrowFunctionKey)
        let down = functionKey(NSDownArrowFunctionKey)
        let backspace = "\u{8}"

        let services = NSMenu(title: "Services")
        NSApp.servicesMenu = services
        let servicesItem = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        servicesItem.submenu = services

        main.addItem(submenu("Burrow", [
            item("About Burrow", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""),
            .separator(),
            item("Make Burrow the Default File Viewer", #selector(toggleDefaultFileViewer(_:)), "", target: self),
            .separator(),
            servicesItem,
            .separator(),
            item("Hide Burrow", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:)), ""),
            .separator(),
            item("Quit Burrow", #selector(NSApplication.terminate(_:)), "q"),
        ]))

        main.addItem(submenu("File", [
            item("New Window", #selector(newWindowAction(_:)), "n", target: self),
            item("New Tab", #selector(browser.newTab(_:)), "t"),
            item("New Folder", #selector(list.newFolder(_:)), "n", [.command, .shift]),
            item("New File", #selector(list.newFile(_:)), "n", [.command, .option]),
            .separator(),
            item("Open", #selector(list.openSelection(_:)), "o"),
            hidden(item("Open", #selector(list.openSelection(_:)), down)),
            item("Open in New Tab", #selector(list.openInNewTab(_:)), ""),
            item("Quick Look (Space)", #selector(list.quickLook(_:)), ""),
            .separator(),
            item("Rename", #selector(list.renameSelection(_:)), functionKey(NSF2FunctionKey), []),
            item("Duplicate", #selector(list.duplicateSelection(_:)), "d"),
            item("Compress", #selector(list.compressSelection(_:)), ""),
            item("Move to Trash", #selector(list.moveToTrash(_:)), backspace),
            .separator(),
            item("Open Terminal Here", #selector(list.openTerminalHere(_:)), "t", [.command, .option]),
            item("Show in Finder", #selector(list.showInFinder(_:)), ""),
            item("Get Info (Finder)", #selector(list.getInfo(_:)), "i"),
            item("Add to Sidebar", #selector(list.addToSidebar(_:)), "t", [.command, .control]),
            .separator(),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
        ]))

        main.addItem(submenu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Move Item Here", #selector(list.moveItemHere(_:)), "v", [.command, .option]),
            item("Copy Path", #selector(list.copyPath(_:)), "c", [.command, .option]),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            item("Filter", #selector(browser.focusFilter(_:)), "f"),
        ]))

        main.addItem(submenu("View", [
            item("Show Hidden Files", #selector(toggleHiddenFiles(_:)), ".", [.command, .shift], target: self),
            item("Refresh", #selector(list.refresh(_:)), "r"),
            .separator(),
            item("Toggle Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control]),
        ]))

        goMenu.delegate = self
        main.addItem(submenu("Go", [
            item("Back", #selector(browser.goBack(_:)), "["),
            item("Forward", #selector(browser.goForward(_:)), "]"),
            item("Enclosing Folder", #selector(browser.goUpAction(_:)), up),
            item("Go to Path...", #selector(browser.focusPath(_:)), "l"),
            hidden(item("Go to Path...", #selector(browser.focusPath(_:)), "g", [.command, .shift])),
            .separator(),
            item("Home", #selector(browser.goHome(_:)), "h", [.command, .shift]),
            .separator(),
        ], menu: goMenu))

        let windowMenu = NSMenu(title: "Window")
        NSApp.windowsMenu = windowMenu
        main.addItem(submenu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:)), ""),
            .separator(),
            item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)), ""),
        ], menu: windowMenu))

        let helpMenu = NSMenu(title: "Help")
        NSApp.helpMenu = helpMenu
        main.addItem(submenu("Help", [
            item("Keyboard Shortcuts", #selector(showShortcuts(_:)), "/", [.command, .shift], target: self),
        ], menu: helpMenu))
        return main
    }
}
