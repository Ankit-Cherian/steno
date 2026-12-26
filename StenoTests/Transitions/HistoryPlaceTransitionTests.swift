import AppKit
import StenoKit
import SwiftUI
import Testing
@testable import Steno

@MainActor
@Suite("History keeps its place", .serialized)
struct HistoryPlaceTransitionTests {
    typealias F = TransitionFixtures

    private func host(_ controller: DictationController, _ view: GroveHistoryView, places: SectionPlaces? = nil) -> TransitionHost {
        TransitionHost(controller: controller) {
            GroveRenderHarness.window(.history, controller: controller) { view.environment(\.sectionPlaces, places) }
        }
    }

    private func readerText(_ host: TransitionHost) -> String? { host.transcriptViews().first?.string }

    @Test("Deleting the open dictation moves to the one next to it, not to the newest")
    func deletingMovesToTheNeighbour() async throws {
        let entries = (0..<5).map { F.entry("Dictation number \($0).", minutesAgo: Double($0)) }
        try await withDictation(entries: entries) { session, _ in
            let host = host(session.controller, GroveHistoryView(initialSelectedEntryID: entries[3].id))
            defer { host.close() }
            try #require(await host.settle { readerText(host) == entries[3].cleanText }, "\(readerText(host) ?? "nothing")")
            session.controller.deleteEntry(entries[3])
            try #require(await host.settle { session.controller.recentEntries.count == 4 })
            await host.settle()
            let shown = readerText(host)
            #expect(shown == entries[4].cleanText || shown == entries[2].cleanText, "History shows \(shown ?? "nothing")")
        }
    }

    @Test("History opened at a dictation from Today forgets the older filter")
    func openingFromTodayForgetsTheFilter() async throws {
        let entries = [F.entry("Newest words."), F.entry("Older words.", minutesAgo: 5)]
        let controller = F.sampleController(entries)
        let places = SectionPlaces()
        places.historyFilter = HistoryFilter.allCases.first { $0 != .all }
        let request = HistoryFocusRequest(entryID: entries[1].id, showsWhatHappened: false)
        let first = host(controller, GroveHistoryView(focusRequest: .constant(request)), places: places)
        try #require(await first.settle { readerText(first) == entries[1].cleanText }, "\(readerText(first) ?? "nothing")")
        await first.settle()
        first.close()
        #expect(places.historyFilter == .all, "coming back to History shows \(String(describing: places.historyFilter))")
    }

    @Test("Fix a Word… on a dictation that isn't open starts Fix a Word on it")
    func fixWordFromAnotherRow() async throws {
        let entries = [F.entry("Dana met Bryan."), F.entry("Pick up tomatoes.", minutesAgo: 5)]
        let controller = F.sampleController(entries)
        let host = host(controller, GroveHistoryView(initialSelectedEntryID: entries[0].id))
        defer { host.close() }
        try #require(await host.settle { readerText(host) == entries[0].cleanText })
        let row = try #require(host.node(identifier: "history.row.\(entries[1].id.uuidString)"))
        let frame = host.hostingRect(fromScreen: row.screenFrame)
        let menu = try #require(contextMenu(in: host, at: CGPoint(x: frame.midX, y: frame.midY)), "no context menu")
        let index = try #require(menu.items.firstIndex { $0.title == "Fix a Word…" }, "\(menu.items.map(\.title))")
        menu.performActionForItem(at: index)
        try #require(await host.settle { readerText(host) == entries[1].cleanText })
        await host.settle()
        #expect(host.names().contains { $0.hasPrefix("Choose from a List") }, "\(host.names())")
    }

    @Test("Fix a Word… on the open dictation starts Fix a Word on it")
    func fixWordFromTheOpenRow() async throws {
        let entries = [F.entry("Dana met Bryan."), F.entry("Pick up tomatoes.", minutesAgo: 5)]
        let controller = F.sampleController(entries)
        let host = host(controller, GroveHistoryView(initialSelectedEntryID: entries[0].id))
        defer { host.close() }
        try #require(await host.settle { readerText(host) == entries[0].cleanText })
        let row = try #require(host.node(identifier: "history.row.\(entries[0].id.uuidString)"))
        let frame = host.hostingRect(fromScreen: row.screenFrame)
        let menu = try #require(contextMenu(in: host, at: CGPoint(x: frame.midX, y: frame.midY)), "no context menu")
        let index = try #require(menu.items.firstIndex { $0.title == "Fix a Word…" })
        menu.performActionForItem(at: index)
        await host.settle()
        #expect(host.names().contains { $0.hasPrefix("Choose from a List") }, "\(host.names())")
    }

    /// Nothing is copied here, because that would write to the real clipboard. The test looks at
    /// which view would do the copy: only Steno's own text view can mark a copy as private.
    @Test("Every selectable text of a password-field dictation marks its copies as private")
    func beforeCleanupKeepsThePrivateMark() async throws {
        var entry = F.entry("Hunter two.", status: .copiedOnly, raw: "um hunter two")
        entry.concealedCopy = true
        let controller = F.sampleController([entry])
        let host = host(controller, GroveHistoryView(initialSelectedEntryID: entry.id, initialBeforeCleanupExpanded: true))
        defer { host.close() }
        try #require(await host.settle { host.node { $0.text.hasPrefix("Cleanup removed") } != nil })
        let selectable = host.views(NSView.self).filter {
            !($0 is GroveKeyView) && $0.responds(to: #selector(NSText.copy(_:)))
        }
        let marked = selectable.filter { ($0 as? TranscriptNSTextView)?.concealsCopy == true }
        #expect(!marked.isEmpty)
        let unmarked = selectable.filter { ($0 as? TranscriptNSTextView)?.concealsCopy != true }
        #expect(unmarked.isEmpty, "\(unmarked.map { NSStringFromClass(type(of: $0)) })")
    }

    @Test("Deleting the last dictation in the list opens the one that is now last")
    func deletingTheLastRow() async throws {
        let entries = (0..<3).map { F.entry("Dictation number \($0).", minutesAgo: Double($0)) }
        try await withDictation(entries: entries) { session, _ in
            let host = host(session.controller, GroveHistoryView(initialSelectedEntryID: entries[2].id))
            defer { host.close() }
            try #require(await host.settle { readerText(host) == entries[2].cleanText })
            session.controller.deleteEntry(entries[2])
            #expect(await host.settle { readerText(host) == entries[1].cleanText }, "\(readerText(host) ?? "nothing")")
        }
    }

    @Test("Counts of a thousand or more are written as Insights writes them")
    func largeCountsHaveSeparators() async throws {
        let long = Array(repeating: "word", count: 1_200).joined(separator: " ")
        let entries = [F.entry(long)] + (1..<1_100).map { F.entry("A word, number \($0).", minutesAgo: Double($0) / 60) }
        let host = host(F.sampleController(entries), GroveHistoryView(searchQuery: .constant("word"), initialSelectedEntryID: entries[0].id))
        defer { host.close() }
        try #require(await host.settle { host.nodes().contains { $0.text.contains("dictations match") } }, "\(host.names())")
        #expect(host.nodes().contains { $0.text == "\(1_100.formatted()) dictations match “word”" })
        #expect(await host.settle { host.node(named: "Show All \(1_200.formatted()) Words") != nil },
                "\(host.names().filter { $0.hasPrefix("Show All") })")
    }

    @Test("One click on a word opens Fix a Word on it; a click beside the text does not")
    func oneClickPicksAWord() async throws {
        let entry = F.entry("Dana met Bryan.")
        let host = host(F.sampleController([entry]), GroveHistoryView(initialSelectedEntryID: entry.id))
        defer { host.close() }
        try #require(await host.settle { readerText(host) == entry.cleanText })
        let view = try #require(host.transcriptViews().first)
        let word = try #require(view.rect(for: ("Dana met Bryan." as NSString).range(of: "Bryan")))
        try click(view, at: CGPoint(x: word.midX, y: word.midY), in: host)
        await host.settle()
        #expect(host.popoverWindows.isEmpty, "a click opened the form without Fix a Word")

        try await host.press("Fix a Word")
        try #require(await host.settle { (view.delegate as? TranscriptTextView.Coordinator)?.picksWord == true })
        try click(view, at: CGPoint(x: word.maxX + 60, y: word.midY), in: host)
        await host.settle()
        #expect(host.popoverWindows.isEmpty, "a click beside the words opened the form")
        try click(view, at: CGPoint(x: word.midX, y: word.midY), in: host)
        #expect(await host.settle { host.popoverWindows.contains { $0.contentView != nil } }, "no popover")
    }

    /// A press and release on the text view itself. The release is queued first, because the view
    /// waits for it inside `mouseDown`.
    private func click(_ view: NSTextView, at point: CGPoint, in host: TransitionHost) throws {
        let location = view.convert(point, to: nil)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: host.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        host.window.postEvent(try event(.leftMouseUp), atStart: true)
        view.mouseDown(with: try event(.leftMouseDown))
    }

    /// Asks the view under `point` for its menu, as AppKit does on a right click. No event is posted.
    private func contextMenu(in host: TransitionHost, at point: CGPoint) -> NSMenu? {
        guard let content = host.window.contentView else { return nil }
        let inWindow = content.convert(point, to: nil)
        guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: inWindow, modifierFlags: [], timestamp: 0,
                                             windowNumber: host.window.windowNumber, context: nil, eventNumber: 0,
                                             clickCount: 1, pressure: 1) else { return nil }
        var view = content.hitTest(content.superview?.convert(inWindow, from: nil) ?? inWindow)
        while let current = view {
            if let menu = current.menu(for: event) { return menu }
            view = current.superview
        }
        return nil
    }
}
