import AppKit
import PencilKit


/// Draws with the mouse or trackpad: each press, drag and release becomes one `PKStroke` of pen ink.
///
/// The strokes are kept in this view's own coordinates, which point up (AppKit's default, not flipped). Laid over a
/// PDFView with the same frame, that is the PDFView's space, so `ReaderModel.commitDrawing` can convert the
/// drawing's bounds to the page straight away. PencilKit itself treats y as pointing down when it renders a drawing,
/// so anything that renders these strokes into an image must flip them first (see `uprightImage(of:from:scale:)`).
/// The reader uses it for Draw (black, 3 pt); the signature pad sets its own colour and width and turns on pressure.
/// Each finished stroke is smoothed a little, so a shaky mouse line comes out even.
final class InkView: NSView {
    /// The strokes drawn so far.
    private(set) var drawing = PKDrawing() {
        didSet { needsDisplay = true }
    }

    /// Called after each finished stroke and after `clear()`.
    var onChange: ((PKDrawing) -> Void)?

    /// The reader's pen: black, the width iOS's Draw uses.
    static let inkColor = NSColor.black
    static let width: CGFloat = 3

    /// The colour and width of the next strokes.
    var color = InkView.inkColor { didSet { needsDisplay = true } }
    var lineWidth = InkView.width
    /// When on, a Force Touch trackpad's pressure makes the line thinner (light) or as wide as `lineWidth` (firm).
    /// A mouse reports full pressure while its button is down, so it always draws at `lineWidth`.
    var usesPressure = false

    /// The stroke being drawn now.
    private var points: [(location: CGPoint, time: TimeInterval, size: CGFloat)] = []
    private var strokeStart = Date()

    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Accessibility

    /// What VoiceOver calls this view. The signature pad names itself; the reader's Draw keeps this one.
    var accessibilityName = "Drawing area"

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .layoutArea }
    override func accessibilityLabel() -> String? { accessibilityName }
    override func accessibilityHelp() -> String? { "Draw with the mouse or trackpad" }

    /// How much is drawn, so VoiceOver can tell an empty pad from a signed one.
    override func accessibilityValue() -> Any? {
        switch drawing.strokes.count {
        case 0: "Empty"
        case 1: "1 stroke"
        case let count: "\(count) strokes"
        }
    }

    /// Removes every stroke.
    func clear() {
        points = []
        drawing = PKDrawing()
        onChange?(drawing)
    }

    /// Shows `drawing` (from the model) without reporting it back.
    func show(_ drawing: PKDrawing) {
        guard drawing != self.drawing else { return }
        points = []
        self.drawing = drawing
    }

    /// The drawing as a signature: an upright image of the strokes with a 6 pt margin and a transparent background,
    /// at 3× (as the iOS pad renders it). Nil when nothing is drawn.
    func signatureImage() -> PlatformImage? {
        guard !drawing.strokes.isEmpty else { return nil }
        return Self.uprightImage(of: drawing, from: drawing.bounds.insetBy(dx: -6, dy: -6), scale: 3)
    }

    /// The width of a point drawn with `event`.
    private func size(for event: NSEvent) -> CGFloat {
        guard usesPressure else { return lineWidth }
        // Pressure is 0...1. Light pressure draws at half the width, full pressure at the whole width.
        let pressure = CGFloat(min(max(event.pressure, 0), 1))
        return lineWidth * (0.5 + 0.5 * pressure)
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        strokeStart = Date()
        points = [(convert(event.locationInWindow, from: nil), 0, size(for: event))]
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard !points.isEmpty else { return }
        let location = convert(event.locationInWindow, from: nil)
        guard let last = points.last, hypot(location.x - last.location.x, location.y - last.location.y) >= 0.5 else { return }
        points.append((location, Date().timeIntervalSince(strokeStart), size(for: event)))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard !points.isEmpty else { return }
        let location = convert(event.locationInWindow, from: nil)
        if let last = points.last, last.location != location {
            // The release reports no pressure: it keeps the last point's width.
            points.append((location, Date().timeIntervalSince(strokeStart), last.size))
        }
        // A click without a drag makes a dot.
        if points.count == 1 {
            points.append((CGPoint(x: points[0].location.x + 0.5, y: points[0].location.y), 0.01, points[0].size))
        }
        var updated = drawing
        updated.strokes.append(Self.stroke(Self.smoothed(points.map(\.location)), times: points.map(\.time),
                                           sizes: points.map(\.size), color: color, width: lineWidth))
        points = []
        drawing = updated
        onChange?(drawing)
    }

    /// One pen stroke through `locations` (this view's space). `sizes` gives each point's width (else `width`).
    static func stroke(_ locations: [CGPoint], times: [TimeInterval]? = nil, sizes: [CGFloat]? = nil,
                       color: NSColor = inkColor, width: CGFloat = width) -> PKStroke {
        let controlPoints = locations.enumerated().map { index, location in
            let size = sizes?[index] ?? width
            return PKStrokePoint(location: location, timeOffset: times?[index] ?? TimeInterval(index) * 0.01,
                                 size: CGSize(width: size, height: size), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(.pen, color: color), path: PKStrokePath(controlPoints: controlPoints, creationDate: .now))
    }

    /// `points` with each inner point moved to the average of itself and its two neighbours (weights 1, 2, 1), which
    /// takes the jitter out of a mouse line. The two ends stay where they were drawn.
    static func smoothed(_ points: [CGPoint]) -> [CGPoint] {
        guard points.count > 2 else { return points }
        var result = points
        for index in 1..<(points.count - 1) {
            let before = points[index - 1], here = points[index], after = points[index + 1]
            result[index] = CGPoint(x: (before.x + 2 * here.x + after.x) / 4, y: (before.y + 2 * here.y + after.y) / 4)
        }
        return result
    }

    // MARK: Drawing on screen

    override func draw(_ dirtyRect: NSRect) {
        // The page (and the signature pad) is white in Light and Dark Mode, so the ink keeps its own colour.
        for stroke in drawing.strokes {
            stroke.ink.color.setStroke()
            Self.strokeSegments(stroke.path.map(\.location), sizes: stroke.path.map(\.size.width))
        }
        if !points.isEmpty {
            color.setStroke()
            Self.strokeSegments(points.map(\.location), sizes: points.map(\.size))
        }
    }

    /// Strokes the line through `locations` one piece at a time, each as wide as its ends, with round ends.
    private static func strokeSegments(_ locations: [CGPoint], sizes: [CGFloat]) {
        guard let first = locations.first else { return }
        func segment(_ from: CGPoint, _ to: CGPoint, width: CGFloat) {
            let path = NSBezierPath()
            path.lineWidth = width
            path.lineCapStyle = .round
            path.move(to: from)
            path.line(to: to)
            path.stroke()
        }
        guard locations.count > 1 else {
            segment(first, first, width: sizes.first ?? width)
            return
        }
        for index in 1..<locations.count {
            segment(locations[index - 1], locations[index], width: (sizes[index - 1] + sizes[index]) / 2)
        }
    }

    // MARK: Rendering

    /// `drawing` (strokes in a y-up space, as this view makes them) as an upright image of `rect` in that space.
    /// PencilKit renders with y pointing down, so the strokes are mirrored first and the image comes out the right
    /// way up.
    static func uprightImage(of drawing: PKDrawing, from rect: CGRect, scale: CGFloat) -> NSImage {
        let mirrored = drawing.transformed(using: CGAffineTransform(scaleX: 1, y: -1))
        let source = CGRect(x: rect.minX, y: -rect.maxY, width: rect.width, height: rect.height)
        var image = NSImage()
        // Light appearance, so black ink stays black in Dark Mode.
        (NSAppearance(named: .aqua) ?? NSAppearance.currentDrawing()).performAsCurrentDrawingAppearance {
            image = mirrored.image(from: source, scale: scale)
        }
        return image
    }
}
