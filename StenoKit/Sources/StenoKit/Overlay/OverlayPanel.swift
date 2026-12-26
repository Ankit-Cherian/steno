#if os(macOS)
import AppKit

/// The overlay's windows: never key and never main, so they can't take focus from the app that is
/// receiving the dictation.
final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// The panel's transparent parts may reach past the edge of the screen. Only its pieces have to be on it.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    init(contentView: NSView, size: CGSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        hidesOnDeactivate = false
        isFloatingPanel = true
        backgroundColor = .clear
        // The layers draw the only shadows.
        hasShadow = false
        // `ignoresMouseEvents` stays unset: a click on a transparent part then goes to the window
        // below. Setting it to false makes the panel take every click in its frame.
        becomesKeyOnlyIfNeeded = true
        // The overlay draws its own arrival and leaving. The system's fade on order-out would run
        // after them and hold back the next show.
        animationBehavior = .none
        isReleasedWhenClosed = false
        // Above the menu bar and the status items and below open menus, on every Space and beside
        // full-screen apps, and still in Mission Control.
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        self.contentView = contentView
    }
}
#endif
