import PDFKit
import SwiftUI

/// The document's table of contents (its outline). Choosing an entry goes to its page. Read-only.
struct ContentsSheet: View {
    let model: ReaderModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                OutlineGroup(model.outline, children: \.children) { entry in
                    Button {
                        model.go(to: entry)
                        dismiss()
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(entry.label)
                                .foregroundStyle(entry.page == nil ? .secondary : .primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if let index = entry.pageIndex {
                                Text("\(index + 1)")
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(entry.page == nil)
                    .accessibilityLabel(entry.pageIndex.map { "\(entry.label), page \($0 + 1)" } ?? entry.label)
                }
            }
            .overlay {
                if model.outline.isEmpty {
                    ContentUnavailableView("No Table of Contents", systemImage: "list.bullet.indent",
                                           description: Text("This PDF doesn't have one. When a PDF does, its chapters are listed here."))
                }
            }
            .navigationTitle("Contents")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// More › Document Info: what the file is, and its title, author, subject and keywords, which can be changed when
/// the document can be. Saving is one ordinary change: it is saved to the file and can be undone.
struct DocumentInfoSheet: View {
    let model: ReaderModel
    @Environment(\.dismiss) private var dismiss
    @State private var info: DocumentInfo?
    @State private var editable = DocumentInfo.Editable()

    var body: some View {
        NavigationStack {
            Form {
                if let info {
                    Section {
                        field("Title", text: $editable.title)
                        field("Author", text: $editable.author)
                        field("Subject", text: $editable.subject)
                        field("Keywords", text: $editable.keywords, prompt: "Separated by commas")
                    } footer: {
                        if !model.canEdit {
                            Text("This document can't be changed, so its information is read-only.")
                        }
                    }
                    Section("File") {
                        LabeledContent("Name", value: info.fileName)
                        LabeledContent("Location", value: info.location)
                        LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: Int64(info.fileSize), countStyle: .file))
                        LabeledContent("Pages", value: "\(info.pageCount)")
                        if let size = info.pageSize {
                            LabeledContent("Page Size", value: Self.describe(size))
                        }
                        if let created = info.created {
                            LabeledContent("Created", value: created.formatted(date: .abbreviated, time: .shortened))
                        }
                        if let modified = info.modified {
                            LabeledContent("Modified", value: modified.formatted(date: .abbreviated, time: .shortened))
                        }
                        if let creator = info.creator {
                            LabeledContent("Created With", value: creator)
                        }
                        if let producer = info.producer {
                            LabeledContent("Produced By", value: producer)
                        }
                    }
                }
            }
            .navigationTitle("Document Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if model.canEdit {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            model.setInfo(editable)
                            dismiss()
                        }
                        .disabled(editable == info?.editable)
                    }
                } else {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
            }
        }
        .onAppear {
            let current = model.info
            info = current
            editable = current.editable
        }
    }

    private func field(_ title: String, text: Binding<String>, prompt: String? = nil) -> some View {
        TextField(title, text: text, prompt: Text(prompt ?? title), axis: .vertical)
            .disabled(!model.canEdit)
            .foregroundStyle(model.canEdit ? .primary : .secondary)
            .labeledField(title)
    }

    /// "210 × 297 mm" where the metric system is used, "8.5 × 11 in" elsewhere.
    static func describe(_ size: CGSize, locale: Locale = .current) -> String {
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1)).locale(locale)
        if locale.measurementSystem == .us {
            return "\(Double(size.width / 72).formatted(format)) × \(Double(size.height / 72).formatted(format)) in"
        }
        let mm = { (points: CGFloat) in Double(points / 72 * 25.4).rounded() }
        return "\(mm(size.width).formatted(format)) × \(mm(size.height).formatted(format)) mm"
    }
}

private extension View {
    /// The field's name above it, so the name stays visible once something is typed (and at large text sizes).
    func labeledField(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            self
        }
        .padding(.vertical, 2)
    }
}
