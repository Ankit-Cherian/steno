#if DEBUG
import AppKit
import StenoKit
import SwiftUI

/// The less common things a person does, for `PerfLab`.
extension PerfLabRun {
    private static func longEntry() -> TranscriptEntry {
        let words = (0..<4_500).map { "word\(($0 * 7) % 900)" + ($0 % 14 == 13 ? "." : "") }
        return TranscriptEntry(createdAt: Date(), appBundleID: "com.apple.mail", rawText: words.joined(separator: " "),
                               cleanText: words.enumerated().filter { $0.offset % 25 != 0 }.map(\.element).joined(separator: " "),
                               durationMS: 1_800_000, audioURL: nil, insertionStatus: .inserted)
    }

    private static func newEntry() -> TranscriptEntry {
        TranscriptEntry(createdAt: Date(), appBundleID: "com.apple.mail", rawText: WindowSampleData.latestRaw,
                        cleanText: WindowSampleData.latestText, durationMS: 12_000, audioURL: nil, insertionStatus: .inserted)
    }

    /// The menu bar panel open during a recording: its level bars, its clock and its microphone list.
    func menuWhileRecording() async {
        guard #available(macOS 14.0, *) else { return }
        let presenter = GroveMenuPresenter(installsMonitors: false, present: { $0.orderFrontRegardless() })
        defer { presenter.close() }
        let screen = NSScreen.main?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let item = CGRect(x: screen.maxX - 220, y: screen.maxY - 24, width: 28, height: 24)
        let devices = (0..<10).map { InputDeviceOption(id: "input-\($0)", name: "Conference Room Microphone \($0) (USB Audio Device)", isDefault: $0 == 0) }
        let snapshot = MenuBarSnapshot(lifecycle: .recordingHandsFree, isRecording: true, recordingStartedAt: Date().addingTimeInterval(-1_700),
                                       entries: Array(controller.recentEntries.prefix(20)), microphoneDenied: false, canPasteLast: true,
                                       devices: devices, selectedDeviceID: "input-0")
        func show() {
            presenter.show(snapshot: snapshot, targetAppName: "Mail", color: controller.preferences.appearance.color,
                           appearance: nil, statusItemFrame: item, screenFrame: screen, anchorWindow: nil, keyboardInitiated: false)
        }
        for _ in 0..<runs {
            await time("menu bar panel: open while recording") { show() }
            presenter.close()
            await pause(200)
        }
        show()
        await pause(500)
        for _ in 0..<runs {
            await time("menu bar panel: open the microphone list", settle: 300) { presenter.state.setExpanded(.microphone, true) }
            await time("menu bar panel: close the microphone list", settle: 300) { presenter.state.setExpanded(.microphone, false) }
        }
        guard let view = ui.mainWindow?.contentView else { return }
        var tick = 0
        await frames("menu bar panel while recording", in: view, for: 5000) {
            tick += 1
            // The meter reads 30 times a second.
            if tick.isMultiple(of: 4) { presenter.state.haloSource.send(Float(0.2 + 0.6 * abs(sin(Double(tick) / 12)))) }
        }
    }

    /// Today through a whole dictation: listening, transcribing, and the finished card.
    func todayCard() async {
        guard #available(macOS 14.0, *), let view = ui.mainWindow?.contentView else { return }
        ui.selectSegment("Today")
        await pause(700)
        func listen() { controller.stageIsolatedPreviewLifecycle(.recordingHandsFree); controller.recordingStartedAt = Date() }
        func finish() {
            controller.recentEntries = Array(([Self.newEntry()] + controller.recentEntries).prefix(count))
            controller.stageIsolatedPreviewLifecycle(.idle)
        }
        for _ in 0..<runs {
            await time("today's card: listening", settle: 700) { listen() }
            await time("today's card: transcribing", settle: 700) { controller.stageIsolatedPreviewLifecycle(.transcribing) }
            await time("today's card: finished", settle: 1200) { finish() }
        }
        for _ in 0..<4 {
            listen()
            await frames("today's card, to listening", in: view, for: 700)
            controller.stageIsolatedPreviewLifecycle(.transcribing)
            await frames("today's card, to transcribing", in: view, for: 700)
            finish()
            await frames("today's card, to finished", in: view, for: 1200)
        }
    }

    /// The pointer along Today's line and back, a step per refresh, with the card following it.
    func dayLine() async {
        guard #available(macOS 14.0, *) else { return }
        ui.selectSegment("Today")
        await pause(900)
        guard let line = ui.views(GroveDayLineView.self).first else { return results.note("MISSING the day line") }
        for round in 0..<3 {
            var x: CGFloat = 20, step: CGFloat = 4
            await frames("along the day line round \(round)", in: line, for: 4000) {
                x += step
                if x > line.bounds.width - 60 || x < 20 { step = -step }
                line.pointerMoved(to: CGPoint(x: x, y: 70))
            }
            line.pointerLeft()
            await pause(500)
        }
        for index in 0..<runs {
            let x = 40 + CGFloat(index * 97 % 900)
            await time("day line: open a dictation in the list") { line.click(at: CGPoint(x: x, y: 70)) }
        }
    }

    func historyActions() async {
        guard #available(macOS 14.0, *) else { return }
        controller.recentEntries = [Self.longEntry()] + controller.recentEntries.dropLast()
        ui.selectSegment("History")
        await pause(900)
        ui.pressRow(at: 1, in: "Dictations")
        await pause(400)
        let copy = ui.node(named: "Copy")
        if copy == nil { results.note("MISSING Copy") }
        for _ in 0..<runs {
            await time("history: copy", settle: 300) { copy?.press() }
        }
        for filter in HistoryFilter.allCases + HistoryFilter.allCases {
            await time("history: filter \(filter.menuTitle)") { ui.chooseFilter(filter) }
        }
        ui.chooseFilter(.all)
        await pause(400)
        ui.pressRow(at: 2, in: "Dictations")
        await pause(400)
        guard let window = ui.mainWindow, let view = window.contentView else { return }
        guard let list = window.firstResponder else { return results.note("MISSING list") }
        for _ in 0..<runs * 2 {
            await time("history: down arrow, one key", settle: 200) { if let key = Self.downArrow(in: window) { list.keyDown(with: key) } }
        }
        // A held key repeats every 33 ms at the fastest setting in System Settings.
        var tick = 0
        let key = Self.downArrow(in: window)
        await frames("history, down arrow held", in: view, for: 4000) {
            tick += 1
            if tick.isMultiple(of: 4), let key { window.firstResponder?.keyDown(with: key) }
        }
        ui.pressRow(at: 4, in: "Dictations")
        for _ in 0..<5 {
            let long = ui.row(at: 0, in: "Dictations")
            await time("history: open a 30-minute dictation", settle: 600) { long?.press() }
            let other = ui.row(at: 3, in: "Dictations")
            other?.press()
            await pause(400)
        }
        ui.pressRow(at: 0, in: "Dictations")
        await pause(700)
        let all = ui.node { $0.name.hasPrefix("Show All ") }
        if all == nil { results.note("MISSING Show All Words") }
        await time("history: show all words of a 30-minute dictation", settle: 900) { all?.press() }
        let readers = ui.views(NSScrollView.self).filter {
            ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height + 40 && $0.frame.width > GroveMetrics.historyListWidth + 40
        }
        guard let reader = readers.first else { return results.note("MISSING reader") }
        results.note("reader is \(Int(reader.documentView?.frame.height ?? 0)) pt tall")
        for round in 0..<3 { await scroll(reader, "a 30-minute dictation, round \(round)", for: 4000) }
    }

    private static func downArrow(in window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                         context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: true, keyCode: 125)
    }

    /// Changing the color with the main window and Settings both open.
    func colors() async {
        SettingsRouter.shared.openWithoutActivating(.appearance)
        await pause(900)
        for section in ["Today", "History", "Insights"] {
            ui.selectSegment(section)
            await pause(700)
            for index in 0..<max(5, runs / 2) {
                let color = StenoColor.allCases[(index + 1) % StenoColor.allCases.count]
                await time("change color, \(section) and Settings open") { controller.preferences.appearance.color = color }
            }
        }
        ui.settingsWindow?.close()
    }

    func settingsChoices() async {
        guard #available(macOS 14.0, *) else { return }
        controller.preferences.lexiconEntries = Self.corrections(200)
        controller.preferences.snippets = Self.shortcuts(200)
        SettingsRouter.shared.openWithoutActivating(.recording)
        await pause(1000)
        guard let window = ui.settingsWindow else { return results.note("MISSING Settings") }
        for _ in 0..<runs {
            let toggle = ui.node(named: "Use nearby text for continuation", in: window)
            await time("settings: flip a switch", settle: 300) { toggle?.press() }
        }
        for run in 0..<max(3, runs / 2) {
            ui.node(named: "Use nearby text for continuation", in: window)?.press()
            await pause(400)
            let button = run.isMultiple(of: 2) ? "Save Changes" : "Discard"
            let node = ui.node(named: button, in: window)
            if node == nil { results.note("MISSING \(button)") }
            await time("settings: \(button)", settle: 600) { node?.press() }
        }
        for section in SettingsSection.allCases {
            let pane = ui.node(named: section.title, in: window)
            await time(section == .corrections ? "settings page: 200 corrections" : "settings page again: \(section.title)", settle: 800) { pane?.press() }
            let areas = ui.views(NSScrollView.self, in: window).filter { ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height + 40 }
            guard let area = areas.max(by: { $0.frame.width < $1.frame.width }) else { continue }
            await scroll(area, "Settings, \(section.title)", for: 1500)
        }
        for (section, prompt) in [(SettingsSection.corrections, "Misheard word"), (.shortcuts, "Say…")] {
            for _ in 0..<3 {
                ui.node(named: SettingsSection.general.title, in: window)?.press()
                await pause(500)
                await time("settings page: 200 in \(section.title)", settle: 900) { ui.node(named: section.title, in: window)?.press() }
            }
            guard let field = ui.views(NSTextField.self, in: window).first(where: { $0.placeholderString == prompt }) else {
                results.note("MISSING \(prompt)")
                continue
            }
            window.makeFirstResponder(field)
            guard let editor = window.fieldEditor(false, for: field) as? NSTextView else { results.note("MISSING editor"); continue }
            for character in "spoken word" {
                await time("settings: one key, 200 in \(section.title)", settle: 200) {
                    editor.insertText(String(character), replacementRange: editor.selectedRange())
                }
            }
        }
        window.close()
    }

    /// Insights at the window's smallest size, where it scrolls.
    func smallInsights() async {
        guard #available(macOS 14.0, *), let window = ui.mainWindow else { return }
        let original = window.frame
        window.setFrame(CGRect(origin: original.origin, size: window.frameRect(forContentRect: CGRect(origin: .zero, size: window.contentMinSize)).size),
                        display: true)
        ui.selectSegment("Insights")
        await pause(900)
        let areas = ui.views(NSScrollView.self).filter { ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height + 20 }
        if let area = areas.max(by: { $0.frame.width < $1.frame.width }) {
            for round in 0..<3 { await scroll(area, "Insights, small window, round \(round)", for: 3000) }
        } else { results.note("Insights does not scroll at \(window.frame.size)") }
        window.setFrame(original, display: true)
        await pause(400)
    }

    func setup() async {
        guard #available(macOS 14.0, *) else { return }
        for run in 0..<4 {
            await time("setup: open", settle: 700) { controller.preferences.general.showOnboarding = true }
            for step in 0..<2 {
                let next = ui.node { $0.name.hasPrefix("Continue to ") }
                if next == nil { results.note("MISSING Continue \(step)") }
                if run < 2 {
                    await time("setup: Continue", settle: 600) { next?.press() }
                } else if let view = ui.mainWindow?.contentView {
                    next?.press()
                    await frames("setup, Continue", in: view, for: 500)
                }
            }
            for _ in 0..<2 {
                let back = ui.node(named: "Back")
                await time("setup: Back", settle: 600) { back?.press() }
            }
            await time("setup: close", settle: 700) { controller.preferences.general.showOnboarding = false }
        }
    }
}
#endif
