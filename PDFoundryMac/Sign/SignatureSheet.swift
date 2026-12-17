import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

extension SignatureKind: Identifiable {
    var id: Self { self }

    var title: String { self == .signature ? "Signature" : "Initials" }
    var newTitle: String { self == .signature ? "New Signature" : "New Initials" }
}

/// The saved signatures and initials of this Mac, shared by every window (and Settings › Signatures).
@MainActor
final class SignatureLibrary {
    let signatures: SignatureStore
    let initials: SignatureStore

    /// In the app's own Application Support (inside its sandbox container). Made the first time a window asks.
    static let shared = SignatureLibrary(root: URL.applicationSupportDirectory)

    init(root: URL) {
        signatures = SignatureStore(kind: .signature, root: root)
        initials = SignatureStore(kind: .initials, root: root)
    }

    func store(for kind: SignatureKind) -> SignatureStore {
        kind == .initials ? initials : signatures
    }
}

/// The ink colours of the pad, the same as iOS's.
enum SignaturePadInk: String, CaseIterable, Identifiable {
    case black, blue

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var color: NSColor {
        switch self {
        case .black: .black
        case .blue: NSColor(srgbRed: 0.05, green: 0.2, blue: 0.62, alpha: 1)
        }
    }
}

/// What the signature sheet shows and does, apart from the views: which screen, the picture being previewed and
/// its options, and saving to the store.
@MainActor
@Observable
final class SignatureSheetModel {
    enum Purpose {
        /// Signing a document: "Use Signature", with Save for Next Time.
        case use
        /// Settings: "Save Signature"; saving is the point, so there is no switch for it.
        case save
    }

    enum Screen { case list, pad, preview }

    private enum OpenError: Error { case unreadable, tooLarge }

    static let unreadable = "This image could not be opened."
    /// The largest picture taken, as on desktop: one image, at most 50 MB.
    static let maxBytes = 50 * 1024 * 1024
    static let tooLarge = "This image is larger than 50 MB."

    let store: SignatureStore
    let purpose: Purpose
    var screen: Screen
    /// The preview's switches. Changing `removeBackground` needs `process()` (the view does it).
    var removeBackground = true
    var keep = true
    /// The cleaned picture, ready to use. Nil while working or when nothing is left after cleanup.
    private(set) var result: NSImage?
    private(set) var working = false
    /// One line under the buttons: an image that couldn't be read.
    var error: String?

    @ObservationIgnored private var picked: SignatureImage.Bitmap?
    @ObservationIgnored private var generation = 0
    /// Counts picks, so an older pick still decoding can't replace a newer one.
    @ObservationIgnored private var picks = 0

    /// Starts on `start` when given (Settings' New Signature opens the pad), else on the saved list, or the pad when
    /// nothing is saved yet.
    init(store: SignatureStore, purpose: Purpose = .use, start: Screen? = nil) {
        self.store = store
        self.purpose = purpose
        screen = start ?? (store.signatures.isEmpty ? .pad : .list)
    }

    var kind: SignatureKind { store.kind }
    var noun: String { kind.title }
    var useTitle: String { purpose == .save ? "Save \(noun)" : "Use \(noun)" }
    var showsKeepSwitch: Bool { purpose == .use }

    /// Shown in the preview when cleanup left nothing.
    var emptyMessage: String? {
        guard screen == .preview, !working, picked != nil, result == nil else { return nil }
        return removeBackground ? "No signature found in this image. Turn off Remove Background to use it as is."
                                : "No signature found in this image."
    }

    /// Where Back goes: the saved list if there is one, else the pad.
    var backScreen: Screen { store.signatures.isEmpty ? .pad : .list }

    /// Opens a picture file: its size is checked before anything is read.
    func open(file url: URL) async {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        await open(size: size) { try? Data(contentsOf: url) }
    }

    /// Reads and decodes a picture (off the main thread), then shows its preview. A picture of more than `maxBytes`
    /// (`size`, when known beforehand) is refused without being read: `tooLarge`. One that can't be read, or turns
    /// out too large, shows `unreadable` / `tooLarge`. Either way the sheet stays where it was. A newer pick wins
    /// over one still decoding.
    func open(size: Int? = nil, _ read: @escaping @Sendable () async -> Data?) async {
        // Refused before anything changes, so a good picture still decoding is not lost.
        if let size, size > Self.maxBytes {
            error = Self.tooLarge
            return
        }
        picks += 1
        let pick = picks
        error = nil
        working = true
        let limit = Self.maxBytes
        let decoded = await Task.detached(priority: .userInitiated) { () -> Result<SignatureImage.Bitmap, OpenError> in
            guard let data = await read() else { return .failure(.unreadable) }
            guard data.count <= limit else { return .failure(.tooLarge) }
            return SignatureImage.decode(data).map { .success($0) } ?? .failure(.unreadable)
        }.value
        guard pick == picks else { return }
        working = false
        let bitmap: SignatureImage.Bitmap
        switch decoded {
        case .success(let value): bitmap = value
        case .failure(let failure):
            error = failure == .tooLarge ? Self.tooLarge : Self.unreadable
            return
        }
        // The new picture replaces the one shown; process() makes any cleanup of the old one still running stale.
        picked = bitmap
        removeBackground = true
        result = nil
        screen = .preview
        await process()
    }

    /// Cleans the picture with the current switch. A newer call wins over one still running.
    func process() async {
        guard let picked else { return }
        generation += 1
        let mine = generation
        working = true
        let remove = removeBackground
        let processed = await Task.detached(priority: .userInitiated) {
            SignatureImage.process(picked, removeBackground: remove)
        }.value
        guard mine == generation else { return }
        result = processed.flatMap { SignatureImage.image(from: $0) }
        working = false
    }

    /// The previewed picture to place, saved first when asked. Nil when there is nothing to use.
    func useImage() -> NSImage? {
        guard let result, !working else { return nil }
        if purpose == .save || keep { store.add(result) }
        return result
    }

    /// A signature drawn on the pad: saved when asked.
    func useDrawing(_ image: NSImage) {
        if purpose == .save || keep { store.add(image) }
    }

    func back() {
        error = nil
        picked = nil
        result = nil
        screen = backScreen
    }
}

/// Pick a saved signature (or initials), draw a new one with the mouse or trackpad, or use a picture (Choose Image…
/// or drop one on the sheet). `onPick` gets the image to place. In Settings (`purpose: .save`) the same sheet only
/// saves: saved items can be deleted but not picked, and the buttons say Save.
struct SignatureSheet: View {
    let onPick: (NSImage) -> Void
    @State private var model: SignatureSheetModel
    @State private var pad = SignaturePadState()
    @State private var dropTargeted = false
    @Environment(\.dismiss) private var dismiss

    /// The picture file the sheet opens first (Settings' Choose Image… asks for it before the sheet shows).
    private let file: URL?

    init(store: SignatureStore, purpose: SignatureSheetModel.Purpose = .use, start: SignatureSheetModel.Screen? = nil,
         opening file: URL? = nil, onPick: @escaping (NSImage) -> Void) {
        self.onPick = onPick
        self.file = file
        _model = State(initialValue: SignatureSheetModel(store: store, purpose: purpose, start: start))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.headline)
            switch model.screen {
            case .list: SavedSignatureList(model: model, onPick: finish)
            case .pad: SignaturePadView(model: model, pad: pad)
            case .preview: SignatureImagePreview(model: model)
            }
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .symbolRenderingMode(.multicolor)
            }
            buttons
        }
        .padding(20)
        .frame(width: 500)
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted) { providers in
            guard let provider = providers.first else { return false }
            Task {
                switch await SignatureDrop.item(from: provider) {
                case .file(let url): await model.open(file: url)
                case .data(let data): await model.open(size: data?.count) { data }
                }
            }
            return true
        }
        .onChange(of: model.removeBackground) {
            Task { await model.process() }
        }
        .task {
            if let file { await model.open(file: file) }
        }
    }

    private var title: String {
        switch model.screen {
        case .list: model.kind.title
        case .pad: model.kind.newTitle
        case .preview: model.kind == .initials ? "Initials from Image" : "Signature from Image"
        }
    }

    @ViewBuilder
    private var buttons: some View {
        HStack {
            if model.screen != .preview {
                Button("Choose Image…", action: chooseImage)
                    .help("Use a picture of your \(model.kind == .initials ? "initials" : "signature"). You can also drop one here.")
            }
            if model.screen == .list {
                Button(model.kind.newTitle) { model.screen = .pad }
            }
            Spacer()
            if model.screen != model.backScreen || model.screen == .preview {
                Button("Back") { model.back() }
            }
            Button(model.purpose == .save && model.screen == .list ? "Done" : "Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            switch model.screen {
            case .list:
                EmptyView()
            case .pad:
                Button(model.useTitle) {
                    guard let image = pad.ink.signatureImage() else { return }
                    model.useDrawing(image)
                    finish(image)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(pad.isEmpty)
            case .preview:
                Button(model.useTitle) {
                    guard let image = model.useImage() else { return }
                    finish(image)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.result == nil || model.working)
            }
        }
    }

    private func finish(_ image: NSImage) {
        dismiss()
        onPick(image)
    }

    /// The system open panel, on this sheet: one picture.
    private func chooseImage() {
        let panel = Self.imagePanel(for: model.kind)
        let model = model
        let done: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            Task { await model.open(file: url) }
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: done)
        } else {
            panel.begin(completionHandler: done)
        }
    }

    /// The open panel for one picture of a signature or initials.
    static func imagePanel(for kind: SignatureKind) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "Choose"
        panel.message = kind == .initials ? "Choose a picture of your initials." : "Choose a picture of your signature."
        return panel
    }
}

/// Reads a picture dropped on the sheet: a file (from Finder) or image data (from another app).
enum SignatureDrop {
    enum Item {
        /// A file (from Finder): its size is checked before it is read.
        case file(URL)
        /// Image data (from another app), already in memory.
        case data(Data?)
    }

    static func item(from provider: NSItemProvider) async -> Item {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            let url = await withCheckedContinuation { continuation in
                _ = provider.loadDataRepresentation(for: .fileURL) { data, _ in
                    continuation.resume(returning: data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) })
                }
            }
            return url.map { .file($0) } ?? .data(nil)
        }
        return .data(await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(for: .image) { data, _ in continuation.resume(returning: data) }
        })
    }
}

// MARK: Saved list

private struct SavedSignatureList: View {
    let model: SignatureSheetModel
    let onPick: (NSImage) -> Void
    @State private var hovered: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(model.store.signatures) { signature in
                        tile(signature)
                    }
                }
            }
            .frame(height: 260)
            Text(footer)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func tile(_ signature: SavedSignature) -> some View {
        Button {
            if model.purpose == .use { onPick(signature.image) }
        } label: {
            Image(nsImage: signature.image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity)
                .frame(height: 64)
                .padding(10)
                .background(.white, in: .rect(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary) }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            if hovered == signature.url {
                Button("Delete", systemImage: "trash") { model.store.delete(signature) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.gray)
                    .padding(8)
                    .help("Delete")
            }
        }
        .onHover { inside in hovered = inside ? signature.url : (hovered == signature.url ? nil : hovered) }
        .contextMenu {
            Button("Delete", role: .destructive) { model.store.delete(signature) }
        }
        .accessibilityLabel(model.kind == .initials ? "Saved initials" : "Saved signature")
        .accessibilityAction(named: "Delete") { model.store.delete(signature) }
    }

    private var footer: String {
        let items = model.kind == .initials ? "initials" : "a signature"
        return model.purpose == .use
            ? "Click \(items) to place it. Right-click to delete it."
            : "Right-click \(items) to delete it. They are stored only on this Mac."
    }
}

// MARK: Pad

/// The pad's ink view, kept while the sheet is open.
@MainActor
@Observable
final class SignaturePadState {
    let ink = InkView()
    private(set) var isEmpty = true

    init() {
        ink.lineWidth = 4
        // Off, so a drawn signature is the same PNG as on iOS (an even 4 pt line). Can be turned on.
        ink.usesPressure = false
        ink.color = SignaturePadInk.black.color
        ink.onChange = { [weak self] drawing in self?.isEmpty = drawing.strokes.isEmpty }
    }
}

private struct SignaturePadView: View {
    @Bindable var model: SignatureSheetModel
    let pad: SignaturePadState
    @State private var ink = SignaturePadInk.black

    var body: some View {
        VStack(spacing: 14) {
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 14)
                    .fill(.white)
                VStack(spacing: 6) {
                    Rectangle()
                        .fill(.gray.opacity(0.45))
                        .frame(height: 1)
                    Text(model.kind == .initials ? "Write your initials above the line" : "Sign above the line")
                        .font(.caption)
                        .foregroundStyle(.gray)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
                .allowsHitTesting(false)
                // The pad (an AppKit view) names itself to VoiceOver: see `PadCanvas`.
                PadCanvas(ink: pad.ink, name: model.kind == .initials ? "Initials pad" : "Signature pad")
                    .clipShape(.rect(cornerRadius: 14))
            }
            .frame(height: 200)
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.quaternary) }

            HStack {
                Picker("Ink Colour", selection: $ink) {
                    ForEach(SignaturePadInk.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 220)
                Spacer()
                Button("Clear") { pad.ink.clear() }
                    .disabled(pad.isEmpty)
            }
            if model.showsKeepSwitch {
                Toggle("Save for Next Time", isOn: $model.keep)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onChange(of: ink, initial: true) { pad.ink.color = ink.color }
    }
}

private struct PadCanvas: NSViewRepresentable {
    let ink: InkView
    let name: String

    func makeNSView(context: Context) -> InkView {
        ink.accessibilityName = name
        return ink
    }

    func updateNSView(_ view: InkView, context: Context) {
        view.accessibilityName = name
    }
}

// MARK: Preview

private struct SignatureImagePreview: View {
    @Bindable var model: SignatureSheetModel

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Checkerboard()
                if let result = model.result {
                    Image(nsImage: result)
                        .resizable()
                        .scaledToFit()
                        .padding(16)
                        .accessibilityLabel(model.kind == .initials ? "Initials preview" : "Signature preview")
                        .accessibilityValue(model.removeBackground ? "Background removed" : "Original picture")
                } else if model.working {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Preparing preview")
                }
            }
            .frame(height: 200)
            .clipShape(.rect(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.quaternary) }

            if let message = model.emptyMessage {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .symbolRenderingMode(.multicolor)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Remove Background", isOn: $model.removeBackground)
                if model.showsKeepSwitch {
                    Toggle("Save for Next Time", isOn: $model.keep)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A light checkerboard, so transparent parts show. Always light, also in Dark Mode, like the paper it stands for.
private struct Checkerboard: View {
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
            let tile: CGFloat = 10
            for row in 0..<Int((size.height / tile).rounded(.up)) {
                for column in 0..<Int((size.width / tile).rounded(.up)) where (row + column).isMultiple(of: 2) {
                    let rect = CGRect(x: CGFloat(column) * tile, y: CGFloat(row) * tile, width: tile, height: tile)
                    context.fill(Path(rect), with: .color(Color(white: 0.9)))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
