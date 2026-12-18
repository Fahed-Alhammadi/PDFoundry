import Foundation

// Shared by the iPhone/iPad library (`DocumentStore`) and the Mac's Tools, so new files get the same names
// everywhere. Moved here unchanged from `DocumentStore.swift`.

/// Names for the new files the tools write.
nonisolated enum FileNaming {
    /// The name of a Split part, without the extension: "<name> (part 1)", "(part 2)"… `index` counts from 0.
    static func splitPart(of name: String, index: Int) -> String {
        "\(name) (part \(index + 1))"
    }

    /// A file in `folder` that doesn't exist yet: "<base>.<ext>", else "<base> 2.<ext>", "<base> 3.<ext>"…
    /// A name in `taken` counts as existing (for several new files chosen before any is written).
    static func freeURL(base: String, extension ext: String, in folder: URL, taken: Set<String> = []) -> URL {
        let suffix = ext.isEmpty ? "" : "." + ext
        var candidate = folder.appending(path: base + suffix)
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) || taken.contains(candidate.lastPathComponent) {
            candidate = folder.appending(path: "\(base) \(counter)\(suffix)")
            counter += 1
        }
        return candidate
    }
}
