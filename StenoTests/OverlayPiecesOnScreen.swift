import AppKit
import Testing
@testable import StenoKit

/// The overlay's window has transparent room to grow either way, which can reach past the screen.
/// What anyone can see or press must not.
extension WaveformOverlayPresenter {
    /// A place in each corner, as near to it as the overlay goes.
    static let cornerPlaces = [("top left", 0.0, false), ("top right", 1, false), ("bottom left", 0, true), ("bottom right", 1, true)]
        .map { (name: $0.0, place: OverlayPlace(across: $0.1, inward: 0, isLow: $0.2)) }

    /// Everything drawn, on screen: the pool or message, the feather, the time, every button and Back to live.
    func visiblePieces() -> [(name: String, frame: CGRect)] {
        let layout = hostedEvidenceLayout(), panel = hostedEvidenceWindowFrame() ?? .zero
        var pieces = [("pool", layout.pool)] + layout.frames.map { ("\($0.key)", $0.value) }
        if let back = layout.backToLive { pieces.append(("Back to live", back)) }
        if let fold = layout.fold { pieces.append(("Minimize", fold)) }
        if hostedEvidenceContent()?.showsFeather == true {
            // The drawn feather ends at 80% of its box across and 92% up.
            let size = view.look.metrics.featherSize
            pieces.append(("feather", CGRect(x: layout.nib.x, y: layout.nib.y - size * 0.92, width: size * 0.8, height: size * 0.92)))
        }
        return pieces.map { ($0.0, $0.1.offsetBy(dx: panel.minX, dy: panel.maxY - $0.1.maxY - $0.1.minY)) }
    }
}

/// Checks every piece where the overlay is now and at a saved place in each corner, then puts it back.
@MainActor
func expectPiecesOnScreen(_ presenter: WaveformOverlayPresenter, _ display: OverlayDisplayDescriptor, _ label: String, sourceLocation: SourceLocation = #_sourceLocation) {
    // Below the menu bar and the camera, above the Dock.
    let clear = CGRect(x: display.visibleFrame.minX, y: display.visibleFrame.minY, width: display.visibleFrame.width,
                       height: display.clearTop - display.visibleFrame.minY)
    func check(_ place: String) {
        let window = presenter.hostedEvidenceWindowFrame() ?? .zero
        for piece in presenter.visiblePieces() {
            #expect(clear.contains(piece.frame), "\(label), \(place): \(piece.name) at \(piece.frame) is not in \(clear)", sourceLocation: sourceLocation)
            #expect(window.contains(piece.frame), "\(label), \(place): \(piece.name) at \(piece.frame) is cut off by the window \(window)", sourceLocation: sourceLocation)
        }
        // macOS can show a window that crosses displays only on the one that has most of it, so no
        // display on any side may have more of it than its own.
        let own = window.intersection(display.frame), size = window.size
        let left: CGFloat = max(0, display.frame.minX - window.minX), right: CGFloat = max(0, window.maxX - display.frame.maxX)
        let below: CGFloat = max(0, display.frame.minY - window.minY), above: CGFloat = max(0, window.maxY - display.frame.maxY)
        let most: CGFloat = max(max(left, right) * size.height, max(below, above) * size.width)
        #expect(own.width * own.height > most, "\(label), \(place): a display beside it can have most of \(window)", sourceLocation: sourceLocation)
    }
    let before = presenter.arrangement.places
    check("as shown")
    for corner in WaveformOverlayPresenter.cornerPlaces {
        presenter.arrangement.places = [display.key: corner.place]
        check(corner.name)
    }
    presenter.arrangement.places = before
}
