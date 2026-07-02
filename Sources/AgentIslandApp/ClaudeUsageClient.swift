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

    private static let clientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
    private static let keychainService = "Claude Code-credentials"
    private static let refreshURL = URL(string: "https://platform.claude.com/v1/oauth/token")!
    private static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!

    private var cached: Live?
    private var lastFetch = Date.distantPast

    /// Cached for 45s; returns the last good value on transient failure.
    func usage() async -> Live? {
        if let cached, Date().timeIntervalSince(lastFetch) < 45 { return cached }
        guard let token = await validAccessToken() else { return cached }
        guard let live = await fetchUsage(token: token) else { return cached }
        cached = live
        lastFetch = Date()
        return live
    }

    // MARK: - Usage request

    private func fetchUsage(token: String) async -> Live? {
        var request = URLRequest(url: Self.usageURL, timeoutInterval: 12)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue("AgentIsland/1.0", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        func window(_ key: String) -> (Double, Date?) {
            let dict = object[key] as? [String: Any]
            let pct = (dict?["utilization"] as? Double) ?? Double(JSONHelpers.intValue(dict?["utilization"]) ?? 0)
            return (pct, JSONHelpers.dateValue(dict?["resets_at"]))
        }
        let five = window("five_hour")
        let week = window("seven_day")
        return Live(fiveHourPercent: five.0, fiveHourResetsAt: five.1, weeklyPercent: week.0, weeklyResetsAt: week.1)
    }

    // MARK: - Token

    private func validAccessToken() async -> String? {
        guard let (blob, oauth) = readKeychain() else { return nil }
        let expiresAt = (oauth["expiresAt"] as? Double) ?? Double(JSONHelpers.intValue(oauth["expiresAt"]) ?? 0)
        let stillValid = expiresAt / 1000 > Date().timeIntervalSince1970 + 60
        if stillValid, let token = oauth["accessToken"] as? String { return token }
        guard let refreshToken = oauth["refreshToken"] as? String else { return oauth["accessToken"] as? String }
        return await refresh(refreshToken: refreshToken, blob: blob)
    }

    private func refresh(refreshToken: String, blob: [String: Any]) async -> String? {
        var request = URLRequest(url: Self.refreshURL, timeoutInterval: 12)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("AgentIsland/1.0", forHTTPHeaderField: "User-Agent")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": Self.clientID
        ])
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessToken = json["access_token"] as? String else {
            return nil
        }
        writeKeychain(blob: blob, json: json, accessToken: accessToken)
        return accessToken
    }

    // MARK: - Keychain

    private func readKeychain() -> (blob: [String: Any], oauth: [String: Any])? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let blob = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = blob["claudeAiOauth"] as? [String: Any] else {
            return nil
        }
        return (blob, oauth)
    }

    /// Persist the refreshed token so Claude Code keeps a valid session too.
    private func writeKeychain(blob: [String: Any], json: [String: Any], accessToken: String) {
        var blob = blob
        var oauth = (blob["claudeAiOauth"] as? [String: Any]) ?? [:]
        oauth["accessToken"] = accessToken
        if let newRefresh = json["refresh_token"] as? String { oauth["refreshToken"] = newRefresh }
        let expiresIn = (json["expires_in"] as? Double) ?? Double(JSONHelpers.intValue(json["expires_in"]) ?? 3600)
        oauth["expiresAt"] = (Date().timeIntervalSince1970 + expiresIn) * 1000
        blob["claudeAiOauth"] = oauth
        guard let data = try? JSONSerialization.data(withJSONObject: blob) else { return }
        SecItemUpdate(
            [kSecClass as String: kSecClassGenericPassword,
             kSecAttrService as String: Self.keychainService] as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )
    }
}
