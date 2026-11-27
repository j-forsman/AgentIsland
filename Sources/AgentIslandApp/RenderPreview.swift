import AppKit
import SwiftUI

/// Offscreen render of the real views to PNG (via ImageRenderer) so the UI can be
/// inspected without screen-recording permission. Invoked with `--render <dir>`.
enum RenderPreview {
    @MainActor static func run(dir: String) {
        _ = NSApplication.shared

        // Claude now shows live plan-usage % (matching Codex), not raw tokens.
        let claudeNormal = UsageSnapshot(
            agent: .claude, title: "5h limit",
            usedTokens: 16, limitTokens: 100,
            secondaryUsedTokens: 2, secondaryLabel: "weekly",
            resetText: "resets in 4h 12m", secondaryResetText: "resets in 2d 6h",
            sourceText: "plan usage", updatedAt: nil
        )
        let claudeCritical = UsageSnapshot(
            agent: .claude, title: "5h limit",
            usedTokens: 97, limitTokens: 100,
            secondaryUsedTokens: 71, secondaryLabel: "weekly",
            resetText: "resets in 41m", secondaryResetText: "resets in 1d 3h",
            sourceText: "plan usage", updatedAt: nil
        )
        let codexFull = UsageSnapshot(
            agent: .codex, title: "5h limit",
            usedTokens: 100, limitTokens: 100,
            secondaryUsedTokens: 63, secondaryLabel: "weekly",
            resetText: "resets in 2h 14m", secondaryResetText: "resets in 3d 1h",
            sourceText: "plus", updatedAt: nil
        )
        let codexWarn = UsageSnapshot(
            agent: .codex, title: "5h limit",
            usedTokens: 84, limitTokens: 100,
            secondaryUsedTokens: 61, secondaryLabel: "weekly",
            resetText: "resets in 3h 40m", secondaryResetText: "resets in 3d 4h",
            sourceText: "plus", updatedAt: nil
        )

        save(compactIsland(claude: claudeNormal, codex: codexWarn), "compact_normal.png", dir)
        save(compactIsland(claude: claudeCritical, codex: codexFull), "compact_critical.png", dir)

        // Live usage on, but Claude Code is signed out (UsageReader's claudeLoginSnapshot).
        let signedOut = ClaudeUsageClient.LoginProblem.signedOut
        let claudeSignedOut = UsageSnapshot(
            agent: .claude, title: "5h limit",
            usedTokens: nil, limitTokens: nil,
            secondaryUsedTokens: nil, secondaryLabel: nil,
            resetText: signedOut.hint, sourceText: signedOut.label, updatedAt: nil
        )
        save(compactIsland(claude: claudeSignedOut, codex: codexWarn), "compact_signed_out.png", dir)
        // White foreground, as IslandContentView gives the real panel.
        save(UsageHeroCard(snapshot: claudeSignedOut).padding(16).frame(width: 340).background(AppBackdrop()).foregroundStyle(.white), "card_signed_out.png", dir)

        let cards = HStack(spacing: 12) {
            UsageHeroCard(snapshot: claudeNormal)
            UsageHeroCard(snapshot: codexFull)
        }
        .padding(16)
        .frame(width: 540)
        .background(AppBackdrop())
        save(cards, "cards.png", dir)

        save(expandedPanel(claude: claudeNormal, codex: codexWarn), "expanded_panel.png", dir)

        // Diagnostic: same content, no ScrollView wrapper — isolates whether a
        // blank render is an app bug or an ImageRenderer/ScrollView quirk.
        let bare = VStack(spacing: 12) {
            HStack(spacing: 12) { UsageHeroCard(snapshot: claudeNormal); UsageHeroCard(snapshot: codexWarn) }
        }
        .padding(16)
        .frame(width: 540, height: 220)
        .background(AppBackdrop())
        save(bare, "usage_no_scrollview.png", dir)
    }

    /// Full expanded island chrome: header, tab bar, hero cards, session list —
    /// exactly IslandContentView's expanded branch, fed with mock store data.
    @MainActor static func expandedPanel(claude: UsageSnapshot, codex: UsageSnapshot) -> some View {
        let store = AgentStore(previewUsage: [claude, codex], previewSessions: RenderPreview.mockSessions())
        let shape = NotchShape(topRadius: 14, bottomRadius: 24)
        return IslandContentView(isExpanded: true, compact: false)
            .environmentObject(store)
            .frame(width: IslandMetrics.expanded(oneSided: false).width, height: IslandMetrics.expanded(oneSided: false).height)
            .clipShape(shape)
            .overlay { shape.stroke(.white.opacity(0.14), lineWidth: 1) }
            .padding(24)
            .background(Color(red: 0.15, green: 0.45, blue: 0.80))
    }

    static func mockSessions() -> [SessionSummary] {
        [
            SessionSummary(
                id: "1", agent: .claude, projectName: "AzureCostHistory", sourcePath: "", lastUpdated: Date(),
                inferredState: .attention, lastActivityText: "Ran Edit", modelName: "claude-sonnet-5",
                contextWindow: 200_000, tokenCount: 62_000, eventCounts: [:], events: []
            ),
            SessionSummary(
                id: "2", agent: .codex, projectName: "dev", sourcePath: "", lastUpdated: Date().addingTimeInterval(-30),
                inferredState: .active, lastActivityText: "Ran Read", modelName: "gpt-5-codex",
                contextWindow: 400_000, tokenCount: 180_000, eventCounts: [:], events: []
            )
        ]
    }

    @MainActor static func compactIsland(claude: UsageSnapshot, codex: UsageSnapshot) -> some View {
        let notchW: CGFloat = 180
        let side = IslandMetrics.compactSide
        let shape = NotchShape(topRadius: 8, bottomRadius: 13)
        return HStack(spacing: 0) {
            CompactAgentView(agent: .claude, snapshot: claude, leadingRegion: true).frame(width: side)
            Color.clear.frame(width: notchW)
            CompactAgentView(agent: .codex, snapshot: codex, leadingRegion: false).frame(width: side)
        }
        .frame(width: side * 2 + notchW, height: 38)
        .foregroundStyle(.white)
        .background(shape.fill(.black))
        .clipShape(shape)
        .padding(28)
        .background(Color(red: 0.15, green: 0.45, blue: 0.80))
    }

    /// Renders the real, live NSPanel (actual ScrollView, actual window, actual
    /// SwiftUI layout pass) by having the view draw itself into a bitmap — this
    /// needs no screen-recording permission since it's self-capture, not WindowServer.
    @MainActor static func runLive(dir: String) {
        // Matches the exact values from the user's real screenshot that showed
        // clipping at 320pt wide — reproduce it precisely, don't guess.
        let store = AgentStore(previewUsage: [
            UsageSnapshot(agent: .claude, title: "5h limit", usedTokens: 76, limitTokens: 100,
                          secondaryUsedTokens: 7, secondaryLabel: "weekly",
                          resetText: "resets in 3h 8m", secondaryResetText: "resets in 2d 5h",
                          sourceText: "plan usage", updatedAt: nil),
            UsageSnapshot(agent: .codex, title: "5h limit", usedTokens: 28, limitTokens: 100,
                          secondaryUsedTokens: 67, secondaryLabel: "weekly",
                          resetText: "resets in 3h 52m", secondaryResetText: "resets in 4d 22h",
                          sourceText: "plus", updatedAt: nil)
        ], previewSessions: mockSessions())

        let content = IslandRootView().environmentObject(store)
        let hosting = NSHostingView(rootView: content)
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: IslandMetrics.expanded(oneSided: !store.settings.codexEnabled).width + 24, height: IslandMetrics.expanded(oneSided: false).height + 24),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        panel.contentView = hosting
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.orderFrontRegardless()   // must be in a window to get a real layout pass

        // Let SwiftUI mount and subscribe to NotificationCenter before relying on it.
        pump(seconds: 0.3)

        captureAndComposite(panel: panel, name: "live_collapsed", dir: dir)

        NotificationCenter.default.post(name: .agentIslandExpansionChanged, object: true)
        pump(seconds: 0.6)   // ScrollView needs a real geometry pass to lay out.
        captureAndComposite(panel: panel, name: "live_expanded", dir: dir)
    }

    /// Self-captures the panel's current content, then composites the same
    /// alpha-transparent bitmap over a saturated blue — the only way to see
    /// whether a shadow/halo survives against a desktop background without
    /// needing screen-recording permission on the real one.
    @MainActor static func captureAndComposite(panel: NSPanel, name: String, dir: String) {
        guard let view = panel.contentView else { print("no content view"); return }
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) ?? NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width), pixelsHigh: Int(view.bounds.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { print("encode failed"); return }
        let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name).png")
        try? png.write(to: url)
        print("wrote \(url.path)")

        guard let capturedImage = NSImage(data: png) else { return }
        let size = NSSize(width: capturedImage.size.width + 80, height: capturedImage.size.height + 80)
        let composited = NSImage(size: size)
        composited.lockFocus()
        NSColor(red: 0.15, green: 0.45, blue: 0.80, alpha: 1).setFill()
        NSRect(origin: .zero, size: size).fill()
        capturedImage.draw(at: NSPoint(x: 40, y: 40), from: .zero, operation: .sourceOver, fraction: 1)
        composited.unlockFocus()
        guard let tiff = composited.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let compositedPNG = bitmap.representation(using: .png, properties: [:]) else { return }
        let compositedURL = URL(fileURLWithPath: dir).appendingPathComponent("\(name)_on_blue.png")
        try? compositedPNG.write(to: compositedURL)
        print("wrote \(compositedURL.path)")
    }

    @MainActor static func pump(seconds: Double) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    @MainActor static func save(_ view: some View, _ name: String, _ dir: String) {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else {
            print("render failed: \(name)")
            return
        }
        let url = URL(fileURLWithPath: dir).appendingPathComponent(name)
        try? png.write(to: url)
        print("wrote \(url.path)")
    }
}
