import AppKit
import OSLog
import ServiceManagement

/// Starts Bezel automatically when the user logs in, via `SMAppService.mainApp`.
///
/// The first time Bezel runs from an Applications folder it asks whether to turn this on;
/// afterwards only the menu changes it. It never offers to register a copy
/// running from a disk image, a quarantine (App Translocation) path or a build folder,
/// so the login item always points at the installed app.
@MainActor
enum LaunchAtLogin {
    /// Written by the menu toggle (and by earlier versions, which enabled without asking).
    private static let optedOutKey = "launchAtLoginDisabledByUser"
    private static let askedKey = "launchAtLoginAsked"
    private static let logger = Logger(subsystem: "app.bezel.Bezel", category: "LaunchAtLogin")

    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static var requiresApproval: Bool {
        SMAppService.mainApp.status == .requiresApproval
    }

    /// Whether this copy of the app lives in /Applications or ~/Applications.
    static var isInstalled: Bool {
        let bundlePath = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        let candidates = [
            "/Applications/",
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path + "/",
        ]
        return Bundle.main.bundleURL.pathExtension == "app"
            && candidates.contains { bundlePath.hasPrefix($0) }
    }

    /// Ask only an installed copy, once, and never someone who has already chosen.
    static func shouldAsk(isInstalled: Bool, status: SMAppService.Status, asked: Bool, optedOut: Bool) -> Bool {
        isInstalled && !asked && !optedOut && status != .enabled && status != .requiresApproval
    }

    /// Called at launch: offers to register the login item on the first installed run.
    static func askIfAppropriate() {
        let status = SMAppService.mainApp.status
        logger.info("Launch at login status at startup: \(String(describing: status), privacy: .public)")

        let defaults = UserDefaults.standard
        guard shouldAsk(
            isInstalled: isInstalled,
            status: status,
            asked: defaults.bool(forKey: askedKey),
            optedOut: defaults.bool(forKey: optedOutKey)
        ) else { return }

        let alert = NSAlert()
        alert.messageText = "Open Bezel when you log in?"
        alert.informativeText = "You can change this any time from the Bezel icon in the menu bar."
        alert.addButton(withTitle: "Open at Login")
        alert.addButton(withTitle: "Not Now")
        NSApp.activate(ignoringOtherApps: true)
        setEnabled(alert.runModal() == .alertFirstButtonReturn)
    }

    /// Menu toggle and first-run answer. Remembers the choice so Bezel doesn't ask again.
    static func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(true, forKey: askedKey)
        UserDefaults.standard.set(!enabled, forKey: optedOutKey)
        if enabled {
            register()
            if requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            }
        } else if isEnabled || requiresApproval {
            do {
                try SMAppService.mainApp.unregister()
                logger.info("Launch at login disabled")
            } catch {
                logger.error("Failed to disable launch at login: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private static func register() {
        do {
            try SMAppService.mainApp.register()
            logger.info("Launch at login enabled (status: \(String(describing: SMAppService.mainApp.status), privacy: .public))")
        } catch {
            logger.error("Failed to enable launch at login: \(error.localizedDescription, privacy: .public)")
        }
    }
}
