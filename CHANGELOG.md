# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/)
and this project follows [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.2.0] - 2026-12-26

Steno 1.2 has a new dictation overlay that keeps your words on screen and moves where you want it, captions, five colors and a new Today page. It loses fewer words in long dictations, keeps a recording it couldn't turn into text so you can try again, and stops at 30 minutes. It asks for the same three permissions as before: Microphone, Accessibility and Input Monitoring. The [1.2 design record](docs/design/1.2-overlay-and-colors.md) explains the design decisions.

If you are upgrading from 1.1:

- Quit 1.1 before you open 1.2. If both run, each types the same dictation.
- A recording now stops after 30 minutes. In 1.1 it was an hour.
- Escape now discards a hands-free recording. **Undo** brings it back for 5 seconds.
- Your color starts as Forest, and captions start turned off.
- Word totals for earlier dictations in Insights can change a little, because they now count the finished text.

### Added

#### Dictating

- **Move the dictation overlay** out of the way by dragging it. Drag it on to any other display, and it stays there for later dictations. Each display keeps its own place, and the overlay is always whole on one of them. In the lower half of the screen it grows upward as words arrive. Double-click it, or use Settings › Recording, to put it back at the top center.
- **Make the overlay smaller.** While it shows your words, drag either side edge in. The text keeps its size and wraps again, from six lines at full width down to three. Messages always take the room they need.
- **Minimize the overlay.** Pull an edge in past the narrowest, or point at the overlay and click the small button above it. It folds down to the feather, the time and the buttons, and the same button brings your words back. Steno remembers the size for later dictations. **Reset**, in Settings › Recording, puts back the place and the size.
- **Captions** show your words in two large lines at the bottom of the screen while you speak.
- **Show your words in**, in Settings › Recording, is one choice: **Overlay**, **Captions**, **Both** or **Neither**. It replaces **Show live transcript** and keeps what you had.
- **Escape** discards a hands-free recording, as × does. The app you are dictating into doesn't receive that key press. At any other time, and with Command, Option, Control or Shift held, Escape goes to the app as usual. If the menu bar panel is open, Escape closes it first. Escape needs Accessibility and Input Monitoring access.
- **Undo** now follows every discarded hands-free recording, however short, for 5 seconds. A recording made by holding Option still needs to be longer than 30 seconds.
- **Try Again.** When Steno can't turn a recording into text, it keeps the recording instead of deleting it. **Try Again** is on the overlay, in Steno's window and in the menu bar panel. A second try from the window or the panel copies the text and saves it in History. Steno keeps the recording until it has the text, you discard it, or you quit, and it asks before quitting.

#### Appearance

- **Five colors**, in Settings › Appearance: Forest, Midnight, Plum, Garnet and Graphite. Every window, the menu bar panel and the overlay change at once. The app icon stays green.

#### Cleanup

- Settings › Cleanup can set **Slash commands** for one app. A new app override starts from what that app gets now, so adding one changes nothing until you pick a setting.

### Changed

#### The dictation overlay

- The overlay has a new look: a pool of ink that moves with your voice, with a small feather standing in it. Stop and × sit beside it. While Steno transcribes, the pool gathers into a drop. When Steno can see that the words arrived, the drop falls to your cursor.
- Live words now stay for the whole dictation. 1.1 showed only the last few seconds, in up to three lines, and you couldn't scroll back. The overlay now shows up to six lines and turns the page when it's full. Scroll to read back, and click **Back to live** to return.
- The overlay looks the same on every display. It no longer grows out of a MacBook's notch. With the menu bar hidden, it stays below the camera.
- A long problem message goes on a second line instead of being cut off.
- When macOS is slow to turn the microphone on, the overlay says **Starting microphone…** until it is, and × and Escape cancel it. Steno gives up after 10 seconds.
- Steno says **Inserted** when the editor accepts the text, **Typed** when it sends keystrokes, and **Paste sent** when it sends a paste command. History groups these under **Sent to App**. Check **Needs Review** before pasting again if an editor may have received only part of a dictation.

#### Recording

- A recording now stops after 30 minutes instead of an hour, both while you hold Option and hands-free. The overlay counts down the last minute, and what you said until then is transcribed.
- If the Mac goes to sleep during a dictation, Steno keeps the words and saves them in History as not inserted. It never types or pastes them after waking. If History can't be written, Steno says so and offers the words to copy.

#### Today

- **Today** draws your day as a line. Each dictation is a bar, and a longer one stands taller. One that wasn't inserted has a split bar. Point at a bar, or press the arrow keys, to read the whole dictation, see it before cleanup, copy it or fix a word. Click it to open it in the list below.
- The list now holds everything you dictated today instead of the last 13. Before the first dictation of the day, Today is empty, where 1.1 showed your last one from an earlier day. You can still find that one in History and in the menu bar panel.

#### Fix a Word

- After you choose **Fix a Word**, one click on the word opens it. In 1.1 you had to select the word.

#### Insights

- Insights counts the words in the finished text, with the same rule as Today and History, so “well-known” is one word and Chinese, Japanese and Thai are counted by word. 1.1 counted the words before cleanup, with a rule of its own. Speaking pace still uses the words you said.
- Insights follows a dictation you correct with Fix a Word or Clean Up Again, also when you go back to the earlier text. Speaking pace doesn't change.
- When Insights shows your speaking pace under one month's words, it says “overall”, because the pace isn't for that month alone.

#### Settings and setup

- Setup and Settings explain which shortcuts use key codes. Today and the menu bar panel show which dictation shortcuts are available.
- **Delete All** says that Insights keeps its totals.

### Accessibility

- VoiceOver has actions to move the overlay to the top, to the bottom and back to its first place, to make it smaller or larger, and to minimize it or show the words.
- VoiceOver reads the day's line on Today as one control. Move up or down to go through your dictations, with actions to copy one, fix a word or open it in History.
- VoiceOver reads the result of a dictation restored with Undo, says which words cleanup changed, and calls **Skip for Now** by its visible name.
- In the Insights calendar, VoiceOver's outline is on the day it reads. It was drawn upside down, so Sunday's was on Saturday. The calendar shows and speaks the day the arrow keys are on, and reads times over an hour as they are shown. Some were a minute short.
- VoiceOver and other accessibility tools can reach the Fix a Word controls for the dictation selected in History.
- Buttons, key labels and badges follow the text size set in System Settings. Setup keeps its controls reachable with larger text.
- Under Reduce Motion, the level bars hold still. If you turn Reduce Motion on while the feather in Steno's window is moving, it stops.
- Secondary text is easier to read in light and dark windows.
- The outline that shows where the keyboard is in History's list is no longer cut off at the edges.

### Privacy and security

- A recording kept for **Try Again** is in a folder that only your user account can read, and Time Machine leaves it out. Quitting Steno deletes it. After a crash, the next launch does.
- When you start a dictation in a password field, the overlay and captions no longer show your words as you speak. In 1.1 the island did if live words were on.
- A dictation into a password field stays marked private for clipboard managers when you copy it from **Before cleanup**, and after a copy that the clipboard refused once.
- While a hands-free recording runs, Steno checks whether a key you press is Escape. It looks only for Escape, not at what you type.
- Opening a second copy of Steno shows the one that is already open. Before, both ran and each typed the same dictation. This needs both copies to be 1.2 or later.

### Performance

- Your words appear sooner after you stop. When the app you're dictating into is already in front, Steno types or pastes at once. 1.1 always paused first.
- Steno no longer freezes while macOS turns the microphone on.
- Steno no longer uses more memory with every dictation that shows live words. It kept about 25 MB for each minute you spoke until its speech engine closed.
- Steno opens faster when History holds long dictations, and **Before cleanup** opens without a pause on them.
- Word Corrections and Text Shortcuts open quickly however many you save, and a long list of them no longer slows down each dictation.
- Steno's speech engine no longer takes several seconds to start when another program is using the same graphics cache.
- Steno's window no longer waits for the disk that holds the speech model, such as an external or network drive.

### Fixed

#### Words that went missing

- Dictations longer than 30 seconds lose far fewer words. 1.1 could drop the end of a sentence around each 30-second mark, or leave out whole sentences without a sign. Steno now looks for sentences the speech model skipped and transcribes them again.
- A short word before a pause at the start of a dictation is no longer cut off. Steno left out sounds shorter than a quarter of a second. A cough or a breath alone still writes nothing.
- Saying a word such as “app” or “terms” several times no longer makes Steno drop clear speech around it.
- If the recorder fails partway through, Steno transcribes what was already recorded.

#### Microphones and recording

- A chosen microphone keeps recording when another audio device connects or its format changes. The recording ends early only if the microphone is gone or can't start again.
- Sound on a second input channel shows on the level meter.
- If you stop before the microphone is on, Steno says that nothing was recorded instead of “No speech detected.”
- **Dictate** in the menu bar panel and **Test Microphone** check for microphone access first. The panel's microphone list updates while it is open, and the message about microphone access goes away once access is back.

#### Clipboard and pasting

- If Steno sees that you copied something new during a paste, it leaves the new item alone.
- If the clipboard refuses a copy, Steno says that the copy failed. 1.1 said that the text was copied.
- Quitting right after a paste puts your clipboard back first.
- The Paste Last Dictation shortcut follows the letter on your keyboard layout, so Control-Option-V is on the V key in Dvorak too.

#### Cleanup and corrections

- Cleanup keeps quoted words, and “I mean” where you meant it, in more cases.
- The **Bullets** layout no longer starts a new bullet inside quotation marks, parentheses, brackets or code in backticks.
- Fix a Word offers a future correction only when the spelling changes, and saves it only if you choose to.
- If a confirmed fix can't be made, because the words changed while Steno was asking, the same word can be tried again. In 1.1 the second try did nothing.
- You can dictate the right spelling into Fix a Word on Today. In 1.1, starting a dictation closed the form.

#### History

- Deleting a dictation opens the next one, and the arrow keys go on from there. The keyboard could end up in the search field. While Steno asks about a delete, the list no longer moves behind the question.
- Opening a dictation from Today shows it even if History had a filter, and **Fix a Word…** works from any row's context menu.
- Clearing a search restores the selection. An empty search result shows one message, and the number of matches has a thousands separator.
- The time in **How it was written** no longer counts the wait before Undo.
- Times in History, in the menu bar panel and on a recording you can try again follow your Mac's clock setting, so a dictation is at 2:33 PM or 14:33 everywhere. 1.1 always used 24-hour time.

#### Insights

- Today, History and Insights change to the new day at midnight. Insights left open overnight kept the day before, and at the end of a month the old month's words.
- A dictation that History saved is always counted, even if you canceled it at that moment.
- An app's share and your speaking pace round correctly when they end in exactly a half. They could be 1 too low.
- If Insights sets aside a damaged usage file and History has nothing to rebuild it from, Insights tells you.

#### The rest of the app

- If macOS doesn't let Steno listen for its shortcuts, Steno keeps trying.
- Quitting waits until your settings are saved.
- Quitting while a player hasn't answered Steno's Pause waits briefly for the answer, and resumes the player only if the pause was confirmed.
- If a Settings save fails, Open at Login goes back to what it was.
- Messages about an unreadable History file or uncounted usage go away once the problem is gone. Messages at the top of the window line up with the page under them.
- **Open Steno** brings back a minimized window.

### Building and releasing

These don't change the app. They matter if you build Steno, contribute to it or check its releases.

- Before a release is signed, the packaged speech helper must transcribe silence and real speech by itself. A broken helper could pass before, because Steno's backup engine did the work.
- The security scans fail if they didn't read every app, package and native source file. A change to a reviewed security finding, or to a file it covers, runs the C++ scan before merging.
- An app test that is skipped, lost or repeated fails CI unless its reason is listed.
- Every CI job that may write to the repository or use secrets is on a list. All others must be read-only. CI refuses paid runners and stops if the repository becomes private.
- A job that never got a Mac from GitHub gets one second try and says so. A real failure stays a failure.
- Pull requests run only the checks a change can affect. Main, weekly and release runs keep the full set.
- Several tests that failed only on a slow or busy Mac now wait for what they check.
- `scripts/draw-page-pictures.sh` draws every picture in the README from the app's own views, with made-up dictations.

### Documentation

- The README is shorter and has new pictures of every main screen, in light and dark.
- A new [guide](docs/guide.md) explains each feature, setting, permission and known limit, and lists what Steno keeps on your Mac.
- [QUICKSTART](QUICKSTART.md) is now only about building Steno and checking a change by hand.
- The support, security, contributing and release documents describe 1.2.

### Known issues

- In a long dictation, a few words can still be missed, or rarely a sentence. The new check for skipped sentences doesn't cover languages written without spaces, such as Chinese, Japanese and Thai.
- Choosing a specific microphone has not yet been tested with an external USB or Bluetooth microphone.
- While a password field has the keyboard, macOS keeps Escape and the Paste Last Dictation shortcut from reaching Steno. × on the overlay, and **Paste Last Dictation** in the menu bar panel, still work.
- On macOS 15, a dictation under **Around then** in History has no outline when you reach it with Tab.
- Media playing in Safari is still not paused during dictation. Settings › Media says so.
- The media pausing issues listed for 1.0.1 still apply.

## [1.1.0] - 2026-10-15

The design decisions behind 1.1, and the reason for each, are recorded in [the 1.1 design record](docs/design/1.1-design-record.md).

Steno 1.1 redesigns every window, panel and overlay, and adds a microphone choice, a record of how each dictation was written, Fix a Word, Undo after discarding a long recording, and Copy and Paste Last Dictation. It asks for the same three permissions as before: Microphone, Accessibility and Input Monitoring.

If you are upgrading from 1.0.1, the main window now has Today, History and Insights in its toolbar, and Settings opens in its own window.

### Added
- Choose which microphone Steno records from in Settings › Microphone, or from Microphone in the menu bar panel. **Follow the system input**, which is on by default, uses whichever input macOS is set to. If the chosen microphone is not connected, Settings says so and names the system input that Steno uses until it's back, and dictation uses the system input without interrupting you. **Test Microphone** shows the input level for up to 5 seconds against a target band, isn't saved and doesn't pause media. It isn't available during a dictation, and when a test can't start, the reason shows under the button.
- The input level is shown while you dictate: as voice bars in the island, on Today's live stage and in the menu bar icon.
- **How it was written** in History shows how long the text took after you stopped, and each timed step: how long you were heard and on which microphone, how long transcription took and with which model, what cleanup changed, and where the text went. Times of a minute or more read in minutes and seconds, and a dictation too long to compare with its cleaned-up text says Not compared. Open it from **How It Was Written** on Today's latest dictation, from a dictation's context menu, or with Cmd+I. Dictations saved before 1.1 say that their steps weren't recorded.
- **Fix a Word** corrects a misheard word in a saved dictation. Start it from the button on Today's latest dictation or in History, from a dictation's context menu in History, or with Cmd+E. Then click the word, or choose **Choose from a List…** to pick it with the keyboard or VoiceOver.
- Fix a Word applies a fix to **Just this dictation**, or to **This and future dictations**, which also adds the correction to Word Corrections. When the misheard word is a common word, **This and future dictations** asks for confirmation first, including for a change of capitals only. Confirming, or pressing Return, applies the fix. If the same correction is already in Word Corrections, it is kept as you set it up, with its other spellings.
- After a fix, a note offers **Copy Corrected Text** and **Undo**, and the dictation shows a Fixed label. Only Steno's saved copy changes. The app the text went into keeps the original words.
- Fix a Word works with Chinese, Japanese and Thai text, finds a word next to an apostrophe or inside quotes, and keeps a right-to-left word and its correction in order. A word fixed at the start of a sentence is saved to Word Corrections without its capital, so later dictations don't capitalize it mid-sentence; a name keeps the capitals you typed. A word or its correction can be up to 80 characters, and a dictation keeps up to 50 fixes. When a fix or its Undo can't be made, Fix a Word says why.
- Undo after discarding a long recording. When you discard a recording that ran for more than 30 seconds, the island, Today and the menu bar panel offer Undo for 5 seconds. Undo transcribes the recording and inserts it as if you had pressed Stop. If a different app is in front by then, Steno copies the text instead and says the app changed. Starting a new dictation ends the Undo window. A tap of Option or an Option keyboard shortcut does not.
- Copy Last Dictation and Paste Last Dictation in the menu bar panel. The copy button on the latest dictation copies it again.
- **Paste Last Dictation** inserts the latest dictation into the app in front, without saving anything new to History or Insights. It isn't available while a dictation is in progress, and the menu bar panel shows it as unavailable then. When it can't paste, the island says why, such as "Finish this dictation first" or "No dictation to paste yet".
- Paste Last Dictation can have a global shortcut, Control-Option-V or Control-Option-Command-V, chosen in Settings › Recording. No shortcut is set by default, and Steno doesn't offer a shortcut that collides with the hands-free key.
- When History couldn't save the newest dictation, the panel's latest dictation says it wasn't saved, and Copy Last Dictation and Paste Last Dictation both use it.
- **After inserting** in Settings › Recording chooses what the island shows after a successful insertion. **Only when it matters**, the default, shows a brief check. It says where the text went for every paste, and for other insertions until it has said where the text went 20 times. **Always say where** always says where it went. **Show nothing** shows nothing for an insertion that wasn't a paste, though VoiceOver still announces it.
- Whatever **After inserting** is set to, a paste always says where it went, because Steno can't confirm where a paste lands. Copies and problems always show.
- When the island says where the text went, it also shows the first line of what was inserted.
- New menu commands. The Edit menu has Search History (Cmd+F). A new Dictation menu has Fix a Word… (Cmd+E) and How It Was Written (Cmd+I). The View menu has Today, History and Insights (Cmd+1 to Cmd+3).

### Changed
- Steno has a new design, applied to every window, panel and overlay, with a forest green accent and a voice quill as the app icon. The quill also appears in the Dock, the About panel, the menu bar, Settings and the setup guide.
- A new install follows the system's light or dark appearance. 1.0.1 started new installs in dark. Saved appearance choices are kept.
- The main window has Today, History and Insights in its toolbar, with a status label that names a problem and opens the Settings page that fixes it. The window is at least 960 × 640 points.
- Today starts with the **Dictate** area, which names the shortcuts that work and the microphone in use. Clicking it dictates in the window and copies the words when you stop. While you dictate it shows the live words, with Discard (Esc) and Stop (Space). Below it are today's latest dictation with Copy, Fix a Word and How It Was Written, and up to 12 earlier dictations from today, then a line such as "7 more in History" that opens History at the first one left out. When the latest dictation is from an earlier day, it names the day.
- History shows the list and the selected dictation side by side. The menu in the search field filters by All, Inserted, Copied or Not Inserted, and holds Delete All History…. A search that matches nothing says so. Clean Up Again keeps Fix a Word changes when cleanup gives the same words, and says so. A dictation shows Copy, Fix a Word, Clean Up Again and Delete, How it was written, up to three dictations from the half hour before it, and its words before cleanup.
- A long dictation on Today and in History stops at 12 lines, with **Show All** and its word count when that hides words.
- Hebrew and Arabic dictations start at the right edge in Today, History, the island and the setup guide.
- Insights opens with a sentence on this month's words and the typing time they saved, counted against typing at 40 words a minute. Below it are a calendar of the last six months with the busiest day, and the four apps that received the most words, with each app's share of all words. Choosing a day on the calendar shows how much you dictated that day, and Insights keeps that day when you switch sections and come back.
- Settings opens in its own window, with pages grouped under Dictation, Text and This Mac, and a search field. Changes stay unsaved until **Save Changes**, and the bar at the bottom counts them and names a few. Appearance offers System, Light and Dark.
- Cleanup settings use plainer names. Structure is now Layout, with As spoken, Paragraphs and Bullets. The filler levels are Light, Balanced and Thorough, which were Minimal, Balanced and Aggressive. Saved choices carry over and work as before.
- Cleanup settings for a specific app, and word corrections limited to one app, now let you choose the app instead of typing its bundle ID. If the chosen app can't be used, the page says why.
- The menu bar icon is the quill, and shows the input level while you dictate. Clicking it opens a panel with Steno's status, Dictate or Stop, the latest dictation, Paste Last Dictation, earlier dictations, the microphone, Open Steno, Settings and Quit.
- The island, the overlay that shows while you dictate, grows out of the notch on a single built-in display with a notch, and is a capsule at the top of the screen otherwise. While you speak it shows voice bars, with the time and Stop during hands-free dictation, and then the result, which stays while the pointer rests on it. With the live transcript on, it shows up to three lines of words.
- The setup guide has three steps: a welcome, the three permissions asked for one at a time, and a first dictation in a practice box that reports how long it took.
- Insertion messages are shorter and say what happened. A copy shows "Copied" with its reason, such as App changed, Field changed or Password field, and a Cmd+V hint. VoiceOver says, for example, "App changed. Copied. Press Command V." A dictation that wasn't inserted says "Couldn't insert. Saved in History." or "Not pasted. Saved in History." and offers Copy. When macOS doesn't let Steno bring the original app back to the front, the text is copied with the reason App changed. A recording that can't start or finish says "Couldn't start recording." or "Couldn't finish recording.", and a microphone that stops before anything is heard says "Microphone stopped. No speech was heard." The full message is in the window.
- A dictation that fails shows its message once, in a strip under the toolbar, and its Open Settings button opens the page that fixes it.
- When Input Monitoring is off, Today and the menu bar panel say the shortcuts need it, instead of naming keys that can't work.

### Accessibility
- Every control in the main window, Settings and the setup guide shows a focus ring when it has keyboard focus, on macOS 14 and later, including the Dictate area. On the dark green glass the ring is mint, so it stands out. History's list is one Tab stop, and the arrow keys move through it.
- Fix a Word's **Choose from a List…** lets you pick a word without clicking it, for VoiceOver and the keyboard. VoiceOver names each of the form's controls once, including the word list and the Correct spelling field.
- The main window, Settings and the setup guide follow the system text size, up to 1.35 times the default.
- Space starts a dictation from the Dictate area only when that area has keyboard focus, so a stray Space elsewhere in the window doesn't turn on the microphone.
- Controls have names that match what they show, for VoiceOver and Voice Control. Rows in Today, History and the half hour before a dictation open with VoiceOver, calendar days are read in words, and the Settings window takes the name of the page it shows. VoiceOver reads the words of a dictation on Today and in History, and the input level of Test Microphone as a percentage.
- Fix a Word announces to VoiceOver a fix or an Undo it couldn't make.
- Increase Contrast and Reduce Transparency are followed in the window, the island and the menu bar panel. With Increase Contrast, panel edges and card outlines reach 3:1 contrast. The time and app under a selected or pressed dictation reach 4.5:1.
- Clear search and History's search options take clicks across at least 24 points, and each calendar day answers clicks across half the gap around it.
- With Reduce Motion, the island cross-fades instead of changing shape, the quill and the voice bars show the level by brightness, and the menu bar icon stops changing.

### Security
- A dictation from a password field stays marked as private every time Steno puts it on the clipboard again. That covers Copy in History, on Today, in the menu bar panel and in the island, Copy Last Dictation and Paste Last Dictation. It also covers Fix a Word's **Copy Corrected Text**, the **Copy Dictation** button shown when History can't be saved, and the copy Undo makes when another app is in front. Words you select and copy, drag or send to a Service are marked too. Clipboard managers leave all of these out. 1.0.1 marked only the first copy.
- The island never shows the words of a dictation from a password field.
- With paste-only insertion, a password field is refused before anything is written to the clipboard, and the copy Steno keeps is marked as private. 1.0.1 wrote the dictation for the paste first.
- When the field you dictated into becomes a password field right before Steno pastes, Steno doesn't paste, and the copy it keeps on the clipboard is marked as private.
- On a dictation from a password field, Fix a Word offers only **Just this dictation**, so its words never become a Word Correction or reach later recognition.
- Delete All History, and deleting a dictation, also forget a dictation that History couldn't save, so deleted words can't come back through Copy Last Dictation, Paste Last Dictation or the island's Copy.
- The Paste Last Dictation shortcut never reaches the app in front: its key press, and the key's repeats while it is held, even after Control and Option are let go, are taken by Steno. Pressed while Option is held, the shortcut pastes and never starts a dictation.
- Steno's line in the system log for each insertion gives the outcome, the method and how long each step took. It never holds the dictated text or names the app.
- While the menu bar panel is open, a key typed in another app only closes the panel, or for the arrow keys moves into it. Steno reads which key it was, never the text it types.

### Performance
- The first recording after Steno opens no longer waits while macOS prepares its audio components. Steno now loads them at launch, off the main thread, without opening the microphone. When the system's audio component service wasn't running, that wait was measured at 1.8 seconds before any audio was captured, 1.6 seconds of it the service starting up.
- The result shows on the island as soon as the text is inserted or copied, before History and Insights are saved. With 1,000 dictations in History, the measured median time from insertion to the result appearing fell from 32.5 ms to 0.5 ms.
- While you dictate, only Today's live stage redraws as the words change. The rest of the window, History and Insights don't, and Today lists at most 12 of today's dictations however long History is.
- History searches its dictations once per change of the search or filter, builds only the rows on screen, and redraws only the row whose contents changed.
- The Insights calendar is drawn as one view instead of about 180 separate day buttons, which took most of the time Insights needed to open.

### Removed
- The accent color setting. Your saved accent is kept and 1.0.x still reads it, but 1.1 doesn't use it.

### Fixed
- In a long recording, a 30-second stretch could come back as one phrase repeated many times, as a copy of the stretch before it, or with most of its words missing. Steno now transcribes such a stretch again in shorter pieces and keeps the new text only when it is clearly better, so a phrase you really did repeat is kept. This applies to the included transcription helper, not the fallback tool.
- If Steno missed the release of Option during a long hold, the recording could keep running. 1.0.1 re-read the Option key once a second, but only while Steno still believed Option was held, so a recording whose press Steno had lost track of kept running. Steno now also checks the Option key itself twice a second for as long as an Option recording runs, and ends the recording within about a second of the release. The recording is transcribed as usual.
- With **Pause while holding to dictate** turned off in Settings › Media, a dictation started by holding Option could run without showing as recording: no island, no one-hour limit and no check for a missed release. It now shows as recording as soon as Steno can tell Option is held.
- The one-minute warning now always appears before Steno stops a recording at the one-hour limit. If the check runs late, the warning still comes first and the recording stops a minute after it, slightly past the hour.
- Pressing Stop immediately after starting a dictation no longer reports a transcription failure. What was recorded is transcribed.
- A dictation key pressed while Steno was releasing its speech model, around sleep or when the Mac ran low on memory, did nothing you could see. The island now says the speech model is still loading.
- Two automatic pastes in quick succession no longer leave your own clipboard replaced by a dictation. Steno puts it back after the second paste.
- When another app changed the clipboard right before Steno pasted, so nothing was pasted, Steno said the dictation was copied and History listed it as Copied, though it wasn't on the clipboard. The island now says "Not pasted. Saved in History.", and Today, History and How It Was Written list it as Not Inserted.
- Quitting Steno right after stopping a dictation, while an app was still answering Steno's request to pause its media, could leave that app paused. Steno now waits for the answer and resumes the app if it saw it stop. A pause still unanswered for an Option dictation is not resumed at quit.
- Saved word corrections and text shortcuts never applied in Chinese, Japanese or Thai text, which has no spaces between words, or to a word written against such text. They now do.
- History counted a run of Chinese, Japanese or Thai text without spaces as one word. Word counts on Today and in History now use the system's word breaking.
- Switching away from History and back cleared its search and filter and lost the selected dictation. History now returns to the dictation and filter you left.
- The Insights calendar could leave a month unnamed when the calendar's first week also held the 1st of the next month, so a calendar starting on April 29 read Apr, Jun, Jul.
- With the pointer on the very top row of pixels of a display, the island could appear on a different display.
- A click right beside the island, where it draws nothing, was lost instead of reaching the app underneath. 1.0.1 had the same problem. Those clicks now reach the app, and the island's own controls work as before.

### Known issues
- Choosing a specific microphone, and falling back to the system input when it is unplugged, has not yet been tested with an external USB or Bluetooth microphone.
- In a long recording, words spoken right where one 30-second stretch of audio ends and the next begins can be dropped or misheard. Steno transcribes the stretches separately, without overlap.
- Media playing in Safari is still not paused during dictation. Settings › Media says so.
- The Paste Last Dictation shortcut does nothing while a password field has focus, because macOS blocks global shortcuts there. Use **Paste Last Dictation** in the menu bar panel instead.
- The media pausing issues listed for 1.0.1 still apply.
- Going back to 1.0.1 removes from History the record of Fix a Word changes, the How It Was Written details and the private marker on password-field copies, the next time 1.0.1 saves History. The corrected words themselves stay.

## [1.0.1] - 2026-10-02

A maintenance release that fixes bugs across recording, text cleanup, insertion, saved data, media pausing and setup. It needs no new permissions.

If you are upgrading from 1.0.0, three changes are the most noticeable. Saved corrections and spoken corrections now apply to clearly spoken dictation, so text may be corrected where it previously wasn't. Keyboard shortcuts that use Option no longer start a dictation. And Steno copies the transcript instead of typing it when the cursor is in a password field or focus has moved. The details are under Changed and Security.

### Added
- A dictation can now be canceled while it is transcribing, with the X in the overlay or Cancel transcription on the Dictate tab. Nothing is inserted or saved to History, the recording is deleted, and the next dictation starts normally.
- Delete all history removes every saved transcript after confirming how many will be deleted, including the backup copies Steno keeps of the History file and any copies kept when it couldn't be read. Insights totals are kept.
- "Restore original cleanup" in History puts back a transcript's original text after "Run cleanup again" changed it.
- Downloaded models can be removed or downloaded again from Settings > Speech model. Removing the model in use switches to the included Small model first.
- Test setup in Settings > Speech model now transcribes a short test clip with the main engine and the fallback tool and reports each step, instead of only checking that the tool starts. It doesn't affect a dictation in progress or add anything to History or Insights.
- Settings now shows whether each correction is active, never applies (a common word Steno keeps as spoken, or an app scope with no bundle ID), or is overridden by another correction. Saving a correction for a common word such as "won" asks for confirmation, and an app scope without a bundle ID or a near-duplicate entry is rejected.

### Changed
- Saved vocabulary corrections, paragraph capitalization and spoken corrections such as "scratch that" and "never mind" now apply to clearly spoken dictation. Before, they were skipped whenever the recognizer was confident, which is most of the time, so text may now be corrected where it previously wasn't. Corrections that join words, such as "steno kit" to "StenoKit", also apply to short dictations, and corrections that only change capitalization, such as "github" to "GitHub", now apply.
- Keyboard shortcuts that use Option, such as Option+Arrow, Option+Delete or Cmd+Option+I, and quick taps of Option no longer start a dictation: the overlay doesn't flash, media keeps playing, and nothing is inserted or added to History. Recording still starts the instant Option goes down, so opening words are not clipped, and the overlay appears once Steno can tell Option is being held. To tell the two apart, Steno now notices key presses and mouse clicks in any app while Hold Option to talk is on. It uses only the fact that a key or button was pressed, never which one.
- Steno now copies the transcript instead of inserting it when focus moved to a different field or app while it was transcribing, or when the original app can't be brought back to the front. Before, the text could be typed into the wrong field or app. This works with default settings; nearby-text continuation is not required. Apps that answer Accessibility slowly keep inserting as before.
- Auto-paste now puts your previous clipboard contents back shortly after pasting, unless they were a password or other item marked private or the paste went to a remote-desktop app, and marks the transcript it places on the clipboard as transient so clipboard managers skip it. If another app changes the clipboard before the paste, Steno no longer pastes. When Steno only copies the transcript, it stays on the clipboard.
- Remote-desktop and virtual-machine apps now receive dictation by clipboard paste first, like terminals, because they may not pass typed characters through correctly. The transcript stays on the clipboard afterwards, because these apps may read the clipboard only when the remote side pastes, which can be later than Steno would put your previous clipboard back.
- History now shows and searches every transcript it keeps, up to 1,000, instead of only the last 30 days, so older transcripts can be found and deleted.
- Recordings now stop automatically after one hour, with a countdown in the overlay during the last minute, and the audio is transcribed rather than lost.
- On macOS 13 and 14, the media pausing settings are now shown as unavailable with the reason, instead of appearing on while doing nothing. Media pausing requires macOS 15 or later; the saved choice is kept for after an update.

### Removed
- Settings no longer offers cleanup options that had no effect: Tone, and the Command and Email structures. A saved Command structure works as Natural and a saved Email structure as Paragraph, which is what they already did, and settings that use them still load.

### Fixed

#### Saved History and settings
- History is no longer erased when its file can't be read in full. Entries that can't be read are skipped and kept in a copy of the original file, a file that can't be read at all is moved aside instead of overwritten, and the previous version of the file is kept after each save. Steno says so once and can show the kept file in Finder.
- Settings, word corrections, text shortcuts and app style profiles are no longer reset when the settings file contains something Steno can't read. Each setting that can't be read falls back on its own, the rest load, and Steno keeps a copy of the original file. Settings files from Steno 0.1 now load with their vocabulary and shortcuts intact.
- Settings no longer report "Settings saved" when the file couldn't be written. The changes stay unsaved in Settings, with Save changes and Discard still available. Appearance changes that can't be saved are now reported on the Appearance page.
- A History change that can't be written to disk, such as a delete, is now undone in the app instead of appearing to have worked.
- Two copies of Steno running at the same time, such as a development build next to the installed app, no longer remove each other's History entries.
- Insights no longer resets lifetime totals when its data contains a value written by a newer version of Steno.

#### Shortcuts and recording
- Choosing Disabled for the hands-free key is now saved instead of coming back as F18 after a relaunch, and no longer shows an error at launch, after saving settings or after changing models. A resolved shortcut problem no longer leaves a warning on the Dictate tab, and a shortcut problem reported during a recording no longer hides the overlay's Stop and Cancel controls.
- The hands-free key is now set up only after saved settings have loaded. Before, F18 was registered briefly at every launch, even when the key was set to Disabled or to another key.
- Holding the hands-free key no longer sends repeated key presses to the app in front, and its key release is no longer passed through. A quick double press of the key no longer starts and immediately stops a recording.
- F3 and F4 now work as the hands-free key in standard function-key mode. Keys chosen in earlier versions keep working.
- If macOS pauses the hands-free key's listener, Steno now always turns it back on, and saving settings also recovers it.
- If the release of Option is missed, for example around a password field or a screen lock, the recording now ends within about a second and is transcribed.
- Turning off Hold Option to talk while holding Option to dictate now ends that recording and transcribes it, instead of letting it run until Stop, Cancel or the time limit.
- Pressing a dictation shortcut while the previous dictation is still finishing now shows a brief notice in the overlay instead of silently doing nothing. A dictation started right after the previous one was inserted is no longer ignored while History and Insights update.
- With microphone access turned off, the dictation shortcuts now start nothing and say that microphone access is off, instead of recording silence or showing an unclear error. Option keyboard shortcuts still show nothing.
- If the microphone stops during a recording, for example because a USB or Bluetooth microphone is disconnected, the recording now ends at once and what was said before it stopped is still transcribed. Steno says the microphone stopped, naming it when it can, instead of reporting "No speech detected". A recording much shorter than the time it ran is reported the same way.
- When recording fails to start and the key has already been released, Steno now shows the actual recording error, labeled as a recording failure, instead of "Session not found".
- Releasing Option after a dictation was refused, for example with microphone access off, or after a recording stopped by itself, no longer replaces the explanation with "No active Option recording."

#### Inserting text
- A transcript that was inserted but couldn't be saved to History is no longer reported as a failed transcription. Steno says the text was inserted, or pasted, offers it for copying, and never inserts it again.
- Auto-paste now sends the Command-V shortcut for the current keyboard layout. On Dvorak it previously sent Command-K, which clears the terminal.
- After pasting into Terminal, iTerm2 or Warp, Steno now says the transcript was pasted instead of asking you to press Command-V, which pasted it twice. History shows these entries as Pasted.
- A recording recognized as punctuation only, such as a lone period, or one that cleanup empties entirely, such as fillers under Aggressive cleanup, is now reported as no speech. Nothing is inserted or saved, and the clipboard is left alone.
- The Insertion order setting now explains when Steno changes the order, and an app that is too slow to answer Accessibility is reported as a timeout instead of "Target changed".
- Dictating from Steno's own window with no text field selected no longer plays the alert sound and reports "Inserted" when nothing was inserted. Steno now leaves the transcript on the clipboard and says it was copied.

#### Media pausing
- When media pausing is on, transcription no longer waits for the paused app to resume or for a slow player to confirm the pause, so text appears up to three seconds sooner. A new recording started right after Cancel no longer waits for the previous resume either.
- A media player that was slow to confirm a pause is now resumed after dictation instead of being left paused.
- A short Option press that ends while Steno is still checking for playing media no longer pauses the media and immediately resumes it.
- Quitting Steno immediately after releasing the dictation key no longer leaves media that Steno paused still paused.
- Media you paused yourself no longer starts playing when a dictation ends. Steno now pauses an app only when it is actually playing and resumes it only after seeing that pause take effect, so an app that was paused earlier, even a moment earlier, is left alone.
- With an app open that keeps its audio output running without being a media player, such as a video editor, a dictation no longer ends by starting the last media app you used.
- Media paused for a short press resumes as soon as the press ends, instead of about two seconds later.
- The media settings caption now says what media pausing does: apps that are playing are paused and resumed, and media you paused yourself stays paused.

#### Cleanup and corrections
- "Never mind" and "scratch that" are now recognized when the recognizer writes them as "Nevermind.", after a full stop, or without a comma before the corrected name.
- Paragraph formatting no longer capitalizes deliberately lowercase spellings at the start of a dictation: "iPhone", "eBay" and "macOS" stay as spoken, and a saved spelling such as "npm" is kept.
- Vocabulary corrections no longer chain into each other, and an app-specific correction always takes precedence over an all-apps correction for the same word.
- A correction no longer rewrites text that already has its preferred spelling, so "Visual Studio" does not become "Visual Studio Studio". Terms such as C++, C# and .NET can now be corrected.
- A text shortcut whose trigger is a space no longer deletes every space in a dictation. Triggers are trimmed, and Settings no longer accepts a blank trigger or an app shortcut without a bundle ID. Overlapping triggers now resolve the same way whatever order they were added in: the longer trigger wins, an app shortcut beats an all-apps one, and an expansion is never expanded again.
- Bullet formatting no longer splits decimals, thousands separators, email addresses, web addresses or abbreviations such as "Dr." and "e.g." into separate bullets.
- Aggressive filler removal now removes fillers the way the recognizer writes them, such as "Um," at the start of a sentence, and gives the sentence's capital to the next word. A dictation of only fillers, such as "Um, uh.", is now treated as no speech. It no longer removes "kind of" or "sort of" where they mean "type of", as in "What kind of car is that?", and no longer slows down on long dictations. Minimal and Balanced still keep fillers.
- "Run cleanup again" in History now treats VS Code, JetBrains IDEs and Warp the same way live dictation does, so it no longer gives different text, and it no longer replaces a transcript's text for good. Re-running a dictation that began with a spoken "lowercase" command no longer adds the word "lowercase" to the text. An older entry whose command can't be replayed, or one that the current settings would empty, is left unchanged with a note saying why. Apps are recognized by their bundle identifier: Microsoft's Windows App is now recognized as a remote-desktop client, and the WordPress app no longer is.
- With nearby-text continuation on, a dictation that follows a Windows-style or Unicode line break now keeps its capital letter, and Steno adds the missing space after a closing straight quote and before text that starts with $, @, # or &.

#### Transcription and speech models
- If the backup transcription path stops responding, it is now stopped after a time limit that grows with the recording length, and Steno reports that transcription took too long. Previously it could keep Steno transcribing until it was quit.
- The live transcript no longer disappears partway through a recording. The final transcript was never affected.
- Canceling a dictation just as it finishes recording no longer leaves the speech engine holding the canceled session, which could stall the dictations that followed. A canceled dictation also tells the engine to drop its audio stream, so the next dictation's live transcript starts normally.
- Live audio that was being sent at the moment a recording stopped is no longer dropped. Dropping it sent the final transcription down the slower backup path. Live audio is also always written to the engine before the request to finish, so a late piece can't interrupt the final transcription.
- Saving settings no longer unloads the speech model unless a transcription setting changed, so the next dictation after editing a snippet, a vocabulary correction or another unrelated setting starts at full speed. A dictation started while those settings are being applied is no longer dropped.
- Downloading the model in use again now loads the new file right away, instead of keeping the copy already loaded, such as a damaged download, until Steno is relaunched. Replacing the voice-detection model file works the same way.
- If the speech engine's background process ends between dictations, Steno now starts a new one instead of sending the next dictation down the slower backup path. Canceling a dictation as it starts no longer unloads the speech model.
- When both the live transcript path and its backup fail, Steno now says the dictation couldn't be transcribed and suggests trying again or running Test setup, instead of showing an internal error.
- Moving Steno after its first launch, for example from Downloads to Applications, no longer switches a downloaded speech model back to the included Small model. Only the path that stopped working is repaired, and a custom voice-detection model is kept.
- Downloading a model no longer replaces a voice-detection model you chose yourself.
- A failed model download now shows the reason next to the Download button, in Settings and during setup.
- Choosing or downloading a model no longer reports that Steno switched to it when the change couldn't be saved. The current model stays in use and the reason is shown with the model controls.
- When a model download finishes while Settings has unsaved edits, the locked Save now explains that the download changed the saved speech model.
- A missing voice-detection model now shows a plain instruction, with a button to use the included model, instead of a developer command. A missing speech model or transcription tool at launch is now reported in Last activity instead of being replaced at once, and points to Settings > Speech model.
- Macs with an M1, M2 or M3 Ultra chip now get a speech model recommendation, and an M3 Ultra is no longer shown as a base M3.

#### Setup, permissions and Settings
- Permission status now updates when you return to Steno after changing access in System Settings, and a hands-free key that failed for missing access is set up again without Check again or a relaunch.
- Review settings on the Dictate tab now opens the page that fixes the problem: Permissions for missing access, Speech model for a model or transcription problem, Text output for an insertion problem, and the page you were saving when a save fails. Each Open Settings button opens the matching list in Privacy & Security.
- Launch at login is now saved as On only after macOS accepts it. If registration fails, the setting stays Off and Settings says why. If macOS needs your approval, Settings says so and offers to open Login Items. Turning Steno off in Login Items is now reflected in Settings.
- "Settings saved." now stays visible after a save instead of being replaced at once by "Running local transcription + local cleanup." Switching or downloading a model, and a dictation's result, are no longer replaced by that line either.
- The General settings control for the setup guide now says that the guide opens when you save, rather than "on next launch".
- Model buttons in Settings now name their model for VoiceOver and Voice Control, and the setup guide's Back, Set up later and Open Steno buttons can be activated by their visible names.

#### History and Insights
- In time zones where daylight saving skips midnight, such as Cairo, Havana and Santiago, the Insights calendar no longer shows empty days or drops today, and the current streak and active days are counted correctly.
- Insights and History now use the system's number and plural formatting, so counts read "1 session" instead of "1 sessions", large totals read "1M" instead of "1000K", and long totals show thousands separators. Insights labels its word count as words spoken, counted before cleanup, and History labels its count as words in the final text.

### Security
- Steno no longer types a dictation into a password or other secure field. It copies the transcript instead and says why. Before, this check applied only with nearby-text continuation on, which is off by default.
- A transcript Steno copies instead of typing into a password or other secure field is marked as concealed, so clipboard managers and clipboard history apps leave it out. It can still be pasted with Command-V.
- Auto-paste never puts a password back on the clipboard. When the clipboard held an item marked concealed, transient or auto-generated, such as a password copied from a password manager, the pasted transcript stays on the clipboard instead, so the password manager's own clearing isn't undone.
- Model downloads are now checked against the published file before they are installed. A download that doesn't match, such as a page returned by a network filter, is deleted, the current model stays in use, and Steno says what happened.
- Deleting a transcript from History now also removes it from the backup copy Steno keeps of the History file and from copies kept when the file couldn't be read in full. A kept copy too damaged to edit is left as it is, and Steno says that it still holds older text and that Delete all history removes it.
- Delete all history replaces the History file without first copying it into the backup copy, so a crash during the delete can't leave your transcripts on disk. If one kept copy can't be removed, Steno still removes the others before reporting the problem. The button is available even when no transcripts are listed, for example when the History file couldn't be read, and after deleting, Steno also clears the last transcript and dismisses a notice that offered one for copying.
- Recordings and transcript files left in the temporary folder after a crash or a force quit are now deleted the next time Steno starts.
- When transcription fails, the overlay and VoiceOver now give a short, plain message instead of the transcription tool's full log, which included file paths from your Mac. The full log goes to the diagnostic log, marked private.

### Tests
- Added tests that drive the Swift speech-engine client against the real helper. One fails if the command-line fallback answers instead of the helper, and one streams speech through the live client to a single final transcript. Before, only scripted stand-ins exercised this client.
- Cleanup tests now run at the confidence the recognizer typically reports, vocabulary tests use the same matcher as the app, and storage tests read the files back from disk after a failed load. The benchmark's cleanup stage now receives the recognizer's confidence and segments, as dictation does.
- Added structural tests for how both required CI gates are wired, and a check that security analysis uses the same pinned whisper.cpp revision as the runtime lock.
- Hosted recognition tests now use a thread count measured on the hosted runner, which cut CI validation from about 70 minutes to about 13 with identical recognized text. The preview build is uploaded before the slow native suites.
- Runs on `main` are no longer canceled by a newer push and always get full validation, including documentation-only commits. Dependency updates are checked monthly.
- Added a release rehearsal workflow that signs and notarizes without being able to publish, a pre-tag check of the version, build number, changelog date, bundle identifier and entitlements, and `scripts/check.sh` for running the package tests, app build and hosted tests locally.
- Stand-in helper processes used by tests now exit when orphaned, so an interrupted test run no longer leaves one running.
- Media pausing tests now state whether playback actually stopped, instead of treating an open audio output as playback. New tests cover media that was already paused, an app that keeps its audio output open without being a media player, a player that reports playback only through its media session, and a second dictation that begins while the first is still being released.

### Compatibility
- Steno 1.0.1 targets Apple silicon Macs running macOS 13 or later, as 1.0 did. Media pausing requires macOS 15 or later.
- History, settings and Insights data written by 1.0.1 are tested to remain readable by Steno 1.0.0. A hands-free key saved as Disabled reads as F18 there.

### Known issues
- Changing a transcription setting, such as the model or thread count, reloads the speech model. A dictation key pressed during that short reload is ignored.
- Media playing in Safari is not paused during dictation. Safari plays audio through a system helper process that Steno cannot yet tie to the app.
- If you resume media and then pause it again yourself during a single dictation, it may start playing when the dictation ends.
- Where macOS doesn't report each app's playback state reliably, which was seen on macOS 15 in testing, Steno relies on a weaker signal. There, a browser video paused less than about two seconds before dictating may resume when the dictation ends.

## [1.0.0] - 2026-09-17

[Download Steno 1.0.0](https://github.com/Ankit-Cherian/steno/releases/tag/v1.0.0). The Developer ID signed installer is notarized and includes the local speech model.

### Added
- Added GitHub Actions checks for package and app tests, native runtime behavior, security analysis, and downloadable preview installers. The release workflow signs and notarizes an approved build, records its source and installer checksum, and updates the default download after publication.
- Added a ribbon S app icon and transparent in-app mark, centered in the sidebar and used throughout onboarding.
- Added an optional live transcript that follows recording in a nonactivating overlay while preserving the completed recording as the source of final insertion.
- Added opt-in, bounded nearby-text continuation for insertion spacing and conservative casing, with editor identity revalidation and no persistence of surrounding text.
- Added Insights with a six-month activity calendar and private, on-device summaries for words, known recording time, estimated speaking speed, completed sessions, streaks, and frequently used applications. The per-session metadata is stored separately from transcript history and contains no transcript text or audio.
- Added a retained local Whisper context that communicates with a bundled helper over inherited process pipes, without opening a network listener.

### Changed
- Updated the GitHub Actions dependencies and removed duplicate validation runs for pull-request pushes.
- Reworked the README around the 1.0 interface with current native screenshots using sample data, and aligned source setup and contributor documentation with Steno 1.0.
- Unified Dictate, History, Insights, Settings, and onboarding around the Manuscript design, with clearer typography, quieter metadata, responsive reading layouts, and consistent navigation.
- Replaced the large Dictate control with a centered compact pill that reflects microphone access, listening, elapsed time, and transcription state, with configured shortcuts grouped beneath it.
- Redesigned the floating overlay as a bounded reading panel that grows downward, follows the current live hypothesis, and keeps Stop and Cancel controls stable. Long previews show a readable portion without changing final transcription.
- Preserved existing accent choices while using citron for new preferences; improved light-mode calendar contrast and light/dark overlay styling.
- Kept unsaved Settings drafts across navigation, with persistent Save changes and Discard actions, conflict feedback, and advanced engine diagnostics separated from routine setup.
- Clarified onboarding steps and readiness checks, History copy/recovery actions, and Insights metric labels; the six-month activity calendar keeps lifetime totals independent of its display range.
- Increased local transcript history capacity from 500 to 1,000 entries while keeping the separate usage ledger independent of transcript retention.
- Removed simulated audio meters and misleading shortcut hints; recording controls reflect the actual configured shortcuts and enabled modes.
- Retained transcription falls back to the existing local `whisper-cli` path when the helper is unavailable or fails. Cancellation stops the request; model, VAD, runtime, sleep/wake, or memory-state changes invalidate the retained context for a subsequent reload.
- Media interruption now sends semantic Pause and Play commands only to the exact application and process lineage that Steno verified was producing audio. Ambiguous ownership fails closed, and Steno never uses a global play/pause toggle fallback.
- Local cleanup is conservative by default: ambiguous phrases such as `question mark`, `open paren`, and `slash command` remain literal. Repair handling, punctuation preservation, and user lexicon replacements avoid inferring dictated-symbol intent; only explicitly selected Aggressive cleanup performs narrow filler removal.
- Benchmark results now carry reproducible input and runtime identity, including manifest, model, VAD, lexicon, and executable provenance.
- Direct-distribution builds package the retained-runtime helper and validate its local `whisper.cpp` dependency set alongside the app.

### Fixed
- Disabled automatic native backend discovery so the bundled runtime does not search for additional backend libraries.
- Fixed memory-allocation failure handling and integer arithmetic in the pinned native runtime.
- Passed cancellation through native encoder and decoder work, and limited voice-activity detection workers to the CPUs available.
- Moved helper pipe reads off Swift’s cooperative executor and preserved remaining pipe output during process termination.
- Kept editor preparation tied to its dictation session when cancellation overlaps setup.
- Marked preference errors and application identities in media diagnostics as private in unified logs.
- Fixed unwanted repeated text such as "Terms, Terms, Terms" appearing without corresponding speech. The retained Whisper helper checks acoustic support and corroborates suspected repetitions with a prompt-free decode while preserving deliberately dictated words.
- Reject incomplete or malformed capture WAVs before recognition so unfinished audio cannot produce an insertion or history entry.
- Treat failed voice-activity detection as a transcription failure instead of accepting an invalid speech mask.
- Skip provisional recognition when voice activity detection confirms that newly appended audio is silent; final transcription remains unchanged.
- Route on-screen Stop through the active recording mode so both press-to-talk and hands-free captures end correctly.
- Prevent medium and long overlay text from clipping through line-aware sizing, and bound layout work for unusually long hypotheses.
- Hardened capture start, cancellation, overlap, rapid restart, and shutdown so stale asynchronous work cannot resume media or modify a newer dictation session.
- Improved session teardown and insertion ownership so recording resources close promptly and completed text is inserted or persisted at most once through the active session.
- Kept media that was already paused unchanged and resumed only media that Steno itself verified it paused.

### Tests
- Added full-source Swift, C++, and workflow security analysis. Reviewed findings are bound to their exact source and report details; changed or unreviewed high-severity findings still block the security gate.
- Added native allocation-failure checks, backend-discovery regression coverage, and an upload/download check for release artifacts. Hosted inference checks use CPU execution; native Metal and real-device acceptance remain separate.
- Added shared C++ decision tests, real-inference scoring controls, vocabulary-prompt protocol checks, and opt-in retained-helper tests across preview modes, cleanup, insertion, and history. Verification metadata is covered without making it part of saved transcripts.
- Added focused coverage for Settings drafts and conflicts, recording Stop behavior, overlay layout and revisions, and synthetic app states.
- Expanded automated package and hosted macOS coverage for retained-runtime lifecycle and fallback behavior, exact-process media ownership, cancellation and rapid-restart races, conservative cleanup, insertion ownership, helper packaging, and dependency validation.

### Removed
- Removed the temporary three-design selection from the app; Manuscript is the single interface.

### Compatibility
- Steno 1.0 targets Apple silicon Macs running macOS 13 or later. The minimum-OS installation and full manual acceptance matrix have not been completed; Intel Macs are not supported.

### Known issues
- Voice-activity detection can omit words in quiet speech after a long silent lead-in. A separate experimental correction is deferred and is not included in 1.0; the retained limitation remains documented for the release decision.
- The legacy CLI fallback does not include the retained helper's prompt-verification correction. A separate small.en control can mistake deliberately spoken "Terms" for "Churns"; that recognition limitation is deferred from this bug closeout.

## [0.2.0] - 2026-04-21

### Added
- Added a formal release-eval workflow with repo-level `scripts/run-release-eval.sh` and `scripts/run-smoke-benchmark.sh` entrypoints.
- Added a self-contained direct-distribution workflow that bundles a local `whisper.cpp` runtime and model into the app and packages Steno as a DMG-ready macOS app.
- Added bundled `small.en` as the default first-run model in the downloadable build, with in-app downloads for `medium.en` and `large-v3-turbo` surfaced through onboarding and Settings.
- Added a compatibility matrix keyed by Apple silicon chip class and unified memory so model recommendations are backed by explicit support tiers instead of generic hardware advice.
- Added richer whisper transcript ingestion, including segment timing/confidence metadata and prompt steering assembled from language hints, app context, and hot terms.
- Added appearance preferences for accent selection, atmosphere intensity, color mode, and Record hero style.
- Added compact cancel controls across the redesigned in-app recorder and floating overlay surfaces.

### Changed
- Rebuilt the macOS app shell with a custom window surface, bespoke title bar, segmented navigation, and a redesigned stage background.
- Redesigned the Record tab around `pill` and `ring` hero styles, richer listening/idle/transcribing states, inline level meters, and a rebuilt transcript dock.
- Redesigned the History tab with grouped transcript rows, stronger selection states, inline copy/paste actions, and a dedicated preview pane.
- Redesigned Settings with a broader card-based layout, improved permissions and engine surfaces, and a dedicated Appearance section.
- Refreshed onboarding to match the redesigned shell and local-first product story.
- Reworked the recording overlay into a waveform-based floating panel with animated bars, terminal-state icons, accent-aware styling, and compact cancellation.
- Refreshed the macOS app icon to the new app logo.
- Updated hardware/model setup guidance in the docs so canonical local models and recommendation tiers are explained consistently across the repo.
- Benchmark reporting now separates smoke fixtures from release-signoff evidence, records hardware provenance, and uses coordinator stop-to-insert timing for release-tier latency gates.

### Fixed
- Hardened prompt contamination handling so prompt-echo-like transcripts are treated as no-speech before cleanup, insertion, or history persistence.
- Tightened local cleanup recovery and repair-aware cleanup behavior for natural self-corrections such as `scratch that`, `never mind`, `I mean`, `actually`, and conservative utterance-initial `no`.
- Preserved literal counterexamples like `No, thanks.` and `No, maybe later.` while improving repair resolution.
- Fixed command-line parsing so repeated `--extra-arg` values that themselves start with dashes are preserved during release-eval and VAD-backed runs.
- Reduced release-eval latency tail issues enough for the exact `m5-pro / 64GB / large-v3-turbo` row to pass the canonical 0.2 release-signoff run.
- Disabled broad background dragging on the custom title-bar window so Record / History / Settings tab clicks register reliably.
- Improved title-bar and overlay accent behavior so the selected accent is applied consistently instead of falling back to a fixed blue treatment.
- Switched transcript timestamps to a 12-hour `AM/PM` presentation.
- Updated the Record surface to reflect the configured Whisper model instead of hardcoding `small.en`.
- Improved local `whisper.cpp` path repair across checkout/worktree layouts.
- Prevented disabled Launch at login from showing a warning on cold launch when no ServiceManagement change was requested.
- Preserved valid custom `whisper-cli` and Whisper model paths when the optional VAD model is missing.

### Tests
- Expanded benchmark and release-eval coverage for raw/pipeline/coordinator metrics, signoff thresholds, evidence tiers, timing breakdowns, and coverage-aware `not_evaluable` reporting.
- Added regression coverage for rich whisper JSON parsing, prompt/suppress argument forwarding, prompt-echo no-speech gating, compatibility-matrix matching, repair-aware cleanup, and confidence-aware ranking.
- Added targeted tests for repair phrases, literal-preservation counterexamples, command-line argument preservation, and compact overlay hit-testing.
- Added regression coverage for launch-at-login mutation decisions and custom runtime path repair with a missing VAD model.

## [0.1.10] - 2026-03-17

### Changed
- Settings cards now stretch to full width for consistent alignment across all sections.
- Replaced the insertion priority drag list with a grouped container using compact reorder controls and internal dividers.
- Cleanup style picker rows use fixed-width label columns for consistent alignment across all four pickers.
- Engine file-path fields use monospaced type with middle truncation for readability.
- Tightened spacing between entry rows in word corrections and text shortcuts.
- Grouped helper captions closer to their associated controls in recording and media sections.
- Added a divider above Save & Apply for clearer separation from settings content.
- Recording mic button now uses a two-ring staggered ripple pulse, a softer diffuse glow shadow, and a larger button size to better fill the Record tab.
- Mic button responds to presses with a spring scale-down for tactile feedback.
- Replaced the classic status-dot overlay with a waveform capsule featuring animated frequency bars, gradient fills, layered shadows, and SF Symbol icons for terminal states.
- Overlay auto-dismiss extended from 1.5 seconds to 2.0 seconds for better readability of result states.
- Overlay entrance uses staggered bar scale-up and a staged text fade for smoother first-show animation.
- Added a brief green background flash on successful text insertion for clearer confirmation feedback.
- Removed the non-functional expand/collapse chevron from history transcript rows; tap the text directly to expand or collapse.
- Global hands-free key picker now includes F1–F12 alongside the existing F13–F20 options, so MacBook users can assign their built-in function keys without an external keyboard.
- Hands-free key picker sections labeled by keyboard type with updated setup guidance.
- Onboarding feature tour now shows a generic hands-free setup tip instead of a hardcoded key name.

## [0.1.9] - 2026-03-11

### Changed
- Added a repository acknowledgment for `whisper.cpp` and a dedicated `THIRD_PARTY_NOTICES.md` file with the upstream MIT notice.

### Fixed
- Updated the in-app `Test Setup` check to launch `whisper-cli` with the same dynamic-library environment as real dictation, so local whisper.cpp builds validate correctly from Settings.
- Surfaced stderr when the setup check fails, making local whisper.cpp configuration errors easier to diagnose.

## [0.1.8] - 2026-03-11

### Changed
- Enabled whisper.cpp voice activity detection when a VAD model is available and kept the derived VAD model path aligned with the selected Whisper model.
- Surfaced VAD setup guidance in onboarding, settings, and setup docs so silence and background-noise suppression are easier to configure correctly.
- Balanced local cleanup now preserves intentional uses of "you know" while still removing filler cases and press-to-talk starts capture before optional media interruption to avoid clipping the first words.

### Fixed
- Added a no-speech session path and overlay state so empty captures do not insert junk text.
- Stripped known whisper artifact markers before insertion and history persistence.
- Tightened macOS main-actor shutdown, overlay, and MediaRemote callback paths to keep the app stable under Swift 6/Xcode concurrency analysis.

### Tests
- Added regression coverage for artifact stripping, no-speech gating, VAD flag forwarding/model-path sync, and contextual "you know" cleanup and ranking.

## [0.1.7] - 2026-03-03

### Changed
- Hardened hotkey lifecycle and shutdown behavior to avoid late callback execution during stop/quit, including idempotent teardown and eager overlay window warm-up.
- Updated synthetic event routing so insertion and paste remain configurable through `STENO_SYNTH_EVENT_TAP`, while media keys use a dedicated tap resolver with HID as the default.
- Improved subprocess execution reliability by streaming pipe output during process lifetime, adding cancellation escalation safeguards, and caching whisper process environment setup at engine initialization.
- Optimized local cleanup and replacement paths by precompiling reusable regexes, caching lexicon/snippet regexes with cache invalidation on mutation, and preserving longest-first lexicon ordering as an explicit invariant.
- Reduced history persistence overhead by removing pretty-printed JSON output formatting.

### Fixed
- Restored reliable media pause/resume behavior during dictation by routing media key posting through a dedicated HID-default tap path.
- Prevented event-tap re-enable thrash with debounce handling after timeout/user-input tap disable events.
- Added defensive teardown behavior for overlay timers and hotkey monitor resources during object deinitialization.
- Prevented potential deadlocks and cancellation stalls in process execution paths when child processes ignore graceful termination.

### Tests
- Added media key tap routing regression coverage for default, override, and invalid environment values.
- Hardened cancellation regression coverage to verify bounded completion when subprocesses ignore `SIGTERM`.

## [0.1.6] - 2026-03-03

### Added
- Added `Steno/Steno.entitlements` and wired entitlements via `project.yml` for microphone access and DYLD environment behavior needed by local `whisper.cpp` builds.
- Added `StenoKitTestSupport` as a dedicated package target for test doubles used by `StenoKitTests`.

### Changed
- Updated insertion transport internals to use private event source state, async pacing (`Task.sleep`), and best-effort caret restoration after accessibility insertion.
- Updated permission and window behavior paths to be more predictable on macOS 13/14+, including safer main-window targeting and refreshed input-monitoring recheck flow.
- Moved persistent storage fallbacks for preferences/history to `~/Library/Application Support` (instead of temp storage) and reduced path visibility in logs.
- Updated app activation and SwiftUI `onChange` call sites to align with modern macOS APIs.

### Fixed
- Audio capture now surfaces recorder preparation/encoding failures and cleans temporary files on early failure paths.
- MediaRemote bridge teardown now drains callback queue before unloading framework handles.
- Overlay status-dot color transitions now animate through Core Animation transactions and respect live accessibility display option updates.
- Improved lock/continuation safety documentation in cancellation-sensitive concurrency paths.

### Removed
- Removed dead `TokenEstimator` utility.
- Removed production-exposed test adapter definitions from `StenoKit` main target and relocated them to `StenoKitTestSupport`.

## [0.1.5] - 2026-02-28

### Added
- Refreshed macOS app icon artwork in `Steno/Assets.xcassets/AppIcon.appiconset`.

### Changed
- Pivoted cleanup to local-only. Steno now runs transcription and cleanup fully on-device with no cloud cleanup mode.
- Removed API key onboarding/settings flow and cloud-mode status messaging to simplify setup and avoid mixed local/cloud behavior.
- Settings now use a draft-and-apply flow to avoid mutating preferences during view updates.
- Press-to-talk now attempts media interruption before starting audio capture.

### Fixed
- Media interruption detection now requires corroborating now-playing data before trusting playback-state-only signals. This prevents false `notPlaying` decisions when MediaRemote returns fallback state values with missing playback rate (including browser `Operation not permitted` probe paths).
- Weak-positive playback signals now require a short confirmation pass before sending play/pause, reducing phantom media launches when no audio is active.
- Preserved unknown-state safety behavior so playback control is skipped when media state is not trustworthy.

### Removed
- Remote cleanup integration and related cleanup wiring.
- Cloud budget and model-tier plumbing (`BudgetGuard`, cloud cleanup decision types, and cloud-only tests).

### Breaking for StenoKit Consumers
- `CleanupEngine.cleanup` removed the `tier` parameter.
- `CleanTranscript` removed `modelTier`.
- Cloud cleanup engines and budget types were removed from the package surface.

### Notes
- This release consolidates the media interruption hotfix work and local-only cleanup pivot into one tagged release (`v0.1.5`).

## [0.1.2] - 2026-02-23

### Added
- First-pass macOS app icon set in `Steno/Assets.xcassets/AppIcon.appiconset` with a stenography-inspired glyph

### Removed
- Tracked generated Xcode project files (`Steno.xcodeproj/*`) from source control

## [0.1.1] - 2026-02-21

### Added
- Benchmark tooling in `StenoKit` via `StenoBenchmarkCLI` and `StenoBenchmarkCore` (manifest parsing, run orchestration, scoring, report generation, and pipeline validation gates)
- Local cleanup candidate generation and ranking (`RuleBasedCleanupCandidateGenerator`, `LocalCleanupRanker`, and `CleanupRanking`)
- Polished README screenshots (`assets/record.png`, `assets/history.png`, `assets/settings-top.png`, and `assets/settings-bottom.png`)

### Changed
- Rule-based cleanup flow now integrates ranking-focused post-processing refinements for better transcript quality
- Onboarding and settings screens use clearer plain-language copy for first-run setup and configuration
- `README.md`, `QUICKSTART.md`, and `CONTRIBUTING.md` were reworked for clearer user and contributor onboarding

### Fixed
- Balanced filler cleanup preserves meaning-bearing uses of "like"
- Media interruption handling avoids phantom playback launches from stale/weak-positive playback signals

### Removed
- Security audit workflow and related badge from repository CI/docs

### Tests
- Expanded benchmark validation tests for scorer/report/pipeline gates
- Added cleanup accuracy and ranking behavior coverage
- Added media interruption regression coverage for stale signal handling
