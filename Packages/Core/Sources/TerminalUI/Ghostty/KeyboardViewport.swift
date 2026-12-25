import CoreGraphics
import VTKit

struct KeyboardViewport {
    struct Output {
        let x: Range<Int>
        let bottom: Int
        let slide: Int
    }

    let metrics: CellMetrics
    let caretRow: Int?
    var bodySlide: CGFloat
    var header: Int { KeyboardSlide.headerRows * metrics.height }
    var slide: Int { Int((bodySlide * metrics.scale).rounded()) }
    private var gap: (x: Range<Int>, y: Range<Int>)?

    var output: Output? {
        guard slide > 0, let gap else { return nil }
        let bottom = gap.y.upperBound - slide
        guard bottom > header else { return nil }
        return Output(x: gap.x, bottom: bottom, slide: max(0, gap.y.lowerBound - bottom))
    }

    init(screen: VTScreen, metrics: CellMetrics, bodySlide: CGFloat, caretRow: Int?) {
        self.metrics = metrics
        self.caretRow = caretRow
        self.bodySlide = bodySlide
        guard let caretRow, caretRow < screen.rows, screen.cols > 0 else { return }

        // Keep the prompt and the working indicator above it together. Only blank rows
        // between this block and the output can absorb the keyboard's movement.
        let prompt = caretRow - 4
        guard prompt > KeyboardSlide.headerRows, screen.cell(col: screen.cursor.col, row: prompt - 1).isBlank else {
            return
        }
        let columns = SplitPanes.columns(screen, containing: screen.cursor.col) ?? 0...(screen.cols - 1)
        let painted: VTCellFlags = [.inverse, .underline, .doubleUnderline, .curlyUnderline, .strikethrough, .overline]
        var firstBlank = prompt
        while firstBlank > KeyboardSlide.headerRows {
            let base = (firstBlank - 1) * screen.cols
            let cells = screen.cells[(base + columns.lowerBound)...(base + columns.upperBound)]
            guard
                cells.allSatisfy({
                    $0.isBlank && ($0.bg == nil || $0.bg == screen.background) && $0.flags.isDisjoint(with: painted)
                })
            else { break }
            firstBlank -= 1
        }
        guard firstBlank > KeyboardSlide.headerRows, firstBlank < prompt else { return }
        let left = columns.lowerBound * metrics.width
        let right = (columns.upperBound + 1) * metrics.width
        gap = (left..<right, (firstBlank * metrics.height)..<(prompt * metrics.height))
    }

    func offset(x: Int, y: Int) -> Int {
        if y < header { return 0 }
        if let output, y < output.bottom, output.x.contains(x) { return output.slide }
        return slide
    }

    func displayedY(_ y: Int) -> Int {
        if y < header { return y }
        if let output, y < output.bottom + slide { return y - output.slide }
        return y - slide
    }
}
