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

1. **[Done - Wave 1]** Fix correctness and remove dead code in `iOS/MobileDictation.swift`. Stop `copy()` from publishing status twice and masking errors. Remove the unreachable `isFinishingTranscription` block in `discard()`.
2. **[Done - Wave 2]** In `Keyboard/DictationKeyboard.swift`, deactivate the globe width constraint before hiding the globe. Show the globe before reactivating its constraint. Set Space's horizontal hugging priority to 249 so it can take up extra width in the bottom row on Face ID iPhones.
3. **[Done - Wave 3]** In `scripts/check-local-speech.sh`, use one `awk` pass to find `// closure #1 in DictationMicrophone.makeTapBlock()`, require `// Isolation: nonisolated` on the next line, and reject `swift_task_isCurrentExecutor` in any closure block.
4. **[Done - Wave 4]** In `project.yml`, set `CFBundleShortVersionString: $(MARKETING_VERSION)` and `CFBundleVersion: $(CURRENT_PROJECT_VERSION)` in both `info.properties` blocks for `PromptDictationMobile` and `PromptDictationKeyboard` so iOS plists match Mac (`0.1.0` / `1`).
5. **[Done - Wave 5]** Raise the six bottom-row width constraints in `Keyboard/DictationKeyboard.swift` from `.defaultHigh` (750) to `UILayoutPriority(999)`. This puts them above the internal `UIStackView` constraints named `UISV-text-width-disambiguation` at priorities 950 to 955 on iOS 26.5.
6. **[Done - Wave 7]** Clear pending Mac transcripts after 45 seconds, make `copy()` read the current transcript, and complete `isolated deinit` and termination cleanup in `Mac/PromptDictationMac.swift`. Document the limit in `README.md`.
7. **[Done - Wave 8]** Add runtime tests for `KeyboardSession.send(_:)`, `command()`, and `clear()` in `scripts/CheckLocalSpeech.swift`. Add deterministic configuration and privacy checks in `scripts/check-local-speech.sh`.
8. **[Ready for PR - Wave 9]** Bound iOS keyboard Dynamic Type scaling, keep keycaps and action buttons on one line, and update the layout when text size or vertical size class changes in `Keyboard/DictationKeyboard.swift`.
9. **[Blocked external access]** Run `sh scripts/check-local-speech.sh --offline` in `.github/workflows/build.yml`. The active GitHub OAuth token lacks the `workflow` scope.

## Decision log

- Gemini 4 Neon (`gemini-4-neon-high`) ranked the `MobileDictation.copy()` and `discard()` fix first in its baseline audit. It logged 11 subtle edge cases that did not warrant a PR.
- Keep `MobileDictation.swift` and patch the two methods. The patch simplifies both methods and removes four net lines (3 insertions, 7 deletions) without changing the architecture.
- Gemini 4 Neon triaged backlog candidates 2, 3, and 4 as worth small PRs in that exact order (Waves 2, 3, and 4), including the `space` priority 249 fix in Wave 2 and the `// Isolation: nonisolated` SIL check in Wave 3.
- Wave 2 uses a surgical patch in `Keyboard/DictationKeyboard.swift`. The globe constraint and Space hugging priority fit in the current file under 400 lines. A rewrite would add work without improving this fix.
- Wave 3 replaces the `awk | grep` pipeline in `scripts/check-local-speech.sh` with one `awk` pass. The change fits in the existing SIL check, so the script needs no rewrite.
- Wave 4 adds four lines to `project.yml` so both iOS targets use the shared version settings. This keeps `Configuration/*.plist` generation explicit and simple. A rebuild using `GENERATE_INFOPLIST_FILE` would also move the existing plist properties into build settings.
- Gemini 4 Neon found in a fresh iOS 26.5 Simulator layout check that UIKit's disambiguation constraints at priorities 950 to 955 overrode priority 750. Space shrank from 148 pt to 74 pt on a 393 pt screen.
- Wave 5 uses a one-line priority change. A rebuild would replace the existing row and globe toggle logic for a problem that one priority change fixes.
- In the `41f0660` baseline audit, Gemini 4 Neon found that pending Mac transcripts could stay in memory indefinitely and that `isolated deinit` covered only the accessibility refresh and notification observers. The audit also identified gaps in keyboard session tests and configuration and privacy checks.
- Wave 7 patches `MacDictation`, which already owns transcript delivery and session cleanup. A timer in that class covers every pending delivery path. A rebuild would replace the existing recording and insertion flow for changes limited to transcript retention and cleanup.
- Wave 8 folds deterministic config and privacy checks into `scripts/check-local-speech.sh --offline` and extends `scripts/CheckLocalSpeech.swift`. The existing command now covers command persistence, cleanup, and config drift. Parsing YAML and plists and checking Swift tokens avoids separate scripts and brittle source regexes.
- In the `a9112d9` audit, Gemini 4 Neon measured the AX5 keyboard at 601 to 697 pt in portrait and 421 pt in landscape on iOS 26.5 Simulator. Keycaps wrapped to three lines, and recording button titles broke mid-word.
- Wave 9 patches `Keyboard/DictationKeyboard.swift`, which already owns the key styles, rows, and controls. Setting text size limits and reacting to trait changes there keeps the keyboard input and recording behavior in place. A rebuild would also have to recreate that behavior and the bottom-row layout.
- Stop-rule counter is `0 / 3` consecutive waves without a PR.

## Archived waves

Completed Waves 1 to 4 are archived verbatim in [docs/improvement-log-waves-1-4.md](improvement-log-waves-1-4.md).

## Wave 5

- Status is `merged`.
- Branch is `wave/5-keyboard-bottom-row-priority`.

### Acceptance conditions

1. `Keyboard/DictationKeyboard.swift:116` sets the six bottom-row width constraints to `UILayoutPriority(999)`. The `globeControl` toggle order and `space` horizontal hugging priority of `249` stay the same.
2. `Keyboard/DictationKeyboard.swift` has at most 399 lines.
3. On iOS 26.5 Simulator, a UIKit layout probe checks `space >= 2.2 * symbols`, `abs(returnKey - 1.5 * symbols) <= 1`, `abs(comma - symbols) <= 1`, and `abs(period - symbols) <= 1`. It checks for zero constraint conflicts and zero ambiguous subviews at widths 320, 375, 393, and 852 pt. It covers both `needsInputModeSwitchKey` states and toggles between them on the same view.
4. All six required checks and `git diff --check` exit 0.

### Verification exit codes

- `git diff --check` -> exit 0
- `wc -l Keyboard/DictationKeyboard.swift` -> `399` lines
- `xcodegen generate --spec project.yml --project .` -> exit 0
- `xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMac -destination 'generic/platform=macOS' -quiet build CODE_SIGNING_ALLOWED=NO` -> exit 0
- `xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMobile -destination 'generic/platform=iOS Simulator' -quiet build CODE_SIGNING_ALLOWED=NO` -> exit 0
- `xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMobile -destination 'generic/platform=iOS' -quiet build CODE_SIGNING_ALLOWED=NO` -> exit 0
- `sh scripts/check-local-speech.sh --offline` -> exit 0
- `sh scripts/check-local-speech.sh` -> exit 0
- iOS 26.5 Simulator UIKit layout probe (`simctl spawn`, 24 cases across widths 320, 375, 393, and 852 pt, both `needsInputModeSwitchKey` states and dynamic toggle): 24 passed, 0 failures, `ambiguous=[]`, zero unsatisfiable-constraint warnings (at 393 pt with globe hidden: Space 147.67 pt vs 74 pt before; at 320 pt with globe visible: Symbols 38 pt, Space 83.67 pt, Return 57 pt, 0 conflicts).

- PR link: https://github.com/greglum/kuro-speak/pull/8
- Merge SHA: `41f0660edc0bf0c647aec3267b93711f1c447d20`.
- PR checks: `Build Apple apps` passed on PR #8 and on post-merge `main` push (`41f0660edc0bf0c647aec3267b93711f1c447d20`).
- Review: Gemini 4 Neon (`gemini-4-neon-high`) PASS, zero blocking or non-blocking defects.

## Wave 7

- Status is `merged`.
- Branch is `wave/7-mac-pending-ttl-and-deinit`.

### Acceptance conditions

1. The `.clipboardOnly`, `.manualCopy`, and `.unconfirmed` delivery paths use `retainPending`. It cancels the previous timer, stores a fresh token and the transcript, sets the delivery status, and captures a 45-second `ContinuousClock` deadline before starting a weakly captured task. Only the current, uncanceled task can clear the pending state and set `Transcript cleared after 45 seconds.`
2. The menu calls zero-argument `copy()` without capturing the transcript. With no pending text, `copy()` returns without touching the clipboard. It copies using `.currentHostOnly` and clears the pending state on success with `Transcript copied`. On failure it shows `Could not copy the transcript.` and keeps the original expiry so the user can retry.
3. `clearPending` cancels the timer and clears the timer, token, and transcript. Discard sets the status to `Ready`. Termination cancels the accessibility refresh, clears pending state, and resets the session.
4. `isolated deinit` cancels the accessibility refresh, preparation, recording limit, processing, and pending timer tasks. It deactivates the microphone, removes the processing file if present, and removes all notification observers without mutating any `@Observable` stored properties.
5. `Mac/PromptDictationMac.swift` has at most 340 lines. The Mac section of `README.md` states the 45-second limit. All six required checks and `git diff --check` exit 0.

### Verification exit codes

- `git diff --check` -> exit 0
- `wc -l Mac/PromptDictationMac.swift` -> `326` lines
- `xcodegen generate --spec project.yml --project .` -> exit 0
- `xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMac -destination 'generic/platform=macOS' -quiet build CODE_SIGNING_ALLOWED=NO` -> exit 0
- `xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMobile -destination 'generic/platform=iOS Simulator' -quiet build CODE_SIGNING_ALLOWED=NO` -> exit 0
- `xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMobile -destination 'generic/platform=iOS' -quiet build CODE_SIGNING_ALLOWED=NO` -> exit 0
- `sh scripts/check-local-speech.sh --offline` -> exit 0 (`Audio tap isolation check passed`, `Recording cleanup fixture passed`, `Keyboard session fixture passed`)
- `sh scripts/check-local-speech.sh` -> exit 0 (`Empty and silent recording fixtures passed`, `Local speech fixture passed`)
- Swift 6 Mac TTL runtime probe (`$TMPDIR` temp copy with 150ms timer): `MAC_TTL_RUNTIME_PROBE_PASS (5/5)` (expiry clears `pendingText` and restores `canStart`, `copy()` after expiry is a no-op, stale timer cannot clear newer `pendingText`, `discard()` and `cleanupForTermination()` cancel the timer). Interactive menu bar UI and clipboard pasteboard write were not exercised.

- PR link: https://github.com/greglum/kuro-speak/pull/9
- Merge SHA: `6e7e494aaaa1c5fc7caf6a8586a8ef1e5dc6edf4`.
- PR checks: `Build Apple apps` passed on PR #9 (`aa2c69a5863936c3b8dbefe7989a09b40cf49c91`) and on post-merge `main` push (`6e7e494aaaa1c5fc7caf6a8586a8ef1e5dc6edf4`).
- Review: Gemini 4 Neon (`gemini-4-neon-high`) PASS, zero blocking or non-blocking defects.
- What we learned: A `ContinuousClock` deadline, an `@ObservationIgnored` `UUID` token, and zero-argument `copy()` limit retention and prevent recording lockout while keeping `isolated deinit` free of `@Observable` mutations.

## Wave 8

- Status is `merged`.
- Branch is `wave/8-keyboard-session-tests-and-config-checks`.

### Acceptance conditions

1. The offline keyboard session fixture round-trips all five command actions and checks each ticket and any claim UUID. It also proves `clear()` removes the status, command, queued delivery, and claimed delivery files while preserving `keep.txt`.
2. Before Swift compilation, the script checks App Group parity across both iOS targets, the Swift session, and any generated entitlements. It checks the shared bundle version settings and both targets' version references in YAML and any generated plists. It also checks that Mac pasteboard files reject `clearContents()` and require `.currentHostOnly` preparation when writing.
3. In separate temp copies, an App Group mismatch in `project.yml`, version drift in a generated iOS plist, and a Mac pasteboard `clearContents()` call each cause `sh scripts/check-local-speech.sh --offline` to exit 1 with the affected file and line on stderr.
4. `sh -n scripts/check-local-speech.sh`, `git diff --check`, and all six required checks exit 0. `scripts/CheckLocalSpeech.swift` stays under 400 lines. The Swift 6 SIL audio tap check and offline and online speech fixture behavior still pass.

### Verification exit codes

- `sh -n scripts/check-local-speech.sh` -> exit 0; `git diff --check` -> exit 0
- `wc -l scripts/CheckLocalSpeech.swift scripts/check-local-speech.sh` -> `289` and `203` lines
- `xcodegen generate --spec project.yml --project .` -> exit 0
- `xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMac -destination 'generic/platform=macOS' -quiet build CODE_SIGNING_ALLOWED=NO` -> exit 0
- `xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMobile -destination 'generic/platform=iOS Simulator' -quiet build CODE_SIGNING_ALLOWED=NO` -> exit 0
- `xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMobile -destination 'generic/platform=iOS' -quiet build CODE_SIGNING_ALLOWED=NO` -> exit 0
- `sh scripts/check-local-speech.sh --offline` -> exit 0 (`Config and privacy checks passed`, `Audio tap isolation check passed`, `Recording cleanup fixture passed`, `Keyboard session fixture passed`)
- `sh scripts/check-local-speech.sh` -> exit 0 (`Empty and silent recording fixtures passed`, `Local speech fixture passed`)
- Temp-copy negative proofs (`$TMPDIR`): App Group mismatch -> exit 1 (`project.yml:38`), `project.yml` version drift -> exit 1 (`project.yml:44`), generated plist drift -> exit 1 (`Configuration/Mobile.plist:21`), Mac `clearContents()` -> exit 1 (`Mac/PromptDictationMac.swift:179`), missing `.currentHostOnly` -> exit 1 (`Mac/PromptDictationMac.swift:179`).

- PR link: https://github.com/greglum/kuro-speak/pull/10
- Merge SHA: `a9112d991e96b4f07e14ba559f2d197e661a4c3c`.
- PR checks: `Build Apple apps` passed on PR #10 (`a08741d9783f3bc09331641951b9d62a6ecfdd41`) and on post-merge `main` push (`a9112d991e96b4f07e14ba559f2d197e661a4c3c`).
- Review: Gemini 4 Neon (`gemini-4-neon-high`) PASS, zero blocking defects; applied two non-blocking polish fixes (`rglob("*.swift")` under `Mac/` and per-method `.currentHostOnly` pasteboard preparation check) and re-verified checks.
- What we learned: Scanning Swift tokens and tracking pasteboard preparation per method, along with parsing YAML and plists, catches config drift and privacy regressions without brittle source regexes.

## Wave 9

- Status is `ready for PR`.
- Branch is `wave/9-keyboard-dynamic-type-bounds`.

### Acceptance conditions

1. Repeat the Wave 5 bottom-row layout probe on iOS 26.5 Simulator at widths of 320, 375, 393, and 852 pt. Test the globe visible and hidden, and toggle it on the same view. Space is at least 2.2 times as wide as Symbols. Return is within 1 pt of 1.5 times the Symbols width. Comma and Period each match the Symbols width within 1 pt. No subviews have ambiguous layout, and no constraints conflict. All six width constraints stay at priority 999, Space keeps horizontal hugging priority 249, and the globe width constraint is deactivated before hiding and reactivated after showing.
2. On iOS 26.5 Simulator, test Large, XXXL, and AX1 through AX5 in portrait and landscape, with the keyboard idle and recording. All four rows measure 43 pt in portrait and 36 pt in compact landscape. Keycaps and action titles stay on one line, and keycap text stops growing at Large. In portrait accessibility sizes, both stacks are vertical, control text stops growing at AX1, and the status uses at most three lines. At standard portrait sizes the stacks are horizontal and status uses at most two lines. In compact landscape the stacks are horizontal, control text stops growing at Large, and status uses at most one line. Record total keyboard height for each AX5 case and confirm it leaves the host input visible.
3. Change text size and rotate the same keyboard view. The stack axes, status line limits, and row heights update on trait changes. Switch between host fields with `Return` and `Continue`, including at 320 pt width, and confirm the key updates its visible title and accessibility label. `Continue` fits on one line.
4. `Keyboard/DictationKeyboard.swift` has at most 420 lines. All six required checks and `git diff --check` exit 0.

### Verification exit codes

- `git diff --check` -> exit 0
- `wc -l Keyboard/DictationKeyboard.swift` -> `415` lines
- `xcodegen generate --spec project.yml --project .` -> exit 0
- `xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMac -destination 'generic/platform=macOS' -quiet build CODE_SIGNING_ALLOWED=NO` -> exit 0
- `xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMobile -destination 'generic/platform=iOS Simulator' -quiet build CODE_SIGNING_ALLOWED=NO` -> exit 0
- `xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMobile -destination 'generic/platform=iOS' -quiet build CODE_SIGNING_ALLOWED=NO` -> exit 0
- `sh scripts/check-local-speech.sh --offline` -> exit 0 (`Config and privacy checks passed`, `Audio tap isolation check passed`, `Recording cleanup fixture passed`, `Keyboard session fixture passed`)
- `sh scripts/check-local-speech.sh` -> exit 0 (`Empty and silent recording fixtures passed`, `Local speech fixture passed`)
- iOS 26.5 Simulator UIKit layout probe (`simctl spawn` on `iPhone 17`, Wave 5 bottom-row ratios + Wave 9 Dynamic Type L/XXXL/AX1 to AX5 across portrait 320/393 and landscape 568/852, idle and recording, live trait change before `viewWillLayoutSubviews()`, and `Continue`/`Return` at 320 pt): `813` passed, `0` failures, `0` constraint conflicts, `0` ambiguous views. Measured AX5 heights: portrait 320/393 idle `314.3 pt`, portrait 320/393 recording `341.0 pt` (1-line `"Recording…"` status) / `370.0 pt` (2-line status, down from 601 pt), landscape 568/852 idle and recording `218.0 pt` (down from 421 pt).

- PR link: pending (opening next).
- Merge SHA: pending.
- PR checks: pending.
- Review: Gemini 4 Neon (`gemini-4-neon-high`) PASS, zero blocking defects; logged 3 non-blocking observations (clarified 1-line vs 2-line AX5 portrait recording height here; kept `titleLabel` autoshrink and idempotent `viewWillLayoutSubviews()` fallback).
