import Foundation
import Testing
@testable import StenoKit

/// What someone can make longer without limit, and the work Steno does on it in one go: a dictation,
/// and the lists in Settings. Eight times as much may take about eight times the work, never the
/// sixty-four of comparing everything with everything.
@Suite("Work on long dictations and lists", .serialized)
struct LongInputWorkTests {
    enum Work: CaseIterable {
        case checkingCorrections, correcting, expandingShortcuts, correctingALongDictation, countingAtLaunch, recordingChanges, recordingChangesThroughout
        case cleaningMinimal, cleaningBalanced, cleaningAggressive
    }

    private static let app = AppContext(bundleIdentifier: "com.example.app", appName: "Example")
    private static let sentence = "So I was thinking um that we should look at the deployment plan and uh figure out what is basically left to do before the release. "

    /// No two alike, as real ones are.
    private static func corrections(_ count: Int) -> [LexiconEntry] {
        (0..<count).map { LexiconEntry(term: "spoken name \($0)", preferred: "SpokenName\($0)", scope: .global, aliases: ["say name \($0)"]) }
    }
    private static func dictation(_ sentences: Int) -> String {
        (0..<sentences).map { sentence + "Number \($0) is next. " }.joined()
    }

    private static func clean(_ text: String, _ policy: FillerPolicy) async throws {
        _ = try await RuleBasedCleanupEngine().cleanup(
            raw: dictatedTranscript(text),
            profile: StyleProfile(name: "t", tone: .natural, structureMode: .natural, fillerPolicy: policy, commandPolicy: .transform),
            lexicon: PersonalLexicon(entries: []))
    }

    /// The work on an input `size` long, ready to be measured.
    private static func work(_ work: Work, size: Int) async -> () async throws -> Void {
        switch work {
        case .checkingCorrections:
            let entries = corrections(size * 4)
            return { _ = LexiconEntryValidator.statuses(of: entries) }
        case .correcting:
            let lexicon = PersonalLexicon(entries: corrections(size * 2)), text = dictation(4)
            return { _ = LexiconMatcher(lexicon: lexicon).apply(to: text) }
        case .expandingShortcuts:
            let snippets = (0..<size * 2).map { Snippet(trigger: "my text \($0)", expansion: "Text \($0)") }
            let service = SnippetService(snippets: snippets), text = dictation(4)
            return { _ = await service.apply(to: text, appContext: app) }
        case .correctingALongDictation:
            let matcher = LexiconMatcher(lexicon: PersonalLexicon(entries: corrections(5))), text = dictation(size)
            return { _ = matcher.apply(to: text) }
        case .countingAtLaunch:
            let text = dictation(size)
            let entry = TranscriptEntry(appBundleID: "com.example.app", rawText: text, cleanText: text.replacingOccurrences(of: " um", with: ""),
                                        durationMS: 60_000, audioURL: nil, insertionStatus: .inserted)
            return { _ = UsageEvent.backfilled(from: entry) }
        case .recordingChanges:
            let text = dictation(size), cleaned = text.replacingOccurrences(of: " um", with: "")
            return { _ = CleanupChangeRecord.changes(from: text, to: cleaned) }
        case .recordingChangesThroughout:
            let text = dictation(size), cleaned = text.uppercased()
            return { _ = CleanupChangeRecord.changes(from: text, to: cleaned) }
        case .cleaningMinimal, .cleaningBalanced, .cleaningAggressive:
            let text = dictation(size), policy: FillerPolicy = work == .cleaningMinimal ? .minimal : work == .cleaningBalanced ? .balanced : .aggressive
            return { try await clean(text, policy) }
        }
    }

    @Test("Eight times as much is about eight times the work", arguments: Work.allCases)
    func growth(kind: Work) async throws {
        let small = await Self.work(kind, size: 20), large = await Self.work(kind, size: 160)
        let ratio = try await cpuTimeRatio(runs: 5, small: small, large: large)
        if ratio >= 20 { throw Found(description: "\(kind): eight times as much took \(ratio) times the work") }
    }

    @Test("Two hundred corrections or shortcuts cost a dictation little more than looking for their words", arguments: [Work.correcting, .expandingShortcuts])
    func longLists(kind: Work) async throws {
        let text = Self.dictation(4)
        let ours = await Self.work(kind, size: 100)
        let words = (0..<200).map { kind == .correcting ? "say name \($0)" : "my text \($0)" }
        let ratio = try await cpuTimeRatio(runs: 5, small: {
            for word in words {
                let search = try NSRegularExpression(pattern: word.replacingOccurrences(of: " ", with: #"\s+"#), options: .caseInsensitive)
                _ = search.numberOfMatches(in: text, range: NSRange(location: 0, length: text.utf16.count))
            }
        }, large: ours)
        // About 14 for corrections, which are looked for under three names each, and 0.5 for shortcuts.
        #expect(ratio < 50)
    }
}
