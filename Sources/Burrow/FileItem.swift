import AppKit

/// One row in the file list.
final class FileItem {
    let url: URL
    let name: String
    /// A folder you can go into. Packages such as .app count as files.
    let isFolder: Bool
    let isPackage: Bool
    let isSymlink: Bool
    /// A Finder alias file (not a symlink).
    let isAlias: Bool
    let isHidden: Bool
    /// Nil for folders and packages.
    let size: Int64?
    let modified: Date?
    let kind: String

    init(url: URL, values v: URLResourceValues) {
        self.url = url
        name = url.lastPathComponent
        isSymlink = v.isSymbolicLink ?? false
        isAlias = !isSymlink && (v.isAliasFile ?? false)
        isHidden = v.isHidden ?? false
        var isDir = v.isDirectory ?? false
        var isPkg = v.isPackage ?? false
        if isSymlink {
            let target = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            isDir = target?.isDirectory ?? false
            isPkg = target?.isPackage ?? false
        }
        isPackage = isPkg
        isFolder = isDir && !isPkg
        size = isDir ? nil : v.fileSize.map(Int64.init)
        modified = v.contentModificationDate
        kind = v.localizedTypeDescription ?? (isFolder ? "Folder" : "Document")
    }

    private var cachedIcon: NSImage?
    var icon: NSImage {
        if let cachedIcon { return cachedIcon }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        image.size = NSSize(width: 16, height: 16)
        cachedIcon = image
        return image
    }
}

enum DirectoryLoader {
    static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isAliasFileKey, .isHiddenKey,
        .fileSizeKey, .contentModificationDateKey, .localizedTypeDescriptionKey,
    ]

    static func load(_ folder: URL, showHidden: Bool) throws -> [FileItem] {
        let urls = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys,
            options: showHidden ? [] : [.skipsHiddenFiles])
        let keySet = Set(keys)
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keySet) else { return nil }
            return FileItem(url: url, values: values)
        }
    }
}

enum SortKey: String {
    case name, size, modified, kind
}

extension Array where Element == FileItem {
    /// Folders always come first. Ties sort by name.
    func sorted(by key: SortKey, ascending: Bool) -> [FileItem] {
        sorted { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }
            let result: ComparisonResult
            switch key {
            case .name: result = a.name.localizedStandardCompare(b.name)
            case .size: result = compareValues(a.size ?? -1, b.size ?? -1)
            case .modified: result = compareValues(a.modified ?? .distantPast, b.modified ?? .distantPast)
            case .kind: result = a.kind.localizedStandardCompare(b.kind)
            }
            if result == .orderedSame { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
            return ascending ? result == .orderedAscending : result == .orderedDescending
        }
    }
}

private func compareValues<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
    a < b ? .orderedAscending : (a > b ? .orderedDescending : .orderedSame)
}

enum Format {
    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()

    static let date: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()

    static func bytes(_ n: Int64) -> String { byteFormatter.string(fromByteCount: n) }

    static func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
}

final class CancelToken {
    var cancelled = false
}

enum FolderSize {
    /// Total size of everything inside `url`. Returns early (partial) when cancelled.
    static func compute(_ url: URL, token: CancelToken) -> Int64 {
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey]
        guard let walker = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true })
        else { return 0 }
        var total: Int64 = 0
        var seen = 0
        for case let file as URL in walker {
            seen += 1
            if seen % 500 == 0, token.cancelled { return total }
            guard let v = try? file.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            total += Int64(v.fileSize ?? 0)
        }
        return total
    }
}

extension URL {
    /// Path with the home folder shown as ~.
    var displayPath: String {
        let home = NSHomeDirectory()
        let p = standardizedFileURL.path
        if p == home { return "~" }
        if p.hasPrefix(home + "/") { return "~" + p.dropFirst(home.count) }
        return p
    }

    func isSameFile(as other: URL) -> Bool {
        standardizedFileURL.path == other.standardizedFileURL.path
    }

    var isExistingFolder: Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    var parentFolder: URL { deletingLastPathComponent().standardizedFileURL }

    /// True when `self` is `folder` or somewhere inside it.
    func isInside(_ folder: URL) -> Bool {
        let me = standardizedFileURL.path, root = folder.standardizedFileURL.path
        return me == root || me.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }
}
