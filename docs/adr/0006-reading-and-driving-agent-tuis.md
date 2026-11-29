# 6. Reading and driving agent TUIs

## Status

Accepted

## Context

The app reads agent screens (Claude Code, Codex) and sends keys to them (`Packages/Core/Sources/MonitorKit/`, `TerminalUI/ArrowPrompt.swift`, `TerminalUI/TerminalBridge.swift`, `VTKit/CaretController.swift`, `App/SessionMonitor.swift`, `App/TerminalScreen.swift`, `TerminalUI/CursorGesture.swift`). Facts:

- An empty capture classifies as idle, so a failed exec would fake a busy to idle transition.
- In Claude Code and Codex, Escape cancels an approval prompt; the last numbered option can be "yes, and do not ask again".
- Ctrl+K/Ctrl+U empty an input box from any cursor position without interrupting a busy agent; Ctrl+C would interrupt.
- Agents draw placeholders and suggestions faint.
- Claude Code names project folders after an escaped path that cannot be unescaped reliably (a directory may contain a dash).
- TUIs such as Claude Code hide the cursor but still park it on their input line.
- An arrow-key selection panel grows the terminal, which can push a pinned footer above the bottom rows; resizing or repainting can erase the footer briefly. Output arrives in repaint chunks.
- A forward find from row 0 on a long scrollback lands thousands of lines from the prompt.
- A joystick drag that sends keys on every direction change or dead-zone crossing produces bursts.

## Decision

- `SessionMonitor` feeds the status tracker only from complete polls.
- `AgentApproval.keys` denies with Escape and returns nil unless the pane still waits.
- `UnsentPrompt.clearSequence` uses Ctrl+K/Ctrl+U pairs per row; `plainLines` blanks faint text.
- `AgentHistory.recentDirectoriesCommand` reads `cwd` from the newest transcript in each project folder.
- `CaretController` tracks where hidden-cursor TUIs park the caret.
- `TerminalBridge` coalesces prompt checks for 150 ms and inspects only the screen. `ArrowPrompt` emits transitions only (a manual close lasts until the next prompt), searches the whole screen while visible, and waits 500 ms before hiding.
- A fresh find runs in reverse from the bottom.
- `CursorGesture.RepeatGate` sends one key, then pauses before repeating.

## Consequences

Agent interaction depends on current Claude Code and Codex screen layouts and key bindings; an agent UI change can need an update here.
