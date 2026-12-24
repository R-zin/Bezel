import Foundation

/// One unread row in the notch card.
struct GitHubItem: Codable, Identifiable, Equatable {
    enum Kind: String, Codable {
        case pull
        case review
        case ciSuccess
        case ciFailure

        var isCI: Bool { self == .ciSuccess || self == .ciFailure }
    }

    /// Doubles as the seen ID.
    let id: String
    let kind: Kind
    let repo: String
    let number: Int
    let title: String
    let url: URL
    let date: Date

    var pullKey: String { GitHubState.key(repo, number) }

    var headline: String {
        switch kind {
        case .pull: return "New pull request"
        case .review: return "Review requested"
        case .ciSuccess: return "CI passed"
        case .ciFailure: return "CI failed"
        }
    }
}

/// Combined result of every check run on one commit.
enum GitHubCheckState: String, Codable {
    case none
    case pending
    case success
    case failure
    /// Finished without a verdict, e.g. cancelled or waiting for someone's approval.
    case inconclusive

    var isFinal: Bool { self == .success || self == .failure }

    init(_ runs: [GitHubCheckRun]) {
        let conclusions = runs.filter { $0.status == "completed" }.map { $0.conclusion ?? "" }
        if runs.isEmpty {
            self = .none
        } else if conclusions.contains(where: Self.failing.contains) {
            self = .failure
        } else if conclusions.count < runs.count {
            self = .pending
        } else if conclusions.allSatisfy(Self.passing.contains) {
            self = .success
        } else {
            self = .inconclusive
        }
    }

    static let failing: Set<String> = ["failure", "timed_out", "startup_failure"]
    private static let passing: Set<String> = ["success", "neutral", "skipped"]
}

/// How many checks are in each state, for the ring in the peek.
struct GitHubCheckCounts: Equatable {
    var passed = 0
    var failed = 0
    var running = 0
    /// Skipped, neutral, cancelled and the like.
    var other = 0

    init(_ runs: [GitHubCheckRun]) {
        for run in runs {
            if run.status != "completed" {
                running += 1
            } else if GitHubCheckState.failing.contains(run.conclusion ?? "") {
                failed += 1
            } else if run.conclusion == "success" {
                passed += 1
            } else {
                other += 1
            }
        }
    }
}

/// CI of the newest pull request or push across the watched repos.
struct GitHubLatestCI: Equatable {
    struct Commit: Equatable {
        let repo: String
        let sha: String
        let date: Date
    }

    let commit: Commit
    let state: GitHubCheckState
    let counts: GitHubCheckCounts

    init(commit: Commit, runs: [GitHubCheckRun]) {
        self.commit = commit
        state = GitHubCheckState(runs)
        counts = GitHubCheckCounts(runs)
    }

    /// The newest PR counts from when it was opened; pushes to it count as pushes.
    static func newest(pulls: [(repo: String, pull: GitHubPull)], pushes: [Commit]) -> Commit? {
        let opened = pulls.map { Commit(repo: $0.repo, sha: $0.pull.head.sha, date: $0.pull.createdAt) }
        return (opened + pushes).max { $0.date < $1.date }
    }

    /// Whether going from `previous` to this deserves a peek: CI started or reached an end.
    /// The first value after launch is only a starting point.
    func isNews(after previous: GitHubLatestCI?) -> Bool {
        guard let previous, state != .none else { return false }
        return previous.commit.sha != commit.sha || previous.state != state
    }
}

/// What Bezel remembers between launches: which events were already reported, the unread
/// rows, and the last CI state of each open PR. Never contains the token.
struct GitHubState: Codable, Equatable {
    struct CIRecord: Codable, Equatable {
        var sha: String
        var state: GitHubCheckState
    }

    static let seenLimit = 5000
    static let itemLimit = 50

    var login: String?
    /// Oldest first, so the limit drops the oldest.
    private(set) var seen: [String] = []
    private(set) var items: [GitHubItem] = []
    /// When each repo was first polled. Anything older is history, not news.
    private(set) var watchedSince: [String: Date] = [:]
    private(set) var ci: [String: CIRecord] = [:]
    var lastChecked: Date?

    static func key(_ repo: String, _ number: Int) -> String { "\(repo)#\(number)" }

    static func ciID(repo: String, number: Int, sha: String, state: GitHubCheckState) -> String {
        "\(key(repo, number))@\(sha):\(state.rawValue)"
    }

    // MARK: Events

    /// Returns the PRs that are new. `isComplete` says whether `pulls` is every open PR,
    /// so rows for closed ones can go.
    mutating func apply(pulls: [GitHubPull], repo: String, isComplete: Bool, serverDate: Date) -> [GitHubItem] {
        let since = watchedSince[repo] ?? serverDate
        watchedSince[repo] = since

        if isComplete {
            let open = Set(pulls.map { Self.key(repo, $0.number) })
            items.removeAll { $0.repo == repo && !open.contains($0.pullKey) }
            ci = ci.filter { !$0.key.hasPrefix(repo + "#") || open.contains($0.key) }
        }
        // A new push makes results for the previous commit irrelevant.
        for pull in pulls {
            let key = Self.key(repo, pull.number)
            if let record = ci[key], record.sha != pull.head.sha {
                ci[key] = nil
                items.removeAll { $0.pullKey == key && $0.kind.isCI }
            }
        }

        return pulls.filter { $0.createdAt > since }.compactMap { pull in
            report(GitHubItem(
                id: "\(Self.key(repo, pull.number)):opened",
                kind: .pull, repo: repo, number: pull.number,
                title: pull.title, url: pull.htmlURL, date: pull.createdAt
            ))
        }
    }

    /// Returns new review requests in watched repos. A thread is reported once, however many
    /// comments later bump it.
    mutating func apply(threads: [GitHubThread]) -> [GitHubItem] {
        threads.compactMap { thread in
            let repo = thread.repository.fullName
            guard thread.reason == "review_requested", let number = thread.pullNumber,
                  let since = watchedSince[repo], thread.updatedAt > since
            else { return nil }
            return report(GitHubItem(
                id: "review:\(thread.id)",
                kind: .review, repo: repo, number: number,
                title: thread.subject.title,
                url: thread.repository.htmlURL.appendingPathComponent("pull/\(number)"),
                date: thread.updatedAt
            ))
        }
    }

    /// Returns an item when a PR's checks reach a new verdict. A commit first seen with its
    /// checks already done counts only if they finished after the repo was first watched
    /// (fast CI can start and finish between two polls).
    mutating func apply(runs: [GitHubCheckRun], pull: GitHubPull, repo: String) -> GitHubItem? {
        let key = Self.key(repo, pull.number)
        let state = GitHubCheckState(runs)
        let previous = ci[key].flatMap { $0.sha == pull.head.sha ? $0.state : nil }
        ci[key] = CIRecord(sha: pull.head.sha, state: state)
        guard state.isFinal, state != previous else { return nil }

        // Replaces an outdated verdict for this PR, even if the new one was reported before.
        items.removeAll { $0.pullKey == key && $0.kind.isCI }

        let completed = runs.compactMap(\.completedAt).max()
        if previous == nil {
            guard let since = watchedSince[repo], let completed, completed > since else { return nil }
        }
        let run = state == .failure
            ? runs.first { GitHubCheckState.failing.contains($0.conclusion ?? "") }
            : runs.max { ($0.completedAt ?? .distantPast) < ($1.completedAt ?? .distantPast) }
        return report(GitHubItem(
            id: Self.ciID(repo: repo, number: pull.number, sha: pull.head.sha, state: state),
            kind: state == .failure ? .ciFailure : .ciSuccess,
            repo: repo, number: pull.number, title: pull.title,
            url: run?.htmlURL ?? pull.htmlURL,
            date: completed ?? Date()
        ))
    }

    private mutating func report(_ item: GitHubItem) -> GitHubItem? {
        guard !seen.contains(item.id) else { return nil }
        seen.append(item.id)
        if seen.count > Self.seenLimit {
            seen.removeFirst(seen.count - Self.seenLimit)
        }
        items.append(item)
        items.sort { $0.date > $1.date }
        if items.count > Self.itemLimit {
            items.removeLast(items.count - Self.itemLimit)
        }
        return item
    }

    // MARK: Housekeeping

    mutating func markRead(_ id: GitHubItem.ID) {
        items.removeAll { $0.id == id }
    }

    mutating func markAllRead() {
        items.removeAll()
    }

    /// Forgets repos that are no longer watched. Seen IDs stay, so re-adding one is quiet.
    mutating func keepOnly(repos: Set<String>) {
        items.removeAll { !repos.contains($0.repo) }
        watchedSince = watchedSince.filter { repos.contains($0.key) }
        ci = ci.filter { entry in
            entry.key.lastIndex(of: "#").map { repos.contains(String(entry.key[..<$0])) } ?? false
        }
    }
}

/// `~/Library/Application Support/Bezel/github-state.json`, readable only by the user.
struct GitHubStateFile {
    let url: URL

    static let standard = GitHubStateFile(
        url: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Bezel/github-state.json")
    )

    func load() -> GitHubState {
        guard let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(GitHubState.self, from: data)
        else { return GitHubState() }
        return state
    }

    func save(_ state: GitHubState) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func delete() {
        try? FileManager.default.removeItem(at: url)
    }
}
