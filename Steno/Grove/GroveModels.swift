import Foundation
import StenoKit

/// One chip under a dictation: "Copied · App changed", "Not inserted".
struct GroveEntryChip: Equatable, Identifiable {
    enum Tone: Equatable { case ok, caution, quiet }

    var text: String
    var systemImage: String
    var tone: Tone
    var id: String { text }
    /// "Copied" for "Copied · App changed", where there is only room for a word or two.
    var shortText: String { text.components(separatedBy: " · ")[0] }
}

/// Pure rules behind the Grove window, so the wording and the selections are testable.
enum GroveRules {
    /// "Around then" looks back this far from the selected dictation.
    static let aroundThenWindow: TimeInterval = 30 * 60
    static let aroundThenLimit = 3

    /// The dictations from the half hour before `selected`, on the same day, oldest first, at
    /// most three. When more than three qualify the three nearest to `selected` are kept, so the
    /// cards read as the lead-up to it.
    static func aroundThen(for selected: TranscriptEntry, in entries: [TranscriptEntry],
                           calendar: Calendar = .current) -> [TranscriptEntry] {
        let nearest = entries
            .filter { entry in
                let gap = selected.createdAt.timeIntervalSince(entry.createdAt)
                return entry.id != selected.id
                    && gap > 0 && gap <= aroundThenWindow
                    && calendar.isDate(entry.createdAt, inSameDayAs: selected.createdAt)
            }
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(aroundThenLimit)
        return nearest.sorted { $0.createdAt < $1.createdAt }
    }

    /// Ordinary insertions need no badge in the list.
    static func chips(for entry: TranscriptEntry) -> [GroveEntryChip] {
        var chips: [GroveEntryChip] = []
        switch entry.delivery {
        case .inserted, .sent, .noSpeech: break
        case .copied, .notPasted, .pasteSent, .unconfirmed, .failed:
            var chip = result(for: entry)
            if entry.delivery == .copied { chip.text = entry.copyTitle }
            chips.append(chip)
        }
        if entry.fixes?.isEmpty == false {
            chips.append(GroveEntryChip(text: "Fixed", systemImage: "pencil", tone: .quiet))
        }
        return chips
    }

    static func result(for entry: TranscriptEntry) -> GroveEntryChip {
        let delivery = entry.delivery
        let (icon, tone): (String, GroveEntryChip.Tone) = switch delivery {
        case .inserted: ("checkmark", .ok)
        case .sent, .pasteSent: ("arrow.right", .quiet)
        case .copied: ("doc.on.doc", .quiet)
        case .notPasted, .unconfirmed, .failed: ("exclamationmark.triangle", .caution)
        case .noSpeech: ("waveform.slash", .quiet)
        }
        return GroveEntryChip(text: delivery.title, systemImage: icon, tone: tone)
    }
}
