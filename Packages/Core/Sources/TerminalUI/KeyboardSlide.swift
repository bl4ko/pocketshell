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
    public private(set) var pinsHeader = false
    private var caret: CaretPlacement?
    private var keyboard: CGFloat = 0

    public init() {}

    public mutating func follow(_ caret: CaretPlacement?, keyboard: CGFloat, pinHeader: Bool = false) {
        let opening = keyboard > 0 && self.keyboard <= 0
        self.keyboard = keyboard
        if let caret { self.caret = caret }
        guard keyboard > 0 else { return }
        pinsHeader = pinHeader
        guard let caret = self.caret else { return }
        let visible = max(0, caret.viewHeight - keyboard)
        let footer = min(visible, caret.lineHeight * (1 + Self.rowsBelow))
        let header = caret.lineHeight * CGFloat(Self.headerRows)
        pinsHeader = pinHeader && visible >= header + footer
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
        return min(max(reach - (caret.viewHeight - shown), 0), shown)
    }
}
