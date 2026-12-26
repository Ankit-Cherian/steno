import Foundation
import Testing
@testable import StenoKit

@Suite("Live words over a long dictation")
struct LiveTranscriptTrailTests {
    private static let second: UInt64 = 16_000

    @Test("A restarted window keeps the words already on screen")
    func restartKeepsShownWords() {
        var trail = LiveTranscriptTrail()
        trail.update(window: "Alpha beta gamma delta epsilon zeta", watermark: 11 * Self.second)
        // Nothing was said for a while, so the next window has none of those words in it.
        trail.update(window: "Completely different words", watermark: 40 * Self.second)
        #expect(trail.words.text == "Alpha beta gamma delta epsilon zeta Completely different words")
    }

    @Test("Overlapping windows show every word once, whatever the case or punctuation")
    func overlapShowsWordsOnce() {
        var trail = LiveTranscriptTrail()
        trail.update(window: "The garden opens at nine, so the volunteers arrive", watermark: 11 * Self.second)
        // The first word is cut by the window, and two others are heard differently.
        trail.update(window: "arden opens at 9 so the volunteers arrive. By half past", watermark: 14 * Self.second)
        #expect(trail.words.text == "The garden opens at 9 so the volunteers arrive. By half past")
    }

    @Test("A sentence said twice stays twice")
    func repeatedSentenceIsKept() {
        var trail = LiveTranscriptTrail()
        trail.update(window: "Check the north gate now", watermark: 11 * Self.second)
        trail.update(window: "Check the north gate now check the north gate now", watermark: 13 * Self.second)
        #expect(trail.words.text == "Check the north gate now check the north gate now")
    }

    @Test("One short bad decode doesn't take the words away, and the next good one replaces it")
    func shortDecodeDoesNotErase() {
        var trail = LiveTranscriptTrail()
        let shown = "Move the raised beds back about two feet and the problem goes away"
        trail.update(window: shown, watermark: 11 * Self.second)
        trail.update(window: "Thanks", watermark: 13 * Self.second)
        #expect(trail.words.text.hasPrefix(shown))
        trail.update(window: "beds back about two feet and the problem goes away before spring", watermark: 14 * Self.second)
        #expect(trail.words.text == shown + " before spring")
    }

    @Test("Words without spaces between them join as they are written")
    func unspacedScript() {
        var trail = LiveTranscriptTrail()
        trail.update(window: "今日は良い天気です", watermark: 11 * Self.second)
        trail.update(window: "良い天気ですね散歩に", watermark: 14 * Self.second)
        #expect(trail.words.text == "今日は良い天気ですね散歩に")
    }

    @Test("Thirty minutes of revised windows keep every word, once and in order")
    func halfAnHour() {
        var rehearsal = LongDictation(minutes: 30)
        var trail = LiveTranscriptTrail()
        var previous: [String] = []
        rehearsal.eachWindow { window, watermark in
            trail.update(window: window, watermark: watermark)
            let now = trail.words.settled
            #expect(now.starts(with: previous), "settled words changed")
            previous = now
        }
        let shown = LongDictation.keys(trail.words.text)
        #expect(trail.words.text.utf8.count > 16 * 1_024)
        // Every spoken word carries its own number, so a missing or doubled one is certain.
        #expect(Set(shown).count == shown.count, "a word shows twice")
        #expect(shown == shown.sorted(), "words are out of order")
        let missing = Set(0..<rehearsal.spokenCount).subtracting(shown)
        // A word the decoder misheard as it left the window stays misheard, but keeps its place. The
        // last word of all hasn't been decoded yet.
        let misheard = trail.words.text.split(separator: " ").filter { $0 == "hmm" || $0 == "um" }.count
        #expect(shown.count + misheard >= rehearsal.spokenCount - 1, "a word is missing")
        #expect(misheard < rehearsal.spokenCount / 50)
        #expect(trail.words.recent.utf8.count < 2_000)
    }

    @Test("An update costs the same in the last minute as in the first")
    func flatCost() {
        var rehearsal = LongDictation(minutes: 30)
        var trail = LiveTranscriptTrail()
        var times: [Duration] = []
        rehearsal.eachWindow { window, watermark in
            let before = Self.workDone()
            trail.update(window: window, watermark: watermark)
            times.append(Self.workDone() - before)
        }
        let minute = times.count / 30
        func median(_ slice: ArraySlice<Duration>) -> Duration { slice.sorted()[slice.count / 2] }
        let early = median(times[minute..<(2 * minute)]), late = median(times.suffix(minute))
        #expect(late < early * 2, "\(early) early, \(late) late")
    }

    /// The processor time this thread has used, which other tests running at once don't add to.
    private static func workDone() -> Duration {
        .nanoseconds(Int64(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)))
    }
}

/// A made-up dictation heard through a 12-second window, with a preview decoder's usual faults: a
/// first word cut in half, a last word guessed wrong and a word misheard now and then.
struct LongDictation {
    private let spoken: [(word: String, end: Double)]
    private let length: Double
    private var random = SplitMix(state: 7)
    var spokenCount: Int { spoken.count }

    init(minutes: Double) {
        length = minutes * 60
        let names = ["garden", "volunteer", "ladder", "table", "north", "path", "water", "music", "permit", "coffee"]
        spoken = (0..<Int(length * 2.5)).map { ("\(names[$0 % names.count])\($0)", Double($0 + 1) / 2.5) }
    }

    mutating func eachWindow(_ body: (String, UInt64) -> Void) {
        var now = 0.5
        while now <= length {
            let heard = spoken.filter { $0.end > now - 12 && $0.end <= now - 0.1 }
            var words = heard.map(\.word)
            if now > 12, let first = words.first { words[0] = String(first.suffix(3)) + "x" }
            if words.count > 6, random.next() % 3 == 0 { words[words.count - 1] = "um" }
            if words.count > 6, random.next() % 5 == 0 { words[Int(random.next() % UInt64(words.count - 3)) + 1] = "hmm" }
            if !words.isEmpty { body(words.joined(separator: " "), UInt64(now * 16_000)) }
            now += 0.5
        }
    }

    /// The numbers the words carry, in the order shown.
    static func keys(_ text: String) -> [Int] {
        text.split(separator: " ").compactMap { word in
            word.last == "x" ? nil : Int(word.drop { !$0.isNumber })
        }
    }

    private struct SplitMix {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}
