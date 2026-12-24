import PDFKit
import UIKit

nonisolated enum PDFoundryError: LocalizedError, Equatable {
    case unreadable(String)
    case locked(String)
    case writeFailed
    case nothingToSave
    case alreadyProtected(String)
    case wrongPassword
    case limitedAccess(String)
    case protectedSource(String)
    case changedElsewhere(String)
    case unreadableImage
    case unreadablePage(Int)
    case printingNotAllowed(String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let name): "“\(name)” could not be opened. The file may be damaged."
        case .locked(let name): "“\(name)” is password protected. Open it and unlock it first."
        case .writeFailed: "The PDF could not be saved. Check that the device has free storage."
        case .nothingToSave: "There are no pages to save."
        case .alreadyProtected(let name): "“\(name)” is already protected with a password. To change it, open it, choose More › Remove Password, then protect it again."
        case .wrongPassword: "That password didn't work. Try again."
        case .protectedSource(let name): "“\(name)” is password protected, so its pages can't be added to another PDF. Use More › Remove Password first."
        case .changedElsewhere(let name): "“\(name)” was changed outside PDFoundry, so it wasn't protected. Open it to choose which version to keep."
        case .unreadableImage: "The pictures couldn't be read, so no PDF was made."
        case .unreadablePage(let number): "Page \(number) couldn't be read, so nothing was saved. The file may be damaged."
        case .printingNotAllowed(let name): "The owner of “\(name)” doesn't allow printing."
        case .limitedAccess(let name): "“\(name)” has restrictions set by its owner, so PDFoundry can't change it or copy its pages."
        }
    }
}

/// A stamp annotation that paints an image (a signature or a freehand drawing) onto a page.
/// PDFKit bakes the drawing into the annotation's appearance stream when the document is written.
nonisolated final class ImageStampAnnotation: PDFAnnotation, DrawsItself {
    private let cgImage: CGImage?

    init(image: CGImage, bounds: CGRect) {
        cgImage = image
        super.init(bounds: bounds, forType: .stamp, withProperties: nil)
    }

    required init?(coder: NSCoder) {
        cgImage = nil
        super.init(coder: coder)
    }

    /// A page is copied with its annotations; PDFKit's own copy would have no picture.
    override func copy(with zone: NSZone? = nil) -> Any {
        guard let cgImage else { return super.copy(with: zone) }
        let copy = ImageStampAnnotation(image: cgImage, bounds: bounds)
        Annotations.carryKeys(from: self, to: copy)
        return copy
    }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        guard let cgImage else {
            super.draw(with: box, in: context)
            return
        }
        context.saveGState()
        context.interpolationQuality = .high
        context.draw(cgImage, in: bounds)
        context.restoreGState()
    }
}

/// Why a file couldn't be written.
nonisolated enum WriteFailure: Equatable, Sendable {
    /// The device or the drive is full.
    case noSpace
    /// The place doesn't let the file be changed.
    case refused
    /// Anything else, such as bytes that read back differently.
    case other

    init(_ error: Error?) {
        let codes = Self.codes(error as NSError?)
        if codes.contains(where: { $0 == (NSCocoaErrorDomain, NSFileWriteOutOfSpaceError) || $0 == (NSPOSIXErrorDomain, Int(ENOSPC)) || $0 == (NSPOSIXErrorDomain, Int(EDQUOT)) }) {
            self = .noSpace
        } else if codes.contains(where: { domain, code in
            (domain == NSCocoaErrorDomain && [NSFileWriteNoPermissionError, NSFileWriteVolumeReadOnlyError, NSFileReadNoPermissionError].contains(code))
                || (domain == NSPOSIXErrorDomain && [Int(EACCES), Int(EPERM), Int(EROFS)].contains(code))
        }) {
            self = .refused
        } else {
            self = .other
        }
    }

    /// The error's domain and code, and those of the errors under it.
    private static func codes(_ error: NSError?) -> [(String, Int)] {
        guard let error else { return [] }
        return [(error.domain, error.code)] + codes(error.userInfo[NSUnderlyingErrorKey] as? NSError)
    }
}

enum PDFOperations {
    /// The document's bytes as they are saved, shared and copied: with its information, and with the password if there
    /// is one.
    static func data(of document: PDFDocument, password: String?) -> Data? {
        FormFields.withoutSpokenNames(document) {
            document.dataRepresentation(options: writeOptions(password: password)).map { keepingInfo(of: document, in: $0, password: password) }
        }
    }

    /// PDFKit leaves out the document's information (title, author, subject, keywords) when it writes a PDF that
    /// was read without an information dictionary, so a Document Info change to such a file would be lost. Such
    /// bytes are read once more (now with a dictionary) and written again with the information. Bytes that already
    /// carry it are returned as they are. PDFKit gives an open document no way to gain the dictionary before the
    /// first write (setting `documentAttributes`, or the Quartz Title/Author write options, both tried), so the second
    /// write is unavoidable for such files; it happens only while the information is non-empty.
    static func keepingInfo(of document: PDFDocument?, in data: Data, password: String?) -> Data {
        guard let attributes = document?.documentAttributes else { return data }
        let wanted = DocumentInfo.Editable(attributes)
        guard wanted != DocumentInfo.Editable(), let written = PDFDocument(data: data) else { return data }
        var writtenPassword: String?
        if written.isEncrypted {
            guard let password, written.isLocked ? written.unlock(withPassword: password) : true else { return data }
            writtenPassword = password
        }
        let current = written.documentAttributes ?? [:]
        guard DocumentInfo.Editable(current) != wanted else { return data }
        // Reading back what PDFKit wrote loses checkbox and radio on-names (see `FormFields.repair`); they are put
        // back, as the reader does after every read, before the bytes are written again.
        FormFields.repair(written)
        written.documentAttributes = DocumentInfo.attributes(current, setting: wanted)
        return written.dataRepresentation(options: PDFOperations.writeOptions(password: writtenPassword)) ?? data
    }

    /// Options for writing a document: with a password, it is encrypted, and the password is both the user (open)
    /// and the owner password, with every permission allowed. PDFKit chooses the cipher (AES-128). Without one,
    /// no options, so the file is written unencrypted.
    nonisolated static func writeOptions(password: String?) -> [PDFDocumentWriteOption: Any] {
        guard let password, !password.isEmpty else { return [:] }
        return [
            .userPasswordOption: password,
            .ownerPasswordOption: password,
            .accessPermissionsOption: NSNumber(value: 0xFF),
        ]
    }

    /// Writes `document` into the existing file at `url`, keeping that file (it is overwritten, not replaced).
    /// `PDFDocument.write(to:)` puts a new file in its place, and a file in "On My iPhone" then gets a new identity
    /// in the Files app: the bookmark PDFoundry keeps for a file opened in place stops resolving and the file drops
    /// off the list. Overwriting also works when only the file, not its folder, may be written (a file picked in
    /// Files). Files in PDFoundry's own folder (`atomic`) are written to a temporary file and swapped in.
    /// Callers wrap it in a file coordinator, so other apps see one change.
    nonisolated static func writeInPlace(_ document: PDFDocument, to url: URL, password: String?, atomic: Bool = false,
                                         recovery: Recovery? = nil, write: ((Data, URL) throws -> Void)? = nil) -> Bool {
        guard let data = document.dataRepresentation(options: writeOptions(password: password)) else { return false }
        return writeInPlace(data, to: url, atomic: atomic, recovery: recovery, write: write)
    }

    /// Writes `data` over the file at `url` safely: refused up front when the disk hasn't room for it, and if the
    /// write fails part way (an overwrite has already cut the file short), the previous bytes are written back,
    /// so a protected file never ends up cut short or unprotected. An overwrite (not `atomic`) is read back and
    /// must match; with `recovery`, the previous bytes are also kept on disk until it does, so a write cut short
    /// by the app stopping can be put back at the next launch.
    nonisolated static func writeInPlace(_ data: Data, to url: URL, atomic: Bool = false, recovery: Recovery? = nil,
                                         write: ((Data, URL) throws -> Void)? = nil) -> Bool {
        overwrite(url, with: data, atomic: atomic, recovery: recovery, write: write) == nil
    }

    /// The same, saying why the file wasn't written; nil when it was.
    nonisolated static func overwrite(_ url: URL, with data: Data, atomic: Bool, recovery: Recovery?,
                                      write: ((Data, URL) throws -> Void)? = nil) -> WriteFailure? {
        let folder = url.deletingLastPathComponent()
        // Atomic: a temporary file beside it, then swapped in, so the old file stays whole until the new one is.
        let writer = write ?? { data, url in try data.write(to: url, options: atomic ? .atomic : []) }
        let previous = atomic ? nil : try? Data(contentsOf: url)
        if let free = availableSpace(on: folder), free < Int64(data.count) + 1_000_000 { return .noSpace }
        var record: Recovery.Record?
        if let recovery, let previous {
            // A copy kept on disk until the new bytes are verified. Without room for it (it may be on another volume)
            // or when it can't be made (a provider that refuses bookmarks), the copy in memory still rolls back a
            // write that fails; only a write cut short by the app stopping can't be undone then.
            let room = availableSpace(on: recovery.folder).map { $0 >= Int64(previous.count) + 1_000_000 } ?? true
            if room { record = try? recovery.begin(target: url, previous: previous, writing: data) }
        }
        /// Puts the previous bytes back; the recovery record goes once they are certainly there.
        func rollBack() {
            guard let previous else { return }
            try? previous.write(to: url)
            if let record, (try? Data(contentsOf: url)) == previous { recovery?.finish(record) }
        }
        do {
            try writer(data, url)
        } catch {
            rollBack()
            return WriteFailure(error)
        }
        if !atomic, (try? Data(contentsOf: url)) != data {
            rollBack()
            return .other
        }
        if let record { recovery?.finish(record) }
        return nil
    }

    /// Free space on the volume of `folder` (or of its nearest existing parent), when the system says.
    nonisolated static func availableSpace(on folder: URL) -> Int64? {
        var place = folder
        while !FileManager.default.fileExists(atPath: place.path), place.pathComponents.count > 1 {
            place = place.deletingLastPathComponent()
        }
        guard let free = try? place.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, free > 0 else { return nil }
        return free
    }

    /// Whether `url` is inside `folder`, at any depth.
    nonisolated static func isInsideFolder(_ url: URL, _ folder: URL) -> Bool {
        url.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/")
    }

    /// Reads a document with full access: unprotected, or unlocked with a password that is its owner password.
    /// A protected file without the password, with a wrong one, or with only limited access throws.
    nonisolated static func fullAccess(_ data: Data?, password: String?, name: String) throws -> PDFDocument {
        guard let data, let document = PDFDocument(data: data) else { throw PDFoundryError.unreadable(name) }
        guard document.isEncrypted else { return document }
        if document.isLocked {
            guard let password, !password.isEmpty else { throw PDFoundryError.locked(name) }
            guard document.unlock(withPassword: password) else { throw PDFoundryError.wrongPassword }
        }
        guard document.permissionsStatus == .owner else { throw PDFoundryError.limitedAccess(name) }
        return document
    }

    /// A copy of an unlocked document that is no longer encrypted. PDFKit writes an encrypted document encrypted
    /// again whatever the options say, so taking a password off means moving everything into a new document:
    /// the pages (with their annotations and form fields), the document's information and its outline.
    nonisolated static func unencrypted(_ source: PDFDocument) throws -> PDFDocument {
        let result = PDFDocument()
        try copyPages(Array(0..<source.pageCount), of: source, into: result)
        result.documentAttributes = source.documentAttributes
        // Not kept: page labels (PDFKit has no API for them). Form fields are kept (PDFKit writes the form again).
        if let outline = source.outlineRoot {
            let root = PDFOutline()
            copyOutline(outline, into: root, from: source, to: result)
            result.outlineRoot = root
        }
        return result
    }

    /// Where a link, or a form's button that goes to a page, leads inside its document; nil for anything else.
    nonisolated static func linkDestination(of annotation: PDFAnnotation) -> PDFDestination? {
        guard ["Link", "Widget"].contains(annotation.type ?? "") else { return nil }
        return annotation.destination ?? (annotation.action as? PDFActionGoTo)?.destination
    }

    /// Makes a link or a button lead to `destination`.
    nonisolated static func lead(_ annotation: PDFAnnotation, to destination: PDFDestination) {
        if annotation.type == "Widget" {
            annotation.action = PDFActionGoTo(destination: destination)
        } else {
            annotation.destination = destination
        }
    }

    /// The page a link or button led to is gone: a link goes with it, a button stays as a field that leads nowhere.
    nonisolated static func leadNowhere(_ annotation: PDFAnnotation, on page: PDFPage) {
        if annotation.type == "Widget" {
            annotation.action = nil
        } else {
            page.removeAnnotation(annotation)
        }
    }

    /// Copies the pages at `indexes` of `source` to the end of `target`. Throws when a page can't be read, so none is
    /// ever left out without a word, and when the task is cancelled.
    ///
    /// A copied link still leads to the page in `source`, and PDFKit would save it as leading to page 1. It is pointed
    /// at the copy of that page; a link to a page that isn't copied is taken out.
    nonisolated static func copyPages(_ indexes: [Int], of source: PDFDocument, into target: PDFDocument) throws {
        let expected = target.pageCount + indexes.count
        for copy in try copies(of: indexes, of: source) { target.insert(copy, at: target.pageCount) }
        guard target.pageCount == expected else { throw PDFoundryError.writeFailed }
    }

    /// The copies themselves, for putting them into a document one by one.
    nonisolated static func copies(of indexes: [Int], of source: PDFDocument) throws -> [PDFPage] {
        var copies: [Int: PDFPage] = [:]
        for index in indexes {
            try Task.checkCancellation()
            guard let page = source.page(at: index) else { throw PDFoundryError.unreadablePage(index + 1) }
            // Where a link leads is read from the file only when asked for, and a copy can't do that any more.
            for annotation in page.annotations { _ = linkDestination(of: annotation)?.page }
            guard let copy = page.copy() as? PDFPage else { throw PDFoundryError.unreadablePage(index + 1) }
            copies[index] = copy
        }
        for copy in copies.values {
            for link in copy.annotations {
                guard let destination = linkDestination(of: link), let page = destination.page else { continue }
                if let newPage = copies[source.index(for: page)] {
                    let moved = PDFDestination(page: newPage, at: destination.point)
                    moved.zoom = destination.zoom
                    lead(link, to: moved)
                } else {
                    leadNowhere(link, on: copy)
                }
            }
        }
        return indexes.compactMap { copies[$0] }
    }

    private nonisolated static func copyOutline(_ source: PDFOutline, into target: PDFOutline, from old: PDFDocument, to new: PDFDocument) {
        for index in 0..<source.numberOfChildren {
            guard let child = source.child(at: index) else { continue }
            let copy = PDFOutline()
            copy.label = child.label
            copy.isOpen = child.isOpen
            if let destination = child.destination, let page = destination.page {
                let pageIndex = old.index(for: page)
                if let newPage = new.page(at: pageIndex) {
                    copy.destination = PDFDestination(page: newPage, at: destination.point)
                }
            }
            target.insertChild(copy, at: target.numberOfChildren)
            copyOutline(child, into: copy, from: old, to: new)
        }
    }

    /// The first page of a PDF made in memory, ready to be put into another document. It is copied while its own
    /// document is still alive (as Merge does), so it never points at a document that is gone (PDFView crashes on
    /// such a page when it is removed again).
    nonisolated static func detachedPage(from data: Data) -> PDFPage? {
        guard let document = PDFDocument(data: data), let page = document.page(at: 0) else { return nil }
        return withExtendedLifetime(document) { page.copy() as? PDFPage }
    }

    /// Reads a document whose pages go into another one. Password-protected files and files with restrictions only are
    /// refused: the other document may have no password, so it would carry their pages out unprotected.
    nonisolated static func unprotected(_ data: Data?, name: String) throws -> PDFDocument {
        do {
            return try fullAccess(data, password: nil, name: name)
        } catch PDFoundryError.locked, PDFoundryError.limitedAccess {
            throw PDFoundryError.protectedSource(name)
        }
    }

    /// Joins documents already read into memory, in order. A nil `data` is a file that couldn't be read.
    nonisolated static func merge(_ sources: [(name: String, data: Data?)]) throws -> PDFDocument {
        let merged = PDFDocument()
        for (name, data) in sources {
            let source = try unprotected(data, name: name)
            try copyPages(Array(0..<source.pageCount), of: source, into: merged)
        }
        guard merged.pageCount > 0 else { throw PDFoundryError.nothingToSave }
        return merged
    }

    /// Copies the pages at `indexes`, in document order, into a new document. Nothing of the other pages goes with them.
    nonisolated static func extract(_ indexes: [Int], from document: PDFDocument) throws -> PDFDocument {
        let result = PDFDocument()
        try copyPages(indexes.sorted().filter { $0 >= 0 && $0 < document.pageCount }, of: document, into: result)
        guard result.pageCount > 0 else { throw PDFoundryError.nothingToSave }
        return result
    }

    /// The longest and shortest side of a page made from a picture: A4, in points.
    nonisolated static let paper = CGSize(width: 595, height: 842)

    /// The page for a picture of `size`: its own shape, no larger than a sheet of paper (upright or on its side, as
    /// the picture is). At one point per pixel, as PDFKit makes it, a phone photo would be a page over a metre wide:
    /// page numbers would be tiny on it, and reading or exporting it at 300 dpi would take hundreds of megabytes.
    nonisolated static func pageSize(forPicture size: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return size }
        let sheet = size.width > size.height ? CGSize(width: paper.height, height: paper.width) : paper
        let scale = min(1, sheet.width / size.width, sheet.height / size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    /// Stamps `image` onto `page`. `bounds` is in page space; the image is counter-rotated
    /// so it appears upright on pages that carry a rotation.
    @discardableResult
    static func stamp(_ image: PlatformImage, on page: PDFPage, bounds: CGRect) -> PDFAnnotation? {
        let upright = image.rotatedCounterClockwise(degrees: page.rotation)
        guard let original = upright.cgImageValue else { return nil }
        // PDF viewers (PDFView included) scale a stamp's picture with little smoothing, so a picture many times
        // larger than it is shown looks jagged. It is scaled down here, smoothly, to 4 pixels per point.
        let cgImage = smoothlySized(original, pixelsPerPoint: 4, for: bounds.size) ?? original
        let annotation = ImageStampAnnotation(image: cgImage, bounds: bounds)
        page.addAnnotation(annotation)
        return annotation
    }

    /// `image` scaled down with high-quality interpolation so it has about `pixelsPerPoint` pixels per point at
    /// `size`; nil when it is already that small or smaller (it is never enlarged).
    static func smoothlySized(_ image: CGImage, pixelsPerPoint: CGFloat, for size: CGSize) -> CGImage? {
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(size.width * pixelsPerPoint / CGFloat(image.width), size.height * pixelsPerPoint / CGFloat(image.height))
        guard scale < 0.9 else { return nil }
        let width = max(1, Int((CGFloat(image.width) * scale).rounded())), height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

extension PlatformImage {
    /// Returns the image turned counter-clockwise by a multiple of 90 degrees.
    func rotatedCounterClockwise(degrees: Int) -> PlatformImage {
        let normalized = ((degrees % 360) + 360) % 360
        guard normalized != 0 else { return self }
        let swapsSides = normalized == 90 || normalized == 270
        let newSize = swapsSides ? CGSize(width: size.height, height: size.width) : size
        return ImageRenderer.image(size: newSize, scale: scale, opaque: false) { cg in
            cg.translateBy(x: newSize.width / 2, y: newSize.height / 2)
            cg.rotate(by: -CGFloat(normalized) * .pi / 180)
            platformDraw(in: CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height))
        }
    }
}
