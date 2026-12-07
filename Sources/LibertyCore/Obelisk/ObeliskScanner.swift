import Foundation

/// Finds Helldivers 2 installs managed by Obelisk.
///
/// Obelisk's layout, unlike a CrossOver bottle, keeps the game and the Wine
/// prefix in separate trees under its application-support directory:
///
///     com.zagrios.obelisk/
///       Games/Steam/steam-<appID>-windows/          <- bin/, data/
///       Prefixes/steam-<appID>-windows-linux/prefix <- drive_c/ (Linux engine)
///       Prefixes/steam-<appID>-windows/             <- drive_c/ (Rosetta engine)
///       LaunchSettings/steam-<appID>-windows.json   <- {"engine": "Rosetta", ...}
///
/// The suffixes are not fixed: the platform tail (`-windows`, `-windows-linux`)
/// depends on how Obelisk installed the title, so discovery matches on the
/// `steam-<appID>` stem rather than assuming a whole directory name.
public struct ObeliskScanner: Sendable {
    /// `~/Library/Application Support/com.zagrios.obelisk`
    public static var defaultRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.zagrios.obelisk")
    }

    public let root: URL

    public init(root: URL = ObeliskScanner.defaultRoot) {
        self.root = root
    }

    /// Every Obelisk install of the given app, newest-looking first.
    ///
    /// An install only counts when its game directory actually exists; a prefix
    /// without a game, or an entry left behind in Obelisk's index after an
    /// uninstall, must not be returned.
    public func installs(appID: String = GamePaths.steamAppID) -> [GamePaths] {
        let stem = "steam-\(appID)-"
        let fallbackPrefixes = prefixRoots(stem: stem)

        var seen = Set<String>()
        var result: [GamePaths] = []
        for gameRoot in gameRoots(appID: appID, stem: stem) {
            let key = gameRoot.standardizedFileURL.resolvingSymlinksInPath().path
            guard seen.insert(key).inserted, Self.looksInstalled(gameRoot) else { continue }
            // A game that was installed but never started has no prefix yet; point at the
            // one its engine will create, so mods can be set up before the first launch.
            let prefixRoot = prefixRoot(forInstall: gameRoot.lastPathComponent)
                ?? fallbackPrefixes.first
                ?? enginePrefixes(forInstall: gameRoot.lastPathComponent)[0]
            result.append(GamePaths(obeliskGameRoot: gameRoot, prefixRoot: prefixRoot))
        }
        return result
    }

    // MARK: - Engine

    /// The engine a game runs on, as chosen in Obelisk's Launch settings.
    public enum Engine: String, Sendable {
        case linux = "Linux"
        case rosetta = "Rosetta"
    }

    /// The engine saved in `LaunchSettings/<install>.json`, or nil when the player kept
    /// Obelisk's default (the file only exists once a setting differs from the default).
    public func savedEngine(forInstall name: String) -> Engine? {
        let file = root.appendingPathComponent("LaunchSettings/\(name).json")
        guard let data = try? Data(contentsOf: file),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let engine = object["engine"] as? String else { return nil }
        return Engine(rawValue: engine)
    }

    /// Obelisk keeps one prefix per engine for each install: the Linux engine's in
    /// `Prefixes/<install>-linux/prefix`, Rosetta's directly in `Prefixes/<install>`.
    /// The engine in use comes first; Helldivers 2's Obelisk profile defaults to Linux.
    func enginePrefixes(forInstall name: String) -> [URL] {
        let prefixes = root.appendingPathComponent("Prefixes")
        let linux = prefixes.appendingPathComponent("\(name)-linux/prefix", isDirectory: true)
        let rosetta = prefixes.appendingPathComponent(name, isDirectory: true)
        return savedEngine(forInstall: name) == .rosetta ? [rosetta, linux] : [linux, rosetta]
    }

    /// The first engine prefix that Wine has actually created (it has a `drive_c`).
    func prefixRoot(forInstall name: String) -> URL? {
        enginePrefixes(forInstall: name).first {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent("drive_c").path)
        }
    }

    // MARK: - Game directories

    /// Index entries first (authoritative), then a directory scan as fallback.
    private func gameRoots(appID: String, stem: String) -> [URL] {
        var roots = indexedDirectories(appID: appID)
        let steamGames = root.appendingPathComponent("Games/Steam")
        roots += Self.subdirectories(of: steamGames, withPrefix: stem)
        return roots
    }

    /// Reads every `steam-installations-<steamid>.json` (one per Steam account).
    /// Each is a JSON array; `.incomplete.json` siblings hold in-progress
    /// installs and are ignored. Anything unparseable is skipped.
    private func indexedDirectories(appID: String) -> [URL] {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).sorted()
        var urls: [URL] = []
        for name in names where name.hasPrefix("steam-installations-")
            && name.hasSuffix(".json") && !name.hasSuffix(".incomplete.json") {
            let file = root.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: file),
                  let entries = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { continue }
            for entry in entries {
                // appId is a number in the file, but tolerate a string.
                let id = (entry["appId"] as? NSNumber)?.stringValue ?? (entry["appId"] as? String)
                guard id == appID, let dir = entry["directory"] as? String, !dir.isEmpty else { continue }
                urls.append(URL(fileURLWithPath: dir, isDirectory: true))
            }
        }
        return urls
    }

    private static func looksInstalled(_ gameRoot: URL) -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: gameRoot.path, isDirectory: &isDir), isDir.boolValue else { return false }
        return fm.fileExists(atPath: gameRoot.appendingPathComponent("bin/helldivers2.exe").path)
            || fm.fileExists(atPath: gameRoot.appendingPathComponent("data").path)
    }

    // MARK: - Prefixes

    /// Prefix roots (folders containing `drive_c`), best first. Obelisk can leave
    /// several `steam-<appID>-*` folders behind; only those with a `prefix`
    /// child count (a sibling such as `steam-<appID>-windows` may be a stale
    /// pre-`prefix/` layout), and one with `drive_c` wins.
    private func prefixRoots(stem: String) -> [URL] {
        let fm = FileManager.default
        let candidates = Self.subdirectories(of: root.appendingPathComponent("Prefixes"), withPrefix: stem)
            .map { $0.appendingPathComponent("prefix", isDirectory: true) }
            .filter { url in
                var isDir: ObjCBool = false
                return fm.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
            }
        let withDriveC = candidates.filter { fm.fileExists(atPath: $0.appendingPathComponent("drive_c").path) }
        return withDriveC + candidates.filter { !withDriveC.contains($0) }
    }

    private static func subdirectories(of dir: URL, withPrefix prefix: String) -> [URL] {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.sorted().filter { $0.hasPrefix(prefix) }.compactMap { name in
            let url = dir.appendingPathComponent(name, isDirectory: true)
            var isDir: ObjCBool = false
            return fm.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue ? url : nil
        }
    }
}
