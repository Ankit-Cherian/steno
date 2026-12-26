import Foundation
import Testing
@testable import StenoKit

@Test("A phrase is found exactly where one pattern with its boundaries built in finds it")
func phraseFindsWhatOnePatternWouldFind() throws {
    let unspaced = "[" + WordFixLocator.unspacedScalars
        .map { String(format: "\\x{%X}-\\x{%X}", $0.lowerBound, $0.upperBound) }.joined() + "]"
    let word = "[[\\p{L}\\p{N}_]--\(unspaced)]"
    /// The whole rule in one pattern, which is slow to build.
    func pattern(_ phrase: String) throws -> NSRegularExpression? {
        let parts = phrase.split(whereSeparator: \.isWhitespace).map { NSRegularExpression.escapedPattern(for: String($0)) }
        guard !parts.isEmpty, let first = phrase.first(where: { !$0.isWhitespace }),
              let last = phrase.last(where: { !$0.isWhitespace }) else { return nil }
        let start = WordFixLocator.isUnspaced(first) ? "" : "(?<!\(word))"
        let end = WordFixLocator.isUnspaced(last) ? #"(?!\p{M})"# : "(?!\(word))"
        return try NSRegularExpression(
            pattern: start + #"(?<![\p{L}\p{N}][.@/])"# + parts.joined(separator: #"\s+"#) + end + #"(?![.@/][\p{L}\p{N}])"#,
            options: [.caseInsensitive])
    }

    // Short pieces that run into each other, so edges fall in every kind of place.
    let pieces = ["a", "A", "aa", "a a", " ", "  ", "\n", "C++", "c#", ".", "@", "/", "_", "-", "7", ".NET", "net", "v1.2", "é", "e\u{301}", "\u{301}",
                  "ß", "ss", "SS", "ſ", "K", "\u{212A}", "İ", "i", "東京", "東", "京", "カ", "ก", "กิ", "👍", "👍🏽", "’", "'", ";sig", "ﬁ", "fi", "\u{345}", "ι", "\u{A0}"]
    var random = SeededGenerator(seed: 7)
    func text(_ count: ClosedRange<Int>) -> String {
        (0..<Int.random(in: count, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined()
    }
    var found = 0, blank = 0
    for _ in 0..<6_000 {
        let phrase = text(1...3)
        let whole = try pattern(phrase), quick = PhraseMatchPlanner.Phrase(phrase)
        #expect((whole == nil) == (quick == nil), "\(phrase.debugDescription)")
        guard let whole, let quick else { blank += 1; continue }
        for _ in 0..<5 {
            let source = text(0...6) + phrase + text(0...3) + phrase + text(0...6)
            let ranges = quick.ranges(in: source)
            let expected = whole.matches(in: source, range: NSRange(location: 0, length: (source as NSString).length)).map(\.range)
            #expect(ranges == expected, "\(phrase.debugDescription) in \(source.debugDescription)")
            found += ranges.count
        }
    }
    #expect(found > 5_000 && blank > 50)
}
