# Improvement log

## Baseline

The campaign started from `origin/main` at `61d5f1aedb3254040b7833d0367d477573acecae`. There were 0 open PRs, CI on `main` was green, and PRs #1, #2, and #3 had merged. The repository had no `AGENTS.md`, `CLAUDE.md`, or `CONTRIBUTING` file.

## Required check commands

Run these from the repository root.

```sh
xcodegen generate --spec project.yml --project .
xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMac -destination 'generic/platform=macOS' -quiet build CODE_SIGNING_ALLOWED=NO
xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMobile -destination 'generic/platform=iOS Simulator' -quiet build CODE_SIGNING_ALLOWED=NO
xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMobile -destination 'generic/platform=iOS' -quiet build CODE_SIGNING_ALLOWED=NO
sh scripts/check-local-speech.sh --offline
sh scripts/check-local-speech.sh
```

## Ranked backlog by user impact and risk

1. **[Ready for PR - Wave 1]** Fix correctness and remove dead code in `iOS/MobileDictation.swift`. Stop `copy()` from publishing status twice and masking errors. Remove the unreachable `isFinishingTranscription` block in `discard()`.
2. **[Approved by Neon - Wave 2]** In `Keyboard/DictationKeyboard.swift:109-130`, track `(button: UIButton, width: NSLayoutConstraint)` in `globeControl` (keeping the file under 400 lines), deactivate `width` before hiding `globe` when `needsInputModeSwitchKey == false` (and unhide before activating), and change `space` horizontal hugging priority on line 110 from no-op `.defaultLow` (250) to `UILayoutPriority(249)` to eliminate bottom-row width ambiguity on Face ID iPhones.
3. **[Approved by Neon - Wave 3]** In `scripts/check-local-speech.sh:8-12`, require one `awk` pass over the emitted SIL to match `// closure #1 in DictationMicrophone.makeTapBlock()`, assert `// Isolation: nonisolated` (closing a live regression gap where removing `nonisolated` silently passed), and reject `swift_task_isCurrentExecutor` in any closure block.
4. **[Approved by Neon - Wave 4]** In `project.yml:9-10, 39-55, 68-79`, set `CFBundleShortVersionString: $(MARKETING_VERSION)` and `CFBundleVersion: $(CURRENT_PROJECT_VERSION)` in both `info.properties` blocks for `PromptDictationMobile` and `PromptDictationKeyboard` so iOS plists match Mac (`0.1.0` / `1`) instead of XcodeGen's hardcoded `1.0`.
5. **[Blocked external access]** Run `sh scripts/check-local-speech.sh --offline` in `.github/workflows/build.yml`. The active GitHub OAuth token lacks the `workflow` scope.

## Decision log

- Gemini 4 Neon (`gemini-4-neon-high`) ranked the `MobileDictation.copy()` and `discard()` fix first in its baseline audit. It logged 11 subtle edge cases that did not warrant a PR.
- Keep `MobileDictation.swift` and patch the two methods. The patch simplifies both methods and removes four net lines (3 insertions, 7 deletions) without changing the architecture.
- Gemini 4 Neon triaged backlog candidates 2, 3, and 4 as worth small PRs in that exact order (Waves 2, 3, and 4), including the `space` priority 249 fix in Wave 2 and the `// Isolation: nonisolated` SIL check in Wave 3.
- Stop-rule counter is `0 / 3` consecutive waves without a PR.

## Wave 1

- Status is `ready for PR`.
- Branch is `wave/1-mobile-copy-discard`.
- Acceptance requires `discard()` to omit the unreachable `isFinishingTranscription` block. `copy()` writes the transcript to the pasteboard, calls `clearResult(message: "Transcript copied.")`, and calls `publishStatus()` at most once, only if `isActive && (phase == .result || phase == .recovery)` before clearing. The IPC failure message stays visible if publishing fails. `iOS/MobileDictation.swift` stays under 400 lines.
- Verification exit codes:
  - `xcodegen generate --spec project.yml --project .` -> exit 0
  - `xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMac -destination 'generic/platform=macOS' -quiet build CODE_SIGNING_ALLOWED=NO` -> exit 0
  - `xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMobile -destination 'generic/platform=iOS Simulator' -quiet build CODE_SIGNING_ALLOWED=NO` -> exit 0
  - `xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMobile -destination 'generic/platform=iOS' -quiet build CODE_SIGNING_ALLOWED=NO` -> exit 0
  - `sh scripts/check-local-speech.sh --offline` -> exit 0 (`Audio tap isolation check passed`, `Recording cleanup fixture passed`, `Keyboard session fixture passed`)
  - `sh scripts/check-local-speech.sh` -> exit 0 (`Empty and silent recording fixtures passed`, `Local speech fixture passed`)
  - `wc -l iOS/MobileDictation.swift` -> `395` lines; `git diff --check` -> exit 0. Live iOS copy/discard behavior was not run in Simulator or on device.
- PR link: pending (opening next).
- Merge SHA: pending.
- PR checks: pending.
- Review: Gemini 4 Neon (`gemini-4-neon-high`) PASS, zero blocking defects; fixed minor line-count wording note in `docs/improvement-log.md`.
