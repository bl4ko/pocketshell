import Models
import Testing
import UIKit

@testable import pocketshell

@MainActor
struct LaunchScreenTests {
    @Test(arguments: [UIUserInterfaceStyle.light, .dark])
    func launchScreenHasTheDefaultThemeBackground(style: UIUserInterfaceStyle) throws {
        let launchScreen = try #require(
            Bundle.main.object(forInfoDictionaryKey: "UILaunchScreen") as? [String: Any])
        let name = try #require(launchScreen["UIColorName"] as? String)
        let color = try #require(UIColor(named: name, in: .main, compatibleWith: nil))
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        #expect(
            color.resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
                .getRed(&red, green: &green, blue: &blue, alpha: &alpha))
        let shown = [red, green, blue].map { UInt8(($0 * 255).rounded()) }
        let expected = try #require(RGBColor(hex: TerminalTheme.defaultTheme.appBackground))
        #expect(shown == [expected.red, expected.green, expected.blue])
        #expect(alpha == 1)
    }
}
