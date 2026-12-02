import Foundation

// HellForge's command-line contract, as documented in its
// docs/external-launchers.md ("The commands", "Mods", "Several mods at once").
// Every command prints JSON on stdout; a failure prints `HellForge: <why>` on
// stderr and exits with 1. Liberty Loader only uses the mod commands: it never
// starts sessions, and never touches `app/` or `game/`.

/// One mod as `mods` prints it. Unknown fields are ignored.
public struct HellForgeMod: Decodable, Equatable, Sendable {
    public struct PackOption: Decodable, Equatable, Sendable {
        public var name: String
        public var on: Bool
        /// The option's variants (sub-options), or nil when it has none.
        public var variants: [String]?
        /// The chosen variant; nil means HellForge uses the first one.
        public var picked: String?

        public init(name: String, on: Bool, variants: [String]? = nil, picked: String? = nil) {
            self.name = name
            self.on = on
            self.variants = variants
            self.picked = picked
        }

        /// The variant that is staged, after HellForge's default.
        public var effectiveVariant: String? {
            guard let variants, !variants.isEmpty else { return nil }
            if let picked, variants.contains(picked) { return picked }
            return variants[0]
        }
    }

    public var id: String
    public var name: String
    public var version: String?
    public var enabled: Bool
    /// "gameplay", "per-player" or "cosmetic".
    public var group: String?
    public var tags: [String]
    public var folder: String?
    public var archive: String?
    public var removable: Bool
    /// A cosmetic pack's options, or nil for other mods.
    public var options: [PackOption]?

    public init(id: String, name: String, version: String? = nil, enabled: Bool, group: String? = "cosmetic",
                tags: [String] = ["pack"], folder: String? = nil, archive: String? = nil,
                removable: Bool = true, options: [PackOption]? = nil) {
        self.id = id
        self.name = name
        self.version = version
        self.enabled = enabled
        self.group = group
        self.tags = tags
        self.folder = folder
        self.archive = archive
        self.removable = removable
        self.options = options
    }

    enum CodingKeys: String, CodingKey {
        case id, name, version, enabled, group, tags, folder, archive, removable, options
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        version = try c.decodeIfPresent(String.self, forKey: .version)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        group = try c.decodeIfPresent(String.self, forKey: .group)
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        folder = try c.decodeIfPresent(String.self, forKey: .folder)
        archive = try c.decodeIfPresent(String.self, forKey: .archive)
        removable = try c.decodeIfPresent(Bool.self, forKey: .removable) ?? false
        options = try c.decodeIfPresent([PackOption].self, forKey: .options)
    }
}

/// What `mods` prints: the Mods page's list, top first (the top mod wins).
public struct HellForgeModList: Decodable, Equatable, Sendable {
    public var mods: [HellForgeMod]
    public var problems: [String]

    public init(mods: [HellForgeMod], problems: [String] = []) {
        self.mods = mods
        self.problems = problems
    }

    enum CodingKeys: String, CodingKey { case mods, problems }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mods = try c.decode([HellForgeMod].self, forKey: .mods)
        problems = try c.decodeIfPresent([String].self, forKey: .problems) ?? []
    }

    public func mod(id: String) -> HellForgeMod? { mods.first { $0.id == id } }
}

/// One mod of a `mod-add` or `mod-remove` answer.
public struct HellForgeBatchItem: Decodable, Equatable, Sendable {
    public var id: String
    /// Where `mod-add` put the mod, or what `mod-remove` deleted.
    public var path: String?
    /// Why this mod failed while the others went ahead, or nil.
    public var error: String?

    enum CodingKeys: String, CodingKey { case id, installed, removed, error }

    public init(id: String, path: String? = nil, error: String? = nil) {
        self.id = id
        self.path = path
        self.error = error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        path = try c.decodeIfPresent(String.self, forKey: .installed)
            ?? c.decodeIfPresent(String.self, forKey: .removed)
        error = try c.decodeIfPresent(String.self, forKey: .error)
    }

    /// Reads either answer shape: `{"done", "failed", "mods": [...]}` for
    /// several mods, or the single mod's own object for one `--file`/`--id`.
    public static func parseList(_ data: Data) throws -> [HellForgeBatchItem] {
        struct Many: Decodable { var mods: [HellForgeBatchItem] }
        if let many = try? JSONDecoder().decode(Many.self, from: data) { return many.mods }
        return [try JSONDecoder().decode(HellForgeBatchItem.self, from: data)]
    }
}

public enum HellForgeError: Error, LocalizedError, Equatable {
    /// The CLI refused; the text is its own `HellForge: <why>` line.
    case commandFailed(command: String, message: String)
    /// The CLI printed something that is not the documented JSON.
    case unreadableOutput(command: String)
    case cliMissing(path: String)
    case appMissing

    public var errorDescription: String? {
        switch self {
        case .commandFailed(let command, let message):
            return String(localized: "HellForge refused “\(command)”: \(message)")
        case .unreadableOutput(let command):
            return String(localized: "HellForge’s answer to “\(command)” could not be read.")
        case .cliMissing(let path):
            return String(localized: "HellForge’s command-line tool was not found at \(path).")
        case .appMissing:
            return String(localized: "HellForge.app was not found in Applications.")
        }
    }
}

/// Builds the argument lists for HellForge.Cli. Pure, so tests can check them.
public struct HellForgeCommands: Equatable, Sendable {
    public let installRoot: URL

    public init(installRoot: URL) { self.installRoot = installRoot }

    private var install: [String] { ["--install", installRoot.path] }

    public func mods() -> [String] { ["mods"] + install }

    /// `--file` once per mod: one read of the mods folder for the whole list.
    public func add(files: [URL]) -> [String] {
        ["mod-add"] + install + files.flatMap { ["--file", $0.path] }
    }

    public func remove(ids: [String]) -> [String] {
        ["mod-remove"] + install + ["--ids", ids.joined(separator: ",")]
    }

    public func setEnabled(ids: [String], on: Bool) -> [String] {
        ["mod-switch"] + install + ["--ids", ids.joined(separator: ","), "--on", on ? "yes" : "no"]
    }

    /// Top first: the listed mods go to the top of their group in this order.
    public func order(ids: [String]) -> [String] {
        ["mod-order"] + install + ["--ids", ids.joined(separator: ",")]
    }

    /// One pack option on or off, and optionally its variant.
    public func packOption(id: String, option: String, on: Bool?, variant: String?) -> [String] {
        var args = ["mod-pack"] + install + ["--id", id, "--option", option]
        if let on { args += ["--on", on ? "yes" : "no"] }
        if let variant { args += ["--variant", variant] }
        return args
    }
}

/// Runs one CLI command and returns its stdout. Abstracted for tests.
public protocol HellForgeCommandRunning: Sendable {
    func run(_ arguments: [String]) throws -> Data
}

/// Runs the real native CLI.
public struct HellForgeProcessRunner: HellForgeCommandRunning {
    public let executable: URL

    public init(executable: URL) { self.executable = executable }

    public func run(_ arguments: [String]) throws -> Data {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw HellForgeError.cliMissing(path: executable.path)
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        try process.run()
        // Both pipes are drained at once, so a long answer on one can't block the other.
        final class Box: @unchecked Sendable { var data = Data() }
        let errBox = Box()
        let group = DispatchGroup()
        group.enter()
        let errHandle = err.fileHandleForReading
        DispatchQueue.global().async {
            errBox.data = errHandle.readDataToEndOfFile()
            group.leave()
        }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        process.waitUntilExit()
        let errData = errBox.data
        let command = arguments.first ?? ""
        guard process.terminationStatus == 0 else {
            throw HellForgeError.commandFailed(command: command, message: Self.reason(from: errData))
        }
        return outData
    }

    /// The `HellForge: <why>` line without its prefix.
    static func reason(from stderr: Data) -> String {
        let text = String(decoding: stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let line = text.split(separator: "\n").last { $0.hasPrefix("HellForge:") }.map(String.init) ?? text
        let trimmed = line.hasPrefix("HellForge:") ? String(line.dropFirst("HellForge:".count)) : line
        return trimmed.trimmingCharacters(in: .whitespaces)
    }
}

/// HellForge's mod commands for one installation.
public struct HellForgeCLI: Sendable {
    public let commands: HellForgeCommands
    public let runner: HellForgeCommandRunning

    public init(installRoot: URL, runner: HellForgeCommandRunning? = nil) {
        self.commands = HellForgeCommands(installRoot: installRoot)
        self.runner = runner ?? HellForgeProcessRunner(executable: HellForgeScanner.cliURL(root: installRoot))
    }

    public func mods() throws -> HellForgeModList {
        let data = try runner.run(commands.mods())
        do { return try JSONDecoder().decode(HellForgeModList.self, from: data) }
        catch { throw HellForgeError.unreadableOutput(command: "mods") }
    }

    public func add(files: [URL]) throws -> [HellForgeBatchItem] {
        guard !files.isEmpty else { return [] }
        return try batch(commands.add(files: files), command: "mod-add")
    }

    public func remove(ids: [String]) throws -> [HellForgeBatchItem] {
        guard !ids.isEmpty else { return [] }
        return try batch(commands.remove(ids: ids), command: "mod-remove")
    }

    public func setEnabled(ids: [String], on: Bool) throws {
        guard !ids.isEmpty else { return }
        _ = try runner.run(commands.setEnabled(ids: ids, on: on))
    }

    public func order(ids: [String]) throws {
        guard !ids.isEmpty else { return }
        _ = try runner.run(commands.order(ids: ids))
    }

    public func setPackOption(id: String, option: String, on: Bool?, variant: String?) throws {
        _ = try runner.run(commands.packOption(id: id, option: option, on: on, variant: variant))
    }

    private func batch(_ arguments: [String], command: String) throws -> [HellForgeBatchItem] {
        let data = try runner.run(arguments)
        do { return try HellForgeBatchItem.parseList(data) }
        catch { throw HellForgeError.unreadableOutput(command: command) }
    }
}
