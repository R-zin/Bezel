import Foundation
import Security

// MARK: - API models

struct GitHubUser: Decodable, Equatable {
    let login: String
}

struct GitHubRepo: Decodable, Equatable {
    let fullName: String
    let isPrivate: Bool

    enum CodingKeys: String, CodingKey {
        case fullName = "full_name"
        case isPrivate = "private"
    }
}

struct GitHubPull: Decodable, Equatable {
    struct Head: Decodable, Equatable {
        let sha: String
    }

    let number: Int
    let title: String
    let htmlURL: URL
    let createdAt: Date
    let head: Head

    enum CodingKeys: String, CodingKey {
        case number, title, head
        case htmlURL = "html_url"
        case createdAt = "created_at"
    }
}

struct GitHubThread: Decodable, Equatable {
    struct Subject: Decodable, Equatable {
        let title: String
        /// API URL of the subject; null for CI activity.
        let url: String?
        let type: String
    }

    struct Repository: Decodable, Equatable {
        let fullName: String
        let htmlURL: URL

        enum CodingKeys: String, CodingKey {
            case fullName = "full_name"
            case htmlURL = "html_url"
        }
    }

    let id: String
    let reason: String
    let updatedAt: Date
    let subject: Subject
    let repository: Repository

    enum CodingKeys: String, CodingKey {
        case id, reason, subject, repository
        case updatedAt = "updated_at"
    }

    var pullNumber: Int? {
        guard subject.type == "PullRequest", let url = subject.url else { return nil }
        return url.split(separator: "/").last.flatMap { Int($0) }
    }
}

struct GitHubCheckRun: Decodable, Equatable {
    let name: String
    let status: String
    let conclusion: String?
    let htmlURL: URL?
    let completedAt: Date?

    enum CodingKeys: String, CodingKey {
        case name, status, conclusion
        case htmlURL = "html_url"
        case completedAt = "completed_at"
    }
}

struct GitHubCheckRunPage: Decodable, Equatable {
    let totalCount: Int
    let checkRuns: [GitHubCheckRun]

    enum CodingKeys: String, CodingKey {
        case totalCount = "total_count"
        case checkRuns = "check_runs"
    }
}

/// One entry of a repository's activity log: a push, merge or branch change.
struct GitHubActivity: Decodable, Equatable {
    let after: String
    let ref: String
    let timestamp: Date
    let activityType: String

    enum CodingKeys: String, CodingKey {
        case after, ref, timestamp
        case activityType = "activity_type"
    }

    /// Everything except deleting a branch leaves a new commit at its tip.
    var isPush: Bool { activityType != "branch_deletion" }
}

struct GitHubDeviceCode: Decodable, Equatable {
    let deviceCode: String
    let userCode: String
    let verificationURI: URL
    let expiresIn: Int
    let interval: Int

    enum CodingKeys: String, CodingKey {
        case interval
        case deviceCode = "device_code"
        case userCode = "user_code"
        case verificationURI = "verification_uri"
        case expiresIn = "expires_in"
    }
}

/// GitHub answers the token endpoint with HTTP 200 for errors too, so both shapes live here.
struct GitHubTokenResponse: Decodable {
    let accessToken: String?
    let scope: String?
    let refreshToken: String?
    let expiresIn: Int?
    let error: String?
    let interval: Int?

    enum CodingKeys: String, CodingKey {
        case scope, error, interval
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
    }

    func token(now: Date) -> GitHubToken? {
        guard let accessToken else { return nil }
        return GitHubToken(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: expiresIn.map { now.addingTimeInterval(TimeInterval($0)) },
            scopes: (scope ?? "").split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init)
        )
    }
}

enum GitHubJSON {
    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }
}

// MARK: - Token storage

/// Tokens issued to OAuth Apps registered from January 5, 2027 always expire (8 hours) and
/// come with a refresh token; older apps issue a token that doesn't. Both work.
struct GitHubToken: Codable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    let accessToken: String
    let refreshToken: String?
    let expiresAt: Date?
    let scopes: [String]

    /// Keeps the secret out of logs and string interpolation.
    var description: String { "GitHubToken(redacted)" }
    var debugDescription: String { description }
}

protocol GitHubTokenStore {
    func load() -> GitHubToken?
    func save(_ token: GitHubToken) -> Bool
    func delete() -> Bool
}

/// The only place a token is ever written.
struct KeychainTokenStore: GitHubTokenStore {
    private let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "app.bezel.Bezel.github",
        kSecAttrAccount as String: "oauth-token",
    ]

    func load() -> GitHubToken? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else { return nil }
        return try? JSONDecoder().decode(GitHubToken.self, from: data)
    }

    func save(_ token: GitHubToken) -> Bool {
        guard let data = try? JSONEncoder().encode(token) else { return false }
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrLabel as String] = "Bezel GitHub sign-in"
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    func delete() -> Bool {
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

// MARK: - Transport

enum GitHubError: Error, Equatable {
    case unauthorized
    case rateLimited(until: Date)
    case http(Int)
    case invalidResponse
}

struct GitHubResponse {
    let status: Int
    let headers: [String: String]
    let data: Data

    init(status: Int, headers: [String: String] = [:], data: Data = Data()) {
        self.status = status
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { $1 })
        self.data = data
    }

    func header(_ name: String) -> String? { headers[name.lowercased()] }

    /// GitHub's clock, so comparisons with API timestamps don't depend on the Mac's.
    var serverDate: Date? {
        header("Date").flatMap(Self.httpDate.date(from:))
    }

    private static let httpDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter
    }()
}

protocol GitHubTransport {
    func send(_ request: URLRequest) async throws -> GitHubResponse
}

/// Ephemeral session: no cookies, no disk cache (conditional requests are handled by hand).
final class URLSessionGitHubTransport: NSObject, GitHubTransport, URLSessionTaskDelegate {
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 60
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    func send(_ request: URLRequest) async throws -> GitHubResponse {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GitHubError.invalidResponse }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            headers["\(key)"] = "\(value)"
        }
        return GitHubResponse(status: http.statusCode, headers: headers, data: data)
    }

    /// Renamed repositories redirect. Follow only within the same HTTPS host, so the token
    /// can never be forwarded elsewhere.
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard request.url?.scheme == "https", let original = task.originalRequest,
              request.url?.host == original.url?.host
        else { return completionHandler(nil) }
        var redirected = request
        original.allHTTPHeaderFields?.forEach { redirected.setValue($1, forHTTPHeaderField: $0) }
        completionHandler(redirected)
    }
}

// MARK: - Client

/// Builds requests for the official REST API and the OAuth device flow. Holds no state.
struct GitHubClient {
    let transport: GitHubTransport

    func get(
        _ path: String,
        query: [String: String] = [:],
        headers: [String: String] = [:],
        token: GitHubToken
    ) async throws -> GitHubResponse {
        guard var components = URLComponents(
            url: GitHubConfig.apiBaseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false
        ) else { throw GitHubError.invalidResponse }
        if !query.isEmpty {
            // Sorted, because a different URL gets a different ETag.
            components.queryItems = query.sorted { $0.key < $1.key }.map(URLQueryItem.init)
        }
        guard let url = components.url else { throw GitHubError.invalidResponse }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue(GitHubConfig.apiVersion, forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Bezel", forHTTPHeaderField: "User-Agent")
        request.setValue("Bearer \(token.accessToken)", forHTTPHeaderField: "Authorization")
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        return try await transport.send(request)
    }

    func requestDeviceCode(scopes: [String]) async throws -> GitHubDeviceCode {
        try await post(GitHubConfig.deviceCodeURL, [
            "client_id": GitHubConfig.clientID,
            "scope": scopes.joined(separator: " "),
        ])
    }

    func pollDeviceToken(deviceCode: String) async throws -> GitHubTokenResponse {
        try await post(GitHubConfig.accessTokenURL, [
            "client_id": GitHubConfig.clientID,
            "device_code": deviceCode,
            "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
        ])
    }

    /// Tokens created with the device flow can be refreshed without a client secret.
    func refresh(_ refreshToken: String) async throws -> GitHubTokenResponse {
        try await post(GitHubConfig.accessTokenURL, [
            "client_id": GitHubConfig.clientID,
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
        ])
    }

    private func post<T: Decodable>(_ url: URL, _ form: [String: String]) async throws -> T {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bezel", forHTTPHeaderField: "User-Agent")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        request.httpBody = form.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&")
            .data(using: .utf8)
        let response = try await transport.send(request)
        guard (200..<300).contains(response.status) else { throw GitHubError.http(response.status) }
        return try GitHubJSON.decode(T.self, from: response.data)
    }
}

// MARK: - Device flow polling rules

/// Decides what to do after each answer from the token endpoint.
struct GitHubDevicePoll {
    enum Outcome: Equatable {
        case keepWaiting
        case authorized(GitHubToken)
        case failed(String)
    }

    private(set) var interval: TimeInterval

    init(interval: Int) {
        self.interval = TimeInterval(max(1, interval))
    }

    mutating func handle(_ response: GitHubTokenResponse, now: Date) -> Outcome {
        if let token = response.token(now: now) { return .authorized(token) }
        switch response.error {
        case "authorization_pending":
            return .keepWaiting
        case "slow_down":
            interval = max(interval + 5, TimeInterval(response.interval ?? 0))
            return .keepWaiting
        case "expired_token":
            return .failed("The code expired. Try again to get a new one.")
        case "access_denied":
            return .failed("Sign-in was cancelled on GitHub.")
        case "device_flow_disabled":
            return .failed("Device flow is turned off for this GitHub OAuth App.")
        case "incorrect_client_credentials":
            return .failed("GitHub doesn't recognize this app's client ID.")
        default:
            return .failed("GitHub couldn't complete the sign-in. Try again.")
        }
    }
}

// MARK: - Poll pacing

/// Honors `X-Poll-Interval`, `Retry-After` and `X-RateLimit-*`.
struct GitHubBackoff {
    static let minimumInterval: TimeInterval = 60
    static let maximumPenalty: TimeInterval = 60 * 60

    private(set) var pollInterval = Self.minimumInterval
    private(set) var blockedUntil: Date?
    private var strikes = 0

    /// Records a response's headers. Returns true when the request was rate limited.
    mutating func note(_ response: GitHubResponse, now: Date) -> Bool {
        if let seconds = response.header("X-Poll-Interval").flatMap(TimeInterval.init) {
            pollInterval = max(Self.minimumInterval, seconds)
        }

        let exhausted = response.header("X-RateLimit-Remaining") == "0"
        let resetDelay = response.header("X-RateLimit-Reset").flatMap(TimeInterval.init).map {
            max(1, Date(timeIntervalSince1970: $0).timeIntervalSince(response.serverDate ?? now))
        }

        guard Self.isRateLimited(response) else {
            strikes = 0
            // The last allowed request of this window: pause before GitHub has to say so.
            blockedUntil = exhausted ? resetDelay.map(now.addingTimeInterval) : nil
            return false
        }

        let delay: TimeInterval
        if let retryAfter = response.header("Retry-After").flatMap(TimeInterval.init) {
            delay = max(1, retryAfter)
        } else if exhausted, let resetDelay {
            delay = resetDelay
        } else {
            delay = min(Self.maximumPenalty, 60 * pow(2, Double(min(strikes, 10))))
        }
        strikes += 1
        blockedUntil = now.addingTimeInterval(delay)
        return true
    }

    func isBlocked(at now: Date) -> Bool {
        blockedUntil.map { $0 > now } ?? false
    }

    /// Earliest moment the next cycle may start.
    func nextPoll(lastPoll: Date?, now: Date) -> Date {
        let paced = lastPoll?.addingTimeInterval(pollInterval) ?? now
        return max(now, paced, blockedUntil ?? now)
    }

    /// A 403 can also mean "no access"; only these signs make it a rate limit.
    private static func isRateLimited(_ response: GitHubResponse) -> Bool {
        if response.status == 429 { return true }
        guard response.status == 403 else { return false }
        return response.header("Retry-After") != nil
            || response.header("X-RateLimit-Remaining") == "0"
            || String(decoding: response.data, as: UTF8.self).localizedCaseInsensitiveContains("rate limit")
    }
}
