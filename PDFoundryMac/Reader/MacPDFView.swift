import AppKit
import PDFKit
import PencilKit
import SwiftUI

/// The page canvas in SwiftUI: the PDFView with the markup overlay and the ink view on top.
struct MacPDFView: NSViewRepresentable {
    let model: ReaderModel

    func makeNSView(context: Context) -> ReaderCanvasView {
        ReaderCanvasView(model: model)
    }

    func updateNSView(_ canvas: ReaderCanvasView, context: Context) {
        canvas.update()
    }
}

/// The PDF page view with two layers over it, all three the same size, so a point means the same in each:
/// - `overlay` draws the selected mark (box and corner handles), the shape or box being dragged, pending redaction
///   boxes and the item being placed, and takes the mouse when it is about one of those (or a tool needs the page).
///   Everywhere else it lets the click through to the PDFView, which selects text, fills form fields and follows
///   links as usual.
/// - `ink` takes the mouse while Draw is on.
///
/// The model works in the PDFView's coordinates, which on the Mac point up (`isFlipped` is false); so do both layers.
final class ReaderCanvasView: NSView {
    let model: ReaderModel
    let pdfView: PDFView
    let overlay: MarkupOverlayView
    let ink: InkView
    private var clickMonitor: Any?
    private var scrollObserver: NSObjectProtocol?
    /// A Tab out of a form field waiting to be carried out (both the text and the control notification report it).
    private var pendingTab: Task<Void, Never>?
    /// Starts editing a form field: by default a click in its middle, as the user would. Tests replace it.
    var focusField: (PDFAnnotation, PDFPage) -> Void = { _, _ in }
    /// Whether this window may be sent a click now: it is the key window of the active app. Tests replace it.
    var isActiveWindow: () -> Bool = { false }

    init(model: ReaderModel) {
        self.model = model
        pdfView = PDFView()
        overlay = MarkupOverlayView(model: model, pdfView: pdfView)
        ink = InkView()
        super.init(frame: CGRect(x: 0, y: 0, width: 600, height: 800))

        Self.turnOffPageAnalysis(of: pdfView)
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displaysPageBreaks = true
        pdfView.pageShadowsEnabled = true
        pdfView.document = model.document
        for view in [pdfView, overlay, ink] as [NSView] {
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }
        ink.isHidden = true
        ink.onChange = { [weak model] drawing in model?.drawing = drawing }
        model.pdfView = pdfView

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(pageChanged), name: .PDFViewPageChanged, object: pdfView)
        center.addObserver(self, selector: #selector(selectionChanged), name: .PDFViewSelectionChanged, object: pdfView)
        center.addObserver(self, selector: #selector(annotationHit), name: .PDFViewAnnotationHit, object: pdfView)
        center.addObserver(self, selector: #selector(viewportChanged), name: .PDFViewScaleChanged, object: pdfView)
        center.addObserver(self, selector: #selector(viewportChanged), name: .PDFViewDocumentChanged, object: pdfView)
        // A form field's text is final once its editor closes.
        center.addObserver(self, selector: #selector(fieldEditingEnded(_:)), name: NSText.didEndEditingNotification, object: nil)
        center.addObserver(self, selector: #selector(fieldEditingEnded(_:)), name: NSControl.textDidEndEditingNotification, object: nil)
        watchScrolling()
        observeModel()
        focusField = { [weak self] widget, page in self?.click(widget, on: page) }
        isActiveWindow = { [weak self] in (self?.window?.isKeyWindow ?? false) && NSApp.isActive }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Turns off the page analysis PDFKit runs by itself on the Mac (Vision text and form recognition of every page
    /// shown). Each document analyses on its own serial queue, and each waiting page blocks a dispatch thread until
    /// Vision has room; with about 55 or more documents opened at once, the 64 threads GCD allows all wait, the
    /// analysis that holds Vision's slot cannot get the thread it needs, and nothing finishes again. Anything else
    /// that needs a dispatch thread then waits for ever too, such as PencilKit loading its paper texture the first
    /// time Draw is committed (the main thread hung there). PDFoundry reads text only when asked, with Make
    /// Searchable. The switch is not public API, so it is used only when PDFView still answers to it.
    static func turnOffPageAnalysis(of view: PDFView) {
        guard view.responds(to: NSSelectorFromString("setDocumentAnalysisEnabled:")) else { return }
        view.setValue(false, forKey: "documentAnalysisEnabled")
    }

    override var isFlipped: Bool { false }

    /// Brings the layers in line with the model: the document shown, the ink view on while drawing, the overlay redrawn.
    func update() {
        if pdfView.document !== model.document {
            pdfView.document = model.document
            watchScrolling()
        }
        let drawing = model.mode == .drawing
        if ink.isHidden == drawing {
            ink.isHidden = !drawing
            if drawing { window?.makeFirstResponder(ink) }
        }
        ink.show(model.drawing)
        overlay.prepare()
        overlay.needsDisplay = true
        overlay.announceChange()
    }

    /// Redraws whenever something the layers show changes.
    private func observeModel() {
        withObservationTracking { [weak self] in
            guard let model = self?.model else { return }
            _ = model.mode
            _ = model.toolMode
            _ = model.selectedAnnotation
            _ = model.viewportTick
            _ = model.boxDraft
            _ = model.pendingRedactions
            _ = model.placement
            _ = model.drawing
            _ = model.document
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.update()
                self?.observeModel()
            }
        }
    }

    /// The overlay follows the page as it scrolls.
    private func watchScrolling() {
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
        scrollObserver = nil
        guard let clip = pdfView.documentView?.enclosingScrollView?.contentView else { return }
        clip.postsBoundsChangedNotifications = true
        scrollObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.viewportChanged() }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
            self.clickMonitor = nil
        }
        guard window != nil else { return }
        if scrollObserver == nil { watchScrolling() }
        // Clicks the overlay lets through also reach the model. A local monitor sees each click before the window
        // hands it to the PDFView: a click away from the selected mark deselects it, a click on a signature field
        // asks for a signature, and a field change is looked for a moment later (once the PDFView has applied it).
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            self?.clickedThrough(event)
            return event
        }
    }

    private func clickedThrough(_ event: NSEvent) {
        guard event.window === window else { return }
        clickedThrough(atWindowPoint: event.locationInWindow)
    }

    /// A click in this view's window at `windowPoint`: if it is on this canvas and the overlay doesn't take it,
    /// the model hears about it.
    func clickedThrough(atWindowPoint windowPoint: NSPoint) {
        guard !isHidden, ink.isHidden else { return }
        let point = convert(windowPoint, from: nil)
        // The overlay is this view's subview: its hitTest takes a point in this view's space.
        guard bounds.contains(point), overlay.hitTest(point) == nil else { return }
        model.handleTap(at: pdfView.convert(point, from: self))
    }

    @objc private func viewportChanged() {
        model.viewportTick &+= 1
    }

    @objc private func pageChanged() {
        model.syncPage()
    }

    @objc private func selectionChanged() {
        model.hasSelection = !(pdfView.currentSelection?.string ?? "").isEmpty
    }

    @objc private func annotationHit() {
        model.scheduleFieldSync()
    }

    @objc private func fieldEditingEnded(_ notification: Notification) {
        // Only editors inside this page view (the search field has text too).
        guard let editor = notification.object as? NSView, editor.isDescendant(of: pdfView) else { return }
        model.syncFields()
        tabbed(from: editor, movement: notification.userInfo?["NSTextMovement"] as? Int)
    }

    // MARK: Tab between form fields

    /// Tab (or Shift-Tab) out of a form field goes to the next (or previous) text field, by a click on it, but only
    /// when PDFKit has not moved on by itself. For `tabWait` after the Tab, the keyboard must stay with the PDFView
    /// itself: if an editor appears (PDFKit started editing a field, even late) or anything else takes the keyboard
    /// (PDFKit focused a checkbox or list, or the user clicked elsewhere), nothing is clicked. Nor when the window
    /// isn't the key window of the active app, since the click would land in a window the user isn't using.
    private func tabbed(from editor: NSView, movement: Int?) {
        guard pendingTab == nil, movement == NSTextMovement.tab.rawValue || movement == NSTextMovement.backtab.rawValue,
              let document = pdfView.document else { return }
        let centre = pdfView.convert(CGPoint(x: editor.bounds.midX, y: editor.bounds.midY), from: editor)
        guard let page = pdfView.page(for: centre, nearest: false),
              let widget = page.annotation(at: pdfView.convert(centre, to: page)), widget.type == "Widget",
              let next = FormTabbing.next(after: widget, in: document, backwards: movement == NSTextMovement.backtab.rawValue)
        else { return }
        pendingTab = Task { [weak self] in
            defer { self?.pendingTab = nil }
            // Watch the keyboard for a while: PDFKit may move on by itself, sometimes late.
            let checks = 6
            for _ in 0..<checks {
                try? await Task.sleep(for: Self.tabWait / checks)
                guard let self, self.keyboardIsWithPDFView else { return }
            }
            guard let self, self.model.mode == .reading, self.isActiveWindow() else { return }
            self.focusField(next.widget, next.page)
        }
    }

    /// How long a Tab out of a field waits for PDFKit before clicking the next field.
    static let tabWait = Duration.milliseconds(150)

    /// The PDFView has the keyboard (itself, or one of its own views such as the document view PDFKit may leave it
    /// on when an editor closes), and no text editor does: no field is being edited, and nothing outside it took over.
    private var keyboardIsWithPDFView: Bool {
        guard let responder = window?.firstResponder as? NSView, !(responder is NSText) else { return false }
        return responder === pdfView || responder.isDescendant(of: pdfView)
    }

    /// Scrolls `widget` into view and clicks its middle, so PDFKit starts editing it as for a real click.
    private func click(_ widget: PDFAnnotation, on page: PDFPage) {
        guard let window else { return }
        pdfView.go(to: widget.bounds, on: page)
        let rect = pdfView.convert(widget.bounds, from: page)
        let location = pdfView.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                 clickCount: 1, pressure: 1) else { return }
            NSApp.postEvent(event, atStart: false)
        }
    }
}

/// Draws what is selected or being made over the page, and takes the mouse and keyboard for it. See
/// `ReaderCanvasView`. All model geometry is in the PDFView's space; this view has the same frame, but converts
/// anyway, so it stays right if that ever changes.
final class MarkupOverlayView: NSView {
    private let model: ReaderModel
    private unowned let pdfView: PDFView

    /// A corner of a box. y points up, so `top` is the larger y.
    struct Corner: Equatable, CaseIterable {
        let right: Bool
        let top: Bool
        static let allCases = [Corner(right: false, top: true), Corner(right: true, top: true),
                               Corner(right: false, top: false), Corner(right: true, top: false)]

        func point(of rect: CGRect) -> CGPoint {
            CGPoint(x: right ? rect.maxX : rect.minX, y: top ? rect.maxY : rect.minY)
        }
    }

    /// What the mouse is doing, with everything in the PDFView's space.
    private enum Drag {
        case move(start: CGRect, from: CGPoint)
        case resize(Corner, start: CGRect, from: CGPoint)
        case box(from: CGPoint)
        case placeMove(start: CGRect, from: CGPoint)
        case placeResize(start: CGRect, from: CGPoint)
    }

    private var drag: Drag?

    static let handleRadius: CGFloat = 5
    /// How far from a handle or button a click still hits it.
    static let hitRadius: CGFloat = 9

    init(model: ReaderModel, pdfView: PDFView) {
        self.model = model
        self.pdfView = pdfView
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Geometry

    /// A point of this view in the PDFView's space, and back.
    private func toPDF(_ point: CGPoint) -> CGPoint { convert(point, to: pdfView) }
    private func fromPDF(_ rect: CGRect) -> CGRect { convert(rect, from: pdfView) }

    /// The selected mark's box, in this view.
    private var selectionBox: CGRect? {
        model.selectionFrame.map { fromPDF($0) }
    }

    private var showsHandles: Bool {
        guard let selected = model.selectedAnnotation else { return false }
        return selected.isMovable && !selected.isComment
    }

    private func corner(at point: CGPoint) -> Corner? {
        guard showsHandles, let box = selectionBox else { return nil }
        return Corner.allCases.first { corner in
            let spot = corner.point(of: box)
            return hypot(spot.x - point.x, spot.y - point.y) <= Self.hitRadius
        }
    }

    /// The mark under `point` (this view) that the reader can select.
    private func mark(at point: CGPoint) -> PDFAnnotation? {
        let spot = toPDF(point)
        guard let page = pdfView.page(for: spot, nearest: false) else { return nil }
        return Annotations.mark(at: pdfView.convert(spot, to: page), on: page)
    }

    /// The remove button of each pending redaction box: at its top-right corner.
    private var redactionButtons: [(page: Int, position: Int, centre: CGPoint)] {
        model.pendingRedactionFrames.map { box in
            let frame = fromPDF(box.frame)
            return (box.page, box.position, CGPoint(x: frame.maxX, y: frame.maxY))
        }
    }

    /// The handle of the item being placed: its bottom-right corner.
    private var placementHandle: CGPoint? {
        guard let rect = model.placement?.rect, !rect.isEmpty else { return nil }
        let frame = fromPDF(rect)
        return CGPoint(x: frame.maxX, y: frame.minY)
    }

    /// Whether a click at `point` (this view) is the overlay's to handle.
    func takesClick(at point: CGPoint) -> Bool {
        guard model.document != nil, model.canEdit else { return false }
        switch model.mode {
        case .drawing:
            return false
        case .placing, .shaping, .commenting:
            return true
        case .reading:
            if model.toolMode == .redact { return true }
            if corner(at: point) != nil { return true }
            if let box = selectionBox, box.insetBy(dx: -3, dy: -3).contains(point) { return true }
            return mark(at: point) != nil
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let superview else { return nil }
        let local = convert(point, from: superview)
        guard bounds.contains(local), takesClick(at: local) else { return nil }
        return self
    }

    /// Lays out an item waiting to be placed: centred in the visible page area, or beside the last one placed.
    func prepare() {
        guard var placement = model.placement, placement.rect.isEmpty else { return }
        let area = pdfView.bounds
        let width = min(area.width * 0.5, 240)
        let height = width / max(placement.aspect, 0.01)
        var rect = CGRect(x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height)
        if let last = model.lastPlacedRect, rect.intersects(last) {
            if last.minY - 12 - height >= area.minY {
                rect.origin.y = last.minY - 12 - height
            } else if last.maxY + 12 + height <= area.maxY {
                rect.origin.y = last.maxY + 12
            }
        }
        placement.rect = rect
        model.placement = placement
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        let spot = toPDF(point)
        drag = nil
        switch model.mode {
        case .drawing:
            break
        case .placing:
            guard let rect = model.placement?.rect else { break }
            if let handle = placementHandle, hypot(handle.x - point.x, handle.y - point.y) <= Self.hitRadius + 4 {
                drag = .placeResize(start: rect, from: spot)
            } else if rect.contains(spot) {
                drag = .placeMove(start: rect, from: spot)
            }
        case .shaping:
            drag = .box(from: spot)
            model.boxDraft = (spot, spot)
        case .commenting:
            model.handleTap(at: spot)
        case .reading:
            if model.toolMode == .redact {
                if let button = redactionButtons.first(where: { hypot($0.centre.x - point.x, $0.centre.y - point.y) <= Self.hitRadius }) {
                    model.removeRedaction(page: button.page, at: button.position)
                } else {
                    drag = .box(from: spot)
                    model.boxDraft = (spot, spot)
                }
            } else if let corner = corner(at: point), let frame = model.selectionFrame {
                drag = .resize(corner, start: frame, from: spot)
            } else {
                // Inside the selected mark's box keeps it (marks may overlap); elsewhere picks the mark there.
                if !(selectionBox?.insetBy(dx: -3, dy: -3).contains(point) ?? false) {
                    model.select(at: spot)
                }
                guard let selected = model.selectedAnnotation else { break }
                if event.clickCount == 2, selected.isComment {
                    model.commentDraft = ReaderModel.CommentDraft(comment: selected.annotation)
                } else if selected.isMovable, let frame = model.selectionFrame {
                    drag = .move(start: frame, from: spot)
                }
            }
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let spot = toPDF(convert(event.locationInWindow, from: nil))
        switch drag {
        case .move(let start, let from):
            model.dragSelected(toViewRect: start.offsetBy(dx: spot.x - from.x, dy: spot.y - from.y))
        case .resize(let corner, let start, let from):
            let keepsShape = model.selectedAnnotation.map { Annotations.keepsProportion($0.annotation) } ?? false
            model.dragSelected(toViewRect: Self.resized(start, corner: corner,
                                                         by: CGSize(width: spot.x - from.x, height: spot.y - from.y),
                                                         keepsShape: keepsShape))
        case .box(let from):
            model.boxDraft = (from, spot)
        case .placeMove(let start, let from):
            model.placement?.rect = start.offsetBy(dx: spot.x - from.x, dy: spot.y - from.y)
        case .placeResize(let start, _):
            // The top-left corner stays; the width follows the mouse, the height keeps the item's shape.
            guard let aspect = model.placement?.aspect, aspect > 0 else { break }
            let width = max(30, spot.x - start.minX)
            let height = width / aspect
            model.placement?.rect = CGRect(x: start.minX, y: start.maxY - height, width: width, height: height)
        case nil:
            break
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let spot = toPDF(convert(event.locationInWindow, from: nil))
        switch drag {
        case .move, .resize:
            model.finishDrag()
        case .box(let from):
            model.finishBox(from: from, to: spot)
        case .placeMove, .placeResize, nil:
            break
        }
        drag = nil
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        // The page scrolls under the overlay as usual.
        pdfView.scrollWheel(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        guard model.mode == .reading, model.canEdit else { return nil }
        if !(selectionBox?.contains(point) ?? false) { model.select(at: toPDF(point)) }
        guard let selected = model.selectedAnnotation else { return nil }
        let menu = NSMenu()
        // Weak: a menu can outlive the window (AppKit keeps the last one), and must not keep the document alive.
        if selected.isComment {
            let comment = selected.annotation
            menu.addItem(MenuAction.item("Open Comment") { [weak model, weak comment] in
                guard let model, let comment else { return }
                model.commentDraft = ReaderModel.CommentDraft(comment: comment)
            })
        }
        menu.addItem(MenuAction.item("Delete \(selected.title)") { [weak model] in model?.deleteSelectedAnnotation() })
        return menu
    }

    /// `rect` with `corner` dragged by `delta`; the opposite corner stays put. Stamps and text keep their shape.
    static func resized(_ rect: CGRect, corner: Corner, by delta: CGSize, keepsShape: Bool) -> CGRect {
        let minimum: CGFloat = 14
        var left = rect.minX, right = rect.maxX, bottom = rect.minY, top = rect.maxY
        if corner.right { right += delta.width } else { left += delta.width }
        if corner.top { top += delta.height } else { bottom += delta.height }
        var width = max(minimum, right - left), height = max(minimum, top - bottom)
        if keepsShape, rect.width > 0, rect.height > 0 {
            let scale = max(width / rect.width, height / rect.height, minimum / min(rect.width, rect.height))
            width = rect.width * scale
            height = rect.height * scale
        }
        let x = corner.right ? rect.minX : rect.maxX - width
        let y = corner.top ? rect.minY : rect.maxY - height
        return CGRect(x: x, y: y, width: width, height: height)
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let shift = event.modifierFlags.contains(.shift)
        let step: CGFloat = shift ? 10 : 1
        switch event.keyCode {
        case 51, 117: // Delete, Forward Delete
            guard model.selectedAnnotation != nil, model.canEdit else { return super.keyDown(with: event) }
            model.deleteSelectedAnnotation()
        case 123, 124, 125, 126: // ← → ↓ ↑
            guard model.selectionIsMovable, model.canEdit else { return super.keyDown(with: event) }
            let direction: CGVector = switch event.keyCode {
            case 123: CGVector(dx: -1, dy: 0)
            case 124: CGVector(dx: 1, dy: 0)
            case 125: CGVector(dx: 0, dy: -1)
            default: CGVector(dx: 0, dy: 1)
            }
            model.nudge(dx: direction.dx * step, dy: direction.dy * step)
        case 53: // Escape
            if model.mode != .reading {
                model.cancelMode()
            } else if model.selectedAnnotation != nil {
                model.selectedAnnotation = nil
            } else {
                super.keyDown(with: event)
            }
        case 36, 76: // Return, Enter
            guard model.mode == .placing else { return super.keyDown(with: event) }
            model.commitPlacement()
        default:
            super.keyDown(with: event)
        }
        needsDisplay = true
    }

    // MARK: Accessibility

    /// What VoiceOver says about the overlay, as the iPhone app does: the item being placed, the selected mark by
    /// its kind, or the redaction boxes waiting to be applied. Nil when the overlay shows nothing of its own.
    static func accessibilityText(for model: ReaderModel) -> String? {
        if model.mode == .placing, model.placement != nil {
            return "Item to place"
        }
        if let selected = model.selectedAnnotation {
            return "Selected \(selected.title)"
        }
        if model.toolMode == .redact, model.pendingRedactionCount > 0 {
            let count = model.pendingRedactionCount
            return count == 1 ? "1 redaction box" : "\(count) redaction boxes"
        }
        return nil
    }

    /// How to use what the overlay shows, from the keyboard too.
    static func accessibilityHint(for model: ReaderModel) -> String? {
        if model.mode == .placing, model.placement != nil {
            return "Drag to move. Press Return to place it, or Escape to cancel."
        }
        if let selected = model.selectedAnnotation {
            return selected.isMovable ? "Drag or use the arrow keys to move. Press Delete to remove it."
                                      : "Press Delete to remove it."
        }
        if model.toolMode == .redact, model.pendingRedactionCount > 0 {
            return "Boxes are blacked out only when you apply them."
        }
        return nil
    }

    override func isAccessibilityElement() -> Bool { Self.accessibilityText(for: model) != nil }
    override func accessibilityRole() -> NSAccessibility.Role? { .layoutItem }
    override func accessibilityLabel() -> String? { Self.accessibilityText(for: model) }
    override func accessibilityHelp() -> String? { Self.accessibilityHint(for: model) }

    /// The frame VoiceOver outlines: the selected mark or the item being placed, else the whole view.
    override func accessibilityFrame() -> NSRect {
        let box: CGRect? = if model.mode == .placing, let rect = model.placement?.rect, !rect.isEmpty {
            fromPDF(rect)
        } else {
            selectionBox
        }
        guard let box, let window else { return super.accessibilityFrame() }
        return window.convertToScreen(convert(box, to: nil))
    }

    override func accessibilityPerformDelete() -> Bool {
        guard model.mode == .reading, model.selectedAnnotation != nil, model.canEdit else { return false }
        model.deleteSelectedAnnotation()
        needsDisplay = true
        return true
    }

    override func accessibilityPerformPress() -> Bool {
        guard model.mode == .placing, model.placement != nil else { return false }
        model.commitPlacement()
        return true
    }

    /// The last thing announced, so each change is said once.
    private var lastAnnounced: String?

    /// Tells VoiceOver when what the overlay shows changes (a mark selected, an item to place).
    func announceChange() {
        let text = Self.accessibilityText(for: model)
        guard text != lastAnnounced else { return }
        lastAnnounced = text
        NSAccessibility.post(element: self, notification: .layoutChanged)
        guard let text else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        drawRedactions()
        drawDraft()
        drawSelection()
        drawPlacement()
    }

    private func drawRedactions() {
        guard model.toolMode == .redact || model.pendingRedactionCount > 0 else { return }
        for box in model.pendingRedactionFrames {
            let frame = fromPDF(box.frame)
            NSColor.systemRed.withAlphaComponent(0.12).setFill()
            frame.fill()
            NSColor.systemRed.setStroke()
            let outline = NSBezierPath(rect: frame.insetBy(dx: 1, dy: 1))
            outline.lineWidth = 2
            outline.stroke()
        }
        guard model.toolMode == .redact else { return }
        for button in redactionButtons {
            let circle = CGRect(x: button.centre.x - 8, y: button.centre.y - 8, width: 16, height: 16)
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: circle).fill()
            NSColor.white.setStroke()
            let cross = NSBezierPath()
            cross.lineWidth = 1.8
            cross.lineCapStyle = .round
            cross.move(to: CGPoint(x: circle.midX - 3.5, y: circle.midY - 3.5))
            cross.line(to: CGPoint(x: circle.midX + 3.5, y: circle.midY + 3.5))
            cross.move(to: CGPoint(x: circle.midX - 3.5, y: circle.midY + 3.5))
            cross.line(to: CGPoint(x: circle.midX + 3.5, y: circle.midY - 3.5))
            cross.stroke()
        }
    }

    private func drawDraft() {
        guard let draft = model.boxDraft else { return }
        let from = convert(draft.from, from: pdfView), to = convert(draft.to, from: pdfView)
        let rect = CGRect(x: min(from.x, to.x), y: min(from.y, to.y), width: abs(to.x - from.x), height: abs(to.y - from.y))
        if model.mode == .shaping {
            model.shapeColor.setStroke()
            let path: NSBezierPath
            switch model.shapeKind {
            case .rectangle: path = NSBezierPath(rect: rect)
            case .ellipse: path = NSBezierPath(ovalIn: rect)
            case .line, .arrow:
                path = NSBezierPath()
                path.move(to: from)
                path.line(to: to)
                path.lineCapStyle = .round
            }
            path.lineWidth = 2
            path.stroke()
        } else {
            NSColor.systemRed.withAlphaComponent(0.12).setFill()
            rect.fill()
            NSColor.systemRed.setStroke()
            let outline = NSBezierPath(rect: rect)
            outline.lineWidth = 2
            outline.setLineDash([5, 3], count: 2, phase: 0)
            outline.stroke()
        }
    }

    private func drawSelection() {
        guard let box = selectionBox?.insetBy(dx: -3, dy: -3) else { return }
        NSColor.controlAccentColor.withAlphaComponent(0.06).setFill()
        box.fill()
        NSColor.controlAccentColor.setStroke()
        let outline = NSBezierPath(rect: box)
        outline.lineWidth = 1.5
        outline.stroke()
        guard showsHandles, let frame = selectionBox else { return }
        for corner in Corner.allCases {
            let spot = corner.point(of: frame)
            let circle = CGRect(x: spot.x - Self.handleRadius, y: spot.y - Self.handleRadius,
                                width: Self.handleRadius * 2, height: Self.handleRadius * 2)
            NSColor.white.setFill()
            NSBezierPath(ovalIn: circle).fill()
            let ring = NSBezierPath(ovalIn: circle)
            ring.lineWidth = 1.5
            ring.stroke()
        }
    }

    private func drawPlacement() {
        guard model.mode == .placing, let placement = model.placement, !placement.rect.isEmpty else { return }
        NSColor.black.withAlphaComponent(0.06).setFill()
        bounds.fill()
        let frame = fromPDF(placement.rect)
        switch placement.content {
        case .image(let image):
            image.draw(in: frame)
        case .text(let text):
            let font = NSFont(name: "Helvetica", size: max(6, frame.height * 0.62)) ?? .systemFont(ofSize: max(6, frame.height * 0.62))
            let size = (text as NSString).size(withAttributes: [.font: font])
            (text as NSString).draw(at: CGPoint(x: frame.minX + 3, y: frame.midY - size.height / 2),
                                    withAttributes: [.font: font, .foregroundColor: NSColor.black])
        }
        NSColor.controlAccentColor.setStroke()
        let outline = NSBezierPath(roundedRect: frame, xRadius: 4, yRadius: 4)
        outline.lineWidth = 1.5
        outline.setLineDash([6, 4], count: 2, phase: 0)
        outline.stroke()
        if let handle = placementHandle {
            NSColor.controlAccentColor.setFill()
            NSBezierPath(ovalIn: CGRect(x: handle.x - 7, y: handle.y - 7, width: 14, height: 14)).fill()
        }
    }
}

/// Runs a closure for a menu item. The item keeps its runner alive (`representedObject`; `target` is weak); the
/// runner holds nothing but the closure, so there is no cycle.
final class MenuAction: NSObject {
    private let action: () -> Void

    private init(_ action: @escaping () -> Void) {
        self.action = action
    }

    /// A menu item titled `title` that runs `action`. Capture what the action needs weakly.
    static func item(_ title: String, action: @escaping () -> Void) -> NSMenuItem {
        let runner = MenuAction(action)
        let item = NSMenuItem(title: title, action: #selector(run), keyEquivalent: "")
        item.target = runner
        item.representedObject = runner
        return item
    }

    @objc private func run() { action() }
}

// MARK: - Mac editing actions on the model

extension ReaderModel {
    /// Moves the selected mark by `dx`, `dy` page points in the direction they point on the screen (y up), as one
    /// Undo step: the arrow keys (1 pt, with Shift 10 pt). On a rotated page the move follows the screen, not the
    /// page's own axes. The mark stays on the page.
    func nudge(dx: CGFloat, dy: CGFloat) {
        guard let selected = selectedAnnotation, selected.isMovable, dx != 0 || dy != 0 else { return }
        var delta = CGVector(dx: dx, dy: dy)
        if let pdfView {
            let origin = pdfView.convert(CGPoint.zero, to: selected.page)
            let moved = pdfView.convert(CGPoint(x: dx, y: dy), to: selected.page)
            let vector = CGVector(dx: moved.x - origin.x, dy: moved.y - origin.y)
            let length = hypot(vector.dx, vector.dy), wanted = hypot(dx, dy)
            if length > 0 {
                // Rounded, so ten nudges of 1 pt make exactly 10 pt.
                func tidy(_ value: CGFloat) -> CGFloat { (value * 1000).rounded() / 1000 }
                delta = CGVector(dx: tidy(vector.dx / length * wanted), dy: tidy(vector.dy / length * wanted))
            }
        }
        let bounds = selected.annotation.bounds.offsetBy(dx: delta.dx, dy: delta.dy)
        moveSelected(to: Self.kept(bounds, inside: selected.page.bounds(for: .cropBox)))
    }
}
