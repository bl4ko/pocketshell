import Foundation

public struct HerdrViewport: Sendable {
    public let pane: HerdrPane
    public let singlePane: Bool
    private let area: HerdrLayout.Rect
    private let rect: HerdrLayout.Rect

    public init?(_ snapshot: HerdrSnapshot, target: HerdrTarget? = nil) {
        guard let pane = snapshot.panes?.first(where: { $0.paneID == snapshot.focusedPaneID }),
            snapshot.focusedTabID == pane.tabID, snapshot.focusedWorkspaceID == pane.workspaceID,
            let layout = snapshot.layouts?.first(where: { $0.tabID == pane.tabID }),
            let area = layout.area, let frame = layout.panes.first(where: { $0.paneID == pane.paneID })?.rect
        else { return nil }
        switch target {
        case .workspace(let id) where id != pane.workspaceID: return nil
        case .tab(let id) where id != pane.tabID: return nil
        case .pane(let id) where id != pane.paneID: return nil
        default: break
        }
        self.pane = pane
        singlePane = layout.panes.count == 1 || layout.zoomed
        self.area = area
        rect = layout.zoomed ? area : frame
    }

    // Herdr's shared focus can be correct while this client still has another tab or a desktop-sized pane.
    public func matches(
        paneText: String, size: (cols: Int, rows: Int), read: (_ row: Int, _ columns: Range<Int>) -> String
    ) -> Bool {
        guard area.width > 0, area.width <= size.cols, area.height > 0, area.height <= size.rows,
            rect.width > 0, rect.height > 0, rect.x >= 0, rect.y >= 0,
            rect.x <= area.width - rect.width, rect.y <= area.height - rect.height
        else { return false }
        // Layout is client-sized before the PTY follows. A bordered pane reserves a row at each edge.
        let height = pane.scroll?.viewportRows ?? rect.height
        guard height > 0, height == rect.height || height == rect.height - 2 else { return false }
        let x = size.cols - area.width + rect.x
        let y = size.rows - area.height + rect.y + (rect.height - height) / 2
        var matches = 0
        var compared = 0
        for (index, line) in paneText.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            guard line.count <= rect.width else { return false }
            guard line.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            guard index < height else { return false }
            let visible = read(y + index, x..<(x + rect.width))
            if visible.contains(line.trimmingCharacters(in: .whitespaces)) { matches += 1 }
            compared += 1
        }
        // A running agent may change the spinner and last line between the two reads.
        return matches > compared / 2
    }
}
