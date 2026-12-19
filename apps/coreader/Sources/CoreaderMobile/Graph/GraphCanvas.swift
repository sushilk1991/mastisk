import CoreaderKit
import CoreaderUI
import SwiftUI

/// Where the scene sits on screen: a zoom and a pan around the middle of the view. The
/// scene (0...1 both ways) is fitted into the view's shorter side, so zoom 1 shows all of it.
struct GraphViewport: Equatable {
    var scale: Double = 1
    var panX: Double = 0
    var panY: Double = 0

    static let inset: CGFloat = 32
    static let zoomRange: ClosedRange<Double> = 0.6...14

    private static func base(_ x: Double, _ y: Double, _ size: CGSize) -> CGPoint {
        // Fitted to the width, and stretched down a tall screen (up to 1.6 times) so a phone's
        // height is used instead of left empty.
        let sideX = max(min(size.width, size.height * 1.6) - inset * 2, 1)
        let sideY = max(min(size.height - inset * 2, sideX * 1.6), 1)
        return CGPoint(x: size.width / 2 + (x - 0.5) * sideX, y: size.height / 2 + (y - 0.5) * sideY)
    }

    func point(x: Double, y: Double, in size: CGSize) -> CGPoint {
        let base = Self.base(x, y, size)
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        return CGPoint(x: center.x + (base.x - center.x) * scale + panX, y: center.y + (base.y - center.y) * scale + panY)
    }

    /// The same zoom with the scene point (x, y) in the middle of the view.
    func centered(x: Double, y: Double, scale: Double, in size: CGSize) -> GraphViewport {
        let base = Self.base(x, y, size)
        let s = min(max(scale, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        return GraphViewport(scale: s, panX: -(base.x - size.width / 2) * s, panY: -(base.y - size.height / 2) * s)
    }

    /// Zoomed by `factor` with the screen point `anchor` staying where it is.
    func zoomed(from start: GraphViewport, factor: Double, anchor: CGPoint, in size: CGSize) -> GraphViewport {
        let s = min(max(start.scale * factor, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        let ratio = s / start.scale
        let ax = anchor.x - size.width / 2, ay = anchor.y - size.height / 2
        return GraphViewport(scale: s, panX: ax - (ax - start.panX) * ratio, panY: ay - (ay - start.panY) * ratio)
    }
}

/// Colours for what a node is. The legend chips carry the names, so colour is never the
/// only cue.
enum GraphStyle {
    static func color(forKind name: String) -> Color {
        switch name {
        case "Concept", "Concepts": Color(hex: 0x8F6FDB)
        case "Entity": Color(hex: 0x2C9F96)
        case "Source", "Passages": Color(hex: 0x4A90E2)
        case "Synthesis": Color(hex: 0xE58A45)
        case "Books": Color(hex: 0xC9822B)
        default: Color(hex: 0x8A8A8A)
        }
    }

    /// 2.5 to 9 points, by how linked the node is.
    static func radius(degree: Int) -> CGFloat { min(2.5 + 0.9 * CGFloat(Double(degree).squareRoot()), 9) }
}

/// The picture. Drawing is one `Canvas` pass over at most `overviewLimit` nodes: edges in a
/// couple of batched strokes, nodes as filled dots, and labels only for what is selected,
/// next to it, or among the best linked at this zoom. Zoom and pan are animatable so the
/// parent can glide to a node.
struct GraphCanvas: View, @preconcurrency Animatable {
    let scene: GraphScene
    let data: GraphData
    let kindColors: [Color]
    let palette: Palette
    /// Position in `scene.nodes`.
    let selected: Int?
    var viewport: GraphViewport

    var animatableData: AnimatablePair<Double, AnimatablePair<Double, Double>> {
        get { .init(viewport.scale, .init(viewport.panX, viewport.panY)) }
        set { viewport = GraphViewport(scale: newValue.first, panX: newValue.second.first, panY: newValue.second.second) }
    }

    var body: some View {
        Canvas(rendersAsynchronously: false) { context, size in
            let points = scene.nodes.map { viewport.point(x: $0.x, y: $0.y, in: size) }
            let bounds = CGRect(origin: .zero, size: size).insetBy(dx: -40, dy: -40)
            let near = selected.map(scene.neighbours(of:)) ?? []
            let dimming = selected != nil

            var quiet = Path(), lit = Path()
            for edge in scene.edges {
                let a = points[edge.a], b = points[edge.b]
                guard bounds.contains(a) || bounds.contains(b) else { continue }
                let isLit = edge.a == selected || edge.b == selected
                if isLit { lit.move(to: a); lit.addLine(to: b) } else { quiet.move(to: a); quiet.addLine(to: b) }
            }
            context.stroke(quiet, with: .color(palette.secondary.opacity(dimming ? 0.12 : 0.4)), lineWidth: 0.8)
            context.stroke(lit, with: .color(palette.accent.opacity(0.9)), lineWidth: 1.6)

            let zoomBoost = min(max(viewport.scale, 1).squareRoot(), 1.8)
            for (position, node) in scene.nodes.enumerated() {
                let p = points[position]
                guard bounds.contains(p) else { continue }
                let r = GraphStyle.radius(degree: node.degree) * zoomBoost
                let faded = dimming && position != selected && !near.contains(position)
                let color = kindColors.indices.contains(node.kind) ? kindColors[node.kind] : GraphStyle.color(forKind: "")
                let dot = Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
                context.fill(dot, with: .color(color.opacity(faded ? 0.22 : 0.95)))
                context.stroke(dot, with: .color(palette.page.opacity(faded ? 0.2 : 0.9)), lineWidth: 0.8)
                if position == selected {
                    let ring = Path(ellipseIn: CGRect(x: p.x - r - 4, y: p.y - r - 4, width: r * 2 + 8, height: r * 2 + 8))
                    context.stroke(ring, with: .color(palette.ink), lineWidth: 2)
                } else if scene.focus == position {
                    let ring = Path(ellipseIn: CGRect(x: p.x - r - 3, y: p.y - r - 3, width: r * 2 + 6, height: r * 2 + 6))
                    context.stroke(ring, with: .color(palette.accent), lineWidth: 1.5)
                }
            }
            drawLabels(&context, points: points, size: size, near: near, zoomBoost: zoomBoost)
        }
        .accessibilityHidden(true)
    }

    private func drawLabels(_ context: inout GraphicsContext, points: [CGPoint], size: CGSize, near: Set<Int>, zoomBoost: CGFloat) {
        // Wanted first: the selection, then its neighbours, the focus, then the best linked,
        // as many as the zoom can fit. A label that would land on another is skipped.
        var wanted: [Int] = []
        if let selected { wanted.append(selected) }
        if let focus = scene.focus, focus != selected { wanted.append(focus) }
        wanted += near.sorted { scene.nodes[$0].degree > scene.nodes[$1].degree }.prefix(14)
        let budget = min(max(Int(5 * viewport.scale * viewport.scale), 6), 40)
        let seen = Set(wanted)
        wanted += scene.nodes.indices.sorted { scene.nodes[$0].degree > scene.nodes[$1].degree }.filter { !seen.contains($0) }.prefix(budget)

        let screen = CGRect(origin: .zero, size: size)
        var taken: [CGRect] = []
        for position in wanted where taken.count < budget + 16 {
            let p = points[position]
            guard screen.insetBy(dx: 8, dy: 8).contains(p) else { continue }
            let title = data.nodes[scene.nodes[position].id].title
            let text = context.resolve(Text(title.count > 34 ? String(title.prefix(33)) + "…" : title)
                .font(.system(size: 11, weight: position == selected ? .semibold : .regular))
                .foregroundColor(palette.ink))
            let measured = text.measure(in: CGSize(width: 220, height: 40))
            let r = GraphStyle.radius(degree: scene.nodes[position].degree) * zoomBoost
            let box = CGRect(x: p.x - measured.width / 2 - 3, y: p.y + r + 2, width: measured.width + 6, height: measured.height + 2)
            guard position == selected || !taken.contains(where: { $0.intersects(box) }) else { continue }
            taken.append(box)
            context.fill(Path(roundedRect: box, cornerRadius: 3), with: .color(palette.page.opacity(0.82)))
            context.draw(text, at: CGPoint(x: box.midX, y: box.minY + 1), anchor: .top)
        }
    }
}
