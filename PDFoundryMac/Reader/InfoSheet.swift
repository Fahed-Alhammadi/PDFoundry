import SwiftUI

/// View › Document Info (⌘I): the document's title, author, subject and keywords, which can be changed when the
/// document can be, and what the file is. Save is one ordinary change: one Undo step, saved by autosave.
struct InfoSheet: View {
    let info: DocumentInfo
    let canEdit: Bool
    let onSave: (DocumentInfo.Editable) -> Void
    @State private var editable: DocumentInfo.Editable
    @Environment(\.dismiss) private var dismiss

    init(info: DocumentInfo, canEdit: Bool, onSave: @escaping (DocumentInfo.Editable) -> Void) {
        self.info = info
        self.canEdit = canEdit
        self.onSave = onSave
        _editable = State(initialValue: info.editable)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    field("Title", text: $editable.title)
                    field("Author", text: $editable.author)
                    field("Subject", text: $editable.subject)
                    field("Keywords", text: $editable.keywords, prompt: "Separated by commas")
                } footer: {
                    if !canEdit {
                        Text("This document can't be changed, so its information is read-only.")
                            .foregroundStyle(.secondary)
                    }
                }
                Section("File") {
                    LabeledContent("Name", value: info.fileName)
                    LabeledContent("Location") {
                        Text(info.location)
                            .textSelection(.enabled)
                            .lineLimit(3)
                            .truncationMode(.middle)
                    }
                    if info.fileSize > 0 {
                        LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: Int64(info.fileSize), countStyle: .file))
                    }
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
            .formStyle(.grouped)

            HStack {
                Spacer()
                if canEdit {
                    Button("Cancel", role: .cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("Save") {
                        onSave(editable)
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(editable == info.editable)
                } else {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                    // Esc closes it too.
                    Button("") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .opacity(0)
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
        .frame(width: 460)
        .frame(minHeight: 420)
        .navigationTitle("Document Info")
    }

    private func field(_ title: String, text: Binding<String>, prompt: String? = nil) -> some View {
        TextField(title, text: text, prompt: Text(prompt ?? title))
            .disabled(!canEdit)
    }

    /// "210 × 297 mm" where the metric system is used, "8.5 × 11 in" elsewhere (as on iPhone and iPad).
    static func describe(_ size: CGSize, locale: Locale = .current) -> String {
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1)).locale(locale)
        if locale.measurementSystem == .us {
            return "\(Double(size.width / 72).formatted(format)) × \(Double(size.height / 72).formatted(format)) in"
        }
        let mm = { (points: CGFloat) in Double(points / 72 * 25.4).rounded() }
        return "\(mm(size.width).formatted(format)) × \(mm(size.height).formatted(format)) mm"
    }
}

/// Shown in the rare case the document went away while the sheet opened: one line and Done.
struct InfoUnavailableSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Document Info isn't available for this document.")
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onExitCommand { dismiss() }
    }
}
