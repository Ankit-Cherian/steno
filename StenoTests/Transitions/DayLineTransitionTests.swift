import AppKit
import Combine
import StenoKit
import SwiftUI
import Testing
@testable import Steno

/// The line on Today: pointing, clicking, the keyboard, the card, and what VoiceOver is given,
/// each on the live page.
@Suite("Day line transitions", .serialized)
@MainActor
struct DayLineTransitionTests {
    typealias F = TransitionFixtures

    /// The harness holds everything still unless told otherwise. The line moves for most people.
    private static var moving: TransitionKnobs {
        let knobs = TransitionKnobs()
        knobs.reduceMotion = false
        return knobs
    }

    final class Opened { var calls: [(UUID?, Bool)] = [] }

    private func host(_ controller: DictationController, opened: Opened = Opened(), feedback: GroveFeedback = GroveFeedback(),
                      size: CGSize = CGSize(width: 1120, height: 760), knobs: TransitionKnobs = moving,
                      clock: @escaping () -> Date = { Date() }) -> TransitionHost {
        feedback.announce = { _ in }
        return TransitionHost(size: size, controller: controller, knobs: knobs) {
            GroveRenderHarness.window(.today, controller: controller, feedback: feedback) {
                GroveTodayView(onOpenHistory: { opened.calls.append(($0, $1)) }, clock: clock)
            }
        }
    }

    private func line(_ host: TransitionHost) async throws -> GroveDayLineView {
        await host.settle { (host.views(GroveDayLineView.self).first?.bounds.width ?? 0) > 100 }
        return try #require(host.views(GroveDayLineView.self).first)
    }

    private func card(_ host: TransitionHost) -> TransitionHost.Node? { host.node { $0.name.hasPrefix("Dictation at ") } }
    private func openText(_ host: TransitionHost) -> String? {
        host.node(named: "Open dictation").flatMap { open in host.nodes(under: open).map(\.text).joined(separator: "\n") }
    }

    /// Where a dictation is on the line at rest.
    private func point(_ index: Int, on line: GroveDayLineView) -> CGPoint {
        CGPoint(x: line.layoutAtRest.items[index].middle, y: 70)
    }

    /// Four dictations through the morning, oldest first.
    private static func day() -> [TranscriptEntry] {
        [F.entry("Ask Priya whether she can cover the Saturday class.", minutesAgo: 180),
         F.entry("Please move the closing date to Friday.", minutesAgo: 120, raw: "um please move the closing date to friday"),
         F.entry("Room 4B at three.", minutesAgo: 60, status: .failed),
         F.entry("Bread, eggs and coffee.", minutesAgo: 1)]
    }

    // MARK: Pointing and clicking

    @Test("Pointing at a bar opens the whole dictation with every action, and leaving closes it")
    func pointingOpensTheCard() async throws {
        let day = Self.day()
        let host = host(F.sampleController(day.reversed()))
        defer { host.close() }
        let line = try await line(host)
        line.pointerMoved(to: point(1, on: line))
        #expect(await host.settle { card(host) != nil }, "\(host.names())")
        let shown = try #require(card(host))
        let nodes = host.nodes(under: shown)
        #expect(nodes.contains { $0.text.contains("Please move the closing date to Friday.") })
        for action in ["Copy", "Fix a Word", "How It Was Written", "Before Cleanup", "Show in History"] {
            #expect(nodes.contains { $0.role == "AXButton" && $0.name == action }, "no \(action) on the card")
        }
        #expect(openText(host)?.contains("Bread") == true, "pointing changed the open dictation")
        line.pointerLeft()
        #expect(await host.settle { card(host) == nil }, "the card stayed")
    }

    @Test("The card's actions act on its own dictation")
    func cardActions() async throws {
        let day = Self.day()
        let opened = Opened()
        try await withDictation(entries: day.reversed()) { session, _ in
            let feedback = GroveFeedback()
            let host = host(session.controller, opened: opened, feedback: feedback)
            defer { host.close() }
            let line = try await line(host)
            line.pointerMoved(to: point(1, on: line))
            await host.settle { card(host) != nil }
            @MainActor func button(_ name: String) throws -> TransitionHost.Node {
                let shown = card(host).map { host.nodes(under: $0) } ?? []
                let found = shown.first { $0.role == "AXButton" && $0.name == name }
                return try #require(found, "no \(name)")
            }
            #expect(try button("Before Cleanup").press())
            #expect(await host.settle { card(host).map { host.nodes(under: $0).contains { $0.text == "Before cleanup" } } == true })
            #expect(try button("Copy").press())
            var copied = ""
            for _ in 0..<12_000 where copied != day[1].cleanText {
                copied = await session.clipboard.latestValue
                await host.pump(.milliseconds(10))
            }
            #expect(copied == day[1].cleanText)
            #expect(try button("How It Was Written").press())
            #expect(try button("Show in History").press())
            #expect(opened.calls.map(\.0) == [day[1].id, day[1].id] && opened.calls.map(\.1) == [true, false])
            #expect(try button("Fix a Word").press())
            #expect(await host.settle { host.node { $0.text == "Click a word in the text to fix it." } != nil })
            line.pointerLeft()
            await host.pump(.milliseconds(400))
            #expect(card(host) != nil, "the card left while a word is being fixed")
        }
    }

    @Test("A click anywhere on the line opens the nearest dictation in the list and never starts the microphone")
    func clicksNeverRecord() async throws {
        let day = Self.day()
        try await withDictation(entries: day.reversed()) { session, coordinator in
            let host = host(session.controller)
            defer { host.close() }
            let line = try await line(host)
            for x in stride(from: CGFloat(2), to: line.bounds.width, by: 60) {
                for y in [CGFloat(4), 70, line.bounds.height - 4] { await host.click(line, at: CGPoint(x: x, y: y)) }
            }
            #expect(session.controller.recordingLifecycleState == .idle)
            #expect(await coordinator.count("start") == 0)
            await host.click(line, at: point(0, on: line))
            #expect(await host.settle { openText(host)?.contains("Ask Priya") == true }, "\(openText(host) ?? "nothing open")")
            #expect(card(host) == nil, "the card came back over the list")
            try await host.press("Dictate")
            #expect(await host.settle { host.node(named: "Stop and copy") != nil })
            #expect(await eventually { await coordinator.count("start") == 1 })
        }
    }

    @Test("Clicking an empty line does nothing")
    func emptyLine() async throws {
        try await withDictation { session, coordinator in
            let host = host(session.controller)
            defer { host.close() }
            let line = try await line(host)
            await host.click(line, at: CGPoint(x: 200, y: 70))
            line.pointerMoved(to: CGPoint(x: 200, y: 70))
            await host.pump(.milliseconds(200))
            #expect(card(host) == nil)
            #expect(!line.acceptsFirstResponder && !line.isAccessibilityElement())
            #expect(await coordinator.count("start") == 0)
        }
    }

    @Test("A click anywhere in a full day puts that dictation at the top of the list, the first time", arguments: [300, 1_000])
    func clickScrollsTheList(count: Int) async throws {
        let entries = WindowSampleData.mixedDay(count: count, now: Date())
        for index in [count - 40, count / 2, 40] {
            let host = host(F.sampleController(entries))
            defer { host.close() }
            let line = try await line(host)
            await host.click(line, at: point(index, on: line))
            // Read from the views: asking for the accessibility tree first can change what a list builds.
            let expected = GroveFlowText.displayText(entries[count - 1 - index].displayText)
            #expect(await host.settle {
                guard let text = host.transcriptViews().first, text.textStorage?.string == expected, let page = text.enclosingScrollView else { return false }
                let top = page.convert(text.bounds, from: text).minY
                return top > 0 && top < 80
            }, "\(index) of \(count) never came to the top")
            // And it stays there.
            await host.pump(.milliseconds(100))
            let text = try #require(host.transcriptViews().first), page = try #require(text.enclosingScrollView)
            #expect(text.textStorage?.string == expected)
            let top = page.convert(text.bounds, from: text).minY
            #expect(top > 0 && top < 80, "\(index) of \(count) is \(top) points down the list")
        }
    }

    @Test("Opening a row keeps it where it was clicked while the one open above it closes")
    func rowsStayUnderThePointer() async throws {
        let entries = (0..<200).map { F.entry("Note number \($0) for the morning review.", minutesAgo: Double($0)) }
        let host = host(F.sampleController(entries))
        defer { host.close() }
        let line = try await line(host)
        await host.click(line, at: point(100, on: line))
        #expect(await host.settle { openText(host)?.contains("Note number 0 ") == false })
        await host.pump(.milliseconds(60))
        let row = try #require(host.node { $0.role == "AXButton" && $0.name.contains("Note number 103 ") }, "\(host.names())")
        let before = row.screenFrame.maxY
        #expect(row.press())
        #expect(await host.settle { openText(host)?.contains("Note number 103 ") == true })
        await host.pump(.milliseconds(80))
        await host.settle { host.node(named: "Open dictation").map { abs($0.screenFrame.maxY - before) <= 4 } == true }
        let after = try #require(host.node(named: "Open dictation")).screenFrame.maxY
        #expect(abs(after - before) <= 4, "the row moved \(after - before) points")
    }

    @Test("Scrolling a full day always finds rows on screen, in order")
    func scrollingBuildsTheRows() async throws {
        let entries = (0..<1_000).map { F.entry("Note number \($0) for the morning review.", minutesAgo: Double($0) / 2) }
        let host = host(F.sampleController(entries))
        defer { host.close() }
        _ = try await line(host)
        let page = try #require(host.views(NSScrollView.self).first { ($0.documentView?.frame.height ?? 0) > 5_000 })
        let end = (page.documentView?.frame.height ?? 0) - page.contentView.bounds.height
        for part in [0.1, 0.5, 0.9, 1, 0.3] {
            page.contentView.scroll(to: CGPoint(x: 0, y: end * part))
            page.reflectScrolledClipView(page.contentView)
            await host.pump(.milliseconds(60))
            let bottom = host.window.convertToScreen(page.convert(page.bounds, to: nil))
            let rows = { @MainActor in
                host.nodes().filter { $0.role == "AXButton" && $0.name.contains("Note number ") && $0.screenFrame.intersects(bottom) }
            }
            await host.settle { rows().count >= 10 }
            let seen = rows()
            #expect(seen.count >= 10, "\(seen.count) rows at \(part)")
            let numbers = seen.compactMap { node in node.name.components(separatedBy: "Note number ").last?.split(separator: " ").first.flatMap { Int($0) } }
            let first: Int = numbers.first ?? 0
            let unbroken: [Int] = Array(first..<(first + numbers.count))
            #expect(numbers == unbroken, "\(numbers)")
        }
    }

    // MARK: Keyboard

    @Test("The arrow keys reach every one of a thousand dictations, one at a time")
    func arrowsReachEveryDictation() async throws {
        let entries = WindowSampleData.mixedDay(count: 1_000, now: Date())
        let host = host(F.sampleController(entries))
        defer { host.close() }
        let line = try await line(host)
        host.window.makeKey()
        #expect(host.window.makeFirstResponder(line))
        await host.keyPress(115, characters: "\u{F729}")  // Home
        var reached: [UUID] = [try #require(line.pointedID)]
        let right = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: host.window.windowNumber,
                                                  context: nil, characters: "\u{F703}", charactersIgnoringModifiers: "\u{F703}", isARepeat: true, keyCode: 124))
        for _ in 1..<entries.count {
            line.keyDown(with: right)
            reached.append(try #require(line.pointedID))
        }
        #expect(reached == entries.reversed().map(\.id))
    }

    @Test("From the keyboard: arrows open the card, Option-arrows jump by burst, Return opens in the list, Esc closes")
    func keyboardPath() async throws {
        let day = Self.day()
        let host = host(F.sampleController(day.reversed()))
        defer { host.close() }
        let line = try await line(host)
        host.window.makeKey()
        #expect(host.window.makeFirstResponder(line))
        await host.keyPress(123, characters: "\u{F702}")
        #expect(line.pointedID == day[2].id)
        #expect(await host.settle { card(host) != nil })
        await host.keyPress(53, characters: "\u{1B}")
        #expect(await host.settle { card(host) == nil }, "Esc left the card up")
        await host.keyPress(119, characters: "\u{F72B}")  // End
        await host.keyPress(123, characters: "\u{F702}", modifiers: .option)
        #expect(line.pointedID == day[2].id, "Option-left did not go to the burst before")
        await host.keyPress(115, characters: "\u{F729}")
        await host.keyPress(36, characters: "\r")
        #expect(await host.settle { openText(host)?.contains("Ask Priya") == true })
        #expect(card(host) == nil)
        // The list has the keyboard now: up opens the next newer one.
        await host.keyPress(126, characters: "\u{F700}")
        #expect(await host.settle { openText(host)?.contains("Please move") == true }, "\(openText(host) ?? "")")
    }

    @Test("⌘E and ⌘I act on the dictation pointed at")
    func commandsFollowTheCard() async throws {
        let day = Self.day(), opened = Opened()
        let host = host(F.sampleController(day.reversed()), opened: opened)
        defer { host.close() }
        let line = try await line(host)
        line.pointerMoved(to: point(0, on: line))
        await host.settle { card(host) != nil }
        host.window.makeKey()
        await host.keyPress(34, characters: "i", modifiers: .command)
        #expect(opened.calls.map(\.0) == [day[0].id])
        await host.keyPress(14, characters: "e", modifiers: .command)
        #expect(await host.settle { card(host).map { host.nodes(under: $0).contains { $0.text.hasPrefix("Click a word") } } == true })
    }

    // MARK: VoiceOver

    @Test("VoiceOver is given a name, a position, the dictation in words, and its actions, and moves by one")
    func accessibility() async throws {
        let day = Self.day(), opened = Opened()
        let host = host(F.sampleController(day.reversed()), opened: opened)
        defer { host.close() }
        let line = try await line(host)
        #expect(line.isAccessibilityElement() && line.accessibilityRole() == .slider)
        #expect(line.accessibilityLabel() == "Today, one dictation at a time")
        #expect(line.accessibilityValue() as? Int == 4)
        #expect(line.accessibilityValueDescription()?.contains("4 words") == true, "\(line.accessibilityValueDescription() ?? "")")
        #expect(line.accessibilityPerformDecrement())
        #expect(line.accessibilityValue() as? Int == 3)
        let said = line.accessibilityValueDescription() ?? ""
        #expect(said.contains("Not inserted") && said.contains("Room 4B at three."), "\(said)")
        #expect(card(host) == nil, "moving with VoiceOver opened a card over the list")
        let actions = line.accessibilityCustomActions() ?? []
        #expect(actions.map(\.name).contains("Copy") && actions.map(\.name).contains("Show in History"), "\(actions.map(\.name))")
        _ = actions.first { $0.name == "Show in History" }?.handler?()
        #expect(opened.calls.map(\.0) == [day[2].id])
        #expect(line.accessibilityPerformPress())
        #expect(await host.settle { openText(host)?.contains("Room 4B") == true })
        #expect(line.accessibilityPerformIncrement())
        #expect(line.accessibilityValue() as? Int == 4)
        #expect(line.accessibilityPerformIncrement())
        #expect(line.accessibilityValue() as? Int == 4, "it went past the last dictation")
        let rows = host.nodes().filter { $0.role == "AXButton" && $0.name.contains(" words. ") }
        #expect(rows.count == 3 && rows.allSatisfy { !$0.name.isEmpty }, "\(rows.map(\.name))")
    }

    // MARK: States

    @Test("A recording that starts closes the card, and Esc then stops only the recording")
    func recordingClosesTheCard() async throws {
        let day = Self.day()
        let controller = F.sampleController(day.reversed())
        let host = host(controller)
        defer { host.close() }
        let line = try await line(host)
        line.pointerMoved(to: point(1, on: line))
        await host.settle { card(host) != nil }
        controller.stageIsolatedPreviewLifecycle(.recordingHandsFree)
        controller.recordingStartedAt = Date()
        #expect(await host.settle { host.node(named: "Stop and insert") != nil && card(host) == nil }, "\(host.names())")
        #expect(host.views(GroveDayLineView.self).first === line, "the line was made again")
        #expect(line.bounds.width > 100 && line.layoutAtRest.items.count == 4, "the day left the stage")
        controller.stageIsolatedPreviewLifecycle(.idle)
    }

    @Test("Esc during a recording discards it even with a card open, as Esc does everywhere, and Undo is offered")
    func escWithACardWhileRecording() async throws {
        try await withDictation(entries: Self.day().reversed()) { session, _ in
            let host = host(session.controller)
            defer { host.close() }
            let line = try await line(host)
            try await host.press("Dictate")
            #expect(await host.settle { session.controller.isRecording && host.node(named: "Stop and copy") != nil })
            host.window.makeKey()
            #expect(host.window.makeFirstResponder(line))
            await host.keyPress(123, characters: "\u{F702}")
            #expect(await host.settle { card(host) != nil })
            await host.keyPress(53, characters: "\u{1B}")
            #expect(await host.settle { host.node(named: "Undo") != nil }, "\(host.names())")
        }
    }

    @Test("Speaking a correction keeps the form and its dictation in place, and the word lands in the field once", arguments: [true, false])
    func speakingACorrection(onCard: Bool) async throws {
        let day = F.beforeNow(Self.day())
        try await withDictation(entries: day.reversed(), outcome: .init(text: "Thursday", status: .inserted)) { session, coordinator in
            let host = host(session.controller)
            defer { host.close() }
            let line = try await line(host)
            if onCard {
                line.pointerMoved(to: point(1, on: line))
                #expect(await host.settle { card(host) != nil })
            } else {
                try await host.pressRow(containing: "closing date", in: "Today’s dictations, 4")
            }
            let place = { @MainActor in
                let group = host.node { onCard ? $0.name.hasPrefix("Dictation at ") : $0.name == "Open dictation" }
                return group.map { host.nodes(under: $0) } ?? []
            }
            @MainActor func press(_ name: String) throws {
                let found = place().first { $0.role == "AXButton" && $0.name == name }
                let button = try #require(found, "no \(name)")
                #expect(button.press())
            }
            @MainActor func field() -> NSTextField? { host.views(NSTextField.self).first { $0.isEditable && $0.window !== host.window } }
            try press("Fix a Word")
            await host.settle { host.node(named: "Choose from a List…") != nil }
            try press("Choose from a List…")
            #expect(await host.settle { field() != nil }, "the form did not open")
            let opened = try #require(field()), form = try #require(opened.window)
            form.makeKey()
            #expect(form.makeFirstResponder(opened))
            (form.fieldEditor(false, for: opened) as? NSTextView)?.selectAll(nil)
            await coordinator.typeWords { words in
                guard let editor = form.firstResponder as? NSTextView else { return }
                editor.insertText(words, replacementRange: editor.selectedRange())
            }

            // Escape throws away a recording, not the form.
            session.hotkey.onPressToTalkStart?()
            #expect(await host.settle { session.controller.isRecording && host.node(named: "Stop and insert") != nil })
            session.controller.cancelActiveRecording()
            #expect(await host.settle { session.controller.recordingLifecycleState == .idle && host.node(named: "Stop and insert") == nil })
            #expect(field() === opened && form.isVisible, "Escape took the form")

            session.hotkey.onPressToTalkStart?()
            #expect(await host.settle { session.controller.isRecording && host.node(named: "Stop and insert") != nil }, "\(host.names())")
            #expect(field() === opened && form.isVisible, "the recording took the form")
            session.hotkey.onPressToTalkStop?()
            #expect(await host.settle { line.layoutAtRest.items.count == 5 }, "the new dictation never came")
            await host.pump(.milliseconds(500))
            #expect(field() === opened && form.isVisible, "the new dictation took the form")
            #expect(opened.stringValue == "Thursday", "the field has “\(opened.stringValue)”")
            let words = place().map(\.text).joined(separator: "\n")
            #expect(words.contains("closing date"), "the form's dictation moved: \(words)")

            let fix = try #require(host.nodes(under: TransitionHost.Node(object: form.contentView!)).first { $0.name == "Fix" })
            #expect(fix.press())
            #expect(await host.settle { session.controller.recentEntries.contains { $0.cleanText.hasPrefix("Thursday move the closing") } })
            // The form is done, so the next dictation opens as always.
            session.hotkey.onPressToTalkStart?()
            await host.settle { session.controller.isRecording && host.node(named: "Stop and insert") != nil }
            session.hotkey.onPressToTalkStop?()
            #expect(await host.settle { line.layoutAtRest.items.count == 6 && card(host) == nil })
            #expect(await host.settle { openText(host)?.contains("Thursday") == true && openText(host)?.contains("closing") == false }, "\(openText(host) ?? "")")
        }
    }

    @Test("A new dictation joins the end of the line and opens, and what is pointed at stays pointed at")
    func arrival() async throws {
        let day = Self.day()
        let controller = F.sampleController(day.reversed())
        let host = host(controller)
        defer { host.close() }
        let line = try await line(host)
        line.pointerMoved(to: point(0, on: line))
        await host.settle { card(host) != nil }
        controller.recentEntries.insert(F.entry("The room is booked."), at: 0)
        #expect(await host.settle { openText(host)?.contains("The room is booked.") == true })
        #expect(line.layoutAtRest.items.count == 5)
        #expect(line.pointedID == day[0].id, "the pointer's dictation changed")
        #expect(await host.settle { line.shown.items == line.layoutAtRest.items }, "the line never came to rest")
    }

    @Test("Moving the line paints nothing again, and a full day is painted one dictation at a time")
    func fullDayPainting() async throws {
        let host = host(F.sampleController((0..<300).map { F.entry("Send Dana the notes, number \($0).", minutesAgo: Double($0) * 2) }))
        defer { host.close() }
        let line = try await line(host)
        await host.settle { !line.shown.items.isEmpty && line.shown.items == line.layoutAtRest.items }
        let fills = try FillCounter.fills(in: line)
        // Filling everything as one shape takes far longer than filling it piece by piece.
        #expect(fills >= line.shown.places.count, "\(line.shown.places.count) places were painted in \(fills) fills")
        // The line moves on every frame while the stage above it changes height.
        let place = line.frame.origin
        let moving = try await MainThreadWork.count {
            for step in 1...20 {
                line.setFrameOrigin(CGPoint(x: place.x, y: place.y + CGFloat(step % 2)))
                line.window?.displayIfNeeded()
                CATransaction.flush()
            }
        }
        // About 230 pieces of memory, and 3,500 when the line is painted again.
        #expect(moving < 1_000, "20 moves took \(moving)")
    }

    @Test("A recording that starts while a dictation is growing in leaves the line at rest")
    func recordingEndsGrowth() async throws {
        let day = Self.day()
        let controller = F.sampleController(day.reversed())
        let host = host(controller)
        defer { host.close() }
        let line = try await line(host)
        await host.settle()
        controller.recentEntries.insert(F.entry("The room is booked."), at: 0)
        // `settle` could outlast the growth.
        while line.layoutAtRest.items.count < 5 { await host.pump(.milliseconds(1)) }
        #expect(line.isGrowing, "the new dictation was not growing in")
        controller.stageIsolatedPreviewLifecycle(.recordingHandsFree)
        await host.pump(.milliseconds(30))
        #expect(!line.isGrowing && line.shown.items == line.layoutAtRest.items)
        // The next one is held back while its result shows, and another recording lets it in.
        controller.stageIsolatedPreviewLifecycle(.transcribing)
        await host.pump(.milliseconds(30))
        controller.recentEntries.insert(F.entry("Bring the spare key."), at: 0)
        controller.stageIsolatedPreviewLifecycle(.idle)
        await host.pump(.milliseconds(60))
        #expect(line.layoutAtRest.items.count == 5, "the result did not wait")
        controller.stageIsolatedPreviewLifecycle(.recordingHandsFree)
        while line.layoutAtRest.items.count < 6 { await host.pump(.milliseconds(1)) }
        #expect(!line.isGrowing, "a dictation grew in during a recording")
        controller.stageIsolatedPreviewLifecycle(.idle)
    }

    @Test("Today opens with only the rows by the screen, however full the day is")
    func opensWithFewRows() async throws {
        let entries = (0..<1_000).map { F.entry("Note number \($0).", minutesAgo: Double($0) / 3) }
        let host = host(F.sampleController(entries))
        defer { host.close() }
        _ = try await line(host)
        await host.settle()
        let rows = host.nodes().filter { $0.name.contains("Note number") }.count
        #expect(rows > 8 && rows <= 24, "\(rows) rows")
    }

    @Test("With Reduce Motion the line spreads and grows at once")
    func reduceMotion() async throws {
        let knobs = TransitionKnobs()
        knobs.reduceMotion = true
        let controller = F.sampleController(Self.day().reversed())
        let host = host(controller, knobs: knobs)
        defer { host.close() }
        let line = try await line(host)
        await host.settle()
        line.pointerMoved(to: point(1, on: line))
        #expect(line.spread == 1, "the spread is \(line.spread)")
        line.leave()
        #expect(line.spread == 0)
        controller.recentEntries.insert(F.entry("The room is booked."), at: 0)
        #expect(await host.settle { line.layoutAtRest.items.count == 5 })
        #expect(line.shown.items == line.layoutAtRest.items)
    }

    @Test("At midnight the card and the day go, and a deleted dictation closes its card")
    func midnightAndDelete() async throws {
        final class Clock { var now = Date() }
        let clock = Clock(), day = Self.day()
        let controller = F.sampleController(day.reversed())
        let host = host(controller, clock: { clock.now })
        defer { host.close() }
        let line = try await line(host)
        line.pointerMoved(to: point(1, on: line))
        await host.settle { card(host) != nil }
        controller.recentEntries.removeAll { $0.id == day[1].id }
        #expect(await host.settle { card(host) == nil && line.layoutAtRest.items.count == 3 }, "\(host.names())")
        #expect(host.node { $0.text.hasPrefix("3 dictations") } != nil, "the total did not follow the delete")
        line.pointerLeft()
        line.pointerMoved(to: point(0, on: line))
        await host.settle { card(host) != nil }
        clock.now = clock.now.addingTimeInterval(86_400)
        NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
        #expect(await host.settle { card(host) == nil && line.layoutAtRest.items.isEmpty }, "\(host.names())")
    }

    @Test("A 5,500-word dictation's card stays inside the window as it shrinks to the smallest, at both ends and at large text",
          arguments: [0, 299], [DynamicTypeSize.large, .xxxLarge])
    func cardFollowsTheWindow(index: Int, text: DynamicTypeSize) async throws {
        var entries = WindowSampleData.mixedDay(count: 300, now: Date())
        let long = (0..<5_500).map { "word\($0)" }.joined(separator: " ")
        entries[299 - index].cleanText = long
        entries[299 - index].rawText = "um " + long
        let knobs = Self.moving
        knobs.textSize = text
        let host = host(F.sampleController(entries), size: CGSize(width: 1400, height: 1000), knobs: knobs)
        defer { host.close() }
        let line = try await line(host)
        line.pointerMoved(to: point(index, on: line))
        #expect(await host.settle { card(host) != nil })
        let check: @MainActor (String) async throws -> Void = { when in
            await host.pump(.milliseconds(150))
            let shown = try #require(self.card(host)), window = host.window.frame, frame = shown.screenFrame
            #expect(window.contains(frame), "\(when): the card is \(frame) in \(window)")
            #expect(frame.maxY <= host.window.convertToScreen(line.convert(line.bounds, to: nil)).minY + 0.5, "\(when): the card covers the line")
            let buttons = host.nodes(under: shown).filter { $0.role == "AXButton" }
            #expect(buttons.count >= 5)
            for button in buttons { #expect(frame.contains(button.screenFrame), "\(when): \(button.name) at \(button.screenFrame) is outside the card at \(frame)") }
        }
        try await check("open")
        var shown: TransitionHost.Node = try #require(card(host))
        let before = try #require(host.nodes(under: shown).first { $0.name == "Before Cleanup" })
        #expect(before.press())
        try await check("with the words before cleanup")
        shown = try #require(card(host))
        let fix = try #require(host.nodes(under: shown).first { $0.name == "Fix a Word" })
        #expect(fix.press())
        await host.pump(.milliseconds(50))
        line.pointerLeft()
        await host.resize(to: CGSize(width: MainWindowMetrics.minWidth, height: MainWindowMetrics.minHeight))
        try await check("in the smallest window")
        // Every word is there: the card scrolls to the last one.
        let view = try #require(host.transcriptViews().first { $0.textStorage?.length ?? 0 > 30_000 })
        let scroll = try #require(view.enclosingScrollView)
        #expect(view.bounds.height > 1_000 && scroll.documentView!.frame.height >= view.bounds.height - 1)
        view.scrollToVisible(CGRect(x: 0, y: view.bounds.maxY - 1, width: 1, height: 1))
        #expect(view.visibleRect.maxY >= view.bounds.maxY - 1, "the last line can't be reached")
    }

    @Test("Moving from the card down to the list closes it once, within 0.4 seconds")
    func cardClosesForTheList() async throws {
        let host = host(F.sampleController(Self.day().reversed()))
        defer { host.close() }
        let line = try await line(host)
        let state = try #require(line.state)
        line.pointerMoved(to: point(1, on: line))
        #expect(await host.settle { card(host) != nil })
        line.pointerMoved(to: CGPoint(x: point(1, on: line).x, y: line.bounds.maxY - 1))
        line.pointerLeft()
        state.isCardHovered = true
        await host.pump(.milliseconds(400))
        #expect(state.cardID != nil, "the card left under the pointer")
        var changes = 0
        let watch = state.$cardID.dropFirst().sink { _ in changes += 1 }
        defer { watch.cancel() }
        state.isCardHovered = false
        await host.pump(.milliseconds(400))
        #expect(state.cardID == nil && changes == 1, "it changed \(changes) times")
        await host.pump(.milliseconds(400))
        #expect(changes == 1, "the card came back")
    }

    @Test("VoiceOver hears how many dictations there are, and with it on every row can be reached")
    func voiceOverWalksTheList() async throws {
        let entries = (0..<1_000).map { F.entry("Note number \($0) here.", minutesAgo: Double($0) / 3) }
        let scroller = GroveTodayScroller()
        let host = TransitionHost(size: CGSize(width: 1120, height: 760), controller: F.sampleController(entries)) {
            ScrollView {
                GroveTodayList(entries: entries, openID: entries[0].id, showsFocus: false, state: GroveDayLineState(), scroller: scroller,
                               picksWord: .constant(false), actions: GroveTodayActions(copy: { _ in }, howItWasWritten: { _ in }, showInHistory: { _ in }),
                               accessibilityActions: { _ in [] }, onEditing: { _, _ in }, onOpen: { _ in })
            }
            .environment(\.groveTheme, GroveTheme.resolve(scheme: .light, increaseContrast: false))
        }
        defer { host.close() }
        let rows: @MainActor () -> [String] = { host.nodes().filter { $0.role == "AXButton" && $0.name.contains("Note number") }.map { $0.name } }
        #expect(await host.settle { host.node(named: "Today’s dictations, 1,000") != nil }, "\(host.names().prefix(5))")
        #expect(rows().count < 40)
        scroller.buildsEveryRow = true
        #expect(await host.settle { scroller.rows == 0..<1_000 })
        let all = rows()
        #expect(all.count == 999 && all.last?.contains("Note number 999") == true, "\(all.count) rows, the last \(String(describing: all.last))")
    }

    @Test("The card fits inside the smallest window, wherever its bar is", arguments: [0, 150, 299])
    func cardFitsTheSmallestWindow(index: Int) async throws {
        var entries = WindowSampleData.mixedDay(count: 300, now: Date())
        for i in entries.indices where i % 3 == 0 || i == 299 - index { entries[i].cleanText = F.longText }
        let host = host(F.sampleController(entries), size: CGSize(width: MainWindowMetrics.minWidth, height: MainWindowMetrics.minHeight))
        defer { host.close() }
        let line = try await line(host)
        line.pointerMoved(to: point(index, on: line))
        #expect(await host.settle { card(host) != nil })
        await host.pump(.milliseconds(300))
        let frame = try #require(card(host)).screenFrame
        #expect(host.window.frame.contains(frame), "the card is \(frame) in \(host.window.frame)")
    }
}
