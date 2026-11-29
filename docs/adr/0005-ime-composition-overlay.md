# 5. IME composition overlay

## Status

Accepted

## Context

Marked text from an IME never reaches the host or the renderer, so a CJK user sees nothing while composing. iOS text fields show the clause being converted with a heavier underline, and users read it to know what Enter commits. Terminal content is not accessibility-visible.

Japanese Romaji composes kana through marked text; the Korean keyboard hands over finished jamo that the terminal assembles itself. The simulator's SpringBoard reads the keyboard list only at launch.

## Decision

- `Packages/Core/Sources/TerminalUI/IMECompositionView.swift` draws the composition at the caret on an opaque background, with a thick underline on the converting clause.
- The overlay is an accessibility element `terminal.composition`, the only handle UI tests have on the composition.
- `Scripts/uitest.sh` writes `AppleKeyboards` (English, Japanese Romaji, Korean) and restarts SpringBoard; the IME UI test in `UITests/SmokeUITests.swift` uses Japanese Romaji.

## Consequences

Composition is visible and testable. The Korean path is not covered by the marked-text test.
