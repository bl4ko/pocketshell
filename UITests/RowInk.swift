import XCTest

/// Drawn colours of a list row with an icon and a text, read from its screenshot.
@MainActor
struct RowInk {
    let icon: [UInt8]
    let text: [UInt8]
    let row: [UInt8]

    var iconContrast: Double { Self.contrast(icon, row) }
    var textContrast: Double { Self.contrast(text, row) }

    init(_ element: XCUIElement) {
        guard let source = element.screenshot().image.cgImage else {
            XCTFail("could not read the row screenshot")
            (icon, text, row) = ([0, 0, 0], [0, 0, 0], [0, 0, 0])
            return
        }
        let width = source.width
        let height = source.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        var counts: [[UInt8]: Int] = [:]
        for index in stride(from: 0, to: bytes.count, by: 4) {
            counts[Array(bytes[index..<index + 3]), default: 0] += 1
        }
        let background = counts.max { $0.value < $1.value }?.key ?? [0, 0, 0]
        // Rounded row corners show the screen behind the row, so only the middle rows count.
        let strongest = (0..<width).map { x in
            (height / 4..<height * 3 / 4).map { y in
                Array(bytes[(y * width + x) * 4..<(y * width + x) * 4 + 3])
            }.max { Self.distance($0, background) < Self.distance($1, background) } ?? background
        }
        let inked = strongest.indices.filter { Self.distance(strongest[$0], background) > 60 }
        let gap = zip(inked, inked.dropFirst()).max { $0.1 - $0.0 < $1.1 - $1.0 }
        func ink(_ columns: [Int]) -> [UInt8] {
            columns.map { strongest[$0] }.max {
                Self.distance($0, background) < Self.distance($1, background)
            } ?? background
        }
        row = background
        icon = ink(inked.filter { $0 <= gap?.0 ?? 0 })
        text = ink(inked.filter { $0 >= gap?.1 ?? 0 })
    }

    static func distance(_ a: [UInt8], _ b: [UInt8]) -> Int {
        zip(a, b).map { abs(Int($0) - Int($1)) }.reduce(0, +)
    }

    private static func contrast(_ a: [UInt8], _ b: [UInt8]) -> Double {
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    private static func luminance(_ color: [UInt8]) -> Double {
        let linear = color.map { channel in
            let value = Double(channel) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }
}
