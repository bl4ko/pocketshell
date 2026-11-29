#if os(iOS)
    import UIKit

    final class IMECompositionView: UIView {
        private let label = UILabel()

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            isHidden = true
            label.numberOfLines = 1
            label.lineBreakMode = .byTruncatingHead
            addSubview(label)
            isAccessibilityElement = true
            accessibilityIdentifier = "terminal.composition"
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("not used from a storyboard")
        }

        func update(
            text: String, clause: NSRange, font: UIFont, foreground: UIColor, background: UIColor, caret: CGRect,
            visible: CGRect
        ) {
            accessibilityValue = text
            guard !text.isEmpty else {
                isHidden = true
                label.attributedText = nil
                return
            }
            let attributed = NSMutableAttributedString(
                string: text,
                attributes: [
                    .font: font,
                    .foregroundColor: foreground,
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                    .underlineColor: foreground,
                ]
            )
            let full = NSRange(location: 0, length: attributed.length)
            if clause.length > 0, NSIntersectionRange(clause, full) == clause {
                attributed.addAttribute(.underlineStyle, value: NSUnderlineStyle.thick.rawValue, range: clause)
            }
            label.attributedText = attributed
            let size = attributed.size()
            frame = IMECompositionLayout.frame(
                caret: caret,
                textWidth: ceil(size.width),
                textHeight: ceil(size.height),
                visible: visible
            )
            label.frame = bounds
            backgroundColor = background
            isHidden = false
        }
    }
#endif
