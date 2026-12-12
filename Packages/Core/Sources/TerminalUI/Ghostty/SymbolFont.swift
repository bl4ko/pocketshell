import CoreGraphics
import CoreText
import Foundation

enum SymbolFont {
    static let url = Bundle.module.url(
        forResource: "SymbolsNerdFontMono-Regular", withExtension: "ttf", subdirectory: "Fonts")
    nonisolated(unsafe) private static let descriptor: CTFontDescriptor? = {
        guard let url,
            let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor]
        else { return nil }
        return descriptors.first
    }()

    static func make(size: CGFloat) -> CTFont? {
        guard let descriptor else { return nil }
        return CTFontCreateWithFontDescriptor(descriptor, size, nil)
    }

    static func isPrivateUse(_ scalar: UInt32) -> Bool {
        (0xE000...0xF8FF).contains(scalar) || (0xF0000...0xFFFFD).contains(scalar)
            || (0x100000...0x10FFFD).contains(scalar)
    }

    static func stretches(_ scalar: UInt32) -> Bool {
        (0xE0B0...0xE0D7).contains(scalar)
    }

    static func glyph(_ scalar: UInt32, in font: CTFont) -> CGGlyph? {
        guard scalar <= 0x10FFFF, !(0xD800...0xDFFF).contains(scalar) else { return nil }
        if scalar <= 0xFFFF {
            var unit = UInt16(scalar)
            var glyph: CGGlyph = 0
            guard CTFontGetGlyphsForCharacters(font, &unit, &glyph, 1), glyph != 0 else { return nil }
            return glyph
        }
        let adjusted = scalar - 0x10000
        var units: (UInt16, UInt16) = (UInt16(0xD800 + (adjusted >> 10)), UInt16(0xDC00 + (adjusted & 0x3FF)))
        var glyphs: (CGGlyph, CGGlyph) = (0, 0)
        let ok = withUnsafePointer(to: &units) { uPtr in
            withUnsafeMutablePointer(to: &glyphs) { gPtr in
                uPtr.withMemoryRebound(to: UniChar.self, capacity: 2) { u in
                    gPtr.withMemoryRebound(to: CGGlyph.self, capacity: 2) { g in
                        CTFontGetGlyphsForCharacters(font, u, g, 2)
                    }
                }
            }
        }
        return ok && glyphs.0 != 0 ? glyphs.0 : nil
    }

    static func draw(_ glyph: CGGlyph, font: CTFont, stretch: Bool, in context: CGContext, width: Int, height: Int) {
        var glyph = glyph
        let bounds = CTFontGetBoundingRectsForGlyphs(font, .horizontal, &glyph, nil, 1)
        guard bounds.width > 0, bounds.height > 0 else { return }
        var sx = CGFloat(width) / bounds.width
        var sy = CGFloat(height) / bounds.height
        if !stretch {
            sx = min(sx, sy)
            sy = sx
        }
        context.translateBy(
            x: (CGFloat(width) - bounds.width * sx) / 2 - bounds.minX * sx,
            y: (CGFloat(height) - bounds.height * sy) / 2 - bounds.minY * sy)
        context.scaleBy(x: sx, y: sy)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        var origin = CGPoint.zero
        CTFontDrawGlyphs(font, &glyph, &origin, 1, context)
    }
}
