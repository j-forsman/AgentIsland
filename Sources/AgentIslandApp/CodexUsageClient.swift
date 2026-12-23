import Foundation

/// Fetches Codex's real plan limits (5h + weekly) live from the same backend
/// the Codex CLI itself talks to — `chatgpt.com/backend-api/wham/usage` —
/// authenticated with the OAuth token Codex CLI already stores in
/// `~/.codex/auth.json`. That's a plain file (not Keychain), so there's none of
/// the signing/prompt concerns `ClaudeUsageClient` has. The token is normally
/// kept fresh by the Codex CLI itself (~10 day validity observed) — if it ever
/// is stale, a 401 here just falls back to local session-file scraping
/// (see UsageReader.codexSnapshot), the same graceful-degradation pattern used
/// everywhere else in this app.
actor CodexUsageClient {
    struct Live: Sendable {
        let fiveHourPercent: Double
        let fiveHourResetsAt: Date?
        let weeklyPercent: Double
        let weeklyResetsAt: Date?
        let planType: String?
    }

    struct UsageResult: Sendable {
        let live: Live?
        let rateLimitedUntil: Date?
    }

    private static let authPath = NSString(string: "~/.codex/auth.json").expandingTildeInPath
    private static let usageURL = URL(string: "https://chatgpt.com/backend-api/wham/usage")!
    private static let defaultRateLimitCooldown: TimeInterval = 300
    private static let rateLimitedUntilDefaultsKey = "codexUsageRateLimitedUntil"
    /// No disk cache or cookie store for a request that carries a login token.
    private static let session = URLSession(configuration: .ephemeral)

    private var cached: Live?
    private var lastFetch = Date.distantPast
    private var rateLimitedUntil: Date? {
        get { RateLimitBackoff.load(key: Self.rateLimitedUntilDefaultsKey, now: Date()) }
        set { RateLimitBackoff.store(newValue, key: Self.rateLimitedUntilDefaultsKey) }
    }

    /// Cached for 45s; returns the last good value (plus rate-limit status) on
    /// failure. `bypassBackoff` lets an explicit user "Refresh" try anyway.
    func usage(bypassBackoff: Bool = false) async -> UsageResult {
        let now = Date()
        if !bypassBackoff, let rateLimitedUntil, now < rateLimitedUntil {
            return UsageResult(live: cached, rateLimitedUntil: rateLimitedUntil)
        }
        if let cached, now.timeIntervalSince(lastFetch) < 45 {
            return UsageResult(live: cached, rateLimitedUntil: nil)
        }
        guard let token = readAccessToken() else {
            return UsageResult(live: cached, rateLimitedUntil: nil)
        }
        switch await fetchUsage(accessToken: token.accessToken, accountId: token.accountId) {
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

    private func fetchUsage(accessToken: String, accountId: String) async -> FetchOutcome {
        var request = URLRequest(url: Self.usageURL, timeoutInterval: 12)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(accountId, forHTTPHeaderField: "chatgpt-account-id")
        request.setValue("codex-1", forHTTPHeaderField: "OpenAI-Beta")
        request.setValue("AgentIsland/1.0", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await Self.session.data(for: request),
              let http = response as? HTTPURLResponse else {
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
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rateLimit = object["rate_limit"] as? [String: Any] else {
            return .failure
        }
        func window(_ key: String) -> (Double, Date?) {
            let dict = rateLimit[key] as? [String: Any]
            let pct = (dict?["used_percent"] as? Double) ?? Double(JSONHelpers.intValue(dict?["used_percent"]) ?? 0)
            let resetAt = (dict?["reset_at"] as? Double) ?? JSONHelpers.intValue(dict?["reset_at"]).map(Double.init)
            return (pct, resetAt.map { Date(timeIntervalSince1970: $0) })
        }
        let primary = window("primary_window")
        let secondary = window("secondary_window")
        return .success(Live(
            fiveHourPercent: primary.0, fiveHourResetsAt: primary.1,
            weeklyPercent: secondary.0, weeklyResetsAt: secondary.1,
            planType: object["plan_type"] as? String
        ))
    }

    // MARK: - Token

    private func readAccessToken() -> (accessToken: String, accountId: String)? {
        guard let data = SessionReaderSupport.readRegularFile(at: URL(fileURLWithPath: Self.authPath), maxBytes: 1024 * 1024),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tokens = json["tokens"] as? [String: Any],
              let accessToken = tokens["access_token"] as? String,
              let accountId = tokens["account_id"] as? String else {
            return nil
        }
        return (accessToken, accountId)
    }
}
