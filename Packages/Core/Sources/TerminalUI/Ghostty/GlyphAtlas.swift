import CoreGraphics
import CoreText
import Foundation
import Metal

struct GlyphKey: Hashable {
    var scalar: UInt32
    var extra: [UInt32]?
    var bold: Bool
    var italic: Bool
    var span: Int

    init(scalar: UInt32, extra: [UInt32]? = nil, bold: Bool, italic: Bool, span: Int) {
        self.scalar = scalar
        self.extra = extra
        self.bold = bold
        self.italic = italic
        self.span = span
    }

    init(scalars: [UInt32], bold: Bool, italic: Bool, span: Int) {
        self.scalar = scalars.first ?? 0
        self.extra = scalars.count > 1 ? Array(scalars.dropFirst()) : nil
        self.bold = bold
        self.italic = italic
        self.span = span
    }
}

struct GlyphEntry: Equatable {
    var x: Int
    var y: Int
    var width: Int
    var height: Int
    var color: Bool
    var empty: Bool
}

final class GlyphAtlas {
    private static let rgbColorSpace = CGColorSpaceCreateDeviceRGB()
    private static let whiteColor = CGColor(gray: 1, alpha: 1)

    let device: MTLDevice
    let metrics: CellMetrics
    private(set) var texture: MTLTexture
    private(set) var colorTexture: MTLTexture
    private(set) var size: Int
    private(set) var colorSize: Int
    private(set) var generation = 0
    private var entries: [GlyphKey: GlyphEntry] = [:]
    private var shelfX = 0
    private var shelfY = 0
    private var shelfHeight = 0
    private var shelfMinX = 0
    private var shelfRightBound = 0
    private var colorShelfX = 0
    private var colorShelfY = 0
    private var colorShelfHeight = 0
    private var colorShelfMinX = 0
    private var colorShelfRightBound = 0
    private let fonts: [CTFont]
    private let symbols: CTFont?
    private let maxSize = 4096
    private let maxColorSize = 2048

    init?(device: MTLDevice, font: CTFont, scale: CGFloat) {
        self.device = device
        metrics = CellMetrics(font: font, scale: scale)
        let base = CTFontCreateCopyWithAttributes(font, CTFontGetSize(font) * scale, nil, nil)
        func variant(_ traits: CTFontSymbolicTraits) -> CTFont {
            CTFontCreateCopyWithSymbolicTraits(base, 0, nil, traits, traits) ?? base
        }
        fonts = [base, variant(.traitBold), variant(.traitItalic), variant([.traitBold, .traitItalic])]
        symbols = SymbolFont.make(size: CTFontGetSize(base))
        size = 1024
        colorSize = 256
        guard let texture = Self.makeTexture(device: device, size: size, pixelFormat: .r8Unorm),
            let colorTexture = Self.makeTexture(device: device, size: colorSize, pixelFormat: .rgba8Unorm)
        else { return nil }
        self.texture = texture
        self.colorTexture = colorTexture
    }

    var count: Int { entries.count }

    private static func makeTexture(device: MTLDevice, size: Int, pixelFormat: MTLPixelFormat) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat, width: size, height: size, mipmapped: false)
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        return device.makeTexture(descriptor: descriptor)
    }

    func entry(for key: GlyphKey) -> GlyphEntry {
        if let entry = entries[key] { return entry }
        let entry = rasterize(key)
        entries[key] = entry
        return entry
    }

    private func reserveMask(width: Int, height: Int) -> (Int, Int)? {
        if shelfX + width > size {
            shelfY += shelfHeight
            if shelfMinX > 0, shelfY >= shelfRightBound {
                shelfMinX = 0
                shelfRightBound = 0
            }
            shelfX = shelfMinX
            shelfHeight = 0
        }
        if shelfY + height > size {
            guard growMask() else { return nil }
            return reserveMask(width: width, height: height)
        }
        defer {
            shelfX += width
            shelfHeight = max(shelfHeight, height)
        }
        return (shelfX, shelfY)
    }

    private func growMask() -> Bool {
        let next = size * 2
        guard next <= maxSize, let bigger = Self.makeTexture(device: device, size: next, pixelFormat: .r8Unorm) else {
            resetAll()
            return true
        }
        let oldSize = size
        var bytes = [UInt8](repeating: 0, count: oldSize * oldSize)
        texture.getBytes(
            &bytes, bytesPerRow: oldSize, from: MTLRegionMake2D(0, 0, oldSize, oldSize), mipmapLevel: 0)
        bigger.replace(
            region: MTLRegionMake2D(0, 0, oldSize, oldSize), mipmapLevel: 0, withBytes: bytes, bytesPerRow: oldSize)
        shelfMinX = oldSize
        shelfRightBound = oldSize
        shelfX = oldSize
        shelfY = 0
        shelfHeight = 0
        texture = bigger
        size = next
        return true
    }

    private func reserveColor(width: Int, height: Int) -> (Int, Int)? {
        if colorShelfX + width > colorSize {
            colorShelfY += colorShelfHeight
            if colorShelfMinX > 0, colorShelfY >= colorShelfRightBound {
                colorShelfMinX = 0
                colorShelfRightBound = 0
            }
            colorShelfX = colorShelfMinX
            colorShelfHeight = 0
        }
        if colorShelfY + height > colorSize {
            guard growColor() else { return nil }
            return reserveColor(width: width, height: height)
        }
        defer {
            colorShelfX += width
            colorShelfHeight = max(colorShelfHeight, height)
        }
        return (colorShelfX, colorShelfY)
    }

    private func growColor() -> Bool {
        let next = colorSize * 2
        guard next <= maxColorSize,
            let bigger = Self.makeTexture(device: device, size: next, pixelFormat: .rgba8Unorm)
        else {
            resetAll()
            return true
        }
        let oldSize = colorSize
        let bytesPerRow = oldSize * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * oldSize)
        colorTexture.getBytes(
            &bytes, bytesPerRow: bytesPerRow, from: MTLRegionMake2D(0, 0, oldSize, oldSize), mipmapLevel: 0)
        bigger.replace(
            region: MTLRegionMake2D(0, 0, oldSize, oldSize), mipmapLevel: 0, withBytes: bytes,
            bytesPerRow: bytesPerRow)
        colorShelfMinX = oldSize
        colorShelfRightBound = oldSize
        colorShelfX = oldSize
        colorShelfY = 0
        colorShelfHeight = 0
        colorTexture = bigger
        colorSize = next
        return true
    }

    private func resetAll() {
        generation += 1
        entries.removeAll()
        shelfX = 0
        shelfY = 0
        shelfHeight = 0
        shelfMinX = 0
        shelfRightBound = 0
        colorShelfX = 0
        colorShelfY = 0
        colorShelfHeight = 0
        colorShelfMinX = 0
        colorShelfRightBound = 0
    }

    private func rasterize(_ key: GlyphKey) -> GlyphEntry {
        let width = metrics.width * max(1, key.span)
        let height = metrics.height
        let blank = GlyphEntry(x: 0, y: 0, width: 0, height: 0, color: false, empty: true)
        let first = key.scalar
        guard first != 0, first != 0x20 || key.extra != nil else { return blank }
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        var color = false
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow, space: Self.rgbColorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.setShouldAntialias(true)
            if key.extra == nil, BoxDrawing.handles(first) {
                context.setShouldAntialias(BoxDrawing.rounded(first) != nil)
                return BoxDrawing.draw(
                    first, in: context, width: width, height: height, thickness: metrics.underlineThickness)
            }
            if first >= 0x80 || key.extra != nil, let symbols, let glyph = symbolGlyph(for: key) {
                SymbolFont.draw(
                    glyph, font: symbols, stretch: SymbolFont.stretches(first), in: context, width: width,
                    height: height)
                return true
            }
            let line = self.line(for: key)
            for run in (CTLineGetGlyphRuns(line) as? [CTRun]) ?? [] {
                let attributes = CTRunGetAttributes(run) as NSDictionary
                if let runFont = attributes[kCTFontAttributeName as String],
                    CTFontGetSymbolicTraits(runFont as! CTFont).contains(.traitColorGlyphs)
                {
                    color = true
                }
            }
            var x: CGFloat = 0
            if color {
                let bounds = CTLineGetImageBounds(line, context)
                if bounds.width > CGFloat(width) || bounds.height > CGFloat(height) {
                    let ratio = min(CGFloat(width) / max(bounds.width, 1), CGFloat(height) / max(bounds.height, 1))
                    context.translateBy(x: 0, y: CGFloat(height) * (1 - ratio) / 2)
                    context.scaleBy(x: ratio, y: ratio)
                }
            } else {
                let lineWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
                if lineWidth > 0, lineWidth < CGFloat(width) - 1, key.span > 1 {
                    x = ((CGFloat(width) - lineWidth) / 2).rounded()
                }
            }
            context.textPosition = CGPoint(x: x, y: CGFloat(metrics.baseline))
            CTLineDraw(line, context)
            return true
        }
        guard drawn else { return blank }
        if color {
            guard let origin = reserveColor(width: width, height: height) else { return blank }
            colorTexture.replace(
                region: MTLRegionMake2D(origin.0, origin.1, width, height), mipmapLevel: 0, withBytes: pixels,
                bytesPerRow: bytesPerRow)
            return GlyphEntry(x: origin.0, y: origin.1, width: width, height: height, color: true, empty: false)
        }
        guard let origin = reserveMask(width: width, height: height) else { return blank }
        let count = width * height
        var alpha = [UInt8](repeating: 0, count: count)
        for index in 0..<count {
            alpha[index] = pixels[index * 4 + 3]
        }
        texture.replace(
            region: MTLRegionMake2D(origin.0, origin.1, width, height), mipmapLevel: 0, withBytes: alpha,
            bytesPerRow: width)
        return GlyphEntry(x: origin.0, y: origin.1, width: width, height: height, color: false, empty: false)
    }

    private func font(for key: GlyphKey) -> CTFont {
        fonts[(key.bold ? 1 : 0) + (key.italic ? 2 : 0)]
    }

    private func string(for key: GlyphKey) -> String {
        if key.extra == nil, let scalar = Unicode.Scalar(key.scalar) {
            return String(scalar)
        }
        var scalars = String.UnicodeScalarView()
        if let scalar = Unicode.Scalar(key.scalar) { scalars.append(scalar) }
        if let extra = key.extra {
            for value in extra {
                if let scalar = Unicode.Scalar(value) { scalars.append(scalar) }
            }
        }
        return String(scalars)
    }

    private func line(for key: GlyphKey) -> CTLine {
        let attributed = NSAttributedString(
            string: string(for: key),
            attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font(for: key),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): Self.whiteColor,
            ])
        return CTLineCreateWithAttributedString(attributed)
    }

    private func symbolGlyph(for key: GlyphKey) -> CGGlyph? {
        let first = key.scalar
        guard let symbols,
            key.extra?.allSatisfy({ $0 == 0xFE0E || $0 == 0xFE0F }) ?? true,
            let glyph = SymbolFont.glyph(first, in: symbols)
        else { return nil }
        let primary = font(for: key)
        if SymbolFont.glyph(first, in: primary) != nil { return nil }
        if SymbolFont.isPrivateUse(first) { return glyph }
        let text = string(for: key) as CFString
        let fallback = CTFontCreateForString(primary, text, CFRange(location: 0, length: CFStringGetLength(text)))
        return CTFontCopyPostScriptName(fallback) as String == "LastResort" ? glyph : nil
    }

    func fontNames(for key: GlyphKey) -> [String] {
        if (key.scalar >= 0x80 || key.extra != nil), let symbols, symbolGlyph(for: key) != nil {
            return [CTFontCopyPostScriptName(symbols) as String]
        }
        return ((CTLineGetGlyphRuns(line(for: key)) as? [CTRun]) ?? []).compactMap { run in
            guard let font = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName as String] else {
                return nil
            }
            return CTFontCopyPostScriptName(font as! CTFont) as String
        }
    }

    func pixels(of entry: GlyphEntry) -> [UInt8] {
        guard !entry.empty else { return [] }
        if entry.color {
            let bytesPerRow = entry.width * 4
            var bytes = [UInt8](repeating: 0, count: bytesPerRow * entry.height)
            colorTexture.getBytes(
                &bytes, bytesPerRow: bytesPerRow,
                from: MTLRegionMake2D(entry.x, entry.y, entry.width, entry.height), mipmapLevel: 0)
            return bytes
        }
        let count = entry.width * entry.height
        var alpha = [UInt8](repeating: 0, count: count)
        texture.getBytes(
            &alpha, bytesPerRow: entry.width,
            from: MTLRegionMake2D(entry.x, entry.y, entry.width, entry.height), mipmapLevel: 0)
        var rgba = [UInt8](repeating: 0, count: count * 4)
        for i in 0..<count {
            let a = alpha[i]
            rgba[i * 4] = a
            rgba[i * 4 + 1] = a
            rgba[i * 4 + 2] = a
            rgba[i * 4 + 3] = a
        }
        return rgba
    }
}
