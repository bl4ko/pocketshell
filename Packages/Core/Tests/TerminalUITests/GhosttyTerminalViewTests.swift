#if os(iOS)
    import Foundation
    import Metal
    import Models
    import QuartzCore
    import Testing
    import UIKit
    import VTKit

    @testable import TerminalUI

    @MainActor
    private func makeGhostty(width: CGFloat = 400, height: CGFloat = 300) -> GhosttyTerminalView {
        let view = GhosttyTerminalView(font: .monospacedSystemFont(ofSize: 12, weight: .regular))
        view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        view.layoutIfNeeded()
        return view
    }

    @MainActor
    private func point(_ view: GhosttyTerminalView, col: Int, row: Int) -> CGPoint {
        let metrics = view.metrics!
        return CGPoint(
            x: (CGFloat(col) + 0.5) * metrics.pointWidth, y: (CGFloat(row) + 0.5) * metrics.pointHeight)
    }

    @MainActor
    @Suite(.serialized)
    struct GhosttyTerminalViewTests {
        @Test func keyboardAppearanceFollowsTheThemeChrome() {
            let view = makeGhostty()
            view.applyTheme(.defaultTheme)
            #expect(view.keyboardAppearance == .dark)
            view.applyTheme(.pocketshellLight)
            #expect(view.keyboardAppearance == .light)
        }

        @Test func layoutSizesTheGridFromTheFont() {
            let view = makeGhostty()
            var reported: (Int, Int)?
            view.onResize = { reported = ($0, $1) }
            view.frame.size.height = 200
            view.layoutIfNeeded()
            let metrics = view.metrics!
            #expect(view.terminalCols == Int(400 * metrics.scale) / metrics.width)
            #expect(view.terminalRows == Int(200 * metrics.scale) / metrics.height)
            #expect(reported?.1 == view.terminalRows)
        }

        @Test func screenLinesScrubNUL() {
            let view = makeGhostty()
            view.feed(Data("export\u{1b}[1CTART_HOME".utf8))
            #expect(view.screenLines()[0] == "export TART_HOME")
        }

        @Test func pointerSelectionIncludesBothEnds() {
            let view = makeGhostty()
            view.feed(Data("hello world".utf8))
            view.startPointerSelection(at: point(view, col: 4, row: 0))
            view.extendPointerSelection(to: point(view, col: 0, row: 0))
            #expect(view.selectedText() == "hello")
            view.startPointerSelection(at: point(view, col: 6, row: 0))
            view.extendPointerSelection(to: point(view, col: 10, row: 0))
            #expect(view.selectedText() == "world")
        }

        @Test func handleDragKeepsTheGrabbedEdge() {
            let view = makeGhostty()
            view.feed(Data("hello world".utf8))
            view.startPointerSelection(at: point(view, col: 6, row: 0))
            view.extendPointerSelection(to: point(view, col: 10, row: 0))
            let metrics = view.metrics!
            let nearStart = CGPoint(x: 6 * metrics.pointWidth + 3, y: 4)
            #expect(view.grabSelectionHandle(at: nearStart, slop: 30))
            #expect(view.selectedText() == "world")
            view.dragSelectionHandle(to: nearStart)
            #expect(view.selectedText() == "world")
            view.dragSelectionHandle(to: CGPoint(x: nearStart.x - metrics.pointWidth * 2, y: nearStart.y))
            #expect(view.selectedText() == "o world")
            view.endSelectionHandleDrag()
            #expect(!view.selectionHandleDragActive)
        }

        @Test func wordAndRowSelection() {
            let view = makeGhostty()
            view.feed(Data("foo barbaz qux".utf8))
            view.selectWord(at: point(view, col: 5, row: 0))
            #expect(view.selectedText() == "barbaz")
            view.selectRow(at: point(view, col: 0, row: 0))
            #expect(view.selectedText() == "foo barbaz qux")
            view.clearSelection()
            #expect(!view.selectionActive)
        }

        #if !targetEnvironment(macCatalyst)
            @Test func draggingAWordHandleAcrossRowsStaysInsideItsPane() {
                let view = makeGhostty()
                view.multiplexerMode = true
                var copied: [String] = []
                view.writePasteboard = { copied.append($0) }
                let row = "abc▏hello world▐│other pane"
                view.feed(
                    Data(
                        ("\u{1b}[?1049h\u{1b}[?1002h"
                            + Array(repeating: row, count: view.terminalRows)
                            .joined(separator: "\r\n")).utf8))
                view.selectWord(at: point(view, col: 12, row: 1))
                #expect(copied == ["world"])
                #expect(view.grabSelectionHandle(at: point(view, col: 14, row: 1)))
                view.dragSelectionHandle(to: point(view, col: 8, row: 3))
                view.endSelectionHandleDrag()
                view.terminal.updateScreen()
                #expect(view.terminal.screen.selection[1] == 10...14)
                #expect(view.terminal.screen.selection[2] == 4...14)
                #expect(view.terminal.screen.selection[3] == 4...8)
                #expect(copied.last == "world\nhello world\nhello")
                #expect(view.grabSelectionHandle(at: point(view, col: 8, row: 3)))
                view.dragSelectionHandle(to: point(view, col: 24, row: 3))
                view.endSelectionHandleDrag()
                #expect(copied.last == "world\nhello world\nhello world")
            }

            @Test func finishedSelectionsGoStraightToThePasteboard() {
                let view = makeGhostty()
                var copied: [String] = []
                view.writePasteboard = { copied.append($0) }
                view.feed(Data("foo barbaz qux".utf8))
                view.selectWord(at: point(view, col: 5, row: 0))
                #expect(copied == ["barbaz"])
                #expect(view.grabSelectionHandle(at: point(view, col: 9, row: 0)))
                view.dragSelectionHandle(to: point(view, col: 13, row: 0))
                #expect(copied == ["barbaz"])
                view.endSelectionHandleDrag()
                #expect(copied == ["barbaz", "barbaz qux"])
                view.endSelectionHandleDrag()
                #expect(copied.count == 2)
            }

            @Test func blankPressDoesNotCopyThePreviousSelection() {
                let view = makeGhostty()
                var copies: [String] = []
                view.writePasteboard = { copies.append($0) }
                view.feed(Data("previous".utf8))
                view.selectWord(at: point(view, col: 2, row: 0))
                view.selectWord(at: point(view, col: 2, row: 4))
                #expect(copies == ["previous"])
            }
        #endif

        @Test func editMenuOffersCopyOnlyWithASelection() {
            let view = makeGhostty()
            view.feed(Data("foo bar".utf8))
            let copy = #selector(UIResponderStandardEditActions.copy(_:))
            let paste = #selector(UIResponderStandardEditActions.paste(_:))
            #expect(!view.canPerformAction(copy, withSender: nil))
            #expect(view.canPerformAction(paste, withSender: nil))
            view.selectWord(at: point(view, col: 5, row: 0))
            #expect(view.canPerformAction(copy, withSender: nil))
        }

        @Test func copyPutsSelectionOnThePasteboard() {
            let view = makeGhostty()
            var copied: [String] = []
            view.writePasteboard = { copied.append($0) }
            view.feed(Data("copy\u{1b}[2Cme".utf8))
            view.startPointerSelection(at: point(view, col: 0, row: 0))
            view.extendPointerSelection(to: point(view, col: 7, row: 0))
            view.copySelectionToPasteboard()
            view.feed(Data("\u{1b}]52;c;aGk=\u{07}".utf8))
            #expect(copied == ["copy  me", "hi"])
            #expect(!view.selectionActive)
        }

        @Test func findSelectsTheMatchAfterWideCharacters() {
            let view = makeGhostty()
            view.feed(Data("日本 foo 漢字".utf8))
            #expect(view.find("FOO", forward: true))
            #expect(view.selectedText() == "foo")
            #expect(view.find("漢字", forward: true))
            #expect(view.selectedText() == "漢字")
        }

        @Test func findMatchesAcrossASoftWrap() {
            let view = makeGhostty()
            view.feed(Data((String(repeating: "x", count: view.terminalCols - 3) + "needle\r\n").utf8))
            #expect(view.find("needle", forward: true))
            #expect(view.selectedText() == "needle")
            view.clearFind()
            #expect(view.find("needle", forward: false))
            #expect(view.selectedText() == "needle")
        }

        @Test func editMenuSelectAllSelectsTheWholeBuffer() {
            let view = makeGhostty()
            view.feed(Data("first\r\nsecond".utf8))
            var copies: [String] = []
            view.writePasteboard = { copies.append($0) }
            let selectAll = #selector(UIResponderStandardEditActions.selectAll(_:))
            #expect(view.canPerformAction(selectAll, withSender: nil))
            view.selectAll(nil)
            #if targetEnvironment(macCatalyst)
                #expect(copies.isEmpty)
            #else
                #expect(copies == ["first\nsecond"])
            #endif
            #expect(view.selectedText() == "first\nsecond")
        }

        @Test func linkTapAfterWideCharactersResolvesTheURL() {
            let view = makeGhostty()
            let gestures = GhosttyGestureCoordinator(bridge: TerminalBridge(), view: view)
            view.feed(Data("漢字 https://example.com/abc".utf8))
            #expect(gestures.openLink(at: point(view, col: 27, row: 0)))
        }

        @Test func linkTapOpensTheHyperlinkTargetBehindLabelText() {
            let view = makeGhostty()
            let gestures = GhosttyGestureCoordinator(bridge: TerminalBridge(), view: view)
            view.feed(Data("see \u{1b}]8;;https://example.com/pr/7\u{1b}\\PR #7\u{1b}]8;;\u{1b}\\ now".utf8))
            #expect(gestures.link(at: point(view, col: 5, row: 0)) == URL(string: "https://example.com/pr/7"))
            #expect(gestures.link(at: point(view, col: 1, row: 0)) == nil)
        }

        @Test func progressReportsDrawABarAlongTheTop() {
            let view = makeGhostty()
            #expect(view.progressBar.isHidden)
            view.feed(Data("\u{1b}]9;4;1;40\u{07}".utf8))
            #expect(!view.progressBar.isHidden)
            #expect(view.progressBar.fraction == 0.4)
            #expect(view.progressBar.frame == CGRect(x: 0, y: 0, width: 400, height: 2))
            view.feed(Data("\u{1b}]9;4;2\u{07}".utf8))
            #expect(view.progressBar.fraction == 0.4)
            #expect(view.progressBar.color == .systemRed)
            view.feed(Data("\u{1b}]9;4;3\u{07}".utf8))
            #expect(view.progressBar.fraction == nil)
            view.feed(Data("\u{1b}]9;4;0\u{07}".utf8))
            #expect(view.progressBar.isHidden)
        }

        @Test func scrollingUpdatesAccessibilityPosition() {
            let view = makeGhostty()
            view.feed(Data((0..<100).map { "line \($0)" }.joined(separator: "\r\n").utf8))
            #expect(view.accessibilityValue == "bottom")
            view.scrollViewport(up: 5)
            #expect(view.accessibilityValue == "history")
            #expect(!view.scrolledToBottom)
            view.scrollViewport(up: -5)
            #expect(view.accessibilityValue == "bottom")
        }

        @Test func voiceOverReadsTheVisibleLinesAndPagesThroughHistory() throws {
            let view = makeGhostty()
            view.feed(Data((0..<100).map { "line \($0)" }.joined(separator: "\r\n").utf8))
            let reading = try #require(view as Any as? UIAccessibilityReadingContent)
            let rows = view.terminalRows
            #expect(reading.accessibilityLineNumber(for: point(view, col: 0, row: 2)) == 2)
            #expect(reading.accessibilityContent(forLineNumber: 2) == "line \(100 - rows + 2)")
            #expect(reading.accessibilityPageContent()?.hasPrefix("line \(100 - rows)\nline \(101 - rows)") == true)
            #expect(reading.accessibilityFrame(forLineNumber: 2).height == view.metrics!.pointHeight)
            #expect(view.accessibilityScroll(.up))
            #expect(view.accessibilityValue == "history")
            #expect(reading.accessibilityContent(forLineNumber: 0) == "line \(100 - 2 * rows)")
            #expect(view.accessibilityScroll(.down))
            #expect(view.accessibilityValue == "bottom")
            #expect(!view.accessibilityScroll(.down))
        }

        @Test func typedOutputScrollsBackToTheBottom() {
            let view = makeGhostty()
            var sent: [Data] = []
            view.onSend = { sent.append($0) }
            view.feed(Data((0..<100).map { "line \($0)" }.joined(separator: "\r\n").utf8))
            view.scrollViewport(up: 5)
            view.insertText("x")
            #expect(sent == [Data("x".utf8)])
            #expect(view.scrolledToBottom)
        }

        @Test func returnKeySendsCarriageReturn() {
            let view = makeGhostty()
            var sent: [Data] = []
            view.onSend = { sent.append($0) }
            view.insertText("\n")
            view.deleteBackward()
            #expect(sent == [Data([0x0d]), Data([0x7f])])
        }

        @Test func trackpadStepsNearTheStartAndRepeatsWhileHeldFar() {
            let view = makeGhostty()
            var sent: [Data] = []
            var now = 0.0
            view.onSend = { sent.append($0) }
            view.trackpadClock = { now }
            let left = Data(view.terminal.encodeKey(.left))
            let right = Data(view.terminal.encodeKey(.right))
            view.beginFloatingCursor(at: CGPoint(x: 200, y: 100))
            view.updateFloatingCursor(at: CGPoint(x: 206, y: 100))
            view.updateFloatingCursor(at: CGPoint(x: 200, y: 140))
            #expect(sent == [right, left])
            now = 1
            view.trackpadTick()
            #expect(sent == [right, left])
            #expect(view.trackpadTimer == nil)

            view.updateFloatingCursor(at: CGPoint(x: 360, y: 100))
            #expect(sent == [right, left, right])
            #expect(view.trackpadTimer != nil)
            sent.removeAll()
            for step in 1...25 {
                now = 1 + Double(step) * 0.01
                view.trackpadTick()
            }
            #expect(sent.count >= 10)
            #expect(sent.allSatisfy { $0 == right })

            view.endFloatingCursor()
            #expect(view.trackpadTimer == nil)
            sent.removeAll()
            now = 5
            view.trackpadTick()
            view.updateFloatingCursor(at: CGPoint(x: 100, y: 100))
            #expect(sent.isEmpty)
        }

        @Test func trackpadRepeatsVerticallyOnTheAlternateScreen() {
            let view = makeGhostty()
            var sent: [Data] = []
            var now = 0.0
            view.onSend = { sent.append($0) }
            view.trackpadClock = { now }
            view.feed(Data("\u{1b}[?1049h".utf8))
            let up = Data(view.terminal.encodeKey(.up))
            view.beginFloatingCursor(at: CGPoint(x: 200, y: 150))
            view.updateFloatingCursor(at: CGPoint(x: 200, y: 60))
            #expect(sent == [up])
            now = 1
            view.trackpadTick()
            #expect(sent == [up, up])
        }

        @Test func trackpadRepeatStopsOnResignAndWhenTheAppLeavesTheForeground() {
            let view = makeGhostty()
            var sent: [Data] = []
            var now = 0.0
            view.onSend = { sent.append($0) }
            view.trackpadClock = { now }
            view.beginFloatingCursor(at: CGPoint(x: 200, y: 100))
            view.updateFloatingCursor(at: CGPoint(x: 360, y: 100))
            #expect(view.trackpadTimer != nil)
            NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
            #expect(view.trackpadTimer == nil)
            #expect(view.trackpad == nil)

            view.beginFloatingCursor(at: CGPoint(x: 200, y: 100))
            view.updateFloatingCursor(at: CGPoint(x: 360, y: 100))
            #expect(view.trackpadTimer != nil)
            _ = view.resignFirstResponder()
            #expect(view.trackpadTimer == nil)
            sent.removeAll()
            now = 5
            view.trackpadTick()
            #expect(sent.isEmpty)
        }

        @Test func trackpadTimerRepeatsOnTheMainRunLoop() async throws {
            let view = makeGhostty()
            var sent: [Data] = []
            view.onSend = { sent.append($0) }
            view.beginFloatingCursor(at: CGPoint(x: 200, y: 100))
            view.updateFloatingCursor(at: CGPoint(x: 400, y: 100))
            try await Task.sleep(for: .milliseconds(300))
            view.endFloatingCursor()
            #expect(sent.count >= 5)
        }

        @Test func markedTextReportsCompositionAndCommits() {
            let view = makeGhostty()
            var sent: [Data] = []
            var composing: [String] = []
            view.onSend = { sent.append($0) }
            view.markedTextObserver = { text, _ in composing.append(text) }
            view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0))
            #expect(sent.isEmpty)
            view.unmarkText()
            #expect(sent == [Data("に".utf8)])
            #expect(composing == ["に", ""])
        }

        @Test func codexOptionTapSendsDigitOnScrolledScreen() {
            let bridge = TerminalBridge()
            var sent: [Data] = []
            bridge.sendToHost = { sent.append($0) }
            let view = makeGhostty()
            let gestures = GhosttyGestureCoordinator(bridge: bridge, view: view)
            var text = (0..<20).map { "head \($0)" }
            text += ["Question 1/1", "1. Alpha", "2. Beta", "3. Gamma", "enter to submit answer"]
            text += (0..<40).map { "filler \($0)" }
            view.feed(Data((text.joined(separator: "\r\n") + "\r\n").utf8))
            view.scrollViewport(up: 30)
            let rows = view.screenLines()
            let optionRow = try! #require(rows.firstIndex(of: "2. Beta"))
            gestures.sendMouseClick(at: point(view, col: 1, row: optionRow))
            #expect(sent == [Data([UInt8(ascii: "2")])])
        }

        @Test func tapReportsMouseClickWhenTracking() {
            let bridge = TerminalBridge()
            var sent: [Data] = []
            bridge.sendToHost = { sent.append($0) }
            let view = makeGhostty()
            view.onSend = { [weak bridge] in bridge?.processOutgoing($0) }
            let gestures = GhosttyGestureCoordinator(bridge: bridge, view: view)
            view.feed(Data("\u{1b}[?1000h\u{1b}[?1006h".utf8))
            gestures.sendMouseClick(at: point(view, col: 2, row: 3))
            #expect(sent == [Data("\u{1b}[<0;3;4M".utf8), Data("\u{1b}[<0;3;4m".utf8)])
        }

        @Test func promptLinesHideFaintPlaceholders() {
            let bridge = TerminalBridge()
            let view = makeGhostty()
            bridge.view = view
            bridge.feed(Data("\u{276F}\u{A0}\u{1b}[2mTry \"fix lint errors\"\u{1b}[22m\r\nreal".utf8))
            #expect(
                bridge.promptLines().prefix(2).map { $0.trimmingCharacters(in: .whitespaces) } == ["\u{276F}", "real"])
            #expect(bridge.visibleText().contains("Try"))
        }

        @Test func composedSendClearsTheBoxInTheSameWrite() {
            let bridge = TerminalBridge()
            let view = makeGhostty()
            bridge.view = view
            bridge.feed(Data("\u{1b}[?2004h".utf8))
            var sent: [Data] = []
            bridge.sendToHost = { sent.append($0) }
            bridge.sendComposed("hi", clearing: [0x0B, 0x15])
            #expect(sent == [Data([0x0B, 0x15]) + Data("\u{1b}[200~hi\u{1b}[201~\r".utf8)])
        }

        @Test func bridgeRoutesThroughTheGhosttyEngine() {
            let bridge = TerminalBridge()
            let view = makeGhostty()
            bridge.view = view
            bridge.feed(Data("\u{1b}[?2004h\u{1b}[?1049hFULL".utf8))
            #expect(bridge.isFullScreenApp)
            #expect(bridge.visibleText().hasPrefix("FULL"))
            var sent: [Data] = []
            bridge.sendToHost = { sent.append($0) }
            bridge.sendPasted("x")
            #expect(sent == [Data("\u{1b}[200~x\u{1b}[201~".utf8)])
            #expect(bridge.currentSize.cols == view.terminalCols)
        }

        @Test func textPastePreservesSpacesAndLineEndings() {
            let bridge = TerminalBridge()
            let view = makeGhostty()
            bridge.view = view
            var sent: [Data] = []
            bridge.sendToHost = { sent.append($0) }
            let text = " a\r\nb\rc "
            bridge.sendPasted(text)
            bridge.feed(Data("\u{1b}[?2004h".utf8))
            bridge.sendPasted(text)
            #expect(sent == [Data(text.utf8), Data("\u{1b}[200~\(text)\u{1b}[201~".utf8)])
        }

        @Test func imagePathsHaveSpacesOnlyBetweenPhotosInTheSamePaste() {
            let bridge = TerminalBridge()
            let view = makeGhostty()
            bridge.view = view
            var sent: [Data] = []
            bridge.sendToHost = { sent.append($0) }
            bridge.sendPastedImagePaths([])
            bridge.sendPastedImagePaths(["a.jpg"])
            bridge.sendPastedImagePaths(["a.jpg", "b.jpg"])
            #expect(sent == [Data("a.jpg".utf8), Data("a.jpg b.jpg".utf8)])

            sent.removeAll()
            bridge.feed(Data("\u{1b}[?2004h".utf8))
            bridge.sendPastedImagePaths(["a.jpg"])
            bridge.sendPastedImagePaths(["a.jpg", "b.jpg"])
            let first = "\u{1b}[200~a.jpg\u{1b}[201~"
            let second = "\u{1b}[200~b.jpg\u{1b}[201~"
            #expect(sent == [Data(first.utf8), Data("\(first) \(second)".utf8)])
        }

        @Test func toolbarPasteUploadsAnImageBeforeText() async {
            let bridge = TerminalBridge()
            let view = makeGhostty()
            bridge.view = view
            var sent: [Data] = []
            view.onSend = { sent.append($0) }
            let uploaded = AsyncStream.makeStream(of: [Data].self)
            bridge.imagePaste = { uploaded.continuation.yield($0) }
            let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { _ in }
            bridge.paste([NSItemProvider(object: "text" as NSString), NSItemProvider(object: image)])
            var iterator = uploaded.stream.makeAsyncIterator()
            let images = await iterator.next()
            #expect(images?.count == 1)
            #expect(images?.first?.starts(with: [0xFF, 0xD8]) == true)
            #expect(sent.isEmpty)
        }

        @Test func toolbarPasteSendsTextWithoutAnImage() async {
            let bridge = TerminalBridge()
            let view = makeGhostty()
            bridge.view = view
            view.feed(Data("\u{1b}[?2004h".utf8))
            let sent = AsyncStream.makeStream(of: Data.self)
            view.onSend = { sent.continuation.yield($0) }
            bridge.paste([NSItemProvider(object: "ls -la" as NSString)])
            var iterator = sent.stream.makeAsyncIterator()
            #expect(await iterator.next() == Data("\u{1b}[200~ls -la\u{1b}[201~".utf8))
        }

        @Test func editMenuPasteTriesAnImageFirst() {
            let view = makeGhostty()
            var sent: [Data] = []
            view.onSend = { sent.append($0) }
            view.readPasteboard = { "text" }
            view.pasteImage = { true }
            view.paste(nil)
            #expect(sent.isEmpty)
            view.pasteImage = { false }
            view.paste(nil)
            #expect(sent == [Data("text".utf8)])
        }

        @Test func brainViewScrollsLocalScrollbackToTheInputWithoutSendingInput() {
            let bridge = TerminalBridge()
            let view = makeGhostty()
            bridge.view = view
            var sent: [Data] = []
            bridge.sendToHost = { sent.append($0) }
            view.onSend = { [weak bridge] in bridge?.processOutgoing($0) }
            view.feed(Data((0..<200).map { "line \($0)" }.joined(separator: "\r\n").utf8))
            #expect(!bridge.wheelReachesHost)
            bridge.scrollPages(up: true, count: 2)
            #expect(!bridge.isScrolledToBottom)
            let half = view.terminalRows / 2
            #expect(bridge.visibleText().hasPrefix("line \(200 - view.terminalRows - 4 * half)\n"))
            bridge.scrollToTop()
            #expect(bridge.visibleText().hasPrefix("line 0\n"))
            #expect(view.accessibilityValue == "history")
            bridge.scrollPages(up: false, count: 1)
            #expect(bridge.visibleText().hasPrefix("line \(2 * half)\n"))
            bridge.scrollToBottom()
            #expect(bridge.isScrolledToBottom)
            #expect(view.accessibilityValue == "bottom")
            #expect(sent.isEmpty)
            #expect(bridge.inputEvents == 0)
        }

        @Test func voicePaneReadUsesTerminalColumnsAfterAWideSidebarGlyph() {
            let bridge = TerminalBridge()
            let view = makeGhostty()
            bridge.view = view
            view.feed(Data("🟠 │Codex│Claude".utf8))
            #expect(bridge.visibleText(row: 0, columns: 4..<9) == "Codex")
        }

        @Test func voiceFocusRenewsOnlyALiveAlternateScreenThatRequestedFocusReports() {
            let bridge = TerminalBridge()
            let view = makeGhostty()
            bridge.view = view
            var sent: [Data] = []
            bridge.sendToHost = { sent.append($0) }
            #expect(!bridge.renewHostFocus())
            view.feed(Data("\u{1b}[?1049h".utf8))
            #expect(!bridge.renewHostFocus())
            view.feed(Data("\u{1b}[?1004h".utf8))
            bridge.setLive(false)
            #expect(!bridge.renewHostFocus())
            bridge.setLive(true)
            #expect(bridge.renewHostFocus())
            #expect(sent == [Data("\u{1b}[O\u{1b}[I".utf8)])
            #expect(bridge.inputEvents == 0)
        }

        @Test func brainViewWheelsReachAMouseReportingHostInOneWrite() {
            let bridge = TerminalBridge()
            let view = makeGhostty()
            bridge.view = view
            var sent: [Data] = []
            bridge.sendToHost = { sent.append($0) }
            view.onSend = { [weak bridge] in bridge?.processOutgoing($0) }
            view.feed(Data("\u{1b}[?1000h\u{1b}[?1006h".utf8))
            #expect(bridge.wheelReachesHost)
            let center = "\(view.terminalCols / 2 + 1);\(view.terminalRows / 2 + 1)M"
            bridge.sendWheel(up: false, count: 3)
            #expect(sent == [Data(String(repeating: "\u{1b}[<65;\(center)", count: 3).utf8)])
            bridge.sendWheel(up: true, count: 0)
            #expect(sent.count == 1)
            bridge.scrollPages(up: true, count: 1)
            #expect(sent.count == 3)
            #expect(sent[1] == Data(String(repeating: "\u{1b}[<64;\(center)", count: view.terminalRows / 6).utf8))
            bridge.sendWheel(up: true, count: 2, at: (col: 7, row: 3))
            #expect(sent.last == Data(String(repeating: "\u{1b}[<64;8;4M", count: 2).utf8))
        }

        @Test func brainViewStepsTheFontLikeAPinchAndResetsIt() {
            let key = SSHTerminalView.Coordinator.fontSizeKey
            let suite = "ghostty-font-\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let bridge = TerminalBridge()
            let view = makeGhostty()
            bridge.view = view
            #expect(!bridge.stepFont(.bigger))
            let gestures = GhosttyGestureCoordinator(bridge: bridge, view: view, defaults: defaults)
            gestures.zoomScale = 1.5
            bridge.fontStepper = { [weak gestures] in gestures?.stepFont($0) }
            view.setFont(.monospacedSystemFont(ofSize: 21, weight: .regular))
            view.layoutIfNeeded()
            let rows = view.terminalRows
            #expect(bridge.stepFont(.bigger))
            view.layoutIfNeeded()
            #expect(bridge.fontSize == 24)
            #expect(defaults.double(forKey: key) == 16)
            #expect(view.terminalRows < rows)
            #expect(bridge.stepFont(.smaller))
            #expect(bridge.stepFont(.smaller))
            #expect(bridge.fontSize == 18)
            #expect(bridge.stepFont(.reset))
            #expect(bridge.fontSize == 21)
            #expect(defaults.object(forKey: key) == nil)
        }

        @Test func hiddenTabsReleaseTheDrawableAndRestoreItWhenShown() {
            let bridge = TerminalBridge()
            let view = makeGhostty()
            bridge.view = view
            bridge.setLive(false)
            #expect(view.layer.isHidden)
            #expect(view.drawableReleasedForHiddenLayer)
            bridge.setLive(true)
            #expect(!view.layer.isHidden)
            #expect(!view.drawableReleasedForHiddenLayer)
        }

        #if !targetEnvironment(macCatalyst)
            @Test func hiddenTabsSkipRenderingAndRepaintWhenShown() {
                let bridge = TerminalBridge()
                let view = makeGhostty()
                let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
                window.addSubview(view)
                bridge.view = view
                bridge.setLive(false)
                #expect(view.layer.isHidden)
                let before = view.renderCount
                bridge.feed(Data("background output".utf8))
                view.tick()
                #expect(view.renderCount == before)
                #expect(view.drawableReleasedForHiddenLayer)
                bridge.setLive(true)
                #expect(!view.layer.isHidden)
                #expect(!view.drawableReleasedForHiddenLayer)
                view.tick()
                #expect(view.renderCount == before + 1)
            }

            @Test func synchronizedOutputHoldsTheFrame() {
                let view = makeGhostty()
                let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
                window.addSubview(view)
                view.tick()
                let before = view.renderCount
                view.feed(Data("\u{1b}[?2026hhalf".utf8))
                view.tick()
                #expect(view.renderCount == before)
                view.feed(Data("done\u{1b}[?2026l".utf8))
                view.tick()
                #expect(view.renderCount == before + 1)
            }
        #endif

        @Test func oldFrameStaysAnchoredToThePromptUntilItIsReplaced() {
            func anchor(_ output: String) -> UIView.ContentMode {
                let view = makeGhostty()
                view.feed(Data(output.utf8))
                view.render()
                view.frame.size.height = 150
                view.layoutIfNeeded()
                #expect(view.renderCount == 1)
                #expect(view.clipsToBounds)
                return view.contentMode
            }
            #expect(anchor("\u{1b}[3;1H$ ") == .topLeft)
            #expect(anchor("\u{1b}[19;1H$ ") == .bottomLeft)
            #expect(anchor("\u{1b}[?1049h\u{1b}[19;1H$ ") == .topLeft)
        }

        #if !targetEnvironment(macCatalyst)
            @Test(arguments: [(300.0, 150.0), (150.0, 300.0)])
            func shownTabReplacesItsOldFrameInTheLayoutPassThatResizesIt(old: CGFloat, new: CGFloat) {
                let bridge = TerminalBridge()
                let view = makeGhostty(height: old)
                let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
                window.addSubview(view)
                bridge.view = view
                view.tick()
                bridge.setLive(false)
                let before = view.renderCount
                var resizes = 0
                view.onResize = { _, _ in resizes += 1 }
                bridge.setLive(true)
                view.frame.size.height = new
                view.layoutIfNeeded()
                #expect(resizes == 1)
                #expect(view.renderCount == before + 1)
                #expect(view.frameSize.height == new * view.metrics!.scale)
                view.tick()
                #expect(view.renderCount == before + 1)
            }

            @Test func tabResizedWhileHiddenReplacesItsOldFrameWhenShown() {
                let bridge = TerminalBridge()
                let view = makeGhostty()
                let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
                window.addSubview(view)
                bridge.view = view
                view.tick()
                bridge.setLive(false)
                let before = view.renderCount
                view.frame.size.height = 150
                view.layoutIfNeeded()
                #expect(view.renderCount == before)
                bridge.setLive(true)
                view.layoutIfNeeded()
                #expect(view.renderCount == before + 1)
                #expect(view.frameSize.height == 150 * view.metrics!.scale)
            }
        #else
            @Test func resizedTerminalNeverShowsScaledCells() throws {
                let view = makeGhostty()
                view.feed(Data("\u{1b}[48;2;255;0;0m\u{1b}[2K\u{1b}[0m\u{1b}[3;1H".utf8))
                view.render()
                let cell = view.metrics!.height
                #expect(try redRows(of: view) == cell)
                for height in [150.0, 300.0] {
                    view.frame.size.height = height
                    let held = try redRows(of: view)
                    view.render()
                    let drawn = try redRows(of: view)
                    #expect(held == cell, "old frame at height \(height)")
                    #expect(drawn == cell, "new frame at height \(height)")
                }
            }

            private func redRows(of view: GhosttyTerminalView) throws -> Int {
                view.layoutIfNeeded()
                let scale = view.metrics!.scale
                let device = try #require(MTLCreateSystemDefaultDevice())
                let queue = try #require(device.makeCommandQueue())
                let size = (width: Int(400 * scale), height: Int(300 * scale))
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .bgra8Unorm, width: size.width, height: size.height, mipmapped: false)
                descriptor.usage = [.renderTarget, .shaderRead]
                descriptor.storageMode = .shared
                let texture = try #require(device.makeTexture(descriptor: descriptor))
                let renderer = CARenderer(mtlTexture: texture, options: [kCARendererMetalCommandQueue: queue])
                let root = CALayer()
                root.anchorPoint = .zero
                root.frame = CGRect(x: 0, y: 0, width: size.width, height: size.height)
                root.sublayerTransform = CATransform3DMakeScale(scale, scale, 1)
                root.isGeometryFlipped = true
                root.addSublayer(view.layer)
                renderer.layer = root
                renderer.bounds = root.bounds
                CATransaction.flush()
                renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
                renderer.addUpdate(renderer.bounds)
                renderer.render()
                renderer.endFrame()
                let fence = try #require(queue.makeCommandBuffer())
                fence.commit()
                fence.waitUntilCompleted()
                var pixels = [UInt32](repeating: 0, count: size.width * size.height)
                texture.getBytes(
                    &pixels, bytesPerRow: size.width * 4,
                    from: MTLRegionMake2D(0, 0, size.width, size.height), mipmapLevel: 0)
                return (0..<size.height).count { pixels[$0 * size.width + size.width / 2] == 0xFFFF_0000 }
            }
        #endif

        @Test func shrinkingFullScreenAppKeepsHeader() {
            let view = makeGhostty(height: 300)
            let rows = view.terminalRows
            view.feed(Data("\u{1b}[?1049h\u{1b}[1;1HHEADER\u{1b}[\(rows);1HPROMPT".utf8))
            view.frame.size.height = 150
            view.layoutIfNeeded()
            #expect(view.screenLines()[0] == "HEADER")
        }

        @Test func themeColorsReachTheTerminal() throws {
            let view = makeGhostty()
            view.applyTheme(.pocketshell)
            view.terminal.updateScreen()
            let hex = TerminalTheme.pocketshell.background
            let background = try #require(RGBColor(hex: hex))
            #expect(view.terminal.screen.background == VTColor(background))
        }

        @Test func halfPageScrollUsesWheelOnlyWhenMouseReporting() {
            let bridge = TerminalBridge()
            var sent = ""
            bridge.sendToHost = { sent += String(decoding: $0, as: UTF8.self) }
            let view = makeGhostty()
            view.onSend = { [weak bridge] in bridge?.processOutgoing($0) }
            bridge.view = view
            view.feed(Data((0..<100).map { "line \($0)" }.joined(separator: "\r\n").utf8))
            bridge.scrollHalfPage(up: true)
            #expect(!view.scrolledToBottom)
            #expect(sent.isEmpty)
            bridge.scrollHalfPage(up: false)
            #expect(view.scrolledToBottom)
            view.feed(Data("\u{1b}[?1000h\u{1b}[?1006h".utf8))
            bridge.scrollHalfPage(up: true)
            let center = "\u{1b}[<64;\(view.terminalCols / 2 + 1);\(view.terminalRows / 2 + 1)M"
            #expect(sent == String(repeating: center, count: max(1, view.terminalRows / 6)))
        }

        @Test func programBackgroundOverrideDoesNotBeatTheTheme() {
            let view = makeGhostty()
            view.applyTheme(.pocketshell)
            let themed = view.renderBackground
            view.feed(Data("\u{1b}]11;#000000\u{07}".utf8))
            #expect(view.renderBackground == themed)
            #expect(themed != VTColor(r: 0, g: 0, b: 0))
        }

        @Test func tmuxRedrawTransactionParksTheCaretAtTheFinalPosition() {
            let view = makeGhostty()
            view.multiplexerMode = true
            view.feed(Data("\u{1b}[5;3H".utf8))
            #expect(view.committedCaret.map { [$0.row, $0.col] } == [4, 2])
            view.feed(Data("\u{1b}[?25l\u{1b}[10;42Hpane".utf8))
            #expect(view.committedCaret.map { [$0.row, $0.col] } == [4, 2])
            view.feed(Data("\u{1b}[1;1H\u{1b}[?25h".utf8))
            #expect(view.committedCaret.map { [$0.row, $0.col] } == [0, 0])
            view.feed(Data("\u{1b}[12;30Hmid-frame".utf8))
            #expect(view.committedCaret.map { [$0.row, $0.col] } == [0, 0])
        }

        @Test func slidContentOutsideTheMaskTakesNoTouches() {
            let container = UIView(frame: CGRect(x: 0, y: 100, width: 400, height: 300))
            let mask = CAShapeLayer()
            mask.path = CGPath(rect: CGRect(x: 0, y: 0, width: 400, height: 300), transform: nil)
            container.layer.mask = mask
            let view = makeGhostty()
            view.frame.origin.y = -80
            container.addSubview(view)
            #expect(!view.point(inside: CGPoint(x: 50, y: 40), with: nil))
            #expect(view.point(inside: CGPoint(x: 50, y: 120), with: nil))
            container.layer.mask = nil
            container.clipsToBounds = true
            #expect(!view.point(inside: CGPoint(x: 50, y: 40), with: nil))
            #expect(view.point(inside: CGPoint(x: 50, y: 120), with: nil))
        }

        @Test func caretStaysASteadyBlockWithoutFocus() {
            let view = makeGhostty()
            view.feed(Data("\u{1b}[3;5H".utf8))
            #expect(!view.isFirstResponder)
            #expect(view.committedCaret?.style == .block)
        }

        @Test func hardwareSpecialKeysReachTheHost() {
            let view = makeGhostty()
            func press(_ code: UIKeyboardHIDUsage, _ input: String) -> [UInt8]? {
                view.encode(
                    keyCode: code, modifierFlags: [], characters: input, charactersIgnoringModifiers: input,
                    action: .press)
            }
            #expect(press(.keyboardLeftArrow, UIKeyCommand.inputLeftArrow) == Array("\u{1b}[D".utf8))
            #expect(press(.keyboardUpArrow, UIKeyCommand.inputUpArrow) == Array("\u{1b}[A".utf8))
            #expect(press(.keyboardEscape, UIKeyCommand.inputEscape) == [0x1b])
            #expect(press(.keyboardHome, UIKeyCommand.inputHome) == Array("\u{1b}[H".utf8))
            #expect(press(.keyboardDeleteForward, UIKeyCommand.inputDelete) == Array("\u{1b}[3~".utf8))
            #expect(press(.keyboardF1, UIKeyCommand.f1) == Array("\u{1b}OP".utf8))
            #expect(press(.keyboardA, "a") == nil)
            view.feed(Data("\u{1b}[?1h".utf8))
            #expect(press(.keyboardLeftArrow, UIKeyCommand.inputLeftArrow) == Array("\u{1b}OD".utf8))
        }

        @Test func optionArrowsMoveByWordLikeTerminalApp() {
            let view = makeGhostty()
            func press(_ code: UIKeyboardHIDUsage, _ flags: UIKeyModifierFlags, _ name: String) -> [UInt8]? {
                view.encode(
                    keyCode: code, modifierFlags: flags, characters: "\u{1c}", charactersIgnoringModifiers: name,
                    action: .press)
            }
            #expect(press(.keyboardLeftArrow, .alternate, UIKeyCommand.inputLeftArrow) == Array("\u{1b}b".utf8))
            #expect(press(.keyboardRightArrow, .alternate, UIKeyCommand.inputRightArrow) == Array("\u{1b}f".utf8))
            #expect(press(.keyboardLeftArrow, .control, UIKeyCommand.inputLeftArrow) == Array("\u{1b}[1;5D".utf8))
            view.feed(Data("\u{1b}[>1u".utf8))
            #expect(press(.keyboardLeftArrow, .alternate, UIKeyCommand.inputLeftArrow) == Array("\u{1b}[1;3D".utf8))
        }

        @Test func optionLettersSendMetaInsteadOfTheOptionCharacter() {
            let view = makeGhostty()
            func press(_ code: UIKeyboardHIDUsage, _ flags: UIKeyModifierFlags, _ text: String, _ base: String)
                -> [UInt8]?
            {
                view.encode(
                    keyCode: code, modifierFlags: flags, characters: text, charactersIgnoringModifiers: base,
                    action: .press)
            }
            #expect(press(.keyboardB, .alternate, "∫", "b") == Array("\u{1b}b".utf8))
            #expect(press(.keyboardPeriod, .alternate, "≥", ".") == Array("\u{1b}.".utf8))
            #expect(press(.keyboardB, [.alternate, .shift], "ı", "b") == Array("\u{1b}B".utf8))
        }

        @Test func spacebarTrackpadMovesTheShellCursor() {
            let view = makeGhostty()
            var sent: [Data] = []
            view.onSend = { sent.append($0) }
            view.insertText("abc")
            sent.removeAll()
            let input: UITextInput = view
            input.beginFloatingCursor?(at: CGPoint(x: 100, y: 100))
            input.updateFloatingCursor?(at: CGPoint(x: 90, y: 100))
            input.updateFloatingCursor?(at: CGPoint(x: 100, y: 100))
            input.updateFloatingCursor?(at: CGPoint(x: 100, y: 120))
            input.endFloatingCursor?()
            #expect(sent == [Data("\u{1b}[D".utf8), Data("\u{1b}[C".utf8)])
            sent.removeAll()
            view.deleteBackward()
            #expect(sent == [Data([0x7f])])
            sent.removeAll()
            view.feed(Data("\u{1b}[?1049h\u{1b}[?1h".utf8))
            input.beginFloatingCursor?(at: CGPoint(x: 100, y: 100))
            input.updateFloatingCursor?(at: CGPoint(x: 100, y: 90))
            input.endFloatingCursor?()
            #expect(sent == [Data("\u{1b}OA".utf8)])
        }

        @Test func keyboardOffersEveryInputMode() {
            #expect(makeGhostty().keyboardType == .default)
        }

        @Test func keyRepeatMatchesHardwareRates() {
            let view = makeGhostty()
            #expect(view.keyRepeatDelay == 0.3)
            #expect(view.keyRepeatInterval == 1.0 / 30.0)
        }
    }
#endif
