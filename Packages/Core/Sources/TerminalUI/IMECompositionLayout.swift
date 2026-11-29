import CoreGraphics

enum IMECompositionLayout {
    static func frame(caret: CGRect, textWidth: CGFloat, textHeight: CGFloat, visible: CGRect) -> CGRect {
        let width = min(textWidth, visible.width)
        let x = min(max(caret.minX, visible.minX), visible.maxX - width)
        return CGRect(x: x, y: caret.minY, width: width, height: max(caret.height, textHeight))
    }
}
