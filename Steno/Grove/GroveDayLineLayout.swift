import Foundation
import StenoKit

/// One dictation, as the day line needs it.
struct GroveDayLineEntry: Equatable {
    let id: UUID
    let time: Date
    let words: Int
    /// Only for the lengths of its words, which shape its bars on a light day.
    let text: String
    /// Its words didn't go in, or nothing shows that they did. Its bars are broken in the middle.
    let isSplit: Bool

    init(id: UUID, time: Date, words: Int, text: String, isSplit: Bool) {
        self.id = id
        self.time = time
        self.words = words
        self.text = text
        self.isSplit = isSplit
    }

    init(_ entry: TranscriptEntry) {
        self.init(id: entry.id, time: entry.createdAt, words: entry.wordCount, text: entry.displayText,
                  isSplit: Self.isSplit(entry.delivery))
    }

    /// A sent paste is whole: Steno did all it could, as History says. No speech is whole too:
    /// there was nothing to insert.
    static func isSplit(_ delivery: DictationDelivery) -> Bool {
        switch delivery {
        case .copied, .notPasted, .unconfirmed, .failed: true
        case .inserted, .sent, .pasteSent, .noSpeech: false
        }
    }
}

/// Where everything on the day line goes at rest, in points along the line.
///
/// A dictation is a group of bars: more words, more bars and taller ones. The bars come from the
/// lengths of the words, never from the sound of the voice. Quiet time is folded down, so four
/// dictations fill the line as well as three hundred. On a day with more dictations than fit
/// side by side each is one bar, closer to its neighbors the faster they were made, and bars
/// that would touch are shared.
struct GroveDayLineLayout {
    struct Item: Equatable {
        var start: CGFloat
        var end: CGFloat
        /// Of the full height, 0...1.
        let height: CGFloat
        /// The height of each of its bars, of the item's own height.
        let bars: [CGFloat]
        let run: Int
        let isSplit: Bool

        var middle: CGFloat { (start + end) / 2 }
    }

    /// Dictations with no more than a quarter of an hour between them.
    struct Run: Equatable {
        var start: CGFloat
        var end: CGFloat
        let items: ClosedRange<Int>
    }

    /// A break of more than this starts a new run.
    static let quiet: TimeInterval = 15 * 60
    static let leading: CGFloat = 16
    /// Room at the end for the quill.
    static let quillRoom: CGFloat = 58
    /// The narrowest a bar's place gets before neighbors share one.
    static let narrowest: CGFloat = 3
    /// Neighbors in one place are drawn apart once each has this much room.
    static let roomToPart: CGFloat = 2.7

    let entries: [GroveDayLineEntry]
    let width: CGFloat
    private(set) var items: [Item] = []
    private(set) var runs: [Run] = []
    /// The dictations drawn in each place, in order. More than one share a bar.
    private(set) var places: [ClosedRange<Int>] = []
    private(set) var end: CGFloat = leading
    private(set) var barWidth: CGFloat = 3
    /// More dictations than fit side by side.
    private(set) var isDense = false
    /// The extra room each dictation before this one takes when the line is spread, and in all.
    private var roomBefore: [CGFloat] = []
    private var allRoom: CGFloat = 0

    init(entries: [GroveDayLineEntry], width: CGFloat) {
        self.entries = entries
        self.width = width
        guard !entries.isEmpty else { return }
        place()
        measureRoom()
    }

    // MARK: Placing

    private mutating func place() {
        let count = entries.count, n = CGFloat(count)
        let room = max(60, width - Self.leading - Self.quillRoom)
        let groups = Self.groups(entries)
        let quietUnits = groups.dropFirst().map { group in
            1 + log2(entries[group.lowerBound].time.timeIntervalSince(entries[group.lowerBound - 1].time) / Self.quiet) * 0.45
        }.map { CGFloat($0) }
        let allUnits = quietUnits.reduce(0, +)
        let unit = allUnits > 0 ? min(46, room * 0.26 / allUnits) : 0
        let leastGap = min(10, room * 0.22 / CGFloat(groups.count))
        func gaps(_ unit: CGFloat) -> [CGFloat] { [0] + quietUnits.map { max(leastGap, $0 * unit) } }
        let restGaps = gaps(unit).reduce(0, +)

        // How many bars a dictation gets, and how far apart, so the day fills the line.
        let weights = entries.map { min(34, pow(CGFloat($0.words), 0.75)) }
        func bars(_ share: CGFloat) -> [Int] { weights.map { max(1, Int(($0 * share + 0.5).rounded(.down))) } }
        func between(_ share: CGFloat, _ pitch: CGFloat) -> CGFloat { share > 0.02 ? pitch * 1.1 : 0 }
        func length(_ share: CGFloat, _ pitch: CGFloat) -> CGFloat {
            CGFloat(bars(share).reduce(0, +)) * pitch + CGFloat(count - groups.count) * between(share, pitch) + restGaps
        }
        var share: CGFloat = 3, pitch: CGFloat = 6.4
        // A nearly empty day gets bigger bars, so one dictation still has presence.
        let wanted = room * min(0.8, 0.3 + n * 0.07)
        while length(share, pitch) < wanted, pitch < 9.6 { pitch += 0.2 }
        while length(share, pitch) < wanted, share < 4.6 { share += 0.1 }
        while length(share, pitch) > room, pitch > 4.2 { pitch -= 0.2 }
        if length(share, pitch) > room {
            var low: CGFloat = 0, high: CGFloat = 3
            for _ in 0..<18 {
                let middle = (low + high) / 2
                if length(middle, pitch) > room { high = middle } else { low = middle }
            }
            share = low
        }
        isDense = length(share, pitch) > room

        let heights = Self.heights(entries.map(\.words))
        if isDense {
            placeDense(groups, gaps: gaps(unit * 0.7), room: room, heights: heights)
            pitch = max(Self.narrowest, (room - gaps(unit * 0.7).reduce(0, +)) / n)
        } else {
            let counts = bars(share), gaps = gaps(unit), between = between(share, pitch)
            var x = Self.leading
            for (run, group) in groups.enumerated() {
                x += gaps[run]
                let start = x
                for index in group {
                    if index > group.lowerBound { x += between }
                    let wide = CGFloat(counts[index]) * pitch
                    items.append(Item(start: x, end: x + wide, height: heights[index],
                                      bars: Self.shape(entries[index].text, bars: counts[index]), run: run,
                                      isSplit: entries[index].isSplit))
                    places.append(index...index)
                    x += wide
                }
                runs.append(Run(start: start, end: x, items: group))
            }
            end = x
        }

        // Rounding can leave the line a little long or short.
        let used = end - Self.leading
        if used > room || count > 11 {
            let fit = min(1.5, room / used)
            func fitted(_ x: CGFloat) -> CGFloat { Self.leading + (x - Self.leading) * fit }
            for index in items.indices { items[index].start = fitted(items[index].start); items[index].end = fitted(items[index].end) }
            for index in runs.indices { runs[index].start = fitted(runs[index].start); runs[index].end = fitted(runs[index].end) }
            end = Self.leading + room
            pitch *= fit
        }
        barWidth = isDense ? 1.7 : max(1.6, min(5, pitch * 0.5))
    }

    /// The faster the dictations came, the closer the bars. Where they would touch, neighbors
    /// share one. One that didn't go in keeps its own bar while there is room.
    private mutating func placeDense(_ groups: [ClosedRange<Int>], gaps: [CGFloat], room: CGFloat, heights: [CGFloat]) {
        func wait(_ index: Int) -> CGFloat? {
            guard entries.indices.contains(index), index > 0 else { return nil }
            let seconds = entries[index].time.timeIntervalSince(entries[index - 1].time)
            return seconds <= Self.quiet ? CGFloat(seconds / 60) : nil
        }
        let waits = entries.indices.compactMap(wait).sorted()
        let usual = max(0.05, waits.isEmpty ? 1 : waits[waits.count / 2])
        let pace = entries.indices.map { index -> CGFloat in
            let sides = [wait(index), wait(index + 1)].compactMap { $0 }
            let mean = sides.isEmpty ? usual : sides.reduce(0, +) / CGFloat(sides.count)
            return max(0.6, min(18, pow(mean / usual, 1.15)))
        }
        let free = room - gaps.reduce(0, +), own: CGFloat = 6
        let splits = CGFloat(entries.filter(\.isSplit).count) * own
        let keepsSplitsApart = splits < free * 0.22
        func isAlone(_ index: Int) -> Bool { keepsSplitsApart && entries[index].isSplit }
        let shared = free - (keepsSplitsApart ? splits : 0)
        let allPace = max(0.001, entries.indices.reduce(0) { $0 + (isAlone($1) ? 0 : pace[$1]) })

        var x = Self.leading
        for (run, group) in groups.enumerated() {
            x += gaps[run]
            let start = x, firstPlace = places.count
            var open: ClosedRange<Int>?, openWidth: CGFloat = 0
            func close(_ places: inout [ClosedRange<Int>]) {
                guard let range = open else { return }
                if openWidth < Self.narrowest * 0.8, places.count > firstPlace, let last = places.last, !isAlone(last.lowerBound) {
                    places[places.count - 1] = last.lowerBound...range.upperBound
                } else {
                    places.append(range)
                }
                open = nil
                openWidth = 0
            }
            for index in group {
                let alone = isAlone(index), wide = alone ? own : pace[index] * shared / allPace
                if alone { close(&places) }
                items.append(Item(start: x, end: x + wide, height: heights[index], bars: [1], run: run, isSplit: entries[index].isSplit))
                x += wide
                if alone {
                    places.append(index...index)
                } else {
                    open = (open?.lowerBound ?? index)...index
                    openWidth += wide
                    if openWidth >= Self.narrowest { places.append(open!); open = nil; openWidth = 0 }
                }
            }
            close(&places)
            runs.append(Run(start: start, end: x, items: group))
        }
        end = x
    }

    private static func groups(_ entries: [GroveDayLineEntry]) -> [ClosedRange<Int>] {
        var groups: [ClosedRange<Int>] = []
        for index in entries.indices {
            if let last = groups.last, entries[index].time.timeIntervalSince(entries[index - 1].time) <= quiet {
                groups[groups.count - 1] = last.lowerBound...index
            } else {
                groups.append(index...index)
            }
        }
        return groups
    }

    /// A few dictations can all be tall. Many can't, or height stops saying anything: then
    /// ordinary ones stay low and a long one climbs well above them.
    private static func heights(_ words: [Int]) -> [CGFloat] {
        let sorted = words.sorted().map { CGFloat($0) }, count = sorted.count, last = CGFloat(count - 1)
        let tallEnough = max(count < 6 ? 22 : 40, min(330, sorted[Int(last * 0.95)]))
        let usual = max(12, sorted[Int(last * (1 - 0.1 * min(1, 260 / CGFloat(count))))])
        let longest = sorted[count - 1]
        let many = max(0, min(1, (CGFloat(count) - 60) / 180))
        return words.map { count in
            let words = CGFloat(count)
            let few = 0.2 + 0.8 * sqrt(min(1, words / tallEnough))
            let busy = words <= usual ? 0.05 + 0.33 * pow(words / usual, 0.6)
                : 0.38 + 0.62 * log(words / usual) / max(log(longest / usual), log(4))
            return few * (1 - many) + busy * many
        }
    }

    /// The bars of one group: the words' own lengths, eased at both ends.
    private static func shape(_ text: String, bars: Int) -> [CGFloat] {
        guard bars > 1 else { return [1] }
        let words: [Substring] = text.split(maxSplits: 400) { $0.isWhitespace }
        let lengths = words.prefix(400).map { CGFloat($0.count) }
        guard !lengths.isEmpty else { return Array(repeating: 1, count: bars) }
        let count = lengths.count
        let heights = (0..<bars).map { bar -> CGFloat in
            let first = min(count - 1, bar * count / bars), past = min(count, max(first + 1, (bar + 1) * count / bars))
            let mean = lengths[first..<past].reduce(0, +) / CGFloat(past - first)
            // A word drawn as several bars rises to its middle one.
            let within = bars > count
                ? 0.82 + 0.18 * cos((CGFloat(bar) * CGFloat(count) / CGFloat(bars) - CGFloat(first) - 0.5) * .pi) : 1
            return (0.34 + 0.66 * min(1, mean / 8)) * within * (0.62 + 0.38 * sin(.pi * (CGFloat(bar) + 0.5) / CGFloat(bars)))
        }
        let top = heights.max() ?? 1
        return heights.map { $0 / top }
    }

    /// The same line on its way from where its dictations were, `share` of the way there. One that
    /// was not there before starts at the old end.
    func moved(from old: [ClosedRange<CGFloat>], end oldEnd: CGFloat, by share: CGFloat) -> GroveDayLineLayout {
        func between(_ from: CGFloat, _ to: CGFloat) -> CGFloat { from + (to - from) * share }
        var moved = self
        // The dictations that were there are the last ones before the new one.
        let offset = items.count - 1 - old.count
        for (index, item) in items.enumerated().dropFirst(max(0, offset)).dropLast() {
            let from = old[index - offset]
            moved.items[index].start = between(from.lowerBound, item.start)
            moved.items[index].end = between(from.upperBound, item.end)
        }
        for (index, run) in runs.enumerated() {
            moved.runs[index].start = moved.items[run.items.lowerBound].start
            moved.runs[index].end = moved.items[run.items.upperBound].end
        }
        moved.end = max(moved.items.last?.end ?? 0, between(oldEnd, end))
        moved.measureRoom()
        return moved
    }

    // MARK: Finding

    /// The dictation nearest to `x`.
    func nearest(to x: CGFloat) -> Int? {
        guard !items.isEmpty else { return nil }
        var low = 0, high = items.count - 1
        while low < high {
            let middle = (low + high) / 2
            if items[middle].end < x { low = middle + 1 } else { high = middle }
        }
        if low > 0, x < items[low].start, x - items[low - 1].end < items[low].start - x { return low - 1 }
        return low
    }

    /// The place `index` is drawn in.
    func place(of index: Int) -> ClosedRange<Int> {
        var low = 0, high = places.count - 1
        while low < high {
            let middle = (low + high) / 2
            if places[middle].upperBound < index { low = middle + 1 } else { high = middle }
        }
        return places[low]
    }

    // MARK: Spreading

    private static func spread(_ item: Item) -> CGFloat { max(1.22, 9 / max(0.05, item.end - item.start)) }

    private mutating func measureRoom() {
        var room: CGFloat = 0
        roomBefore = items.map { item in
            defer { room += (item.end - item.start) * (Self.spread(item) - 1) }
            return room
        }
        allRoom = room
    }

    /// The extra room everything up to `x` takes when the line is spread.
    private func room(at x: CGFloat) -> CGFloat {
        var low = 0, high = items.count
        while low < high {
            let middle = (low + high) / 2
            if items[middle].start <= x { low = middle + 1 } else { high = middle }
        }
        guard low > 0 else { return 0 }
        let item = items[low - 1]
        return roomBefore[low - 1] + (min(x, item.end) - item.start) * (Self.spread(item) - 1)
    }

    /// Pointing spreads the dictations near a point to the same width each, however packed that
    /// part is, and squeezes the rest of the line a little. Empty stretches don't grow, and the
    /// point itself never moves.
    struct Lens {
        fileprivate let layout: GroveDayLineLayout
        let center: CGFloat
        private let amount: CGFloat, most: CGFloat, atCenter: CGFloat
        private let before: (scale: CGFloat, spread: CGFloat), after: (scale: CGFloat, spread: CGFloat)

        fileprivate init?(_ layout: GroveDayLineLayout, center: CGFloat, amount: CGFloat) {
            guard amount > 0.001, !layout.items.isEmpty else { return nil }
            self.layout = layout
            self.center = center
            self.amount = amount
            most = layout.isDense ? 84 : 34
            atCenter = layout.room(at: center)
            let most = most
            func side(_ length: CGFloat, _ room: CGFloat) -> (CGFloat, CGFloat) {
                let length = max(1, length), extra = Self.extra(room, amount, most)
                return (length / (length + min(length * 0.6, extra)), min(1, length * 0.6 / max(0.01, extra)))
            }
            before = side(center - GroveDayLineLayout.leading, atCenter)
            after = side(max(layout.end, GroveDayLineLayout.leading + 1) - center, layout.allRoom - atCenter)
        }

        private static func extra(_ room: CGFloat, _ amount: CGFloat, _ most: CGFloat) -> CGFloat {
            most * (1 - exp(-abs(room) * amount / most))
        }

        func callAsFunction(_ x: CGFloat) -> CGFloat {
            let extra = Self.extra(layout.room(at: x) - atCenter, amount, most)
            return x < center ? center - before.scale * (center - x + extra * before.spread)
                : center + after.scale * (x - center + extra * after.spread)
        }
    }

    func lens(at center: CGFloat, amount: CGFloat) -> Lens? { Lens(self, center: center, amount: amount) }

    /// How far the pointer moves inside a spread before the spread follows it.
    var lensReach: CGFloat { isDense ? 46 : 26 }

    // MARK: Times

    struct TimeMark: Equatable {
        let date: Date
        /// At rest.
        let x: CGFloat
        let weight: Double
    }

    /// The times worth writing under the line, the most useful first: where each run began,
    /// after the longest breaks first, then round times inside a long run.
    func timeMarks(timeZone: TimeZone = .current) -> [TimeMark] {
        var marks: [TimeMark] = []
        for (index, run) in runs.enumerated() {
            let from = entries[run.items.lowerBound].time, to = entries[run.items.upperBound].time
            let broke = index == 0 ? .infinity : from.timeIntervalSince(entries[run.items.lowerBound - 1].time) / 60
            marks.append(TimeMark(date: from, x: run.start, weight: broke))
            let minutes = to.timeIntervalSince(from) / 60
            let step: TimeInterval = (minutes > 100 ? 60 : minutes > 25 ? 15 : 5) * 60
            var item = run.items.lowerBound
            var round = Self.roundTime(after: from.addingTimeInterval(60), step: step, timeZone: timeZone)
            while round < to {
                while entries[item].time < round { item += 1 }
                if entries[item].time.timeIntervalSince(round) <= step * 0.3 {
                    let onTheHour = Self.roundTime(after: round, step: 3_600, timeZone: timeZone) == round
                    marks.append(TimeMark(date: round, x: items[item].start, weight: onTheHour ? 6 : 1))
                }
                round = Self.roundTime(after: round.addingTimeInterval(1), step: step, timeZone: timeZone)
            }
        }
        return marks.enumerated().sorted { ($1.element.weight, $0.offset) < ($0.element.weight, $1.offset) }.map(\.element)
    }

    /// The first time at or after `date` that is a whole `step` on the clock on the wall.
    private static func roundTime(after date: Date, step: TimeInterval, timeZone: TimeZone) -> Date {
        let offset = TimeInterval(timeZone.secondsFromGMT(for: date))
        return Date(timeIntervalSinceReferenceDate: ((date.timeIntervalSinceReferenceDate + offset) / step).rounded(.up) * step - offset)
    }
}
