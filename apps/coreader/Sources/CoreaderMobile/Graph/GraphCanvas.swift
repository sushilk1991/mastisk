import CoreaderKit
import Observation
import SwiftUI
import UIKit

/// How the map looks: set by the screen from the palette, so light, dark and the reader themes all work.
struct GraphLook: Equatable {
    var kindColors: [Color] = []
    var ink = Color.black
    var page = Color.white
    var accent = Color.orange
}

enum GraphStyle {
    /// The web graph's colours.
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
}

/// Drives a `CADisplayLink` only while something moves, so a settled map costs nothing.
private final class FrameLoop: NSObject {
    private var link: CADisplayLink?
    var onFrame: ((CFTimeInterval) -> Bool)?
    private var last: CFTimeInterval = 0

    var isRunning: Bool { link != nil }

    func start() {
        guard link == nil else { return }
        last = 0
        let link = CADisplayLink(target: self, selector: #selector(fire))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() { link?.invalidate(); link = nil }

    @objc private func fire(_ link: CADisplayLink) {
        let dt = last == 0 ? 1.0 / 60 : min(link.timestamp - last, 0.05)
        last = link.timestamp
        if onFrame?(dt) != true { stop() }
    }
}

/// The map on screen: a live force layout of a neighbourhood, drawn with `Canvas`. Drag a page and
/// the ones around it follow, drag the background to pan (it coasts), pinch to zoom, tap a page
/// to select it (it glides to the middle and the rest fade), tap twice to recentre on it.
@MainActor @Observable
final class GraphMapModel {
    @ObservationIgnored private(set) var explorer: GraphExplorer?
    /// Bumped every frame the picture changes: the one thing the canvas watches.
    private(set) var frame = 0
    /// Index into the whole graph of the selected page.
    private(set) var selected: Int?
    /// How many pages are on the map; what the header and the buttons read.
    private(set) var shownCount = 0
    @ObservationIgnored var onDoubleTap: ((Int) -> Void)?
    @ObservationIgnored var size = CGSize(width: 390, height: 600)

    @ObservationIgnored private var scale: CGFloat = 1
    @ObservationIgnored private var centre = CGPoint.zero
    @ObservationIgnored private var targetScale: CGFloat = 1
    @ObservationIgnored private var targetCentre = CGPoint.zero
    @ObservationIgnored private var panVelocity = CGVector.zero
    @ObservationIgnored private var following = false
    @ObservationIgnored private var focus: CGFloat = 0
    @ObservationIgnored private var touch: Touch?
    @ObservationIgnored private var pinch: (scale: CGFloat, anchor: CGPoint)?
    @ObservationIgnored private var lastTap: (node: Int, at: Date)?
    @ObservationIgnored private let loop = FrameLoop()

    private struct Touch {
        enum Mode { case undecided, pan, node, ignored }
        var mode = Mode.undecided
        var start: CGPoint
        var last: CGPoint
        var node: Int?
    }

    private static let zoomRange: ClosedRange<CGFloat> = 0.25...3

    init() {
        loop.onFrame = { [weak self] dt in self?.advance(dt) ?? false }
    }

    func stop() { loop.stop() }
    var zoom: CGFloat { scale }

    // MARK: Showing things

    /// A graph to show: the best-linked neighbourhood, or (`carryOver`, a newer copy of the same
    /// graph) what was on screen, in place.
    func attach(_ data: GraphData, carryOver: Bool) {
        let next = GraphExplorer(data, aspect: Float(size.height / max(size.width, 1)))
        if carryOver, let old = explorer {
            next.adopt(old)
            explorer = next
            if let id = selected.map({ old.data.nodes[$0].id }) { selected = data.index(of: id) }
            kick()
        } else {
            explorer = next
            selected = nil
            showHubs()
        }
    }

    func showHubs() { change { $0.showHubs() } }
    func showRecent() { change { $0.showRecent() } }
    func surprise() { change { $0.surprise() }; if let first = explorer?.members.first { select(first, centred: false) } }
    func grow() { change { $0.grow() } }
    func showAround(_ node: Int) { change { $0.showAround(node) }; select(node, centred: true) }
    func setKinds(_ kinds: Set<Int>) { change { $0.setKinds(kinds) } }

    /// Expands a page's neighbours in place; false when it had no more to show.
    @discardableResult
    func expand(_ node: Int) -> Bool {
        guard let explorer else { return false }
        let added = explorer.expand(node)
        if added > 0 { fit(animated: true); kick() }
        return added > 0
    }

    /// Search: brings a page (shown or not) to the middle and selects it.
    func reveal(_ node: Int) {
        guard let explorer else { return }
        if !explorer.contains(node) { explorer.reveal(node) }
        select(node, centred: true)
        kick()
    }

    func fit(animated: Bool = true) {
        guard let explorer, let box = explorer.bounds() else { return }
        let pad: CGFloat = 56
        let w = CGFloat(box.maxX - box.minX) + pad * 2, h = CGFloat(box.maxY - box.minY) + pad * 2
        targetScale = min(max(min(size.width / w, size.height / h), 0.3), 1.3)
        targetCentre = CGPoint(x: CGFloat(box.minX + box.maxX) / 2, y: CGFloat(box.minY + box.maxY) / 2)
        following = false
        if !animated || UIAccessibility.isReduceMotionEnabled { scale = targetScale; centre = targetCentre }
        kick()
    }

    func select(_ node: Int?, centred: Bool = true) {
        selected = node
        guard let node, let explorer, let i = explorer.index(of: node) else { return }
        if centred {
            targetScale = min(max(targetScale, 0.9), 1.8)
            targetCentre = CGPoint(x: CGFloat(explorer.x[i]), y: CGFloat(explorer.y[i]))
            following = true
        }
        kick()
    }

    func deselect() { selected = nil; kick() }

    private func change(_ body: (GraphExplorer) -> Void) {
        guard let explorer else { return }
        body(explorer)
        if let selected, !explorer.contains(selected) { self.selected = nil }
        fit(animated: frame > 0)
        kick()
    }

    // MARK: Motion

    private func kick() {
        let count = explorer?.members.count ?? 0
        if count != shownCount { shownCount = count }
        frame += 1
        loop.start()
    }

    /// One frame; false once nothing moves any more.
    private func advance(_ dt: CFTimeInterval) -> Bool {
        let reduce = UIAccessibility.isReduceMotionEnabled
        var active = false
        if let explorer, !explorer.isSettled {
            for _ in 0..<(reduce ? 12 : (dt > 0.026 ? 2 : 1)) { explorer.tick() }
            active = true
        }
        if following, let explorer, let selected, let i = explorer.index(of: selected) {
            targetCentre = CGPoint(x: CGFloat(explorer.x[i]), y: CGFloat(explorer.y[i]))
        }
        if touch?.mode == .pan || pinch != nil {
            targetScale = scale; targetCentre = centre
        } else if hypot(panVelocity.dx, panVelocity.dy) > 8 {
            centre.x += panVelocity.dx * dt; centre.y += panVelocity.dy * dt
            let decay = exp(-dt / 0.35)
            panVelocity = CGVector(dx: panVelocity.dx * decay, dy: panVelocity.dy * decay)
            targetCentre = centre; targetScale = scale
            active = true
        } else {
            panVelocity = .zero
            let k = reduce ? 1 : 1 - exp(-dt / 0.11)
            scale += (targetScale - scale) * k
            centre.x += (targetCentre.x - centre.x) * k
            centre.y += (targetCentre.y - centre.y) * k
            let arrived = abs(targetScale - scale) < 0.002 && hypot(targetCentre.x - centre.x, targetCentre.y - centre.y) < 0.3
            if arrived { scale = targetScale; centre = targetCentre; if explorer?.isSettled ?? true { following = false } }
            if !arrived || following { active = true }
        }
        let goal: CGFloat = selected == nil ? 0 : 1
        focus += (goal - focus) * (reduce ? 1 : 1 - exp(-dt / 0.1))
        if abs(goal - focus) < 0.01 { focus = goal } else { active = true }
        frame += 1
        return active || touch != nil
    }

    // MARK: Touch

    private func toScreen(_ x: Float, _ y: Float) -> CGPoint {
        CGPoint(x: (CGFloat(x) - centre.x) * scale + size.width / 2, y: (CGFloat(y) - centre.y) * scale + size.height / 2)
    }

    private func toWorld(_ p: CGPoint) -> (x: Float, y: Float) {
        (Float((p.x - size.width / 2) / scale + centre.x), Float((p.y - size.height / 2) / scale + centre.y))
    }

    /// The page under a point (the one painted on top wins), with a finger's slack.
    private func hit(_ point: CGPoint) -> Int? {
        guard let explorer else { return nil }
        for local in explorer.paintOrder.reversed() {
            let i = Int(local), p = toScreen(explorer.x[i], explorer.y[i])
            let reach = max(CGFloat(explorer.radius[i]) * scale, 14) + 4
            if (p.x - point.x) * (p.x - point.x) + (p.y - point.y) * (p.y - point.y) <= reach * reach { return i }
        }
        return nil
    }

    func touchMoved(to point: CGPoint, from start: CGPoint) {
        if touch == nil {
            touch = Touch(start: start, last: start, node: hit(start))
            panVelocity = .zero
            following = false
            loop.start()
        }
        guard var t = touch, pinch == nil, t.mode != .ignored else { return }
        if t.mode == .undecided, hypot(point.x - t.start.x, point.y - t.start.y) > 7 { t.mode = t.node == nil ? .pan : .node }
        switch t.mode {
        case .pan:
            centre.x -= (point.x - t.last.x) / scale
            centre.y -= (point.y - t.last.y) / scale
        case .node:
            explorer?.drag(t.node!, to: toWorld(point))
        default: break
        }
        t.last = point
        touch = t
        loop.start()
    }

    func touchEnded(at point: CGPoint, velocity: CGSize) {
        defer { touch = nil; kick() }
        guard let t = touch, pinch == nil else { return }
        switch t.mode {
        case .undecided:
            guard let local = t.node, let explorer else { deselect(); lastTap = nil; return }
            let node = explorer.members[local]
            if let last = lastTap, last.node == node, Date().timeIntervalSince(last.at) < 0.35 {
                lastTap = nil
                onDoubleTap?(node)
            } else {
                lastTap = (node, Date())
                select(node)
            }
        case .pan:
            panVelocity = CGVector(dx: -velocity.width / scale, dy: -velocity.height / scale)
            targetCentre = centre
        case .node:
            explorer?.release()
        case .ignored: break
        }
    }

    func pinchChanged(scale factor: CGFloat, at anchor: CGPoint) {
        if pinch == nil {
            let w = toWorld(anchor)
            pinch = (scale, CGPoint(x: CGFloat(w.x), y: CGFloat(w.y)))
            if touch != nil { touch?.mode = .ignored }
            following = false
            panVelocity = .zero
        }
        guard let pinch else { return }
        scale = min(max(pinch.scale * factor, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        centre = CGPoint(x: pinch.anchor.x - (anchor.x - size.width / 2) / scale, y: pinch.anchor.y - (anchor.y - size.height / 2) / scale)
        targetScale = scale; targetCentre = centre
        loop.start()
    }

    func pinchEnded() { pinch = nil; kick() }

    func zoomOut() {
        targetScale = min(max(scale / 1.6, Self.zoomRange.lowerBound), Self.zoomRange.upperBound); kick()
    }

    // MARK: Drawing

    func draw(_ context: inout GraphicsContext, size: CGSize, look: GraphLook, hidden: Set<Int>) {
        guard let explorer else { return }
        let data = explorer.data, n = explorer.members.count
        guard n > 0 else { return }
        let selLocal = selected.flatMap { explorer.index(of: $0) }
        var near = [Bool](repeating: false, count: n)
        if let selLocal { for link in explorer.links { if Int(link.a) == selLocal { near[Int(link.b)] = true } else if Int(link.b) == selLocal { near[Int(link.a)] = true } } }
        let screen = (0..<n).map { toScreen(explorer.x[$0], explorer.y[$0]) }
        let area = CGRect(origin: .zero, size: size).insetBy(dx: -60, dy: -60)

        // Links: faint, and the selected page's in the accent colour on top.
        var soft = Path(), lit = Path()
        for link in explorer.links {
            let a = Int(link.a), b = Int(link.b)
            guard area.contains(screen[a]) || area.contains(screen[b]) else { continue }
            if let selLocal, a == selLocal || b == selLocal {
                lit.move(to: screen[a]); lit.addLine(to: screen[b])
            } else {
                soft.move(to: screen[a]); soft.addLine(to: screen[b])
            }
        }
        context.stroke(soft, with: .color(look.ink.opacity(0.15 * (1 - 0.65 * focus))), style: StrokeStyle(lineWidth: 1, lineCap: .round))
        if selLocal != nil { context.stroke(lit, with: .color(look.accent.opacity(0.75 * focus)), style: StrokeStyle(lineWidth: 1.8, lineCap: .round)) }

        // Pages: hubs filled and ringed, the rest hollow, as on the web.
        for local in explorer.paintOrder {
            let i = Int(local)
            guard area.contains(screen[i]) else { continue }
            let node = data.nodes[explorer.members[i]]
            let colour = look.kindColors.indices.contains(node.kind) ? look.kindColors[node.kind] : .gray
            let r = max(CGFloat(explorer.radius[i]) * scale, 3.5)
            let isSelected = i == selLocal
            let dim = selLocal != nil && !isSelected && !near[i] ? 1 - 0.88 * focus : 1
            let rect = CGRect(x: screen[i].x - r, y: screen[i].y - r, width: r * 2, height: r * 2)
            var layer = context
            layer.opacity = dim
            if isSelected {
                layer.fill(Path(ellipseIn: rect.insetBy(dx: -9, dy: -9)), with: .color(colour.opacity(0.2 * focus)))
            }
            if node.degree >= 12 {
                layer.fill(Path(ellipseIn: rect.insetBy(dx: -2, dy: -2)), with: .color(look.page))
                layer.fill(Path(ellipseIn: rect), with: .color(colour))
            } else {
                layer.fill(Path(ellipseIn: rect), with: .color(look.page))
                layer.stroke(Path(ellipseIn: rect.insetBy(dx: 1, dy: 1)), with: .color(colour), lineWidth: 2)
            }
            if isSelected { layer.stroke(Path(ellipseIn: rect.insetBy(dx: -3.5, dy: -3.5)), with: .color(look.ink), lineWidth: 2) }
        }

        // Labels: the selected page and what it links to, else the best linked; at most eight,
        // none overlapping, all inside the screen.
        var order: [Int] = []
        if let selLocal { order.append(selLocal) }
        let candidates = explorer.paintOrder.reversed().map(Int.init).filter { $0 != selLocal && (selLocal == nil || near[$0]) }
        order += candidates
        var taken: [CGRect] = [], drawn = 0
        let bounds = CGRect(origin: .zero, size: size).insetBy(dx: 12, dy: 8)
        for i in order where drawn < 8 {
            guard bounds.insetBy(dx: -20, dy: -20).contains(screen[i]) else { continue }
            var title = data.nodes[explorer.members[i]].title
            if title.count > 26 { title = String(title.prefix(25)) + "…" }
            let bold = i == selLocal
            let text = context.resolve(Text(title).font(.system(size: 12, weight: bold ? .semibold : .medium)).foregroundStyle(look.ink))
            let measured = text.measure(in: CGSize(width: 240, height: 40))
            let r = max(CGFloat(explorer.radius[i]) * scale, 3.5)
            var box = CGRect(x: screen[i].x - measured.width / 2 - 6, y: screen[i].y + r + 3, width: measured.width + 12, height: measured.height + 4)
            box.origin.x = min(max(box.origin.x, bounds.minX), bounds.maxX - box.width)
            if box.maxY > bounds.maxY { box.origin.y = screen[i].y - r - 3 - box.height }
            guard !taken.contains(where: { $0.intersects(box.insetBy(dx: -2, dy: -1)) }) else { continue }
            taken.append(box)
            drawn += 1
            // A halo in the page colour keeps the words readable over links and other pages.
            let halo = context.resolve(Text(title).font(.system(size: 12, weight: bold ? .semibold : .medium)).foregroundStyle(look.page))
            for (dx, dy) in [(-1.5, 0), (1.5, 0), (0, -1.5), (0, 1.5), (-1.1, -1.1), (1.1, 1.1), (-1.1, 1.1), (1.1, -1.1)] {
                context.draw(halo, at: CGPoint(x: box.midX + dx, y: box.midY + dy))
            }
            context.draw(text, at: CGPoint(x: box.midX, y: box.midY))
        }
    }
}

/// The picture and its gestures.
struct GraphCanvas: View {
    var model: GraphMapModel
    var look: GraphLook
    var hidden: Set<Int>

    var body: some View {
        Canvas { context, size in
            _ = model.frame
            model.draw(&context, size: size, look: look, hidden: hidden)
        }
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { model.size = $0 }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { model.touchMoved(to: $0.location, from: $0.startLocation) }
                .onEnded { model.touchEnded(at: $0.location, velocity: $0.velocity) }
                .simultaneously(with: MagnifyGesture()
                    .onChanged { model.pinchChanged(scale: $0.magnification, at: $0.startLocation) }
                    .onEnded { _ in model.pinchEnded() })
        )
        .onDisappear { model.stop() }
    }
}
