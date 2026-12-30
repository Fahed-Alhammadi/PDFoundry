import SwiftUI

/// The app's look: a warm field of light with clear panels on it. The bars and buttons are Apple's own glass; ember is only
/// for the main action, what is chosen, and the brand.
///
/// Not on the main actor: SwiftUI asks for a colour's light or dark form on its drawing thread too, while something moves.
nonisolated enum Look {
    /// The field's plain colour, and what lies around the pages in the reader.
    static let ground = dynamic(light: 0xF4F0EA, dark: 0x12141C)
    /// Behind a sheet: no glow, as a sheet lies over the field.
    static let sheet = dynamic(light: 0xF4F0EA, dark: 0x1B1E29)
    /// A clear panel on the field or a sheet. Solid when the user asks for more contrast.
    static let panel = UIColor { @Sendable traits in
        let solid = traits.accessibilityContrast == .high
        return traits.userInterfaceStyle == .dark
            ? (solid ? UIColor(hex: 0x252937) : UIColor(hex: 0x2B3042, alpha: 0.6))
            : UIColor(hex: 0xFFFFFF, alpha: solid ? 1 : 0.72)
    }
    /// The fine edge of a panel.
    static let line = UIColor { @Sendable traits in
        let alpha = traits.accessibilityContrast == .high ? 0.5 : 0.11
        return traits.userInterfaceStyle == .dark ? UIColor(hex: 0xFFFFFF, alpha: alpha) : UIColor(hex: 0x16181F, alpha: alpha)
    }
    /// The second line of a tile or a document: it has to stay readable over the glow too.
    static let muted = dynamic(light: 0x565B68, dark: 0xADB0BB)

    /// The tint of the glass that floats over a page, in dark mode only: pages are white there too, and white names on clear
    /// glass over them can't be read.
    static let bar = dynamic(light: 0xFFFFFF, dark: 0x252937, lightAlpha: 0, darkAlpha: 0.8)

    /// The glow from the foot of the screen, and the paler light from its top.
    static let emberGlow = dynamic(light: 0xE2511B, dark: 0xE2511B, lightAlpha: 0.2, darkAlpha: 0.34)
    static let paleGlow = dynamic(light: 0xFFC299, dark: 0x485070, lightAlpha: 0.45, darkAlpha: 0.55)

    static func dynamic(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> UIColor {
        UIColor { @Sendable traits in
            traits.userInterfaceStyle == .dark ? UIColor(hex: dark, alpha: darkAlpha) : UIColor(hex: light, alpha: lightAlpha)
        }
    }
}

nonisolated extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

/// The field of light behind the app's screens.
struct Field: View {
    var body: some View {
        ZStack {
            Color(Look.ground)
            glow(Look.emberGlow, at: .bottomLeading, width: 0.95, height: 0.42)
            glow(Look.paleGlow, at: .topTrailing, width: 0.85, height: 0.36)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    /// Light from a corner, `width` and `height` being its reach as a part of the screen.
    private func glow(_ color: UIColor, at corner: UnitPoint, width: CGFloat, height: CGFloat) -> some View {
        GeometryReader { screen in
            let reach = CGSize(width: screen.size.width * width, height: screen.size.height * height)
            EllipticalGradient(colors: [Color(color), Color(color.withAlphaComponent(0))], center: .center)
                .frame(width: reach.width * 2, height: reach.height * 2)
                .position(x: screen.size.width * corner.x, y: screen.size.height * corner.y)
        }
        .clipped()
    }
}

/// The colours of the tiles behind white symbols: the brand's ember, steel and graphite.
enum Tile {
    case ember, steel, coal

    var fill: LinearGradient {
        let colors = switch self {
        case .ember: [UIColor(hex: 0xF0632C), UIColor(hex: 0xD64A16)]
        case .steel: [UIColor(hex: 0x58617D), UIColor(hex: 0x3A4159)]
        case .coal: [Look.dynamic(light: 0x363C50, dark: 0x5A6076), Look.dynamic(light: 0x1B1E29, dark: 0x3C4156)]
        }
        return LinearGradient(colors: colors.map(Color.init), startPoint: .top, endPoint: .bottom)
    }
}

/// A white symbol on a tile.
struct SymbolTile: View {
    let symbol: String
    let tile: Tile
    var side: CGFloat = 42

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: side * 0.48, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: side, height: side)
            .background(tile.fill, in: .rect(cornerRadius: side * 0.28))
    }
}

/// A list whose rows are clear panels, on whatever lies behind it.
struct PanelList<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        List { Group { content }.listRowBackground(Color(Look.panel)) }
            .scrollContentBackground(.hidden)
    }
}

/// A form whose rows are clear panels, on whatever lies behind it.
struct PanelForm<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        Form { Group { content }.listRowBackground(Color(Look.panel)) }
            .scrollContentBackground(.hidden)
    }
}

/// A sheet with a bar at its top. Its background is solid: a low sheet is clear glass otherwise, and the page would show
/// through behind the controls.
struct SheetStack<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        NavigationStack { content }
            .presentationBackground(Color(Look.sheet))
    }
}

extension Glass {
    /// Apple's glass, for what floats over a page.
    static var overPage: Glass { .regular.tint(Color(Look.bar)) }
}

extension View {
    /// Puts a screen on the field.
    func onField() -> some View { background { Field() } }

    /// Puts something on a clear panel.
    func panel(cornerRadius: CGFloat = 22) -> some View {
        background {
            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(Color(Look.panel))
                .strokeBorder(Color(Look.line), lineWidth: 1)
        }
    }
}
