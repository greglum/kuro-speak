# Prompt Dictation

English dictation for coding-agent prompts on Mac, with a keyboard for iPhone and iPad. The apps use Apple's on-device SpeechAnalyzer. The first run may download English speech assets.

## Mac

Press Control–Option–Space to start, then press it again to finish. The menu bar icon tracks recording and transcription. Grant microphone permission, then enable Accessibility from the app menu for insertion. The app pastes into the starting field if it can confirm the field and selection still match. Otherwise, use **Copy Transcript** in the menu. Insertion uses the system clipboard and leaves the transcript there for manual recovery. Send the prompt yourself when it is ready.

## iPhone and iPad

In **Settings → General → Keyboard → Keyboards**, add Prompt Dictation and enable **Allow Full Access**. Open Prompt Dictation and choose **Start Keyboard Session**. Switch to a supported text field and choose Prompt Dictation using the globe key. Tap **Dictate**, **Finish**, then **Insert**. The keyboard works as a basic English keyboard between dictations.

The app owns the microphone. iOS shows microphone use while the session is active. Use **End Keyboard Session** to release it immediately. Idle sessions end after five minutes. Calls and other audio interruptions can end the session. iOS uses the system keyboard for secure fields, and individual apps can disable third-party keyboards.

Audio is collected into a temporary file only while recording. The recorder deletes it after transcription or cancellation. The keyboard and app pass the latest result through their local App Group. It is cleared on insertion, discard, timeout, session end, or the next app launch. The app has no account, cloud transcription, or saved history. The current cleanup uses Apple's transcription punctuation and trims surrounding whitespace.

## Build

Requires Xcode with the macOS 26 and iOS 26 SDKs and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
xcodegen generate
open PromptDictation.xcodeproj
```

Select the **PromptDictationMac** scheme for the menu bar app. For a physical iPhone or iPad, select **PromptDictationMobile** and configure a development team and matching App Group capabilities for the app and keyboard targets. Developers using another Apple team need their own unique bundle IDs and an App Group identifier shared by both targets and `Shared/KeyboardSession.swift`.

The GitHub Actions workflow builds the Mac app and the iOS simulator app and keyboard. A signed physical device is needed to verify switching apps, background recording, interruptions, and keyboard insertion.
