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
5. **[Ready for PR - Wave 5]** Raise the six bottom-row width constraints in `Keyboard/DictationKeyboard.swift:116` from `.defaultHigh` (750) to `UILayoutPriority(999)`. This puts them above the internal `UIStackView` constraints named `UISV-text-width-disambiguation` at priorities 950 to 955 on iOS 26.5.
6. **[Blocked external access]** Run `sh scripts/check-local-speech.sh --offline` in `.github/workflows/build.yml`. The active GitHub OAuth token lacks the `workflow` scope.

## Decision log

- Gemini 4 Neon (`gemini-4-neon-high`) ranked the `MobileDictation.copy()` and `discard()` fix first in its baseline audit. It logged 11 subtle edge cases that did not warrant a PR.
- Keep `MobileDictation.swift` and patch the two methods. The patch simplifies both methods and removes four net lines (3 insertions, 7 deletions) without changing the architecture.
- Gemini 4 Neon triaged backlog candidates 2, 3, and 4 as worth small PRs in that exact order (Waves 2, 3, and 4), including the `space` priority 249 fix in Wave 2 and the `// Isolation: nonisolated` SIL check in Wave 3.
- Wave 2 uses a surgical patch in `Keyboard/DictationKeyboard.swift`. The globe constraint and Space hugging priority fit in the current file under 400 lines. A rewrite would add work without improving this fix.
- Wave 3 replaces the `awk | grep` pipeline in `scripts/check-local-speech.sh` with one `awk` pass. The change fits in the existing SIL check, so the script needs no rewrite.
- Wave 4 adds four lines to `project.yml` so both iOS targets use the shared version settings. This keeps `Configuration/*.plist` generation explicit and simple. A rebuild using `GENERATE_INFOPLIST_FILE` would also move the existing plist properties into build settings.
- Gemini 4 Neon found in a fresh iOS 26.5 Simulator layout check that UIKit's disambiguation constraints at priorities 950 to 955 overrode priority 750. Space shrank from 148 pt to 74 pt on a 393 pt screen.
- Wave 5 uses a one-line priority change. A rebuild would replace the existing row and globe toggle logic for a problem that one priority change fixes.
- Stop-rule counter is `0 / 3` consecutive waves without a PR.

## Wave 1

- Status is `merged`.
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
- PR link: https://github.com/greglum/kuro-speak/pull/4
- Merge SHA: `e0d48bef32cf3501de58649a9800546c046c963f`.
- PR checks: `Build Apple apps` passed on PR #4 (`2ac0237da8358b9a09baa31bd6f213bc34f2d07a`) and on post-merge `main` push (`e0d48bef32cf3501de58649a9800546c046c963f`).
- Review: Gemini 4 Neon (`gemini-4-neon-high`) PASS, zero blocking defects; fixed minor line-count wording note in `docs/improvement-log.md`.
- What we learned: Capturing `publish` once before `clearResult` removes duplicate IPC writes and keeps any IPC error visible.

## Wave 2

- Status is `merged`.
- Branch is `wave/2-keyboard-bottom-row-layout`.

### Acceptance conditions

1. `DictationKeyboard` stores `(button: UIButton, width: NSLayoutConstraint)` in `globeControl` in place of `globeButton`.
2. In `viewWillLayoutSubviews()`, if `needsInputModeSwitchKey` is false and the globe is visible, set `width.isActive = false` before `globe.isHidden = true`. If `needsInputModeSwitchKey` is true and the globe is hidden, set `globe.isHidden = false` before `width.isActive = true`. Leave the constraint alone when visibility already matches.
3. Use `space.setContentHuggingPriority(UILayoutPriority(249), for: .horizontal)` in place of `.defaultLow` (250).
4. `Keyboard/DictationKeyboard.swift` has at most 399 lines.
5. All six required checks exit 0.

### Verification exit codes

- `xcodegen generate --spec project.yml --project .` -> exit 0
- `xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMac -destination 'generic/platform=macOS' -quiet build CODE_SIGNING_ALLOWED=NO` -> exit 0
- `xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMobile -destination 'generic/platform=iOS Simulator' -quiet build CODE_SIGNING_ALLOWED=NO` -> exit 0
- `xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMobile -destination 'generic/platform=iOS' -quiet build CODE_SIGNING_ALLOWED=NO` -> exit 0
- `sh scripts/check-local-speech.sh --offline` -> exit 0 (`Audio tap isolation check passed`, `Recording cleanup fixture passed`, `Keyboard session fixture passed`)
- `sh scripts/check-local-speech.sh` -> exit 0 (`Empty and silent recording fixtures passed`, `Local speech fixture passed`)
- `wc -l Keyboard/DictationKeyboard.swift` -> `399` lines; `git diff --check` -> exit 0. Live iOS Simulator/device keyboard layout was not executed.

- PR link: https://github.com/greglum/kuro-speak/pull/5
- Merge SHA: `9d93fb9a35d4226cdaae5e3fcd3b0a24a4714a7b`.
- PR checks: `Build Apple apps` passed on PR #5 (`398d7326e1c3ebce0c678e961dc71054c8367515`) and on post-merge `main` push (`9d93fb9a35d4226cdaae5e3fcd3b0a24a4714a7b`).
- Review: Gemini 4 Neon (`gemini-4-neon-high`) PASS, zero blocking defects.
- What we learned: Storing the globe button and width constraint together in `globeControl` and lowering Space's horizontal hugging priority from 250 to 249 fixes the Face ID bottom-row layout conflict with zero net lines added.

## Wave 3

- Status is `merged`.
- Branch is `wave/3-harden-sil-isolation-gate`.

### Acceptance conditions

1. `scripts/check-local-speech.sh` fails and writes a clear error to stderr if it cannot find `// closure #1 in DictationMicrophone.makeTapBlock()` in the emitted SIL.
2. The script fails and writes a clear error to stderr unless the line immediately after that closure marker is `// Isolation: nonisolated`. This catches removal of `nonisolated` from `makeTapBlock()`.
3. The script still fails if any `// closure #` SIL block contains `swift_task_isCurrentExecutor`. This catches an inline `@MainActor` tap closure.
4. Run negative checks on temporary copies in `$TMPDIR` and leave tracked files untouched. Each case must exit nonzero: a missing tap closure marker, a `makeTapBlock()` without `nonisolated`, and an inline `@MainActor` tap closure. All six required commands must exit 0 with the unmodified `LocalDictation.swift`.

### Verification exit codes

- `sh -n scripts/check-local-speech.sh` -> exit 0; `git diff --check` -> exit 0
- Temp-copy negative proof (drop `nonisolated` on `makeTapBlock()`) -> exit 1 (`Audio tap closure is not marked nonisolated in emitted SIL`)
- Temp-copy negative proof (rename `makeTapBlock` to `renamedTapBlock`) -> exit 1 (`Audio tap closure was not found in emitted SIL`)
- Temp-copy negative proof (inline tap closure in `@MainActor activate()`) -> exit 1 (`Audio callback closure contains a Swift actor executor check`)
- `xcodegen generate --spec project.yml --project .` -> exit 0
- `xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMac -destination 'generic/platform=macOS' -quiet build CODE_SIGNING_ALLOWED=NO` -> exit 0
- `xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMobile -destination 'generic/platform=iOS Simulator' -quiet build CODE_SIGNING_ALLOWED=NO` -> exit 0
- `xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMobile -destination 'generic/platform=iOS' -quiet build CODE_SIGNING_ALLOWED=NO` -> exit 0
- `sh scripts/check-local-speech.sh --offline` -> exit 0
- `sh scripts/check-local-speech.sh` -> exit 0

- PR link: https://github.com/greglum/kuro-speak/pull/6
- Merge SHA: `33281807f1d803485bcefb90b5585e970bf3df6c`.
- PR checks: `Build Apple apps` passed on PR #6 (`5254fdd82f777602c44b32ac0d4f837d51630afc`) and on post-merge `main` push (`33281807f1d803485bcefb90b5585e970bf3df6c`).
- Review: Gemini 4 Neon (`gemini-4-neon-high`) PASS, zero blocking defects.
- What we learned: Requiring the `makeTapBlock()` closure header and `// Isolation: nonisolated` on the next line catches both zero-match passes and removal of `nonisolated`.

## Wave 4

- Status is `merged`.
- Branch is `wave/4-align-ios-bundle-versions`.

### Acceptance conditions

1. `project.yml` sets `CFBundleShortVersionString: $(MARKETING_VERSION)` and `CFBundleVersion: $(CURRENT_PROJECT_VERSION)` in `info.properties` for both `PromptDictationMobile` and `PromptDictationKeyboard`.
2. After `xcodegen generate --spec project.yml --project .`, `plutil` prints `$(MARKETING_VERSION)` for `CFBundleShortVersionString` and `$(CURRENT_PROJECT_VERSION)` for `CFBundleVersion` in both `Configuration/Mobile.plist` and `Configuration/Keyboard.plist`.
3. The built iOS app and keyboard extension `Info.plist` files resolve `CFBundleShortVersionString` to `0.1.0` and `CFBundleVersion` to `1`, matching `PromptDictationMac`.
4. All six required checks and `git diff --check` exit 0.

### Verification exit codes

- `git diff --check` -> exit 0
- `xcodegen generate --spec project.yml --project .` -> exit 0
- `plutil -extract CFBundleShortVersionString raw Configuration/Mobile.plist` -> `$(MARKETING_VERSION)` (exit 0); `CFBundleVersion` -> `$(CURRENT_PROJECT_VERSION)` (exit 0)
- `plutil -extract CFBundleShortVersionString raw Configuration/Keyboard.plist` -> `$(MARKETING_VERSION)` (exit 0); `CFBundleVersion` -> `$(CURRENT_PROJECT_VERSION)` (exit 0)
- `xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMac -destination 'generic/platform=macOS' -quiet build CODE_SIGNING_ALLOWED=NO` -> exit 0 (`Kuro Speak.app/Contents/Info.plist`: `0.1.0 (1)`)
- `xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMobile -destination 'generic/platform=iOS Simulator' -quiet build CODE_SIGNING_ALLOWED=NO` -> exit 0 (`PromptDictationMobile.app` and `PromptDictationKeyboard.appex`: `0.1.0 (1)`)
- `xcodebuild -project PromptDictation.xcodeproj -scheme PromptDictationMobile -destination 'generic/platform=iOS' -quiet build CODE_SIGNING_ALLOWED=NO` -> exit 0 (`PromptDictationMobile.app` and `PromptDictationKeyboard.appex`: `0.1.0 (1)`)
- `sh scripts/check-local-speech.sh --offline` -> exit 0
- `sh scripts/check-local-speech.sh` -> exit 0

- PR link: https://github.com/greglum/kuro-speak/pull/7
- Merge SHA: `5bd6457f33c8eb3d65c96a28e464b026632991d9`.
- PR checks: `Build Apple apps` passed on PR #7 (`be8cc5c6517af7c0fc5c0868a6b03e39615aeb34`) and on post-merge `main` push (`5bd6457f33c8eb3d65c96a28e464b026632991d9`).
- Review: Gemini 4 Neon (`gemini-4-neon-high`) PASS, zero blocking defects.
- What we learned: Setting the version keys in `project.yml` `info.properties` to `$(MARKETING_VERSION)` and `$(CURRENT_PROJECT_VERSION)` keeps the generated iOS plists and built bundles aligned with the Mac app.

## Wave 5

- Status is `ready for PR`.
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

- PR link: pending (opening next).
- Merge SHA: pending.
- PR checks: pending.
- Review: Gemini 4 Neon (`gemini-4-neon-high`) PASS, zero blocking or non-blocking defects.
