import ApplicationServices
import Foundation

/// Starts a game through Obelisk by triggering the accessibility action on its library tile.
///
/// Obelisk has no URL scheme, command-line flag or App Intent for launching a game, so the only
/// way in is its UI. Each library tile is an `AXButton` carrying a named custom action,
/// "Launch <game title>", which is what VoiceOver uses. Triggering that action by name doesn't
/// depend on window layout, scrolling or screen coordinates, so it survives most UI changes.
/// The featured "Play" button inside a group named after the game is the fallback.
///
/// Requires the Accessibility permission for Liberty Loader (System Settings → Privacy & Security
/// → Accessibility). Obelisk itself still does the whole launch: runtime, Steam and anti-cheat.
public enum ObeliskLauncher {
    public static let bundleID = "com.zagrios.obelisk"
    public static let gameTitlePrefix = "HELLDIVERS"

    public enum Failure: Error, LocalizedError, Equatable {
        case accessibilityNotAllowed
        case obeliskNotInstalled
        case launchControlNotFound

        public var errorDescription: String? {
            switch self {
            case .accessibilityNotAllowed:
                return String(localized: "Liberty Loader needs the Accessibility permission to press Play in Obelisk. Allow it in System Settings → Privacy & Security → Accessibility, then press Launch again.")
            case .obeliskNotInstalled:
                return String(localized: "Obelisk was not found in Applications.")
            case .launchControlNotFound:
                return String(localized: "Obelisk is open, but its Helldivers 2 Play button was not found. Press Play in Obelisk yourself.")
            }
        }
    }

    /// Whether `gameRoot` lives in Obelisk's library (directly or through the shim bottle's symlink).
    public static func isObeliskInstall(gameRoot: URL) -> Bool {
        gameRoot.resolvingSymlinksInPath().path.contains("/\(bundleID)/")
    }

    /// Asks macOS for the Accessibility permission, showing the system prompt if it isn't granted.
    @discardableResult
    public static func ensureAccessibility(prompt: Bool = true) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }

    /// Opens Obelisk, waits for its library window, then triggers the game's launch action.
    /// With `dryRun`, it finds the control but does not press it (used by the self-test).
    /// Blocking: call it off the main thread.
    public static func launch(timeout: TimeInterval = 20, dryRun: Bool = false) throws -> String {
        guard ensureAccessibility() else { throw Failure.accessibilityNotAllowed }
        guard FileManager.default.fileExists(atPath: "/Applications/Obelisk.app") else { throw Failure.obeliskNotInstalled }

        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-b", bundleID]
        try open.run()
        open.waitUntilExit()

        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let pid = runningPID(), let target = findLaunchControl(in: AXUIElementCreateApplication(pid)) {
                if dryRun { return target.label }
                let result = AXUIElementPerformAction(target.element, target.action as CFString)
                if result == .success { return target.label }
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        throw Failure.launchControlNotFound
    }

    // MARK: Accessibility tree

    struct Target {
        let element: AXUIElement
        let action: String
        let label: String
    }

    static func runningPID() -> pid_t? {
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        ps.arguments = ["-x", "Obelisk"]
        let pipe = Pipe()
        ps.standardOutput = pipe
        guard (try? ps.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        ps.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").first.flatMap { pid_t($0) }
    }

    static func findLaunchControl(in app: AXUIElement) -> Target? {
        var fallback: Target?
        var visited = 0
        func walk(_ element: AXUIElement, insideGameGroup: Bool, depth: Int) -> Target? {
            visited += 1
            guard visited < 5000, depth < 40 else { return nil }
            let role = string(element, kAXRoleAttribute)
            let desc = string(element, kAXDescriptionAttribute) ?? ""
            if role == kAXButtonRole {
                // Library tiles: custom action "Name:Launch HELLDIVERS™ 2\nTarget:…\nSelector:…"
                for action in actions(element) where action.hasPrefix("Name:Launch \(gameTitlePrefix)") {
                    return Target(element: element, action: action, label: desc)
                }
                if fallback == nil, insideGameGroup, desc == "Play" {
                    fallback = Target(element: element, action: kAXPressAction, label: "Play")
                }
            }
            let inGroup = insideGameGroup || (role == kAXGroupRole && desc.hasPrefix(gameTitlePrefix))
            for child in children(element) {
                if let found = walk(child, insideGameGroup: inGroup, depth: depth + 1) { return found }
            }
            return nil
        }
        for window in elements(app, kAXWindowsAttribute) {
            if let found = walk(window, insideGameGroup: false, depth: 0) { return found }
        }
        return fallback
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func elements(_ element: AXUIElement, _ attribute: String) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return [] }
        return (value as? [AXUIElement]) ?? []
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        elements(element, kAXChildrenAttribute)
    }

    private static func actions(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
        return (names as? [String]) ?? []
    }
}
