#if os(macOS)
import AppKit
import ApplicationServices
import Carbon
import Foundation

/// Preferred tap location for synthetic event posting.
/// Defaults to `.cgAnnotatedSessionEventTap` (avoids traversing other event taps).
/// Set `STENO_SYNTH_EVENT_TAP=hid` in the environment to revert to `.cghidEventTap`.
let stenoSyntheticEventTapLocation: CGEventTapLocation = {
    if ProcessInfo.processInfo.environment["STENO_SYNTH_EVENT_TAP"]?.lowercased() == "hid" {
        return .cghidEventTap
    }
    return .cgAnnotatedSessionEventTap
}()

/// Operating-system boundary shared by the insertion transports. Production
/// uses `live`; tests replace it so no application is activated, no keyboard
/// event is posted, and no real Accessibility element is read.
struct MacInsertionSystem: Sendable {
    var accessibility: any MacAccessibilityClient
    /// Requests activation and reports whether a running application matched.
    var activateApplication: @Sendable (_ bundleIdentifier: String) async -> Bool
    var frontmostApplicationBundleIdentifier: @Sendable () async -> String?
    /// Whether the application is already in front and no window of Steno's has the keyboard.
    var hasKeyboard: @Sendable (_ bundleIdentifier: String) async -> Bool
    var postKeyEvents: @Sendable (_ keyDown: CGEvent, _ keyUp: CGEvent) -> Void
    var pasteKeyCode: @Sendable () async -> CGKeyCode

    static let live = MacInsertionSystem(
        accessibility: SystemMacAccessibilityClient(),
        activateApplication: { bundleIdentifier in
            await MainActor.run {
                guard let app = NSRunningApplication.runningApplications(
                    withBundleIdentifier: bundleIdentifier
                ).first else {
                    return false
                }
                app.activate()
                return true
            }
        },
        frontmostApplicationBundleIdentifier: {
            await MainActor.run {
                NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            }
        },
        hasKeyboard: { bundleIdentifier in
            await MainActor.run {
                NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleIdentifier
                    && NSApp?.keyWindow == nil
            }
        },
        postKeyEvents: { keyDown, keyUp in
            keyDown.post(tap: stenoSyntheticEventTapLocation)
            keyUp.post(tap: stenoSyntheticEventTapLocation)
        },
        pasteKeyCode: {
            // Text Input Sources must be queried on the main thread.
            await MainActor.run { MacPasteKeyCode.currentLayoutKeyCode() }
        }
    )
}

/// Brings the app being dictated into to the front before its text is sent, for typing and pasting.
enum TargetAppActivation {
    enum Outcome {
        case activated
        case appNotRunning
        /// Another app stayed in front: macOS declined to bring the target back.
        case anotherAppInFront
    }

    /// Returns at once when the app already has the keyboard, as it does after most dictations.
    /// Otherwise macOS gets time to finish switching before each check. Throws only when cancelled.
    static func bringForward(
        _ bundleIdentifier: String,
        hasKeyboard: @Sendable (_ bundleIdentifier: String) async -> Bool,
        activate: @Sendable (_ bundleIdentifier: String) async -> Bool,
        frontmost: @Sendable () async -> String?
    ) async throws -> Outcome {
        try Task.checkCancellation()
        let startedAt = InsertionTrace.now()
        if await hasKeyboard(bundleIdentifier) {
            InsertionTrace.note("activate: already in front", since: startedAt)
            return .activated
        }
        for attempt in 0..<3 {
            try Task.checkCancellation()
            guard await activate(bundleIdentifier) else {
                InsertionTrace.note("activate: app not running", since: startedAt)
                return .appNotRunning
            }

            try await Task.sleep(for: .milliseconds(150 + 50 * attempt))

            let inFront = await frontmost()
            if inFront == bundleIdentifier {
                InsertionTrace.note("activate: frontmost after \(attempt + 1) tries", since: startedAt)
                return .activated
            }
            if attempt == 2 {
                InsertionTrace.note(
                    "activate: not frontmost after 3 tries, \(inFront == nil ? "nothing" : "another app") in front",
                    since: startedAt
                )
            }
        }
        return .anotherAppInFront
    }
}

/// Finds the key that produces "v" while Command is held under the current
/// keyboard layout. Key code 9 is "v" only on QWERTY-positioned layouts; on
/// Dvorak it is "k", and Command+K clears a terminal.
enum MacPasteKeyCode {
    static let fallback: CGKeyCode = 9

    static func resolve(characterWithCommand: (CGKeyCode) -> String?) -> CGKeyCode {
        if characterWithCommand(fallback)?.lowercased() == "v" {
            return fallback
        }
        for keyCode in CGKeyCode(0)..<CGKeyCode(128)
        where characterWithCommand(keyCode)?.lowercased() == "v" {
            return keyCode
        }
        return fallback
    }

    @MainActor
    static func currentLayoutKeyCode() -> CGKeyCode {
        guard let layout = CurrentKeyboardLayout() else { return fallback }
        return resolve { layout.characterWithCommand(for: $0) }
    }

    @MainActor
    static func currentLayoutCharacterWithCommand(for keyCode: CGKeyCode) -> String? {
        CurrentKeyboardLayout()?.characterWithCommand(for: keyCode)
    }

    struct CurrentKeyboardLayout {
        private let layoutData: Data

        @MainActor
        init?() {
            guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
                  let property = TISGetInputSourceProperty(
                      source,
                      kTISPropertyUnicodeKeyLayoutData
                  ) else {
                return nil
            }
            layoutData = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        }

        func characterWithCommand(for keyCode: CGKeyCode) -> String? {
            character(for: keyCode, withCommand: true)
        }

        func character(for keyCode: CGKeyCode, withCommand: Bool) -> String? {
            layoutData.withUnsafeBytes { rawBuffer -> String? in
                guard let layout = rawBuffer.bindMemory(to: UCKeyboardLayout.self).baseAddress else {
                    return nil
                }
                var deadKeyState: UInt32 = 0
                var length = 0
                var characters = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(
                    layout,
                    keyCode,
                    UInt16(kUCKeyActionDown),
                    withCommand ? UInt32((cmdKey >> 8) & 0xFF) : 0,
                    UInt32(LMGetKbdType()),
                    OptionBits(kUCKeyTranslateNoDeadKeysBit),
                    &deadKeyState,
                    characters.count,
                    &length,
                    &characters
                )
                guard status == noErr, length > 0 else { return nil }
                return String(utf16CodeUnits: characters, count: length)
            }
        }
    }
}

/// Builds the insertion transports in the user's configured order, with the
/// clipboard transport always available as the last recovery path.
public enum MacInsertionTransportFactory {
    public static func makeTransports(
        orderedMethods: [InsertionMethod],
        clipboard: any ClipboardService
    ) -> [any InsertionTransport] {
        makeTransports(
            orderedMethods: orderedMethods,
            clipboard: clipboard,
            system: .live
        )
    }

    static func makeTransports(
        orderedMethods: [InsertionMethod],
        clipboard: any ClipboardService,
        system: MacInsertionSystem,
        clipboardRestoreDelay: Duration = ClipboardInsertionTransport.defaultRestoreDelay
    ) -> [any InsertionTransport] {
        var transports: [any InsertionTransport] = []
        for method in orderedMethods {
            switch method {
            case .direct:
                transports.append(DirectTypingInsertionTransport(system: system))
            case .accessibility:
                transports.append(AccessibilityInsertionTransport(client: system.accessibility))
            case .clipboardPaste:
                transports.append(makeClipboardTransport(
                    clipboard: clipboard,
                    system: system,
                    restoreDelay: clipboardRestoreDelay
                ))
            case .none:
                continue
            }
        }
        if !transports.contains(where: { $0.method == .clipboardPaste }) {
            transports.append(makeClipboardTransport(
                clipboard: clipboard,
                system: system,
                restoreDelay: clipboardRestoreDelay
            ))
        }
        return transports
    }

    private static func makeClipboardTransport(
        clipboard: any ClipboardService,
        system: MacInsertionSystem,
        restoreDelay: Duration
    ) -> ClipboardInsertionTransport {
        ClipboardInsertionTransport(
            clipboard: clipboard,
            restoreDelay: restoreDelay
        ) { request in
            await MacPasteHelper.activateAndPaste(
                target: request.target,
                editorTarget: request.editorTarget,
                commitPermit: request.commitPermit,
                system: system,
                insertionGuard: request.insertionGuard,
                clipboardStillHoldsText: request.clipboardStillHoldsText
            )
        }
    }
}

public enum MacInsertionError: Error, LocalizedError {
    case eventSourceUnavailable
    case accessibilityPermissionMissing
    case focusedElementUnavailable
    case unsupportedFocusedElement
    case attributeUpdateFailed
    case exactTargetUnavailable(EditorTargetUnavailableReason)
    case attributeUpdateIndeterminate
    /// The target check refused before any side effect. The service copies
    /// the final text and does not try another transport.
    case insertionRefused(EditorTargetUnavailableReason)

    public var errorDescription: String? {
        switch self {
        case .eventSourceUnavailable:
            return "Unable to access event source for direct typing insertion"
        case .accessibilityPermissionMissing:
            return "Accessibility permission is required for this insertion mode"
        case .focusedElementUnavailable:
            return "No focused text element was found"
        case .unsupportedFocusedElement:
            return "Focused element does not support AX text insertion"
        case .attributeUpdateFailed:
            return "Failed to update focused element text"
        case .exactTargetUnavailable(let reason):
            return "Exact editor target is unavailable: \(reason.rawValue)"
        case .attributeUpdateIndeterminate:
            return "The editor did not confirm whether the insertion completed"
        case .insertionRefused(let reason):
            return InsertionTargetGuard.refusalMessage(for: reason)
        }
    }
}

public struct DirectTypingInsertionTransport: InsertionTransport {
    public let method: InsertionMethod = .direct
    private let isProcessTrusted: @Sendable () -> Bool
    private let preparedEventPoster: @Sendable (
        _ keyDown: CGEvent,
        _ keyUp: CGEvent,
        _ chunk: String,
        _ chunkIndex: Int
    ) -> Void
    private let interChunkPause: @Sendable () -> Void
    private let activateApplication: @Sendable (_ bundleIdentifier: String) async -> Bool
    private let frontmostApplicationBundleIdentifier: @Sendable () async -> String?
    private let hasKeyboard: @Sendable (_ bundleIdentifier: String) async -> Bool

    public init() {
        self.init(system: .live, interChunkPause: { usleep(10_000) })
    }

    init(
        system: MacInsertionSystem,
        interChunkPause: @escaping @Sendable () -> Void = {}
    ) {
        let accessibility = system.accessibility
        let postKeyEvents = system.postKeyEvents
        isProcessTrusted = { accessibility.isProcessTrusted() }
        preparedEventPoster = { keyDown, keyUp, _, _ in
            postKeyEvents(keyDown, keyUp)
        }
        self.interChunkPause = interChunkPause
        activateApplication = system.activateApplication
        frontmostApplicationBundleIdentifier = system.frontmostApplicationBundleIdentifier
        hasKeyboard = system.hasKeyboard
    }

    init(
        isProcessTrusted: @escaping @Sendable () -> Bool,
        preparedEventPoster: @escaping @Sendable (
            _ keyDown: CGEvent,
            _ keyUp: CGEvent,
            _ chunk: String,
            _ chunkIndex: Int
        ) -> Void,
        interChunkPause: @escaping @Sendable () -> Void = {},
        activateApplication: @escaping @Sendable (_ bundleIdentifier: String) async -> Bool
            = MacInsertionSystem.live.activateApplication,
        frontmostApplicationBundleIdentifier: @escaping @Sendable () async -> String?
            = MacInsertionSystem.live.frontmostApplicationBundleIdentifier,
        hasKeyboard: @escaping @Sendable (_ bundleIdentifier: String) async -> Bool = { _ in false }
    ) {
        self.isProcessTrusted = isProcessTrusted
        self.preparedEventPoster = preparedEventPoster
        self.interChunkPause = interChunkPause
        self.activateApplication = activateApplication
        self.frontmostApplicationBundleIdentifier = frontmostApplicationBundleIdentifier
        self.hasKeyboard = hasKeyboard
    }

    public func insert(text: String, target: AppContext) async throws {
        try await insert(
            text: text,
            target: target,
            insertionGuard: nil,
            commitAuthorization: nil,
            commitLease: nil
        )
    }

    func insert(
        text: String,
        target: AppContext,
        insertionGuard: InsertionTargetGuard?,
        commitAuthorization: InsertionCommitAuthorization?,
        commitLease: InsertionCommitLease?
    ) async throws {
        try Task.checkCancellation()
        guard !text.isEmpty else { return }
        guard isProcessTrusted() else {
            throw MacInsertionError.accessibilityPermissionMissing
        }

        try await activateTargetApp(target)
        try Task.checkCancellation()
        if let insertionGuard, case .refuse(let reason) = insertionGuard.evaluate(for: target) {
            throw MacInsertionError.insertionRefused(reason)
        }

        try await typeUnicode(
            text,
            editorTarget: nil,
            commitAuthorization: commitAuthorization,
            commitLease: commitLease
        )
    }

    /// Inserts only while the exact editor captured at session start is still
    /// focused. Target drift fails before the first synthetic key event.
    public func insert(
        text: String,
        target: AppContext,
        editorTarget: EditorTargetHandle
    ) async throws {
        try await insert(
            text: text,
            target: target,
            editorTarget: editorTarget,
            commitAuthorization: nil,
            commitLease: nil
        )
    }

    func insert(
        text: String,
        target: AppContext,
        editorTarget: EditorTargetHandle,
        commitAuthorization: InsertionCommitAuthorization?,
        commitLease: InsertionCommitLease?
    ) async throws {
        try Task.checkCancellation()
        guard !text.isEmpty else { return }
        guard isProcessTrusted() else {
            throw MacInsertionError.accessibilityPermissionMissing
        }

        _ = target
        try await typeUnicode(
            text,
            editorTarget: editorTarget,
            commitAuthorization: commitAuthorization,
            commitLease: commitLease
        )
    }

    /// Typing posts events to whichever app is frontmost, so this refuses
    /// before any event when the target can't be brought back. The service
    /// then falls through to transports that verify the target themselves.
    private func activateTargetApp(_ target: AppContext) async throws {
        guard target.bundleIdentifier != "unknown" else { return }

        switch try await TargetAppActivation.bringForward(
            target.bundleIdentifier, hasKeyboard: hasKeyboard,
            activate: activateApplication, frontmost: frontmostApplicationBundleIdentifier
        ) {
        case .activated:
            try Task.checkCancellation()
        case .appNotRunning:
            throw MacInsertionError.exactTargetUnavailable(.applicationUnavailable)
        case .anotherAppInFront:
            throw MacInsertionError.exactTargetUnavailable(.applicationNotFrontmost)
        }
    }

    private func typeUnicode(
        _ text: String,
        editorTarget: EditorTargetHandle?,
        commitAuthorization: InsertionCommitAuthorization?,
        commitLease: InsertionCommitLease?
    ) async throws {
        try Task.checkCancellation()
        let codeUnitChunks = Self.boundedUTF16Chunks(text, maximumCodeUnits: 20)
        guard !codeUnitChunks.isEmpty else { return }

        // Spawning this detached operation is the insertion commit point. It
        // prebuilds every event before posting the first one, then completes all
        // chunks even if the parent task is cancelled mid-insertion.
        let preparedEventPoster = self.preparedEventPoster
        let interChunkPause = self.interChunkPause
        let typingStartedAt = InsertionTrace.now()
        defer { InsertionTrace.note("typing \(codeUnitChunks.count) chunks", since: typingStartedAt) }
        try await Task.detached(priority: .userInitiated) {
            guard let source = CGEventSource(stateID: .privateState) else {
                throw MacInsertionError.eventSourceUnavailable
            }

            var events: [(keyDown: CGEvent, keyUp: CGEvent, chunk: String)] = []
            for chunk in codeUnitChunks {
                guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                      let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
                    throw MacInsertionError.eventSourceUnavailable
                }

                // Some frameworks ignore event Unicode payloads and derive text from keycode/state.
                // InsertionService keeps accessibility and clipboard transports as fallbacks.
                keyDown.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                keyUp.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                events.append((
                    keyDown: keyDown,
                    keyUp: keyUp,
                    chunk: String(decoding: chunk, as: UTF16.self)
                ))
            }

            var hasPostedEvent = false
            if let editorTarget,
               case .failure(let reason) = await editorTarget.prepareForDirectInsertion() {
                throw MacInsertionError.exactTargetUnavailable(reason)
            }
            for (index, event) in events.enumerated() {
                let mayProceed = if let commitAuthorization {
                    if hasPostedEvent, let commitLease {
                        commitAuthorization.ownerMayContinue(commitLease)
                    } else {
                        commitAuthorization.canStartNewCommit
                    }
                } else {
                    true
                }
                guard mayProceed else {
                    if hasPostedEvent {
                        throw MacInsertionError.attributeUpdateIndeterminate
                    }
                    throw CancellationError()
                }
                if let editorTarget, case .failure(let reason) = await editorTarget.revalidate() {
                    if hasPostedEvent {
                        throw MacInsertionError.attributeUpdateIndeterminate
                    }
                    throw MacInsertionError.exactTargetUnavailable(reason)
                }
                let stillMayProceed = if let commitAuthorization {
                    if hasPostedEvent, let commitLease {
                        commitAuthorization.ownerMayContinue(commitLease)
                    } else {
                        commitAuthorization.canStartNewCommit
                    }
                } else {
                    true
                }
                guard stillMayProceed else {
                    if hasPostedEvent {
                        throw MacInsertionError.attributeUpdateIndeterminate
                    }
                    throw CancellationError()
                }

                if !hasPostedEvent, let commitAuthorization {
                    guard let commitLease else { throw CancellationError() }
                    let committed: Void? = commitAuthorization.commitIfAuthorized(lease: commitLease) {
                        preparedEventPoster(event.keyDown, event.keyUp, event.chunk, index)
                    }
                    guard committed != nil else { throw CancellationError() }
                    commitAuthorization.seal(commitLease)
                } else {
                    preparedEventPoster(event.keyDown, event.keyUp, event.chunk, index)
                }
                hasPostedEvent = true
                if let editorTarget {
                    interChunkPause()
                    if case .failure = await editorTarget.verifyAndAdvanceAfterDirectInsertion(event.chunk) {
                        throw MacInsertionError.attributeUpdateIndeterminate
                    }
                } else if index + 1 < events.count {
                    interChunkPause()
                }
            }
        }.value
    }

    /// Keeps ordinary grapheme clusters intact. A pathological grapheme larger
    /// than the event payload limit falls back to scalar boundaries, which
    /// still guarantees valid UTF-16 without an unpaired surrogate.
    private static func boundedUTF16Chunks(
        _ text: String,
        maximumCodeUnits: Int
    ) -> [[UInt16]] {
        precondition(maximumCodeUnits >= 2)
        var chunks: [[UInt16]] = []
        var current: [UInt16] = []

        func flush() {
            guard !current.isEmpty else { return }
            chunks.append(current)
            current.removeAll(keepingCapacity: true)
        }

        for character in text {
            let characterUnits = Array(String(character).utf16)
            if characterUnits.count <= maximumCodeUnits {
                if current.count + characterUnits.count > maximumCodeUnits {
                    flush()
                }
                current.append(contentsOf: characterUnits)
                continue
            }

            flush()
            for scalar in character.unicodeScalars {
                let scalarUnits = Array(String(scalar).utf16)
                if current.count + scalarUnits.count > maximumCodeUnits {
                    flush()
                }
                current.append(contentsOf: scalarUnits)
            }
        }
        flush()
        return chunks
    }
}

public struct AccessibilityInsertionTransport: InsertionTransport {
    public let method: InsertionMethod = .accessibility

    private let client: any MacAccessibilityClient

    public init() {
        client = SystemMacAccessibilityClient()
    }

    init(client: any MacAccessibilityClient) {
        self.client = client
    }

    public func insert(text: String, target: AppContext) async throws {
        try await insert(
            text: text,
            target: target,
            insertionGuard: nil,
            commitAuthorization: nil,
            commitLease: nil
        )
    }

    func insert(
        text: String,
        target: AppContext,
        insertionGuard: InsertionTargetGuard?,
        commitAuthorization: InsertionCommitAuthorization?,
        commitLease: InsertionCommitLease?
    ) async throws {
        try Task.checkCancellation()
        guard client.isProcessTrusted() else {
            throw MacInsertionError.accessibilityPermissionMissing
        }
        if let insertionGuard, case .refuse(let reason) = insertionGuard.evaluate(for: target) {
            throw MacInsertionError.insertionRefused(reason)
        }
        let captureStartedAt = InsertionTrace.now()
        let capture = EditorTargetHandle.capture(target: target, client: client)
        InsertionTrace.note(
            "focused field \(InsertionTrace.describe(capture.map { _ in }))",
            since: captureStartedAt
        )
        switch capture {
        case .success(let editorTarget):
            try await insert(
                text: text,
                target: target,
                editorTarget: editorTarget,
                commitAuthorization: commitAuthorization,
                commitLease: commitLease
            )
        case .failure(let reason):
            throw MacInsertionError.exactTargetUnavailable(reason)
        }
    }

    /// Replaces only the selected text of the exact captured element. This path
    /// never reads or rewrites the element's complete AXValue.
    public func insert(
        text: String,
        target: AppContext,
        editorTarget: EditorTargetHandle
    ) async throws {
        try await insert(
            text: text,
            target: target,
            editorTarget: editorTarget,
            commitAuthorization: nil,
            commitLease: nil
        )
    }

    func insert(
        text: String,
        target: AppContext,
        editorTarget: EditorTargetHandle,
        commitAuthorization: InsertionCommitAuthorization?,
        commitLease: InsertionCommitLease?
    ) async throws {
        _ = target
        try Task.checkCancellation()
        guard !text.isEmpty else { return }
        let writeStartedAt = InsertionTrace.now()
        let write = try await editorTarget.replaceSelectedText(
            with: text,
            commitAuthorization: commitAuthorization,
            commitLease: commitLease
        )
        InsertionTrace.note("selected text write " + {
            switch write {
            case .inserted: "inserted"
            case .rejected(let reason): "rejected \(reason.rawValue)"
            case .indeterminate: "indeterminate"
            }
        }(), since: writeStartedAt)
        switch write {
        case .inserted:
            return
        case .rejected(let reason):
            throw MacInsertionError.exactTargetUnavailable(reason)
        case .indeterminate:
            throw MacInsertionError.attributeUpdateIndeterminate
        }
    }
}

public enum MacPasteHelper {
    private enum ActivationResult {
        case activated
        case appNotFound
        case anotherAppInFront
        case cancelled
        case unknownTarget
    }

    public static func activateAndPaste(
        target: AppContext,
        commitPermit: InsertionCommitPermit?
    ) async -> AutoPasteOutcome {
        await activateAndPaste(
            target: target,
            editorTarget: nil,
            commitPermit: commitPermit,
            system: .live
        )
    }

    /// Pastes only after exact target revalidation. A changed field returns a
    /// skipped outcome before Command-V is posted.
    public static func activateAndPaste(
        target: AppContext,
        editorTarget: EditorTargetHandle,
        commitPermit: InsertionCommitPermit?
    ) async -> AutoPasteOutcome {
        await activateAndPaste(
            target: target,
            editorTarget: Optional(editorTarget),
            commitPermit: commitPermit,
            system: .live
        )
    }

    static func activateAndPaste(
        target: AppContext,
        editorTarget: EditorTargetHandle?,
        commitPermit: InsertionCommitPermit?,
        system: MacInsertionSystem,
        insertionGuard: InsertionTargetGuard? = nil,
        clipboardStillHoldsText: @Sendable () -> Bool = { true }
    ) async -> AutoPasteOutcome {
        guard !Task.isCancelled else {
            return .skipped(reason: "Auto-paste canceled.")
        }
        guard system.accessibility.isProcessTrusted() else {
            return .skipped(reason: "Accessibility permission is required for auto-paste.", cause: .accessibilityOff)
        }

        if editorTarget == nil {
            let activationResult = await activateTargetApp(target, system: system)
            switch activationResult {
            case .activated, .unknownTarget:
                break
            case .appNotFound:
                return .skipped(reason: "Target app was not found for auto-paste reactivation.", cause: .appChanged)
            case .anotherAppInFront:
                return .skipped(reason: ClipboardInsertionTransport.anotherAppInFrontReason, cause: .appChanged)
            case .cancelled:
                return .skipped(reason: "Auto-paste canceled.")
            }
            if let insertionGuard, case .refuse(let reason) = insertionGuard.evaluate(for: target) {
                return .skipped(
                    reason: InsertionTargetGuard.refusalMessage(for: reason),
                    cause: InsertionCopyReason(reason),
                    copiedConcealed: reason == .secureOrProtectedElement
                )
            }
        } else if let editorTarget, case .failure(let reason) = await revalidate(editorTarget) {
            return .skipped(
                reason: exactTargetSkipReason(reason),
                cause: InsertionCopyReason(reason),
                copiedConcealed: reason == .secureOrProtectedElement
            )
        }

        let pasteKeyCode = await system.pasteKeyCode()
        let pasteStartedAt = InsertionTrace.now()
        for attempt in 0..<2 {
            guard !Task.isCancelled else {
                return .skipped(reason: "Auto-paste canceled.")
            }
            if let editorTarget, case .failure(let reason) = await revalidate(editorTarget) {
                return .skipped(
                    reason: exactTargetSkipReason(reason),
                    cause: InsertionCopyReason(reason),
                    copiedConcealed: reason == .secureOrProtectedElement
                )
            }
            // Another app may have written to the clipboard since Steno's
            // write. Pasting now would insert its content instead.
            guard clipboardStillHoldsText() else {
                return .skipped(reason: ClipboardInsertionTransport.clipboardChangedReason, cause: .clipboardChanged)
            }
            if simulateCommandV(
                keyCode: pasteKeyCode,
                commitPermit: commitPermit,
                postKeyEvents: system.postKeyEvents
            ) {
                InsertionTrace.note("Command-V sent on try \(attempt + 1)", since: pasteStartedAt)
                return .attempted
            }
            if commitPermit?.cancellationRequested == true {
                return .skipped(reason: "Auto-paste canceled.")
            }

            let delay = UInt64(60_000_000 * UInt64(attempt + 1))
            do {
                try await Task.sleep(nanoseconds: delay)
            } catch {
                return .skipped(reason: "Auto-paste canceled.")
            }
        }

        return .skipped(reason: "Unable to synthesize Cmd+V for auto-paste.")
    }

    private static func revalidate(
        _ editorTarget: EditorTargetHandle
    ) async -> Result<Void, EditorTargetUnavailableReason> {
        let startedAt = InsertionTrace.now()
        let result = await editorTarget.revalidate()
        InsertionTrace.note("revalidate \(InsertionTrace.describe(result))", since: startedAt)
        return result
    }

    private static func exactTargetSkipReason(_ reason: EditorTargetUnavailableReason) -> String {
        reason == .timedOut
            ? ClipboardInsertionTransport.exactTargetSkipReason(reason)
            : "Exact editor target is unavailable: \(reason.rawValue)."
    }

    private static func activateTargetApp(
        _ target: AppContext,
        system: MacInsertionSystem
    ) async -> ActivationResult {
        guard target.bundleIdentifier != "unknown" else {
            return .unknownTarget
        }

        do {
            switch try await TargetAppActivation.bringForward(
                target.bundleIdentifier, hasKeyboard: system.hasKeyboard,
                activate: system.activateApplication, frontmost: system.frontmostApplicationBundleIdentifier
            ) {
            case .activated: return .activated
            case .appNotRunning: return .appNotFound
            case .anotherAppInFront: return .anotherAppInFront
            }
        } catch {
            return .cancelled
        }
    }

    @MainActor
    public static func simulateCommandV() -> Bool {
        simulateCommandV(
            keyCode: MacPasteKeyCode.currentLayoutKeyCode(),
            commitPermit: nil,
            postKeyEvents: MacInsertionSystem.live.postKeyEvents
        )
    }

    private static func simulateCommandV(
        keyCode: CGKeyCode,
        commitPermit: InsertionCommitPermit?,
        postKeyEvents: @Sendable (_ keyDown: CGEvent, _ keyUp: CGEvent) -> Void
    ) -> Bool {
        guard !Task.isCancelled else { return false }
        guard let source = CGEventSource(stateID: .privateState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else { return false }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        guard !Task.isCancelled else { return false }
        let postEvents = {
            postKeyEvents(keyDown, keyUp)
            return true
        }
        return performCommandVPasteIfAuthorized(
            commitPermit: commitPermit,
            postEvents
        )
    }

    /// Shared by the production Command-V path and deterministic authorization
    /// tests so revocation is exercised at the actual synchronous boundary.
    static func performCommandVPasteIfAuthorized(
        commitPermit: InsertionCommitPermit?,
        _ postEvents: () -> Bool
    ) -> Bool {
        guard let commitPermit else { return postEvents() }
        return commitPermit.performIfAuthorized(postEvents) ?? false
    }
}
#endif
