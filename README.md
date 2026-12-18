# Kuro Speak

Kuro Speak 1.0.0 is a menu bar dictation app for macOS 26 Tahoe. It also includes an iOS 26 companion app and keyboard. Speech recognition runs on the device. Apple may download speech files for the selected language before the first recording.

## Install on your Mac

There is no signed download yet, so build from source. You need an Apple silicon Mac on macOS 26, Xcode with the macOS 26 SDK (tested with Xcode 27.3), and XcodeGen (`brew install xcodegen`). Open Xcode once to finish setup, then select it in **Xcode > Settings > Locations > Command Line Tools**.

```sh
git clone https://github.com/greglum/kuro-speak.git
cd kuro-speak
sh scripts/build-mac-app.sh
open "build/Kuro Speak.app"
```

The script builds a Release copy signed ad hoc at `build/Kuro Speak.app`. Drag it to Applications to keep it. It runs in the menu bar, with no Dock icon. Setup Guide opens on first launch. After a rebuild, remove Kuro Speak from **Privacy & Security > Accessibility** and add it again.

## Dictate on Mac

1. Open **Setup Guide** from the menu bar. Its three steps cover permissions and privacy, language and shortcut preferences, and a practice field.
2. Focus a text field and press **⌃⇧Space**. **Toggle** mode starts on one press and finishes on the next. In **Hold** mode (**Hold to Talk** in Setup Guide), release after holding for at least 250 ms to finish. A shorter tap behaves like Toggle. Press **Escape** during recording when the HUD shows the Escape hint, or click **Cancel**.
3. Kuro Speak inserts into the original field if it still matches. It tries Accessibility insertion first where supported, then uses Cmd-V when appropriate. Recognized terminals use Cmd-V for single-line text and offer manual copy for multiline text. **Record to Copy** in the menu bar starts without an insertion target.

The floating Liquid Glass HUD leaves the editor focused. It shows the timer, input level, and an optional live transcript from the streaming `SpeechAnalyzer`. If insertion fails or needs confirmation, use **Copy** or **Dismiss**, or **Retry** when offered. Focus the intended field before retrying. The pending transcript expires after 45 seconds.

Open **Settings** from the menu bar with **⌘,**. Use **General** to change the global shortcut, trigger mode, or the live transcript in the HUD. **Audio & Language** lists input devices and supported on-device languages. **Text & Dictionary** has custom vocabulary, multiline snippets, filler removal (English only), sentence capitalization, and a field to try your rules on typed text. Optional Apple Foundation Models cleanup adjusts punctuation and casing when the on-device model is available. A guard checks word order and protected technical terms before accepting a rewrite.

## Permissions and privacy

- **Microphone** enables recording. **Accessibility** lets Kuro Speak check the destination and insert text across apps. You can record and copy without Accessibility. Secure Input can block the shortcut and prevents automatic insertion into a protected target.
- **Clipboard Restore**, on by default, puts your clipboard back 500 ms after a paste (200 to 2000 ms in **History & Privacy**). It skips protected or unsupported data and any newer clipboard write. Use **Copy** to keep a transcript on the clipboard.
- Audio, transcription, and optional cleanup stay on the device. Recent Mac transcripts stay in memory unless you turn on **Save history across restarts**; turning it off deletes the file. The iOS companion uses temporary audio files and keeps no history.

## Build and verify

The full check also needs the iOS 26 platform in Xcode and Python 3.

```sh
sh scripts/verify.sh --offline
```

It builds all targets without signing and runs the source, privacy, and fixture checks. Without `--offline` it also transcribes a spoken sentence on the device, which may download Apple's speech files.

## Set up the iPhone keyboard

The iPhone app and keyboard have not yet been tested on a signed device. Use your own bundle IDs and one App Group for `PromptDictationMobile` and `PromptDictationKeyboard` in `project.yml` and `Shared/KeyboardSession.swift`. Sign both targets and run the mobile scheme on a connected iPhone.

In **Settings > General > Keyboard > Keyboards**, add **Kuro Speak** and turn on **Allow Full Access** for local sharing with the companion. In the app, tap **Start Keyboard Session**. Switch to the Kuro Speak keyboard in a text field to dictate and insert. The companion holds the mic until you end the session, it expires, or audio is interrupted. **Text & Dictionary** in the companion sets filler removal, capitalization, and custom rules.

## Manual smoke checks

- On Mac, dictate into a focused field. Change focus during a second recording and check that the new field stays untouched, then try **Retry**. Check **Copy** and **Escape**.
- In a terminal, check that single-line text pastes without submitting and a multiline snippet is offered to copy. Check that clipboard restore skips a newer clipboard write.
- On a signed iPhone, insert in another app, end the session, and check that the orange mic indicator clears. Check the keyboard at an Accessibility text size.

## License

MIT. See [LICENSE](LICENSE). The Kuroform dependency is also MIT. See [Design](DESIGN.md) and [Developer handoff](HANDOFF.md).
