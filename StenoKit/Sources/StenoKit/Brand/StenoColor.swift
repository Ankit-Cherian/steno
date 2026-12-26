/// The color the person picked. It changes every surface Steno draws; the app icon stays green.
public enum StenoColor: String, CaseIterable, Codable, Sendable, Identifiable {
    case forest, midnight, plum, garnet, graphite

    public var id: Self { self }
    public var name: String { rawValue.capitalized }

    public var palette: StenoPalette {
        switch self {
        case .forest: .forest
        case .midnight: .midnight
        case .plum: .plum
        case .garnet: .garnet
        case .graphite: .graphite
        }
    }
}

/// Every value that follows the chosen color, as sRGB hex. The five palettes give each role the
/// same luminance, so text that reads on one reads on all of them.
public struct StenoPalette: Equatable, Sendable {
    /// The recording stage, the setup rail and other deep glass, top to bottom.
    public let glassTop: UInt32
    public let glassMid: UInt32
    public let glassLow: UInt32
    public let glassLowDark: UInt32
    /// The menu bar panel, top to bottom.
    public let panelTop: UInt32
    public let panelMid: UInt32
    public let panelLow: UInt32
    /// The overlay's fill, top to bottom.
    public let pillTop: UInt32
    public let pillLow: UInt32
    /// Text on the color.
    public let cream: UInt32
    public let subtext: UInt32
    /// `subtext` with Increase Contrast.
    public let subtextStrong: UInt32
    /// What is live or can be pressed on the color.
    public let live: UInt32
    /// Text on `cream` and `live`.
    public let onCream: UInt32
    /// The same on the menu bar panel.
    public let onPanelCream: UInt32
    /// The voice quill on the color: its barbs, from the lower left to the upper right.
    public let barbLow: UInt32
    public let barbHigh: UInt32
    /// Quiet marks on the color.
    public let moss: UInt32
    /// The shadow under the color.
    public let shadow: UInt32
    /// Buttons, links and selected controls in a window, in light and dark mode.
    public let accent: UInt32
    public let accentDark: UInt32
    public let onAccentDark: UInt32
    /// A selected row, in light and dark mode.
    public let selection: UInt32
    public let selectionDark: UInt32
    /// The five steps of the Insights calendar, in light and dark mode.
    public let heat0: UInt32
    public let heat1: UInt32
    public let heat2: UInt32
    public let heat3: UInt32
    public let heat4: UInt32
    public let heat0Dark: UInt32
    public let heat1Dark: UInt32
    public let heat2Dark: UInt32
    public let heat3Dark: UInt32
    public let heat4Dark: UInt32
    /// An empty day with Increase Contrast, and a day before Steno kept counts.
    public let heatEmptyStrong: UInt32
    public let heatEmptyStrongDark: UInt32
    public let heatNone: UInt32
    public let heatNoneDark: UInt32
}

extension StenoPalette {
    static let forest = StenoPalette(
        glassTop: 0x24513A, glassMid: 0x1B4430, glassLow: 0x163626, glassLowDark: 0x123021,
        panelTop: 0x24503A, panelMid: 0x173A29, panelLow: 0x123021, pillTop: 0x213A2B, pillLow: 0x0F2419,
        cream: 0xEEF6F0, subtext: 0xDCEAE0, subtextStrong: 0xE5F1E9, live: 0x9FDDB4,
        onCream: 0x0E2A1C, onPanelCream: 0x143322, barbLow: 0xCDE4D5, barbHigh: 0xF7FBF8,
        moss: 0x6E9B7C, shadow: 0x05140C, accent: 0x2A6B49, accentDark: 0x6DC08F, onAccentDark: 0x0B1A12,
        selection: 0xE8EFEB, selectionDark: 0x27352E,
        heat0: 0xEEF5F0, heat1: 0xC4E6CF, heat2: 0x8FD0A8, heat3: 0x4FA374, heat4: 0x2A6B49,
        heat0Dark: 0x232826, heat1Dark: 0x1F4A33, heat2Dark: 0x2E6E4A, heat3Dark: 0x4C9E6F, heat4Dark: 0x7FD3A0,
        heatEmptyStrong: 0xD5E6DB, heatEmptyStrongDark: 0x343B37, heatNone: 0xF6F9F7, heatNoneDark: 0x1F2221
    )
    static let midnight = StenoPalette(
        glassTop: 0x314874, glassMid: 0x273C63, glassLow: 0x1F304F, glassLowDark: 0x1B2A47,
        panelTop: 0x314772, panelMid: 0x213355, panelLow: 0x1B2A47, pillTop: 0x263550, pillLow: 0x152035,
        cream: 0xEFF4FE, subtext: 0xDEE7F8, subtextStrong: 0xEFF4FE, live: 0xB6D0FE,
        onCream: 0x16253F, onPanelCream: 0x16253F, barbLow: 0xD5DFF0, barbHigh: 0xF8FAFF,
        moss: 0x7591C5, shadow: 0x091120, accent: 0x3D5E9D, accentDark: 0x85AFFE, onAccentDark: 0x0F1726,
        selection: 0xE9EEF5, selectionDark: 0x2A3241,
        heat0: 0xEFF4FC, heat1: 0xCDDFFE, heat2: 0xA2C3FE, heat3: 0x6592E7, heat4: 0x3D5E9D,
        heat0Dark: 0x24272C, heat1Dark: 0x2B416C, heat2Dark: 0x3F61A1, heat3Dark: 0x618DE1, heat4Dark: 0xA2C3FD,
        heatEmptyStrong: 0xD9E2F2, heatEmptyStrongDark: 0x353A42, heatNone: 0xF6F8FC, heatNoneDark: 0x202124
    )
    static let plum = StenoPalette(
        glassTop: 0x603C62, glassMid: 0x513153, glassLow: 0x412742, glassLowDark: 0x3A223B,
        panelTop: 0x5E3B60, panelMid: 0x452A47, panelLow: 0x3A223B, pillTop: 0x432D44, pillLow: 0x2B1A2C,
        cream: 0xFAF2FA, subtext: 0xF0E2F1, subtextStrong: 0xFAF2FA, live: 0xF6BCF8,
        onCream: 0x331D34, onPanelCream: 0x331D34, barbLow: 0xEED8EE, barbHigh: 0xFDF9FD,
        moss: 0xAD83AF, shadow: 0x190C1A, accent: 0x804C83, accentDark: 0xDE96E2, onAccentDark: 0x1F1320,
        selection: 0xF2EBF2, selectionDark: 0x3A2E3A,
        heat0: 0xF8F1F8, heat1: 0xF4D4F5, heat2: 0xE9AEEC, heat3: 0xC07AC4, heat4: 0x804C83,
        heat0Dark: 0x2A262A, heat1Dark: 0x58355A, heat2Dark: 0x844F87, heat3Dark: 0xBB76BF, heat4Dark: 0xF2A8F6,
        heatEmptyStrong: 0xEDDDED, heatEmptyStrongDark: 0x3E373E, heatNone: 0xFAF7FA, heatNoneDark: 0x232123
    )
    static let garnet = StenoPalette(
        glassTop: 0x6F3745, glassMid: 0x5E2D39, glassLow: 0x4B242D, glassLowDark: 0x441F28,
        panelTop: 0x6D3744, panelMid: 0x512631, panelLow: 0x441F28, pillTop: 0x4D2B32, pillLow: 0x33181E,
        cream: 0xFEF1F3, subtext: 0xF7E1E5, subtextStrong: 0xFEF1F3, live: 0xFEBECB,
        onCream: 0x3C1A22, onPanelCream: 0x3C1A22, barbLow: 0xF1D8DD, barbHigh: 0xFFF8F9,
        moss: 0xC17E8C, shadow: 0x1F0B10, accent: 0x95465A, accentDark: 0xFD8EA7, onAccentDark: 0x251116,
        selection: 0xF5EBED, selectionDark: 0x402D31,
        heat0: 0xFCF1F2, heat1: 0xFFD3DB, heat2: 0xFEABBC, heat3: 0xDD718B, heat4: 0x95465A,
        heat0Dark: 0x2C2526, heat1Dark: 0x67313E, heat2Dark: 0x99485C, heat3Dark: 0xD76D87, heat4Dark: 0xFEABBC,
        heatEmptyStrong: 0xF3DDE0, heatEmptyStrongDark: 0x413739, heatNone: 0xFCF7F8, heatNoneDark: 0x242021
    )
    static let graphite = StenoPalette(
        glassTop: 0x45494D, glassMid: 0x3A3D40, glassLow: 0x2E3033, glassLowDark: 0x282B2D,
        panelTop: 0x45484C, panelMid: 0x313437, panelLow: 0x282B2D, pillTop: 0x333537, pillLow: 0x1E2022,
        cream: 0xF3F4F5, subtext: 0xE5E7E8, subtextStrong: 0xF3F4F5, live: 0xCAD0D6,
        onCream: 0x232527, onPanelCream: 0x232527, barbLow: 0xDCDFE1, barbHigh: 0xFAFAFB,
        moss: 0x8D9196, shadow: 0x101112, accent: 0x5B6065, accentDark: 0xA9B0B7, onAccentDark: 0x161718,
        selection: 0xEDEDEE, selectionDark: 0x313233,
        heat0: 0xF3F3F4, heat1: 0xDBDEE1, heat2: 0xBDC2C8, heat3: 0x8D949B, heat4: 0x5B6065,
        heat0Dark: 0x272727, heat1Dark: 0x3F4246, heat2Dark: 0x5E6368, heat3Dark: 0x898F96, heat4Dark: 0xBBC2CA,
        heatEmptyStrong: 0xE0E2E3, heatEmptyStrongDark: 0x39393A, heatNone: 0xF8F8F9, heatNoneDark: 0x212121
    )
}

/// Colors that mean the same thing whatever color was picked.
public enum StenoStatusColor {
    /// A notice or a problem, top and bottom.
    public static let noticeTop: UInt32 = 0x2A2C2B
    public static let noticeLow: UInt32 = 0x1B1C1B
    /// Text on a notice.
    public static let noticeText: UInt32 = 0xF3F4F3
    /// The caution sign and the last minute's countdown, on the overlay.
    public static let caution: UInt32 = 0xF2C46D
}
