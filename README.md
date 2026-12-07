# Kuro Speak

On-device English dictation for macOS 26 and iOS 26.

## Build and verify

Requires Xcode (macOS 26 / iOS 26 SDKs) and `xcodegen` (`brew install xcodegen`).

```sh
sh scripts/verify.sh --offline
sh scripts/verify.sh
```

The first full `sh scripts/verify.sh` run may download Apple's on-device English speech asset (`--offline` skips it).

## Device setup

- Other Apple teams need unique bundle IDs, development-team signing, and one matching App Group capability on both `PromptDictationMobile` and `PromptDictationKeyboard` in `project.yml` and `Shared/KeyboardSession.swift`.
- On iOS, add Kuro Speak and turn on **Allow Full Access** under **Settings > General > Keyboard > Keyboards**.

## Manual checks

- **Mac focus changes**: with Accessibility enabled, confirm `⌃⇧Space` inserts into a focused field, then start with `⌃⇧Space` and switch focus before finishing; verify text is not pasted into the new target and stays available to copy.
- **Signed iOS insertion and mic release**: start a session, dictate into another app via the Kuro Speak keyboard, insert, and end the session; verify text inserts and the orange microphone indicator clears.
- **Keyboard layout**: switch to an Accessibility Dynamic Type size and toggle the globe key (shown vs. hidden); verify controls stay readable with no overlapping keys or clipped Space/Return row.
