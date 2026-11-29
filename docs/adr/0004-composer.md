# 4. Composer

## Status

Accepted

## Context

Agent prompts are long and editing them inside a TUI on a phone is painful. Some TUIs also swallow IME composition events. A composer writes into the same shell the terminal shows, so without bracketed paste every newline of a multi-line prompt submits a line and the agent treats the rest as new prompts. `HostTabsScreen` view state dies on navigation.

## Decision

- `App/ComposerBar.swift` is a plain iOS text field outside the TUI, so every IME composes in it.
- `Packages/Core/Sources/TerminalUI/ComposerMessage.swift` sends the prompt as one bracketed-paste block when the terminal has bracketed paste on.
- Composer visibility and the draft live in `ConnectionController`, and the draft is stored per host in `UserDefaults`, not per tab.

## Consequences

A half-written prompt survives a trip to the session list. Two tabs on one host share one draft, which is the accepted trade-off.
