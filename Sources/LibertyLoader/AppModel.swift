import AppKit
import LibertyCore
import Observation
import SwiftUI

@MainActor
@Observable
final class AppModel {
    // MARK: Environment
    var crossOver: CrossOverInstall?
    var bottles: [Bottle] = []
    /// Every install from every source. `bottles` is still populated because
    /// CrossOver-only screens (bottle config, registry, DirectX report) need it.
    var installs: [GameInstall] = []
    /// Identifies the chosen install. Historically a bottle path; now a game
    /// root, since Obelisk installs have no bottle. `InstallScanner.resolve`
    /// accepts both so an upgrade keeps pointing at the same install.
    var selectedBottlePath: String? {
        didSet { UserDefaults.standard.set(selectedBottlePath, forKey: Keys.bottle) }
    }
    var crossOverPath: String? {
        didSet { UserDefaults.standard.set(crossOverPath, forKey: Keys.crossOver) }
    }
    var launchArguments: String {
        didSet { UserDefaults.standard.set(launchArguments, forKey: Keys.launchArgs) }
    }
    var directX: DirectXVersion {
        didSet { UserDefaults.standard.set(directX.rawValue, forKey: Keys.directX) }
    }

    // MARK: State
    var mods: [InstalledMod] = []
    var conflicts: [String: [String]] = [:]
    var isGameRunning = false
    var gameUpdatedSinceLastSync = false
    var statusMessage: String?
    var errorMessage: String?
    var showImporter = false
    /// Set when a free Nexus account needs to finish an install on Nexus's own
    /// page. ContentView presents it; see NexusWebSheet for why.
    var nexusWebInstall: NexusModSummary?
    var isSteamRunning = false

    // Launch watchdog: set when a launch never produced a running game.
    var showStuckPrompt = false
    var watchdog = LaunchWatchdog()

    // Playtime
    var playtime = PlaytimeRecord()

    // Galactic War
    var war: WarStatus?
    var warUnavailable = false
    var lastWarUpdate: Date?

    // Crash helper
    var crashDetector = CrashDetector()
    var crashReport: CrashReport?

    // Setup assistant
    var showSetup = false

    // HellForge target (see AppModel+HellForge.swift)
    var isSyncingHellForge = false
    var hellForgeSyncPending = false
    var openHellForgeAfterSync = false

    // Discord
    var discordEnabled: Bool {
        didSet { UserDefaults.standard.set(discordEnabled, forKey: Keys.discordEnabled); updateDiscord() }
    }
    var discordAppID: String {
        didSet { UserDefaults.standard.set(discordAppID, forKey: Keys.discordAppID); discord = nil; updateDiscord() }
    }
    var discord: DiscordRPC?
    var gameStartedAt: Date?

    // Mod guide sheet
    var guideModID: UUID?

    // Caches filled by reloadMods so views never touch the disk while scrolling.
    var manifestCache: [UUID: ModManifest] = [:]
    var previewCache: [UUID: URL] = [:]
    /// What each mod ships, so the list can flag the ones that run code.
    /// Filled in `reloadMods`; inspecting every installed mod takes a few
    /// milliseconds, so it belongs with the other disk lookups rather than
    /// in a view body.
    var cosmeticCache: [UUID: CosmeticCheck.Report] = [:]

    // Automation
    var autoApplyMods: Bool {
        didSet { UserDefaults.standard.set(autoApplyMods, forKey: Keys.autoApply) }
    }
    var autoInstallRequirements: Bool {
        didSet { UserDefaults.standard.set(autoInstallRequirements, forKey: Keys.autoRequirements) }
    }
    var memoryWarnings: Bool {
        didSet { UserDefaults.standard.set(memoryWarnings, forKey: Keys.memoryWarnings) }
    }
    var isAutoInstalling = false

    // Memory watchdog
    var gameMemory: UInt64?
    var memoryAlert = MemoryAlertState()
    var gameMemoryLevel: MemoryLevel {
        gameMemory.map { MemoryLevel(footprint: $0, physical: SystemInfo.memoryBytes) } ?? .normal
    }
    /// Requirements already tried this session, so a failing download isn't retried in a loop.
    var attemptedRequirements: Set<Int> = []
    /// Nexus pages already opened for free accounts, so they don't pop up again.
    var openedRequirementPages: Set<Int> = []

    // Mod diagnosis
    var diagnostics: DiagnosticsReport?
    var showDiagnostics = false
    /// Set after applying mods when some can't work; ModsView offers to open the diagnosis.
    var diagnosticsHint = false

    // Nexus account (premium accounts can install from the browser directly)
    var nexusUser: NexusUser?

    // Profiles & presets
    var profiles: [ModProfile] = []
    var customPresets: [PerformancePreset] = []

    // Nexus Mods
    var nexusAPIKey: String {
        didSet { Keychain.set(nexusAPIKey, for: Keys.nexusKeychain) }
    }
    var nexusDownloads: [String] = []
    var isCheckingModUpdates = false

    // App updates
    var availableUpdate: ReleaseInfo?
    var isInstallingUpdate = false
    var autoCheckUpdates: Bool {
        didSet { UserDefaults.standard.set(autoCheckUpdates, forKey: Keys.autoUpdate) }
    }

    let store: ModStore?
    let backups: BackupManager?
    let profileStore = ModProfileStore()
    let presetStore = PresetStore()
    let playtimeStore = PlaytimeStore()
    let supportDirectory = ModStore.defaultRoot
    private var monitoring = false

    private enum Keys {
        static let bottle = "selectedBottlePath"
        static let crossOver = "crossOverPath"
        static let launchArgs = "launchArguments"
        static let directX = "directXVersion"
        /// Legacy: a bare Steam build id, written before Obelisk support.
        static let buildID = "lastDeployedBuildID"
        /// An encoded `InstallFingerprint`, which also covers installs with no
        /// Steam appmanifest.
        static let fingerprint = "lastDeployedFingerprint"
        static let autoUpdate = "autoCheckUpdates"
        static let nexusKeychain = "nexus-api-key"
        static let discordEnabled = "discordEnabled"
        static let discordAppID = "discordAppID"
        static let setupSeen = "setupSeen"
        static let autoApply = "autoApplyMods"
        static let autoRequirements = "autoInstallRequirements"
        static let memoryWarnings = "memoryWarnings"
    }

    init() {
        LibertyLog.shared.configure(fileURL: ModStore.defaultRoot.appendingPathComponent("Logs/liberty-loader.log"))
        selectedBottlePath = UserDefaults.standard.string(forKey: Keys.bottle)
        crossOverPath = UserDefaults.standard.string(forKey: Keys.crossOver)
        let savedArgs = UserDefaults.standard.string(forKey: Keys.launchArgs) ?? ""
        // A DirectX 11 flag typed into the launch options becomes the DirectX choice.
        directX = UserDefaults.standard.string(forKey: Keys.directX).flatMap(DirectXVersion.init(rawValue:))
            ?? (DirectXMode.forcesDX11(savedArgs) ? .dx11 : .dx12)
        launchArguments = DirectXMode.removingDX11(from: savedArgs)
        store = try? ModStore()
        backups = try? BackupManager(directory: ModStore.defaultRoot.appendingPathComponent("Backups"))
        nexusAPIKey = Keychain.get(Keys.nexusKeychain) ?? ""
        autoCheckUpdates = UserDefaults.standard.object(forKey: Keys.autoUpdate) as? Bool ?? true
        discordEnabled = UserDefaults.standard.object(forKey: Keys.discordEnabled) as? Bool ?? true
        discordAppID = UserDefaults.standard.string(forKey: Keys.discordAppID) ?? DiscordRPC.bundledApplicationID
        autoApplyMods = UserDefaults.standard.object(forKey: Keys.autoApply) as? Bool ?? true
        autoInstallRequirements = UserDefaults.standard.object(forKey: Keys.autoRequirements) as? Bool ?? true
        memoryWarnings = UserDefaults.standard.object(forKey: Keys.memoryWarnings) as? Bool ?? true
        mods = store?.mods ?? []
        profiles = profileStore.profiles
        customPresets = presetStore.custom
        playtime = playtimeStore.record
    }

    var setupSeen: Bool {
        get { UserDefaults.standard.bool(forKey: Keys.setupSeen) }
        set { UserDefaults.standard.set(newValue, forKey: Keys.setupSeen) }
    }

    /// Game or Steam is running in a bottle; bottle/registry files must not be edited then.
    var isBottleBusy: Bool { isGameRunning || isSteamRunning }

    var selectedInstall: GameInstall? {
        InstallScanner.resolve(key: selectedBottlePath, among: installs)
    }

    var game: GamePaths? { selectedInstall?.paths }

    /// What the game looked like when mods were last deployed.
    ///
    /// Reads the legacy bare build id when no fingerprint has been stored yet,
    /// so upgrading does not immediately claim the game was updated. A
    /// CrossOver user keeps comparing build ids exactly as before; an Obelisk
    /// user compares a hash to that legacy build id, which is `.notComparable`
    /// and therefore not reported as an update — the fingerprint is rewritten
    /// on their next deploy.
    var lastDeployedFingerprint: InstallFingerprint? {
        get {
            if let data = UserDefaults.standard.data(forKey: Keys.fingerprint),
               let stored = try? JSONDecoder().decode(InstallFingerprint.self, from: data) {
                return stored
            }
            guard let legacy = UserDefaults.standard.string(forKey: Keys.buildID),
                  !legacy.isEmpty else { return nil }
            return InstallFingerprint(kind: .buildID, buildID: legacy, sha256: nil,
                                      executableSize: 0, executableModified: .distantPast)
        }
        set {
            let encoded = newValue.flatMap { try? JSONEncoder().encode($0) }
            UserDefaults.standard.set(encoded, forKey: Keys.fingerprint)
        }
    }

    /// Obelisk runs the game itself, so Liberty Loader never launches it through
    /// CrossOver's wine; for Obelisk installs, Launch presses Play in Obelisk instead.
    var launchesThroughObelisk: Bool {
        guard let game, game.source != .hellForge else { return false }
        return game.source == .obelisk || ObeliskLauncher.isObeliskInstall(gameRoot: game.gameRoot)
    }

    var canLaunch: Bool {
        guard let game, !isGameRunning else { return false }
        if syncsThroughHellForge { return HellForgeApp.locate() != nil }
        if launchesThroughObelisk { return true }
        return game.source.canLaunchThroughCrossOver && crossOver != nil
    }

    /// Nil for HellForge, whose `game/data` belongs to HellForge alone.
    var deployer: PatchDeployer? {
        guard let game, game.source.deploysIntoDataFolder else { return nil }
        return PatchDeployer(dataDir: game.dataDir, stateDirectory: supportDirectory)
    }

    // MARK: Discovery

    func refresh() {
        crossOver = CrossOverLocator.locate(preferred: crossOverPath.map { URL(fileURLWithPath: $0) })
        bottles = BottleScanner().bottles()
        installs = InstallScanner().installs()
        if selectedBottlePath == nil { selectedBottlePath = selectedInstall?.id }
        isGameRunning = GameLauncher.isGameRunning()
        gameUpdatedSinceLastSync = InstallFingerprint.gameChanged(
            current: game.flatMap { InstallFingerprint.of($0, reusing: lastDeployedFingerprint) },
            lastDeployed: lastDeployedFingerprint)
        reloadMods()
    }

    // MARK: Launch

    func launch() {
        guard let game else { return fail(LibertyError.gameNotFound) }
        if syncsThroughHellForge { return launchThroughHellForge() }
        if launchesThroughObelisk { return launchThroughObelisk() }
        guard let crossOver else { return fail(LibertyError.crossOverNotFound) }
        do {
            try syncMods()
            let args = directX.launchArguments(extra: launchArguments)
            let command = try GameLauncher.command(crossOver: crossOver, game: game, launchArguments: args)
            try GameLauncher.launch(command)
            statusMessage = String(localized: "Launching Helldivers 2 via Steam in “\(game.bottleName)”…")
            watchdog.didLaunch()
            showStuckPrompt = false
        } catch {
            fail(error)
        }
    }

    /// Obelisk installs: deploy mods, then press Play in Obelisk through its accessibility action.
    /// Obelisk runs the game (runtime, Steam, anti-cheat); the CrossOver watchdog doesn't apply.
    private func launchThroughObelisk() {
        do {
            try syncMods()
        } catch {
            return fail(error)
        }
        statusMessage = String(localized: "Starting Helldivers 2 in Obelisk…")
        Task {
            let result = await Task.detached { () -> Result<String, Error> in
                Result { try ObeliskLauncher.launch() }
            }.value
            switch result {
            case .success:
                statusMessage = String(localized: "Helldivers 2 is starting in Obelisk.")
            case .failure(let error):
                fail(error)
            }
        }
    }

    func forceQuit() {
        // HellForge's sessions clean up after themselves; STOP is in HellForge.
        guard let crossOver, let game, game.source != .hellForge else { return }
        crashDetector.userWillStopGame()
        do {
            try GameLauncher.killBottle(crossOver: crossOver, game: game)
            isGameRunning = false
            isSteamRunning = false
            watchdog.reset()
            showStuckPrompt = false
            statusMessage = String(localized: "Stopped all processes in “\(game.bottleName)”.")
        } catch {
            fail(error)
        }
    }

    /// Polls process state for the running indicator, playtime and the launch watchdog.
    func startMonitoring() {
        guard !monitoring else { return }
        monitoring = true
        Task {
            while true {
                let (game, steam, memory) = await Task.detached {
                    let game = GameLauncher.isGameRunning()
                    return (game, GameLauncher.isSteamRunning(), game ? GameMemory.footprint() : nil)
                }.value
                // Only write observed state when it changes; every write re-renders the views using it.
                if game != isGameRunning {
                    isGameRunning = game
                    gameRunningChanged(to: game)
                }
                if steam != isSteamRunning { isSteamRunning = steam }
                updateGameMemory(memory)
                if lastWarUpdate.map({ Date().timeIntervalSince($0) > 300 }) ?? true {
                    lastWarUpdate = Date()
                    Task { await refreshWar() }
                }
                if playtimeStore.update(isRunning: game) { playtime = playtimeStore.record }
                if watchdog.launchedAt != nil, watchdog.check(gameRunning: game) {
                    showStuckPrompt = true
                    watchdog.reset()
                }
                try? await Task.sleep(for: .seconds(game ? 10 : 5))
            }
        }
    }

    func retryLaunch() {
        forceQuit()
        Task {
            try? await Task.sleep(for: .seconds(3))
            launch()
        }
    }

    // MARK: Mods

    func reloadMods() {
        mods = store?.mods ?? []
        // Disk lookups happen here once, never while views render.
        if let store {
            manifestCache = Dictionary(uniqueKeysWithValues: mods.compactMap { mod in store.manifest(for: mod).map { (mod.id, $0) } })
            previewCache = Dictionary(uniqueKeysWithValues: mods.compactMap { mod in store.previewImageURL(for: mod).map { (mod.id, $0) } })
            let check = CosmeticCheck()
            cosmeticCache = Dictionary(uniqueKeysWithValues: mods.map { mod in
                (mod.id, check.inspect(modDirectory: store.folderURL(for: mod)))
            })
            let pinned = store.takeRecentlyAutoPinned()
            if pinned.count == 1, let name = pinned.first {
                statusMessage = mods.first(where: { $0.name == name })?.loadOrderPin == .top
                    ? String(localized: "“\(name)” is kept at the top of the list, as its description asks.")
                    : String(localized: "“\(name)” is kept at the bottom of the list, as its description asks.")
            } else if pinned.count > 1 {
                let count = pinned.count
                statusMessage = String(localized: "\(count) mods are pinned in the load order, as their descriptions ask.")
            }
        }
        profiles = profileStore.profiles
        customPresets = presetStore.custom
        if let store, let deployer {
            conflicts = deployer.plan(for: store.resolvedEnabledMods()).conflicts
        } else if syncsThroughHellForge {
            conflicts = [:]
        }
    }

    func install(_ urls: [URL]) {
        guard let store else { return }
        var installed = 0
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                try store.install(from: url)
                installed += 1
            } catch {
                fail(error, context: url.lastPathComponent)
            }
        }
        if installed > 0 { statusMessage = installed == 1 ? String(localized: "Installed 1 mod.") : String(localized: "Installed \(installed) mods.") }
        reloadMods()
        if installed > 0 { autoApply() }
    }

    func update(_ mod: InstalledMod) {
        perform { try store?.update(mod) }
        autoApply()
    }

    func uninstall(_ mod: InstalledMod) {
        perform { try store?.uninstall(mod.id) }
        autoApply()
    }

    func move(from source: IndexSet, to destination: Int) {
        perform { try store?.move(fromOffsets: source, toOffset: destination) }
        autoApply()
    }

    func setAllEnabled(_ enabled: Bool) {
        perform { try store?.setAllEnabled(enabled) }
        autoApply()
    }

    /// Pins a mod to the top or bottom of the load order, or unpins it (nil). Overrides auto-detection.
    func setPin(_ pin: LoadOrderPin?, for id: UUID) {
        perform { try store?.setPin(pin, for: id) }
        autoApply()
    }

    /// Copies mods into the game right after a change, so "Apply Now" is rarely needed.
    func autoApply() {
        guard autoApplyMods, game != nil, !isGameRunning else { return }
        do { try syncMods() } catch { fail(error) }
    }

    /// Returns false when nothing was applied.
    @discardableResult
    func syncMods() throws -> Bool {
        if syncsThroughHellForge {
            startHellForgeSync()
            return true
        }
        guard let store, let deployer else { return false }
        guard !isGameRunning else {
            statusMessage = String(localized: "Mods can't be applied while Helldivers 2 is running. Quit the game and press Apply Now.")
            return false
        }
        let plan = try deployer.sync(store.resolvedEnabledMods())
        conflicts = plan.conflicts
        lastDeployedFingerprint = game.flatMap { InstallFingerprint.of($0) }
        UserDefaults.standard.set(Date(), forKey: "lastDeployDate")
        gameUpdatedSinceLastSync = false
        if runDiagnostics()?.hasBlockingProblems == true {
            diagnosticsHint = true
        }
        return true
    }

    func applyModsNow() {
        perform {
            // HellForge's sync runs in the background and reports for itself.
            if try syncMods(), !syncsThroughHellForge {
                statusMessage = String(localized: "Mods applied to the game folder.")
            }
        }
    }

    func purgeMods() {
        if syncsThroughHellForge { return removeHellForgeMods() }
        perform {
            try deployer?.purge()
            statusMessage = String(localized: "Removed all mod files. The game folder is vanilla again.")
        }
    }

    func revealModFolder(_ mod: InstalledMod) {
        guard let store else { return }
        NSWorkspace.shared.activateFileViewerSelecting([store.folderURL(for: mod)])
    }

    // MARK: Helpers

    func perform(_ work: () throws -> Void) {
        do { try work() } catch { fail(error) }
        reloadMods()
    }

    func fail(_ error: Error, context: String? = nil) {
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        errorMessage = context.map { "\($0): \(message)" } ?? message
        LibertyLog.shared.error(errorMessage ?? message)
    }
}
