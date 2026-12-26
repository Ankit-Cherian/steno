#if os(macOS)
import AVFoundation
import CoreAudio
import Foundation
import StenoAudioRestart
import Testing
@testable import StenoKit

@Suite("Chosen-device capture file")
struct CanonicalWAVFileWriterTests {
    private static var captureSettings: [String: Any] { [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: 16_000,
        AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false,
    ] }

    @Test("Device audio is converted to the 16 kHz mono capture format the pipeline reads",
          arguments: [(48_000.0, AVAudioChannelCount(2)), (44_100.0, 1), (24_000.0, 1), (16_000.0, 1)])
    func writesCanonicalCapture(sampleRate: Double, channels: AVAudioChannelCount) async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("steno-writer-test-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let inputFormat = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: channels,
            interleaved: false
        ))
        let writer = try CanonicalWAVFileWriter(url: url, settings: Self.captureSettings, inputFormat: inputFormat)

        // One second in tap-sized buffers.
        let bufferFrames = AVAudioFrameCount(1_024)
        var written = 0
        while written < Int(sampleRate) {
            let buffer = try #require(Self.sine(format: inputFormat, frames: bufferFrames, offset: written))
            writer.append(buffer)
            written += Int(bufferFrames)
        }
        writer.finish()
        // A buffer after finishing is ignored.
        writer.append(try #require(Self.sine(format: inputFormat, frames: bufferFrames, offset: 0)))

        let samples = try await CanonicalWAVFrameStreamer.validateFinalizedCapture(
            source: FileCanonicalWAVByteSource(url: url)
        )
        let expected = Double(written) / sampleRate * 16_000
        #expect(abs(Double(samples) - expected) < 400, "\(samples) samples, expected about \(expected)")

        let file = try AVAudioFile(forReading: url)
        #expect(file.fileFormat.sampleRate == 16_000)
        #expect(file.fileFormat.channelCount == 1)
        #expect(file.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int == 16)
    }

    @Test("The live preview can read the file while it is still being written")
    func readableWhileRecording() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("steno-writer-live-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let inputFormat = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let writer = try CanonicalWAVFileWriter(url: url, settings: Self.captureSettings, inputFormat: inputFormat)
        for chunk in 0..<24 {
            writer.append(try #require(Self.sine(format: inputFormat, frames: 1_024, offset: chunk * 1_024)))
        }

        let sessionID = SessionID()
        let streamer = try CanonicalWAVFrameStreamer(sessionID: sessionID, audioURL: url, maximumFramesPerPoll: 64)
        var streamedBytes = 0
        let poll = try await streamer.poll(sessionID: sessionID)
        streamedBytes += poll.frames.reduce(0) { $0 + $1.pcmS16LE.count }
        #expect(poll.state == .streaming)
        #expect(streamedBytes > 0)

        writer.finish()
        var final = try await streamer.finalize(sessionID: sessionID)
        streamedBytes += final.frames.reduce(0) { $0 + $1.pcmS16LE.count }
        while case .draining = final.state {
            final = try await streamer.drain(sessionID: sessionID)
            streamedBytes += final.frames.reduce(0) { $0 + $1.pcmS16LE.count }
        }
        guard case .finalized(let summary) = final.state else {
            Issue.record("Expected a finalized stream, got \(final.state)")
            return
        }
        #expect(UInt64(streamedBytes) == summary.byteCount)
        let samples = try await CanonicalWAVFrameStreamer.validateFinalizedCapture(
            source: FileCanonicalWAVByteSource(url: url)
        )
        #expect(summary.byteCount == samples * 2)
    }

    @Test("Power reads about -3 dBFS for a full-scale sine and -160 for digital silence")
    func powerReading() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let sine = try #require(Self.sine(format: format, frames: 4_800, offset: 0, amplitude: 1))
        let decibels = try #require(AudioPowerReading.decibels(of: sine))
        #expect(abs(decibels - -3.01) < 0.1)

        let silence = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480))
        silence.frameLength = 480
        #expect(AudioPowerReading.decibels(of: silence) == -160)

        let reading = AudioPowerReading()
        #expect(reading.decibels == nil)
        reading.record(sine)
        #expect(reading.decibels.map { abs($0 - -3.01) < 0.1 } == true)
    }

    @Test("A microphone that changes its format mid-recording keeps writing one readable file")
    func formatChangeMidRecording() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("steno-writer-change-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let first = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let second = try #require(AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 2))
        let writer = try CanonicalWAVFileWriter(url: url, settings: Self.captureSettings, inputFormat: first)
        // One second in each format, in tap-sized buffers.
        for (format, rate) in [(first, 48_000), (second, 24_000)] {
            for offset in stride(from: 0, to: rate, by: 1_000) {
                writer.append(try #require(Self.sine(format: format, frames: 1_000, offset: offset)))
            }
        }
        writer.finish()
        let samples = try await CanonicalWAVFrameStreamer.validateFinalizedCapture(source: FileCanonicalWAVByteSource(url: url))
        #expect(abs(Double(samples) - 32_000) < 600, "\(samples) samples for two seconds")
    }

    private static func sine(
        format: AVAudioFormat,
        frames: AVAudioFrameCount,
        offset: Int,
        amplitude: Float = 0.25
    ) -> AVAudioPCMBuffer? {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let channels = buffer.floatChannelData else { return nil }
        buffer.frameLength = frames
        for channel in 0..<Int(format.channelCount) {
            for frame in 0..<Int(frames) {
                let t = Float(offset + frame) / Float(format.sampleRate)
                channels[channel][frame] = amplitude * sin(2 * .pi * 440 * t)
            }
        }
        return buffer
    }
}

/// The hardware is simulated: these say what Steno does when macOS reports a change. Whether a real
/// microphone goes on delivering sound is a check by hand.
@MainActor
@Suite("Hardware changes during a recording from a chosen microphone")
struct PinnedInputChangeTests {
    private func makeInput(_ engine: FakeInputEngine) throws -> PinnedAudioInput {
        let input = PinnedAudioInput(deviceID: 7, engine: engine, isAlive: { _ in engine.deviceIsAlive }, now: { engine.time })
        let format = try input.prepareFormat()
        input.install(tap: { _, _ in }, format: format)
        try input.start()
        return input
    }

    @Test("Another device connecting stops the engine, and the recording goes on in the new format")
    func goesOn() throws {
        let engine = FakeInputEngine()
        let input = try makeInput(engine)
        var ended = 0
        input.onEndedByItself = { ended += 1 }
        engine.sampleRate = 24_000
        engine.changeConfiguration()
        #expect(input.isRunning && engine.isRunning)
        #expect(ended == 0)
        #expect(engine.selected == [7, 7], "the chosen microphone is selected again")
        #expect(engine.tapRates == [48_000, 24_000])
        #expect(engine.tapCount == 1)
        input.stop()
        #expect(engine.tapCount == 0 && !engine.isRunning)
        engine.changeConfiguration()
        #expect(!engine.isRunning, "a change after stopping started the microphone again")
    }

    @Test("A change that leaves the engine running changes nothing")
    func stillRunning() throws {
        let engine = FakeInputEngine()
        let input = try makeInput(engine)
        engine.onConfigurationChange?()
        #expect(input.isRunning && engine.tapRates.count == 1)
        input.stop()
    }

    @Test("The recording ends once when the microphone is gone or will not start again", arguments: [false, true])
    func ends(deviceIsAlive: Bool) throws {
        let engine = FakeInputEngine()
        let input = try makeInput(engine)
        var ended = 0
        input.onEndedByItself = { ended += 1 }
        engine.deviceIsAlive = deviceIsAlive
        engine.refusesToStart = true
        engine.changeConfiguration()
        #expect(ended == 1)
        #expect(!input.isRunning && engine.tapCount == 0)
    }

    @Test("A microphone that keeps changing ends the recording instead of restarting forever")
    func endlessChanges() throws {
        let engine = FakeInputEngine()
        let input = try makeInput(engine)
        var ended = 0
        input.onEndedByItself = { ended += 1 }
        for _ in 0..<20 { engine.changeConfiguration() }
        #expect(ended == 1)
        #expect(engine.tapRates.count == PinnedAudioInput.maximumRestarts + 1)
    }

    @Test("Changes spread over a long recording don't add up to an early end")
    func changesOverTime() throws {
        let engine = FakeInputEngine()
        let input = try makeInput(engine)
        var ended = 0
        input.onEndedByItself = { ended += 1 }
        // One change every two seconds for a minute and a half.
        for _ in 0..<45 {
            engine.time += .seconds(2)
            engine.changeConfiguration()
        }
        #expect(ended == 0 && input.isRunning)
        // A burst still ends it.
        for _ in 0..<20 { engine.changeConfiguration() }
        #expect(ended == 1)
    }
}

/// These use the real audio framework, but no microphone and no change to the Mac's devices.
@Suite("Audio failures that macOS reports as exceptions")
struct AudioRestartExceptionTests {
    @Test("A tap macOS refuses with an exception comes back as an error, and the engine still closes")
    func refusedTapIsAnError() throws {
        let engine = AVAudioEngine()
        let mixer = AVAudioMixerNode()
        engine.attach(mixer)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        var error: NSError?
        #expect(StenoInstallTap(mixer, 1_024, format, { _, _ in }, &error))
        #expect(error == nil)
        // A second tap on the same bus raises an exception. Without the guard this ends the process.
        #expect(!StenoInstallTap(mixer, 1_024, format, { _, _ in }, &error))
        #expect(error?.domain == StenoAudioRestartErrorDomain)
        #expect(error?.localizedDescription.isEmpty == false)
        // The engine is still usable afterwards: nothing is left locked.
        mixer.removeTap(onBus: 0)
        #expect(StenoInstallTap(mixer, 1_024, format, { _, _ in }, &error))
        mixer.removeTap(onBus: 0)
        engine.stop()
    }

    @Test("A microphone that no longer exists is an error, not a crash")
    func missingDevice() {
        var error: NSError?
        #expect(StenoStartInputEngine(AudioDeviceID.max - 1, 1_024, { _, _ in }, &error) == nil)
        #expect(error != nil)
    }
}

@MainActor
private final class FakeInputEngine: AudioInputEngine {
    var sampleRate = 48_000.0
    var deviceIsAlive = true
    var refusesToStart = false
    var selected: [AudioDeviceID] = []
    var tapRates: [Double] = []
    var tapCount = 0
    var time = ContinuousClock.now
    private(set) var isRunning = false
    var onConfigurationChange: (@MainActor () -> Void)?

    var inputFormat: AVAudioFormat { AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)! }
    func select(_ deviceID: AudioDeviceID) throws { selected.append(deviceID) }
    func installTap(format: AVAudioFormat, block: @escaping AVAudioNodeTapBlock) {
        tapRates.append(format.sampleRate)
        tapCount += 1
    }
    func removeTap() { tapCount -= 1 }
    func startOperation() -> @Sendable () throws -> Void {
        isRunning = !refusesToStart
        let refuses = refusesToStart
        return { if refuses { throw PinnedAudioInputError.inputUnavailable } }
    }
    func stop() { isRunning = false }
    func restart(_ deviceID: AudioDeviceID?, block: @escaping AVAudioNodeTapBlock) throws {
        if refusesToStart { throw PinnedAudioInputError.inputUnavailable }
        if let deviceID { selected.append(deviceID) }
        tapRates.append(sampleRate)
        isRunning = true
    }
    /// macOS stops the engine, then reports the change.
    func changeConfiguration() {
        isRunning = false
        onConfigurationChange?()
    }
}
#endif
