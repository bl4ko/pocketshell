import Foundation
import VTKit

public enum TerminalURL {
    static func webURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw),
            let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
            let host = url.host, !host.isEmpty
        else { return nil }
        return url
    }

    static func find(screen: VTScreen, wrapped: [Bool], row: Int, column: Int) -> URL? {
        let cell = screen.cell(col: column, row: row)
        guard !cell.isBlank || cell.flags.contains(.underline) else { return nil }
        if cell.flags.contains(.underline),
            let address = printedLink(screen: screen, wrapped: wrapped, row: row, column: column)
        {
            return address
        }
        let offset = (0..<column).count { !screen.cell(col: $0, row: row).flags.contains(.spacer) }
        let lines = (0..<screen.rows).lazy.map(screen.line)
        guard let raw = find(lines: lines, wrapped: wrapped, row: row, column: offset) else { return nil }

        // A multiplexer can erase the wrap flag. Never launch just the prefix of a bare URL.
        let next = logicalRows(row, in: 0..<screen.rows, wrapped: wrapped).upperBound
        if next < screen.rows {
            let pane = SplitPanes.columns(screen, containing: column) ?? 0...(screen.cols - 1)
            let start = screen.cell(col: pane.lowerBound, row: next)
            if !start.isBlank {
                let base = (next - 1) * screen.cols
                let end = screen.cells[(base + pane.lowerBound)...(base + pane.upperBound)]
                let text = end.filter { !$0.flags.contains(.spacer) }.map(\.text).joined()
                let edge = text.last == " " ? text.dropLast() : text[...]
                if trimmingPunctuation(edge).hasSuffix(raw) { return nil }
            }
        }
        return webURL(raw)
    }

    private static func printedLink(screen: VTScreen, wrapped: [Bool], row: Int, column: Int) -> URL? {
        let pane = SplitPanes.columns(screen, containing: column) ?? 0...(screen.cols - 1)
        func cells(_ row: Int) -> ArraySlice<VTCell> {
            let base = row * screen.cols
            return screen.cells[(base + pane.lowerBound)...(base + pane.upperBound)]
        }

        // Herdr repaints the continuation at the pane edge and can leave one padding cell.
        // Only reconstruct an unmarked wrap inside a fully delimited, underlined address.
        func padding(after row: Int) -> Int? {
            guard row + 1 < screen.rows else { return nil }
            if wrapped.indices.contains(row + 1), wrapped[row + 1] { return 0 }
            let current = cells(row)
            let padding = current.last?.isBlank == true && current.last?.flags.contains(.underline) != true ? 1 : 0
            guard let last = current.dropLast(padding).last, let first = cells(row + 1).first,
                !last.isBlank, !first.isBlank, last.flags.contains(.underline),
                first.text == ")" || (first.flags.contains(.underline) && last.fg == first.fg)
            else { return nil }
            return padding
        }

        func line(from first: Int) -> (cells: [VTCell], tap: Int, next: Int) {
            var result: [VTCell] = []
            var tap = column - pane.lowerBound
            var current = first
            while let skip = padding(after: current) {
                result += cells(current).dropLast(skip)
                if current < row { tap = result.count + column - pane.lowerBound }
                current += 1
            }
            result += cells(current)
            return (result, tap, current + 1)
        }

        var first = row
        while first > 0, padding(after: first - 1) != nil { first -= 1 }
        let (text, tap, nextRow) = line(from: first)
        var start = tap
        while start > 0, text[start - 1].flags.contains(.underline) { start -= 1 }
        if start > 0, let url = parenthesizedAddress(text[(start - 1)...]) {
            return url
        }
        var tail = text[tap...].drop(while: { $0.flags.contains(.underline) }).drop(while: \.isBlank)
        if tail.isEmpty, nextRow < screen.rows {
            tail = line(from: nextRow).cells.dropFirst(start % pane.count)
        }
        return parenthesizedAddress(tail)
    }

    private static func parenthesizedAddress(_ tail: ArraySlice<VTCell>) -> URL? {
        guard tail.first?.text == "(" else { return nil }
        let address = tail.dropFirst().prefix {
            $0.flags.contains(.underline) && !$0.flags.contains(.invisible)
                && (!$0.isBlank || $0.flags.contains(.spacer))
        }
        guard address.endIndex < tail.endIndex, tail[address.endIndex].text == ")" else { return nil }
        return webURL(address.filter { !$0.flags.contains(.spacer) }.map(\.text).joined())
    }

    private static func logicalRows(_ row: Int, in bounds: Range<Int>, wrapped: [Bool]) -> Range<Int> {
        var start = row
        while start > bounds.lowerBound, wrapped.indices.contains(start), wrapped[start] { start -= 1 }
        var end = row + 1
        while end < bounds.upperBound, wrapped.indices.contains(end), wrapped[end] { end += 1 }
        return start..<end
    }

    public static func find<Lines: RandomAccessCollection>(
        lines: Lines, wrapped: [Bool], row: Int, column: Int
    ) -> String? where Lines.Element == String, Lines.Index == Int {
        guard lines.indices.contains(row) else { return nil }
        var offset = column
        var joined = ""
        for index in logicalRows(row, in: lines.startIndex..<lines.endIndex, wrapped: wrapped) {
            if index == row { offset += joined.count }
            joined += lines[index]
        }
        return url(in: joined, offset: offset)
    }

    static func url(in line: String, offset: Int) -> String? {
        guard offset >= 0, line.contains("://"),
            let tap = line.index(line.startIndex, offsetBy: offset, limitedBy: line.endIndex)
        else { return nil }
        let pattern = #/(?:^|[\s(\[<{"'`])((?i:https?)://[^\s<>"`│]+)/#
        for match in line.matches(of: pattern) where match.1.startIndex <= tap && tap < match.1.endIndex {
            var depth = 0
            let candidate = match.1.prefix { character in
                if character == "(" { depth += 1 }
                if character == ")" { depth -= 1 }
                return depth >= 0
            }
            if line[..<candidate.startIndex].last == "(", line[candidate.endIndex...].allSatisfy(\.isWhitespace) {
                return nil
            }
            let token = trimmingPunctuation(candidate)
            guard tap < token.endIndex, webURL(String(token)) != nil else { return nil }
            return String(token)
        }
        return nil
    }

    private static func trimmingPunctuation(_ text: Substring) -> Substring {
        var token = text
        while let last = token.last, ".,;:!?]}'".contains(last) { token.removeLast() }
        return token
    }
}
