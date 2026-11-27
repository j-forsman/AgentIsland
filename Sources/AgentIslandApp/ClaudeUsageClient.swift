import Foundation
import Security

/// Fetches Claude Code's real plan limits (5h session + weekly) from
/// `api/oauth/usage` — the same endpoint the `/usage` panel uses. This data lives
/// only server-side, so it requires the OAuth access token from Claude Code's
/// login Keychain item.
///
/// The Keychain item is only ever *read*. AgentIsland never refreshes the token
/// and never writes the item, so it holds no write authority over Claude Code's
/// login and can't race or clobber Claude Code's own refreshes. When the stored
/// access token has expired there is no live value (UsageReader falls back to the
/// status line file) until Claude Code refreshes the token itself, the next time
/// it's used.
actor ClaudeUsageClient {
    struct Live: Sendable {
        let fiveHourPercent: Double
        let fiveHourResetsAt: Date?
        let weeklyPercent: Double
        let weeklyResetsAt: Date?
    }

    /// `live` is the best available data (fresh, or the last good value while
    /// rate-limited/erroring); `rateLimitedUntil`, when set, means the
    /// server itself returned 429 and callers should show that plainly instead of
    /// silently falling back to an unrelated local data source.
    struct UsageResult: Sendable {
        let live: Live?
        let rateLimitedUntil: Date?
        /// Set when there was no usable login token to fetch with, so the card
        /// can say why instead of going blank.
        var loginProblem: LoginProblem? = nil
    }

    /// Why there is no token to fetch with. `label` doubles as the card's
    /// sourceText, which is how CompactAgentView recognises the state.
    enum LoginProblem: String, Error, CaseIterable, Sendable {
        case signedOut, expired, keychainDenied

        var label: String {
            switch self {
            case .signedOut: "signed out"
            case .expired: "token expired"
            case .keychainDenied: "no Keychain access"
            }
        }

        var hint: String {
            switch self {
            case .signedOut: "Run claude auth login in a terminal"
            case .expired: "Use claude in a terminal to refresh it"
            case .keychainDenied: "Allow AgentIsland when the Keychain asks"
            }
        }
    }

    private static let keychainService = "Claude Code-credentials"
    private static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    // Anthropic's `Retry-After` here has been seen as a placeholder `0`, not a
    // real instruction, so a zero/past value falls back to this cooldown instead
    // of retrying immediately and just getting rate-limited again.
    private static let defaultRateLimitCooldown: TimeInterval = 300
    private static let rateLimitedUntilDefaultsKey = "claudeUsageRateLimitedUntil"
    /// No disk cache or cookie store for a request that carries a login token.
    private static let session = URLSession(configuration: .ephemeral)

    private var cached: Live?
    private var lastFetch = Date.distantPast
    // Persisted (not just in-memory) so restarting the app during a dev session
    // — which happens a lot — doesn't throw away the backoff and immediately
    // re-trigger the same rate limit.
    private var rateLimitedUntil: Date? {
        get { RateLimitBackoff.load(key: Self.rateLimitedUntilDefaultsKey, now: Date()) }
        set { RateLimitBackoff.store(newValue, key: Self.rateLimitedUntilDefaultsKey) }
    }

    /// Cached for 45s; returns the last good value (plus rate-limit status) on
    /// failure. `bypassBackoff` lets an explicit user "Refresh" try anyway even
    /// during a backoff window — only automatic polling respects it.
    func usage(bypassBackoff: Bool = false) async -> UsageResult {
        let now = Date()
        if !bypassBackoff, let rateLimitedUntil, now < rateLimitedUntil {
            return UsageResult(live: cached, rateLimitedUntil: rateLimitedUntil)
        }
        if let cached, now.timeIntervalSince(lastFetch) < 45 {
            return UsageResult(live: cached, rateLimitedUntil: nil)
        }
        let token: String
        switch readValidAccessToken(now: now) {
        case .success(let value):
            token = value
        case .failure(let problem):
            // Expired (or no) token: there will be no fresh value until Claude
            // Code has one again, so hand over to the status line file (or the
            // reason, when that has nothing current) rather than keep showing
            // an ever-older cached percentage.
            cached = nil
            return UsageResult(live: nil, rateLimitedUntil: nil, loginProblem: problem)
        }
        switch await fetchUsage(token: token) {
        case .success(let live):
            cached = live
            lastFetch = Date()
            rateLimitedUntil = nil
            return UsageResult(live: live, rateLimitedUntil: nil)
        case .rateLimited(let retryAt):
            rateLimitedUntil = retryAt
            return UsageResult(live: cached, rateLimitedUntil: retryAt)
        case .failure:
            return UsageResult(live: cached, rateLimitedUntil: nil)
        }
    }

    // MARK: - Usage request

    private enum FetchOutcome {
        case success(Live)
        case rateLimited(retryAt: Date)
        case failure
    }

    private func fetchUsage(token: String) async -> FetchOutcome {
        var request = URLRequest(url: Self.usageURL, timeoutInterval: 12)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue("AgentIsland/1.0", forHTTPHeaderField: "User-Agent")
        let data: Data
        let http: HTTPURLResponse
        do {
            let (respData, response) = try await Self.session.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                debugPrint("AgentIsland: usage fetch got a non-HTTP response")
                return .failure
            }
            data = respData
            http = httpResponse
        } catch {
            debugPrint("AgentIsland: usage fetch request failed: \(error)")
            return .failure
        }
        if http.statusCode == 429 {
            let retryAt = RateLimitBackoff.retryAt(
                header: http.value(forHTTPHeaderField: "Retry-After"),
                now: Date(), defaultCooldown: Self.defaultRateLimitCooldown
            )
            return .rateLimited(retryAt: retryAt)
        }
        guard http.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            // Status only: response bodies are not logged, so nothing the server
            // returns can end up in a log.
            debugPrint("AgentIsland: usage fetch got status \(http.statusCode)")
            return .failure
        }
        func window(_ key: String) -> (Double, Date?) {
            let dict = object[key] as? [String: Any]
            let pct = (dict?["utilization"] as? Double) ?? Double(JSONHelpers.intValue(dict?["utilization"]) ?? 0)
            return (pct, JSONHelpers.dateValue(dict?["resets_at"]))
        }
        let five = window("five_hour")
        let week = window("seven_day")
        return .success(Live(fiveHourPercent: five.0, fiveHourResetsAt: five.1, weeklyPercent: week.0, weeklyResetsAt: week.1))
    }

    // MARK: - Token (read-only)

    /// The stored access token, if it's still valid for at least another minute.
    /// An expired token is not refreshed here; see the type comment.
    private func readValidAccessToken(now: Date) -> Result<String, LoginProblem> {
        readKeychainOAuth().flatMap { Self.accessToken(in: $0, now: now) }
    }

    /// The access token in Claude Code's `claudeAiOauth` blob, if still valid
    /// for another minute. Claude Code empties it on logout and when an
    /// organization's login time limit ends the session (`loginEnded`).
    static func accessToken(in oauth: [String: Any], now: Date) -> Result<String, LoginProblem> {
        guard let token = oauth["accessToken"] as? String, !token.isEmpty else { return .failure(.signedOut) }
        let expiresAtMillis = (oauth["expiresAt"] as? Double) ?? Double(JSONHelpers.intValue(oauth["expiresAt"]) ?? 0)
        guard expiresAtMillis.isFinite, expiresAtMillis / 1000 > now.timeIntervalSince1970 + 60 else {
            debugPrint("AgentIsland: Claude access token expired; waiting for Claude Code to refresh it")
            return .failure(.expired)
        }
        return .success(token)
    }

    private func readKeychainOAuth() -> Result<[String: Any], LoginProblem> {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else {
            debugPrint("AgentIsland: readKeychain failed, status \(status)")
            // No item: Claude Code was never signed in here. Anything else
            // (denied, cancelled, locked) is the Keychain refusing this app.
            return .failure(status == errSecItemNotFound ? .signedOut : .keychainDenied)
        }
        guard let data = item as? Data,
              let blob = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = blob["claudeAiOauth"] as? [String: Any] else {
            debugPrint("AgentIsland: readKeychain succeeded but item had no parseable claudeAiOauth blob")
            return .failure(.signedOut)
        }
        return .success(oauth)
    }
}
