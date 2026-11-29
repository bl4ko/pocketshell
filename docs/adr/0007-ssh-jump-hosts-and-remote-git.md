# 7. SSH jump hosts and remote git

## Status

Accepted

## Context

Jump hosts need a nested connection (`Packages/Core/Sources/SSHKit/SSHConnection.swift`, `jump`). A local port forward would expose a listening socket on the device. Git paths come from tmux and may be symlinked worktrees (`Packages/Core/Sources/GitKit/Git.swift`).

## Decision

- `jump` opens a direct-tcpip channel on the parent connection and runs a nested SSH client over it.
- `Git.command` uses `cd <dir> && git` rather than `git -C`, so the path resolves the way the shell would.

## Consequences

No local listener for jump hosts. Git commands run through a shell `cd`.
