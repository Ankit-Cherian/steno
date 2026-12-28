import AppKit
import GameplayKit
import StenoKit
import SwiftUI
import Testing
@testable import Steno

/// Someone moving around the window without a plan. Each walk takes every kind of step in an order
/// drawn from its seed, and after each step compares the window with what the person has asked for
/// so far. The seed is in the test's name, so a walk that fails can be taken again.
@Suite("The window keeps its place", .serialized)
@MainActor
struct KeptPlaceWalkTests {
    typealias F = TransitionFixtures

    enum Step: CaseIterable {
        case changePage, comeBack, search, clearSearch, filter, arrowUp, arrowDown, openRow, delete, thinkAgain
        case fixWord, howItWasWritten, dictate, midnight, chooseDay, historyReadsAgain
    }

    /// Each seed takes the same steps in another order. One is enough before a merge; after it, GitHub
    /// takes more through STENO_WALKS.
    private nonisolated static let seeds = Array(1...(ProcessInfo.processInfo.environment["STENO_WALKS"].flatMap(UInt64.init) ?? 1))

    @Test("A long walk loses no search, filter, choice or place, and every key acts on what is open", arguments: seeds)
    func window(seed: UInt64) async throws {
        try await withDictation(entries: Self.entries) { session, coordinator in
            var walk = WindowWalk(session: session, coordinator: coordinator, seed: seed)
            defer { walk.host.close() }
            try await walk.start()
            // Every kind of step, twice, with other steps before and after it each time.
            for step in walk.shuffled(Step.allCases + Step.allCases) {
                let faults = try await walk.take(step)
                try Found.nothing(in: faults, "after \(walk.trail.suffix(4).joined(separator: ", "))")
            }
        }
    }

    enum SettingsStep: CaseIterable { case changePage, flipSwitch, flipAnother, discard, save, appearance, dictationCounted, overlayMoved, closeAndReopen }

    @Test("A long walk through Settings loses no edit, saves only when asked and always says which it is", arguments: seeds)
    func settings(seed: UInt64) async throws {
        var walk = SettingsWalk(seed: seed)
        defer { walk.host.close() }
        await walk.start()
        for step in walk.shuffled(SettingsStep.allCases + SettingsStep.allCases) {
            let faults = try await walk.take(step)
            try Found.nothing(in: faults, "after \(walk.trail.suffix(4).joined(separator: ", "))")
        }
    }

    /// Dictations over three days in several apps, each way they can end, none like another.
    private static var entries: [TranscriptEntry] {
        let topics = ["Send Dana the notes before Friday", "Book the room for ten", "The printer needs paper", "Friday lunch is on me",
                      "Move the review to Monday", "Pick up tomatoes and bread"]
        let states: [InsertionStatus] = [.inserted, .inserted, .copiedOnly, .failed]
        // The walk dictates, and what it adds has to be the newest at any time of day.
        return F.beforeNow((0..<18).map { index in
            F.entry("\(topics[index % topics.count]), number \(index).", minutesAgo: Double(index) * 230 + 1, status: states[index % states.count])
        })
    }
}

/// The window, and what the person walking around it expects to find.
@MainActor
private struct WindowWalk {
    typealias F = TransitionFixtures
    let session: WindowDictation
    let coordinator: ScriptedCoordinator
    let host: TransitionHost
    private(set) var trail: [String] = []
    private let random: GKMersenneTwisterRandomSource

    private var page = StenoTab.history
    private var query = ""
    private var filter = HistoryFilter.all
    /// The dictation the person opened, also while a search hides it.
    private var chosen: UUID?
    /// The dictation whose words can be clicked to fix one.
    private var picking: UUID?
    private var day: String?

    init(session: WindowDictation, coordinator: ScriptedCoordinator, seed: UInt64) {
        self.session = session
        self.coordinator = coordinator
        random = GKMersenneTwisterRandomSource(seed: seed)
        let controller = session.controller
        host = TransitionHost(controller: controller) { ContentView(initialTab: .history) }
    }

    func shuffled<T>(_ items: [T]) -> [T] { random.arrayByShufflingObjects(in: items) as? [T] ?? items }
    private func any<T>(_ items: [T]) -> T { items[random.nextInt(upperBound: items.count)] }

    private var listed: [TranscriptEntry] { HistoryRules.entries(session.controller.recentEntries, matching: query, filter: filter) }
    /// What is open: the choice, or the first dictation listed while the choice isn't.
    private var open: TranscriptEntry? { listed.first { $0.id == chosen } ?? listed.first }

    mutating func start() async throws {
        await host.settle { host.transcriptViews().first != nil }
        host.window.makeKey()
        chosen = open?.id
    }

    // MARK: Steps

    /// Does `step` the way a person does, notes what it asks for, and returns what the window has wrong after it.
    mutating func take(_ step: KeptPlaceWalkTests.Step) async throws -> [String] {
        trail.append("\(step)")
        let before = open?.id
        switch step {
        case .changePage: try await show(any(StenoTab.allCases.filter { $0 != page }))
        case .comeBack:
            let back = page
            try await show(any(StenoTab.allCases.filter { $0 != page }))
            try await show(back)
        case .search:
            try await show(.history)
            if !query.isEmpty { try await host.press("Clear search") }
            query = any(["Friday", "number 1", "mail", "nothing says this"])
            try await host.type(query, into: "Search dictations")
        case .clearSearch:
            try await show(.history)
            if !query.isEmpty { try await host.press("Clear search") }
            query = ""
        case .filter:
            try await show(.history)
            filter = any(HistoryFilter.allCases)
            try await host.choose(menuItem: filter.menuTitle)
        case .arrowUp, .arrowDown:
            try await show(.history)
            try await move(step == .arrowUp ? -1 : 1)
        case .openRow:
            try await show(.history)
            guard let row = rows.isEmpty ? nil : any(rows) else { break }
            #expect(row.press())
            chosen = Self.id(of: row)
        case .delete, .thinkAgain:
            try await show(.history)
            try await delete(answering: step == .delete)
        case .fixWord:
            try await show(.history)
            await host.keyPress(14, characters: "e", modifiers: .command)
            if let open { (chosen, picking) = (open.id, open.id) }
        case .howItWasWritten:
            try await show(.history)
            await host.keyPress(34, characters: "i", modifiers: .command)
            if let open { chosen = open.id }
        case .dictate: try await dictate()
        case .midnight: NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
        case .chooseDay:
            try await show(.insights)
            let cells = InsightsTransitionTests.cells(host).filter { $0.accessibilityFrame().width > 1 }
            let cell = try #require(cells.isEmpty ? nil : any(cells))
            #expect(cell.accessibilityPerformPress())
            day = cell.accessibilityLabel()
        case .historyReadsAgain:
            // What the window says after History could not be read, once it can be again.
            session.controller.storageNotice = StorageRecoveryNotice(
                message: "History couldn't be read.", fileURL: session.directory.appendingPathComponent("history.json"), recoverableText: nil, recoverableTextIsConcealed: nil)
            await host.settle()
            await session.controller.refreshHistory()
        }
        // Another dictation on the page starts plain, and leaving the page ends what was started there.
        if page != .history || open?.id != before && step != .fixWord { picking = nil }
        var found: [String] = []
        await host.settle(timeout: .seconds(5)) { found = faults; return found.isEmpty }
        return found
    }

    private mutating func show(_ next: StenoTab) async throws {
        guard next != page else { return }
        try await host.selectSegment(next.title)
        (page, picking) = (next, nil)
        await host.settle(timeout: .seconds(5)) { faults.isEmpty }
    }

    /// The list's keys, as after Tab reaches it.
    private func move(to keys: GroveKeyView?) { if let keys { host.window.makeFirstResponder(keys) } }

    private mutating func move(_ offset: Int) async throws {
        move(to: host.views(GroveKeyView.self).first)
        await host.keyPress(offset < 0 ? 126 : 125, characters: offset < 0 ? "\u{F700}" : "\u{F701}")
        guard let index = listed.firstIndex(where: { $0.id == open?.id }) else { return }
        chosen = listed[max(0, min(listed.count - 1, index + offset))].id
    }

    private mutating func delete(answering yes: Bool) async throws {
        guard let doomed = open, let index = listed.firstIndex(where: { $0.id == doomed.id }) else { return }
        move(to: host.views(GroveKeyView.self).first)
        await host.keyPress(51, characters: "\u{7F}")
        try #require(await host.settle { host.node(named: HistoryRules.deleteOneTitle) != nil }, "Delete did not ask, after \(trail)")
        // The page behind a question stands still.
        await host.keyPress(125, characters: "\u{F701}")
        await host.settle()
        #expect(words == doomed.cleanText, "an arrow key moved History behind the question, after \(trail)")
        let button = yes ? host.nodes(named: HistoryRules.deleteOneButton).last : host.node(named: "Cancel")
        host.moveKeyboardFocus(to: try #require(button, "\(host.names())"))
        await host.settle()
        await host.keyPress(49, characters: " ")
        try #require(await host.settle { host.node(named: HistoryRules.deleteOneTitle) == nil }, "the question stayed, after \(trail)")
        if yes {
            try #require(await host.settle { !session.controller.recentEntries.contains { $0.id == doomed.id } })
            if chosen == doomed.id { chosen = listed.isEmpty ? session.controller.recentEntries.first?.id : listed[min(index, listed.count - 1)].id }
        }
        if listed.isEmpty {
            await host.settle()
            withKnownIssue("Deleting the only dictation a search or filter lists leaves the keyboard nowhere") {
                #expect(host.window.firstResponder !== host.window)
            }
            return
        }
        guard await host.settle(timeout: .seconds(5), until: { host.window.firstResponder is GroveKeyView }) else {
            throw Found(description: "the keyboard is in \(String(describing: host.window.firstResponder)), after \(trail.suffix(4).joined(separator: ", "))")
        }
    }

    private func dictate() async throws {
        let controller = session.controller, count = controller.recentEntries.count
        await coordinator.script(.init(text: any(["Friday works", "Call the printer", "Lunch at one"]) + ", dictation \(count).", status: .inserted))
        controller.toggleHandsFree()
        try #require(await eventuallyOnMain { controller.isRecording && !controller.hasStartInProgress })
        controller.stopRecording()
        try #require(await eventuallyOnMain { controller.recordingLifecycleState == .idle && controller.recentEntries.count == count + 1 })
    }

    // MARK: What the window shows

    /// The dictation on the page, which keeps its last two words together with a no-break space.
    private var words: String? { host.transcriptViews().first?.string.replacingOccurrences(of: "\u{A0}", with: " ") }
    private var rows: [TransitionHost.Node] { host.nodes().filter { $0.identifier.hasPrefix("history.row.") } }
    private static func id(of row: TransitionHost.Node) -> UUID? { UUID(uuidString: String(row.identifier.dropFirst("history.row.".count))) }

    private var faults: [String] {
        var found: [String] = []
        let shown = host.views(NSSegmentedControl.self).first { $0.segmentCount == StenoTab.allCases.count }
        if shown?.label(forSegment: shown?.selectedSegment ?? 0) != page.title { found.append("the window is not on \(page.title)") }
        if session.controller.storageNotice != nil { found.append("it still says that History can’t be read") }
        switch page {
        case .today: break
        case .history: found += historyFaults
        case .insights:
            let marked = InsightsTransitionTests.cells(host).filter { $0.isAccessibilitySelected() }.map { $0.accessibilityLabel() ?? "" }
            // A dictation on the chosen day changes how much is said about it.
            if let day, marked.map(Self.date) != [Self.date(day)] { found.append("the chosen day is \(marked), not \(day)") }
        }
        return found
    }

    private static func date(_ label: String) -> Substring { label.prefix { $0 != "." } }

    private var historyFaults: [String] {
        var found: [String] = []
        let field = host.views(NSTextField.self).first { $0.isEditable && $0.accessibilityLabel() == "Search dictations" }
        if let field, field.stringValue != query { found.append("the search says “\(field.stringValue)”, not “\(query)”") }
        // A long list builds the rows near its opening, so those are a run of what is listed.
        let ids = rows.compactMap(Self.id), wanted = listed.map(\.id)
        let first = ids.first.flatMap { wanted.firstIndex(of: $0) } ?? 0
        if ids.isEmpty != wanted.isEmpty || ids != Array(wanted.dropFirst(first).prefix(ids.count)) {
            found.append("\(ids.count) rows are not the \(wanted.count) that “\(query)” and \(filter) list")
        }
        let read = words
        if read != open?.cleanText { found.append("the page shows “\(read ?? "nothing")”, not “\(open?.cleanText ?? "nothing")”") }
        let marked = rows.filter(\.isSelected).compactMap(Self.id)
        if let open, ids.contains(open.id), marked != [open.id] { found.append("\(marked.count) rows are marked, not the open one") }
        let picks = (host.transcriptViews().first?.delegate as? TranscriptTextView.Coordinator)?.picksWord ?? false
        if picks != (picking != nil && picking == open?.id) { found.append(picks ? "a click still fixes a word" : "a click doesn’t fix a word") }
        return found
    }
}

/// The Settings window, and the switches the person walking around it has turned since the last save.
@MainActor
private struct SettingsWalk {
    let controller = TransitionFixtures.sampleController()
    let session: SettingsSession
    private(set) var host: TransitionHost
    private(set) var trail: [String] = []
    private let random: GKMersenneTwisterRandomSource

    private var page = SettingsSection.recording
    /// What is saved, by page and switch, read the first time each page opens.
    private var saved: [SettingsSection: [String: Int]] = [:]
    private var turned: Set<[String]> = []

    init(seed: UInt64) {
        session = SettingsSession(previewDraft: SettingsDraftState(saved: controller.preferences), section: page)
        random = GKMersenneTwisterRandomSource(seed: seed)
        host = Self.open(controller, session)
    }

    private static func open(_ controller: DictationController, _ session: SettingsSession) -> TransitionHost {
        TransitionHost(size: CGSize(width: 860, height: 1_000), controller: controller) { SettingsView(session: session) }
    }

    func shuffled<T>(_ items: [T]) -> [T] { random.arrayByShufflingObjects(in: items) as? [T] ?? items }
    private func any<T>(_ items: [T]) -> T { items[random.nextInt(upperBound: items.count)] }

    mutating func start() async {
        await host.settle { !switches.isEmpty }
        saved[page] = switches
    }

    private var switches: [String: Int] {
        let found = host.nodes().filter { $0.role == "AXCheckBox" }.compactMap { node in node.number.map { (node.name, $0) } }
        return Dictionary(found, uniquingKeysWith: { first, _ in first })
    }

    mutating func take(_ step: KeptPlaceWalkTests.SettingsStep) async throws -> [String] {
        trail.append("\(step)")
        switch step {
        case .changePage: try await show(any(SettingsSection.allCases.filter { $0 != page }))
        case .flipSwitch, .flipAnother:
            if (saved[page] ?? [:]).isEmpty { try await show(any([.recording, .microphone, .engine, .media, .output, .general])) }
            let free = host.nodes().filter { $0.role == "AXCheckBox" && $0.isEnabled }.map(\.name)
            guard !free.isEmpty else { break }
            let name = any(free)
            try await host.press(name)
            turned.formSymmetricDifference([[page.rawValue, name]])
        case .discard, .save:
            guard !turned.isEmpty else { break }
            try await host.press(step == .save ? "Save Changes" : "Discard")
            if step == .save { for change in turned { saved[SettingsSection(rawValue: change[0])!]![change[1]]! ^= 1 } }
            turned = []
        // Each of these is saved while the window is open, and none is an edit.
        case .appearance:
            var appearance = session.preferences.appearance
            appearance.mode = any(StenoAppearanceMode.allCases.filter { $0 != appearance.mode })
            session.applyAppearance(appearance, controller: controller)
        case .dictationCounted: controller.preferences.general.successNoticesShown = (controller.preferences.general.successNoticesShown ?? 0) + 1
        case .overlayMoved: controller.preferences.recording.overlayArrangement = controller.preferences.recording.overlayArrangement == nil ? .init() : nil
        case .closeAndReopen:
            host.close()
            host = Self.open(controller, session)
        }
        var found: [String] = []
        await host.settle(timeout: .seconds(5)) { found = faults; return found.isEmpty }
        return found
    }

    private mutating func show(_ next: SettingsSection) async throws {
        let item = try #require(host.node(identifier: "settings.section.\(next.rawValue)"))
        #expect(item.press())
        page = next
        await host.settle { host.node(identifier: "settings.section.\(next.rawValue)")?.isSelected == true }
        await host.settle()
        if saved[next] == nil { saved[next] = switches }
    }

    private var faults: [String] {
        var found: [String] = []
        for (name, value) in switches {
            let wanted = (saved[page]?[name] ?? value) ^ (turned.contains([page.rawValue, name]) ? 1 : 0)
            if value != wanted { found.append("\(page) › \(name) is \(value), not \(wanted)") }
        }
        let canSave = host.node(named: "Save Changes")?.isEnabled ?? false, canDiscard = host.node(named: "Discard")?.isEnabled ?? false
        if canSave != !turned.isEmpty || canDiscard != !turned.isEmpty { found.append("Save is \(canSave) and Discard \(canDiscard) with \(turned.count) edits") }
        let says = host.nodes(under: host.node(named: "Unsaved changes")).map(\.text)
        // The switches for the ways to insert are one setting, their order.
        let ways = Set([InsertionMethod.direct, .accessibility].map { InsertionSettingsSection.title(for: $0) }), changes = Set(turned.map { ways.contains($0[1]) ? ["order"] : $0 }).count
        let count = changes == 1 ? "1 unsaved change" : "\(changes) unsaved changes"
        if !turned.isEmpty, !says.contains(where: { $0.localizedCaseInsensitiveContains(count) }) { found.append("the bar says \(says), not \(count)") }
        if turned.isEmpty, !says.contains("No unsaved changes"), !says.contains(where: { $0.hasPrefix("Saved") }) { found.append("the bar says \(says) with no edits") }
        // Whatever a page switches off while there are edits, it switches on again after them.
        let waits = host.nodes().filter { $0.help.contains("Save or discard your changes") }
        if turned.isEmpty, !waits.isEmpty { found.append("\(page) waits for edits that nobody made") }
        return found
    }
}
