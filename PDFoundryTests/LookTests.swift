import Testing
import UIKit
@testable import PDFoundry

/// The look: words stay readable on the clear panels, also where the glow is strongest, and no tool is left out of the rows.
@MainActor
struct LookTests {
    private func rgb(_ color: UIColor, _ traits: UITraitCollection) -> (c: [CGFloat], alpha: CGFloat) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
        return ([r, g, b], a)
    }

    private func over(_ top: UIColor, _ below: [CGFloat], _ traits: UITraitCollection) -> [CGFloat] {
        let top = rgb(top, traits)
        return zip(top.c, below).map { $0 * top.alpha + $1 * (1 - top.alpha) }
    }

    private func light(_ c: [CGFloat]) -> CGFloat {
        let l = c.map { $0 <= 0.03928 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2]
    }

    private func contrast(_ a: [CGFloat], _ b: [CGFloat]) -> CGFloat {
        let (x, y) = (light(a), light(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    @Test(arguments: [UIUserInterfaceStyle.light, .dark], [UIAccessibilityContrast.normal, .high])
    func smallTextIsReadableOnPanels(style: UIUserInterfaceStyle, wanted: UIAccessibilityContrast) {
        let traits = UITraitCollection { $0.userInterfaceStyle = style; $0.accessibilityContrast = wanted }
        let ground = rgb(Look.ground, traits).c
        for behind in [ground, over(Look.emberGlow, ground, traits), over(Look.paleGlow, ground, traits), rgb(Look.sheet, traits).c] {
            #expect(contrast(rgb(Look.muted, traits).c, over(Look.panel, behind, traits)) >= 4.5)
        }
    }

    /// Pages are white in dark mode too.
    @Test func namesOnTheBarsAreReadableOverAWhitePageInDark() {
        let traits = UITraitCollection(userInterfaceStyle: .dark)
        #expect(contrast(rgb(.label, traits).c, over(Look.bar, [1, 1, 1], traits)) >= 4.5)
    }

    /// SwiftUI does this on its drawing thread while something moves. A colour that belongs to the main actor stops the app.
    @Test func coloursCanBeReadAwayFromTheMainThread() async {
        await Task.detached {
            for color in [Look.ground, Look.sheet, Look.panel, Look.line, Look.muted, Look.bar, Look.emberGlow, Look.paleGlow] {
                for style in [UIUserInterfaceStyle.light, .dark] {
                    _ = color.resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
                }
            }
        }.value
    }

    @Test func panelsAreSolidWithMoreContrast() {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection { $0.userInterfaceStyle = style; $0.accessibilityContrast = .high }
            #expect(rgb(Look.panel, traits).alpha == 1)
        }
    }

    @Test(arguments: 1...3) func everyToolIsInARow(width: Int) {
        for section in ToolSection.allCases {
            let rows = ToolsView.rows(section.tools, width: width)
            #expect(rows.flatMap(\.self) == section.tools)
            #expect(rows.allSatisfy { !$0.isEmpty && $0.count <= width })
        }
    }
}
