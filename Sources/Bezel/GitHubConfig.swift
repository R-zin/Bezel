import Foundation

/// Everything that identifies Bezel to GitHub. This is the only place the client ID lives.
enum GitHubConfig {
    /// OAuth App client ID. It is public by design, so it is safe to commit.
    ///
    /// To get one:
    /// 1. Register an OAuth App at https://github.com/settings/applications/new
    ///    (the callback URL is required by the form but unused; your homepage URL is fine).
    /// 2. In the app's settings, tick **Enable Device Flow**.
    /// 3. Paste the client ID below.
    ///
    /// Never add a client secret here: the device flow doesn't need one, and anything shipped
    /// inside an app can be extracted.
    static let clientID = ""

    static var isConfigured: Bool { !clientID.isEmpty }

    /// Review requests and CI activity, plus read access to public repositories.
    static let baseScopes = ["notifications"]
    /// GitHub has no read-only scope for private repositories; `repo` also grants write access.
    static let privateRepoScope = "repo"

    static func scopes(includePrivate: Bool) -> [String] {
        includePrivate ? baseScopes + [privateRepoScope] : baseScopes
    }

    static let apiVersion = "2026-03-10"
    static let deviceCodeURL = URL(string: "https://github.com/login/device/code")!
    static let accessTokenURL = URL(string: "https://github.com/login/oauth/access_token")!
    static let apiBaseURL = URL(string: "https://api.github.com")!
    /// Where a user can revoke Bezel's access entirely.
    static let authorizedAppsURL = URL(string: "https://github.com/settings/applications")!
}
