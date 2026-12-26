#if DEBUG
import AppKit
import Darwin
import os
import QuartzCore
import StenoKit
import SwiftUI

/// `--perf-lab=<results.tsv>`, with `--isolated-ui-preview`: times what a person waits for.
/// Where `PerfTour` counts the main thread's work per step, this repeats each action and writes
/// how long its first frame took, how long the window took to settle, and the frames missed
/// while scrolling, with the Mac's load beside every number.
///
/// `--perf-entries=<n>` sets how many dictations are listed (1,000), `--perf-runs=<n>` how often
/// each action repeats (20), and `--perf-only=<parts>` names the parts to run, separated by commas.
/// `--perf-today` gives every dictation today's date, for Today at its fullest.
/// Values follow an equals sign: AppKit opens a loose word as a document, and then no window
/// opens. A step that takes over 10 s, or a run over 90 s, ends with a message. It drives the
/// real windows without activating the app, uses only sample data in a temporary folder, and
/// quits when done. `--perf-behind` leaves its windows behind the app in use, for counting work
/// while someone is at the Mac: a hidden window draws no frames. Debug-flagged builds only.
@MainActor
enum PerfLab {
    static func argument(_ name: String) -> String? {
        ProcessInfo.processInfo.arguments.first { $0.hasPrefix(name + "=") }.map { String($0.dropFirst(name.count + 1)) }
    }

    private static var task: Task<Void, Never>?
    /// The step being timed and when it began, read by the time limit off the main thread.
    fileprivate nonisolated static let progress = OSAllocatedUnfairLock(initialState: (step: "opening the window", since: ProcessInfo.processInfo.systemUptime))

    /// Called at launch, before any window exists, so a window that never opens also ends the run.
    static func limitTimeIfRequested() {
        guard let path = argument("--perf-lab"), IsolatedAppPreview.isRequested else { return }
        let started = ProcessInfo.processInfo.systemUptime
        Thread.detachNewThread {
            while true {
                Thread.sleep(forTimeInterval: 0.5)
                let now = ProcessInfo.processInfo.systemUptime
                let (step, since) = progress.withLock { $0 }
                guard now - since > 10 || now - started > 90 else { continue }
                let message = "# STOPPED after \(Int(now - started)) s, \(Int(now - since)) s into: \(step)\n"
                FileHandle.standardError.write(Data(message.utf8))
                if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
                if let file = FileHandle(forWritingAtPath: path) {
                    _ = try? file.seekToEnd()
                    try? file.write(contentsOf: Data(message.utf8))
                }
                exit(2)
            }
        }
    }

    static func runIfRequested(controller: DictationController) {
        guard let path = argument("--perf-lab"), IsolatedAppPreview.isRequested, !IsolatedAppPreview.isTestHost,
              task == nil else { return }
        let launch = PerfLabClock.sinceProcessStart()
        task = Task { await PerfLabRun(controller: controller, results: PerfLabResults(path: path), launch: launch).all() }
    }

    static func entries(_ count: Int) -> [TranscriptEntry] {
        if ProcessInfo.processInfo.arguments.contains("--perf-today") {
            return WindowSampleData.heavyDay(count: count, text: WindowSampleData.latestText)
        }
        var result = WindowSampleData.worstCaseEntries()
        while result.count < count { result += WindowSampleData.thousandEntries() }
        return Array(result.prefix(count))
    }
}

/// Appends one row per sample: name, first frame, settled, main-thread CPU, load average.
@MainActor
final class PerfLabResults {
    private let handle: FileHandle?

    init(path: String) {
        FileManager.default.createFile(atPath: path, contents: Data("step\tfirst_ms\tsettled_ms\tcpu_ms\tload\n".utf8))
        handle = FileHandle(forWritingAtPath: path)
        _ = try? handle?.seekToEnd()
    }

    func add(_ name: String, first: Double, settled: Double, cpu: Double = 0) {
        var load = [Double](repeating: 0, count: 1)
        getloadavg(&load, 1)
        let row = String(format: "%@\t%.2f\t%.2f\t%.2f\t%.1f\n", name, first, settled, cpu, load[0])
        try? handle?.write(contentsOf: Data(row.utf8))
        PerfLab.progress.withLock { $0 = ("after \(name)", ProcessInfo.processInfo.systemUptime) }
    }

    func note(_ text: String) {
        try? handle?.write(contentsOf: Data("# \(text)\n".utf8))
        PerfLab.progress.withLock { $0 = (text, ProcessInfo.processInfo.systemUptime) }
    }
}

@MainActor
enum PerfLabClock {
    static func cpu() -> UInt64 { clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) }

    static func ms(since start: TimeInterval) -> Double { (ProcessInfo.processInfo.systemUptime - start) * 1000 }

    /// Milliseconds since the system started this process.
    static func sinceProcessStart() -> Double {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0 else { return -1 }
        let started = info.kp_proc.p_starttime
        return (Date().timeIntervalSince1970 - Double(started.tv_sec) - Double(started.tv_usec) / 1e6) * 1000
    }

    /// Runs `action`, then watches the main run loop. The first frame is handed over when the
    /// loop first goes to sleep, after Core Animation's commit; the window has settled at the
    /// last sleep that followed 1 ms or more of work.
    static func measure(for window: Duration, _ action: () -> Void) async -> (first: Double, settled: Double, cpu: Double) {
        final class State { var first: Double?; var settled = 0.0; var woke = 0.0 }
        let state = State()
        let start = ProcessInfo.processInfo.systemUptime
        let cpuStart = cpu()
        var cpuEnd = cpuStart
        let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
        // Core Animation commits at order 2,000,000.
        let observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, 2_000_001) { _, activity in
            MainActor.assumeIsolated {
                let now = ms(since: start)
                if activity == .afterWaiting { state.woke = now; return }
                if state.first == nil { state.first = now; state.settled = now; cpuEnd = cpu(); return }
                if now - state.woke >= 1 { state.settled = now; cpuEnd = cpu() }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        action()
        try? await Task.sleep(for: window)
        CFRunLoopObserverInvalidate(observer)
        return (state.first ?? -1, state.settled, Double(cpuEnd &- cpuStart) / 1e6)
    }
}

/// Memory the Mac had to fetch, as `vm_stat` counts it in pages since startup, and what this app
/// had to read back from disk itself. Missed frames that come with these are the Mac waiting.
struct PerfLabPaging {
    private var swapins: UInt64 = 0, swapouts: UInt64 = 0, pageins: UInt64 = 0, decompressions: UInt64 = 0, own: UInt64 = 0

    static func now() -> PerfLabPaging {
        var paging = PerfLabPaging()
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        if status == KERN_SUCCESS {
            paging.swapins = info.swapins
            paging.swapouts = info.swapouts
            paging.pageins = info.pageins
            paging.decompressions = info.decompressions
        }
        var usage = rusage_info_v4()
        let read = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        if read == 0 { paging.own = usage.ri_pageins }
        return paging
    }

    func since(_ earlier: PerfLabPaging) -> String {
        "swapins \(swapins - earlier.swapins), swapouts \(swapouts - earlier.swapouts), pageins \(pageins - earlier.pageins), "
            + "decompressions \(decompressions - earlier.decompressions), Steno's own pageins \(own - earlier.own)"
    }
}

/// Counts the display's refreshes and how late the main thread answered them.
@MainActor
@available(macOS 14.0, *)
private final class PerfLabFrames: NSObject {
    private var link: CADisplayLink?
    private var last: CFTimeInterval?
    private(set) var gaps: [Double] = []
    private(set) var frame = 0.0
    /// When each gap of more than a frame and a half came, and what Steno did in it. A gap with
    /// little work in it was spent waiting for something else.
    private(set) var late: [String] = []
    private var first: CFTimeInterval?
    private var main: UInt64 = 0, all: UInt64 = 0
    var onFrame: () -> Void = {}

    func start(in view: NSView) {
        let link = view.displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        frame = (link.targetTimestamp - link.timestamp) * 1000
        let mainNow = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID), allNow = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        if let last {
            let gap = (link.timestamp - last) * 1000
            gaps.append(gap)
            if gap > frame * 1.5 {
                late.append(String(
                    format: "%.1f ms at %.2f s (%@): main thread worked %.1f ms, all of Steno %.1f ms, called %.1f ms after the refresh",
                    gap, link.timestamp - (first ?? last), Date().formatted(.iso8601.time(includingFractionalSeconds: true)),
                    Double(mainNow &- main) / 1e6, Double(allNow &- all) / 1e6, (CACurrentMediaTime() - link.timestamp) * 1000))
            }
        } else {
            first = link.timestamp
        }
        last = link.timestamp
        (main, all) = (mainNow, allNow)
        onFrame()
    }

    func stop() { link?.invalidate(); link = nil }
}

@MainActor
struct PerfLabRun {
    let controller: DictationController
    let results: PerfLabResults
    let launch: Double
    let ui = PerfTourDriver()
    let runs = PerfLab.argument("--perf-runs").flatMap(Int.init) ?? 20
    let count = PerfLab.argument("--perf-entries").flatMap(Int.init) ?? 1_000
    /// Prefixes separated by commas; everything runs without it.
    let only = PerfLab.argument("--perf-only")?.split(separator: ",").map(String.init)

    private func runs(_ part: String) -> Bool { only?.contains(part) ?? true }
    func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }

    func time(_ name: String, settle: Int = 450, _ action: () -> Void) async {
        let sample = await PerfLabClock.measure(for: .milliseconds(settle), action)
        results.add(name, first: sample.first, settled: sample.settled, cpu: sample.cpu)
    }

    func all() async {
        results.add("launch: process start to window content", first: launch, settled: PerfLabClock.sinceProcessStart())
        PerfTourDriver.enableAccessibility()
        guard await ui.wait(timeout: .seconds(20), until: { ui.mainWindow != nil && ui.segmented() != nil }) else {
            results.note("no main window")
            exit(1)
        }
        if !ProcessInfo.processInfo.arguments.contains("--perf-behind") { ui.mainWindow?.orderFrontRegardless() }
        controller.recentEntries = PerfLab.entries(count)
        results.note("entries \(controller.recentEntries.count), runs \(runs), screen \(NSScreen.main?.maximumFramesPerSecond ?? 0) fps, cores \(ProcessInfo.processInfo.activeProcessorCount)")
        await pause(1500)

        if runs("sections") { await sections() }
        if runs("selection") { await selection() }
        if runs("search") { await search() }
        if only?.contains("still") == true { await still() }
        if runs("scroll") { await scrolling() }
        if runs("saved") { await savedDictation() }
        if runs("settings") { await settings() }
        if runs("windows") { await windows() }
        if runs("menu") { await menuWhileRecording() }
        if runs("card") { await todayCard() }
        if runs("line") { await dayLine() }
        if runs("history") { await historyActions() }
        if runs("color") { await colors() }
        if runs("choices") { await settingsChoices() }
        if runs("small") { await smallInsights() }
        if runs("setup") { await setup() }
        if runs("cleanup") { await cleanup() }
        if runs("stores") { await stores() }
        if runs("loading") {
            await loading("", PerfLab.entries(min(count, 1_000)))
            // Ten dictations of about 30 minutes among them.
            let long = (0..<10).map { index -> TranscriptEntry in
                let words = (0..<4_500).map { "word\(($0 * 7 + index) % 900)" }
                return TranscriptEntry(createdAt: Date().addingTimeInterval(-Double(index) * 90), appBundleID: "com.apple.mail",
                                       rawText: words.joined(separator: " "),
                                       cleanText: words.enumerated().filter { $0.offset % 25 != 0 }.map(\.element).joined(separator: " "),
                                       durationMS: 1_800_000, audioURL: nil, insertionStatus: .inserted)
            }
            await loading(", ten 30-minute dictations", long + PerfLab.entries(990))
            await loading(", ten 30-minute dictations with exact counts", long + PerfLab.entries(990), countsAreExact: true)
        }
        if NSApp.isActive { results.note("WARNING the app became active") }
        results.note("done")
        exit(0)
    }

    private func sections() async {
        for _ in 0..<runs {
            for section in ["History", "Insights", "Today"] {
                await time("tab: \(section)") { ui.selectSegment(section) }
            }
        }
    }

    private func selection() async {
        ui.selectSegment("History")
        await pause(700)
        for index in 0..<runs {
            let row = ui.row(at: index % 12, in: "Dictations")
            await time("history: open a dictation", settle: 250) { row?.press() }
        }
    }

    private func search() async {
        ui.selectSegment("History")
        await pause(700)
        _ = ui.nodes()
        guard let field = ui.field("Search dictations"), let window = field.window else { return results.note("MISSING search") }
        for _ in 0..<max(1, runs / 5) {
            window.makeFirstResponder(field)
            guard let editor = window.fieldEditor(false, for: field) as? NSTextView else { return results.note("MISSING editor") }
            for character in "planning meeting" {
                await time("history: search, one key", settle: 150) {
                    editor.insertText(String(character), replacementRange: editor.selectedRange())
                }
            }
            await time("history: clear the search") {
                editor.selectAll(nil)
                editor.deleteBackward(nil)
            }
        }
    }

    /// Moves the tallest scrolling area of each section at a fast wheel's speed, a step per
    /// refresh, down and back up.
    private func scrolling() async {
        guard #available(macOS 14.0, *) else { return results.note("scrolling needs macOS 14") }
        for section in ["Today", "History", "Insights"] {
            ui.selectSegment(section)
            await pause(900)
            let areas = ui.views(NSScrollView.self).filter { ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height + 40 }
            guard let area = areas.max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }) else {
                results.note("nothing scrolls on \(section)")
                continue
            }
            for round in 0..<3 { await scroll(area, "\(section) round \(round)", for: 4000) }
        }
    }

    /// History with nothing moving, as long as its scrolling: a refresh missed here isn't scrolling's.
    private func still() async {
        guard #available(macOS 14.0, *) else { return }
        ui.selectSegment("History")
        await pause(900)
        guard let view = ui.mainWindow?.contentView else { return results.note("MISSING window") }
        for round in 0..<3 {
            await frames("still History round \(round)", in: view, for: 4000)
            await pause(300)
        }
    }

    /// Scrolls `area` down and back up at a fast wheel's speed, a step per refresh.
    @available(macOS 14.0, *)
    func scroll(_ area: NSScrollView, _ name: String, for ms: Int) async {
        let clip = area.contentView
        var direction: CGFloat = 1
        await frames("scroll \(name)", in: area, for: ms) {
            let limit = max(0, (area.documentView?.frame.height ?? 0) - clip.bounds.height)
            var y = clip.bounds.origin.y + 60 * direction
            if y > limit { y = limit; direction = -1 }
            if y < 0 { y = 0; direction = 1 }
            clip.scroll(to: CGPoint(x: clip.bounds.origin.x, y: y))
            area.reflectScrolledClipView(clip)
        }
        clip.scroll(to: CGPoint(x: clip.bounds.origin.x, y: 0))
        await pause(300)
    }

    /// Counts the refreshes the main thread missed while `onFrame` runs once for each one.
    @available(macOS 14.0, *)
    func frames(_ name: String, in view: NSView, for ms: Int, _ onFrame: @escaping () -> Void = {}) async {
        let frames = PerfLabFrames()
        let paging = PerfLabPaging.now()
        let cpu = PerfLabClock.cpu()
        frames.onFrame = onFrame
        frames.start(in: view)
        await pause(ms)
        frames.stop()
        let fetched = PerfLabPaging.now().since(paging)
        let spent = Double(PerfLabClock.cpu() &- cpu) / 1e6
        guard frames.gaps.count > 10 else { return results.note("no refreshes: \(name)") }
        let missed = frames.gaps.filter { $0 > frames.frame * 1.5 }.reduce(0) { $0 + Int(($1 / frames.frame).rounded()) - 1 }
        results.note(String(format: "%@: %d refreshes of %.2f ms, %d missed, worst gap %.1f ms, %.2f ms cpu a refresh, %@",
                            name, frames.gaps.count, frames.frame, missed, frames.gaps.max() ?? 0, spent / Double(frames.gaps.count), fetched))
        for gap in frames.late { results.note("  late in \(name): \(gap)") }
    }

    /// The list after one more dictation: what the open window does when one is saved.
    private func savedDictation() async {
        for section in ["Today", "History"] {
            ui.selectSegment(section)
            await pause(700)
            for _ in 0..<runs {
                let list = controller.recentEntries
                var entry = list[8 % list.count]
                entry.id = UUID()
                entry.createdAt = Date()
                await time("saved dictation shown on \(section)", settle: 350) {
                    controller.recentEntries = Array(([entry] + list).prefix(count))
                }
            }
        }
    }

    private func settings() async {
        for run in 0..<max(3, runs / 2) {
            await time(run == 0 ? "settings: first open" : "settings: open", settle: 700) {
                SettingsRouter.shared.openWithoutActivating(.recording)
            }
            guard let window = ui.settingsWindow else { return results.note("MISSING Settings") }
            if run < 3 {
                for section in SettingsSection.allCases.dropFirst() + [.recording] {
                    let pane = ui.node(named: section.title, in: window)
                    if pane == nil { results.note("MISSING pane \(section.title)") }
                    await time("settings page: \(section.title)") { pane?.press() }
                }
            }
            window.close()
            await pause(300)
        }
    }

    private func windows() async {
        ui.selectSegment("Today")
        await pause(500)
        for _ in 0..<max(3, runs / 2) {
            ui.mainWindow?.close()
            await pause(400)
            await time("main window: open", settle: 700) { SettingsRouter.shared.openMainWindowWithoutActivating() }
            guard ui.mainWindow != nil else { return results.note("MISSING main window after opening") }
        }
        let presenter = GroveMenuPresenter(installsMonitors: false, present: { $0.orderFrontRegardless() })
        let screen = NSScreen.main?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let item = CGRect(x: screen.maxX - 220, y: screen.maxY - 24, width: 28, height: 24)
        let snapshot = MenuBarSnapshot(
            lifecycle: .idle, isRecording: false, recordingStartedAt: nil, entries: Array(controller.recentEntries.prefix(4)),
            microphoneDenied: false, canPasteLast: true,
            devices: [InputDeviceOption(id: "built-in", name: "MacBook Pro Microphone", isDefault: true)], selectedDeviceID: "built-in")
        for _ in 0..<runs {
            await time("menu bar panel: open") {
                presenter.show(snapshot: snapshot, targetAppName: "Mail", color: controller.preferences.appearance.color,
                               appearance: nil, statusItemFrame: item, screenFrame: screen, anchorWindow: nil, keyboardInitiated: false)
            }
            presenter.close()
            await pause(350)
        }
    }

    /// The words of a 12-second dictation through cleanup and text shortcuts, with none saved and
    /// with 200 of each. The first run after a change can cost more than the next.
    private func cleanup() async {
        let raw = RawTranscript(text: WindowSampleData.latestRaw + " Ask spoken name 7 about shortcut 9.", durationMS: 12_000)
        for saved in [0, 200] {
            let lexicon = PersonalLexicon(entries: Self.corrections(saved))
            let engine = RuleBasedCleanupEngine()
            let shortcuts = SnippetService(snippets: Self.shortcuts(saved))
            for run in 0..<max(5, runs) {
                let which = "\(saved) saved, \(run == 0 ? "first dictation" : "later ones")"
                var start = ProcessInfo.processInfo.systemUptime
                let clean = try? await engine.cleanup(raw: raw, profile: controller.preferences.globalStyleProfile, lexicon: lexicon)
                var spent = PerfLabClock.ms(since: start)
                results.add("cleanup: \(which)", first: spent, settled: spent)
                start = ProcessInfo.processInfo.systemUptime
                let text = await shortcuts.apply(to: clean?.text ?? "", appContext: nil)
                spent = PerfLabClock.ms(since: start)
                results.add("text shortcuts: \(which)", first: spent, settled: spent)
                if run == 0 { results.note("\(saved) saved: …\(text.suffix(60))") }
            }
        }
    }

    static func corrections(_ count: Int) -> [LexiconEntry] {
        (0..<count).map { LexiconEntry(term: "spoken name \($0)", preferred: "Spoken Name \($0)", scope: .global, aliases: ["spoke name \($0)"]) }
    }

    static func shortcuts(_ count: Int) -> [Snippet] {
        (0..<count).map { Snippet(trigger: "shortcut \($0)", expansion: "The longer text of shortcut \($0), a line or so of it.") }
    }

    /// Saving, off the main thread, in files of their own.
    private func stores() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("StenoPerfLab-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let entries = PerfLab.entries(count)
        let historyURL = directory.appendingPathComponent("history.json")
        guard let data = try? encoder.encode(entries), (try? data.write(to: historyURL)) != nil else { return results.note("no history file") }
        results.note("history file \(data.count / 1024) KB")
        func timed(_ name: String, _ work: () async throws -> Void) async {
            let start = ProcessInfo.processInfo.systemUptime
            do { try await work() } catch { results.note("\(name) failed") }
            let spent = PerfLabClock.ms(since: start)
            results.add(name, first: spent, settled: spent)
        }
        for _ in 0..<max(3, runs / 2) {
            let store = HistoryStore(storageURL: historyURL, maxEntries: count)
            await timed("history: read at launch") { _ = await store.recent(limit: count) }
        }
        let store = HistoryStore(storageURL: historyURL, maxEntries: count)
        let usage = UsageAnalyticsStore(storageURL: directory.appendingPathComponent("usage.json"))
        await timed("insights: first import of History") { _ = try await usage.reconcileHistory(legacyURL: nil, currentEntries: entries) }
        for _ in 0..<runs {
            var entry = entries[8 % entries.count]
            entry.id = UUID()
            entry.createdAt = Date()
            let saved = entry
            await timed("history: save a dictation") { try await store.append(entry: saved) }
            await timed("insights: count a dictation") { try await usage.record(event: UsageEvent.backfilled(from: saved)) }
            await timed("insights: add up the totals") { _ = try await usage.snapshot() }
        }
    }

    /// What the window waits for at launch, and quitting, with a second controller whose files
    /// are its own. It has no speech helper, microphone, shortcuts or media, so their time is
    /// not in here.
    private func loading(_ kind: String, _ entries: [TranscriptEntry], countsAreExact: Bool = false) async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("StenoPerfLab-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let historyURL = directory.appendingPathComponent("history.json")
        guard let data = try? encoder.encode(entries), (try? data.write(to: historyURL)) != nil else { return }
        if countsAreExact {
            // As dictating saves them: counted once, when the dictation finished.
            let store = UsageAnalyticsStore(storageURL: directory.appendingPathComponent("usage.json"))
            for entry in entries {
                var event = UsageEvent.backfilled(from: entry)
                event.cleanupQuality = .exact
                try? await store.record(event: event)
            }
            results.note("counted \(entries.count) dictations exactly")
        }
        for run in 0..<max(3, runs / 2) {
            let second = DictationController(
                hotkey: BenchmarkHotkey(), clipboardService: MemoryClipboardService(),
                overlay: WaveformOverlayPresenter(observeAccessibilityChanges: false), mediaInterruption: BenchmarkMedia(),
                preferencesStore: AppPreferencesStore(storageURL: directory.appendingPathComponent("preferences.json")),
                runtimeRebuildOverride: { nil },
                historyStore: HistoryStore(storageURL: historyURL),
                usageAnalyticsStore: UsageAnalyticsStore(storageURL: directory.appendingPathComponent("usage.json")),
                legacyHistoryURL: directory.appendingPathComponent("legacy.json"), systemIntegrationsEnabled: false)
            var start = ProcessInfo.processInfo.systemUptime
            await second.bootstrap()
            var spent = PerfLabClock.ms(since: start)
            results.add((run == 0 ? "loading at launch, first time ever" : "loading at launch") + kind, first: spent, settled: spent)
            start = ProcessInfo.processInfo.systemUptime
            await second.teardownAndWait()
            spent = PerfLabClock.ms(since: start)
            results.add("quit, without the speech helper", first: spent, settled: spent)
            await pause(100)
        }
    }
}
#endif
