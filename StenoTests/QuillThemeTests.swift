import AppKit
import StenoKit
import SwiftUI
import Testing
@testable import Steno

@Suite("Quill design tokens")
struct QuillThemeTests {
    static let themes: [GroveTheme] = StenoColor.allCases.flatMap { color in
        [ColorScheme.light, .dark].flatMap { scheme in
            [false, true].map { GroveTheme.resolve(color: color, scheme: scheme, increaseContrast: $0) }
        }
    }

    @Test("Text reads where shared components use it: page, ground and fields, in every color", arguments: themes)
    func textContrast(theme: GroveTheme) {
        let p = theme.quillTheme.palette
        for background in [p.paper, p.ground, p.well] {
            for text in [p.ink, p.ink2, p.ink3, p.numbers] { #expect(text.contrastRatio(on: background) >= 7) }
            for text in [p.accent, p.ok, p.caution] { #expect(text.contrastRatio(on: background) >= 4.5) }
        }
        #expect(p.onAccent.contrastRatio(on: p.accent) >= 4.5)
        #expect(p.chart.contrastRatio(on: p.paper) >= 5)
        if theme.increaseContrast { #expect(p.controlBorder.contrastRatio(on: p.paper) >= 3) }
    }

    @Test("A view outside a themed window draws the light forest theme")
    func environmentDefault() {
        #expect(EnvironmentValues().quillTheme == GroveTheme.resolve(scheme: .light, increaseContrast: false).quillTheme)
    }
}

@Suite("Quill typography")
struct QuillTypeTests {
    @Test("Roles keep their sizes and weights", arguments: [
        (QuillTypeStyle.display, CGFloat(38), CGFloat(640)), (.title, 26, 640), (.dictation, 17, 400),
        (.body, 13.5, 400), (.label, 13.5, 500), (.mono, 11, 500),
    ])
    func roleMetrics(style: QuillTypeStyle, size: CGFloat, weight: CGFloat) {
        #expect(style.size == size)
        #expect(style.weight == weight)
        #expect(QuillType.nsFont(style).pointSize == size)
    }

    @Test("Mono text is never smaller than 11 pt")
    func monoMinimum() {
        #expect(QuillType.nsFont(.azeretMono, size: 9, weight: 500).pointSize == 11)
        #expect(QuillType.nsFont(.mono, size: 14).pointSize == 14)
    }

    @Test("Missing families fall back to the system fonts at the nearest weight")
    func fallback() {
        let title = QuillType.nsFont(.title)
        let mono = QuillType.nsFont(.mono)
        if QuillType.isAvailable(.archivo) {
            #expect(title.familyName == "Archivo")
        } else {
            #expect(title.familyName == NSFont.systemFont(ofSize: 26).familyName)
        }
        if QuillType.isAvailable(.azeretMono) {
            #expect(mono.familyName == "Azeret Mono")
        } else {
            #expect(mono.familyName == NSFont.monospacedSystemFont(ofSize: 11, weight: .medium).familyName)
            #expect(mono.isFixedPitch)
        }
    }

    @Test("Text size steps scale a 17 pt role", arguments: [
        (DynamicTypeSize.large, CGFloat(17)), (.xLarge, 19), (.xxxLarge, 23), (.accessibility1, 27),
    ])
    func textSizeSteps(size: DynamicTypeSize, dictation: CGFloat) {
        #expect((17 * QuillType.scale(for: size) * 2).rounded() / 2 == dictation)
    }

    @Test("CSS weights map onto the AppKit weight scale")
    func weightMapping() {
        #expect(QuillType.systemWeight(forCSSWeight: 400) == .regular)
        #expect(QuillType.systemWeight(forCSSWeight: 600) == .semibold)
        let display = QuillType.systemWeight(forCSSWeight: 640)
        #expect(display.rawValue > NSFont.Weight.semibold.rawValue)
        #expect(display.rawValue < NSFont.Weight.bold.rawValue)
    }
}

@Suite("Quill components")
struct QuillComponentTests {
    @Test("Status pill words, with problems in caution", arguments: [
        (QuillStatusPillState.ready, "Ready", false), (.listening(elapsedSeconds: 102), "Listening 1:42", false),
        (.transcribing, "Transcribing", false), (.microphoneOff, "Microphone off", true),
        (.copyOnly, "Copy only", true), (.shortcutKeyOff("Option"), "Option key off", true),
        (.shortcutKeyOff("F18"), "F18 key off", true), (.shortcutKeyOff(nil), "Shortcuts off", true),
        (.noSpeechModel, "No speech model", true), (.downloading(percent: 62), "Downloading 62%", false),
    ])
    func pillWords(state: QuillStatusPillState, title: String, isProblem: Bool) {
        #expect(state.title == title)
        #expect(state.isProblem == isProblem)
    }

    @Test("Keycaps read their modifiers aloud", arguments: [
        ("⌘V", "Command V"), ("F18", "F18"), ("⌃⌥V", "Control Option V"),
        ("⌥ Option", "Option"), ("⌘ V", "Command V"),
    ])
    func keycapNames(key: String, spoken: String) {
        #expect(Keycap.spokenName(for: key) == spoken)
    }
}
