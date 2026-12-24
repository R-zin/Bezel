import Foundation
import Testing
@testable import Bezel

// MARK: - Fixtures (trimmed GitHub REST responses)

private enum Fixture {
    static let notifications = """
    [
      {
        "id": "101", "unread": true, "reason": "review_requested",
        "updated_at": "2026-12-20T10:05:00Z", "last_read_at": null,
        "subject": {
          "title": "Add retry logic",
          "url": "https://api.github.com/repos/acme/app/pulls/42",
          "latest_comment_url": null, "type": "PullRequest"
        },
        "repository": {"id": 1, "full_name": "acme/app", "private": false, "html_url": "https://github.com/acme/app"}
      },
      {
        "id": "102", "unread": true, "reason": "ci_activity",
        "updated_at": "2026-12-20T10:06:00Z", "last_read_at": null,
        "subject": {"title": "CI workflow run failed for main branch", "url": null, "latest_comment_url": null, "type": "CheckSuite"},
        "repository": {"id": 1, "full_name": "acme/app", "private": false, "html_url": "https://github.com/acme/app"}
      }
    ]
    """

    static func pulls(_ entries: [(number: Int, sha: String, created: String)]) -> String {
        "[" + entries.map { entry in
            """
            {"number": \(entry.number), "state": "open", "draft": false, "title": "PR \(entry.number)", "body": null,
             "html_url": "https://github.com/acme/app/pull/\(entry.number)", "created_at": "\(entry.created)",
             "user": {"login": "octocat"}, "head": {"ref": "topic", "sha": "\(entry.sha)", "repo": null}}
            """
        }.joined(separator: ",") + "]"
    }

    static func activity(_ entries: [(sha: String, type: String, time: String)]) -> String {
        "[" + entries.map {
            """
            {"id": 1, "before": "000", "after": "\($0.sha)", "ref": "refs/heads/main", "timestamp": "\($0.time)",
             "activity_type": "\($0.type)", "actor": null}
            """
        }.joined(separator: ",") + "]"
    }

    static func checks(_ runs: [(status: String, conclusion: String?)]) -> String {
        let list = runs.enumerated().map { index, run in
            let conclusion = run.conclusion.map { "\"\($0)\"" } ?? "null"
            let completed = run.conclusion == nil ? "null" : "\"2026-12-20T10:0\(index + 3):00Z\""
            return """
            {"id": \(index), "name": "job-\(index)", "status": "\(run.status)", "conclusion": \(conclusion),
             "html_url": "https://github.com/acme/app/runs/\(index)", "started_at": "2026-12-20T10:01:00Z", "completed_at": \(completed)}
            """
        }
        return "{\"total_count\": \(runs.count), \"check_runs\": [\(list.joined(separator: ","))]}"
    }
}

private func date(_ string: String) -> Date {
    ISO8601DateFormatter().date(from: string)!
}

private func decodePulls(_ entries: [(number: Int, sha: String, created: String)]) throws -> [GitHubPull] {
    try GitHubJSON.decode([GitHubPull].self, from: Data(Fixture.pulls(entries).utf8))
}

private func decodeRuns(_ runs: [(status: String, conclusion: String?)]) throws -> [GitHubCheckRun] {
    try GitHubJSON.decode(GitHubCheckRunPage.self, from: Data(Fixture.checks(runs).utf8)).checkRuns
}

private let watchStart = date("2026-12-20T10:00:00Z")
private let before = "2026-12-01T09:00:00Z"
private let after = "2026-12-20T10:02:00Z"

// MARK: - Decoding

@Suite struct GitHubDecodingTests {
    @Test func decodesNotifications() throws {
        let threads = try GitHubJSON.decode([GitHubThread].self, from: Data(Fixture.notifications.utf8))
        #expect(threads.map(\.reason) == ["review_requested", "ci_activity"])
        #expect(threads[0].pullNumber == 42)
        #expect(threads[0].updatedAt == date("2026-12-20T10:05:00Z"))
        #expect(threads[1].subject.url == nil && threads[1].pullNumber == nil)
    }

    @Test func decodesPulls() throws {
        let pulls = try decodePulls([(42, "abc", after)])
        #expect(pulls.first?.number == 42)
        #expect(pulls.first?.head.sha == "abc")
        #expect(pulls.first?.htmlURL.absoluteString == "https://github.com/acme/app/pull/42")
    }

    @Test func decodesCheckRuns() throws {
        let runs = try decodeRuns([("completed", "success"), ("in_progress", nil)])
        #expect(runs[0].conclusion == "success" && runs[0].completedAt == date("2026-12-20T10:03:00Z"))
        #expect(runs[1].conclusion == nil && runs[1].completedAt == nil)
    }

    @Test func combinesCheckRuns() throws {
        #expect(GitHubCheckState([]) == .none)
        #expect(GitHubCheckState(try decodeRuns([("completed", "success"), ("queued", nil)])) == .pending)
        #expect(GitHubCheckState(try decodeRuns([("completed", "success"), ("completed", "skipped")])) == .success)
        #expect(GitHubCheckState(try decodeRuns([("completed", "timed_out"), ("queued", nil)])) == .failure)
        #expect(GitHubCheckState(try decodeRuns([("completed", "success"), ("completed", "cancelled")])) == .inconclusive)
    }

    @Test func readsBothKindsOfToken() throws {
        let now = Date(timeIntervalSince1970: 1000)
        let lasting = try GitHubJSON.decode(GitHubTokenResponse.self, from: Data(
            #"{"access_token":"gho_x","token_type":"bearer","scope":"notifications,repo"}"#.utf8))
        #expect(lasting.token(now: now)?.expiresAt == nil)
        #expect(lasting.token(now: now)?.scopes == ["notifications", "repo"])

        let expiring = try GitHubJSON.decode(GitHubTokenResponse.self, from: Data(
            #"{"access_token":"gho_x","expires_in":28800,"refresh_token":"ghr_y","scope":"notifications"}"#.utf8))
        let token = try #require(expiring.token(now: now))
        #expect(token.refreshToken == "ghr_y" && token.expiresAt == now.addingTimeInterval(28800))
        #expect(!"\(token) \(String(reflecting: token))".contains("gho_"))
    }
}

// MARK: - Events & deduplication

@Suite struct GitHubStateTests {
    /// A state that has watched acme/app since `watchStart`.
    private func watching() -> GitHubState {
        var state = GitHubState()
        _ = state.apply(pulls: [], repo: "acme/app", isComplete: true, serverDate: watchStart)
        return state
    }

    @Test func existingPullsAreNotNews() throws {
        var state = GitHubState()
        let pulls = try decodePulls([(1, "aaa", before)])
        #expect(state.apply(pulls: pulls, repo: "acme/app", isComplete: true, serverDate: watchStart).isEmpty)
        let runs = [GitHubCheckRun(name: "old", status: "completed", conclusion: "failure", htmlURL: nil, completedAt: date(before))]
        #expect(state.apply(runs: runs, pull: pulls[0], repo: "acme/app") == nil)
    }

    @Test func newPullIsReportedOnceEvenAfterPushAndRelaunch() throws {
        var state = watching()
        #expect(state.apply(pulls: try decodePulls([(2, "aaa", after)]), repo: "acme/app", isComplete: true, serverDate: Date()).count == 1)

        let file = GitHubStateFile(url: FileManager.default.temporaryDirectory.appendingPathComponent("bezel-\(UUID())/state.json"))
        defer { try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent()) }
        try file.save(state)
        var relaunched = file.load()
        #expect(relaunched == state)
        #expect(relaunched.apply(pulls: try decodePulls([(2, "bbb", after)]), repo: "acme/app", isComplete: true, serverDate: Date()).isEmpty)

        relaunched.markAllRead()
        #expect(relaunched.apply(pulls: try decodePulls([(2, "bbb", after)]), repo: "acme/app", isComplete: true, serverDate: Date()).isEmpty)
        #expect(relaunched.items.isEmpty)
    }

    @Test func reportsOnlyCheckTransitions() throws {
        var state = watching()
        let pull = try decodePulls([(3, "aaa", before)])[0]
        let pending = try decodeRuns([("in_progress", nil)])
        let failed = try decodeRuns([("completed", "failure")])
        let passed = try decodeRuns([("completed", "success")])

        #expect(state.apply(runs: pending, pull: pull, repo: "acme/app") == nil)
        let failure = state.apply(runs: failed, pull: pull, repo: "acme/app")
        #expect(failure?.kind == .ciFailure)
        #expect(failure?.id == "acme/app#3@aaa:failure")
        #expect(failure?.url.absoluteString == "https://github.com/acme/app/runs/0")
        #expect(state.apply(runs: failed, pull: pull, repo: "acme/app") == nil)

        // Re-run fails again: same PR, commit and conclusion, so no second notification.
        #expect(state.apply(runs: pending, pull: pull, repo: "acme/app") == nil)
        #expect(state.apply(runs: failed, pull: pull, repo: "acme/app") == nil)

        // Re-run passes: a new conclusion, which replaces the failed row.
        #expect(state.apply(runs: passed, pull: pull, repo: "acme/app")?.kind == .ciSuccess)
        #expect(state.items.map(\.kind) == [.ciSuccess])
    }

    @Test func newCommitStartsOver() throws {
        var state = watching()
        let first = try decodePulls([(3, "aaa", before)])
        let second = try decodePulls([(3, "bbb", before)])
        let failed = try decodeRuns([("completed", "failure")])
        #expect(state.apply(runs: failed, pull: first[0], repo: "acme/app") != nil)
        _ = state.apply(pulls: second, repo: "acme/app", isComplete: true, serverDate: Date())
        #expect(state.items.isEmpty)
        #expect(state.apply(runs: failed, pull: second[0], repo: "acme/app")?.id == "acme/app#3@bbb:failure")
    }

    @Test func reviewRequestsAreReportedOnceForWatchedRepos() throws {
        let threads = try GitHubJSON.decode([GitHubThread].self, from: Data(Fixture.notifications.utf8))
        var unwatched = GitHubState()
        #expect(unwatched.apply(threads: threads).isEmpty)

        var state = watching()
        let items = state.apply(threads: threads)
        #expect(items.map(\.kind) == [.review])
        #expect(items.first?.url.absoluteString == "https://github.com/acme/app/pull/42")
        #expect(state.apply(threads: threads).isEmpty)
    }

    @Test func closedPullsLeaveTheCard() throws {
        var state = watching()
        _ = state.apply(pulls: try decodePulls([(2, "aaa", after)]), repo: "acme/app", isComplete: true, serverDate: Date())
        #expect(state.items.count == 1)
        _ = state.apply(pulls: [], repo: "acme/app", isComplete: true, serverDate: Date())
        #expect(state.items.isEmpty)
    }
}

// MARK: - Pacing

@Suite struct GitHubBackoffTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func followsPollIntervalButNeverBelowAMinute() {
        var backoff = GitHubBackoff()
        #expect(backoff.note(GitHubResponse(status: 304, headers: ["x-poll-interval": "120"]), now: now) == false)
        #expect(backoff.nextPoll(lastPoll: now, now: now) == now.addingTimeInterval(120))
        _ = backoff.note(GitHubResponse(status: 200, headers: ["X-Poll-Interval": "5"]), now: now)
        #expect(backoff.nextPoll(lastPoll: now, now: now) == now.addingTimeInterval(60))
        #expect(backoff.nextPoll(lastPoll: nil, now: now) == now)
    }

    @Test(arguments: [403, 429])
    func waitsForTheResetHeader(status: Int) {
        var backoff = GitHubBackoff()
        let reset = String(Int(now.timeIntervalSince1970) + 900)
        #expect(backoff.note(GitHubResponse(status: status, headers: ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": reset]), now: now) == true)
        #expect(backoff.nextPoll(lastPoll: now, now: now) == now.addingTimeInterval(900))
        #expect(backoff.isBlocked(at: now.addingTimeInterval(899)))
        #expect(!backoff.isBlocked(at: now.addingTimeInterval(901)))
    }

    @Test func retryAfterWins() {
        var backoff = GitHubBackoff()
        #expect(backoff.note(GitHubResponse(status: 403, headers: ["Retry-After": "300"]), now: now) == true)
        #expect(backoff.nextPoll(lastPoll: now, now: now) == now.addingTimeInterval(300))
    }

    @Test func secondaryLimitsBackOffExponentially() {
        var backoff = GitHubBackoff()
        let limited = GitHubResponse(status: 429)
        var delays: [TimeInterval] = []
        for _ in 0..<8 {
            _ = backoff.note(limited, now: now)
            delays.append(backoff.blockedUntil!.timeIntervalSince(now))
        }
        #expect(delays == [60, 120, 240, 480, 960, 1920, 3600, 3600])
        _ = backoff.note(GitHubResponse(status: 200), now: now)
        #expect(backoff.blockedUntil == nil)
    }

    @Test func plainForbiddenIsNotARateLimit() {
        var backoff = GitHubBackoff()
        #expect(backoff.note(GitHubResponse(status: 403, headers: ["X-RateLimit-Remaining": "4999"]), now: now) == false)
        #expect(backoff.blockedUntil == nil)
    }

    @Test func devicePollingRespectsSlowDown() throws {
        func answer(_ json: String) throws -> GitHubTokenResponse {
            try GitHubJSON.decode(GitHubTokenResponse.self, from: Data(json.utf8))
        }
        var poll = GitHubDevicePoll(interval: 5)
        #expect(poll.handle(try answer(#"{"error":"authorization_pending"}"#), now: now) == .keepWaiting)
        #expect(poll.interval == 5)
        #expect(poll.handle(try answer(#"{"error":"slow_down"}"#), now: now) == .keepWaiting)
        #expect(poll.interval == 10)
        #expect(poll.handle(try answer(#"{"error":"slow_down","interval":20}"#), now: now) == .keepWaiting)
        #expect(poll.interval == 20)
        guard case .failed = poll.handle(try answer(#"{"error":"access_denied"}"#), now: now) else {
            Issue.record("access_denied should stop polling")
            return
        }
    }
}

// MARK: - Monitor (scripted transport, no network)

private final class ScriptedTransport: GitHubTransport {
    var requests: [URLRequest] = []
    var handler: (URLRequest) throws -> GitHubResponse

    init(_ handler: @escaping (URLRequest) throws -> GitHubResponse) {
        self.handler = handler
    }

    @MainActor
    func send(_ request: URLRequest) async throws -> GitHubResponse {
        requests.append(request)
        return try handler(request)
    }
}

private final class MemoryTokenStore: GitHubTokenStore {
    var token: GitHubToken?
    init(_ token: GitHubToken?) { self.token = token }
    func load() -> GitHubToken? { token }
    func save(_ token: GitHubToken) -> Bool { self.token = token; return true }
    func delete() -> Bool { token = nil; return true }
}

private final class RecordingNotifier: GitHubNotifying {
    var permissionRequests = 0
    var posted: [GitHubItem] = []
    func activate() {}
    func requestPermission() async { permissionRequests += 1 }
    func isDenied() async -> Bool { false }
    func post(_ items: [GitHubItem]) { posted += items }
}

@MainActor
@Suite struct GitHubMonitorTests {
    @MainActor
    private final class Harness {
        let transport: ScriptedTransport
        let store: MemoryTokenStore
        let notifier = RecordingNotifier()
        let file = GitHubStateFile(url: FileManager.default.temporaryDirectory.appendingPathComponent("bezel-\(UUID())/state.json"))
        let suite = "bezel-tests-\(UUID())"
        let defaults: UserDefaults
        var waits: [TimeInterval] = []

        init(token: GitHubToken?, handler: @escaping (URLRequest) throws -> GitHubResponse) throws {
            transport = ScriptedTransport(handler)
            store = MemoryTokenStore(token)
            defaults = UserDefaults(suiteName: suite)!
            defaults.set(["acme/app"], forKey: "githubWatchedRepos")
            var state = GitHubState()
            state.login = "octocat"
            _ = state.apply(pulls: [], repo: "acme/app", isComplete: true, serverDate: watchStart)
            state.lastChecked = watchStart
            try file.save(state)
        }

        func monitor() -> GitHubMonitor {
            GitHubMonitor(
                transport: transport, tokenStore: store, stateFile: file, notifier: notifier, defaults: defaults,
                sleep: { [weak self] in self?.waits.append($0) }
            )
        }

        func cleanUp() {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent())
        }
    }

    private let lasting = GitHubToken(accessToken: "gho_old", refreshToken: nil, expiresAt: nil, scopes: ["notifications"])

    private func respond(_ json: String, headers: [String: String] = [:]) -> GitHubResponse {
        GitHubResponse(status: 200, headers: headers, data: Data(json.utf8))
    }

    /// PR 7 is new and its CI just failed.
    private func busyRepo(_ request: URLRequest) -> GitHubResponse {
        let path = request.url!.path
        if path.hasSuffix("/pulls") {
            if request.value(forHTTPHeaderField: "If-None-Match") == "\"p1\"" { return GitHubResponse(status: 304) }
            return respond(Fixture.pulls([(7, "abc", after)]), headers: ["ETag": "\"p1\""])
        }
        if path.hasSuffix("/activity") { return respond("[]") }
        if path == "/notifications" {
            if request.value(forHTTPHeaderField: "If-Modified-Since") == "yesterday" { return GitHubResponse(status: 304) }
            return respond("[]", headers: ["Last-Modified": "yesterday", "X-Poll-Interval": "60"])
        }
        return respond(Fixture.checks([("completed", "failure")]), headers: ["ETag": "\"c1\""])
    }

    @Test func rejectedTokenSignsOutAndDeletesIt() async throws {
        let harness = try Harness(token: lasting) { _ in GitHubResponse(status: 401) }
        defer { harness.cleanUp() }
        let monitor = harness.monitor()
        monitor.start()
        #expect(monitor.account == .signedIn("octocat"))

        await monitor.pollNow()
        #expect(monitor.account == .expired("octocat"))
        #expect(harness.store.token == nil)
        #expect(monitor.watchedRepos == ["acme/app"])

        // No more requests without a token, and the state survives a relaunch.
        await monitor.pollNow()
        #expect(harness.transport.requests.count == 1)
        let relaunched = harness.monitor()
        relaunched.start()
        #expect(relaunched.account == .expired("octocat"))
    }

    @Test func expiringTokenIsRefreshedWithoutASecret() async throws {
        let expiring = GitHubToken(accessToken: "gho_old", refreshToken: "ghr_1", expiresAt: .distantFuture, scopes: ["notifications"])
        let harness = try Harness(token: expiring) { request in
            if request.url == GitHubConfig.accessTokenURL {
                let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
                #expect(body.contains("grant_type=refresh_token") && body.contains("refresh_token=ghr_1"))
                #expect(!body.contains("client_secret"))
                return self.respond(#"{"access_token":"gho_new","refresh_token":"ghr_2","expires_in":28800,"scope":"notifications"}"#)
            }
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer gho_new" else { return GitHubResponse(status: 401) }
            return self.busyRepo(request)
        }
        defer { harness.cleanUp() }
        let monitor = harness.monitor()
        monitor.start()
        await monitor.pollNow()
        #expect(monitor.account == .signedIn("octocat"))
        #expect(harness.store.token?.refreshToken == "ghr_2")
        #expect(monitor.items.count == 2)
    }

    @Test func notifiesOncePerEventAndUsesConditionalRequests() async throws {
        let harness = try Harness(token: lasting, handler: busyRepo)
        defer { harness.cleanUp() }
        let monitor = harness.monitor()
        monitor.notifyPulls = true
        monitor.notifyCI = true
        monitor.start()
        await monitor.pollNow()
        #expect(Set(harness.notifier.posted.map(\.kind)) == [.pull, .ciFailure])
        #expect(monitor.pullCount == 1 && monitor.ciCount == 1)

        await monitor.pollNow()
        #expect(harness.notifier.posted.count == 2)
        #expect(!monitor.isStale)
        func lastRequest(_ suffix: String) -> URLRequest? {
            harness.transport.requests.last { $0.url!.path.hasSuffix(suffix) }
        }
        #expect(lastRequest("/pulls")?.value(forHTTPHeaderField: "If-None-Match") == "\"p1\"")
        #expect(lastRequest("/notifications")?.value(forHTTPHeaderField: "If-Modified-Since") == "yesterday")

        let relaunched = harness.monitor()
        relaunched.start()
        await relaunched.pollNow()
        #expect(harness.notifier.posted.count == 2)
        #expect(relaunched.items.count == 2)
    }

    @Test func staysQuietAndNeverPromptsUntilTurnedOn() async throws {
        let harness = try Harness(token: lasting, handler: busyRepo)
        defer { harness.cleanUp() }
        let monitor = harness.monitor()
        monitor.start()
        await monitor.pollNow()
        #expect(monitor.items.count == 2)
        #expect(harness.notifier.posted.isEmpty)
        #expect(harness.notifier.permissionRequests == 0)

        monitor.notifyReviews = true
        for _ in 0..<20 where harness.notifier.permissionRequests == 0 { await Task.yield() }
        #expect(harness.notifier.permissionRequests == 1)
    }

    @Test func offlineKeepsTheLastGoodState() async throws {
        let harness = try Harness(token: lasting, handler: busyRepo)
        defer { harness.cleanUp() }
        let monitor = harness.monitor()
        monitor.start()
        await monitor.pollNow()
        let checked = monitor.lastChecked

        harness.transport.handler = { _ in throw URLError(.notConnectedToInternet) }
        await monitor.pollNow()
        #expect(monitor.isStale)
        #expect(monitor.lastChecked == checked)
        #expect(monitor.items.count == 2)
        #expect(monitor.account == .signedIn("octocat"))

        harness.transport.handler = busyRepo
        await monitor.pollNow()
        #expect(!monitor.isStale)
    }

    @Test func rateLimitStopsFurtherRequests() async throws {
        let harness = try Harness(token: lasting) { _ in GitHubResponse(status: 429, headers: ["Retry-After": "600"]) }
        defer { harness.cleanUp() }
        let monitor = harness.monitor()
        monitor.start()
        await monitor.pollNow()
        await monitor.pollNow()
        #expect(harness.transport.requests.count == 1)
        #expect(monitor.isStale)
    }

    @Test func missingRepoAndNotificationsDontBreakTheRest() async throws {
        let harness = try Harness(token: lasting) { request in
            let path = request.url!.path
            if path == "/repos/acme/gone/pulls" { return GitHubResponse(status: 404) }
            if path == "/notifications" { return GitHubResponse(status: 403) }
            return self.busyRepo(request)
        }
        defer { harness.cleanUp() }
        harness.defaults.set(["acme/app", "acme/gone"], forKey: "githubWatchedRepos")
        let monitor = harness.monitor()
        monitor.start()
        await monitor.pollNow()
        #expect(monitor.unavailableRepos == ["acme/gone"])
        #expect(monitor.notificationsUnavailable)
        #expect(monitor.items.count == 2 && !monitor.isStale)

        // Neither is asked again right away.
        let count = harness.transport.requests.count
        await monitor.pollNow()
        let revisited = harness.transport.requests.dropFirst(count).map { $0.url!.path }
        #expect(revisited.contains("/repos/acme/app/pulls"))
        #expect(!revisited.contains { $0.contains("acme/gone") || $0 == "/notifications" })
    }

    @Test func tracksCIOfTheLatestPush() async throws {
        var sha = "one"
        var run: (status: String, conclusion: String?) = ("completed", "success")
        let harness = try Harness(token: lasting) { request in
            let path = request.url!.path
            if path.hasSuffix("/pulls") { return self.respond("[]") }
            if path == "/notifications" { return self.respond("[]") }
            if path.hasSuffix("/activity") {
                return self.respond(Fixture.activity([
                    ("000", "branch_deletion", "2026-12-20T12:00:00Z"), (sha, "push", after),
                ]))
            }
            #expect(path == "/repos/acme/app/commits/\(sha)/check-runs")
            return self.respond(Fixture.checks([run]))
        }
        defer { harness.cleanUp() }
        let monitor = harness.monitor()
        var changes: [GitHubCheckState] = []
        monitor.onLatestCIChange = { changes.append($0.state) }
        monitor.start()
        await monitor.pollNow()
        #expect(monitor.latestCI?.state == .success)
        #expect(changes.isEmpty)

        sha = "two"
        run = ("in_progress", nil)
        await monitor.pollNow()
        await monitor.pollNow()
        run = ("completed", "failure")
        await monitor.pollNow()
        #expect(changes == [.pending, .failure])

        monitor.setWatched("acme/app", false)
        #expect(monitor.latestCI == nil)
    }

    @Test func activityLogIsOptional() async throws {
        let harness = try Harness(token: lasting) { request in
            request.url!.path.hasSuffix("/activity") ? GitHubResponse(status: 403) : self.busyRepo(request)
        }
        defer { harness.cleanUp() }
        let monitor = harness.monitor()
        monitor.start()
        await monitor.pollNow()
        #expect(!monitor.isStale)
        #expect(monitor.latestCI?.commit.sha == "abc")
        #expect(monitor.latestCI?.state == .failure)
    }

    @Test func deviceFlowSignsInAndSignOutForgetsEverything() async throws {
        var answers = [
            #"{"error":"authorization_pending"}"#,
            #"{"error":"slow_down","interval":10}"#,
            #"{"access_token":"gho_new","token_type":"bearer","scope":"notifications"}"#,
        ]
        let harness = try Harness(token: nil) { request in
            switch request.url!.path {
            case "/login/device/code":
                #expect(String(decoding: request.httpBody ?? Data(), as: UTF8.self).hasSuffix("scope=notifications"))
                return self.respond(#"{"device_code":"d","user_code":"WDJB-MJHT","verification_uri":"https://github.com/login/device","expires_in":900,"interval":5}"#)
            case "/login/oauth/access_token": return self.respond(answers.removeFirst())
            case "/user": return self.respond(#"{"login":"octocat"}"#)
            case "/user/repos": return self.respond(#"[{"full_name":"acme/app","private":true}]"#)
            default: return self.busyRepo(request)
            }
        }
        defer { harness.cleanUp() }
        let monitor = harness.monitor()
        monitor.start()
        await monitor.runSignIn(includePrivate: false)
        #expect(harness.waits == [5, 5, 10])
        #expect(monitor.account == .signedIn("octocat"))
        #expect(monitor.signInPhase == .idle)
        #expect(monitor.repos.map(\.fullName) == ["acme/app"])
        #expect(harness.store.token?.accessToken == "gho_new")

        // The token is only ever in the token store.
        await monitor.pollNow()
        #expect(!(try String(contentsOf: harness.file.url, encoding: .utf8)).contains("gho_"))
        #expect(!"\(harness.defaults.persistentDomain(forName: harness.suite) ?? [:])".contains("gho_"))

        monitor.signOut()
        #expect(monitor.account == .signedOut)
        #expect(harness.store.token == nil)
        #expect(monitor.items.isEmpty && monitor.watchedRepos.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: harness.file.url.path))
    }
}

@Suite struct GitHubPillTests {
    @Test func latestIsTheNewestPullOrPush() throws {
        let pulls = try decodePulls([(1, "old", before), (2, "pr", after)]).map { (repo: "acme/app", pull: $0) }
        func push(_ time: String) -> GitHubLatestCI.Commit { .init(repo: "acme/site", sha: "push", date: date(time)) }
        #expect(GitHubLatestCI.newest(pulls: pulls, pushes: [push(before)])?.sha == "pr")
        #expect(GitHubLatestCI.newest(pulls: pulls, pushes: [push("2026-12-21T00:00:00Z")])?.sha == "push")
        #expect(GitHubLatestCI.newest(pulls: [], pushes: []) == nil)
    }

    @Test func ringSplitsByCheckState() throws {
        let runs = try decodeRuns([
            ("completed", "success"), ("completed", "failure"), ("in_progress", nil), ("completed", "skipped"),
        ])
        let segments = GitHubChecksRing.segments(for: GitHubCheckCounts(runs))
        #expect(segments.map(\.color) == [.green, .red, .yellow, .gray])
        for (left, right) in zip(segments, segments.dropFirst()) { #expect(left.end < right.start) }

        #expect(GitHubChecksRing.segments(for: GitHubCheckCounts([])) == [.init(color: .gray, start: 0, end: 1)])
    }

    @Test func ringKeepsASingleFailureVisible() throws {
        var counts = GitHubCheckCounts([])
        counts.passed = 80
        counts.failed = 1
        let segments = GitHubChecksRing.segments(for: counts)
        #expect(segments.count == 2)
        #expect(segments[1].color == .red && segments[1].end - segments[1].start > 0.05)
        #expect(segments[1].end <= 1)
    }

    @Test func summarizesNewItems() {
        func item(_ kind: GitHubItem.Kind) -> GitHubItem {
            GitHubItem(id: "\(kind)", kind: kind, repo: "acme/app", number: 1, title: "x", url: GitHubConfig.apiBaseURL, date: Date())
        }
        #expect(PillNotification.github([item(.pull)]) == .github(text: "New PR", isFailure: false))
        #expect(PillNotification.github([item(.pull), item(.ciFailure)]) == .github(text: "2 new", isFailure: true))
    }
}
