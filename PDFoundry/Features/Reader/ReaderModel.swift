import Observation
import PDFKit
import PencilKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Something waiting to be positioned on a page: a signature, or a line of typed text.
struct Placement {
    enum Content {
        case image(PlatformImage)
        case text(String)
    }

    let content: Content
    /// Width divided by height.
    let aspect: CGFloat
    /// The frame in the reader's coordinate space. Zero until the overlay lays it out.
    var rect: CGRect = .zero
}

struct AnnotationSelection {
    let annotation: PDFAnnotation
    let page: PDFPage

    var title: String {
        switch annotation.type ?? "" {
        case "Highlight": "Highlight"
        case "Underline": "Underline"
        case "StrikeOut": "Strikethrough"
        case "FreeText": "Text"
        case "Stamp": "Signature or Drawing"
        case "Ink": "Drawing"
        case "Square": "Rectangle"
        case "Circle": "Ellipse"
        case "Line": annotation.endLineStyle == .openArrow ? "Arrow" : "Line"
        case "Text": "Comment"
        default: "Annotation"
        }
    }

    var isMovable: Bool { Annotations.isMovable(annotation) }
    var isComment: Bool { annotation.type == "Text" }
}

/// State and editing actions for one open document.
///
/// The file is opened where it is, and every change is saved to that same file straight away, as phone apps do.
/// The file's contents from the moment it was opened are kept in memory, so "Revert to Original" can put them back
/// for as long as the document stays open.
@Observable
final class ReaderModel {
    /// What the reader is doing right now: reading, or drawing / placing something on the page.
    /// `shaping`: one finger drags shapes onto the page (two fingers scroll). `commenting`: the next tap places a comment.
    enum Mode { case reading, drawing, placing, shaping, commenting }
    /// The group of tools the bottom bar shows. It stays as it is while a tool draws or places something, so
    /// the bar comes back to the same tools afterwards (signing two places is one tap each). `redact`: boxes are
    /// dragged over the page and applied together.
    enum ToolMode { case none, markup, fillSign, redact }

    /// The file being edited. It changes only when the user saves a copy and carries on with it.
    private(set) var url: URL
    private(set) var document: PDFDocument?
    /// The file is being read. It has not been shown yet.
    private(set) var isLoading = true
    /// The file is in iCloud and is being downloaded first.
    private(set) var isDownloading = false
    private(set) var isLocked = false
    private(set) var pageIndex = 0
    private(set) var pageCount = 0
    private(set) var canUndo = false
    private(set) var canRedo = false
    /// The file has been changed since it was opened, so there is something to revert.
    private(set) var canRevert = false
    var hasSelection = false
    var mode = Mode.reading
    /// Always `.none` when a document opens: the reader starts on the reading bar.
    var toolMode = ToolMode.none
    var placement: Placement?
    /// Where the last item was placed, in the reader's space, so the next one doesn't start on top of it.
    @ObservationIgnored private(set) var lastPlacedRect: CGRect?
    var drawing = PKDrawing()
    var selectedAnnotation: AnnotationSelection? {
        didSet {
            // A drag whose end never arrived (SwiftUI may not call onEnded) is finished when the selection changes,
            // so its start can't be applied to the next mark.
            if oldValue?.annotation !== selectedAnnotation?.annotation { finishDrag() }
        }
    }
    var hint: String?
    var errorMessage: String?

    @ObservationIgnored weak var pdfView: PDFView?
    /// One step Undo takes back: annotations that were added, or form fields that were changed (with their
    /// values from before).
    private enum UndoStep {
        case added([(PDFPage, PDFAnnotation)])
        case fields([(PDFAnnotation, FieldValue)])
        /// Marks moved or resized, with where they were before.
        case changed([(PDFAnnotation, AnnotationGeometry)])
        /// Marks deleted, with the page they were on.
        case removed([(PDFPage, PDFAnnotation)])
        /// Comment text edited, with the text from before.
        case edited(PDFAnnotation, String)
        /// Pages replaced by new ones (redaction, Make Searchable).
        case replaced([PageSwap])
        /// Pages cropped, with their crop boxes from before.
        case cropped([(PDFPage, CGRect)])
        /// The document's information (title, author…) changed, with all of it from before.
        case info([AnyHashable: Any])
        #if os(macOS)
        /// Pages moved, added, deleted or rotated by the Mac's page organizer: every page as it was before, in order,
        /// with its rotation. The page objects (and their marks) are kept, so Undo puts the same pages back.
        case pages([(PDFPage, Int)])
        #endif
    }

    /// A page put in place of another one. `moved` are annotations carried over from the old page to the new one,
    /// so Undo carries them back.
    struct PageSwap {
        let old: PDFPage
        let new: PDFPage
        var moved: [PDFAnnotation] = []
    }

    /// The selected mark as it was when the current drag began, so the finished drag is one Undo step.
    @ObservationIgnored private var dragStart: (annotation: PDFAnnotation, geometry: AnnotationGeometry)?
    /// Changes whenever the page view scrolls or zooms, so overlays drawn over the page follow it.
    var viewportTick = 0

    @ObservationIgnored private var undoStack: [UndoStep] = []
    /// Steps Undo took back, which Redo puts back. Any new change empties it.
    @ObservationIgnored private var redoStack: [UndoStep] = []
    /// Every form field's value as last saved, to find the fields the user has changed.
    @ObservationIgnored private var fieldValues: [ObjectIdentifier: (widget: PDFAnnotation, value: FieldValue)] = [:]
    @ObservationIgnored private var fieldSyncTask: Task<Void, Never>?
    /// A signature field the user tapped: the reader asks which signature to put in it.
    var signingField: PDFAnnotation?
    @ObservationIgnored private var hintTask: Task<Void, Never>?
    /// Keeps a file from the Files app readable and writable while it is open here.
    @ObservationIgnored private var access: FileAccess?
    @ObservationIgnored private var didLoad = false

    var title: String { url.deletingPathExtension().lastPathComponent }

    /// The file exactly as it was when it was opened.
    @ObservationIgnored private var original: Data?

    /// The password every save encrypts the file with. Set when a protected file is unlocked with full access, or
    /// when the user protects the open document. It lives only here, in memory, for as long as the document is open:
    /// never on disk, in preferences or in logs.
    @ObservationIgnored private(set) var password: String?
    /// Observable twin of `password != nil`, so menus update without the password itself being observed.
    private(set) var isProtected = false
    /// The password the file was unlocked with when it was opened, for putting an encrypted original back.
    @ObservationIgnored private var openedPassword: String?

    /// A protected file can be edited once it is unlocked with full access (its owner password); every save then
    /// keeps the password. With limited access, or a file with restrictions only, it stays read-only, so saving
    /// never strips a protection the user can't put back.
    var canEdit: Bool {
        guard let document else { return false }
        return !document.isEncrypted || (!document.isLocked && document.permissionsStatus == .owner)
    }

    /// Who writes the edits to disk.
    enum SaveTarget {
        /// The model writes the file it was opened from after every change (iPhone and iPad).
        case file
        /// The host saves (the Mac's NSDocument, with autosave and Versions): every change calls `onEdit`, and the
        /// model never writes the file itself. The host reads the bytes to write from `documentData()`.
        /// Revert, Reload, Replace, Save a Copy and recovery copies are the host's business, not the model's.
        case host(onEdit: () -> Void)
    }

    @ObservationIgnored private let target: SaveTarget

    /// The host is told about each change.
    private var hostOnEdit: (() -> Void)? {
        if case .host(let onEdit) = target { return onEdit }
        return nil
    }

    /// Does no work: SwiftUI may create a model more than once for the same screen. `load` reads the file.
    /// `savesInBackground`: autosaves write the file away from the main thread, one after another (the app). Tests
    /// that read the file straight after an edit pass false, so each save is finished when the edit returns.
    init(url: URL, savesInBackground: Bool = true, target: SaveTarget = .file) {
        self.url = url
        self.savesInBackground = savesInBackground
        self.target = target
    }

    /// A document its host has already read (the Mac's NSDocument): it is shown at once, with no `load()`.
    /// `password`: the one it was (or is to be) unlocked with; with full access every save keeps it.
    /// Host-only: `target` must be `.host`. A model that saves the file itself reads it with `load()`.
    init(document: PDFDocument, url: URL, password: String?, target: SaveTarget) {
        guard case .host = target else { preconditionFailure("init(document:) is for a host that saves") }
        self.url = url
        self.savesInBackground = true
        self.target = target
        didLoad = true
        if document.isLocked, let password { _ = document.unlock(withPassword: password) }
        adopt(document)
        if let password, document.isEncrypted, !document.isLocked, document.permissionsStatus == .owner {
            setPassword(password)
            openedPassword = password
        }
        isLoading = false
    }

    /// Reads the file, away from the main thread, and shows it. Only the first call does anything.
    func load() async {
        guard !didLoad else { return }
        didLoad = true
        access = FileAccess(url)
        var data = await Self.data(at: url)
        if data == nil {
            // Perhaps a file in iCloud that is not on this device yet: reading it through a file coordinator
            // downloads it first.
            isDownloading = true
            data = await Self.coordinatedData(at: url)
            isDownloading = false
        }
        // The document is built from the bytes in memory, which are also the original kept for Revert.
        adopt(data.flatMap(PDFDocument.init(data:)))
        original = document == nil ? nil : data
        channel.setBaseline(data.map { FileBaseline(data: $0, stamp: FileStamp.read(url)) })
        isLoading = false
    }

    @concurrent
    private nonisolated static func data(at url: URL) async -> Data? {
        try? Data(contentsOf: url)
    }

    private func adopt(_ loaded: PDFDocument?) {
        document = loaded
        isLocked = loaded?.isLocked ?? false
        pageCount = loaded?.pageCount ?? 0
        if !isLocked { prepareFields() }
        readOutline()
    }

    @concurrent
    private nonisolated static func coordinatedData(at url: URL) async -> Data? {
        var data: Data?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { data = try? Data(contentsOf: $0) }
        return data
    }

    func unlock(with password: String) -> Bool {
        guard let document, document.unlock(withPassword: password) else { return false }
        isLocked = false
        pageCount = document.pageCount
        if document.permissionsStatus == .owner {
            setPassword(password)
            openedPassword = password
            // A file may have a separate open (user) password; PDFKit can't tell, and saves use the entered one
            // for both, so the user hears it once, when the document becomes editable.
            show(hint: Self.passwordNotice, for: .seconds(5))
        }
        prepareFields()
        readOutline()
        return true
    }

    static let passwordNotice = "Saving will set this document's password to the one you entered."

    private func setPassword(_ value: String?) {
        password = value
        isProtected = value != nil
    }

    // MARK: Password

    /// Protects the open document with `password`: the file is rewritten encrypted at once, and every later save
    /// keeps it. Returns false (nothing changed) if the document can't be edited, is already protected, or the
    /// file couldn't be written.
    @discardableResult
    func protect(with newPassword: String) -> Bool {
        guard canEdit, password == nil, !newPassword.isEmpty else { return false }
        syncFields()
        setPassword(newPassword)
        guard saveNow() else {
            setPassword(nil)
            return false
        }
        return true
    }

    /// Writes the file without a password. Returns false (still protected) if the file couldn't be written.
    ///
    /// PDFKit keeps an encrypted document encrypted on every write, so the reader moves to an unencrypted copy of
    /// the document. The steps so far can't be undone one by one after that (their pages are gone).
    @discardableResult
    func removePassword() -> Bool {
        guard canEdit, let old = password, !askAboutRedactions(before: .removePassword) else { return false }
        selectedAnnotation = nil
        syncFields()
        guard let document else { return false }
        let plain = document.isEncrypted ? PDFOperations.unencrypted(document) : document
        let index = pageIndex
        let previous = self.document
        self.document = plain
        setPassword(nil)
        guard saveNow() else {
            self.document = previous
            setPassword(old)
            return false
        }
        if plain !== previous {
            cancelMode()
            selectedAnnotation = nil
            clearHistory()
            adopt(plain)
            pdfView?.document = plain
            if let page = plain.page(at: index) { pdfView?.go(to: page) }
            syncPage()
        }
        return true
    }

    func syncPage() {
        guard let document, let page = pdfView?.currentPage else { return }
        pageIndex = document.index(for: page)
        pageCount = document.pageCount
    }

    // MARK: Text markup

    func markup(_ type: PDFAnnotationSubtype, color: PlatformColor) {
        guard let selection = pdfView?.currentSelection, !(selection.string ?? "").isEmpty else {
            show(hint: "Press and hold text to select it first.")
            return
        }
        var added: [(PDFPage, PDFAnnotation)] = []
        for line in selection.selectionsByLine() {
            for page in line.pages {
                let bounds = line.bounds(for: page)
                guard !bounds.isEmpty else { continue }
                let annotation = PDFAnnotation(bounds: bounds, forType: type, withProperties: nil)
                annotation.color = color
                page.addAnnotation(annotation)
                added.append((page, annotation))
            }
        }
        pdfView?.clearSelection()
        hasSelection = false
        commit(added)
    }

    // MARK: Placement (signatures and text)

    func beginPlacing(signature image: PlatformImage) {
        guard image.size.height > 0 else { return }
        placement = Placement(content: .image(image), aspect: image.size.width / image.size.height)
        mode = .placing
    }

    func beginPlacing(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let size = (trimmed as NSString).size(withAttributes: [.font: PlatformFont.systemFont(ofSize: 20)])
        placement = Placement(content: .text(trimmed), aspect: max(1, (size.width + 16) / (size.height + 8)))
        mode = .placing
    }

    /// Places a Check or Cross, like a signature.
    func beginPlacing(mark: Mark) {
        beginPlacing(signature: mark.image())
    }

    /// Places today's date as text.
    func beginPlacingDate() {
        beginPlacing(text: Self.todayText())
    }

    /// Today's date in the device's medium date style for its language and region ("Nov 27, 2026"), no time.
    nonisolated static func todayText(_ date: Date = .now, locale: Locale = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    func commitPlacement() {
        defer { cancelMode() }
        guard let placement, let pdfView, !placement.rect.isEmpty,
              let page = pdfView.page(for: CGPoint(x: placement.rect.midX, y: placement.rect.midY), nearest: true) else { return }
        let bounds = pdfView.convert(placement.rect, to: page)
        lastPlacedRect = placement.rect

        switch placement.content {
        case .image(let image):
            if let annotation = PDFOperations.stamp(image, on: page, bounds: bounds) {
                commit([(page, annotation)])
            }
        case .text(let text):
            let annotation = PDFAnnotation(bounds: bounds, forType: .freeText, withProperties: nil)
            annotation.contents = text
            annotation.font = PlatformFont(name: "Helvetica", size: max(6, bounds.height * 0.62)) ?? .systemFont(ofSize: max(6, bounds.height * 0.62))
            annotation.fontColor = .black
            annotation.color = .clear
            page.addAnnotation(annotation)
            commit([(page, annotation)])
        }
    }

    // MARK: Drawing

    func beginDrawing() {
        drawing = PKDrawing()
        mode = .drawing
    }

    func commitDrawing() {
        defer { cancelMode() }
        guard let pdfView, !drawing.strokes.isEmpty else { return }
        let rect = drawing.bounds.insetBy(dx: -4, dy: -4)
        guard let page = pdfView.page(for: CGPoint(x: rect.midX, y: rect.midY), nearest: true) else { return }
        var image = PlatformImage()
        let captured = drawing
        // Render with light traits so black ink stays black on the white page in Dark Mode.
        #if os(iOS)
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            image = captured.image(from: rect, scale: 3)
        }
        #else
        // The Mac's ink view keeps strokes in the PDFView's space, where y points up; PencilKit renders with y
        // pointing down. Mirrored first, so the stamp comes out the right way up (as `InkView.uprightImage` does).
        let mirrored = captured.transformed(using: CGAffineTransform(scaleX: 1, y: -1))
        let source = CGRect(x: rect.minX, y: -rect.maxY, width: rect.width, height: rect.height)
        (NSAppearance(named: .aqua) ?? NSAppearance.currentDrawing()).performAsCurrentDrawingAppearance {
            image = mirrored.image(from: source, scale: 3)
        }
        #endif
        if let annotation = PDFOperations.stamp(image, on: page, bounds: pdfView.convert(rect, to: page)) {
            commit([(page, annotation)])
        }
    }

    func cancelMode() {
        mode = .reading
        placement = nil
        drawing = PKDrawing()
        boxDraft = nil
    }

    // MARK: Shapes

    private(set) var shapeKind = ShapeKind.rectangle
    var shapeColor: PlatformColor = Mark.ink
    /// The box or line being dragged right now, in the page view: from where the finger went down to where it is.
    var boxDraft: (from: CGPoint, to: CGPoint)?

    /// One finger drags boxes or lines on the page (and two fingers scroll) while drawing shapes or redaction boxes.
    var dragsBoxes: Bool { mode == .shaping || (toolMode == .redact && mode == .reading) }

    /// A one-finger drag on the page has ended: the shape or redaction box is added.
    func finishBox(from: CGPoint, to: CGPoint) {
        boxDraft = nil
        if mode == .shaping {
            commitShape(from: from, to: to)
        } else if toolMode == .redact {
            addRedaction(fromViewPoint: from, to: to)
        }
    }

    /// One finger now drags `kind` onto the page, until Done.
    func beginShape(_ kind: ShapeKind, color: PlatformColor) {
        selectedAnnotation = nil
        shapeKind = kind
        shapeColor = color
        mode = .shaping
    }

    /// Adds the shape dragged from `from` to `to` (page view points). The tool stays on for the next one.
    func commitShape(from: CGPoint, to: CGPoint) {
        boxDraft = nil
        guard let pdfView, let page = pdfView.page(for: from, nearest: true) else { return }
        let start = pdfView.convert(from, to: page), end = pdfView.convert(to, to: page)
        guard hypot(end.x - start.x, end.y - start.y) >= 4 else { return }
        let annotation: PDFAnnotation
        switch shapeKind {
        case .rectangle, .ellipse:
            let box = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
            annotation = PDFAnnotation(bounds: box, forType: shapeKind == .rectangle ? .square : .circle, withProperties: nil)
        case .line, .arrow:
            // Room around the ends for the stroke and the arrow head. PDFKit keeps the ends relative to the origin.
            let box = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
                .insetBy(dx: -10, dy: -10)
            annotation = PDFAnnotation(bounds: box, forType: .line, withProperties: nil)
            annotation.startPoint = CGPoint(x: start.x - box.minX, y: start.y - box.minY)
            annotation.endPoint = CGPoint(x: end.x - box.minX, y: end.y - box.minY)
            annotation.startLineStyle = .none
            annotation.endLineStyle = shapeKind == .arrow ? .openArrow : .none
        }
        let border = PDFBorder()
        border.lineWidth = ShapeKind.lineWidth
        annotation.border = border
        annotation.color = shapeColor
        page.addAnnotation(annotation)
        commit([(page, annotation)])
    }

    // MARK: Redaction

    /// Boxes to black out, by page index, in page space. Held here only, never written, until they are applied.
    private(set) var pendingRedactions: [Int: [CGRect]] = [:]

    var pendingRedactionCount: Int { pendingRedactions.values.reduce(0) { $0 + $1.count } }

    func addRedaction(_ rect: CGRect, page index: Int) {
        let box = rect.standardized
        guard box.width >= 2, box.height >= 2, let document, index >= 0, index < document.pageCount else { return }
        pendingRedactions[index, default: []].append(box)
    }

    /// Adds the box dragged from `from` to `to` in the page view.
    func addRedaction(fromViewPoint from: CGPoint, to: CGPoint) {
        guard let pdfView, let document, let page = pdfView.page(for: from, nearest: true) else { return }
        let start = pdfView.convert(from, to: page), end = pdfView.convert(to, to: page)
        let box = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
            .intersection(page.bounds(for: .mediaBox))
        guard !box.isNull else { return }
        addRedaction(box, page: document.index(for: page))
    }

    /// Adds a box over each line of the selected text.
    func addRedactionsForSelection() {
        guard let pdfView, let document, let selection = pdfView.currentSelection, !(selection.string ?? "").isEmpty else { return }
        for line in selection.selectionsByLine() {
            for page in line.pages {
                addRedaction(line.bounds(for: page).insetBy(dx: -1, dy: -1), page: document.index(for: page))
            }
        }
        pdfView.clearSelection()
        hasSelection = false
    }

    func removeRedaction(page index: Int, at position: Int) {
        guard var boxes = pendingRedactions[index], boxes.indices.contains(position) else { return }
        boxes.remove(at: position)
        pendingRedactions[index] = boxes.isEmpty ? nil : boxes
    }

    func discardRedactions() {
        pendingRedactions = [:]
    }

    /// Opens Redact. Text selected beforehand is marked straight away.
    func beginRedaction() {
        selectedAnnotation = nil
        cancelMode()
        addRedactionsForSelection()
        toolMode = .redact
    }

    /// What was asked for while redaction boxes are waiting: closing Redact, or leaving the document.
    enum LeaveRequest {
        case closeRedact, leaveDocument, revert, removePassword, undo, redo, organizePages
        #if os(macOS)
        /// Protect with Password… (the Mac asks about waiting boxes before Protect as well as Remove Password).
        case protect
        /// File › Print… and Share: the boxes are not printed or shared before they are applied or discarded.
        case print, share
        /// A tool that copies the open document (Merge, Extract Pages, Split, Compress, Export as Images): the copy
        /// is made only after the boxes are applied or discarded.
        case tool
        #endif
    }

    /// Before something that changes or swaps pages while redaction boxes wait: asks "Apply the redactions?" and
    /// returns true (the caller stops; the reader carries on once the question is answered). False when no boxes wait.
    func askAboutRedactions(before request: LeaveRequest) -> Bool {
        guard pendingRedactionCount > 0 else { return false }
        leaveRequest = request
        return true
    }

    /// Set while the reader asks "Apply the redactions?".
    var leaveRequest: LeaveRequest?

    /// The bar's close button. With boxes waiting in Redact, asks first.
    func closeToolMode() {
        if toolMode == .redact, pendingRedactionCount > 0 {
            leaveRequest = .closeRedact
        } else {
            toolMode = .none
        }
    }

    /// Whether leaving the document must ask first (boxes are waiting). If so, the question is shown.
    func shouldAskBeforeLeaving() -> Bool {
        guard pendingRedactionCount > 0 else { return false }
        leaveRequest = .leaveDocument
        return true
    }

    /// Blacks out every pending box for good, as one Undo step, and saves (with the password, if there is one).
    /// Undo and Revert can bring the old pages back only while the document is open: they are held in memory.
    func applyRedactions() {
        guard canEdit, let document, !pendingRedactions.isEmpty else { return }
        syncFields()
        let swaps = Redaction.replacements(in: document, boxes: pendingRedactions).compactMap { index, page in
            document.page(at: index).map { PageSwap(old: $0, new: page) }
        }
        pendingRedactions = [:]
        replacePages(swaps)
    }

    /// Where each pending box shows in the page view.
    var pendingRedactionFrames: [(page: Int, position: Int, frame: CGRect)] {
        _ = viewportTick
        guard let pdfView, let document else { return [] }
        return pendingRedactions.sorted { $0.key < $1.key }.flatMap { index, boxes in
            boxes.enumerated().compactMap { position, box in
                document.page(at: index).map { (index, position, pdfView.convert(box, from: $0)) }
            }
        }
    }

    // MARK: Comments

    /// The next tap on the page places a comment.
    func beginComment() {
        selectedAnnotation = nil
        mode = .commenting
    }

    /// Adds a comment (a sticky note) at `point` in the page view. An empty comment is not created.
    @discardableResult
    func addComment(at point: CGPoint, text: String) -> PDFAnnotation? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let pdfView, let page = pdfView.page(for: point, nearest: true) else { return nil }
        let spot = pdfView.convert(point, to: page)
        let side: CGFloat = 24
        let annotation = PDFAnnotation(bounds: CGRect(x: spot.x - side / 2, y: spot.y - side / 2, width: side, height: side),
                                       forType: .text, withProperties: nil)
        annotation.contents = trimmed
        annotation.iconType = .comment
        annotation.color = Self.commentColor
        page.addAnnotation(annotation)
        commit([(page, annotation)])
        return annotation
    }

    static let commentColor = PlatformColor(red: 1, green: 0.8, blue: 0.2, alpha: 1)

    /// A comment being written (a new one at `point`) or opened (`comment`), shown in the comment sheet.
    struct CommentDraft: Identifiable {
        let id = UUID()
        var point: CGPoint?
        var comment: PDFAnnotation?
    }

    var commentDraft: CommentDraft?

    /// Changes a comment's text as one Undo step. Emptying it deletes the comment.
    func updateComment(_ comment: PDFAnnotation, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let page = comment.page else { return }
        if trimmed.isEmpty {
            selectedAnnotation = AnnotationSelection(annotation: comment, page: page)
            deleteSelectedAnnotation()
            return
        }
        let old = comment.contents ?? ""
        guard trimmed != old else { return }
        comment.contents = trimmed
        record(.edited(comment, old))
    }

    // MARK: Annotations

    func handleTap(at point: CGPoint) {
        // PDFView edits a form field on its own (ticks a box, picks a radio button); look for the change once it has.
        scheduleFieldSync()
        if mode == .commenting, canEdit {
            mode = .reading
            commentDraft = CommentDraft(point: point)
            return
        }
        guard mode == .reading, canEdit, let pdfView else { return }
        if let page = pdfView.page(for: point, nearest: false),
           let annotation = page.annotation(at: pdfView.convert(point, to: page)),
           FormFields.isSignatureField(annotation), !annotation.isReadOnly {
            signingField = annotation
            return
        }
        select(at: point)
    }

    /// Selects the mark under `point` (in the page view), or clears the selection when there is none.
    func select(at point: CGPoint) {
        guard canEdit, let pdfView, let page = pdfView.page(for: point, nearest: false),
              let annotation = Annotations.mark(at: pdfView.convert(point, to: page), on: page) else {
            selectedAnnotation = nil
            return
        }
        selectedAnnotation = AnnotationSelection(annotation: annotation, page: page)
    }

    var selectionIsMovable: Bool { selectedAnnotation?.isMovable ?? false }

    /// Where the selected mark is in the page view, or nil.
    var selectionFrame: CGRect? {
        _ = viewportTick
        guard let selected = selectedAnnotation, let pdfView else { return nil }
        return pdfView.convert(selected.annotation.bounds, from: selected.page)
    }

    /// Moves or resizes the selected mark while a finger drags it (`viewRect` in the page view). Nothing is saved
    /// until `finishDrag`.
    func dragSelected(toViewRect viewRect: CGRect) {
        guard let selected = selectedAnnotation, selected.isMovable, let pdfView else { return }
        // A start kept for another mark (its drag never ended) is finished first, as its own step.
        if let drag = dragStart, drag.annotation !== selected.annotation { finishDrag() }
        let start = dragStart?.geometry ?? AnnotationGeometry(selected.annotation)
        dragStart = (selected.annotation, start)
        start.moved(to: Self.kept(pdfView.convert(viewRect, to: selected.page).standardized, inside: selected.page.bounds(for: .cropBox)))
            .apply(to: selected.annotation)
        viewportTick &+= 1
    }

    /// `rect` moved (and if need be shrunk) so it stays on the page.
    static func kept(_ rect: CGRect, inside page: CGRect) -> CGRect {
        var result = rect
        result.size.width = min(result.width, page.width)
        result.size.height = min(result.height, page.height)
        result.origin.x = min(max(result.minX, page.minX), page.maxX - result.width)
        result.origin.y = min(max(result.minY, page.minY), page.maxY - result.height)
        return result
    }

    /// The finger is lifted: the drag becomes one Undo step and the file is saved. The start is always cleared,
    /// even when nothing is selected any more.
    func finishDrag() {
        guard let drag = dragStart else { return }
        dragStart = nil
        guard AnnotationGeometry(drag.annotation) != drag.geometry else { return }
        record(.changed([(drag.annotation, drag.geometry)]))
    }

    /// Moves or resizes the selected mark to `viewRect` in the page view, as one finished change.
    func moveSelected(toViewRect viewRect: CGRect) {
        dragSelected(toViewRect: viewRect)
        finishDrag()
    }

    /// Moves or resizes the selected mark to `bounds` (page space), as one finished change. Text markup and marks
    /// made by other apps stay where they are.
    func moveSelected(to bounds: CGRect) {
        guard let selected = selectedAnnotation, selected.isMovable else { return }
        let before = AnnotationGeometry(selected.annotation)
        let after = before.moved(to: bounds.standardized)
        guard after != before else { return }
        after.apply(to: selected.annotation)
        viewportTick &+= 1
        record(.changed([(selected.annotation, before)]))
    }

    func deleteSelectedAnnotation() {
        guard let selected = selectedAnnotation else { return }
        selected.page.removeAnnotation(selected.annotation)
        selectedAnnotation = nil
        record(.removed([(selected.page, selected.annotation)]))
    }

    /// Adds one Undo step and saves.
    private func record(_ step: UndoStep) {
        syncFields()
        push(step)
        save()
    }

    /// A new change: one more Undo step, and nothing left to redo.
    private func push(_ step: UndoStep) {
        undoStack.append(step)
        redoStack.removeAll()
        canUndo = true
        canRedo = false
    }

    private func clearHistory() {
        undoStack.removeAll()
        redoStack.removeAll()
        canUndo = false
        canRedo = false
    }

    func undo() {
        guard !askAboutRedactions(before: .undo) else { return }
        // Cleared first: a drag left unfinished becomes its own step, which this Undo then takes back.
        selectedAnnotation = nil
        syncFields()
        guard let last = undoStack.popLast() else { return }
        redoStack.append(apply(last))
        canUndo = !undoStack.isEmpty
        canRedo = true
        save()
    }

    /// Puts back the last step Undo took back, and saves it like any change.
    func redo() {
        guard !askAboutRedactions(before: .redo) else { return }
        selectedAnnotation = nil
        syncFields()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(apply(next))
        canUndo = true
        canRedo = !redoStack.isEmpty
        save()
    }

    /// Takes a step back and returns the step that goes forward again: Undo turns an Undo step into a Redo step and
    /// Redo turns it back, so both use this one function.
    private func apply(_ step: UndoStep) -> UndoStep {
        switch step {
        case .added(let added):
            for (page, annotation) in added { page.removeAnnotation(annotation) }
            return .removed(added)
        case .removed(let removed):
            for (page, annotation) in removed { page.addAnnotation(annotation) }
            return .added(removed)
        case .changed(let changed):
            let now = changed.map { ($0.0, AnnotationGeometry($0.0)) }
            for (annotation, geometry) in changed { geometry.apply(to: annotation) }
            viewportTick &+= 1
            return .changed(now)
        case .edited(let annotation, let text):
            let now = annotation.contents ?? ""
            annotation.contents = text
            return .edited(annotation, now)
        case .replaced(let swaps):
            restore(swaps)
            // Restoring the inverted swaps puts the new pages back, carrying the same annotations over again.
            return .replaced(swaps.map { PageSwap(old: $0.new, new: $0.old, moved: $0.moved) })
        case .cropped(let cropped):
            let now = cropped.map { ($0.0, $0.0.bounds(for: .cropBox)) }
            for (page, box) in cropped { page.setBounds(box, for: .cropBox) }
            pdfView?.layoutDocumentView()
            return .cropped(now)
        case .info(let attributes):
            let now = document?.documentAttributes ?? [:]
            document?.documentAttributes = attributes
            return .info(now)
        #if os(macOS)
        case .pages(let layout):
            // As `changePages`: nothing being drawn or placed while the pages change under it.
            cancelMode()
            let now = pageLayout
            arrangePages { document in Self.arrange(document, as: layout) }
            return .pages(now)
        #endif
        case .fields(let changed):
            let now = changed.map { ($0.0, FormFields.value(of: $0.0) ?? $0.1) }
            // Back to front, so a radio group ends as it was.
            for (widget, old) in changed.reversed() {
                let readOnly = widget.isReadOnly
                widget.isReadOnly = false
                FormFields.set(widget, value: old)
                widget.isReadOnly = readOnly
            }
            for (widget, _) in changed {
                if let value = FormFields.value(of: widget) { fieldValues[ObjectIdentifier(widget)] = (widget, value) }
            }
            return .fields(now)
        }
    }

    // MARK: Form fields

    /// Reads the fields of a document that has just been shown. In a document that can't be changed, every field
    /// is made read-only on screen (never saved), so nothing can be typed that would be lost.
    private func prepareFields() {
        guard let document, !document.isLocked else {
            fieldValues = [:]
            return
        }
        FormFields.repair(document)
        let widgets = FormFields.widgets(in: document)
        if !canEdit {
            for widget in widgets { widget.isReadOnly = true }
            for index in 0..<document.pageCount {
                for annotation in document.page(at: index)?.annotations ?? [] where FormFields.isSignatureField(annotation) {
                    annotation.isReadOnly = true
                }
            }
        }
        fieldValues = Dictionary(uniqueKeysWithValues: widgets.compactMap { widget in
            FormFields.value(of: widget).map { (ObjectIdentifier(widget), (widget, $0)) }
        })
    }

    /// Looks for field changes a moment after a tap, once PDFView has applied it.
    func scheduleFieldSync() {
        fieldSyncTask?.cancel()
        fieldSyncTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { syncFields() }
        }
    }

    /// Finds the fields the user has changed since the last save and saves them as one undo step. Called when a
    /// text field stops editing, after taps, and before anything else is saved.
    func syncFields() {
        guard canEdit, !fieldValues.isEmpty else { return }
        // PDFView changes only the radio button that was tapped. Setting it through FormFields turns the others
        // off explicitly too, so each button is written with its own value (see FormFields.repair).
        for entry in fieldValues.values where entry.widget.widgetControlType == .radioButtonControl
            && entry.value == .on(false) && FormFields.value(of: entry.widget) == .on(true) {
            let readOnly = entry.widget.isReadOnly
            entry.widget.isReadOnly = false
            FormFields.set(entry.widget, value: .on(true))
            entry.widget.isReadOnly = readOnly
        }
        var changed: [(PDFAnnotation, FieldValue)] = []
        for (key, entry) in fieldValues {
            guard let now = FormFields.value(of: entry.widget), now != entry.value else { continue }
            changed.append((entry.widget, entry.value))
            fieldValues[key] = (entry.widget, now)
        }
        guard !changed.isEmpty else { return }
        push(.fields(changed))
        save()
    }

    /// Puts a signature into a signature field: as large as fits, its shape kept, centred. The field itself stays
    /// an (unsigned) field; the signature is a stamp on top of it, like any placed signature.
    func sign(_ field: PDFAnnotation, with image: PlatformImage) {
        signingField = nil
        guard canEdit, let page = field.page, image.size.height > 0 else { return }
        let bounds = FormFields.fit(aspect: image.size.width / image.size.height, in: field.bounds, rotation: page.rotation)
        if let annotation = PDFOperations.stamp(image, on: page, bounds: bounds) {
            commit([(page, annotation)])
        }
    }

    /// Called after the page organiser changes the document's structure.
    func pagesDidChange() {
        // The annotations added so far stay in the document, but their pages may be gone, so they can no longer be undone one by one.
        syncFields()
        clearHistory()
        prepareFields()
        readOutline()
        pageCount = document?.pageCount ?? 0
        pdfView?.layoutDocumentView()
        save()
        syncPage()
    }

    /// Adds marks made here as one Undo step, tagged as PDFoundry's own, and saves.
    private func commit(_ added: [(PDFPage, PDFAnnotation)]) {
        guard !added.isEmpty else { return }
        for (_, annotation) in added { Annotations.tag(annotation) }
        record(.added(added))
    }

    // MARK: Page numbers and watermark

    /// Numbers the pages, as one Undo step.
    func addPageNumbers(_ style: PageNumberStyle) {
        guard canEdit, let document else { return }
        commit(PageStamps.addNumbers(document, style: style))
    }

    /// Stamps the watermark on every page, as one Undo step.
    func addWatermark(_ style: WatermarkStyle) {
        guard canEdit, let document else { return }
        commit(PageStamps.addWatermark(document, style: style))
    }

    // MARK: Make Searchable

    /// The pages Make Searchable would read: those with no text yet.
    var pagesNeedingText: [Int] { document.map(OCR.pagesNeedingText) ?? [] }

    /// Reads the pages without text and adds invisible text over the words, as one Undo step. Returns how many
    /// pages got text (0: nothing was found, nothing changed). Cancelling the task changes nothing.
    func makeSearchable(progress: @escaping (Int, Int) -> Void) async throws -> Int {
        guard canEdit, let document else { return 0 }
        syncFields()
        let pages = OCR.pagesNeedingText(document)
        guard !pages.isEmpty else { return 0 }
        let rebuilt = try await OCR.rebuild(document, pages: pages, progress: progress)
        try Task.checkCancellation()
        // The document may have been reverted meanwhile.
        guard self.document === document else { throw CancellationError() }
        let swaps = rebuilt.compactMap { index, page in
            document.page(at: index).map { PageSwap(old: $0, new: page, moved: $0.annotations) }
        }
        replacePages(swaps)
        return swaps.count
    }

    // MARK: Replacing pages

    /// Puts each swap's new page in place of its old one, carrying the listed annotations over, as one Undo step.
    func replacePages(_ swaps: [PageSwap]) {
        guard let document, !swaps.isEmpty else { return }
        syncFields()
        selectedAnnotation = nil
        let shown = detachFromView()
        defer { reattach(shown) }
        for swap in swaps {
            let index = document.index(for: swap.old)
            guard index != NSNotFound, index < document.pageCount else { continue }
            for annotation in swap.moved {
                swap.old.removeAnnotation(annotation)
                swap.new.addAnnotation(annotation)
            }
            Self.swap(in: document, at: index, with: swap.new)
        }
        pagesReplaced()
        record(.replaced(swaps))
    }

    private static func swap(in document: PDFDocument, at index: Int, with page: PDFPage) {
        document.insert(page, at: index)
        document.removePage(at: index + 1)
    }

    /// Takes the document out of the page view while pages are swapped, and returns the page index shown. PDFView
    /// crashes in its layout when pages are swapped under it after a search has run on the document.
    private func detachFromView() -> Int {
        let index = pageIndex
        pdfView?.document = nil
        return index
    }

    private func reattach(_ index: Int) {
        guard let pdfView, let document else { return }
        pdfView.document = document
        if let page = document.page(at: min(index, max(0, document.pageCount - 1))) { pdfView.go(to: page) }
    }

    private func restore(_ swaps: [PageSwap]) {
        guard let document else { return }
        let shown = detachFromView()
        defer { reattach(shown) }
        for swap in swaps.reversed() {
            let index = document.index(for: swap.new)
            guard index != NSNotFound, index < document.pageCount else { continue }
            Self.swap(in: document, at: index, with: swap.old)
            for annotation in swap.moved {
                swap.new.removeAnnotation(annotation)
                swap.old.addAnnotation(annotation)
            }
        }
        pagesReplaced()
    }

    /// The fields and the view after pages were swapped.
    private func pagesReplaced() {
        prepareFields()
        pdfView?.layoutDocumentView()
        syncPage()
    }

    // MARK: Saving

    /// Why the edits are not in the file: it was changed by another app or device since it was read, or it
    /// can't be reached. While set, nothing is saved automatically; the edits stay in memory.
    enum SaveProblem: Equatable { case changedElsewhere, unreachable }

    private(set) var saveProblem: SaveProblem?
    /// The question about `saveProblem` is shown.
    var showSaveProblem = false
    /// Where copies of files are kept while they are overwritten in place. Tests use their own folder.
    @ObservationIgnored var recovery: Recovery? = .shared
    /// Writes one at a time and keeps the baseline: the file as it was last read or written here.
    @ObservationIgnored private let channel = SaveChannel()
    @ObservationIgnored private let savesInBackground: Bool
    /// The newest bytes waiting to be written in the background. A later edit replaces them (only the newest state
    /// matters), so a burst of edits becomes one or two writes, in order.
    @ObservationIgnored private var queuedData: Data?
    @ObservationIgnored private var writer: Task<Void, Never>?

    private func job(_ data: Data, force: Bool) -> SaveChannel.Job {
        let atomic = PDFOperations.isInsideFolder(url, URL.documentsDirectory)
        // Files in PDFoundry's folder are swapped in whole; only overwrites need a recovery copy.
        return SaveChannel.Job(data: data, url: url, atomic: atomic, recovery: atomic ? nil : recovery, force: force)
    }

    /// Writes now, on the calling thread, after any write in progress (explicit actions that need the result:
    /// Protect, Remove Password, Revert, Replace). Anything queued is dropped: this write holds the newest state.
    private func writeNow(_ data: Data, force: Bool = false) -> SaveChannel.Outcome {
        // The host writes the file; the model never does.
        guard hostOnEdit == nil else { return .failed }
        queuedData = nil
        let task = backgroundGuard.begin {}
        defer { task.finish() }
        return channel.write(job(data, force: force))
    }

    /// Waits until every queued save has been written.
    func saved() async {
        while let writer { await writer.value }
    }

    private func report(_ problem: SaveProblem) {
        saveProblem = problem
        showSaveProblem = true
    }

    /// The document's bytes as they are saved: with the password, if there is one.
    private var currentData: Data? {
        guard let document, let data = document.dataRepresentation(options: PDFOperations.writeOptions(password: password)) else { return nil }
        return PDFOperations.keepingInfo(of: document, in: data, password: password)
    }

    /// The bytes a save writes: the document as it is now, with the password, if there is one. A host that saves
    /// (`.host`) writes these.
    func documentData() -> Data? {
        currentData
    }

    /// Applies a write's result. Returns whether the file was written.
    @discardableResult
    private func apply(_ outcome: SaveChannel.Outcome) -> Bool {
        switch outcome {
        case .written:
            canRevert = original != nil
            return true
        case .changed:
            queuedData = nil
            report(.changedElsewhere)
        case .missing:
            queuedData = nil
            report(.unreachable)
        case .failed:
            queuedData = nil
            errorMessage = "This file can't be changed where it is. You can save a copy in PDFoundry instead."
        }
        return false
    }

    /// Writes the document to the file it was opened from. Called after every change.
    /// In the app the write is queued and done away from the main thread (true means queued); its result shows up
    /// as `errorMessage` or `saveProblem`. Otherwise returns false when the file was not written: with
    /// `errorMessage` set when it couldn't be, or with `saveProblem` set when it was changed elsewhere or can't be
    /// reached (later saves then wait for the user).
    @discardableResult
    func save() -> Bool {
        guard document != nil, canEdit else { return true }
        if let hostOnEdit {
            hostOnEdit()
            return true
        }
        guard saveProblem == nil else { return false }
        // Made here: the document is only touched on the main thread.
        guard let data = currentData else {
            errorMessage = "This file can't be changed where it is. You can save a copy in PDFoundry instead."
            return false
        }
        guard savesInBackground else { return apply(writeNow(data)) }
        queuedData = data
        startDraining()
        return true
    }

    /// Asks the system for time to finish a save when the app leaves the foreground. Tests use a stand-in.
    @ObservationIgnored var backgroundGuard: BackgroundGuard = AppBackgroundGuard()
    /// The system ran out of background time: no new write is started until the app comes back.
    @ObservationIgnored private var timeIsUp = false

    private func startDraining() {
        guard writer == nil, queuedData != nil else { return }
        writer = Task { await drainQueue() }
    }

    /// The app is leaving the foreground (or coming back): a field still being typed in is taken, and the newest
    /// waiting bytes are written now, under a background task.
    func flushSaves() {
        syncFields()
        startDraining()
    }

    /// Saves now and returns whether the file was written, for actions that need to know (Protect, Remove
    /// Password). Waits for a background write in progress first.
    @discardableResult
    func saveNow() -> Bool {
        guard document != nil, canEdit else { return true }
        if let hostOnEdit {
            hostOnEdit()
            return true
        }
        guard saveProblem == nil else { return false }
        guard let data = currentData else {
            errorMessage = "This file can't be changed where it is. You can save a copy in PDFoundry instead."
            return false
        }
        return apply(writeNow(data))
    }

    /// Writes the queued bytes one batch after another, away from the main thread, until none are left or a
    /// write didn't go through.
    private func drainQueue() async {
        // Held until the queue is empty, so iOS doesn't suspend the app half way through overwriting a file.
        timeIsUp = false
        let task = backgroundGuard.begin { [weak self] in self?.timeIsUp = true }
        defer { task.finish() }
        while !timeIsUp, let data = queuedData, saveProblem == nil {
            queuedData = nil
            let outcome = await channel.writeInBackground(job(data, force: false))
            guard apply(outcome) else { break }
        }
        writer = nil
    }

    /// Protect from the Tools tab while this reader shows the file: the reader's own document is written with the
    /// password, through the same check as every save, so a version changed elsewhere is never overwritten.
    func protectFromTools(password newPassword: String) throws {
        guard let document, !document.isEncrypted, password == nil else { throw PDFoundryError.alreadyProtected(title) }
        guard canEdit else { throw PDFoundryError.limitedAccess(title) }
        guard protect(with: newPassword) else {
            if saveProblem == .changedElsewhere { throw PDFoundryError.changedElsewhere(title) }
            errorMessage = nil
            throw PDFoundryError.writeFailed
        }
    }

    /// Replace: writes the edits over the version changed elsewhere, which is lost.
    @discardableResult
    func replaceSource() -> Bool {
        syncFields()
        guard document != nil, canEdit, let data = currentData else { return false }
        guard case .written = writeNow(data, force: true) else {
            errorMessage = "This file can't be changed where it is. You can save a copy in PDFoundry instead."
            return false
        }
        saveProblem = nil
        showSaveProblem = false
        canRevert = original != nil
        return true
    }

    /// Try Again, for a file that couldn't be reached.
    func retrySave() {
        saveProblem = nil
        showSaveProblem = false
        save()
    }

    /// Reload: drops the edits and shows the file as it is now. Undo and Redo start again, and Revert goes back
    /// to this version.
    func reloadFromSource() async {
        let data = await Self.coordinatedData(at: url)
        guard let data, let loaded = PDFDocument(data: data) else {
            report(.unreachable)
            return
        }
        if loaded.isEncrypted, loaded.isLocked, let password { _ = loaded.unlock(withPassword: password) }
        let keeps = loaded.isEncrypted && !loaded.isLocked && loaded.permissionsStatus == .owner
        setPassword(keeps ? password : nil)
        openedPassword = keeps ? password : nil
        cancelMode()
        selectedAnnotation = nil
        pendingRedactions = [:]
        clearHistory()
        original = data
        canRevert = false
        queuedData = nil
        channel.setBaseline(FileBaseline(data: data, stamp: FileStamp.read(url)))
        saveProblem = nil
        showSaveProblem = false
        adopt(loaded)
        pdfView?.document = loaded
        syncPage()
    }

    /// Save a Copy: the edited document was written to `copy` (in PDFoundry), and the reader carries on there.
    /// The original file is not touched.
    func continueOn(_ copy: URL) {
        url = copy
        access = FileAccess(copy)
        let data = try? Data(contentsOf: copy)
        queuedData = nil
        channel.setBaseline(data.map { FileBaseline(data: $0, stamp: FileStamp.read(copy)) })
        original = data
        canRevert = false
        saveProblem = nil
        showSaveProblem = false
    }

    /// Puts the file back as it was when it was opened, and shows it. A password set here since then stays: the
    /// original contents are written with it (as on Android), so Revert never quietly unprotects a file.
    @discardableResult
    func revertToOriginal() -> Bool {
        guard let original, canRevert, !askAboutRedactions(before: .revert),
              let restored = PDFDocument(data: original) else { return false }
        // Cleared before writing: an unfinished drag must not be saved over the original afterwards.
        selectedAnnotation = nil
        let keep = restored.isEncrypted ? nil : password
        // The original bytes exactly, unless a password set since must be kept.
        let data = keep.map { restored.dataRepresentation(options: PDFOperations.writeOptions(password: $0)) } ?? original
        guard let data else {
            errorMessage = "The original couldn't be put back."
            return false
        }
        switch writeNow(data) {
        case .written:
            break
        case .changed:
            report(.changedElsewhere)
            return false
        case .missing:
            report(.unreachable)
            return false
        case .failed:
            errorMessage = "The original couldn't be put back."
            return false
        }
        // The original may be encrypted (the file was protected when it was opened) or plain. The reader follows the
        // file: unlocked with the password it was opened with, or the one kept from this session, or none.
        if restored.isEncrypted {
            if restored.isLocked, let openedPassword { _ = restored.unlock(withPassword: openedPassword) }
            setPassword(restored.permissionsStatus == .owner ? openedPassword : nil)
        } else {
            setPassword(keep)
        }
        cancelMode()
        selectedAnnotation = nil
        clearHistory()
        canRevert = false
        adopt(restored)
        pdfView?.document = restored
        syncPage()
        return true
    }

    // MARK: Contents

    /// One entry of the document's table of contents.
    struct OutlineEntry: Identifiable {
        let id = UUID()
        let label: String
        let page: PDFPage?
        let pageIndex: Int?
        /// Nil when the entry has no children, so a list shows no disclosure arrow.
        let children: [OutlineEntry]?
    }

    /// The document's embedded outline. Empty when it has none: the reader then offers no Contents.
    private(set) var outline: [OutlineEntry] = []

    private func readOutline() {
        guard let document, !document.isLocked, let root = document.outlineRoot else {
            outline = []
            return
        }
        outline = Self.entries(of: root, in: document, depth: 0)
    }

    private static func entries(of item: PDFOutline, in document: PDFDocument, depth: Int) -> [OutlineEntry] {
        // A broken file could nest without end; real outlines are a few levels deep.
        guard depth < 32 else { return [] }
        return (0..<item.numberOfChildren).compactMap { index in
            guard let child = item.child(at: index) else { return nil }
            let page = child.destination?.page ?? (child.action as? PDFActionGoTo)?.destination.page
            let found = page.map { document.index(for: $0) }
            let children = entries(of: child, in: document, depth: depth + 1)
            let label = (child.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return OutlineEntry(label: label.isEmpty ? "Untitled" : label, page: page,
                                pageIndex: found == NSNotFound ? nil : found, children: children.isEmpty ? nil : children)
        }
    }

    func go(to entry: OutlineEntry) {
        guard let page = entry.page, let pdfView else { return }
        pdfView.go(to: page)
        syncPage()
    }

    // MARK: Document Info

    var info: DocumentInfo {
        DocumentInfo(url: url, document: document, savedSize: (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize)
    }

    /// Saves the editable information as one Undo step. Empty fields remove their entry; every other entry of
    /// the document's information is kept.
    func setInfo(_ editable: DocumentInfo.Editable) {
        guard canEdit, let document else { return }
        let before = document.documentAttributes ?? [:]
        let after = DocumentInfo.attributes(before, setting: editable)
        guard DocumentInfo.Editable(after) != DocumentInfo.Editable(before) else { return }
        document.documentAttributes = after
        record(.info(before))
    }

    // MARK: Crop

    /// Crops the pages at `pages` to `rect`, given as a fraction of the whole page as it is shown (top left
    /// origin, rotation applied), as one Undo step. The crop box is set in each page's own coordinates.
    func crop(pages: [Int], toDisplay rect: CGRect) {
        guard canEdit, let document else { return }
        var before: [(PDFPage, CGRect)] = []
        for index in pages {
            guard let page = document.page(at: index) else { continue }
            let box = CropMath.pageRect(fromDisplay: rect, mediaBox: page.bounds(for: .mediaBox), rotation: page.rotation)
            guard box.width >= 1, box.height >= 1, box != page.bounds(for: .cropBox) else { continue }
            before.append((page, page.bounds(for: .cropBox)))
            page.setBounds(box, for: .cropBox)
        }
        guard !before.isEmpty else { return }
        pdfView?.layoutDocumentView()
        record(.cropped(before))
    }

    /// Reset Crop: the pages show their whole media box again, as one Undo step.
    func resetCrop(pages: [Int]) {
        guard canEdit, let document else { return }
        var before: [(PDFPage, CGRect)] = []
        for index in pages {
            guard let page = document.page(at: index) else { continue }
            let media = page.bounds(for: .mediaBox)
            guard page.bounds(for: .cropBox) != media else { continue }
            before.append((page, page.bounds(for: .cropBox)))
            page.setBounds(media, for: .cropBox)
        }
        guard !before.isEmpty else { return }
        pdfView?.layoutDocumentView()
        record(.cropped(before))
    }

    #if os(iOS)
    /// The document as it is now, in a temporary file for sharing (a file opened in place can't be shared by its own address).
    func temporaryCopy() -> URL? {
        guard let document else { return nil }
        let folder = FileManager.default.temporaryDirectory.appending(path: "Share-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appending(path: title + ".pdf")
        if password != nil {
            // Shared with the same password as the file.
            return document.write(to: copy, withOptions: PDFOperations.writeOptions(password: password)) ? copy : nil
        }
        if document.isEncrypted && !canEdit {
            // Writing the open document would save it without its password, so the file itself is shared, byte for
            // byte. It is read-only here, so the file is the document as shown.
            if (try? FileManager.default.copyItem(at: url, to: copy)) != nil { return copy }
            return (try? original?.write(to: copy)) != nil ? copy : nil
        }
        return document.write(to: copy) ? copy : nil
    }
    #endif

    func show(hint text: String, for duration: Duration = .seconds(2.5)) {
        hint = text
        hintTask?.cancel()
        hintTask = Task {
            try? await Task.sleep(for: duration)
            if !Task.isCancelled { hint = nil }
        }
    }

    // MARK: Output

    #if os(iOS)
    func printDocument() {
        guard UIPrintInteractionController.isPrintingAvailable else { return }
        let controller = UIPrintInteractionController.shared
        let info = UIPrintInfo(dictionary: nil)
        info.jobName = title
        info.outputType = .general
        controller.printInfo = info
        // Handed over as bytes in memory: no temporary file is left on disk.
        controller.printingItem = document?.dataRepresentation() ?? url
        controller.present(animated: true)
    }

    func showSearch() {
        pdfView?.findInteraction.presentFindNavigator(showingReplace: false)
    }
    #endif
}

#if os(macOS)
// MARK: Page organizer (Mac)

extension ReaderModel {
    /// Every page in order, with its rotation.
    fileprivate var pageLayout: [(PDFPage, Int)] {
        guard let document else { return [] }
        return (0..<document.pageCount).compactMap { document.page(at: $0) }.map { ($0, $0.rotation) }
    }

    /// Puts exactly `layout`'s pages in `document`, in that order, with those rotations.
    fileprivate static func arrange(_ document: PDFDocument, as layout: [(PDFPage, Int)]) {
        for (index, (page, _)) in layout.enumerated() {
            let current = document.index(for: page)
            guard current != index else { continue }
            if current != NSNotFound, current < document.pageCount { document.removePage(at: current) }
            document.insert(page, at: min(index, document.pageCount))
        }
        while document.pageCount > layout.count { document.removePage(at: document.pageCount - 1) }
        for (page, rotation) in layout where page.rotation != rotation { page.rotation = rotation }
    }

    /// Runs `change` with the document out of the page view (PDFView can crash in its layout when pages change
    /// under it after a search; search highlights point at the old pages, so they go), then shows the same page
    /// again, or the one now in its place, and reads the fields and the outline again.
    fileprivate func arrangePages(_ change: (PDFDocument) -> Void) {
        guard let document else { return }
        let view = pdfView
        let shownPage = view?.currentPage
        let shownIndex = pageIndex
        view?.highlightedSelections = nil
        view?.clearSelection()
        view?.document = nil
        change(document)
        if let view {
            view.document = document
            if let shownPage, document.index(for: shownPage) != NSNotFound {
                view.go(to: shownPage)
            } else if let page = document.page(at: min(shownIndex, max(0, document.pageCount - 1))) {
                view.go(to: page)
            }
        }
        prepareFields()
        readOutline()
        pageCount = document.pageCount
        pdfView?.layoutDocumentView()
        syncPage()
    }

    /// Changes the pages (their order, which pages there are, their rotation) as one Undo step, and saves. Returns
    /// false when nothing changed, or when it can't be done: the document can't be edited, the change would leave
    /// no page, or redaction boxes are waiting (they are kept by page number, so the caller asks about them first).
    @discardableResult
    func changePages(_ change: (PDFDocument) -> Void) -> Bool {
        guard canEdit, let document, pendingRedactionCount == 0, mode == .reading else { return false }
        syncFields()
        selectedAnnotation = nil
        let before = pageLayout
        var changed = false
        arrangePages { document in
            change(document)
            if document.pageCount == 0 {
                Self.arrange(document, as: before)
                return
            }
            let after = (0..<document.pageCount).compactMap { document.page(at: $0) }
            changed = after.count != before.count
                || zip(after, before).contains { $0 !== $1.0 || $0.rotation != $1.1 }
        }
        guard changed, document.pageCount > 0 else { return false }
        record(.pages(before))
        return true
    }
}
#endif

