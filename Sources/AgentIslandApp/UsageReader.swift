import Foundation

final class UsageReader {
    /// Caches the parsed Codex rate limit keyed by the newest session file's mtime,
    /// so an idle Codex doesn't re-read and JSON-scan session files every refresh.
    private var codexCache: (mtime: Date, snapshot: CodexRateLimitSnapshot)?

    func snapshots(
        settings: AgentIslandSettings, sessions: [SessionSummary], now: Date = Date(),
        claudeLive: ClaudeUsageClient.UsageResult? = nil, codexLive: CodexUsageClient.UsageResult? = nil
    ) -> [UsageSnapshot] {
        var snapshots: [UsageSnapshot] = []
        if settings.claudeEnabled {
            let loginProblem = claudeLive?.loginProblem
            if let result = claudeLive, result.live != nil {
                // Real data (fresh, or cached while rate-limited) from the opt-in live fetch.
                snapshots.append(claudeLiveSnapshot(live: result.live, rateLimitedUntil: result.rateLimitedUntil, now: now))
            } else if let statusLine = claudeStatusLineSnapshot(
                path: settings.claudeStatusLineFile, now: now, requireCurrentWindow: loginProblem != nil
            ) {
                // Token-free data still beats a login message, but only while a
                // window is current: an all-reset file would just show 0%.
                snapshots.append(statusLine)
            } else if let retryAt = claudeLive?.rateLimitedUntil {
                snapshots.append(claudeLiveSnapshot(live: nil, rateLimitedUntil: retryAt, now: now))
            } else if let loginProblem {
                snapshots.append(claudeLoginSnapshot(loginProblem))
            } else {
                snapshots.append(claudeSnapshot(root: settings.claudeRoot, sessions: sessions, now: now))
            }
        }
        if settings.codexEnabled {
            if let result = codexLive, result.live != nil || result.rateLimitedUntil != nil {
                snapshots.append(codexLiveSnapshot(live: result.live, rateLimitedUntil: result.rateLimitedUntil, now: now))
            } else {
                // Live usage is off (the default), Codex CLI isn't logged in, or some
                // other non-rate-limit failure — read local session files instead.
                snapshots.append(codexSnapshot(root: settings.codexRoot, sessions: sessions, now: now))
            }
        }
        return snapshots
    }

    /// Real plan limits live from the same backend the Codex CLI itself uses —
    /// see CodexUsageClient. Mirrors claudeLiveSnapshot's shape/behavior exactly.
    private func codexLiveSnapshot(live: CodexUsageClient.Live?, rateLimitedUntil: Date?, now: Date) -> UsageSnapshot {
        let rateLimitNote = rateLimitedUntil.map { retryAt -> String in
            let remaining = max(0, JSONHelpers.clampedInt(retryAt.timeIntervalSince(now)))
            return "Rate limited by OpenAI — retrying in \(remaining)s"
        }
        return UsageSnapshot(
            agent: .codex,
            title: "5h limit",
            usedTokens: live.map { Self.livePercent($0.fiveHourPercent, resetsAt: $0.fiveHourResetsAt, now: now) },
            limitTokens: live != nil ? 100 : nil,
            secondaryUsedTokens: live.map { Self.livePercent($0.weeklyPercent, resetsAt: $0.weeklyResetsAt, now: now) },
            secondaryLabel: "weekly",
            resetText: rateLimitNote ?? live.map { Self.resetText($0.fiveHourResetsAt, now: now, window: 300) },
            secondaryResetText: rateLimitNote == nil ? live.map { Self.resetText($0.weeklyResetsAt, now: now, window: 10_080) } : nil,
            sourceText: rateLimitedUntil != nil ? "rate limited" : (live?.planType ?? "plan usage"),
            updatedAt: now
        )
    }

    /// Real plan limits from api/oauth/usage — a proper percentage matching Codex.
    /// `rateLimitedUntil` set means the server returned 429 on the last attempt;
    /// `live` (fresh or the last good cached value) may still be present to show
    /// alongside that, so the card doesn't go blank just because a poll got throttled.
    private func claudeLiveSnapshot(live: ClaudeUsageClient.Live?, rateLimitedUntil: Date?, now: Date) -> UsageSnapshot {
        let rateLimitNote = rateLimitedUntil.map { retryAt -> String in
            let remaining = max(0, JSONHelpers.clampedInt(retryAt.timeIntervalSince(now)))
            return "Rate limited by Anthropic — retrying in \(remaining)s"
        }
        return UsageSnapshot(
            agent: .claude,
            title: "5h limit",
            usedTokens: live.map { Self.livePercent($0.fiveHourPercent, resetsAt: $0.fiveHourResetsAt, now: now) },
            limitTokens: live != nil ? 100 : nil,
            secondaryUsedTokens: live.map { Self.livePercent($0.weeklyPercent, resetsAt: $0.weeklyResetsAt, now: now) },
            secondaryLabel: "weekly",
            resetText: rateLimitNote ?? live.map { Self.resetText($0.fiveHourResetsAt, now: now, window: 300) },
            secondaryResetText: rateLimitNote == nil ? live.map { Self.resetText($0.weeklyResetsAt, now: now, window: 10_080) } : nil,
            sourceText: rateLimitedUntil != nil ? "rate limited" : "plan usage",
            updatedAt: now
        )
    }

    /// A live percentage, except that a window whose reset time has passed is 0%:
    /// a cached value can outlive its window (e.g. while fetches fail), and the
    /// old number would otherwise stay on screen next to "resetting…".
    static func livePercent(_ percent: Double, resetsAt: Date?, now: Date) -> Int {
        if let resetsAt, resetsAt <= now { return 0 }
        return JSONHelpers.clampedInt(percent.rounded())
    }

    /// Plan limits Claude Code itself hands its status line command, saved to
    /// disk by `claude-statusline.sh` — the default source, no login token
    /// involved. The file only updates while Claude Code gets responses, so a
    /// window whose `resets_at` has passed is shown as reset (0%) rather than
    /// its last, now-wrong, percentage.
    private func claudeStatusLineSnapshot(path: String, now: Date, requireCurrentWindow: Bool = false) -> UsageSnapshot? {
        let url = URL(fileURLWithPath: path)
        guard let data = SessionReaderSupport.readRegularFile(at: url, maxBytes: 64 * 1024),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let fiveHour = statusLineWindow(object["five_hour"], minutes: 300, now: now)
        let weekly = statusLineWindow(object["seven_day"], minutes: 10_080, now: now)
        guard fiveHour != nil || weekly != nil else { return nil }
        if requireCurrentWindow, fiveHour?.isCurrent != true, weekly?.isCurrent != true { return nil }

        return UsageSnapshot(
            agent: .claude,
            title: "5h limit",
            usedTokens: fiveHour?.percent,
            limitTokens: fiveHour != nil ? 100 : nil,
            secondaryUsedTokens: weekly?.percent,
            secondaryLabel: "weekly",
            resetText: fiveHour?.resetText ?? "no 5h data yet",
            secondaryResetText: weekly?.resetText,
            sourceText: "status line",
            updatedAt: SessionReaderSupport.modificationDate(for: url)
        )
    }

    private func statusLineWindow(_ value: Any?, minutes: Int, now: Date) -> (percent: Int, resetText: String, isCurrent: Bool)? {
        guard let window = value as? [String: Any], let percent = doublePercent(window["used_percentage"]) else { return nil }
        let resetsAt = epochDate(window["resets_at"])
        if let resetsAt, resetsAt <= now { return (0, "reset — no Claude Code use since", false) }
        return (JSONHelpers.clampedInt(percent.rounded()), Self.resetText(resetsAt, now: now, window: minutes), true)
    }

    /// Live usage is on but has no token to fetch with, and nothing else is
    /// current: say why, and what fixes it, instead of an empty card.
    private func claudeLoginSnapshot(_ problem: ClaudeUsageClient.LoginProblem) -> UsageSnapshot {
        UsageSnapshot(
            agent: .claude,
            title: "5h limit",
            usedTokens: nil,
            limitTokens: nil,
            secondaryUsedTokens: nil,
            secondaryLabel: nil,
            resetText: problem.hint,
            sourceText: problem.label,
            updatedAt: nil
        )
    }

    private func claudeSnapshot(root: String, sessions: [SessionSummary], now: Date) -> UsageSnapshot {
        let statsURL = URL(fileURLWithPath: root).appendingPathComponent("stats-cache.json")
        guard let data = SessionReaderSupport.readRegularFile(at: statsURL, maxBytes: 32 * 1024 * 1024),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return sessionFallback(agent: .claude, sessions: sessions, source: "Claude session files")
        }

        // stats-cache.json holds historical token counts, not a usage limit — so
        // report tokens honestly instead of fabricating a percentage. ponytail:
        // no real local quota exists; show today's tokens, no fake %.
        let dailyTokens = (object["dailyModelTokens"] as? [[String: Any]]) ?? []
        let todayKey = Self.dayFormatter.string(from: now)
        let selectedDay = dailyTokens
            .first(where: { JSONHelpers.stringValue($0["date"]) == todayKey })
            ?? dailyTokens.last
        let selectedDayTokens = selectedDay.flatMap { tokensByModelTotal($0["tokensByModel"]) }
        let dayLabel = selectedDay.flatMap { JSONHelpers.stringValue($0["date"]) }

        let sevenDay = JSONHelpers.saturatingSum(dailyTokens.suffix(7).map { tokensByModelTotal($0["tokensByModel"]) ?? 0 })

        return UsageSnapshot(
            agent: .claude,
            title: "Tokens / day",
            usedTokens: selectedDayTokens,
            limitTokens: nil,
            secondaryUsedTokens: sevenDay == 0 ? nil : sevenDay,
            secondaryLabel: "7-day tokens",
            resetText: dayLabel.map { $0 == todayKey ? "today" : $0 } ?? "stats cache",
            sourceText: "stats-cache.json",
            updatedAt: JSONHelpers.dateValue(object["lastComputedDate"])
        )
    }

    private func codexSnapshot(root: String, sessions: [SessionSummary], now: Date) -> UsageSnapshot {
        if let rateLimit = latestCodexRateLimit(root: root) {
            // Codex has no live API — its numbers only come from whatever a local
            // session file last recorded. If Codex hasn't run since before its own
            // window would have reset, that recorded percentage is provably wrong
            // (the window has turned over at least once with nothing to show it),
            // so show it as unknown instead of a stale, misleading number.
            let sinceUpdate = now.timeIntervalSince(rateLimit.updatedAt)
            let primaryStale = sinceUpdate > Double(rateLimit.primaryWindowMinutes) * 60
            let weeklyStale = sinceUpdate > Double(10_080) * 60

            return UsageSnapshot(
                agent: .codex,
                title: "5h limit",
                usedTokens: primaryStale ? nil : JSONHelpers.clampedInt(rateLimit.primaryUsedPercent.rounded()),
                limitTokens: primaryStale ? nil : 100,
                secondaryUsedTokens: weeklyStale ? nil : JSONHelpers.clampedInt(rateLimit.secondaryUsedPercent.rounded()),
                secondaryLabel: "weekly",
                resetText: primaryStale
                    ? "no Codex activity in \(Self.elapsedText(sinceUpdate)) — usage unknown"
                    : Self.resetText(rateLimit.primaryResetsAt, now: now, window: rateLimit.primaryWindowMinutes),
                secondaryResetText: weeklyStale ? nil : Self.resetText(rateLimit.secondaryResetsAt, now: now, window: 10_080),
                sourceText: rateLimit.planType,
                updatedAt: rateLimit.updatedAt
            )
        }

        let codexSessions = sessions.filter { $0.agent == .codex }
        let recent = codexSessions.filter { now.timeIntervalSince($0.lastUpdated) <= 86_400 }
        let used = JSONHelpers.saturatingSum(recent.compactMap(\.tokenCount))
        let largestContext = codexSessions.compactMap(\.contextWindow).max()

        return UsageSnapshot(
            agent: .codex,
            title: "Codex session usage",
            usedTokens: used == 0 ? nil : used,
            limitTokens: largestContext,
            secondaryUsedTokens: codexSessions.count,
            secondaryLabel: "local sessions",
            resetText: largestContext == nil ? "Limit unavailable locally" : "Context window",
            sourceText: "Codex session JSONL",
            updatedAt: codexSessions.map(\.lastUpdated).max()
        )
    }

    private func latestCodexRateLimit(root: String) -> CodexRateLimitSnapshot? {
        let sessionsRoot = URL(fileURLWithPath: root).appendingPathComponent("sessions").path
        let files = SessionReaderSupport.jsonlFiles(under: [sessionsRoot])
            .sorted { SessionReaderSupport.modificationDate(for: $0) > SessionReaderSupport.modificationDate(for: $1) }

        // Cache hit: newest session file unchanged → the rate limit can't have moved.
        if let newest = files.first {
            let mtime = SessionReaderSupport.modificationDate(for: newest)
            if let cached = codexCache, cached.mtime == mtime { return cached.snapshot }

            // Newest sessions win; within a file, the newest line with a populated
            // `primary` wins (recent format often writes primary/secondary = null).
            for file in files.prefix(3) {
                let lines = SessionReaderSupport.tailLines(from: file, limit: 600).reversed()
                for (_, line) in lines {
                    guard let object = JSONHelpers.parseJSONLine(line),
                          let payload = object["payload"] as? [String: Any],
                          let rateLimits = payload["rate_limits"] as? [String: Any],
                          let primary = rateLimits["primary"] as? [String: Any],
                          let primaryPercent = doublePercent(primary["used_percent"]) else {
                        continue
                    }
                    let secondary = rateLimits["secondary"] as? [String: Any]

                    let snapshot = CodexRateLimitSnapshot(
                        primaryUsedPercent: primaryPercent,
                        secondaryUsedPercent: secondary.flatMap { doublePercent($0["used_percent"]) } ?? 0,
                        primaryWindowMinutes: JSONHelpers.intValue(primary["window_minutes"]) ?? 300,
                        primaryResetsAt: epochDate(primary["resets_at"]),
                        secondaryResetsAt: secondary.flatMap { epochDate($0["resets_at"]) },
                        planType: JSONHelpers.stringValue(rateLimits["plan_type"]) ?? "plan",
                        updatedAt: JSONHelpers.dateValue(object["timestamp"]) ?? SessionReaderSupport.modificationDate(for: file)
                    )
                    codexCache = (mtime: mtime, snapshot: snapshot)
                    return snapshot
                }
            }
        }

        return nil
    }

    private func doublePercent(_ value: Any?) -> Double? {
        (value as? Double) ?? JSONHelpers.intValue(value).map(Double.init)
    }

    private func epochDate(_ value: Any?) -> Date? {
        guard let seconds = (value as? Double) ?? JSONHelpers.intValue(value).map(Double.init), seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    /// "3h 8m" / "2d 4h" — how long ago something happened, for the stale-data message.
    static func elapsedText(_ seconds: Double) -> String {
        let whole = JSONHelpers.clampedInt(seconds)
        let totalHours = whole / 3600
        let minutes = (whole % 3600) / 60
        if totalHours >= 24 {
            return "\(totalHours / 24)d \(totalHours % 24)h"
        }
        return totalHours > 0 ? "\(totalHours)h \(minutes)m" : "\(minutes)m"
    }

    /// Live countdown to the window reset, e.g. "resets in 2h 14m" or, for windows
    /// spanning more than a day (weekly), "resets in 2d 4h".
    static func resetText(_ resetsAt: Date?, now: Date, window: Int) -> String {
        guard let resetsAt else { return "\(max(1, window / 60))h window" }
        let remaining = resetsAt.timeIntervalSince(now)
        guard remaining > 0 else { return "resetting…" }
        let whole = JSONHelpers.clampedInt(remaining)
        let totalHours = whole / 3600
        let minutes = (whole % 3600) / 60
        if totalHours >= 24 {
            return "resets in \(totalHours / 24)d \(totalHours % 24)h"
        }
        return totalHours > 0 ? "resets in \(totalHours)h \(minutes)m" : "resets in \(minutes)m"
    }

    private func sessionFallback(agent: AgentKind, sessions: [SessionSummary], source: String) -> UsageSnapshot {
        let agentSessions = sessions.filter { $0.agent == agent }
        let used = JSONHelpers.saturatingSum(agentSessions.compactMap(\.tokenCount))
        return UsageSnapshot(
            agent: agent,
            title: "\(agent.displayName) sessions",
            usedTokens: used == 0 ? nil : used,
            limitTokens: agentSessions.compactMap(\.contextWindow).max(),
            secondaryUsedTokens: agentSessions.count,
            secondaryLabel: "local sessions",
            resetText: "Stats unavailable",
            sourceText: source,
            updatedAt: agentSessions.map(\.lastUpdated).max()
        )
    }

    private func tokensByModelTotal(_ value: Any?) -> Int? {
        guard let dictionary = value as? [String: Any] else { return nil }
        let total = JSONHelpers.saturatingSum(dictionary.values.compactMap(JSONHelpers.intValue))
        return total == 0 ? nil : total
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}

private struct CodexRateLimitSnapshot {
    let primaryUsedPercent: Double
    let secondaryUsedPercent: Double
    let primaryWindowMinutes: Int
    let primaryResetsAt: Date?
    let secondaryResetsAt: Date?
    let planType: String
    let updatedAt: Date
}
