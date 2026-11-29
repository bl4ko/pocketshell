# 9. UI test techniques

## Status

Accepted

## Context

XCUITest has blind spots in `UITests/SmokeUITests.swift`:

- A slid terminal's accessibility frame still covers the tab strip, so element hit tests cannot tell whether the strip is reachable.
- The terminal view centre sits on the corner of split panes, so a centre tap can activate any pane.
- A vertical-axis SwiftUI `TextField` surfaces as a text view, not a text field.
- Reading another app's paste blocks on the system "Allow Paste" prompt.

## Decision

- Tab strip and pane checks tap through coordinates (`coordinate(withNormalizedOffset:)`), inside the top-left pane for caret checks.
- `openComposer` queries text views.
- `readPasteboardAllowingPaste` reads the pasteboard off the main thread and taps "Allow Paste".

## Consequences

Coordinate taps depend on layout; a layout change can need new offsets.
