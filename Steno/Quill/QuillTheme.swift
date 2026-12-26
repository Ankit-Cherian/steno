import AppKit
import StenoKit
import SwiftUI

/// The colour roles of the Steno 1.1 design for one scheme, color and contrast setting.
struct QuillPalette: Sendable, Equatable {
    /// Window background.
    var ground: QuillColor
    /// The page.
    var paper: QuillColor
    /// Fields and tracks.
    var well: QuillColor
    /// Primary text.
    var ink: QuillColor
    /// Secondary text and bars.
    var ink2: QuillColor
    /// Margin and captions.
    var ink3: QuillColor
    /// Line numbers.
    var numbers: QuillColor
    /// Hairlines between rows and around groups.
    var rule: QuillColor
    /// Borders of buttons, fields and keycaps.
    var controlBorder: QuillColor
    /// The chosen color: primary buttons, selection, links.
    var accent: QuillColor
    /// Text and icons on an accent fill.
    var onAccent: QuillColor
    /// A faint accent tint for focus halos and hover.
    var accentWash: QuillColor
    /// The double rule beside line numbers.
    var margin: QuillColor
    /// Reserved for Steno at work: overlay, recording plate, What happened.
    var working: QuillColor
    /// Status only: done.
    var ok: QuillColor
    /// Status only: needs attention.
    var caution: QuillColor
    /// Insights chart.
    var chart: QuillColor
    /// Off track of switches.
    var track: QuillColor
}

/// The tokens the shared components read with `@Environment(\.quillTheme)`. `GroveTheme` makes
/// them, and `.groveTheme(color:)` installs both.
struct QuillTheme: Sendable, Equatable {
    let scheme: ColorScheme
    let increaseContrast: Bool
    let palette: QuillPalette

    var ground: Color { palette.ground.color }
    var paper: Color { palette.paper.color }
    var well: Color { palette.well.color }
    var ink: Color { palette.ink.color }
    var ink2: Color { palette.ink2.color }
    var ink3: Color { palette.ink3.color }
    var numbers: Color { palette.numbers.color }
    var rule: Color { palette.rule.color }
    var controlBorder: Color { palette.controlBorder.color }
    var accent: Color { palette.accent.color }
    var onAccent: Color { palette.onAccent.color }
    var accentWash: Color { palette.accentWash.color }
    var margin: Color { palette.margin.color }
    var working: Color { palette.working.color }
    var ok: Color { palette.ok.color }
    var caution: Color { palette.caution.color }
    var chart: Color { palette.chart.color }
    var track: Color { palette.track.color }
}

extension QuillColor {
    var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }

    var nsColor: NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }
}

extension EnvironmentValues {
    @Entry var quillTheme: QuillTheme = GroveTheme.resolve(scheme: .light, increaseContrast: false).quillTheme
}
