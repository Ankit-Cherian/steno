import Foundation

public typealias SessionID = UUID

public struct TranscriptSegment: Sendable, Codable, Equatable {
    public var startMS: Int
    public var endMS: Int
    public var text: String
    public var confidence: Double?

    public init(startMS: Int, endMS: Int, text: String, confidence: Double? = nil) {
        self.startMS = startMS
        self.endMS = endMS
        self.text = text
        self.confidence = confidence
    }
}

public struct RawTranscript: Sendable, Codable, Equatable {
    public var text: String
    public var segments: [TranscriptSegment]
    public var avgConfidence: Double?
    public var durationMS: Int

    /// A bad probability can make an average look plausible. Treat the affected score as unknown.
    static func meanConfidence(_ values: [Double]) -> Double? {
        guard !values.isEmpty, values.allSatisfy({ (0...1).contains($0) }) else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    public init(
        text: String,
        segments: [TranscriptSegment] = [],
        avgConfidence: Double? = nil,
        durationMS: Int = 0
    ) {
        self.text = text
        self.segments = segments
        self.avgConfidence = avgConfidence
        self.durationMS = durationMS
    }
}

public struct TranscriptionRequest: Sendable, Codable, Equatable {
    public var languageHints: [String]
    public var appContext: AppContext?
    public var hotTerms: [String]

    public init(
        languageHints: [String] = [],
        appContext: AppContext? = nil,
        hotTerms: [String] = []
    ) {
        self.languageHints = languageHints
        self.appContext = appContext
        self.hotTerms = hotTerms
    }
}

public struct TranscriptEdit: Sendable, Codable, Equatable {
    public enum Kind: String, Sendable, Codable, Equatable {
        case fillerRemoval
        case lexiconCorrection
        case repairResolution
        case structureRewrite
        case punctuation
        case commandTransform
    }

    public var kind: Kind
    public var from: String
    public var to: String

    public init(kind: Kind, from: String, to: String) {
        self.kind = kind
        self.from = from
        self.to = to
    }
}

public struct CleanTranscript: Sendable, Codable, Equatable {
    public var text: String
    public var edits: [TranscriptEdit]
    public var removedFillers: [String]
    public var uncertaintyFlags: [String]

    public init(
        text: String,
        edits: [TranscriptEdit] = [],
        removedFillers: [String] = [],
        uncertaintyFlags: [String] = []
    ) {
        self.text = text
        self.edits = edits
        self.removedFillers = removedFillers
        self.uncertaintyFlags = uncertaintyFlags
    }
}

public enum InsertionMethod: String, Sendable, Codable, Equatable {
    case direct
    case accessibility
    case clipboardPaste
    case none
}

public enum InsertionStatus: String, Sendable, Codable, Equatable {
    case inserted
    case copiedOnly
    case failed
    case noSpeech

    /// A status written by a newer version reads as `copiedOnly`: the text was
    /// produced, and nothing claims it reached the target app.
    public init(from decoder: Decoder) throws {
        self = try .decodeLeniently(from: decoder, fallback: .copiedOnly)
    }
}

/// The receipt Steno can show. A successful Accessibility write is acknowledged.
/// Sending keystrokes alone only tells us what Steno sent.
public enum DictationDelivery: String, Sendable {
    case inserted
    case sent
    case pasteSent = "pasted"
    case copied
    case notPasted
    /// Part of the text may already be in the editor. Never suggest a blind retry.
    case unconfirmed
    case failed
    case noSpeech
}

public enum CleanupSource: String, Sendable, Codable, Equatable {
    case localOnly
    case localSuccess
    case localFallback
}

public struct CleanupOutcome: Sendable, Codable, Equatable {
    public var source: CleanupSource
    public var warning: String?

    public init(
        source: CleanupSource,
        warning: String? = nil
    ) {
        self.source = source
        self.warning = warning
    }
}

public struct InsertResult: Sendable, Codable, Equatable {
    public var status: InsertionStatus
    public var method: InsertionMethod
    public var insertedText: String
    public var errorMessage: String?
    public var cleanupOutcome: CleanupOutcome?
    public var usageAnalyticsWarning: String?
    /// Set when the transcript couldn't be saved to History. The insertion
    /// outcome in `status` is unaffected.
    public var historyWarning: String? = nil
    /// Set when the recording stopped before the user ended it, for example
    /// because the microphone was disconnected. The text in `insertedText`
    /// covers only what was recorded.
    public var captureWarning: String? = nil
    /// True when a `.copiedOnly` clipboard insertion also sent the paste
    /// keystroke. Steno can't confirm the paste landed, so the status stays
    /// `.copiedOnly`. Use `delivery` when presenting the result.
    public var pasteAttempted: Bool?

    public var delivery: DictationDelivery {
        switch status {
        case .noSpeech: return .noSpeech
        case .failed:
            // An exhausted chain reports .none. A terminal editor write keeps
            // its method because it may have committed before losing focus.
            return method == .direct || method == .accessibility ? .unconfirmed : .failed
        case .inserted, .copiedOnly:
            if copyReason == .clipboardChanged { return .notPasted }
            if pasteAttempted == true { return .pasteSent }
            if status == .copiedOnly { return .copied }
            switch method {
            case .accessibility: return .inserted
            case .clipboardPaste: return .pasteSent
            case .direct, .none: return .sent
            }
        }
    }

    /// Why a `.copiedOnly` result was copied instead of inserted. Nil when
    /// the copy was a sent paste or the configured method.
    public var copyReason: InsertionCopyReason?
    /// True when the text was copied with the concealed marker, because it
    /// was meant for a secure field. Copies made of it later stay concealed.
    public var copyIsConcealed: Bool?
    #if os(macOS)
    /// Finds where the words landed, for the overlay. It belongs to this run and is never saved.
    public var landing: InsertionLanding?
    #endif

    private enum CodingKeys: String, CodingKey {
        case status, method, insertedText, errorMessage, cleanupOutcome, usageAnalyticsWarning, historyWarning
        case captureWarning, pasteAttempted, copyReason, copyIsConcealed
    }

    public init(
        status: InsertionStatus,
        method: InsertionMethod,
        insertedText: String,
        errorMessage: String? = nil,
        cleanupOutcome: CleanupOutcome? = nil,
        usageAnalyticsWarning: String? = nil,
        pasteAttempted: Bool? = nil,
        copyReason: InsertionCopyReason? = nil,
        copyIsConcealed: Bool? = nil
    ) {
        self.status = status
        self.method = method
        self.insertedText = insertedText
        self.errorMessage = errorMessage
        self.cleanupOutcome = cleanupOutcome
        self.usageAnalyticsWarning = usageAnalyticsWarning
        self.pasteAttempted = pasteAttempted
        self.copyReason = copyReason
        self.copyIsConcealed = copyIsConcealed
    }
}

public struct CaptureChunk: Sendable, Codable, Equatable {
    public var sessionID: SessionID
    public var startedAt: Date
    public var durationMS: Int

    public init(sessionID: SessionID, startedAt: Date, durationMS: Int) {
        self.sessionID = sessionID
        self.startedAt = startedAt
        self.durationMS = durationMS
    }
}
