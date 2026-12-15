# pocketshell

iOS SSH terminal + VNC client for managing Herdr and tmux AI agent sessions (Claude Code, Codex, opencode) from your iPhone. Includes a watchOS companion app and a home/lock-screen widget.

Built for one workflow: agents run in a persistent multiplexer on a machine at home, you check on them, answer their prompts, and kick off new work from wherever you are.

## Features

**Terminal**
- Full SSH terminal (libghostty-vt with a Metal renderer) with tabs and automatic discovery of running Herdr and tmux sessions
- Herdr's semantic working / blocked / done state, with screen-based status detection for tmux and plain shells
- Optional private Cloudflare/APNs relay for reliable Herdr alerts while PocketShell is suspended
- Notification taps reconnect to the named Herdr session and focus the exact workspace
- Native Herdr controls: a finger-sized switcher for workspaces, tabs, panes and agents with their status, a focus mode that gives the screen to the zoomed Herdr pane, and quick create for tabs, splits, workspaces and worktrees with an optional agent
- Special-keys toolbar (esc, ctrl, tab, arrows, custom sequences), editable via `toolbar.json`
- Hands-free voice mode on iPhone (toolbar waveform key): a voice assistant that tells you what your agents are doing, asks you their questions, sends your prompts, and reads their replies aloud, also locked or in the background with a Live Activity; an AirPods stem press mutes and unmutes the mic
- Dictation in the message bar (mic button): types what you say, with "send", "escape", "enter", a digit, and "go to <tab>" as spoken commands; an AirPods stem press pauses listening
- Snippets: type into the terminal or exec-and-show-output
- Paste images from the clipboard — uploaded to the remote host, path inserted at the cursor
- Font zoom, themes, auto-reconnect with backoff on network change or foregrounding

**Security**
- Secure Enclave P-256 device key (software Keychain fallback); export the public key from the Keys screen
- Import existing OpenSSH ed25519/P-256 keys, including passphrase-encrypted ones
- TOFU host-key pinning — key mismatch refuses to connect
- Passwords stored in the Keychain, optional Face ID app lock

**Beyond the terminal**
- VNC remote desktop (RoyalVNCKit), incl. macOS Screen Sharing with ARD auth
- watchOS app: glanceable session status on your wrist
- Widget: agent session status on the home/lock screen

## Requirements

- iOS 17+, Xcode 16+
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)
- A host running [Herdr](https://herdr.dev) or `tmux` that you can reach over SSH

## Install

```sh
git clone https://github.com/bl4ko/pocketshell
cd pocketshell
xcodegen generate
open pocketshell.xcodeproj
```

In Xcode: select your device, set your signing team (with a free Apple ID the app must be re-installed every 7 days), and Run. Then open the Keys screen in the app and add the device public key to `~/.ssh/authorized_keys` on your hosts.

For reliable background Herdr alerts, deploy the private [push relay](Relay/README.md), then enter its URL and pairing secret under Settings → Reliable Herdr push. PocketShell installs the event plugin on each selected host over SSH.

## Development

```sh
swift test --package-path Packages/Core   # unit + sshd integration tests (no simulator needed)
./Scripts/uitest.sh                       # e2e UI tests against a throwaway sshd + tmux
```

Architecture, testing workflow, and contributor guidance live in [CLAUDE.md](CLAUDE.md) (`AGENTS.md` symlinks to it).

GitHub is a read-only mirror; PRs are not merged, open an issue.
