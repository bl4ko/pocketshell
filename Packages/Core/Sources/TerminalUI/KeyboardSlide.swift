import CoreGraphics

public struct CaretPlacement: Equatable, Sendable {
    public var top: CGFloat
    public var lineHeight: CGFloat
    public var viewHeight: CGFloat

    public init(top: CGFloat, lineHeight: CGFloat, viewHeight: CGFloat) {
        self.top = top
        self.lineHeight = lineHeight
        self.viewHeight = viewHeight
    }
}

public struct KeyboardSlide: Equatable {
    public static let rowsBelow: CGFloat = 3
    public static let rowsAbove: CGFloat = 1
    static let headerRows = 2

    public private(set) var reach: CGFloat?
    public var pinsHeader: Bool { pinnedInset > 0 }
    private var caret: CaretPlacement?
    private var keyboard: CGFloat = 0
    private var pinnedInset: CGFloat = 0

    public init() {}

    public mutating func follow(_ caret: CaretPlacement?, keyboard: CGFloat, pinHeader: Bool = false) {
        let opening = keyboard > 0 && self.keyboard <= 0
        self.keyboard = keyboard
        if let caret { self.caret = caret }
        guard keyboard > 0 else { return }
        pinnedInset = pinHeader ? keyboard : 0
        guard let caret = self.caret else { return }
        let visible = max(0, caret.viewHeight - keyboard)
        let footer = min(visible, caret.lineHeight * (1 + Self.rowsBelow))
        let header = caret.lineHeight * CGFloat(Self.headerRows)
        if visible < header + footer { pinnedInset = 0 }
        let low = caret.top + footer
        guard !opening, let reach else {
            reach = low
            return
        }
        let high = caret.top - caret.lineHeight * Self.rowsAbove - (pinsHeader ? header : 0) + visible
        self.reach = min(max(reach, low), max(low, high))
    }

    public func offset(keyboard shown: CGFloat) -> CGFloat {
        guard shown > 0 else { return 0 }
        guard let reach, let caret else { return shown }
        let bottom = min(reach, caret.viewHeight)
        let overlap = bottom - (caret.viewHeight - shown)
        let visible = caret.viewHeight - pinnedInset
        guard pinsHeader, bottom > visible, caret.lineHeight > 0 else { return max(0, overlap) }

        // Keep the first row below the header whole while allowing smooth motion between rows.
        func rows(_ height: CGFloat) -> CGFloat {
            ((height + 2 * caret.viewHeight.ulp) / caret.lineHeight).rounded(.down)
        }
        let travel = (rows(bottom) - rows(visible)) * caret.lineHeight
        let correction = travel - (bottom - visible)
        return max(0, overlap + correction * min(1, shown / pinnedInset))
    }
}
