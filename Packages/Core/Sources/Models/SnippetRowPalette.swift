import Foundation

extension RGBColor {
    public var hex: String { String(format: "%02x%02x%02x", red, green, blue) }

    public static func mixed(_ from: String, _ to: String, _ amount: Double) -> String {
        guard let from = RGBColor(hex: from), let to = RGBColor(hex: to) else { return from }
        func channel(_ a: UInt8, _ b: UInt8) -> UInt8 {
            UInt8((Double(a) + (Double(b) - Double(a)) * amount).rounded())
        }
        return RGBColor(
            red: channel(from.red, to.red),
            green: channel(from.green, to.green),
            blue: channel(from.blue, to.blue)
        ).hex
    }

    public func contrast(with other: RGBColor) -> Double {
        let (a, b) = (luminance, other.luminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    static func readable(_ base: String, on backgrounds: [String], minimum: Double, darken: Bool) -> String {
        let backgrounds = backgrounds.compactMap { RGBColor(hex: $0) }
        let steps = stride(from: 0.0, through: 1, by: 0.05).lazy.map {
            mixed(base, darken ? "000000" : "ffffff", $0)
        }
        return steps.first { step in
            guard let color = RGBColor(hex: step) else { return false }
            return backgrounds.allSatisfy { color.contrast(with: $0) >= minimum }
        } ?? base
    }

    private var luminance: Double {
        func linear(_ channel: UInt8) -> Double {
            let value = Double(channel) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
}

public struct SnippetRowPalette: Equatable, Sendable {
    public let background: String
    public let name: String
    public let command: String
    public let badgeBackground: String
    public let badge: String

    public init(theme: TerminalTheme) {
        let light = theme.lightChrome
        func mix(_ amount: Double) -> String { RGBColor.mixed(theme.background, theme.foreground, amount) }
        func readable(_ base: String, on background: String, minimum: Double) -> String {
            RGBColor.readable(base, on: [background], minimum: minimum, darken: light)
        }
        let secondary = light ? "5C6167" : mix(0.72)
        background = light ? "FFFFFF" : mix(0.08)
        badgeBackground = light ? "E5E3DA" : mix(0.16)
        name = readable(light ? "16181A" : theme.foreground, on: background, minimum: 7)
        command = readable(secondary, on: background, minimum: 4.5)
        badge = readable(secondary, on: badgeBackground, minimum: 4.5)
    }
}
