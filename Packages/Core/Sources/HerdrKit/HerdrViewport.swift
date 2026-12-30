import Foundation

public struct HerdrViewport: Equatable, Sendable {
    public let pane: HerdrPane
    public let singlePane: Bool
    private let area: HerdrLayout.Rect
    private let rect: HerdrLayout.Rect

    public init?(_ snapshot: HerdrSnapshot, target: HerdrTarget? = nil) {
        guard let pane = snapshot.panes?.first(where: { $0.paneID == snapshot.focusedPaneID }),
            snapshot.focusedTabID == pane.tabID, snapshot.focusedWorkspaceID == pane.workspaceID,
            let layout = snapshot.layouts?.first(where: { $0.tabID == pane.tabID }),
            layout.focusedPaneID == nil || layout.focusedPaneID == pane.paneID,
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

    private func origin(in size: (cols: Int, rows: Int)) -> (x: Int, y: Int)? {
        guard area.width > 0, area.width <= size.cols, area.height > 0, area.height <= size.rows,
            rect.width > 0, rect.height > 0, rect.x >= 0, rect.y >= 0,
            rect.x <= area.width - rect.width, rect.y <= area.height - rect.height
        else { return nil }
        return (size.cols - area.width + rect.x, size.rows - area.height + rect.y)
    }

    // The middle of a narrow phone can fall inside Herdr's expanded sidebar.
    public func wheelCell(in size: (cols: Int, rows: Int)) -> (col: Int, row: Int)? {
        guard singlePane, let origin = origin(in: size), rect.width > 2, rect.height > 2 else { return nil }
        return (origin.x + rect.width / 2, origin.y + rect.height / 2)
    }

    public struct Comparison {
        fileprivate let viewport: HerdrViewport
        fileprivate var differences: [Int: (host: String, phone: String)] = [:]
    }

    public func matches(
        paneText: String, size: (cols: Int, rows: Int), previous: inout Comparison?,
        read: (_ row: Int, _ columns: Range<Int>) -> String
    ) -> Bool {
        let prior = previous
        previous = nil
        guard let (x, top) = origin(in: size) else { return false }
        // Layout is client-sized before the PTY follows. A bordered pane reserves a row at each edge.
        let height = pane.scroll?.viewportRows ?? rect.height
        guard height > 0, height == rect.height || height == rect.height - 2 else { return false }
        let y = top + (rect.height - height) / 2
        var lines = paneText.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }
        guard lines.count <= height else { return false }
        let edges = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "│▕▐"))
        var current = Comparison(viewport: self)
        var matches = 0
        for index in 0..<height {
            let line = index < lines.count ? lines[index] : ""
            guard line.count <= rect.width else { return false }
            let host = line.trimmingCharacters(in: edges)
            let phone = read(y + index, x..<(x + rect.width)).trimmingCharacters(in: edges)
            guard [host, phone].contains(where: { $0.contains { $0.isLetter || $0.isNumber } }) else { continue }
            if phone == host {
                matches += 1
            } else {
                current.differences[index] = (host, phone)
            }
        }
        previous = current
        // A spinner can move between reads. A stable mismatch, even one title beside a shared footer, vetoes the match.
        return matches > current.differences.count
            && current.differences.allSatisfy { row, difference in
                guard let prior, prior.viewport == self, let old = prior.differences[row] else { return false }
                return old.host != difference.host && old.phone != difference.phone
            }
    }
}
