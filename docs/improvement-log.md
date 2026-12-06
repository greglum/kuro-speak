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
8. **[Done - Wave 9]** Bound iOS keyboard Dynamic Type scaling, keep keycaps and action buttons on one line, and update the layout when text size or vertical size class changes in `Keyboard/DictationKeyboard.swift`.
9. **[Done - Wave 12]** Mark automatic Mac pasteboard writes in `Mac/InsertionTarget.swift` with `org.nspasteboard.TransientType` so clipboard managers skip transient auto-paste writes, and sync `README.md` and `docs/improvement-log.md`.
10. **[Blocked external access]** Run `sh scripts/check-local-speech.sh --offline` in `.github/workflows/build.yml`. The active GitHub OAuth token lacks the `workflow` scope.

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
- Local Wave 6 (`wave/6-keyboard-dynamic-type-bounds`) was superseded by Wave 9 (PR #11, `58d64c1`); its diff was saved to scratch and discarded without a PR.
- Opus 5.5 (`claude-opus-5-5-high` via Antigravity, after `claudeAgent` hit its weekly limit) audited all 16 tracked files at `58d64c1` and ranked the Mac auto-paste `org.nspasteboard.TransientType` marker as the sole concrete code PR, plus log and `README.md` drift cleanup.
- Wave 12 uses a two-line surgical addition in `Mac/InsertionTarget.swift` (leaving manual `Copy Transcript` unmarked) plus doc sync; a rebuild is unnecessary.
- Waves 13, 14, and 15 audited `origin/main` (`957eda89722182ca3c14a213129ac13cab2be3ee`) across Opus 5.5 and Codex GPT-6.2 Sol and found no improvement clearing the PR bar. Two Codex Wave 15 candidates were reviewed with Opus 5.5 and rejected:
  - Audio tap Start/Finish trimming (`Shared/LocalDictation.swift`): iOS boundaries are set by 250 ms command polling so trimming would cut real speech, while Mac tail loss averages about 40 ms and an async finish drain adds clock-domain and state-machine risk.
  - Atomic `NSPasteboardItem` + `writeObjects` (`Mac/InsertionTarget.swift`): the race window is about 1e-4 or less per auto-paste and worst-case harm matches existing manual copy behavior; if ever revisited, a two-line marker-first `setData` swap before `setString` is simpler.
- Stop-rule counter is `3 / 3` consecutive waves without a PR (stop rule met at `957eda89722182ca3c14a213129ac13cab2be3ee`). This docs-only close-out PR updates the log without resetting the counter or starting a new wave.

## Archived waves

- Completed Waves 1 to 4 are archived verbatim in [docs/improvement-log-waves-1-4.md](improvement-log-waves-1-4.md).
- Completed Waves 5 to 9 (including superseded Wave 6) are archived verbatim in [docs/improvement-log-waves-5-9.md](improvement-log-waves-5-9.md).

## Waves 10 and 11

- Wave 10 (sibling thread audit of concurrency, privacy, and drift at `58d64c1`): no PR-worthy improvement found.
- Wave 11 (sibling thread audit of dead code, compiler warnings with `SWIFT_TREAT_WARNINGS_AS_ERRORS=YES`, accessibility, and build hygiene at `58d64c1`): no PR-worthy improvement found.

## Wave 12

- Status is `merged`.
- Branch is `wave/12-mac-pasteboard-transient`.

### Acceptance conditions

1. `Mac/InsertionTarget.swift` writes an empty `Data()` payload for `NSPasteboard.PasteboardType("org.nspasteboard.TransientType")` immediately after `clipboard.setString(text, forType: .string)` succeeds and before the post-write `clipboard.changeCount == count` check, without modifying user-initiated `MacDictation.copy()`.
2. A throwaway Swift 6 runtime probe against a private named `NSPasteboard` (leaving `NSPasteboard.general` untouched) verifies `prepareForNewContents(with: .currentHostOnly)`, `setString`, and `setData(Data(), forType: .init("org.nspasteboard.TransientType"))` keep `changeCount == count`, preserve the string payload, and expose `org.nspasteboard.TransientType` in `pasteboard.types`.
3. `README.md` documents the transient auto-paste marker and the updated `--offline` checks; `docs/improvement-log.md` records Wave 6 as superseded, Wave 9 as merged (`58d64c1`, PR #11), and Wave 12's exact verification results.
4. `Mac/InsertionTarget.swift` stays under 400 lines, and `git diff --check` plus all six required checks exit 0.

### Verification exit codes

- `git diff --check` -> exit 0
- `wc -l Mac/InsertionTarget.swift` -> `124` lines
- Swift 6 private named `NSPasteboard` runtime probe -> exit 0 (`PASTEBOARD_PROBE_PASS count=1 afterString=1 afterMarker=1 hasTransient=true`; `NSPasteboard.general` untouched, interactive clipboard-manager manual check not exercised)
- `xcodegen generate --spec project.yml --project .` -> exit 0
- `xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMac -destination 'generic/platform=macOS' -quiet build CODE_SIGNING_ALLOWED=NO` -> exit 0
- `xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMobile -destination 'generic/platform=iOS Simulator' -quiet build CODE_SIGNING_ALLOWED=NO` -> exit 0
- `xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMobile -destination 'generic/platform=iOS' -quiet build CODE_SIGNING_ALLOWED=NO` -> exit 0
- `sh scripts/check-local-speech.sh --offline` -> exit 0 (`Config and privacy checks passed`, `Audio tap isolation check passed`, `Recording cleanup fixture passed`, `Keyboard session fixture passed`)
- `sh scripts/check-local-speech.sh` -> exit 0 (`Config and privacy checks passed`, `Audio tap isolation check passed`, `Recording cleanup fixture passed`, `Keyboard session fixture passed`, `Empty and silent recording fixtures passed`, `Local speech fixture passed`)

- PR link: https://github.com/greglum/kuro-speak/pull/12
- Merge SHA: `957eda89722182ca3c14a213129ac13cab2be3ee`.
- PR checks: `Build Apple apps` passed on PR #12 (`5ba6810deda15ee1c5dd1205eb3de5486654b092`) and on post-merge `main` push (`957eda89722182ca3c14a213129ac13cab2be3ee`, run `47714371140`).
- Review: Opus 5.5 (`claude-opus-5-5-high` via Antigravity) PASS, zero blocking defects; independently reproduced the private named `NSPasteboard` runtime probe and noted four non-blocking observations (added Wave 10 and 11 no-PR audit summary and aligned Wave 12 status wording here).

## Waves 13 to 15 (campaign close-out)

- **Wave 13 (`957eda8`, Opus 5.5):** `NO_PR_WORTHY_IMPROVEMENT` (counter `1 / 3`). Full adversarial review across iOS, keyboard, Mac, shared audio/IPC, and scripts; empirical `LocalSpeech.transcriber()` multi-segment probe confirmed Apple prepends leading spaces across segments.
- **Wave 14 (`957eda8`, Opus 5.5):** `NO_PR_WORTHY_IMPROVEMENT` (counter `2 / 3`). All three Release builds passed with 0 compiler, linker, or deprecation warnings; packaging and `0.1.0 (1)` versions verified; throwaway probes confirmed `LocalSpeech.transcribe` cancels a 188 s clip in under 1 ms across 10 rapid cancels, `DictationMicrophone` failure paths and `removeAbandonedRecordings()` behave cleanly, and `check-local-speech.sh --offline` passes from `/tmp`.
- **Wave 15 (`957eda8`, parallel Opus 5.5 + Codex GPT-6.2 Sol, adjudicated by Opus 5.5):** `NO_PR_WORTHY_IMPROVEMENT` (counter `3 / 3`, stop rule met). Opus 5.5 verified malformed JSON/privacy resilience, 100-cycle leak hygiene, and archive link/SHA accuracy; Codex's two candidates (tap Start/Finish trimming and `writeObjects` transient write) were reviewed with Opus 5.5 and rejected as below the PR bar.
- This docs-only close-out PR records the final state on `main` and does not reset the stop-rule counter or start a new wave.
