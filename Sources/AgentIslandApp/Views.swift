import AppKit
import ImageIO
import SwiftUI

// MARK: - Design tokens

enum Theme {
    static let hairline = Color.white.opacity(0.09)
    static let cardFill = Color.white.opacity(0.05)
    static let cardStroke = Color.white.opacity(0.07)

    static func brand(_ agent: AgentKind) -> Color {
        switch agent {
        case .claude: Color(red: 0.90, green: 0.49, blue: 0.36) // clay coral
        // Brighter highlight tone from the real icon, not its shadowed area — the
        // darker sample was accurate to the icon but read dim/muddy as a bar color.
        case .codex: Color(red: 0.67, green: 0.60, blue: 0.97)
        }
    }

    static func gradient(_ agent: AgentKind) -> LinearGradient {
        let c = brand(agent)
        return LinearGradient(
            colors: [c.opacity(0.95), c.opacity(0.55)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

extension AgentKind {
    var brand: Color { Theme.brand(self) }
    var brandGradient: LinearGradient { Theme.gradient(self) }
}

/// Usage-limit severity coloring: brand until 80%, amber approaching, red at the cap.
enum Severity {
    static let warn = Color(red: 0.98, green: 0.66, blue: 0.30)
    static let critical = Color(red: 0.96, green: 0.35, blue: 0.35)

    static func tint(_ progress: Double?, base: Color) -> Color {
        guard let p = progress else { return base }
        if p >= 0.95 { return critical }
        if p >= 0.80 { return warn }
        return base
    }
}

/// Frosted card surface used across the expanded panel.
struct GlassCard: ViewModifier {
    var radius: CGFloat = 12
    func body(content: Content) -> some View {
        content
            .background(Theme.cardFill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(Theme.cardStroke, lineWidth: 1)
            }
    }
}

extension View {
    func glassCard(radius: CGFloat = 12) -> some View { modifier(GlassCard(radius: radius)) }
}

// MARK: - Notch geometry & shape

extension NSScreen {
    /// Size of the physical notch, or `.zero` on displays without one.
    /// (Same technique as MacIsland/SuperIsland: derive from the auxiliary areas.)
    var notchSize: CGSize {
        guard safeAreaInsets.top > 0,
              let left = auxiliaryTopLeftArea?.width,
              let right = auxiliaryTopRightArea?.width, left > 0, right > 0
        else { return .zero }
        return CGSize(width: frame.width - left - right, height: safeAreaInsets.top)
    }

    /// The built-in (notched) display when present, else the menu bar screen.
    /// (Not `.main`: that follows this app's key window, e.g. Settings.)
    static var island: NSScreen? {
        screens.first { $0.notchSize.width > 0 } ?? screens.first
    }

    /// Horizontal centre of the notch (or of the centre gap) in global screen
    /// coordinates. Not always `frame.midX`: on a 1800pt-wide built-in display
    /// the notch sits 1.5pt right of it, which left the island's walls off the
    /// notch's edges.
    var notchMidX: CGFloat {
        guard notchSize.width > 0, let left = auxiliaryTopLeftArea?.width else { return frame.midX }
        return frame.minX + left + notchSize.width / 2
    }

    /// Notch size, or a small centre gap on displays without a physical notch so
    /// the compact island stays a tidy pill instead of a wide void.
    var islandNotchSize: CGSize {
        let n = notchSize
        if n.width > 0 { return n }
        return CGSize(width: 76, height: max(34, frame.maxY - visibleFrame.maxY))
    }
}

/// Single source of truth for island dimensions, shared by the SwiftUI views and
/// the window controller so the compact island wraps the physical notch exactly.
enum IslandMetrics {
    static let compactSide: CGFloat = 96   // content width on each side of the notch

    // NotchShape insets its vertical walls by `topRadius` on each side (that's
    // what lets the top shoulders recede into the notch), so a *bigger* top
    // radius makes the shape visibly narrower even at an identical frame width.
    // Centralized here so the width compensation below and the shape itself
    // (see IslandRootView) can't quietly drift out of sync again.
    static let compactTopRadius: CGFloat = 8
    static let expandedTopRadius: CGFloat = 14

    static var notch: CGSize { (NSScreen.island ?? NSScreen.main)?.islandNotchSize ?? CGSize(width: 200, height: 32) }
    // One-sided = Codex disabled: only the Claude side left of the notch remains.
    // Alone, the Claude side gets extra room on its outer edge — at plain
    // compactSide the "CLAUDE" label touched the shoulder curve.
    static func leadingSide(oneSided: Bool) -> CGFloat { oneSided ? compactSide + 14 : compactSide }
    // Alone, the right side is just the shoulder fillet: NotchShape insets its
    // wall by topRadius, so this puts the wall exactly on the notch's right edge
    // (expanded keeps that alignment via the radius compensation below).
    static func trailingSide(oneSided: Bool) -> CGFloat { oneSided ? compactTopRadius : compactSide }
    static func compact(oneSided: Bool) -> CGSize {
        CGSize(width: notch.width + leadingSide(oneSided: oneSided) + trailingSide(oneSided: oneSided), height: notch.height)
    }
    /// How far the island's centre sits from the screen centre. A one-sided
    /// island is shifted left so the notch stays at its right edge, in both
    /// collapsed and expanded states (they share this centre).
    static func centerOffset(oneSided: Bool) -> CGFloat {
        oneSided ? (trailingSide(oneSided: true) - leadingSide(oneSided: true)) / 2 : 0
    }
    // Compensated so the *visible* shape is the same width as the collapsed
    // pill, not just the frame — matching frame widths alone still left the
    // expanded panel looking about 12pt narrower, because its bigger top
    // radius (14 vs 8) ate further into each side wall.
    static func expanded(oneSided: Bool) -> CGSize {
        CGSize(width: compact(oneSided: oneSided).width - 2 * compactTopRadius + 2 * expandedTopRadius, height: 222)
    }
}

/// The island surface: flat top flush to the screen edge with concave fillets on
/// the top shoulders so it melts into the menu bar, and rounded bottom corners.
/// Ported from SuperIsland's outward-top-corner PillShape.
struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let maxR = min(rect.width, rect.height) / 2
        let tr = min(topRadius, maxR)
        let br = min(bottomRadius, maxR)
        let leftWall = rect.minX + tr
        let rightWall = rect.maxX - tr

        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: leftWall, y: rect.minY + tr), control: CGPoint(x: leftWall, y: rect.minY))
        p.addLine(to: CGPoint(x: leftWall, y: rect.maxY - br))
        p.addQuadCurve(to: CGPoint(x: leftWall + br, y: rect.maxY), control: CGPoint(x: leftWall, y: rect.maxY))
        p.addLine(to: CGPoint(x: rightWall - br, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rightWall, y: rect.maxY - br), control: CGPoint(x: rightWall, y: rect.maxY))
        p.addLine(to: CGPoint(x: rightWall, y: rect.minY + tr))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: rightWall, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Menu bar

// MARK: - Floating island container

struct IslandRootView: View {
    @EnvironmentObject private var store: AgentStore
    @State private var isExpanded = false

    var body: some View {
        let shape = NotchShape(
            topRadius: isExpanded ? IslandMetrics.expandedTopRadius : IslandMetrics.compactTopRadius,
            bottomRadius: isExpanded ? 24 : 13
        )

        let oneSided = !store.settings.codexEnabled
        let size = isExpanded ? IslandMetrics.expanded(oneSided: oneSided) : IslandMetrics.compact(oneSided: oneSided)

        IslandContentView(isExpanded: isExpanded, compact: false)
            .environmentObject(store)
            .frame(width: size.width, height: size.height)
            .background {
                // Solid black in both states — a frosted-glass background let the
                // desktop wallpaper bleed through, and a navy-tinted fill (the old
                // expanded color) read as visibly grey next to the pure-black idle
                // pill, breaking the illusion of one integrated notch.
                shape.fill(Color.black)
            }
            .overlay {
                shape.stroke(
                    LinearGradient(
                        colors: [.white.opacity(isExpanded ? 0.20 : 0.10), .white.opacity(0.02)],
                        startPoint: .top, endPoint: .bottom
                    ),
                    lineWidth: 1
                )
            }
            .clipShape(shape)
            // No blurred shadow — against a saturated desktop background a soft
            // black blur reads as a translucent "glass" halo. The stroke above
            // gives the shape edge definition instead.
            // Matches IslandWindowController.transitionDuration and its easeOut curve
            // exactly — the window frame and this content used to animate on two
            // independent clocks (spring vs. plain resize), which is what let bare
            // desktop show through the transparent window mid-transition.
            .animation(.easeOut(duration: 0.28), value: isExpanded)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .onReceive(NotificationCenter.default.publisher(for: .agentIslandExpansionChanged)) { note in
                if let expanded = note.object as? Bool { isExpanded = expanded }
            }
            .contextMenu {
                Button("Refresh Now") { store.refresh(userInitiated: true) }
                Menu("Open Folder") {
                    ForEach(store.routes.filter(\.exists)) { route in
                        Button("\(route.agent.displayName) \(route.label)") { store.openPath(route.path) }
                    }
                }
                Divider()
                Button("Settings…") {
                    NotificationCenter.default.post(name: .agentIslandOpenSettings, object: nil)
                }
                Button("Reset Position") {
                    NotificationCenter.default.post(name: .agentIslandResetPosition, object: nil)
                }
                Divider()
                Button("Quit AgentIsland") { NSApp.terminate(nil) }
            }
    }
}

struct IslandContentView: View {
    @EnvironmentObject private var store: AgentStore
    let isExpanded: Bool
    let compact: Bool

    var body: some View {
        if isExpanded {
            VStack(spacing: 10) {
                ExpandedHeader()
                UsageView()
                NowStrip()
            }
            // Extra clearance beyond the plain outer margin: the NotchShape's top
            // corners recede inward (topRadius 14) to melt into the notch, so
            // content sitting right at a 12px inset was getting clipped by that
            // curve. 16/18 keeps the header clear of it.
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 10)
            .background(AppBackdrop())
            .foregroundStyle(.white)
        } else {
            CollapsedPillView()
                .environmentObject(store)
        }
    }
}

struct ExpandedHeader: View {
    @EnvironmentObject private var store: AgentStore

    var body: some View {
        let oneSided = !store.settings.codexEnabled
        HStack(spacing: 8) {
            // One-sided, only ~95pt is left of the notch — the decorative badge
            // doesn't fit alongside the count and the refresh button.
            if !oneSided {
                ZStack {
                    Circle().fill(
                        LinearGradient(colors: [.orange.opacity(0.35), .teal.opacity(0.30)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                    )
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: 24, height: 24)
                .overlay(Circle().stroke(.white.opacity(0.15), lineWidth: 1))
            }

            // No "AgentIsland" title — it sat in the notch shoulder's clip zone
            // and there's nowhere in a 400pt-wide panel it reads as necessary.
            // No total session count either — it landed under the notch.
            StatDot(color: .green, count: store.activeSessionCount, label: "active")
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
                .fixedSize()
            Spacer()
            Button { store.refresh(userInitiated: true) } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(GlassIconButtonStyle(size: 22))
            .help("Refresh")
        }
        // One-sided, the panel's right edge is the notch's right edge, so the
        // header's trailing end (the refresh button) sat under the notch.
        // +4: the inner content edge is 2pt inside the notch, plus a 2pt gap.
        .padding(.trailing, oneSided ? IslandMetrics.notch.width + 4 : 0)
    }
}

struct StatDot: View {
    let color: Color
    let count: Int
    let label: String
    var body: some View {
        HStack(spacing: 3) {
            Circle().fill(count > 0 ? color : .secondary).frame(width: 5, height: 5)
                .shadow(color: count > 0 ? color.opacity(0.8) : .clear, radius: 2)
            Text("\(count) \(label)").foregroundStyle(count > 0 ? .primary : .secondary)
        }
    }
}

// MARK: - Collapsed pill (the signature island)

/// Compact island: content flanks the physical notch (leading agent left of the
/// notch, trailing agent right), with a notch-width gap in the middle — the macOS
/// Dynamic Island pattern (see DynamicNotchKit's NotchView).
struct CollapsedPillView: View {
    @EnvironmentObject private var store: AgentStore

    var body: some View {
        HStack(spacing: 0) {
            CompactAgentView(agent: .claude, snapshot: snapshot(for: .claude), leadingRegion: true)
                .frame(width: IslandMetrics.leadingSide(oneSided: !store.settings.codexEnabled))
            Color.clear.frame(width: IslandMetrics.notch.width)   // the physical notch
            if store.settings.codexEnabled {
                CompactAgentView(agent: .codex, snapshot: snapshot(for: .codex), leadingRegion: false)
                    .frame(width: IslandMetrics.compactSide)
            } else {
                Color.clear.frame(width: IslandMetrics.trailingSide(oneSided: true))
            }
        }
        .frame(height: IslandMetrics.notch.height)
        .foregroundStyle(.white)
    }

    private func snapshot(for agent: AgentKind) -> UsageSnapshot? {
        store.usage.first(where: { $0.agent == agent })
    }
}

/// Glanceable agent readout that hugs the notch: brand ring/icon nearest the notch,
/// name + value beside it. No card — content sits directly on the black island.
struct CompactAgentView: View {
    let agent: AgentKind
    let snapshot: UsageSnapshot?
    let leadingRegion: Bool   // true = left of the notch (hug its right edge)

    private var progress: Double { snapshot?.progress ?? 0 }
    private var hasPercent: Bool { snapshot?.progress != nil }
    private var tint: Color { Severity.tint(snapshot?.progress, base: agent.brand) }
    private var critical: Bool { (snapshot?.progress ?? 0) >= 0.95 }
    // A rate-limited card with nothing cached yet has no percent to show, which
    // otherwise renders as a bare "--" indistinguishable from "broken". This
    // reuses the sourceText UsageReader already sets rather than adding a field.
    private var isRateLimited: Bool { snapshot?.sourceText == "rate limited" }
    // Live usage on, but no usable login token (UsageReader's claudeLoginSnapshot):
    // a key says "sign in" where a bare "--" read as broken.
    private var needsLogin: Bool {
        ClaudeUsageClient.LoginProblem.allCases.contains { $0.label == snapshot?.sourceText }
    }

    var body: some View {
        HStack(spacing: 7) {
            if leadingRegion { labels; ring } else { ring; labels }
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, alignment: leadingRegion ? .trailing : .leading)
    }

    private var ring: some View {
        ZStack {
            if hasPercent {
                Circle().stroke(.white.opacity(0.12), lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: max(0.02, min(1, progress)))
                    .stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: critical ? tint.opacity(0.8) : .clear, radius: 3)
                    .animation(.easeOut(duration: 0.5), value: progress)
                AgentMark(agent: agent)
                    .frame(width: 12, height: 12)
                    .foregroundStyle(agent.brand)
            } else if isRateLimited || needsLogin {
                Circle().fill(Severity.warn.opacity(0.16))
                Image(systemName: needsLogin ? "key.fill" : "clock.arrow.circlepath")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Severity.warn)
            } else {
                // No local limit → just the mark, no gauge (a ring would imply a reading).
                AgentMark(agent: agent)
                    .frame(width: 17, height: 17)
                    .foregroundStyle(agent.brand)
            }
        }
        .frame(width: 24, height: 24)
    }

    private var labels: some View {
        VStack(alignment: leadingRegion ? .trailing : .leading, spacing: 0) {
            Text(agent.displayName.uppercased())
                .font(.system(size: 7.5, weight: .bold, design: .rounded))
                .tracking(0.8)
                .foregroundStyle(agent.brand.opacity(0.85))
            HStack(alignment: .firstTextBaseline, spacing: 1.5) {
                Text(valueText)
                    .font(.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(critical ? tint : .white.opacity(0.95))
                    .contentTransition(.numericText())
                if let unit { Text(unit).font(.system(size: 7.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.4)) }
            }
        }
        .fixedSize()
    }

    private var valueText: String {
        if let progress = snapshot?.progress { return "\(JSONHelpers.clampedInt((progress * 100).rounded()))" }
        if let used = snapshot?.usedTokens { return AgentFormat.compact(used) }
        if isRateLimited { return "wait" }
        if needsLogin { return "login" }
        return "--"
    }

    private var unit: String? {
        snapshot?.progress != nil ? "%" : nil   // tokens need no unit in the cramped compact
    }
}

/// Gentle breathing pulse, only when there's an active session.
struct PulseIfActive: ViewModifier {
    let active: Bool
    @State private var on = false
    func body(content: Content) -> some View {
        content
            .scaleEffect(active && on ? 1.35 : 1.0)
            .opacity(active && on ? 0.6 : 1.0)
            .onAppear { if active { withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { on = true } } }
    }
}

enum AgentFormat {
    /// Drops the decimal when it rounds to a whole number (e.g. "200k" not "200.0k").
    static func short(_ value: Int) -> String {
        if value >= 1_000_000 { return trimmed(Double(value) / 1_000_000) + "M" }
        if value >= 1_000 { return trimmed(Double(value) / 1_000) + "k" }
        return "\(value)"
    }

    private static func trimmed(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        return rounded == rounded.rounded() ? "\(Int(rounded))" : String(format: "%.1f", rounded)
    }

    /// Tighter, decimal-free variant for the cramped compact island (e.g. "945k").
    static func compact(_ value: Int) -> String {
        if value >= 1_000_000 { return "\(Int((Double(value) / 1_000_000).rounded()))M" }
        if value >= 1_000 { return "\(Int((Double(value) / 1_000).rounded()))k" }
        return "\(value)"
    }
}

// MARK: - Brand marks

struct ClaudeMark: View {
    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width, geo.size.height)
            ZStack {
                ForEach(0..<8, id: \.self) { i in
                    Capsule()
                        .frame(width: s * 0.14, height: s * 0.5)
                        .offset(y: -s * 0.24)
                        .rotationEffect(.degrees(Double(i) * 45))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

struct CodexMark: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack {
                RoundedRectangle(cornerRadius: w * 0.18, style: .continuous)
                    .stroke(lineWidth: max(1.2, w * 0.10))
                    .frame(width: w * 0.92, height: h * 0.72)
                Path { p in
                    p.move(to: CGPoint(x: w * 0.34, y: h * 0.38))
                    p.addLine(to: CGPoint(x: w * 0.5, y: h * 0.5))
                    p.addLine(to: CGPoint(x: w * 0.34, y: h * 0.62))
                }
                .stroke(style: StrokeStyle(lineWidth: max(1.2, w * 0.09), lineCap: .round, lineJoin: .round))
                Capsule()
                    .frame(width: w * 0.22, height: max(1.2, w * 0.09))
                    .offset(x: w * 0.06, y: h * 0.12)
            }
        }
    }
}

/// Codex's real menu-bar glyph, read live from the installed Codex.app (resolved
/// via Launch Services, never copied into this repo) so the app always matches
/// whatever icon OpenAI ships. `nil` when Codex.app isn't installed.
enum CodexIconLookup {
    /// The real template is a small PNG; anything bigger isn't decoded.
    private static let maxBytes = 1_000_000
    private static let maxPixels = 1024

    static let templateImage: NSImage? = {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex"),
              CodexIconLookup.isInstalledLocation(appURL) else {
            return nil
        }
        let iconURL = appURL.appendingPathComponent("Contents/Resources/codexTemplate@2x.png")
        guard CodexIconLookup.isSmallImage(at: iconURL), let image = NSImage(contentsOf: iconURL) else { return nil }
        image.isTemplate = true
        return image
    }()

    /// Launch Services also knows bundles that were only downloaded or unpacked
    /// (e.g. in ~/Downloads, or on a mounted disk image) and anything can claim
    /// this bundle ID, so only a copy in an Applications folder is used.
    private static func isInstalledLocation(_ appURL: URL) -> Bool {
        let path = appURL.resolvingSymlinksInPath().path
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
        return path.hasPrefix("/Applications/") || path.hasPrefix(home + "/Applications/")
    }

    /// A regular file (not a symlink to a device or FIFO) that is small on disk
    /// and has modest pixel dimensions, read from the header without decoding.
    /// This runs on the main thread at launch, so it must never block or balloon.
    private static func isSmallImage(at url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let size = values.fileSize, size <= maxBytes,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else {
            return false
        }
        return width <= maxPixels && height <= maxPixels
    }
}

/// Claude's hand-drawn mark, or Codex's real installed icon with a hand-drawn
/// fallback when Codex.app isn't present — swap-in replacement for the old
/// `if agent == .claude { ClaudeMark() } else { CodexMark() }` call sites.
struct AgentMark: View {
    let agent: AgentKind

    var body: some View {
        if agent == .claude {
            ClaudeMark()
        } else if let icon = CodexIconLookup.templateImage {
            Image(nsImage: icon)
                .resizable()
                .renderingMode(.template)
                .aspectRatio(contentMode: .fit)
        } else {
            CodexMark()
        }
    }
}

// MARK: - Usage

struct UsageView: View {
    @EnvironmentObject private var store: AgentStore

    var body: some View {
        ScrollView {
            HStack(spacing: 8) {
                ForEach(store.usage) { UsageHeroCard(snapshot: $0) }
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, 4)
        }
        .scrollIndicators(.never)   // .hidden still shows when System Settings says "always show scroll bars"
    }
}

struct UsageHeroCard: View {
    let snapshot: UsageSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                AgentMark(agent: snapshot.agent)
                    .frame(width: 11, height: 11)
                    .foregroundStyle(snapshot.agent.brand)
                Text(snapshot.agent.displayName)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(snapshot.agent.brand)
                Spacer()
                Text(snapshot.sourceText)
                    .font(.system(size: 7.5, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            LimitBarRow(label: "5h limit", value: primaryValue, progress: snapshot.progress,
                        tint: snapshot.agent.brand, resetText: snapshot.resetText)

            if let weeklyProgress {
                LimitBarRow(label: "Weekly", value: "\(JSONHelpers.clampedInt((weeklyProgress * 100).rounded()))%", progress: weeklyProgress,
                            tint: snapshot.agent.brand, resetText: snapshot.secondaryResetText)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Theme.cardFill)
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(RadialGradient(colors: [snapshot.agent.brand.opacity(0.14), .clear],
                                             center: .top, startRadius: 2, endRadius: 110))
                }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.cardStroke, lineWidth: 1)
        }
        // If content ever needs more room than the card has, clip to the card's own
        // rounded shape instead of overflowing into whatever sits beside it.
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var primaryValue: String {
        if let progress = snapshot.progress { return "\(JSONHelpers.clampedInt((progress * 100).rounded()))%" }
        guard let used = snapshot.usedTokens else { return "N/A" }
        return AgentFormat.short(used)
    }

    /// Only a real percentage (live plan/rate-limit data) renders a weekly bar —
    /// the local-fallback paths store unrelated counts in the same field.
    private var weeklyProgress: Double? {
        guard snapshot.secondaryLabel == "weekly", let used = snapshot.secondaryUsedTokens else { return nil }
        return Double(used) / 100
    }
}

/// One compact limit row: label + value on top, a thin meter bar, reset text below.
struct LimitBarRow: View {
    let label: String
    let value: String
    let progress: Double?
    let tint: Color
    let resetText: String?

    private var barTint: Color { Severity.tint(progress, base: tint) }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                // .secondary read as dim/unclear against the dark card — same fix
                // already applied to the tab bar labels.
                Text(label).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                Spacer()
                Text(value)
                    .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(barTint)
                    .contentTransition(.numericText())
            }
            MeterBar(progress: progress ?? 0, tint: barTint).frame(height: 4)
            if let resetText {
                Text(resetText).font(.system(size: 8)).foregroundStyle(.tertiary).lineLimit(1)
            }
        }
    }
}

/// Slim rounded progress bar with glow.
struct MeterBar: View {
    let progress: Double
    let tint: Color
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.10))
                Capsule()
                    .fill(LinearGradient(colors: [tint.opacity(0.7), tint], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(progress > 0 ? 4 : 0, geo.size.width * CGFloat(min(1, max(0, progress)))))
                    .shadow(color: tint.opacity(0.6), radius: 2)
            }
        }
        .frame(height: 5)
    }
}

// MARK: - Now strip

/// Replaces the old Sessions/Servers tabs: only what's live right now —
/// active/attention sessions (store already sorts attention first), then
/// listening servers. Idle and stale sessions are deliberately left out.
struct NowStrip: View {
    @EnvironmentObject private var store: AgentStore

    private var live: [SessionSummary] {
        store.sessions.filter { $0.inferredState == .attention || $0.inferredState == .active }
    }

    var body: some View {
        if live.isEmpty && store.servers.isEmpty {
            Text("Nothing running")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.35))
                .frame(maxWidth: .infinity, minHeight: 22)
        } else {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(live) { SessionChip(session: $0) }
                    ForEach(store.servers) { ServerChip(server: $0) }
                }
            }
            .scrollIndicators(.never)
        }
    }
}

struct SessionChip: View {
    @EnvironmentObject private var store: AgentStore
    let session: SessionSummary

    var body: some View {
        Button {
            if let path = session.projectPath { store.openPath(path) }
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(session.inferredState.tint)
                    .frame(width: 5, height: 5)
                    .modifier(PulseIfActive(active: session.inferredState == .attention))
                AgentMark(agent: session.agent)
                    .frame(width: 10, height: 10)
                    .foregroundStyle(session.agent.brand)
                Text(session.projectName).lineLimit(1)
            }
            .chipStyle(stroke: session.inferredState == .attention ? session.inferredState.tint.opacity(0.6) : Theme.cardStroke)
        }
        .buttonStyle(.plain)
        // Show the exact target: the label is a shortened project name and can
        // differ from the path a click acts on (e.g. inside a worktree).
        .help("\(session.inferredState.displayName) · \(session.lastActivityText)\n\(session.projectPath ?? "No working directory recorded")")
    }
}

struct ServerChip: View {
    @EnvironmentObject private var store: AgentStore
    let server: LocalServer

    var body: some View {
        Button { store.openURL(server.url) } label: {
            HStack(spacing: 4) {
                Image(systemName: "network").font(.system(size: 8, weight: .semibold)).foregroundStyle(.green)
                Text(":\(server.port)").monospacedDigit()
                Text(server.processName).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
            }
            .chipStyle(stroke: Theme.cardStroke)
        }
        .buttonStyle(.plain)
        .help(server.projectPath ?? server.url.absoluteString)
    }
}

private extension View {
    // Circular radius = half the 22pt height: a true pill. `Capsule()` rendered
    // with visibly flat ends here.
    static var pill: RoundedRectangle { RoundedRectangle(cornerRadius: 11, style: .circular) }

    func chipStyle(stroke: Color) -> some View {
        font(.system(size: 9.5, weight: .semibold))
            .fixedSize()
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Theme.cardFill, in: Self.pill)
            .overlay(Self.pill.strokeBorder(stroke, lineWidth: 1))
            .contentShape(Self.pill)
    }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject private var store: AgentStore

    var body: some View {
        Form {
            Section("Sources") {
                Toggle("Codex", isOn: Binding(get: { store.settings.codexEnabled }, set: { store.settings.codexEnabled = $0 }))
                TextField("Codex root", text: Binding(get: { store.settings.codexRoot }, set: { store.settings.codexRoot = NSString(string: $0).expandingTildeInPath }))
                Toggle("Claude", isOn: Binding(get: { store.settings.claudeEnabled }, set: { store.settings.claudeEnabled = $0 }))
                TextField("Claude root", text: Binding(get: { store.settings.claudeRoot }, set: { store.settings.claudeRoot = NSString(string: $0).expandingTildeInPath }))
                Toggle(
                    "Live Claude usage via Claude Code's login token",
                    isOn: Binding(get: { store.settings.claudeLiveUsageEnabled }, set: { store.settings.claudeLiveUsageEnabled = $0 })
                )
                Text("Off: usage comes from claude-statusline.sh (see README), no token needed. On: also updates while Claude Code is idle, but needs read access to your Claude login in the Keychain. AgentIsland never refreshes or changes that login; once its token expires, live numbers pause until Claude Code is used again.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle(
                    "Live Codex usage via the Codex CLI's login token",
                    isOn: Binding(get: { store.settings.codexLiveUsageEnabled }, set: { store.settings.codexLiveUsageEnabled = $0 })
                )
                Text("Off: usage comes from local Codex session files, no token needed. On: also updates while Codex is idle, by sending the token in ~/.codex/auth.json to chatgpt.com. AgentIsland never changes that file.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Local servers") {
                Toggle("Scan ports 3000-9999", isOn: Binding(get: { store.settings.serversEnabled }, set: { store.settings.serversEnabled = $0 }))
            }
            Section("Notifications") {
                Toggle(
                    "Warn at 80% / 95% usage",
                    isOn: Binding(get: { store.settings.quotaWarningsEnabled }, set: { store.settings.quotaWarningsEnabled = $0 })
                )
            }
            Section("App") {
                Toggle(
                    "Start with macOS",
                    isOn: Binding(
                        get: { store.settings.launchAtLoginEnabled },
                        set: { store.setLaunchAtLogin($0) }
                    )
                )
                if let registered = LaunchAtLoginController.registeredExecutablePath {
                    Text("Runs at login: \(registered)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    if !LaunchAtLoginController.registeredItemIsInstalled {
                        Text("This login item runs a build that isn't installed in an Applications folder. Turn Start with macOS off, run ./run-signed.sh --install, then turn it on again from the installed copy.")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                if let error = store.launchAtLoginError, !error.isEmpty {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Button("Reset island position") {
                    NotificationCenter.default.post(name: .agentIslandResetPosition, object: nil)
                }
                Button("Quit AgentIsland") { NSApp.terminate(nil) }
            }
            Section {
                Button("Refresh now") { store.refresh(userInitiated: true) }
            }
        }
        .formStyle(.grouped)
        .padding()
    }
}

// MARK: - Shared styles

struct GlassIconButtonStyle: ButtonStyle {
    var size: CGFloat = 30

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: size * 0.42, weight: .semibold))
            .frame(width: size, height: size)
            .foregroundStyle(.white.opacity(0.9))
            .background(.white.opacity(configuration.isPressed ? 0.20 : 0.09), in: Circle())
            .overlay(Circle().stroke(.white.opacity(0.08), lineWidth: 1))
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct AppBackdrop: View {
    var body: some View {
        ZStack {
            // True black, matching the collapsed pill exactly — the old navy-tinted
            // gradient read as visibly grey next to the idle state's pure black,
            // breaking the "one integrated notch" illusion.
            Color.black
            RadialGradient(colors: [Theme.brand(.claude).opacity(0.05), .clear], center: .topLeading, startRadius: 5, endRadius: 320)
            RadialGradient(colors: [Theme.brand(.codex).opacity(0.05), .clear], center: .topTrailing, startRadius: 5, endRadius: 320)
        }
    }
}
