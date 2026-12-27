import Foundation
import Testing
@testable import StenoKit

/// One value at a time becomes something that this version can't read, as a newer version, another
/// program or a bad disk would leave it. The values come from the saved file itself, so a new field
/// is tried without a change here.
@Suite("One unreadable value in a saved file")
struct DamagedValueSweepTests {
    private static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("damaged-value-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Whole seconds, as the files store them.
    private static func entry(_ number: Int) -> TranscriptEntry {
        var entry = TranscriptEntry(
            createdAt: Date(timeIntervalSince1970: 1_780_000_000 + Double(number) * 60), appBundleID: "com.example.Editor",
            rawText: "one two \(number)", cleanText: "One two \(number).", durationMS: 2_000, audioURL: nil, insertionStatus: .inserted)
        entry.record = DictationRecordCodingTests.recordWithEveryField
        return entry
    }

    private static func files(in folder: URL) throws -> [Data] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).compactMap { try? Data(contentsOf: $0) }
    }

    @Test("In History, the other dictations stay, and the original is kept before the file is written again")
    func history() async throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let entries = [2, 1, 0].map(Self.entry)
        let saved = try JSONSerialization.jsonObject(with: encoder.encode(entries))
        let places = JSONPlace.all(in: saved).filter { $0.path.first == .index(1) }
        #expect(places.count > 30, "the dictation has \(places.count) values, so its record is missing")
        for place in places {
            for damage in place.damages {
                let folder = try Self.folder()
                defer { try? FileManager.default.removeItem(at: folder) }
                let url = folder.appendingPathComponent("transcript-history.json")
                try JSONSerialization.data(withJSONObject: place.replacing(with: damage.value, in: saved)).write(to: url)

                let store = HistoryStore(storageURL: url)
                let loaded = await store.recent(limit: 10)
                #expect(loaded.first == entries[0] && loaded.last == entries[2], "\(place) as \(damage.name) took another dictation along")
                // Twice, because the copy from before the last change is replaced by the next one.
                for number in 3...4 { try await store.append(entry: Self.entry(number)) }
                let after = await HistoryStore(storageURL: url).recent(limit: 10)
                #expect(after.count == loaded.count + 2, "\(place) as \(damage.name)")
                #expect(try !damage.saysMore || Self.files(in: folder).contains { $0.range(of: JSONPlace.marker) != nil }, "\(place) as \(damage.name) is gone for good")
            }
        }
    }

    /// A word from a newer version keeps the totals. Any other damage still starts them again today, and
    /// then the file has to be there to get them back from.
    @Test("In Insights, an unknown word keeps the totals, and no other damage loses the file")
    func insights() async throws {
        let seedFolder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: seedFolder) }
        let seedURL = seedFolder.appendingPathComponent("usage-analytics.json"), entries = (0..<6).map(Self.entry)
        try await UsageAnalyticsStore(storageURL: seedURL).backfill(entries: entries, coverage: UsageCoverageInterval(start: entries[0].createdAt, end: nil))
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: seedURL))
        let places = JSONPlace.all(in: saved).filter { $0.path.starts(with: [.key("events"), .index(1)]) }
        #expect(places.count > 5)
        for place in places {
            for damage in place.damages {
                let folder = try Self.folder()
                defer { try? FileManager.default.removeItem(at: folder) }
                let url = folder.appendingPathComponent("usage-analytics.json")
                let original = try JSONSerialization.data(withJSONObject: place.replacing(with: damage.value, in: saved))
                try original.write(to: url)
                let store = UsageAnalyticsStore(storageURL: url)
                _ = try await store.recoverCorruptArchiveIfNeeded()
                let snapshot = try await store.snapshot(now: entries[5].createdAt, months: 6)
                let isWord = place.value is String && damage.value is String && ![.key("id"), .key("createdAt")].contains(place.path.last)
                #expect(try snapshot.totalSessions >= 5 || !isWord && Self.files(in: folder).contains(original),
                        "\(place) as \(damage.name) left \(snapshot.totalSessions) of 6")
            }
        }
    }

    /// Every way to change History. A new one belongs here.
    enum Change: CaseIterable { case append, delete, deleteAll, fixWord, undoFix }

    @Test("A change to History that can't be written changes nothing", arguments: Change.allCases)
    func refusedWrite(change: Change) async throws {
        let folder = try Self.folder()
        func setWritable(_ writable: Bool) throws {
            try FileManager.default.setAttributes([.posixPermissions: writable ? 0o755 : 0o555], ofItemAtPath: folder.path)
        }
        defer {
            try? setWritable(true)
            try? FileManager.default.removeItem(at: folder)
        }
        let url = folder.appendingPathComponent("transcript-history.json"), first = HistoryStore(storageURL: url)
        for number in 0..<3 { try await first.append(entry: Self.entry(number)) }
        let before = await first.recent(limit: 10), id = before[1].id
        if change == .undoFix {
            _ = try await first.applyWordFix(entryID: id, original: "two", occurrence: 0, replacement: "too", appliesToFuture: false)
        }
        // Opened again, because a file keeps whole seconds.
        let store = HistoryStore(storageURL: url), kept = await store.recent(limit: 10)
        try setWritable(false)
        await #expect(throws: (any Error).self) {
            switch change {
            case .append: try await store.append(entry: Self.entry(9))
            case .delete: try await store.delete(entryID: id)
            case .deleteAll: try await store.deleteAll()
            case .fixWord: _ = try await store.applyWordFix(entryID: id, original: "two", occurrence: 0, replacement: "too", appliesToFuture: false)
            case .undoFix: _ = try await store.undoLastWordFix(entryID: id)
            }
        }
        #expect(await store.recent(limit: 10) == kept)
        try setWritable(true)
        #expect(await HistoryStore(storageURL: url).recent(limit: 10) == kept)
    }
}
