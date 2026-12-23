import SwiftUI

/// Types text to place on the page, or changes text already there: the words, their size and their colour.
struct TextSheet: View {
    let title: String
    let confirm: String
    @State var typed: TypedText
    let onDone: (TypedText) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    /// The usual sizes, and the text's own when it was resized on the page.
    static func sizes(with own: CGFloat) -> [CGFloat] {
        TypedText.sizes.contains(own) ? TypedText.sizes : (TypedText.sizes + [own]).sorted()
    }

    private static func name(of size: CGFloat) -> String {
        "\(Double(size).formatted(.number.precision(.fractionLength(0...1)))) pt"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $typed.text)
                        .focused($focused)
                        .frame(minHeight: 88)
                        .accessibilityLabel("Text")
                } footer: {
                    if confirm == "Add" { Text("Then drag it into place on the page.") }
                }
                Section {
                    Picker("Size", selection: $typed.size) {
                        ForEach(Self.sizes(with: typed.size), id: \.self) { Text(Self.name(of: $0)).tag($0) }
                    }
                    Picker("Color", selection: $typed.color) {
                        ForEach(TypedText.Ink.allCases) { ink in
                            Label { Text(ink.title) } icon: { Image(uiImage: .swatch(ink.color, gap: 6)) }.tag(ink)
                        }
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(confirm) {
                        dismiss()
                        onDone(typed)
                    }
                    .disabled(typed.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear { focused = true }
    }
}

/// Asks for a page number and goes there.
struct GoToPageSheet: View {
    let pageCount: Int
    let onGo: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var refused: String?
    @FocusState private var focused: Bool
    /// The height of the field and the line under it, and of the bar over them.
    @State private var contentHeight: CGFloat = 110
    @State private var barHeight: CGFloat = 70

    /// The page index for what was typed, or nil when the document has no such page.
    static func index(for text: String, of pageCount: Int) -> Int? {
        // Int reads Western digits only; a number typed with other digits counts too.
        let digits = text.trimmingCharacters(in: .whitespaces).map { $0.wholeNumberValue.map(String.init) ?? String($0) }.joined()
        guard let number = Int(digits), (1...max(1, pageCount)).contains(number) else { return nil }
        return number - 1
    }

    var body: some View {
        NavigationStack {
            // Not a form, which has no height of its own: the sheet is only as high as this.
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Page number", text: $text)
                        // On iPad the number pad floats over the sheet and hides Cancel, and the first tap on Go only closes it.
                        .keyboardType(UIDevice.current.userInterfaceIdiom == .pad ? .numbersAndPunctuation : .numberPad)
                        .submitLabel(.go)
                        .focused($focused)
                        .onSubmit(go)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 26))
                    Group {
                        if let refused {
                            Text("There is no page \(refused). Enter a number from 1 to \(pageCount).").foregroundStyle(.red)
                        } else {
                            Text("1 to \(pageCount)").foregroundStyle(.secondary)
                        }
                    }
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            // Nothing for a moment while the keyboard comes up.
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { if $0 > 0 { barHeight = $0 } }
            .navigationTitle("Go to Page")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Go", action: go)
                        .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .frame(idealWidth: 400, idealHeight: contentHeight + barHeight)
        .presentationDetents([.height(contentHeight + barHeight)])
        .presentationSizing(.fitted)
        // A low sheet is clear glass, and the page's colours would show through behind the words.
        .presentationBackground(Color(.systemGroupedBackground))
        .onAppear { focused = true }
    }

    private func go() {
        // The keyboard's Go key works on an empty field too.
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else {
            focused = true
            return
        }
        guard let index = Self.index(for: text, of: pageCount) else {
            refused = text.trimmingCharacters(in: .whitespaces)
            AccessibilityNotification.Announcement("There is no page \(text). Enter a number from 1 to \(pageCount).").post()
            return
        }
        dismiss()
        onGo(index)
    }
}

extension UIImage {
    /// A round sample of a colour, for menus. `gap`: empty room after it, for a form's row, which puts the name right beside it.
    static func swatch(_ color: UIColor, gap: CGFloat = 0) -> UIImage {
        let side: CGFloat = 22
        return UIGraphicsImageRenderer(size: CGSize(width: side + gap, height: side)).image { context in
            let circle = CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: 1.5, dy: 1.5)
            color.setFill()
            context.cgContext.fillEllipse(in: circle)
            UIColor.gray.withAlphaComponent(0.6).setStroke()
            context.cgContext.strokeEllipse(in: circle)
        }.withRenderingMode(.alwaysOriginal)
    }
}
