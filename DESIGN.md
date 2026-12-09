# Kuro Speak Desktop design

Kuro Speak 1.0 is a quiet menu bar utility for macOS 26 Tahoe. Start dictation from the editor and keep typing focus there. The menu bar is the entry point. A small floating pill shows what is happening and offers the next action. Settings and the Setup Guide open in their own windows.

## Where each task lives

- **Dictation HUD** (`Mac/DictationHUD.swift`). A borderless, non-activating `NSPanel` floats near the bottom of the selected display. The panel returns false from `canBecomeKey`, sets `becomesKeyOnlyIfNeeded = true`, and uses a hosting view with `acceptsFirstMouse` so buttons respond on the first click while the editor keeps focus.
- **Menu bar** (`Mac/PromptDictationMac.swift`). The `MenuBarExtra` shows state and shortcut, provides Record to Copy and transcript recovery, and opens Recent Dictations when available. Settings and Setup Guide are reachable from the same menu.
- **Settings** (`Mac/SettingsView.swift`). A native `NavigationSplitView` pairs a restrained sidebar with grouped forms for General, Audio & Language, Text & Dictionary, History & Privacy, and Permissions. `Mac/ShortcutRecorderField.swift` captures a replacement shortcut, reports invalid or unavailable combinations, and offers Reset.
- **Setup Guide** (`Mac/OnboardingView.swift`). Permissions & Privacy covers access and local processing. Language, Shortcut & Clipboard covers speech files, trigger mode, and clipboard preferences. Try It Now focuses a practice text field. Step titles are exposed as accessibility headings.

## HUD states and feedback

The seven phases are `hidden`, `preparing`, `recording`, `transcribing`, `delivered`, `recovery`, and `error`. Preparing and transcribing show short status text, progress, and Cancel. Recording shows an elapsed time and limit, input level, Finish, and Cancel. If the saved microphone cannot be used, it also shows that the system default input is recording, and VoiceOver hears this after recording stops. The meter updates about 15 Hz on a 66 ms timer. Optional live preview combines committed speech with the latest volatile result, so words can change while you speak. The warning tint marks the final 15 seconds of the three-minute recording limit.

Delivered and error messages hide after 1.6 s and 4 s, respectively. Recovery displays the pending transcript with Retry, Dismiss, and Copy. The controller expires it after 45 s. Meter and timer ticks preserve the HUD's state identity, so they do not trigger a crossfade.

## Tokens and system preferences

`KuroDesign` in `Mac/DesignTokens.swift` defines spacing in points (`xs` 4, `sm` 8, `md` 12, `lg` 16, `xl` 24) and corner radii (`pill` 22, `card` 14, `control` 8). HUD text and the hairline border use the system label, secondary label, and separator colors. Semantic status and tint colors (`primaryTint`, `focusRing`, `warningTint`, `successTint`, `errorTint`) come from `Color.shelfwake` (the `Shelfwake` Swift package, Oceanic palette), and Settings, Setup Guide, and the iOS companion apply `.shelfwakeTint()` while keeping native macOS 26 / iOS 26 `MenuBarExtra`, `Form`, toolbars, sheets, and system Liquid Glass chrome untouched. Accent colors resolve against the current light, dark, or higher contrast appearance.

| Token | Light | Dark | High contrast light | High contrast dark |
| --- | --- | --- | --- | --- |
| `recordingTint` | `0xE5484D` | `0xEC6467` | `0xB4232A` | `0xFF8A8C` |
| `primaryTint` | `0x176359` | `0x80CEBC` | `0x0D4A42` | `0x9EE5D5` |
| `warningTint` | `0x854D00` | `0xF2C15A` | `0x663900` | `0xFFD578` |
| `successTint` | `0x1C6642` | `0x7DD9A8` | `0x0F4D2F` | `0x9BE8BE` |
| `errorTint` | `0x9F2D28` | `0xFFAAA5` | `0x7F1B17` | `0xFFC4C0` |

The darker light warning tint targets WCAG AA text contrast on translucent light surfaces. Check the timer against the rendered background when changing the tint or material.

- **Material.** The HUD uses regular `.glassEffect` on a rounded pill, with `.glass` and `.glassProminent` buttons. Reduce Transparency switches the HUD to `.windowBackgroundColor` with a one-point hairline and changes the buttons to `.bordered` and `.borderedProminent`.
- **Motion.** The panel enters in 0.16 s, state crossfades take 0.12 s, and the level meter responds in 0.08 s. Reduce Motion swaps states immediately and uses fixed-height bars whose lit count follows the input level. There is no continuous idle shimmer.
- **Speech and focus.** VoiceOver status announcements are gated off during recording and active audio capture to keep them out of the microphone. The meter exposes a spoken percent and the timer a spoken duration. Settings and the Setup Guide show Secure Input warnings. The insertion layer checks Secure Input before targeting or delivering text.

## Design references

- The `greglum` design preferences and `motion-at-specific-moments` inform the short entrance and state changes. `motion-that-can-be-disabled` informs the immediate Reduce Motion path. [Motion at specific moments](https://greglum.com/) · [Reduced motion](https://www.w3.org/WAI/WCAG22/Understanding/animation-from-interactions.html)
- `focus-follows-modal-state` informs the focus boundary between the passive HUD and windows the user opens for setup and settings. [Focus guidance](https://www.w3.org/WAI/ARIA/apg/patterns/dialog-modal/)
- `linear-quiet-sidebar` informs the Settings hierarchy. `editorial-field-notes` and `headings-tell-the-story` inform the Setup Guide's brief sections and task headings. [Sidebar reference](https://linear.app/now/behind-the-latest-design-refresh#what-changed-in-the-interface) · [Heading guidance](https://www.w3.org/WAI/tutorials/page-structure/headings/)
