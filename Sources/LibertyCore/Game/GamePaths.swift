import Foundation

/// All locations Liberty Loader cares about for one Helldivers 2 install inside a CrossOver bottle.
public struct GamePaths: Equatable, Sendable {
    public static let steamAppID = "553850"

    /// The Wine prefix root — a CrossOver bottle, or Obelisk's `.../prefix`.
    /// Either way this is the folder that contains `drive_c`.
    public let bottleURL: URL
    /// Folder that contains `steam.exe`. Not meaningful for Obelisk.
    public let steamRootURL: URL
    /// Steam library folder that contains `steamapps/common/Helldivers 2`.
    /// Not meaningful for Obelisk, which stores the game outside the prefix.
    public let libraryURL: URL
    /// Which manager this install belongs to.
    public let source: InstallSource
    /// Set when the game is not at the Steam-shaped path under `libraryURL`.
    private let gameRootOverride: URL?
    /// A HellForge installation's folder (the one with `hellforge-install.json`).
    /// Nil for every other source.
    public let hellForgeRoot: URL?

    public init(bottleURL: URL, steamRootURL: URL, libraryURL: URL,
                source: InstallSource = .crossOver, gameRootOverride: URL? = nil) {
        self.bottleURL = bottleURL
        self.steamRootURL = steamRootURL
        self.libraryURL = libraryURL
        self.source = source
        self.gameRootOverride = gameRootOverride
        self.hellForgeRoot = nil
    }

    /// A HellForge installation. Its game copy is `<root>/game`, but mods must
    /// never be written there: HellForge stages them itself from `<root>/mods`
    /// at the start of every session, so Liberty Loader drives its CLI instead.
    /// `prefixRoot` is the folder containing `drive_c`.
    public init(hellForgeRoot root: URL, prefixRoot: URL) {
        let game = root.appendingPathComponent("game", isDirectory: true)
        self.bottleURL = prefixRoot
        self.steamRootURL = game
        self.libraryURL = game
        self.source = .hellForge
        self.gameRootOverride = game
        self.hellForgeRoot = root
    }

    /// An Obelisk install, where the game lives outside the prefix entirely.
    /// `prefixRoot` is the folder containing `drive_c`; `gameRoot` is the
    /// install directory holding `bin/` and `data/`.
    public init(obeliskGameRoot gameRoot: URL, prefixRoot: URL) {
        self.init(bottleURL: prefixRoot, steamRootURL: gameRoot,
                  libraryURL: gameRoot, source: .obelisk, gameRootOverride: gameRoot)
    }

    public var bottleName: String { bottleURL.lastPathComponent }
    public var driveC: URL { bottleURL.appendingPathComponent("drive_c") }
    public var bottleConfigURL: URL { bottleURL.appendingPathComponent("cxbottle.conf") }

    public var gameRoot: URL {
        gameRootOverride ?? libraryURL.appendingPathComponent("steamapps/common/Helldivers 2")
    }
    public var dataDir: URL { gameRoot.appendingPathComponent("data") }
    public var executableURL: URL { gameRoot.appendingPathComponent("bin/helldivers2.exe") }
    public var appManifestURL: URL {
        libraryURL.appendingPathComponent("steamapps/appmanifest_\(Self.steamAppID).acf")
    }
    public var steamExecutableURL: URL { steamRootURL.appendingPathComponent("steam.exe") }

    /// Windows-style path of steam.exe as seen from inside the bottle, e.g. `C:\Program Files (x86)\Steam\steam.exe`.
    public var steamWindowsPath: String? { Self.windowsPath(for: steamExecutableURL, driveC: driveC) }

    /// `%APPDATA%\Arrowhead\Helldivers2\user_settings.config` for whichever Windows user exists in the bottle.
    public var userSettingsURL: URL {
        let usersDir = driveC.appendingPathComponent("users")
        let relative = "AppData/Roaming/Arrowhead/Helldivers2/user_settings.config"
        let fm = FileManager.default
        let users = ((try? fm.contentsOfDirectory(atPath: usersDir.path)) ?? [])
            .filter { $0 != "Public" && !$0.hasPrefix(".") }
            .sorted()
        for user in users {
            let candidate = usersDir.appendingPathComponent(user).appendingPathComponent(relative)
            if fm.fileExists(atPath: candidate.path) { return candidate }
        }
        return usersDir.appendingPathComponent("crossover").appendingPathComponent(relative)
    }

    /// `drive_c/users/<name>` folders of the bottle's Windows users (without "Public").
    public var windowsUserDirs: [URL] {
        let usersDir = driveC.appendingPathComponent("users")
        return ((try? FileManager.default.contentsOfDirectory(atPath: usersDir.path)) ?? [])
            .filter { $0 != "Public" && !$0.hasPrefix(".") }
            .sorted()
            .map { usersDir.appendingPathComponent($0) }
    }

    /// `%LOCALAPPDATA%` of every Windows user in the bottle.
    public var localAppDataDirs: [URL] {
        windowsUserDirs.map { $0.appendingPathComponent("AppData/Local") }
    }

    /// Current Steam build id of the game, used to warn about updates that break mods.
    public var buildID: String? {
        guard let text = try? String(contentsOf: appManifestURL, encoding: .utf8) else { return nil }
        return VDF.value(forKey: "buildid", in: text)
    }

    static func windowsPath(for url: URL, driveC: URL) -> String? {
        let full = url.standardizedFileURL.path
        let root = driveC.standardizedFileURL.path
        guard full.hasPrefix(root + "/") else { return nil }
        let relative = full.dropFirst(root.count + 1)
        return "C:\\" + relative.replacingOccurrences(of: "/", with: "\\")
    }
}
