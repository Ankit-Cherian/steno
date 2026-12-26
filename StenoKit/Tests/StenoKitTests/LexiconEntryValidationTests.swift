import Foundation
import Testing
@testable import StenoKit

@Test("Saving a correction for a common word asks for confirmation")
func commonWordEntryNeedsConfirmation() {
    let review = LexiconEntryValidator.review(
        LexiconEntry(term: "won", preferred: "Juan", scope: .global),
        existing: defaultVocabularyEntries
    )

    #expect(review.rejection == nil)
    #expect(review.commonWords == ["won"])
    #expect(review.needsConfirmation)
}

@Test("A common-word correction is applied everywhere once saved, which is why it is confirmed")
func commonWordEntryAppliesEverywhere() async throws {
    let entries = defaultVocabularyEntries + [LexiconEntry(term: "won", preferred: "Juan", scope: .global)]

    #expect(try await dictateThroughCoordinator("We won the game.", entries: entries) == "We Juan the game.")
}

@Test("Aliases that are common words are flagged too")
func commonWordAliasNeedsConfirmation() {
    let review = LexiconEntryValidator.review(
        LexiconEntry(term: "kash", preferred: "Cache", scope: .global, aliases: ["cash", "catch"]),
        existing: []
    )

    #expect(review.commonWords == ["cash", "catch"])
    #expect(review.needsConfirmation)
}

@Test("Ordinary corrections save without confirmation")
func ordinaryEntrySavesWithoutConfirmation() {
    for entry in [
        LexiconEntry(term: "stenoh", preferred: "Steno", scope: .global),
        LexiconEntry(term: "steno kit", preferred: "StenoKit", scope: .global),
        LexiconEntry(term: "github", preferred: "GitHub", scope: .global),
    ] {
        let review = LexiconEntryValidator.review(entry, existing: [])
        #expect(review.rejection == nil)
        #expect(review.needsConfirmation == false)
    }
}

@Test("Corrections for words Steno keeps as spoken are flagged before saving")
func keptWordEntryIsFlagged() {
    let review = LexiconEntryValidator.review(
        LexiconEntry(term: "code", preferred: "VS Code", scope: .global),
        existing: []
    )

    #expect(review.keptSpokenForms == ["code"])
    #expect(review.commonWords.isEmpty)
    #expect(review.needsConfirmation)
}

@Test("An app scope without a bundle ID is rejected")
func appScopeWithoutBundleIDIsRejected() {
    for bundleID in ["", "   "] {
        let review = LexiconEntryValidator.review(
            LexiconEntry(term: "stenoh", preferred: "Steno", scope: .app(bundleID: bundleID)),
            existing: []
        )
        #expect(review.rejection == .missingApp)
    }
}

@Test("Duplicates that differ only by case or spacing are rejected")
func nearDuplicatesAreRejected() {
    let existing = [
        LexiconEntry(term: "stenoh", preferred: "Steno", scope: .global),
        LexiconEntry(term: "steno kit", preferred: "StenoKit", scope: .app(bundleID: "com.example.editor")),
    ]

    let caseOnly = LexiconEntryValidator.review(
        LexiconEntry(term: "Stenoh", preferred: "Stenography", scope: .global),
        existing: existing
    )
    #expect(caseOnly.rejection == .duplicate(existing: existing[0]))

    let spacingOnly = LexiconEntryValidator.review(
        LexiconEntry(term: "steno  kit", preferred: "StenoKit", scope: .app(bundleID: "com.example.editor ")),
        existing: existing
    )
    #expect(spacingOnly.rejection == .duplicate(existing: existing[1]))

    let otherScope = LexiconEntryValidator.review(
        LexiconEntry(term: "Stenoh", preferred: "Steno", scope: .app(bundleID: "com.example.editor")),
        existing: existing
    )
    #expect(otherScope.rejection == nil)

    let sameSpelling = LexiconEntryValidator.review(
        LexiconEntry(term: "stenoh", preferred: "Stenography", scope: .global),
        existing: existing
    )
    #expect(sameSpelling.rejection == nil)
}

@Test("Settings status reports active, kept-as-spoken, missing-app and conflicting entries")
func entryStatusReportsEachState() async {
    let steno = LexiconEntry(term: "stenoh", preferred: "Steno", scope: .global)
    let rival = LexiconEntry(term: "stenno", preferred: "Stenography", scope: .global, aliases: ["stenoh"])
    let code = LexiconEntry(term: "code", preferred: "VS Code", scope: .global)
    let cloudCasing = LexiconEntry(term: "cloud", preferred: "Cloud", scope: .global)
    let noApp = LexiconEntry(term: "stenoh", preferred: "Steno", scope: .app(bundleID: ""))
    let appOverride = LexiconEntry(term: "stenoh", preferred: "StenoKit", scope: .app(bundleID: "com.example.editor"))
    let mailAlias = LexiconEntry(term: "gee mail", preferred: "Gmail", scope: .global, aliases: ["mail"])
    let entries = [steno, rival, code, cloudCasing, noApp, appOverride, mailAlias]

    #expect(LexiconEntryValidator.statuses(of: entries) == [
        .active(keptSpokenForms: []),
        .conflict(with: steno),
        .keptAsSpoken(spokenForms: ["code"]),
        .keptAsSpoken(spokenForms: ["cloud"]),
        .missingApp,
        .active(keptSpokenForms: []),
        .active(keptSpokenForms: ["mail"]),
    ])

    // The reported winner is the entry cleanup actually uses.
    let lexicon = await PersonalLexiconService(entries: entries).snapshot(for: nil)
    #expect(LexiconMatcher(lexicon: lexicon).apply(to: "open stenoh").text == "open Steno")
}

@Test("Checking a whole list gives every entry the answer that checking it alone gives")
func statusesMatchCheckingEachEntryAlone() {
    /// Each entry against all the others, as Settings used to work it out.
    func alone(_ entry: LexiconEntry, in entries: [LexiconEntry]) -> LexiconEntryStatus {
        if case .app(let bundleID) = entry.scope, bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .missingApp }
        let variants = LexiconMatcher.spokenVariants(for: entry)
        let kept = variants.filter { LexiconSafety.shouldSkipLiteralReplacement(entry: entry, variant: $0) }
        if !variants.isEmpty, kept.count == variants.count { return .keptAsSpoken(spokenForms: kept) }
        let sameScope = LexiconMatcher.precedenceOrder(entries.filter { $0.scope == entry.scope })
        guard let position = sameScope.firstIndex(of: entry) else { return .active(keptSpokenForms: kept) }
        let forms = Set(variants.map(LexiconMatcher.normalizedSpokenForm))
        let winner = sameScope[..<position].first { other in
            other.preferred != entry.preferred
                && LexiconMatcher.spokenVariants(for: other).contains { forms.contains(LexiconMatcher.normalizedSpokenForm($0)) }
        }
        return winner.map { .conflict(with: $0) } ?? .active(keptSpokenForms: kept)
    }

    // Few words, so lists are full of repeats, clashes, kept words and blanks.
    let words = ["steno", "Steno", "stenno", "steno kit", "StenoKit", "Steno-Kit", "code", "mail", "Cloud", "cloud", " ", "", "gee  mail", "Café", "café"]
    let scopes: [Scope] = [.global, .global, .app(bundleID: "com.example.a"), .app(bundleID: "com.example.b"), .app(bundleID: " "), .app(bundleID: "")]
    var random = SeededGenerator(seed: 20_261_224)
    var conflicts = 0, repeats = 0
    for _ in 0..<2_000 {
        var entries: [LexiconEntry] = []
        for _ in 0..<Int.random(in: 0...14, using: &random) {
            if let earlier = entries.randomElement(using: &random), Int.random(in: 0..<5, using: &random) == 0 {
                entries.append(earlier)
                repeats += 1
                continue
            }
            entries.append(LexiconEntry(
                term: words.randomElement(using: &random)!, preferred: words.randomElement(using: &random)!,
                scope: scopes.randomElement(using: &random)!,
                aliases: (0..<Int.random(in: 0...2, using: &random)).map { _ in words.randomElement(using: &random)! }))
        }
        let statuses = LexiconEntryValidator.statuses(of: entries)
        #expect(statuses == entries.map { alone($0, in: entries) }, "\(entries)")
        conflicts += statuses.count { if case .conflict = $0 { true } else { false } }
    }
    #expect(conflicts > 1_000 && repeats > 1_000)
}
