import AppKit
import StenoKit
import SwiftUI
import Testing
@testable import Steno

/// Every page, Settings page and setup step, from the app's own lists, opened large and then made
/// as small as it goes, with the hardest content the samples have. Nothing here knows what a page
/// should hold: it checks what is true of any page, so a new one is covered the day it is added.
@Suite("Every page at its worst", .serialized)
@MainActor
struct WindowWalkTests {
    enum Screen: CustomTestStringConvertible, Sendable {
        case page(StenoTab, IsolatedReviewControls.ReviewState)
        case settings(SettingsSection)
        case setup(OnboardingStep)

        /// Left out: the setup guide has its own case, 1,000 dictations look like many, and the
        /// worst case holds what the two easy states do.
        private static let covered: Set<IsolatedReviewControls.ReviewState> = [.onboarding, .thousand, .ready, .one]

        /// History and Insights look the same whether or not Steno is listening, so Today stands in for them.
        static let all: [Screen] = StenoTab.allCases.flatMap { tab in
            IsolatedReviewControls.ReviewState.allCases.filter { state in
                !covered.contains(state) && (tab == .today || ![.recording, .finishing].contains(state))
            }.map { Screen.page(tab, $0) }
        } + SettingsSection.allCases.map(Screen.settings) + OnboardingStep.allCases.map(Screen.setup)

        var testDescription: String {
            switch self {
            case .page(let tab, let state): "\(tab.title), \(state.rawValue)"
            case .settings(let section): "Settings, \(section.title)"
            case .setup(let step): "Setup, \(step.name)"
            }
        }

        @MainActor var smallest: CGSize {
            if case .settings = self { SettingsWindowRoot.minimumSize } else { GroveRenderHarness.minimumSize }
        }

        /// The five colors take turns, so each is seen on several pages.
        var color: StenoColor {
            let index = Self.all.firstIndex { $0.testDescription == testDescription } ?? 0
            return StenoColor.allCases[index % StenoColor.allCases.count]
        }
    }

    /// The system text size, which a test changes as System Settings does.
    @MainActor final class SystemText { var points = SystemTextSize.baselineBodyPointSize }

    static func open(_ screen: Screen, knobs: TransitionKnobs, text: SystemTextSize) -> TransitionHost {
        let settings = SettingsWindowRenderingTests()
        let controller = settings.makeController(.light)
        controller.preferences.appearance.color = screen.color
        let content: AnyView
        switch screen {
        case .page(let tab, let state):
            IsolatedReviewControls.stage(state, on: controller)
            // Each state opens with another of the worst dictations: long, unbreakable, right to left, failed.
            if state != .empty {
                let latest = [.recording: 3, .finishing: 4, .recovery: 9][state] ?? 0
                controller.recentEntries = Array(WindowSampleData.worstCaseEntries().dropFirst(latest))
            }
            content = AnyView(ContentView(initialTab: tab))
        case .settings(let section):
            // The chosen microphone is unplugged, and a test runs.
            let session = settings.session(for: controller, section: section, edit: { preferences in
                GroveBreakUIRenderingTests.worstPreferences(&preferences)
                preferences.inputDeviceID = "unplugged"
            }, microphone: .preview(devices: SettingsPreviewData.devices, testingAt: 0.58))
            content = AnyView(SettingsView(session: session).followsSystemTextSize())
        case .setup(let step):
            content = AnyView(OnboardingView(initialStep: step.rawValue).followsSystemTextSize())
        }
        return TransitionHost(size: CGSize(width: 1_120, height: 900), controller: controller, knobs: knobs) {
            content.environment(\.systemTextSize, text)
        }
    }

    @Test("Everything can be reached, read and told apart at the smallest size, also with the largest text", arguments: Screen.all)
    func holdsUp(_ screen: Screen) async throws {
        let knobs = TransitionKnobs(), system = SystemText(), text = SystemTextSize(read: { system.points })
        let host = Self.open(screen, knobs: knobs, text: text)
        defer { host.close() }
        await host.settle()
        let folded = host.nodes().filter { [$0.value, $0.valueDescription].contains("Collapsed") }
        if !folded.isEmpty {
            for part in folded { _ = part.press() }
            await host.settle()
        }
        await host.resize(to: screen.smallest)
        let usual = WindowInspection(host)
        let picture = try #require(DrawnWindow(host))
        var faults = (usual.faults + usual.faint(in: picture) + (try usual.misnamed(in: picture))).map { "at the smallest size: \($0)" }
        let heights = usual.textHeights

        system.points = 26
        text.refresh()
        knobs.scheme = .dark
        await host.settle()
        let large = WindowInspection(host)
        faults += large.faults.map { "with the largest text: \($0)" }
        faults += large.faint(in: try #require(DrawnWindow(host))).map { "in the dark: \($0)" }
        let small = Set(large.textHeights.filter { words, height in heights[words].map { height < $0 + 0.5 } ?? false }.keys)
        let fixed = small.subtracting([Self.fixedHint]).sorted()
        if !fixed.isEmpty { faults.append("did not grow with the system’s text size: \(fixed)") }
        if small.contains(Self.fixedHint) {
            withKnownIssue("Today's recording card keeps its words at 22 pt at every text size") { #expect(!small.contains(Self.fixedHint)) }
        }
        try Found.nothing(in: faults, screen.testDescription)
    }

    private static let fixedHint = "Your words appear here as you speak."

    // MARK: The menu bar panel

    /// Every state, with each section that opens, and each choice made in turn in one open panel.
    @Test("The menu bar panel shows one choice at a time, with every item inside it and named", arguments: MenuBarState.all)
    func menuPanelHoldsUp(_ state: MenuBarState) async throws {
        let menus = MenuPanelTransitionTests(), presenter = menus.makePresenter()
        defer { presenter.close() }
        let devices = [InputDeviceOption(id: "a", name: "Built-in Microphone", isDefault: true)]
            + (1...4).map { InputDeviceOption(id: "\($0)", name: "Conference Room \($0) Speakerphone with a Very Long Product Name", isDefault: false) }
        func snapshot(_ device: String?) -> MenuBarSnapshot {
            MenuBarSnapshot(lifecycle: state.lifecycle, isRecording: state.isRecording, recordingStartedAt: nil,
                            entries: WindowSampleData.worstCaseEntries(), microphoneDenied: state.microphoneDenied,
                            canPasteLast: true, devices: devices, selectedDeviceID: device)
        }
        menus.show(presenter, snapshot(nil))
        for row in presenter.state.layout.targets { if case .disclosure(let section) = row.behaviour { presenter.state.setExpanded(section, true) } }
        for device in [nil, "unplugged"] + devices.map(\.id).map(Optional.some) + [nil] {
            presenter.refresh(snapshot: snapshot(device), targetAppName: "Mail")
            let rows = presenter.state.layout.targets
            func items() -> [NSAccessibilityElement] {
                (presenter.panel.contentView?.accessibilityChildren() ?? []).dropFirst().compactMap { $0 as? NSAccessibilityElement }
            }
            #expect(await eventuallyOnMain { items().map { $0.accessibilityLabel() } == rows.map(\.accessibilityLabel) },
                    "read \(items().map { $0.accessibilityLabel() ?? "" }), drawn \(rows.map(\.accessibilityLabel))")
            let chosen = items().filter { $0.isAccessibilitySelected() }.map { $0.accessibilityLabel() ?? "" }
            #expect(chosen.count <= 1, "\(state) with \(device ?? "no microphone chosen"): all chosen at once: \(chosen)")
            #expect(items().allSatisfy { !($0.accessibilityLabel() ?? "").isEmpty }, "an item without a name")
            // Rows report their place on the pass after they are drawn, and the panel grows to hold them after that.
            #expect(await eventuallyOnMain {
                presenter.panel.contentView?.layoutSubtreeIfNeeded()
                let frames = items().map { $0.accessibilityFrame() }, panel = presenter.panel.frame.insetBy(dx: -1, dy: -1)
                return frames.allSatisfy { $0.height > 8 && panel.contains($0) }
                    && zip(frames, frames.dropFirst()).allSatisfy { $0.intersection($1).height < 4 || $0.intersection($1).width < 4 || $0.contains($1) }
            }, "\(state): \(items().map { "\($0.accessibilityLabel() ?? "") \($0.accessibilityFrame())" }) in \(presenter.panel.frame)")
        }
    }

    /// What the menu can open in. A lifecycle state left out does not compile.
    struct MenuBarState: CustomTestStringConvertible, Sendable {
        let lifecycle: RecordingLifecycleState
        var microphoneDenied = false
        var testDescription: String { "\(lifecycle)\(microphoneDenied ? ", no microphone access" : "")" }
        var isRecording: Bool {
            switch lifecycle {
            case .recordingPressToTalk, .recordingHandsFree: true
            case .idle, .transcribing: false
            }
        }
        static let all = [RecordingLifecycleState.idle, .recordingPressToTalk, .recordingHandsFree, .transcribing].map { MenuBarState(lifecycle: $0) }
            + [MenuBarState(lifecycle: .idle, microphoneDenied: true)]
    }

    // MARK: The keyboard's place

    /// Pages whose stops the keyboard can show itself on, with something to stop at.
    @Test("A whole ring shows where the keyboard is, and a choice is drawn where VoiceOver says it is", arguments: StenoTab.allCases)
    func ringIsWhole(_ tab: StenoTab) async throws {
        let screen = Screen.page(tab, .worstCase)
        let host = Self.open(screen, knobs: TransitionKnobs(), text: SystemTextSize(read: { SystemTextSize.baselineBodyPointSize }))
        defer { host.close() }
        await host.resize(to: screen.smallest)
        host.window.makeKey()
        host.window.recalculateKeyViewLoop()
        await host.settle()
        host.window.makeFirstResponder(nil)
        await host.settle()
        let still = try #require(DrawnWindow(host)), inside = host.window.frame.insetBy(dx: 1, dy: 1)
        // Named before the keyboard moves: a row can be drawn again when it does.
        let controls = WindowInspection(host).controls.filter { inside.contains($0.screenFrame) && ($0.isFocusTarget || host.keyView(for: $0) != nil) }
            .map { node in (name: node.name, move: { host.moveKeyboardFocus(to: node) }) }
        let lists = host.views(GroveKeyView.self).map { view in (name: "the keys’ own stop", move: { _ = host.window.makeFirstResponder(view) }) }
        #expect(!(controls + lists).isEmpty, "no place for the keyboard")
        var faults: [String] = []
        for stop in controls + lists {
            stop.move()
            await host.settle()
            let words = WindowInspection(host).nodes.filter { $0.role == "AXStaticText" }.map { host.hostingRect(fromScreen: $0.screenFrame) }
            let ring = FocusRing(before: still, after: try #require(DrawnWindow(host)), words: words)
            if !ring.isWhole { faults.append("no whole ring at \(stop.name): \(ring.summary)") }
            host.window.makeFirstResponder(nil)
            await host.settle()
        }

        // Choosing another of a group is drawn where VoiceOver outlines what is chosen.
        for group in WindowInspection(host).choices {
            guard let other = group.first(where: { !$0.isSelected && inside.contains($0.screenFrame) }) else { continue }
            let name = other.name, before = try #require(DrawnWindow(host))
            _ = other.press()
            await host.settle()
            let chosen = WindowInspection(host).choices.joined().first { $0.isSelected && $0.name == name }
            guard let chosen else {
                // A list of buttons that each do something has no choice to show.
                guard group.contains(where: \.isSelected) else { continue }
                faults.append("choosing “\(name)” did not choose it")
                continue
            }
            if !before.differs(from: try #require(DrawnWindow(host)), in: host.hostingRect(fromScreen: chosen.screenFrame)) {
                faults.append("“\(name)” is chosen, and nothing changed where VoiceOver outlines it")
            }
        }
        try Found.nothing(in: faults, tab.title)
    }
}
