<div align="center">

<img src="Steno/Assets.xcassets/AppIcon.appiconset/icon_256x256.png" width="112" height="112" alt="">

# Steno

Free, open-source dictation for Mac. Hold a key, speak, and your words are typed.<br>The speech recognition runs on your Mac.

[Download](https://github.com/Ankit-Cherian/steno/releases/latest) · [Website](https://stenovoice.app) · [Guide](docs/guide.md) · [Changelog](CHANGELOG.md)

</div>

<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/1.2/main-dark.png">
  <img alt="Steno during a dictation. The overlay at the top of the screen shows the words as they are spoken, and Steno's window below it says Listening." src="assets/1.2/main-light.png">
</picture></p>

## What you get

- **Works where you type.** Hold **Option**, speak and release. Steno types into the app you're using.
- **Your voice stays on your Mac.** No account, no API key, no telemetry. Once Steno is installed, you can dictate offline.
- **Hands-free for longer thoughts.** Press **F18**, or a key you choose, to start and again to stop. A recording can last 30 minutes.
- **See your words as you speak.** Show them in the overlay, as captions at the bottom of the screen, in both, or in neither.
- **Second chances.** Undo a hands-free recording you discarded. If Steno can't turn a recording into text, it keeps the recording so you can try again.
- **Fix a word once.** Correct a misheard word in one dictation, or in every one after it too.
- **Your day, kept locally.** Today, History and Insights show what you dictated, where it went and how much you've said.
- **Your music waits.** Steno can pause what's playing while you speak and resume it afterwards.

## Install

Steno needs a Mac with Apple silicon and macOS 13 or later.

1. Download `Steno-1.2.0.dmg` from the [latest release](https://github.com/Ankit-Cherian/steno/releases/latest).
2. Open it and drag Steno into Applications.
3. Open Steno. A short setup asks for each permission and ends with a practice dictation.

The speech model is included, so there's nothing else to set up. This repository's Releases page is the only place Steno is published.

### Verify the download

Each release lists the file's SHA-256 hash in `SHA256SUMS`. With the [GitHub CLI](https://cli.github.com), you can also confirm that this repository's release workflow built it:

```sh
shasum -a 256 Steno-1.2.0.dmg
gh attestation verify Steno-1.2.0.dmg -R Ankit-Cherian/steno
```

## What it looks like

The pictures use made-up sample data.

### The overlay

A small pool of ink moves with your voice. Drag it wherever you like, on any display, and it stays there. Pull a side edge to make it smaller, or minimize it to the feather, the time and the buttons. Stop finishes the dictation, and × discards it.

<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/1.2/overlay-dark.png">
  <img alt="The overlay in three sizes: at its full width, made narrower, and minimized to the feather, the time and the buttons" src="assets/1.2/overlay-light.png">
</picture></p>

### Captions

Your words in two large lines at the bottom of the screen. Clicks pass through them.

<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/1.2/captions-dark.png">
  <img alt="Captions showing the last two lines of a dictation" src="assets/1.2/captions-light.png">
</picture></p>

### Today

Your day drawn as a line, with a bar for each dictation. Point at a bar to read it, copy it or fix a word.

<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/1.2/today-dark.png">
  <img alt="The Today page, with the Dictate area, the day's line and a list of dictations" src="assets/1.2/today-light.png">
</picture></p>

### History

Your last 1,000 dictations, with search. Each one shows where its text went and how it was written.

<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/1.2/history-dark.png">
  <img alt="The History page with one dictation open beside the list" src="assets/1.2/history-light.png">
</picture></p>

### Insights

The words you dictated this month, the typing they saved, and six months at a glance.

<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/1.2/insights-dark.png">
  <img alt="The Insights page with this month's words, a six-month calendar and the apps the words went to" src="assets/1.2/insights-light.png">
</picture></p>

### Five colors

Forest, Midnight, Plum, Garnet and Graphite, in light and dark.

<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/1.2/colors-dark.png">
  <img alt="Steno's window in five strips, one for each color" src="assets/1.2/colors-light.png">
</picture></p>

### The menu bar

Start a dictation, copy the last one or paste it again without opening the window.

<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/1.2/menu-bar-dark.png">
  <img alt="The menu bar panel with Dictate, the latest dictation and earlier ones" src="assets/1.2/menu-bar-light.png">
</picture></p>

## Privacy

- [whisper.cpp](https://github.com/ggml-org/whisper.cpp) turns your speech into text on your Mac.
- Steno uses the network only to download another speech model, and only when you ask it to.
- History, Insights and your settings are stored in one folder on your Mac, which [you can delete](docs/guide.md#uninstall).
- Steno reads text around your cursor only if you turn on [nearby text](docs/guide.md#nearby-text), which is off at first. It works in Apple Mail, Notes and TextEdit.
- If Steno can't turn a recording into text, the recording stays on your Mac until it has the text, you discard it or you quit.
- Steno never inserts a dictation into a password field. It copies the text and marks it private on the clipboard.

Steno asks for three permissions. You can say no to any of them, and this is what changes:

| Permission | Why Steno asks | Without it |
| --- | --- | --- |
| Microphone | To record you while you dictate. | Steno can't record. History, Insights and Settings still work. |
| Accessibility | To insert your words where you're typing. | Steno copies each dictation, and you paste it with **Cmd+V**. |
| Input Monitoring | To notice Steno's shortcuts in other apps. | Shortcuts don't work in other apps. Dictate in Steno's window or menu bar panel does. |

For its shortcuts, Steno notices that a key was pressed, not what you're writing. The guide explains [exactly what it notices](docs/guide.md#permissions).

## Known limits

- In a long dictation, a few words can still be missed, or rarely a sentence.
- Media playing in Safari isn't paused. Pausing media in other apps needs macOS 15 or later.
- External USB and Bluetooth microphones haven't been tested yet.
- The Paste Last Dictation shortcut and Escape don't reach Steno while a password field has the keyboard.

The guide has [the full list](docs/guide.md#known-limits).

## Report a problem

Use the [bug report form](https://github.com/Ankit-Cherian/steno/issues/new?template=bug_report.yml), and leave out recordings and personal text. Ask questions in [Discussions](https://github.com/Ankit-Cherian/steno/discussions). Report a security issue privately through the [security policy](SECURITY.md).

## Build and contribute

[Build Steno from source](QUICKSTART.md) with Xcode, then read the [contribution guide](CONTRIBUTING.md). Run `scripts/check.sh` before you open a pull request.

## License

Steno is released under the [MIT license](LICENSE). The [third-party notices](THIRD_PARTY_NOTICES.md) list the speech engine, models and fonts it includes.
