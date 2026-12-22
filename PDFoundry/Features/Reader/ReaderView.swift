import PDFKit
import SwiftUI

struct ReaderView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(DocumentStore.self) private var store
    @Environment(SignatureStore.self) private var signatures
    @AppStorage(SettingsKey.horizontalScroll) private var horizontalScroll = false
    @State private var model: ReaderModel

    @State private var showPages = false
    @State private var showSignatures = false
    @State private var showInitials = false
    @State private var showTextPrompt = false
    @State private var textPromptTitle = "Add Text"
    @State private var newText = ""
    @State private var password = ""
    @State private var wrongPassword = false
    @State private var askToRevert = false
    @State private var showProtect = false
    @State private var askToRemovePassword = false
    /// The temporary copy handed to the share sheet.
    @State private var shared: URL?
    @State private var askToApplyRedactions = false
    @State private var toolSheet: ReaderTool?
    /// A tool asked for by the Tools tab, waiting for a locked document to be unlocked.
    @State private var waitingTool: ReaderTool?
    @State private var askToReload = false
    @State private var askToReplace = false
    /// The user tried to leave while the edits weren't saved: once the question is answered, the reader closes.
    @State private var leaveAfterResolving = false
    @State private var showContents = false
    @State private var barHeight: CGFloat = 0
    @State private var showInfo = false

    init(url: URL) {
        _model = State(initialValue: ReaderModel(url: url))
    }

    var body: some View {
        content
            .navigationTitle(model.title)
            .navigationBarTitleDisplayMode(.inline)
            // While redaction boxes wait, the reader's own back button asks first (this also turns off swipe-back).
            .navigationBarBackButtonHidden(model.mode != .reading || model.toolMode == .redact || model.pendingRedactionCount > 0
                || model.saveProblem != nil)
            .toolbar(.hidden, for: .tabBar)
            .toolbar { toolbar }
            .safeAreaInset(edge: .bottom) {
                bottomBar.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { barHeight = $0 }
            }
            .sheet(isPresented: $showPages) {
                PageOrganizerView(model: model)
                    .presentationSizing(.page)
            }
            .sheet(isPresented: $showSignatures) {
                SignatureSheet { image in
                    model.beginPlacing(signature: image)
                }
            }
            .sheet(isPresented: Binding(get: { model.signingField != nil }, set: { if !$0 { model.signingField = nil } })) {
                // The field is taken now: the sheet clears `signingField` as it closes, before the pick arrives.
                if let field = model.signingField {
                    SignatureSheet { image in model.sign(field, with: image) }
                }
            }
            .sheet(isPresented: $showInitials) {
                SignatureSheet(kind: .initials) { image in
                    model.beginPlacing(signature: image)
                }
            }
            .alert(textPromptTitle, isPresented: $showTextPrompt) {
                TextField("Text", text: $newText)
                Button("Cancel", role: .cancel) {}
                Button("Add") { model.beginPlacing(text: newText) }
            } message: {
                Text("Type the text, then drag it into place.")
            }
            .alert("Couldn't Save", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
                Button("Save a Copy in PDFoundry") { saveCopy() }
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
            .confirmationDialog("Revert “\(model.title)” to the original?", isPresented: $askToRevert, titleVisibility: .visible) {
                Button("Revert to Original", role: .destructive) { model.revertToOriginal() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Everything you changed since opening this document will be removed.")
            }
            .sheet(isPresented: $showProtect) {
                ProtectSheet(name: model.title) { password in
                    guard !model.protect(with: password) else { return nil }
                    // Shown in this sheet, not again in the reader's own alert.
                    let message = model.errorMessage
                    model.errorMessage = nil
                    return message ?? "The file couldn't be protected."
                }
            }
            .confirmationDialog("Remove the password from “\(model.title)”?", isPresented: $askToRemovePassword, titleVisibility: .visible) {
                Button("Remove Password", role: .destructive) { model.removePassword() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Anyone who has the file will be able to open it.")
            }
            .alert("Apply Redactions?", isPresented: $askToApplyRedactions) {
                Button("Apply", role: .destructive) { model.applyRedactions() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(Self.redactionWarning)
            }
            .alert("Apply the redactions?", isPresented: Binding(get: { model.leaveRequest != nil }, set: { if !$0 { model.leaveRequest = nil } })) {
                Button("Apply") {
                    let request = model.leaveRequest
                    // Not redacted: the reader says so, and stays with the boxes.
                    guard model.applyRedactions() else { return }
                    // Undo right after Apply would only take the redactions back again.
                    if request != .undo, request != .redo { finishLeaving(request) }
                }
                Button("Discard", role: .destructive) {
                    let request = model.leaveRequest
                    model.discardRedactions()
                    finishLeaving(request)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(Self.redactionWarning)
            }
            .alert("Nothing Was Redacted", isPresented: $model.redactionFailed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("A page couldn't be redacted, so the document wasn't changed. Your boxes are still there. Close other apps and try again.")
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
                .presentationDetents([.medium, .large])
            }
            .alert(saveProblemTitle, isPresented: Binding(get: { model.showSaveProblem }, set: { model.showSaveProblem = $0 })) {
                Button("Save a Copy") { saveCopyAndContinue() }
                    .keyboardShortcut(.defaultAction)
                if model.saveProblem == .changedElsewhere {
                    Button("Reload") { askToReload = true }
                    Button("Replace", role: .destructive) { askToReplace = true }
                } else {
                    Button("Try Again") {
                        model.retrySave()
                        if model.saveProblem == nil { finishResolving() }
                    }
                }
                Button("Cancel", role: .cancel) { leaveAfterResolving = false }
            } message: {
                Text(saveProblemMessage)
            }
            .alert("Discard your edits and open the changed file?", isPresented: $askToReload) {
                Button("Reload", role: .destructive) {
                    Task {
                        await model.reloadFromSource()
                        if model.saveProblem == nil { finishResolving() }
                    }
                }
                Button("Cancel", role: .cancel) { leaveAfterResolving = false }
            }
            .alert("Replace the other version with yours?", isPresented: $askToReplace) {
                Button("Replace", role: .destructive) {
                    if model.replaceSource() { finishResolving() }
                }
                Button("Cancel", role: .cancel) { leaveAfterResolving = false }
            } message: {
                Text("The changes made elsewhere will be lost.")
            }
            .sheet(isPresented: $showContents) {
                ContentsSheet(model: model)
                    .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $showInfo) {
                DocumentInfoSheet(model: model)
            }
            .sheet(isPresented: Binding(get: { shared != nil }, set: { if !$0 { finishSharing() } })) {
                if let shared { ShareSheet(items: [shared]) }
            }
            .sheet(item: $toolSheet) { tool in
                switch tool {
                // Tall enough for the preview and every control without scrolling (iPad's form size is too short).
                case .pageNumbers: PageNumbersSheet(model: model).presentationSizing(.page)
                case .watermark: WatermarkSheet(model: model).presentationSizing(.page)
                case .makeSearchable: OCRSheet(model: model).presentationDetents([.medium])
                case .redact: EmptyView()
                }
            }
            .task {
                // So Protect on the Tools tab can hand this reader the password (it may still be alive in its tab).
                store.attach(model)
                await model.load()
                if let tool = store.takeReaderTool(for: model.url) {
                    if model.isLocked { waitingTool = tool } else { open(tool) }
                }
            }
            .onChange(of: model.isLocked) { _, locked in
                if !locked, let tool = waitingTool {
                    waitingTool = nil
                    open(tool)
                }
            }
            .onChange(of: scenePhase) { _, _ in
                // Leaving the foreground: the last edit is written now, under a background task. Coming back:
                // anything left waiting when background time ran out is written.
                model.flushSaves()
            }
            .onDisappear {
                model.syncFields()
                // The Documents list refreshes at once; once the last save is on disk it refreshes again, so the
                // thumbnail and size show the saved file.
                Task {
                    await model.saved()
                    await store.refresh()
                }
            }
    }

    /// Opens a tool on the document. A document that can't be changed shows the read-only notice instead.
    private func open(_ tool: ReaderTool) {
        guard model.canEdit else {
            model.show(hint: "This document's owner doesn't allow changes, so it's read-only.", for: .seconds(4))
            return
        }
        if tool == .redact {
            model.beginRedaction()
        } else {
            toolSheet = tool
        }
    }

    static let redactionWarning = "Redacting removes everything under the boxes for good. Each redacted page becomes an image, so its text can no longer be selected or searched, and its form fields and marks are pressed into it."

    private func finishLeaving(_ request: ReaderModel.LeaveRequest?) {
        switch request {
        case .closeRedact: model.toolMode = .none
        case .leaveDocument: dismiss()
        case .revert: askToRevert = true
        case .removePassword: askToRemovePassword = true
        case .undo: model.undo()
        case .redo: model.redo()
        case .organizePages: showPages = true
        case nil: break
        }
    }

    /// Opens a comment to read, edit or delete it.
    private func openComment(_ comment: PDFAnnotation) {
        model.selectedAnnotation = nil
        model.commentDraft = ReaderModel.CommentDraft(comment: comment)
    }

    private var saveProblemTitle: String {
        model.saveProblem == .unreachable ? "Couldn't Save" : "“\(model.title)” was changed outside PDFoundry"
    }

    private var saveProblemMessage: String {
        model.saveProblem == .unreachable
            ? "“\(model.title)” can't be reached right now."
            : "Another app or device changed this file after you opened it. Your edits haven't been saved to it."
    }

    /// Save a Copy, after a conflict: the edited document becomes a new document in PDFoundry and the reader carries
    /// on with it. The original file is not touched.
    private func saveCopyAndContinue() {
        guard let document = model.document else { return }
        Task {
            do {
                // A protected document's copy keeps its password.
                let copy = try await store.save(document, named: model.title, password: model.password)
                model.continueOn(copy)
                finishResolving()
            } catch {
                leaveAfterResolving = false
                model.errorMessage = error.localizedDescription
            }
        }
    }

    /// The share sheet is done: its temporary copy is removed.
    private func finishSharing() {
        if let shared { TemporaryFiles.remove(shared) }
        shared = nil
    }

    /// The question about unsaved edits was answered: if it was asked on the way out, the reader closes now.
    private func finishResolving() {
        if leaveAfterResolving { dismiss() }
        leaveAfterResolving = false
    }

    /// When the file can't be changed where it is, the edited document is kept as a new one inside PDFoundry.
    private func saveCopy() {
        guard let document = model.document else { return }
        Task {
            // A protected document's copy keeps its password.
            do {
                try await store.save(document, named: model.title, password: model.password)
                dismiss()
            } catch {
                model.errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if model.isLoading {
            // Reading a file on the device is too quick for a label; a download from iCloud says what it is doing.
            ProgressView(model.isDownloading ? "Downloading from iCloud…" : "")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.document == nil {
            ContentUnavailableView("Unable to Open", systemImage: "doc.questionmark", description: Text("This file isn't a readable PDF."))
        } else if model.isLocked {
            lockedView
        } else {
            ZStack {
                PDFKitView(model: model, horizontal: horizontalScroll, barHeight: barHeight)

                BoxOverlay(model: model)
                if model.mode == .reading, model.selectedAnnotation != nil {
                    SelectionOverlay(model: model) { comment in openComment(comment) }
                }
                if model.mode == .drawing {
                    DrawingCanvas(drawing: $model.drawing)
                }
                if model.mode == .placing, let current = model.placement {
                    // The binding can be read once more after the placement is cleared, so it falls back to the last value.
                    PlacementOverlay(placement: Binding(get: { model.placement ?? current }, set: { model.placement = $0 }),
                                     avoiding: model.lastPlacedRect)
                }
            }
            .ignoresSafeArea()
            .overlay(alignment: .top) {
                VStack(spacing: 8) {
                    saveProblemNotice
                    banner
                }
            }
            .overlay(alignment: .bottomLeading) { pageBadge }
            .animation(reduceMotion ? nil : .snappy, value: model.hint)
        }
    }

    @ViewBuilder
    private var banner: some View {
        if let text = bannerText {
            Text(text)
                .font(.footnote.weight(.medium))
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .glassEffect()
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    /// Stays on screen while the edits aren't in the file; tapping it brings the question back.
    @ViewBuilder
    private var saveProblemNotice: some View {
        if let problem = model.saveProblem {
            Button {
                model.showSaveProblem = true
            } label: {
                Label(problem == .unreachable ? "Not saved: file can't be reached" : "Not saved: file changed elsewhere",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .symbolRenderingMode(.multicolor)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .padding(.top, 8)
            .padding(.horizontal, 16)
            .accessibilityHint("Shows what you can do with your edits")
        }
    }

    private var bannerText: String? {
        switch model.mode {
        case .drawing: "Draw on the page, then tap Done."
        case .placing: "Drag to move. Use the handle to resize."
        case .shaping: model.shapeKind.drawHint
        case .commenting: "Tap where the comment goes."
        case .reading:
            model.hint ?? (model.toolMode == .redact && model.pendingRedactionCount == 0
                ? "Drag over what to black out. Scroll with two fingers." : nil)
        }
    }

    @ViewBuilder
    private var pageBadge: some View {
        if model.mode == .reading, model.pageCount > 0 {
            Text("\(model.pageIndex + 1) of \(model.pageCount)")
                .font(.caption.weight(.semibold).monospacedDigit())
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .glassEffect()
                .padding(.leading, 16)
                .padding(.bottom, 10)
                .accessibilityLabel("Page \(model.pageIndex + 1) of \(model.pageCount)")
        }
    }

    private var lockedView: some View {
        VStack(spacing: 18) {
            Image(systemName: "lock.doc.fill")
                .font(.system(size: 54))
                .foregroundStyle(.tint)
            Text("This Document Is Locked")
                .font(.title3.weight(.semibold))
            Text("Enter its password to read it.")
                .foregroundStyle(.secondary)
            SecureField("Password", text: $password)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 280)
                .onSubmit(unlock)
            if wrongPassword {
                Text("That password didn't work. Try again.")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            Button("Unlock", action: unlock)
                .buttonStyle(.glassProminent)
                .disabled(password.isEmpty)
        }
        .padding()
    }

    private func unlock() {
        wrongPassword = !model.unlock(with: password)
        password = ""
    }

    // MARK: Bottom bar

    /// The mode bar while reading. Drawing and placing use the top bar's Cancel and Done / Place instead.
    @ViewBuilder
    private var bottomBar: some View {
        if model.document != nil, !model.isLocked, model.mode == .reading {
            if model.canEdit {
                ModeBar(model: model) {
                    if !model.askAboutRedactions(before: .organizePages) { showPages = true }
                } onText: {
                    newText = ""
                    textPromptTitle = "Add Text"
                    showTextPrompt = true
                } onSignature: {
                    showSignatures = true
                } onInitials: {
                    showInitials = true
                } onDate: {
                    // Today's date, which can be changed before it is placed.
                    newText = ReaderModel.todayText()
                    textPromptTitle = "Add Date"
                    showTextPrompt = true
                } onApplyRedactions: {
                    askToApplyRedactions = true
                }
            } else {
                Label("This document's owner doesn't allow changes, so it's read-only.", systemImage: "lock.fill")
                    .labelStyle(.titleAndIcon)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .glassEffect()
                    .padding(.bottom, 6)
            }
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if model.document != nil, !model.isLocked {
            switch model.mode {
            case .reading:
                readingToolbar
            case .drawing:
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.cancelMode() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { model.commitDrawing() }
                }
            case .placing:
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.cancelMode() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Place") { model.commitPlacement() }
                }
            case .shaping:
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { model.cancelMode() }
                }
            case .commenting:
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.cancelMode() }
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var readingToolbar: some ToolbarContent {
        if model.toolMode == .redact || model.pendingRedactionCount > 0 || model.saveProblem != nil {
            ToolbarItem(placement: .topBarLeading) {
                Button("Back", systemImage: "chevron.backward") {
                    if model.shouldAskBeforeLeaving() { return }
                    if model.saveProblem != nil {
                        // The edits aren't in the file: the same question as before, then the reader closes.
                        leaveAfterResolving = true
                        model.showSaveProblem = true
                    } else {
                        dismiss()
                    }
                }
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button("Search", systemImage: "magnifyingglass") { model.showSearch() }
            Menu("More", systemImage: "ellipsis") {
                Button("Share", systemImage: "square.and.arrow.up") {
                    if let url = model.temporaryCopy() {
                        shared = url
                    } else {
                        model.errorMessage = "The document couldn't be shared. Check that the device has free storage."
                    }
                }
                Button("Print", systemImage: "printer") { model.printDocument() }
                Button("Contents", systemImage: "list.bullet.indent") { showContents = true }
                Button("Document Info", systemImage: "info.circle") { showInfo = true }
                if model.canEdit {
                    Divider()
                    Button("Make Searchable", systemImage: "text.viewfinder") { open(.makeSearchable) }
                    Button("Page Numbers", systemImage: "number") { open(.pageNumbers) }
                    Button("Watermark", systemImage: "seal") { open(.watermark) }
                    Divider()
                    if model.isProtected {
                        Button("Remove Password", systemImage: "lock.open") { if !model.askAboutRedactions(before: .removePassword) { askToRemovePassword = true } }
                    } else {
                        Button("Protect with Password", systemImage: "lock") { showProtect = true }
                    }
                    Divider()
                    Button("Revert to Original", systemImage: "arrow.uturn.backward.circle", role: .destructive) { if !model.askAboutRedactions(before: .revert) { askToRevert = true } }
                        .disabled(!model.canRevert)
                }
            }
        }
    }
}

