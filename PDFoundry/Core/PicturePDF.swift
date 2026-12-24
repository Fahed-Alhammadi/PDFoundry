import PDFKit
import UIKit
import UniformTypeIdentifiers

/// Builds a PDF with one page per picture (scans or photos), away from the main thread. Each picture is written to the
/// file before the next one is asked for, so a long scan never holds all its pictures in memory.
nonisolated enum PicturePDF {
    /// How much a picture that isn't a JPEG yet is compressed. A JPEG goes into the file as it is.
    private static let jpegQuality: CGFloat = 0.9

    /// Writes the pictures `next` returns for 0..<`count` to a new file at `url`; every one keeps all its pixels.
    /// Returns how many couldn't be read (nil from `next`). When none can be, or the file isn't whole, or the task is
    /// cancelled, it throws and leaves no file.
    @concurrent
    static func write(count: Int, to url: URL, progress: @MainActor @Sendable (Int, Int) -> Void = { _, _ in },
                      next: @MainActor @Sendable (Int) async -> UIImage?) async throws -> Int {
        do {
            let pages = try await writePages(count: count, to: url, progress: progress, next: next)
            guard pages > 0 else { throw PDFoundryError.unreadableImage }
            // Core Graphics doesn't say when the disk is full: a file cut short doesn't read back whole.
            guard PDFDocument(url: url)?.pageCount == pages else { throw PDFoundryError.writeFailed }
            return count - pages
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    private static func writePages(count: Int, to url: URL, progress: @MainActor @Sendable (Int, Int) -> Void,
                                   next: @MainActor @Sendable (Int) async -> UIImage?) async throws -> Int {
        guard let context = CGContext(url as CFURL, mediaBox: nil, nil) else { throw PDFoundryError.writeFailed }
        defer { context.closePDF() }
        var pages = 0
        for index in 0..<count {
            try Task.checkCancellation()
            await progress(index, count)
            guard let picture = await next(index), picture.size.width > 0, picture.size.height > 0 else { continue }
            autoreleasepool { draw(picture, in: context) }
            pages += 1
        }
        try Task.checkCancellation()
        return pages
    }

    private static func draw(_ picture: UIImage, in context: CGContext) {
        var box = CGRect(origin: .zero, size: PDFOperations.pageSize(forPicture: picture.size))
        context.beginPage(mediaBox: &box)
        // UIKit draws from the top left, and turns the picture as its orientation says.
        context.translateBy(x: 0, y: box.height)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        withGraphicsContext(context) { compressed(picture).draw(in: box) }
        context.endPage()
    }

    /// The picture as a JPEG. One that is a JPEG already, or has transparency, stays as it is.
    private static func compressed(_ picture: UIImage) -> UIImage {
        guard let image = picture.cgImage, image.utType != UTType.jpeg.identifier as CFString else { return picture }
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: break
        default: return picture
        }
        return picture.jpegData(compressionQuality: jpegQuality).flatMap(UIImage.init(data:)) ?? picture
    }
}
