#if os(macOS)
import AppKit
import Testing
@testable import StenoKit

/// Displays as the placement decision sees them. Frames are in global points, y up.
enum OverlayTestDisplays {
    /// A 16-inch MacBook Pro at its default scaled resolution: a 185 x 32 notch, a 33 pt menu bar.
    static let notched = OverlayDisplayDescriptor(
        id: 1, frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
        visibleFrame: CGRect(x: 0, y: 56, width: 1728, height: 1028),
        safeAreaTop: 32
    )
    /// The same Mac with the menu bar set to hide: the visible frame reaches the top of the screen.
    static let notchedMenuBarHidden = OverlayDisplayDescriptor(
        id: 1, frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
        visibleFrame: CGRect(x: 0, y: 56, width: 1728, height: 1061), safeAreaTop: 32
    )
    static let external = OverlayDisplayDescriptor(
        id: 3, frame: CGRect(x: 1728, y: 0, width: 2560, height: 1440),
        visibleFrame: CGRect(x: 1728, y: 0, width: 2560, height: 1415),
        safeAreaTop: 0
    )
    static let small = OverlayDisplayDescriptor(
        id: 9, frame: CGRect(x: 0, y: 0, width: 1024, height: 640), visibleFrame: CGRect(x: 0, y: 70, width: 1024, height: 545), safeAreaTop: 0
    )
    /// The Dock on the left.
    static let sideDock = OverlayDisplayDescriptor(
        id: 4, frame: CGRect(x: -1280, y: 100, width: 1280, height: 800), visibleFrame: CGRect(x: -1200, y: 100, width: 1200, height: 775), safeAreaTop: 0
    )
}

@Suite("Overlay placement")
struct OverlayPlacementTests {
    @Test("With two displays, the overlay goes on the one under the pointer")
    func underThePointer() {
        let displays = [OverlayTestDisplays.notched, OverlayTestDisplays.external]
        #expect(OverlayPlacementPolicy.resolve(displays: displays, targetPoint: CGPoint(x: 400, y: 400)) == OverlayTestDisplays.notched)
        #expect(OverlayPlacementPolicy.resolve(displays: displays, targetPoint: CGPoint(x: 3000, y: 700)) == OverlayTestDisplays.external)
    }

    @Test("The pointer on the top pixel row of the external display places the overlay on the external display")
    func pointerOnTopRowOfExternalDisplay() {
        let builtIn = OverlayDisplayDescriptor(
            id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 56, width: 1512, height: 893),
            safeAreaTop: 32
        )
        let external = OverlayDisplayDescriptor(
            id: 3, frame: CGRect(x: 1512, y: -229, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 1512, y: -229, width: 2560, height: 1415),
            safeAreaTop: 0
        )
        let displays = [builtIn, external]
        func placed(_ point: CGPoint) -> UInt32? {
            OverlayPlacementPolicy.resolve(displays: displays, targetPoint: point)?.id
        }

        #expect(placed(CGPoint(x: external.frame.midX, y: external.frame.midY)) == 3)
        #expect(placed(CGPoint(x: external.frame.midX, y: external.frame.minY)) == 3)
        #expect(placed(CGPoint(x: external.frame.minX, y: external.frame.midY)) == 3)
        #expect(placed(CGPoint(x: external.frame.maxX - 0.5, y: external.frame.midY)) == 3)
        #expect(placed(CGPoint(x: builtIn.frame.midX, y: builtIn.frame.midY)) == 1)
        // The top pixel row reports y == frame.maxY.
        #expect(placed(CGPoint(x: external.frame.midX, y: external.frame.maxY)) == 3)
        #expect(placed(CGPoint(x: builtIn.frame.midX, y: builtIn.frame.maxY)) == 1)
    }

    @Test("The pointer on the top row of the lower display of a stacked pair places the overlay on the lower display")
    func pointerOnTopRowOfLowerStackedDisplay() {
        let lower = OverlayDisplayDescriptor(
            id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 56, width: 1512, height: 893),
            safeAreaTop: 32
        )
        let upper = OverlayDisplayDescriptor(
            id: 4, frame: CGRect(x: -524, y: 982, width: 2560, height: 1440),
            visibleFrame: CGRect(x: -524, y: 982, width: 2560, height: 1415),
            safeAreaTop: 0
        )
        // Precondition: the stacked layout shares the edge the pointer sits on.
        #expect(lower.frame.maxY == upper.frame.minY)

        func placed(_ point: CGPoint, _ displays: [OverlayDisplayDescriptor]) -> UInt32? {
            OverlayPlacementPolicy.resolve(displays: displays, targetPoint: point)?.id
        }
        // The lower display's top pixel row is also the upper display's minY, whatever the list order.
        let top = CGPoint(x: 756, y: lower.frame.maxY)
        #expect(placed(top, [lower, upper]) == 1)
        #expect(placed(top, [upper, lower]) == 1)
        // Rows inside either display, and the upper display's own top row, still resolve to it.
        #expect(placed(CGPoint(x: 756, y: lower.frame.maxY - 1), [lower, upper]) == 1)
        #expect(placed(CGPoint(x: 756, y: upper.frame.minY + 1), [lower, upper]) == 4)
        #expect(placed(CGPoint(x: 756, y: upper.frame.maxY), [lower, upper]) == 4)
        // Beside the lower display, the edge still belongs to the upper one.
        #expect(placed(CGPoint(x: -100, y: lower.frame.maxY), [lower, upper]) == 4)
    }

    @Test("A cursor outside every display falls back to the first display")
    func cursorOffscreen() {
        let displays = [OverlayTestDisplays.external, OverlayTestDisplays.notched]
        #expect(OverlayPlacementPolicy.resolve(displays: displays, targetPoint: CGPoint(x: -9000, y: -9000)) == OverlayTestDisplays.external)
        #expect(OverlayPlacementPolicy.resolve(displays: displays, targetPoint: nil) == OverlayTestDisplays.external)
        #expect(OverlayPlacementPolicy.resolve(displays: [], targetPoint: .zero) == nil)
    }
}

@Suite("Overlay layout")
struct PoolLayoutTests {
    private func layout(_ content: PoolContent, lines: Int? = nil, scale: CGFloat = 13, display: OverlayDisplayDescriptor = .fallback) -> PoolLayout {
        let metrics = OverlayMetrics(preferredBodyPointSize: scale)
        return PoolLayout.make(content, lines: lines, panelSize: PoolLayout.panelSize(metrics: metrics, display: display), metrics: metrics)
    }

    private static let handsFree = PoolContent(shape: .voice, time: "1:14", showsStop: true, showsDiscard: true)

    @Test("The feather's tip is 12 pt below the menu bar or the camera, whichever is lower")
    func top() {
        let displays: [(OverlayDisplayDescriptor, CGFloat)] = [
            (OverlayTestDisplays.notched, 1084), (OverlayTestDisplays.notchedMenuBarHidden, 1085), (OverlayTestDisplays.external, 1415),
        ]
        for (display, clear) in displays {
            let size = PoolLayout.panelSize(metrics: OverlayMetrics(), display: display)
            let metrics = OverlayMetrics(), frame = PoolLayout.panelFrame(size: size, metrics: metrics, display: display)
            #expect(frame.maxY - PoolLayout.rest(in: size, metrics: metrics).top + metrics.featherRise == clear - 12)
            #expect(abs(frame.midX - display.frame.midX) <= 0.5)
        }
    }

    @Test("One panel size holds every state, at every text size", arguments: [13.0, 17, 26])
    func everythingFits(points: Double) {
        let long = "The document closed before the words could be inserted, and it can't be opened again from here."
        let contents: [(PoolContent, Int?)] = [
            (PoolContent(shape: .voice, showsDiscard: true), nil), (Self.handsFree, nil), (Self.handsFree, 1), (Self.handsFree, 3),
            (PoolContent(shape: .voice, time: "0:42 left", isCountdown: true, showsStop: true, showsDiscard: true), 3),
            (PoolContent(shape: .gathered, showsDiscard: true), nil),
            (PoolContent(shape: .message, isNotice: true, symbol: .caution, title: long, action: "Copy"), nil),
            (PoolContent(shape: .message, title: "Inserted into Mail", detail: long), nil),
        ]
        for (content, lines) in contents {
            let layout = layout(content, lines: lines, scale: points)
            let room = CGRect(origin: .zero, size: layout.panelSize)
            #expect(room.contains(layout.pool), "\(content)")
            for (part, frame) in layout.frames { #expect(room.contains(frame), "\(part) in \(content)") }
            // Nothing in the row touches anything else.
            let frames = layout.frames.filter { $0.key != .detail }.values.sorted { $0.minX < $1.minX }
            for (a, b) in zip(frames, frames.dropFirst()) { #expect(a.maxX <= b.minX) }
        }
    }

    @Test("In the lower half the pool grows up; its bottom, Stop and × stay put, and turning round moves only the drops", arguments: [13.0, 26])
    func growsUp(points: Double) throws {
        let metrics = OverlayMetrics(preferredBodyPointSize: points)
        for display in [OverlayTestDisplays.notched, OverlayTestDisplays.small] {
            let size = PoolLayout.panelSize(metrics: metrics, display: display), most = PoolLayout.lineCapacity(metrics: metrics, display: display)
            func at(_ lines: Int?, up: Bool) -> PoolLayout {
                PoolLayout.make(Self.handsFree, lines: lines, growsUp: up, panelSize: size, metrics: metrics)
            }
            let one = at(1, up: true), full = at(most, up: true)
            #expect(one.pool.maxY == full.pool.maxY && one.pool.minX == full.pool.minX)
            #expect(full.pool.height > one.pool.height)
            for part in [PoolLayout.Part.time, .stop, .discard] { #expect(one.frames[part] == full.frames[part]) }
            #expect(full.nib.y - full.pool.minY == one.nib.y - one.pool.minY, "the feather stands on the surface")
            let back = try #require(full.backToLive)
            for frame in full.frames.values { #expect(!back.intersects(frame)) }
            for (up, down) in [(one, at(1, up: false)), (full, at(most, up: false)), (at(nil, up: true), at(nil, up: false))] {
                #expect(up.pool.size == down.pool.size && up.pool.minX == down.pool.minX)
            }
            #expect(at(nil, up: true).pool == at(nil, up: false).pool)
            // Room for the feather above a full pool, and for its shadow below, whichever way it grew.
            for layout in [full, at(most, up: false)] {
                #expect(layout.pool.minY - metrics.featherRise >= PoolLayout.margins.top && size.height - layout.pool.maxY >= PoolLayout.margins.bottom)
            }
        }
    }

    @Test("Words grow the pool down; its top and everything beside it stay put")
    func growsDown() {
        let one = layout(Self.handsFree, lines: 1), six = layout(Self.handsFree, lines: 6)
        #expect(one.pool.origin == six.pool.origin && one.pool.width == six.pool.width)
        #expect(abs(six.pool.height - one.pool.height - 5 * 21) < 0.01)
        #expect(one.frames == six.frames)
        #expect(one.words?.width == 424)
    }

    @Test("Six lines of words, fewer on a small screen or in large text, never under three")
    func capacity() {
        let small = OverlayDisplayDescriptor(id: 9, frame: CGRect(x: 0, y: 0, width: 1024, height: 640),
                                             visibleFrame: CGRect(x: 0, y: 70, width: 1024, height: 545), safeAreaTop: 0)
        #expect(PoolLayout.lineCapacity(metrics: OverlayMetrics(), display: .fallback) == 6)
        #expect(PoolLayout.lineCapacity(metrics: OverlayMetrics(preferredBodyPointSize: 26), display: small) == 3)
    }

    @Test("The time ticking over ten minutes is the only thing that moves the drops")
    func timeKeepsItsRoom() {
        var content = Self.handsFree
        let before = layout(content)
        content.time = "9:59"
        #expect(layout(content) == before)
    }

    @Test("The group starts centred, and drops that join later never move the pool", arguments: [13.0, 20, 26], [nil, 3])
    func poolStaysPut(points: Double, lines: Int?) {
        let small = OverlayDisplayDescriptor(id: 9, frame: CGRect(x: 0, y: 0, width: 1024, height: 640),
                                             visibleFrame: CGRect(x: 0, y: 0, width: 1024, height: 616), safeAreaTop: 0)
        for display in [OverlayTestDisplays.notched, small] {
            let metrics = OverlayMetrics(preferredBodyPointSize: points)
            let size = PoolLayout.panelSize(metrics: metrics, display: display)
            let hold = PoolContent(shape: .voice, showsDiscard: true)
            func at(_ content: PoolContent) -> PoolLayout { PoolLayout.make(content, lines: lines, start: hold, panelSize: size, metrics: metrics) }
            let first = at(hold)
            // On the small display in large text the widest group fills the panel, so it can't also start centred.
            if display == OverlayTestDisplays.notched {
                #expect(abs((first.pool.minX + (first.frames[.discard]?.maxX ?? 0)) / 2 - size.width / 2) <= 0.5)
            }
            var later = Self.handsFree
            for (time, countdown) in [("0:10", false), ("12:40", false), ("0:42 left", true)] {
                (later.time, later.isCountdown) = (time, countdown)
                let next = at(later)
                #expect((next.frames[.discard]?.maxX ?? .infinity) <= size.width, "\(time) fits")
                if display == OverlayTestDisplays.notched { #expect(next.pool == first.pool && next.words == first.words, "\(time)") }
                #expect(next.words?.width == first.words?.width)
            }
        }
    }

    @Test("Back to live is beside the words and clear of every other drop", arguments: [13.0, 20, 26])
    func backToLive(points: Double) throws {
        let small = OverlayDisplayDescriptor(id: 9, frame: CGRect(x: 0, y: 0, width: 1024, height: 640),
                                             visibleFrame: CGRect(x: 0, y: 0, width: 1024, height: 616), safeAreaTop: 0)
        for display in [OverlayTestDisplays.notched, small] {
            for content in [Self.handsFree, PoolContent(shape: .voice, showsDiscard: true)] {
                // Three lines is the smallest pool that can be read back.
                let layout = layout(content, lines: 3, scale: points, display: display)
                let button = try #require(layout.backToLive)
                #expect(!button.intersects(layout.pool))
                for (part, frame) in layout.frames { #expect(!button.intersects(frame), "\(part)") }
                #expect(CGRect(origin: .zero, size: layout.panelSize).contains(button))
            }
        }
        #expect(layout(Self.handsFree).backToLive == nil)
    }

    @Test("The gathered drop is in the middle, where it falls from")
    func gathered() {
        let layout = layout(PoolContent(shape: .gathered, showsDiscard: true))
        #expect(layout.pool.midX == layout.panelSize.width / 2)
        #expect(layout.pool.width == layout.pool.height)
    }
}

@Suite("Live words on lines")
struct LiveWordsLayoutTests {
    private let font = NSFont.systemFont(ofSize: 14.5)
    private let spoken = String(repeating: "Please ask the print shop whether the signs will be ready on Tuesday. ", count: 12)

    @Test("Words that arrive a few at a time end up on the same lines as all of them at once")
    func incremental() {
        var steps = LiveWordsLayout(width: 424, font: font), once = LiveWordsLayout(width: 424, font: font)
        let words = spoken.split(separator: " ").map { $0 + " " }
        var settled: [String] = [], index = 0
        while index < words.count {
            settled.append(words[index..<min(words.count, index + 9)].joined())
            index += 9
            steps.update(.init(settled: settled, recent: words[min(index, words.count)..<min(words.count, index + 5)].joined()))
            #expect(steps.openCount <= 4, "only the last lines are set again")
        }
        once.update(.init(settled: [], recent: words.joined()))
        #expect(steps.count == once.count)
        #expect((0..<steps.count).map { steps[$0] } == (0..<once.count).map { once[$0] })
    }

    @Test("Every line fits, and no character is lost", arguments: [
        "Move the planning meeting from Thursday to Friday, then send the updated agenda before lunch.",
        "明天上午十点开会，请把合同第三段的编号改正后再发给大家，谢谢。明天上午十点开会，请把合同第三段的编号改正后再发给大家。",
        "سأتصل بك بعد الاجتماع لنراجع العقد معًا قبل يوم الخميس ثم نرسل النسخة النهائية إلى الجميع",
        "👩🏽‍💻👨‍👩‍👧‍👦🏳️‍🌈👩🏽‍💻👨‍👩‍👧‍👦🏳️‍🌈👩🏽‍💻👨‍👩‍👧‍👦🏳️‍🌈👩🏽‍💻👨‍👩‍👧‍👦🏳️‍🌈",
        String(repeating: "supercalifragilistic", count: 12),
    ])
    func fits(text: String) {
        var layout = LiveWordsLayout(width: 240, font: font)
        layout.update(.init(settled: [], recent: text))
        let lines = (0..<layout.count).map { layout[$0] }
        #expect(lines.count > 1)
        for line in lines { #expect(PoolLayout.measure(line, font) <= 241) }
        func bare(_ s: String) -> String { s.filter { !$0.isWhitespace } }
        #expect(bare(lines.joined()) == bare(text))
    }

    /// The lines are found by adding up widths measured once. CoreText, asked for each line, must agree.
    @Test("Lines break where CoreText breaks them, at every width and text size", arguments: [
        "Please ask the print shop whether the signs will be ready on Tuesday, and call Wava’s office (extension 4417) about the AV order. ",
        "The launch went well 🎉 so tell 👩🏽‍💻 and 👨‍👩‍👧‍👦 that the 🏳️‍🌈 banner stays up until 5:30 👍🏽 on Friday. ",
        "Send the contract to סטודיו אור before the call, ואז תתקשרי אליי at 3:45 about the price list. ",
        "أرسل الملف إلى Marketing قبل يوم الخميس ثم اتصل بي على الرقم 4417 to confirm. ",
        "明天上午十点开会，请把 Q3 合同第三段的编号改正后再发给大家，谢谢。",
    ], [14.5, 22, 29])
    func matchesCoreText(sentence: String, points: Double) {
        let text = String(repeating: sentence, count: 12).trimmingCharacters(in: .whitespaces), font = NSFont.systemFont(ofSize: points)
        let setter = CTTypesetterCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font])), whole = text as NSString
        var layout = LiveWordsLayout(width: 1, font: font)
        layout.update(.init(settled: [], recent: text))
        for width in stride(from: points * 14, through: 424 * points / 14.5, by: 7) {
            layout.setWidth(width)
            var expected: [String] = [], start = 0
            while start < whole.length {
                let count = CTTypesetterSuggestLineBreak(setter, start, width)
                expected.append(whole.substring(with: NSRange(location: start, length: count)).trimmingCharacters(in: .whitespaces))
                start += count
            }
            let lines = (0..<layout.count).map { layout[$0] }, first = zip(lines, expected).first { $0 != $1 }
            #expect(lines == expected, "at \(width): \(String(describing: first))")
        }
    }

    @Test("Right-to-left words are found; blank lines and runs of spaces take one space")
    func directionAndSpace() {
        var hebrew = LiveWordsLayout(width: 424, font: font), spaced = LiveWordsLayout(width: 424, font: font)
        hebrew.update(.init(settled: [], recent: "אני אתקשר אליך אחרי הפגישה"))
        spaced.update(.init(settled: [], recent: "  \n\nHi Dana,\n\n\nThanks for   the notes. \n"))
        #expect(hebrew.isRightToLeft && !spaced.isRightToLeft)
        #expect(spaced.count == 1 && spaced[0] == "Hi Dana, Thanks for the notes.")
    }

    @Test("A full pool moves up by half its lines and never back while the voice goes on")
    func paging() {
        var page = LiveWordsPage()
        var tops: [Int] = []
        for count in 1...13 {
            page.follow(lines: count, capacity: 6)
            tops.append(page.liveTop)
        }
        #expect(tops == [0, 0, 0, 0, 0, 0, 3, 3, 3, 6, 6, 6, 9])
        page.follow(lines: 12, capacity: 6)
        #expect(page.liveTop == 9, "a revision that drops a line doesn't turn the page back")
    }

    @Test("Scrolling back holds its place while words arrive; the end, or the button, follows again")
    func readingBack() {
        var page = LiveWordsPage()
        page.follow(lines: 20, capacity: 6)
        page.scroll(by: -4)
        let held = page.top
        page.follow(lines: 30, capacity: 6)
        #expect(page.isReadingBack && page.top == held)
        page.scroll(by: -100)
        #expect(page.top == 0)
        page.scroll(by: 100)
        #expect(!page.isReadingBack && page.top == CGFloat(page.liveTop))
        page.scroll(by: -2)
        page.backToLive()
        #expect(!page.isReadingBack)
    }
}

@Suite("Following the voice")
struct VoiceMotionTests {
    @Test("A new movement starts where the last one stands, on time, late or after it ended")
    func startsWhereItStands() {
        var glide = Glide()
        glide.go(to: [0, 10], over: 0, at: 0)
        #expect(glide.values(at: 0) == [0, 10])
        glide.go(to: [10, 0], over: 1, at: 5)
        #expect(glide.values(at: 5) == [0, 10])
        #expect(glide.values(at: 5.25) == [2.5, 7.5])
        glide.go(to: [2.5, 17.5], over: 1, at: 5.25)
        #expect(glide.values(at: 5.75) == [2.5, 12.5])
        #expect(glide.values(at: 9) == [2.5, 17.5])
        // Another number of points can't be reached in a straight line, so they are taken at once.
        glide.go(to: [1, 2, 3], over: 1, at: 9)
        #expect(glide.values(at: 9.1) == [1, 2, 3])
    }

    @Test("Only a change too small to see is left out, and small ones never add up")
    func leavesOutInvisibleChanges() {
        var glide = Glide()
        glide.go(to: [1, 1], over: 0, at: 0)
        #expect(glide.leads(to: [1.1, 0.95], within: 0.1001))
        #expect(!glide.leads(to: [1, 1.2], within: 0.1))
        #expect(!glide.leads(to: [1, 1, 1], within: 0.1))
        var sent = 0
        for step in 1...100 {
            let target = [1 + CGFloat(step) * 0.05, 1]
            if !glide.leads(to: target, within: 0.1) { glide.go(to: target, over: 0, at: 0); sent += 1 }
            #expect(abs(glide.to[0] - target[0]) <= 0.1001)
        }
        #expect(sent > 20)
    }

    @Test("In silence the surface is flat and stays as it is; a voice raises it")
    func silence() {
        var wave = InkWave()
        let flat = wave.heights(width: 112, nib: 17)
        #expect(flat.allSatisfy { $0 == 0 })
        for _ in 0..<50 { wave.add(0) }
        #expect(wave.heights(width: 112, nib: 17) == flat)
        for _ in 0..<50 { wave.add(0.5) }
        #expect(wave.heights(width: 112, nib: 17).max()! > 5)
        #expect(wave.heights(width: 464, nib: 17).count > flat.count)
    }
}

@Suite("Overlay content")
struct PoolContentTests {
    private func content(_ state: OverlayState, words: String? = nil, arrived: Bool = false) -> PoolContent {
        let result: OverlayResult? = if case .result(let result, _) = state { result } else { nil }
        return .make(for: .make(for: state), result: result, words: words, arrived: arrived)
    }

    @Test("The chosen color means working or done; gray means a notice or a problem")
    func colorOrGray() {
        let colored: [OverlayState] = [
            .listening(handsFree: true, elapsedSeconds: 3), .transcribing, .result(.copied(.appChanged), showsWords: true),
            .result(.inserted(appName: "Mail", method: .accessibility), showsWords: true),
        ]
        let gray: [OverlayState] = [
            .noSpeechDetected, .busy(.stillFinishing), .discarded(undoUntil: .distantFuture), .failure(message: "No."),
            .result(.notPasted, showsWords: true), .result(.microphoneAccessOff, showsWords: true),
            .result(.failed(savedInHistory: true), showsWords: true),
        ]
        for state in colored { #expect(!content(state).isNotice && content(state).showsFeather, "\(state)") }
        for state in gray { #expect(content(state).isNotice && !content(state).showsFeather, "\(state)") }
    }

    @Test("Typed or pasted words count as in only once the text cursor shows it", arguments: [InsertionMethodKind.typed, .pasted])
    func arrival(method: InsertionMethodKind) {
        let state = OverlayState.result(.inserted(appName: "Terminal", method: method), showsWords: true)
        #expect(content(state).isNotice && content(state).symbol == .sent)
        #expect(!content(state, arrived: true).isNotice && content(state, arrived: true).symbol == nil)
        #expect(content(state).title == content(state, arrived: true).title, "the wording doesn't change")
    }

    @Test("Inserted words show under the title only when they were offered and may show")
    func words() {
        let shown = OverlayState.result(.inserted(appName: "Mail", method: .accessibility), showsWords: true)
        #expect(content(shown, words: "Hello.").detail == "Hello.")
        #expect(PoolContent.insertedLine(for: shown, offered: "Hello.") == "Hello.")
        for state in [OverlayState.result(.inserted(appName: "Mail", method: .accessibility), showsWords: false),
                      .result(.copied(.secureField), showsWords: true), .transcribing] {
            #expect(PoolContent.insertedLine(for: state, offered: "Hello.") == nil)
        }
        #expect(PoolContent.insertedLine(for: shown, offered: nil) == nil)
    }
}

@Suite("Overlay colors")
struct OverlayColorTests {
    private func ratio(_ a: UInt32, _ b: UInt32) -> Double { QuillColor(hex: a).contrastRatio(on: QuillColor(hex: b)) }

    @Test("Every color keeps text at 7:1, buttons at 4.5:1 and marks at 5:1", arguments: StenoColor.allCases)
    func contrast(color: StenoColor) {
        let p = color.palette
        for ground in [p.pillTop, p.pillLow] {
            #expect(ratio(p.cream, ground) >= 7)
            #expect(ratio(p.live, ground) >= 5)
            #expect(ratio(StenoStatusColor.caution, ground) >= 5)
        }
        #expect(ratio(p.onCream, p.live) >= 4.5)
    }

    @Test("Notices read the same in every color")
    func notices() {
        for ground in [StenoStatusColor.noticeTop, StenoStatusColor.noticeLow] {
            #expect(ratio(StenoStatusColor.noticeText, ground) >= 7)
            #expect(ratio(StenoStatusColor.caution, ground) >= 5)
        }
    }
}
#endif
