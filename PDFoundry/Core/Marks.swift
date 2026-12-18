#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// The shapes of Markup › Shapes.
enum ShapeKind: CaseIterable {
    case rectangle, ellipse, line, arrow

    var title: String {
        switch self {
        case .rectangle: "Rectangle"
        case .ellipse: "Ellipse"
        case .line: "Line"
        case .arrow: "Arrow"
        }
    }

    var symbol: String {
        switch self {
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .line: "line.diagonal"
        case .arrow: "arrow.up.right"
        }
    }

    /// The stroke colours: graphite ink (the default) and the four highlight colours, solid so a 2 pt line shows.
    #if os(iOS)
    static let colors: [(name: String, color: PlatformColor)] = [
        ("Graphite", Mark.ink),
        ("Yellow", light(.systemYellow)),
        ("Green", light(.systemGreen)),
        ("Pink", light(.systemPink)),
        ("Blue", light(.systemBlue)),
    ]

    /// The colour as it is in Light Mode, so a mark looks the same whatever the device's appearance.
    private static func light(_ color: PlatformColor) -> PlatformColor {
        color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
    }
    #else
    /// The same colours iOS resolves in Light Mode (sRGB, read from iOS 26), so a shape drawn on the Mac stores the
    /// same colour as on iPhone and iPad. macOS's own system colours have other hues.
    static let colors: [(name: String, color: PlatformColor)] = [
        ("Graphite", Mark.ink),
        ("Yellow", PlatformColor(srgbRed: 255 / 255, green: 204 / 255, blue: 0 / 255, alpha: 1)),
        ("Green", PlatformColor(srgbRed: 52 / 255, green: 199 / 255, blue: 89 / 255, alpha: 1)),
        ("Pink", PlatformColor(srgbRed: 255 / 255, green: 45 / 255, blue: 85 / 255, alpha: 1)),
        ("Blue", PlatformColor(srgbRed: 0 / 255, green: 136 / 255, blue: 255 / 255, alpha: 1)),
    ]
    #endif

    static let lineWidth: CGFloat = 2

    /// The banner while the shape tool is on.
    var drawHint: String {
        let name = title.lowercased()
        let article = name.first.map { "aeiou".contains($0) } == true ? "an" : "a"
        return "Drag on the page to draw \(article) \(name). Scroll with two fingers."
    }
}

/// The Check (✓) and Cross (✗) marks of Fill & Sign.
enum Mark: CaseIterable {
    case check, cross

    /// The dark ink of text on the page, the same in Light and Dark Mode (graphite #12141C).
    static let ink = PlatformColor(red: 0x12 / 255, green: 0x14 / 255, blue: 0x1C / 255, alpha: 1)

    var title: String {
        switch self {
        case .check: "Check"
        case .cross: "Cross"
        }
    }

    var symbol: String {
        switch self {
        case .check: "checkmark"
        case .cross: "xmark"
        }
    }

    /// The mark as a transparent image whose longer side is `side` pixels, drawn from the SF Symbol's vector
    /// outline so it stays sharp when the page is zoomed.
    func image(side: CGFloat = 512) -> PlatformImage {
        #if os(iOS)
        let configuration = UIImage.SymbolConfiguration(pointSize: side, weight: .bold)
        guard let symbol = UIImage(systemName: symbol, withConfiguration: configuration)?
            .withTintColor(Self.ink, renderingMode: .alwaysOriginal) else { return UIImage() }
        #else
        let configuration = NSImage.SymbolConfiguration(pointSize: side, weight: .bold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [Self.ink]))
        guard let symbol = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else { return NSImage() }
        #endif
        let size = symbol.size
        let scale = side / max(size.width, size.height, 1)
        let target = CGSize(width: (size.width * scale).rounded(.up), height: (size.height * scale).rounded(.up))
        return ImageRenderer.image(size: target, scale: 1, opaque: false) { _ in
            symbol.platformDraw(in: CGRect(origin: .zero, size: target))
        }
    }
}
