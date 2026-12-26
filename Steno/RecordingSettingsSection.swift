import SwiftUI
import StenoKit

struct RecordingSettingsSection: View {
    @Binding var preferences: AppPreferences
    let hotkeyRegistrationMessage: String
    /// Why the saved Paste Last Dictation shortcut isn't working, or empty.
    var pasteLastMessage = ""
    /// False when macOS access is off, so Steno can’t listen for Escape.
    var escapeDiscards = true
    /// The recording in progress has no live words, so captions can't start until the next one.
    var recordsWithoutLiveWords = false
    /// Puts the overlay back where it was at first and at its usual size, at once. Nil while it is there.
    var resetOverlay: (() -> Void)?

    var captionsNote: String? {
        recordsWithoutLiveWords && preferences.recording.showsCaptions ? "Captions start with your next dictation." : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsPageHeader(section: .recording)
            SettingsCard {
                SettingsToggleRow(
                    label: "Hold Option to dictate",
                    help: "Hold Option alone and release to finish. Steno checks for other key presses and clicks to tell shortcuts from dictation. A recording stops after 30 minutes, held or hands-free.",
                    isOn: $preferences.hotkeys.optionPressToTalkEnabled
                )
                .accessibilityIdentifier("settings.recording.option")
                SettingsRow(
                    label: "Hands-free key",
                    help: handsFreeHelp,
                    caution: hotkeyError
                ) {
                    handsFreePicker
                }
                SettingsRow(
                    label: "Paste last dictation",
                    help: "Inserts your last dictation again, wherever you’re typing.",
                    caution: pasteLastMessage.isEmpty ? nil : pasteLastMessage
                ) {
                    Picker("Paste last dictation", selection: $preferences.recording.pasteLastShortcut) {
                        ForEach(PasteLastShortcutChoices.options(
                            handsFreeKeyCode: preferences.hotkeys.handsFreeGlobalKeyCode,
                            saved: preferences.recording.pasteLastShortcut
                        )) { option in
                            Text(option.title).tag(option.value)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                }
            }
            SettingsCard(title: "While recording") {
                SettingsRow(
                    label: "Show your words in",
                    help: "The overlay shows them as you speak. Captions are two large lines at the bottom of the screen. Only the finished dictation is inserted and saved."
                ) {
                    Picker("Show your words in", selection: $preferences.showsWordsIn) {
                        ForEach(WordsPlaceChoice.allCases) { choice in
                            Text(choice.title).tag(choice)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                    .accessibilityIdentifier("settings.recording.words")
                }
                .note(captionsNote)
                .controlBelow()
                if let resetOverlay {
                    SettingsRow(
                        label: "Overlay position and size",
                        help: "The overlay stays where you dragged it, at the size you made it. Reset puts it back at the top center of the display you’re working on, at its usual size."
                    ) {
                        Button("Reset", action: resetOverlay)
                            .settingsButton(.secondary)
                            .accessibilityLabel("Reset overlay position and size")
                            .accessibilityIdentifier("settings.recording.resetOverlay")
                    }
                }
                SettingsRow(
                    label: "After inserting",
                    help: "“Only when it matters” names the app for the first \(DictationResultPresentation.wordsNoticeLimit) insertions. Pastes, copies and problems always show."
                ) {
                    Picker("After inserting", selection: $preferences.afterInserting) {
                        ForEach(AfterInsertingChoice.allCases) { choice in
                            Text(choice.title).tag(choice)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                }
                .controlBelow()
                SettingsToggleRow(
                    label: "Use nearby text for continuation",
                    help: "Reads a little text around the insertion point to match spacing and capitals. Never saved.",
                    isOn: $preferences.dictation.useNearbyTextForContinuation
                )
            }
            SettingsFootnote(text: "Drag the overlay to move it out of the way, or double-click it to put it back. While it shows your words, drag a side edge to make it smaller.")
            SettingsFootnote(text: "Say “lowercase” before a phrase to start it with a small letter. Say “literal lowercase” to keep the word.")
        }
    }

    private var handsFreeHelp: String {
        "Press once to start and again to stop. "
            + (escapeDiscards && hotkeyError == nil ? "Escape discards, with Undo for 5 seconds. " : "")
            + "For F1–F12, use standard function keys in System Settings."
    }

    /// The registration problem as the controller reports it. It describes the saved key and its
    /// real reason, so it does not change with an unsaved choice in the picker.
    private var hotkeyError: String? {
        hotkeyRegistrationMessage.isEmpty ? nil : hotkeyRegistrationMessage
    }

    private var handsFreePicker: some View {
        Picker("Hands-free key", selection: handsFreeKeyBinding) {
            Text("Disabled").tag(nil as UInt16?)
            Section("F1–F12") {
                ForEach(HandsFreeKey.functionKeys.prefix(12), id: \.keyCode) { key in
                    Text(key.name).tag(key.keyCode as UInt16?)
                }
            }
            Section("F13–F20") {
                ForEach(HandsFreeKey.functionKeys.dropFirst(12), id: \.keyCode) { key in
                    Text(key.name).tag(key.keyCode as UInt16?)
                }
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .frame(width: 104)
    }

    private var handsFreeKeyBinding: Binding<UInt16?> {
        Binding(
            get: { HandsFreeKey.pickerKeyCode(for: preferences.hotkeys.handsFreeGlobalKeyCode) },
            set: { preferences.hotkeys.handsFreeGlobalKeyCode = $0 }
        )
    }
}
