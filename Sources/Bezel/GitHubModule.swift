import AppKit
import OSLog
import SwiftUI

// MARK: - Monitor

/// Signs in with the device flow, then polls pull requests, notifications and check runs for
/// the repositories the user picked. Does nothing at all until someone signs in.
@MainActor
final class GitHubMonitor: ObservableObject {
    enum Account: Equatable {
        case signedOut
        case signedIn(String)
        case expired(String)
    }

    enum SignInPhase: Equatable {
        case idle
        case requesting
        case waiting(GitHubDeviceCode)
        case failed(String)
    }

    @Published private(set) var account: Account = .signedOut
    @Published private(set) var signInPhase: SignInPhase = .idle
    @Published private(set) var scopes: [String] = []
    @Published private(set) var items: [GitHubItem] = []
    @Published private(set) var lastChecked: Date?
    /// Drives the checks ring in the peek.
    @Published private(set) var latestCI: GitHubLatestCI?
    /// The last poll failed; everything shown dates from `lastChecked`.
    @Published private(set) var isStale = false
    /// Watched repos GitHub wouldn't return (deleted, renamed or no access).
    @Published private(set) var unavailableRepos: Set<String> = []
    @Published private(set) var notificationsUnavailable = false
    @Published private(set) var repos: [GitHubRepo] = []
    @Published private(set) var isLoadingRepos = false
    @Published private(set) var reposError: String?
    @Published private(set) var notificationsDenied = false

    @Published private(set) var watchedRepos: Set<String>
    @Published var notifyPulls: Bool { didSet { notifyToggled(Keys.notifyPulls, from: oldValue, to: notifyPulls) } }
    @Published var notifyReviews: Bool { didSet { notifyToggled(Keys.notifyReviews, from: oldValue, to: notifyReviews) } }
    @Published var notifyCI: Bool { didSet { notifyToggled(Keys.notifyCI, from: oldValue, to: notifyCI) } }
    @Published var showInNotch: Bool { didSet { defaults.set(showInNotch, forKey: Keys.showInNotch) } }

    /// Called with the events found by one poll, never empty.
    var onNewItems: (([GitHubItem]) -> Void)?
    /// Called when CI for the latest PR or push starts or ends, unless `onNewItems` was.
    var onLatestCIChange: ((GitHubLatestCI) -> Void)?

    private enum Keys {
        static let watchedRepos = "githubWatchedRepos"
        static let notifyPulls = "githubNotifyPulls"
        static let notifyReviews = "githubNotifyReviews"
        static let notifyCI = "githubNotifyCI"
        static let showInNotch = "githubShowInNotch"
    }

    /// Requests per cycle for CI, so a busy repo can't trip GitHub's secondary limits.
    private static let checksPerCycle = 60
    /// Finished checks rarely change, so they are rechecked less often (re-runs do happen).
    private static let finishedCheckInterval: TimeInterval = 10 * 60
    private static let unavailableRetryInterval: TimeInterval = 60 * 60
    private static let pageSize = 100

    private let client: GitHubClient
    private let tokenStore: GitHubTokenStore
    private let stateFile: GitHubStateFile
    private let notifier: GitHubNotifying
    private let defaults: UserDefaults
    private let sleep: (TimeInterval) async throws -> Void
    private let logger = Logger(subsystem: "app.bezel.Bezel", category: "GitHub")

    private var state = GitHubState()
    private var token: GitHubToken?
    private var backoff = GitHubBackoff()
    private var lastPoll: Date?
    private var isPolling = false
    /// Bumped whenever the session changes, so late responses from an old one are dropped.
    private var generation = 0
    private var timerTask: Task<Void, Never>?
    private var signInTask: Task<Void, Never>?
    private var refreshTask: Task<GitHubToken, Error>?

    // In-memory caches for conditional requests.
    private var pullCache: [String: (etag: String, pulls: [GitHubPull])] = [:]
    private var checkCache: [String: (etag: String, runs: [GitHubCheckRun])] = [:]
    private var checkedAt: [String: Date] = [:]
    private var pushCache: [String: (etag: String?, commit: GitHubLatestCI.Commit?)] = [:]
    private var retryPushesAfter: [String: Date] = [:]
    private var notificationsLastModified: String?
    private var ciActivitySeen: [String: Date] = [:]
    private var retryRepoAfter: [String: Date] = [:]
    private var retryNotificationsAfter: Date?

    init(
        transport: GitHubTransport = URLSessionGitHubTransport(),
        tokenStore: GitHubTokenStore = KeychainTokenStore(),
        stateFile: GitHubStateFile = .standard,
        notifier: GitHubNotifying = GitHubNotifier(),
        defaults: UserDefaults = .standard,
        sleep: @escaping (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        client = GitHubClient(transport: transport)
        self.tokenStore = tokenStore
        self.stateFile = stateFile
        self.notifier = notifier
        self.defaults = defaults
        self.sleep = sleep
        watchedRepos = Set(defaults.stringArray(forKey: Keys.watchedRepos) ?? [])
        notifyPulls = defaults.bool(forKey: Keys.notifyPulls)
        notifyReviews = defaults.bool(forKey: Keys.notifyReviews)
        notifyCI = defaults.bool(forKey: Keys.notifyCI)
        showInNotch = defaults.object(forKey: Keys.showInNotch) as? Bool ?? true
    }

    var canSeePrivateRepos: Bool { scopes.contains(GitHubConfig.privateRepoScope) }
    var pullCount: Int { items.filter { !$0.kind.isCI }.count }
    var ciCount: Int { items.filter { $0.kind.isCI }.count }

    // MARK: Lifecycle

    func start() {
        notifier.activate()
        state = stateFile.load()
        publishState()
        // Someone who never signed in has nothing in the Keychain to look for.
        guard let login = state.login else { return }
        guard let stored = tokenStore.load() else {
            account = .expired(login)
            return
        }
        token = stored
        scopes = stored.scopes
        account = .signedIn(login)
        schedulePoll()
    }

    // MARK: Sign in / out

    func signIn(includePrivate: Bool) {
        guard GitHubConfig.isConfigured else {
            signInPhase = .failed("This build has no GitHub client ID. Add one in GitHubConfig.swift.")
            return
        }
        signInTask?.cancel()
        signInPhase = .requesting
        signInTask = Task { [weak self] in
            await self?.runSignIn(includePrivate: includePrivate)
        }
    }

    func cancelSignIn() {
        signInTask?.cancel()
        signInTask = nil
        signInPhase = .idle
    }

    func runSignIn(includePrivate: Bool) async {
        do {
            let code = try await client.requestDeviceCode(scopes: GitHubConfig.scopes(includePrivate: includePrivate))
            try Task.checkCancellation()
            signInPhase = .waiting(code)

            let deadline = Date().addingTimeInterval(TimeInterval(code.expiresIn))
            var poll = GitHubDevicePoll(interval: code.interval)
            while Date() < deadline {
                try await sleep(poll.interval)
                try Task.checkCancellation()
                let response: GitHubTokenResponse
                do {
                    response = try await client.pollDeviceToken(deviceCode: code.deviceCode)
                } catch is URLError {
                    // Offline for a moment: the code stays valid, so keep trying.
                    try Task.checkCancellation()
                    continue
                }
                try Task.checkCancellation()
                switch poll.handle(response, now: Date()) {
                case .keepWaiting:
                    continue
                case .failed(let message):
                    signInPhase = .failed(message)
                    return
                case .authorized(let newToken):
                    try await finishSignIn(with: newToken)
                    return
                }
            }
            signInPhase = .failed("The code expired. Try again to get a new one.")
        } catch {
            guard !Task.isCancelled else { return }
            logger.error("Sign-in failed: \(Self.summary(of: error), privacy: .public)")
            signInPhase = .failed("Couldn't reach GitHub. Check your connection and try again.")
        }
    }

    private func finishSignIn(with newToken: GitHubToken) async throws {
        let response = try await client.get("user", token: newToken)
        try Task.checkCancellation()
        guard response.status == 200 else { throw GitHubError.http(response.status) }
        let user = try GitHubJSON.decode(GitHubUser.self, from: response.data)

        guard tokenStore.save(newToken) else {
            signInPhase = .failed("Couldn't save the sign-in to your Keychain.")
            return
        }
        endSession()
        if state.login != user.login {
            // Someone else's repos and history don't carry over.
            if state.login != nil { setWatchedRepos([]) }
            state = GitHubState()
            state.login = user.login
        }
        token = newToken
        scopes = newToken.scopes
        account = .signedIn(user.login)
        signInPhase = .idle
        saveState()
        publishState()
        schedulePoll()
        await loadRepos()
    }

    func signOut() {
        cancelSignIn()
        endSession()
        let deleted = tokenStore.delete()
        state = GitHubState()
        stateFile.delete()
        setWatchedRepos([])
        account = .signedOut
        publishState()
        if !deleted {
            signInPhase = .failed("Couldn't delete the Keychain item. Remove “Bezel GitHub sign-in” in Keychain Access.")
        }
    }

    /// GitHub rejected the token: drop it, keep the watched repos and history.
    private func expireSession() {
        let login = state.login ?? "GitHub"
        endSession()
        _ = tokenStore.delete()
        account = .expired(login)
    }

    private func endSession() {
        generation += 1
        timerTask?.cancel()
        timerTask = nil
        refreshTask = nil
        token = nil
        scopes = []
        repos = []
        reposError = nil
        isLoadingRepos = false
        isPolling = false
        isStale = false
        lastPoll = nil
        backoff = GitHubBackoff()
        pullCache = [:]
        checkCache = [:]
        checkedAt = [:]
        pushCache = [:]
        retryPushesAfter = [:]
        latestCI = nil
        ciActivitySeen = [:]
        notificationsLastModified = nil
        retryRepoAfter = [:]
        retryNotificationsAfter = nil
        unavailableRepos = []
        notificationsUnavailable = false
    }

    // MARK: Watched repos

    func setWatched(_ repo: String, _ watched: Bool) {
        var selection = watchedRepos
        if watched {
            selection.insert(repo)
        } else {
            selection.remove(repo)
        }
        setWatchedRepos(selection)
        state.keepOnly(repos: selection)
        // Threads for a newly added repo may sit behind a 304.
        notificationsLastModified = nil
        retryRepoAfter[repo] = nil
        unavailableRepos.formIntersection(selection)
        if let latestCI, !selection.contains(latestCI.commit.repo) { self.latestCI = nil }
        saveState()
        publishState()
        schedulePoll()
    }

    private func setWatchedRepos(_ selection: Set<String>) {
        watchedRepos = selection
        defaults.set(selection.sorted(), forKey: Keys.watchedRepos)
    }

    func loadRepos() async {
        guard token != nil, !isLoadingRepos else { return }
        let session = generation
        isLoadingRepos = true
        reposError = nil
        do {
            var loaded: [GitHubRepo] = []
            for page in 1...10 {
                let response = try await get("user/repos", query: [
                    "per_page": "\(Self.pageSize)", "page": "\(page)", "sort": "full_name",
                ])
                let batch = try GitHubJSON.decode([GitHubRepo].self, from: response.data)
                loaded += batch
                if batch.count < Self.pageSize { break }
            }
            guard session == generation else { return }
            repos = loaded
        } catch {
            guard session == generation else { return }
            reposError = "Couldn't load your repositories."
        }
        isLoadingRepos = false
    }

    // MARK: Actions

    func open(_ item: GitHubItem) {
        Self.openInBrowser(item.url)
        state.markRead(item.id)
        saveState()
        publishState()
    }

    func markAllRead() {
        state.markAllRead()
        saveState()
        publishState()
    }

    static func openInBrowser(_ url: URL) {
        guard url.scheme == "https" else { return }
        NSWorkspace.shared.open(url)
    }

    func refreshNotificationStatus() async {
        notificationsDenied = await notifier.isDenied()
    }

    /// macOS asks for permission the first time one of the toggles is turned on.
    private func notifyToggled(_ key: String, from oldValue: Bool, to newValue: Bool) {
        defaults.set(newValue, forKey: key)
        guard newValue, !oldValue else { return }
        Task {
            await notifier.requestPermission()
            await refreshNotificationStatus()
        }
    }

    // MARK: Polling

    private func schedulePoll() {
        guard token != nil, !watchedRepos.isEmpty else {
            timerTask?.cancel()
            return
        }
        // A running cycle schedules the next one itself.
        guard !isPolling else { return }
        timerTask?.cancel()
        let now = Date()
        // The short floor lets several quick checkbox clicks share one poll.
        let delay = max(1, backoff.nextPoll(lastPoll: lastPoll, now: now).timeIntervalSince(now))
        timerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            // Detached from the timer, so rescheduling can't cancel requests in flight.
            Task { await self.pollNow() }
        }
    }

    /// One full cycle. `schedulePoll()` is what enforces the pacing.
    func pollNow() async {
        guard token != nil, !watchedRepos.isEmpty, !isPolling else { return }
        let session = generation
        isPolling = true
        lastPoll = Date()
        var fresh: [GitHubItem] = []
        var failed = false
        let previousCI = latestCI
        do {
            try await runCycle(into: &fresh)
        } catch {
            logger.notice("Poll failed: \(Self.summary(of: error), privacy: .public)")
            failed = true
        }
        // Signed out, expired or switched accounts meanwhile: nothing here is ours to touch.
        guard session == generation else { return }
        isPolling = false
        isStale = failed
        if !failed { state.lastChecked = Date() }
        state.keepOnly(repos: watchedRepos)
        // Saved before announcing, so a crash can't make an event notify twice.
        saveState()
        publishState()
        schedulePoll()

        let current = Set(state.items.map(\.id))
        let news = fresh.filter { current.contains($0.id) }
        guard !news.isEmpty else {
            if let latestCI, latestCI.isNews(after: previousCI) { onLatestCIChange?(latestCI) }
            return
        }
        onNewItems?(news)
        notifier.post(news.filter(shouldNotify))
    }

    private func shouldNotify(_ item: GitHubItem) -> Bool {
        switch item.kind {
        case .pull: return notifyPulls
        case .review: return notifyReviews
        case .ciFailure: return notifyCI
        // Good news stays in the notch.
        case .ciSuccess: return false
        }
    }

    /// Requests run one after another, as GitHub asks API clients to do.
    private func runCycle(into fresh: inout [GitHubItem]) async throws {
        var openPulls: [(repo: String, pull: GitHubPull)] = []
        for repo in watchedRepos.sorted() where !isPaused(repo) {
            do {
                let (pulls, serverDate) = try await fetchPulls(repo)
                unavailableRepos.remove(repo)
                fresh += state.apply(
                    pulls: pulls, repo: repo, isComplete: pulls.count < Self.pageSize, serverDate: serverDate
                )
                openPulls += pulls.map { (repo, $0) }
            } catch GitHubError.http(let status) where [403, 404, 451].contains(status) {
                pause(repo)
            }
        }

        let activeRepos = try await fetchNotifications(into: &fresh)
        for repo in activeRepos {
            for entry in openPulls where entry.repo == repo {
                checkedAt[Self.checkKey(entry.repo, entry.pull)] = nil
            }
        }

        let live = Set(openPulls.map { Self.checkKey($0.repo, $0.pull) })
        checkedAt = checkedAt.filter { live.contains($0.key) }
        for (repo, pull) in dueChecks(openPulls) where !isPaused(repo) {
            do {
                let runs = try await fetchCheckRuns(repo, sha: pull.head.sha)
                checkedAt[Self.checkKey(repo, pull)] = Date()
                if let item = state.apply(runs: runs, pull: pull, repo: repo) {
                    fresh.append(item)
                }
            } catch GitHubError.http(let status) where [403, 404, 422].contains(status) {
                // The commit may be gone after a force push; try again later.
                checkedAt[Self.checkKey(repo, pull)] = Date()
            }
        }

        try await updateLatestCI(openPulls)
        let shas = openPulls.map { Self.commitKey($0.repo, $0.pull.head.sha) }
            + [latestCI.map { Self.commitKey($0.commit.repo, $0.commit.sha) }].compactMap { $0 }
        let liveCommits = Set(shas)
        checkCache = checkCache.filter { liveCommits.contains($0.key) }
    }

    private func updateLatestCI(_ openPulls: [(repo: String, pull: GitHubPull)]) async throws {
        for repo in watchedRepos.sorted() where !isPaused(repo) {
            if let retry = retryPushesAfter[repo], retry > Date() { continue }
            do {
                try await fetchLatestPush(repo)
            } catch GitHubError.http(let status) where [403, 404, 422].contains(status) {
                // PRs alone still give a useful answer.
                retryPushesAfter[repo] = Date().addingTimeInterval(Self.unavailableRetryInterval)
            }
        }
        pushCache = pushCache.filter { watchedRepos.contains($0.key) }

        let pulls = openPulls.filter { watchedRepos.contains($0.repo) }
        guard let commit = GitHubLatestCI.newest(pulls: pulls, pushes: pushCache.values.compactMap(\.commit)) else {
            latestCI = nil
            return
        }
        var runs: [GitHubCheckRun] = []
        do {
            runs = try await fetchCheckRuns(commit.repo, sha: commit.sha)
        } catch GitHubError.http(let status) where [403, 404, 422].contains(status) {
            // No answer for this commit: an empty gray ring.
        }
        guard watchedRepos.contains(commit.repo) else { return }
        let latest = GitHubLatestCI(commit: commit, runs: runs)
        if latest != latestCI { latestCI = latest }
    }

    /// Least recently checked first, so everything gets a turn under the per-cycle limit.
    private func dueChecks(_ pulls: [(repo: String, pull: GitHubPull)]) -> [(repo: String, pull: GitHubPull)] {
        let now = Date()
        func age(_ entry: (repo: String, pull: GitHubPull)) -> TimeInterval {
            checkedAt[Self.checkKey(entry.repo, entry.pull)].map { now.timeIntervalSince($0) } ?? .infinity
        }
        let due = pulls.filter { entry in
            let isFinal = state.ci[GitHubState.key(entry.repo, entry.pull.number)]?.state.isFinal ?? false
            return !isFinal || age(entry) >= Self.finishedCheckInterval
        }
        return Array(due.sorted { age($0) > age($1) }.prefix(Self.checksPerCycle))
    }

    private static func checkKey(_ repo: String, _ pull: GitHubPull) -> String {
        "\(repo)@\(pull.head.sha)#\(pull.number)"
    }

    private static func commitKey(_ repo: String, _ sha: String) -> String { "\(repo)@\(sha)" }

    private func isPaused(_ repo: String) -> Bool {
        retryRepoAfter[repo].map { $0 > Date() } ?? false
    }

    private func pause(_ repo: String) {
        unavailableRepos.insert(repo)
        retryRepoAfter[repo] = Date().addingTimeInterval(Self.unavailableRetryInterval)
    }

    // MARK: Endpoints

    /// The 100 newest open PRs.
    private func fetchPulls(_ repo: String) async throws -> (pulls: [GitHubPull], serverDate: Date) {
        let cached = pullCache[repo]
        let response = try await get(
            "repos/\(repo)/pulls",
            query: ["state": "open", "per_page": "\(Self.pageSize)"],
            headers: cached.map { ["If-None-Match": $0.etag] } ?? [:]
        )
        let date = response.serverDate ?? Date()
        if response.status == 304, let cached { return (cached.pulls, date) }
        let pulls = try GitHubJSON.decode([GitHubPull].self, from: response.data)
        pullCache[repo] = response.header("ETag").map { ($0, pulls) }
        return (pulls, date)
    }

    /// Adds review requests to `fresh`; returns watched repos that report new CI activity.
    private func fetchNotifications(into fresh: inout [GitHubItem]) async throws -> Set<String> {
        if let retry = retryNotificationsAfter, retry > Date() { return [] }
        let response: GitHubResponse
        do {
            response = try await get(
                "notifications",
                query: ["per_page": "50"],
                headers: notificationsLastModified.map { ["If-Modified-Since": $0] } ?? [:]
            )
        } catch GitHubError.http(let status) where [403, 404].contains(status) {
            // Missing scope: PRs and CI still work without this endpoint.
            notificationsUnavailable = true
            retryNotificationsAfter = Date().addingTimeInterval(Self.unavailableRetryInterval)
            return []
        }
        notificationsUnavailable = false
        guard response.status != 304 else { return [] }

        let threads = try GitHubJSON.decode([GitHubThread].self, from: response.data)
        fresh += state.apply(threads: threads)
        // Until every repo has a starting point, a 304 could hide threads skipped just now.
        if watchedRepos.allSatisfy({ state.watchedSince[$0] != nil }) {
            notificationsLastModified = response.header("Last-Modified")
        }

        var active: Set<String> = []
        for thread in threads where thread.reason == "ci_activity" && watchedRepos.contains(thread.repository.fullName) {
            if ciActivitySeen[thread.id] != thread.updatedAt {
                ciActivitySeen[thread.id] = thread.updatedAt
                active.insert(thread.repository.fullName)
            }
        }
        return active
    }

    /// Remembers the newest push to any branch. Pushes to forks aren't in the log.
    private func fetchLatestPush(_ repo: String) async throws {
        let cached = pushCache[repo]
        let response = try await get(
            "repos/\(repo)/activity",
            query: ["per_page": "10"],
            headers: cached?.etag.map { ["If-None-Match": $0] } ?? [:]
        )
        guard response.status != 304 else { return }
        let push = try GitHubJSON.decode([GitHubActivity].self, from: response.data).first(where: \.isPush)
        pushCache[repo] = (
            response.header("ETag"),
            push.map { GitHubLatestCI.Commit(repo: repo, sha: $0.after, date: $0.timestamp) }
        )
    }

    private func fetchCheckRuns(_ repo: String, sha: String) async throws -> [GitHubCheckRun] {
        let path = "repos/\(repo)/commits/\(sha)/check-runs"
        let key = Self.commitKey(repo, sha)
        let cached = checkCache[key]
        var runs: [GitHubCheckRun] = []
        for page in 1...10 {
            let response = try await get(
                path,
                query: ["per_page": "\(Self.pageSize)", "page": "\(page)"],
                headers: page == 1 ? (cached.map { ["If-None-Match": $0.etag] } ?? [:]) : [:]
            )
            if response.status == 304, let cached { return cached.runs }
            let result = try GitHubJSON.decode(GitHubCheckRunPage.self, from: response.data)
            runs += result.checkRuns
            if runs.count >= result.totalCount || result.checkRuns.isEmpty {
                // An ETag covers one page, so only single-page results are cached.
                checkCache[key] = page == 1 ? response.header("ETag").map { ($0, runs) } : nil
                break
            }
        }
        return runs
    }

    // MARK: Requests

    /// Every authenticated request goes through here: token refresh, 401 and rate limits.
    private func get(
        _ path: String,
        query: [String: String] = [:],
        headers: [String: String] = [:]
    ) async throws -> GitHubResponse {
        let session = generation
        guard var current = token else { throw GitHubError.unauthorized }
        let now = Date()
        if let until = backoff.blockedUntil, backoff.isBlocked(at: now) {
            throw GitHubError.rateLimited(until: until)
        }
        if current.refreshToken != nil, let expiry = current.expiresAt, expiry < now.addingTimeInterval(300) {
            current = try await refresh(current, session: session)
        }

        var response = try await client.get(path, query: query, headers: headers, token: current)
        guard session == generation else { throw CancellationError() }
        if response.status == 401, current.refreshToken != nil {
            current = try await refresh(current, session: session)
            response = try await client.get(path, query: query, headers: headers, token: current)
            guard session == generation else { throw CancellationError() }
        }
        if response.status == 401 {
            expireSession()
            throw GitHubError.unauthorized
        }
        if backoff.note(response, now: Date()) {
            throw GitHubError.rateLimited(until: backoff.blockedUntil ?? Date())
        }
        guard (200..<300).contains(response.status) || response.status == 304 else {
            throw GitHubError.http(response.status)
        }
        return response
    }

    /// Refresh tokens work once, so concurrent callers share a single exchange.
    private func refresh(_ old: GitHubToken, session: Int) async throws -> GitHubToken {
        if let token, token != old { return token }
        let task: Task<GitHubToken, Error>
        if let refreshTask {
            task = refreshTask
        } else {
            task = Task { try await self.exchangeRefreshToken(old, session: session) }
            refreshTask = task
        }
        return try await task.value
    }

    private func exchangeRefreshToken(_ old: GitHubToken, session: Int) async throws -> GitHubToken {
        defer { if session == generation { refreshTask = nil } }
        guard let refreshToken = old.refreshToken else { throw GitHubError.unauthorized }
        let response = try await client.refresh(refreshToken)
        guard session == generation else { throw CancellationError() }
        guard let renewed = response.token(now: Date()) else {
            expireSession()
            throw GitHubError.unauthorized
        }
        token = renewed
        scopes = renewed.scopes
        if !tokenStore.save(renewed) {
            logger.error("Couldn't save the refreshed sign-in to the Keychain")
        }
        return renewed
    }

    // MARK: Helpers

    private func publishState() {
        if items != state.items { items = state.items }
        if lastChecked != state.lastChecked { lastChecked = state.lastChecked }
    }

    private func saveState() {
        do {
            try stateFile.save(state)
        } catch {
            logger.error("Couldn't save GitHub state: \(Self.summary(of: error), privacy: .public)")
        }
    }

    /// Error type and code only: full descriptions can contain URLs of private repos.
    private static func summary(of error: Error) -> String {
        if let error = error as? GitHubError {
            switch error {
            case .unauthorized: return "unauthorized"
            case .rateLimited: return "rate limited"
            case .http(let status): return "HTTP \(status)"
            case .invalidResponse: return "invalid response"
            }
        }
        let error = error as NSError
        return "\(error.domain) \(error.code)"
    }
}

// MARK: - Card

struct GitHubView: View {
    @ObservedObject var github: GitHubMonitor
    let onOpenSettings: () -> Void

    /// Vertical scrolling over the island changes the volume, so rows are capped, not scrolled.
    private static let visibleRows = 4

    var body: some View {
        switch github.account {
        case .signedOut:
            prompt("See new pull requests and CI results here.", button: "Connect GitHub…")
        case .expired:
            prompt("Session expired, sign in again.", button: "Sign In…")
        case .signedIn:
            if github.watchedRepos.isEmpty {
                prompt("Choose which repositories to watch.", button: "Choose Repositories…")
            } else if github.items.isEmpty {
                allClear
            } else {
                list
            }
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(summary)
                    .font(.system(size: 11, weight: .semibold))
                Spacer(minLength: 6)
                GitHubFreshnessLabel(github: github)
                Button {
                    withAnimation(NotchViewModel.spring) { github.markAllRead() }
                } label: {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableButtonStyle())
                .help("Mark all as read")
                .accessibilityLabel("Mark all as read")
            }
            .padding(.horizontal, 4)
            ForEach(visibleItems) { item in
                GitHubRow(item: item) {
                    withAnimation(NotchViewModel.spring) { github.open(item) }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// Failures first, so they are never among the rows that don't fit; then newest first.
    private var visibleItems: [GitHubItem] {
        let failures = github.items.filter { $0.kind == .ciFailure }
        let others = github.items.filter { $0.kind != .ciFailure }
        return Array((failures + others).prefix(Self.visibleRows))
    }

    private var summary: String {
        var parts: [String] = []
        if github.pullCount > 0 { parts.append(github.pullCount == 1 ? "1 PR" : "\(github.pullCount) PRs") }
        if github.ciCount > 0 { parts.append(github.ciCount == 1 ? "1 CI result" : "\(github.ciCount) CI results") }
        return parts.joined(separator: " · ")
    }

    private var allClear: some View {
        VStack(spacing: 6) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(.white.opacity(0.5))
            if github.lastChecked != nil {
                Text("All clear")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
            }
            GitHubFreshnessLabel(github: github)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func prompt(_ text: String, button: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: NotchTab.github.symbol)
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260)
            Button(button, action: onOpenSettings)
                .buttonStyle(ChipButtonStyle(tint: .white, isSelected: true))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The ring from GitHub's PR checks box: one segment per state, sized by its share of the
/// checks. Green passed, red failed, yellow running, gray skipped or no checks at all.
struct GitHubChecksRing: View {
    struct Segment: Equatable {
        let color: Color
        let start: Double
        let end: Double
    }

    let counts: GitHubCheckCounts
    private static let lineWidth: CGFloat = 3
    private static let gap = 0.05
    /// Keeps one failure among dozens of checks visible.
    private static let minimumShare = 0.12

    var body: some View {
        ZStack {
            ForEach(Array(Self.segments(for: counts).enumerated()), id: \.offset) { _, segment in
                Circle()
                    .trim(from: segment.start, to: segment.end)
                    .stroke(segment.color, style: StrokeStyle(lineWidth: Self.lineWidth))
                    .rotationEffect(.degrees(-90))
            }
        }
        .padding(Self.lineWidth / 2)
        .frame(width: 14, height: 14)
        .accessibilityElement()
        .accessibilityLabel(label)
    }

    static func segments(for counts: GitHubCheckCounts) -> [Segment] {
        let parts: [(color: Color, count: Int)] = [
            (.green, counts.passed), (.red, counts.failed), (.yellow, counts.running), (.gray, counts.other),
        ].filter { $0.1 > 0 }
        guard parts.count > 1 else {
            return [Segment(color: parts.first?.color ?? .gray, start: 0, end: 1)]
        }
        let total = Double(parts.reduce(0) { $0 + $1.count })
        let weights = parts.map { max(minimumShare, Double($0.count) / total) }
        let scale = 1 / weights.reduce(0, +)
        var position = 0.0
        return zip(parts, weights).map { part, weight in
            let start = position
            position += weight * scale
            return Segment(color: part.color, start: start + gap / 2, end: position - gap / 2)
        }
    }

    private var label: String {
        let parts = [
            (counts.passed, "passed"), (counts.failed, "failed"), (counts.running, "running"), (counts.other, "skipped"),
        ].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        return parts.isEmpty ? "No checks" : "Checks: " + parts.joined(separator: ", ")
    }
}

/// "Checked 2:41 PM", or "Stale since 2:41 PM" when the last poll failed.
struct GitHubFreshnessLabel: View {
    @ObservedObject var github: GitHubMonitor

    var body: some View {
        Text(text)
            .font(.system(size: 10).monospacedDigit())
            .foregroundStyle(github.isStale ? Color.orange : Color.secondary)
            .lineLimit(1)
    }

    private var text: String {
        guard let date = github.lastChecked else {
            return github.isStale ? "Can't reach GitHub" : "Checking…"
        }
        let time = Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.month().day().hour().minute())
        return github.isStale ? "Stale since \(time)" : "Checked \(time)"
    }
}

private struct GitHubRow: View {
    let item: GitHubItem
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 8) {
                marker
                    .frame(width: 14)
                Text(item.title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text("\(shortRepo) #\(String(item.number))")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.55))
                    .fixedSize()
            }
            .padding(.horizontal, 8)
            .frame(height: 25)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.07)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(item.headline): \(item.title)")
        .accessibilityLabel("\(item.headline): \(item.title), \(item.repo) number \(item.number)")
    }

    /// Repo name without its owner, capped so the title keeps most of the row.
    private var shortRepo: String {
        let name = item.repo.split(separator: "/").last.map(String.init) ?? item.repo
        return name.count > 20 ? name.prefix(19) + "…" : name
    }

    @ViewBuilder
    private var marker: some View {
        switch item.kind {
        case .ciFailure:
            Circle().fill(Color.red).frame(width: 7, height: 7)
        case .ciSuccess:
            Circle().fill(Color.green).frame(width: 7, height: 7)
        case .pull:
            Image(systemName: "arrow.triangle.pull")
                .font(.system(size: 10, weight: .semibold))
        case .review:
            Image(systemName: "eye.fill")
                .font(.system(size: 10, weight: .semibold))
        }
    }
}
