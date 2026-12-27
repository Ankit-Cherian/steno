# Contributing to Steno

For local app setup, start with [QUICKSTART.md](QUICKSTART.md). This guide covers changes to the 1.2 source. Use the documentation for the branch or tag you are working on.

The [guide to the checks](docs/ci-cd.md) explains what runs where, and how a release is made. The settings on GitHub that enforce it are in [GitHub setup](docs/maintainers/github-setup.md). Release requirements are in [the 1.2 checklist](docs/release/1.2-checklist.md).

## Before You Start

- Pull requests target `main`.
- Bug fixes are welcome as pull requests. For a new feature, open an issue first so the design can be agreed before you write code.
- Steno has one maintainer, so replies can take a while.
- By contributing, you agree that your contribution is licensed under the repository's [MIT license](LICENSE).

## Prerequisites

- an Apple silicon Mac
- a macOS version supported by your Xcode installation; the app's deployment target is macOS 13.0+
- Xcode with Swift 6.2 or later; CI uses Xcode 26.3. With a newer one, also install Apple's Command Line Tools for Xcode 26.3, so that `scripts/check.sh` can compile with both
- XcodeGen (`brew install xcodegen`)
- CMake (`brew install cmake`)
- Python 3, for `scripts/check.sh` and the benchmark scripts
- the local `whisper.cpp` runtime, the `small.en` Whisper model and the Silero VAD model, set up as described in QUICKSTART

## First-Time Setup

1. Clone the repository, then select the branch or tag you intend to contribute to:

   ```bash
   git clone https://github.com/Ankit-Cherian/steno.git
   cd steno
   ```

2. Build `whisper.cpp` and download the models with [step 1 of QUICKSTART](QUICKSTART.md#1-clone-and-build-local-transcription-dependencies). It pins `whisper.cpp` to a fixed revision.

3. Generate the local Xcode project:

   ```bash
   xcodegen generate
   ```

4. Open `Steno.xcodeproj`, set your Apple Developer Team in Signing & Capabilities, and run the app locally.

   If runtime discovery fails, follow the explicit path setup in [QUICKSTART.md](QUICKSTART.md#3-run-in-xcode).

## Local Checks

Run one command before you open a pull request:

```bash
scripts/check.sh
```

It looks at your changes since main and runs what they need. Documents get the quick checks. The app gets the package and app tests as well. The speech engine and cleanup also get the engine tests and the public benchmark. It stops at the first failure and prints where the logs are.

- It regenerates `Steno.xcodeproj` with the pinned XcodeGen, and fails if an app or test file is missing from the project.
- It builds the app under a test identifier, so it doesn't touch a Steno you have installed, its settings or its History.
- It fails if a test was skipped or lost, or if a test helper is still running at the end.
- `--clean` starts from an empty build. Use it after a shared struct or enum changes shape, when an incremental build can compile but crash at run time.
- `--scope app` or `--scope engine` runs more than your changes need.

The recorded speech check uses recordings that are not in the repository. Without them the script says that it did not run, and the maintainer runs it.

### After you open a pull request

GitHub checks the workflows, dependencies, and C and C++ code on Linux. The maintainer reads the change, runs the Mac tests on GitHub and posts the result as `mac-tests`. You don't have to do anything for that, and you can't post it yourself. The [guide to the checks](docs/ci-cd.md) explains the rest.

Check microphone capture, media interruption, editor insertion, appearance, VoiceOver, installation, and macOS 13 behavior in the app when your change affects them. Automated tests can't check those.

For documentation-only changes, verify the claims against source, check links and commands, and review the diff. Report results only for the source you tested.

## Architecture

### Retained Whisper runtime

`steno-whisper-runtime` is a private child process that keeps the Whisper model loaded between compatible dictations. It communicates over inherited pipes and must not expose a network listener. The first request loads the model; changes to the model, VAD path, or another part of its load configuration require a reload. Cancellation, shutdown, sleep and wake, memory pressure and a helper failure must each release the loaded model safely or mark it as no longer usable. Recoverable helper failures can use `WhisperCLITranscriptionEngine` for the request. Cancellation, stale responses, and VAD integrity failures must not trigger that fallback.

### Insights privacy and persistence

The Insights ledger stores session timestamps, application identifiers, word and duration counts and their sources, cleanup counts, and insertion outcomes. It contains no transcript text or audio. Deleting History content does not delete usage totals. Preserve this separation during migrations and corruption recovery, and distinguish measured from estimated values in the UI.

### Media and cleanup safety

When Steno isn't sure what is playing, it must leave media alone. Pause and Play go to one app. Steno may resume only the exact app and process it confirmed that it paused. Do not add a fallback that toggles play and pause for the whole Mac.

By default, cleanup must keep words that could be meant literally. `like`, `you know`, `question mark`, `open paren` and `slash command` stay as spoken. Only the Thorough filler setting (`FillerPolicy.aggressive` in code) removes filler words, and only those on the fixed list in `RuleBasedCleanupEngine`. For repairs, punctuation, lexicon corrections and command passthrough, keep tests with phrases that must not change.

## Release-Eval and Benchmark Workflow

### Smoke benchmark

Use Python 3 and Swift to check cleanup and report generation with scripted transcripts.

```bash
cd /path/to/steno
scripts/run-smoke-benchmark.sh
```

Each run gets a new output folder. For changes to transcription, runtime behavior, post-processing, cleanup, ranking or benchmarks, also [check recorded speech](docs/release/release-eval.md#check-cleanup-against-recorded-speech). Stop for any increase in word or character error rate or any regressed sample. After a change to the speech helper, also run `scripts/test-whisper-long-dictation.sh`, which checks recordings over 30 seconds.

### Full release signoff

Measure a specific hardware and model combination. This requires Python 3 and the prepared LibriSpeech WAV subset described in [the evaluation guide](docs/release/release-eval.md). The script expects specific filenames and reference text; an unprepared LibriSpeech download is not sufficient.

```bash
cd /path/to/steno
STENO_WHISPER_CLI=/absolute/path/to/whisper-cli \
STENO_WHISPER_MODEL=/absolute/path/to/ggml-large-v3-turbo.bin \
STENO_VAD_MODEL=/absolute/path/to/ggml-silero-v6.2.0.bin \
STENO_LIBRISPEECH_ROOT=/absolute/path/to/librispeech_test_clean \
scripts/run-release-eval.sh
```

Results apply to the tested hardware and model. A `not_evaluable` metric is neither a pass nor a failure: the run did not establish that result. Keep generated reports out of Git. See [the evaluation guide](docs/release/release-eval.md) for details and [the distribution guide](docs/release/direct-distribution.md) for DMG packaging.

## Code Style

### Swift 6 concurrency

- Use actors for mutable shared state
- Mark UI code with `@MainActor`
- Prefer `Sendable` value types for domain models
- Avoid `@unchecked Sendable` unless bridging constraints force it

### UI and design-system rules

- Use the `StenoDesign` and theme values for fonts, shadows, spacing and colors where they exist
- Respect `accessibilityReduceMotion`
- Add accessibility labels to interactive elements
- Follow the [1.1 design record](docs/design/1.1-design-record.md) for the windows and [the 1.2 record](docs/design/1.2-overlay-and-colors.md) for the overlay, captions and colors. Use the shared theme colors and the system font, and check a UI change in all five colors. Keep saved accent and line-number preferences decodable for older versions; Steno no longer uses them
- Keep Dictate and its shortcuts together. Stop must end the recording mode in use, and Cancel must stay a separate action
- The words in the overlay are only for display. Limit their length, ignore older revisions, and check that they read well in light and dark and at every supported size
- In Settings, keep unsaved drafts, always show Save Changes and Discard, and keep the check for conflicting changes. Appearance changes save immediately
- Sample data for reviews must not touch the microphone, global shortcuts, system permissions, playback or personal files

### General engineering rules

- No `print()` debugging in committed code
- No force unwraps, except in a narrow place where the code says why it is safe
- Prefer protocol-first design for reusable services
- Keep generated state out of git unless the repo explicitly tracks it

## Testing Notes

Steno uses Swift Testing for its package and hosted macOS regression suites.

Run the full package suite:

```bash
cd /path/to/steno
swift test --package-path StenoKit
```

Run one test by name:

```bash
cd /path/to/steno
swift test --package-path StenoKit --filter overlayHitTestingReturnsInteractiveButtonForNestedContent
```

Run the app tests with `scripts/check.sh --scope app`. Plain `xcodebuild test` builds the app under its real identifier, so its tests share settings with a Steno you have installed.

A test must wait for the thing it checks, not for something that happens just before it. Don't raise a time limit to make a test pass.

Compiler warnings are errors in these checks. [`code-rules.toml`](scripts/ci/code-rules.toml) also refuses patterns that broke Steno before, and says what to write instead. The [CI guide](docs/ci-cd.md#rules-from-past-bugs) explains what to do when a rule stops you.

When adding behavior:

- prefer a type that makes the mistake impossible, then a code rule, then a regression test
- keep examples that must stay as spoken near the Thorough cleanup code
- find out whether the speech model or cleanup caused a wrong word before you change either

## XcodeGen Workflow

`Steno.xcodeproj` is generated from `project.yml`.

Whenever you:

- add or remove files under `Steno/` or `StenoTests/`
- change project configuration
- modify signing/resource settings in `project.yml`

rerun:

```bash
xcodegen generate
```

Do not commit the generated Xcode project unless the repository starts tracking it again.

## Code Signing and TCC

Do not commit personal signing settings.

Keep these local:

- Apple Developer Team identifiers
- personal provisioning profiles
- personal signing identities

Changing those in tracked source can cancel the permissions people gave Steno, and they would have to allow these again:

- Microphone
- Accessibility
- Input Monitoring

Local Xcode runs require selecting an Apple Developer Team. Package tests and unsigned command-line builds do not. Public distribution needs Developer ID signing, the hardened runtime, notarization, stapling and a check of the finished file. Follow the distribution guide when preparing a release.

## Pull Request Checklist

Before opening a PR against `main`, complete the checks that apply to the change. For documents, also check the claims, links and commands by hand.

- [ ] `scripts/check.sh` passes
- [ ] changes to transcription, the runtime, cleanup, ranking or benchmarks passed the recorded-speech report and pipeline checks with no regression; scripted smoke results are listed separately
- [ ] public docs match the source and reported results
- [ ] no generated benchmark bundles are staged
- [ ] no generated Xcode project changes are staged unintentionally
- [ ] commit history keeps one concern per commit
- [ ] any checks needed with a live microphone, a media player, insertion, the interface, VoiceOver, an installed app or macOS 13 are reported separately, not assumed from automated tests
- [ ] distribution work includes its own signing and notarization evidence

## Related docs

- What Steno does: [README.md](README.md)
- How each feature works: [docs/guide.md](docs/guide.md)
- Building from source: [QUICKSTART.md](QUICKSTART.md)
- The core package: [StenoKit/README.md](StenoKit/README.md)
- Release-eval guide: [docs/release/release-eval.md](docs/release/release-eval.md)
