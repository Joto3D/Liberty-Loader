import Foundation

/// Finds HellForge installations on this Mac.
///
/// HellForge's macOS port keeps its Wine prefix in its own application-support
/// folder, and the installation inside that prefix where the Windows setup put
/// it: `%USERPROFILE%\Documents\HellForge`, or `%USERPROFILE%\HellForge` when
/// Documents was not usable. An installation is the folder holding
/// `hellforge-install.json` (`bts-install.json` before the rename).
///
///     HellForge/prefix/pfx/drive_c/users/<user>/Documents/HellForge/
///       hellforge-install.json
///       app/cli-macos/HellForge.Cli   <- the native CLI Liberty Loader drives
///       mods/                          <- where mods go (never game/data)
///       game/                          <- HellForge's own game copy
///
/// Only installations with the native CLI are returned: without it Liberty
/// Loader has no supported way to manage their mods.
public struct HellForgeScanner: Sendable {
    /// `~/Library/Application Support/HellForge/prefix/pfx`
    public static var defaultPrefix: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/HellForge/prefix/pfx", isDirectory: true)
    }

    public static let markerFiles = ["hellforge-install.json", "bts-install.json"]
    public static let cliRelativePath = "app/cli-macos/HellForge.Cli"

    /// Folders that contain `drive_c`.
    public let prefixes: [URL]

    public init(prefixes: [URL] = [HellForgeScanner.defaultPrefix]) {
        self.prefixes = prefixes
    }

    public func installs() -> [GamePaths] {
        var seen = Set<String>()
        var result: [GamePaths] = []
        for prefix in prefixes {
            for root in candidateRoots(in: prefix) where Self.isInstallation(root) {
                let key = root.standardizedFileURL.resolvingSymlinksInPath().path
                guard seen.insert(key).inserted else { continue }
                result.append(GamePaths(hellForgeRoot: root, prefixRoot: prefix))
            }
        }
        return result
    }

    /// `<root>/app/cli-macos/HellForge.Cli`.
    public static func cliURL(root: URL) -> URL {
        root.appendingPathComponent(cliRelativePath)
    }

    public static func isInstallation(_ root: URL) -> Bool {
        let fm = FileManager.default
        guard markerFiles.contains(where: { fm.fileExists(atPath: root.appendingPathComponent($0).path) }) else { return false }
        return fm.isExecutableFile(atPath: cliURL(root: root).path)
    }

    /// Every Windows user's Documents\HellForge and HellForge folders, users sorted by name.
    private func candidateRoots(in prefix: URL) -> [URL] {
        let users = prefix.appendingPathComponent("drive_c/users", isDirectory: true)
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: users.path)) ?? [])
            .filter { $0 != "Public" && !$0.hasPrefix(".") }
            .sorted()
        return names.flatMap { name -> [URL] in
            let home = users.appendingPathComponent(name, isDirectory: true)
            return [home.appendingPathComponent("Documents/HellForge", isDirectory: true),
                    home.appendingPathComponent("HellForge", isDirectory: true)]
        }
    }
}

/// Opens HellForge's own launcher. Sessions are started there, by the player:
/// Liberty Loader never runs `play` itself.
public enum HellForgeApp {
    /// Where the macOS launcher is installed, first match wins.
    public static var candidates: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [home.appendingPathComponent("Applications/HellForge.app", isDirectory: true),
                URL(fileURLWithPath: "/Applications/HellForge.app", isDirectory: true)]
    }

    public static func locate() -> URL? {
        candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}
