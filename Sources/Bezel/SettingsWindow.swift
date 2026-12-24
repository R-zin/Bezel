import AppKit
import SwiftUI

/// Owns the Settings window, created the first time it is opened.
@MainActor
final class SettingsWindowController {
    private let github: GitHubMonitor
    private var window: NSWindow?

    init(github: GitHubMonitor) {
        self.github = github
    }

    func show() {
        if window == nil {
            let window = SettingsWindow(
                contentRect: NSRect(x: 0, y: 0, width: 480, height: 640),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "Bezel Settings"
            window.contentView = NSHostingView(rootView: SettingsView(github: github))
            window.contentMinSize = NSSize(width: 440, height: 420)
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        Task {
            await github.refreshNotificationStatus()
            if github.repos.isEmpty {
                await github.loadRepos()
            }
        }
    }
}

/// Bezel has no main menu, so the usual shortcuts have to be handled here.
private final class SettingsWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else { return false }
        switch event.charactersIgnoringModifiers {
        case "w":
            performClose(nil)
            return true
        case "x": return NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self)
        case "c": return NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self)
        case "v": return NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self)
        case "a": return NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self)
        default: return false
        }
    }
}

struct SettingsView: View {
    @ObservedObject var github: GitHubMonitor

    var body: some View {
        Form {
            GitHubAccountSection(github: github)
            GitHubAlertsSection(github: github)
            if case .signedIn = github.account {
                GitHubReposSection(github: github)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - GitHub

private struct GitHubAccountSection: View {
    @ObservedObject var github: GitHubMonitor

    // Explicit `State` storage (see `ScrubberBar`) so the package builds without Xcode.
    private let includePrivate = State<Bool>(initialValue: false)

    init(github: GitHubMonitor) {
        self.github = github
    }

    var body: some View {
        Section("GitHub") {
            switch github.account {
            case .signedIn(let login):
                LabeledContent("Signed in as", value: login)
                if github.notificationsUnavailable {
                    warning("GitHub won't share your notifications with this sign-in, so review requests won't appear. Pull requests and CI still work.")
                }
                if !github.canSeePrivateRepos, !isSigningIn {
                    LabeledContent {
                        Button("Allow…") { github.signIn(includePrivate: true) }
                    } label: {
                        Text("Private repositories")
                        Text(Self.privateNote)
                    }
                }
            case .expired(let login):
                warning("Session expired, sign in again.")
                if login != "GitHub" {
                    LabeledContent("Last signed in as", value: login)
                }
                signInOptions
            case .signedOut:
                signInOptions
            }

            signInStatus

            if github.account != .signedOut {
                HStack {
                    Link("Manage access on GitHub", destination: GitHubConfig.authorizedAppsURL)
                        .help("Signing out removes the sign-in from this Mac. Revoke Bezel's access on GitHub.")
                    Spacer()
                    Button("Sign out", role: .destructive) { github.signOut() }
                }
            }
        }
    }

    private static let privateNote = "Adds the “repo” scope. GitHub has no read-only version, so it also grants write access. Bezel only reads."

    private var isSigningIn: Bool {
        switch github.signInPhase {
        case .requesting, .waiting: return true
        case .idle, .failed: return false
        }
    }

    @ViewBuilder
    private var signInOptions: some View {
        if !isSigningIn {
            Toggle(isOn: includePrivate.projectedValue) {
                Text("Include private repositories")
                Text(includePrivate.wrappedValue
                    ? Self.privateNote
                    : "Off: Bezel asks only for the “notifications” scope, enough for review requests and public repositories.")
            }
            Button("Sign in with GitHub") {
                github.signIn(includePrivate: includePrivate.wrappedValue)
            }
        }
    }

    @ViewBuilder
    private var signInStatus: some View {
        switch github.signInPhase {
        case .idle:
            EmptyView()
        case .requesting:
            HStack {
                ProgressView().controlSize(.small)
                Text("Contacting GitHub…")
                Spacer()
                Button("Cancel") { github.cancelSignIn() }
            }
        case .waiting(let code):
            VStack(alignment: .leading, spacing: 10) {
                Text("Enter this code at \(code.verificationURI.absoluteString)")
                Text(code.userCode)
                    .font(.system(size: 28, weight: .semibold, design: .monospaced))
                    .textSelection(.enabled)
                HStack {
                    Button("Copy Code and Open GitHub") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(code.userCode, forType: .string)
                        GitHubMonitor.openInBrowser(code.verificationURI)
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Cancel") { github.cancelSignIn() }
                    Spacer()
                    ProgressView().controlSize(.small)
                }
            }
            .padding(.vertical, 4)
        case .failed(let message):
            warning(message)
        }
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .symbolRenderingMode(.multicolor)
    }
}

private struct GitHubAlertsSection: View {
    @ObservedObject var github: GitHubMonitor

    var body: some View {
        Section {
            Toggle("Notify on new pull requests", isOn: $github.notifyPulls)
            Toggle("Notify on review requests", isOn: $github.notifyReviews)
            Toggle(isOn: $github.notifyCI) {
                Text("Notify on CI results")
                Text("Failures send a macOS notification. Passing checks appear only in the notch.")
            }
            Toggle("Show in notch", isOn: $github.showInNotch)
            if github.notificationsDenied, github.notifyPulls || github.notifyReviews || github.notifyCI {
                LabeledContent("Notifications are turned off for Bezel in System Settings.") {
                    Button("Open Settings…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
        }
    }
}

private struct GitHubReposSection: View {
    @ObservedObject var github: GitHubMonitor

    private let search = State<String>(initialValue: "")

    init(github: GitHubMonitor) {
        self.github = github
    }

    var body: some View {
        Section {
            TextField("Search", text: search.projectedValue, prompt: Text("Search repositories"))
                .labelsHidden()
            if let error = github.reposError {
                LabeledContent(error) {
                    Button("Try Again") { Task { await github.loadRepos() } }
                }
            } else if github.isLoadingRepos {
                ProgressView().controlSize(.small)
            } else if rows.isEmpty {
                Text(search.wrappedValue.isEmpty ? "No repositories to show." : "No matches.")
                    .foregroundStyle(.secondary)
            }
            ForEach(rows, id: \.fullName) { repo in
                Toggle(isOn: Binding(
                    get: { github.watchedRepos.contains(repo.fullName) },
                    set: { github.setWatched(repo.fullName, $0) }
                )) {
                    HStack(spacing: 6) {
                        Text(repo.fullName)
                        if repo.isPrivate {
                            Image(systemName: "lock.fill")
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("Private")
                        }
                    }
                    if github.unavailableRepos.contains(repo.fullName) {
                        Text("GitHub isn't returning this repository. It may have been renamed or deleted, or your access changed.")
                    }
                }
                .toggleStyle(.checkbox)
            }
        } header: {
            Text("Watched Repositories (\(github.watchedRepos.count))")
        }
    }

    private var rows: [GitHubRepo] {
        Self.rows(repos: github.repos, watched: github.watchedRepos, search: search.wrappedValue)
    }

    /// Watched repos stay listed even if GitHub stops returning them, so they can be unticked.
    static func rows(repos: [GitHubRepo], watched: Set<String>, search: String) -> [GitHubRepo] {
        let missing = watched.subtracting(repos.map(\.fullName)).sorted()
            .map { GitHubRepo(fullName: $0, isPrivate: false) }
        let query = search.trimmingCharacters(in: .whitespaces)
        return (missing + repos).filter {
            query.isEmpty || $0.fullName.localizedCaseInsensitiveContains(query)
        }
    }
}
