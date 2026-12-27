#if os(macOS)
import Accelerate
import AVFoundation
import CoreAudio
import Foundation
import StenoAudioRestart

enum PinnedAudioInputError: Error {
    case inputUnavailable
    case deviceUnavailable
    case noInputFormat
}

/// The audio engine calls `PinnedAudioInput` makes, so a test can change the hardware under it.
@MainActor
protocol AudioInputEngine: AnyObject {
    var isRunning: Bool { get }
    /// Records from this device instead of the system input.
    func select(_ deviceID: AudioDeviceID) throws
    var inputFormat: AVAudioFormat { get }
    func installTap(format: AVAudioFormat, block: @escaping AVAudioNodeTapBlock)
    func removeTap()
    /// Turns the microphone on. It waits for macOS, so it may run on any thread; the engine is
    /// left alone until it returns.
    func startOperation() -> @Sendable () throws -> Void
    func stop()
    /// Starts again after the hardware changed: the same device, in whatever format it has now.
    /// Any failure is thrown, including those the audio system reports as an exception.
    func restart(_ deviceID: AudioDeviceID?, block: @escaping AVAudioNodeTapBlock) throws
    /// Called after the audio hardware changed, which stops the engine.
    var onConfigurationChange: (@MainActor () -> Void)? { get set }
}

@MainActor
private final class SystemAudioInputEngine: AudioInputEngine {
    private static let bufferSize: AVAudioFrameCount = 1_024
    private var engine = AVAudioEngine()
    private var observer: NSObjectProtocol?

    var isRunning: Bool { engine.isRunning }
    var inputFormat: AVAudioFormat { engine.inputNode.outputFormat(forBus: 0) }

    var onConfigurationChange: (@MainActor () -> Void)? {
        didSet { observeEngine() }
    }

    /// The notification comes from inside the engine, which must not be released or replaced until
    /// that call has returned, so the change is handled on the main queue's next turn.
    private func observeEngine() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        guard onConfigurationChange != nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            DispatchQueue.main.async { self?.onConfigurationChange?() }
        }
    }

    func select(_ deviceID: AudioDeviceID) throws {
        guard let unit = engine.inputNode.audioUnit else {
            throw PinnedAudioInputError.inputUnavailable
        }
        var device = deviceID
        let status = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &device,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard status == noErr else { throw PinnedAudioInputError.deviceUnavailable }
    }

    func installTap(format: AVAudioFormat, block: @escaping AVAudioNodeTapBlock) {
        engine.inputNode.installTap(onBus: 0, bufferSize: Self.bufferSize, format: format, block: block)
        engine.prepare()
    }

    func removeTap() { engine.inputNode.removeTap(onBus: 0) }
    func startOperation() -> @Sendable () throws -> Void {
        // Handed over whole, as for the recorder: the engine is left alone until this returns.
        // Xcode 26.3 doesn't know that an engine may cross threads.
        struct Start: @unchecked Sendable {
            let engine: AVAudioEngine
            func run() throws { try engine.start() }
        }
        return Start(engine: engine).run
    }
    func stop() { engine.stop() }

    /// A new engine, because the old one can go on reporting the format from before the change.
    func restart(_ deviceID: AudioDeviceID?, block: @escaping AVAudioNodeTapBlock) throws {
        var error: NSError?
        guard let restarted = StenoStartInputEngine(
            deviceID ?? AudioDeviceID(kAudioObjectUnknown), Self.bufferSize, block, &error
        ) else { throw error ?? PinnedAudioInputError.inputUnavailable }
        engine = restarted
        observeEngine()
    }
}

/// An audio engine input that records from one device, or from the system
/// input when no device is given. Unlike `AVAudioRecorder`, which always
/// records from the system input, it can follow a microphone chosen in Steno
/// without changing the system setting.
///
/// Any change to the audio hardware, such as headphones connecting, stops the
/// engine. While the device is still there the input starts again and goes on.
/// It reports that it ended by itself only when the device is gone or the
/// engine can't be started again.
@MainActor
final class PinnedAudioInput {
    /// A device that changes more often than this within `restartWindow` ends the input instead of
    /// restarting it forever. Changes spread over a long recording don't add up.
    static let maximumRestarts = 8
    static let restartWindow: Duration = .seconds(10)

    private let engine: any AudioInputEngine
    private let isAlive: @MainActor (AudioDeviceID) -> Bool
    private let deviceID: AudioDeviceID?
    private var tap: AVAudioNodeTapBlock?
    private let now: @MainActor () -> ContinuousClock.Instant
    private var recentRestarts: [ContinuousClock.Instant] = []
    private var hasTap = false
    private var aliveListener: AudioObjectPropertyListenerBlock?
    private(set) var isRunning = false

    var onEndedByItself: (@MainActor () -> Void)?

    init(
        deviceID: AudioDeviceID?,
        engine: (any AudioInputEngine)? = nil,
        isAlive: @escaping @MainActor (AudioDeviceID) -> Bool = { AudioInputDevices.isAlive($0) },
        now: @escaping @MainActor () -> ContinuousClock.Instant = { .now }
    ) {
        self.deviceID = deviceID
        self.engine = engine ?? SystemAudioInputEngine()
        self.isAlive = isAlive
        self.now = now
    }

    /// Selects the device and returns the format its taps deliver.
    func prepareFormat() throws -> AVAudioFormat {
        if let deviceID { try engine.select(deviceID) }
        let format = engine.inputFormat
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw PinnedAudioInputError.noInputFormat
        }
        return format
    }

    /// Installs the block that receives each buffer. The block runs on an
    /// audio thread, so it must be built outside the main actor.
    func install(tap: @escaping AVAudioNodeTapBlock, format: AVAudioFormat) {
        self.tap = tap
        engine.installTap(format: format, block: tap)
        hasTap = true
    }

    func start() throws {
        try startOperation()()
        started()
    }

    /// Turns the microphone on, from any thread. Call `started()` once it returns.
    func startOperation() -> @Sendable () throws -> Void { engine.startOperation() }

    func started() {
        isRunning = true
        observeEnd()
        // The hardware can change while the microphone is still turning on.
        if !engine.isRunning { configurationChanged() }
    }

    func stop() {
        stopObserving()
        if hasTap {
            engine.removeTap()
            hasTap = false
        }
        tap = nil
        engine.stop()
        isRunning = false
    }

    /// The hardware changed. The microphone's format can be different now, so the engine is made again.
    /// If it can't be, the input ends here and what was recorded is kept.
    private func configurationChanged() {
        guard isRunning, !engine.isRunning else { return }
        if let deviceID, !isAlive(deviceID) {
            endedByItself()
            return
        }
        let time = now()
        recentRestarts.removeAll { time - $0 > Self.restartWindow }
        guard let tap, recentRestarts.count < Self.maximumRestarts else {
            endedByItself()
            return
        }
        recentRestarts.append(time)
        do {
            try engine.restart(deviceID, block: tap)
        } catch {
            endedByItself()
        }
    }

    private func endedByItself() {
        guard isRunning else { return }
        stop()
        onEndedByItself?()
    }

    private func observeEnd() {
        engine.onConfigurationChange = { [weak self] in self?.configurationChanged() }
        guard let deviceID else { return }
        var address = Self.aliveAddress
        let block = Self.makeAliveListener(deviceID: deviceID) { [weak self] in
            self?.endedByItself()
        }
        if AudioObjectAddPropertyListenerBlock(deviceID, &address, DispatchQueue.main, block) == noErr {
            aliveListener = block
        }
    }

    private func stopObserving() {
        engine.onConfigurationChange = nil
        if let aliveListener, let deviceID {
            var address = Self.aliveAddress
            AudioObjectRemovePropertyListenerBlock(deviceID, &address, DispatchQueue.main, aliveListener)
            self.aliveListener = nil
        }
    }

    private static let aliveAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDeviceIsAlive,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    private nonisolated static func makeAliveListener(
        deviceID: AudioDeviceID,
        _ handler: @escaping @MainActor () -> Void
    ) -> AudioObjectPropertyListenerBlock {
        { _, _ in
            MainActor.assumeIsolated {
                if !AudioInputDevices.isAlive(deviceID) { handler() }
            }
        }
    }
}

/// The most recent power of an input, in dBFS, written from the audio thread
/// and read by the level meter.
final class AudioPowerReading: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: Float?

    var decibels: Float? { lock.withLock { latest } }

    func record(_ buffer: AVAudioPCMBuffer) {
        guard let decibels = Self.decibels(of: buffer) else { return }
        lock.withLock { latest = decibels }
    }

    /// The RMS power of the loudest channel in dBFS; -160 for digital silence. An audio interface
    /// can carry the microphone on any of its inputs.
    static func decibels(of buffer: AVAudioPCMBuffer) -> Float? {
        let frames = Int(buffer.frameLength)
        guard frames > 0, let channels = buffer.floatChannelData else { return nil }
        let stride = buffer.stride
        var loudest: Float = 0
        for channel in 0..<Int(buffer.format.channelCount) {
            var rms: Float = 0
            vDSP_rmsqv(channels[channel], stride, &rms, vDSP_Length(frames))
            if rms.isFinite { loudest = max(loudest, rms) }
        }
        guard loudest > 0 else { return -160 }
        return max(20 * log10(loudest), -160)
    }
}

/// Converts input buffers to the capture format and writes them to a WAV
/// file. Safe to call from the audio thread; `finish` closes the file.
final class CanonicalWAVFileWriter: @unchecked Sendable {
    private let lock = NSLock()
    private var file: AVAudioFile?
    private var converter: AVAudioConverter?
    private let outputFormat: AVAudioFormat

    init(url: URL, settings: [String: Any], inputFormat: AVAudioFormat) throws {
        let file = try AVAudioFile(
            forWriting: url,
            settings: settings,
            commonFormat: .pcmFormatInt16,
            interleaved: true
        )
        guard let converter = AVAudioConverter(from: inputFormat, to: file.processingFormat) else {
            throw PinnedAudioInputError.noInputFormat
        }
        converter.downmix = true
        self.file = file
        self.converter = converter
        self.outputFormat = file.processingFormat
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.withLock {
            convertAndWrite(buffer, endOfStream: false)
        }
    }

    /// Writes what the converter still holds and closes the file.
    func finish() {
        lock.withLock {
            guard file != nil else { return }
            convertAndWrite(nil, endOfStream: true)
            if #available(macOS 15.0, *) {
                file?.close()
            }
            file = nil
            converter = nil
        }
    }

    private func convertAndWrite(_ buffer: AVAudioPCMBuffer?, endOfStream: Bool) {
        guard let file else { return }
        if let buffer, let current = converter, buffer.format != current.inputFormat {
            // The microphone changed its format mid-recording. What the old converter still holds
            // comes first.
            convertAndWrite(nil, endOfStream: true)
            converter = AVAudioConverter(from: buffer.format, to: outputFormat)
            converter?.downmix = true
        }
        guard let converter else { return }
        let inputFrames = Double(buffer?.frameLength ?? 0)
        let ratio = outputFormat.sampleRate / converter.inputFormat.sampleRate
        let capacity = AVAudioFrameCount((inputFrames * ratio).rounded(.up)) + 256
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return }
        let feed = ConverterFeed(buffer: buffer)
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            feed.next(inputStatus, endOfStream: endOfStream)
        }
        guard status != .error, output.frameLength > 0 else { return }
        try? file.write(from: output)
    }
}

/// Hands one buffer to a converter, then reports that no more data is ready
/// (or that the stream ended).
private final class ConverterFeed: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?

    init(buffer: AVAudioPCMBuffer?) {
        self.buffer = buffer
    }

    func next(
        _ status: UnsafeMutablePointer<AVAudioConverterInputStatus>,
        endOfStream: Bool
    ) -> AVAudioBuffer? {
        if let buffer {
            self.buffer = nil
            status.pointee = .haveData
            return buffer
        }
        status.pointee = endOfStream ? .endOfStream : .noDataNow
        return nil
    }
}

/// Records a chosen input device to the capture file, with the same format
/// and file layout as the system-input recorder.
@MainActor
final class PinnedDeviceCaptureRecorder: CaptureRecorder {
    private let url: URL
    private let settings: [String: Any]
    private let input: PinnedAudioInput
    private let power = AudioPowerReading()
    private var writer: CanonicalWAVFileWriter?
    private(set) var isRecording = false
    var isMeteringEnabled = false

    /// Called when the recording stops without `stop()`, for example because
    /// the device was disconnected. What was recorded stays in the file.
    var onStoppedByItself: (@MainActor (PinnedDeviceCaptureRecorder) -> Void)?

    init(url: URL, settings: [String: Any], deviceID: AudioDeviceID, input: PinnedAudioInput? = nil) {
        self.url = url
        self.settings = settings
        self.input = input ?? PinnedAudioInput(deviceID: deviceID)
        self.input.onEndedByItself = { [weak self] in
            guard let self, self.isRecording else { return }
            self.isRecording = false
            self.writer?.finish()
            self.writer = nil
            self.onStoppedByItself?(self)
        }
    }

    func prepareToRecord() -> Bool {
        do {
            let format = try input.prepareFormat()
            let writer = try CanonicalWAVFileWriter(url: url, settings: settings, inputFormat: format)
            input.install(tap: Self.makeTap(writer: writer, power: power), format: format)
            self.writer = writer
            return true
        } catch {
            return false
        }
    }

    func startOperation() -> @Sendable () -> Bool {
        guard writer != nil else { return { false } }
        let start = input.startOperation()
        return { (try? start()) != nil }
    }

    func started() {
        isRecording = true
        input.started()
    }

    func stop() {
        input.stop()
        isRecording = false
        writer?.finish()
        writer = nil
    }

    func updateMeters() {}

    func averagePower(forChannel channelNumber: Int) -> Float {
        power.decibels ?? -160
    }

    private nonisolated static func makeTap(
        writer: CanonicalWAVFileWriter,
        power: AudioPowerReading
    ) -> AVAudioNodeTapBlock {
        { buffer, _ in
            power.record(buffer)
            writer.append(buffer)
        }
    }
}
#endif
