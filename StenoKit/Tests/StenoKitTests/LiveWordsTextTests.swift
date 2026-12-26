import Testing
@testable import StenoKit

@Suite("The newest live words")
struct LiveWordsTextTests {
    @Test("The newest live words: whitespace collapses, wide characters count double, an hour reads only its end")
    func newestLiveWords() {
        let shown = LiveWordsText.newest(stable: "Hi Dana,\n\n\nThanks ", tail: "for   the notes.", limit: 120)
        #expect(shown.stable + shown.tail == "Hi Dana, Thanks for the notes.")
        let cjk = LiveWordsText.newest(stable: String(repeating: "明天上午十点开会，", count: 40), tail: "", limit: 20)
        #expect(cjk.stable.hasPrefix("…") && cjk.stable.count <= 11)
        let hour = String(repeating: "word ", count: 40_000)
        let tail = LiveWordsText.newest(stable: hour, tail: "and the newest", limit: 60)
        #expect((tail.stable + tail.tail).hasSuffix("and the newest") && tail.stable.hasPrefix("…"))
        // A cut keeps the space between the settled words and the part that may change.
        let cut = LiveWordsText.newest(stable: String(repeating: "Send the revised draft electronically. ", count: 10),
                                       tail: "The second set", limit: 60)
        #expect((cut.stable + cut.tail).hasSuffix("electronically. The second set"))
    }
}
