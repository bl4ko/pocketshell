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
        let offset = (0..<column).count { !screen.cell(col: $0, row: row).flags.contains(.spacer) }
        let lines = (0..<screen.rows).lazy.map(screen.line)
        if let raw = find(lines: lines, wrapped: wrapped, row: row, column: offset) {
            return webURL(raw)
        }

        // Herdr can drop OSC 8 but retain an underlined title and its parenthesized address.
        guard cell.flags.contains(.underline) else { return nil }
        func cells(_ row: Int) -> ArraySlice<VTCell> {
            let rows = logicalRows(row, in: 0..<screen.rows, wrapped: wrapped)
            return screen.cells[(rows.lowerBound * screen.cols)..<(rows.upperBound * screen.cols)]
        }
        let line = cells(row)
        let tap = row * screen.cols + column
        var tail = line[tap...].drop(while: { $0.flags.contains(.underline) }).drop(while: \.isBlank)
        if tail.isEmpty {
            let nextRow = line.endIndex / screen.cols
            guard nextRow < screen.rows else { return nil }
            var start = tap
            while start > line.startIndex, line[start - 1].flags.contains(.underline) { start -= 1 }
            tail = cells(nextRow).dropFirst(start % screen.cols)
        }
        guard tail.first?.text == "(" else { return nil }
        let address = tail.dropFirst().prefix { $0.flags.contains(.underline) && !$0.flags.contains(.invisible) }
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
            var token = match.1.prefix { character in
                if character == "(" { depth += 1 }
                if character == ")" { depth -= 1 }
                return depth >= 0
            }
            while let last = token.last, ".,;:!?]}'".contains(last) { token.removeLast() }
            guard tap < token.endIndex, webURL(String(token)) != nil else { return nil }
            return String(token)
        }
        return nil
    }
}
