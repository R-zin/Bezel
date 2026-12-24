import AppKit
import UserNotifications

@MainActor
protocol GitHubNotifying {
    /// Called once at launch. Must not prompt.
    func activate()
    func requestPermission() async
    func isDenied() async -> Bool
    func post(_ items: [GitHubItem])
}

/// Posts macOS notifications; clicking one opens its PR or check run.
@MainActor
final class GitHubNotifier: NSObject, GitHubNotifying, UNUserNotificationCenterDelegate {
    /// More than this at once (say, after a weekend) becomes a single summary.
    private static let individualLimit = 5

    nonisolated override init() {
        super.init()
    }

    /// `UNUserNotificationCenter` traps outside an app bundle (`swift run`, unit tests).
    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleURL.pathExtension == "app" ? .current() : nil
    }

    func activate() {
        center?.delegate = self
    }

    func requestPermission() async {
        _ = try? await center?.requestAuthorization(options: [.alert, .sound])
    }

    func isDenied() async -> Bool {
        await center?.notificationSettings().authorizationStatus == .denied
    }

    func post(_ items: [GitHubItem]) {
        guard let center, !items.isEmpty else { return }
        if items.count > Self.individualLimit {
            let content = UNMutableNotificationContent()
            content.title = "\(items.count) GitHub updates"
            content.body = "Open Bezel to see them."
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
            return
        }
        for item in items {
            let content = UNMutableNotificationContent()
            content.title = item.headline
            content.subtitle = "\(item.repo) #\(item.number)"
            content.body = item.title
            content.sound = .default
            content.userInfo = ["url": item.url.absoluteString]
            center.add(UNNotificationRequest(identifier: item.id, content: content, trigger: nil))
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard let string = response.notification.request.content.userInfo["url"] as? String,
              let url = URL(string: string)
        else { return }
        await MainActor.run { GitHubMonitor.openInBrowser(url) }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
