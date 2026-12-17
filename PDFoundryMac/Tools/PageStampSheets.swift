import AppKit
import PDFKit
import SwiftUI

/// A small picture of a page with an overlay drawn in the page's own points (as shown), for live previews.
struct PagePreview<Overlay: View>: View {
    let page: PDFPage?
    @ViewBuilder let overlay: (_ pageSize: CGSize) -> Overlay

    @State private var image: NSImage?

    var body: some View {
        let size = page.map { PageImage.displayedSize(of: $0) } ?? CGSize(width: 612, height: 792)
        let scale = 220 / max(size.height, 1)
        ZStack(alignment: .topLeading) {
            Group {
                if let image {
                    Image(nsImage: image).resizable()
                } else {
                    Color.white
                }
            }
            overlay(size)
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .scaleEffect(scale, anchor: .topLeading)
                .frame(width: size.width * scale, height: size.height * scale, alignment: .topLeading)
        }
        .frame(width: size.width * scale, height: size.height * scale)
        .clipShape(.rect(cornerRadius: 3))
        .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
        .frame(maxWidth: .infinity)
        .task(id: page.map(ObjectIdentifier.init)) {
            guard let page, let rendered = PageImage.image(of: page, dpi: 48) else { return }
            image = NSImage(cgImage: rendered, size: .zero)
        }
        .accessibilityHidden(true)
    }
}

/// Page Numbers, on the open document: where, how, and from which number. Add numbers the pages as one change
/// that Undo takes back.
struct PageNumbersSheet: View {
    let model: ReaderModel
    let close: () -> Void

    @State private var style = PageNumberStyle()

    private var previewIndex: Int { style.skipFirst && model.pageCount > 1 ? 1 : 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Page Numbers").font(.headline)
            HStack(alignment: .top, spacing: 20) {
                PagePreview(page: model.document?.page(at: previewIndex)) { size in
                    if let label = style.label(forPage: previewIndex, count: model.pageCount) {
                        Text(label)
                            .font(.custom(PageStamps.font, fixedSize: PageStamps.numberSize))
                            .foregroundStyle(Color(nsColor: Mark.ink))
                            .fixedSize()
                            .frame(width: size.width - 2 * PageStamps.margin, height: size.height - 2 * PageStamps.margin,
                                   alignment: alignment)
                            .padding(PageStamps.margin)
                    }
                }
                .frame(width: 180)
                Form {
                    Picker("Position:", selection: $style.position) {
                        ForEach(PageNumberStyle.Position.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Picker("Format:", selection: $style.format) {
                        ForEach(PageNumberStyle.Format.allCases, id: \.self) { Text($0.example).tag($0) }
                    }
                    Stepper(value: $style.startAt, in: 1...9999) {
                        LabeledContent("Start at:", value: "\(style.startAt)")
                    }
                    Toggle("Skip the first page", isOn: $style.skipFirst)
                    Text(style.skipFirst ? "The first page has no number; numbering starts on page 2." : "Every page gets a number.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                Button("Cancel", action: close)
                    .keyboardShortcut(.cancelAction)
                Button("Add") {
                    model.addPageNumbers(style)
                    close()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private var alignment: Alignment {
        switch style.position {
        case .bottomCenter: .bottom
        case .bottomRight: .bottomTrailing
        case .bottomLeft: .bottomLeading
        case .topCenter: .top
        case .topRight: .topTrailing
        case .topLeft: .topLeading
        }
    }
}

/// Watermark, on the open document: the text, how strong, which way, and which colour, on every page.
struct WatermarkSheet: View {
    let model: ReaderModel
    let close: () -> Void

    @State private var style = WatermarkStyle()
    @State private var colorName = "Graphite"

    private var canAdd: Bool { !style.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Watermark").font(.headline)
            HStack(alignment: .top, spacing: 20) {
                PagePreview(page: model.document?.page(at: 0)) { size in
                    watermark(in: size)
                }
                .frame(width: 180)
                Form {
                    TextField("Text:", text: $style.text)
                    Picker("Quick choices:", selection: $style.text) {
                        ForEach(WatermarkStyle.quickTexts, id: \.self) { Text($0).tag($0) }
                        if !WatermarkStyle.quickTexts.contains(style.text) { Text("Custom").tag(style.text) }
                    }
                    LabeledContent("Opacity:") {
                        HStack {
                            Slider(value: $style.opacity, in: 0.05...1, step: 0.05)
                                .accessibilityLabel("Opacity")
                            Text("\(Int((style.opacity * 100).rounded()))%")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 40, alignment: .trailing)
                        }
                    }
                    Picker("Direction:", selection: $style.diagonal) {
                        Text("Diagonal").tag(true)
                        Text("Horizontal").tag(false)
                    }
                    .pickerStyle(.segmented)
                    Picker("Colour:", selection: $colorName) {
                        ForEach(WatermarkStyle.colors, id: \.name) { Text($0.name).tag($0.name) }
                    }
                    .pickerStyle(.segmented)
                    Text("Stamped across every page, on top of everything.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button("Cancel", action: close)
                    .keyboardShortcut(.cancelAction)
                Button("Add") {
                    guard canAdd else { return }
                    model.addWatermark(style)
                    close()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canAdd)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onChange(of: colorName) { _, name in
            style.color = WatermarkStyle.colors.first { $0.name == name }?.color ?? Mark.ink
        }
    }

    private func watermark(in size: CGSize) -> some View {
        let angle = style.diagonal ? atan2(size.height, size.width) : 0
        // The same size as on the page: the text is 60% of the page width.
        let probe = (style.text as NSString).size(withAttributes: [.font: NSFont(name: PageStamps.font, size: 100) ?? .systemFont(ofSize: 100)])
        let fontSize = probe.width > 0 ? 100 * size.width * 0.6 / probe.width : 40
        return Text(style.text)
            .font(.custom(PageStamps.font, fixedSize: fontSize))
            .foregroundStyle(Color(nsColor: style.color))
            .lineLimit(1)
            .fixedSize()
            .opacity(style.opacity)
            .rotationEffect(.radians(-angle))
            .frame(width: size.width, height: size.height)
    }
}
