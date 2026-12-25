import CoreGraphics
import Testing

@testable import TerminalUI

struct KeyboardSlideTests {
    let line: CGFloat = 20
    let height: CGFloat = 800
    let keyboard: CGFloat = 300

    func caret(row: Int) -> CaretPlacement {
        CaretPlacement(top: CGFloat(row) * line, lineHeight: line, viewHeight: height)
    }

    func opened(at row: Int) -> KeyboardSlide {
        var slide = KeyboardSlide()
        slide.follow(caret(row: row), keyboard: 0)
        slide.follow(caret(row: row), keyboard: keyboard)
        return slide
    }

    @Test func caretNearTheTopKeepsTheContentStill() {
        let slide = opened(at: 7)
        #expect(slide.offset(keyboard: keyboard) == 0)
        #expect(slide.offset(keyboard: keyboard / 2) == 0)
    }

    @Test func caretOnTheLastRowSlidesTheWholeKeyboard() {
        let slide = opened(at: 39)
        #expect(slide.offset(keyboard: keyboard) == keyboard)
        #expect(slide.offset(keyboard: 120) == 120)
    }

    @Test func caretInTheMiddleSlidesOnlyToKeepTheFooterAboveTheKeyboard() {
        let slide = opened(at: 25)
        let visibleBottom = height - keyboard + slide.offset(keyboard: keyboard)
        #expect(visibleBottom == CGFloat(25 + 1 + 3) * line)
        #expect(slide.offset(keyboard: 0) == 0)
    }

    @Test func slideFollowsTheKeyboardOnlyOnceItReachesTheFooter() {
        let slide = opened(at: 25)
        #expect(slide.offset(keyboard: 220) == 0)
        #expect(slide.offset(keyboard: 250) == 30)
        #expect(slide.offset(keyboard: keyboard) == 80)
    }

    @Test func caretMovingDownGrowsTheSlide() {
        var slide = opened(at: 7)
        slide.follow(caret(row: 30), keyboard: keyboard)
        #expect(slide.offset(keyboard: keyboard) == 180)
    }

    @Test func caretMovingWithinTheVisibleRowsHoldsTheSlide() {
        var slide = opened(at: 30)
        for row in [24, 29, 12, 30, 10] {
            slide.follow(caret(row: row), keyboard: keyboard)
            #expect(slide.offset(keyboard: keyboard) == 180)
        }
    }

    @Test func typingAndMovingBackUpKeepsTheCaretBelowThePinnedHeader() {
        var slide = KeyboardSlide()
        for row in [3, 26, 34, 39, 38, 17, 16, 5, 2, 39] {
            let placement = caret(row: row)
            slide.follow(placement, keyboard: keyboard, pinHeader: true)
            #expect(slide.pinsHeader)
            let top = placement.top - slide.offset(keyboard: keyboard)
            #expect(top >= 2 * line)
            #expect(top + line <= height - keyboard)
        }
        slide.follow(caret(row: 39), keyboard: 0, pinHeader: true)
        #expect(slide.pinsHeader)
        #expect(slide.offset(keyboard: 50) == 50)
        #expect(slide.offset(keyboard: 0) == 0)
    }

    @Test func aPinnedHeaderRevealsWholeRowsWithoutSteppingDuringTheKeyboardMotion() {
        let placement = CaretPlacement(top: 34 * 17, lineHeight: 17, viewHeight: 650)
        var slide = KeyboardSlide()
        slide.follow(placement, keyboard: 255)
        #expect(slide.offset(keyboard: 255) == 251)
        slide.follow(placement, keyboard: 255, pinHeader: true)
        #expect(slide.offset(keyboard: 255) == 15 * placement.lineHeight)
        let offsets = (0...255).map { slide.offset(keyboard: CGFloat($0)) }
        #expect(zip(offsets, offsets.dropFirst()).allSatisfy { $0 <= $1 && $1 - $0 < 2 })
        slide.follow(placement, keyboard: 0, pinHeader: true)
        #expect((0...255).map { slide.offset(keyboard: CGFloat($0)) } == offsets)
    }

    @Test func aFractionalViewportFitsThePromptAndItsFooterWithoutDroppingAWholeRow() {
        let line: CGFloat = 50 / 3
        let height = 38.75 * line
        let visible = 23.5 * line
        let keyboard = height - visible
        var slide = KeyboardSlide()
        for row in [3, 21, 33, 34, 37, 20, 7, 2] {
            let top = CGFloat(row) * line
            let placement = CaretPlacement(top: top, lineHeight: line, viewHeight: height)
            slide.follow(placement, keyboard: keyboard, pinHeader: true)
            let shift = slide.offset(keyboard: keyboard)
            #expect(abs(shift / line - (shift / line).rounded()) < 0.001)
            #expect(top - shift >= 2 * line - 0.001)
            #expect(min(top + 4 * line, 38 * line) - shift <= visible)
            #expect(shift <= 15 * line + 0.001)
        }
    }

    @Test func changingToAShorterKeyboardNeverAddsAWholeRowDuringTheTransition() {
        var slide = opened(at: 39)
        slide.follow(caret(row: 39), keyboard: 45, pinHeader: true)
        for shown: CGFloat in [300, 180, 90, 45] {
            #expect(slide.offset(keyboard: shown) < shown + line)
        }
        #expect(slide.offset(keyboard: 45) == 60)
    }

    @Test func shortViewportGivesTheCaretPriorityOverTheHeaderAndFooter() {
        var slide = KeyboardSlide()
        for rows in [7, 5, 2, 1, 6, 12] {
            let covered = height - CGFloat(rows) * line
            let placement = caret(row: 28)
            slide.follow(placement, keyboard: covered, pinHeader: true)
            #expect(slide.pinsHeader == (rows >= 6))
            let top = placement.top - slide.offset(keyboard: covered)
            #expect(top >= (slide.pinsHeader ? 2 * line : 0))
            #expect(top + line <= height - covered)
        }
    }

    @Test func caretAboveTheVisibleTopShrinksTheSlide() {
        var slide = opened(at: 39)
        slide.follow(caret(row: 2), keyboard: keyboard)
        #expect(slide.offset(keyboard: keyboard) == 20)
        slide.follow(caret(row: 0), keyboard: keyboard)
        #expect(slide.offset(keyboard: keyboard) == 0)
    }

    @Test func unknownCaretSlidesTheWholeKeyboard() {
        var slide = KeyboardSlide()
        slide.follow(nil, keyboard: keyboard)
        #expect(slide.offset(keyboard: keyboard) == keyboard)
        #expect(slide.offset(keyboard: 0) == 0)
    }

    @Test func missingCaretKeepsTheLastSlide() {
        var slide = opened(at: 30)
        slide.follow(nil, keyboard: keyboard)
        #expect(slide.offset(keyboard: keyboard) == 180)
    }

    @Test func closedKeyboardTracksTheCaretAgain() {
        var slide = opened(at: 39)
        slide.follow(caret(row: 3), keyboard: 0)
        slide.follow(caret(row: 3), keyboard: keyboard)
        #expect(slide.offset(keyboard: keyboard) == 0)
    }

    @Test func hidingKeepsTheHeldSlideWhileTheKeyboardLeaves() {
        var slide = opened(at: 39)
        slide.follow(caret(row: 7), keyboard: keyboard)
        #expect(slide.offset(keyboard: keyboard) == 120)
        slide.follow(caret(row: 7), keyboard: 0)
        #expect(slide.offset(keyboard: keyboard) == 120)
        #expect(slide.offset(keyboard: 200) == 20)
        #expect(slide.offset(keyboard: 150) == 0)
    }

    @Test func reopeningStartsFromTheCaret() {
        var slide = opened(at: 39)
        slide.follow(caret(row: 7), keyboard: keyboard)
        slide.follow(caret(row: 7), keyboard: 0)
        slide.follow(caret(row: 7), keyboard: keyboard)
        #expect(slide.offset(keyboard: keyboard) == 0)
    }

    @Test func smallerKeyboardSlidesLess() {
        var slide = opened(at: 39)
        slide.follow(caret(row: 39), keyboard: 100)
        #expect(slide.offset(keyboard: 100) == 100)
        slide.follow(caret(row: 30), keyboard: 100)
        #expect(slide.offset(keyboard: 100) == 100)
        slide.follow(caret(row: 4), keyboard: 100)
        #expect(slide.offset(keyboard: 100) == 60)
    }
}
