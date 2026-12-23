import Foundation

protocol AgentSessionReading {
    func readSessions(root: String, now: Date) -> [SessionSummary]
}

enum SessionReaderSupport {
    static let attentionWords = ["permission", "approval", "approve", "question", "plan", "confirm", "allow", "deny"]

    static func jsonlFiles(under roots: [String]) -> [URL] {
        let fileManager = FileManager.default
        var urls: [URL] = []

        for root in roots {
            guard fileManager.fileExists(atPath: root),
                  let enumerator = fileManager.enumerator(
                    at: URL(fileURLWithPath: root),
                    includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
                    options: [.skipsHiddenFiles]
                  ) else {
                continue
            }

            for case let url as URL in enumerator where url.pathExtension == "jsonl" && isRegularFile(url) {
                urls.append(url)
            }
        }

        return urls
    }

    /// A regular file, directly or through a symlink. FIFOs and devices are not:
    /// reading one would block the refresh actor (and every later refresh).
    static func isRegularFile(_ url: URL) -> Bool {
        if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
            return true
        }
        return (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
    }

    /// Reads a small local file (settings-like JSON) only if it's a regular file
    /// no larger than `maxBytes`.
    static func readRegularFile(at url: URL, maxBytes: Int) -> Data? {
        let resolved = url.resolvingSymlinksInPath()
        guard let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let size = values.fileSize, size <= maxBytes else { return nil }
        return try? Data(contentsOf: resolved)
    }

    /// Splits on the raw newline byte instead of decoding the whole file to a
    /// `String` and using Swift's grapheme-cluster-aware `Collection.split` —
    /// that scans every character of the entire file just to throw away
    /// everything but the last `limit` lines. Profiling showed this was the
    /// actual CPU cost on large session files; byte-level splitting skips all
    /// Unicode boundary validation and only decodes the lines actually kept.
    static func tailLines(from url: URL, limit: Int = 1_000) -> [(Int, String)] {
        guard let data = try? Data(contentsOf: url) else {
            return []
        }
        let lines = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true)
        guard !lines.isEmpty else {
            return []
        }
        let start = max(0, lines.count - limit)
        return lines[start...].enumerated().compactMap { offset, bytes in
            guard let line = String(data: bytes, encoding: .utf8) else { return nil }
            return (start + offset + 1, line)
        }
    }

    static func modificationDate(for url: URL) -> Date {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        return values?.contentModificationDate ?? .distantPast
    }

    static func inferredState(lastUpdated: Date, now: Date, hasAttention: Bool) -> InferredState {
        if hasAttention {
            return .attention
        }
        let age = now.timeIntervalSince(lastUpdated)
        // Matches AgentStore's normal poll interval (180s) — raised from the old
        // 120s along with that interval, so "active" stays reachable: a session
        // can't be correctly marked active if the poll cadence is looser than
        // the window that defines "active" in the first place.
        if age <= 180 {
            return .active
        }
        if age <= 1_800 {
            return .idle
        }
        return .stale
    }

    static func readableProjectName(from path: String) -> String {
        // Claude desktop worktrees live at <repo>/.claude/worktrees/<random-name>;
        // the random name means nothing, the repo does.
        let path = path.components(separatedBy: "/.claude/worktrees/").first ?? path
        let last = URL(fileURLWithPath: path).lastPathComponent
        guard !last.isEmpty else { return "Unknown project" }
        return last
    }

    static func readableClaudeProjectName(from encodedFolder: String) -> String {
        let trimmed = encodedFolder.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let components = trimmed.split(separator: "-").map(String.init)
        if let last = components.last, !last.isEmpty {
            return last
        }
        return encodedFolder
    }

    static func event(from object: [String: Any], sourceLine: Int, fallbackKind: String) -> ActivityEvent {
        let timestamp = JSONHelpers.dateValue(object["timestamp"])
            ?? JSONHelpers.dateValue(object["createdAt"])
            ?? JSONHelpers.dateValue(object["created_at"])

        let kind = JSONHelpers.stringValue(object["type"])
            ?? JSONHelpers.nestedString(object, paths: [["payload", "type"], ["message", "type"]])
            ?? fallbackKind

        let tool = JSONHelpers.findFirstString(in: object, matching: ["tool", "toolName", "name"])
        let title = summarize(kind: kind, tool: tool)
        let detail = JSONHelpers.findFirstString(in: object, matching: ["summary", "title", "cwd", "command"])
        return ActivityEvent(timestamp: timestamp, kind: kind, title: title, detail: detail, sourceLine: sourceLine)
    }

    static func hasAttention(in event: ActivityEvent) -> Bool {
        let haystack = ([event.kind, event.title, event.detail ?? ""]).joined(separator: " ").lowercased()
        return attentionWords.contains { haystack.contains($0) }
    }

    static func summarize(kind: String, tool: String?) -> String {
        if let tool {
            return "Ran \(tool)"
        }
        let normalized = kind.replacingOccurrences(of: "_", with: " ")
        return normalized.prefix(1).uppercased() + normalized.dropFirst()
    }
}

struct CodexSessionReader: AgentSessionReading {
    func readSessions(root: String, now: Date = Date()) -> [SessionSummary] {
        let sessionsRoot = URL(fileURLWithPath: root).appendingPathComponent("sessions").path
        return SessionReaderSupport.jsonlFiles(under: [sessionsRoot]).compactMap { url in
            readSession(url: url, now: now)
        }
    }

    func readSession(url: URL, now: Date) -> SessionSummary? {
        let lines = SessionReaderSupport.tailLines(from: url)
        guard !lines.isEmpty else { return nil }

        var events: [ActivityEvent] = []
        var projectPath: String?
        var sessionID = url.deletingPathExtension().lastPathComponent
        var modelName: String?
        var contextWindow: Int?
        var tokenCount: Int?

        for (lineNumber, line) in lines {
            guard let object = JSONHelpers.parseJSONLine(line) else {
                debugPrint("AgentIsland: ignored invalid Codex JSONL at \(url.path):\(lineNumber)")
                continue
            }
            if let id = JSONHelpers.nestedString(object, paths: [["payload", "id"], ["payload", "session_id"], ["session_id"]]) {
                sessionID = id
            }
            if projectPath == nil {
                projectPath = JSONHelpers.nestedString(object, paths: [
                    ["payload", "cwd"],
                    ["payload", "context", "cwd"],
                    ["cwd"]
                ])
            }
            modelName = modelName ?? JSONHelpers.nestedString(object, paths: [["payload", "model"], ["payload", "collaboration_mode", "settings", "model"], ["model"]])
            contextWindow = contextWindow ?? JSONHelpers.findFirstInt(in: object, matching: ["model_context_window", "contextWindow", "context_window"])
            tokenCount = max(tokenCount ?? 0, JSONHelpers.findFirstInt(in: object, matching: ["token_count", "tokenCount", "tokens", "totalTokens"]) ?? 0)
            events.append(SessionReaderSupport.event(from: object, sourceLine: lineNumber, fallbackKind: "codex_event"))
        }

        let lastUpdated = SessionReaderSupport.modificationDate(for: url)
        let hasAttention = events.suffix(20).contains(where: SessionReaderSupport.hasAttention)
        let state = SessionReaderSupport.inferredState(lastUpdated: lastUpdated, now: now, hasAttention: hasAttention)
        let projectName = projectPath.map(SessionReaderSupport.readableProjectName) ?? "Codex"
        let counts = Dictionary(grouping: events, by: \.kind).mapValues(\.count)

        return SessionSummary(
            id: "codex-\(sessionID)",
            agent: .codex,
            projectName: projectName,
            sourcePath: url.path,
            lastUpdated: lastUpdated,
            inferredState: state,
            lastActivityText: events.last?.title ?? "No recent activity",
            modelName: modelName,
            contextWindow: contextWindow,
            tokenCount: tokenCount == 0 ? nil : tokenCount,
            eventCounts: counts,
            events: Array(events.suffix(20).reversed()),
            projectPath: projectPath
        )
    }
}

struct ClaudeSessionReader: AgentSessionReading {
    func readSessions(root: String, now: Date = Date()) -> [SessionSummary] {
        let projectsRoot = URL(fileURLWithPath: root).appendingPathComponent("projects").path
        let sessionsRoot = URL(fileURLWithPath: root).appendingPathComponent("sessions").path
        return SessionReaderSupport.jsonlFiles(under: [projectsRoot, sessionsRoot]).compactMap { url in
            readSession(url: url, root: root, now: now)
        }
    }

    func readSession(url: URL, root: String, now: Date) -> SessionSummary? {
        let lines = SessionReaderSupport.tailLines(from: url)
        guard !lines.isEmpty else { return nil }

        var events: [ActivityEvent] = []
        var sessionID = url.deletingPathExtension().lastPathComponent
        var cwd: String?
        var modelName: String?
        var contextWindow: Int?
        var tokenCount: Int?

        for (lineNumber, line) in lines {
            guard let object = JSONHelpers.parseJSONLine(line) else {
                debugPrint("AgentIsland: ignored invalid Claude JSONL at \(url.path):\(lineNumber)")
                continue
            }
            if let id = JSONHelpers.stringValue(object["sessionId"]) {
                sessionID = id
            }
            if cwd == nil {
                cwd = JSONHelpers.nestedString(object, paths: [["cwd"], ["message", "cwd"]])
            }
            modelName = modelName ?? JSONHelpers.findFirstString(in: object, matching: ["model", "modelName"])
            contextWindow = contextWindow ?? JSONHelpers.findFirstInt(in: object, matching: ["contextWindow", "context_window", "model_context_window"])
            tokenCount = max(tokenCount ?? 0, JSONHelpers.findFirstInt(in: object, matching: ["totalTokens", "tokenCount", "tokens"]) ?? 0)
            events.append(SessionReaderSupport.event(from: object, sourceLine: lineNumber, fallbackKind: "claude_event"))
        }

        let lastUpdated = SessionReaderSupport.modificationDate(for: url)
        let hasAttention = events.suffix(20).contains(where: SessionReaderSupport.hasAttention)
        let state = SessionReaderSupport.inferredState(lastUpdated: lastUpdated, now: now, hasAttention: hasAttention)
        let projectName = cwd.map(SessionReaderSupport.readableProjectName) ?? projectNameFromPath(url: url, root: root)
        let counts = Dictionary(grouping: events, by: \.kind).mapValues(\.count)

        return SessionSummary(
            id: "claude-\(sessionID)",
            agent: .claude,
            projectName: projectName,
            sourcePath: url.path,
            lastUpdated: lastUpdated,
            inferredState: state,
            lastActivityText: events.last?.title ?? "No recent activity",
            modelName: modelName,
            contextWindow: contextWindow,
            tokenCount: tokenCount == 0 ? nil : tokenCount,
            eventCounts: counts,
            events: Array(events.suffix(20).reversed()),
            projectPath: cwd
        )
    }

    private func projectNameFromPath(url: URL, root: String) -> String {
        let projectsPath = URL(fileURLWithPath: root).appendingPathComponent("projects").path
        guard url.path.hasPrefix(projectsPath) else {
            return "Claude"
        }
        let relative = url.path.dropFirst(projectsPath.count).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let folder = relative.split(separator: "/").first.map(String.init) else {
            return "Claude"
        }
        return SessionReaderSupport.readableClaudeProjectName(from: folder)
    }
}
