import AppKit

/// A move that already happened: the item was at `from` and is now at `to`.
struct Move {
    let from: URL
    let to: URL
}

enum TransferMode { case copy, move }

enum ConflictChoice { case keepBoth, replace, skip, cancel }

/// One planned copy or move.
struct TransferStep {
    let source: URL
    var destination: URL
    var replaces = false
}

struct TransferResult {
    var created: [URL] = []
    var moves: [Move] = []
    /// Existing items that were moved to the Trash to make room ("Replace").
    var replaced: [Move] = []
    var errors: [String] = []
}

struct FileOpError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Every change to the file system goes through here, so each one can be undone.
enum FileOps {
    /// Shared by every window and tab, so Cmd+Z undoes the last file change anywhere.
    static let undoManager = UndoManager()
    private static let undoTarget = NSObject()

    // MARK: Planning (pure, used by tests)

    static func plan(_ sources: [URL], into folder: URL, mode: TransferMode) throws -> [TransferStep] {
        var steps: [TransferStep] = []
        for source in sources {
            if folder.isInside(source) {
                throw FileOpError("\"\(source.lastPathComponent)\" can't go inside itself.")
            }
            let sameFolder = source.parentFolder.isSameFile(as: folder)
            if sameFolder && mode == .move { continue }
            let destination = sameFolder
                ? uniqueURL(for: source.lastPathComponent, in: folder, splitExtension: splitsExtension(source), style: .copy)
                : folder.appendingPathComponent(source.lastPathComponent)
            steps.append(TransferStep(source: source, destination: destination))
        }
        return steps
    }

    static func resolve(_ steps: [TransferStep], choice: ConflictChoice) -> [TransferStep]? {
        switch choice {
        case .cancel:
            return nil
        case .skip:
            return steps.filter { !exists($0.destination) }
        case .replace:
            return steps.map { step in
                var s = step
                s.replaces = exists(s.destination)
                return s
            }
        case .keepBoth:
            return steps.map { step in
                var s = step
                if exists(s.destination) {
                    s.destination = uniqueURL(for: s.destination.lastPathComponent, in: s.destination.parentFolder,
                                              splitExtension: splitsExtension(s.source), style: .number)
                }
                return s
            }
        }
    }

    /// Runs the steps. Safe to call off the main thread.
    static func execute(_ steps: [TransferStep], mode: TransferMode) -> TransferResult {
        let fm = FileManager.default
        var result = TransferResult()
        for step in steps {
            do {
                if step.replaces {
                    if step.source.isInside(step.destination) {
                        throw FileOpError("can't replace a folder that holds the item being moved")
                    }
                    var trashed: NSURL?
                    try fm.trashItem(at: step.destination, resultingItemURL: &trashed)
                    if let t = trashed as URL? { result.replaced.append(Move(from: step.destination, to: t)) }
                }
                switch mode {
                case .copy:
                    try fm.copyItem(at: step.source, to: step.destination)
                    result.created.append(step.destination)
                case .move:
                    try moveItem(step.source, to: step.destination)
                    result.moves.append(Move(from: step.source, to: step.destination))
                }
            } catch {
                result.errors.append("\(step.source.lastPathComponent): \(error.localizedDescription)")
            }
        }
        return result
    }

    // MARK: Copy / move with UI

    /// Copies or moves `sources` into `folder` in the background. Asks about name clashes first.
    /// `done` receives the new URLs (on the main thread).
    static func transfer(_ sources: [URL], into folder: URL, mode: TransferMode, window: NSWindow?,
                         done: @escaping ([URL]) -> Void = { _ in }) {
        func start(_ steps: [TransferStep]) {
            guard !steps.isEmpty else { return }
            let verb = mode == .copy ? "Copying" : "Moving"
            let job = Busy.start("\(verb) \(Format.count(steps.count, "item"))...")
            DispatchQueue.global(qos: .userInitiated).async {
                let result = execute(steps, mode: mode)
                DispatchQueue.main.async {
                    Busy.finish(job)
                    registerUndo(for: result, mode: mode)
                    showErrors(result.errors, title: "Some items couldn't be \(mode == .copy ? "copied" : "moved").", window: window)
                    done(mode == .copy ? result.created : result.moves.map(\.to))
                }
            }
        }

        let steps: [TransferStep]
        do {
            steps = try plan(sources, into: folder, mode: mode)
        } catch {
            showErrors([error.localizedDescription], title: "Can't do that.", window: window)
            return
        }
        let clashes = steps.filter { exists($0.destination) }
        if clashes.isEmpty { return start(steps) }
        askAboutClashes(clashes, folder: folder, window: window) { choice in
            if let resolved = resolve(steps, choice: choice) { start(resolved) }
        }
    }

    private static func askAboutClashes(_ clashes: [TransferStep], folder: URL, window: NSWindow?,
                                        then: @escaping (ConflictChoice) -> Void) {
        let alert = NSAlert()
        alert.messageText = clashes.count == 1
            ? "\"\(clashes[0].destination.lastPathComponent)\" already exists in \"\(folder.lastPathComponent)\"."
            : "\(clashes.count) items already exist in \"\(folder.lastPathComponent)\"."
        alert.informativeText = "Replace moves the existing \(clashes.count == 1 ? "item" : "items") to the Trash."
        alert.addButton(withTitle: "Keep Both")
        alert.addButton(withTitle: "Replace")
        alert.addButton(withTitle: "Skip")
        alert.addButton(withTitle: "Cancel")
        run(alert, window) { response in
            switch response {
            case .alertFirstButtonReturn: then(.keepBoth)
            case .alertSecondButtonReturn: then(.replace)
            case .alertThirdButtonReturn: then(.skip)
            default: then(.cancel)
            }
        }
    }

    // MARK: Trash

    struct TrashResult {
        var moves: [Move] = []
        var failed: [URL] = []
    }

    static func trashNow(_ urls: [URL]) -> TrashResult {
        var result = TrashResult()
        for url in urls {
            do {
                var trashed: NSURL?
                try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
                if let t = trashed as URL? { result.moves.append(Move(from: url, to: t)) }
            } catch {
                result.failed.append(url)
            }
        }
        return result
    }

    /// Moves items to the Trash (undoable). If a volume has no Trash, offers to delete right away.
    static func trash(_ urls: [URL], window: NSWindow?) {
        let result = trashNow(urls)
        if !result.moves.isEmpty { registerUndo(moves: result.moves, name: "Move to Trash") }
        guard !result.failed.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = "\(Format.count(result.failed.count, "item")) can't go to the Trash."
        alert.informativeText = "Delete immediately? This can't be undone.\n\n"
            + result.failed.prefix(8).map(\.lastPathComponent).joined(separator: "\n")
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Delete")
        alert.buttons[1].hasDestructiveAction = true
        run(alert, window) { response in
            guard response == .alertSecondButtonReturn else { return }
            var errors: [String] = []
            for url in result.failed {
                do { try FileManager.default.removeItem(at: url) } catch {
                    errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            showErrors(errors, title: "Some items couldn't be deleted.", window: window)
        }
    }

    // MARK: Rename / create

    /// Returns the new URL, or nil when nothing changed or it failed (the failure is shown).
    @discardableResult
    static func rename(_ url: URL, to newName: String, window: NSWindow?) -> URL? {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != url.lastPathComponent else { return nil }
        guard !name.contains("/"), !name.contains(":") else {
            showErrors(["Names can't contain \"/\" or \":\"."], title: "Couldn't rename.", window: window)
            return nil
        }
        let destination = url.parentFolder.appendingPathComponent(name)
        do {
            try moveItem(url, to: destination)
        } catch {
            showErrors([error.localizedDescription], title: "Couldn't rename \"\(url.lastPathComponent)\".", window: window)
            return nil
        }
        registerUndo(moves: [Move(from: url, to: destination)], name: "Rename")
        return destination
    }

    static func newFolder(in folder: URL, window: NSWindow?) -> URL? {
        let url = uniqueURL(for: "untitled folder", in: folder, splitExtension: false, style: .number)
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        } catch {
            showErrors([error.localizedDescription], title: "Couldn't create the folder.", window: window)
            return nil
        }
        registerUndo(creating: [url], name: "New Folder")
        return url
    }

    static func newFile(in folder: URL, window: NSWindow?) -> URL? {
        let url = uniqueURL(for: "untitled.txt", in: folder, splitExtension: true, style: .number)
        do {
            try Data().write(to: url, options: .withoutOverwriting)
        } catch {
            showErrors([error.localizedDescription], title: "Couldn't create the file.", window: window)
            return nil
        }
        registerUndo(creating: [url], name: "New File")
        return url
    }

    /// Zips the items into `folder` in the background, like Finder's Compress.
    static func compress(_ urls: [URL], in folder: URL, window: NSWindow?, done: @escaping (URL) -> Void) {
        guard let first = urls.first else { return }
        let name = urls.count == 1 ? first.lastPathComponent + ".zip" : "Archive.zip"
        let destination = uniqueURL(for: name, in: folder, splitExtension: true, style: .number)
        let task = Process()
        if urls.count == 1 {
            task.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            task.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", first.path, destination.path]
        } else {
            task.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            task.currentDirectoryURL = folder
            task.arguments = ["-r", "-y", "-q", destination.path] + urls.map(\.lastPathComponent)
        }
        let job = Busy.start("Compressing \(Format.count(urls.count, "item"))...")
        DispatchQueue.global(qos: .userInitiated).async {
            var failure: String?
            do {
                try task.run()
                task.waitUntilExit()
                if task.terminationStatus != 0 { failure = "The zip tool exited with status \(task.terminationStatus)." }
            } catch {
                failure = error.localizedDescription
            }
            DispatchQueue.main.async {
                Busy.finish(job)
                if let failure {
                    showErrors([failure], title: "Couldn't compress.", window: window)
                } else {
                    registerUndo(creating: [destination], name: "Compress")
                    done(destination)
                }
            }
        }
    }

    // MARK: Undo

    static func registerUndo(for result: TransferResult, mode: TransferMode) {
        // Undo runs the last registration first: put the moved/copied items back,
        // then restore anything "Replace" sent to the Trash.
        if !result.replaced.isEmpty { registerUndo(moves: result.replaced, name: "") }
        if !result.moves.isEmpty { registerUndo(moves: result.moves, name: "") }
        if !result.created.isEmpty { registerUndo(creating: result.created, name: "") }
        if !(result.moves.isEmpty && result.created.isEmpty) {
            undoManager.setActionName(mode == .copy ? "Copy" : "Move")
        }
    }

    /// Undo reverses `moves`; redo applies them again.
    static func registerUndo(moves: [Move], name: String) {
        undoManager.registerUndo(withTarget: undoTarget) { _ in
            let back = moves.reversed().map { Move(from: $0.to, to: $0.from) }
            registerUndo(moves: perform(back), name: name)
        }
        if !name.isEmpty { undoManager.setActionName(name) }
    }

    /// Undo moves the created items to the Trash; redo brings them back.
    static func registerUndo(creating urls: [URL], name: String) {
        undoManager.registerUndo(withTarget: undoTarget) { _ in
            let result = trashNow(urls)
            if !result.failed.isEmpty {
                showErrors(result.failed.map(\.lastPathComponent), title: "Couldn't undo everything.", window: NSApp.keyWindow)
            }
            registerUndo(moves: result.moves, name: name)
        }
        if !name.isEmpty { undoManager.setActionName(name) }
    }

    /// Raw moves for undo/redo. Returns the ones that worked.
    @discardableResult
    static func perform(_ moves: [Move]) -> [Move] {
        var done: [Move] = []
        var errors: [String] = []
        for move in moves {
            do {
                try moveItem(move.from, to: move.to)
                done.append(move)
            } catch {
                errors.append("\(move.from.lastPathComponent): \(error.localizedDescription)")
            }
        }
        if !errors.isEmpty { showErrors(errors, title: "Couldn't undo everything.", window: NSApp.keyWindow) }
        return done
    }

    // MARK: Helpers

    /// Moves or renames. Same-folder renames use rename(2) so case-only changes (a -> A) work.
    static func moveItem(_ from: URL, to: URL) throws {
        guard from.parentFolder.isSameFile(as: to.parentFolder) else {
            return try FileManager.default.moveItem(at: from, to: to)
        }
        let caseOnly = from.lastPathComponent.lowercased() == to.lastPathComponent.lowercased()
        if !caseOnly && exists(to) {
            throw FileOpError("\"\(to.lastPathComponent)\" already exists.")
        }
        if Darwin.rename(from.path, to.path) != 0 {
            throw FileOpError(String(cString: strerror(errno)))
        }
    }

    /// True if anything (even a broken symlink) is at `url`.
    static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    enum NameStyle { case number, copy }

    /// "name.txt" -> "name 2.txt" (.number) or "name copy.txt" (.copy), skipping names in use.
    static func uniqueURL(for name: String, in folder: URL, splitExtension: Bool, style: NameStyle) -> URL {
        let ns = name as NSString
        let ext = splitExtension ? ns.pathExtension : ""
        var base = ext.isEmpty ? name : ns.deletingPathExtension
        var n = 1
        if style == .number, let r = base.range(of: #" \d+$"#, options: .regularExpression),
           let number = Int(base[r].dropFirst()) {
            base = String(base[..<r.lowerBound])
            n = number
        }
        func candidate(_ n: Int) -> URL {
            let stem: String
            switch style {
            case .number: stem = n == 1 ? base : "\(base) \(n)"
            case .copy: stem = n == 1 ? "\(base) copy" : "\(base) copy \(n)"
            }
            return folder.appendingPathComponent(ext.isEmpty ? stem : "\(stem).\(ext)")
        }
        while exists(candidate(n)) { n += 1 }
        return candidate(n)
    }

    /// Files and packages keep their extension at the end when renamed ("a 2.txt").
    static func splitsExtension(_ url: URL) -> Bool {
        let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return !(v?.isDirectory ?? false) || (v?.isPackage ?? false)
    }

    /// Off in the self-test, which has no windows to show alerts on.
    static var alertsEnabled = true

    static func showErrors(_ errors: [String], title: String, window: NSWindow?) {
        guard !errors.isEmpty else { return }
        guard alertsEnabled else {
            FileHandle.standardError.write(("\(title) " + errors.joined(separator: "; ") + "\n").data(using: .utf8)!)
            return
        }
        let alert = NSAlert()
        alert.messageText = title
        var text = errors.prefix(8).joined(separator: "\n")
        if errors.count > 8 { text += "\n...and \(errors.count - 8) more" }
        alert.informativeText = text
        alert.alertStyle = .warning
        run(alert, window) { _ in }
    }

    static func run(_ alert: NSAlert, _ window: NSWindow?, completion: @escaping (NSApplication.ModalResponse) -> Void) {
        if let window, window.isVisible, window.attachedSheet == nil {
            alert.beginSheetModal(for: window, completionHandler: completion)
        } else {
            completion(alert.runModal())
        }
    }
}

extension Notification.Name {
    static let busyChanged = Notification.Name("BurrowBusyChanged")
    static let clipboardChanged = Notification.Name("BurrowClipboardChanged")
}

/// Long-running jobs (copy, move, compress) shown in the status bar. Main thread only.
enum Busy {
    private static var jobs: [(id: UUID, label: String)] = []

    static var text: String? {
        guard let first = jobs.first else { return nil }
        return jobs.count == 1 ? first.label : "\(first.label) (+\(jobs.count - 1) more)"
    }

    static func start(_ label: String) -> UUID {
        let id = UUID()
        jobs.append((id, label))
        NotificationCenter.default.post(name: .busyChanged, object: nil)
        return id
    }

    static func finish(_ id: UUID) {
        jobs.removeAll { $0.id == id }
        NotificationCenter.default.post(name: .busyChanged, object: nil)
    }
}

/// Copy, cut and paste of files through the system pasteboard, so it works with Finder and other apps.
enum Clipboard {
    private static var cutChangeCount: Int?
    private static let fileOnly: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]

    static func write(_ urls: [URL], cut: Bool) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(urls.map { $0 as NSURL })
        cutChangeCount = cut ? pb.changeCount : nil
        NotificationCenter.default.post(name: .clipboardChanged, object: nil)
    }

    static func writePaths(_ urls: [URL]) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
        cutChangeCount = nil
        NotificationCenter.default.post(name: .clipboardChanged, object: nil)
    }

    static var fileURLs: [URL] {
        (NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: fileOnly) as? [URL]) ?? []
    }

    static var hasFiles: Bool {
        NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: fileOnly)
    }

    /// True while the pasteboard still holds what we cut.
    static var isCut: Bool { cutChangeCount != nil && cutChangeCount == NSPasteboard.general.changeCount }

    static var cutPaths: Set<String> {
        isCut ? Set(fileURLs.map { $0.standardizedFileURL.path }) : []
    }

    static func clearCut() {
        cutChangeCount = nil
        NotificationCenter.default.post(name: .clipboardChanged, object: nil)
    }
}
