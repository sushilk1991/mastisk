import CoreaderKit
import CoreaderUI
import SwiftUI

/// Where the map sits on screen: a zoom in points per unit of the map, and which map point is
/// in the middle of the view. A wide map on a tall screen is shown turned a quarter
/// (`transposed`), so the phone's height is used instead of left empty. `u` and `v` are display
/// coordinates: the map's x and y, or y and x when transposed.
struct GraphViewport: Equatable {
    var scale: Double
    var u: Double
    var v: Double
    var transposed: Bool

    static let inset: Double = 32
    /// How far past "fits the screen" you can zoom out and in.
    static let zoomRange: ClosedRange<Double> = 0.6...120

    /// The whole map (`box`) as large as the view allows, turned if that makes it larger.
    static func fitted(_ box: (minX: Float, maxX: Float, minY: Float, maxY: Float), in size: CGSize, topInset: Double = 0, bottomInset: Double = 0) -> GraphViewport {
        let w = Double(box.maxX - box.minX), h = Double(box.maxY - box.minY)
        let availW = max(Double(size.width) - inset * 2, 1), availH = max(Double(size.height) - topInset - bottomInset - inset * 2, 1)
        let upright = min(availW / max(w, 1e-6), availH / max(h, 1e-6))
        let turned = min(availW / max(h, 1e-6), availH / max(w, 1e-6))
        let transposed = turned > upright * 1.15
        let cx = Double(box.minX + box.maxX) / 2, cy = Double(box.minY + box.maxY) / 2
        let scale = transposed ? turned : upright
        let middle = (u: transposed ? cy : cx, v: transposed ? cx : cy)
        // The middle of the free area, not of the view, when a bar covers part of it.
        let shift = (topInset - bottomInset) / 2 / scale
        return GraphViewport(scale: scale, u: middle.u, v: middle.v - shift, transposed: transposed)
    }

    /// A map point in display coordinates.
    func display(x: Double, y: Double) -> (u: Double, v: Double) { transposed ? (y, x) : (x, y) }

    func point(x: Double, y: Double, in size: CGSize) -> CGPoint {
        let d = display(x: x, y: y)
        return CGPoint(x: size.width / 2 + (d.u - u) * scale, y: size.height / 2 + (d.v - v) * scale)
    }

    /// The same zoom and turn with the map point (x, y) in the middle.
    func centered(x: Double, y: Double) -> GraphViewport {
        var copy = self
        let d = display(x: x, y: y)
        copy.u = d.u; copy.v = d.v
        return copy
    }

    /// Zoomed to `scale` with the screen point `anchor` staying over the same map point.
    func zoomed(to newScale: Double, anchor: CGPoint, in size: CGSize, fitScale: Double) -> GraphViewport {
        let s = min(max(newScale, fitScale * Self.zoomRange.lowerBound), fitScale * Self.zoomRange.upperBound)
        let ax = Double(anchor.x - size.width / 2), ay = Double(anchor.y - size.height / 2)
        var copy = self
        copy.scale = s
        copy.u = u + ax / scale - ax / s
        copy.v = v + ay / scale - ay / s
        return copy
    }

    /// Shows `points` (map coordinates) as large as fits.
    static func around(_ points: [(x: Double, y: Double)], like current: GraphViewport, in size: CGSize, fitScale: Double) -> GraphViewport {
        guard !points.isEmpty else { return current }
        var minU = Double.infinity, maxU = -Double.infinity, minV = Double.infinity, maxV = -Double.infinity
        for p in points {
            let d = current.display(x: p.x, y: p.y)
            minU = min(minU, d.u); maxU = max(maxU, d.u); minV = min(minV, d.v); maxV = max(maxV, d.v)
        }
        let pad = 56.0
        let spanU = max(maxU - minU, 1e-4), spanV = max(maxV - minV, 1e-4)
        let s = min(max(min((Double(size.width) - pad * 2) / spanU, (Double(size.height) - pad * 2) / spanV), fitScale * 1.5), fitScale * zoomRange.upperBound * 0.5)
        var copy = current
        copy.scale = s
        copy.u = (minU + maxU) / 2
        copy.v = (minV + maxV) / 2
        return copy
    }
}

/// Colours for what a node is, the same as the web graph (Concept coral, Entity blue, Source
/// green, Synthesis violet) so a kind looks the same on every device. The chips carry the names,
/// so colour is never the only cue.
enum GraphStyle {
    static func color(forKind name: String) -> Color {
        switch name {
        case "Concept", "Concepts": Color(hex: 0xEA6B5E)
        case "Entity": Color(hex: 0x398AD6)
        case "Source", "Passages": Color(hex: 0x1EA87B)
        case "Synthesis": Color(hex: 0xBE64D2)
        case "Books": Color(hex: 0xD98A2B)
        default: Color(hex: 0x7C8891)
        }
    }

    /// Radius in points at the fit-to-screen zoom, by how linked the page is.
    static func radius(degree: Int) -> Float { min(0.55 + 0.26 * Float(degree).squareRoot(), 7) }
}
