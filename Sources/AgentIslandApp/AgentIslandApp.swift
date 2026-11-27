import AppKit
import Combine
import SwiftUI

@main
struct AgentIslandApp: App {
    // The one AgentStore is owned by AppDelegate (see there), not a @StateObject
    // here: reading a @StateObject in App.init, before SwiftUI installs it, gets
    // a separate instance (SwiftUI warns about exactly this), and the delegate
    // only held that weakly, with `?? AgentStore()` fallbacks behind it. The
    // island, Settings and SwiftUI's own copy could end up on different stores,
    // each with its own timer and network polling.
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--render") {
            let dir = i + 1 < args.count ? args[i + 1] : NSTemporaryDirectory()
            RenderPreview.run(dir: dir)
            exit(0)
        }
        if let i = args.firstIndex(of: "--render-live") {
            let dir = i + 1 < args.count ? args[i + 1] : NSTemporaryDirectory()
            RenderPreview.runLive(dir: dir)
            exit(0)
        }
        // Don't let macOS reopen the Settings window after reboot/relaunch.
        UserDefaults.standard.register(defaults: ["NSQuitAlwaysKeepsWindows": false])
    }

    var body: some Scene {
        // No menu bar item — the island itself is the whole UI. Settings/Quit
        // live in a right-click menu on the island (see IslandRootView), and
        // Settings opens via SettingsWindowController. App needs some scene;
        // a hidden MenuBarExtra is one with no window. A Settings scene here
        // got opened by SwiftUI on every launch from the login LaunchAgent.
        MenuBarExtra("AgentIsland", isInserted: .constant(false)) {
            EmptyView()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The single source of truth, shared by the island and Settings. Created
    /// on first use (at launch), so --render modes never start one.
    private lazy var store = AgentStore()
    private var islandController: IslandWindowController?
    private var settingsController: SettingsWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        observeAppCommands()
        showIsland()
    }

    func showIsland() {
        if islandController == nil {
            islandController = IslandWindowController(store: store)
        }
        islandController?.show()
    }

    func showSettings() {
        if settingsController == nil {
            settingsController = SettingsWindowController(store: store)
        }
        settingsController?.show()
    }

    private func observeAppCommands() {
        NotificationCenter.default.addObserver(
            forName: .agentIslandOpenSettings,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.showSettings()
            }
        }

        NotificationCenter.default.addObserver(
            forName: .agentIslandResetPosition,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.islandController?.resetPosition()
            }
        }
    }
}

@MainActor
final class SettingsWindowController {
    private let window: NSWindow

    init(store: AgentStore) {
        let content = SettingsView()
            .environmentObject(store)
            .frame(width: 520)

        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 420),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "AgentIsland Settings"
        window.contentView = NSHostingView(rootView: content)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.center()
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

/// A hosting view that only accepts clicks/hover inside the currently "live"
/// region. The window is permanently sized to the expanded panel's bounds (see
/// below for why), so most of it is empty transparent space whenever the island
/// is actually showing just the small collapsed pill — without this override,
/// that invisible leftover area would still swallow clicks meant for whatever's
/// underneath it (the real menu bar, other windows, the desktop).
private final class ClickThroughHostingView<Content: View>: NSHostingView<Content> {
    var isPointInteractive: ((NSPoint) -> Bool)?

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let isPointInteractive else { return super.hitTest(point) }
        let windowPoint = convert(point, to: nil)
        guard let screenPoint = window?.convertPoint(toScreen: windowPoint) else {
            return super.hitTest(point)
        }
        return isPointInteractive(screenPoint) ? super.hitTest(point) : nil
    }
}

@MainActor
final class IslandWindowController {
    private let window: NSPanel
    // The window is one fixed size for its whole lifetime — see setExpanded's
    // comment for why. +20 gives slack for the shape's shadow/stroke to bleed
    // past the exact content frame without being clipped.
    private var windowSize: NSSize {
        let expanded = IslandMetrics.expanded(oneSided: oneSided)
        return NSSize(width: expanded.width + 20, height: expanded.height + 20)
    }
    /// Visible collapsed island (the notch-wrapping content) — the hover/click hit area.
    private var collapsedContent: NSSize { IslandMetrics.compact(oneSided: oneSided) }
    /// Codex disabled → Claude-only island left of the notch (see IslandMetrics).
    private var oneSided = false
    private var settingsObserver: AnyCancellable?
    private var collapseWorkItem: DispatchWorkItem?
    private var trackingTimer: Timer?
    private var isExpanded = false

    init(store: AgentStore) {
        let content = IslandRootView()
            .environmentObject(store)

        window = NSPanel(
            contentRect: NSRect(origin: .zero, size: .zero),
            styleMask: [.nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let hostingView = ClickThroughHostingView(rootView: content)
        hostingView.isPointInteractive = { [weak self] screenPoint in
            guard let self else { return true }
            return self.isExpanded || self.isOverCollapsedIsland(screenPoint)
        }
        window.contentView = hostingView
        window.isFloatingPanel = true
        window.level = .statusBar
        window.animationBehavior = .none
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = false
        window.backgroundColor = .clear
        window.isOpaque = false
        // The window's own shadow is cast from its rectangular frame, not the
        // clipped NotchShape — that mismatch is what produced the "glass" halo
        // around the collapsed pill. SwiftUI already draws a shape-accurate
        // shadow (see IslandRootView), so the window-level one is disabled.
        window.hasShadow = false
        window.acceptsMouseMovedEvents = true
        startHoverPolling()
        observeScreenChanges()
        // @Published emits the current value on subscribe, so this also sets the initial state.
        settingsObserver = store.$settings
            .map { !$0.codexEnabled }
            .removeDuplicates()
            .sink { [weak self] oneSided in
                MainActor.assumeIsolated {
                    self?.oneSided = oneSided
                    self?.reposition()
                }
            }
    }

    func show() {
        reposition()
        window.orderFrontRegardless()
    }

    func resetPosition() {
        reposition()
        window.orderFrontRegardless()
    }

    /// Connecting/disconnecting an external display doesn't change *which*
    /// screen has the notch, but it does change that screen's absolute frame in
    /// the global coordinate space (macOS renumbers/shifts displays when the
    /// arrangement changes) — the position computed once at launch goes stale,
    /// and the island ends up wherever that old frame used to be.
    private func observeScreenChanges() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.reposition()
            }
        }
    }

    /// The window never resizes after this. Resizing it live on hover meant two
    /// independent, unsynchronized animation systems were both driving the visual
    /// size at once — AppKit's window-frame animation and SwiftUI's own frame/shape
    /// animation — so at almost any instant mid-transition they could disagree, and
    /// since the window is transparent, bare desktop showed through that gap. Now
    /// the window is always the expanded size; only SwiftUI's `.frame()` +
    /// `.clipShape()` + `.animation()` (see IslandRootView) ever changes visually,
    /// so there is only one clock and nothing to fall out of sync with.
    func setExpanded(_ expanded: Bool) {
        guard isExpanded != expanded else { return }
        isExpanded = expanded
        NotificationCenter.default.post(name: .agentIslandExpansionChanged, object: expanded)
        if !expanded {
            cancelPendingCollapse()
        }
    }

    private func reposition() {
        guard let screen = NSScreen.island else { return }
        let frame = screen.frame
        let size = windowSize
        let x = screen.notchMidX + IslandMetrics.centerOffset(oneSided: oneSided) - size.width / 2
        let y = frame.maxY - size.height           // flush to the top edge
        window.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
    }

    private func startHoverPolling() {
        // Single lightweight poll drives hover — no per-event monitors (which flooded
        // the main queue with a Task per mouse move).
        trackingTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateHoverState(mouseLocation: NSEvent.mouseLocation)
            }
        }
    }

    /// The visible collapsed island rect, flush at the top of the notch screen.
    private func collapsedHitFrame() -> NSRect {
        guard let screen = NSScreen.island else { return .zero }
        let f = screen.frame
        return NSRect(
            x: screen.notchMidX + IslandMetrics.centerOffset(oneSided: oneSided) - collapsedContent.width / 2,
            y: f.maxY - collapsedContent.height,
            width: collapsedContent.width,
            height: collapsedContent.height
        )
    }

    /// Over the collapsed island, with a small forgiveness margin: what answers
    /// hover and clicks while collapsed.
    private func isOverCollapsedIsland(_ point: NSPoint) -> Bool {
        collapsedHitFrame().insetBy(dx: -6, dy: -3).contains(point) && !isPastNotchInTopStrip(point)
    }

    /// One-sided, the island only owns the top strip left of the notch. The
    /// notch and the strip right of it neither open it nor keep it open, so an
    /// island on the right (another app's) never stays expanded together with
    /// this one, and moving across the notch opens neither.
    private func isPastNotchInTopStrip(_ point: NSPoint) -> Bool {
        guard oneSided, let screen = NSScreen.island else { return false }
        let notch = screen.islandNotchSize
        return point.x >= screen.notchMidX - notch.width / 2 && point.y >= screen.frame.maxY - notch.height - 3
    }

    private func updateHoverState(mouseLocation: NSPoint) {
        if !isExpanded {
            // Expand only when the pointer is actually over the island.
            if isOverCollapsedIsland(mouseLocation) {
                cancelPendingCollapse()
                setExpanded(true)
            }
            return
        }

        // Stay open while the pointer is over the expanded panel; collapse on leave.
        if window.frame.insetBy(dx: -6, dy: -6).contains(mouseLocation) && !isPastNotchInTopStrip(mouseLocation) {
            cancelPendingCollapse()
        } else {
            scheduleCollapse()
        }
    }

    private func cancelPendingCollapse() {
        collapseWorkItem?.cancel()
        collapseWorkItem = nil
    }

    private func scheduleCollapse() {
        guard collapseWorkItem == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                self?.collapseWorkItem = nil
                self?.setExpanded(false)
            }
        }
        collapseWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: item)
    }
}

extension Notification.Name {
    static let agentIslandExpansionChanged = Notification.Name("agentIslandExpansionChanged")
    static let agentIslandOpenSettings = Notification.Name("agentIslandOpenSettings")
    static let agentIslandResetPosition = Notification.Name("agentIslandResetPosition")
}
