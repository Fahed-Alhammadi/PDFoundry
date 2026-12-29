import Observation
import PDFKit
import PencilKit
import SwiftUI
import UIKit

/// Something waiting to be positioned on a page: a signature, a check or cross, or typed text.
struct Placement {
    enum Content {
        case image(PlatformImage)
        /// Set in lines when it was typed. It keeps those lines, however large it is made.
        case text(TypedTextLayout)
    }

    let content: Content
    /// Width divided by height.
    let aspect: CGFloat
    /// The size it starts with on the page, in points; nil for a signature, which starts as large as suits the screen.
    var pageSize: CGSize?
    /// The page view's scale when `rect` was set, so it keeps its size on the page while the page is zoomed.
    var scale: CGFloat?
    /// The frame in the reader's coordinate space. Zero until the overlay lays it out.
    var rect: CGRect = .zero
}

struct AnnotationSelection {
    let annotation: PDFAnnotation
    let page: PDFPage
    /// Marks that are deleted with it: the other lines of a highlight from an older version.
    var others: [PDFAnnotation] = []

    /// Around all of it, in page space.
    var bounds: CGRect { others.reduce(annotation.bounds) { $0.union($1.bounds) } }

    var title: String {
        switch annotation.type ?? "" {
        case "Highlight": "Highlight"
        case "Underline": "Underline"
        case "StrikeOut": "Strikethrough"
        case "FreeText": "Text"
        case "Stamp": typed == nil ? "Signature or Drawing" : "Text"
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
    /// What was typed, if the mark is typed text.
    var typed: TypedText? { TypedText(annotation) }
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
    /// `marking`: one finger marks the text it is dragged over.
    enum Mode { case reading, drawing, placing, shaping, commenting, marking }
    /// The group of tools the bottom bar shows. It stays as it is while a tool draws or places something, so
    /// the bar comes back to the same tools afterwards (signing two places is one tap each). `redact`: boxes are
    /// dragged over the page and applied together.
    enum ToolMode { case none, markup, fillSign, redact }

    /// The file the reader was opened for, which is what the Documents tab's navigation knows it by.
    private(set) var openedURL: URL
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
    /// Something that couldn't be done, told once. Edits that aren't in the file are a `saveProblem` instead.
    var errorMessage: String?
    private(set) var errorTitle = ""

    func fail(_ title: String, _ message: String) {
        errorTitle = title
        errorMessage = message
    }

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
        /// A mark taken off a page and another put in its place (typed text that was edited).
        case exchanged(page: PDFPage, out: PDFAnnotation, in: PDFAnnotation)
        /// Comment text edited, with the text from before.
        case edited(PDFAnnotation, String)
        /// Pages replaced by new ones (redaction, Make Searchable), with where links led before.
        case replaced([PageSwap], PageArrangement)
        /// Pages moved, turned, added or deleted, with the arrangement from before.
        case pages(PageArrangement)
        /// Pages cropped, with their crop boxes from before.
        case cropped([(PDFPage, CGRect)])
        /// The document's information (title, author…) changed, with all of it from before.
        case info([AnyHashable: Any])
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
    var viewportTick = 0 {
        didSet { if mode == .placing { rescalePlacement() } }
    }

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

    /// Changes are taken now: not in a read-only document, and not while Apply makes redacted pages.
    private var mayEdit: Bool { canEdit && !isRedacting }

    /// Does no work: SwiftUI may create a model more than once for the same screen. `load` reads the file.
    /// `savesInBackground`: autosaves write the file away from the main thread, one after another (the app). Tests
    /// that read the file straight after an edit pass false, so each save is finished when the edit returns.
    init(url: URL, savesInBackground: Bool = true) {
        self.url = url
        openedURL = url
        self.savesInBackground = savesInBackground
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
        guard mayEdit, password == nil, !newPassword.isEmpty else { return false }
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
        guard mayEdit, let old = password, !askAboutRedactions(before: .removePassword) else { return false }
        selectedAnnotation = nil
        syncFields()
        guard let document else { return false }
        let plain: PDFDocument
        do {
            plain = document.isEncrypted ? try PDFOperations.unencrypted(document) : document
        } catch {
            fail("Couldn't Remove the Password", error.localizedDescription)
            return false
        }
        let index = pageIndex
        let previous = self.document
        self.document = plain
        setPassword(nil)
        guard saveNow() else {
            self.document = previous
            setPassword(old)
            errorTitle = "Couldn't Remove the Password"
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

    /// The page that was gone to. It stays the page shown until the user scrolls, also when it can't come to the top (the last
    /// pages of a document).
    @ObservationIgnored private var chosenIndex: Int?

    /// Finds the page that is shown. `scrolled`: a finger is scrolling.
    func syncPage(scrolled: Bool = false) {
        guard let document, let page = pdfView?.currentPage else { return }
        if scrolled || !isChosenPageSeen { chosenIndex = nil }
        let index = chosenIndex ?? shownIndex ?? document.index(for: page)
        if pageIndex != index { pageIndex = index }
        if pageCount != document.pageCount { pageCount = document.pageCount }
    }

    /// False once a link, a search result or anything else has gone elsewhere.
    private var isChosenPageSeen: Bool {
        guard let chosenIndex, let view = pdfView as? ReaderPDFView, let page = document?.page(at: chosenIndex) else { return true }
        return view.convert(page.bounds(for: .cropBox), from: page).intersects(view.clearArea)
    }

    func leaveChosenPage() {
        chosenIndex = nil
        syncPage()
    }

    /// The page most of which is seen between the bars; of pages seen equally the first, or the last page of all at the end
    /// of the document. (PDFView takes the page in the middle of the screen, so a document of short pages opened on page 2.)
    private var shownIndex: Int? {
        guard let view = pdfView as? ReaderPDFView, let document, view.window != nil else { return nil }
        let area = view.clearArea
        let pages = view.visiblePages.compactMap { page -> (index: Int, seen: CGFloat, whole: CGFloat)? in
            let frame = view.convert(page.bounds(for: .cropBox), from: page), seen = frame.intersection(area)
            let index = document.index(for: page)
            guard !seen.isNull, index < document.pageCount else { return nil }
            return (index, seen.width * seen.height, frame.width * frame.height)
        }.sorted { $0.index < $1.index }
        guard let most = pages.map(\.seen).max(), most > 0, let first = pages.first, let last = pages.last else { return nil }
        if last.index == document.pageCount - 1, last.seen >= last.whole * 0.98, first.index > 0 || first.seen < first.whole * 0.98 { return last.index }
        return pages.first { $0.seen >= most * 0.98 }?.index
    }

    /// The document opens on the page last read. A page that no longer exists is the last one.
    func open(atPage index: Int) {
        startIndex = nil
        go(toPage: min(index, pageCount - 1))
    }

    // MARK: Text markup

    /// The markup tool that is on: what it adds, and in which colour.
    private(set) var marker: (type: PDFAnnotationSubtype, color: PlatformColor)?

    /// Marks the selected text. With nothing selected, the tool stays on and marks the text a finger is dragged over,
    /// until Done.
    func markup(_ type: PDFAnnotationSubtype, color: PlatformColor) {
        if markSelection(type, color: color) { return }
        selectedAnnotation = nil
        marker = (type, color)
        mode = .marking
    }

    /// One mark for each page the selection is on, over all of its lines there, so it is deleted as one.
    @discardableResult
    private func markSelection(_ type: PDFAnnotationSubtype, color: PlatformColor) -> Bool {
        guard let selection = pdfView?.currentSelection, !(selection.string ?? "").isEmpty else { return false }
        var pages: [PDFPage] = []
        var lines: [ObjectIdentifier: [CGRect]] = [:]
        for line in selection.selectionsByLine() {
            for page in line.pages {
                let bounds = line.bounds(for: page)
                guard !bounds.isEmpty else { continue }
                if lines[ObjectIdentifier(page)] == nil { pages.append(page) }
                lines[ObjectIdentifier(page), default: []].append(bounds)
            }
        }
        let added = pages.map { page in
            let annotation = Annotations.markup(type, over: lines[ObjectIdentifier(page)] ?? [], color: color)
            page.addAnnotation(annotation)
            return (page, annotation)
        }
        pdfView?.clearSelection()
        hasSelection = false
        commit(added)
        return true
    }

    /// Selects the text between two points of the page view, while the markup tool is dragged over it.
    func dragMarker(from: CGPoint, to: CGPoint) {
        guard let pdfView, let document, let first = pdfView.page(for: from, nearest: true),
              let last = pdfView.page(for: to, nearest: true) else { return }
        let selection = document.selection(from: first, at: pdfView.convert(from, to: first), to: last, at: pdfView.convert(to, to: last))
        // PDFKit takes the nearest text, however far away it is.
        let dragged = CGRect(x: min(from.x, to.x), y: min(from.y, to.y), width: abs(to.x - from.x), height: abs(to.y - from.y)).insetBy(dx: -8, dy: -8)
        let isOverText = selection?.selectionsByLine().contains { line in
            line.pages.contains { pdfView.convert(line.bounds(for: $0), from: $0).intersects(dragged) }
        } ?? false
        pdfView.currentSelection = isOverText ? selection : nil
    }

    /// The finger is lifted: the text it was dragged over is marked. The tool stays on for the next one.
    func finishMarker(from: CGPoint, to: CGPoint) {
        guard mode == .marking, let marker else { return }
        dragMarker(from: from, to: to)
        if !markSelection(marker.type, color: marker.color) {
            show(hint: "There's no text there. For a scanned page, use More › Make Searchable first.", for: .seconds(4))
        }
    }

    var markerHint: String {
        let name = switch marker?.type {
        case .underline: "underline"
        case .strikeOut: "strike through"
        default: "highlight"
        }
        return "Drag over text to \(name) it. Scroll with two fingers."
    }

    // MARK: Placement (signatures and text)

    func beginPlacing(signature image: PlatformImage) {
        guard image.size.height > 0 else { return }
        placement = Placement(content: .image(image), aspect: image.size.width / image.size.height)
        mode = .placing
    }

    /// Places typed text. It starts at its own size on the page, whatever its length.
    func beginPlacing(text: String, size: CGFloat = 12, color: TypedText.Ink = .black) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let typed = TypedText(text: trimmed, size: size, color: color)
        let layout = layout(typed, on: startPage)
        placement = Placement(content: .text(layout), aspect: layout.size.width / layout.size.height, pageSize: layout.size)
        mode = .placing
    }

    /// Lines wrap before they are wider than the page.
    private func layout(_ typed: TypedText, on page: PDFPage?) -> TypedTextLayout {
        TypedTextLayout(typed, width: page.map { max(100, PageImage.displayedSize(of: $0).width - 24) } ?? .greatestFiniteMagnitude)
    }

    /// How high a check or cross starts on the page, in points: as the boxes and letters of most forms.
    static let markHeight: CGFloat = 14

    /// The box initials start in, as parts of the page's width: well below a signature, which starts about half as wide as the page.
    static let initialsBox = CGSize(width: 0.18, height: 0.09)

    /// Places initials, like a signature.
    func beginPlacing(initials image: PlatformImage) {
        beginPlacing(signature: image)
        guard let aspect = placement?.aspect, let page = startPage else { return }
        let width = PageImage.displayedSize(of: page).width
        let height = min(width * Self.initialsBox.height, width * Self.initialsBox.width / max(aspect, 0.01))
        placement?.pageSize = CGSize(width: height * aspect, height: height)
    }

    /// Places a Check or Cross, like a signature.
    func beginPlacing(mark: Mark) {
        beginPlacing(signature: mark.image())
        guard let aspect = placement?.aspect else { return }
        placement?.pageSize = CGSize(width: Self.markHeight * aspect, height: Self.markHeight)
    }

    /// The page in the middle of the screen.
    private var startPage: PDFPage? {
        guard let pdfView else { return document?.page(at: pageIndex) }
        return pdfView.page(for: CGPoint(x: pdfView.bounds.midX, y: pdfView.bounds.midY), nearest: true)
    }

    /// Points on the screen for one point of the page.
    private func scale(of page: PDFPage) -> CGFloat {
        (pdfView?.convert(CGRect(x: 0, y: 0, width: 100, height: 100), from: page).width ?? 100) / 100
    }

    /// What the item to place is kept in, from the moment the screen turns until the page was fitted to it.
    @ObservationIgnored private var placementArea: CGRect?

    /// Puts the item to place in the middle of what is seen of the page, beside the last one. `size` is the page view's.
    func layPlacement(in size: CGSize, insets: UIEdgeInsets = .zero) {
        guard let placement, placement.rect.isEmpty else { return }
        let screen = CGRect(origin: .zero, size: size).inset(by: insets)
        var area = screen
        var scale: CGFloat?
        if let pdfView, let page = startPage {
            let shown = pdfView.convert(page.bounds(for: .cropBox), from: page).intersection(screen)
            if !shown.isNull, shown.height >= 40, shown.width >= 40 { area = shown }
            scale = self.scale(of: page)
        }
        let usual = PlacementOverlay.startSize(aspect: placement.aspect, in: area.size)
        var start = placement.pageSize.map { CGSize(width: $0.width * (scale ?? 1), height: $0.height * (scale ?? 1)) } ?? usual
        // On a page zoomed far in, initials would be wider than the screen, with the resize handle out of reach.
        if case .image = placement.content, start.width > usual.width { start = usual }
        self.placement?.rect = PlacementOverlay.startRect(start, in: area, avoiding: lastPlacedRect)
        self.placement?.scale = scale
    }

    /// The screen was turned or the window resized: an item that would be outside `area` moves into it, and one too large for it
    /// gets smaller, so the handle that resizes it stays in reach.
    func keepPlacement(inside area: CGRect) {
        placementArea = area
        guard let rect = placement?.rect, !rect.isEmpty, !area.isEmpty else { return }
        placement?.rect = Self.kept(rect, inside: area, keepsShape: true)
    }

    /// From here on the item stays where the user puts it, however the page is zoomed.
    func placementMovedByHand() { placementArea = nil }

    /// The page view was zoomed: the item to place keeps its size on the page.
    private func rescalePlacement() {
        guard let placement, let old = placement.scale, !placement.rect.isEmpty, let page = startPage else { return }
        let now = scale(of: page)
        guard old > 0, abs(now / old - 1) > 0.001 else { return }
        let size = CGSize(width: placement.rect.width * now / old, height: placement.rect.height * now / old)
        self.placement?.rect = CGRect(x: placement.rect.midX - size.width / 2, y: placement.rect.midY - size.height / 2, width: size.width, height: size.height)
        self.placement?.scale = now
        // The page view fits the page to a turned screen after the screen has turned.
        if let placementArea {
            keepPlacement(inside: placementArea)
            self.placementArea = nil
        }
    }

    /// Moves the item to place by `delta` screen points, or makes it `factor` times as large around its middle, within `size`.
    func nudgePlacement(_ delta: CGSize = .zero, factor: CGFloat = 1, in size: CGSize) {
        guard let rect = placement?.rect, !rect.isEmpty else { return }
        placement?.rect = Self.kept(Self.nudged(rect, delta, factor: factor), inside: CGRect(origin: .zero, size: size), keepsShape: true)
    }

    private static func nudged(_ rect: CGRect, _ delta: CGSize, factor: CGFloat) -> CGRect {
        CGRect(x: rect.midX - rect.width * factor / 2 + delta.width, y: rect.midY - rect.height * factor / 2 + delta.height,
               width: rect.width * factor, height: rect.height * factor)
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
        // Kept on the page: part of the screen beside a short page is empty.
        let bounds = Self.kept(pdfView.convert(placement.rect, to: page).standardized, inside: page.bounds(for: .cropBox), keepsShape: true)
        lastPlacedRect = placement.rect

        switch placement.content {
        case .image(let image):
            if let annotation = PDFOperations.stamp(image, on: page, bounds: bounds) {
                commit([(page, annotation)])
            }
        case .text(let layout):
            // As large as it was made on the screen, in the lines seen there.
            let shown = page.rotation % 180 == 0 ? bounds.size : CGSize(width: bounds.height, height: bounds.width)
            let factor = min(shown.width / layout.size.width, shown.height / layout.size.height)
            let size = abs(factor - 1) > 0.01 ? max(1, (layout.typed.size * factor * 10).rounded() / 10) : layout.typed.size
            let annotation = TypedTextAnnotation(layout, size: size, bounds: bounds, turn: page.rotation)
            page.addAnnotation(annotation)
            commit([(page, annotation)])
        }
    }

    /// The typed text being changed, shown in the text sheet.
    var editedText: AnnotationSelection?

    /// Changes placed text as one Undo step. It keeps its top left corner, as the page is shown, and stands upright.
    func updateText(_ mark: AnnotationSelection, to typed: TypedText) {
        let page = mark.page
        guard mayEdit, let old = mark.typed, old != typed, !typed.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              page.annotations.contains(where: { $0 === mark.annotation }) else { return }
        selectedAnnotation = nil
        let shown = PageStamps.shownTransform(of: page)
        let before = mark.annotation.bounds.applying(shown).standardized
        let layout = layout(typed, on: page)
        let after = Self.kept(CGRect(x: before.minX, y: before.maxY - layout.size.height, width: layout.size.width, height: layout.size.height),
                              inside: CGRect(origin: .zero, size: PageImage.displayedSize(of: page)), keepsShape: true)
        let annotation = TypedTextAnnotation(layout, bounds: after.applying(shown.inverted()).standardized, turn: page.rotation)
        Annotations.tag(annotation)
        page.removeAnnotation(mark.annotation)
        page.addAnnotation(annotation)
        record(.exchanged(page: page, out: mark.annotation, in: annotation))
        selectedAnnotation = AnnotationSelection(annotation: annotation, page: page)
    }

    // MARK: Drawing

    /// From the drawing's own space to the page view: it changes while the page is scrolled or zoomed under the drawing.
    @ObservationIgnored var drawingTransform = CGAffineTransform.identity
    /// Undo and Redo of single strokes, while drawing.
    @ObservationIgnored weak var strokeUndo: UndoManager?
    private(set) var canUndoStroke = false
    private(set) var canRedoStroke = false

    func beginDrawing() {
        selectedAnnotation = nil
        drawing = PKDrawing()
        drawingTransform = .identity
        mode = .drawing
        strokesChanged()
    }

    func strokesChanged() {
        canUndoStroke = strokeUndo?.canUndo ?? false
        canRedoStroke = strokeUndo?.canRedo ?? false
    }

    func undoStroke() {
        strokeUndo?.undo()
        strokesChanged()
    }

    func redoStroke() {
        strokeUndo?.redo()
        strokesChanged()
    }

    /// Adds the drawing, one mark for each page it was drawn on, as one Undo step.
    func commitDrawing() {
        defer { cancelMode() }
        guard let pdfView, let document, !drawing.strokes.isEmpty else { return }
        var strokes: [Int: [PKStroke]] = [:]
        for stroke in drawing.strokes {
            let box = stroke.renderBounds.applying(drawingTransform)
            guard let page = pdfView.page(for: CGPoint(x: box.midX, y: box.midY), nearest: true) else { continue }
            strokes[document.index(for: page), default: []].append(stroke)
        }
        commit(strokes.sorted { $0.key < $1.key }.compactMap { index, strokes in
            document.page(at: index).flatMap { page in Self.stamp(PKDrawing(strokes: strokes), on: page, in: pdfView, transform: drawingTransform).map { (page, $0) } }
        })
    }

    private static func stamp(_ drawing: PKDrawing, on page: PDFPage, in view: PDFView, transform: CGAffineTransform) -> PDFAnnotation? {
        let rect = drawing.bounds.insetBy(dx: -4, dy: -4)
        let bounds = view.convert(rect.applying(transform), to: page).standardized
        // Four pixels for each point of the page, as signatures have, also when the page was zoomed out to draw.
        let longest = max(rect.width, rect.height, 1)
        let scale = min(max(3, 4 * max(bounds.width, bounds.height) / longest), max(3, 4000 / longest))
        var image = PlatformImage()
        // Render with light traits so black ink stays black on the white page in Dark Mode.
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            image = drawing.image(from: rect, scale: scale)
        }
        return PDFOperations.stamp(image, on: page, bounds: bounds)
    }

    func cancelMode() {
        if mode == .marking { pdfView?.clearSelection() }
        mode = .reading
        placement = nil
        placementArea = nil
        marker = nil
        drawing = PKDrawing()
        boxDraft = nil
    }

    // MARK: Shapes

    private(set) var shapeKind = ShapeKind.rectangle
    var shapeColor: PlatformColor = Mark.ink
    /// The box or line being dragged right now, in the page view: from where the finger went down to where it is.
    var boxDraft: (from: CGPoint, to: CGPoint)?

    /// One finger drags boxes, lines or the marker over the page (and two fingers scroll).
    var dragsBoxes: Bool { mode == .shaping || mode == .marking || (toolMode == .redact && mode == .reading) }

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
        guard !isRedacting, box.width >= 2, box.height >= 2, let document, index >= 0, index < document.pageCount else { return }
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
        guard !isRedacting, var boxes = pendingRedactions[index], boxes.indices.contains(position) else { return }
        boxes.remove(at: position)
        pendingRedactions[index] = boxes.isEmpty ? nil : boxes
    }

    func discardRedactions() {
        guard !isRedacting else { return }
        pendingRedactions = [:]
    }

    /// Opens Redact. Text selected beforehand is marked straight away.
    func beginRedaction() {
        selectedAnnotation = nil
        cancelMode()
        addRedactionsForSelection()
        toolMode = .redact
    }

    /// What was asked for while redaction boxes are waiting.
    enum LeaveRequest {
        case closeRedact, leaveDocument, revert, removePassword, undo, redo, organizePages, share, print
    }

    /// Before something that changes or swaps pages, or hands the document on, while redaction boxes wait: asks "Apply the redactions?" and
    /// returns true (the caller stops; the reader carries on once the question is answered). False when no boxes wait. While
    /// they are being applied the caller stops too, and nothing is asked.
    func askAboutRedactions(before request: LeaveRequest) -> Bool {
        guard !isRedacting else { return true }
        guard pendingRedactionCount > 0 else { return false }
        leaveRequest = request
        return true
    }

    /// What the question about waiting redaction boxes says. What is shared or printed would still have the text under them.
    static func redactionQuestion(before request: LeaveRequest) -> String {
        let kept: String
        switch request {
        case .share: kept = "in the shared file"
        case .print: kept = "on the printed pages"
        default: return redactionWarning
        }
        return "The boxes are not applied yet. Without Apply, the text under them can still be read \(kept). Apply removes it for good and turns each of these pages into an image."
    }

    static let redactionWarning = "Redacting removes everything under the boxes for good. Each redacted page becomes an image, and its form fields and marks are pressed into it."

    /// Set while the reader asks "Apply the redactions?".
    var leaveRequest: LeaveRequest?

    /// The bar's close button. With boxes waiting in Redact, asks first.
    func closeToolMode() {
        guard !isRedacting else { return }
        if toolMode == .redact, pendingRedactionCount > 0 {
            leaveRequest = .closeRedact
        } else {
            toolMode = .none
        }
    }

    /// Whether something would be lost, or left undone without a word, if the document were closed now.
    var mustAskBeforeLeaving: Bool { pendingRedactionCount > 0 || saveProblem != nil }

    /// Asks what has to be answered before the document can be closed: first about waiting redaction boxes, then about
    /// edits that aren't in the file. False when there is nothing to ask.
    func askBeforeLeaving() -> Bool {
        if askAboutRedactions(before: .leaveDocument) { return true }
        guard saveProblem != nil else { return false }
        isLeaving = true
        showSaveProblem = true
        return true
    }

    /// The question about unsaved edits was asked on the way out: once it is answered, the reader closes.
    var isLeaving = false
    /// Another document is to be shown in place of this one, which has something to ask first.
    var wantsToLeave = false

    /// Before another document takes this one's place: a drawing not finished with Done is kept, an item not placed
    /// yet is dropped.
    func finishMode() {
        if mode == .drawing { commitDrawing() } else { cancelMode() }
    }

    typealias RedactionMaker = @MainActor (PDFDocument, String?, [Int: [CGRect]], @escaping (Int, Int) -> Void) async throws -> [(Int, PDFPage)]

    /// How many pages Apply has made, and of how many; nil when it isn't running.
    private(set) var redactionProgress: (done: Int, total: Int)?
    @ObservationIgnored private var redactionWork: Task<Void, Never>?

    /// Apply is making pages. Until it is done nothing else changes the document.
    var isRedacting: Bool { redactionProgress != nil }

    /// Stops Apply: nothing changes and the boxes stay.
    func cancelRedactions() { redactionWork?.cancel() }

    /// Blacks out every pending box for good, as one Undo step, and saves (with the password, if there is one).
    /// Undo and Revert can bring the old pages back only while the document is open: they are held in memory.
    /// The pages are made away from the main thread and put in all together at the end. Returns false, with nothing
    /// changed and the boxes still there, when it was cancelled or when even one page couldn't be made (then
    /// `redactionFailed` is set): a page left as it was must never pass for a redacted one. `make` is replaced in tests.
    @discardableResult
    func applyRedactions(make: @escaping RedactionMaker = Redaction.replacements(in:password:boxes:progress:)) async -> Bool {
        guard mayEdit, let document, !pendingRedactions.isEmpty else { return false }
        selectedAnnotation = nil
        syncFields()
        let boxes = pendingRedactions, password = password, before = edits
        redactionProgress = (0, boxes.count)
        // Time to finish when the app leaves the foreground.
        let background = backgroundGuard.begin {}
        defer { background.finish() }
        var made: [(Int, PDFPage)] = []
        let work = Task { made = (try? await make(document, password, boxes) { self.redactionProgress = ($0, $1) }) ?? [] }
        redactionWork = work
        await work.value
        redactionWork = nil
        redactionProgress = nil
        // Reloaded meanwhile: the boxes went with the old document.
        guard !work.isCancelled, self.document === document else { return false }
        let swaps = made.compactMap { index, page in
            document.page(at: index).map { PageSwap(old: $0, new: page) }
        }
        guard swaps.count == boxes.count, edits == before else {
            redactionFailed = true
            return false
        }
        pendingRedactions = [:]
        replacePages(swaps, hidingTitles: true)
        return true
    }

    /// Set when Apply couldn't redact every page, so the reader says that nothing was redacted.
    var redactionFailed = false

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
        guard mode == .reading, mayEdit, let pdfView else { return }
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
        guard mayEdit, let pdfView, let page = pdfView.page(for: point, nearest: false) else {
            selectedAnnotation = nil
            return
        }
        let spot = pdfView.convert(point, to: page)
        guard let annotation = Annotations.mark(at: spot, on: page)
            ?? Annotations.smallMark(near: spot, on: page, within: 16 / max(scale(of: page), 0.01)) else {
            selectedAnnotation = nil
            return
        }
        selectedAnnotation = AnnotationSelection(annotation: annotation, page: page, others: Annotations.otherLines(of: annotation, on: page))
    }

    /// Where the selected mark is in the page view, or nil.
    var selectionFrame: CGRect? {
        _ = viewportTick
        guard let selected = selectedAnnotation, let pdfView else { return nil }
        return pdfView.convert(selected.bounds, from: selected.page)
    }

    /// Moves or resizes the selected mark while a finger drags it (`viewRect` in the page view). Nothing is saved
    /// until `finishDrag`.
    func dragSelected(toViewRect viewRect: CGRect) {
        guard let selected = selectedAnnotation, selected.isMovable, let pdfView else { return }
        // A start kept for another mark (its drag never ended) is finished first, as its own step.
        if let drag = dragStart, drag.annotation !== selected.annotation { finishDrag() }
        let start = dragStart?.geometry ?? AnnotationGeometry(selected.annotation)
        dragStart = (selected.annotation, start)
        start.moved(to: Self.kept(pdfView.convert(viewRect, to: selected.page).standardized, inside: selected.page.bounds(for: .cropBox),
                             keepsShape: Annotations.keepsProportion(selected.annotation)))
            .apply(to: selected.annotation)
        viewportTick &+= 1
    }

    /// Moves the selected mark by `delta` screen points, or makes it `factor` times as large, as one Undo step.
    func nudgeSelected(_ delta: CGSize = .zero, factor: CGFloat = 1) {
        guard let frame = selectionFrame else { return }
        dragSelected(toViewRect: Self.nudged(frame, delta, factor: factor))
        finishDrag()
    }

    /// Where the middle of `rect` (in the page view) is on its page, for VoiceOver.
    func spokenPlace(of rect: CGRect) -> String {
        guard let pdfView, let page = pdfView.page(for: CGPoint(x: rect.midX, y: rect.midY), nearest: true) else { return "" }
        let frame = pdfView.convert(page.bounds(for: .cropBox), from: page)
        guard frame.width > 0, frame.height > 0 else { return "" }
        func percent(_ part: CGFloat) -> Int { Int((min(max(part, 0), 1) * 100).rounded()) }
        return "\(percent((rect.midX - frame.minX) / frame.width))% from the left, \(percent((rect.midY - frame.minY) / frame.height))% from the top"
    }

    /// `rect` moved (and if need be shrunk) so it stays on the page.
    static func kept(_ rect: CGRect, inside page: CGRect, keepsShape: Bool = false) -> CGRect {
        var result = rect
        if keepsShape, rect.width > 0, rect.height > 0 {
            let scale = min(1, page.width / rect.width, page.height / rect.height)
            result.size = CGSize(width: rect.width * scale, height: rect.height * scale)
        }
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

    func deleteSelectedAnnotation() {
        guard let selected = selectedAnnotation else { return }
        let removed = [selected.annotation] + selected.others
        for annotation in removed { selected.page.removeAnnotation(annotation) }
        selectedAnnotation = nil
        record(.removed(removed.map { (selected.page, $0) }))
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
        case .exchanged(let page, let out, let new):
            page.removeAnnotation(new)
            page.addAnnotation(out)
            return .exchanged(page: page, out: new, in: out)
        case .changed(let changed):
            let now = changed.map { ($0.0, AnnotationGeometry($0.0)) }
            for (annotation, geometry) in changed { geometry.apply(to: annotation) }
            viewportTick &+= 1
            return .changed(now)
        case .edited(let annotation, let text):
            let now = annotation.contents ?? ""
            annotation.contents = text
            return .edited(annotation, now)
        case .replaced(let swaps, let before):
            guard let document else { return step }
            let now = PageArrangement(document)
            restore(swaps, links: before)
            // Restoring the inverted swaps puts the new pages back, carrying the same annotations over again.
            return .replaced(swaps.map { PageSwap(old: $0.new, new: $0.old, moved: $0.moved) }, now)
        case .pages(let arrangement):
            guard let document else { return step }
            let now = arrangement.withPages(of: document)
            arrange(arrangement)
            return .pages(now)
        case .cropped(let cropped):
            let now = cropped.map { ($0.0, $0.0.bounds(for: .cropBox)) }
            for (page, box) in cropped { page.setBounds(box, for: .cropBox) }
            pdfView?.layoutDocumentView()
            return .cropped(now)
        case .info(let attributes):
            let now = document?.documentAttributes ?? [:]
            document?.documentAttributes = attributes
            return .info(now)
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
        FormFields.addSpokenNames(document)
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
        guard mayEdit, !fieldValues.isEmpty else { return }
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
        guard mayEdit, let page = field.page, image.size.height > 0 else { return }
        let bounds = FormFields.fit(aspect: image.size.width / image.size.height, in: field.bounds, rotation: page.rotation)
        if let annotation = PDFOperations.stamp(image, on: page, bounds: bounds) {
            commit([(page, annotation)])
        }
    }

    // MARK: Pages

    /// Turns the pages at `indexes` by `degrees`, as one Undo step.
    func rotatePages(_ indexes: [Int], by degrees: Int) {
        rearrange { pages in
            for index in indexes { pages[index].rotation = ((pages[index].rotation + degrees) % 360 + 360) % 360 }
        }
    }

    /// Adds a copy of each page at `indexes` right after it, as one Undo step.
    func duplicatePages(_ indexes: [Int]) {
        rearrange { pages in
            for index in indexes.sorted(by: >) {
                guard let copy = pages[index].page.copy() as? PDFPage else { continue }
                pages.insert(.init(page: copy, rotation: pages[index].rotation), at: index + 1)
            }
        }
    }

    /// Takes out the pages at `indexes`, with the links and contents entries that lead to them, as one Undo step. The
    /// last page can't be deleted.
    func deletePages(_ indexes: [Int]) {
        rearrange { pages in
            for index in indexes.sorted(by: >) { pages.remove(at: index) }
        }
    }

    /// Moves a page to where the page at `target` is, as one Undo step.
    func movePage(from index: Int, to target: Int) {
        rearrange { pages in pages.insert(pages.remove(at: index), at: target) }
    }

    /// Moves the pages at `indexes` together, in their order, so that the first of them becomes page `number` (from 1),
    /// or as near to it as they fit, as one Undo step.
    func movePages(_ indexes: [Int], toPage number: Int) {
        let moving = Set(indexes)
        rearrange { pages in
            let moved = pages.indices.filter(moving.contains).map { pages[$0] }
            var rest = pages.indices.filter { !moving.contains($0) }.map { pages[$0] }
            rest.insert(contentsOf: moved, at: min(max(number - 1, 0), rest.count))
            pages = rest
        }
    }

    /// Moves the pages at `indexes` together, in their order, to where the page at `target` is, after one of them (the page
    /// at `index`) was dragged there: behind it when dragged down, before it when dragged up.
    func movePages(_ indexes: [Int], dragged index: Int, onto target: Int) {
        guard !indexes.contains(target) else { return }
        let before = target - indexes.filter { $0 < target }.count
        movePages(indexes, toPage: before + (index < target ? 2 : 1))
    }

    /// Adds copies of every page of `source` at `index`, as one Undo step. Returns how many.
    @discardableResult
    func insertPages(of source: PDFDocument, at index: Int) throws -> Int {
        guard canEdit else { throw PDFoundryError.limitedAccess(title) }
        let copies = try PDFOperations.copies(of: Array(0..<source.pageCount), of: source)
        rearrange { pages in
            pages.insert(contentsOf: copies.map { .init(page: $0, rotation: $0.rotation) }, at: min(max(index, 0), pages.count))
        }
        return copies.count
    }

    /// The Pages sheet is over the reader.
    var isOrganizing = false {
        didSet { if !isOrganizing { savedData = nil } }
    }
    /// The bytes made for the last save, for the thumbnails: making them again takes as long as the save itself. Kept only
    /// while the Pages sheet is open.
    @ObservationIgnored private var savedData: Data?

    /// The document as it is now, for drawing its pages away from the main thread.
    func pageRenderer() -> PageRenderer? {
        // Not changed since it was read: the file's own bytes.
        if savedData == nil, !canRevert, !hasUnsavedEdits, let original { return PageRenderer(data: original, password: openedPassword) }
        return (savedData ?? currentData).map { PageRenderer(data: $0, password: password) }
    }

    /// Adds an empty page, as large as the page before it, as one Undo step.
    func insertBlankPage(at index: Int) {
        rearrange { pages in
            let blank = PDFPage()
            blank.setBounds(pages[max(0, index - 1)].page.bounds(for: .mediaBox), for: .mediaBox)
            pages.insert(.init(page: blank, rotation: 0), at: index)
        }
    }

    private func rearrange(_ change: (inout [PageArrangement.Item]) -> Void) {
        guard mayEdit, let document else { return }
        // First: a field being typed in may be on a page that goes.
        syncFields()
        selectedAnnotation = nil
        let before = PageArrangement(document)
        var after = before
        change(&after.items)
        guard !after.items.isEmpty, !after.items.elementsEqual(before.items, by: { $0.page === $1.page && $0.rotation == $1.rotation }) else { return }
        arrange(after)
        record(.pages(before))
    }

    private func arrange(_ arrangement: PageArrangement) {
        guard let document else { return }
        let page = document.page(at: pageIndex)
        let index = detachFromView()
        arrangement.apply(to: document)
        pageCount = document.pageCount
        // The page that was shown stays on screen wherever it is now; if it is gone, the one in its place.
        let found = page.map(document.index(for:)) ?? NSNotFound
        pageIndex = found < pageCount ? found : max(0, min(index, pageCount - 1))
        reattach(pageIndex)
        pagesReplaced()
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
        guard mayEdit, let document else { return }
        commit(PageStamps.addNumbers(document, style: style))
    }

    /// Stamps the watermark on every page, as one Undo step.
    func addWatermark(_ style: WatermarkStyle) {
        guard mayEdit, let document else { return }
        commit(PageStamps.addWatermark(document, style: style))
    }

    // MARK: Make Searchable

    /// How many pages Make Searchable would read: those with no text in the file; nil if that can't be told. Reads
    /// the whole document, so ask once.
    func countPagesNeedingText() async -> Int? {
        syncFields()
        guard let document, let data = OCR.savedBytes(document, password: password) else { return nil }
        return await OCR.countPagesNeedingText(data, password: password)
    }

    /// Reads the pages without text and adds invisible text over the words, as one Undo step. Returns how many
    /// pages got text (0: nothing was found, nothing changed). Cancelling the task changes nothing.
    func makeSearchable(progress: @escaping (Int, Int) -> Void) async throws -> Int {
        guard mayEdit, let document else { return 0 }
        syncFields()
        guard let source = OCR.unshown(document, password: password) else { throw PDFoundryError.unreadable(title) }
        let pages = OCR.pagesNeedingText(source)
        guard !pages.isEmpty else { return 0 }
        let rebuilt = try await OCR.rebuild(source, pages: pages, progress: progress)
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
    /// `hidingTitles` (Redact): contents entries that lead to these pages lose their titles.
    func replacePages(_ swaps: [PageSwap], hidingTitles: Bool = false) {
        guard let document, !swaps.isEmpty else { return }
        syncFields()
        selectedAnnotation = nil
        let shown = detachFromView()
        defer { reattach(shown) }
        let before = PageArrangement(document)
        for swap in swaps {
            let index = document.index(for: swap.old)
            guard index != NSNotFound, index < document.pageCount else { continue }
            for annotation in swap.moved {
                swap.old.removeAnnotation(annotation)
                swap.new.addAnnotation(annotation)
            }
            Self.swap(in: document, at: index, with: swap.new)
        }
        before.leadLinks(from: swaps.map(\.old), to: swaps.map(\.new))
        if hidingTitles { before.hideTitles(of: swaps.map(\.old), replacedBy: swaps.map(\.new), in: document) }
        pagesReplaced()
        record(.replaced(swaps, before))
    }

    private static func swap(in document: PDFDocument, at index: Int, with page: PDFPage) {
        guard let old = document.page(at: index) else { return }
        document.insert(page, at: index)
        document.removePage(at: index + 1)
        if let root = document.outlineRoot { retarget(root, from: old, to: page, depth: 0) }
    }

    /// Table of contents entries that led to `old` lead to `new`. PDFKit leaves them on the removed page, and saves
    /// them as page 1.
    private static func retarget(_ item: PDFOutline, from old: PDFPage, to new: PDFPage, depth: Int) {
        guard depth < 32 else { return }
        for index in 0..<item.numberOfChildren {
            guard let child = item.child(at: index) else { continue }
            if let destination = child.destination ?? (child.action as? PDFActionGoTo)?.destination, destination.page === old {
                let moved = PDFDestination(page: new, at: destination.point)
                moved.zoom = destination.zoom
                child.destination = moved
            }
            retarget(child, from: old, to: new, depth: depth + 1)
        }
    }

    /// Takes the document out of the page view while pages are swapped, and returns the page index shown. PDFView
    /// crashes in its layout when pages are swapped under it after a search has run on the document.
    private func detachFromView() -> Int {
        chosenIndex = nil
        let index = pageIndex
        pdfView?.document = nil
        return index
    }

    private func reattach(_ index: Int) {
        guard let pdfView, let document else { return }
        pdfView.document = document
        if let page = document.page(at: min(index, max(0, document.pageCount - 1))) { pdfView.go(to: page) }
    }

    private func restore(_ swaps: [PageSwap], links: PageArrangement) {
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
        links.leadLinks()
        links.restoreTitles()
        pagesReplaced()
    }

    /// The fields and the view after pages were swapped.
    private func pagesReplaced() {
        prepareFields()
        readOutline()
        pdfView?.layoutDocumentView()
        syncPage()
    }

    // MARK: Saving

    /// Why the edits are not in the file. They stay in memory until they are saved or the user lets them go.
    enum SaveProblem: Equatable {
        /// Changed by another app or device since it was read.
        case changedElsewhere
        case unreachable
        /// The place the file is in doesn't let it be changed.
        case refused
        case noSpace
        case failed

        init(_ failure: WriteFailure) {
            self = switch failure {
            case .noSpace: .noSpace
            case .refused: .refused
            case .other: .failed
            }
        }

        /// Nothing is saved automatically until the user has answered. After the others the next edit tries again.
        var pausesSaving: Bool { self == .changedElsewhere || self == .unreachable }

        func title(_ name: String) -> String {
            self == .changedElsewhere ? "“\(name)” was changed outside PDFoundry" : "Couldn't Save"
        }

        func message(_ name: String) -> String {
            switch self {
            case .changedElsewhere: "Another app or device changed this file after you opened it. Your edits haven't been saved to it."
            case .unreachable: "“\(name)” can't be reached right now."
            case .refused: "“\(name)” can't be changed where it is. Save a copy in PDFoundry to keep your edits."
            case .noSpace: "There isn't enough free storage to save “\(name)”. Free up some space, then try again."
            case .failed: "“\(name)” couldn't be saved. Try again, or save a copy in PDFoundry to keep your edits."
            }
        }

        /// The notice over the page while the edits aren't in the file.
        var notice: String {
            switch self {
            case .changedElsewhere: "Not saved: file changed elsewhere"
            case .unreachable: "Not saved: file can't be reached"
            case .refused: "Not saved: file can't be changed"
            case .noSpace: "Not saved: storage is full"
            case .failed: "Not saved"
            }
        }
    }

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

    private func job(_ data: Data, force: Bool, generation: Int? = nil) -> SaveChannel.Job {
        let atomic = PDFOperations.isInsideFolder(url, URL.documentsDirectory)
        // Files in PDFoundry's folder are swapped in whole; only overwrites need a recovery copy.
        return SaveChannel.Job(data: data, url: url, atomic: atomic, recovery: atomic ? nil : recovery, force: force, generation: generation)
    }

    /// Writes now, on the calling thread, after any write in progress (explicit actions that need the result:
    /// Protect, Remove Password, Revert, Replace). Anything queued is dropped: this write holds the newest state.
    private func writeNow(_ data: Data, force: Bool = false) -> SaveChannel.Outcome {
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
        showSaveProblem = !isRetrying
    }

    @ObservationIgnored private var isRetrying = false

    /// The user closed the document knowing that its edits aren't in the file.
    @ObservationIgnored private var isAbandoned = false

    /// Edits that exist only here: they weren't written, or not yet.
    var hasUnsavedEdits: Bool { !isAbandoned && (saveProblem != nil || queuedData != nil || writer != nil) }

    /// Lets the unsaved edits go. Nothing is written any more.
    func closeWithoutSaving() {
        isAbandoned = true
        queuedData = nil
        saveProblem = nil
        showSaveProblem = false
    }

    private var currentData: Data? {
        document.flatMap { PDFOperations.data(of: $0, password: password) }
    }

    /// Applies a write's result. Returns whether the file was written.
    @discardableResult
    private func apply(_ outcome: SaveChannel.Outcome) -> Bool {
        switch outcome {
        case .superseded:
            // Something newer is in the file.
            break
        case .written:
            canRevert = original != nil
            if saveProblem?.pausesSaving == false {
                saveProblem = nil
                showSaveProblem = false
            }
            return true
        case .changed:
            queuedData = nil
            report(.changedElsewhere)
        case .missing:
            queuedData = nil
            report(.unreachable)
        case .failed(let failure):
            queuedData = nil
            couldNotSave(SaveProblem(failure))
        }
        return false
    }

    /// The file couldn't be written. The question is asked once; while later edits fail the same way, the notice over
    /// the page is enough.
    private func couldNotSave(_ problem: SaveProblem) {
        if saveProblem == problem { return }
        report(problem)
    }

    /// Writes the document to the file it was opened from. Called after every change.
    /// In the app the write is queued and done away from the main thread (true means queued). When the file is not
    /// written, `saveProblem` says why; some problems make later saves wait for the user.
    @discardableResult
    func save() -> Bool {
        guard document != nil, canEdit, !isAbandoned else { return true }
        edits += 1
        savedData = nil
        guard saveProblem?.pausesSaving != true else { return false }
        // Made here: the document is only touched on the main thread.
        guard let data = currentData else {
            couldNotSave(.failed)
            return false
        }
        if isOrganizing { savedData = data }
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
    /// Password). Waits for a background write in progress first. When the file can't be written, `errorMessage` says
    /// why, and edits that were waiting to be saved wait again.
    @discardableResult
    func saveNow() -> Bool {
        guard document != nil, canEdit else { return true }
        guard saveProblem == nil else {
            errorMessage = saveProblem?.message(title)
            return false
        }
        guard let data = currentData else {
            errorMessage = SaveProblem.failed.message(title)
            return false
        }
        let waiting = queuedData
        let outcome = writeNow(data)
        guard case .failed(let failure) = outcome else { return apply(outcome) }
        errorMessage = SaveProblem(failure).message(title)
        queuedData = waiting
        startDraining()
        return false
    }

    /// Writes the queued bytes one batch after another, away from the main thread, until none are left or a
    /// write didn't go through.
    private func drainQueue() async {
        // Held until the queue is empty, so iOS doesn't suspend the app half way through overwriting a file.
        timeIsUp = false
        let task = backgroundGuard.begin { [weak self] in self?.timeIsUp = true }
        defer { task.finish() }
        while !timeIsUp, let data = queuedData, saveProblem?.pausesSaving != true {
            queuedData = nil
            let generation = channel.generation
            let outcome = await channel.writeInBackground(job(data, force: false, generation: generation))
            // Revert, Protect or Reload came in between: how this older write went no longer says anything.
            guard channel.generation == generation else { continue }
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
        let outcome = writeNow(data, force: true)
        guard outcome == .written else {
            var reason = SaveProblem.failed
            if case .failed(let failure) = outcome { reason = SaveProblem(failure) }
            fail("Couldn't Replace", reason.message(title))
            return false
        }
        saveProblem = nil
        showSaveProblem = false
        canRevert = original != nil
        return true
    }

    /// Try Again. Returns whether the edits are in the file now; if not, the caller asks again.
    func retrySave() async -> Bool {
        isRetrying = true
        defer { isRetrying = false }
        saveProblem = nil
        showSaveProblem = false
        save()
        await saved()
        return !hasUnsavedEdits
    }

    /// Reload: drops the edits and shows the file as it is now. Undo and Redo start again, and Revert goes back
    /// to this version.
    func reloadFromSource() async {
        // A write still on its way would land over the version read here.
        channel.outdateWrites()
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

    /// Counts the changes, to tell whether one came after the bytes of a copy were made.
    @ObservationIgnored private(set) var edits = 0

    /// Save a Copy, when the edits can't be saved to the file: the edited document becomes a new document in PDFoundry,
    /// and the reader carries on there.
    func saveCopy(in store: DocumentStore) async throws {
        syncFields()
        // A write to the old file that is still under way must not be taken for one to the copy.
        await saved()
        guard let document else { return }
        let included = edits
        // A protected document's copy keeps its password. The list is refreshed by the caller: it takes a while.
        let copy = try await store.save(document, named: title, password: password, refreshing: false)
        continueOn(copy)
        if edits != included { save() }
    }

    /// The reader has closed, or another one took its place: it is known by the file it holds.
    func followFile() { openedURL = url }

    /// The edited document was written to `copy` (in PDFoundry), and the reader carries on there. The original file is
    /// not touched.
    func continueOn(_ copy: URL) {
        url = copy
        access = FileAccess(copy)
        let data = try? Data(contentsOf: copy)
        queuedData = nil
        channel.setBaseline(data.map { FileBaseline(data: $0, stamp: FileStamp.read(copy)) })
        original = data
        openedPassword = password
        canRevert = false
        saveProblem = nil
        showSaveProblem = false
    }

    /// Puts the file back as it was when it was opened, and shows it. An original without a password is written with the one
    /// set here since then, so Revert never quietly unprotects a file. An original that had a password goes back byte for
    /// byte, with that password, also when another one was set here since.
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
            fail("Couldn't Revert", "The original couldn't be put back.")
            return false
        }
        switch writeNow(data) {
        case .written:
            saveProblem = nil
            showSaveProblem = false
        case .changed:
            report(.changedElsewhere)
            return false
        case .missing, .superseded:
            report(.unreachable)
            return false
        case .failed(let failure):
            fail("Couldn't Revert", failure == .noSpace ? "There isn't enough free storage to put the original back." : "The original couldn't be put back.")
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

    /// The document's embedded outline. Empty when it has none: Contents then says so.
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
        if let index = entry.pageIndex { go(toPage: index) }
    }

    // MARK: Document Info

    var info: DocumentInfo {
        DocumentInfo(url: url, document: document, savedSize: (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize)
    }

    /// Saves the editable information as one Undo step. Empty fields remove their entry; every other entry of
    /// the document's information is kept.
    func setInfo(_ editable: DocumentInfo.Editable) {
        guard mayEdit, let document else { return }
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
        guard mayEdit, let document else { return }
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
        guard mayEdit, let document else { return }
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

    /// The document as it is now, in a temporary file for sharing (a file opened in place can't be shared by its own address).
    func temporaryCopy() -> URL? {
        guard let document else { return nil }
        let folder = FileManager.default.temporaryDirectory.appending(path: "Share-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appending(path: title + ".pdf")
        if document.isEncrypted && !canEdit {
            // Writing the open document would save it without its password, so the file itself is shared, byte for
            // byte. It is read-only here, so the file is the document as shown.
            if (try? FileManager.default.copyItem(at: url, to: copy)) != nil { return copy }
            return (try? original?.write(to: copy)) != nil ? copy : nil
        }
        // With the same password as the file, if it has one.
        guard let data = currentData, (try? data.write(to: copy)) != nil else { return nil }
        return copy
    }

    /// Saves the pages at `indexes` as a new document in the library, with the same password as this one. The open
    /// document is not changed.
    func extract(_ indexes: [Int], into store: DocumentStore) async throws -> URL {
        guard let document, canEdit else { throw PDFoundryError.limitedAccess(title) }
        let pages = try PDFOperations.extract(indexes, from: document)
        return try await store.save(pages, named: title + " extract", password: password)
    }

    func show(hint text: String, for duration: Duration = .seconds(2.5)) {
        hint = text
        AccessibilityNotification.Announcement(text).post()
        hintTask?.cancel()
        hintTask = Task {
            try? await Task.sleep(for: duration)
            if !Task.isCancelled { hint = nil }
        }
    }

    // MARK: Output

    /// The bytes handed to the print system: without a password, which it has no way to ask for. They stay in memory,
    /// so no unprotected copy is ever on disk.
    func printData() throws -> Data {
        guard let document else { throw PDFoundryError.unreadable(title) }
        guard document.allowsPrinting else { throw PDFoundryError.printingNotAllowed(title) }
        let plain = document.isEncrypted ? try PDFOperations.unencrypted(document) : document
        guard let data = PDFOperations.data(of: plain, password: nil) else { throw PDFoundryError.unreadable(title) }
        return data
    }

    func printDocument() {
        guard UIPrintInteractionController.isPrintingAvailable else {
            fail("Couldn't Print", "Printing isn't available on this device.")
            return
        }
        do {
            let data = try printData()
            guard UIPrintInteractionController.canPrint(data) else { throw PDFoundryError.unreadable(title) }
            let controller = UIPrintInteractionController.shared
            let info = UIPrintInfo(dictionary: nil)
            info.jobName = title
            info.outputType = .general
            controller.printInfo = info
            controller.printingItem = data
            controller.present(animated: true)
        } catch {
            fail("Couldn't Print", error.localizedDescription)
        }
    }

    /// The find bar is on screen: the tool bar makes room for it.
    private(set) var isSearching = false
    @ObservationIgnored private var searchTask: Task<Void, Never>?

    func showSearch() {
        guard let find = pdfView?.findInteraction else { return }
        find.presentFindNavigator(showingReplace: false)
        isSearching = true
        searchTask?.cancel()
        searchTask = Task {
            // The find bar doesn't tell anyone but the page view when it closes.
            repeat { try? await Task.sleep(for: .milliseconds(200)) } while !Task.isCancelled && find.isFindNavigatorVisible
            if !Task.isCancelled { isSearching = false }
        }
    }

    // MARK: Going to a page

    /// The page to open the document on: the one last read.
    @ObservationIgnored var startIndex: Int?

    /// Shows the page at `index`; false when there is no such page.
    @discardableResult
    func go(toPage index: Int) -> Bool {
        guard let document, index >= 0, index < document.pageCount, let page = document.page(at: index), let pdfView else { return false }
        chosenIndex = index
        pdfView.go(to: page)
        pageIndex = index
        return true
    }

    // MARK: Links

    /// The address of a tapped link, while the reader asks whether to open it.
    var tappedLink: URL?
    /// Links react only while reading, not while a tool is on.
    var followsLinks: Bool { mode == .reading && toolMode != .redact }

    /// A web or mail address is shown in full first. Any other kind is never opened.
    func tapped(link: URL) {
        guard followsLinks else { return }
        if ["http", "https", "mailto"].contains(link.scheme?.lowercased() ?? "") {
            tappedLink = link
        } else {
            show(hint: "PDFoundry opens only web and mail links.")
        }
    }
}


