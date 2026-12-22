import PhotosUI
import SwiftUI

/// Making new documents from a scan or from photos. Shared by the Documents tab's `+` menu and the Tools tab, so
/// both do exactly the same thing.
extension DocumentStore {
    @discardableResult
    func createFromScan(_ images: [UIImage]) async throws -> URL {
        try await create(from: images, named: "Scan \(Date.now.formatted(date: .abbreviated, time: .shortened))")
    }

    func createFromPhotos(_ items: [PhotosPickerItem]) async throws -> PhotosResult {
        var pictures: [Data?] = []
        for item in items { pictures.append(try? await item.loadTransferable(type: Data.self)) }
        return try await createFromPictures(pictures)
    }

    /// One page per picture that can be read. Nil or unreadable data is a picture left out, and is counted; when
    /// none can be read, nothing is made.
    func createFromPictures(_ pictures: [Data?]) async throws -> PhotosResult {
        let images = pictures.compactMap { $0.flatMap(UIImage.init(data:)) }
        guard !images.isEmpty else { throw PDFoundryError.unreadableImage }
        let url = try await create(from: images, named: "Photos \(Date.now.formatted(date: .abbreviated, time: .shortened))")
        return PhotosResult(url: url, skipped: pictures.count - images.count)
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
