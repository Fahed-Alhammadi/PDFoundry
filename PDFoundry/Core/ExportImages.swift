import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Export as Images: each chosen page as a PNG or JPEG picture, as the reader sees it (crop box and rotation),
/// written to a temporary folder for the share sheet and removed afterwards.
enum ExportImages {
    static let screenDPI: CGFloat = 150
    static let printDPI: CGFloat = 300
    nonisolated static let jpegQuality: CGFloat = 0.9

    /// The file names: "<name> page 1.png", zero-padded to the page count's width when it has more than 9 pages.
    nonisolated static func fileName(base: String, page index: Int, of count: Int, png: Bool) -> String {
        let width = count > 9 ? String(count).count : 1
        let number = String(index + 1)
        let padded = String(repeating: "0", count: max(0, width - number.count)) + number
        return "\(base) page \(padded).\(png ? "png" : "jpg")"
    }

    /// Renders `pages` (zero-based) of the PDF in `data` at `dpi`, one after another, away from the main thread.
    /// `progress` is told before each page. Cancelling removes what was written.
    @concurrent
    nonisolated static func run(_ data: Data, password: String? = nil, pages: [Int], png: Bool, dpi: CGFloat, baseName: String,
                                progress: @MainActor @Sendable (Int, Int) -> Void = { _, _ in }) async throws -> [URL] {
        let document = try PDFOperations.fullAccess(data, password: password, name: baseName)
        let wanted = pages.filter { $0 >= 0 && $0 < document.pageCount }
        guard !wanted.isEmpty else { throw PDFoundryError.nothingToSave }
        let folder = FileManager.default.temporaryDirectory.appending(path: "Export-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var written: [URL] = []
        do {
            for (step, index) in wanted.enumerated() {
                try Task.checkCancellation()
                await progress(step, wanted.count)
                let url = folder.appending(path: fileName(base: baseName, page: index, of: document.pageCount, png: png))
                try autoreleasepool {
                    guard let page = document.page(at: index), let image = PageImage.image(of: page, dpi: dpi) else {
                        throw PDFoundryError.unreadablePage(index + 1)
                    }
                    // A very large page is drawn at less than `dpi`; the file says what it really has.
                    try encode(image, to: url, png: png, dpi: PageImage.dpi(dpi, for: PageImage.displayedSize(of: page)))
                }
                written.append(url)
            }
            try Task.checkCancellation()
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return written
    }

    private nonisolated static func encode(_ image: CGImage, to url: URL, png: Bool, dpi: CGFloat) throws {
        let type = (png ? UTType.png : UTType.jpeg).identifier as CFString
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type, 1, nil) else { throw PDFoundryError.writeFailed }
        var properties: [CFString: Any] = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi]
        if !png { properties[kCGImageDestinationLossyCompressionQuality] = jpegQuality }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw PDFoundryError.writeFailed }
    }

    /// Removes the temporary folder of an export once the share sheet is done with it.
    nonisolated static func cleanUp(_ files: [URL]) {
        files.forEach(TemporaryFiles.remove)
    }
}

/// The copies made for the share sheet, each in its own folder in the temporary directory: "Share-…" for a document,
/// "Export-…" for pictures of pages, "New-…" for a document being made.
nonisolated enum TemporaryFiles {
    private static let prefixes = ["Share-", "Export-", "New-"]

    /// A place for a document while it is being made.
    static func newFile() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "New-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "Document.pdf")
    }

    /// A temporary copy to share, under the document's name.
    static func share(_ data: Data, named name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Share-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appending(path: name + ".pdf")
        try data.write(to: copy)
        return copy
    }

    private static func isOurs(_ folder: URL) -> Bool {
        prefixes.contains { folder.lastPathComponent.hasPrefix($0) }
    }

    /// Removes a shared file together with its folder.
    static func remove(_ file: URL) {
        let folder = file.deletingLastPathComponent()
        if isOurs(folder) { try? FileManager.default.removeItem(at: folder) }
    }

    /// Removes what an earlier run left behind (the app was closed while the share sheet was open). Called at launch,
    /// before anything can be shared.
    static func sweep(_ directory: URL = FileManager.default.temporaryDirectory) {
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for folder in folders where isOurs(folder) { try? FileManager.default.removeItem(at: folder) }
    }
}
