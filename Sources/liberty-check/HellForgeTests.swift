import Foundation
@testable import LibertyCore

/// The HellForge target: finding an installation, reading its CLI's JSON,
/// building its commands, and turning Liberty Loader's mods into packs.
final class HellForgeTests: TempDirTestCase {
    let hashA = "9ba626afa44a3aa3"
    let hashB = "2e24ba9dd702da5c"
    let root = URL(fileURLWithPath: "/HF/Documents/HellForge")

    // MARK: Fixtures

    /// Trimmed from a real `mods` answer: a bundled gameplay mod, a zip mod and a pack.
    let modsJSON = """
    {
      "mods": [
        {"id": "hellforge.editor", "name": "HellForge Editor", "version": "0.4.2", "description": "x",
         "enabled": true, "unsupported": null, "build": null, "premium": [], "url": null, "icon": null,
         "group": "gameplay", "tags": ["code", "native", "bundled"], "folder": "/m/hellforge-editor",
         "archive": null, "removable": false, "options": null},
        {"id": "riggs.apache-air-support", "name": "Apache Air Support", "version": "1.1.2", "description": "",
         "enabled": true, "unsupported": null, "build": null, "premium": [], "url": null, "icon": null,
         "group": "gameplay", "tags": ["code", "data"], "folder": "/m/.unpacked/a", "archive": "/m/a.zip",
         "removable": true, "options": null},
        {"id": "pack.11111111-2222-3333-4444-555555555555", "name": "Weapons", "version": "", "description": "",
         "enabled": false, "group": "cosmetic", "tags": ["pack"], "folder": "/m/Weapons (Liberty Loader)",
         "archive": null, "removable": true,
         "options": [{"name": "Rifle", "on": true, "variants": ["Loud", "Quiet"], "picked": null},
                     {"name": "Pistol", "on": false, "variants": null, "picked": null}]}
      ],
      "problems": ["a problem"],
      "modlist": "d8d16baf",
      "settings": "/m/hellforge-mods.json"
    }
    """

    private func modList() throws -> HellForgeModList {
        try JSONDecoder().decode(HellForgeModList.self, from: Data(modsJSON.utf8))
    }

    private func patchMod(_ name: String, files: [String], manifest: String? = nil) throws -> URL {
        let folder = tmp.appendingPathComponent("lib/\(name)", isDirectory: true)
        for file in files { try write("lib/\(name)/\(file)") }
        if let manifest { try write("lib/\(name)/manifest.json", manifest) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func source(_ folder: URL, id: UUID = UUID(), name: String? = nil, enabled: Bool = true,
                        options: Set<Int> = [], subs: [Int: Int] = [:]) throws -> HellForgePack.Source {
        let manifestURL = folder.appendingPathComponent("manifest.json")
        let manifest = FileManager.default.fileExists(atPath: manifestURL.path) ? try ModManifest.load(from: manifestURL) : nil
        return HellForgePack.Source(id: id, name: name ?? manifest?.name ?? folder.lastPathComponent, enabled: enabled,
                                    folder: folder, manifest: manifest, chosenOptions: options, chosenSubOptions: subs)
    }

    // MARK: JSON

    func testParsesModList() throws {
        let list = try modList()
        XCTAssertEqual(list.mods.map(\.id), ["hellforge.editor", "riggs.apache-air-support",
                                             "pack.11111111-2222-3333-4444-555555555555"])
        XCTAssertEqual(list.problems, ["a problem"])
        let editor = try XCTUnwrap(list.mod(id: "hellforge.editor"))
        XCTAssertFalse(editor.removable)
        XCTAssertEqual(editor.tags, ["code", "native", "bundled"])
        XCTAssertNil(editor.options)
        let pack = try XCTUnwrap(list.mods.last)
        XCTAssertFalse(pack.enabled)
        XCTAssertEqual(pack.group, "cosmetic")
        XCTAssertEqual(pack.options?.count, 2)
        XCTAssertEqual(pack.options?[0].variants, ["Loud", "Quiet"])
        XCTAssertEqual(pack.options?[0].effectiveVariant, "Loud") // picked null: HellForge uses the first
        XCTAssertNil(pack.options?[1].effectiveVariant)
        XCTAssertFalse(pack.options?[1].on ?? true)
    }

    func testParsesBatchAndSingleAnswers() throws {
        let many = """
        {"done": 1, "failed": 1, "mods": [
          {"id": "pack.a", "name": "A", "version": "", "installed": "/m/A", "replaced": null, "error": null},
          {"id": "pack.b", "name": "B", "version": "", "installed": null, "replaced": null, "error": "in use"}]}
        """
        let items = try HellForgeBatchItem.parseList(Data(many.utf8))
        XCTAssertEqual(items, [HellForgeBatchItem(id: "pack.a", path: "/m/A"),
                               HellForgeBatchItem(id: "pack.b", error: "in use")])

        let single = #"{"id": "pack.a", "name": "A", "version": "", "installed": "/m/A", "replaced": "/m/old"}"#
        XCTAssertEqual(try HellForgeBatchItem.parseList(Data(single.utf8)), [HellForgeBatchItem(id: "pack.a", path: "/m/A")])

        let removed = #"{"done": 1, "failed": 0, "mods": [{"id": "pack.a", "removed": "/m/A", "error": null}]}"#
        XCTAssertEqual(try HellForgeBatchItem.parseList(Data(removed.utf8)), [HellForgeBatchItem(id: "pack.a", path: "/m/A")])

        XCTAssertThrowsError(try HellForgeBatchItem.parseList(Data("HellForge: no".utf8)))
    }

    func testErrorReasonDropsPrefix() {
        XCTAssertEqual(HellForgeProcessRunner.reason(from: Data("HellForge: A HellForge session is running.\n".utf8)),
                       "A HellForge session is running.")
        XCTAssertEqual(HellForgeProcessRunner.reason(from: Data("something else".utf8)), "something else")
    }

    // MARK: Commands

    func testCommandBuilding() {
        let c = HellForgeCommands(installRoot: root)
        let install = ["--install", "/HF/Documents/HellForge"]
        XCTAssertEqual(c.mods(), ["mods"] + install)
        XCTAssertEqual(c.add(files: [URL(fileURLWithPath: "/s/A/manifest.json"), URL(fileURLWithPath: "/s/B b/manifest.json")]),
                       ["mod-add"] + install + ["--file", "/s/A/manifest.json", "--file", "/s/B b/manifest.json"])
        XCTAssertEqual(c.remove(ids: ["pack.a", "pack.b"]), ["mod-remove"] + install + ["--ids", "pack.a,pack.b"])
        XCTAssertEqual(c.setEnabled(ids: ["pack.a"], on: true), ["mod-switch"] + install + ["--ids", "pack.a", "--on", "yes"])
        XCTAssertEqual(c.setEnabled(ids: ["pack.a", "pack.b"], on: false),
                       ["mod-switch"] + install + ["--ids", "pack.a,pack.b", "--on", "no"])
        XCTAssertEqual(c.order(ids: ["pack.b", "pack.a"]), ["mod-order"] + install + ["--ids", "pack.b,pack.a"])
        XCTAssertEqual(c.packOption(id: "pack.a", option: "Rifle, long", on: false, variant: nil),
                       ["mod-pack"] + install + ["--id", "pack.a", "--option", "Rifle, long", "--on", "no"])
        XCTAssertEqual(c.packOption(id: "pack.a", option: "Rifle", on: nil, variant: "Quiet"),
                       ["mod-pack"] + install + ["--id", "pack.a", "--option", "Rifle", "--variant", "Quiet"])
    }

    // MARK: Detection

    func testScannerFindsInstallationWithNativeCLI() throws {
        let prefix = tmp.appendingPathComponent("pfx")
        let hf = "pfx/drive_c/users/crossover/Documents/HellForge"
        try write("\(hf)/hellforge-install.json", #"{"schemaVersion": 1, "buildId": "25480438"}"#)
        let cli = try write("\(hf)/app/cli-macos/HellForge.Cli", "#!/bin/sh\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        // Not installations: no marker, or a marker without the native CLI.
        try write("pfx/drive_c/users/Public/Documents/HellForge/hellforge-install.json", "{}")
        try write("pfx/drive_c/users/other/HellForge/bts-install.json", "{}")

        let found = HellForgeScanner(prefixes: [prefix]).installs()
        XCTAssertEqual(found.count, 1)
        let paths = try XCTUnwrap(found.first)
        XCTAssertEqual(paths.source, .hellForge)
        XCTAssertEqual(paths.hellForgeRoot?.standardizedFileURL, tmp.appendingPathComponent(hf).standardizedFileURL)
        XCTAssertEqual(paths.gameRoot.lastPathComponent, "game")
        XCTAssertEqual(paths.bottleURL, prefix)
        XCTAssertFalse(paths.source.deploysIntoDataFolder)
        XCTAssertFalse(paths.source.canLaunchThroughCrossOver)
        XCTAssertFalse(paths.source.hasSteamAppManifest)
        XCTAssertEqual(InstallSource.hellForge.displayName, "HellForge")

        XCTAssertTrue(HellForgeScanner(prefixes: [tmp.appendingPathComponent("missing")]).installs().isEmpty)
    }

    func testOtherSourcesStillDeployIntoData() {
        XCTAssertTrue(InstallSource.crossOver.deploysIntoDataFolder)
        XCTAssertTrue(InstallSource.obelisk.deploysIntoDataFolder)
        let obelisk = GamePaths(obeliskGameRoot: URL(fileURLWithPath: "/G"), prefixRoot: URL(fileURLWithPath: "/P"))
        XCTAssertNil(obelisk.hellForgeRoot)
        XCTAssertEqual(obelisk.dataDir.path, "/G/data")
    }

    // MARK: Packs

    func testSlugMatchesHellForge() {
        // The id HellForge gave this pack in a real installation.
        XCTAssertEqual(HellForgePack.slug("Grindor Voice 3451 1.3 2026-08-10T08-15Z rD9lA2d5q"),
                       "grindor-voice-3451-1-3-2026-08-10t08-15z-rd9la2d5q")
        XCTAssertEqual(HellForgePack.slug("  !!  "), "pack")
        XCTAssertEqual(HellForgePack.slug("Über -- Mod"), "ber----mod") // hyphens are kept, as in HellForge
        XCTAssertEqual(HellForgePack.slug(String(repeating: "ab ", count: 40)).count, 58)
        let id = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        XCTAssertEqual(HellForgePack.packID(for: id), "pack.11111111-2222-3333-4444-555555555555")
    }

    func testLayoutMapsOptionsAndChoice() throws {
        let manifest = """
        {"Version": 1, "Guid": "abc", "Name": "Weapons", "Description": "d", "Options": [
          {"Name": "Rifle", "Include": ["Rifle"], "SubOptions": [
             {"Name": "Loud", "Include": ["Rifle/Loud"]}, {"Name": "Loud", "Include": ["Rifle\\\\Quiet"]}]},
          {"Name": "Rifle", "Include": ["Rifle2", "Missing"]},
          {"Name": "", "Include": ["../Outside"]}
        ]}
        """
        let folder = try patchMod("weapons", files: ["\(hashA).patch_0", "Rifle/\(hashA).patch_0",
                                                     "Rifle/Loud/\(hashA).patch_0", "Rifle/Quiet/\(hashA).patch_0",
                                                     "Rifle2/\(hashB).patch_0"], manifest: manifest)
        let layout = try HellForgePack.layout(for: try source(folder, options: [0], subs: [0: 1]))

        XCTAssertEqual(layout.manifest.options.map(\.name), ["Rifle", "Rifle (2)", "Option 3"])
        XCTAssertEqual(layout.manifest.options[0].include, ["Rifle"])
        XCTAssertEqual(layout.manifest.options[0].subOptions?.map(\.name), ["Loud", "Loud (2)"])
        XCTAssertEqual(layout.manifest.options[0].subOptions?[1].include, ["Rifle/Quiet"])
        XCTAssertEqual(layout.manifest.options[1].include, ["Rifle2"])
        XCTAssertEqual(layout.manifest.options[2].include, [])
        XCTAssertEqual(layout.droppedIncludes, ["Missing", "../Outside"])
        XCTAssertEqual(layout.choice, HellForgePack.Choice(off: ["Rifle (2)", "Option 3"], variants: ["Rifle": "Loud (2)"]))
        // Liberty Loader deploys only option folders, so the root patch goes aside.
        XCTAssertEqual(layout.rootPatchesToMove, ["\(hashA).patch_0"])
    }

    func testLayoutOfLegacyManifestAndNoSelection() throws {
        let folder = try patchMod("legacy", files: ["A/\(hashA).patch_0", "B/\(hashB).patch_0"],
                                  manifest: #"{"Name": "Legacy", "Options": ["A", "B"]}"#)
        let layout = try HellForgePack.layout(for: try source(folder))
        XCTAssertEqual(layout.manifest.options.map(\.name), ["A", "B"])
        XCTAssertEqual(layout.manifest.options.map(\.include), [["A"], ["B"]])
        // Nothing chosen yet means the first option, as Liberty Loader deploys it.
        XCTAssertEqual(layout.choice?.off, ["B"])
    }

    func testLayoutWithoutManifest() throws {
        let flat = try patchMod("flat", files: ["\(hashA).patch_0", "\(hashA).patch_0.stream"])
        let flatLayout = try HellForgePack.layout(for: try source(flat))
        XCTAssertTrue(flatLayout.manifest.options.isEmpty)
        XCTAssertNil(flatLayout.choice)

        let nested = try patchMod("nested", files: ["\(hashA).patch_0", "x/\(hashA).patch_0", "x/y/\(hashB).patch_0"])
        let nestedLayout = try HellForgePack.layout(for: try source(nested))
        XCTAssertEqual(nestedLayout.manifest.options.map(\.name), [HellForgePack.allFilesOption])
        XCTAssertEqual(nestedLayout.manifest.options.first?.include, ["x", "x/y"])
        XCTAssertEqual(nestedLayout.choice, HellForgePack.Choice())

        let empty = try patchMod("empty", files: ["readme.txt"])
        XCTAssertThrowsError(try HellForgePack.layout(for: try source(empty)))
    }

    func testStageWritesHellForgeManifest() throws {
        let manifest = #"{"Version": 1, "Name": "Caps", "Options": [{"Name": "One", "Include": ["one"]}]}"#
        let folder = try patchMod("caps", files: ["9BA626AFA44A3AA3.patch_0", "one/9BA626AFA44A3AA3.patch_0.gpu_resources",
                                                  "one/9BA626AFA44A3AA3.patch_0", "hellforge-mod.json"], manifest: manifest)
        let id = UUID()
        let src = try source(folder, id: id, name: "Caps: the / mod")
        let layout = try HellForgePack.layout(for: src)
        let manifestURL = try HellForgePack.stage(src, layout: layout, in: tmp.appendingPathComponent("staging"))
        let staged = manifestURL.deletingLastPathComponent()

        XCTAssertEqual(staged.lastPathComponent, "Caps- the - mod (Liberty Loader)")
        XCTAssertEqual(files(in: staged.appendingPathComponent("one")), ["\(hashA).patch_0", "\(hashA).patch_0.gpu_resources"])
        XCTAssertEqual(files(in: staged.appendingPathComponent(HellForgePack.unusedRootFolder)), ["\(hashA).patch_0"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.appendingPathComponent("hellforge-mod.json").path))
        // The source mod is untouched.
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("9BA626AFA44A3AA3.patch_0").path))

        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
        XCTAssertEqual(json["Version"] as? Int, 1)
        XCTAssertEqual(json["Guid"] as? String, id.uuidString.lowercased())
        XCTAssertEqual(json["Name"] as? String, "Caps: the / mod")
        let options = try XCTUnwrap(json["Options"] as? [[String: Any]])
        XCTAssertEqual(options.first?["Name"] as? String, "One")
        XCTAssertEqual(options.first?["Include"] as? [String], ["one"])
    }

    // MARK: Planning

    func testPlanAddsUpdatesRemovesAndSkipsDuplicates() throws {
        let kept = UUID(), updated = UUID(), new = UUID(), gone = UUID()
        let grindorFolder = try patchMod("Grindor Voice 3451", files: ["\(hashA).patch_0"])
        let folderA = try patchMod("a", files: ["\(hashA).patch_0"])
        let list = HellForgeModList(mods: [
            HellForgeMod(id: "riggs.apache-air-support", name: "Apache", enabled: true, group: "gameplay", tags: ["code"]),
            HellForgeMod(id: HellForgePack.packID(for: kept), name: "Kept", enabled: true),
            HellForgeMod(id: HellForgePack.packID(for: updated), name: "Updated", enabled: true),
            HellForgeMod(id: HellForgePack.packID(for: gone), name: "Gone", enabled: true),
            HellForgeMod(id: "pack.grindor-voice-3451", name: "Grindor (added in HellForge)", enabled: true),
        ])
        let sources = [
            HellForgePack.Source(id: kept, name: "Kept", enabled: true, folder: folderA, folderName: "K"),
            HellForgePack.Source(id: updated, name: "Updated", enabled: true, folder: folderA, folderName: "U2"),
            HellForgePack.Source(id: new, name: "New", enabled: false, folder: folderA, folderName: "N"),
            HellForgePack.Source(id: UUID(), name: "Grindor Voice 3451", enabled: true, folder: grindorFolder),
        ]
        func entry(_ id: UUID, _ stamp: String) -> HellForgeSync.Record.Entry {
            .init(hellForgeID: HellForgePack.packID(for: id), stamp: "\(HellForgePack.formatVersion):\(stamp)", name: stamp)
        }
        let record = HellForgeSync.Record(entries: [
            kept.uuidString: entry(kept, "K"),
            updated.uuidString: entry(updated, "U1"),
            gone.uuidString: entry(gone, "G"),
        ])
        let plan = HellForgeSync.planAdds(current: list, record: record, sources: sources)
        XCTAssertEqual(plan.add.map(\.name), ["Updated", "New"])
        XCTAssertEqual(plan.remove, [HellForgePack.packID(for: gone)])
        XCTAssertEqual(plan.skipped.map(\.name), ["Grindor Voice 3451"])
    }

    func testSettleCommandsSwitchesPicksAndOrdersOnlyOurMods() throws {
        let list = try modList()
        let pack = "pack.11111111-2222-3333-4444-555555555555"
        let other = HellForgeMod(id: "pack.other", name: "Other", enabled: true)
        var current = list
        current.mods.insert(other, at: 0)
        let c = HellForgeCommands(installRoot: root)

        let desired = [
            HellForgeSync.Desired(id: "pack.other", enabled: false, choice: nil),
            HellForgeSync.Desired(id: pack, enabled: true,
                                  choice: HellForgePack.Choice(off: ["Rifle"], variants: ["Rifle": "Quiet"])),
            HellForgeSync.Desired(id: "pack.not-in-hellforge", enabled: true, choice: nil),
        ]
        let commands = HellForgeSync.settleCommands(current: current, desired: desired, commands: c)
        XCTAssertEqual(commands, [
            c.setEnabled(ids: [pack], on: true),
            c.setEnabled(ids: ["pack.other"], on: false),
            c.packOption(id: pack, option: "Rifle", on: false, variant: "Quiet"),
            c.packOption(id: pack, option: "Pistol", on: true, variant: nil),
            // Liberty Loader's last mod wins, HellForge's top mod does.
            c.order(ids: [pack, "pack.other"]),
        ])
        for command in commands {
            XCTAssertFalse(command.contains { $0.contains("apache") || $0.contains("hellforge.editor") })
        }

        // Already matching: nothing to do.
        let settled = HellForgeModList(mods: [
            HellForgeMod(id: "pack.b", name: "B", enabled: true),
            HellForgeMod(id: "riggs.apache-air-support", name: "Apache", enabled: true, group: "gameplay"),
            HellForgeMod(id: "pack.a", name: "A", enabled: false,
                         options: [.init(name: "X", on: true, variants: ["1", "2"], picked: nil)]),
        ])
        XCTAssertEqual(HellForgeSync.settleCommands(current: settled, desired: [
            .init(id: "pack.a", enabled: false, choice: HellForgePack.Choice(variants: ["X": "1"])),
            .init(id: "pack.b", enabled: true, choice: nil),
        ], commands: c), [])
    }

    // MARK: End to end, against a fake CLI

    func testSyncDrivesTheCLI() throws {
        let fake = FakeHellForge(mods: [
            HellForgeMod(id: "riggs.apache-air-support", name: "Apache", enabled: true, group: "gameplay", tags: ["code"]),
        ])
        let state = tmp.appendingPathComponent("state")
        let sync = HellForgeSync(installRoot: root, stateDirectory: state, runner: fake)
        let a = UUID(), b = UUID()
        let folderA = try patchMod("a", files: ["\(hashA).patch_0"])
        let folderB = try patchMod("b", files: ["one/\(hashB).patch_0", "two/\(hashB).patch_0"],
                                   manifest: #"{"Version": 1, "Name": "B", "Options": [{"Name": "One", "Include": ["one"]}, {"Name": "Two", "Include": ["two"]}]}"#)
        var sources = [
            try source(folderA, id: a, name: "A"),
            try source(folderB, id: b, name: "B", enabled: false, options: [1]),
        ]

        let report = try sync.sync(sources)
        XCTAssertEqual(report.added, ["A", "B"])
        XCTAssertEqual(fake.commands.map(\.first), ["mods", "mod-add", "mods", "mod-switch", "mod-pack", "mod-order"])
        XCTAssertEqual(fake.commands[1].filter { $0 == "--file" }.count, 2)
        XCTAssertEqual(fake.list.mods.map(\.id), [HellForgePack.packID(for: b), HellForgePack.packID(for: a),
                                                  "riggs.apache-air-support"])
        XCTAssertEqual(fake.list.mod(id: HellForgePack.packID(for: b))?.enabled, false)
        XCTAssertEqual(fake.list.mod(id: HellForgePack.packID(for: b))?.options?.map(\.on), [false, true])
        XCTAssertEqual(fake.list.mod(id: "riggs.apache-air-support")?.enabled, true)
        XCTAssertEqual(sync.loadRecord().entries[a.uuidString]?.hellForgeID, HellForgePack.packID(for: a))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sync.stagingDirectory.path))

        // Nothing changed: one read, no writes. HellForge's warnings are passed on.
        fake.commands = []
        fake.list.problems = ["Chef Shared Loader needs Bingus Shared Loader."]
        XCTAssertEqual(try sync.sync(sources).problems, ["Chef Shared Loader needs Bingus Shared Loader."])
        fake.commands = []
        XCTAssertFalse(try sync.sync(sources).changedAnything)
        XCTAssertEqual(fake.commands.map(\.first), ["mods"])

        // A mod uninstalled from Liberty Loader leaves HellForge too.
        fake.commands = []
        sources.removeFirst()
        let removal = try sync.sync(sources)
        XCTAssertEqual(removal.removed, ["A"])
        XCTAssertEqual(fake.commands.map(\.first), ["mods", "mod-remove", "mods"])
        XCTAssertNil(sync.loadRecord().entries[a.uuidString])

        // Removing everything only touches Liberty Loader's mods.
        fake.commands = []
        XCTAssertEqual(try sync.removeAll().removed, ["B"])
        XCTAssertEqual(fake.list.mods.map(\.id), ["riggs.apache-air-support"])
        XCTAssertTrue(sync.loadRecord().entries.isEmpty)
        for command in fake.commands {
            XCTAssertFalse(command.contains { $0.contains("apache") })
        }
    }

    func testRefusedBatchFallsBackToOneByOne() throws {
        let fake = FakeHellForge(mods: [])
        fake.refuseFilesContaining = "Bad"
        let sync = HellForgeSync(installRoot: root, stateDirectory: tmp.appendingPathComponent("state"), runner: fake)
        let good = try source(try patchMod("good", files: ["\(hashA).patch_0"]), name: "Good")
        let bad = try source(try patchMod("bad", files: ["\(hashB).patch_0"]), name: "Bad")
        let report = try sync.sync([good, bad])
        XCTAssertEqual(report.added, ["Good"])
        XCTAssertEqual(report.failed.map(\.name), ["Bad"])
        XCTAssertEqual(fake.commands.filter { $0.first == "mod-add" }.count, 3)
    }
}

/// A stand-in for HellForge.Cli that keeps a mod list and answers as the real one does.
final class FakeHellForge: HellForgeCommandRunning, @unchecked Sendable {
    var list: HellForgeModList
    var commands: [[String]] = []
    /// `mod-add` refuses a whole list naming a file whose path contains this.
    var refuseFilesContaining: String?

    init(mods: [HellForgeMod]) { list = HellForgeModList(mods: mods) }

    func run(_ arguments: [String]) throws -> Data {
        commands.append(arguments)
        func value(_ flag: String) -> String? {
            arguments.firstIndex(of: flag).map { arguments[$0 + 1] }
        }
        let ids = value("--ids")?.split(separator: ",").map(String.init) ?? []
        switch arguments.first {
        case "mods":
            return try encode(list)
        case "mod-add":
            let files = arguments.indices.filter { arguments[$0] == "--file" }.map { arguments[$0 + 1] }
            if let refuse = refuseFilesContaining, files.contains(where: { $0.contains(refuse) }) {
                throw HellForgeError.commandFailed(command: "mod-add", message: "not a mod")
            }
            var items: [[String: Any]] = []
            for file in files {
                let json = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: file))) as! [String: Any]
                let id = "pack." + (json["Guid"] as! String)
                let options = (json["Options"] as? [[String: Any]] ?? []).map {
                    HellForgeMod.PackOption(name: $0["Name"] as! String, on: true,
                                            variants: ($0["SubOptions"] as? [[String: Any]])?.map { $0["Name"] as! String })
                }
                let mod = HellForgeMod(id: id, name: json["Name"] as! String, enabled: true, options: options)
                if let i = list.mods.firstIndex(where: { $0.id == id }) { list.mods[i] = mod } else { list.mods.append(mod) }
                items.append(["id": id, "installed": file, "error": NSNull()])
            }
            return try JSONSerialization.data(withJSONObject: ["done": items.count, "failed": 0, "mods": items])
        case "mod-switch":
            let on = value("--on") == "yes"
            for i in list.mods.indices where ids.contains(list.mods[i].id) { list.mods[i].enabled = on }
            return Data("{}".utf8)
        case "mod-pack":
            let id = value("--id")!, option = value("--option")!
            if let i = list.mods.firstIndex(where: { $0.id == id }),
               let j = list.mods[i].options?.firstIndex(where: { $0.name == option }) {
                if let on = value("--on") { list.mods[i].options![j].on = on == "yes" }
                if let variant = value("--variant") { list.mods[i].options![j].picked = variant }
            }
            return Data("{}".utf8)
        case "mod-order":
            let listed = ids.compactMap { id in list.mods.first { $0.id == id } }
            list.mods = listed + list.mods.filter { !ids.contains($0.id) }
            return Data("{}".utf8)
        case "mod-remove":
            let items = ids.map { ["id": $0, "removed": "/m/\($0)", "error": NSNull()] as [String: Any] }
            list.mods.removeAll { ids.contains($0.id) }
            return try JSONSerialization.data(withJSONObject: ["done": items.count, "failed": 0, "mods": items])
        default:
            throw HellForgeError.commandFailed(command: arguments.first ?? "", message: "unexpected")
        }
    }

    private func encode(_ list: HellForgeModList) throws -> Data {
        let mods: [[String: Any]] = list.mods.map { mod in
            var dict: [String: Any] = ["id": mod.id, "name": mod.name, "enabled": mod.enabled,
                                       "group": mod.group ?? NSNull(), "tags": mod.tags, "removable": mod.removable]
            dict["options"] = mod.options.map { options in
                options.map { ["name": $0.name, "on": $0.on, "variants": $0.variants ?? NSNull(),
                               "picked": $0.picked ?? NSNull()] as [String: Any] }
            } ?? NSNull()
            return dict
        }
        return try JSONSerialization.data(withJSONObject: ["mods": mods, "problems": list.problems])
    }
}
