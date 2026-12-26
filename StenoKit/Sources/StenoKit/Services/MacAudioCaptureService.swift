#if os(macOS)
import AVFoundation
import CoreAudio
import Foundation

public enum MacAudioCaptureError: Error, LocalizedError, Equatable {
    case failedToCreateRecorder
    case failedToPrepareRecorder
    case failedToStartRecording
    /// macOS has not turned the microphone on, and may still be trying.
    case microphoneNotResponding
    case encodingFailure(details: String?)
    case microphoneStopped(deviceName: String?)
    case sessionNotFound

    public var errorDescription: String? {
        switch self {
        case .failedToCreateRecorder:
            return "Failed to create audio recorder"
        case .failedToPrepareRecorder:
            return "Failed to prepare audio recorder"
        case .failedToStartRecording:
            return "Failed to start audio recording"
        case .microphoneNotResponding:
            return "The microphone didn’t turn on. Wait a moment, then try again."
        case .encodingFailure(let details):
            if let details, !details.isEmpty {
                return "Audio recording failed during encoding: \(details)"
            }
            return "Audio recording failed during encoding"
        case .microphoneStopped(let deviceName):
            let microphone = deviceName.flatMap { $0.isEmpty ? nil : "The microphone “\($0)”" }
                ?? "The microphone"
            return "\(microphone) stopped during the recording, and the recording couldn't be read."
        case .sessionNotFound:
            return "Recording session not found"
        }
    }
}

/// The recorder operations capture relies on. `AVAudioRecorder` is the
/// production recorder; tests substitute one that never opens a microphone.
@MainActor
protocol CaptureRecorder: AnyObject {
    var isRecording: Bool { get }
    var isMeteringEnabled: Bool { get set }
    func prepareToRecord() -> Bool
    /// Turns the microphone on and says whether it did. It waits for macOS to check permission,
    /// which can take seconds, so it runs off the main thread. Nothing else may use the recorder
    /// until it returns.
    func startOperation() -> @Sendable () -> Bool
    /// Called on the main thread once the microphone is on.
    func started()
    func stop()
    func updateMeters()
    func averagePower(forChannel channelNumber: Int) -> Float
}

extension AVAudioRecorder: CaptureRecorder {
    func startOperation() -> @Sendable () -> Bool {
        // Handed over whole: the capture service leaves the recorder alone until this returns.
        nonisolated(unsafe) let recorder = self
        return { recorder.record() }
    }

    func started() {}
}

@MainActor
public final class MacAudioCaptureService: NSObject, AudioCaptureService, AVAudioRecorderDelegate {
    private var recorders: [SessionID: any CaptureRecorder] = [:]
    private var outputURLs: [SessionID: URL] = [:]
    private var recorderSessionIDs: [ObjectIdentifier: SessionID] = [:]
    private var recorderErrors: [SessionID: MacAudioCaptureError] = [:]
    private var recordingStartedAt: [SessionID: TimeInterval] = [:]
    private var inputDeviceNames: [SessionID: String] = [:]
    /// Names of microphones used by recordings that ended, newest last, until taken. Kept short:
    /// a session that never completes doesn't take its name.
    private var finishedInputDeviceNames: [(sessionID: SessionID, name: String)] = []
    private var stoppingSessionIDs: Set<SessionID> = []
    private var interruptions: [SessionID: CaptureInterruption] = [:]
    private var meteredSessionID: SessionID?
    /// Where the microphone is turned on, one at a time.
    private let openingQueue = DispatchQueue(label: "io.stenoapp.steno.microphone", qos: .userInteractive)
    /// The microphone being turned on. It stays set when the wait is given up, until macOS answers.
    private var opening: Opening?

    private struct Opening {
        let id = UUID()
        let recorder: any CaptureRecorder
        let url: URL
        /// Nil once the wait was given up.
        var waiter: CheckedContinuation<Bool?, Never>?
        var limit: Task<Void, Never>?
    }

    /// The folder recordings are written to.
    public let recordingDirectory: URL
    private let makeRecorder: @MainActor (URL, [String: Any], AudioDeviceID?) throws -> any CaptureRecorder
    private let resolveInputDevice: @MainActor (String) -> AudioDeviceID?
    private let inputDeviceName: @MainActor (AudioDeviceID?) -> String?
    private let uptime: @MainActor () -> TimeInterval
    /// Returns when a microphone that has not turned on is given up.
    private let openingLimit: @Sendable () async throws -> Void

    /// The level of the recording in progress. It runs only while a capture
    /// is recording and reads 0 when none is.
    public let inputLevelMeter: InputLevelMeter

    /// The UID of the input to record from, or nil to follow the system
    /// input. Read when each capture begins.
    public var preferredInputDeviceID: String?

    /// The input the most recent capture used. `.missing` means the chosen
    /// device was not connected or could not record, and the system input
    /// recorded instead.
    public private(set) var lastInputSelection: InputDeviceSelection = .systemInput

    /// Called when a recording stops by itself while its session is still
    /// active, for example because the microphone was disconnected. The
    /// session should be stopped normally so the audio already captured is
    /// transcribed.
    public var onRecorderStoppedEarly: (@MainActor (SessionID) -> Void)?

    public override convenience init() {
        self.init(recordingDirectory: FileManager.default.temporaryDirectory)
    }

    /// Records into `recordingDirectory`. The default is the system temporary folder.
    public convenience init(recordingDirectory: URL) {
        self.init(
            recordingDirectory: recordingDirectory,
            makeRecorder: { url, settings, deviceID in
                if let deviceID {
                    return PinnedDeviceCaptureRecorder(url: url, settings: settings, deviceID: deviceID)
                }
                return try AVAudioRecorder(url: url, settings: settings)
            },
            resolveInputDevice: { AudioInputDevices.deviceID(forUID: $0) },
            inputDeviceName: { deviceID in
                deviceID.flatMap(AudioInputDevices.name(of:)) ?? MacAudioCaptureService.defaultInputDeviceName()
            },
            uptime: { ProcessInfo.processInfo.systemUptime }
        )
    }

    init(
        recordingDirectory: URL,
        makeRecorder: @escaping @MainActor (URL, [String: Any], AudioDeviceID?) throws -> any CaptureRecorder,
        resolveInputDevice: @escaping @MainActor (String) -> AudioDeviceID? = { _ in nil },
        inputDeviceName: @escaping @MainActor (AudioDeviceID?) -> String?,
        uptime: @escaping @MainActor () -> TimeInterval,
        inputLevelMeter: InputLevelMeter = InputLevelMeter(),
        openingLimit: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(10)) }
    ) {
        self.recordingDirectory = recordingDirectory
        self.makeRecorder = makeRecorder
        self.resolveInputDevice = resolveInputDevice
        self.inputDeviceName = inputDeviceName
        self.uptime = uptime
        self.inputLevelMeter = inputLevelMeter
        self.openingLimit = openingLimit
        super.init()
    }

    public func beginCapture(sessionID: SessionID) async throws {
        // Two recorders never open together, and one that is stuck is waited for only once.
        guard opening == nil else { throw MacAudioCaptureError.microphoneNotResponding }
        let fileURL = tempAudioURL(for: sessionID)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ]

        var shouldCleanup = true
        defer {
            if shouldCleanup {
                try? FileManager.default.removeItem(at: fileURL)
            }
        }

        // Following the system input, the default, adds no lookup here.
        var selection = InputDeviceSelection.systemInput
        var deviceID: AudioDeviceID?
        if let preferred = preferredInputDeviceID, !preferred.isEmpty {
            deviceID = resolveInputDevice(preferred)
            selection = deviceID == nil ? .missing(id: preferred) : .device(id: preferred)
        }

        let recorder: any CaptureRecorder
        do {
            recorder = try await startRecorder(url: fileURL, settings: settings, deviceID: deviceID)
        } catch where deviceID != nil && opening == nil {
            // The chosen device could not record. The system input keeps the
            // dictation rather than losing it.
            try? FileManager.default.removeItem(at: fileURL)
            selection = .missing(id: selection.deviceID ?? "")
            deviceID = nil
            recorder = try await startRecorder(url: fileURL, settings: settings, deviceID: nil)
        }

        shouldCleanup = false
        lastInputSelection = selection
        recorders[sessionID] = recorder
        outputURLs[sessionID] = fileURL
        recorderSessionIDs[ObjectIdentifier(recorder)] = sessionID
        recorderErrors[sessionID] = nil
        recordingStartedAt[sessionID] = uptime()
        // Started after recording has, so metering never delays it.
        meteredSessionID = sessionID
        inputLevelMeter.start { [weak recorder] in
            guard let recorder, recorder.isRecording else { return nil }
            recorder.updateMeters()
            return recorder.averagePower(forChannel: 0)
        }
        // Read after recording has started so the lookup never delays it. It
        // names the device if the recording later stops by itself.
        if let name = inputDeviceName(deviceID) {
            inputDeviceNames[sessionID] = name
        }
    }

    private func startRecorder(
        url: URL,
        settings: [String: Any],
        deviceID: AudioDeviceID?
    ) async throws -> any CaptureRecorder {
        let recorder: any CaptureRecorder
        do {
            recorder = try makeRecorder(url, settings, deviceID)
        } catch {
            throw MacAudioCaptureError.failedToCreateRecorder
        }
        (recorder as? AVAudioRecorder)?.delegate = self
        (recorder as? PinnedDeviceCaptureRecorder)?.onStoppedByItself = { [weak self] recorder in
            self?.recorderDidFinish(recorder, successfully: false)
        }
        // Metering is a flag on the recorder; it costs nothing at start.
        recorder.isMeteringEnabled = true
        guard recorder.prepareToRecord() else {
            recorder.stop()
            throw MacAudioCaptureError.failedToPrepareRecorder
        }

        guard let isOn = await turnOn(recorder, url: url) else {
            throw MacAudioCaptureError.microphoneNotResponding
        }
        // A recorder that already stopped again recorded nothing.
        guard isOn, recorder.isRecording else {
            recorder.stop()
            throw MacAudioCaptureError.failedToStartRecording
        }
        return recorder
    }

    /// Turns the microphone on without holding up the main thread. Nil means the wait was given
    /// up; the recorder is then stopped and its file deleted when macOS does answer.
    private func turnOn(_ recorder: any CaptureRecorder, url: URL) async -> Bool? {
        let start = recorder.startOperation()
        return await withCheckedContinuation { waiter in
            var opening = Opening(recorder: recorder, url: url, waiter: waiter)
            let id = opening.id
            opening.limit = Task { [weak self, openingLimit] in
                guard (try? await openingLimit()) != nil, let self, self.opening?.id == id else { return }
                self.stopWaitingForMicrophone()
            }
            self.opening = opening
            openingQueue.async {
                let isOn = start()
                DispatchQueue.main.async { self.openingFinished(isOn: isOn) }
            }
        }
    }

    private func openingFinished(isOn: Bool) {
        guard let finished = opening else { return }
        opening = nil
        finished.limit?.cancel()
        if isOn { finished.recorder.started() }
        if let waiter = finished.waiter {
            waiter.resume(returning: isOn)
        } else {
            finished.recorder.stop()
            try? FileManager.default.removeItem(at: finished.url)
        }
    }

    /// True until macOS answers, also after the wait was given up.
    public var isTurningOnMicrophone: Bool { opening != nil }

    /// Fails a start that is still waiting for the microphone, so quitting never waits for it.
    /// New recordings are refused until macOS answers.
    public func stopWaitingForMicrophone() {
        guard let waiter = opening?.waiter else { return }
        opening?.waiter = nil
        opening?.limit?.cancel()
        waiter.resume(returning: nil)
    }

    private func stopMetering(sessionID: SessionID) {
        guard meteredSessionID == sessionID else { return }
        meteredSessionID = nil
        inputLevelMeter.stop()
    }

    public func endCapture(sessionID: SessionID) async throws -> URL {
        guard let recorder = recorders.removeValue(forKey: sessionID),
              let fileURL = outputURLs.removeValue(forKey: sessionID) else {
            throw MacAudioCaptureError.sessionNotFound
        }

        stoppingSessionIDs.insert(sessionID)
        recorder.stop()
        stopMetering(sessionID: sessionID)
        let elapsedSeconds = recordingStartedAt.removeValue(forKey: sessionID).map { uptime() - $0 }
        let deviceName = inputDeviceNames.removeValue(forKey: sessionID)
        defer {
            recorderSessionIDs.removeValue(forKey: ObjectIdentifier(recorder))
            recorderErrors[sessionID] = nil
            stoppingSessionIDs.remove(sessionID)
        }
        do {
            let recordedSamples: UInt64
            do {
                recordedSamples = try await CanonicalWAVFrameStreamer.validateFinalizedCapture(
                    source: FileCanonicalWAVByteSource(url: fileURL)
                )
            } catch {
                if let captureError = recorderErrors[sessionID] { throw captureError }
                if interruptions[sessionID] != nil {
                    throw MacAudioCaptureError.microphoneStopped(deviceName: deviceName)
                }
                throw MacAudioCaptureError.encodingFailure(details: error.localizedDescription)
            }
            if let captureError = recorderErrors[sessionID] {
                guard recordedSamples > 0 else { throw captureError }
                // The recorder failed partway. The words before that are in the file, so they are
                // transcribed, with the warning a microphone that stopped gives.
                if interruptions[sessionID] == nil {
                    interruptions[sessionID] = CaptureInterruption(reason: .recorderStopped, deviceName: deviceName)
                }
            }
            if interruptions[sessionID] == nil,
               let elapsedSeconds,
               CaptureInterruption.isRecordingMuchShorter(
                   recordedSamples: recordedSamples,
                   elapsedSeconds: elapsedSeconds
               ) {
                interruptions[sessionID] = CaptureInterruption(
                    reason: .recordingShorterThanElapsed,
                    deviceName: deviceName
                )
            }
        } catch {
            interruptions[sessionID] = nil
            try? FileManager.default.removeItem(at: fileURL)
            throw error
        }
        if let deviceName {
            finishedInputDeviceNames.append((sessionID, deviceName))
            if finishedInputDeviceNames.count > 8 {
                finishedInputDeviceNames.removeFirst()
            }
        }
        return fileURL
    }

    public func canonicalCaptureURL(sessionID: SessionID) async -> URL? {
        guard recorders[sessionID]?.isRecording == true else { return nil }
        return outputURLs[sessionID]
    }

    public func takeCaptureInterruption(sessionID: SessionID) async -> CaptureInterruption? {
        interruptions.removeValue(forKey: sessionID)
    }

    public func takeInputDeviceName(sessionID: SessionID) async -> String? {
        guard let index = finishedInputDeviceNames.firstIndex(where: { $0.sessionID == sessionID }) else {
            return nil
        }
        return finishedInputDeviceNames.remove(at: index).name
    }

    public func cancelCapture(sessionID: SessionID) async {
        interruptions[sessionID] = nil
        finishedInputDeviceNames.removeAll { $0.sessionID == sessionID }
        guard let recorder = recorders.removeValue(forKey: sessionID),
              let fileURL = outputURLs.removeValue(forKey: sessionID) else {
            return
        }

        stoppingSessionIDs.insert(sessionID)
        recorder.stop()
        stopMetering(sessionID: sessionID)
        stoppingSessionIDs.remove(sessionID)
        recorderSessionIDs.removeValue(forKey: ObjectIdentifier(recorder))
        recorderErrors[sessionID] = nil
        recordingStartedAt[sessionID] = nil
        inputDeviceNames[sessionID] = nil
        interruptions[sessionID] = nil
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// Records a recorder that finished while its session was still active,
    /// or that reported an unsuccessful finish, and tells the owner so the
    /// session can end. The file is kept: what was recorded is transcribed.
    func recorderDidFinish(_ recorder: AnyObject, successfully: Bool) {
        guard let sessionID = recorderSessionIDs[ObjectIdentifier(recorder)] else {
            return
        }
        let stoppedBySteno = stoppingSessionIDs.contains(sessionID)
        if !stoppedBySteno {
            stopMetering(sessionID: sessionID)
        }
        guard !stoppedBySteno || !successfully else { return }
        if interruptions[sessionID] == nil {
            interruptions[sessionID] = CaptureInterruption(
                reason: .recorderStopped,
                deviceName: inputDeviceNames[sessionID]
            )
        }
        if !stoppedBySteno {
            onRecorderStoppedEarly?(sessionID)
        }
    }

    private func tempAudioURL(for sessionID: SessionID) -> URL {
        recordingDirectory
            .appendingPathComponent("\(Self.tempAudioPrefix)\(sessionID.uuidString)")
            .appendingPathExtension("wav")
    }

    /// The name of the current default input device, from Core Audio.
    nonisolated static func defaultInputDeviceName() -> String? {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address, 0, nil, &size, &deviceID
        ) == noErr,
            deviceID != kAudioObjectUnknown
        else {
            return nil
        }

        var name: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        address.mSelector = kAudioObjectPropertyName
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &name) == noErr,
              let name
        else {
            return nil
        }
        let value = name.takeRetainedValue() as String
        return value.isEmpty ? nil : value
    }

    private nonisolated static let tempAudioPrefix = "steno-audio-"

    /// Deletes recordings left behind when Steno quit without finishing a
    /// session, for example after a crash or a force quit. Every normal path
    /// deletes its own recording, and no session exists at launch, so only
    /// files named exactly as this service names them, and older than
    /// `minimumAge`, are removed. Returns the removed files.
    @discardableResult
    public nonisolated static func removeStaleRecordings(
        in directory: URL = FileManager.default.temporaryDirectory,
        olderThan minimumAge: TimeInterval = 5 * 60,
        now: Date = Date()
    ) -> [URL] {
        StaleTemporaryFileSweep.remove(
            in: directory,
            prefix: tempAudioPrefix,
            extensions: ["wav"],
            olderThan: minimumAge,
            now: now
        )
    }

    public nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        onMainThread(recorder) { $0.recorderDidFinish($1, successfully: flag) }
    }

    public nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: (any Error)?) {
        let details = error?.localizedDescription
        onMainThread(recorder) { $0.recorderEncodingFailed($1, details: details) }
    }

    /// The recorder reports on the main thread, or on another one when it was started there.
    private nonisolated func onMainThread(
        _ recorder: AVAudioRecorder,
        _ body: @escaping @MainActor @Sendable (MacAudioCaptureService, AVAudioRecorder) -> Void
    ) {
        nonisolated(unsafe) let recorder = recorder
        if Thread.isMainThread {
            MainActor.assumeIsolated { body(self, recorder) }
        } else {
            DispatchQueue.main.async { body(self, recorder) }
        }
    }

    func recorderEncodingFailed(_ recorder: AnyObject, details: String?) {
        guard let sessionID = recorderSessionIDs[ObjectIdentifier(recorder)] else {
            return
        }
        recorderErrors[sessionID] = .encodingFailure(details: details)
    }
}
#endif
