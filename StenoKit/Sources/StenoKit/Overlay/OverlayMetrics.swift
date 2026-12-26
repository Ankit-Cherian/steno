#if os(macOS)
import AppKit

struct OverlayAccessibilityPreferences: Equatable {
    var reduceMotion = false
    var reduceTransparency = false
    var increaseContrast = false
    var preferredBodyPointSize = OverlayMetrics.baselineBodyPointSize

    @MainActor static var current: OverlayAccessibilityPreferences {
        let workspace = NSWorkspace.shared
        return OverlayAccessibilityPreferences(
            reduceMotion: workspace.accessibilityDisplayShouldReduceMotion,
            reduceTransparency: workspace.accessibilityDisplayShouldReduceTransparency,
            increaseContrast: workspace.accessibilityDisplayShouldIncreaseContrast,
            preferredBodyPointSize: NSFont.preferredFont(forTextStyle: .body, options: [:]).pointSize
        )
    }
}

/// The overlay's sizes. Text follows the preferred body size; shapes grow a little slower, so
/// large text doesn't double the overlay.
struct OverlayMetrics: Equatable {
    static let baselineBodyPointSize: CGFloat = 13

    var textScale: CGFloat
    var shapeScale: CGFloat

    init(preferredBodyPointSize: CGFloat = baselineBodyPointSize) {
        textScale = max(1, preferredBodyPointSize / Self.baselineBodyPointSize)
        shapeScale = 1 + 0.8 * (textScale - 1)
    }

    private func shape(_ value: CGFloat) -> CGFloat { (value * shapeScale).rounded() }

    // The pool.
    var featherSize: CGFloat { shape(48) }
    /// From the pool's surface up to the tip of the feather.
    var featherRise: CGFloat { shape(39) }
    /// Where the nib stands, from the pool's top left corner.
    var nib: CGPoint { CGPoint(x: shape(17), y: shape(5)) }
    /// The pool without words, the drops beside it and the gathered drop.
    var poolHeight: CGFloat { shape(28) }
    /// The round part of the gathered drop, and how far its tip rises above that.
    var gatheredSize: CGFloat { shape(32) }
    var gatheredTip: CGFloat { shape(9) }
    var cornerRadius: CGFloat { shape(15) }
    var dropGap: CGFloat { shape(6) }
    /// How far in from a side edge of the pool a pull can start: less than the room beside the words.
    var edgeReach: CGFloat { shape(10) }
    /// The button that folds the pool.
    var foldSize: CGFloat { shape(24) }

    // Messages.
    var messageHeight: CGFloat { shape(38) }
    var messageInset: CGFloat { shape(18) }
    var messageGap: CGFloat { shape(12) }
    var actionHeight: CGFloat { shape(24) }

    // Live words.
    var wordsWidth: CGFloat { shape(424) }
    var wordsInset: CGPoint { CGPoint(x: shape(19), y: shape(9)) }
    var wordsLineHeight: CGFloat { (21 * textScale).rounded() }
    static let mostLines = 6
    static let fewestLines = 3

    // Type: the system face throughout.
    var wordsFont: NSFont { .systemFont(ofSize: 14.5 * textScale, weight: .medium) }
    var labelFont: NSFont { .monospacedDigitSystemFont(ofSize: 13.5 * textScale, weight: .semibold) }
    var messageFont: NSFont { .systemFont(ofSize: 13.5 * textScale, weight: .medium) }
    var detailFont: NSFont { .systemFont(ofSize: 13.5 * textScale, weight: .regular) }
    var actionFont: NSFont { .systemFont(ofSize: 13 * textScale, weight: .semibold) }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}
#endif
