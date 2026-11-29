# 3. iOS and Catalyst platform workarounds

## Status

Accepted

## Context

Several UIKit, SwiftUI, and Catalyst behaviours forced specific code shapes:

- On a first launch the scene is often not connected yet, so `onAppear` iterates over no windows and the chrome keeps the system style (`App/AppTheme.swift`).
- A fourth trailing toolbar item lands in the system overflow menu, which iOS 26 renders but does not open reliably (`App/HostTabsScreen.swift`).
- Liquid Glass toolbar items re-tint against the terminal behind them and flash grey while content slides with the keyboard (`HostTabsScreen.swift`, `withoutGlass`).
- Catalyst's focus engine eats shift+tab before the terminal sees it (`SSHTerminalView.swift`).
- `pressesBegan` repeats on a fixed timer; `UIKeyCommand` follows the system key-repeat rate.
- Hiding the terminal view resigns first responder (`TerminalBridge.swift`, `suspendRendering`).
- `.contextMenu` breaks the secure paste control: its press effect drops the authentication and iOS prompts (`TerminalToolbar.swift`).
- Callbacks formed on the main actor trap when audio or speech threads call them (`VoiceKit/VoiceListener.swift`).

## Decision

- `AppTheme` also overrides window styles on `UIScene.didActivateNotification`.
- The terminal screen keeps exactly three trailing toolbar items.
- `withoutGlass` turns off the glass background on iOS 26.
- Shift+tab and arrows are `UIKeyCommand`s with priority over system behaviour.
- Rendering is suspended at the layer, not the view.
- The clipboard button opens its menu through a `LongPressGesture` and a `confirmationDialog`.
- Speech authorization and audio callbacks are `nonisolated` static functions.

## Consequences

Each point is tied to an OS version; recheck on major iOS and macOS releases and drop the workaround when the platform fixes it.
