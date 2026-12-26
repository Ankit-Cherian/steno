import Foundation
import Testing
@testable import StenoKit

private func thorough(_ text: String, structure: StructureMode = .natural) async throws -> String {
    try await RuleBasedCleanupEngine().cleanup(
        raw: dictatedTranscript(text),
        profile: StyleProfile(
            name: "Leading apostrophe",
            tone: .natural,
            structureMode: structure,
            fillerPolicy: .aggressive,
            commandPolicy: .transform
        ),
        lexicon: PersonalLexicon(entries: [])
    ).text
}

@Test("A word that starts with an apostrophe doesn't stop Thorough from removing later fillers", arguments: [
    ("I stayed home 'cause it rained and it was um really cold.", "um"),
    ("Tell 'em we will uh be there at noon.", "uh"),
    ("I grew up in the '90s and we um rode bikes.", "um"),
    ("I left ‘cause it rained and it was um cold.", "um"),
    ("I left 'cause he um really said 'yes' to them.", "um"),
])
func leadingApostropheKeepsFillerRemovalWorking(text: String, filler: String) async throws {
    let cleaned = try await thorough(text)
    #expect(cleaned.contains(" \(filler) ") == false, "got: \(cleaned)")
}

@Test("A word that starts with an apostrophe doesn't join the rest of a bulleted list")
func leadingApostropheKeepsBulletsSplitting() async throws {
    #expect(try await thorough("Tell 'em we are late, buy milk, call Sam.", structure: .bullets)
        == "- Tell 'em we are late\n- Buy milk\n- Call Sam")
}

@Test("A control sentence without the apostrophe loses its filler")
func controlSentenceLosesItsFiller() async throws {
    #expect(try await thorough("I stayed home because it rained and it was um really cold.")
        == "I stayed home because it rained and it was really cold.")
}

@Test("A quotation keeps its fillers, also when a word inside it starts with an apostrophe", arguments: [
    "She wrote 'we are um late' to them.",
    "The line reads 'please tell 'em we are um late' on every page.",
    "The line reads ‘back in the ’90s we um rode bikes’ on every page.",
])
func quotationsKeepTheirFillers(text: String) async throws {
    #expect(try await thorough(text) == text)
}

@Test("Many words with a leading apostrophe stay quick to clean")
func manyLeadingApostrophesStayLinear() async throws {
    let text = Array(repeating: "tell 'em we um know", count: 4_000).joined(separator: " ")
    let start = ContinuousClock.now
    let cleaned = try await thorough(text)
    #expect(cleaned.contains(" um ") == false)
    #expect(ContinuousClock.now - start < .seconds(20))
}
