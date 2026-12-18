import AppKit
import PDFKit
import SwiftUI

/// Extract Pages: click the pages to copy into a new document (⌘A selects all). The new document opens as an
/// untitled "<name> (pages)" window; the source is only read.
struct ExtractSheet: View {
    let input: ToolInput
    let close: () -> Void

    /// The input read into memory, unlocked; only shown, never changed.
    @State private var document: PDFDocument?
    @State private var selection: Set<Int> = []
    @State private var errorMessage: String?

    private let columns = [GridItem(.adaptive(minimum: 96, maximum: 120), spacing: 14)]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ToolSheetHeader(title: selection.isEmpty ? "Extract Pages" : "\(selection.count) Selected",
                            detail: "Click the pages to copy into a new document. “\(input.name)” stays as it is.")
            ScrollView {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(0..<input.pageCount, id: \.self) { index in
                        cell(index)
                    }
                }
                .padding(6)
            }
            .frame(height: 320)
            .background(Color(nsColor: .underPageBackgroundColor), in: .rect(cornerRadius: 8))
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(selection.count == input.pageCount ? "Deselect All" : "Select All") {
                    selection = selection.count == input.pageCount ? [] : Set(0..<input.pageCount)
                }
                .keyboardShortcut("a")
                Spacer()
                Button("Cancel", action: close)
                    .keyboardShortcut(.cancelAction)
                Button(selection.count == 1 ? "Extract 1 Page" : selection.isEmpty ? "Extract" : "Extract \(selection.count) Pages",
                       action: extract)
                    .keyboardShortcut(.defaultAction)
                    .disabled(selection.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 560)
        .task {
            let pdf = PDFDocument(data: input.data)
            if let pdf, pdf.isLocked, let password = input.password { _ = pdf.unlock(withPassword: password) }
            document = pdf
        }
    }

    private func cell(_ index: Int) -> some View {
        let selected = selection.contains(index)
        return VStack(spacing: 6) {
            PageThumbnail(page: document?.page(at: index), height: 110)
                .padding(4)
                .background(selected ? Color.accentColor.opacity(0.25) : .clear, in: .rect(cornerRadius: 6))
                .overlay(alignment: .topTrailing) { if selected { SelectedBadge() } }
            Text("\(index + 1)")
                .font(.caption)
                .padding(.horizontal, 6)
                .background(selected ? Color.accentColor : .clear, in: .capsule)
                .foregroundStyle(selected ? .white : .secondary)
        }
        .contentShape(.rect)
        .onTapGesture {
            if selected { selection.remove(index) } else { selection.insert(index) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Page \(index + 1)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction {
            if selected { selection.remove(index) } else { selection.insert(index) }
        }
    }

    private func extract() {
        do {
            try MacTools.extract(selection.sorted(), from: input)
            close()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
