import AppKit

extension Notification.Name {
    static let showHiddenChanged = Notification.Name("BurrowShowHiddenChanged")
    static let favoritesChanged = Notification.Name("BurrowFavoritesChanged")
}

/// Everything Burrow remembers between launches. Stored in UserDefaults (com.dmidye.burrow).
enum Settings {
    private static let defaults = UserDefaults.standard

    static var showHidden: Bool {
        get { defaults.bool(forKey: "showHidden") }
        set {
            defaults.set(newValue, forKey: "showHidden")
            NotificationCenter.default.post(name: .showHiddenChanged, object: nil)
        }
    }

    static var lastFolder: URL? {
        get { defaults.string(forKey: "lastFolder").map { URL(fileURLWithPath: $0, isDirectory: true) } }
        set { defaults.set(newValue?.path, forKey: "lastFolder") }
    }

    static var sortKey: SortKey {
        get { SortKey(rawValue: defaults.string(forKey: "sortKey") ?? "") ?? .name }
        set { defaults.set(newValue.rawValue, forKey: "sortKey") }
    }

    static var sortAscending: Bool {
        get { defaults.object(forKey: "sortAscending") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "sortAscending") }
    }

    /// App used by "Open Terminal Here". Change with:
    /// defaults write com.dmidye.burrow terminalBundleID com.googlecode.iterm2
    static var terminalBundleID: String {
        defaults.string(forKey: "terminalBundleID") ?? "com.apple.Terminal"
    }

    static var favorites: [URL] {
        get {
            guard let paths = defaults.stringArray(forKey: "favorites") else { return defaultFavorites() }
            return paths.map { URL(fileURLWithPath: $0, isDirectory: true) }
        }
        set {
            defaults.set(newValue.map(\.path), forKey: "favorites")
            NotificationCenter.default.post(name: .favoritesChanged, object: nil)
        }
    }

    static func addFavorite(_ url: URL, at index: Int? = nil) {
        var list = favorites.filter { !$0.isSameFile(as: url) }
        let i = min(max(index ?? list.count, 0), list.count)
        list.insert(url, at: i)
        favorites = list
    }

    static func removeFavorite(_ url: URL) {
        favorites = favorites.filter { !$0.isSameFile(as: url) }
    }

    private static func defaultFavorites() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var list = [home,
                    home.appendingPathComponent("Desktop"),
                    home.appendingPathComponent("Documents"),
                    home.appendingPathComponent("Downloads"),
                    URL(fileURLWithPath: "/Applications")]
        for rel in ["Library/Mobile Documents/com~apple~CloudDocs"] {
            let url = home.appendingPathComponent(rel)
            if url.isExistingFolder { list.append(url) }
        }
        return list
    }
}
