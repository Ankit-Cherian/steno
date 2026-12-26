#if os(macOS)
import Foundation

/// What someone chose about the overlay by moving and pulling it. Kept for later dictations.
public struct OverlayArrangement: Sendable, Equatable {
    /// Where it is, by display. One without a place has the overlay at the top centre.
    public var places: [String: OverlayPlace]
    /// How large it is while it holds words, on every display.
    public var size: OverlaySize
    /// The display it was last dragged over to. Nil until then: it goes where the front app is.
    public var display: String?

    public init(places: [String: OverlayPlace] = [:], size: OverlaySize = OverlaySize(), display: String? = nil) {
        self.places = places
        self.size = size
        self.display = display
    }
}
#endif
