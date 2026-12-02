import AppKit
import LibertyCore

/// The HellForge target: mods go through HellForge's CLI, never into its game
/// copy, and Launch opens HellForge, where the player starts the session.
extension AppModel {
    var syncsThroughHellForge: Bool { game?.source == .hellForge }

    /// Syncs in the background; a request during a sync runs once more after it,
    /// so the last change always lands.
    func startHellForgeSync() {
        guard !isSyncingHellForge else {
            hellForgeSyncPending = true
            return
        }
        guard let store, let root = game?.hellForgeRoot else { return }
        let sources = store.mods.map { HellForgePack.Source(mod: $0, store: store) }
        let sync = HellForgeSync(installRoot: root, stateDirectory: supportDirectory)
        isSyncingHellForge = true
        statusMessage = String(localized: "Updating HellForge’s mods…")
        Task {
            let result = await Task.detached { Result { try sync.sync(sources) } }.value
            isSyncingHellForge = false
            switch result {
            case .success(let report):
                show(report)
                lastDeployedFingerprint = game.flatMap { InstallFingerprint.of($0) }
                UserDefaults.standard.set(Date(), forKey: "lastDeployDate")
                gameUpdatedSinceLastSync = false
            case .failure(let error):
                fail(error)
            }
            if hellForgeSyncPending {
                hellForgeSyncPending = false
                startHellForgeSync()
            } else if openHellForgeAfterSync {
                openHellForgeAfterSync = false
                openHellForge()
            }
        }
    }

    /// Adds the mods, then opens HellForge. Sessions are HellForge's to start.
    func launchThroughHellForge() {
        openHellForgeAfterSync = true
        startHellForgeSync()
    }

    func openHellForge() {
        guard let app = HellForgeApp.locate() else {
            return fail(HellForgeError.appMissing)
        }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            guard let error else { return }
            Task { @MainActor in self.fail(error) }
        }
        statusMessage = String(localized: "HellForge is open. Start the session there.")
    }

    /// Removes only the mods Liberty Loader added to HellForge.
    func removeHellForgeMods() {
        guard let root = game?.hellForgeRoot else { return }
        let sync = HellForgeSync(installRoot: root, stateDirectory: supportDirectory)
        Task {
            let result = await Task.detached { Result { try sync.removeAll() } }.value
            switch result {
            case .success(let report):
                let count = report.removed.count
                statusMessage = String(localized: "Removed \(count) Liberty Loader mods from HellForge.")
                if !report.failed.isEmpty { fail(HellForgeSyncProblems(report: report)) }
            case .failure(let error):
                fail(error)
            }
        }
    }

    private func show(_ report: HellForgeSync.Report) {
        let countAdded = report.added.count, countRemoved = report.removed.count
        var lines: [String] = []
        if report.changedAnything {
            lines.append(String(localized: "HellForge updated: \(countAdded) added, \(countRemoved) removed."))
        } else {
            lines.append(String(localized: "HellForge’s mods are up to date."))
        }
        for skip in report.skipped {
            lines.append(String(localized: "Not added to HellForge: \(skip.name) (\(skip.reason))"))
        }
        lines += report.problems
        statusMessage = lines.joined(separator: "\n")
        if !report.failed.isEmpty { fail(HellForgeSyncProblems(report: report)) }
    }
}

/// The mods HellForge refused, as one message.
struct HellForgeSyncProblems: LocalizedError {
    let report: HellForgeSync.Report

    var errorDescription: String? {
        report.failed.map { "\($0.name): \($0.reason)" }.joined(separator: "\n")
    }
}
