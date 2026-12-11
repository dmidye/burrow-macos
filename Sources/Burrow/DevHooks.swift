import AppKit

/// Developer switches, used to check the app from a script:
///   --folder <path>    open this folder at launch
///   --filter <text>    type into the filter box
///   --select <name>    select an item by name
///   --snapshot <png>   save a picture of the window 1.5 s after launch, then quit
///   --rename <name>    start renaming an item (to check the edit box)
///   --verbose          log open/reveal requests to stderr
///   --dump-menu        print the right-click menu for the selection (after --select)
///   --new-tab          open a second tab
///   --selftest         run the file-operation checks in a temp folder and exit
enum DevHooks {
    static func value(after flag: String) -> String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static let verbose = CommandLine.arguments.contains("--verbose")

    static func log(_ text: String) {
        if verbose { FileHandle.standardError.write((text + "\n").data(using: .utf8)!) }
    }

    static var startFolder: URL? {
        value(after: "--folder").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
    }

    static func afterLaunch(_ controller: BrowserWindowController?) {
        guard let controller else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if let text = value(after: "--filter") { controller.setFilter(text) }
            if let name = value(after: "--select") {
                controller.fileList.reload(select: [controller.current.appendingPathComponent(name)])
            }
            if CommandLine.arguments.contains("--new-tab") { controller.newTab(nil) }
            if CommandLine.arguments.contains("--dump-menu") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    let list = controller.fileList
                    list.menuNeedsUpdate(list.contextMenu)
                    for item in list.contextMenu.items where !item.isSeparatorItem {
                        let sub = item.submenu?.items.filter { !$0.isSeparatorItem }.map(\.title) ?? []
                        print("menu: \(item.title)" + (sub.isEmpty ? "" : " -> " + sub.joined(separator: " | ")))
                    }
                }
            }
            if let name = value(after: "--rename") {
                controller.fileList.beginRename(controller.current.appendingPathComponent(name))
            }
        }
        guard let out = value(after: "--snapshot") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if let window = controller.window, let view = window.contentView?.superview ?? window.contentView,
               let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
            }
            NSApp.terminate(nil)
        }
    }
}

/// File-operation checks that run without any windows.
enum SelfTest {
    static func run() -> Bool {
        _ = NSApplication.shared
        FileOps.alertsEnabled = false
        let undo = FileOps.undoManager
        undo.groupsByEvent = false
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("burrow-selftest-\(UUID().uuidString)")
        try! fm.createDirectory(at: root, withIntermediateDirectories: true)
        var trashed: [URL] = []
        defer {
            try? fm.removeItem(at: root)
            trashed.forEach { try? fm.removeItem(at: $0) }
        }

        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            print(ok ? "ok    \(what)" : "FAIL  \(what)")
            if !ok { failures += 1 }
        }
        func file(_ name: String, in dir: URL) -> URL {
            let url = dir.appendingPathComponent(name)
            try! "x".write(to: url, atomically: true, encoding: .utf8)
            return url
        }
        func folder(_ name: String, in dir: URL) -> URL {
            let url = dir.appendingPathComponent(name)
            try! fm.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        func names(_ dir: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() }
        func group(_ body: () -> Void) {
            undo.beginUndoGrouping()
            body()
            undo.endUndoGrouping()
        }

        // Listing and sorting
        let a = folder("a", in: root)
        let b = folder("b", in: root)
        let f10 = file("file10.txt", in: root)
        _ = file("file2.txt", in: root)
        _ = file(".hidden", in: root)
        try! fm.createSymbolicLink(at: root.appendingPathComponent("linkToA"), withDestinationURL: a)
        let listed = try! DirectoryLoader.load(root, showHidden: false).sorted(by: .name, ascending: true).map(\.name)
        check(listed == ["a", "b", "linkToA", "file2.txt", "file10.txt"],
              "folders first, natural number order, dotfiles hidden, symlinked folder sorts as folder: \(listed)")
        check(try! DirectoryLoader.load(root, showHidden: true).contains { $0.name == ".hidden" }, "dotfiles shown when asked")
        let bySize = try! DirectoryLoader.load(root, showHidden: false).sorted(by: .size, ascending: false).map(\.name)
        check(Array(bySize.prefix(3)) == ["a", "b", "linkToA"], "folders stay on top when sorting by size")

        // Names
        check(FileOps.uniqueURL(for: "file2.txt", in: root, splitExtension: true, style: .number).lastPathComponent == "file2 2.txt", "keep-both name")
        check(FileOps.uniqueURL(for: "file2.txt", in: root, splitExtension: true, style: .copy).lastPathComponent == "file2 copy.txt", "duplicate name")
        check(FileOps.uniqueURL(for: "a", in: root, splitExtension: false, style: .number).lastPathComponent == "a 2", "folder keep-both name")
        _ = folder("untitled folder", in: root)
        _ = folder("untitled folder 2", in: root)
        check(FileOps.uniqueURL(for: "untitled folder 2", in: root, splitExtension: false, style: .number).lastPathComponent == "untitled folder 3", "numbering continues")

        // Rename, case-only rename, undo, redo
        group { FileOps.rename(root.appendingPathComponent("file2.txt"), to: "notes.md", window: nil) }
        check(names(root).contains("notes.md") && !names(root).contains("file2.txt"), "rename")
        group { FileOps.rename(root.appendingPathComponent("notes.md"), to: "Notes.md", window: nil) }
        check(names(root).contains("Notes.md") && !names(root).contains("notes.md"), "case-only rename")
        check(FileOps.rename(root.appendingPathComponent("Notes.md"), to: "file10.txt", window: nil) == nil
              && names(root).contains("Notes.md"), "rename onto an existing name is refused")
        undo.undo(); undo.undo()
        check(names(root).contains("file2.txt") && !names(root).contains("Notes.md"), "undo two renames")
        undo.redo()
        check(names(root).contains("notes.md"), "redo rename")
        undo.undo()

        // Copy into another folder, undo (to Trash), redo (back out of Trash)
        group {
            let result = FileOps.execute(try! FileOps.plan([f10], into: b, mode: .copy), mode: .copy)
            FileOps.registerUndo(for: result, mode: .copy)
        }
        check(names(b) == ["file10.txt"] && names(root).contains("file10.txt"), "copy")
        undo.undo()
        check(names(b).isEmpty, "undo copy")
        undo.redo()
        check(names(b) == ["file10.txt"], "redo copy")

        // Clashes
        let clash = try! FileOps.plan([f10], into: b, mode: .copy)
        check(FileOps.exists(clash[0].destination), "clash detected")
        let keepBoth = FileOps.resolve(clash, choice: .keepBoth)!
        check(keepBoth[0].destination.lastPathComponent == "file10 2.txt", "keep both picks a free name")
        check(FileOps.resolve(clash, choice: .skip)!.isEmpty, "skip drops clashing items")
        check(FileOps.resolve(clash, choice: .cancel) == nil, "cancel stops")
        let replaced = FileOps.execute(FileOps.resolve(clash, choice: .replace)!, mode: .copy)
        trashed += replaced.replaced.map(\.to)
        check(replaced.errors.isEmpty && replaced.replaced.count == 1 && names(b) == ["file10.txt"],
              "replace sends the old item to the Trash")

        // Move, undo, same-folder move is a no-op, can't move a folder into itself
        group {
            let result = FileOps.execute(try! FileOps.plan([a], into: b, mode: .move), mode: .move)
            FileOps.registerUndo(for: result, mode: .move)
        }
        check(names(b).contains("a") && !names(root).contains("a"), "move folder")
        undo.undo()
        check(names(root).contains("a") && !names(b).contains("a"), "undo move")
        check(try! FileOps.plan([f10], into: root, mode: .move).isEmpty, "moving into its own folder does nothing")
        check((try? FileOps.plan([root], into: a, mode: .move)) == nil, "a folder can't move inside itself")
        let dup = try! FileOps.plan([f10], into: root, mode: .copy)
        check(dup.first?.destination.lastPathComponent == "file10 copy.txt", "copy into the same folder duplicates")

        // Trash and undo
        let doomed = file("doomed.txt", in: root)
        group {
            let result = FileOps.trashNow([doomed])
            FileOps.registerUndo(moves: result.moves, name: "Move to Trash")
        }
        check(!FileOps.exists(doomed), "move to Trash")
        undo.undo()
        check(FileOps.exists(doomed), "undo Trash puts it back")

        // New folder / file
        var created: URL?
        group { created = FileOps.newFolder(in: b, window: nil) }
        check(created?.lastPathComponent == "untitled folder", "new folder")
        group { created = FileOps.newFile(in: b, window: nil) }
        check(created?.lastPathComponent == "untitled.txt", "new file")
        undo.undo(); undo.undo()
        check(names(b) == ["file10.txt"], "undo new file and folder")
        undo.redo(); undo.redo()
        check(names(b).contains("untitled folder") && names(b).contains("untitled.txt"), "redo new file and folder")

        // Drop rules
        let all: NSDragOperation = [.copy, .move, .generic, .link]
        check(DropRules.operation(for: [f10], into: b, mask: all) == .move, "drop on the same disk moves")
        check(DropRules.operation(for: [f10], into: b, mask: .copy) == .copy, "Option-drop copies")
        check(DropRules.operation(for: [f10], into: root, mask: all).isEmpty, "drop into its own folder does nothing")
        check(DropRules.operation(for: [a], into: a, mask: all).isEmpty, "drop a folder into itself is refused")
        check(DropRules.operation(for: [a], into: b, mask: .link).isEmpty, "sidebar drags never move files")

        // Folder size and cut state
        check(FolderSize.compute(b, token: CancelToken()) == 1, "folder size adds up file sizes")
        check(URL(fileURLWithPath: NSHomeDirectory() + "/Desktop").displayPath == "~/Desktop", "home shown as ~")

        undo.removeAllActions()
        print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
        return failures == 0
    }
}
