import Foundation

/// Keeps a HellForge installation's mods in step with Liberty Loader's list,
/// through HellForge's CLI only.
///
/// Liberty Loader's mods go in as cosmetic packs (`HellForgePack`). Only mods
/// in the sync record are ever switched, reordered or removed: HellForge's own
/// mods and anything the player added there are left exactly as they are.
public struct HellForgeSync: Sendable {
    /// Which HellForge mod came from which Liberty Loader mod.
    public struct Record: Codable, Equatable, Sendable {
        public struct Entry: Codable, Equatable, Sendable {
            public var hellForgeID: String
            /// `HellForgePack.Source.stamp` when it was added.
            public var stamp: String
            public var name: String
        }

        /// Keyed by the Liberty Loader mod's UUID string.
        public var entries: [String: Entry] = [:]

        public init(entries: [String: Entry] = [:]) { self.entries = entries }

        public var hellForgeIDs: Set<String> { Set(entries.values.map(\.hellForgeID)) }
    }

    /// What the mod list should end up as, for one of Liberty Loader's mods.
    public struct Desired: Equatable, Sendable {
        public var id: String
        public var enabled: Bool
        public var choice: HellForgePack.Choice?

        public init(id: String, enabled: Bool, choice: HellForgePack.Choice?) {
            self.id = id
            self.enabled = enabled
            self.choice = choice
        }
    }

    /// Adds and removals, decided before anything changes.
    public struct AddPlan: Equatable, Sendable {
        public var add: [HellForgePack.Source] = []
        public var remove: [String] = []
        /// Liberty Loader mods left out, with why.
        public var skipped: [Skipped] = []
    }

    public struct Skipped: Equatable, Sendable {
        public var name: String
        public var reason: String
        /// The Liberty Loader mod, when the entry is about one.
        public var modID: UUID? = nil
    }

    public struct Report: Equatable, Sendable {
        public var added: [String] = []
        public var removed: [String] = []
        public var skipped: [Skipped] = []
        public var failed: [Skipped] = []
        /// Commands that switched, reordered or set options.
        public var changes = 0
        /// Includes Liberty Loader's manifests name that the mods do not have.
        public var droppedIncludes: [String: [String]] = [:]
        /// HellForge's own warnings about its mods folder, as `mods` prints them.
        public var problems: [String] = []

        public var changedAnything: Bool { !added.isEmpty || !removed.isEmpty || changes > 0 }
    }

    public let cli: HellForgeCLI
    public let recordURL: URL
    public let stagingDirectory: URL

    /// - Parameter stateDirectory: Liberty Loader's support folder.
    public init(installRoot: URL, stateDirectory: URL, runner: HellForgeCommandRunning? = nil) {
        cli = HellForgeCLI(installRoot: installRoot, runner: runner)
        let key = PatchDeployer.stableKey(for: installRoot)
        recordURL = stateDirectory.appendingPathComponent("hellforge-\(key).json")
        stagingDirectory = stateDirectory.appendingPathComponent("hellforge-staging-\(key)", isDirectory: true)
    }

    // MARK: Record

    public func loadRecord() -> Record {
        guard let data = try? Data(contentsOf: recordURL),
              let record = try? JSONDecoder().decode(Record.self, from: data) else { return Record() }
        return record
    }

    func save(_ record: Record) throws {
        try FileManager.default.createDirectory(at: recordURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(record).write(to: recordURL, options: .atomic)
    }

    // MARK: Planning (pure)

    /// Which mods to add (new, updated, or missing from HellForge) and which to
    /// remove (gone from Liberty Loader). `sources` is in Liberty Loader's order.
    public static func planAdds(current: HellForgeModList, record: Record,
                                sources: [HellForgePack.Source]) -> AddPlan {
        var plan = AddPlan()
        let present = Set(current.mods.map(\.id))
        let ours = record.hellForgeIDs
        let wanted = Set(sources.map { $0.id.uuidString })
        for (key, entry) in record.entries.sorted(by: { $0.key < $1.key }) where !wanted.contains(key) {
            if let mod = current.mod(id: entry.hellForgeID), mod.removable { plan.remove.append(entry.hellForgeID) }
        }
        for source in sources {
            let id = HellForgePack.packID(for: source.id)
            let original = HellForgePack.originalPackID(for: source)
            if original != id, !ours.contains(original), let existing = current.mod(id: original) {
                plan.skipped.append(Skipped(
                    name: source.name,
                    reason: String(localized: "already in HellForge as “\(existing.name)”"),
                    modID: source.id))
                continue
            }
            let entry = record.entries[source.id.uuidString]
            if !present.contains(id) || entry?.stamp != source.stamp || entry?.hellForgeID != id {
                plan.add.append(source)
            }
        }
        return plan
    }

    /// The switch, pack-option and order commands that make HellForge match
    /// `desired` (Liberty Loader's order, last wins). Mods not in `desired` are
    /// never named, except that `mod-order` keeps them after the listed ones.
    public static func settleCommands(current: HellForgeModList, desired: [Desired],
                                      commands: HellForgeCommands) -> [[String]] {
        let inHellForge = desired.filter { current.mod(id: $0.id) != nil }
        var result: [[String]] = []

        let turnOn = inHellForge.filter { $0.enabled && current.mod(id: $0.id)?.enabled == false }.map(\.id)
        let turnOff = inHellForge.filter { !$0.enabled && current.mod(id: $0.id)?.enabled == true }.map(\.id)
        if !turnOn.isEmpty { result.append(commands.setEnabled(ids: turnOn, on: true)) }
        if !turnOff.isEmpty { result.append(commands.setEnabled(ids: turnOff, on: false)) }

        for want in inHellForge {
            guard let choice = want.choice, let options = current.mod(id: want.id)?.options else { continue }
            for option in options {
                let on = !choice.off.contains(option.name)
                let variant = choice.variants[option.name].flatMap { name in
                    option.variants?.contains(name) == true ? name : nil
                }
                let switchIt = option.on != on
                let pickIt = variant != nil && option.effectiveVariant != variant
                if switchIt || pickIt {
                    result.append(commands.packOption(id: want.id, option: option.name,
                                                      on: switchIt ? on : nil, variant: pickIt ? variant : nil))
                }
            }
        }

        // HellForge's list is top first and the top mod wins; Liberty Loader's last mod wins.
        let wantedOrder = inHellForge.reversed().map(\.id)
        let wantedSet = Set(wantedOrder)
        let currentOrder = current.mods.map(\.id).filter { wantedSet.contains($0) }
        if wantedOrder.count > 1, currentOrder != wantedOrder {
            result.append(commands.order(ids: wantedOrder))
        }
        return result
    }

    // MARK: Running

    /// Brings HellForge in line with `sources` (Liberty Loader's mods, in load order).
    public func sync(_ sources: [HellForgePack.Source]) throws -> Report {
        var report = Report()
        var record = loadRecord()
        var current = try cli.mods()

        // Lay every mod out first: one that can't be a pack must not be added,
        // since one bad file refuses a whole `mod-add`.
        var layouts: [UUID: HellForgePack.Layout] = [:]
        var usable: [HellForgePack.Source] = []
        for source in sources {
            do {
                let layout = try HellForgePack.layout(for: source)
                layouts[source.id] = layout
                if !layout.droppedIncludes.isEmpty { report.droppedIncludes[source.name] = layout.droppedIncludes }
                usable.append(source)
            } catch {
                report.skipped.append(Skipped(name: source.name, reason: Self.describe(error), modID: source.id))
            }
        }

        let plan = Self.planAdds(current: current, record: record, sources: usable)
        report.skipped += plan.skipped

        if !plan.remove.isEmpty {
            let items = try cli.remove(ids: plan.remove)
            for item in items {
                if let error = item.error {
                    report.failed.append(Skipped(name: name(of: item.id, in: record), reason: error))
                } else {
                    report.removed.append(name(of: item.id, in: record))
                    record.entries = record.entries.filter { $0.value.hellForgeID != item.id }
                }
            }
            try save(record)
        }

        if !plan.add.isEmpty {
            defer { try? FileManager.default.removeItem(at: stagingDirectory) }
            var staged: [(HellForgePack.Source, URL)] = []
            for source in plan.add {
                guard let layout = layouts[source.id] else { continue }
                do {
                    staged.append((source, try HellForgePack.stage(source, layout: layout, in: stagingDirectory)))
                } catch {
                    report.failed.append(Skipped(name: source.name, reason: Self.describe(error)))
                }
            }
            for (source, result) in add(staged) {
                switch result {
                case .success(let id):
                    record.entries[source.id.uuidString] = Record.Entry(hellForgeID: id, stamp: source.stamp, name: source.name)
                    report.added.append(source.name)
                case .failure(let error):
                    report.failed.append(Skipped(name: source.name, reason: Self.describe(error)))
                }
            }
            try save(record)
        }

        if !plan.remove.isEmpty || !plan.add.isEmpty { current = try cli.mods() }

        let skippedIDs = Set(report.skipped.compactMap(\.modID))
        let desired = sources.compactMap { source -> Desired? in
            guard !skippedIDs.contains(source.id),
                  let id = record.entries[source.id.uuidString]?.hellForgeID else { return nil }
            return Desired(id: id, enabled: source.enabled, choice: layouts[source.id]?.choice)
        }
        for command in Self.settleCommands(current: current, desired: desired, commands: cli.commands) {
            _ = try cli.runner.run(command)
            report.changes += 1
        }
        report.problems = current.problems
        return report
    }

    /// Removes every mod Liberty Loader added; HellForge's own are untouched.
    public func removeAll() throws -> Report {
        var report = Report()
        var record = loadRecord()
        let current = try cli.mods()
        let ids = record.entries.values.map(\.hellForgeID).filter { current.mod(id: $0)?.removable == true }.sorted()
        var kept = Set<String>()
        for item in try cli.remove(ids: ids) {
            if let error = item.error {
                report.failed.append(Skipped(name: name(of: item.id, in: record), reason: error))
                kept.insert(item.id)
            } else {
                report.removed.append(name(of: item.id, in: record))
            }
        }
        record.entries = record.entries.filter { kept.contains($0.value.hellForgeID) }
        try save(record)
        return report
    }

    /// Adds every staged pack with one `mod-add`. When HellForge refuses the
    /// whole list (one file it can't read refuses them all), each is added on
    /// its own so the good ones still go in.
    private func add(_ staged: [(HellForgePack.Source, URL)]) -> [(HellForgePack.Source, Result<String, Error>)] {
        guard !staged.isEmpty else { return [] }
        func match(_ items: [HellForgeBatchItem], for batch: [(HellForgePack.Source, URL)])
            -> [(HellForgePack.Source, Result<String, Error>)] {
            batch.enumerated().map { index, entry in
                let expected = HellForgePack.packID(for: entry.0.id)
                let item = items.first { $0.id == expected } ?? (items.count == batch.count ? items[index] : nil)
                guard let item else {
                    return (entry.0, .failure(HellForgeError.unreadableOutput(command: "mod-add")))
                }
                if let error = item.error {
                    return (entry.0, .failure(HellForgeError.commandFailed(command: "mod-add", message: error)))
                }
                return (entry.0, .success(item.id))
            }
        }
        do {
            return match(try cli.add(files: staged.map(\.1)), for: staged)
        } catch {
            guard staged.count > 1 else { return [(staged[0].0, .failure(error))] }
            return staged.flatMap { entry -> [(HellForgePack.Source, Result<String, Error>)] in
                do { return match(try cli.add(files: [entry.1]), for: [entry]) }
                catch { return [(entry.0, .failure(error))] }
            }
        }
    }

    private func name(of hellForgeID: String, in record: Record) -> String {
        record.entries.values.first { $0.hellForgeID == hellForgeID }?.name ?? hellForgeID
    }

    static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
