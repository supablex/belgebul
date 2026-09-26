import AppKit

/// The search window remains available above other applications and across
/// Spaces/full-screen apps while the application itself stays in the
/// background.
@MainActor final class FloatingSearchPanel: NSPanel {
    private static let preferredSize = NSSize(width: 1320, height: 820)
    private static let minimumSize = NSSize(width: 1080, height: 680)

    init(content: NSView) {
        super.init(
            contentRect: NSRect(origin: .zero, size: Self.preferredSize),
            styleMask: [
                .titled, .closable, .miniaturizable, .resizable,
                .nonactivatingPanel
            ],
            backing: .buffered,
            defer: false
        )

        contentView = content
        title = "BelgeBul"
        isFloatingPanel = true
        level = .statusBar
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .canJoinAllApplications]
        let restored = setFrameUsingName("BelgeBul.FloatingSearchPanel")
        setFrameAutosaveName("BelgeBul.FloatingSearchPanel")
        centerOnPointerDisplayIfNeeded(force: !restored)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Shows the panel without activating the app or switching away from the
    /// user's current full-screen application/Space.
    func showForSearch() {
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        if isMiniaturized { deminiaturize(nil) }
        centerOnPointerDisplayIfNeeded(force: false)
        orderFrontRegardless()
        makeKeyAndOrderFront(nil)
    }

    /// A panel close button hides the window but the owner keeps it alive for
    /// the next Option+S invocation.
    override func performClose(_ sender: Any?) {
        orderOut(sender)
    }

    private func centerOnPointerDisplayIfNeeded(force: Bool) {
        let mouse = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let screen = targetScreen else { return }

        let visible = screen.visibleFrame
        minSize = NSSize(width: min(Self.minimumSize.width, visible.width), height: min(Self.minimumSize.height, visible.height))
        let width = min(max(frame.width, Self.minimumSize.width), visible.width)
        let height = min(max(frame.height, Self.minimumSize.height), visible.height)
        let currentScreen = self.screen
        let shouldCenter = force || currentScreen !== screen || !visible.intersects(frame)
        let origin = shouldCenter
            ? NSPoint(x: visible.midX - width / 2, y: visible.midY - height / 2)
            : NSPoint(x: min(max(frame.minX, visible.minX), visible.maxX - width),
                      y: min(max(frame.minY, visible.minY), visible.maxY - height))
        setFrame(NSRect(origin: origin, size: NSSize(width: width, height: height)), display: false)
    }
}
