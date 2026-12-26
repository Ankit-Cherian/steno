#if os(macOS)
import AppKit
import CoreText

/// Live words set on lines. Every word is measured once, when it arrives, and the lines are found by
/// adding those widths up. An update measures only the last few words however long the dictation is,
/// and half an hour of words is set again at another width in well under a millisecond.
struct LiveWordsLayout {
    /// Text up to and including the space a line may break after.
    private struct Piece {
        /// Where it ends in the text.
        var end: Int
        /// Where its last letter ends, and where the space after it does, on one endless line.
        var ink: CGFloat
        var right: CGFloat
    }

    private(set) var width: CGFloat
    let font: NSFont
    private(set) var isRightToLeft = false

    private var text: [UInt16] = []
    private var pieces: [Piece] = []
    /// Where each line starts in the text.
    private var starts: [Int] = []

    // What no longer changes. The last settled piece still can: more letters may follow it.
    private var settledRuns = 0
    private var settledText = 0
    private var settledPieces: [Piece].Index = 0
    private var lastSettled: Piece?
    private var recent = ""

    init(width: CGFloat, font: NSFont) {
        self.width = width
        self.font = font
    }

    var count: Int { starts.count }
    /// Lines set again by the last update.
    private(set) var openCount = 0

    subscript(line: Int) -> String {
        let end = line + 1 < starts.count ? starts[line + 1] : text.count
        return String(decoding: text[starts[line]..<end], as: UTF16.self).trimmingCharacters(in: .whitespaces)
    }

    /// Where a line starts in the text, which stays true at every width.
    func start(ofLine line: Int) -> Int { starts.indices.contains(line) ? starts[line] : text.count }
    func line(at place: Int) -> Int { max(0, starts.partitioningIndex { $0 > place } - 1) }

    /// Returns false when nothing changed.
    @discardableResult
    mutating func update(_ words: LiveTranscriptWords) -> Bool {
        if words.settled.count < settledRuns { self = LiveWordsLayout(width: width, font: font) }
        guard words.settled.count > settledRuns || words.recent != recent else { return false }
        if count == 0 { isRightToLeft = LiveWordsText.isRightToLeft(words.settled.first ?? words.recent) }
        // Back to the settled words, then on from there.
        text.removeLast(text.count - settledText)
        pieces.removeLast(pieces.count - settledPieces)
        if let lastSettled { pieces[pieces.count - 1] = lastSettled }
        // A line is finished once a settled piece follows it.
        let kept = pieces.count > 1 ? pieces[pieces.count - 2].end : 0

        if words.settled.count > settledRuns {
            add(words.settled[settledRuns...])
            (settledRuns, settledText, settledPieces, lastSettled) = (words.settled.count, text.count, pieces.count, pieces.last)
        }
        recent = words.recent
        add([recent])
        while let last = starts.last, last > kept { starts.removeLast() }
        let finished = max(0, starts.count - 1)
        breakLines(from: starts.popLast() ?? 0)
        openCount = starts.count - finished
        return true
    }

    /// Sets the same words at another width.
    mutating func setWidth(_ newWidth: CGFloat) {
        guard newWidth != width else { return }
        width = newWidth
        starts.removeAll(keepingCapacity: true)
        breakLines(from: 0)
    }

    /// How many lines `text` takes.
    static func lines(of text: String, width: CGFloat, font: NSFont) -> Int {
        var layout = LiveWordsLayout(width: width, font: font)
        layout.update(LiveTranscriptWords(recent: text))
        return max(1, layout.count)
    }

    // MARK: Measuring

    private mutating func add(_ runs: some Sequence<String>) {
        var new = ""
        for run in runs { new += LiveWordsText.collapsed(run, trimsLeading: text.isEmpty && new.isEmpty) }
        guard !new.isEmpty else { return }
        // The last piece is measured again with what follows: the new words may go on with it.
        _ = pieces.popLast()
        let from = pieces.last?.end ?? 0
        let open = String(decoding: text[from...], as: UTF16.self) + new
        text += Array(new.utf16)
        let units = Array(text[from...])

        // How far each letter moves the line on. In text that runs both ways this still adds up.
        var advances = [CGFloat](repeating: 0, count: units.count)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: open, attributes: [.font: font]))
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let glyphs = CTRunGetGlyphCount(run)
            var sizes = [CGSize](repeating: .zero, count: glyphs), indices = [CFIndex](repeating: 0, count: glyphs)
            CTRunGetAdvances(run, CFRange(), &sizes)
            CTRunGetStringIndices(run, CFRange(), &indices)
            for (size, index) in zip(sizes, indices) where advances.indices.contains(index) { advances[index] += size.width }
            // Some Arabic words start with room that belongs to no letter.
            if let first = indices.first, advances.indices.contains(first) {
                advances[first] += CTRunGetTypographicBounds(run, CFRange(), nil, nil, nil) - sizes.reduce(0) { $0 + $1.width }
            }
        }

        let string = open as CFString, whole = CFRange(location: 0, length: units.count)
        let breaks = CFStringTokenizerCreate(nil, string, whole, kCFStringTokenizerUnitLineBreak, nil)
        var x = pieces.last?.right ?? 0, start = 0
        while start < units.count {
            CFStringTokenizerAdvanceToNextToken(breaks)
            let token = CFStringTokenizerGetCurrentTokenRange(breaks)
            let end = token.location == kCFNotFound || token.length == 0 ? units.count : min(units.count, token.location + token.length)
            guard end > start else { continue }
            var ink = x
            for index in start..<end {
                x += advances[index]
                if units[index] != 0x20 { ink = x }
            }
            pieces.append(Piece(end: from + end, ink: ink, right: x))
            start = end
        }
    }

    // MARK: Lines

    private mutating func breakLines(from first: Int) {
        guard !text.isEmpty else { return }
        var start = first, index = pieces.partitioningIndex { $0.end > first }
        while start < text.count {
            starts.append(start)
            let begins = index > 0 ? pieces[index - 1].end : 0
            var left = index > 0 ? pieces[index - 1].right : 0
            if start > begins || pieces[index].ink - left > width + 0.001 {
                // Too long for a line, or the rest of a piece that was: it breaks between letters.
                let rest = NSAttributedString(string: String(decoding: text[start..<pieces[index].end], as: UTF16.self), attributes: [.font: font])
                let fits = CTTypesetterSuggestClusterBreak(CTTypesetterCreateWithAttributedString(rest), 0, Double(width))
                let long = CTLineCreateWithAttributedString(rest), size = CTLineGetTypographicBounds(long, nil, nil, nil)
                if size - CTLineGetTrailingWhitespaceWidth(long) > width + 0.001, fits < rest.length {
                    start += max(1, fits)
                    continue
                }
                left = pieces[index].right - size
            }
            repeat { index += 1 } while index < pieces.count && pieces[index].ink - left <= width + 0.001
            start = pieces[index - 1].end
        }
    }
}

private extension Array {
    /// The first index whose element is past the point where `isAfter` turns true. The array is in order.
    func partitioningIndex(_ isAfter: (Element) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if isAfter(self[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

/// Which line is at the top of the pool. A full pool moves up by half its lines, so the other half
/// stays put to read.
struct LiveWordsPage: Equatable {
    private(set) var liveTop = 0
    /// Where the reader scrolled to, or nil while following the voice.
    private(set) var readTop: CGFloat?

    var top: CGFloat { readTop ?? CGFloat(liveTop) }
    var isReadingBack: Bool { readTop != nil }

    init() {}

    /// The words were set again, at another width or size: the newest are on the last line of a full
    /// pool, or `reading` is still at the top.
    init(lines count: Int, capacity: Int, reading: CGFloat? = nil) {
        liveTop = max(0, count - capacity)
        if let reading, reading < CGFloat(liveTop) { readTop = max(0, reading) }
    }

    mutating func follow(lines count: Int, capacity: Int) {
        let half = max(1, capacity / 2)
        let page = max(0, (count - capacity + half - 1) / half * half)
        // A revision that drops a line doesn't turn the page back, unless nothing would show.
        liveTop = page > liveTop || liveTop >= count ? page : liveTop
        if let readTop, readTop >= CGFloat(liveTop) { self.readTop = nil }
    }

    /// Scrolls by `lines`, up when negative. Reaching the newest words follows the voice again.
    mutating func scroll(by lines: CGFloat) {
        let target = max(0, top + lines)
        readTop = target >= CGFloat(liveTop) ? nil : target
    }

    mutating func backToLive() { readTop = nil }
}
#endif
