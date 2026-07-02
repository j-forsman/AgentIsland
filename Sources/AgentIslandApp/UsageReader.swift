import Foundation

final class UsageReader {
    /// Caches the parsed Codex rate limit keyed by the newest session file's mtime,
    /// so an idle Codex doesn't re-read and JSON-scan session files every refresh.
    private var codexCache: (mtime: Date, snapshot: CodexRateLimitSnapshot)?

    func snapshots(settings: AgentIslandSettings, sessions: [SessionSummary], now: Date = Date(), claudeLive: ClaudeUsageClient.Live? = nil) -> [UsageSnapshot] {
        var snapshots: [UsageSnapshot] = []
        if settings.claudeEnabled {
            if let live = claudeLive {
                snapshots.append(claudeLiveSnapshot(live, now: now))
            } else {
                snapshots.append(claudeSnapshot(root: settings.claudeRoot, sessions: sessions, now: now))
            }
        }
        if settings.codexEnabled {
            snapshots.append(codexSnapshot(root: settings.codexRoot, sessions: sessions, now: now))
        }
        return snapshots
    }

    /// Real plan limits from api/oauth/usage — a proper percentage matching Codex.
    private func claudeLiveSnapshot(_ live: ClaudeUsageClient.Live, now: Date) -> UsageSnapshot {
        UsageSnapshot(
            agent: .claude,
            title: "5h limit",
            usedTokens: Int(live.fiveHourPercent.rounded()),
            limitTokens: 100,
            secondaryUsedTokens: Int(live.weeklyPercent.rounded()),
            secondaryLabel: "weekly",
            resetText: Self.resetText(live.fiveHourResetsAt, now: now, window: 300),
            secondaryResetText: Self.resetText(live.weeklyResetsAt, now: now, window: 10_080),
            sourceText: "plan usage",
            updatedAt: now
        )
    }

    private func claudeSnapshot(root: String, sessions: [SessionSummary], now: Date) -> UsageSnapshot {
        let statsURL = URL(fileURLWithPath: root).appendingPathComponent("stats-cache.json")
        guard let data = try? Data(contentsOf: statsURL),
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

        let sevenDay = dailyTokens.suffix(7).reduce(0) { partial, day in
            partial + (tokensByModelTotal(day["tokensByModel"]) ?? 0)
        }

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
            return UsageSnapshot(
                agent: .codex,
                title: "5h limit",
                usedTokens: Int(rateLimit.primaryUsedPercent.rounded()),
                limitTokens: 100,
                secondaryUsedTokens: Int(rateLimit.secondaryUsedPercent.rounded()),
                secondaryLabel: "weekly",
                resetText: Self.resetText(rateLimit.primaryResetsAt, now: now, window: rateLimit.primaryWindowMinutes),
                secondaryResetText: Self.resetText(rateLimit.secondaryResetsAt, now: now, window: 10_080),
                sourceText: rateLimit.planType,
                updatedAt: rateLimit.updatedAt
            )
        }

        let codexSessions = sessions.filter { $0.agent == .codex }
        let recent = codexSessions.filter { now.timeIntervalSince($0.lastUpdated) <= 86_400 }
        let used = recent.compactMap(\.tokenCount).reduce(0, +)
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

    /// Live countdown to the window reset, e.g. "resets in 2h 14m" or, for windows
    /// spanning more than a day (weekly), "resets in 2d 4h".
    static func resetText(_ resetsAt: Date?, now: Date, window: Int) -> String {
        guard let resetsAt else { return "\(max(1, window / 60))h window" }
        let remaining = resetsAt.timeIntervalSince(now)
        guard remaining > 0 else { return "resetting…" }
        let totalHours = Int(remaining) / 3600
        let minutes = (Int(remaining) % 3600) / 60
        if totalHours >= 24 {
            return "resets in \(totalHours / 24)d \(totalHours % 24)h"
        }
        return totalHours > 0 ? "resets in \(totalHours)h \(minutes)m" : "resets in \(minutes)m"
    }

    private func sessionFallback(agent: AgentKind, sessions: [SessionSummary], source: String) -> UsageSnapshot {
        let agentSessions = sessions.filter { $0.agent == agent }
        let used = agentSessions.compactMap(\.tokenCount).reduce(0, +)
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
        let total = dictionary.values.compactMap(JSONHelpers.intValue).reduce(0, +)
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
