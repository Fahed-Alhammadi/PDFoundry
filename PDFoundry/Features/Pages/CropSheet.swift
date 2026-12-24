import PDFKit
import SwiftUI

/// Crop, from the page organizer: a rectangle dragged over the whole page, applied to this page, every page or a
/// range. Cropping sets each page's crop box; the content stays in the file. One ordinary, undoable change.
struct CropSheet: View {
    enum Scope: Hashable { case thisPage, allPages, range }

    let model: ReaderModel
    let pageIndex: Int
    let onDone: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var rect = CGRect(x: 0, y: 0, width: 1, height: 1)
    @State private var scope = Scope.thisPage
    @State private var rangeText = ""
    @State private var rangeError: String?
    @State private var image: UIImage?
    /// The page as shown (rotation applied), width over height.
    @State private var aspect: CGFloat = 0.77

    static let note = "Cropping hides the edges; the content is still in the file. Use Redact to remove content."

    private var pageCount: Int { model.document?.pageCount ?? 0 }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    CropArea(image: image, aspect: aspect, rect: $rect)
                        .frame(maxWidth: .infinity)
                        .frame(height: 380)
                        .listRowInsets(EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16))
                } footer: {
                    Text("Drag the corners, or drag inside to move the area. " + Self.note)
                }
                Section("Apply To") {
                    Picker("Apply To", selection: $scope) {
                        Text("This Page").tag(Scope.thisPage)
                        Text("All Pages").tag(Scope.allPages)
                        Text("Pages…").tag(Scope.range)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    if scope == .range {
                        TextField("Pages, such as 1-3, 5", text: $rangeText)
                            .keyboardType(.numbersAndPunctuation)
                            .onChange(of: rangeText) { rangeError = nil }
                        if let rangeError {
                            Text(rangeError)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    }
                }
                Section {
                    Button("Reset Crop", systemImage: "arrow.uturn.backward") {
                        guard let pages = targetPages() else { return }
                        model.resetCrop(pages: pages)
                        finish()
                    }
                } footer: {
                    Text("Shows the whole page again.")
                }
            }
            .navigationTitle("Crop Page \(pageIndex + 1)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Crop") {
                        guard let pages = targetPages() else { return }
                        model.crop(pages: pages, toDisplay: rect)
                        finish()
                    }
                }
            }
        }
        .onAppear(perform: prepare)
    }

    private func prepare() {
        guard let page = model.document?.page(at: pageIndex) else { return }
        let media = page.bounds(for: .mediaBox)
        let turned = page.rotation % 180 != 0
        aspect = turned ? media.height / max(media.width, 1) : media.width / max(media.height, 1)
        rect = CropMath.displayRect(fromPage: page.bounds(for: .cropBox), mediaBox: media, rotation: page.rotation)
        // The whole media box, so a crop can be made larger again.
        let size = PageImage.displayedSize(of: page, box: .mediaBox)
        image = PageImage.image(of: page, dpi: 72 * 900 / max(size.width, size.height, 1), box: .mediaBox).map(UIImage.init(cgImage:))
    }

    /// The pages to change, or nil (with the reason shown) when the range can't be used.
    private func targetPages() -> [Int]? {
        switch scope {
        case .thisPage: return [pageIndex]
        case .allPages: return Array(0..<pageCount)
        case .range:
            switch PageRanges.parse(rangeText, pageCount: pageCount) {
            case .success(let parts): return Array(Set(parts.flatMap { $0 })).sorted()
            case .failure(let error):
                rangeError = error.localizedDescription
                return nil
            }
        }
    }

    private func finish() {
        onDone()
        dismiss()
    }
}

/// The page with a crop rectangle over it. `rect` is a fraction of the page as shown, origin at the top left.
private struct CropArea: View {
    let image: UIImage?
    let aspect: CGFloat
    @Binding var rect: CGRect

    /// The smallest crop, as a share of each side.
    private static let minimum: CGFloat = 0.1
    @State private var dragStart: CGRect?

    var body: some View {
        GeometryReader { proxy in
            let size = fitted(in: proxy.size)
            let frame = CGRect(x: rect.minX * size.width, y: rect.minY * size.height,
                               width: rect.width * size.width, height: rect.height * size.height)
            ZStack(alignment: .topLeading) {
                Group {
                    if let image {
                        Image(uiImage: image).resizable()
                    } else {
                        Color.white
                    }
                }
                .frame(width: size.width, height: size.height)

                // Everything outside the crop is dimmed.
                Path { path in
                    path.addRect(CGRect(origin: .zero, size: size))
                    path.addRect(frame)
                }
                .fill(Color.black.opacity(0.45), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)

                Rectangle()
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .frame(width: frame.width, height: frame.height)
                    .contentShape(.rect)
                    .offset(x: frame.minX, y: frame.minY)
                    .gesture(drag(size: size) { start, dx, dy in
                        var moved = start.offsetBy(dx: dx, dy: dy)
                        moved.origin.x = min(max(moved.minX, 0), 1 - moved.width)
                        moved.origin.y = min(max(moved.minY, 0), 1 - moved.height)
                        return moved
                    })

                ForEach(Corner.allCases, id: \.self) { corner in
                    handle(corner, frame: frame, size: size)
                }
            }
            .frame(width: size.width, height: size.height)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityElement()
        .accessibilityLabel("Crop area")
        .accessibilityValue(accessibilityValue)
        .accessibilityHint("Swipe up or down to make the crop smaller or larger.")
        .accessibilityAdjustableAction { direction in
            let step: CGFloat = direction == .increment ? -0.025 : 0.025
            let inset = rect.insetBy(dx: step, dy: step).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            if inset.width >= Self.minimum, inset.height >= Self.minimum { rect = inset }
        }
    }

    private var accessibilityValue: String {
        let percent = { (value: CGFloat) in Int((value * 100).rounded()) }
        return "\(percent(rect.width)) percent wide, \(percent(rect.height)) percent high"
    }

    private func fitted(in available: CGSize) -> CGSize {
        guard available.width > 0, available.height > 0, aspect > 0 else { return .zero }
        return available.width / available.height > aspect
            ? CGSize(width: available.height * aspect, height: available.height)
            : CGSize(width: available.width, height: available.width / aspect)
    }

    private enum Corner: CaseIterable { case topLeft, topRight, bottomLeft, bottomRight }

    private func handle(_ corner: Corner, frame: CGRect, size: CGSize) -> some View {
        let x = corner == .topLeft || corner == .bottomLeft ? frame.minX : frame.maxX
        let y = corner == .topLeft || corner == .topRight ? frame.minY : frame.maxY
        return Circle()
            .fill(Color.white)
            .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 2))
            .frame(width: 22, height: 22)
            .frame(width: 44, height: 44)
            .contentShape(.rect)
            .position(x: x, y: y)
            .gesture(drag(size: size) { start, dx, dy in
                var minX = start.minX, minY = start.minY, maxX = start.maxX, maxY = start.maxY
                switch corner {
                case .topLeft:
                    minX = min(max(0, minX + dx), maxX - Self.minimum)
                    minY = min(max(0, minY + dy), maxY - Self.minimum)
                case .topRight:
                    maxX = max(min(1, maxX + dx), minX + Self.minimum)
                    minY = min(max(0, minY + dy), maxY - Self.minimum)
                case .bottomLeft:
                    minX = min(max(0, minX + dx), maxX - Self.minimum)
                    maxY = max(min(1, maxY + dy), minY + Self.minimum)
                case .bottomRight:
                    maxX = max(min(1, maxX + dx), minX + Self.minimum)
                    maxY = max(min(1, maxY + dy), minY + Self.minimum)
                }
                return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            })
    }

    /// A drag that changes the rectangle from where it was when the drag began, by the distance moved as a share
    /// of the page.
    private func drag(size: CGSize, change: @escaping (CGRect, CGFloat, CGFloat) -> CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard size.width > 0, size.height > 0 else { return }
                let start = dragStart ?? rect
                dragStart = start
                rect = change(start, value.translation.width / size.width, value.translation.height / size.height)
            }
            .onEnded { _ in dragStart = nil }
    }
}
