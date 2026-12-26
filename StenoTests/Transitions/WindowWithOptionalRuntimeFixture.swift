import AppKit
import Foundation
import Testing
@testable import Steno
@testable import StenoKit

/// Real window controls with temporary History, an offscreen overlay and no system clipboard.
@MainActor
struct WindowDictation {
    let controller: DictationController
    let hotkey: TransitionHotkey
    let history: HistoryStore
    let clipboard: MemoryClipboardService
    let overlay: WaveformOverlayPresenter
    let directory: URL
}

/// The scripted coordinator and the window must use the same History.
@MainActor
struct WindowTestHistory {
    let directory: URL
    let store: HistoryStore

    init() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("StenoWindowDictation-\(UUID().uuidString)")
        store = HistoryStore(storageURL: directory.appendingPathComponent("history.json"))
    }

    func withWindow(
        coordinator: (any DictationSessionCoordinating)?,
        entries: [TranscriptEntry] = [],
        _ test: (WindowDictation) async throws -> Void
    ) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer {
            do { try FileManager.default.removeItem(at: directory) }
            catch { Issue.record("Failed to remove temporary History: \(error)") }
        }
        for entry in entries.reversed() { try await store.append(entry: entry) }
        let clipboard = MemoryClipboardService()
        let overlay = WaveformOverlayPresenter(observeAccessibilityChanges: false)
        overlay.hostedEvidencePrepareOffscreen()
        let hotkey = TransitionHotkey()
        let permissions = PermissionStatusSnapshot(microphone: .granted, accessibility: .granted, inputMonitoring: .granted)
        let controller = makeTestDictationController(
            hotkey: hotkey, overlay: overlay, coordinator: coordinator, historyStore: store,
            testDirectory: directory, clipboardService: clipboard,
            permissionStatusReader: { permissions })
        controller.microphoneAccessProvider = { permissions.microphone }
        controller.microphonePermissionStatus = permissions.microphone
        controller.accessibilityPermissionStatus = permissions.accessibility
        controller.inputMonitoringPermissionStatus = permissions.inputMonitoring
        await controller.refreshHistory()
        let window = WindowDictation(controller: controller, hotkey: hotkey, history: store,
                                     clipboard: clipboard, overlay: overlay, directory: directory)
        do {
            try await test(window)
        } catch {
            await controller.teardownAndWait()
            throw error
        }
        await controller.teardownAndWait()
    }
}
