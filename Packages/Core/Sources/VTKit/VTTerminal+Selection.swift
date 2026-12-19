import Foundation
import GhosttyVt

extension VTTerminal {
    private func emptySelection() -> GhosttySelection {
        var selection = GhosttySelection()
        selection.size = MemoryLayout<GhosttySelection>.size
        return selection
    }

    private func convert(_ raw: GhosttySelection) -> VTSelection? {
        var raw = raw
        var ordered = emptySelection()
        if ghostty_terminal_selection_ordered(handle, &raw, GHOSTTY_SELECTION_ORDER_FORWARD, &ordered)
            != GHOSTTY_SUCCESS
        {
            ordered = raw
        }
        guard let start = coordinate(ordered.start), let end = coordinate(ordered.end) else { return nil }
        return VTSelection(start: start, end: end, rectangle: ordered.rectangle)
    }

    public var selection: VTSelection? {
        var raw = emptySelection()
        guard ghostty_terminal_get(handle, GHOSTTY_TERMINAL_DATA_SELECTION, &raw) == GHOSTTY_SUCCESS else {
            return nil
        }
        return convert(raw)
    }

    public var hasSelection: Bool {
        var raw = emptySelection()
        return ghostty_terminal_get(handle, GHOSTTY_TERMINAL_DATA_SELECTION, &raw) == GHOSTTY_SUCCESS
    }

    public func select(_ selection: VTSelection?, within columns: ClosedRange<Int>? = nil) {
        guard let selection else {
            selectionColumns = nil
            ghostty_terminal_set(handle, GHOSTTY_TERMINAL_OPT_SELECTION, nil)
            return
        }
        let columns = columns?.clamped(to: 0...(cols - 1))
        func endpoint(_ point: VTPoint) -> VTPoint {
            guard let columns else { return point }
            return VTPoint(col: min(max(point.col, columns.lowerBound), columns.upperBound), row: point.row)
        }
        guard let start = gridRef(clamped(endpoint(selection.start))),
            let end = gridRef(clamped(endpoint(selection.end)))
        else { return }
        selectionColumns = columns
        var raw = emptySelection()
        raw.start = start
        raw.end = end
        raw.rectangle = selection.rectangle
        ghostty_terminal_set(handle, GHOSTTY_TERMINAL_OPT_SELECTION, &raw)
    }

    public func clearSelection() {
        select(nil)
    }

    private func clamped(_ point: VTPoint) -> VTPoint {
        let total = max(1, scrollbar.total)
        return VTPoint(col: min(max(0, point.col), cols - 1), row: min(max(0, point.row), total - 1))
    }

    @discardableResult
    public func selectWord(at point: VTPoint) -> VTSelection? {
        guard let ref = gridRef(clamped(point)) else { return nil }
        var options = GhosttyTerminalSelectWordOptions()
        options.size = MemoryLayout<GhosttyTerminalSelectWordOptions>.size
        options.ref = ref
        var raw = emptySelection()
        guard ghostty_terminal_select_word(handle, &options, &raw) == GHOSTTY_SUCCESS else { return nil }
        selectionColumns = nil
        ghostty_terminal_set(handle, GHOSTTY_TERMINAL_OPT_SELECTION, &raw)
        return selection
    }

    @discardableResult
    public func selectLine(at point: VTPoint) -> VTSelection? {
        guard let ref = gridRef(clamped(point)) else { return nil }
        var options = GhosttyTerminalSelectLineOptions()
        options.size = MemoryLayout<GhosttyTerminalSelectLineOptions>.size
        options.ref = ref
        var raw = emptySelection()
        guard ghostty_terminal_select_line(handle, &options, &raw) == GHOSTTY_SUCCESS else { return nil }
        selectionColumns = nil
        ghostty_terminal_set(handle, GHOSTTY_TERMINAL_OPT_SELECTION, &raw)
        return selection
    }

    @discardableResult
    public func selectAll() -> VTSelection? {
        var raw = emptySelection()
        guard ghostty_terminal_select_all(handle, &raw) == GHOSTTY_SUCCESS else { return nil }
        selectionColumns = nil
        ghostty_terminal_set(handle, GHOSTTY_TERMINAL_OPT_SELECTION, &raw)
        return selection
    }

    public func selectionText() -> String? {
        // A linear range in a split pane has partial first and last rows.
        // Format each row separately so the intervening rows stop at the pane edges.
        if let columns = selectionColumns, let selection, !selection.rectangle, selection.start.row != selection.end.row
        {
            var lines: [String] = []
            for row in selection.start.row...selection.end.row {
                let left = row == selection.start.row ? selection.start.col : columns.lowerBound
                let right = row == selection.end.row ? selection.end.col : columns.upperBound
                guard let start = gridRef(VTPoint(col: left, row: row)),
                    let end = gridRef(VTPoint(col: right, row: row))
                else { return nil }
                var raw = emptySelection()
                raw.start = start
                raw.end = end
                guard let line = withUnsafePointer(to: &raw, { formatSelection($0) }) else { return nil }
                lines.append(line)
            }
            return lines.joined(separator: "\n")
        }
        return formatSelection(nil)
    }

    private func formatSelection(_ range: UnsafePointer<GhosttySelection>?) -> String? {
        var options = GhosttyTerminalSelectionFormatOptions()
        options.size = MemoryLayout<GhosttyTerminalSelectionFormatOptions>.size
        options.selection = range
        options.emit = GHOSTTY_FORMATTER_FORMAT_PLAIN
        options.unwrap = true
        options.trim = true
        var pointer: UnsafeMutablePointer<UInt8>?
        var length = 0
        guard ghostty_terminal_selection_format_alloc(handle, nil, options, &pointer, &length) == GHOSTTY_SUCCESS
        else { return nil }
        // Ghostty returns a null buffer on success for an entirely blank row.
        guard let pointer else { return range != nil && length == 0 ? "" : nil }
        defer { ghostty_free(nil, pointer, length) }
        let text = String(decoding: UnsafeBufferPointer(start: pointer, count: length), as: UTF8.self)
        return text.replacingOccurrences(of: "\u{0}", with: " ")
    }
}
