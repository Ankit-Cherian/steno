import Testing
@testable import StenoKit

@Test("Ranker prefers meaning-preserving candidate over destructive filler removal")
func rankerPrefersMeaningPreservation() {
    let raw = "I'd like to see what this lovely furniture looks like without such quantities of dust all over it."
    let profile = StyleProfile(
        name: "Ranker",
        tone: .natural,
        structureMode: .natural,
        fillerPolicy: .balanced,
        commandPolicy: .passthrough
    )

    let safe = CleanupCandidate(
        text: raw,
        appliedEdits: [],
        removedFillers: [],
        rulePathID: "safe"
    )
    let destructive = CleanupCandidate(
        text: "I'd to see what this lovely furniture looks without such quantities of dust all over it.",
        appliedEdits: [.init(kind: .fillerRemoval, from: "like", to: "")],
        removedFillers: ["like", "like"],
        rulePathID: "destructive"
    )

    let ranker = LocalCleanupRanker()
    let safeScore = ranker.scoreCandidate(
        rawText: raw,
        candidate: safe,
        profile: profile
    )
    let destructiveScore = ranker.scoreCandidate(
        rawText: raw,
        candidate: destructive,
        profile: profile
    )
    let best = ranker.bestCandidate(
        rawText: raw,
        candidates: [destructive, safe],
        profile: profile
    )

    #expect(safeScore.semanticPreservationScore > destructiveScore.semanticPreservationScore)
    #expect(destructiveScore.editDistancePenalty > safeScore.editDistancePenalty)
    #expect(safeScore.totalScore > destructiveScore.totalScore)
    #expect(best.rulePathID == "safe")
}

@Test("Ranker penalizes command mutation when command policy is passthrough")
func rankerPrefersUnchangedCommandCandidate() {
    let raw = "/todo refactor parser"
    let profile = StyleProfile(
        name: "Ranker",
        tone: .technical,
        structureMode: .command,
        fillerPolicy: .balanced,
        commandPolicy: .passthrough
    )

    let unchanged = CleanupCandidate(
        text: raw,
        appliedEdits: [],
        removedFillers: [],
        rulePathID: "unchanged-command"
    )
    let rewritten = CleanupCandidate(
        text: "Todo: refactor parser",
        appliedEdits: [.init(kind: .commandTransform, from: "/todo", to: "Todo:")],
        removedFillers: [],
        rulePathID: "rewritten-command"
    )

    let ranker = LocalCleanupRanker()
    let unchangedScore = ranker.scoreCandidate(
        rawText: raw,
        candidate: unchanged,
        profile: profile
    )
    let rewrittenScore = ranker.scoreCandidate(
        rawText: raw,
        candidate: rewritten,
        profile: profile
    )
    let best = ranker.bestCandidate(
        rawText: raw,
        candidates: [rewritten, unchanged],
        profile: profile
    )

    #expect(rewrittenScore.commandSafetyPenalty > unchangedScore.commandSafetyPenalty)
    #expect(unchangedScore.totalScore > rewrittenScore.totalScore)
    #expect(best.rulePathID == "unchanged-command")
}

@Test("Ranker prefers preserving contextual you know before determiner")
func rankerPrefersPreservingContextualYouKnow() {
    let raw = "I think you know the answer to that question."
    let profile = StyleProfile(
        name: "Ranker",
        tone: .natural,
        structureMode: .natural,
        fillerPolicy: .balanced,
        commandPolicy: .passthrough
    )

    let preserved = CleanupCandidate(
        text: raw,
        appliedEdits: [],
        removedFillers: [],
        rulePathID: "preserved"
    )
    let destructive = CleanupCandidate(
        text: "I think the answer to that question.",
        appliedEdits: [.init(kind: .fillerRemoval, from: "you know", to: "")],
        removedFillers: ["you know"],
        rulePathID: "destructive"
    )

    let ranker = LocalCleanupRanker()
    let preservedScore = ranker.scoreCandidate(
        rawText: raw,
        candidate: preserved,
        profile: profile
    )
    let destructiveScore = ranker.scoreCandidate(
        rawText: raw,
        candidate: destructive,
        profile: profile
    )
    let best = ranker.bestCandidate(
        rawText: raw,
        candidates: [destructive, preserved],
        profile: profile
    )

    #expect(preservedScore.totalScore > destructiveScore.totalScore)
    #expect(best.rulePathID == "preserved")
}

@Test("Balanced ranker refuses punctuation-delimited multiword filler inference")
func balancedRankerRefusesDelimitedMultiwordFillerInference() {
    let raw = "We need to, you know, think about this."
    let profile = StyleProfile(
        name: "Ranker",
        tone: .natural,
        structureMode: .natural,
        fillerPolicy: .balanced,
        commandPolicy: .passthrough
    )

    let preserved = CleanupCandidate(
        text: raw,
        appliedEdits: [],
        removedFillers: [],
        rulePathID: "preserved"
    )
    let cleaned = CleanupCandidate(
        text: "We need to think about this.",
        appliedEdits: [.init(kind: .fillerRemoval, from: "you know", to: "")],
        removedFillers: ["you know"],
        rulePathID: "safe-balanced-removal"
    )

    let ranker = LocalCleanupRanker()
    let preservedScore = ranker.scoreCandidate(
        rawText: raw,
        candidate: preserved,
        profile: profile
    )
    let cleanedScore = ranker.scoreCandidate(
        rawText: raw,
        candidate: cleaned,
        profile: profile
    )
    let best = ranker.bestCandidate(
        rawText: raw,
        candidates: [preserved, cleaned],
        profile: profile
    )

    #expect(preservedScore.semanticPreservationScore > cleanedScore.semanticPreservationScore)
    #expect(preservedScore.totalScore > cleanedScore.totalScore)
    #expect(best.rulePathID == "preserved")
}

@Test("Balanced ranker prefers raw text over ambiguous filler cleanup")
func balancedRankerPrefersRawOverAmbiguousFillerCleanup() {
    let raw = "Um the report was strong, you know."
    let profile = StyleProfile(
        name: "Ranker",
        tone: .natural,
        structureMode: .natural,
        fillerPolicy: .balanced,
        commandPolicy: .passthrough
    )

    let rawCandidate = CleanupCandidate(
        text: raw,
        appliedEdits: [],
        removedFillers: [],
        rulePathID: "raw-pass-through"
    )
    let cleaned = CleanupCandidate(
        text: "the report was strong.",
        appliedEdits: [
            .init(kind: .fillerRemoval, from: "um", to: ""),
            .init(kind: .fillerRemoval, from: "you know", to: "")
        ],
        removedFillers: ["um", "you know"],
        rulePathID: "cleaned"
    )

    let ranker = LocalCleanupRanker()
    let rawScore = ranker.scoreCandidate(
        rawText: raw,
        candidate: rawCandidate,
        profile: profile
    )
    let cleanedScore = ranker.scoreCandidate(
        rawText: raw,
        candidate: cleaned,
        profile: profile
    )
    let best = ranker.bestCandidate(
        rawText: raw,
        candidates: [rawCandidate, cleaned],
        profile: profile
    )

    #expect(rawScore.totalScore > cleanedScore.totalScore)
    #expect(best.rulePathID == "raw-pass-through")
}

@Test("Balanced ranker preserves punctuation-delimited you know")
func balancedRankerPreservesDelimitedYouKnow() {
    let raw = "The team was ready, you know."
    let profile = StyleProfile(
        name: "Ranker",
        tone: .natural,
        structureMode: .natural,
        fillerPolicy: .balanced,
        commandPolicy: .passthrough
    )

    let rawCandidate = CleanupCandidate(
        text: raw,
        appliedEdits: [],
        removedFillers: [],
        rulePathID: "raw-pass-through"
    )
    let cleaned = CleanupCandidate(
        text: "The team was ready.",
        appliedEdits: [.init(kind: .fillerRemoval, from: "you know", to: "")],
        removedFillers: ["you know"],
        rulePathID: "cleaned"
    )

    let ranker = LocalCleanupRanker()
    let rawScore = ranker.scoreCandidate(
        rawText: raw,
        candidate: rawCandidate,
        profile: profile
    )
    let cleanedScore = ranker.scoreCandidate(
        rawText: raw,
        candidate: cleaned,
        profile: profile
    )
    let best = ranker.bestCandidate(
        rawText: raw,
        candidates: [rawCandidate, cleaned],
        profile: profile
    )

    #expect(rawScore.totalScore > cleanedScore.totalScore)
    #expect(best.rulePathID == "raw-pass-through")
}

@Test("Candidate generator emits deterministic, deduplicated candidate set")
func candidateGeneratorDeterministicDeduped() async throws {
    let raw = RawTranscript(text: "Like, I'd like to ship this, you know.")
    let profile = StyleProfile(
        name: "Generator",
        tone: .natural,
        structureMode: .natural,
        fillerPolicy: .balanced,
        commandPolicy: .passthrough
    )
    let lexicon = PersonalLexicon(entries: [])

    let generator = RuleBasedCleanupCandidateGenerator()
    let first = try await generator.generateCandidates(raw: raw, profile: profile, lexicon: lexicon)
    let second = try await generator.generateCandidates(raw: raw, profile: profile, lexicon: lexicon)

    #expect(first == second)
    #expect(first.isEmpty == false)
    #expect(first.first?.rulePathID == "raw-pass-through")
    #expect(first.allSatisfy { candidate in
        candidate.removedFillers.isEmpty
            && candidate.appliedEdits.contains(where: { $0.kind == .fillerRemoval }) == false
    })

    let uniqueTexts = Set(first.map(\.text))
    #expect(uniqueTexts.count == first.count)

    let uniquePaths = Set(first.map(\.rulePathID))
    #expect(uniquePaths.count == first.count)
}

@Test("Ranker gates inferred phonetic recovery by confidence but never penalizes explicit corrections")
func rankerUsesConfidenceForRecoveryEdits() {
    let profile = StyleProfile(
        name: "Ranker",
        tone: .natural,
        structureMode: .natural,
        fillerPolicy: .balanced,
        commandPolicy: .passthrough
    )
    let lowConfidenceRaw = dictatedTranscript("ping terso", confidence: 0.55)
    let highConfidenceRaw = dictatedTranscript("ping terso", confidence: 0.96)
    let literal = CleanupCandidate(
        text: "ping terso",
        appliedEdits: [],
        removedFillers: [],
        rulePathID: "literal/profile-balanced"
    )
    let recovered = CleanupCandidate(
        text: "ping TURSO",
        appliedEdits: [.init(kind: .lexiconCorrection, from: "terso", to: "TURSO")],
        removedFillers: [],
        rulePathID: "literal/phonetic-turso-1/profile-balanced"
    )
    let explicit = CleanupCandidate(
        text: "ping TURSO",
        appliedEdits: [.init(kind: .lexiconCorrection, from: "terso", to: "TURSO")],
        removedFillers: [],
        rulePathID: "vocabulary/profile-balanced"
    )

    let ranker = LocalCleanupRanker()
    let lowConfidenceBest = ranker.bestCandidate(
        raw: lowConfidenceRaw,
        candidates: [literal, recovered],
        profile: profile
    )
    let highConfidenceBest = ranker.bestCandidate(
        raw: highConfidenceRaw,
        candidates: [literal, recovered],
        profile: profile
    )
    let highConfidenceExplicit = ranker.bestCandidate(
        raw: highConfidenceRaw,
        candidates: [literal, explicit],
        profile: profile
    )

    #expect(lowConfidenceBest.rulePathID == recovered.rulePathID)
    #expect(highConfidenceBest.rulePathID == literal.rulePathID)
    #expect(highConfidenceExplicit.rulePathID == explicit.rulePathID)
    for invalid in [-0.25, 1.25, Double.nan, .infinity, -.infinity] {
        let raw = dictatedTranscript("ping terso", confidence: invalid)
        let guess = ranker.bestCandidate(raw: raw, candidates: [literal, recovered], profile: profile)
        let requested = ranker.bestCandidate(raw: raw, candidates: [literal, explicit], profile: profile)
        #expect(guess.rulePathID == literal.rulePathID)
        #expect(requested.rulePathID == explicit.rulePathID)
    }

}
