import AppKit
import Combine
import Foundation

@MainActor
final class AgentStore: ObservableObject {
    @Published private(set) var sessions: [SessionSummary] = []
    @Published private(set) var servers: [LocalServer] = []
    @Published private(set) var routes: [QuickRoute] = []
    @Published private(set) var usage: [UsageSnapshot] = []
    @Published var settings: AgentIslandSettings {
        didSet {
            saveSettings()
            refresh()
        }
    }

    private let engine = RefreshEngine()
    private var timer: Timer?
    private var isRefreshing = false

    var activeSessionCount: Int {
        sessions.filter { $0.inferredState == .active || $0.inferredState == .attention }.count
    }

    init() {
        settings = Self.loadSettings()
        routes = QuickRoutes.routes(settings: settings)
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    /// Static, no file/network I/O — for offscreen rendering (RenderPreview) only.
    init(previewUsage: [UsageSnapshot], previewSessions: [SessionSummary]) {
        settings = Self.loadSettings()
        usage = previewUsage
        sessions = previewSessions
        routes = QuickRoutes.routes(settings: settings)
    }

    /// Reads session files and shells out to `lsof` — all off the main thread so
    /// the UI never blocks (this was the beachball). Results are applied on main.
    /// `userInitiated` (an explicit Refresh click) bypasses the usage clients'
    /// rate-limit backoff — only the automatic 2s poll respects it.
    func refresh(userInitiated: Bool = false) {
        guard !isRefreshing else { return }   // don't pile up if a load runs long
        isRefreshing = true
        let settings = self.settings
        let now = Date()
        let engine = self.engine
        Task {
            let result = await engine.load(settings: settings, now: now, userInitiated: userInitiated)
            self.sessions = result.sessions
            self.servers = result.servers
            self.routes = result.routes
            self.usage = result.usage
            self.isRefreshing = false
        }
    }

    func openPath(_ path: String) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            return
        }
        let url = URL(fileURLWithPath: path)
        if isDirectory.boolValue {
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    func openURL(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }

    private func saveSettings() {
        let defaults = UserDefaults.standard
        defaults.set(settings.codexEnabled, forKey: "codexEnabled")
        defaults.set(settings.claudeEnabled, forKey: "claudeEnabled")
        defaults.set(settings.serversEnabled, forKey: "serversEnabled")
        defaults.set(settings.codexRoot, forKey: "codexRoot")
        defaults.set(settings.claudeRoot, forKey: "claudeRoot")
    }

    private static func loadSettings() -> AgentIslandSettings {
        let defaults = UserDefaults.standard
        var settings = AgentIslandSettings()
        if defaults.object(forKey: "codexEnabled") != nil {
            settings.codexEnabled = defaults.bool(forKey: "codexEnabled")
        }
        if defaults.object(forKey: "claudeEnabled") != nil {
            settings.claudeEnabled = defaults.bool(forKey: "claudeEnabled")
        }
        if defaults.object(forKey: "serversEnabled") != nil {
            settings.serversEnabled = defaults.bool(forKey: "serversEnabled")
        }
        settings.codexRoot = defaults.string(forKey: "codexRoot") ?? settings.codexRoot
        settings.claudeRoot = defaults.string(forKey: "claudeRoot") ?? settings.claudeRoot
        return settings
    }
}

struct RefreshResult: Sendable {
    let sessions: [SessionSummary]
    let servers: [LocalServer]
    let routes: [QuickRoute]
    let usage: [UsageSnapshot]
}

/// Off-main loader that caches parsed sessions by file modification time, so a
/// refresh only re-parses files that actually changed. Without this, every 2s tick
/// re-read and JSON-scanned all ~85 session files and pinned a CPU core.
actor RefreshEngine {
    // `hasAttention` is cached alongside the summary — it's a function of the
    // (immutable, mtime-pinned) event content, so a cache hit doesn't need to
    // re-scan up to 20 events × 8 keywords every 2s just to recompute a value
    // that can't have changed. Profiling showed this re-scan was the dominant
    // CPU cost with ~90 tracked sessions.
    private struct Cached { let mtime: Date; let summary: SessionSummary; let hasAttention: Bool }

    private var cache: [String: Cached] = [:]
    private var tick = 0
    private var lastServers: [LocalServer] = []
    private let codexReader = CodexSessionReader()
    private let claudeReader = ClaudeSessionReader()
    private let serverScanner = LocalServerScanner()
    private let usageReader = UsageReader()
    private let claudeClient = ClaudeUsageClient()
    private let codexClient = CodexUsageClient()

    func load(settings: AgentIslandSettings, now: Date, userInitiated: Bool = false) async -> RefreshResult {
        var sessions: [SessionSummary] = []
        var seen = Set<String>()

        if settings.codexEnabled {
            let root = URL(fileURLWithPath: settings.codexRoot).appendingPathComponent("sessions").path
            for url in SessionReaderSupport.jsonlFiles(under: [root]) {
                seen.insert(url.path)
                if let s = summary(for: url, now: now, read: { codexReader.readSession(url: $0, now: now) }) {
                    sessions.append(s)
                }
            }
        }
        if settings.claudeEnabled {
            let base = URL(fileURLWithPath: settings.claudeRoot)
            let roots = [base.appendingPathComponent("projects").path, base.appendingPathComponent("sessions").path]
            for url in SessionReaderSupport.jsonlFiles(under: roots) {
                seen.insert(url.path)
                if let s = summary(for: url, now: now, read: { claudeReader.readSession(url: $0, root: settings.claudeRoot, now: now) }) {
                    sessions.append(s)
                }
            }
        }
        cache = cache.filter { seen.contains($0.key) }   // drop deleted files

        let sorted = sessions.sorted { lhs, rhs in
            lhs.inferredState == rhs.inferredState
                ? lhs.lastUpdated > rhs.lastUpdated
                : rank(lhs.inferredState) < rank(rhs.inferredState)
        }
        // lsof is a subprocess — scan every ~10s, not every tick. Ports change rarely.
        if settings.serversEnabled {
            if tick % 5 == 0 { lastServers = serverScanner.scan() }
        } else {
            lastServers = []
        }
        tick &+= 1

        let claudeLive: ClaudeUsageClient.UsageResult? = settings.claudeEnabled
            ? await claudeClient.usage(bypassBackoff: userInitiated) : nil
        let codexLive: CodexUsageClient.UsageResult? = settings.codexEnabled
            ? await codexClient.usage(bypassBackoff: userInitiated) : nil
        let usage = usageReader.snapshots(
            settings: settings, sessions: sorted, now: now, claudeLive: claudeLive, codexLive: codexLive
        )

        return RefreshResult(
            sessions: sorted,
            servers: lastServers,
            routes: QuickRoutes.routes(settings: settings),
            usage: usage
        )
    }

    /// Cache hit when the file's mtime is unchanged — only the (cheap) inferred
    /// state is recomputed against the current time; the expensive parse is reused.
    private func summary(for url: URL, now: Date, read: (URL) -> SessionSummary?) -> SessionSummary? {
        let mtime = SessionReaderSupport.modificationDate(for: url)
        if let hit = cache[url.path], hit.mtime == mtime {
            var s = hit.summary
            s.inferredState = SessionReaderSupport.inferredState(lastUpdated: s.lastUpdated, now: now, hasAttention: hit.hasAttention)
            cache[url.path] = Cached(mtime: mtime, summary: s, hasAttention: hit.hasAttention)
            return s
        }
        guard let fresh = read(url) else {
            cache[url.path] = nil
            return nil
        }
        let attention = fresh.events.contains(where: SessionReaderSupport.hasAttention)
        cache[url.path] = Cached(mtime: mtime, summary: fresh, hasAttention: attention)
        return fresh
    }

    private func rank(_ state: InferredState) -> Int {
        switch state {
        case .attention: 0
        case .active: 1
        case .idle: 2
        case .stale: 3
        }
    }
}
