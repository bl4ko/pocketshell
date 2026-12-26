#if os(iOS)
    import Combine
    import Models
    import Testing
    import ToolbarUI
    import UIKit
    import UIKit.UIGestureRecognizerSubclass
    import VTKit

    @testable import TerminalUI

    private final class StatefulPan: UIPanGestureRecognizer {
        var forced = UIGestureRecognizer.State.possible
        override var state: UIGestureRecognizer.State {
            get { forced }
            set { forced = newValue }
        }
        func deliver(_ newState: UIGestureRecognizer.State) { forced = newState }
    }

    @MainActor
    private func makeTerminal() -> GhosttyTerminalView {
        let view = GhosttyTerminalView(font: .monospacedSystemFont(ofSize: 12, weight: .regular))
        view.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        view.layoutIfNeeded()
        return view
    }

    @MainActor
    private func cellPoint(_ view: GhosttyTerminalView, col: Int, row: Int) -> CGPoint {
        let metrics = view.metrics!
        return CGPoint(x: (CGFloat(col) + 0.5) * metrics.pointWidth, y: (CGFloat(row) + 0.5) * metrics.pointHeight)
    }

    @MainActor
    private func gestures(_ view: GhosttyTerminalView, _ bridge: TerminalBridge) -> GhosttyGestureCoordinator {
        view.onSend = { [weak bridge] in bridge?.processOutgoing($0) }
        bridge.view = view
        return GhosttyGestureCoordinator(bridge: bridge, view: view)
    }

    @MainActor
    @Test func terminalTitleChangeDoesNotPublish() {
        let bridge = TerminalBridge()
        var fired = 0
        let token = bridge.objectWillChange.sink { fired += 1 }
        bridge.setTerminalTitle("⠋ working")
        #expect(bridge.terminalTitle == "⠋ working")
        #expect(fired == 0)
        token.cancel()
    }

    @MainActor
    @Test func automaticRepliesFromOneFeedNeverReachTheHost() {
        let bridge = TerminalBridge()
        var sent: [Data] = []
        bridge.sendToHost = { sent.append($0) }
        let view = makeTerminal()
        _ = gestures(view, bridge)
        bridge.feed(Data("\u{1b}[c\u{1b}[>c\u{1b}[14t\u{1b}[16t\u{1b}[18t\u{1b}[19t\u{1b}[6n".utf8))
        #expect(sent == [Data("\u{1b}[1;1R".utf8)])
    }

    #if !targetEnvironment(macCatalyst)
        @MainActor
        @Test func cancelledSelectModePanEndsHandleDrag() {
            for state in [UIGestureRecognizer.State.cancelled, .failed] {
                let bridge = TerminalBridge()
                bridge.selectMode = true
                let view = makeTerminal()
                let coordinator = gestures(view, bridge)
                view.feed(Data("hello world\r\n".utf8))
                view.startPointerSelection(at: cellPoint(view, col: 0, row: 0))
                view.extendPointerSelection(to: cellPoint(view, col: 6, row: 0))
                #expect(view.grabSelectionHandle(at: cellPoint(view, col: 0, row: 0), slop: 10_000))
                #expect(view.selectionHandleDragActive)
                let pan = StatefulPan()
                view.addGestureRecognizer(pan)
                pan.deliver(state)
                #expect(pan.state == state)
                coordinator.handleScrollPan(pan)
                #expect(!view.selectionHandleDragActive)
            }
        }

        private final class FlickPan: UIPanGestureRecognizer {
            var forced = UIGestureRecognizer.State.possible
            var speed = CGPoint.zero
            override var state: UIGestureRecognizer.State {
                get { forced }
                set { forced = newValue }
            }
            override func velocity(in view: UIView?) -> CGPoint { speed }
        }

        @MainActor
        @Test func flickedScrollbackKeepsCoastingAfterTheFingerLifts() {
            let bridge = TerminalBridge()
            let view = makeTerminal()
            let coordinator = gestures(view, bridge)
            view.feed(Data((0..<200).map { "line \($0)" }.joined(separator: "\r\n").utf8))
            let pan = FlickPan()
            view.addGestureRecognizer(pan)
            pan.forced = .began
            coordinator.handleScrollPan(pan)
            pan.forced = .ended
            pan.speed = CGPoint(x: 0, y: 3000)
            coordinator.handleScrollPan(pan)
            #expect(view.scrolledToBottom)
            for _ in 0..<10 { coordinator.stepMomentum(by: 1.0 / 60) }
            #expect(!view.scrolledToBottom)
            let coasted = view.terminal.scrollbar.offset
            pan.forced = .began
            coordinator.handleScrollPan(pan)
            coordinator.stepMomentum(by: 1.0 / 60)
            #expect(view.terminal.scrollbar.offset == coasted)
        }

        @MainActor
        @Test func typingDuringAFlickStopsTheCoast() {
            let bridge = TerminalBridge()
            let view = makeTerminal()
            let coordinator = gestures(view, bridge)
            view.feed(Data((0..<200).map { "line \($0)" }.joined(separator: "\r\n").utf8))
            let pan = FlickPan()
            view.addGestureRecognizer(pan)
            pan.forced = .began
            coordinator.handleScrollPan(pan)
            pan.forced = .ended
            pan.speed = CGPoint(x: 0, y: 3000)
            coordinator.handleScrollPan(pan)
            for _ in 0..<5 { coordinator.stepMomentum(by: 1.0 / 60) }
            #expect(!view.scrolledToBottom)
            view.send(Data("x".utf8))
            #expect(view.scrolledToBottom)
            for _ in 0..<5 { coordinator.stepMomentum(by: 1.0 / 60) }
            #expect(view.scrolledToBottom)
        }

        private func key(_ label: String) -> ToolbarKey {
            ToolbarKey(label: label, action: .sequence(label))
        }

        @MainActor
        @Test func shortcutPanelRebuildsOnlyWhenInputsChange() {
            let bridge = TerminalBridge()
            let controller = TerminalViewController()
            controller.loadViewIfNeeded()
            let keys = [key("a")]
            let theme = TerminalTheme.pocketshell
            let saved = bridge.shortcutCategory
            defer { bridge.selectShortcutCategory(saved) }
            bridge.selectShortcutCategory(.favorites)

            controller.updateShortcuts(bridge: bridge, keys: keys, theme: theme)
            #expect(controller.shortcutRenderCount == 1)
            controller.updateShortcuts(bridge: bridge, keys: keys, theme: theme)
            #expect(controller.shortcutRenderCount == 1)

            bridge.selectShortcutCategory(.shell)
            controller.updateShortcuts(bridge: bridge, keys: keys, theme: theme)
            #expect(controller.shortcutRenderCount == 2)

            controller.updateShortcuts(bridge: bridge, keys: [key("b")], theme: theme)
            #expect(controller.shortcutRenderCount == 3)

            controller.terminalView.multiplexerMode.toggle()
            controller.updateShortcuts(bridge: bridge, keys: [key("b")], theme: theme)
            #expect(controller.shortcutRenderCount == 4)
        }

        @MainActor
        @Test func shortcutPanelTakesTheTypingKeyboardHeight() {
            let saved = TerminalViewController.keyboardHeights
            defer { TerminalViewController.keyboardHeights = saved }
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
            let controller = TerminalViewController()
            window.addSubview(controller.view)
            let screen = window.windowScene?.screen.bounds.size ?? window.bounds.size
            TerminalViewController.keyboardHeights = KeyboardHeights()
            TerminalViewController.keyboardHeights.record(308, screen: screen)
            let bridge = TerminalBridge()
            let keys = [key("a")]
            controller.updateShortcuts(bridge: bridge, keys: keys, theme: .pocketshell)
            bridge.toggleShortcuts()
            controller.updateShortcuts(bridge: bridge, keys: keys, theme: .pocketshell)
            #expect(controller.terminalView.inputView === controller.shortcutInput)
            #expect(controller.shortcutInput.frame.height == 308)

            TerminalViewController.keyboardHeights.record(320, screen: screen)
            bridge.toggleShortcuts()
            controller.updateShortcuts(bridge: bridge, keys: keys, theme: .pocketshell)
            bridge.toggleShortcuts()
            controller.updateShortcuts(bridge: bridge, keys: keys, theme: .pocketshell)
            #expect(controller.terminalView.inputView === controller.shortcutInput)
            #expect(controller.shortcutInput.frame.height == 320)
            #expect(controller.shortcutRenderCount == 1)
        }

        @MainActor
        @Test func shortcutInputViewFollowsBridgeWithoutRebuild() {
            let bridge = TerminalBridge()
            let controller = TerminalViewController()
            controller.loadViewIfNeeded()
            let keys = [key("a")]
            let theme = TerminalTheme.pocketshell

            controller.updateShortcuts(bridge: bridge, keys: keys, theme: theme)
            #expect(controller.terminalView.inputView == nil)
            bridge.toggleShortcuts()
            controller.updateShortcuts(bridge: bridge, keys: keys, theme: theme)
            #expect(controller.terminalView.inputView === controller.shortcutInput)
            #expect(controller.shortcutRenderCount == 1)
            bridge.toggleShortcuts()
            controller.updateShortcuts(bridge: bridge, keys: keys, theme: theme)
            #expect(controller.terminalView.inputView == nil)
            #expect(controller.shortcutRenderCount == 1)
        }
    #endif

    #if targetEnvironment(macCatalyst)
        private final class PointerPan: UIPanGestureRecognizer {
            var forced = UIGestureRecognizer.State.possible
            var point = CGPoint.zero
            override var state: UIGestureRecognizer.State {
                get { forced }
                set { forced = newValue }
            }
            override var buttonMask: UIEvent.ButtonMask { .primary }
            override func location(in view: UIView?) -> CGPoint { point }
            override func translation(in view: UIView?) -> CGPoint { .zero }
        }

        @MainActor
        @Test func cancelledCatalystSelectionPanEndsHandleDragAndNextPanStartsFresh() {
            for state in [UIGestureRecognizer.State.cancelled, .failed] {
                let view = makeTerminal()
                let coordinator = gestures(view, TerminalBridge())
                view.feed(Data("hello world\r\n".utf8))
                let start = cellPoint(view, col: 0, row: 0)
                view.startPointerSelection(at: start)
                view.extendPointerSelection(to: cellPoint(view, col: 6, row: 0))
                #expect(view.grabSelectionHandle(at: start, slop: 10_000))
                let pan = PointerPan()
                view.addGestureRecognizer(pan)
                pan.point = start
                pan.forced = .began
                coordinator.handleSelectionPan(pan)
                #expect(view.selectionHandleDragActive)
                #expect(coordinator.selectionStart != nil)
                pan.forced = state
                coordinator.handleSelectionPan(pan)
                #expect(!view.selectionHandleDragActive)
                #expect(coordinator.selectionStart == nil)
                pan.point = CGPoint(x: 300, y: 200)
                pan.forced = .began
                coordinator.handleSelectionPan(pan)
                #expect(!view.selectionHandleDragActive)
                #expect(coordinator.selectionStart == CGPoint(x: 300, y: 200))
            }
        }
    #endif

    #if !targetEnvironment(macCatalyst)
        private final class EndedTap: UITapGestureRecognizer {
            var point = CGPoint.zero
            override var state: UIGestureRecognizer.State {
                get { .ended }
                set {}
            }
            override func location(in view: UIView?) -> CGPoint { point }
        }

        @MainActor
        private func windowedTerminal() -> (GhosttyTerminalView, UIWindow) {
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
            let view = makeTerminal()
            window.addSubview(view)
            window.makeKeyAndVisible()
            return (view, window)
        }

        @MainActor
        @Test func mouseReportingTapSendsClickWithoutRaisingKeyboard() {
            let bridge = TerminalBridge()
            var sent: [Data] = []
            bridge.sendToHost = { sent.append($0) }
            let (view, window) = windowedTerminal()
            let coordinator = gestures(view, bridge)
            view.feed(Data("\u{1b}[?1000h\u{1b}[?1006h".utf8))
            #expect(!view.isFirstResponder)
            let tap = EndedTap()
            tap.point = cellPoint(view, col: 0, row: view.terminalRows - 1)
            #expect(!view.tapRaisesKeyboard(at: tap.point))
            view.addGestureRecognizer(tap)
            coordinator.handleTap(tap)
            #expect(!view.isFirstResponder)
            #expect(!sent.isEmpty)
            withExtendedLifetime(window) {}
        }

        @MainActor
        @Test func plainShellTapRaisesKeyboard() {
            let (view, window) = windowedTerminal()
            let coordinator = gestures(view, TerminalBridge())
            #expect(view.tapRaisesKeyboard(at: .zero))
            let tap = EndedTap()
            view.addGestureRecognizer(tap)
            coordinator.handleTap(tap)
            #expect(view.isFirstResponder)
            withExtendedLifetime(window) {}
        }

        @MainActor
        @Test func mouseReportingTapKeepsKeyboardWhenAlreadyUp() {
            let (view, window) = windowedTerminal()
            view.feed(Data("\u{1b}[?1000h".utf8))
            #expect(view.becomeFirstResponder())
            #expect(view.tapRaisesKeyboard(at: cellPoint(view, col: 0, row: view.terminalRows - 1)))
            withExtendedLifetime(window) {}
        }

        @MainActor
        @Test func mouseReportingTapMeasuresFromTheParkedCaretNotAMidRepaintCursor() {
            let view = makeTerminal()
            view.multiplexerMode = true
            view.feed(Data("\u{1b}[?1000h\u{1b}[?1006h\u{1b}[?25l\u{1b}[1;1H\u{1b}[?25h".utf8))
            view.feed(Data(("\u{1b}[?25l" + String(repeating: "\r\n", count: 10)).utf8))
            #expect(view.cursorViewportRow() == 10)
            #expect(view.committedCaret?.row == 0)
            #expect(!view.tapRaisesKeyboard(at: cellPoint(view, col: 4, row: 10)))
            #expect(view.tapRaisesKeyboard(at: cellPoint(view, col: 4, row: 1)))
        }

        @MainActor
        @Test func hiddenCursorParkedOnAnInputLinePublishesTheCaretPlacement() {
            let view = makeTerminal()
            view.multiplexerMode = true
            let bridge = TerminalBridge()
            view.onCaretPlacement = { bridge.caretPlacement = $0 }
            view.feed(Data("\u{1b}[?25l\u{1b}[8;3H".utf8))
            let line = view.metrics!.pointHeight
            #expect(bridge.caretPlacement == CaretPlacement(top: 7 * line, lineHeight: line, viewHeight: 300))
            view.feed(Data((String(repeating: "\r\n", count: 10) + "abc").utf8))
            #expect(view.cursorViewportRow() == 17)
            #expect(bridge.caretPlacement?.top == 7 * line)
        }

        @MainActor
        @Test func anEmptyChatKeepsTheHeaderAndMapsThePromptToItsDrawnRow() {
            let view = makeTerminal()
            view.multiplexerMode = true
            let rows = view.terminalRows
            view.feed(Data("\u{1b}[?1049hTabs\r\nStatus\u{1b}[8;1Hinput".utf8))
            view.bodySlide = 5 * view.lineHeight
            #expect(view.terminalRows == rows)
            #expect(view.cell(at: cellPoint(view, col: 2, row: 0)).row == 0)
            #expect(view.cell(at: cellPoint(view, col: 2, row: 1)).row == 1)
            let input = cellPoint(view, col: 2, row: 2)
            #expect(view.cell(at: input).row == 7)
            #expect(abs(view.caretFrame.midY - input.y) < 0.01)
            view.writePasteboard = { _ in }
            view.selectWord(at: input)
            #expect(view.selectedText() == "input")
            #expect(view.grabSelectionHandle(at: CGPoint(x: 0, y: input.y)))
            view.dragSelectionHandle(to: .zero)
            #expect(view.selectedText() == "input")
            var compositionTop: CGFloat?
            view.markedTextObserver = { [weak view] _, _ in compositionTop = view?.caretFrame.minY }
            view.setMarkedText("a", selectedRange: NSRange(location: 1, length: 0))
            #expect(compositionTop == view.caretFrame.minY)
            view.bodySlide = 0
            #expect(compositionTop == 7 * view.lineHeight)
            #expect(view.cell(at: input).row == 2)
            #expect(view.terminalRows == rows)
        }

        @MainActor
        @Test func fullChatMapsLinksAndSelectionToTheNewTopRows() throws {
            let view = makeTerminal()
            let bridge = TerminalBridge()
            let coordinator = gestures(view, bridge)
            view.multiplexerMode = true
            let rows = view.terminalRows
            let address = "https://example.org/report"
            let output = (3...(rows - 4)).map { row in
                "\u{1b}[\(row);1H" + (row == 6 ? address : "message \(row)")
            }.joined()
            view.feed(Data(("\u{1b}[?1049hTabs\r\nTitle" + output + "\u{1b}[\(rows - 3);1H> ").utf8))
            view.bodySlide = 5 * view.lineHeight
            let first = cellPoint(view, col: 0, row: 0)
            let second = cellPoint(view, col: 2, row: 1)
            #expect(view.accessibilityLineNumber(for: first) == 5)
            #expect(view.cell(at: second).row == 6)
            #expect(coordinator.link(at: first)?.absoluteString == address)
            let word = try #require(view.beginWordSelection(at: second))
            view.extendWordSelection(word, to: first)
            #expect(view.selectedText()?.hasPrefix(address) == true)
            view.clearSelection()
            view.bodySlide = 0
            #expect(view.cell(at: first).row == 0)
            #expect(view.terminalRows == rows)
        }

        @MainActor
        @Test func freshChatKeepsTapsSelectionAndCaretOnTheirDrawnRows() throws {
            let view = makeTerminal()
            let bridge = TerminalBridge()
            let coordinator = gestures(view, bridge)
            view.multiplexerMode = true
            let rows = view.terminalRows
            let prompt = rows - 4
            let url = "https://example.org/report"
            view.feed(
                Data(
                    ("\u{1b}[?1049h\u{1b}[?1002h\u{1b}[?1006hTabs\r\nTitle"
                        + "\u{1b}[4;3HFirst message\u{1b}[5;3H(\(url))"
                        + "\u{1b}[\(prompt - 2);3HWorking\u{1b}[\(prompt + 1);3H> \u{1b}[\(prompt + 1);5H").utf8))
            let line = view.lineHeight
            view.bodySlide = 5 * line
            let first = cellPoint(view, col: 3, row: 3)
            let last = cellPoint(view, col: 4, row: prompt - 5)
            #expect(view.accessibilityLineNumber(for: first) == 3)
            #expect(coordinator.link(at: cellPoint(view, col: 12, row: 4))?.absoluteString == url)
            #expect(view.cell(at: last).row == prompt)
            #expect(abs(view.caretFrame.midY - last.y) < 0.01)
            let word = try #require(view.beginWordSelection(at: first))
            #expect(view.selectedText() == "First")
            view.extendWordSelection(word, to: .zero)
            #expect(view.selectedText()?.contains("First") == true)
            view.clearSelection()
            view.bodySlide = 0
            #expect(view.terminalRows == rows)
            #expect(abs(view.caretFrame.minY - CGFloat(prompt) * line) < 0.01)
        }

        @MainActor
        @Test func aHiddenPromptThatSettlesWithoutNewOutputUpdatesTheViewport() {
            let (view, window) = windowedTerminal()
            view.multiplexerMode = true
            var now = 100.0
            view.caretClock = { now }
            view.feed(Data("\u{1b}[?1049h\u{1b}[?25l\u{1b}[4;1HFirst message\u{1b}[4;4H".utf8))
            now += CaretSettleGate().settleDelay + 0.05
            view.tick()
            view.bodySlide = 5 * view.lineHeight
            let first = cellPoint(view, col: 3, row: 3)
            view.feed(Data("\u{1b}[\(view.terminalRows - 3);1H> ".utf8))
            view.tick()
            #expect(view.committedCaret == nil)
            #expect(view.cell(at: first).row == 8)
            now += CaretSettleGate().settleDelay + 0.05
            view.caretTimer?.fire()
            view.tick()
            #expect(view.committedCaret == nil)
            #expect(view.cell(at: first).row == 3)
            withExtendedLifetime(window) {}
        }

        @MainActor
        @Test func aFontChangeWithTheSameGridRefreshesThePinnedRows() throws {
            let (view, window) = windowedTerminal()
            let cols = view.terminalCols
            let rows = view.terminalRows
            view.multiplexerMode = true
            view.feed(Data("\u{1b}[?1049hTabs\r\nTitle\u{1b}[\(rows - 2);4H".utf8))
            view.bodySlide = 5 * view.lineHeight
            view.tick()
            view.setFont(.monospacedSystemFont(ofSize: 22, weight: .regular))
            let metrics = try #require(view.metrics)
            view.frame.size = CGSize(
                width: (CGFloat(cols) + 0.1) * metrics.pointWidth, height: (CGFloat(rows) + 0.1) * metrics.pointHeight)
            view.layoutIfNeeded()
            view.tick()
            #expect(view.terminalCols == cols)
            #expect(view.terminalRows == rows)
            #expect(view.cell(at: cellPoint(view, col: 3, row: 1)).row == 1)
            withExtendedLifetime(window) {}
        }

        @MainActor
        @Test func unaddressedPromptAfterOutputParksOnceTheStreamGoesQuiet() {
            let (view, window) = windowedTerminal()
            view.multiplexerMode = true
            var now = 100.0
            view.caretClock = { now }
            var placements: [CaretPlacement] = []
            view.onCaretPlacement = { placements.append($0) }
            view.feed(Data("\u{1b}[?25h\u{1b}[1;5H".utf8))
            let scheduled = Date()
            view.feed(Data("\u{1b}[20;1Hkb$ ".utf8))
            let fed = Date()
            let line = view.metrics!.pointHeight
            #expect(placements.last?.top == 0)
            let settle = CaretSettleGate().settleDelay
            let wake = view.caretTimer?.fireDate ?? .distantPast
            #expect(wake >= scheduled.addingTimeInterval(settle) && wake <= fed.addingTimeInterval(settle))
            now += settle + 0.05
            view.caretTimer?.fire()
            view.tick()
            #expect(placements.last?.top == 19 * line)
            withExtendedLifetime(window) {}
        }

        @MainActor
        @Test func doubleTapCopiesOneWordInAMouseReportingPane() {
            let view = makeTerminal()
            let coordinator = gestures(view, TerminalBridge())
            view.multiplexerMode = true
            var copies: [String] = []
            view.writePasteboard = { copies.append($0) }
            view.feed(Data("\u{1b}[?1049h\u{1b}[?1002hfirst line\r\nsecond line".utf8))
            let tap = EndedTap()
            tap.point = cellPoint(view, col: 3, row: 1)
            view.addGestureRecognizer(tap)
            coordinator.handleDoubleTap(tap)
            #expect(view.selectedText() == "second")
            #expect(copies == ["second"])
        }

        private final class ScriptedPress: UILongPressGestureRecognizer {
            var forced = UIGestureRecognizer.State.possible
            var point = CGPoint.zero
            override var state: UIGestureRecognizer.State {
                get { forced }
                set { forced = newValue }
            }
            override func location(in view: UIView?) -> CGPoint { point }
        }

        @MainActor
        @Test func holdingNearAnOldHandleCopiesOnlyTheNewWordDespiteJitterAndRepaint() {
            let view = makeTerminal()
            let bridge = TerminalBridge()
            let coordinator = gestures(view, bridge)
            coordinator.install()
            view.multiplexerMode = true
            var copies: [String] = []
            view.writePasteboard = { copies.append($0) }
            view.feed(Data("\u{1b}[?1049h\u{1b}[?1002hfirst line\r\nsecond line\r\nthird line\r\nlast line".utf8))
            view.startPointerSelection(at: cellPoint(view, col: 0, row: 0))
            view.extendPointerSelection(to: cellPoint(view, col: 3, row: 3))
            let press = ScriptedPress()
            view.addGestureRecognizer(press)
            press.point = cellPoint(view, col: 2, row: 1)
            press.forced = .began
            coordinator.cursorGesture?.handlePress(press)
            view.feed(Data("\u{1b}[2;1Hsecond line\u{1b}[6;1Hworking...".utf8))
            #expect(view.selectedText() == "second")
            press.point.y += 12
            press.forced = .changed
            coordinator.cursorGesture?.handlePress(press)
            #expect(copies.isEmpty)
            press.forced = .ended
            coordinator.cursorGesture?.handlePress(press)
            for frame in 1...10 {
                view.feed(Data("\u{1b}[2;1Hsecond line\u{1b}[6;1Hworking \(frame)".utf8))
                #expect(view.selectedText() == "second")
            }
            #expect(copies == ["second"])
        }

        @MainActor
        @Test func firstHoldExtendsTheWholeWordInEitherDirectionAndCopiesOnce() {
            let view = makeTerminal()
            view.multiplexerMode = true
            let bridge = TerminalBridge()
            let coordinator = gestures(view, bridge)
            coordinator.install()
            var copies: [String] = []
            var sent: [Data] = []
            bridge.sendToHost = { sent.append($0) }
            view.writePasteboard = { copies.append($0) }
            view.feed(
                Data(
                    ("\u{1b}[?1049h\u{1b}[?1002h"
                        + Array(repeating: "│hello world│other", count: view.terminalRows)
                        .joined(separator: "\r\n")).utf8))
            let press = ScriptedPress()
            view.addGestureRecognizer(press)
            func deliver(_ state: UIGestureRecognizer.State, col: Int, row: Int) {
                press.point = cellPoint(view, col: col, row: row)
                press.forced = state
                coordinator.cursorGesture?.handlePress(press)
            }
            deliver(.began, col: 9, row: 3)
            #expect(view.selectedText() == "world")
            deliver(.changed, col: 5, row: 4)
            #expect(view.selectedText() == "world\nhello")
            deliver(.changed, col: 1, row: 2)
            #expect(view.selectedText() == "hello world\nhello world")
            #expect(copies.isEmpty)
            deliver(.ended, col: 1, row: 2)
            #expect(copies == ["hello world\nhello world"])
            #expect(sent.isEmpty)
        }

        private final class ScriptedPan: UIPanGestureRecognizer {
            var forced = UIGestureRecognizer.State.possible
            var point = CGPoint.zero
            var moved = CGPoint.zero
            override var state: UIGestureRecognizer.State {
                get { forced }
                set { forced = newValue }
            }
            override func location(in view: UIView?) -> CGPoint { point }
            override func translation(in view: UIView?) -> CGPoint { moved }
        }

        @MainActor
        @Test func panOnASelectionHandleMovesItWithoutSelectMode() {
            let view = makeTerminal()
            let coordinator = gestures(view, TerminalBridge())
            view.feed(Data("hello world".utf8))
            view.selectWord(at: cellPoint(view, col: 8, row: 0))
            #expect(view.selectedText() == "world")
            let metrics = view.metrics!
            let handle = CGPoint(x: 6 * metrics.pointWidth, y: 2)
            let pan = ScriptedPan()
            view.addGestureRecognizer(pan)
            pan.moved = CGPoint(x: -2 * metrics.pointWidth, y: 0)
            pan.point = CGPoint(x: handle.x + pan.moved.x, y: handle.y)
            for state in [UIGestureRecognizer.State.began, .changed, .ended] {
                pan.forced = state
                coordinator.handleScrollPan(pan)
            }
            #expect(view.selectedText() == "o world")
            #expect(!view.selectionHandleDragActive)
        }

        @MainActor
        @Test func multiplexerSelectDragIsForwardedAsMouseDrag() {
            let bridge = TerminalBridge()
            bridge.selectMode = true
            var sent = ""
            bridge.sendToHost = { sent += String(decoding: $0, as: UTF8.self) }
            let view = makeTerminal()
            let coordinator = gestures(view, bridge)
            view.multiplexerMode = true
            view.feed(Data("\u{1b}[?1002h\u{1b}[?1006h".utf8))
            let pan = ScriptedPan()
            view.addGestureRecognizer(pan)
            pan.point = CGPoint(x: 55, y: 45)
            pan.moved = CGPoint(x: 20, y: 0)
            pan.forced = .began
            coordinator.handleScrollPan(pan)
            pan.point = CGPoint(x: 205, y: 105)
            pan.forced = .changed
            coordinator.handleScrollPan(pan)
            pan.forced = .ended
            coordinator.handleScrollPan(pan)
            func sgr(_ x: CGFloat, _ y: CGFloat) -> String {
                let cell = view.cell(at: CGPoint(x: x, y: y))
                return "\(cell.col + 1);\(cell.row + 1)"
            }
            #expect(sgr(35, 45) != sgr(205, 105))
            #expect(
                sent
                    == "\u{1b}[<0;\(sgr(35, 45))M\u{1b}[<32;\(sgr(55, 45))M"
                    + "\u{1b}[<32;\(sgr(205, 105))M\u{1b}[<0;\(sgr(205, 105))m")
            #expect(!view.selectionActive)
            #expect(!bridge.selectMode)
        }

        @MainActor
        @Test func swipeDuringSelectionDoesNotSwitchWindows() {
            let bridge = TerminalBridge()
            var sent: [Data] = []
            bridge.sendToHost = { sent.append($0) }
            let view = makeTerminal()
            let coordinator = gestures(view, bridge)
            view.multiplexerMode = true
            let swipe = UISwipeGestureRecognizer()
            swipe.direction = .left
            view.addGestureRecognizer(swipe)
            bridge.selectMode = true
            coordinator.handleWindowSwipe(swipe)
            #expect(sent.isEmpty)
            bridge.selectMode = false
            view.feed(Data("hello world\r\n".utf8))
            view.selectWord(at: cellPoint(view, col: 0, row: 0))
            #expect(view.selectionActive)
            coordinator.handleWindowSwipe(swipe)
            #expect(sent.isEmpty)
            view.clearSelection()
            coordinator.handleWindowSwipe(swipe)
            #expect(sent == [Data("\u{02}n".utf8)])
        }

        @MainActor
        @Test func mouseReportingTapOnInputLineRaisesKeyboard() {
            let bridge = TerminalBridge()
            var sent: [Data] = []
            bridge.sendToHost = { sent.append($0) }
            let (view, window) = windowedTerminal()
            let coordinator = gestures(view, bridge)
            let rows = view.terminalRows
            view.feed(Data("\u{1b}[?1000h\u{1b}[?1006h\u{1b}[\(rows - 1);3H".utf8))
            let tap = EndedTap()
            tap.point = cellPoint(view, col: 0, row: rows - 1)
            #expect(view.tapRaisesKeyboard(at: tap.point))
            #expect(!view.tapRaisesKeyboard(at: cellPoint(view, col: 0, row: 0)))
            view.addGestureRecognizer(tap)
            coordinator.handleTap(tap)
            #expect(view.isFirstResponder)
            #expect(!sent.isEmpty)
            withExtendedLifetime(window) {}
        }

        @MainActor
        @Test func tapOnTheCaretOffersPasteAndSelect() {
            let (view, window) = windowedTerminal()
            let coordinator = gestures(view, TerminalBridge())
            view.feed(Data("$ echo hi".utf8))
            let focusing = EndedTap()
            focusing.point = cellPoint(view, col: 8, row: 0)
            view.addGestureRecognizer(focusing)
            coordinator.handleTap(focusing)
            #expect(view.isFirstResponder)
            #expect(view.editMenuPoint == nil)
            let tap = EndedTap()
            tap.point = cellPoint(view, col: 8, row: 0)
            view.addGestureRecognizer(tap)
            coordinator.handleTap(tap)
            #expect(view.editMenuPoint == tap.point)
            let distant = EndedTap()
            distant.point = cellPoint(view, col: 30, row: 6)
            view.addGestureRecognizer(distant)
            view.editMenuPoint = nil
            coordinator.handleTap(distant)
            #expect(view.editMenuPoint == nil)
            let select = #selector(UIResponderStandardEditActions.select(_:))
            let paste = #selector(UIResponderStandardEditActions.paste(_:))
            view.editMenuPoint = tap.point
            #expect(view.canPerformAction(select, withSender: nil))
            #expect(view.canPerformAction(paste, withSender: nil))
            view.select(nil)
            #expect(view.selectedText() == "hi")
            #expect(!view.canPerformAction(select, withSender: nil))
            withExtendedLifetime(window) {}
        }

        @MainActor
        @Test func tappingAnAddressOrHyperlinkOpensItWithoutRaisingTheKeyboard() {
            let (view, window) = windowedTerminal()
            let coordinator = gestures(view, TerminalBridge())
            var opened: [URL] = []
            coordinator.openURL = { opened.append($0) }
            view.feed(
                Data("go https://example.com/a and \u{1b}]8;;https://example.com/b\u{1b}\\docs\u{1b}]8;;\u{1b}\\".utf8))
            let tap = EndedTap()
            view.addGestureRecognizer(tap)
            tap.point = cellPoint(view, col: 8, row: 0)
            coordinator.handleTap(tap)
            tap.point = cellPoint(view, col: 30, row: 0)
            coordinator.handleTap(tap)
            #expect(!view.isFirstResponder)
            tap.point = cellPoint(view, col: 1, row: 0)
            coordinator.handleTap(tap)
            #expect(view.isFirstResponder)
            #expect(opened.map(\.absoluteString) == ["https://example.com/a", "https://example.com/b"])
            withExtendedLifetime(window) {}
        }

        @MainActor
        @Test func ignoresConcealedAndNonWebHyperlinks() {
            let view = makeTerminal()
            let coordinator = gestures(view, TerminalBridge())
            view.feed(Data("\u{1b}]8;;file:///test\u{1b}\\https://example.org\u{1b}]8;;\u{1b}\\".utf8))
            view.feed(Data("\r\n\u{1b}[8m\u{1b}]8;;https://example.org\u{1b}\\hidden\u{1b}]8;;\u{1b}\\".utf8))
            #expect(coordinator.link(at: cellPoint(view, col: 10, row: 0)) == nil)
            #expect(coordinator.link(at: cellPoint(view, col: 2, row: 1)) == nil)
        }

        @MainActor
        @Test func tappingHerdrLinksAfterKeyboardSlideDoesNotClickThePane() {
            let bridge = TerminalBridge()
            var sent: [Data] = []
            bridge.sendToHost = { sent.append($0) }
            let (view, window) = windowedTerminal()
            view.multiplexerMode = true
            let coordinator = gestures(view, bridge)
            var opened: [URL] = []
            coordinator.openURL = { opened.append($0) }
            let address = "https://example.org/v/benchmark.html"
            view.feed(
                Data(
                    ("\u{1b}[?1049h\u{1b}[?1002h\u{1b}[?1006h"
                        + "\u{1b}[8;7H\u{1b}[4mView the full benchmark with screenshots\u{1b}[0m"
                        + "\u{1b}[9;7H(\u{1b}[4;34m\(address)\u{1b}[0m)").utf8))
            view.bodySlide = 5 * view.lineHeight
            let tap = EndedTap()
            view.addGestureRecognizer(tap)
            for row in [2, 3] {
                tap.point = cellPoint(view, col: 17, row: row)
                coordinator.handleTap(tap)
            }
            #expect(opened.map(\.absoluteString) == [address, address])
            #expect(!view.isFirstResponder)
            #expect(sent.isEmpty)
            tap.point = cellPoint(view, col: 2, row: 2)
            coordinator.handleTap(tap)
            #expect(opened.count == 2)
            #expect(!sent.isEmpty)
            withExtendedLifetime(window) {}
        }

        @MainActor
        @Test func selectionAndStoppingScrollDoNotFollowLinks() {
            let bridge = TerminalBridge()
            let view = makeTerminal()
            let coordinator = gestures(view, bridge)
            coordinator.openURL = { _ in Issue.record("Unexpected navigation") }
            view.feed(Data(Array(repeating: "https://example.org", count: 40).joined(separator: "\r\n").utf8))
            let tap = EndedTap()
            tap.point = cellPoint(view, col: 4, row: 1)
            view.addGestureRecognizer(tap)
            bridge.selectMode = true
            coordinator.handleTap(tap)
            bridge.selectMode = false
            view.writePasteboard = { _ in }
            coordinator.handleDoubleTap(tap)
            #expect(view.selectionActive)
            coordinator.handleTap(tap)
            #expect(!view.selectionActive)
            let pan = FlickPan()
            view.addGestureRecognizer(pan)
            pan.forced = .ended
            pan.speed = CGPoint(x: 0, y: 3000)
            coordinator.handleScrollPan(pan)
            coordinator.handleTap(tap)
        }

        @MainActor
        @Test func closeKeyboardResignsTerminalAndTextField() {
            let bridge = TerminalBridge()
            let (view, window) = windowedTerminal()
            bridge.view = view
            #expect(view.becomeFirstResponder())
            bridge.closeKeyboard()
            #expect(!view.isFirstResponder)
            let field = UITextField(frame: CGRect(x: 0, y: 0, width: 100, height: 30))
            window.addSubview(field)
            #expect(field.becomeFirstResponder())
            bridge.closeKeyboard()
            #expect(!field.isFirstResponder)
            withExtendedLifetime(window) {}
        }

        @MainActor
        @Test func imeCompositionWrapsLongTextWithinVisibleBounds() {
            let overlay = IMECompositionView()
            let font = UIFont.monospacedSystemFont(ofSize: 14, weight: .regular)
            let visible = CGRect(x: 0, y: 0, width: 200, height: 300)
            let shortCaret = CGRect(x: 10, y: 40, width: 10, height: 20)
            overlay.update(
                text: "かな", clause: NSRange(location: 0, length: 2), font: font,
                foreground: .white, background: .black, caret: shortCaret, visible: visible)
            let singleLineHeight = overlay.frame.height
            #expect(!overlay.isHidden)
            #expect(overlay.frame.width < visible.width)

            let longText = String(repeating: "あいうえお", count: 12)
            let bottomCaret = CGRect(x: 80, y: 280, width: 10, height: 20)
            overlay.update(
                text: longText, clause: NSRange(location: 0, length: 5), font: font,
                foreground: .white, background: .black, caret: bottomCaret, visible: visible)
            #expect(overlay.frame.width <= visible.width)
            #expect(overlay.frame.height > singleLineHeight)
            #expect(overlay.frame.minY >= visible.minY)
            #expect(overlay.frame.maxY == bottomCaret.maxY)
        }
    #endif
#endif
