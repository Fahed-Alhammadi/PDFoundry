#if DEBUG
import AppKit

/// Debug builds only: the tests run inside the Debug app, so the files they save land in its Open Recent. At launch
/// (test runs and the Debug app alike) the recent files in the temporary folder are dropped. Release builds never
/// change the recent files.
enum DebugLeftovers {
    /// The recent files to keep: everything outside `temporary`, in the same order.
    static func recentsToKeep(_ urls: [URL], temporary: URL) -> [URL] {
        let folder = canonical(temporary.path(percentEncoded: false))
        let prefix = folder.hasSuffix("/") ? folder : folder + "/"
        return urls.filter { !canonical($0.path(percentEncoded: false)).hasPrefix(prefix) }
    }

    /// /var and /tmp are links to /private/var and /private/tmp.
    private static func canonical(_ path: String) -> String {
        for short in ["/var/", "/tmp/"] where path.hasPrefix(short) { return "/private" + path }
        return path
    }

    static func removeTemporaryRecents(controller: NSDocumentController = .shared,
                                       temporary: URL = FileManager.default.temporaryDirectory) {
        let all = controller.recentDocumentURLs
        let kept = recentsToKeep(all, temporary: temporary)
        guard kept.count != all.count else { return }
        controller.clearRecentDocuments(nil)
        for url in kept.reversed() { controller.noteNewRecentDocumentURL(url) }
    }
}
#endif
