#if os(macOS)
import CoreGraphics
import Foundation

/// How large someone made the overlay while it shows live words. It is never larger than its usual
/// size, and smaller only means fewer words at once: the text keeps its size.
public struct OverlaySize: Codable, Sendable, Equatable {
    /// 1 is the usual width and 0 the narrowest that holds words.
    public var width: Double
    /// Folded to the form without words. `width` is what it opens to.
    public var isMini: Bool

    public init(width: Double = 1, isMini: Bool = false) {
        self.width = width
        self.isMini = isMini
    }

    /// A width outside 0 to 1 was never written by Steno, so the size can't be read.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let width = try container.decode(Double.self, forKey: .width)
        guard (0...1).contains(width) else {
            throw DecodingError.dataCorruptedError(forKey: .width, in: container, debugDescription: "not a share of the width")
        }
        self.init(width: width, isMini: try container.decode(Bool.self, forKey: .isMini))
    }

    /// The lines of words a pool this wide holds: six at the usual width, down to three.
    var mostLines: Int {
        OverlayMetrics.fewestLines + Int((width * Double(OverlayMetrics.mostLines - OverlayMetrics.fewestLines)).rounded())
    }

    // MARK: In steps, for VoiceOver

    private static let steps = [0, 1.0 / 3, 2.0 / 3, 1]

    var smaller: OverlaySize? {
        if isMini { return nil }
        return Self.steps.last { $0 < width - 0.01 }.map { OverlaySize(width: $0) } ?? OverlaySize(width: width, isMini: true)
    }

    var larger: OverlaySize? {
        if isMini { return OverlaySize(width: width) }
        return Self.steps.first { $0 > width + 0.01 }.map { OverlaySize(width: $0) }
    }
}

/// A side edge of the pool being pulled. The other edge stays still.
struct OverlayPull: Equatable {
    enum Edge { case left, right }

    let edge: Edge
    /// Where the pointer took hold, across the screen.
    let pointer: CGFloat
    /// The pool's width then.
    let start: CGFloat
    /// Where the other edge stands, across the screen.
    let still: CGFloat
    /// The size it had, which it opens to again when the pull folds it.
    let began: OverlaySize

    /// The size with the edge under a pointer at `x`. Between the narrowest that holds words and the
    /// mini form there is nothing, so the pool goes to whichever is nearer, with a little give so it
    /// can't flutter between them.
    /// - Parameters:
    ///   - now: the size it has.
    ///   - longest: the widest the pool can be before the edge leaves the screen.
    func size(at x: CGFloat, from now: OverlaySize, longest: CGFloat, metrics m: OverlayMetrics) -> OverlaySize {
        let wanted = min(longest, start + (edge == .left ? pointer - x : x - pointer))
        let narrowest = m.poolWidth(OverlaySize(width: 0)), full = m.poolWidth(OverlaySize())
        let middle = (m.miniWidth + narrowest) / 2, give: CGFloat = 8
        if wanted < (now.isMini ? middle + give : middle - give) { return OverlaySize(width: began.width, isMini: true) }
        return OverlaySize(width: Double(min(1, max(0, (wanted - narrowest) / (full - narrowest)))))
    }
}

extension OverlayMetrics {
    /// About 26 letters a line at any text size.
    var narrowestWordsWidth: CGFloat { (200 * textScale).rounded() }
    /// The pool without words.
    var miniWidth: CGFloat { 4 * poolHeight }

    func wordsWidth(_ size: OverlaySize) -> CGFloat {
        (narrowestWordsWidth + CGFloat(size.width) * (wordsWidth - narrowestWordsWidth)).rounded()
    }

    func poolWidth(_ size: OverlaySize) -> CGFloat { wordsWidth(size) + 2 * wordsInset.x }
}
#endif
