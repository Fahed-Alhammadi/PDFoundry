import AppKit
import PDFKit
import SwiftUI

/// The main part of a document window, under the toolbar: the read-only notice or the tool row, a banner while a
/// tool is in use, and the page canvas. The questions the reader asks are sheets and alerts on the window.
struct ReaderWindowView: View {
    let state: ReaderWindowState

    var body: some View {
        if let model = state.model {
            ReaderContent(state: state, model: model)
                // A new model (Revert To, a version) gets a new canvas.
                .id(ObjectIdentifier(model))
        } else {
            Color.clear
        }
    }
}

private struct ReaderContent: View {
    @Bindable var state: ReaderWindowState
    @Bindable var model: ReaderModel

    var body: some View {
        VStack(spacing: 0) {
            if state.isReadOnly, model.document != nil {
                ReadOnlyNotice()
            } else if model.mode != .reading {
                ModeBanner(model: model)
            } else if model.toolMode == .markup {
                MarkupRow(state: state, model: model)
            } else if model.toolMode == .fillSign {
                FillSignRow(state: state)
            } else if model.toolMode == .redact {
                RedactRow(state: state, model: model)
            }
            ZStack(alignment: .bottom) {
                MacPDFView(model: model)
                if let hint = model.hint {
                    Text(hint)
                        .font(.callout)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .glassEffect()
                        .padding(.bottom, 16)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(minWidth: 420, minHeight: 320)
        .sheet(isPresented: Binding(get: { state.textPrompt != nil }, set: { if !$0 { state.textPrompt = nil } })) {
            TextPromptSheet(title: state.textPromptTitle, text: state.textPrompt ?? "") { text in model.beginPlacing(text: text) }
        }
        .sheet(isPresented: $state.showOrganizer, onDismiss: { state.organizerClosed() }) {
            OrganizerView(model: model, documentName: state.documentName())
        }
        .sheet(item: $state.signatureRequest) { kind in
            SignatureSheet(store: state.signatureLibrary.store(for: kind)) { image in model.beginPlacing(signature: image) }
        }
        // A click on a signature field. The field is taken now: the sheet clears `signingField` as it closes,
        // before the pick arrives.
        .sheet(isPresented: Binding(get: { model.signingField != nil }, set: { if !$0 { model.signingField = nil } })) {
            if let field = model.signingField {
                SignatureSheet(store: state.signatureLibrary.signatures) { image in model.sign(field, with: image) }
            }
        }
        .sheet(item: $model.commentDraft) { draft in
            CommentSheet(text: draft.comment?.contents ?? "", isNew: draft.comment == nil) { text in
                if let comment = draft.comment {
                    model.updateComment(comment, text: text)
                } else if let point = draft.point {
                    model.addComment(at: point, text: text)
                }
            } onDelete: {
                if let comment = draft.comment { model.updateComment(comment, text: "") }
            }
        }
        .alert("Apply Redactions?", isPresented: $state.askToApplyRedactions) {
            // On a saved file the Versions warning follows.
            Button("Apply", role: .destructive) { state.applyRedactions() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(MarkupRow.redactionWarning)
        }
        // Every button answers (Esc is Cancel); the answer clears the question, so closing the alert itself does nothing.
        .alert("Apply the redactions?", isPresented: Binding(get: { model.leaveRequest != nil }, set: { _ in })) {
            Button("Apply") { state.answerLeave(.apply) }
            Button("Discard", role: .destructive) { state.answerLeave(.discard) }
            Button("Cancel", role: .cancel) { state.answerLeave(.cancel) }
        } message: {
            Text(MarkupRow.redactionWarning)
        }
        .sheet(isPresented: $state.showProtect) {
            ProtectSheet(name: state.documentName()) { password, window in
                await state.protect(password: password, warningOn: window)
            }
        }
        .confirmationDialog("Remove the password from “\(state.documentName())”?", isPresented: $state.askToRemovePassword) {
            Button("Remove Password", role: .destructive) { state.removePassword() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Anyone who has the file will be able to open it.")
        }
        .alert("Couldn't Make the Change", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

/// One line saying why nothing can be changed.
private struct ReadOnlyNotice: View {
    var body: some View {
        Label("This document's owner doesn't allow changes, so it's read-only.", systemImage: "lock.fill")
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(.bar)
            .overlay(alignment: .bottom) { Divider() }
    }
}

/// While a tool draws, places or waits for a click: what to do, and the buttons to finish.
private struct ModeBanner: View {
    let model: ReaderModel

    var body: some View {
        HStack(spacing: 12) {
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            switch model.mode {
            case .drawing:
                Button("Cancel") { model.cancelMode() }
                Button("Done") { model.commitDrawing() }
                    .keyboardShortcut(.defaultAction)
            case .placing:
                Button("Cancel") { model.cancelMode() }
                Button("Place") { model.commitPlacement() }
                    .keyboardShortcut(.defaultAction)
            case .shaping:
                Button("Done") { model.cancelMode() }
                    .keyboardShortcut(.defaultAction)
            case .commenting:
                Button("Cancel") { model.cancelMode() }
            case .reading:
                EmptyView()
            }
        }
        .controlSize(.regular)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var text: String {
        switch model.mode {
        case .drawing: "Draw on the page with the mouse or trackpad, then click Done."
        case .placing: "Drag to move. Drag the round handle to resize."
        case .shaping:
            {
                let name = model.shapeKind.title.lowercased()
                let article = name.first.map { "aeiou".contains($0) } == true ? "an" : "a"
                return "Drag on the page to draw \(article) \(name)."
            }()
        case .commenting: "Click where the comment goes."
        case .reading: ""
        }
    }
}

/// The Markup tools, under the toolbar while Markup is on: Highlight (four colours), Underline, Strikethrough,
/// Text, Draw, Shapes (four shapes and a colour), Comment and Redact. Text markup works on the selected text.
struct MarkupRow: View {
    let state: ReaderWindowState
    let model: ReaderModel
    @AppStorage("markup.highlightColor") private var highlightName = "Yellow"

    /// The highlight colours iOS uses (its Light Mode system colours at a set strength over white, as solid
    /// colours: PDFKit drops transparency when it writes a highlight), so a highlight made here looks the same.
    static let highlights: [(name: String, color: NSColor)] = [
        ("Yellow", onWhite(255, 204, 0, 0.5)),
        ("Green", onWhite(52, 199, 89, 0.4)),
        ("Pink", onWhite(255, 45, 85, 0.4)),
        ("Blue", onWhite(0, 136, 255, 0.35)),
    ]

    /// iOS's Light Mode system red (sRGB), for Underline and Strikethrough.
    static let markRed = NSColor(srgbRed: 255 / 255, green: 56 / 255, blue: 60 / 255, alpha: 1)

    static func onWhite(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat) -> NSColor {
        func mix(_ c: CGFloat) -> CGFloat { c / 255 * alpha + (1 - alpha) }
        return NSColor(srgbRed: mix(red), green: mix(green), blue: mix(blue), alpha: 1)
    }

    static let redactionWarning = "Redacting removes everything under the boxes for good. Each redacted page becomes an image, so its text can no longer be selected or searched, and its form fields and marks are pressed into it."

    private var highlightColor: NSColor {
        (Self.highlights.first { $0.name == highlightName } ?? Self.highlights[0]).color
    }

    var body: some View {
        HStack(spacing: 2) {
            Menu {
                ForEach(Self.highlights, id: \.name) { entry in
                    Button {
                        highlightName = entry.name
                        mark(.highlight, color: entry.color)
                    } label: {
                        Label(entry.name, systemImage: entry.name == highlightName ? "checkmark" : "circle.fill")
                    }
                }
            } label: {
                Label("Highlight", systemImage: "highlighter")
            } primaryAction: {
                mark(.highlight, color: highlightColor)
            }
            .menuStyle(.button)
            .fixedSize()
            .help("Highlight the selected text (\(highlightName)). Click the arrow for other colours.")

            tool("Underline", symbol: "underline") { mark(.underline, color: Self.markRed) }
            tool("Strikethrough", symbol: "strikethrough") { mark(.strikeOut, color: Self.markRed) }
            Divider().frame(height: 18).padding(.horizontal, 4)
            tool("Text", symbol: "textformat") { state.askForText() }
            tool("Draw", symbol: "scribble.variable", on: model.mode == .drawing) { model.beginDrawing() }
            shapes
            tool("Comment", symbol: "text.bubble", on: model.mode == .commenting) { model.beginComment() }
            Divider().frame(height: 18).padding(.horizontal, 4)
            tool("Redact", symbol: "rectangle.dashed.badge.record") { model.beginRedaction() }
            Spacer()
        }
        .buttonStyle(.borderless)
        .labelStyle(.iconOnly)
        .controlSize(.large)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var shapes: some View {
        Menu {
            ForEach(ShapeKind.allCases, id: \.self) { kind in
                Button(kind.title, systemImage: kind.symbol) { model.beginShape(kind, color: model.shapeColor) }
            }
            Divider()
            ForEach(ShapeKind.colors, id: \.name) { entry in
                Button {
                    model.shapeColor = entry.color
                } label: {
                    if entry.color == model.shapeColor {
                        Label(entry.name, systemImage: "checkmark")
                    } else {
                        Text(entry.name)
                    }
                }
            }
        } label: {
            Label("Shapes", systemImage: "square.on.circle")
        }
        .menuStyle(.button)
        .fixedSize()
        .background(model.mode == .shaping ? Color.accentColor.opacity(0.18) : .clear, in: .rect(cornerRadius: 6))
        .help("Draw a rectangle, ellipse, line or arrow")
    }

    private func tool(_ title: String, symbol: String, on: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .frame(width: 30, height: 24)
                .contentShape(.rect)
        }
        .background(on ? Color.accentColor.opacity(0.18) : .clear, in: .rect(cornerRadius: 6))
        .help(title)
        .accessibilityLabel(title)
    }

    /// Text markup over the selected text. Without a selection, a hint says what to do.
    private func mark(_ type: PDFAnnotationSubtype, color: NSColor) {
        guard model.hasSelection else {
            model.show(hint: "Select text on the page first.")
            return
        }
        model.markup(type, color: color)
    }
}

/// What a Fill & Sign tool does.
enum FillSignAction: Equatable {
    case signature, initials, text, date
    case mark(Mark)
}

extension ReaderWindowState {
    /// Asks for text to place, starting with `text`.
    func askForText(_ text: String = "", title: String = "Add Text") {
        textPromptTitle = title
        textPrompt = text
    }

    /// Runs a Fill & Sign tool.
    func fillSign(_ action: FillSignAction) {
        guard let model, !isReadOnly else { return }
        switch action {
        case .signature: signatureRequest = .signature
        case .initials: signatureRequest = .initials
        case .text: askForText()
        // Today's date, which can be changed before it is placed.
        case .date: askForText(ReaderModel.todayText(), title: "Add Date")
        case .mark(let mark): model.beginPlacing(mark: mark)
        }
    }
}

/// The Fill & Sign tools, under the toolbar while Fill & Sign is on: Signature, Initials, Text, Date, Check and
/// Cross. Form fields need no tool: click one and type (Tab goes to the next), or click a signature field to sign it.
struct FillSignRow: View {
    let state: ReaderWindowState

    struct Item {
        let title: String
        let symbol: String
        let action: FillSignAction
    }

    static let items = [
        Item(title: "Signature", symbol: "signature", action: .signature),
        Item(title: "Initials", symbol: "characters.uppercase", action: .initials),
        Item(title: "Text", symbol: "textformat", action: .text),
        Item(title: "Date", symbol: "calendar", action: .date),
    ] + Mark.allCases.map { Item(title: $0.title, symbol: $0.symbol, action: .mark($0)) }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Self.items, id: \.title) { item in
                Button {
                    state.fillSign(item.action)
                } label: {
                    Label(item.title, systemImage: item.symbol)
                        .padding(.horizontal, 6)
                        .frame(height: 24)
                        .contentShape(.rect)
                }
                .help(help(for: item))
                if item.action == .date {
                    Divider().frame(height: 18).padding(.horizontal, 4)
                }
            }
            Spacer()
        }
        .buttonStyle(.borderless)
        .labelStyle(.titleAndIcon)
        .controlSize(.large)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func help(for item: Item) -> String {
        switch item.action {
        case .signature: "Place a saved signature, draw a new one, or use a picture of it"
        case .initials: "Place your initials"
        case .text: "Type text and place it on the page"
        case .date: "Place today's date"
        case .mark(let mark): "Place a \(mark.title.lowercased()) mark"
        }
    }
}

/// The Redact tools: mark the selected text, apply the boxes, or finish.
private struct RedactRow: View {
    let state: ReaderWindowState
    let model: ReaderModel

    var body: some View {
        HStack(spacing: 12) {
            Text(model.pendingRedactionCount == 0 ? "Drag over what to black out, or select text."
                                                 : "Boxes are blacked out only when you apply them.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Redact Selected Text", systemImage: "text.viewfinder") { model.addRedactionsForSelection() }
                .disabled(!model.hasSelection)
            Button(model.pendingRedactionCount == 0 ? "Apply" : "Apply (\(model.pendingRedactionCount))") {
                state.askToApplyRedactions = true
            }
            .disabled(model.pendingRedactionCount == 0)
            Button("Done") { model.closeToolMode() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// Markup › Text, Fill & Sign › Text and Date: the text to place.
private struct TextPromptSheet: View {
    let title: String
    @State var text: String
    let onAdd: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
            Text("Type the text, then drag it into place.")
                .foregroundStyle(.secondary)
            TextField("Text", text: $text)
                .textFieldStyle(.roundedBorder)
                .frame(width: 320)
                .onSubmit(add)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add", action: add)
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
    }

    private func add() {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        onAdd(text)
        dismiss()
    }
}

/// Writes a new comment, or reads, edits and deletes one. Done saves; an empty comment is not kept.
private struct CommentSheet: View {
    @State var text: String
    let isNew: Bool
    let onDone: (String) -> Void
    let onDelete: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isNew ? "New Comment" : "Comment")
                .font(.headline)
            TextEditor(text: $text)
                .font(.body)
                .frame(width: 360, height: 140)
                .scrollContentBackground(.hidden)
                .padding(4)
                .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.separator) }
                .accessibilityLabel("Comment")
            HStack {
                if !isNew {
                    Button("Delete Comment", role: .destructive) {
                        onDelete()
                        dismiss()
                    }
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Done") {
                    onDone(text)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isNew && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
    }
}

/// Protect with Password…: the password twice and the warning, as on iOS. The password stays in this sheet's memory
/// until it is handed to `onProtect`; it is never saved anywhere. On a saved file the Versions warning follows.
private struct ProtectSheet: View {
    let name: String
    /// Protects the document (the Versions warning goes on this sheet's window); returns an error message, or nil
    /// when it worked or was cancelled.
    let onProtect: (String, NSWindow?) async -> String?

    @Environment(\.dismiss) private var dismiss
    @State private var form = ProtectForm()
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var sheetWindow: NSWindow?
    @FocusState private var focus: Field?

    private enum Field { case password, confirm }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Protect “\(name)” with a Password")
                .font(.headline)
            Form {
                SecureField("Password:", text: $form.password)
                    .focused($focus, equals: .password)
                    .onSubmit { focus = .confirm }
                SecureField("Confirm:", text: $form.confirm)
                    .focused($focus, equals: .confirm)
                    .onSubmit { if form.canProtect { protect() } }
            }
            VStack(alignment: .leading, spacing: 6) {
                if form.mismatch {
                    Text("The passwords don't match.").foregroundStyle(.red)
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red)
                }
                Label(ProtectForm.warning, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Protect", action: protect)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!form.canProtect || isWorking)
            }
        }
        .padding(20)
        .frame(width: 420)
        .background(WindowReader { sheetWindow = $0 })
        .onAppear { focus = .password }
    }

    private func protect() {
        guard form.canProtect, !isWorking else { return }
        isWorking = true
        let password = form.password
        Task {
            defer { isWorking = false }
            if let error = await onProtect(password, sheetWindow) {
                errorMessage = error
            } else {
                form = ProtectForm()
                dismiss()
            }
        }
    }
}

/// Hands over the window a SwiftUI view is in, once it is in one.
private struct WindowReader: NSViewRepresentable {
    let found: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in found(view?.window) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}
