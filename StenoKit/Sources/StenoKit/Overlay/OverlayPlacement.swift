#if os(macOS)
import AppKit

/// What the placement needs to know about one display. Read fresh at every decision; never kept.
struct OverlayDisplayDescriptor: Equatable {
    var id: UInt32
    var frame: CGRect
    var visibleFrame: CGRect
    /// The strip beside and behind the camera; zero on a display without one.
    var safeAreaTop: CGFloat
    /// The display's own identifier, which stays the same when it is unplugged and comes back.
    var uuid = ""

    /// What a place on this display is kept under.
    var key: String { uuid.isEmpty ? "display-\(id)" : uuid }

    /// The highest point the overlay may use: below the menu bar and below the camera, whichever
    /// is lower. With the menu bar hidden, the visible frame alone reaches up behind the camera.
    var clearTop: CGFloat { min(visibleFrame.maxY, frame.maxY - safeAreaTop) }

    static let fallback = OverlayDisplayDescriptor(
        id: 0, frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
        visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875), safeAreaTop: 0
    )

    @MainActor static var current: [OverlayDisplayDescriptor] {
        NSScreen.screens.map { screen in
            let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
            let uuid = CGDisplayCreateUUIDFromDisplayID(id).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String }
            return OverlayDisplayDescriptor(
                id: id, frame: screen.frame, visibleFrame: screen.visibleFrame, safeAreaTop: screen.safeAreaInsets.top, uuid: uuid ?? ""
            )
        }
    }
}

enum OverlayPlacementPolicy {
    /// How far past the edge of the overlay's display the pointer goes before a drag takes the
    /// overlay along. The same on the way back, so a hand resting on a shared edge moves nothing.
    static let crossing: CGFloat = 8

    /// The display the overlay goes on: the one it was dragged to while that is connected, the one
    /// under `targetPoint`, then the first.
    static func resolve(displays: [OverlayDisplayDescriptor], chosen: String? = nil, targetPoint: CGPoint?) -> OverlayDisplayDescriptor? {
        displays.first { $0.key == chosen } ?? targetPoint.flatMap { display(under: $0, in: displays) } ?? displays.first
    }

    /// The display a drag goes on to with the pointer at `point`. Nil while it stays where it is.
    static func crossed(from display: OverlayDisplayDescriptor, to point: CGPoint, displays: () -> [OverlayDisplayDescriptor]) -> OverlayDisplayDescriptor? {
        guard !display.frame.insetBy(dx: -crossing, dy: -crossing).contains(point),
              let next = Self.display(under: point, in: displays()), next.key != display.key else { return nil }
        return next
    }

    /// The display under `point`. A display's top pixel row reports y == `frame.maxY`, which
    /// `CGRect.contains` leaves out, and in a stacked pair it is also the upper display's minY.
    /// A display whose top row the point sits on therefore wins, so the shared edge belongs to
    /// the lower display.
    private static func display(under point: CGPoint, in displays: [OverlayDisplayDescriptor]) -> OverlayDisplayDescriptor? {
        displays.first { $0.frame.minX <= point.x && point.x < $0.frame.maxX && point.y == $0.frame.maxY }
            ?? displays.first { $0.frame.contains(point) }
    }
}
#endif
