import Foundation
import StenoKit

/// The timed steps the reader actually shows. Older dictations may lack any of them.
struct WhatHappenedSummary: Equatable {
    struct Step: Equatable, Identifiable {
        let name: String
        let time: String
        let detail: String
        var id: String { name }
    }

    let verb: String
    let afterRelease: String?
    let steps: [Step]

    init?(entry: TranscriptEntry, appName: String) {
        guard let record = entry.record else { return nil }
        let target = record.appName ?? appName
        let delivery = entry.delivery
        let detail: String
        switch delivery {
        case .inserted: (verb, detail) = ("Written", "Into \(target)")
        case .sent: (verb, detail) = (delivery.title, "Into \(target)")
        case .pasteSent: (verb, detail) = (delivery.title, "To \(target)")
        case .copied: (verb, detail) = ("Copied", "To the clipboard")
        case .notPasted: (verb, detail) = ("Transcribed", "Clipboard changed")
        case .unconfirmed: (verb, detail) = ("Finished", "Check \(target)")
        case .failed, .noSpeech: (verb, detail) = ("Finished", "")
        }
        var rows: [Step] = []
        func add(_ name: String, _ duration: Int?, _ detail: String) {
            guard let duration, duration >= 0 else { return }
            rows.append(Step(name: name, time: Self.timeText(duration), detail: detail))
        }
        add("Heard", record.recordingMS, record.microphoneName ?? "")
        add("Transcribed", record.transcriptionMS, record.modelName.map { "\($0) model" } ?? "")
        add("Cleaned up", record.cleanupMS, Self.cleanupDetail(record))
        add(delivery.title, record.insertionMS, detail)
        afterRelease = Self.millisecondsAfterRelease(record).map(Self.timeText)
        guard !rows.isEmpty || afterRelease != nil else { return nil }
        steps = rows
    }

    /// Stop to delivery includes time between steps. Only fall back to a complete set of timings.
    static func millisecondsAfterRelease(_ record: DictationRecord) -> Int? {
        if let total = record.endToEndMS, total >= 0 { return total }
        var sum = 0
        for part in [record.transcriptionMS, record.cleanupMS, record.insertionMS] {
            guard let part, part >= 0, part <= Int.max - sum else { return nil }
            sum += part
        }
        return sum
    }

    static func timeText(_ milliseconds: Int) -> String {
        if milliseconds < 100 { return "under 0.1 s" }
        let tenths = (Double(milliseconds) / 100).rounded()
        if tenths < 600 { return String(format: "%.1f s", tenths / 10) }
        let total = Int((Double(milliseconds) / 1_000).rounded())
        let minutes = total / 60, seconds = total % 60
        return seconds == 0 ? "\(minutes) min" : "\(minutes) min \(seconds) s"
    }

    static func cleanupDetail(_ record: DictationRecord) -> String {
        if record.cleanupComparisonSkipped == true { return "Not compared" }
        let changes = record.cleanupChanges ?? []
        let count = max(changes.count, record.cleanupChangeCount ?? 0)
        if count == 0 { return "No changes" }
        guard count <= 2, count == changes.count else { return count == 1 ? "1 change" : "\(count) changes" }
        let text = changes.map { change in
            switch change.kind {
            case "removed": "removed \(quoted(change.before))"
            case "added": "added \(quoted(change.after))"
            case "replaced": "changed \(quoted(change.before)) to \(quoted(change.after))"
            default: "changed text"
            }
        }.joined(separator: ", ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    private static func quoted(_ text: String?) -> String {
        switch text?.trimmingCharacters(in: .whitespaces) {
        case ".": return "a period"
        case ",": return "a comma"
        case "?": return "a question mark"
        case let value?: return "“\(value)”"
        case nil: return "text"
        }
    }
}
