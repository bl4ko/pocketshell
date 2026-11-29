# 1. tmux clone sessions and window identity

## Status

Accepted

## Context

Each device attaches to a per-device clone of a tmux session (`Packages/Core/Sources/TmuxKit/Tmux.swift`, `cloneName`, `attachCommand`, `cleanupClonesCommand`) so several devices can view different windows of one session. tmux has several behaviours that break the naive approach:

- With `renumber-windows` on, window indexes shift when a window closes. A saved index can point at a different window by the time a device reattaches. `window_id` (`@N`) is stable.
- tmux-resurrect saves every session, clones included, so a restored session can already carry a clone suffix; cloning it again nests the suffix forever.
- An untargeted `set-option` in the attach chain resolves against a client that has not attached yet: it lands nowhere (clones never expire) or on the whole server (`destroy-unattached` then kills every detached session).
- `destroy-unattached` set while the `-d` clone is still unattached destroys it at once.
- `select-window -t @N` for a killed window aborts the whole command chain.
- A clone stays grouped after its base session is deleted; a same-named session restored by tmux-resurrect is standalone. Clones from older builds or from a tmux that never ran the `destroy-unattached` check are left behind.
- tmux drops tabs from pane titles and rejects them in window names, while `pane_title` and `window_name` can contain `|`.
- `pane_title` is the hostname until the program sets one; shells set prompt titles. `automatic-rename` sets `window_name` to `[tmux]` in copy mode and `[dead]` for a dead pane.
- tmux `window-size latest` counts focus-in as client activity without the byte reaching the pane.
- A workspace written by a device that has not polled a window yet carries nil names for it (`Packages/Core/Sources/Models/ConfigExport.swift`, `preservingNames`).

## Decision

- Store `windowID` next to the index in `TabRecord` and `Tmux.Window`; select by `window_id` when known, guarded by an `if-shell -F` existence check that falls back to the index.
- `cloneName` strips an existing clone suffix through `baseSessionName` before adding `-psh-<tag>`.
- Every option in the attach chain has an explicit `-t <clone>`; `destroy-unattached on` is set after `attach-session`.
- `cleanupClonesCommand` removes only unattached, grouped clones older than 60 seconds.
- `listWindowsCommand` separates `pane_title` and `window_name` with a tab; `capturePaneSnapshotCommand` puts `window_name` last.
- `sessionTitle` ignores interactive shells; `isPlaceholderWindowName` treats `[tmux]` and `[dead]` as no name.
- `ConnectionController.nudgeTmuxSizing` sends focus-in (`ESC [ I`) so the focused device wins window sizing.
- `preservingNames` keeps the local name when the remote record has none.

## Consequences

Tabs survive window renumbering, tmux-resurrect restores, and devices that sync before polling. The attach chain is long and order-sensitive; reordering it or dropping a `-t` reintroduces the server-wide `destroy-unattached` failure.
