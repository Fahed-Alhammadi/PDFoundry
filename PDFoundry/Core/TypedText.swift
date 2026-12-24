import CoreText
import PDFKit
import UIKit

/// Text the user typed onto a page: what it says, its size in points on the page and its colour.
nonisolated struct TypedText: Equatable, Sendable {
    /// The names are the ones written to the file, the same in every PDFoundry app.
    enum Ink: String, CaseIterable, Identifiable, Sendable {
        case black, blue, red

        var id: Self { self }
        var title: String { rawValue.capitalized }
        var color: PlatformColor {
            switch self {
            case .black: .black
            case .blue: PlatformColor(red: 0.05, green: 0.2, blue: 0.62, alpha: 1)
            case .red: PlatformColor(red: 0.78, green: 0.1, blue: 0.1, alpha: 1)
            }
        }
    }

    static let sizes: [CGFloat] = [8, 10, 12, 14, 18, 24, 36]

    var text: String
    var size: CGFloat = 12
    var color = Ink.black

    /// The typed text of a mark, or nil for any other mark. Marks from before the size and colour were kept give a
    /// size worked out from their height.
    init?(_ annotation: PDFAnnotation) {
        guard ["FreeText", "Stamp"].contains(annotation.type ?? ""), Annotations.isMovable(annotation),
              let contents = annotation.contents?.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"),
              !contents.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        text = contents
        if let size = Annotations.textSize(of: annotation) {
            self.size = size
        } else {
            let turned = (annotation.page?.rotation ?? 0) % 180 != 0
            let height = turned ? annotation.bounds.width : annotation.bounds.height
            let line = height / CGFloat(contents.split(separator: "\n", omittingEmptySubsequences: false).count)
            // Older text filled 62% of its box's height with the font.
            size = min(72, max(6, (annotation.type == "FreeText" ? line * 0.62 : line / 1.3).rounded()))
        }
        let name = annotation.value(forAnnotationKey: Annotations.textColorKey) as? String
        color = name.flatMap { Ink(rawValue: $0.replacingOccurrences(of: "/", with: "")) } ?? .black
    }

    init(text: String, size: CGFloat = 12, color: Ink = .black) {
        self.text = text
        self.size = size
        self.color = color
    }
}

/// Typed text set in lines, at its size. A line wider than `width` goes on in the next one.
nonisolated struct TypedTextLayout: @unchecked Sendable {
    let typed: TypedText
    var text: String { typed.text }
    /// The size of the whole text, in points.
    let size: CGSize
    private let lines: [(line: CTLine, width: CGFloat, isRightToLeft: Bool)]

    private static let inset: CGFloat = 2
    private var lineHeight: CGFloat { typed.size * 1.2 }

    init(_ typed: TypedText, width limit: CGFloat = .greatestFiniteMagnitude) {
        self.typed = typed
        let attributes: [NSAttributedString.Key: Any] = [
            .font: CTFontCreateWithName(PageStamps.font as CFString, typed.size, nil),
            .foregroundColor: typed.color.color.cgColor,
        ]
        let room = Double(max(typed.size, limit - 2 * Self.inset))
        var lines: [(CTLine, CGFloat, Bool)] = []
        for paragraph in typed.text.components(separatedBy: "\n") {
            let string = NSAttributedString(string: paragraph, attributes: attributes)
            let setter = CTTypesetterCreateWithAttributedString(string)
            let isRightToLeft = Self.isRightToLeft(paragraph)
            var start = 0
            repeat {
                let count = limit == .greatestFiniteMagnitude ? string.length : max(1, CTTypesetterSuggestLineBreak(setter, start, room))
                let line = CTTypesetterCreateLine(setter, CFRange(location: start, length: min(count, string.length - start)))
                let trailing = CTLineGetTrailingWhitespaceWidth(line)
                lines.append((line, max(0, CTLineGetTypographicBounds(line, nil, nil, nil) - trailing), isRightToLeft))
                start += count
            } while start < string.length
        }
        self.lines = lines.map { (line: $0.0, width: $0.1, isRightToLeft: $0.2) }
        size = CGSize(width: max(typed.size * 0.5, lines.map(\.1).max() ?? 0) + 2 * Self.inset,
                      height: CGFloat(lines.count) * typed.size * 1.2 + 2 * Self.inset)
    }

    /// Whether the first letter is Hebrew, Arabic or a script written like them.
    private static func isRightToLeft(_ text: String) -> Bool {
        guard let first = text.unicodeScalars.first(where: \.properties.isAlphabetic)?.value else { return false }
        return (0x590...0x8FF).contains(first) || (0xFB1D...0xFDFF).contains(first) || (0xFE70...0xFEFF).contains(first)
    }

    /// Draws the text upright at the top left of `box` (origin at the bottom left), as large as fits with its shape kept.
    func draw(in box: CGSize, context: CGContext) {
        let scale = min(box.width / size.width, box.height / size.height)
        guard scale > 0, scale.isFinite else { return }
        context.saveGState()
        context.translateBy(x: 0, y: box.height - size.height * scale)
        context.scaleBy(x: scale, y: scale)
        context.textMatrix = .identity
        for (index, line) in lines.enumerated() {
            // Helvetica's letters fill the line's height from a fifth above its bottom.
            let baseline = size.height - Self.inset - CGFloat(index + 1) * lineHeight + typed.size * 0.26
            context.textPosition = CGPoint(x: line.isRightToLeft ? size.width - Self.inset - line.width : Self.inset, y: baseline)
            CTLineDraw(line.line, context)
        }
        context.restoreGState()
    }
}

/// Typed text as a mark. It draws itself, so it can have lines and stands upright on a page that is turned (PDFKit's own
/// text always follows the page's own direction). PDFKit writes the drawing into the file, and scales that drawing when
/// the mark is moved or resized after the file was opened again.
nonisolated final class TypedTextAnnotation: PDFAnnotation, DrawsItself {
    private let layout: TypedTextLayout?
    /// How far the page was turned when the text was placed, in degrees.
    private let turn: Int

    /// `size`: how large the text is in `bounds`, when that isn't the size it was set in lines at.
    init(_ layout: TypedTextLayout, size: CGFloat? = nil, bounds: CGRect, turn: Int) {
        self.layout = layout
        self.turn = ((turn % 360) + 360) % 360
        super.init(bounds: bounds, forType: .freeText, withProperties: nil)
        contents = layout.typed.text
        fontColor = layout.typed.color.color
        color = .clear
        setValue("/" + layout.typed.color.rawValue, forAnnotationKey: Annotations.textColorKey)
        Annotations.setTextSize(size ?? layout.typed.size, of: self)
    }

    required init?(coder: NSCoder) {
        layout = nil
        turn = 0
        super.init(coder: coder)
    }

    override func copy(with zone: NSZone? = nil) -> Any {
        guard let layout else { return super.copy(with: zone) }
        let copy = TypedTextAnnotation(layout, size: Annotations.textSize(of: self), bounds: bounds, turn: turn)
        Annotations.carryKeys(from: self, to: copy)
        return copy
    }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        guard let layout else {
            super.draw(with: box, in: context)
            return
        }
        let shown = turn % 180 == 0 ? bounds.size : CGSize(width: bounds.height, height: bounds.width)
        context.saveGState()
        context.translateBy(x: bounds.midX, y: bounds.midY)
        context.rotate(by: CGFloat(turn) * .pi / 180)
        context.translateBy(x: -shown.width / 2, y: -shown.height / 2)
        layout.draw(in: shown, context: context)
        context.restoreGState()
    }
}
