# Kuro Speak Desktop 1.0 handoff

Version 1.0.0 uses Swift 6 and the `Shelfwake` package (`project.yml`) for `PromptDictationMac` (macOS 26) and `PromptDictationMobile` with `PromptDictationKeyboard` (iOS 26).

## Desktop flow

- `Mac/PromptDictationMac.swift` owns the `MenuBarExtra`. `Mac/MacDictation.swift` coordinates capture, delivery, recovery expiry, and history. `Mac/DictationHotKey.swift` registers Carbon press/release hotkeys and Escape during recording.
- `Mac/MacDictationSession.swift` connects capture, transcription, cleanup, and delivery. `Mac/SpeechAssets.swift` resolves locales and manages asset reservations and downloads. `Mac/StreamingSpeech.swift` downmixes multichannel PCM, converts formats, and collects speech results.
- `Mac/MacAudioCapture.swift` runs the engine, streams copied PCM buffers, and measures input level. `Mac/AudioInputDevices.swift` lists inputs and resolves device UIDs.
- `Mac/InsertionTarget.swift` rechecks PID, window, field, and target kind, including selection for direct Accessibility (AX) insertion. It uses AX if possible, else Cmd-V (single-line in terminals). `Mac/ClipboardRestore.swift` handles snapshots, restore, and copy. `Mac/ExplicitCopyDecision.swift` sets copy feedback.
- `Mac/MacSettings.swift` stores preferences under `kuroSpeak.*` in `UserDefaults`, including dictionary rules, and manages launch at login. `Mac/DictationHistory.swift` owns recent transcripts. `Mac/TranscriptRewriter.swift` runs optional punctuation and casing cleanup after deterministic polish, skipped for terminals.
- `Mac/PermissionStatus.swift` monitors permissions and Secure Input. `Mac/WindowHost.swift` hosts `Mac/SettingsView.swift`, `Mac/RecentHistorySettings.swift`, and `Mac/DictionaryRulesSettings.swift`; `Mac/ShortcutRecorderField.swift` captures shortcuts; the Setup Guide is `Mac/OnboardingView.swift`. `Mac/DictationHUD.swift` owns the non-activating panel. `Mac/DesignTokens.swift` adapts `Color.shelfwake` tokens.

## Shared code and iOS

- `Shared/DictationError.swift` holds shared errors. `Shared/LocalDictation.swift` is the iOS `DictationMicrophone` and `LocalSpeech` flow for temporary `.caf` capture and English transcription. `Shared/TranscriptPolish.swift` supplies Mac and iOS companion vocabulary, snippets, filler removal, capitalization, and rule storage. `Shared/DictionaryRuleEditing.swift` shares rule fields.
- `iOS/PromptDictationMobile.swift` hosts the UI and links to `iOS/CompanionTextSettingsView.swift`. `iOS/CompanionTextPreferences.swift` stores companion `kuroSpeak.*` polish rules in local `UserDefaults.standard`, outside the App Group. `iOS/MobileDictation.swift` owns mic sessions, transcription, single-pass polish, recovery, and keyboard delivery. `Keyboard/DictationKeyboard.swift` lays out the UIKit keys. `Keyboard/KeyboardDictationSession.swift` sends commands and checks the active document and delivery claim before insertion.
- `Shared/KeyboardSession.swift` uses protected, backup-excluded App Group files with session tickets and expiring one-use claims. The companion owns the mic. The keyboard needs Full Access for the shared container.

## Privacy boundaries

- Audio and transcripts stay on-device with `SpeechAnalyzer` and `SpeechTranscriber`. Apple may download language assets through `AssetInventory`. The app targets use no network client. The local source gate rejects the network APIs listed in `scripts/check-config-and-privacy.py`.
- History stays in memory by default. Opt-in Mac persistence writes `history.json` in Application Support. The directory is set to `0o700`, the file to `0o600`, and both to `isExcludedFromBackup`. Turning persistence off removes the file, with best-effort blanking if deletion fails.
- Pasteboard snapshots bail out on transient, concealed, auto-generated, promise, unsupported or oversized items, or reads that need permission. Paste can still proceed. Automatic paste writes a transient, host-only item and restores only if the change count still matches. Explicit Copy uses `ClipboardRestore.copyExplicit`. Companion copy uses `.localOnly`.
- `TranscriptRewriter` uses Apple's on-device Foundation Models only when enabled and available. `RewriteGuard` checks word by word: plain words allow case and punctuation edits, protected tokens allow only a trailing mark, and multiline text is skipped. On rejection, the deterministic polish result is kept.
- `PermissionMonitor` surfaces Secure Input and delivery checks it again at the target boundary. Swift 6 SIL checks require nonisolated capture taps and reject actor executor checks in emitted closures for both audio paths.

## Verification

- `python3 -B scripts/check-config-and-privacy.py .` checks App Group and target configuration via `scripts/check_project_config.py`, generated metadata when present, clipboard privacy, forbidden APIs, and source and Markdown limits.
- `sh scripts/check-local-speech.sh --offline` runs `scripts/check-config-and-privacy.py`, `scripts/check_privacy_gate_tests.py`, both SIL checks, `scripts/CheckMacDesktop.swift`, `scripts/CheckRewriteGuard.swift`, and `scripts/CheckMacClipboard.swift` (settings, tokens, downmix, history, shortcut, rewrite, pasteboard, HUD, windows, permissions, recovery), and the offline cases in `scripts/CheckLocalSpeech.swift` (recording cleanup, keyboard transport, companion preferences). It also runs `scripts/CheckTranscriptPolish.swift`.
- `sh scripts/verify.sh --offline` checks shell syntax, generates the project, builds unsigned Mac, iOS simulator, and generic iOS device targets, then runs the offline checks above. `sh scripts/verify.sh` adds speech asset preparation, empty and silent audio checks, and transcription of a synthetic English sentence.
- `.github/workflows/build.yml` generates the project and runs the three unsigned builds on macOS 26 for pushes to main and pull requests. The local scripts cover the privacy gate and fixtures.

## Next milestone

Provision and sign the companion app and keyboard extension on a connected iPhone, then verify end-to-end dictation, polish rule editing, insertion in another app, and session teardown on device.
