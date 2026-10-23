import AppKit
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

    /// The built-in (notched) display when present, else the main screen.
    static var island: NSScreen? {
        screens.first { $0.notchSize.width > 0 } ?? .main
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
    static var compact: CGSize { CGSize(width: notch.width + compactSide * 2, height: notch.height) }
    // Compensated so the *visible* shape is the same width as the collapsed
    // pill, not just the frame — matching frame widths alone still left the
    // expanded panel looking about 12pt narrower, because its bigger top
    // radius (14 vs 8) ate further into each side wall.
    static var expanded: CGSize {
        CGSize(width: compact.width - 2 * compactTopRadius + 2 * expandedTopRadius, height: 210)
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

        IslandContentView(isExpanded: isExpanded, compact: false)
            .environmentObject(store)
            .frame(
                width: isExpanded ? IslandMetrics.expanded.width : IslandMetrics.compact.width,
                height: isExpanded ? IslandMetrics.expanded.height : IslandMetrics.compact.height
            )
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
    @State private var selectedTab: IslandTab = .usage

    var body: some View {
        if isExpanded {
            VStack(spacing: 10) {
                ExpandedHeader()
                SegmentedTabBar(selection: $selectedTab)

                Group {
                    switch selectedTab {
                    case .usage: UsageView()
                    case .sessions: SessionsView()
                    case .servers: ServersView()
                    case .routes: RoutesView()
                    }
                }
                .transition(.opacity)
            }
            .animation(.easeInOut(duration: 0.18), value: selectedTab)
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
        HStack(spacing: 8) {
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

            // No "AgentIsland" title — it sat in the notch shoulder's clip zone
            // and there's nowhere in a 400pt-wide panel it reads as necessary.
            HStack(spacing: 4) {
                StatDot(color: .green, count: store.activeSessionCount, label: "active")
                Text("·").foregroundStyle(.tertiary)
                Text("\(store.sessions.count) sessions").foregroundStyle(.secondary)
            }
            .font(.system(size: 10.5, weight: .medium))
            Spacer()
            Button { store.refresh(userInitiated: true) } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(GlassIconButtonStyle(size: 22))
            .help("Refresh")
        }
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

// MARK: - Custom tab bar

struct SegmentedTabBar: View {
    @Binding var selection: IslandTab
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 2) {
            ForEach(IslandTab.allCases) { tab in
                let isOn = tab == selection
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { selection = tab }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: tab.symbolName).font(.system(size: 9, weight: .semibold))
                        Text(tab.title).font(.system(size: 9.5, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    // .secondary read as nearly invisible against the dark backdrop —
                    // a fixed white opacity keeps inactive tabs legible everywhere.
                    .foregroundStyle(isOn ? .white : .white.opacity(0.55))
                    .background {
                        if isOn {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(.white.opacity(0.12))
                                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(.white.opacity(0.10), lineWidth: 1))
                                .matchedGeometryEffect(id: "tab", in: ns)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Theme.hairline, lineWidth: 1))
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
                .frame(width: IslandMetrics.compactSide)
            Color.clear.frame(width: IslandMetrics.notch.width)   // the physical notch
            CompactAgentView(agent: .codex, snapshot: snapshot(for: .codex), leadingRegion: false)
                .frame(width: IslandMetrics.compactSide)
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
    private var isLoginExpired: Bool { snapshot?.sourceText == "login expired" }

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
            } else if isRateLimited || isLoginExpired {
                Circle().fill(Severity.warn.opacity(0.16))
                Image(systemName: isLoginExpired ? "key.slash" : "clock.arrow.circlepath")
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
        if let progress = snapshot?.progress { return "\(Int((progress * 100).rounded()))" }
        if let used = snapshot?.usedTokens { return AgentFormat.compact(used) }
        if isRateLimited { return "wait" }
        if isLoginExpired { return "login" }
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
    static let templateImage: NSImage? = {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex") else {
            return nil
        }
        let path = appURL.appendingPathComponent("Contents/Resources/codexTemplate@2x.png").path
        guard let image = NSImage(contentsOfFile: path) else { return nil }
        image.isTemplate = true
        return image
    }()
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

enum IslandTab: String, CaseIterable, Identifiable {
    case usage, sessions, servers, routes
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var symbolName: String {
        switch self {
        case .usage: "gauge.with.dots.needle.67percent"
        case .sessions: "rectangle.stack"
        case .servers: "network"
        case .routes: "folder"
        }
    }
}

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
                LimitBarRow(label: "Weekly", value: "\(Int((weeklyProgress * 100).rounded()))%", progress: weeklyProgress,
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
        if let progress = snapshot.progress { return "\(Int((progress * 100).rounded()))%" }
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

struct AgentBadge: View {
    let agent: AgentKind
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(agent.brand.opacity(0.16))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(agent.brand.opacity(0.30), lineWidth: 1))
            AgentMark(agent: agent)
                .frame(width: 15, height: 15)
                .foregroundStyle(agent.brand)
        }
        .frame(width: 30, height: 30)
    }
}

// MARK: - Sessions

struct SessionsView: View {
    @EnvironmentObject private var store: AgentStore

    var body: some View {
        if store.sessions.isEmpty {
            EmptyStateView(symbolName: "rectangle.stack.badge.minus", title: "No sessions found",
                           subtitle: "Watching local Claude and Codex session folders.")
        } else {
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(store.sessions) { SessionRow(session: $0) }
                }
                .padding(.bottom, 4)
            }
            .scrollIndicators(.never)
        }
    }
}

struct SessionRow: View {
    let session: SessionSummary
    @State private var expanded = false

    var body: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { expanded.toggle() }
            } label: {
                header
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    Divider().overlay(Theme.hairline)
                    ForEach(session.events) { event in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("#\(event.sourceLine)")
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .frame(width: 38, alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(event.title).font(.caption)
                                if let detail = event.detail {
                                    Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Spacer()
                        }
                    }
                }
                .padding(.top, 8)
            }
        }
        .padding(12)
        .glassCard()
    }

    private var header: some View {
        HStack(spacing: 10) {
            AgentBadge(agent: session.agent)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(session.projectName).font(.subheadline.weight(.semibold)).lineLimit(1)
                    StatePill(state: session.inferredState)
                }
                Text(session.lastActivityText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                Text(session.lastUpdated, style: .relative)
                    .font(.system(size: 10, design: .rounded).monospacedDigit())
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
            }
        }
        .contentShape(Rectangle())
    }
}

struct StatePill: View {
    let state: InferredState
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: state.symbolName).font(.system(size: 8, weight: .bold))
            Text(state.displayName).font(.system(size: 9, weight: .semibold))
        }
        .foregroundStyle(state.tint)
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(state.tint.opacity(0.14), in: Capsule())
    }
}

// MARK: - Servers

struct ServersView: View {
    @EnvironmentObject private var store: AgentStore

    var body: some View {
        if store.servers.isEmpty {
            EmptyStateView(symbolName: "network.slash", title: "No local servers",
                           subtitle: "Ports 3000-9999 are scanned read-only.")
        } else {
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(store.servers) { server in
                        HStack(spacing: 10) {
                            ZStack {
                                Circle().fill(.green.opacity(0.15))
                                Image(systemName: "network").font(.system(size: 12)).foregroundStyle(.green)
                            }
                            .frame(width: 30, height: 30)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(server.url.absoluteString).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Text("\(server.processName) · pid \(server.pid)")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                if let path = server.projectPath {
                                    Text(path).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                                }
                            }
                            Spacer()
                            IconAction(symbol: "doc.on.doc", help: "Copy URL") { store.copy(server.url.absoluteString) }
                            IconAction(symbol: "safari", help: "Open URL") { store.openURL(server.url) }
                        }
                        .padding(12)
                        .glassCard()
                    }
                }
                .padding(.bottom, 4)
            }
            .scrollIndicators(.never)
        }
    }
}

// MARK: - Routes

struct RoutesView: View {
    @EnvironmentObject private var store: AgentStore

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(store.routes) { route in
                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(route.exists ? route.agent.brand.opacity(0.16) : Color.white.opacity(0.05))
                            Image(systemName: route.exists ? "folder.fill" : "questionmark.folder")
                                .font(.system(size: 12))
                                .foregroundStyle(route.exists ? route.agent.brand : .secondary)
                        }
                        .frame(width: 30, height: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(route.agent.displayName) \(route.label)")
                                .font(.subheadline.weight(.semibold))
                            Text(route.path).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        IconAction(symbol: route.exists ? "arrow.up.forward.app" : "eye.slash",
                                   help: route.exists ? "Open in Finder" : "Path does not exist",
                                   disabled: !route.exists) { store.openPath(route.path) }
                    }
                    .padding(12)
                    .glassCard()
                    .opacity(route.exists ? 1 : 0.55)
                }
            }
            .padding(.bottom, 4)
        }
        .scrollIndicators(.never)
    }
}

struct IconAction: View {
    let symbol: String
    let help: String
    var disabled: Bool = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium))
        }
        .buttonStyle(GlassIconButtonStyle())
        .disabled(disabled)
        .help(help)
    }
}

// MARK: - Empty state

struct EmptyStateView: View {
    let symbolName: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle().fill(.white.opacity(0.05)).frame(width: 64, height: 64)
                Image(systemName: symbolName).font(.system(size: 26)).foregroundStyle(.secondary)
            }
            Text(title).font(.headline)
            Text(subtitle)
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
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
