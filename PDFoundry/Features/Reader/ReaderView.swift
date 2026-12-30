import PDFKit
import SwiftUI

struct ReaderView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(DocumentStore.self) private var store
    @Environment(SignatureStore.self) private var signatures
    @AppStorage(SettingsKey.horizontalScroll) private var horizontalScroll = false
    @State private var model: ReaderModel

    @State private var showPages = false
    @State private var showSignatures = false
    @State private var showInitials = false
    /// Text about to be typed for the page: the sheet's title and what it starts with.
    @State private var newText: NewText?
    @State private var showGoToPage = false
    @State private var password = ""
    @State private var wrongPassword = false
    @FocusState private var passwordFocused: Bool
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
    @State private var showContents = false
    @State private var barHeight: CGFloat = 0
    @State private var showInfo = false
    /// The sheet with the progress of Apply is closing: what comes next is shown after that.
    @State private var isRedactionSheetClosing = false
    /// Another document is waiting and what covers the page is closing: the question comes after that.
    @State private var isMakingWay = false

    private struct NewText: Identifiable {
        let title: String
        var text = ""
        var id: String { title }
    }

    /// `model`: a reader closed before its edits could be saved, shown again as it was.
    init(url: URL, model: ReaderModel? = nil) {
        _model = State(initialValue: model ?? ReaderModel(url: url))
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
                model.isOrganizing = false
                // The sheet showed only that the edits aren't saved; what to do is asked here.
                if model.saveProblem != nil, !isMakingWay { model.showSaveProblem = true }
            } content: {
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
                    model.beginPlacing(initials: image)
                }
            }
            .sheet(item: $newText) { new in
                TextSheet(title: new.title, confirm: "Add", typed: TypedText(text: new.text)) { typed in
                    model.beginPlacing(text: typed.text, size: typed.size, color: typed.color)
                }
            }
            .sheet(isPresented: Binding(get: { model.editedText != nil }, set: { if !$0 { model.editedText = nil } })) {
                if let mark = model.editedText, let typed = mark.typed {
                    TextSheet(title: "Edit Text", confirm: "Done", typed: typed) { model.updateText(mark, to: $0) }
                }
            }
            .sheet(isPresented: $showGoToPage) {
                GoToPageSheet(pageCount: model.pageCount) { model.go(toPage: $0) }
            }
            .alert("Open this link?", isPresented: Binding(get: { model.tappedLink != nil }, set: { if !$0 { model.tappedLink = nil } }), presenting: model.tappedLink) { link in
                Button("Open") { openURL(link) }
                Button("Cancel", role: .cancel) {}
            } message: { link in
                Text(link.absoluteString)
            }
            .alert(model.errorTitle, isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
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
                Button("Apply", role: .destructive) { applyRedactions() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(ReaderModel.redactionWarning)
            }
            .alert("Apply the redactions?", isPresented: Binding(get: { model.leaveRequest != nil }, set: { if !$0 { model.leaveRequest = nil } }), presenting: model.leaveRequest) { request in
                Button("Apply") {
                    applyRedactions {
                        // Undo right after Apply would only take the redactions back again.
                        if request != .undo, request != .redo { finishLeaving(request) }
                    }
                }
                Button("Discard", role: .destructive) {
                    model.discardRedactions()
                    finishLeaving(request)
                }
                Button("Cancel", role: .cancel) { store.stay() }
            } message: { request in
                Text(ReaderModel.redactionQuestion(before: request))
            }
            .alert("Nothing Was Redacted", isPresented: Binding(get: { model.redactionFailed && !isRedactionSheetClosing }, set: { model.redactionFailed = $0 })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("A page couldn't be redacted, so the document wasn't changed. Your boxes are still there. Close other apps and try again.")
            }
            // One page is done at once, as it always was. Many take a while, so they are counted and can be cancelled.
            .sheet(isPresented: Binding(get: { (model.redactionProgress?.total ?? 0) > 1 }, set: { _ in })) {
                RedactionProgressSheet(model: model).presentationDetents([.medium])
            }
            .overlay {
                // Taps on the page and the bar wait until the pages are made.
                if model.isRedacting { Color.clear.contentShape(.rect).ignoresSafeArea() }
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
            .alert(model.saveProblem?.title(model.title) ?? "", isPresented: Binding(get: { model.showSaveProblem && !model.isOrganizing }, set: { model.showSaveProblem = $0 })) {
                Button("Save a Copy") { saveCopyAndContinue() }
                    .keyboardShortcut(.defaultAction)
                if model.saveProblem == .changedElsewhere {
                    Button("Reload") { askToReload = true }
                    Button("Replace", role: .destructive) { askToReplace = true }
                } else {
                    Button("Try Again") {
                        // Closed only once the edits are certainly in the file; a second failure asks again.
                        Task {
                            if await model.retrySave() {
                                finishResolving()
                            } else {
                                // This alert is still closing, which would swallow the next one.
                                try? await Task.sleep(for: .milliseconds(600))
                                model.showSaveProblem = model.saveProblem != nil
                            }
                        }
                    }
                    if model.isLeaving {
                        Button("Close Without Saving", role: .destructive) {
                            model.closeWithoutSaving()
                            finishResolving()
                        }
                    }
                }
                Button("Cancel", role: .cancel) { stay() }
            } message: {
                Text(model.saveProblem?.message(model.title) ?? "")
            }
            .alert("Discard your edits and open the changed file?", isPresented: $askToReload) {
                Button("Reload", role: .destructive) {
                    Task {
                        await model.reloadFromSource()
                        if model.saveProblem == nil { finishResolving() }
                    }
                }
                Button("Cancel", role: .cancel) { stay() }
            }
            .alert("Replace the other version with yours?", isPresented: $askToReplace) {
                Button("Replace", role: .destructive) {
                    if model.replaceSource() { finishResolving() } else { stay() }
                }
                Button("Cancel", role: .cancel) { stay() }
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
            .focusedSceneValue(\.printDocument, printAction)
            .task {
                // So Protect on the Tools tab can hand this reader the password (it may still be alive in its tab).
                store.attach(model)
                model.isOrganizing = false
                model.startIndex = store.lastPage(of: model.url)
                await model.load()
                if model.saveProblem != nil { model.showSaveProblem = true }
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
                rememberPage()
            }
            .onChange(of: model.wantsToLeave) { _, wants in
                guard wants else { return }
                model.wantsToLeave = false
                let wasCovered = closeSheets() || model.isRedacting
                if wasCovered {
                    isMakingWay = true
                    model.showSaveProblem = false
                }
                Task {
                    while model.isRedacting { try? await Task.sleep(for: .milliseconds(100)) }
                    // A question can't be shown while a sheet is still closing.
                    if wasCovered { try? await Task.sleep(for: .milliseconds(600)) }
                    isMakingWay = false
                    if !model.askBeforeLeaving() { leave() }
                }
            }
            .onChange(of: model.mode) {
                if let text = bannerText { AccessibilityNotification.Announcement(text).post() }
            }
            .onDisappear {
                rememberPage()
                store.keep(model)
                model.syncFields()
                // The Documents list refreshes at once; once the last save is on disk it refreshes again, so the
                // thumbnail and size show the saved file. If that save fails after the reader has closed, the store says so.
                Task {
                    await model.saved()
                    await store.settleReaders()
                }
            }
    }

    /// The document opens on this page next time.
    private func rememberPage() {
        if model.document != nil, !model.isLocked, model.pageCount > 0 { store.setLastPage(model.pageIndex, of: model.url) }
    }

    /// Closes whatever covers the page. Returns whether something did.
    private func closeSheets() -> Bool {
        let isOpen = showPages || showSignatures || showInitials || newText != nil || showGoToPage || model.editedText != nil || showProtect || showContents || showInfo
            || shared != nil || toolSheet != nil || model.signingField != nil || model.commentDraft != nil
        showPages = false
        showSignatures = false
        showInitials = false
        newText = nil
        showGoToPage = false
        model.editedText = nil
        showProtect = false
        showContents = false
        showInfo = false
        if shared != nil { finishSharing() }
        toolSheet = nil
        model.signingField = nil
        model.commentDraft = nil
        return isOpen
    }

    /// Closes the reader, or goes on to the document that was waiting for it.
    private func leave() {
        if !store.openWaiting() { dismiss() }
    }

    /// The question on the way out was cancelled.
    private func stay() {
        model.isLeaving = false
        store.stay()
    }

    /// Whether the document can be changed; if not, the reader says why.
    private func mayChange() -> Bool {
        guard !model.isRedacting else { return false }
        if !model.canEdit { model.show(hint: "This document's owner doesn't allow changes, so it's read-only.", for: .seconds(4)) }
        return model.canEdit
    }

    /// Opens a tool on the document. A document that can't be changed shows the read-only notice instead.
    private func open(_ tool: ReaderTool) {
        guard mayChange() else { return }
        if tool == .redact {
            model.beginRedaction()
        } else {
            toolSheet = tool
        }
    }

    /// Applies the redaction boxes, then goes on with `next`. When it didn't happen (cancelled, or a page couldn't be made) the
    /// reader stays, with the boxes.
    private func applyRedactions(then next: @escaping () -> Void = {}) {
        let hasSheet = model.pendingRedactions.count > 1
        isRedactionSheetClosing = hasSheet
        Task {
            let isApplied = await model.applyRedactions()
            // Nothing can be shown while the sheet is still closing.
            if hasSheet { try? await Task.sleep(for: .milliseconds(600)) }
            isRedactionSheetClosing = false
            if isApplied { next() } else { store.stay() }
        }
    }

    private func finishLeaving(_ request: ReaderModel.LeaveRequest?) {
        switch request {
        case .closeRedact: model.toolMode = .none
        case .leaveDocument: if !model.askBeforeLeaving() { leave() }
        case .revert: askToRevert = true
        case .removePassword: askToRemovePassword = true
        case .undo: model.undo()
        case .redo: model.redo()
        case .organizePages: showPages = true
        case .share: share()
        case .print: model.printDocument()
        case nil: break
        }
    }

    /// Opens a comment to read, edit or delete it.
    private func openComment(_ comment: PDFAnnotation) {
        model.selectedAnnotation = nil
        model.commentDraft = ReaderModel.CommentDraft(comment: comment)
    }

    private func share() {
        if let url = model.temporaryCopy() {
            shared = url
        } else {
            model.fail("Couldn't Share", "The document couldn't be shared. Check that the device has free storage.")
        }
    }

    private func saveCopyAndContinue() {
        Task {
            do {
                try await model.saveCopy(in: store)
                finishResolving()
                await store.refresh()
            } catch {
                stay()
                model.fail("Couldn't Save a Copy", error.localizedDescription)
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
        guard model.isLeaving else { return }
        model.isLeaving = false
        leave()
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
                    SelectionOverlay(model: model) { comment in openComment(comment) } onEditText: { model.editedText = $0 }
                }
                if model.mode == .drawing {
                    DrawingCanvas(model: model)
                }
                if model.mode == .placing, let placement = model.placement {
                    PlacementOverlay(model: model, placement: placement)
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
            .background { shortcuts }
            .onField()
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
                .glassEffect(.overPage)
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    /// Stays on screen while the edits aren't in the file; tapping it brings the question back.
    @ViewBuilder
    private var saveProblemNotice: some View {
        if let problem = model.saveProblem {
            SaveProblemNotice(problem: problem) { model.showSaveProblem = true }
        }
    }

    private var bannerText: String? {
        switch model.mode {
        case .drawing: "Draw on the page, then tap Done. Scroll with two fingers."
        case .placing: "Drag to move. Use the handle to resize."
        case .shaping: model.shapeKind.drawHint
        case .commenting: "Tap where the comment goes."
        case .marking: model.hint ?? model.markerHint
        case .reading:
            model.hint ?? (model.toolMode == .redact && model.pendingRedactionCount == 0
                ? "Drag over what to black out. Scroll with two fingers." : nil)
        }
    }

    /// The page counter, which also goes to a page.
    @ViewBuilder
    private var pageBadge: some View {
        if model.mode == .reading, model.pageCount > 0, !model.isSearching {
            Button { showGoToPage = true } label: {
                Text("\(model.pageIndex + 1) of \(model.pageCount)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .glassEffect(.overPage)
                    // Larger to the finger than it looks.
                    .padding(.horizontal, 6)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .padding(.leading, 10)
            .padding(.bottom, 2)
            .accessibilityLabel("Page \(model.pageIndex + 1) of \(model.pageCount)")
            .accessibilityHint("Goes to a page")
            .keyboardShortcut("g", modifiers: [.command, .option])
        }
    }

    private var printAction: (() -> Void)? {
        guard model.document != nil, !model.isLocked, model.mode == .reading else { return nil }
        return { printDocument() }
    }

    private func printDocument() {
        if !model.askAboutRedactions(before: .print) { model.printDocument() }
    }

    /// What a hardware keyboard does while reading, beside the shortcuts of the buttons on screen.
    @ViewBuilder
    private var shortcuts: some View {
        KeyboardShortcuts {
            if model.mode == .reading, let selected = model.selectedAnnotation {
                Button("Deselect") { model.selectedAnnotation = nil }
                    .keyboardShortcut(.cancelAction)
                if selected.isMovable {
                    ForEach(Nudge.allCases.filter { $0.key != nil }, id: \.self) { nudge in
                        Button(nudge.title) { model.nudgeSelected(nudge.delta(4)) }
                            .keyboardShortcut(nudge.key ?? .space, modifiers: [])
                    }
                }
            }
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
                .focused($passwordFocused)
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onField()
        .onAppear { passwordFocused = true }
    }

    private func unlock() {
        wrongPassword = !model.unlock(with: password)
        password = ""
        guard wrongPassword else { return }
        AccessibilityNotification.Announcement("That password didn't work. Try again.").post()
        // Return takes the focus away after this.
        DispatchQueue.main.async { passwordFocused = true }
    }

    // MARK: Bottom bar

    /// The mode bar while reading, and not while searching: the find bar takes its place. Drawing and placing use the top bar's Cancel and Done / Place instead.
    @ViewBuilder
    private var bottomBar: some View {
        if model.document != nil, !model.isLocked, model.mode == .reading, !model.isSearching {
            if model.canEdit {
                ModeBar(model: model) {
                    if !model.askAboutRedactions(before: .organizePages) { showPages = true }
                } onText: {
                    newText = NewText(title: "Add Text")
                } onSignature: {
                    showSignatures = true
                } onInitials: {
                    showInitials = true
                } onDate: {
                    // Today's date, which can be changed before it is placed.
                    newText = NewText(title: "Add Date", text: ReaderModel.todayText())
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
                    .glassEffect(.overPage)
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
                cancelButton
                undoButtons(canUndo: model.canUndoStroke, canRedo: model.canRedoStroke, undo: model.undoStroke, redo: model.redoStroke)
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { model.commitDrawing() }
                        .keyboardShortcut(.defaultAction)
                }
            case .placing:
                cancelButton
                ToolbarItem(placement: .confirmationAction) {
                    Button("Place") { model.commitPlacement() }
                        .keyboardShortcut(.defaultAction)
                }
            case .shaping, .marking:
                undoButtons(canUndo: model.canUndo, canRedo: model.canRedo, undo: model.undo, redo: model.redo)
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { model.cancelMode() }
                        .keyboardShortcut(.defaultAction)
                }
            case .commenting:
                cancelButton
            }
        }
    }

    private var cancelButton: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { model.cancelMode() }
                .keyboardShortcut(.cancelAction)
        }
    }

    /// Undo and Redo while a tool is on, when the bottom bar that has them is away.
    private func undoButtons(canUndo: Bool, canRedo: Bool, undo: @escaping () -> Void, redo: @escaping () -> Void) -> some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button("Undo", systemImage: "arrow.uturn.backward", action: undo)
                .disabled(!canUndo)
                .keyboardShortcut("z", modifiers: .command)
            Button("Redo", systemImage: "arrow.uturn.forward", action: redo)
                .disabled(!canRedo)
                .keyboardShortcut("z", modifiers: [.command, .shift])
        }
    }

    @ToolbarContentBuilder
    private var readingToolbar: some ToolbarContent {
        if model.toolMode == .redact || model.pendingRedactionCount > 0 || model.saveProblem != nil {
            ToolbarItem(placement: .topBarLeading) {
                Button("Back", systemImage: "chevron.backward") {
                    // With edits that aren't in the file: the same question as before, then the reader closes.
                    if !model.askBeforeLeaving() { dismiss() }
                }
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button("Search", systemImage: "magnifyingglass") { model.showSearch() }
                .keyboardShortcut("f")
            Menu("More", systemImage: "ellipsis") {
                Button("Share", systemImage: "square.and.arrow.up") {
                    if !model.askAboutRedactions(before: .share) { share() }
                }
                Button("Print", systemImage: "printer") {
                    printDocument()
                }
                Button("Contents", systemImage: "list.bullet.indent") { showContents = true }
                Button("Document Info", systemImage: "info.circle") { showInfo = true }
                // In a read-only document these stay listed, and say why they can't be used.
                Divider()
                Button("Make Searchable", systemImage: "text.viewfinder") { open(.makeSearchable) }
                Button("Page Numbers", systemImage: "number") { open(.pageNumbers) }
                Button("Watermark", systemImage: "seal") { open(.watermark) }
                Divider()
                if model.isProtected {
                    Button("Remove Password", systemImage: "lock.open") {
                        if mayChange(), !model.askAboutRedactions(before: .removePassword) { askToRemovePassword = true }
                    }
                } else {
                    Button("Protect with Password", systemImage: "lock") { if mayChange() { showProtect = true } }
                }
                Divider()
                Button("Revert to Original", systemImage: "arrow.uturn.backward.circle", role: .destructive) {
                    if mayChange(), !model.askAboutRedactions(before: .revert) { askToRevert = true }
                }
                .disabled(model.canEdit && !model.canRevert)
            }
        }
    }
}

/// How far Apply is with the redacted pages, and Cancel, which changes nothing.
struct RedactionProgressSheet: View {
    let model: ReaderModel
    /// What was seen last, so that the sheet doesn't change while it closes.
    @State private var shown = (done: 0, total: 1)

    var body: some View {
        SheetStack {
            VStack(spacing: 18) {
                Image(systemName: "rectangle.dashed.badge.record")
                    .font(.system(size: 44, weight: .medium))
                    .foregroundStyle(.tint)
                    .padding(.top, 24)
                Text("The marked pages are being turned into images.")
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                ProgressView(value: Double(shown.done), total: Double(max(shown.total, 1)))
                    .padding(.horizontal, 40)
                Text("Redacting page \(min(shown.done + 1, shown.total)) of \(shown.total)…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
            }
            .frame(maxWidth: .infinity)
            .navigationTitle("Redact")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.cancelRedactions() }
                }
            }
        }
        .interactiveDismissDisabled()
        .onChange(of: model.redactionProgress?.done, initial: true) {
            if let progress = model.redactionProgress { shown = progress }
        }
    }
}

/// Says that the edits aren't in the file. Tapping it brings the question what to do.
struct SaveProblemNotice: View {
    let problem: ReaderModel.SaveProblem
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(problem.notice, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
                .symbolRenderingMode(.multicolor)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.overPage, in: .capsule)
        .padding(.top, 8)
        .padding(.horizontal, 16)
        .accessibilityHint("Shows what you can do with your edits")
    }
}
