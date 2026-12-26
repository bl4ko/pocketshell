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
    var visibleHeaderHeight: Int {
        max(0, KeyboardSlide.headerRows * metrics.height - (output?.slide ?? slide))
    }
    var slide: Int { Int((bodySlide * metrics.scale).rounded()) }
    private var gap: (x: Range<Int>, y: Range<Int>)?

    var output: Output? {
        guard slide > 0, let gap else { return nil }
        let bottom = gap.y.upperBound - slide
        guard bottom > 0 else { return nil }
        return Output(x: gap.x, bottom: bottom, slide: max(0, gap.y.lowerBound - bottom))
    }

    init(screen: VTScreen, metrics: CellMetrics, bodySlide: CGFloat, caretRow: Int?) {
        self.metrics = metrics
        self.caretRow = caretRow
        self.bodySlide = bodySlide
        let header = KeyboardSlide.headerRows
        let limit = caretRow ?? screen.rows
        guard limit > header, limit <= screen.rows, screen.cols > 0 else { return }

        // Keep the working indicator with the prompt. Until the caret settles,
        // only empty rows directly below the header are safe to collapse.
        var prompt = max(header, (caretRow ?? header) - 4)
        guard screen.cell(col: screen.cursor.col, row: max(header, prompt - 1)).isBlank else { return }
        let columns = SplitPanes.columns(screen, containing: screen.cursor.col) ?? 0...(screen.cols - 1)
        let painted: VTCellFlags = [.inverse, .underline, .doubleUnderline, .curlyUnderline, .strikethrough, .overline]
        func isBlank(_ row: Int) -> Bool {
            let base = row * screen.cols
            let cells = screen.cells[(base + columns.lowerBound)...(base + columns.upperBound)]
            return cells.allSatisfy {
                $0.isBlank && ($0.bg == nil || $0.bg == screen.background) && $0.flags.isDisjoint(with: painted)
            }
        }
        var firstBlank = prompt
        while firstBlank > header, isBlank(firstBlank - 1) { firstBlank -= 1 }
        if firstBlank == header {
            while prompt < limit, isBlank(prompt) { prompt += 1 }
        }
        guard firstBlank < prompt else { return }
        let left = columns.lowerBound * metrics.width
        let right = (columns.upperBound + 1) * metrics.width
        gap = (left..<right, (firstBlank * metrics.height)..<(prompt * metrics.height))
    }

    func offset(x: Int, y: Int) -> Int {
        if let output, y < output.bottom, y < visibleHeaderHeight || output.x.contains(x) { return output.slide }
        return slide
    }

    func displayedY(_ y: Int) -> Int {
        if let output, y < output.bottom + slide { return y - output.slide }
        return y - slide
    }
}
