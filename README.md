# Kuro Speak

On-device English dictation for Mac, iPhone, and iPad. Speak into messages, documents, and other apps where you type. The apps use Apple's on-device SpeechAnalyzer. The first run may download English speech assets.

## Mac

Press Control–Option–Space to start, then press it again to finish. The menu bar icon tracks recording, transcription, and any transcript waiting to be copied; the shortcut beeps during transcription or when a transcript is waiting. Choose **Cancel Recording** to stop preparation or discard the current recording, or **Cancel Transcription** to stop transcribing. If microphone permission was denied, **Open Microphone Settings** appears in the menu. If the shortcut is unavailable, use **Record to Copy** in the menu, then finish and copy the transcript. Grant microphone permission, then enable Accessibility from the app menu for insertion. The app rechecks the original field and selection before attempting insertion. If direct insertion is unavailable and the clipboard has stayed the same, it asks the original app to paste. If delivery is unsafe or uncertain, use **Copy Transcript** in the menu. Clipboard output stays on this Mac, and automatic paste writes are marked transient for clipboard managers. Send the prompt yourself when it is ready.

The Mac app keeps transcripts waiting to be copied in memory for up to 45 seconds before clearing them.

## iPhone and iPad

In **Settings → General → Keyboard → Keyboards**, add Kuro Speak and enable **Allow Full Access**. Use **Open Settings** in the app's setup section to jump to Settings. Open Kuro Speak and choose **Start Keyboard Session** (or **Cancel** while preparing). Switch to a supported text field and choose Kuro Speak using the globe key. Tap **Dictate**, **Finish**, then **Insert**. Use **Cancel** in the keyboard or **Cancel Recording** in the app to discard an utterance while keeping the session active, or **Cancel Transcription** to stop transcribing. The keyboard's Return key shows the host field's label, such as Search or Send. The keyboard works as a basic English keyboard between dictations.

The app owns the microphone. iOS shows microphone use while the session is active. Use **End Keyboard Session** to release it immediately and clear any active transcript. Idle sessions end after five minutes. Uncopied and recovered transcripts stay in memory for up to 45 seconds (or clear on resume if iOS suspended the app); tapping **Insert** briefly writes the transcript to a temporary local App Group handoff file that is deleted when claimed, discarded, expired, or when the session ends. Calls, route losses, and other audio interruptions end the session while keeping a finished transcript, or letting an in-progress transcription finish, for that same 45-second recovery in the app. Wait for any in-progress transcription, or copy or discard a recovered transcript, before starting a new session. iOS uses the system keyboard for secure fields, and individual apps can disable third-party keyboards.

Audio is collected into a temporary file only while recording. The recorder deletes it after transcription or cancellation and checks for abandoned recordings on launch. The app briefly hands an authorized result to the keyboard through the local App Group. If insertion is unconfirmed, the app keeps the result in memory for up to 45 seconds for manual copy or discard. The app has no account, cloud transcription, or saved history. The current cleanup uses Apple's transcription punctuation and trims surrounding whitespace.

## Build

Requires Xcode with the macOS 26 and iOS 26 SDKs and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
xcodegen generate
open PromptDictation.xcodeproj
```

Select the **PromptDictationMac** scheme for the menu bar app. For a physical iPhone or iPad, select **PromptDictationMobile** and configure a development team and matching App Group capabilities for the app and keyboard targets. Developers using another Apple team need their own unique bundle IDs and an App Group identifier shared by both targets and `Shared/KeyboardSession.swift`.

## Verify

GitHub Actions compiles the Mac app, the iOS simulator app and keyboard, and the iOS device build without signing. On a supported Mac, run `sh scripts/check-local-speech.sh` for configuration and clipboard privacy checks, audio tap isolation, abandoned-recording cleanup, empty/silent recording rejection, keyboard-session command, clear, and monotonic expiry checks, and synthetic English speech checks (pass `--offline` to run the fast non-speech checks without downloading Apple speech assets). The first full run may download Apple speech assets.

- **Mac:** Dictate a synthetic prompt into a coding-agent editor. Switch the app, field, or selection during the next dictation and check that the transcript stays available without being inserted in the new destination.
- **Signed iPhone or iPad:** Enable the keyboard and Full Access, start a session, then dictate and insert into another app. Confirm that **End Keyboard Session** releases the microphone, that idle expiry ends the session and requires starting a new one, and that an audio interruption or route loss ends the session while keeping a finished transcript, or finishing an in-flight transcription, in the app for up to 45 seconds. Turn off Full Access and check that ordinary typing and keyboard switching still work.
