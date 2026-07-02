import AppKit
import SwiftUI

@main
struct AgentIslandApp: App {
    @StateObject private var store = AgentStore()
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
        // Hand the shared store to the delegate now — there's no MenuBarExtra
        // .onAppear to do this handoff anymore, so it must happen here.
        appDelegate.store = store
    }

    var body: some Scene {
        // No menu bar item — the island itself is the whole UI. Settings/Quit
        // live in a right-click menu on the island (see IslandRootView).
        Settings {
            SettingsView()
                .environmentObject(store)
                .frame(width: 520)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var store: AgentStore?
    private var islandController: IslandWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        showIsland()
    }

    func showIsland() {
        if islandController == nil {
            islandController = IslandWindowController(store: store)
        }
        islandController?.show()
    }
}

@MainActor
final class IslandWindowController {
    private let window: NSPanel
    // Window sizes derive from the notch metrics (+ margin for the bottom curve/shadow).
    private var collapsedSize: NSSize { NSSize(width: IslandMetrics.compact.width, height: IslandMetrics.compact.height + 8) }
    private var expandedSize: NSSize { NSSize(width: IslandMetrics.expanded.width + 20, height: IslandMetrics.expanded.height + 20) }
    /// Visible collapsed island (the notch-wrapping content) — the hover hit area.
    private var collapsedContent: NSSize { IslandMetrics.compact }
    private var collapseWorkItem: DispatchWorkItem?
    private var trackingTimer: Timer?
    private var isExpanded = false

    init(store: AgentStore?) {
        let content = IslandRootView()
            .environmentObject(store ?? AgentStore())

        let initialSize = NSSize(width: IslandMetrics.compact.width, height: IslandMetrics.compact.height + 8)
        window = NSPanel(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentView = NSHostingView(rootView: content)
        window.isFloatingPanel = true
        window.level = .statusBar
        window.animationBehavior = .none
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.backgroundColor = .clear
        window.isOpaque = false
        // The window's own shadow is cast from its rectangular frame, not the
        // clipped NotchShape — that mismatch is what produced the "glass" halo
        // around the collapsed pill. SwiftUI already draws a shape-accurate
        // shadow (see IslandRootView), so the window-level one is disabled.
        window.hasShadow = false
        window.acceptsMouseMovedEvents = true
        startHoverPolling()
    }

    func show() {
        positionNearTop()
        window.orderFrontRegardless()
    }

    func setExpanded(_ expanded: Bool) {
        guard isExpanded != expanded else { return }
        isExpanded = expanded
        NotificationCenter.default.post(name: .agentIslandExpansionChanged, object: expanded)
        if !expanded {
            cancelPendingCollapse()
        }
        let size = expanded ? expandedSize : collapsedSize
        guard let screen = NSScreen.island else { return }
        let frame = screen.frame
        let x = frame.midX - size.width / 2
        let y = frame.maxY - size.height           // flush to the top edge
        let nextFrame = NSRect(x: x, y: y, width: size.width, height: size.height)
        window.animator().setFrame(nextFrame, display: true)
    }

    private func positionNearTop() {
        guard let screen = NSScreen.island else { return }
        let frame = screen.frame
        let size = collapsedSize
        let x = frame.midX - size.width / 2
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
            x: f.midX - collapsedContent.width / 2,
            y: f.maxY - collapsedContent.height,
            width: collapsedContent.width,
            height: collapsedContent.height
        )
    }

    private func updateHoverState(mouseLocation: NSPoint) {
        if !isExpanded {
            // Expand only when the pointer is actually over the island (small forgiveness margin).
            if collapsedHitFrame().insetBy(dx: -6, dy: -3).contains(mouseLocation) {
                cancelPendingCollapse()
                setExpanded(true)
            }
            return
        }

        // Stay open while the pointer is over the expanded panel; collapse on leave.
        if window.frame.insetBy(dx: -6, dy: -6).contains(mouseLocation) {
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
}
