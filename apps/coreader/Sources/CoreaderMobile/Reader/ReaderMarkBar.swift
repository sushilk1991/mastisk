import CoreaderKit
import CoreaderUI
import SwiftUI

/// The one bar of marks, floating beside what it acts on: over a selection (colour dots,
/// Note, Copy) or over a tapped highlight (colour dots, edit note, Copy, Delete).
/// It sits above the text, or below when the text is at the top, so it never covers what
/// was just selected and never lands on the system's handles.
struct ReaderMarkBar: View {
    @Bindable var model: ReaderModel
    @Environment(\.palette) private var palette

    private static let height: CGFloat = 52

    var body: some View {
        GeometryReader { proxy in
            if let place = placement {
                bar
                    .frame(height: Self.height)
                    .background(palette.raised, in: Capsule())
                    .overlay(Capsule().stroke(palette.rule, lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
                    .fixedSize()
                    .position(x: clampedX(place.rect.midX, in: proxy.size.width),
                              y: clampedY(place, in: proxy.size.height))
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .allowsHitTesting(placement != nil)
        .animation(.easeOut(duration: 0.15), value: placement?.rect)
    }

    private struct Placement { var rect: CGRect; var editing: Bool }

    private var placement: Placement? {
        if let edit = model.markEdit { return Placement(rect: edit.rect, editing: true) }
        if model.selection != nil, model.selectionRect != .zero { return Placement(rect: model.selectionRect, editing: false) }
        return nil
    }

    private var barWidth: CGFloat { 12 + 44 * 8 }

    private func clampedX(_ x: CGFloat, in width: CGFloat) -> CGFloat {
        let half = min(barWidth, width - 16) / 2
        return min(max(x, half + 8), max(width - half - 8, half + 8))
    }

    private func clampedY(_ place: Placement, in height: CGFloat) -> CGFloat {
        let above = place.rect.minY - Self.height / 2 - 14
        // Below the selection also clears the system's lower handle.
        let below = place.rect.maxY + Self.height / 2 + 30
        let y = above - Self.height / 2 >= 4 ? above : below
        return min(max(y, Self.height / 2 + 4), height - Self.height / 2 - 4)
    }

    private var currentColor: HighlightColor? {
        guard let id = model.markEdit?.id else { return model.lastColor }
        return model.annotations.first { $0.id == id }?.color
    }

    @ViewBuilder
    private var bar: some View {
        let editing = model.markEdit != nil
        HStack(spacing: 0) {
            ForEach(HighlightColor.allCases, id: \.self) { color in
                HighlightDot(color: color, selected: currentColor == color) {
                    Task { await model.highlight(color) }
                }
            }
            Divider().frame(height: 24).padding(.horizontal, 2)
            if editing {
                barButton("square.and.pencil", "Edit note", id: "mark-edit-note") { model.editMarkedNote() }
            } else {
                barButton("square.and.pencil", "Add note", id: "selection-note") { Task { await model.beginSelectionNote() } }
            }
            barButton("doc.on.doc", "Copy", id: "mark-copy") { Task { await model.copySelection() } }
            if editing {
                barButton("trash", "Delete highlight", id: "mark-delete") { Task { await model.deleteMarked() } }
            } else {
                barButton("sparkles", "Ask about this passage", id: "mark-ask") { Task { await model.askAboutSelection() } }
            }
        }
        .padding(.horizontal, 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mark-bar")
    }

    private func barButton(_ symbol: String, _ label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.body).foregroundStyle(palette.ink).tapTarget()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }
}
