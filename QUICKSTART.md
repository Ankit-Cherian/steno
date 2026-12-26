# Steno Quickstart

Build and run the current source on an Apple silicon Mac. For the published app, use the [README](README.md) and the [guide](docs/guide.md). For a specific release, use the guide at that version's tag.

## Prerequisites

- Xcode with Swift 6.2 or later and its command-line tools; CI uses Xcode 26.3
- XcodeGen
- CMake
- an Apple silicon Mac running a macOS version supported by your Xcode installation
- the `small.en` Whisper model and Silero VAD model downloaded in step 1
- a local Apple Developer Team for an Xcode-run build

The app's deployment target is macOS 13 or later. Building requires the newer host OS supported by the selected Xcode version.

Public distribution requires Developer ID signing and notarization, which are not part of this setup.

## 1) Clone and build local transcription dependencies

Clone the repository, then select the source branch or tag you intend to build. If you already have that checkout, start with the dependency setup below.

```bash
git clone https://github.com/Ankit-Cherian/steno.git
cd steno
```

From the selected source checkout:

```bash
git clone https://github.com/ggml-org/whisper.cpp vendor/whisper.cpp
cd vendor/whisper.cpp
git checkout 764482c3175d9c3bc6089c1ec84df7d1b9537d83
cd ../..
scripts/build-whisper-runtime-helper.sh
cd vendor/whisper.cpp
./models/download-ggml-model.sh small.en
cd models
./download-vad-model.sh silero-v6.2.0
cd ../../..
```

Expected result:

- `vendor/whisper.cpp/build-steno/bin/whisper-cli` exists
- `vendor/whisper.cpp/build-steno/bin/steno-whisper-runtime` exists
- `ggml-small.en.bin` exists under `vendor/whisper.cpp/models/`
- `ggml-silero-v6.2.0.bin` exists under `vendor/whisper.cpp/models/`

The helper build verifies the pinned `whisper.cpp` revision, creates arm64 binaries under `vendor/whisper.cpp/build-steno/`, and targets macOS 13. It does not build the Whisper server, RPC backend, or a network-enabled runtime.

Start with `small.en`: the source app uses it for default paths and local runtime discovery. Medium and Large V3 Turbo are optional downloads in Settings › Speech Model. You can also download them with `./models/download-ggml-model.sh medium.en` or `./models/download-ggml-model.sh large-v3-turbo` from `vendor/whisper.cpp`.

Steno recognizes these model names. Use the advanced path settings for `base.en`:

- `base.en`
- `small.en`
- `medium.en`
- `large-v3-turbo`

Model recommendations:

| Detected Apple silicon tier | Unified memory | Recommended default |
|---|---:|---|
| Base M1 / M2 / M3 | 8GB-16GB | `small.en` |
| Base M4 / M5 | 16GB | `small.en` |
| Base M2 / M3 | 24GB | `medium.en` |
| Base M4 / M5 | 24GB-32GB | `medium.en` |
| M1 / M2 / M3 Pro | 16GB-31GB | `medium.en` |
| M4 / M5 Pro | 24GB-31GB | `medium.en` |
| Pro / Max chips | 32GB-128GB | `large-v3-turbo` |
| M1 / M2 / M3 Ultra | 64GB and up | `large-v3-turbo` |

These are starting points. Speed depends on your Mac and the model. The compatibility matrix and the release-eval results record which combinations have been tested.

## 2) Generate the Xcode project

```bash
xcodegen generate
```

This generates `Steno.xcodeproj` from `project.yml`.

## 3) Run in Xcode

1. Open `Steno.xcodeproj`.
2. Set your Apple Developer Team in Signing & Capabilities.
3. Run scheme `Steno` (`Cmd+R`).
4. Grant permissions when prompted:
   - Microphone
   - Accessibility
   - Input Monitoring

   Steno rechecks access when you switch back. Hold Option detects other key presses and clicks to distinguish dictation from a shortcut. Hands-free and Paste Last Dictation match key codes. During a hands-free recording, Steno also watches for Escape, which discards it. The shortcuts don't read what you type.

If the source runtime is not detected, open Settings › Speech Model and expand **Advanced**. Set **whisper-cli path**, **Model path** and **Voice detection model path** to the absolute paths of `vendor/whisper.cpp/build-steno/bin/whisper-cli`, `vendor/whisper.cpp/models/ggml-small.en.bin`, and `vendor/whisper.cpp/models/ggml-silero-v6.2.0.bin` inside your checkout, then choose **Save Changes**.

## 4) Use the app

Hold Option in a text field, speak and release. The [guide](docs/guide.md) covers everything else: dictating, the overlay, History, Settings and what each result means.

The first dictation loads the selected model. Steno keeps it loaded for later recordings and reloads it when the model, the model file, the voice-activity detection (VAD) configuration or the thread count changes. Saving other settings keeps the loaded model.

The speech helper communicates through inherited process pipes, with no HTTP server or network listener. Recoverable helper failures can fall back to the local `whisper-cli` engine. Cancellation, stale responses, and VAD integrity failures stop without that retry.

## 5) Automated checks

Run `scripts/check.sh` before you open a pull request. It regenerates `Steno.xcodeproj` with the pinned XcodeGen, runs the StenoKit package tests, builds the app, and runs the hosted tests. It fails if a test helper process is still running at the end. Add `--clean` to discard the package build and derived data first. CI runs the same checks in its own jobs, which the [CI guide](docs/ci-cd.md) explains.

You can also run the steps yourself. These checks do not require a signed app, microphone session, or media player:

```bash
swift test --package-path StenoKit
xcodegen generate
xcodebuild test -project Steno.xcodeproj -scheme Steno -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO
xcodebuild build -project Steno.xcodeproj -scheme Steno -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO
```

The app uses SwiftUI and AppKit. [StenoKit](StenoKit/README.md) contains the core services and benchmark tools. The [1.1 design record](docs/design/1.1-design-record.md) explains the windows, and the [1.2 design record](docs/design/1.2-overlay-and-colors.md) explains the overlay, captions and colors.

### Draw the README pictures again

After a change to a screen that the README or the guide shows, run:

```bash
scripts/draw-page-pictures.sh
```

It builds the app, draws every picture from the app's own views with made-up sample data, and writes them to `assets/1.2`. It needs Xcode and XcodeGen, but not the speech runtime or models. Look at each picture before you commit it.

## 6) Check a release build

Check these in the exact build you plan to release:

- Hold `Option` to start dictation immediately, then release to transcribe. Confirm the overlay appears just below the menu bar. On a MacBook with a notch, hide the menu bar and confirm the overlay stays clear of the camera.
- Trigger hands-free mode using the configured function key (default `F18`), and confirm that choosing Disabled in Settings › Recording turns the key off without an error.
- Start a hands-free recording from the key, from Today and from the menu bar panel. Press Escape in another app each time, and confirm the recording is discarded and the app doesn't react. Then confirm Escape works as usual in that app, and while you hold Option.
- Type Option shortcuts such as Option+Arrow and Option+Delete in a text editor, and confirm none starts a recording.
- Confirm Today, History and Insights load correctly from the toolbar and with Cmd+1 to Cmd+3, including the Insights empty, loading, error, and populated states.
- On Today, click the Dictate area, dictate, and confirm the words are copied when you stop. Confirm Space starts a dictation only when the Dictate area has keyboard focus.
- Point along the line on Today and confirm each bar shows its whole dictation. Click a bar and confirm it opens in the list and no recording starts. Press Tab to reach the line, then use the arrow keys, Return and Escape.
- In Settings › Recording, set Show your words in to Overlay and verify that live words flow in the overlay. Set it to Neither and confirm the overlay stays compact.
- Set it to Captions and confirm two lines of words appear above the Dock, that clicks pass through them, and that the overlay stays compact. Set it to Both and confirm the words are in both places.
- Start a hands-free recording and drag the overlay near each corner. Confirm it stays under the pointer, stops at the edges, clears the Dock, and that the recording goes on. In the lower half, confirm words grow it upward. Confirm Stop, × and Back to live still work, clicks beside it reach the app below, and the next dictation starts in the same place. Double-click it and confirm it returns to the top center.
- With a second display, drag the overlay across and back in one drag. Confirm it is always whole on one of them, and that the next dictation starts on the display where you left it. Unplug that display and confirm the overlay moves to the one you're working on, then comes back when you reconnect it.
- With live words showing, drag each side edge in and out. Confirm the other edge stays still, the text keeps its size, the newest words stay in view, and the overlay folds past the narrowest. Point at it and use the button above it twice, and confirm Stop and × don't move. Confirm the next dictation has the same size.
- Move and shrink the overlay, then choose Reset under Overlay position and size in Settings › Recording. Confirm the place, the display and the size all go back, and that the row disappears.
- With VoiceOver, confirm the overlay's actions move it to the top, to the bottom and back, and change its size.
- Choose each color in Settings › Appearance and confirm the open windows, the menu bar panel and the overlay change.
- Dictate into a standard editor and a terminal. Read back the actual field contents. Check for one copy of the text, the correct History status and a reason for any copy-only result. Switch focus during transcription and copy a different item during paste. Check that a changed field gets no text and the new clipboard item survives.
- Discard a short hands-free recording with Escape, choose Undo within 5 seconds, and confirm it is transcribed and inserted once. Do the same with × on an Option recording longer than 30 seconds. Discard a short Option recording and confirm no Undo is offered.
- When Steno can't turn a recording into text, confirm Try Again is on the overlay, in the window and in the menu bar panel. Confirm a second try from the window or the panel copies the text and saves it in History, and that Steno asks before quitting while it keeps a recording.
- Record for 30 minutes. Confirm the overlay counts down the last minute, and that the recording stops by itself and is transcribed.
- Close the lid or put the Mac to sleep during a dictation. Confirm the words are in History as not inserted, and that nothing is typed after waking.
- Open a second copy of Steno and confirm it says Steno is already open, shows the first one and closes.
- Open the menu bar panel and use its copy button and Paste Last Dictation. Choose a Paste Last Dictation shortcut in Settings › Recording and use it from another app.
- In Settings › Microphone, choose a microphone, run Test Microphone, dictate with it, then unplug it and confirm Steno uses the system input.
- Verify nearby-text continuation at sentence and mid-sentence boundaries, plus `lowercase <payload>` and `literal lowercase <text>`.
- Dictate while a supported player is playing, and confirm Steno pauses and resumes only that app. Repeat with media that is already paused, and when it isn't clear which app is playing.
- Open Settings › Speech Model and confirm:
  - the line describing this Mac is present
  - the model in use is marked In use
  - the Recommended for this Mac badge makes sense for your machine
- Open History and confirm dictations, timestamps, search, filters, Copy and How it was written look correct. Fix a word in a dictation with both Just this dictation and This and future dictations, use Undo, and confirm the app the text went into is unchanged.
- Move between Settings pages and leave and return with an unsaved draft; verify Save Changes, Discard, and external-update conflict handling.
- Check short and long dictations, opening words, silence, Stop, Discard, Cancel while transcribing, and a fresh recording immediately after completion.
- Check keyboard navigation and focus rings, VoiceOver labels, larger system text sizes, Reduce Motion, Reduce Transparency, Increase Contrast, sleep and wake, an installed app bundle, and a macOS 13 machine.

Record each result and the tested build in [the 1.2 checklist](docs/release/1.2-checklist.md). You have to use the app for these. Automated tests and one good dictation can't cover them all. For distribution signing and notarization, follow [direct distribution](docs/release/direct-distribution.md).

## If something fails

- `xcodegen: command not found`

  ```bash
  brew install xcodegen
  ```

- `cmake: command not found`

  ```bash
  brew install cmake
  ```

- `whisper-cli` or `steno-whisper-runtime` missing after build

  Re-run `scripts/build-whisper-runtime-helper.sh` from the Steno repository root. The script verifies the audited whisper.cpp revision and produces the Apple-silicon runtime targeting macOS 13 under `vendor/whisper.cpp/build-steno`. It applies the [reviewed native corrections](scripts/ci/patches/README.md) to an isolated source copy. If an older CMake cache points to different sources, choose a fresh directory with `STENO_WHISPER_BUILD_DIR="$PWD/build/runtime-1.0" scripts/build-whisper-runtime-helper.sh`; the builder preserves the previous output.

- Hotkeys not responding

  Check Input Monitoring in System Settings. Switch back to Steno and choose **Check Again** in Settings › Permissions to retry shortcut registration. If Hold Option works but F18 doesn't, check the key selected in Settings › Recording and try a different one. A registered key can still be intercepted or remapped before it reaches Steno.

- The engine status looks wrong for your hardware

  Reopen Settings › Speech Model after model downloads finish. Custom or quantized models may not have a matching hardware recommendation.

- You want to run the benchmarks or the release checks, not only a local build

  Follow [the release-eval guide](docs/release/release-eval.md) and [the 1.2 checklist](docs/release/1.2-checklist.md).
