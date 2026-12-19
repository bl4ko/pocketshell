import CoreGraphics

enum IMECompositionLayout {
    static func frame(caret: CGRect, textWidth: CGFloat, textHeight: CGFloat, visible: CGRect) -> CGRect {
        let width = min(textWidth, visible.width)
        let height = min(max(caret.height, textHeight), visible.height)
        let x = min(max(caret.minX, visible.minX), visible.maxX - width)
        let top = max(visible.minY, caret.minY)
        let y = top + height <= visible.maxY ? top : max(visible.minY, min(caret.maxY, visible.maxY) - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
