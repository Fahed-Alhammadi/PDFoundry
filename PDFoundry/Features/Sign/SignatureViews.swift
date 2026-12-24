import PencilKit
import SwiftUI

extension EnvironmentValues {
    /// The saved initials. Signatures are the environment's `SignatureStore`.
    @Entry var initialsStore: SignatureStore?
}

extension SignatureKind {
    var title: String { self == .signature ? "Signature" : "Initials" }
    var newTitle: String { self == .signature ? "New Signature" : "New Initials" }
}

/// Pick a saved signature (or initials) or draw a new one. `onPick` receives the image to place.
struct SignatureSheet: View {
    var kind = SignatureKind.signature
    let onPick: (UIImage) -> Void

    @Environment(SignatureStore.self) private var savedSignatures
    @Environment(\.initialsStore) private var savedInitials

    var body: some View {
        // The lists and the pad below read the store for this kind from the environment.
        SignatureSheetContent(kind: kind, onPick: onPick)
            .environment(kind == .initials ? (savedInitials ?? savedSignatures) : savedSignatures)
    }
}

private struct SignatureSheetContent: View {
    let kind: SignatureKind
    let onPick: (UIImage) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(SignatureStore.self) private var signatures
    @State private var showPad = false
    @State private var imageSource: SignatureImageSource?
    @State private var picked: PickedSignatureImage?

    var body: some View {
        NavigationStack {
            Group {
                if signatures.signatures.isEmpty {
                    // Nothing saved yet: the sheet opens on the pad, with Choose Image one tap away.
                    SignaturePad(onDone: use)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                ChooseSignatureImageMenu(source: $imageSource)
                            }
                        }
                } else {
                    SignatureList { signature in
                        use(signature.image)
                    }
                    .navigationDestination(isPresented: $showPad) {
                        SignaturePad(onDone: use)
                    }
                    .toolbar {
                        ToolbarItemGroup(placement: .topBarTrailing) {
                            ChooseSignatureImageMenu(source: $imageSource)
                            Button(kind.newTitle, systemImage: "plus") { showPad = true }
                        }
                    }
                }
            }
            .signatureImagePicker(source: $imageSource) { picked = $0 }
            .navigationDestination(item: $picked) { picked in
                SignatureImagePreview(picked: picked, onDone: use)
            }
            .navigationTitle(kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        // A low sheet is clear glass, and the page would show through behind the controls.
        .presentationBackground(Color(.systemGroupedBackground))
    }

    private func use(_ image: UIImage) {
        dismiss()
        onPick(image)
    }
}

/// Saved signatures. Used when signing and in Settings.
struct SignatureList: View {
    @Environment(SignatureStore.self) private var signatures
    var onPick: ((SavedSignature) -> Void)?

    var body: some View {
        List {
            Section {
                ForEach(signatures.signatures) { signature in
                    Button {
                        onPick?(signature)
                    } label: {
                        Image(uiImage: signature.image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity)
                            .frame(height: 76)
                            .padding(10)
                            .background(.white, in: .rect(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                    .disabled(onPick == nil)
                    .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                    .swipeActions {
                        Button("Delete", systemImage: "trash", role: .destructive) { signatures.delete(signature) }
                    }
                    .accessibilityLabel(signatures.kind == .initials ? "Saved initials" : "Saved signature")
                }
            } footer: {
                Text(footer)
            }
        }
    }
}

extension SignatureList {
    private var footer: String {
        switch (signatures.kind, onPick == nil) {
        case (.signature, true): "Swipe a signature to delete it. Signatures are stored only on this device."
        case (.signature, false): "Tap a signature to place it. Swipe to delete."
        case (.initials, true): "Swipe initials to delete them. Initials are stored only on this device."
        case (.initials, false): "Tap your initials to place them. Swipe to delete."
        }
    }
}

/// A pad for drawing a signature (or initials) with a finger or Apple Pencil.
struct SignaturePad: View {
    private enum Ink: String, CaseIterable, Identifiable {
        case black, blue

        var id: String { rawValue }
        var title: String { rawValue.capitalized }
        var color: UIColor {
            switch self {
            case .black: .black
            case .blue: UIColor(red: 0.05, green: 0.2, blue: 0.62, alpha: 1)
            }
        }
    }

    @Environment(SignatureStore.self) private var signatures
    let onDone: (UIImage) -> Void

    @State private var drawing = PKDrawing()
    @State private var ink = Ink.black
    @State private var keep = true
    /// On a phone held sideways there is room for the pad and two rows under it, not three.
    @Environment(\.verticalSizeClass) private var height

    var body: some View {
        VStack(spacing: height == .compact ? 10 : 16) {
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 16)
                    .fill(.white)
                VStack(spacing: 6) {
                    Rectangle()
                        .fill(.gray.opacity(0.45))
                        .frame(height: 1)
                    Text(signatures.kind == .initials ? "Write your initials above the line" : "Sign above the line")
                        .font(.caption)
                        .foregroundStyle(.gray)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
                .allowsHitTesting(false)

                SignatureCanvas(drawing: $drawing, color: ink.color)
                    .clipShape(.rect(cornerRadius: 16))
            }
            .frame(minHeight: height == .compact ? 90 : 170, maxHeight: 260)
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.quaternary) }

            HStack {
                Picker("Ink Color", selection: $ink) {
                    ForEach(Ink.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 180)
                Spacer()
                if height == .compact { saving.fixedSize() }
                Button("Clear") { drawing = PKDrawing() }
                    .disabled(drawing.strokes.isEmpty)
            }

            if height != .compact { saving }

            Button {
                guard let image = rendered() else { return }
                if keep { signatures.add(image) }
                onDone(image)
            } label: {
                Text(signatures.kind == .initials ? "Use Initials" : "Use Signature")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.glassProminent)
            .disabled(drawing.strokes.isEmpty)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, height == .compact ? 8 : 20)
        .navigationTitle(signatures.kind.newTitle)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var saving: some View {
        Toggle("Save for Next Time", isOn: $keep)
    }

    private func rendered() -> UIImage? {
        guard !drawing.strokes.isEmpty else { return nil }
        var image: UIImage?
        // The colour is for the whole signature, whatever was chosen while a stroke was drawn.
        let captured = drawing.recolored(ink.color)
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            image = captured.image(from: captured.bounds.insetBy(dx: -6, dy: -6), scale: 3)
        }
        return image
    }
}

extension PKDrawing {
    /// The same strokes in another ink colour.
    func recolored(_ color: UIColor) -> PKDrawing {
        PKDrawing(strokes: strokes.map { stroke in
            PKStroke(ink: PKInk(stroke.ink.inkType, color: color), path: stroke.path, transform: stroke.transform, mask: stroke.mask)
        })
    }
}

private struct SignatureCanvas: UIViewRepresentable {
    @Binding var drawing: PKDrawing
    let color: UIColor

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.drawingPolicy = .anyInput
        canvas.isScrollEnabled = false
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.overrideUserInterfaceStyle = .light
        canvas.delegate = context.coordinator
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        canvas.tool = PKInkingTool(.pen, color: color, width: 4)
        // Two drawings that differ only in colour count as equal, and the canvas doesn't redraw strokes it already
        // shows. So a new colour is noticed by itself, and the canvas is emptied first (without telling the pad).
        if context.coordinator.color != color {
            context.coordinator.color = color
            canvas.delegate = nil
            canvas.drawing = PKDrawing()
            canvas.drawing = drawing.recolored(color)
            canvas.delegate = context.coordinator
        } else if canvas.drawing != drawing {
            canvas.drawing = drawing
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(drawing: $drawing, color: color) }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        private let drawing: Binding<PKDrawing>
        /// The ink colour the canvas shows now.
        var color: UIColor

        init(drawing: Binding<PKDrawing>, color: UIColor) {
            self.drawing = drawing
            self.color = color
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            if drawing.wrappedValue != canvasView.drawing {
                drawing.wrappedValue = canvasView.drawing
            }
        }
    }
}
