import AppKit
import Combine
import Foundation
import UserNotifications

@MainActor
final class AgentStore: ObservableObject {
    @Published private(set) var sessions: [SessionSummary] = []
    @Published private(set) var servers: [LocalServer] = []
    @Published private(set) var routes: [QuickRoute] = []
    @Published private(set) var usage: [UsageSnapshot] = []
    @Published private(set) var launchAtLoginError: String?
    @Published var settings: AgentIslandSettings {
        didSet {
            saveSettings()
            refresh()
        }
    }

    private let engine = RefreshEngine()
    private var timer: Timer?
    private var isRefreshing = false
    // The Timer fires every normalRefreshInterval; this gate decides whether a
    // given tick actually triggers a refresh. When conserving power the
    // effective interval stretches to conservingRefreshInterval, halving file
    // I/O, lsof spawns and network calls without touching RefreshEngine.
    private var nextAllowedRefresh = Date.distantPast
    // Which (agent, window) thresholds have already fired, so crossing 80% only
    // warns once — cleared automatically once usage drops back below a
    // threshold (e.g. after a reset), so the next approach warns again too.
    private var firedQuotaThresholds: [String: Set<Int>] = [:]
    private static let quotaWarningThresholds = [80, 95]

    var activeSessionCount: Int {
        sessions.filter { $0.inferredState == .active || $0.inferredState == .attention }.count
    }

    // 180s — matches SessionReaderSupport's "active" threshold (also raised to
    // 180s), so a session can't fall out of range before we'd ever poll again.
    // Usage clients cache live data for 45s regardless, so this doesn't cost
    // any usage-percentage freshness either.
    private static let normalRefreshInterval: TimeInterval = 180
    private static let conservingRefreshInterval: TimeInterval = 360

    init() {
        settings = Self.loadSettings()
        routes = QuickRoutes.routes(settings: settings)
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: Self.normalRefreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tick()
            }
        }
        // UNUserNotificationCenter needs a real app bundle (CFBundleIdentifier) to
        // exist at all — it hard-crashes ("bundleProxyForCurrentProcess is nil")
        // when launched as a raw SPM binary via `swift run`/`swift build`. Only
        // `run-signed.sh`'s wrapped .app bundle has one, so quota warnings are
        // silently unavailable outside that launch path instead of crashing.
        if Self.hasAppBundle {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    private static var hasAppBundle: Bool { Bundle.main.bundleIdentifier != nil }

    private func tick() {
        let now = Date()
        guard now >= nextAllowedRefresh else { return }
        let interval = PowerStatus.shouldConservePower() ? Self.conservingRefreshInterval : Self.normalRefreshInterval
        nextAllowedRefresh = now.addingTimeInterval(interval)
        refresh()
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
    /// rate-limit backoff — only the automatic poll respects it.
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
            if self.settings.quotaWarningsEnabled {
                self.checkQuotaWarnings(result.usage)
            }
        }
    }

    /// Fires a local notification the first time an agent's 5h or weekly usage
    /// crosses 80%/95% — not on every refresh while it stays above, and fires
    /// again next time if it drops back below first (e.g. after a reset).
    private func checkQuotaWarnings(_ snapshots: [UsageSnapshot]) {
        for snapshot in snapshots {
            if let progress = snapshot.progress {
                checkQuotaThreshold(
                    key: "\(snapshot.agent.rawValue)-5h", agent: snapshot.agent,
                    label: "5h limit", percent: JSONHelpers.clampedInt((progress * 100).rounded())
                )
            }
            if snapshot.secondaryLabel == "weekly", let used = snapshot.secondaryUsedTokens {
                checkQuotaThreshold(key: "\(snapshot.agent.rawValue)-weekly", agent: snapshot.agent, label: "weekly limit", percent: used)
            }
        }
    }

    private func checkQuotaThreshold(key: String, agent: AgentKind, label: String, percent: Int) {
        var fired = firedQuotaThresholds[key] ?? []
        fired = fired.filter { percent >= $0 }   // dropped back below → eligible to warn again
        for threshold in Self.quotaWarningThresholds where percent >= threshold && !fired.contains(threshold) {
            fired.insert(threshold)
            postQuotaWarning(agent: agent, label: label, percent: percent, threshold: threshold)
        }
        firedQuotaThresholds[key] = fired
    }

    private func postQuotaWarning(agent: AgentKind, label: String, percent: Int, threshold: Int) {
        guard Self.hasAppBundle else { return }   // see the crash-guard note in init()
        let content = UNMutableNotificationContent()
        content.title = "\(agent.displayName) \(label) at \(percent)%"
        content.body = threshold >= 95 ? "You're almost at your limit." : "Approaching your usage limit."
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "quota-\(agent.rawValue)-\(label)-\(threshold)-\(Date().timeIntervalSince1970)",
            content: content, trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    /// Shows a path in Finder. Only plain folders are opened; files and packages
    /// (`.app` bundles and the like) are revealed, never launched — session paths
    /// come from agent-written JSONL, so a click must not run whatever they name.
    func openPath(_ path: String) {
        switch PathOpener.action(for: path, isPackage: { NSWorkspace.shared.isFilePackage(atPath: $0) }) {
        case .some(.open(let url)):
            NSWorkspace.shared.open(url)
        case .some(.reveal(let url)):
            NSWorkspace.shared.activateFileViewerSelecting([url])
        case .none:
            return
        }
    }

    func openURL(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LaunchAtLoginController.setEnabled(enabled)
            launchAtLoginError = nil
        } catch {
            launchAtLoginError = error.localizedDescription
        }
        settings.launchAtLoginEnabled = LaunchAtLoginController.isEnabled
    }

    private func saveSettings() {
        let defaults = UserDefaults.standard
        defaults.set(settings.codexEnabled, forKey: "codexEnabled")
        defaults.set(settings.claudeEnabled, forKey: "claudeEnabled")
        defaults.set(settings.claudeLiveUsageEnabled, forKey: "claudeLiveUsageEnabled")
        defaults.set(settings.codexLiveUsageEnabled, forKey: "codexLiveUsageEnabled")
        defaults.set(settings.serversEnabled, forKey: "serversEnabled")
        defaults.set(settings.quotaWarningsEnabled, forKey: "quotaWarningsEnabled")
        defaults.set(settings.launchAtLoginEnabled, forKey: "launchAtLoginEnabled")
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
        settings.claudeLiveUsageEnabled = defaults.bool(forKey: "claudeLiveUsageEnabled")
        settings.codexLiveUsageEnabled = defaults.bool(forKey: "codexLiveUsageEnabled")
        if defaults.object(forKey: "serversEnabled") != nil {
            settings.serversEnabled = defaults.bool(forKey: "serversEnabled")
        }
        if defaults.object(forKey: "quotaWarningsEnabled") != nil {
            settings.quotaWarningsEnabled = defaults.bool(forKey: "quotaWarningsEnabled")
        }
        settings.launchAtLoginEnabled = LaunchAtLoginController.isEnabled
        settings.codexRoot = defaults.string(forKey: "codexRoot") ?? settings.codexRoot
        settings.claudeRoot = defaults.string(forKey: "claudeRoot") ?? settings.claudeRoot
        return settings
    }
}

/// Decides what a click on a path does, separate from AppKit so it's testable.
enum PathOpener {
    enum Action: Equatable {
        /// A plain folder: open it in Finder.
        case open(URL)
        /// A file or a package directory (e.g. `.app`): select it in Finder.
        case reveal(URL)
    }

    /// `nil` for relative or missing paths. Symlinks are resolved first so a
    /// link to a bundle is treated as the bundle. `isPackage` is
    /// `NSWorkspace.isFilePackage(atPath:)` in the app.
    static func action(for path: String, isPackage: (String) -> Bool) -> Action? {
        guard path.hasPrefix("/") else { return nil }
        let url = URL(fileURLWithPath: (path as NSString).standardizingPath).resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return nil }
        let looksLikePackage = isPackage(url.path) || url.pathExtension.lowercased() == "app"
        if isDirectory.boolValue && !looksLikePackage {
            return .open(url)
        }
        return .reveal(url)
    }
}

struct RefreshResult: Sendable {
    let sessions: [SessionSummary]
    let servers: [LocalServer]
    let routes: [QuickRoute]
    let usage: [UsageSnapshot]
}

/// Off-main loader that caches parsed sessions by file modification time, so a
/// refresh only re-parses files that actually changed. Without this, every tick
/// (2s in an earlier version) re-read and JSON-scanned all ~85 session files and
/// pinned a CPU core.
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

        let claudeLive: ClaudeUsageClient.UsageResult? = settings.claudeEnabled && settings.claudeLiveUsageEnabled
            ? await claudeClient.usage(bypassBackoff: userInitiated) : nil
        let codexLive: CodexUsageClient.UsageResult? = settings.codexEnabled && settings.codexLiveUsageEnabled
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
