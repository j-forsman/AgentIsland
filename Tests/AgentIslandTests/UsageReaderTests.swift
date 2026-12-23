import XCTest
@testable import AgentIslandApp

final class UsageReaderTests: XCTestCase {
    /// No login token leaves the Mac unless the user turns it on.
    func testLiveUsageIsOffByDefault() {
        XCTAssertFalse(AgentIslandSettings().claudeLiveUsageEnabled)
        XCTAssertFalse(AgentIslandSettings().codexLiveUsageEnabled)
    }

    func testClaudeStatsCacheProducesUsageSnapshot() throws {
        let temp = try makeTempDirectory()
        let stats = temp.appendingPathComponent("stats-cache.json")
        try """
        {
          "lastComputedDate": "2026-07-01T12:00:00Z",
          "dailyModelTokens": [
            {"date": "2026-06-30", "tokensByModel": {"claude-sonnet": 500}},
            {"date": "2026-07-01", "tokensByModel": {"claude-sonnet": 1500, "claude-haiku": 250}}
          ],
          "modelUsage": {
            "claude-sonnet": {"contextWindow": 200000}
          }
        }
        """.write(to: stats, atomically: true, encoding: .utf8)

        var settings = AgentIslandSettings()
        settings.claudeRoot = temp.path
        settings.claudeStatusLineFile = temp.appendingPathComponent("missing.json").path
        settings.codexEnabled = false

        let now = ISO8601DateFormatter().date(from: "2026-07-01T15:00:00Z")!
        let snapshots = UsageReader().snapshots(settings: settings, sessions: [], now: now)

        XCTAssertEqual(snapshots.count, 1)
        XCTAssertEqual(snapshots[0].agent, .claude)
        XCTAssertEqual(snapshots[0].usedTokens, 1750)          // today's tokens
        XCTAssertEqual(snapshots[0].secondaryUsedTokens, 2250) // 7-day total
        XCTAssertNil(snapshots[0].limitTokens)                 // no fabricated limit
        XCTAssertNil(snapshots[0].progress)                    // → no fake percentage
        XCTAssertEqual(snapshots[0].resetText, "today")
    }

    func testClaudeStatusLineFileProducesPlanPercentages() throws {
        let temp = try makeTempDirectory()
        let file = temp.appendingPathComponent("claude-rate-limits.json")
        // 5h window already reset at `now`; weekly still running.
        try """
        {"five_hour":{"used_percentage":91.6,"resets_at":1782900000},"seven_day":{"used_percentage":41.2,"resets_at":1783400000}}
        """.write(to: file, atomically: true, encoding: .utf8)

        var settings = AgentIslandSettings()
        settings.claudeStatusLineFile = file.path
        settings.codexEnabled = false

        let snapshots = UsageReader().snapshots(settings: settings, sessions: [], now: Date(timeIntervalSince1970: 1782950000))

        XCTAssertEqual(snapshots.count, 1)
        XCTAssertEqual(snapshots[0].sourceText, "status line")
        XCTAssertEqual(snapshots[0].usedTokens, 0)              // reset window → 0%, not a stale 92%
        XCTAssertEqual(snapshots[0].limitTokens, 100)
        XCTAssertEqual(snapshots[0].secondaryUsedTokens, 41)
        XCTAssertEqual(snapshots[0].secondaryResetText, "resets in 5d 5h")
    }

    func testClaudeLiveWithoutValueFallsBackToStatusLine() throws {
        // An expired token (no live value, no rate limit) must fall through to
        // the token-free status line data, not a login error.
        let temp = try makeTempDirectory()
        let file = temp.appendingPathComponent("claude-rate-limits.json")
        try """
        {"five_hour":{"used_percentage":12,"resets_at":1782960000}}
        """.write(to: file, atomically: true, encoding: .utf8)

        var settings = AgentIslandSettings()
        settings.claudeStatusLineFile = file.path
        settings.codexEnabled = false
        let noLiveValue = ClaudeUsageClient.UsageResult(live: nil, rateLimitedUntil: nil)

        let snapshots = UsageReader().snapshots(
            settings: settings, sessions: [], now: Date(timeIntervalSince1970: 1782950000), claudeLive: noLiveValue
        )

        XCTAssertEqual(snapshots.count, 1)
        XCTAssertEqual(snapshots[0].sourceText, "status line")
        XCTAssertEqual(snapshots[0].usedTokens, 12)
    }

    func testClaudeLoginProblemExplainsAnEmptyCard() throws {
        // Signed out, and the status line file only has windows that have
        // since reset: say why, rather than a 0% that looks like real data.
        let temp = try makeTempDirectory()
        let file = temp.appendingPathComponent("claude-rate-limits.json")
        try """
        {"five_hour":{"used_percentage":57,"resets_at":1782900000},"seven_day":{"used_percentage":11,"resets_at":1782940000}}
        """.write(to: file, atomically: true, encoding: .utf8)

        var settings = AgentIslandSettings()
        settings.claudeStatusLineFile = file.path
        settings.codexEnabled = false
        let signedOut = ClaudeUsageClient.UsageResult(live: nil, rateLimitedUntil: nil, loginProblem: .signedOut)

        let snapshots = UsageReader().snapshots(
            settings: settings, sessions: [], now: Date(timeIntervalSince1970: 1782950000), claudeLive: signedOut
        )

        XCTAssertEqual(snapshots.count, 1)
        XCTAssertEqual(snapshots[0].sourceText, "signed out")
        XCTAssertEqual(snapshots[0].resetText, "Run claude auth login in a terminal")
        XCTAssertNil(snapshots[0].usedTokens)
        XCTAssertNil(snapshots[0].progress)
    }

    func testClaudeLoginProblemStillPrefersCurrentStatusLine() throws {
        // An expired token with a still-current status line window keeps
        // showing that real data (as testClaudeLiveWithoutValueFallsBackToStatusLine).
        let temp = try makeTempDirectory()
        let file = temp.appendingPathComponent("claude-rate-limits.json")
        try """
        {"five_hour":{"used_percentage":12,"resets_at":1782960000}}
        """.write(to: file, atomically: true, encoding: .utf8)

        var settings = AgentIslandSettings()
        settings.claudeStatusLineFile = file.path
        settings.codexEnabled = false
        let expired = ClaudeUsageClient.UsageResult(live: nil, rateLimitedUntil: nil, loginProblem: .expired)

        let snapshots = UsageReader().snapshots(
            settings: settings, sessions: [], now: Date(timeIntervalSince1970: 1782950000), claudeLive: expired
        )

        XCTAssertEqual(snapshots[0].sourceText, "status line")
        XCTAssertEqual(snapshots[0].usedTokens, 12)
    }

    func testClaudeAccessTokenStates() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let valid: [String: Any] = ["accessToken": "token", "expiresAt": (now.timeIntervalSince1970 + 3600) * 1000]
        let expired: [String: Any] = ["accessToken": "token", "expiresAt": (now.timeIntervalSince1970 - 10) * 1000]
        // What Claude Code leaves in the Keychain when an organization's login
        // time limit ends the session.
        let ended: [String: Any] = ["accessToken": "", "expiresAt": 0, "loginEnded": "time_limit"]

        XCTAssertEqual(try? ClaudeUsageClient.accessToken(in: valid, now: now).get(), "token")
        XCTAssertEqual(problem(ClaudeUsageClient.accessToken(in: expired, now: now)), .expired)
        XCTAssertEqual(problem(ClaudeUsageClient.accessToken(in: ended, now: now)), .signedOut)
        XCTAssertEqual(problem(ClaudeUsageClient.accessToken(in: [:], now: now)), .signedOut)
    }

    private func problem(_ result: Result<String, ClaudeUsageClient.LoginProblem>) -> ClaudeUsageClient.LoginProblem? {
        if case .failure(let problem) = result { return problem }
        return nil
    }

    func testCodexRateLimitsProduceUsageSnapshot() throws {
        let temp = try makeTempDirectory()
        let sessions = temp.appendingPathComponent("sessions/2026/07/01", isDirectory: true)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let file = sessions.appendingPathComponent("rollout-test.jsonl")
        try """
        {"type":"agent_reasoning","payload":{"rate_limits":{"plan_type":"plus","primary":{"used_percent":66.0,"window_minutes":300,"resets_at":1782929425},"secondary":{"used_percent":57.0,"window_minutes":10080,"resets_at":1783404818}}}}
        """.write(to: file, atomically: true, encoding: .utf8)

        var settings = AgentIslandSettings()
        settings.codexRoot = temp.path
        settings.claudeEnabled = false

        let snapshots = UsageReader().snapshots(settings: settings, sessions: [], now: Date())

        XCTAssertEqual(snapshots.count, 1)
        XCTAssertEqual(snapshots[0].agent, .codex)
        XCTAssertEqual(snapshots[0].usedTokens, 66)
        XCTAssertEqual(snapshots[0].limitTokens, 100)
        XCTAssertEqual(snapshots[0].secondaryUsedTokens, 57)
    }

    private func makeTempDirectory() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
