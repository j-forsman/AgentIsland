import XCTest
@testable import AgentIslandApp

final class SessionReaderTests: XCTestCase {
    func testCodexReaderParsesValidLinesAndIgnoresInvalidLines() throws {
        let temp = try makeTempDirectory()
        let sessions = temp.appendingPathComponent("sessions/2026/07/01", isDirectory: true)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let file = sessions.appendingPathComponent("rollout-test.jsonl")
        try """
        {"type":"session_started","timestamp":"2026-07-01T10:00:00Z","payload":{"id":"abc","cwd":"/Users/example/dev/MyApp"}}
        not-json
        {"type":"tool_call","timestamp":"2026-07-01T10:01:00Z","payload":{"type":"tool_call","toolName":"Read"}}
        """.write(to: file, atomically: true, encoding: .utf8)

        let now = Date(timeIntervalSince1970: 1_783_000_000)
        try setModificationDate(now, for: file)

        let sessionsFound = CodexSessionReader().readSessions(root: temp.path, now: now)

        XCTAssertEqual(sessionsFound.count, 1)
        XCTAssertEqual(sessionsFound[0].id, "codex-abc")
        XCTAssertEqual(sessionsFound[0].agent, .codex)
        XCTAssertEqual(sessionsFound[0].projectName, "MyApp")
        XCTAssertEqual(sessionsFound[0].inferredState, .active)
        XCTAssertEqual(sessionsFound[0].events.count, 2)
    }

    func testClaudeReaderParsesProjectNameFromCwd() throws {
        let temp = try makeTempDirectory()
        let project = temp.appendingPathComponent("projects/-Users-example-dev-AgentIsland", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let file = project.appendingPathComponent("session.jsonl")
        try """
        {"type":"user","sessionId":"claude-session","cwd":"/Users/example/dev/AgentIsland"}
        {"type":"assistant","sessionId":"claude-session","message":{"cwd":"/Users/example/dev/AgentIsland"}}
        """.write(to: file, atomically: true, encoding: .utf8)

        let now = Date(timeIntervalSince1970: 1_783_000_000)
        try setModificationDate(now.addingTimeInterval(-600), for: file)

        let sessionsFound = ClaudeSessionReader().readSessions(root: temp.path, now: now)

        XCTAssertEqual(sessionsFound.count, 1)
        XCTAssertEqual(sessionsFound[0].id, "claude-claude-session")
        XCTAssertEqual(sessionsFound[0].agent, .claude)
        XCTAssertEqual(sessionsFound[0].projectName, "AgentIsland")
        XCTAssertEqual(sessionsFound[0].inferredState, .idle)
    }

    func testMissingRootsDoNotCrash() {
        let missing = NSTemporaryDirectory() + UUID().uuidString
        XCTAssertEqual(CodexSessionReader().readSessions(root: missing, now: Date()).count, 0)
        XCTAssertEqual(ClaudeSessionReader().readSessions(root: missing, now: Date()).count, 0)
    }

    func testWorktreeCwdUsesRepoName() {
        XCTAssertEqual(SessionReaderSupport.readableProjectName(from: "/Users/me/dev/AzureAudit/.claude/worktrees/friendly-mcclintock-e9252b"), "AzureAudit")
        XCTAssertEqual(SessionReaderSupport.readableProjectName(from: "/Users/me/dev/AgentIsland"), "AgentIsland")
    }

    func testInferredStateThresholds() {
        let now = Date()
        XCTAssertEqual(SessionReaderSupport.inferredState(lastUpdated: now, now: now, hasAttention: false), .active)
        XCTAssertEqual(SessionReaderSupport.inferredState(lastUpdated: now.addingTimeInterval(-300), now: now, hasAttention: false), .idle)
        XCTAssertEqual(SessionReaderSupport.inferredState(lastUpdated: now.addingTimeInterval(-2_000), now: now, hasAttention: false), .stale)
        XCTAssertEqual(SessionReaderSupport.inferredState(lastUpdated: now.addingTimeInterval(-2_000), now: now, hasAttention: true), .attention)
    }

    private func makeTempDirectory() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func setModificationDate(_ date: Date, for url: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }
}
