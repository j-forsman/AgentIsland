import XCTest
@testable import AgentIslandApp

/// Regression tests for the fixes from the security review: inputs that come
/// from session files, servers or the local system must never launch
/// something or crash the app.
final class HardeningTests: XCTestCase {

    // MARK: - PathOpener (session chip / quick-route clicks)

    func testPlainFolderIsOpened() throws {
        let temp = try makeTempDirectory()
        let folder = temp.appendingPathComponent("MyProject", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let action = PathOpener.action(for: folder.path, isPackage: { _ in false })

        XCTAssertEqual(describe(action), "open:" + folder.resolvingSymlinksInPath().path)
    }

    func testAppBundleIsRevealedNotOpened() throws {
        let temp = try makeTempDirectory()
        let bundle = temp.appendingPathComponent("Tool.app/Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let app = temp.appendingPathComponent("Tool.app", isDirectory: true)

        // Even if the package check says no, a .app directory is never opened.
        XCTAssertEqual(describe(PathOpener.action(for: app.path, isPackage: { _ in false })), "reveal:" + app.resolvingSymlinksInPath().path)
        XCTAssertEqual(describe(PathOpener.action(for: app.path, isPackage: { _ in true })), "reveal:" + app.resolvingSymlinksInPath().path)
    }

    func testOtherPackagesAreRevealed() throws {
        let temp = try makeTempDirectory()
        let package = temp.appendingPathComponent("Thing.prefPane", isDirectory: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)

        let action = PathOpener.action(for: package.path, isPackage: { $0.hasSuffix(".prefPane") })

        XCTAssertEqual(describe(action), "reveal:" + package.resolvingSymlinksInPath().path)
    }

    func testSymlinkToBundleIsRevealed() throws {
        let temp = try makeTempDirectory()
        let app = temp.appendingPathComponent("Real.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let link = temp.appendingPathComponent("innocent-folder")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: app)

        XCTAssertEqual(describe(PathOpener.action(for: link.path, isPackage: { _ in false })), "reveal:" + app.resolvingSymlinksInPath().path)
    }

    func testRelativeAndMissingPathsDoNothing() {
        XCTAssertNil(PathOpener.action(for: "relative/path", isPackage: { _ in false }))
        XCTAssertNil(PathOpener.action(for: "/definitely/not/here/\(UUID().uuidString)", isPackage: { _ in false }))
    }

    // MARK: - Login item location

    func testLoginItemOnlyAcceptsInstalledBundles() {
        let home = "/Users/me"
        XCTAssertTrue(LaunchAtLoginController.isInstalledLocation(bundlePath: "/Applications/AgentIsland.app", home: home))
        XCTAssertTrue(LaunchAtLoginController.isInstalledLocation(bundlePath: "/Users/me/Applications/AgentIsland.app", home: home))
        // Build output inside a checkout, or a raw `swift run` binary directory.
        XCTAssertFalse(LaunchAtLoginController.isInstalledLocation(bundlePath: "/Users/me/dev/AgentIsland/.build/AgentIsland.app", home: home))
        XCTAssertFalse(LaunchAtLoginController.isInstalledLocation(bundlePath: "/Users/me/dev/AgentIsland/.build/arm64-apple-macosx/debug", home: home))
        XCTAssertFalse(LaunchAtLoginController.isInstalledLocation(bundlePath: "/Users/me/Library/Developer/Xcode/DerivedData/x/Build/Products/Debug/AgentIsland.app", home: home))
        // A look-alike prefix is not the Applications folder.
        XCTAssertFalse(LaunchAtLoginController.isInstalledLocation(bundlePath: "/Users/me/ApplicationsEvil/AgentIsland.app", home: home))
    }

    // MARK: - Numbers from files and servers

    func testClampedIntNeverTraps() {
        XCTAssertEqual(JSONHelpers.clampedInt(.infinity), Int.max)
        XCTAssertEqual(JSONHelpers.clampedInt(-.infinity), Int.min)
        XCTAssertEqual(JSONHelpers.clampedInt(.nan), 0)
        XCTAssertEqual(JSONHelpers.clampedInt(1e300), Int.max)
        XCTAssertEqual(JSONHelpers.clampedInt(-1e300), Int.min)
        XCTAssertEqual(JSONHelpers.clampedInt(Double(Int.max)), Int.max)   // 2^63, one past Int.max
        XCTAssertEqual(JSONHelpers.clampedInt(66.6), 66)
        XCTAssertEqual(JSONHelpers.clampedInt(-3.9), -3)
    }

    func testSaturatingSumNeverTraps() {
        XCTAssertEqual(JSONHelpers.saturatingSum([Int.max, 1]), Int.max)
        XCTAssertEqual(JSONHelpers.saturatingSum([Int.min, -1]), Int.min)
        XCTAssertEqual(JSONHelpers.saturatingSum([1, 2, 3]), 6)
        XCTAssertEqual(JSONHelpers.saturatingSum([Int]()), 0)
    }

    func testIntValueClampsHugeDoubles() {
        XCTAssertEqual(JSONHelpers.intValue(NSNumber(value: 1e300)), Int.max)
        XCTAssertEqual(JSONHelpers.intValue(NSNumber(value: 42)), 42)
        XCTAssertEqual(JSONHelpers.intValue("17"), 17)
    }

    func testHugeRetryAtDoesNotCrashUsageSnapshot() {
        var settings = AgentIslandSettings()
        settings.claudeEnabled = false
        let farFuture = Date(timeIntervalSince1970: 1e300)
        let codex = CodexUsageClient.UsageResult(live: nil, rateLimitedUntil: farFuture)

        let snapshots = UsageReader().snapshots(settings: settings, sessions: [], now: Date(), codexLive: codex)

        XCTAssertEqual(snapshots.count, 1)
        XCTAssertEqual(snapshots[0].sourceText, "rate limited")
    }

    func testHugeLivePercentagesDoNotCrash() {
        var settings = AgentIslandSettings()
        settings.claudeEnabled = false
        let live = CodexUsageClient.Live(
            fiveHourPercent: 1e300, fiveHourResetsAt: Date(timeIntervalSince1970: 1e300),
            weeklyPercent: -.infinity, weeklyResetsAt: nil, planType: nil
        )
        let codex = CodexUsageClient.UsageResult(live: live, rateLimitedUntil: nil)

        let snapshots = UsageReader().snapshots(settings: settings, sessions: [], now: Date(), codexLive: codex)

        XCTAssertEqual(snapshots[0].usedTokens, Int.max)
        XCTAssertEqual(snapshots[0].secondaryUsedTokens, Int.min)
    }

    func testCachedLiveValuePastItsResetShowsZero() {
        // A cached live value can outlive its window; once resets_at has passed
        // the old percentage must not stay on screen.
        var settings = AgentIslandSettings()
        settings.claudeEnabled = false
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let live = CodexUsageClient.Live(
            fiveHourPercent: 92, fiveHourResetsAt: now.addingTimeInterval(-60),
            weeklyPercent: 40, weeklyResetsAt: now.addingTimeInterval(86_400), planType: "plus"
        )
        let codex = CodexUsageClient.UsageResult(live: live, rateLimitedUntil: nil)

        let snapshots = UsageReader().snapshots(settings: settings, sessions: [], now: now, codexLive: codex)

        XCTAssertEqual(snapshots[0].usedTokens, 0)
        XCTAssertEqual(snapshots[0].secondaryUsedTokens, 40)
    }

    func testSessionTokenSumSaturates() throws {
        let temp = try makeTempDirectory()   // no stats-cache.json → session fallback
        var settings = AgentIslandSettings()
        settings.claudeRoot = temp.path
        settings.claudeStatusLineFile = temp.appendingPathComponent("missing.json").path
        settings.codexEnabled = false
        let sessions = [session(tokens: Int.max), session(tokens: 1)]

        let snapshots = UsageReader().snapshots(settings: settings, sessions: sessions, now: Date())

        XCTAssertEqual(snapshots[0].usedTokens, Int.max)
    }

    // MARK: - Retry-After / persisted backoff

    func testRetryAfterIsCapped() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let cap = now.addingTimeInterval(RateLimitBackoff.maxBackoff)
        let fallback = now.addingTimeInterval(300)

        XCTAssertEqual(RateLimitBackoff.retryAt(header: "120", now: now, defaultCooldown: 300), now.addingTimeInterval(120))
        XCTAssertEqual(RateLimitBackoff.retryAt(header: "1e19", now: now, defaultCooldown: 300), cap)
        XCTAssertEqual(RateLimitBackoff.retryAt(header: "inf", now: now, defaultCooldown: 300), fallback)
        XCTAssertEqual(RateLimitBackoff.retryAt(header: "nan", now: now, defaultCooldown: 300), fallback)
        XCTAssertEqual(RateLimitBackoff.retryAt(header: "0", now: now, defaultCooldown: 300), fallback)
        XCTAssertEqual(RateLimitBackoff.retryAt(header: nil, now: now, defaultCooldown: 300), fallback)
        XCTAssertEqual(RateLimitBackoff.retryAt(header: "garbage", now: now, defaultCooldown: 300), fallback)
        XCTAssertEqual(RateLimitBackoff.retryAt(header: "Fri, 31 Dec 9999 23:59:59 GMT", now: now, defaultCooldown: 300), cap)
    }

    func testPersistedBackoffIgnoresOutOfRangeValues() throws {
        let suite = "AgentIslandHardeningTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        defaults.set(1e300, forKey: "k")
        XCTAssertNil(RateLimitBackoff.load(key: "k", now: now, defaults: defaults))
        defaults.set(Double.infinity, forKey: "k")
        XCTAssertNil(RateLimitBackoff.load(key: "k", now: now, defaults: defaults))

        let soon = now.addingTimeInterval(600)
        RateLimitBackoff.store(soon, key: "k", defaults: defaults)
        XCTAssertEqual(RateLimitBackoff.load(key: "k", now: now, defaults: defaults), soon)
        RateLimitBackoff.store(nil, key: "k", defaults: defaults)
        XCTAssertNil(RateLimitBackoff.load(key: "k", now: now, defaults: defaults))
    }

    // MARK: - Session file parsing

    func testDeeplyNestedLineIsRejectedNotRecursed() {
        let depth = 10_000
        let line = "{\"type\":\"x\",\"a\":" + String(repeating: "[", count: depth) + "1" + String(repeating: "]", count: depth) + "}"
        XCTAssertNil(JSONHelpers.parseJSONLine(line))

        let normal = #"{"type":"assistant","message":{"content":[{"input":{"tokens":5}}]}}"#
        XCTAssertNotNil(JSONHelpers.parseJSONLine(normal))
        // Brackets inside strings don't count towards nesting.
        XCTAssertNotNil(JSONHelpers.parseJSONLine(#"{"text":"\#(String(repeating: "[", count: 500))"}"#))
    }

    func testRecursiveSearchStopsAtDepthLimit() {
        var value: Any = ["tokens": 7]
        for _ in 0..<(JSONHelpers.maxNestingDepth + 10) { value = ["child": value] }
        XCTAssertNil(JSONHelpers.findFirstInt(in: value, matching: ["tokens"]))

        let shallow: Any = ["a": ["b": ["tokens": 7]]]
        XCTAssertEqual(JSONHelpers.findFirstInt(in: shallow, matching: ["tokens"]), 7)
    }

    func testFifoNamedJsonlIsSkipped() throws {
        let temp = try makeTempDirectory()
        let fifo = temp.appendingPathComponent("session.jsonl")
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
        let regular = temp.appendingPathComponent("real.jsonl")
        try "{}\n".write(to: regular, atomically: true, encoding: .utf8)

        let found = SessionReaderSupport.jsonlFiles(under: [temp.path]).map(\.lastPathComponent)

        XCTAssertEqual(found, ["real.jsonl"])
        XCTAssertNil(SessionReaderSupport.readRegularFile(at: fifo, maxBytes: 1024))
    }

    func testReadRegularFileEnforcesSizeLimit() throws {
        let temp = try makeTempDirectory()
        let file = temp.appendingPathComponent("big.json")
        try Data(count: 2048).write(to: file)

        XCTAssertNil(SessionReaderSupport.readRegularFile(at: file, maxBytes: 1024))
        XCTAssertNotNil(SessionReaderSupport.readRegularFile(at: file, maxBytes: 4096))
    }

    // MARK: - lsof parsing

    func testListenLineWithStateSuffixParsesPort() throws {
        // Real lsof output: NAME is "<addr>:<port>" followed by a separate "(LISTEN)" token.
        let ipv4 = try XCTUnwrap(LocalServerScanner.parseListenLine(
            "node      4242 me   23u  IPv4 0x1a2b3c4d5e6f7a8b      0t0  TCP *:3000 (LISTEN)"
        ))
        XCTAssertEqual(ipv4.command, "node")
        XCTAssertEqual(ipv4.pid, 4242)
        XCTAssertEqual(ipv4.port, 3000)

        let ipv6 = try XCTUnwrap(LocalServerScanner.parseListenLine(
            "vite      5150 me   30u  IPv6 0x9f8e7d6c5b4a3921      0t0  TCP [::1]:5173 (LISTEN)"
        ))
        XCTAssertEqual(ipv6.port, 5173)

        let loopback = try XCTUnwrap(LocalServerScanner.parseListenLine(
            "python3   777 me    4u  IPv4 0xabcdefabcdefabcd      0t0  TCP 127.0.0.1:8000 (LISTEN)"
        ))
        XCTAssertEqual(loopback.port, 8000)
    }

    func testMalformedListenLinesAreSkipped() {
        XCTAssertNil(LocalServerScanner.parseListenLine("COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME"))
        XCTAssertNil(LocalServerScanner.parseListenLine("too short 1 2"))
        XCTAssertNil(LocalServerScanner.parseListenLine("node notapid me 23u IPv4 0x1 0t0 TCP *:3000 (LISTEN)"))
    }

    // MARK: - Helpers

    private func session(tokens: Int) -> SessionSummary {
        SessionSummary(
            id: UUID().uuidString, agent: .claude, projectName: "p", sourcePath: "/tmp/p.jsonl",
            lastUpdated: Date(), inferredState: .active, lastActivityText: "", modelName: nil,
            contextWindow: nil, tokenCount: tokens, eventCounts: [:], events: []
        )
    }

    /// Compares by path: directory URLs may or may not carry a trailing slash.
    private func describe(_ action: PathOpener.Action?) -> String? {
        switch action {
        case .some(.open(let url)): "open:" + url.path
        case .some(.reveal(let url)): "reveal:" + url.path
        case .none: nil
        }
    }

    private func makeTempDirectory() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
