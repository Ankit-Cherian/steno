import StenoKit
import SwiftUI

/// The Grove palette for one color, scheme and contrast setting. Everything that follows the
/// chosen color comes from its `StenoPalette`; the grounds are neutral, and success, caution and
/// errors look the same in every color.
struct GroveTheme: Sendable, Equatable {
    let color: StenoColor
    let scheme: ColorScheme
    let increaseContrast: Bool

    // Working surfaces
    let ground: QuillColor
    let surface: QuillColor
    let raised: QuillColor
    let well: QuillColor
    let selection: QuillColor
    // Secondary text stays at 7:1 even on a selected or pressed row.
    let ink: QuillColor
    let ink2: QuillColor
    let ink3: QuillColor
    // Colour roles
    let accent: QuillColor
    let onAccent: QuillColor
    let ok: QuillColor
    let caution: QuillColor
    let error: QuillColor
    /// Outline of a raised card.
    let ring: QuillColor

    // The chosen color's glass and what sits on it
    let forestTop: QuillColor
    let forestMid: QuillColor
    let forestBottom: QuillColor
    let cream: QuillColor
    let subtext: QuillColor
    /// What is live or can be pressed on the glass.
    let mint: QuillColor
    let warning = QuillColor(hex: 0xF0C77E)
    /// Text on a cream button on forest glass.
    let onCream: QuillColor
    /// The menu bar panel's fill, top to bottom. It is the same in light and dark.
    let panelTop: QuillColor
    let panelMid: QuillColor
    let panelBottom: QuillColor
    /// Text on the menu bar panel's cream Dictate and Stop button.
    let onPanelCream: QuillColor
    /// The quieter bars of a chart.
    let moss: QuillColor
    /// The tint of shadows under raised surfaces: a near-black in the color's hue.
    let shadowTint: QuillColor
    /// The voice quill's barbs on glass.
    let barbLow: QuillColor
    let barbHigh: QuillColor

    // Neutral grounds: white in light, near-black in dark. The color is for controls and for live
    // voice (the glass); it never tints the window.
    static func resolve(color: StenoColor = .forest, scheme: ColorScheme, increaseContrast increased: Bool) -> GroveTheme {
        let palette = color.palette
        let isDark = scheme == .dark
        func pick(_ light: UInt32, _ dark: UInt32) -> QuillColor { QuillColor(hex: isDark ? dark : light) }
        func pick(_ light: (UInt32, strong: UInt32), _ dark: (UInt32, strong: UInt32)) -> QuillColor {
            increased ? pick(light.strong, dark.strong) : pick(light.0, dark.0)
        }
        return GroveTheme(
            color: color, scheme: isDark ? .dark : .light, increaseContrast: increased,
            ground: pick(0xFFFFFF, 0x1A1B1B), surface: pick(0xFFFFFF, 0x1A1B1B), raised: pick(0xF6F7F6, 0x232524),
            well: pick(0xF3F4F3, 0x222423), selection: pick(palette.selection, palette.selectionDark),
            ink: pick((0x1C1E1D, strong: 0x050606), (0xECEEED, strong: 0xFAFBFA)),
            ink2: pick((0x3C423F, strong: 0x2B302E), (0xD1D7D4, strong: 0xEEF1F0)),
            ink3: pick((0x494E4B, strong: 0x383F3B), (0xBEC4C1, strong: 0xE0E5E2)),
            accent: pick(palette.accent, palette.accentDark), onAccent: pick(0xFFFFFF, palette.onAccentDark),
            ok: pick(0x2A6B49, 0x6DC08F), caution: pick((0x9A5B06, strong: 0x6B4208), (0xE2A549, strong: 0xE2A549)),
            error: pick(0xA8322A, 0xF09A8E),
            ring: pick((0xE4E6E5, strong: 0x8A8F8C), (0x2E302F, strong: 0x6A6F6C)),
            forestTop: QuillColor(hex: palette.glassTop), forestMid: QuillColor(hex: palette.glassMid),
            forestBottom: pick(palette.glassLow, palette.glassLowDark),
            cream: QuillColor(hex: palette.cream),
            subtext: QuillColor(hex: increased ? palette.subtextStrong : palette.subtext),
            mint: QuillColor(hex: palette.live), onCream: QuillColor(hex: palette.onCream),
            panelTop: QuillColor(hex: palette.panelTop), panelMid: QuillColor(hex: palette.panelMid),
            panelBottom: QuillColor(hex: palette.panelLow), onPanelCream: QuillColor(hex: palette.onPanelCream),
            moss: QuillColor(hex: palette.moss), shadowTint: QuillColor(hex: palette.shadow),
            barbLow: QuillColor(hex: palette.barbLow), barbHigh: QuillColor(hex: palette.barbHigh)
        )
    }

    var isDark: Bool { scheme == .dark }

    // MARK: SwiftUI colours

    var groundColor: Color { ground.color }
    var raisedColor: Color { raised.color }
    var wellColor: Color { well.color }
    var inkColor: Color { ink.color }
    var ink2Color: Color { ink2.color }
    var ink3Color: Color { ink3.color }
    var accentColor: Color { accent.color }
    var onAccentColor: Color { onAccent.color }
    var okColor: Color { ok.color }
    var cautionColor: Color { caution.color }
    var errorColor: Color { error.color }
    var ringColor: Color { ring.color }
    var creamColor: Color { cream.color }
    var subtextColor: Color { subtext.color }
    var mintColor: Color { mint.color }
    var warningColor: Color { warning.color }
    var onCreamColor: Color { onCream.color }
    var onPanelCreamColor: Color { onPanelCream.color }
    var shadowTintColor: Color { shadowTint.color }

    /// The ground behind the pages: white in light, a step below the panels in dark. Panels
    /// read as pages by their edge, not by a grey ground.
    var pageGroundColor: Color { isDark ? QuillColor(hex: 0x141515).color : .white }
    /// A page or panel on that ground.
    var panel: QuillColor { isDark ? QuillColor(hex: 0x1D1F1E) : .white }
    var panelColor: Color { panel.color }
    /// The panel's edge: one soft line around the whole panel, never between rows. With Increase
    /// Contrast it is the panel's only boundary on a ground of the same colour, so it reaches 3:1.
    var panelEdge: QuillColor {
        isDark ? QuillColor(hex: 0xFFFFFF).opacity(increaseContrast ? 0.4 : 0.08)
            : QuillColor(hex: 0x000000).opacity(increaseContrast ? 0.45 : 0.1)
    }
    var panelEdgeColor: Color { panelEdge.color }

    /// Shapes a view as a bordered panel on the page ground.
    func panelBackground(cornerRadius: CGFloat = 14) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(panelColor)
            .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(panelEdgeColor, lineWidth: 1))
    }

    /// The forest glass fill, top to bottom.
    var forestGradient: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: forestTop.color, location: 0),
                .init(color: forestMid.color, location: 0.55),
                .init(color: forestBottom.color, location: 1)
            ],
            startPoint: .top, endPoint: .bottom
        )
    }

    /// The menu bar panel's fill: forest, the same in light and dark.
    var panelGradient: LinearGradient {
        LinearGradient(
            colors: [panelTop.color, panelMid.color, panelBottom.color],
            startPoint: .top, endPoint: .bottom
        )
    }

    // Neutral fills for quiet lists and charts. They are black, white or ink at a low opacity,
    // so they sit on the window ground and on the well alike and never pick up the accent.

    /// The selected row of a list, over the panel.
    var rowSelection: QuillColor {
        isDark ? QuillColor.white.opacity(increaseContrast ? 0.16 : 0.08)
            : QuillColor(hex: 0x000000).opacity(increaseContrast ? 0.12 : 0.06)
    }
    var rowSelectionColor: Color { rowSelection.color }

    /// A row of a list while it is pressed, over the panel.
    var rowPressed: QuillColor { ink.opacity(0.08) }

    /// The search field: ink at 5%.
    var quietFieldColor: Color { ink.opacity(increaseContrast ? 0.1 : 0.05).color }

    /// The caution wash behind a "Not inserted" chip.
    var cautionWash: Color { caution.opacity(isDark ? 0.16 : 0.14).color }

    /// The tokens shared Quill components (buttons, the Fix a word form, status words) read
    /// while they sit inside a Grove window. Hairlines are soft: Grove draws no ruled lines.
    var quillTheme: QuillTheme {
        let palette = QuillPalette(
            ground: ground, paper: raised, well: well,
            ink: ink, ink2: ink2, ink3: ink3, numbers: ink3,
            rule: ring.opacity(increaseContrast ? 0.9 : 0.7),
            controlBorder: ink2.opacity(increaseContrast ? 0.8 : 0.5),
            accent: accent, onAccent: onAccent, accentWash: accent.opacity(0.10),
            margin: accent, working: forestMid, ok: ok, caution: caution,
            chart: accent, track: moss
        )
        return QuillTheme(scheme: scheme, increaseContrast: increaseContrast, palette: palette)
    }
}

extension EnvironmentValues {
    @Entry var groveTheme: GroveTheme = .resolve(scheme: .light, increaseContrast: false)
}

/// Installs the Grove tokens, and the matching Quill tokens for shared components, from the
/// effective colour scheme and Increase Contrast.
private struct GroveThemeResolver: ViewModifier {
    let color: StenoColor
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let theme = GroveTheme.resolve(color: color, scheme: colorScheme, increaseContrast: contrast == .increased)
        content
            .environment(\.groveTheme, theme)
            .environment(\.quillTheme, theme.quillTheme)
    }
}

extension View {
    /// Draws everything inside in the chosen color.
    func groveTheme(color: StenoColor) -> some View {
        modifier(GroveThemeResolver(color: color))
    }
}
