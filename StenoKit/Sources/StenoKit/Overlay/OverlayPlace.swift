#if os(macOS)
import CoreGraphics
import Foundation

/// Where someone put the overlay on one display. Everything is a share of the room there, so the
/// place still holds after the resolution or the Dock changes.
public struct OverlayPlace: Codable, Sendable, Equatable {
    /// How far along the overlay stands of the way it can go: 0 at the left edge, 1 at the right.
    /// A place at an edge stays at that edge whatever the overlay's width.
    public var across: Double
    /// From the top of the screen, or from the bottom when `isLow`, as a share of the height.
    public var inward: Double
    /// In the lower half of the screen the overlay's bottom edge stays still and it grows upward.
    public var isLow: Bool

    public init(across: Double, inward: Double, isLow: Bool) {
        self.across = across
        self.inward = inward
        self.isLow = isLow
    }

    /// A share outside 0 to 1 was never written by Steno, so the place can't be read.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func share(_ key: CodingKeys) throws -> Double {
            let value = try container.decode(Double.self, forKey: key)
            guard (0...1).contains(value) else {
                throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "not a share of the screen")
            }
            return value
        }
        self.init(across: try share(.across), inward: try share(.inward), isLow: try container.decode(Bool.self, forKey: .isLow))
    }
}

/// The part of a display the overlay may cover: clear of the menu bar, the camera and the Dock, and
/// a little in from every edge. In screen coordinates, with y upward.
///
/// A "body" is the pool from the surface of the ink down to its lowest point. The feather stands
/// `rise` above it, and the drops stand to its right.
struct OverlayRoom {
    static let gap = PoolLayout.topGap
    let area: CGRect

    init(_ display: OverlayDisplayDescriptor) {
        let visible = display.visibleFrame
        area = CGRect(x: visible.minX + Self.gap, y: visible.minY + Self.gap,
                      width: visible.width - 2 * Self.gap, height: display.clearTop - visible.minY - 2 * Self.gap)
    }

    /// The body nearest to `body` with every piece on screen. Where not all of it fits, the top left does.
    func clamp(_ body: CGRect, side: PoolLayout.Side, rise: CGFloat) -> CGRect {
        CGRect(x: max(area.minX, min(body.minX, lastLeft(body.width, side))),
               y: min(area.maxY - rise - body.height, max(area.minY, body.minY)), width: body.width, height: body.height)
    }

    /// Where a body of `size` goes for `place`.
    func body(at place: OverlayPlace, size: CGSize, side: PoolLayout.Side, rise: CGFloat) -> CGRect {
        let left = area.minX + place.across * travel(size.width, side)
        let bottom = place.isLow ? area.minY + place.inward * area.height
            : area.maxY - rise - place.inward * area.height - size.height
        let body = CGRect(origin: CGPoint(x: left.rounded(), y: bottom.rounded()), size: size)
        return clamp(body, side: side, rise: rise)
    }

    /// The place that puts a body where `body` is.
    /// - Parameter growsUp: which way it grows already, for one that is only changing size.
    func place(of body: CGRect, side: PoolLayout.Side, rise: CGFloat, growsUp: Bool? = nil) -> OverlayPlace {
        let isLow = growsUp ?? (body.midY < area.midY)
        let inward = isLow ? body.minY - area.minY : area.maxY - rise - body.maxY
        let travel = travel(body.width, side)
        // As far right as it goes is the right edge, though the room kept for drops that join later
        // stops it short of there.
        let across = body.minX >= lastLeft(body.width, side) - 0.5 ? 1 : travel > 0 ? (body.minX - area.minX) / travel : 0
        return OverlayPlace(across: min(1, max(0, across)), inward: min(1, max(0, inward / area.height)), isLow: isLow)
    }

    private func travel(_ width: CGFloat, _ side: PoolLayout.Side) -> CGFloat { max(0, area.width - width - side.start) }
    private func lastLeft(_ width: CGFloat, _ side: PoolLayout.Side) -> CGFloat { (area.maxX - width - side.widest).rounded(.down) }
}
#endif
