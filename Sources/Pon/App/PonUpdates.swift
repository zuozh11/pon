import Foundation

#if PON_UPDATES
    import Sparkle
#endif

@MainActor
final class PonUpdates: NSObject, ObservableObject {
    static let shared = PonUpdates()

    @Published private(set) var enabled = false
    @Published private(set) var canCheck = false
    @Published private(set) var checks = false
    @Published private(set) var installs = false
    @Published private(set) var hasUpdate = false
    @Published private(set) var status = L10n.text("app.update.unavailable")

    #if PON_UPDATES
        private var controller: SPUStandardUpdaterController?
        private var observations: [NSKeyValueObservation] = []
    #endif

    func start() {
        #if PON_UPDATES && !DEBUG && !PON_LAB
            guard Bundle.main.bundleIdentifier == "local.zuozhi.Pull",
                Bundle.main.bundleURL.pathExtension == "app", controller == nil
            else { return }
            let driver = SPUStandardUpdaterController(
                startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
            let updater = driver.updater
            do {
                try updater.start()
            } catch {
                status = L10n.text("app.update.failed")
                return
            }
            controller = driver
            enabled = true
            status = ""
            observations = [
                \SPUUpdater.canCheckForUpdates, \.automaticallyChecksForUpdates,
                \.automaticallyDownloadsUpdates,
            ].map { path in
                updater.observe(path, options: [.initial, .new]) { [weak self] _, _ in
                    Task { @MainActor in self?.refresh() }
                }
            }
        #endif
    }

    func check() {
        #if PON_UPDATES
            guard canCheck else { return }
            controller?.checkForUpdates(nil)
        #endif
    }

    func setChecks(_ value: Bool) {
        #if PON_UPDATES
            controller?.updater.automaticallyChecksForUpdates = value
            refresh()
        #endif
    }

    func setInstalls(_ value: Bool) {
        #if PON_UPDATES
            controller?.updater.automaticallyDownloadsUpdates = value
            refresh()
        #endif
    }
}

#if PON_UPDATES
    extension PonUpdates: SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate {
        private func refresh() {
            guard let updater = controller?.updater else { return }
            canCheck = updater.canCheckForUpdates
            checks = updater.automaticallyChecksForUpdates
            installs = checks && updater.automaticallyDownloadsUpdates
            if !checks && hasUpdate { clearReminder() }
        }

        private func clearReminder() {
            hasUpdate = false
            status = ""
        }

        func updater(
            _ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice,
            forUpdate item: SUAppcastItem, state: SPUUserUpdateState
        ) {
            // Dismissing an installation in progress still leaves it scheduled for quit.
            if choice == .skip || (choice == .dismiss && state.stage != .installing) {
                clearReminder()
            }
        }

        func userDidCancelDownload(_ updater: SPUUpdater) {
            clearReminder()
        }

        // The badge supplements Sparkle's standard update window. Let Sparkle present
        // scheduled updates as well as checks started from Settings.
        var supportsGentleScheduledUpdateReminders: Bool { true }

        func standardUserDriverWillHandleShowingUpdate(
            _ handleShowingUpdate: Bool, forUpdate item: SUAppcastItem, state: SPUUserUpdateState
        ) {
            hasUpdate = enabled && checks
            status =
                state.stage == .installing
                ? L10n.text("app.update.ready", item.displayVersionString)
                : L10n.text("app.update.available", item.displayVersionString)
        }

        func updater(
            _ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
            immediateInstallationBlock: @escaping () -> Void
        ) -> Bool {
            hasUpdate = enabled && checks
            status = L10n.text("app.update.ready", item.displayVersionString)
            return false
        }

        func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
            guard let failure = error as NSError? else { return }
            hasUpdate = false
            if failure.domain == SUSparkleErrorDomain && failure.code == Int(SUError.noUpdateError.rawValue) {
                status = L10n.text("app.update.current")
            } else if failure.domain == SUSparkleErrorDomain
                && failure.code == Int(SUError.installationCanceledError.rawValue)
            {
                status = ""
            } else {
                let cause = failure.userInfo[NSUnderlyingErrorKey] as? NSError ?? failure
                status =
                    cause.domain == NSURLErrorDomain && cause.code == NSURLErrorNotConnectedToInternet
                    ? L10n.text("app.update.offline") : L10n.text("app.update.failed")
            }
        }
    }
#endif
