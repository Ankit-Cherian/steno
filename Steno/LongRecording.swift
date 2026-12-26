#if DEBUG
import AppKit
import Darwin
import StenoKit

/// One hands-free recording of generated speech in real time, for the pipeline benchmark: how much
/// memory Steno and its speech helper use as it goes on, how long the main thread is busy at a
/// time, and what stopping costs. It is never sped up: live words skip a guess while the last one
/// is still being worked out, so faster audio would mean less work for each minute of speech.
@MainActor
struct LongRecording {
    let controller: DictationController
    let history: HistoryStore
    let events: EventLog
    /// Stopped by hand at this length, or by Steno's own limit if that comes first.
    let minutes: Double
    /// Minutes after the text arrived at which memory is read again.
    let followMinutes: [Double]
    /// Where the delivered text and the History entry go, to be compared with the script.
    let wordsURL: URL

    private struct Busy { var wall = 0, cpu = 0 }

    func run() async -> String {
        var rows: [String] = []
        // Printed as it goes, so a long run that went wrong shows it at once.
        func add(_ line: String) {
            rows.append(line)
            FileHandle.standardError.write(Data((line + "\n").utf8))
        }
        add("minute\tsteno_mb\thelper_mb\tlongest_main_wall_ms\tlongest_main_cpu_ms\tmain_over_16\tmain_over_50")
        func row(_ label: String) -> String {
            let busy = takeBusy()
            return "\(label)\t\(Self.megabytes(getpid()))\t\(Self.helper().map(Self.megabytes) ?? 0)\t"
                + "\(busy.map(\.wall).max() ?? 0)\t\(busy.map(\.cpu).max() ?? 0)\t\(busy.count)\t\(busy.filter { $0.wall >= 50 }.count)"
        }
        events.reset()
        BenchmarkInsertion.delivered.withLock { $0.removeAll() }
        add(row("before"))
        let startedAt = Date()
        controller.toggleHandsFree()
        let start = ProcessInfo.processInfo.systemUptime
        var next = 0.0
        while next == 0 || controller.isRecording {
            let elapsed = (ProcessInfo.processInfo.systemUptime - start) / 60
            if elapsed >= next, controller.isRecording {
                add(row(String(format: "%.1f", next)))
                next += min(1, minutes / 4)
            }
            if elapsed >= minutes { controller.stopRecording(); break }
            if next == 0, elapsed > 0.5 { return "error\tthe recording did not start\n" }
            try? await Task.sleep(for: .milliseconds(100))
        }
        let recorded = ProcessInfo.processInfo.systemUptime - start
        let limit = Date().addingTimeInterval(900)
        // What the pill says from the end of the recording until it is gone again.
        var pill: [(at: TimeInterval, says: String)] = []
        func readPill() {
            let says = Self.pillText()
            if pill.last?.says != says { pill.append((ProcessInfo.processInfo.systemUptime, says)) }
        }
        // Only delivered text announces a result, so a recording that failed ends the wait by
        // leaving the controller idle.
        var idleSince: TimeInterval?
        while Date() < limit, !events.contains("result presented") {
            readPill()
            let now = ProcessInfo.processInfo.systemUptime
            idleSince = controller.recordingLifecycleState == .idle ? idleSince ?? now : nil
            if let idleSince, now - idleSince > 5 {
                add("# no text was delivered, status: \(controller.status)")
                break
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        for _ in 0..<80 { readPill(); try? await Task.sleep(for: .milliseconds(50)) }
        let seen = events.snapshot()
        if let stop = seen.last(where: { $0.name == "stop" })?.at {
            for event in seen where event.at >= stop && !event.name.hasPrefix("main thread") && event.name != "publish" {
                add(String(format: "# %.0f ms after Stop: %@", (event.at - stop) * 1000, event.name))
            }
            for change in pill { add(String(format: "# %.0f ms after Stop, the pill: %@", (change.at - stop) * 1000, change.says)) }
        }
        add(row("after Stop"))
        let settled = ProcessInfo.processInfo.systemUptime
        for later in followMinutes {
            try? await Task.sleep(for: .seconds(max(0, settled + later * 60 - ProcessInfo.processInfo.systemUptime)))
            add(row(String(format: "%g min later", later)))
        }
        add(String(format: "# recorded %.1f s, %d words, status: %@", recorded,
                           controller.lastTranscript.split(whereSeparator: \.isWhitespace).count, controller.status))
        let delivered = BenchmarkInsertion.delivered.withLock { $0 }
        // Some sample dictations are dated later today, which only matters in the morning.
        let saved = await history.recent(limit: 1_000).filter { (startedAt...Date()).contains($0.createdAt) }
        add("# delivered \(delivered.count) times, saved \(saved.count) times")
        let words: [String: Any] = ["delivered": delivered, "savedRaw": saved.map(\.rawText), "savedClean": saved.map(\.cleanText),
                                    "savedDurationMS": saved.map(\.durationMS), "recordedSeconds": recorded]
        try? JSONSerialization.data(withJSONObject: words).write(to: wordsURL)
        return rows.joined(separator: "\n") + "\n"
    }

    /// The busy stretches since the last call, from "main thread busy 21 ms (cpu 19 ms, …)".
    private func takeBusy() -> [Busy] {
        let seen = events.snapshot()
        let stretches = seen.filter { $0.name.hasPrefix("main thread busy") }.map { event -> Busy in
            let numbers = event.name.split(whereSeparator: { !"0123456789".contains($0) }).compactMap { Int($0) }
            return Busy(wall: numbers.first ?? 0, cpu: numbers.dropFirst().first ?? 0)
        }
        // Published changes come many times a second, so the log is emptied while recording to
        // keep its own size out of the memory figures.
        if !seen.contains(where: { $0.name == "stop" }) { events.reset() }
        return stretches
    }

    /// What VoiceOver would read on the pill.
    private static func pillText() -> String {
        DictationLatency.uncounted {
            let panels = NSApp.windows.filter { $0.isVisible && $0.alphaValue > 0 && String(describing: type(of: $0)).contains("Overlay") }
            guard !panels.isEmpty else { return "(hidden)" }
            var says: [String] = []
            func walk(_ node: PerfTourDriver.Node, _ depth: Int) {
                for text in [node.name, node.value] where !text.isEmpty && !says.contains(text) { says.append(text) }
                if depth < 12 { node.children.forEach { walk(PerfTourDriver.Node(object: $0), depth + 1) } }
            }
            panels.compactMap(\.contentView).forEach { walk(PerfTourDriver.Node(object: $0), 0) }
            return says.joined(separator: " | ")
        }
    }

    private static func helper() -> pid_t? {
        var children = [pid_t](repeating: 0, count: 64)
        let count = proc_listchildpids(getpid(), &children, Int32(MemoryLayout<pid_t>.stride * children.count))
        return children.prefix(Int(max(0, count))).first { $0 > 0 }
    }

    /// The footprint Activity Monitor shows.
    private static func megabytes(_ pid: pid_t) -> Int {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return status == 0 ? Int(info.ri_phys_footprint / 1_048_576) : -1
    }
}

/// Writes a clip into a file as fast as it would be spoken, the way the recorder does, so live
/// words follow it as they follow a real recording. The clip starts again if it runs out.
actor GrowingFileCapture: AudioCaptureService {
    private let clip: URL
    private let directory: URL
    private let levels: InputLevelMeter
    private var file: FileHandle?
    private var url: URL?
    private var writer: Task<Void, Never>?
    private var written = 0
    private static let bytesPerSecond = 32_000

    init(clip: URL, directory: URL, levels: InputLevelMeter) {
        self.clip = clip
        self.directory = directory
        self.levels = levels
    }

    func beginCapture(sessionID: SessionID) async throws {
        let url = directory.appendingPathComponent("steno-audio-\(sessionID.uuidString).wav")
        let speech = try Data(contentsOf: clip, options: .alwaysMapped).dropFirst(44)
        try Self.header(bytes: 0).write(to: url)
        let file = try FileHandle(forWritingTo: url)
        try file.seekToEnd()
        self.file = file
        self.url = url
        written = 0
        let start = ProcessInfo.processInfo.systemUptime
        writer = Task {
            while !Task.isCancelled {
                self.write(speech, until: Int((ProcessInfo.processInfo.systemUptime - start) * Double(Self.bytesPerSecond)) & ~1)
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        await levels.start {
            // Syllables and pauses, in decibels.
            let t = ProcessInfo.processInfo.systemUptime
            return Float(-45 + 35 * max(0, sin(t * 19.5)) * max(0, min(1, sin(t * 2.2) + 0.5)))
        }
    }

    private func write(_ speech: Data, until end: Int) {
        while written < end {
            let from = written % speech.count
            let count = min(end - written, speech.count - from)
            let lower = speech.startIndex + from
            try? file?.write(contentsOf: speech[lower..<(lower + count)])
            written += count
        }
    }

    func canonicalCaptureURL(sessionID: SessionID) async -> URL? { url }

    func endCapture(sessionID: SessionID) async throws -> URL {
        guard let url, let file else { throw CancellationError() }
        await close()
        try file.seek(toOffset: 0)
        try file.write(contentsOf: Self.header(bytes: written))
        try file.close()
        self.url = nil
        self.file = nil
        return url
    }

    func cancelCapture(sessionID: SessionID) async {
        await close()
        try? file?.close()
        if let url { try? FileManager.default.removeItem(at: url) }
        url = nil
        file = nil
    }

    private func close() async {
        writer?.cancel()
        await writer?.value
        writer = nil
        await levels.stop()
    }

    /// 16 kHz, one channel, 16 bits. The sizes stay at zero until the file is finished, as the recorder leaves them.
    private static func header(bytes: Int) -> Data {
        var header = Data()
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { header.append(contentsOf: $0) } }
        header.append(contentsOf: "RIFF".utf8)
        add(UInt32(bytes == 0 ? 0 : bytes + 36))
        header.append(contentsOf: "WAVEfmt ".utf8)
        add(UInt32(16)); add(UInt16(1)); add(UInt16(1))
        add(UInt32(16_000)); add(UInt32(bytesPerSecond))
        add(UInt16(2)); add(UInt16(16))
        header.append(contentsOf: "data".utf8)
        add(UInt32(bytes))
        return header
    }
}
#endif
