import AppKit
import OSLog
import ServiceManagement

/// Starts Bezel automatically when the user logs in, via `SMAppService.mainApp`.
///
/// Bezel turns this on by itself the first time it runs from an Applications folder,
/// and keeps it on until the user switches it off in the menu. It never registers a copy
/// running from a disk image, a quarantine (App Translocation) path or a build folder,
/// so the login item always points at the installed app.
@MainActor
enum LaunchAtLogin {
    private static let optedOutKey = "launchAtLoginDisabledByUser"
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

    /// Called at launch: registers the login item unless the user has opted out.
    static func enableIfAppropriate() {
        let status = SMAppService.mainApp.status
        logger.info("Launch at login status at startup: \(String(describing: status), privacy: .public)")

        guard !UserDefaults.standard.bool(forKey: optedOutKey) else { return }
        guard isInstalled else {
            logger.info("Not auto-enabling launch at login: app is not in an Applications folder")
            return
        }
        guard status != .enabled, status != .requiresApproval else { return }
        register()
    }

    /// Menu toggle. Remembers an explicit "off" so Bezel doesn't turn it back on.
    static func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(!enabled, forKey: optedOutKey)
        if enabled {
            register()
            if requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            }
        } else {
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
