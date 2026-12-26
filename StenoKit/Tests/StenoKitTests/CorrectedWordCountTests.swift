import Foundation
import Testing
@testable import StenoKit

/// Insights follows a dictation that is corrected after it was counted: once, whatever is
/// repeated, fails or is opened again in between.
@Suite("Word counts after a correction")
struct CorrectedWordCountTests {
    private struct Setup {
        let folder: URL
        let history: HistoryStore
        var ledger: UsageAnalyticsStore
        var ledgerFolder: URL { folder.appendingPathComponent("usage") }

        init() throws {
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("steno-corrected-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("usage"), withIntermediateDirectories: true)
            history = HistoryStore(storageURL: folder.appendingPathComponent("history.json"))
            ledger = UsageAnalyticsStore(storageURL: folder.appendingPathComponent("usage/usage-analytics.json"))
        }

        mutating func relaunch() { ledger = UsageAnalyticsStore(storageURL: ledgerFolder.appendingPathComponent("usage-analytics.json")) }

        /// What the app does after a correction, when Insights opens after a failure, and at launch.
        func recount() async throws { _ = try await ledger.reconcileHistory(legacyURL: nil, currentEntries: await history.recent(limit: 1_000)) }

        func today() async -> Int {
            await history.recent(limit: 1_000).reduce(0) { $0 + WordCount.count($1.cleanText.isEmpty ? $1.rawText : $1.cleanText) }
        }

        /// Saves a dictation and counts it, with `saved` as its count when an older version made it.
        func add(_ entry: TranscriptEntry, saved: Int? = nil, exact: Bool = true) async throws {
            try await history.append(entry: entry)
            var event = UsageEvent.live(from: entry, captureDurationMS: 60_000, edits: [])
            if let saved { event.finalWordCount = saved }
            if !exact { event.cleanupQuality = .estimated }
            try await ledger.record(event: event)
        }

        func fix(_ id: UUID, _ word: String, _ replacement: String) async throws {
            _ = try await history.applyWordFix(entryID: id, original: word, occurrence: 0, replacement: replacement, appliesToFuture: false)
        }
    }

    private static func entry(_ clean: String = "We leave at nine.", raw: String = "um we leave at nine", original: String? = nil) -> TranscriptEntry {
        TranscriptEntry(appBundleID: "com.apple.Notes", rawText: raw, cleanText: clean, durationMS: 60_000, audioURL: nil,
                        insertionStatus: .inserted, originalCleanText: original)
    }

    /// Counts again three times, once after a relaunch. The total must be `words` each time, with
    /// the spoken words and pace as they were.
    private func expect(_ setup: inout Setup, _ words: Int, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for round in 0..<3 {
            if round == 2 { setup.relaunch() }
            try await setup.recount()
            let snapshot = try await setup.ledger.snapshot(now: Date())
            #expect(snapshot.totalWords == words, "round \(round)", sourceLocation: sourceLocation)
            #expect(snapshot.dailyUsage.reduce(0) { $0 + $1.wordCount } == words, sourceLocation: sourceLocation)
            #expect(snapshot.topApps.reduce(0) { $0 + $1.wordCount } == words, sourceLocation: sourceLocation)
            #expect(snapshot.totalSpokenWords == 5 && snapshot.averageWordsPerMinute == 5, sourceLocation: sourceLocation)
        }
    }

    @Test("Each correction, its undo, Clean Up Again and Restore Original Cleanup are counted once")
    func everyWay() async throws {
        var setup = try Setup()
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        let entry = Self.entry()
        try await setup.add(entry)
        try await expect(&setup, 4)
        try await setup.fix(entry.id, "nine", "half past nine")
        try await expect(&setup, 6)
        try await setup.fix(entry.id, "We", "All of us")
        try await expect(&setup, 8)
        _ = try await setup.history.undoLastWordFix(entryID: entry.id)
        try await expect(&setup, 6)
        _ = try await setup.history.undoLastWordFix(entryID: entry.id)
        try await expect(&setup, 4)

        // The least cleanup keeps the "um".
        let minimal = StyleProfile(name: "Test", tone: .natural, structureMode: .paragraph, fillerPolicy: .minimal, commandPolicy: .transform)
        _ = try await setup.history.rerunCleanup(
            entryID: entry.id, using: RuleBasedCleanupEngine(), profile: minimal, lexicon: PersonalLexicon(entries: []),
            appContext: AppContext(bundleIdentifier: "com.apple.Notes", appName: "Notes"), snippets: nil)
        #expect(await setup.today() == 5)
        try await expect(&setup, 5)
        try await setup.fix(entry.id, "nine", "half past nine")
        try await expect(&setup, 7)
        #expect(await setup.today() == 7)
        _ = try await setup.history.restoreOriginalCleanText(entryID: entry.id)
        try await expect(&setup, 4)
        #expect(await setup.today() == 4)
    }

    @Test("A dictation from before keeps its own count until it is corrected, then has the one Today shows", arguments: [true, false])
    func olderDictation(exact: Bool) async throws {
        var setup = try Setup()
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        let entry = Self.entry()
        try await setup.add(entry, saved: 9, exact: exact)
        try await expect(&setup, 9)
        try await setup.fix(entry.id, "nine", "half past nine")
        try await expect(&setup, 6)
        _ = try await setup.history.undoLastWordFix(entryID: entry.id)
        try await expect(&setup, 4)
        #expect(await setup.today() == 4)
    }

    @Test("A correction made before this version is counted at the next launch, once")
    func correctedBefore() async throws {
        var setup = try Setup()
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        let entry = Self.entry("We leave at half past nine.", original: "We leave at nine.")
        try await setup.add(entry, saved: 4)
        try await expect(&setup, 6)
    }

    enum Missed: CaseIterable { case fixes, undo, restore }

    @Test("When the usage file can't be written, History keeps the change and the count catches up once", arguments: Missed.allCases, [false, true])
    func failedWrite(missed: Missed, relaunched: Bool) async throws {
        var setup = try Setup()
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        let entry = missed == .restore ? Self.entry("We all leave at nine.", original: "We leave at nine.") : Self.entry()
        try await setup.add(entry)
        if missed == .undo { try await setup.fix(entry.id, "nine", "half past nine") }
        let before = await setup.today()
        try await expect(&setup, before)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: setup.ledgerFolder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: setup.ledgerFolder.path) }
        switch missed {
        case .fixes:
            try await setup.fix(entry.id, "nine", "half past nine")
            await #expect(throws: (any Error).self) { try await setup.recount() }
            try await setup.fix(entry.id, "leave", "all leave")
        case .undo: _ = try await setup.history.undoLastWordFix(entryID: entry.id)
        case .restore: _ = try await setup.history.restoreOriginalCleanText(entryID: entry.id)
        }
        await #expect(throws: (any Error).self) { try await setup.recount() }
        let now = await setup.today()
        #expect(now == (missed == .fixes ? 7 : 4) && now != before)
        #expect(try await setup.ledger.snapshot(now: Date()).totalWords == before)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: setup.ledgerFolder.path)
        if relaunched { setup.relaunch() }
        try await expect(&setup, now)
    }

    @Test("A dictation deleted from History keeps the count it had")
    func deleted() async throws {
        var setup = try Setup()
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        let entry = Self.entry()
        try await setup.add(entry)
        try await setup.fix(entry.id, "nine", "half past nine")
        try await expect(&setup, 6)
        try await setup.history.delete(entryID: entry.id)
        try await expect(&setup, 6)
    }

    @Test("The usage file has the same fields after a correction, and a dictation never corrected isn't marked in History")
    func filesStayTheSame() async throws {
        var setup = try Setup()
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        let entry = Self.entry(), other = Self.entry("", raw: "")
        try await setup.add(entry)
        try await setup.add(other)
        try await setup.recount()
        func fields() throws -> [Set<String>] {
            let file = try JSONSerialization.jsonObject(with: Data(contentsOf: setup.ledgerFolder.appendingPathComponent("usage-analytics.json")))
            return try #require((file as? [String: Any])?["events"] as? [[String: Any]]).map { Set($0.keys) }
        }
        let before = try fields()
        try await setup.fix(entry.id, "nine", "half past nine")
        _ = try await setup.history.undoLastWordFix(entryID: entry.id)
        setup.relaunch()
        try await setup.recount()
        #expect(try fields() == before)
        let reopened = await HistoryStore(storageURL: setup.folder.appendingPathComponent("history.json")).recent(limit: 10)
        #expect(reopened.first { $0.id == entry.id }?.wasCorrected == true)
        #expect(reopened.first { $0.id == other.id }?.wasCorrected == false)
    }
}
