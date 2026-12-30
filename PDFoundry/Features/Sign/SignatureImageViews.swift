import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Where a signature picture comes from. Both are system pickers that need no permission.
enum SignatureImageSource {
    case photos, files
}

/// A picked picture, decoded and downscaled, waiting in the preview.
struct PickedSignatureImage: Identifiable, Hashable {
    let id = UUID()
    let bitmap: SignatureImage.Bitmap

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// "Choose Image": Photos or Files.
struct ChooseSignatureImageMenu: View {
    @Binding var source: SignatureImageSource?

    var body: some View {
        Menu {
            Button("Photos", systemImage: "photo.on.rectangle") { source = .photos }
            Button("Files", systemImage: "folder") { source = .files }
        } label: {
            Label("Choose Image", systemImage: "photo")
        }
        .accessibilityHint("Use a picture of your signature from Photos or Files")
    }
}

extension View {
    /// Shows the Photos or Files picker when `source` is set, and hands over the decoded picture.
    /// A picture that cannot be read shows "This image could not be opened." and nothing else happens.
    func signatureImagePicker(source: Binding<SignatureImageSource?>,
                              onPicked: @escaping (PickedSignatureImage) -> Void) -> some View {
        modifier(SignatureImagePicker(source: source, onPicked: onPicked))
    }
}

private struct SignatureImagePicker: ViewModifier {
    @Binding var source: SignatureImageSource?
    let onPicked: (PickedSignatureImage) -> Void

    @State private var photoItem: PhotosPickerItem?
    @State private var loading = false
    @State private var failed = false

    private func showing(_ wanted: SignatureImageSource) -> Binding<Bool> {
        Binding(get: { source == wanted }, set: { if !$0, source == wanted { source = nil } })
    }

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: showing(.photos), selection: $photoItem, matching: .images)
            .fileImporter(isPresented: showing(.files), allowedContentTypes: [.image]) { result in
                guard case .success(let url) = result else {
                    if case .failure = result { failed = true }
                    return
                }
                load {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return try? Data(contentsOf: url)
                }
            }
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                photoItem = nil
                load { try? await item.loadTransferable(type: Data.self) }
            }
            .overlay {
                if loading {
                    ProgressView()
                        .controlSize(.large)
                        .padding(24)
                        .background(.regularMaterial, in: .rect(cornerRadius: 16))
                        .accessibilityLabel("Opening image")
                }
            }
            .alert("This image could not be opened.", isPresented: $failed) {
                Button("OK", role: .cancel) {}
            }
    }

    private func load(_ read: @escaping @Sendable () async -> Data?) {
        loading = true
        Task {
            let bitmap = await Task.detached(priority: .userInitiated) { () -> SignatureImage.Bitmap? in
                guard let data = await read() else { return nil }
                return SignatureImage.decode(data)
            }.value
            loading = false
            if let bitmap {
                onPicked(PickedSignatureImage(bitmap: bitmap))
            } else {
                failed = true
            }
        }
    }
}

/// The cleaned picture with its options, before it is used or saved.
struct SignatureImagePreview: View {
    enum Purpose {
        /// Signing a document: "Use Signature", with Save for Next Time.
        case use
        /// Settings: "Save Signature"; saving is the point, so there is no switch for it.
        case save
    }

    @Environment(SignatureStore.self) private var signatures
    let picked: PickedSignatureImage
    var purpose = Purpose.use
    let onDone: (UIImage) -> Void

    @State private var removeBackground = true
    @State private var keep = true
    @State private var result: UIImage?
    @State private var working = true

    private var isInitials: Bool { signatures.kind == .initials }
    private var noun: String { isInitials ? "Initials" : "Signature" }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                preview

                if !working, result == nil {
                    Label {
                        Text(removeBackground
                             ? "No signature found in this image. Turn off Remove Background to use it as is."
                             : "No signature found in this image.")
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                VStack(spacing: 12) {
                    Toggle("Remove Background", isOn: $removeBackground)
                    if purpose == .use {
                        Toggle("Save for Next Time", isOn: $keep)
                    }
                }

                Button {
                    guard let result else { return }
                    if purpose == .save || keep { signatures.add(result) }
                    onDone(result)
                } label: {
                    Text(purpose == .save ? "Save \(noun)" : "Use \(noun)")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.glassProminent)
                .disabled(result == nil)
            }
            .padding(20)
        }
        // In Settings it is a screen of its own; when signing, the sheet lies behind it.
        .background { if purpose == .save { Field() } }
        .navigationTitle(isInitials ? "Initials from Image" : "Signature from Image")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: removeBackground) {
            working = true
            let bitmap = picked.bitmap, remove = removeBackground
            let processed = await Task.detached(priority: .userInitiated) {
                SignatureImage.process(bitmap, removeBackground: remove)
            }.value
            guard !Task.isCancelled else { return }
            result = processed.flatMap { SignatureImage.image(from: $0) }
            working = false
        }
    }

    private var preview: some View {
        ZStack {
            Checkerboard()
            if let result {
                Image(uiImage: result)
                    .resizable()
                    .scaledToFit()
                    .padding(16)
                    .accessibilityLabel(isInitials ? "Initials preview" : "Signature preview")
                    .accessibilityValue(removeBackground ? "Background removed" : "Original picture")
            } else if working {
                ProgressView()
                    .tint(.gray)
                    .accessibilityLabel("Preparing preview")
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 200)
        .clipShape(.rect(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.quaternary) }
    }
}

/// A light checkerboard, so transparent parts show. Always light, also in dark mode, like the paper it stands for.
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
