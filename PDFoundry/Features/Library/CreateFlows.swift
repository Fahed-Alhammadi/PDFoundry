import PhotosUI
import SwiftUI

/// Making new documents from a scan or from photos. Shared by the Documents tab's `+` menu and the Tools tab, so
/// both do exactly the same thing.
extension DocumentStore {
    /// The pages of a scan are read one at a time, as they are written.
    @discardableResult
    func createFromScan(pageCount: Int, progress: @escaping @MainActor @Sendable (Int, Int) -> Void = { _, _ in },
                        page: @escaping @MainActor @Sendable (Int) -> UIImage) async throws -> URL {
        try await create(named: "Scan \(Date.now.formatted(date: .abbreviated, time: .shortened))", count: pageCount,
                         progress: progress) { page($0) }.url
    }

    func createFromPhotos(_ items: [PhotosPickerItem],
                          progress: @escaping @MainActor @Sendable (Int, Int) -> Void = { _, _ in }) async throws -> PhotosResult {
        try await createFromPictures(count: items.count, progress: progress) { try? await items[$0].loadTransferable(type: Data.self) }
    }

    /// One page per picture that can be read. Nil or unreadable data is a picture left out, and is counted; when
    /// none can be read, nothing is made.
    func createFromPictures(count: Int, progress: @escaping @MainActor @Sendable (Int, Int) -> Void = { _, _ in },
                            data: @escaping @MainActor @Sendable (Int) async -> Data?) async throws -> PhotosResult {
        try await create(named: "Photos \(Date.now.formatted(date: .abbreviated, time: .shortened))", count: count,
                         progress: progress) { await data($0).flatMap(UIImage.init(data:)) }
    }

    private func create(named name: String, count: Int, progress: @escaping @MainActor @Sendable (Int, Int) -> Void,
                        next: @escaping @MainActor @Sendable (Int) async -> UIImage?) async throws -> PhotosResult {
        let file = try TemporaryFiles.newFile()
        defer { TemporaryFiles.remove(file) }
        let skipped = try await PicturePDF.write(count: count, to: file, progress: progress, next: next)
        return PhotosResult(url: try await take(file, named: name), skipped: skipped)
    }
}

/// A document made from photos, and how many of the chosen photos couldn't be read.
struct PhotosResult {
    let url: URL
    let skipped: Int

    /// What to tell the user about photos left out; nil when every one is in the document.
    var notice: String? {
        switch skipped {
        case 0: nil
        case 1: "1 photo couldn't be read, so it isn't in the new PDF."
        default: "\(skipped) photos couldn't be read, so they aren't in the new PDF."
        }
    }
}
