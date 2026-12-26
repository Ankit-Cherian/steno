# Steno guide

How Steno 1.2 works, in detail. The [README](../README.md) has the short version, and the [changelog](../CHANGELOG.md) lists what changed. The pictures use made-up sample data.

- [Install, update and uninstall](#install)
- [Permissions](#permissions)
- [Dictate](#dictate)
- [The overlay and captions](#the-overlay-and-captions)
- [Where the text goes](#where-the-text-goes)
- [Today](#today), [History](#history) and [Insights](#insights)
- [The menu bar](#the-menu-bar)
- [Settings](#settings)
- [What Steno stores](#what-steno-stores)
- [Known limits](#known-limits)

## Install

Steno needs a Mac with Apple silicon and macOS 13 or later.

1. Download `Steno-1.2.0.dmg` from the [latest release](https://github.com/Ankit-Cherian/steno/releases/latest). The README explains how to [verify it](../README.md#verify-the-download).
2. Open it and drag Steno into Applications.
3. Open Steno from Applications.

The download is about 460 MB, and the installed app takes about 510 MB. Most of that is the speech model, small.en, so you don't need a separate transcription service. The model loads into memory on your first dictation.

This repository's Releases page is the only place Steno is published. Don't install a copy from anywhere else.

### Update

Quit Steno, download the latest release and replace the copy in Applications. Your settings, History and Insights stay. If you're updating from 1.1, quit it before you open 1.2: if both run, each types the same dictation.

### A second copy

Opening a second copy of Steno shows the one that's already open, so nothing is typed twice. Both copies need to be 1.2 or later.

### Go back to an older version

Version 1.0.1 removes three things from History the next time it saves: the record of words you fixed, the How It Was Written details, and the private mark on dictations into password fields. The corrected words stay. Version 1.1 forgets your color, whether captions are on, and the overlay's place and size the next time it saves settings.

### Uninstall

1. Quit Steno.
2. Move Steno from Applications to the Trash.
3. Delete the folder `~/Library/Application Support/Steno/`. This removes History, Insights, your settings, any recordings Steno kept and any speech models you downloaded. An empty file named `.Steno.lock` stays beside the folder, and you can delete it too.
4. In System Settings › Privacy & Security, remove Steno from Microphone, Accessibility and Input Monitoring.

## Permissions

The setup guide asks for three permissions one at a time and ends with a first dictation in a practice box. After you change a permission in System Settings, switch back to Steno and it takes effect.

| Permission | Why Steno asks | What works without it |
| --- | --- | --- |
| Microphone | To record you while you dictate. | Steno can't record. History, Insights and Settings still work. |
| Accessibility | To insert your words where you're typing. | Steno copies each dictation instead. Press **Cmd+V** to paste it. |
| Input Monitoring | To use Steno's shortcuts while another app is in front. | Hold Option, the hands-free key and the Paste Last Dictation shortcut don't work in other apps. The Dictate area on Today and Dictate in the menu bar panel do. |

To take one back, open System Settings › Privacy & Security and choose the permission's page.

While **Hold Option to dictate** is on, Steno notices every key press and mouse click in any app. It uses only the fact that a key or button was pressed, to tell a shortcut such as Option+Arrow from a dictation. It matches the hands-free key, the Paste Last Dictation shortcut and Escape by key code. While the menu bar panel is open, Steno also reads which key you press in another app, so the panel can close. The shortcuts tell Steno that a key was pressed, not what you're writing. One optional setting, off at first, does read a little text around your cursor: see [Nearby text](#nearby-text).

## Dictate

**Hold Option.** Click into a text field in any app, hold Option, say a sentence and release. Recording starts the moment Option goes down. The overlay appears once Steno can tell you're holding Option rather than typing a shortcut.

**Hands-free.** For something longer, press the hands-free key once to start and again to finish. The default is **F18**. Choose another in Settings › Recording, or **Disabled** to turn it off.

**From Steno.** Click the Dictate area on Today, or Dictate in the menu bar panel.

A recording can last 30 minutes. The overlay counts down the last minute, then the recording stops and what you said until then is transcribed.

### Stop, discard and undo

Stop finishes a recording. **×** on the overlay and Discard on Today throw it away. While Steno is transcribing, × and Today's Cancel do the same.

Escape also discards a hands-free recording, from any app, and that app doesn't receive the key. If the menu bar panel is open, Escape closes the panel first. At any other time, or with Command, Option, Control or Shift held, Escape goes to the app as usual. Escape needs Accessibility and Input Monitoring access. It doesn't reach Steno while a password field has the keyboard, so use × there.

After you discard, **Undo** brings the recording back for 5 seconds. It's offered for every hands-free recording, and for one made by holding Option if it ran for more than 30 seconds.

### When something goes wrong

- **Steno can't turn a recording into text.** It keeps the recording, and **Try Again** is on the overlay, in Steno's window and in the menu bar panel. A second try from the window or the menu bar copies the text and saves it in History. Steno keeps the recording until it has the text, you discard it or you quit. It asks before quitting.
- **The recorder fails partway through.** Steno transcribes what it already has.
- **The Mac goes to sleep.** Steno saves the words in History as not inserted, and never types or pastes them after waking. If History can't be written, Steno says so and offers the words to copy.
- **macOS is slow to turn the microphone on.** The overlay says **Starting microphone…** until it is on. × and Escape cancel it, and Steno gives up after 10 seconds.

### Say "lowercase"

To start a dictation with a small letter, say "lowercase" and then your text. Only the first letter changes. To keep the word itself, say "literal lowercase" and then your text.

The command must be the first word, with a space and at least one letter after it. "Please lowercase hello" and "lowercase" on its own stay as spoken. So does "lowercase" followed directly by punctuation, such as "lowercase, hello".

## The overlay and captions

The overlay is a small pool of ink with a feather standing in it. It moves with your voice, and the time, Stop and × are beside it. It looks the same on every display and shows on one at a time: the one you're working on, or the one you dragged it to.

<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="../assets/1.2/overlay-dark.png">
  <img alt="The overlay in three sizes: at its full width, made narrower, and minimized to the feather, the time and the buttons" src="../assets/1.2/overlay-light.png">
</picture></p>

**Show your words in**, in Settings › Recording, has four choices:

- **Overlay:** the overlay grows from one line to six, then turns the page. Scroll to read back, and click **Back to live** to return.
- **Captions:** two large lines at the bottom of the screen. Clicks pass through them.
- **Both**, or **Neither**, which is how Steno starts.

The words can change while you speak. What Steno inserts and saves comes from the finished recording.

<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="../assets/1.2/captions-dark.png">
  <img alt="Captions showing two lines of a dictation" src="../assets/1.2/captions-light.png">
</picture></p>

### Move it

Drag the overlay by the ink, the feather or the time. It never leaves the screen, and in the lower half it grows upward as words arrive. Double-click it to put it back at the top center.

With more than one display, drag it across the edge to the next one. It stays on the display where you left it for later dictations, and each display keeps its own place. If you unplug that display, the overlay goes to the one you're working on and comes back when you reconnect it.

### Make it smaller

While the overlay shows your words, drag either side edge in. The text keeps its size and wraps again, from six lines at full width down to three. Messages still take the room they need.

To minimize it, pull an edge in past the narrowest, or point at the overlay and click the small button above it. It folds down to the feather, the time and the buttons. The same button brings your words back, and so does pulling an edge out. The size is the same on every display, and Steno remembers it.

Double-clicking changes only the place. **Reset**, next to **Overlay position and size** in Settings › Recording, puts back the place, the display and the size. It appears once you've changed one of them.

VoiceOver has actions to move the overlay to the top, to the bottom and back, to make it smaller or larger, and to minimize it or show the words.

### After inserting

When Steno can see that the words arrived, the ink falls to your cursor as a drop. Settings › Recording decides whether the overlay also names the app: only when it matters, always or never. Pastes, copies and problems always show.

## Where the text goes

Steno tells you what it knows about each dictation:

| It says | What happened |
| --- | --- |
| **Inserted** | The app accepted the text. |
| **Typed** | Steno sent the text as keystrokes. |
| **Paste sent** | Steno sent a paste command. |
| **Copied** | Steno didn't insert the text. Press **Cmd+V** where you want it. |

With Typed and Paste sent, Steno can't always confirm that the app took the text. If you're not sure how much arrived, check the field before pasting again, and copy only what's missing.

Steno copies instead of inserting when:

- the field is a password field, or
- you switched to another field or app while it was transcribing, or
- Accessibility access is off.

**Your clipboard.** When Steno pastes, as it does in Terminal, it puts back what was on your clipboard shortly afterwards. It doesn't put back a password or another item marked private. If you copy something new during the paste, Steno leaves the new item alone. In remote desktop apps the dictation stays on the clipboard, because the other side may read it later. When Steno only copies a dictation, it stays there too.

**Password fields.** Steno copies the dictation and marks it private, so clipboard managers can leave it out. If you start in a password field, the overlay and captions don't show your words. Steno can only do this when the app tells macOS that the field is for a password.

**Order of methods.** Settings › Inserting Text shows the ways Steno inserts text and the order it tries them in. You can change the order.

## Today

<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="../assets/1.2/today-dark.png">
  <img alt="The Today page, with the Dictate area, the day's line and a list of dictations" src="../assets/1.2/today-light.png">
</picture></p>

The toolbar switches between Today, History and Insights (**Cmd+1** to **Cmd+3**). When something needs attention, it shows a status label. Click the label to open the Settings page that fixes it.

Today starts with the Dictate area. Click it to dictate into Steno's window, and the words are copied when you stop. It also shows which shortcuts work and the microphone in use.

Your day is drawn as a line with a bar for each dictation. A longer dictation stands taller, and one that didn't go in is split. Point at a bar, or press the arrow keys, to read the whole dictation, with **Copy**, **Fix a Word**, **How It Was Written**, **Before Cleanup** and **Show in History**. Click a bar to open it in the list below, which has every dictation from today. Before the first one, Today is empty. Earlier dictations are in History.

## History

<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="../assets/1.2/history-dark.png">
  <img alt="The History page with one dictation open beside the list" src="../assets/1.2/history-light.png">
</picture></p>

History keeps your latest 1,000 dictations on your Mac. Search them, or use the menu in the search field to show **All**, **Sent to App**, **Copied** or **Needs Review**. **Sent to App** covers Inserted, Typed and Paste sent. **Needs Review** covers dictations that failed or may have arrived only in part.

- **Copy** and **Delete** work on the open dictation.
- **Clean Up Again** runs cleanup with your current settings. **Restore Original Cleanup** undoes it.
- **How it was written** shows how long the text took after you stopped, and each step: the microphone, the model, what cleanup changed and where the text went. Open it with **Cmd+I**.
- **Before cleanup** shows the text as Steno first heard it.
- **Delete All History…** is in the search field's menu and in Settings › General. It also removes the backup copies Steno keeps. Insights keeps its totals.

### Fix a Word

Choose **Fix a Word** or press **Cmd+E**, click the misheard word, and type the correct spelling. You can also pick the word with **Choose from a List…**. Then choose **Just this dictation**, or **This and future dictations** to add it to Word Corrections as well.

Only Steno's copy changes. The app the text went into keeps the original.

## Insights

<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="../assets/1.2/insights-dark.png">
  <img alt="The Insights page with this month's words, a six-month calendar and the apps the words went to" src="../assets/1.2/insights-light.png">
</picture></p>

Insights opens with this month's words and the typing time they saved, compared with typing at 40 words a minute. When they're known, it adds your speaking pace and how many days in a row you've dictated. Below are a calendar of the last six months with your busiest day, and the apps your words went to.

Words are counted in the finished text, as on Today and in History. The totals follow a dictation you fix or clean up again, and they stay when you delete one from History. Insights stores dates, app identifiers and counts. It keeps no copy of your text or audio.

## The menu bar

<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="../assets/1.2/menu-bar-dark.png">
  <img alt="The menu bar panel with Dictate, the latest dictation and earlier ones" src="../assets/1.2/menu-bar-light.png">
</picture></p>

The quill in the menu bar shows Steno's state, and your voice level while you dictate. Click it for Dictate or Stop, your latest dictation with a button to copy it, earlier dictations and the microphone.

**Paste Last Dictation** inserts your latest dictation again, into the app in front. To use it from anywhere, choose a shortcut in Settings › Recording: Control-Option-V or Control-Option-Command-V. No shortcut is set at first.

## Settings

<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="../assets/1.2/settings-dark.png">
  <img alt="Settings on the Appearance page, with the five colors and every page listed in the sidebar" src="../assets/1.2/settings-light.png">
</picture></p>

Settings opens in its own window (**Cmd+,**). Changes wait until you choose **Save Changes**, and **Discard** goes back to what was saved. Appearance changes save immediately. If something else changed the settings while you were editing, choose Discard to load the new values first.

### Dictation

- **Recording:** Hold Option, the hands-free key, the Paste Last Dictation shortcut, where your words show, what the overlay says after inserting, and nearby text.
- **Microphone:** Steno follows the system input unless you choose a microphone. If the one you chose isn't connected, Steno uses the system input until it's back. **Test Microphone** shows your level for up to 5 seconds.
- **Speech Model:** small.en is included, and once it's installed Steno works offline. Medium and Large V3 Turbo are optional downloads. Steno checks each one against its known size and SHA-256 hash, and you can remove it later. **Test setup** transcribes a short clip to check that everything works. Accuracy and speed depend on the model, your Mac and the recording, so read the finished text, especially names and technical terms.
- **Media:** pause an app that is playing audio and resume it after the recording. Steno pauses only what it can confirm is playing and resumes only what it paused. This needs macOS 15 or later and doesn't work with Safari yet.

### Nearby text

**Use nearby text for continuation**, in Settings › Recording, is off until you turn it on. With it on, Steno reads a little text around your cursor to match spacing and capitals. It works with English in supported fields in Apple Mail, Notes and TextEdit. Steno skips password fields, unsupported fields, and any field it can't confirm is still the one you started in. Steno discards that text after the dictation. It never saves it in History or Insights or gives it to the speech model.

### Text

- **Cleanup:** choose a layout (As spoken, Paragraphs or Bullets), what to do with filler words, and how to treat a dictation that starts with a slash command. Set them everywhere or for one app. Light and Balanced keep every filler word. Thorough removes "um", "uh", "I mean", "basically", "sort of" and "kind of" where they read as filler. "Like" and "you know" always stay, and so do spoken names of symbols, such as "question mark".
- **Word Corrections:** list misheard words and the spelling you want, for every app or for one. They apply to every dictation, including corrections that only change capitals, such as "github" to "GitHub". A few common words always stay as spoken, such as "cloud" and "code". Settings marks a correction for one of them as Never applies.
- **Text Shortcuts:** say a short phrase to insert saved text, such as an address or a reply you use often.
- **Inserting Text:** the order in which Steno tries each way of inserting.

You can also correct yourself as you speak. Say "scratch that", and Steno drops what came just before it.

### This Mac

- **Permissions:** what Steno can use now. **Check Again** tries the shortcuts again after a change.
- **Appearance:** System, Light or Dark, and one of five colors: Forest, Midnight, Plum, Garnet or Graphite. The color applies to every window, the menu bar panel and the overlay. The app icon stays green.
- **General:** open Steno at login, show it in the Dock, see the setup guide again, or delete History.

<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="../assets/1.2/colors-dark.png">
  <img alt="Steno's window in five strips, one for each color" src="../assets/1.2/colors-light.png">
</picture></p>

Steno follows your Mac's text size, Reduce Motion, Reduce Transparency and Increase Contrast settings.

## What Steno stores

Everything is in `~/Library/Application Support/Steno/` on your Mac:

- History: your latest 1,000 dictations, with backup copies
- Insights: session dates, app identifiers and counts
- your settings
- speech models you downloaded
- a recording Steno couldn't turn into text, until it has the text, you discard it or you quit. Only your user account can read it, and Time Machine leaves it out. After a crash, the next launch deletes it

Transcription runs on your Mac. The only network use is downloading an optional speech model from Settings. Steno has no account, telemetry or crash reporting. Its speech engine runs as a separate process on your Mac that Steno talks to directly, with no local web server.

## Known limits

**Media**

- Media playing in Safari isn't paused.
- Pausing media needs macOS 15 or later.
- If you resume media and then pause it again yourself during one dictation, it may start playing when the dictation ends.
- On macOS 15, a browser video you paused less than about two seconds before dictating may resume.
- If you quit Steno while it's pausing something, and the player takes more than about 3 seconds to answer, the player can stay paused.

**Long dictations**

- In a long dictation, a few words can still be missed, or rarely a sentence. Steno checks for sentences the speech model skipped and transcribes them again. That check doesn't cover languages written without spaces, such as Chinese, Japanese and Thai.

**Microphones**

- Choosing an external USB or Bluetooth microphone, and going back to the system input when it's unplugged, hasn't been tested yet.

**Shortcuts**

- The Paste Last Dictation shortcut does nothing while a password field has the keyboard, because macOS blocks shortcuts there. Paste Last Dictation in the menu bar panel still works.
- Escape doesn't reach Steno there either. Use ×.
- On macOS 15, a dictation under **Around then** in History has no outline when you reach it with Tab.
- Changing the speech model or its advanced settings reloads the model. A dictation key pressed during that short reload may not start a recording.

**Captions**

- A recording that started with **Show your words in** set to **Neither** has no words to show. If you choose Captions during it, they start with your next dictation.

If something else goes wrong, see [how to get help](../SUPPORT.md).
