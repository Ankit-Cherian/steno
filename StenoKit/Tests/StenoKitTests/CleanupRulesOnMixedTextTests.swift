import Foundation
import Testing
@testable import StenoKit

/// Rules that hold for any dictation, tried on mixes of sentences that each look like something
/// cleanup acts on. One example at a time missed how one sentence changes what happens to the next.
/// To cover a new kind of text, add a sentence here.
@Suite("Cleanup on mixed text")
struct CleanupRulesOnMixedTextTests {
    /// Written the way it should stay in every filler setting.
    static let keep = [
        "I want the kind of car that lasts.", "What sort of plan is this?", "I like the new one, you know the reason.",
        "It looks like rain, I think.", "Yes, we can, you told us so.", "No thanks.", "I actually agree with no one.",
        "I mean what I say.", "There is no question mark in it.", "The open paren is missing.", "He sent a slash command by mistake.",
        "The period of rest was long.", "Get 'em tomorrow 'cause it's late.", "It was the '90s, wasn't it?", "That is James's.",
        "Then \"um, no\" and nothing else.", "Take “OK, um, fine” from there.", "Take ‘a, uh, b’ too.", "Run `x, um, y` again.",
        "My iPhone and macOS agree.", "iPhone sales are up.", "It costs 1,250.75 dollars.", "Mail sam@example.com today.", "See https://example.com/a,b;c.html now.",
        "Dr. Smith moved to the U.S. last year.", "Bring fruit, e.g. apples.", "Keep [TODO] and (void) here.", "Never mind the cost.",
        "نلتقي غدا، إن شاء الله.", "Wir gehen, glaube ich, später.", "C'est l'été, n'est-ce pas ?",
    ]
    /// These may keep a hesitation in the next sentence: a word such as "wrote" says that the words are meant,
    /// ' at the end of a word can close a quotation that 'em seemed to open, and 。 ends no sentence here.
    static let keepOnly = keep + [
        "She said \"um, no\" and left.", "They wrote “OK, um, fine” twice.", "The dogs' bowls are gone.",
        "我们明天去北京。", "東京で会いましょう。", "สวัสดีครับ",
    ]
    /// With a hesitation that only Thorough takes out, and what is left.
    static let hesitant = [
        ("We, um, should go now.", "We should go now."), ("Um, the door is open.", "The door is open."), ("Uh. Thanks for that.", "Thanks for that."),
        ("The build is basically done.", "The build is done."), ("I think, uh, it works.", "I think it works."),
    ]

    private func clean(
        _ text: String, _ policy: FillerPolicy, _ structure: StructureMode = .natural, entries: [LexiconEntry] = [], confidence: Double = 0.93
    ) async throws -> String {
        try await RuleBasedCleanupEngine().cleanup(
            raw: dictatedTranscript(text, confidence: confidence),
            profile: StyleProfile(name: "Mixed", tone: .natural, structureMode: structure, fillerPolicy: policy, commandPolicy: .transform),
            lexicon: PersonalLexicon(entries: entries)
        ).text
    }

    /// The same mixes on every run: each sentence next to many others, in both orders.
    private func mixes(_ count: Int, of sentences: [String]) -> [[String]] {
        var generator = SeededGenerator(seed: 26)
        return (0..<count).map { _ in (0..<Int.random(in: 2...4, using: &generator)).map { _ in sentences.randomElement(using: &generator)! } }
    }

    @Test("Words that are meant stay, whatever stands next to them", arguments: FillerPolicy.allCases)
    func meantWordsStay(policy: FillerPolicy) async throws {
        for mix in Self.keepOnly.map({ [$0] }) + mixes(300, of: Self.keepOnly) {
            let text = mix.joined(separator: " ")
            #expect(try await clean(text, policy) == text)
        }
    }

    @Test("Light and Balanced change nothing in a hesitant sentence", arguments: [FillerPolicy.minimal, .balanced])
    func onlyThoroughRemoves(policy: FillerPolicy) async throws {
        for mix in mixes(100, of: Self.keepOnly + Self.hesitant.map(\.0)) {
            let text = mix.joined(separator: " ")
            #expect(try await clean(text, policy) == text)
        }
    }

    @Test("Thorough removes a hesitation whatever stands next to it")
    func thoroughDoesNotSwitchOff() async throws {
        let wanted = Dictionary(uniqueKeysWithValues: Self.hesitant)
        for mix in mixes(300, of: Self.keep + Self.hesitant.map(\.0)) {
            let cleaned = try await clean(mix.joined(separator: " "), .aggressive)
            #expect(cleaned == mix.map { wanted[$0] ?? $0 }.joined(separator: " "))
        }
    }

    @Test("Bullets split a sentence the same way whatever stands next to it")
    func bulletsDependOnTheSentenceAlone() async throws {
        var alone: [String: String] = [:]
        // Bullets start after a full stop, not after a question mark or 。
        let sentences = Self.keep.filter { $0.hasSuffix(".") }
        for sentence in sentences { alone[sentence] = try await clean(sentence, .balanced, .bullets) }
        for mix in mixes(300, of: sentences) {
            let bullets = try await clean(mix.joined(separator: " "), .balanced, .bullets)
            #expect(bullets == mix.map { alone[$0]! }.joined(separator: "\n"))
        }
        for whole in ["\"um, no\"", "“OK, um, fine”", "‘a, uh, b’", "`x, um, y`", "1,250.75", "sam@example.com", "https://example.com/a,b;c.html", "Dr. Smith", "U.S. last"] {
            #expect(alone.values.contains { $0.split(separator: "\n").contains { $0.contains(whole) } }, "\(whole) was split")
        }
    }

    @Test("Every layout keeps every word", arguments: StructureMode.allCases)
    func layoutsKeepWords(structure: StructureMode) async throws {
        func letters(_ text: String) -> String { text.filter { $0.isLetter || $0.isNumber } }
        for mix in mixes(100, of: Self.keepOnly) {
            let text = mix.joined(separator: " "), laidOut = try await clean(text, .balanced, structure)
            #expect(letters(laidOut).lowercased() == letters(text).lowercased())
            for name in ["iPhone", "macOS"] where text.contains(name) { #expect(laidOut.contains(name)) }
        }
    }

    @Test("A saved correction changes its own word and nothing else, however sure the recognizer was")
    func correctionsTouchTheirWordOnly() async throws {
        let entries = [("stenoh", "Steno"), ("北京", "上海"), ("กรุงเทพ", "เชียงใหม่"), ("東京", "大阪"), ("hound", "beagle"), ("beagle", "hound")]
            .map { LexiconEntry(term: $0.0, preferred: $0.1, scope: .global) }
        for (word, wanted) in [("stenoh", "Steno"), ("hound", "beagle"), ("beagle", "hound")] {
            for (before, after) in [("", ""), ("a ", " b"), ("\"", "\""), ("“", "”"), ("(", ")"), ("‘", "’"), ("say ", "."), ("x, ", ", y"), ("the ", "'s end"), ("x\n", "\ny")] {
                for confidence in [0.3, 0.93, 0.999] {
                    #expect(try await clean("Then \(before)\(word)\(after)", .balanced, entries: entries, confidence: confidence) == "Then \(before)\(wanted)\(after)")
                }
            }
        }
        for (text, wanted) in [("我们明天去北京。", "我们明天去上海。"), ("東京で会いましょう。", "大阪で会いましょう。"), ("ไปกรุงเทพวันนี้", "ไปเชียงใหม่วันนี้")] {
            #expect(try await clean(text, .balanced, entries: entries) == wanted)
        }
    }

    @Test("A spoken correction works in any punctuation that the recognizer writes")
    func spokenCorrectionsInAnyPunctuation() async throws {
        // A capital follows a full stop, and none follows a comma. "Never mind, ..." as a sentence of its own can be meant.
        for phrase in ["never mind", "nevermind"] {
            for (before, phrase, after) in [". ", ", ", "... ", "! ", "? ", " — ", "; "].flatMap({ before in
                [". C", ", c", "... C", "! C"].map { (before, ".!?".contains(before.first!) ? phrase.capitalized.replacing("Mind", with: "mind") : phrase, $0) }
            }) where !(phrase.first!.isUppercase && after == ", c") {
                let text = "Call Bob\(before)\(phrase)\(after)all Jane."
                let result = try await clean(text, .balanced)
                #expect(result == "Call Jane.", "\(text)")
            }
        }
        for phrase in ["scratch that", "delete that", "erase that"] {
            for before in [", ", " — ", "; "] {
                for after in [" ", ", "] {
                    let text = "Send it to John\(before)\(phrase)\(after)Jane."
                    let result = try await clean(text, .balanced)
                    #expect(result == "Send it to Jane.", "\(text)")
                }
            }
        }
    }

    @Test("Notes that the recognizer writes about sounds never reach the text")
    func soundNotesAreDropped() {
        for note in ["[MUSIC]", "[Music]", "(music)", "(laughter)", "[LAUGHTER]", "[BLANK_AUDIO]", "(applause)", "[ Silence ]"] {
            #expect(WhisperCLITranscriptionEngine.stripArtifacts(note).isEmpty, "\(note)")
            for sentence in Self.keepOnly {
                #expect(WhisperCLITranscriptionEngine.stripArtifacts("\(note) \(sentence)") == sentence)
                #expect(WhisperCLITranscriptionEngine.stripArtifacts("\(sentence) \(note)") == sentence)
            }
        }
    }
}
