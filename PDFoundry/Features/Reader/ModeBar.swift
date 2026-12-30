import PDFKit
import SwiftUI

/// The reader's bottom bar. While reading it offers the modes (Markup, Fill & Sign, Pages) and Undo; in a mode it
/// shows that mode's tools, with Done on the left. Undo and Redo stay at the right end in every state
/// (Command-Z and Shift-Command-Z on a hardware keyboard).
///
/// Every tool is always on screen with its title under its icon: nothing folds into a menu and no tool is shown as
/// an icon alone. When the tools don't fit beside the round buttons (most phones, large text) they get the full
/// width below them, in one, two or three rows.
struct ModeBar: View {
    let model: ReaderModel
    let onPages: () -> Void
    let onText: () -> Void
    let onSignature: () -> Void
    let onInitials: () -> Void
    let onDate: () -> Void
    var onApplyRedactions: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var glass

    /// Highlight colours, the same on every platform.
    /// Solid colours, already mixed with white: PDFKit drops a colour's transparency when it writes a highlight, so a
    /// see-through colour looked paler when made than after the file was opened again.
    static let highlights: [(name: String, color: UIColor)] = [
        ("Yellow", onWhite(.systemYellow, 0.5)),
        ("Green", onWhite(.systemGreen, 0.4)),
        ("Pink", onWhite(.systemPink, 0.4)),
        ("Blue", onWhite(.systemBlue, 0.35)),
    ]

    /// `color` at `alpha` over white, as one solid colour (Light Mode values, so it doesn't change with appearance).
    static func onWhite(_ color: UIColor, _ alpha: CGFloat) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)).getRed(&r, green: &g, blue: &b, alpha: &a)
        func mix(_ c: CGFloat) -> CGFloat { c * alpha + (1 - alpha) }
        return UIColor(red: mix(r), green: mix(g), blue: mix(b), alpha: 1)
    }

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            // The first layout whose titles all fit.
            ViewThatFits(in: .horizontal) {
                beside(titleSize: 11)
                beside(titleSize: 10)
                below(titleSize: 11, rows: 1)
                below(titleSize: 10, rows: 1)
                below(titleSize: 11, rows: 2)
                below(titleSize: 10, rows: 2)
                below(titleSize: 11, rows: 3)
                below(titleSize: 10, rows: 3)
                below(titleSize: 9, rows: 3)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
        .animation(reduceMotion ? nil : .snappy, value: model.toolMode)
    }

    /// The tools in one row between the round buttons.
    private func beside(titleSize: CGFloat) -> some View {
        HStack(spacing: 8) {
            closeButton
            tools(titleSize: titleSize, rows: 1)
            undoButton
            redoButton
        }
    }

    /// The round buttons, and the tools below them with the full width.
    private func below(titleSize: CGFloat, rows: Int) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                closeButton
                Spacer(minLength: 8)
                undoButton
                redoButton
            }
            tools(titleSize: titleSize, rows: rows)
        }
    }

    @ViewBuilder
    private var closeButton: some View {
        if model.toolMode != .none {
            Button { model.closeToolMode() } label: {
                Text("Done")
                    .font(.body.weight(.semibold))
                    .fixedSize()
                    .padding(.horizontal, 16)
                    .frame(height: 46)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .glassEffect(.overPage, in: .capsule)
            .accessibilityHint(closeTitle)
            .glassEffectID("close", in: glass)
        }
    }

    private var undoButton: some View {
        RoundBarButton(title: "Undo", symbol: "arrow.uturn.backward") { model.undo() }
            .disabled(!model.canUndo)
            .keyboardShortcut("z", modifiers: .command)
            .glassEffectID("undo", in: glass)
    }

    private var redoButton: some View {
        RoundBarButton(title: "Redo", symbol: "arrow.uturn.forward") { model.redo() }
            .disabled(!model.canRedo)
            .keyboardShortcut("z", modifiers: [.command, .shift])
            .glassEffectID("redo", in: glass)
    }

    private func tools(titleSize: CGFloat, rows: Int) -> some View {
        BarItemGrid(items: items, titleSize: titleSize, rows: rows)
            .padding(.horizontal, 6)
            // No interactive glass in the reader: on iOS 27 that keeps the taps of an open menu (Highlight, Shapes) over it,
            // so nothing in the menu can be chosen. PDFoundryUITests checks this.
            .glassEffect(.overPage, in: .rect(cornerRadius: 28))
            .glassEffectID("tools", in: glass)
    }

    private var closeTitle: String {
        switch model.toolMode {
        case .markup: "Closes Markup"
        case .redact: "Closes Redact"
        default: "Closes Fill & Sign"
        }
    }

    /// The titles of the tools on the bar now, in order.
    var titles: [String] { items.map(\.title) }

    private var items: [BarItem] {
        switch model.toolMode {
        case .none:
            [
                BarItem("Markup", symbol: "pencil.tip.crop.circle") { model.toolMode = .markup },
                BarItem("Fill & Sign", symbol: "signature") { model.toolMode = .fillSign },
                BarItem("Pages", symbol: "square.grid.2x2", action: onPages),
            ]
        case .markup:
            markupItems
        case .fillSign:
            [
                BarItem("Signature", symbol: "signature", action: onSignature),
                BarItem("Initials", symbol: "characters.uppercase", action: onInitials),
                BarItem("Text", symbol: "textformat", action: onText),
                BarItem("Date", symbol: "calendar", action: onDate),
            ] + markItems
        case .redact:
            [
                BarItem("Selected Text", symbol: "text.viewfinder") { model.addRedactionsForSelection() },
                BarItem(model.pendingRedactionCount == 0 ? "Apply" : "Apply (\(model.pendingRedactionCount))",
                        symbol: "checkmark.rectangle.fill", action: onApplyRedactions)
                    .disabled(model.pendingRedactionCount == 0),
            ]
        }
    }

    private var markupItems: [BarItem] {
        [
            BarItem("Highlight", symbol: "highlighter", hint: "Shows the colors", menu: Self.highlights.map { highlight in
                BarChoice(title: highlight.name, swatch: highlight.color) { model.markup(.highlight, color: highlight.color) }
            }),
            BarItem("Underline", symbol: "underline") { model.markup(.underline, color: .systemRed) },
            BarItem("Strikethrough", symbol: "strikethrough") { model.markup(.strikeOut, color: .systemRed) },
            BarItem("Text", symbol: "textformat", action: onText),
            BarItem("Draw", symbol: "scribble.variable") { model.beginDrawing() },
            shapesItem,
            BarItem("Comment", symbol: "text.bubble") { model.beginComment() },
            BarItem("Redact", symbol: "rectangle.dashed.badge.record") { model.beginRedaction() },
        ]
    }

    /// Shapes: the four shapes, then the stroke colour (graphite to start with).
    private var shapesItem: BarItem {
        let kinds = ShapeKind.allCases.map { kind in
            BarChoice(title: kind.title, symbol: kind.symbol) { model.beginShape(kind, color: model.shapeColor) }
        }
        let colors = ShapeKind.colors.map { entry in
            BarChoice(title: entry.name, swatch: entry.color, section: 1, checked: entry.color == model.shapeColor) { model.shapeColor = entry.color }
        }
        return BarItem("Shapes", symbol: "square.on.circle", hint: "Shows the shapes and colors", menu: kinds + colors)
    }

    /// Check and Cross.
    private var markItems: [BarItem] {
        Mark.allCases.map { mark in
            BarItem(mark.title, symbol: mark.symbol) { model.beginPlacing(mark: mark) }
        }
    }
}

/// Tools with their titles, in `rows` rows of equal columns.
struct BarItemGrid: View {
    let items: [BarItem]
    let titleSize: CGFloat
    let rows: Int

    var body: some View {
        // Each tool takes an equal share of the bar, and the whole share is its tap area, so a tap between two
        // icons still lands on one of them.
        EqualGrid(columns: (items.count + rows - 1) / rows) {
            ForEach(items, id: \.title) { $0.view(titleSize: titleSize) }
        }
        // Titles don't grow past the largest standard size; the large content viewer shows them bigger.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

/// Rows of equal columns. Its narrowest width is the widest child in every column, so `ViewThatFits` picks it only
/// when no title is cut or overlaps its neighbour. A short last row is centred.
private struct EqualGrid: Layout {
    let columns: Int
    var spacing: CGFloat = 4

    private func cell(_ subviews: Subviews) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        return CGSize(width: sizes.map(\.width).max() ?? 0, height: sizes.map(\.height).max() ?? 0)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let cell = cell(subviews)
        let narrowest = cell.width * CGFloat(columns) + spacing * CGFloat(columns - 1)
        let rows = (subviews.count + columns - 1) / columns
        // Any wider width offered is taken, so the bar fills the room it has.
        return CGSize(width: max(narrowest, proposal.width ?? narrowest), height: cell.height * CGFloat(rows))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let height = cell(subviews).height
        let width = (bounds.width - spacing * CGFloat(columns - 1)) / CGFloat(columns)
        for (index, subview) in subviews.enumerated() {
            let row = index / columns
            let inRow = min(columns, subviews.count - row * columns)
            let indent = CGFloat(columns - inRow) * (width + spacing) / 2
            subview.place(at: CGPoint(x: bounds.minX + indent + CGFloat(index % columns) * (width + spacing),
                                      y: bounds.minY + CGFloat(row) * height),
                          proposal: ProposedViewSize(width: width, height: height))
        }
    }
}

/// One choice in a bar item's menu.
struct BarChoice {
    let title: String
    var symbol: String?
    /// A sample of the colour, for a choice of colour.
    var swatch: UIColor?
    /// Choices are grouped by section, with a divider between groups.
    var section = 0
    var checked = false
    let action: () -> Void
}

/// One tool in the bar: a button, or a menu of choices (Highlight's colours, Shapes).
struct BarItem {
    let title: String
    let symbol: String
    var action: () -> Void = {}
    var menu: [BarChoice]?
    var hint = ""
    var isDisabled = false

    func disabled(_ value: Bool) -> BarItem {
        var copy = self
        copy.isDisabled = value
        return copy
    }

    init(_ title: String, symbol: String, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.action = action
    }

    init(_ title: String, symbol: String, hint: String, menu: [BarChoice]) {
        self.title = title
        self.symbol = symbol
        self.hint = hint
        self.menu = menu
    }

    @ViewBuilder
    func view(titleSize: CGFloat) -> some View {
        let label = BarLabel(title: title, symbol: symbol, titleSize: titleSize, hasMenu: menu != nil)
        Group {
            if let menu {
                Menu {
                    ForEach(Array(menu.enumerated()), id: \.element.title) { index, choice in
                        if index > 0, menu[index - 1].section != choice.section { Divider() }
                        if let swatch = choice.swatch {
                            // A toggle shows the tick beside the sample.
                            Toggle(isOn: Binding(get: { choice.checked }, set: { _ in choice.action() })) {
                                Label { Text(choice.title) } icon: { Image(uiImage: .swatch(swatch)) }
                            }
                        } else if let symbol = choice.symbol {
                            Button(choice.title, systemImage: symbol, action: choice.action)
                        } else {
                            Button(choice.title, action: choice.action)
                        }
                    }
                } label: {
                    label
                }
                .accessibilityHint(hint)
            } else {
                Button(action: action) { label }
                    .buttonStyle(.plain)
            }
        }
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.4 : 1)
        .tint(.primary)
        .accessibilityLabel(title)
        .accessibilityShowsLargeContentViewer {
            Label(title, systemImage: symbol)
        }
    }
}

/// An icon with its title underneath.
private struct BarLabel: View {
    let title: String
    let symbol: String
    let titleSize: CGFloat
    let hasMenu: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    /// `titleSize` grown with the reader's text size, like the caption text style.
    private func scaled(_ size: CGFloat) -> CGFloat {
        UIFontMetrics(forTextStyle: .caption2)
            .scaledValue(for: size, compatibleWith: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize)))
    }

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .medium))
                .frame(height: 24)
            HStack(spacing: 2) {
                Text(title)
                if hasMenu {
                    Image(systemName: "chevron.down")
                        .font(.system(size: titleSize * 0.65, weight: .bold))
                }
            }
            .font(.system(size: scaled(titleSize), weight: .medium))
            .lineLimit(1)
            .fixedSize()
        }
        .foregroundStyle(.primary)
        .frame(minWidth: 36, maxWidth: .infinity, minHeight: 48)
        .padding(.vertical, 4)
        .contentShape(.rect)
    }
}

/// A round glass button at either end of the bar: close, Undo and Redo.
private struct RoundBarButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 46, height: 46)
                .contentShape(.circle)
                .opacity(isEnabled ? 1 : 0.35)
        }
        .buttonStyle(.plain)
        .glassEffect(.overPage, in: .circle)
        .accessibilityLabel(title)
        .accessibilityShowsLargeContentViewer {
            Label(title, systemImage: symbol)
        }
    }
}
