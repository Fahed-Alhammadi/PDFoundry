import PDFKit
import PencilKit
import SwiftUI

/// The page view. It keeps the pages clear of the bars, shows a link's page only while links react, and opens the document on
/// the page last read.
final class ReaderPDFView: PDFView {
    var followsLinks: () -> Bool = { true }
    /// A link was followed.
    var onJump: (() -> Void)?
    /// Shows the page the document opens on, once the view has a size.
    var start: (() -> Void)?
    /// The height of the tool bar over the bottom of the pages.
    var barHeight: CGFloat = 0 {
        didSet { if barHeight != oldValue { layOutInsets() } }
    }

    /// The part of the view no bar covers.
    var clearArea: CGRect {
        bounds.inset(by: UIEdgeInsets(top: safeAreaInsets.top, left: 0, bottom: safeAreaInsets.bottom + barHeight, right: 0))
    }

    /// Lets the first page come down from under the navigation bar and the last one up from under the tool bar. The scroll
    /// view's own way counts the bars only when the pages are higher than the whole screen, so the top of a document a little
    /// shorter than that stayed under the navigation bar. PDFKit puts pages that fit in the middle of what the insets leave.
    func layOutInsets() {
        guard let scroll = PDFKitView.Coordinator.scrollView(in: self), !bounds.isEmpty else { return }
        scroll.contentInsetAdjustmentBehavior = .never
        let sides = scroll.contentSize.width > bounds.width + 1 ? safeAreaInsets : .zero
        let top = safeAreaInsets.top
        // Sideways, PDFKit makes a page as high as the insets leave and puts it in the middle of the whole view, so equal
        // insets keep it clear of the navigation bar.
        let bottom = displayDirection == .vertical ? safeAreaInsets.bottom + barHeight : max(top, safeAreaInsets.bottom)
        let insets = UIEdgeInsets(top: top, left: sides.left, bottom: bottom, right: sides.right)
        let old = scroll.contentInset
        guard insets != old else { return }
        let isAtTop = abs(scroll.contentOffset.y + old.top) < 1
        scroll.contentInset = insets
        if isAtTop, !scroll.isTracking, !scroll.isZooming { scroll.contentOffset.y = -insets.top }
    }

    /// PDFKit brings the top of the page to the top of the view, under the navigation bar.
    override func go(to page: PDFPage) {
        super.go(to: page)
        moveDown(convert(page.bounds(for: .cropBox), from: page).minY)
    }

    /// Scrolls so that what is at `y` in the view is just below the navigation bar, as far as the pages go.
    private func moveDown(_ y: CGFloat) {
        guard let scroll = PDFKitView.Coordinator.scrollView(in: self) else { return }
        let first = -scroll.contentInset.top
        let last = max(first, scroll.contentSize.height + scroll.contentInset.bottom - bounds.height)
        scroll.contentOffset.y = min(max(scroll.contentOffset.y + y - clearArea.minY, first), last)
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        layOutInsets()
    }

    override func go(to destination: PDFDestination) {
        guard followsLinks() else { return }
        super.go(to: destination)
        onJump?()
        if let page = destination.page { moveDown(convert(destination.point, from: page).y) }
    }

    /// The most pixels the picture of one mark may have (about 64 MB in memory).
    static let maximumMarkPixels: CGFloat = 16_000_000

    /// PDFKit shows some marks (typed text, stamps, signatures) in layers of their own over the page, drawn with one pixel for
    /// each point of the page, so they looked coarse beside the page's own text. They get as many pixels as the screen has;
    /// far from what is seen, only as many as the whole page in view needs, so a page full of marks stays small in memory.
    func sharpenMarks() {
        guard let documentView, let scroll = PDFKitView.Coordinator.scrollView(in: self), !scroll.isZooming, !scroll.isZoomBouncing else { return }
        let scale = scaleFactor * traitCollection.displayScale
        guard scale > 0, scale.isFinite else { return }
        let far = min(scale, scaleFactorForSizeToFit * traitCollection.displayScale)
        let near = bounds.insetBy(dx: -bounds.width / 2, dy: -bounds.height / 2)
        var changed = false
        func sharpen(_ layer: CALayer) {
            for part in layer.sublayers ?? [] { sharpen(part) }
            // Only the marks' layers are enlarged without smoothing.
            guard layer.magnificationFilter == .nearest, !layer.bounds.isEmpty else { return }
            let isNear = near.intersects(layer.convert(layer.bounds, to: self.layer))
            let wanted = min(isNear || far <= 0 ? scale : far, (Self.maximumMarkPixels / (layer.bounds.width * layer.bounds.height)).squareRoot())
            guard abs(layer.contentsScale - wanted) > 0.001 else { return }
            layer.contentsScale = wanted
            layer.setNeedsDisplay()
            changed = true
        }
        sharpen(documentView.layer)
        // The screen was already updated in this turn, and without another turn the marks stay coarse until the next touch.
        if changed { CFRunLoopWakeUp(CFRunLoopGetMain()) }
    }

    private var beforeRest: CFRunLoopObserver?

    /// PDFKit makes the marks' layers whenever it needs them and doesn't tell, so they are looked at before the app comes to
    /// rest, after the screen was updated.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if let beforeRest { CFRunLoopObserverInvalidate(beforeRest) }
        beforeRest = nil
        guard window != nil else { return }
        // Core Animation updates the screen at 2,000,000.
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 2_000_001) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.sharpenMarks() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        beforeRest = observer
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layOutInsets()
        guard let start, !bounds.isEmpty, document != nil else { return }
        self.start = nil
        // After this layout pass, when the pages have their places.
        DispatchQueue.main.async { start() }
    }
}

/// The PDF page view. Reports page changes, selection changes and taps on annotations to the model.
struct PDFKitView: UIViewRepresentable {
    let model: ReaderModel
    let horizontal: Bool
    /// The height of the bar over the bottom of the pages.
    var barHeight: CGFloat = 0

    func makeUIView(context: Context) -> ReaderPDFView {
        let view = ReaderPDFView()
        let index = model.startIndex ?? model.pageIndex
        view.start = { [weak model] in model?.open(atPage: index) }
        view.followsLinks = { [weak model] in model?.followsLinks ?? true }
        view.onJump = { [weak model] in model?.leaveChosenPage() }
        view.delegate = context.coordinator
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        view.pageShadowsEnabled = true
        view.backgroundColor = .secondarySystemBackground
        view.isFindInteractionEnabled = true
        view.document = model.document
        model.pdfView = view

        let center = NotificationCenter.default
        center.addObserver(context.coordinator, selector: #selector(Coordinator.pageChanged), name: .PDFViewPageChanged, object: view)
        center.addObserver(context.coordinator, selector: #selector(Coordinator.selectionChanged), name: .PDFViewSelectionChanged, object: view)

        // A form field's text is final once its editor closes.
        center.addObserver(context.coordinator, selector: #selector(Coordinator.fieldEditingEnded), name: UITextField.textDidEndEditingNotification, object: nil)
        center.addObserver(context.coordinator, selector: #selector(Coordinator.fieldEditingEnded), name: UITextView.textDidEndEditingNotification, object: nil)
        center.addObserver(context.coordinator, selector: #selector(Coordinator.annotationHit), name: .PDFViewAnnotationHit, object: view)

        center.addObserver(context.coordinator, selector: #selector(Coordinator.viewportChanged), name: .PDFViewScaleChanged, object: view)

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.delegate = context.coordinator
        view.addGestureRecognizer(tap)

        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.dragged(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        view.addGestureRecognizer(pan)
        context.coordinator.boxPan = pan

        context.coordinator.watchScrolling(of: view)
        return view
    }

    func updateUIView(_ view: ReaderPDFView, context: Context) {
        if view.document !== model.document {
            view.document = model.document
        }
        context.coordinator.setDragsBoxes(model.dragsBoxes, in: view)
        let toolOn = model.mode != .reading || model.toolMode == .redact || model.pendingRedactionCount > 0
        // After this update, when the view is in the navigation controller's hierarchy.
        DispatchQueue.main.async { [coordinator = context.coordinator] in
            coordinator.setSwipeBack(enabled: !toolOn, from: view)
        }
        let direction: PDFDisplayDirection = horizontal ? .horizontal : .vertical
        if view.displayDirection != direction {
            view.displayDirection = direction
            view.autoScales = true
        }
        view.barHeight = barHeight
        view.layOutInsets()
    }

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    static func dismantleUIView(_ view: ReaderPDFView, coordinator: Coordinator) {
        coordinator.setSwipeBack(enabled: true, from: view)
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate, PDFViewDelegate {
        private let model: ReaderModel
        private var scrollObservation: NSKeyValueObservation?

        init(model: ReaderModel) {
            self.model = model
        }

        /// Overlays drawn over the page (a selected mark, redaction boxes) follow the page as it scrolls.
        func watchScrolling(of view: PDFView) {
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view, let scroll = Self.scrollView(in: view) else { return }
                scrollObservation = scroll.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.viewportChanged() }
                }
            }
        }

        func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
            model.tapped(link: url)
        }

        static func scrollView(in view: UIView) -> UIScrollView? {
            for subview in view.subviews {
                if let scroll = subview as? UIScrollView { return scroll }
                if let found = scrollView(in: subview) { return found }
            }
            return nil
        }

        @objc func viewportChanged() {
            model.viewportTick &+= 1
            guard let view = model.pdfView as? ReaderPDFView else { return }
            view.layOutInsets()
            model.syncPage(scrolled: Self.scrollView(in: view)?.isDragging ?? false)
        }

        weak var boxPan: UIPanGestureRecognizer?
        private var dragStart: CGPoint?

        /// While shapes or redaction boxes are drawn, one finger draws and the page scrolls with two.
        func setDragsBoxes(_ on: Bool, in view: PDFView) {
            boxPan?.isEnabled = on
            Self.scrollView(in: view)?.panGestureRecognizer.minimumNumberOfTouches = on ? 2 : 1
        }

        @objc func dragged(_ recognizer: UIPanGestureRecognizer) {
            guard let view = recognizer.view else { return }
            let point = recognizer.location(in: view)
            if model.mode == .marking {
                mark(recognizer.state, at: point)
                return
            }
            switch recognizer.state {
            case .began:
                // The pan is recognised only after the finger has moved: start where it went down.
                let start = touchDown ?? point
                dragStart = start
                model.boxDraft = (start, point)
            case .changed:
                if let dragStart { model.boxDraft = (dragStart, point) }
            case .ended:
                if let dragStart { model.finishBox(from: dragStart, to: point) }
                dragStart = nil
            default:
                dragStart = nil
                model.boxDraft = nil
            }
        }

        /// The markup tool selects the text it is dragged over, and marks it when the finger is lifted.
        private func mark(_ state: UIGestureRecognizer.State, at point: CGPoint) {
            switch state {
            case .began:
                dragStart = touchDown ?? point
            case .changed:
                if let dragStart { model.dragMarker(from: dragStart, to: point) }
            case .ended:
                if let dragStart { model.finishMarker(from: dragStart, to: point) }
                dragStart = nil
            default:
                dragStart = nil
                model.pdfView?.clearSelection()
            }
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            recognizer === boxPan ? model.dragsBoxes : true
        }

        /// Where the finger went down, before the pan was recognised.
        private var touchDown: CGPoint?

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if recognizer === boxPan { touchDown = touch.location(in: recognizer.view) }
            return true
        }

        /// The navigation controller's swipe-back gestures (edge and, since iOS 26, anywhere on the content) are off
        /// while a tool draws or places on the page, so a sideways drag never leaves the reader.
        func setSwipeBack(enabled: Bool, from view: UIView) {
            var responder: UIResponder? = view
            while let current = responder, !(current is UIViewController) { responder = current.next }
            guard let navigation = (responder as? UIViewController)?.navigationController else { return }
            navigation.interactivePopGestureRecognizer?.isEnabled = enabled
            navigation.interactiveContentPopGestureRecognizer?.isEnabled = enabled
        }

        @objc func pageChanged() {
            model.syncPage()
        }

        @objc func fieldEditingEnded(_ notification: Notification) {
            // Only editors inside this page view (the find bar and alerts have text fields too).
            guard let editor = notification.object as? UIView, let view = model.pdfView, editor.isDescendant(of: view) else { return }
            model.syncFields()
        }

        @objc func annotationHit() {
            model.scheduleFieldSync()
        }

        @objc func selectionChanged() {
            model.hasSelection = !(model.pdfView?.currentSelection?.string ?? "").isEmpty
        }

        @objc func tapped(_ recognizer: UITapGestureRecognizer) {
            guard let view = recognizer.view else { return }
            model.handleTap(at: recognizer.location(in: view))
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }
    }
}

/// A transparent PencilKit canvas laid over the page while drawing. One finger (or the Pencil) draws; two fingers scroll
/// and zoom, and the page underneath follows.
struct DrawingCanvas: UIViewRepresentable {
    let model: ReaderModel

    func makeUIView(context: Context) -> StrokeCanvas {
        let canvas = StrokeCanvas()
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.drawingPolicy = .anyInput
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.showsVerticalScrollIndicator = false
        canvas.showsHorizontalScrollIndicator = false
        // Keep ink colours true on the white page in Dark Mode.
        canvas.overrideUserInterfaceStyle = .light
        canvas.tool = PKInkingTool(.pen, color: .black, width: 3)
        canvas.delegate = context.coordinator
        canvas.onNewSize = { [weak coordinator = context.coordinator] in coordinator?.sizeChanged(of: $0) }
        model.strokeUndo = canvas.strokes

        let picker = context.coordinator.toolPicker
        picker.addObserver(canvas)
        picker.setVisible(true, forFirstResponder: canvas)
        DispatchQueue.main.async { canvas.becomeFirstResponder() }
        return canvas
    }

    func updateUIView(_ canvas: StrokeCanvas, context: Context) {}

    static func dismantleUIView(_ canvas: StrokeCanvas, coordinator: Coordinator) {
        coordinator.toolPicker.setVisible(false, forFirstResponder: canvas)
        coordinator.toolPicker.removeObserver(canvas)
        canvas.resignFirstResponder()
    }

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    /// A canvas with its own Undo history, which ends with it.
    final class StrokeCanvas: PKCanvasView {
        let strokes = UndoManager()
        /// Told after the first layout, and after each one that changed the size (the phone was turned, a window resized).
        var onNewSize: ((StrokeCanvas) -> Void)?
        private var size = CGSize.zero

        override var undoManager: UndoManager? { strokes }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard !bounds.isEmpty, bounds.size != size else { return }
            size = bounds.size
            onNewSize?(self)
        }
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        let toolPicker = PKToolPicker()
        private let model: ReaderModel

        /// How the page view was when drawing began. The strokes are kept in the canvas's own space, which is the page
        /// view's content at that moment, so they stay on the page however it is scrolled or zoomed.
        private struct Start {
            let scale: CGFloat
            let page: PDFPage
            /// A point of the page, and where it is in the canvas's space.
            let pagePoint: CGPoint
            let canvasPoint: CGPoint
        }

        private var start: Start?
        private var isFollowing = false
        /// Set once the size has changed: from then on the page view may fit the page to its width again.
        private weak var canvas: StrokeCanvas?

        init(model: ReaderModel) {
            self.model = model
        }

        func sizeChanged(of canvas: StrokeCanvas) {
            guard start != nil else {
                attach(canvas)
                NotificationCenter.default.addObserver(self, selector: #selector(pageViewScaled), name: .PDFViewScaleChanged, object: model.pdfView)
                return
            }
            self.canvas = canvas
            // After this layout pass, when the page view has its new size too.
            DispatchQueue.main.async { [self] in align(canvas) }
        }

        /// The page view fits the page to its new width in a layout pass of its own.
        @objc private func pageViewScaled() {
            guard !isFollowing, let canvas else { return }
            // Not under the fingers: `settle` follows when they are lifted.
            DispatchQueue.main.async { [self] in if !canvas.isTracking, !canvas.isZooming { align(canvas) } }
        }

        /// The strokes go where the page view, laid out anew, has the page. `start` stays: it says where the page is among the
        /// strokes, which nothing changes.
        private func align(_ canvas: UIScrollView) {
            guard !isFollowing, let start, let view = model.pdfView, let scroll = PDFKitView.Coordinator.scrollView(in: view) else { return }
            isFollowing = true
            defer { isFollowing = false }
            view.layoutIfNeeded()
            let zoom = view.scaleFactor / start.scale
            canvas.minimumZoomScale = min(1, zoom, view.scaleFactorForSizeToFit / start.scale)
            canvas.maximumZoomScale = max(1, zoom, view.maxScaleFactor / start.scale)
            canvas.zoomScale = zoom
            canvas.contentSize = scroll.contentSize
            let now = view.convert(start.pagePoint, from: start.page)
            let offset = CGPoint(x: start.canvasPoint.x * zoom - now.x, y: start.canvasPoint.y * zoom - now.y)
            // The margins beside the pages have changed, so the canvas scrolls from and to other places than the page view.
            let shift = CGPoint(x: offset.x - scroll.contentOffset.x, y: offset.y - scroll.contentOffset.y)
            let inset = scroll.adjustedContentInset
            canvas.contentInset = UIEdgeInsets(top: inset.top - shift.y, left: inset.left - shift.x, bottom: inset.bottom + shift.y, right: inset.right + shift.x)
            canvas.contentOffset = offset
            updateTransform(canvas)
        }

        private func attach(_ canvas: StrokeCanvas) {
            guard let view = model.pdfView, let scroll = PDFKitView.Coordinator.scrollView(in: view), let page = view.currentPage else { return }
            let point = page.bounds(for: .cropBox).origin
            let shown = view.convert(point, from: page)
            start = Start(scale: view.scaleFactor, page: page, pagePoint: point,
                          canvasPoint: CGPoint(x: shown.x + scroll.contentOffset.x, y: shown.y + scroll.contentOffset.y))
            isFollowing = true
            canvas.contentSize = scroll.contentSize
            canvas.contentInset = scroll.adjustedContentInset
            canvas.minimumZoomScale = min(1, view.scaleFactorForSizeToFit / view.scaleFactor)
            canvas.maximumZoomScale = max(1, view.maxScaleFactor / view.scaleFactor)
            canvas.contentOffset = scroll.contentOffset
            isFollowing = false
            updateTransform(canvas)
        }

        /// The page view shows the page where the canvas has it.
        private func follow(_ canvas: UIScrollView) {
            guard !isFollowing, let start, let view = model.pdfView, let scroll = PDFKitView.Coordinator.scrollView(in: view) else { return }
            isFollowing = true
            defer { isFollowing = false }
            let scale = start.scale * canvas.zoomScale
            if abs(view.scaleFactor / scale - 1) > 0.0005 {
                view.scaleFactor = scale
                view.layoutIfNeeded()
            }
            let wanted = place(in: canvas, of: start), now = view.convert(start.pagePoint, from: start.page)
            if abs(wanted.x - now.x) > 0.1 || abs(wanted.y - now.y) > 0.1 {
                scroll.contentOffset = CGPoint(x: scroll.contentOffset.x + now.x - wanted.x, y: scroll.contentOffset.y + now.y - wanted.y)
            }
            updateTransform(canvas)
        }

        /// At rest the page view has the last word (it centres a page smaller than the screen): the strokes go with it.
        private func settle(_ canvas: UIScrollView) {
            DispatchQueue.main.async { [self] in
                guard let start, let view = model.pdfView, !canvas.isTracking, !canvas.isZooming else { return }
                view.layoutIfNeeded()
                let drawn = place(in: canvas, of: start), now = view.convert(start.pagePoint, from: start.page)
                isFollowing = true
                canvas.contentOffset = CGPoint(x: canvas.contentOffset.x + drawn.x - now.x, y: canvas.contentOffset.y + drawn.y - now.y)
                isFollowing = false
                updateTransform(canvas)
            }
        }

        private func place(in canvas: UIScrollView, of start: Start) -> CGPoint {
            CGPoint(x: start.canvasPoint.x * canvas.zoomScale - canvas.contentOffset.x, y: start.canvasPoint.y * canvas.zoomScale - canvas.contentOffset.y)
        }

        private func updateTransform(_ canvas: UIScrollView) {
            model.drawingTransform = CGAffineTransform(a: canvas.zoomScale, b: 0, c: 0, d: canvas.zoomScale, tx: -canvas.contentOffset.x, ty: -canvas.contentOffset.y)
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) { follow(scrollView) }
        func scrollViewDidZoom(_ scrollView: UIScrollView) { follow(scrollView) }
        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) { settle(scrollView) }
        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settle(scrollView) }
        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { settle(scrollView) }
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            model.drawing = canvasView.drawing
            // PencilKit adds its Undo step after telling about the change.
            DispatchQueue.main.async { [model] in model.strokesChanged() }
        }
    }
}

/// Moves for VoiceOver, which can't drag: the names of the custom actions and what each does.
enum Nudge: CaseIterable {
    case up, down, left, right, larger, smaller

    var title: String {
        switch self {
        case .up: "Move Up"
        case .down: "Move Down"
        case .left: "Move Left"
        case .right: "Move Right"
        case .larger: "Make Larger"
        case .smaller: "Make Smaller"
        }
    }

    /// By a step of `points` on the screen.
    func delta(_ points: CGFloat) -> CGSize {
        switch self {
        case .up: CGSize(width: 0, height: -points)
        case .down: CGSize(width: 0, height: points)
        case .left: CGSize(width: -points, height: 0)
        case .right: CGSize(width: points, height: 0)
        case .larger, .smaller: .zero
        }
    }

    var factor: CGFloat {
        switch self {
        case .larger: 1.25
        case .smaller: 0.8
        default: 1
        }
    }

    var key: KeyEquivalent? {
        switch self {
        case .up: .upArrow
        case .down: .downArrow
        case .left: .leftArrow
        case .right: .rightArrow
        case .larger, .smaller: nil
        }
    }
}

extension View {
    func nudgeActions(_ allowed: [Nudge] = Nudge.allCases, _ perform: @escaping (Nudge) -> Void) -> some View {
        accessibilityActions {
            ForEach(allowed, id: \.self) { nudge in Button(nudge.title) { perform(nudge) } }
        }
    }
}

/// Buttons that are only for a hardware keyboard: nothing on screen, and nothing for VoiceOver.
struct KeyboardShortcuts<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ZStack { Group { content }.accessibilityHidden(true) }
            .opacity(0)
            .frame(width: 0, height: 0)
    }
}

/// Lets the user drag and resize a signature, mark or typed text before it is placed on the page.
struct PlacementOverlay: View {
    let model: ReaderModel
    let placement: Placement

    /// How large an item without a size of its own starts.
    static func startSize(aspect: CGFloat, in size: CGSize) -> CGSize {
        let width = min(size.width * 0.5, 240)
        return CGSize(width: width, height: width / max(aspect, 0.01))
    }

    static func startRect(aspect: CGFloat, in size: CGSize, avoiding last: CGRect?) -> CGRect {
        startRect(startSize(aspect: aspect, in: size), in: CGRect(origin: .zero, size: size), avoiding: last)
    }

    /// Where a new item starts: centred, or, if that covers the last item placed, just below it (or above it when
    /// there's no room below).
    static func startRect(_ item: CGSize, in area: CGRect, avoiding last: CGRect?) -> CGRect {
        var rect = CGRect(x: area.midX - item.width / 2, y: area.midY - item.height / 2, width: item.width, height: item.height)
        guard let last, rect.intersects(last) else { return rect }
        if last.maxY + 12 + item.height <= area.maxY {
            rect.origin.y = last.maxY + 12
        } else if last.minY - 12 - item.height >= area.minY {
            rect.origin.y = last.minY - 12 - item.height
        }
        return rect
    }

    @State private var dragStart: CGRect?
    @State private var resizeStart: CGRect?

    /// Drags are measured in the overlay, which stays still. Measured in the item itself, which moves with the
    /// finger, a drag comes out about half as long as it was.
    private static let space = "placement"

    var body: some View {
        GeometryReader { proxy in
            let rect = placement.rect
            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.06)
                    .allowsHitTesting(false)

                if !rect.isEmpty {
                    box
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    // A little room around the item, so the line doesn't cover small text.
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                        .frame(width: rect.width + 8, height: rect.height + 8)
                        .position(x: rect.midX, y: rect.midY)
                        .allowsHitTesting(false)
                    Color.clear
                        .frame(width: max(44, rect.width), height: max(44, rect.height))
                        .contentShape(.rect)
                        .gesture(move(in: proxy.size))
                        .accessibilityElement()
                        .accessibilityLabel(spokenName)
                        .accessibilityValue(model.spokenPlace(of: rect))
                        .accessibilityHint("Use the actions to move or resize it, then Place.")
                        .nudgeActions { nudge(by: $0, step: 20, in: proxy.size) }
                        .position(x: rect.midX, y: rect.midY)
                    // Beside a small item, so it stays clear of the part that moves it.
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 26, height: 26)
                        .overlay {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white)
                        }
                        .shadow(radius: 2, y: 1)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                        .gesture(resize(in: proxy.size))
                        .accessibilityHidden(true)
                        .position(x: max(rect.maxX, rect.midX + 30), y: max(rect.maxY, rect.midY + 30))
                }
                KeyboardShortcuts {
                    ForEach(Nudge.allCases.filter { $0.key != nil }, id: \.self) { item in
                        Button(item.title) { nudge(by: item, step: 2, in: proxy.size) }
                            .keyboardShortcut(item.key ?? .space, modifiers: [])
                        Button(item.title) { nudge(by: item, step: 20, in: proxy.size) }
                            .keyboardShortcut(item.key ?? .space, modifiers: .shift)
                    }
                }
            }
            .coordinateSpace(.named(Self.space))
            .onAppear { model.layPlacement(in: proxy.size, insets: Self.insets(proxy.size)) }
            .onChange(of: proxy.size) { _, size in
                model.keepPlacement(inside: CGRect(origin: .zero, size: size).inset(by: Self.insets(size)))
            }
        }
    }

    /// The bars cover the top and bottom of the screen.
    private static func insets(_ size: CGSize) -> UIEdgeInsets {
        UIEdgeInsets(top: min(120, size.height * 0.15), left: 0, bottom: min(60, size.height * 0.1), right: 0)
    }

    private var spokenName: String {
        switch placement.content {
        case .image: "Item to place"
        case .text(let layout): "Text to place: \(layout.text)"
        }
    }

    private func nudge(by nudge: Nudge, step: CGFloat, in size: CGSize) {
        model.nudgePlacement(nudge.delta(step), factor: nudge.factor, in: size)
    }

    @ViewBuilder
    private var box: some View {
        switch placement.content {
        case .image(let image):
            Image(uiImage: image)
                .resizable()
        case .text(let layout):
            TypedTextPreview(layout: layout)
        }
    }

    private func move(in size: CGSize) -> some Gesture {
        DragGesture(coordinateSpace: .named(Self.space))
            .onChanged { value in
                let start = dragStart ?? placement.rect
                if dragStart == nil { model.placementMovedByHand() }
                dragStart = start
                var rect = start.offsetBy(dx: value.translation.width, dy: value.translation.height)
                rect.origin.x = min(max(rect.origin.x, 0), max(0, size.width - rect.width))
                rect.origin.y = min(max(rect.origin.y, 0), max(0, size.height - rect.height))
                model.placement?.rect = rect
            }
            .onEnded { _ in dragStart = nil }
    }

    private func resize(in size: CGSize) -> some Gesture {
        DragGesture(coordinateSpace: .named(Self.space))
            .onChanged { value in
                let start = resizeStart ?? placement.rect
                if resizeStart == nil { model.placementMovedByHand() }
                resizeStart = start
                let smallest = min(start.width, max(6, 6 * placement.aspect))
                let width = min(max(smallest, start.width + value.translation.width), max(smallest, size.width - start.minX))
                model.placement?.rect = CGRect(x: start.minX, y: start.minY, width: width, height: width / placement.aspect)
            }
            .onEnded { _ in resizeStart = nil }
    }
}

/// Typed text as it will be drawn on the page, filling the view.
struct TypedTextPreview: View {
    let layout: TypedTextLayout

    var body: some View {
        Canvas { context, size in
            context.withCGContext { cg in
                cg.translateBy(x: 0, y: size.height)
                cg.scaleBy(x: 1, y: -1)
                layout.draw(in: size, context: cg)
            }
        }
    }
}
