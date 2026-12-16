import AppKit
import Sparkle

/// Keeps OpenSend up to date with Sparkle: a new version is downloaded in the
/// background, checked against the signing key in Info.plist, and installed
/// when the user restarts.
@MainActor
final class Updater: NSObject, SPUUpdaterDelegate {
    static let shared = Updater()

    /// Nil when there's no feed to check, as in `swift run`.
    private(set) var controller: SPUStandardUpdaterController?

    var updater: SPUUpdater? { controller?.updater }

    func start() {
        guard controller == nil, Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
    }

    func checkNow() { controller?.checkForUpdates(nil) }

    /// The update is downloaded: offer to restart now. Otherwise it installs on quit.
    nonisolated func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                             immediateInstallationBlock install: @escaping () -> Void) -> Bool {
        let version = item.displayVersionString
        MainActor.assumeIsolated {
            // After this returns, so Sparkle isn't held up while the alert is open.
            DispatchQueue.main.async {
                let alert = NSAlert()
                alert.messageText = "OpenSend \(version) is ready"
                alert.informativeText = "Restart to finish updating. Restarting stops any copy in progress; choose Later and it installs when you next quit."
                alert.addButton(withTitle: "Restart Now")
                alert.addButton(withTitle: "Later")
                if alert.runModal() == .alertFirstButtonReturn { install() }
            }
        }
        return true
    }
}
