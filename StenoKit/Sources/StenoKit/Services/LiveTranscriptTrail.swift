import Foundation

/// The words a live preview shows, from the first one spoken. Display only: the inserted text is
/// always a fresh decode of the finished recording.
public struct LiveTranscriptWords: Sendable, Equatable {
    /// Words that no longer change, oldest first. Runs are only ever added at the end.
    public let settled: [String]
    /// The words after them, which the next preview may still revise.
    public let recent: String

    public init(settled: [String] = [], recent: String = "") {
        self.settled = settled
        self.recent = recent
    }

    public var text: String { settled.joined() + recent }
    public var isEmpty: Bool { settled.isEmpty && recent.isEmpty }
}

/// Follows a preview decoder that hears only the last few seconds, and keeps what it said before.
///
/// Two facts keep a word from being lost or shown twice. A word already on screen when the
/// decoder's window begins was spoken before that window, so it settles for good. The words shown
/// since then are in the window too, so the new decode is lined up with them word by word and takes
/// over from the first word they share. An update reads only the window, so it costs the same after
/// half an hour as after a minute.
struct LiveTranscriptTrail: Sendable {
    /// How much sound the preview decoder hears at once: 12 seconds at 16 kHz.
    static let windowSamples: UInt64 = 12 * 16_000
    /// Settled words leave in runs of this many, so half an hour is a short list.
    private static let settledRun = 40
    /// Shared words needed before two decodes count as the same speech.
    private static let minimumShared = 3

    private struct Word: Sendable {
        var text: String
        /// The word without case or punctuation, for matching.
        var key: String
        /// Whether a space goes before it. A window's first word gets one unless its script has none.
        var spaced: Bool
        /// The audio position when it was first on screen. It was spoken before that.
        var shownAt: UInt64
    }

    private(set) var settled: [String] = []
    private var recent: [Word] = []

    var words: LiveTranscriptWords {
        LiveTranscriptWords(settled: settled, recent: Self.text(recent[...], continues: !settled.isEmpty))
    }

    /// Takes in the decode of the sound up to `watermark`, in samples.
    mutating func update(window text: String, watermark: UInt64) {
        let decoded = Self.words(in: text, shownAt: watermark)
        guard !decoded.isEmpty else { return }
        guard watermark > Self.windowSamples || !settled.isEmpty else {
            // The window still reaches back to the first word.
            recent = decoded
            return
        }
        let windowStart = watermark > Self.windowSamples ? watermark - Self.windowSamples : 0
        let first = recent.firstIndex { $0.shownAt > windowStart } ?? recent.count
        recent = Array(recent[..<first]) + Self.join(Array(recent[first...]), decoded)
        settle(before: windowStart)
    }

    /// Hands over the words spoken before the window, a run at a time.
    private mutating func settle(before windowStart: UInt64) {
        let ready = recent.firstIndex { $0.shownAt > windowStart } ?? recent.count
        guard ready >= Self.settledRun else { return }
        settled.append(Self.text(recent[..<ready], continues: !settled.isEmpty))
        recent.removeFirst(ready)
    }

    // MARK: Lining up two decodes

    private static func join(_ shown: [Word], _ decoded: [Word]) -> [Word] {
        guard !shown.isEmpty else { return decoded }
        let shared = sharedWords(shown, decoded)
        guard shared.count >= min(minimumShared, shown.count, decoded.count), let start = shared.first else {
            // The same sound, heard as other words: the new decode replaces them, unless it is too
            // short to be the whole window. A later, fuller decode then takes its place.
            return decoded.count * 2 < shown.count ? shown + decoded : decoded
        }
        // Whatever the new decode has before the first shared word is a cut or reheard version of
        // words already on screen.
        var joined = decoded
        for pair in shared { joined[pair.decoded].shownAt = min(joined[pair.decoded].shownAt, shown[pair.shown].shownAt) }
        joined[start.decoded].spaced = shown[start.shown].spaced
        // A word was spoken before every word after it.
        for index in joined.indices.dropLast().reversed() {
            joined[index].shownAt = min(joined[index].shownAt, joined[index + 1].shownAt)
        }
        return Array(shown[..<start.shown]) + joined[start.decoded...]
    }

    /// The best run of words the two have in common, in order, allowing for words heard
    /// differently in between (Smith and Waterman's local alignment).
    private static func sharedWords(_ shown: [Word], _ decoded: [Word]) -> [(shown: Int, decoded: Int)] {
        let columns = decoded.count + 1
        var scores = [Int](repeating: 0, count: (shown.count + 1) * columns)
        var best = (score: 0, row: 0, column: 0)
        func isShared(_ row: Int, _ column: Int) -> Bool { shown[row - 1].key == decoded[column - 1].key }
        for row in 1...shown.count {
            for column in 1..<columns {
                let diagonal = scores[(row - 1) * columns + column - 1] + (isShared(row, column) ? 2 : -1)
                let score = max(0, diagonal, scores[(row - 1) * columns + column] - 1, scores[row * columns + column - 1] - 1)
                scores[row * columns + column] = score
                // Of equal runs, the one nearest the end of the shown words, and earliest in the new
                // ones, so a sentence said twice stays twice.
                if score > best.score || (score == best.score && row > best.row) { best = (score, row, column) }
            }
        }
        var pairs: [(shown: Int, decoded: Int)] = []
        var (row, column) = (best.row, best.column)
        while row > 0, column > 0, scores[row * columns + column] > 0 {
            let score = scores[row * columns + column]
            if score == scores[(row - 1) * columns + column - 1] + (isShared(row, column) ? 2 : -1) {
                if isShared(row, column) { pairs.append((row - 1, column - 1)) }
                row -= 1
                column -= 1
            } else if score == scores[(row - 1) * columns + column] - 1 {
                row -= 1
            } else {
                column -= 1
            }
        }
        return pairs.reversed()
    }

    // MARK: Words

    /// Splits at spaces. A character of a script written without spaces is a word of its own.
    private static func words(in text: String, shownAt: UInt64) -> [Word] {
        var words: [Word] = []
        var current = ""
        var spaced = text.first { !$0.isWhitespace }.map { !isUnspaced($0) } ?? false
        func finish() {
            guard !current.isEmpty else { return }
            let letters = current.lowercased().filter { $0.isLetter || $0.isNumber }
            words.append(Word(text: current, key: letters.isEmpty ? current : letters, spaced: spaced, shownAt: shownAt))
            current = ""
            spaced = false
        }
        for character in text {
            if character.isWhitespace {
                finish()
                spaced = true
            } else if isUnspaced(character) {
                finish()
                current = String(character)
                finish()
            } else {
                current.append(character)
            }
        }
        finish()
        return words
    }

    /// Chinese, Japanese, Thai, Lao, Burmese and Khmer are written without spaces between words.
    private static func isUnspaced(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        switch scalar.value {
        case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF: return true
        default: return LiveWordsText.width(of: character) == 2
        }
    }

    private static func text(_ words: ArraySlice<Word>, continues: Bool) -> String {
        var text = ""
        for (offset, word) in words.enumerated() {
            if word.spaced, offset > 0 || continues { text.append(" ") }
            text.append(word.text)
        }
        return text
    }
}
