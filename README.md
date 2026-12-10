# Kuro Speak

Kuro Speak 1.0.0 is a menu bar dictation app for macOS 26 Tahoe. It also includes an iOS 26 companion app and keyboard. Speech recognition runs on the device. Apple may download speech files for the selected language before the first recording.

## Dictate on Mac

1. Open **Setup Guide** from the menu bar. Its three steps cover permissions and privacy, language and shortcut preferences, and a practice field.
2. Focus a text field and press **⌃⇧Space**. **Toggle** mode starts on one press and finishes on the next. In **Hold** mode (**Hold to Talk** in Setup Guide), release after holding for at least 250 ms to finish. A shorter tap behaves like Toggle. Press **Escape** during recording when the HUD shows the Escape hint, or click **Cancel**.
3. Kuro Speak inserts into the original field if it still matches. It tries Accessibility insertion first where supported, then uses Cmd-V when appropriate. Recognized terminals use Cmd-V for single-line text and offer manual copy for multiline text. **Record to Copy** in the menu bar starts without an insertion target.

The floating Liquid Glass HUD leaves the editor focused. It shows the timer, input level, and an optional live transcript from the streaming `SpeechAnalyzer`. If insertion fails or needs confirmation, use **Copy** or **Dismiss**, or **Retry** when offered. Focus the intended field before retrying. The pending transcript expires after 45 seconds.

Open **Settings** from the menu bar with **⌘,**. Use **General** to change the global shortcut, trigger mode, or the live transcript in the HUD. **Audio & Language** lists input devices and supported on-device languages. **Text & Dictionary** has custom vocabulary, multiline snippets, filler removal (English only), sentence capitalization, and a field to try your rules on typed text. Optional Apple Foundation Models cleanup adjusts punctuation and casing when the on-device model is available. A guard checks word order and protected technical terms before accepting a rewrite.

## Permissions and privacy

- **Microphone** enables recording. **Accessibility** lets Kuro Speak check the destination and insert text across apps. You can record and copy without Accessibility. Secure Input can block the shortcut and prevents automatic insertion into a protected target.
- **Clipboard Restore** is optional. Paste fallback uses the local clipboard. Restore is enabled by default with a 500 ms delay, adjustable from 200 to 2000 ms in **History & Privacy**. It skips snapshots that need a permission prompt or contain protected or unsupported data, and restores only if the clipboard still holds the app's write. Use an explicit **Copy** action when you want the transcript on the clipboard.
- Mac audio streams in memory. Transcription and optional model cleanup stay on-device. Recent Mac transcripts stay in memory by default. Turn on **Save history across restarts** to keep them on disk. Turning it off deletes the saved history, or blanks the file if deletion fails. The iOS companion uses temporary audio files and keeps no saved history.

## Build and verify

Use Xcode with the macOS 26 and iOS 26 SDKs, Python 3, and XcodeGen (`brew install xcodegen`). Run from the repository root.

```sh
sh scripts/verify.sh --offline
sh scripts/verify.sh
```

Both commands generate the Xcode project, build the Mac app and the iOS app with its keyboard for simulator and device targets without signing, and run source checks and fixtures. The full run adds the on-device English speech fixture and may download Apple's speech files.

## Set up the iPhone keyboard

Generate the project with `xcodegen generate --spec project.yml`. For a different Apple team, use unique bundle IDs and the same App Group for `PromptDictationMobile` and `PromptDictationKeyboard` in `project.yml` and `Shared/KeyboardSession.swift`. Provision both targets for that group, sign them with your development team, and run the mobile scheme on a connected iPhone.

In **Settings > General > Keyboard > Keyboards**, add **Kuro Speak** and turn on **Allow Full Access** for local sharing with the companion. In the app, tap **Start Keyboard Session**. Switch to the Kuro Speak keyboard in a text field to dictate and insert. The companion holds the mic until you end the session, it expires, or audio is interrupted. Use **Text & Dictionary** in the companion app to configure local filler removal, capitalization, and custom rules.

## Manual smoke checks

- On Mac, dictate into a focused field with Accessibility enabled. Change focus on a second recording and check that the new field stays untouched. Focus the intended field and try **Retry**. Check **Copy** and **Escape** on separate recordings.
- In a terminal draft, try a single-line dictation and a multiline snippet. Check that the first pastes without submitting and the second is available to copy. Try clipboard restore with plain text and then with a newer clipboard write made during the restore delay.
- On a signed iPhone build, dictate and insert in another app. End the keyboard session in Kuro Speak and check that the orange mic indicator clears. At an Accessibility Dynamic Type size, check the keyboard with the globe key shown and hidden for overlap or clipping in the Space and Return row.

See [Design](DESIGN.md) and [Developer handoff](HANDOFF.md).
