import AppKit
import StenoKit
import SwiftUI
import Testing
@testable import Steno

/// History without a pointer: every action has a key or a control the keyboard reaches, the rows
/// say what they are, and a delete leaves the keyboard where the next key does something.
@Suite("History by keyboard and VoiceOver", .serialized)
@MainActor
struct HistoryKeyboardTransitionTests {
    typealias F = TransitionFixtures

    private func host(_ controller: DictationController, feedback: GroveFeedback = GroveFeedback(), selected: UUID?) -> TransitionHost {
        TransitionHost(controller: controller) {
            GroveRenderHarness.window(.history, controller: controller, feedback: feedback) { GroveHistoryView(initialSelectedEntryID: selected) }
        }
    }

    private func readerText(_ host: TransitionHost) -> String? { host.transcriptViews().first?.string }
    private func asks(_ host: TransitionHost) -> Bool { host.node(named: HistoryRules.deleteOneTitle) != nil }

    /// How Delete was asked for, and how the question was answered.
    enum Way: CaseIterable { case keyThenClick, keyThenKeyboard, readerThenKeyboard, keyThenEscape }

    @Test("After Delete is answered the list has the keyboard, and the arrows go on from the open dictation", arguments: Way.allCases)
    func deletingKeepsTheKeyboard(way: Way) async throws {
        let entries = (0..<5).map { F.entry("Dictation number \($0).", minutesAgo: Double($0)) }
        try await withDictation(entries: entries) { session, _ in
            let feedback = GroveFeedback()
            feedback.announce = { _ in }
            let host = host(session.controller, feedback: feedback, selected: entries[1].id)
            defer { host.close() }
            try #require(await host.settle { readerText(host) == entries[1].cleanText })
            if way == .readerThenKeyboard {
                host.moveKeyboardFocus(to: try #require(host.node(named: "Delete")))
                await host.settle()
                await host.keyPress(49, characters: " ")
            } else {
                try await host.pressRow(containing: "number 1", in: "Dictations")
                await host.key(51)
            }
            try #require(await host.settle { asks(host) }, "Delete did not ask")

            switch way {
            case .keyThenClick:
                #expect(try #require(host.nodes(named: HistoryRules.deleteOneButton).last).press())
            case .keyThenKeyboard, .readerThenKeyboard:
                host.moveKeyboardFocus(to: try #require(host.nodes(named: HistoryRules.deleteOneButton).last))
                await host.settle()
                await host.keyPress(49, characters: " ")
            case .keyThenEscape:
                await host.keyPress(53, characters: "\u{1B}")
            }
            let deleted = way != .keyThenEscape
            try #require(await host.settle { !asks(host) && session.controller.recentEntries.count == (deleted ? 4 : 5) })
            #expect(await host.settle { readerText(host) == entries[deleted ? 2 : 1].cleanText }, "\(readerText(host) ?? "nothing")")
            #expect(await host.settle(timeout: .seconds(3)) { host.window.firstResponder is GroveKeyView },
                    "the keyboard is in \(String(describing: host.window.firstResponder))")
            await host.key(125)
            #expect(await host.settle(timeout: .seconds(3)) { readerText(host) == entries[deleted ? 3 : 2].cleanText },
                    "Down opened \(readerText(host) ?? "nothing")")
        }
    }

    @Test("While Delete is being asked, the list's keys leave the dictations behind it alone")
    func keysWaitForTheAnswer() async throws {
        let entries = (0..<4).map { F.entry("Dictation number \($0).", minutesAgo: Double($0)) }
        let host = host(F.sampleController(entries), selected: entries[1].id)
        defer { host.close() }
        try #require(await host.settle { readerText(host) == entries[1].cleanText })
        try await host.pressRow(containing: "number 1", in: "Dictations")
        await host.key(51)
        try #require(await host.settle { asks(host) })
        await host.keyPress(125, characters: "\u{F701}")
        #expect(readerText(host) == entries[1].cleanText, "Down moved to \(readerText(host) ?? "nothing") behind the question")
    }

    @Test("Everything in a row's menu is also a control the keyboard reaches or a menu bar command")
    func everyActionIsReachable() async throws {
        var entry = F.entry("Move the meeting to Friday.", raw: "um move the meeting to friday", original: "Move the meeting to friday.")
        entry.record = WindowSampleData.latestRecord
        let host = host(F.sampleController([entry, F.entry("Pick up tomatoes.", minutesAgo: 5)]), selected: entry.id)
        defer { host.close() }
        // The spoken words are on the page as well.
        try #require(await host.settle(timeout: .seconds(5)) { host.transcriptViews().contains { $0.string == GroveFlowText.displayText(entry.cleanText) } },
                     "\(host.transcriptViews().map(\.string))")
        host.window.recalculateKeyViewLoop()
        await host.settle()
        for name in ["Copy", "Fix a Word", "Clean Up Again", "Restore Original Cleanup", "Delete"] {
            let node = try #require(host.nodes().first { $0.name == name && $0.role == "AXButton" }, "no \(name): \(host.names())")
            #expect(node.isFocusTarget || host.keyView(for: node) != nil, "the keyboard can't reach \(name)")
        }
        // How It Was Written is on the page, and ⌘I brings it into view.
        #expect(host.node(named: "How it was written") != nil)
        let menus = NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items).map(\.title) ?? []
        #expect(menus.contains("How It Was Written") && menus.contains("Fix a Word…") && menus.contains("Search History"))
        // Delete All History, the filters and the search.
        #expect(host.node(identifier: "history.more")?.isFocusTarget == true)
        #expect(host.node(named: "Search dictations")?.isFocusTarget == true)
    }

    @Test("A row says its words, app, time and what became of it, the open one is selected, and days are headings")
    func rowsSayWhatTheyAre() async throws {
        let entries = [F.entry("Send the plan."), F.entry("Book a table.", minutesAgo: 5, status: .copiedOnly),
                       F.entry("Call Dana back.", minutesAgo: 24 * 60)]
        let host = host(F.sampleController(entries), selected: entries[0].id)
        defer { host.close() }
        try #require(await host.settle { readerText(host) == entries[0].cleanText })
        let row = { (index: Int) in host.node(identifier: "history.row.\(entries[index].id.uuidString)") }
        for (index, words) in ["Send the plan.", "Book a table.", "Call Dana back."].enumerated() {
            let node = try #require(row(index))
            let time = ClockTime.string(entries[index].createdAt)
            #expect(node.role == "AXButton")
            #expect(node.name.hasPrefix("\(words), \(AppNames.name(for: entries[index])), "), "\(node.name)")
            #expect(node.name.contains(time), "“\(node.name)” doesn't say \(time)")
            #expect(node.help == "Shows this dictation")
            #expect(node.isSelected == (index == 0))
        }
        #expect(row(1)?.name.localizedCaseInsensitiveContains("copied") == true, "\(row(1)?.name ?? "")")
        let headings = host.nodes().filter { $0.role == "AXHeading" }.map(\.text)
        #expect(headings.contains("Today") && headings.contains("Yesterday"), "\(headings)")

        #expect(try #require(row(1)).press())
        #expect(await host.settle { row(1)?.isSelected == true && row(0)?.isSelected == false && readerText(host) == entries[1].cleanText })
    }
}
