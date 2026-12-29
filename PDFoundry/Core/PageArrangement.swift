import PDFKit

/// The pages of a document in order, how each one is turned, and what leads to them: links on the pages and the table
/// of contents. A page change is one step from an arrangement to another, and Undo goes back to the one before.
///
/// PDFKit forgets where a link or a contents entry leads as soon as the page it leads to is taken out, even when the
/// page is put back at once (a move), and then saves it as leading to page 1. So the targets are read before the
/// change and set again after it. What leads to a page that is no longer in the document is taken out with it.
struct PageArrangement {
    private struct Target {
        let page: PDFPage
        let point: CGPoint
        let zoom: CGFloat

        init?(_ destination: PDFDestination?) {
            guard let destination, let page = destination.page else { return nil }
            self.page = page
            point = destination.point
            zoom = destination.zoom
        }

        var destination: PDFDestination { destination(on: nil) }

        /// The same place on another page.
        func destination(on other: PDFPage?) -> PDFDestination {
            let destination = PDFDestination(page: other ?? page, at: point)
            destination.zoom = zoom
            return destination
        }
    }

    private struct Link {
        let annotation: PDFAnnotation
        let host: PDFPage
        let target: Target
    }

    private struct Entry {
        let item: PDFOutline
        /// The title, which a redaction may take away.
        let title: String?
        let target: Target?
        /// Nil below the depth that is read (a broken file could nest without end): those entries are left alone.
        let children: [Entry]?
    }

    struct Item {
        let page: PDFPage
        var rotation: Int
    }

    var items: [Item]
    private var links: [Link]
    private let contents: Entry?

    init(_ document: PDFDocument) {
        items = (0..<document.pageCount).compactMap { index in
            document.page(at: index).map { Item(page: $0, rotation: $0.rotation) }
        }
        links = items.flatMap { item in
            item.page.annotations.compactMap { annotation in
                Target(PDFOperations.linkDestination(of: annotation)).map { Link(annotation: annotation, host: item.page, target: $0) }
            }
        }
        contents = document.outlineRoot.map { Self.entry($0, depth: 0) }
    }

    private static func entry(_ item: PDFOutline, depth: Int) -> Entry {
        let children = depth < 32 ? (0..<item.numberOfChildren).compactMap { item.child(at: $0) }.map { entry($0, depth: depth + 1) } : nil
        return Entry(item: item, title: item.label, target: Target(item.destination ?? (item.action as? PDFActionGoTo)?.destination), children: children)
    }

    /// Brings `document` into this arrangement.
    func apply(to document: PDFDocument) {
        let current = (0..<document.pageCount).compactMap(document.page(at:))
        let changes = items.map(\.page).difference(from: current, by: ===)
        // Removals come from the last page to the first, then insertions from the first to the last.
        for change in changes {
            switch change {
            case .remove(let index, _, _): document.removePage(at: index)
            case .insert(let index, let page, _): document.insert(page, at: index)
            }
        }
        for item in items where item.page.rotation != item.rotation { item.page.rotation = item.rotation }
        guard !changes.isEmpty else { return }

        let present = Set(items.map { ObjectIdentifier($0.page) })
        for link in links where present.contains(ObjectIdentifier(link.host)) {
            let isOnPage = link.host.annotations.contains { $0 === link.annotation }
            if present.contains(ObjectIdentifier(link.target.page)) {
                if !isOnPage { link.host.addAnnotation(link.annotation) }
                PDFOperations.lead(link.annotation, to: link.target.destination)
            } else if isOnPage {
                PDFOperations.leadNowhere(link.annotation, on: link.host)
            }
        }
        if let contents { fill(contents, present: present) }
    }

    /// Puts the entries that belong under `entry` there, in order.
    private func fill(_ entry: Entry, present: Set<ObjectIdentifier>) {
        guard let children = entry.children else { return }
        let wanted = children.flatMap { placed($0, present: present) }
        let current = (0..<entry.item.numberOfChildren).compactMap { entry.item.child(at: $0) }
        guard !wanted.elementsEqual(current, by: ===) else { return }
        for child in current { child.removeFromParent() }
        for (index, child) in wanted.enumerated() {
            child.removeFromParent()
            entry.item.insertChild(child, at: index)
        }
    }

    /// What stands for `entry` in the list: itself; when its page is gone, the entries under it that are left; and
    /// nothing for a heading without a page of its own once everything under it is gone.
    private func placed(_ entry: Entry, present: Set<ObjectIdentifier>) -> [PDFOutline] {
        if let target = entry.target, !present.contains(ObjectIdentifier(target.page)) {
            return (entry.children ?? []).flatMap { placed($0, present: present) }
        }
        fill(entry, present: present)
        if let target = entry.target {
            entry.item.destination = target.destination
        } else if entry.children?.isEmpty == false, entry.item.numberOfChildren == 0 {
            return []
        }
        return [entry.item]
    }
}

extension PageArrangement {
    /// The same links and contents with the pages of `document` as they are now: the way back from this arrangement.
    func withPages(of document: PDFDocument) -> PageArrangement {
        var result = self
        let now = PageArrangement(document)
        result.items = now.items
        // Links on pages that were added since: Undo takes their pages out, and Redo needs to know where they lead.
        let known = Set(links.map { ObjectIdentifier($0.annotation) })
        result.links += now.links.filter { !known.contains(ObjectIdentifier($0.annotation)) }
        return result
    }

    /// Links that led to a page of `old` lead to the page of `new` in the same place: pages were replaced (Redact, Make
    /// Searchable). Without it they would be saved as leading to page 1. With no pages given, every link leads
    /// again to where it led when this arrangement was read.
    func leadLinks(from old: [PDFPage] = [], to new: [PDFPage] = []) {
        for link in links {
            let place = old.firstIndex { $0 === link.target.page }
            guard old.isEmpty || place != nil else { continue }
            PDFOperations.lead(link.annotation, to: link.target.destination(on: place.map { new[$0] }))
        }
    }

    /// Contents entries that led to a page of `old`, now replaced by a redacted one in `document`, say only "Page 5": a
    /// title often repeats the words that were blacked out. Where they lead and their place in the list stay.
    func hideTitles(of old: [PDFPage], replacedBy new: [PDFPage], in document: PDFDocument) {
        eachEntry { entry in
            guard let place = old.firstIndex(where: { $0 === entry.target?.page }) else { return }
            let index = document.index(for: new[place])
            if index != NSNotFound { entry.item.label = "Page \(index + 1)" }
        }
    }

    /// Every contents entry has the title again that it had when this arrangement was read.
    func restoreTitles() {
        eachEntry { entry in
            if entry.item.label != entry.title { entry.item.label = entry.title }
        }
    }

    /// Every entry below the root.
    private func eachEntry(_ work: (Entry) -> Void) {
        func visit(_ entry: Entry) {
            for child in entry.children ?? [] {
                work(child)
                visit(child)
            }
        }
        if let contents { visit(contents) }
    }
}
