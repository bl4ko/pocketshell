import CoreGraphics
import Testing

@testable import TerminalUI

struct IMECompositionLayoutTests {
    private let visible = CGRect(x: 0, y: 0, width: 390, height: 800)

    @Test func sitsOnTheCaretCell() {
        let caret = CGRect(x: 40, y: 120, width: 10, height: 20)
        let frame = IMECompositionLayout.frame(caret: caret, textWidth: 60, textHeight: 18, visible: visible)
        #expect(frame.origin == CGPoint(x: 40, y: 120))
        #expect(frame.width == 60)
        #expect(frame.height == 20)
    }

    @Test func neverShorterThanTheCell() {
        let caret = CGRect(x: 0, y: 0, width: 10, height: 20)
        let frame = IMECompositionLayout.frame(caret: caret, textWidth: 30, textHeight: 26, visible: visible)
        #expect(frame.height == 26)
    }

    @Test func shiftsLeftWhenItWouldOverflowTheRightEdge() {
        let caret = CGRect(x: 360, y: 40, width: 10, height: 20)
        let frame = IMECompositionLayout.frame(caret: caret, textWidth: 100, textHeight: 18, visible: visible)
        #expect(frame.maxX == visible.maxX)
        #expect(frame.minX == 290)
    }

    @Test func placesMultiLineCompositionBelowCaretWhenRoomExists() {
        let caret = CGRect(x: 200, y: 40, width: 10, height: 20)
        let frame = IMECompositionLayout.frame(caret: caret, textWidth: 390, textHeight: 54, visible: visible)
        #expect(frame == CGRect(x: 0, y: 40, width: 390, height: 54))
    }

    @Test func placesMultiLineCompositionAboveCaretNearBottom() {
        let caret = CGRect(x: 200, y: 760, width: 10, height: 20)
        let frame = IMECompositionLayout.frame(caret: caret, textWidth: 390, textHeight: 54, visible: visible)
        #expect(frame == CGRect(x: 0, y: 726, width: 390, height: 54))
    }

    @Test func clampsWrappedSizeToViewport() {
        let short = CGRect(x: 0, y: 100, width: 200, height: 40)
        let caret = CGRect(x: 10, y: 120, width: 10, height: 20)
        let frame = IMECompositionLayout.frame(caret: caret, textWidth: 260, textHeight: 80, visible: short)
        #expect(frame == CGRect(x: 0, y: 100, width: 200, height: 40))
    }

    @Test func followsAHorizontallyScrolledViewport() {
        let scrolled = CGRect(x: 50, y: 0, width: 390, height: 800)
        let caret = CGRect(x: 430, y: 40, width: 10, height: 20)
        let frame = IMECompositionLayout.frame(caret: caret, textWidth: 40, textHeight: 18, visible: scrolled)
        #expect(frame.maxX == scrolled.maxX)
    }
}
