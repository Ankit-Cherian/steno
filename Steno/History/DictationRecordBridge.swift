import StenoKit

extension DictationDelivery {
    /// A paste goes under Sent to App even when the app gives no receipt.
    var historyFilter: HistoryFilter? {
        switch self {
        case .inserted, .sent, .pasteSent: .sent
        case .copied: .copied
        case .notPasted, .unconfirmed, .failed: .needsReview
        case .noSpeech: nil
        }
    }

    var recoveryAdvice: String? {
        switch self {
        case .notPasted, .failed: "Copy the words and paste them where you need them."
        case .unconfirmed: "Some words may already be there. Check the app before pasting again."
        case .sent, .inserted, .pasteSent, .copied, .noSpeech: nil
        }
    }

    var title: String { title(for: nil) }

    func title(for appName: String?) -> String {
        switch self {
        case .inserted: InsertionMethodKind.accessibility.announcement(appName: appName)
        case .sent: InsertionMethodKind.typed.announcement(appName: appName)
        case .pasteSent: InsertionMethodKind.pasted.announcement(appName: appName)
        case .copied: "Copied"
        case .notPasted, .failed: "Not inserted"
        case .unconfirmed: "Insertion unconfirmed"
        case .noSpeech: "No speech"
        }
    }
}

extension TranscriptEntry {
    var copyTitle: String {
        let reason = record?.copyReason.flatMap(CopyReason.init(rawValue:))
        return reason?.detail.map { "Copied · \($0)" } ?? "Copied"
    }
}
