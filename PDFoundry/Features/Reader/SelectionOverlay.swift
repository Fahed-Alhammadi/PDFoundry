import PDFKit
import SwiftUI

/// The selected mark: a box with corner handles and a small menu. Drag inside the box to move the mark, drag a
/// corner to resize it (stamps and text keep their shape; shapes stretch freely). Text markup and marks made by
/// other apps show the box and the menu only.
struct SelectionOverlay: View {
    let model: ReaderModel
    let onOpenComment: (PDFAnnotation) -> Void
    let onEditText: (AnnotationSelection) -> Void

    @State private var startFrame: CGRect?

    private enum Corner: CaseIterable { case topLeft, topRight, bottomLeft, bottomRight }

    /// Drags are measured in the overlay's own space, which stays still while the box under the finger moves.
    private static let space = "selection-overlay"

    var body: some View {
        GeometryReader { proxy in
            if let selected = model.selectedAnnotation, let frame = model.selectionFrame {
                let box = frame.insetBy(dx: -3, dy: -3)
                // The handles of a small mark stand a little away from it.
                let outer = box.insetBy(dx: min(0, (box.width - 56) / 2), dy: min(0, (box.height - 56) / 2))
                ZStack(alignment: .topLeading) {
                    Color.clear.allowsHitTesting(false)

                    Rectangle()
                        .fill(Color.accentColor.opacity(0.06))
                        .overlay { Rectangle().strokeBorder(Color.accentColor, lineWidth: 1.5) }
                        .frame(width: max(box.width, 1), height: max(box.height, 1))
                        .contentShape(.rect)
                        .gesture(move(frame), including: selected.isMovable ? .all : .none)
                        .accessibilityElement()
                        .accessibilityLabel("Selected \(selected.title)")
                        .accessibilityValue(model.spokenPlace(of: frame))
                        .accessibilityHint(selected.isMovable ? "Use the actions to move or resize it." : "")
                        .nudgeActions(selected.isMovable ? Nudge.allCases.filter { !selected.isComment || $0.factor == 1 } : []) { nudge in
                            model.nudgeSelected(nudge.delta(20), factor: nudge.factor)
                        }
                        .offset(x: box.minX, y: box.minY)

                    // A comment is a small icon: no resize handles, which would cover it.
                    if selected.isMovable, !selected.isComment {
                        ForEach(Corner.allCases, id: \.self) { corner in
                            handle
                                .gesture(resize(corner, frame: frame, keepsShape: Annotations.keepsProportion(selected.annotation)))
                                .position(point(of: corner, in: outer))
                        }
                        // The middle always moves the mark, also when it is so small that the handles meet there.
                        Color.clear
                            .frame(width: max(30, box.width - 44), height: max(30, box.height - 44))
                            .contentShape(.rect)
                            .gesture(move(frame))
                            .accessibilityHidden(true)
                            .position(x: box.midX, y: box.midY)
                    }

                    menu(for: selected)
                        .fixedSize()
                        .position(x: min(max(box.midX, 90), max(90, proxy.size.width - 90)),
                                  y: outer.minY > 150 ? outer.minY - 40 : min(outer.maxY + 40, proxy.size.height - 30))
                }
            }
        }
        .coordinateSpace(.named(Self.space))
    }

    private var handle: some View {
        Circle()
            .fill(.white)
            .overlay { Circle().strokeBorder(Color.accentColor, lineWidth: 2) }
            .frame(width: 16, height: 16)
            .shadow(radius: 1.5, y: 1)
            .frame(width: 44, height: 44)
            .contentShape(.rect)
            .accessibilityHidden(true)
    }

    private func menu(for selected: AnnotationSelection) -> some View {
        HStack(spacing: 0) {
            if selected.isComment {
                Button { onOpenComment(selected.annotation) } label: { title("Open") }
                Divider().frame(height: 22)
            }
            if selected.typed != nil {
                Button { onEditText(selected) } label: { title("Edit") }
                Divider().frame(height: 22)
            }
            Button(role: .destructive) { model.deleteSelectedAnnotation() } label: { title("Delete") }
                .keyboardShortcut(.delete, modifiers: [])
        }
        .glassEffect(.overPage, in: .capsule)
    }

    /// The whole part of the capsule reacts, not only the word.
    private func title(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .contentShape(.rect)
    }

    private func point(of corner: Corner, in rect: CGRect) -> CGPoint {
        switch corner {
        case .topLeft: CGPoint(x: rect.minX, y: rect.minY)
        case .topRight: CGPoint(x: rect.maxX, y: rect.minY)
        case .bottomLeft: CGPoint(x: rect.minX, y: rect.maxY)
        case .bottomRight: CGPoint(x: rect.maxX, y: rect.maxY)
        }
    }

    private func move(_ frame: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.space))
            .onChanged { value in
                let start = startFrame ?? frame
                startFrame = start
                model.dragSelected(toViewRect: start.offsetBy(dx: value.translation.width, dy: value.translation.height))
            }
            .onEnded { _ in
                startFrame = nil
                model.finishDrag()
            }
    }

    private func resize(_ corner: Corner, frame: CGRect, keepsShape: Bool) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.space))
            .onChanged { value in
                let start = startFrame ?? frame
                startFrame = start
                model.dragSelected(toViewRect: Self.resized(start, corner: corner, by: value.translation, keepsShape: keepsShape))
            }
            .onEnded { _ in
                startFrame = nil
                model.finishDrag()
            }
    }

    /// `rect` with `corner` dragged by `delta`; the opposite corner stays put.
    private static func resized(_ rect: CGRect, corner: Corner, by delta: CGSize, keepsShape: Bool) -> CGRect {
        // A mark smaller than that is not made larger just by touching a handle.
        let minimum = min(14, rect.width, rect.height)
        var left = rect.minX, right = rect.maxX, top = rect.minY, bottom = rect.maxY
        switch corner {
        case .topLeft: left += delta.width; top += delta.height
        case .topRight: right += delta.width; top += delta.height
        case .bottomLeft: left += delta.width; bottom += delta.height
        case .bottomRight: right += delta.width; bottom += delta.height
        }
        var width = max(minimum, right - left), height = max(minimum, bottom - top)
        if keepsShape, rect.width > 0, rect.height > 0 {
            let scale = max(width / rect.width, height / rect.height, minimum / min(rect.width, rect.height))
            width = rect.width * scale
            height = rect.height * scale
        }
        let x = corner == .topLeft || corner == .bottomLeft ? rect.maxX - width : rect.minX
        let y = corner == .topLeft || corner == .topRight ? rect.maxY - height : rect.minY
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
