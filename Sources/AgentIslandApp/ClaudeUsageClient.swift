import Foundation
import Security

/// Fetches Claude Code's real plan limits (5h session + weekly) from
/// `api/oauth/usage` — the same endpoint the `/usage` panel uses. This data lives
/// only server-side, so it requires the OAuth token from the login Keychain item.
/// The token is refreshed (and written back) when expired; the refresh token is
/// not rotated by the server, so this does not disturb Claude Code's own login.
actor ClaudeUsageClient {
    struct Live: Sendable {
        let fiveHourPercent: Double
        let fiveHourResetsAt: Date?
        let weeklyPercent: Double
        let weeklyResetsAt: Date?
    }

    /// `live` is the best available data (fresh, or the last good value while
    /// rate-limited/erroring); `rateLimitedUntil`, when set, means the server
    /// itself returned 429 and callers should show that plainly instead of
    /// silently falling back to an unrelated local data source.
    struct UsageResult: Sendable {
        let live: Live?
        let rateLimitedUntil: Date?
        /// The stored refresh token was rejected (`invalid_grant`) — only a fresh
        /// `claude /login` fixes that, so callers should say so instead of
        /// falling back to local token counts.
        var loginExpired = false
    }

    private static let clientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
    private static let keychainService = "Claude Code-credentials"
    private static let refreshURL = URL(string: "https://platform.claude.com/v1/oauth/token")!
    private static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    // Anthropic's `Retry-After` here has been seen as a placeholder `0`, not a
    // real instruction, so a zero/past value falls back to this cooldown instead
    // of retrying immediately and just getting rate-limited again.
    private static let defaultRateLimitCooldown: TimeInterval = 300
    private static let rateLimitedUntilDefaultsKey = "claudeUsageRateLimitedUntil"

    private var cached: Live?
    private var lastFetch = Date.distantPast
    // The refresh token the server last rejected as expired. Not retried while
    // the Keychain still holds it (no point hitting the token endpoint every
    // tick); a new login writes a different token and clears this.
    private var deadRefreshToken: String?
    // Persisted (not just in-memory) so restarting the app during a dev session
    // — which happens a lot — doesn't throw away the backoff and immediately
    // re-trigger the same rate limit.
    private var rateLimitedUntil: Date? {
        get {
            let raw = UserDefaults.standard.double(forKey: Self.rateLimitedUntilDefaultsKey)
            return raw > 0 ? Date(timeIntervalSince1970: raw) : nil
        }
        set {
            if let newValue {
                UserDefaults.standard.set(newValue.timeIntervalSince1970, forKey: Self.rateLimitedUntilDefaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.rateLimitedUntilDefaultsKey)
            }
        }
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
        guard let token = await validAccessToken() else {
            return UsageResult(live: cached, rateLimitedUntil: nil, loginExpired: deadRefreshToken != nil)
        }
        switch await fetchUsage(token: token) {
        case .success(let live):
            cached = live
            lastFetch = Date()
            rateLimitedUntil = nil
            return UsageResult(live: live, rateLimitedUntil: nil)
        case .rateLimited(let retryAfter):
            let retryAt = (retryAfter.flatMap { $0 > now ? $0 : nil }) ?? now.addingTimeInterval(Self.defaultRateLimitCooldown)
            rateLimitedUntil = retryAt
            return UsageResult(live: cached, rateLimitedUntil: retryAt)
        case .failure:
            return UsageResult(live: cached, rateLimitedUntil: nil)
        }
    }

    // MARK: - Usage request

    private enum FetchOutcome {
        case success(Live)
        case rateLimited(retryAfter: Date?)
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
            let (respData, response) = try await URLSession.shared.data(for: request)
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
            return .rateLimited(retryAfter: Self.retryAfterDate(from: http, now: Date()))
        }
        guard http.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            debugPrint("AgentIsland: usage fetch got status \(http.statusCode): \(String(data: data, encoding: .utf8) ?? "<non-utf8 body>")")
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

    /// Parses `Retry-After` as either delta-seconds or an HTTP-date. A `0` or
    /// past value is treated as absent (see the cooldown comment above) rather
    /// than "retry now".
    private static func retryAfterDate(from response: HTTPURLResponse, now: Date) -> Date? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        if let seconds = TimeInterval(raw), seconds > 0 {
            return now.addingTimeInterval(seconds)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss zzz"
        return formatter.date(from: raw)
    }

    // MARK: - Token

    private func validAccessToken() async -> String? {
        guard let (_, oauth, _) = readKeychain() else { return nil }
        let expiresAt = (oauth["expiresAt"] as? Double) ?? Double(JSONHelpers.intValue(oauth["expiresAt"]) ?? 0)
        let stillValid = expiresAt / 1000 > Date().timeIntervalSince1970 + 60
        if stillValid, let token = oauth["accessToken"] as? String {
            deadRefreshToken = nil
            return token
        }
        guard let refreshToken = oauth["refreshToken"] as? String else {
            debugPrint("AgentIsland: no refreshToken in Keychain oauth blob, and access token is expired")
            return oauth["accessToken"] as? String
        }
        if refreshToken == deadRefreshToken { return nil }
        deadRefreshToken = nil
        debugPrint("AgentIsland: access token expired, attempting refresh")
        return await refresh(refreshToken: refreshToken)
    }

    private func refresh(refreshToken: String) async -> String? {
        var request = URLRequest(url: Self.refreshURL, timeoutInterval: 12)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("AgentIsland/1.0", forHTTPHeaderField: "User-Agent")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": Self.clientID
        ])
        guard let (data, response) = try? await URLSession.shared.data(for: request) else {
            debugPrint("AgentIsland: token refresh request failed (network error)")
            return nil
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard status == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessToken = json["access_token"] as? String else {
            debugPrint("AgentIsland: token refresh got status \(status), body: \(String(data: data, encoding: .utf8) ?? "<non-utf8 body>")")
            if status == 400, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               json["error"] as? String == "invalid_grant" {
                deadRefreshToken = refreshToken
            }
            return nil
        }
        let expiresIn = (json["expires_in"] as? Double) ?? Double(JSONHelpers.intValue(json["expires_in"]) ?? 3600)
        let newExpiresAt = (Date().timeIntervalSince1970 + expiresIn) * 1000

        // Claude Code's own process reads/writes this same Keychain item with no
        // lock between the two. Re-reading right here (instead of reusing the blob
        // captured before this network round-trip) shrinks that race window to a
        // few local calls, and skipping the write when something newer already
        // landed avoids clobbering a token Claude Code refreshed in the meantime.
        // This narrows the race; Keychain has no true cross-process compare-and-swap
        // for generic passwords, so it can't be closed completely.
        guard let (freshBlob, freshOauth, account) = readKeychain() else { return accessToken }
        let currentExpiresAt = (freshOauth["expiresAt"] as? Double) ?? Double(JSONHelpers.intValue(freshOauth["expiresAt"]) ?? 0)
        if currentExpiresAt > newExpiresAt, let newerToken = freshOauth["accessToken"] as? String {
            return newerToken
        }
        writeKeychain(blob: freshBlob, json: json, accessToken: accessToken, expiresAt: newExpiresAt, account: account)
        return accessToken
    }

    // MARK: - Keychain

    private func readKeychain() -> (blob: [String: Any], oauth: [String: Any], account: String?)? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecReturnData as String: true,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let result = item as? [String: Any],
              let data = result[kSecValueData as String] as? Data,
              let blob = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = blob["claudeAiOauth"] as? [String: Any] else {
            if status != errSecSuccess {
                debugPrint("AgentIsland: readKeychain failed, status \(status)")
            } else {
                debugPrint("AgentIsland: readKeychain succeeded but item had no parseable claudeAiOauth blob")
            }
            return nil
        }
        return (blob, oauth, result[kSecAttrAccount as String] as? String)
    }

    /// Persist the refreshed token so Claude Code keeps a valid session too.
    private func writeKeychain(blob: [String: Any], json: [String: Any], accessToken: String, expiresAt: Double, account: String?) {
        var blob = blob
        var oauth = (blob["claudeAiOauth"] as? [String: Any]) ?? [:]
        oauth["accessToken"] = accessToken
        if let newRefresh = json["refresh_token"] as? String { oauth["refreshToken"] = newRefresh }
        oauth["expiresAt"] = expiresAt
        blob["claudeAiOauth"] = oauth
        guard let data = try? JSONSerialization.data(withJSONObject: blob) else { return }

        // Scoped by account (when known) so this can only ever touch the exact
        // item just read, not any other item that happens to share the service name.
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService
        ]
        if let account { query[kSecAttrAccount as String] = account }

        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status != errSecSuccess {
            debugPrint("AgentIsland: failed to write refreshed Claude token back to Keychain (status \(status)) — Claude Code's own copy may now be stale")
        }
    }
}
