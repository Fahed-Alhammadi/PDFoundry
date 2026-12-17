import AppKit
import PencilKit

/// Draws with the mouse or trackpad: each press, drag and release becomes one `PKStroke` of black pen ink.
///
/// The strokes are kept in this view's own coordinates, which point up (AppKit's default, not flipped). Laid over a
/// PDFView with the same frame, that is the PDFView's space, so `ReaderModel.commitDrawing` can convert the
/// drawing's bounds to the page straight away. PencilKit itself treats y as pointing down when it renders a drawing,
/// so anything that renders these strokes into an image must flip them first (see `uprightImage(of:from:scale:)`).
/// The reader uses it for Draw; the signature pad builds on it.
final class InkView: NSView {
    /// The strokes drawn so far.
    private(set) var drawing = PKDrawing() {
        didSet { needsDisplay = true }
    }

    /// Called after each finished stroke and after `clear()`.
    var onChange: ((PKDrawing) -> Void)?

    /// The pen: black, the width iOS's Draw uses.
    static let inkColor = NSColor.black
    static let width: CGFloat = 3

    /// The stroke being drawn now.
    private var points: [(location: CGPoint, time: TimeInterval)] = []
    private var strokeStart = Date()

    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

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

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        strokeStart = Date()
        points = [(convert(event.locationInWindow, from: nil), 0)]
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard !points.isEmpty else { return }
        let location = convert(event.locationInWindow, from: nil)
        guard let last = points.last, hypot(location.x - last.location.x, location.y - last.location.y) >= 0.5 else { return }
        points.append((location, Date().timeIntervalSince(strokeStart)))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard !points.isEmpty else { return }
        let location = convert(event.locationInWindow, from: nil)
        if let last = points.last, last.location != location {
            points.append((location, Date().timeIntervalSince(strokeStart)))
        }
        // A click without a drag makes a dot.
        if points.count == 1 {
            points.append((CGPoint(x: points[0].location.x + 0.5, y: points[0].location.y), 0.01))
        }
        var updated = drawing
        updated.strokes.append(Self.stroke(points.map(\.location), times: points.map(\.time)))
        points = []
        drawing = updated
        onChange?(drawing)
    }

    /// One pen stroke through `locations` (this view's space).
    static func stroke(_ locations: [CGPoint], times: [TimeInterval]? = nil) -> PKStroke {
        let controlPoints = locations.enumerated().map { index, location in
            PKStrokePoint(location: location, timeOffset: times?[index] ?? TimeInterval(index) * 0.01,
                          size: CGSize(width: width, height: width), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(.pen, color: inkColor), path: PKStrokePath(controlPoints: controlPoints, creationDate: .now))
    }

    // MARK: Drawing on screen

    override func draw(_ dirtyRect: NSRect) {
        // The page is white in Light and Dark Mode, so the ink stays black.
        Self.inkColor.setStroke()
        for stroke in drawing.strokes {
            path(through: stroke.path.map(\.location)).stroke()
        }
        if !points.isEmpty {
            path(through: points.map(\.location)).stroke()
        }
    }

    private func path(through locations: [CGPoint]) -> NSBezierPath {
        let path = NSBezierPath()
        path.lineWidth = Self.width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        guard let first = locations.first else { return path }
        path.move(to: first)
        for location in locations.dropFirst() { path.line(to: location) }
        if locations.count == 1 { path.line(to: first) }
        return path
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
