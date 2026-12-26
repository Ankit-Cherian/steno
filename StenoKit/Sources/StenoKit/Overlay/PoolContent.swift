#if os(macOS)
import AppKit

/// What the overlay draws for one presentation: the shape of the pool of ink, and what stands in
/// it and beside it.
struct PoolContent: Equatable {
    enum Shape: Equatable {
        /// Listening: the surface moves with the voice, and the live words fill the pool.
        case voice
        /// Transcribing: everything gathers into one drop.
        case gathered
        /// Words that say what happened.
        case message
    }

    enum Symbol: Equatable {
        case sent, caution, microphoneOff, noSpeech

        var name: String {
            switch self {
            case .sent: "arrow.right"
            case .caution: "exclamationmark.triangle.fill"
            case .microphoneOff: "mic.slash.fill"
            case .noSpeech: "waveform.slash"
            }
        }

        var color: UInt32 {
            switch self {
            case .caution, .microphoneOff: StenoStatusColor.caution
            case .sent, .noSpeech: StenoStatusColor.noticeText
            }
        }
    }

    var shape: Shape
    /// Gray, without the feather: a notice or a problem. The chosen color means working, or done.
    var isNotice = false
    var symbol: Symbol?
    var title: String?
    /// The words after the title: why a copy was made.
    var secondary: String?
    /// The app a result went to, drawn with its icon when it has one.
    var appName: String?
    var showsAppIcon = false
    /// The first line of what was inserted, under the title. Present only when the words may show.
    var detail: String?
    var keyHint: String?
    var action: String?
    /// In a drop of its own beside the pool.
    var time: String?
    var isCountdown = false
    var showsStop = false
    var showsDiscard = false
    /// Holds live words, so its side edges can be pulled and it can fold.
    var resizes = false
    /// Folded to the form without words.
    var isMini = false

    var showsFeather: Bool { !isNotice }

    /// - Parameters:
    ///   - words: the first line of the inserted words, when they may show.
    ///   - arrived: the text cursor showed that the words are in the field.
    static func make(
        for p: OverlayPresentation, result: OverlayResult? = nil, words: String? = nil, arrived: Bool = false
    ) -> PoolContent {
        var content = PoolContent(shape: .message)
        content.keyHint = p.keyHint
        content.action = p.action?.title
        content.showsStop = p.showsStop
        content.showsDiscard = p.showsDiscard
        switch p.kind {
        case .listening:
            content.shape = .voice
            content.time = p.time
            content.isCountdown = p.isCountdown
        case .transcribing:
            content.shape = .gathered
        case .inserted, .sent:
            content.isNotice = p.kind == .sent && !arrived
            content.symbol = content.isNotice ? .sent : nil
            content.title = p.label
            guard !p.isBrief else { break }
            content.detail = words
            if words == nil, case .inserted(let appName, let method)? = result {
                content.title = method.announcement()
                content.appName = appName
            }
        case .copied:
            content.title = "Copied"
            if case .copied(let reason)? = result { content.secondary = reason.detail }
        case .problem, .microphoneProblem, .noSpeech, .notice:
            content.isNotice = true
            content.title = p.label
            content.symbol = switch p.kind {
            case .problem: .caution
            case .microphoneProblem: .microphoneOff
            case .noSpeech: .noSpeech
            default: nil
            }
        case .discarded:
            content.isNotice = true
            content.title = "Discarded"
        }
        return content
    }

    /// The words that may show under a result. Only a result that already names what happened
    /// carries them, and only when the presenter was offered some.
    static func insertedLine(for state: OverlayState, offered: String?) -> String? {
        guard case .result(.inserted, showsWords: true) = state else { return nil }
        return DictationResultPresentation.insertedWordsLine(of: offered)
    }
}
#endif
