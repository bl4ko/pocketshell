# 2. Terminal follows the keyboard

## Status

Accepted

## Context

The terminal must track the software keyboard and the shortcut panel that replaces it (`App/TerminalScreen.swift`, `Packages/Core/Sources/TerminalUI/SSHTerminalView.swift`, `KeyboardInset.swift`, `KeyboardSlide.swift`, `KeyboardHeights.swift`, `Packages/Core/Sources/ToolbarUI/TerminalToolbar.swift`). Observed UIKit and app behaviour:

- Input-view replacement can post a hide notification for the old keyboard after the new one appears.
- UIKit posts no show notification when the typing keyboard replaces a same-height panel, only the panel's hide.
- UIKit pins an input view to the frame height it had when first shown; later frame changes are ignored.
- UIKit installs input views in its keyboard window, outside the controller's view hierarchy.
- The keyboard animates with the private curve 7.
- A PTY resize makes Claude Code inside Herdr or tmux reprint its answer; a resize per animation frame reflows scrollback.
- Keyboard glass tints from what is behind it.

## Decision

- `KeyboardLayoutProbe` reads the native keyboard layout guide, which tracks the keyboard that is actually visible, instead of trusting show and hide notifications.
- `KeyboardHeights` stores the measured typing keyboard height per screen size, so the shortcut panel replaces it at that height also on the first swap after a launch or a rotation.
- A new shortcut input view is built whenever the height changes; `keyboardHold` keeps the typing height while the panel hides.
- The hosted panel has a clear background and is embedded through constraints into the input view.
- `keyboardMotion` approximates curve 7 with `timingCurve(0.38, 0.7, 0.125, 1)`.
- `KeyboardInset`: growing commits at once and the larger view slides down behind the keyboard; shrinking waits until the keyboard has arrived. Layout changes once per keyboard move; `KeyboardReveal` animates only the visible clip and toolbar.
- With a multiplexer attached the terminal keeps its size and `KeyboardSlide` slides it only as far as the parked caret needs.
- `TerminalToolbar` draws a constant keyboard-coloured backdrop behind the bar.
- `KeyboardMotionProbe` exposes the displayed offset to UI tests, which check real intermediate offsets instead of a timer or animation flag.

## Consequences

No reflow or PTY resize per frame and no reprint from agents in multiplexers. The logic depends on undocumented UIKit behaviour and needs a recheck on each major iOS release.
