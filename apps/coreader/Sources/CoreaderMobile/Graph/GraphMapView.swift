import CoreaderKit
import CoreaderUI
import MetalKit
import SwiftUI
import UIKit

/// What the map shows besides the scene: which kinds, which page is selected, which pages are
/// lit (its neighbours, or search matches) and whether the rest fades back.
struct GraphMapState: Equatable {
    var kindMask: UInt32 = 0
    var selected: Int?
    var lit: [Int] = []
    var dimOthers = false
    var look = GraphLook()
}

/// The screen's handle on the map: it asks the map to move (fit, centre on a page, zoom) and is
/// told when a page was tapped. The map keeps its own zoom and pan, so a drag never goes through
/// SwiftUI.
@MainActor
final class GraphMapController {
    fileprivate weak var view: GraphMapUIView?
    var onSelect: (Int?) -> Void = { _ in }
    var onFocus: (Int) -> Void = { _ in }

    func fit(animated: Bool = true) { view?.fit(animated: animated) }
    func center(on node: Int, zoomAtLeast factor: Double = 6) { view?.center(on: node, zoomAtLeast: factor) }
    func show(_ nodes: [Int]) { view?.show(nodes) }
    func zoom(by factor: Double) { view?.zoom(by: factor) }
    /// Zoom relative to fit-to-screen, for the readout.
    var zoomPercent: Int { view.map { Int(($0.viewport.scale / $0.fitScale * 100).rounded()) } ?? 100 }
    var frameLog: GraphFrameLog? { view?.renderer?.frameLog }
    /// For the benchmark: set the viewport directly, as a drag would.
    func drive(_ make: (GraphViewport, Double) -> GraphViewport) { view?.drive(make) }
    var viewport: GraphViewport? { view?.viewport }
    var fitScale: Double { view?.fitScale ?? 1 }
}

struct GraphMapSurface: UIViewRepresentable {
    let data: GraphData
    let scene: GraphMapScene
    /// Changes when `scene` is replaced by another graph.
    let generation: Int
    let state: GraphMapState
    let controller: GraphMapController

    func makeUIView(context: Context) -> GraphMapUIView {
        let view = GraphMapUIView()
        controller.view = view
        view.controller = controller
        return view
    }

    func updateUIView(_ view: GraphMapUIView, context: Context) {
        controller.view = view
        view.controller = controller
        view.apply(data: data, scene: scene, generation: generation, state: state)
    }
}

/// An `MTKView` with the page labels over it, the gestures and the motion (inertia, glides).
final class GraphMapUIView: UIView, UIGestureRecognizerDelegate {
    weak var controller: GraphMapController?
    private(set) var renderer: GraphRenderer?
    private let metal = MTKView()
    private let labelHost = UIView()

    private var data = GraphData(kinds: [], nodes: [], links: [])
    private var scene = GraphMapScene.empty
    private var generation = -1
    private var state = GraphMapState()
    private(set) var viewport = GraphViewport(scale: 1, u: 0, v: 0, transposed: false)
    private(set) var fitScale = 1.0
    private var fitted = GraphViewport(scale: 1, u: 0, v: 0, transposed: false)
    private var isAtFit = true
    private var lastSize = CGSize.zero
    private var litEdges: [UInt32] = []
    /// Dots grow on a small graph, where there is room: 1 for a wiki-sized one.
    private var sizeScale: Float = 1
    private var flagged: [Int] = []

    private var link: CADisplayLink?
    private var glide: (from: GraphViewport, to: GraphViewport, start: CFTimeInterval, duration: CFTimeInterval)?
    private var velocity = CGPoint.zero
    private var labelViews: [Int: UILabel] = [:]
    private var labelPool: [UILabel] = []
    private var widthCache: [Int: CGFloat] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        metal.device = MTLCreateSystemDefaultDevice()
        metal.colorPixelFormat = .bgra8Unorm
        metal.framebufferOnly = true
        // Draw on demand: an idle map costs nothing.
        metal.isPaused = true
        metal.enableSetNeedsDisplay = true
        metal.autoResizeDrawable = true
        metal.contentScaleFactor = UIScreen.main.scale
        renderer = GraphRenderer(view: metal)
        addSubview(metal)
        labelHost.isUserInteractionEnabled = false
        addSubview(labelHost)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
        pan.maximumNumberOfTouches = 1
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
        double.numberOfTapsRequired = 2
        let single = UITapGestureRecognizer(target: self, action: #selector(tapped))
        for recognizer in [pan, pinch, double, single] { recognizer.delegate = self; addGestureRecognizer(recognizer) }

        isAccessibilityElement = false
        accessibilityIgnoresInvertColors = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        metal.frame = bounds
        labelHost.frame = bounds
        guard bounds.size != lastSize, bounds.width > 1, bounds.height > 1 else { return }
        lastSize = bounds.size
        refit()
        if isAtFit { viewport = fitted }
        redraw()
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        g is UIPinchGestureRecognizer || other is UIPinchGestureRecognizer
    }

    // MARK: Data

    func apply(data newData: GraphData, scene newScene: GraphMapScene, generation newGeneration: Int, state newState: GraphMapState) {
        if newGeneration != generation {
            generation = newGeneration
            data = newData
            scene = newScene
            labelViews.values.forEach(recycle); labelViews = [:]; widthCache = [:]
            flagged = []; litEdges = []
            let kinds = newData.nodes.map { UInt8(truncatingIfNeeded: $0.kind) }
            sizeScale = min(max(pow(10_000 / Float(max(newData.nodes.count, 1)), 0.3), 1), 4)
            let sizes = newData.nodes.map { GraphStyle.radius(degree: $0.degree) * sizeScale }
            renderer?.onFirstFrame = { GraphBench.firstFrameAt = CACurrentMediaTime() }
            renderer?.load(newScene, kinds: kinds, sizes: sizes)
            refit()
            viewport = fitted
            isAtFit = true
            glide = nil
            state = GraphMapState()
        }
        guard newState != state || generation != lastAppliedGeneration else { return }
        lastAppliedGeneration = generation
        let selectionChanged = newState.selected != state.selected || newState.lit != state.lit
        state = newState
        renderer?.kindMask = state.kindMask
        renderer?.dimOthers = state.dimOthers
        renderer?.look = state.look
        if selectionChanged { applyFlags() }
        restyleLabels()
        redraw()
    }
    private var lastAppliedGeneration = -1

    private func applyFlags() {
        var set: [(Int, UInt8)] = state.lit.map { ($0, 2) }
        if let selected = state.selected { set.append((selected, 3)) }
        renderer?.setFlags(clear: flagged, set: set)
        flagged = set.map(\.0)
        // The selected page's links go over the faded rest.
        var pairs: [UInt32] = []
        if let selected = state.selected, data.nodes.indices.contains(selected) {
            for other in data.neighbours(of: selected) { pairs.append(UInt32(selected)); pairs.append(UInt32(other)) }
        }
        litEdges = pairs
        renderer?.setLitEdges(pairs)
    }

    private func refit() {
        guard bounds.width > 1, scene.count > 0 else { return }
        fitted = GraphViewport.fitted(scene.box, in: bounds.size)
        fitScale = fitted.scale
        renderer?.fitScale = fitScale
    }

    // MARK: Drawing

    private func redraw() {
        renderer?.viewport = viewport
        metal.setNeedsDisplay()
        updateLabels()
    }

    func fit(animated: Bool) { move(to: fitted, animated: animated); isAtFit = true }

    func center(on node: Int, zoomAtLeast factor: Double) {
        guard scene.positions.indices.contains(node * 2 + 1) else { return }
        var target = viewport.centered(x: Double(scene.positions[node * 2]), y: Double(scene.positions[node * 2 + 1]))
        target.scale = min(max(viewport.scale, fitScale * factor), fitScale * GraphViewport.zoomRange.upperBound)
        move(to: target, animated: true)
    }

    func show(_ nodes: [Int]) {
        let points = nodes.filter { scene.positions.indices.contains($0 * 2 + 1) }.map { (x: Double(scene.positions[$0 * 2]), y: Double(scene.positions[$0 * 2 + 1])) }
        move(to: GraphViewport.around(points, like: viewport, in: bounds.size, fitScale: fitScale), animated: true)
    }

    func zoom(by factor: Double) {
        move(to: viewport.zoomed(to: viewport.scale * factor, anchor: CGPoint(x: bounds.midX, y: bounds.midY), in: bounds.size, fitScale: fitScale), animated: true)
    }

    func drive(_ make: (GraphViewport, Double) -> GraphViewport) {
        viewport = make(viewport, fitScale)
        isAtFit = false
        redraw()
    }

    private func move(to target: GraphViewport, animated: Bool) {
        isAtFit = false
        velocity = .zero
        if animated && !UIAccessibility.isReduceMotionEnabled {
            glide = (viewport, target, CACurrentMediaTime(), 0.45)
            startLink()
        } else {
            glide = nil
            viewport = target
            redraw()
        }
    }

    private func startLink() {
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func step(_ link: CADisplayLink) {
        var moving = false
        if let glide {
            let t = min((link.timestamp - glide.start) / glide.duration, 1)
            let e = 1 - pow(1 - t, 3)
            var next = glide.to
            next.scale = glide.from.scale * pow(glide.to.scale / glide.from.scale, e)
            next.u = glide.from.u + (glide.to.u - glide.from.u) * e
            next.v = glide.from.v + (glide.to.v - glide.from.v) * e
            viewport = next
            if t >= 1 { self.glide = nil } else { moving = true }
        } else if abs(velocity.x) > 8 || abs(velocity.y) > 8 {
            let dt = link.targetTimestamp - link.timestamp
            viewport.u -= Double(velocity.x * dt) / viewport.scale
            viewport.v -= Double(velocity.y * dt) / viewport.scale
            velocity = CGPoint(x: velocity.x * exp(-dt / 0.35), y: velocity.y * exp(-dt / 0.35))
            moving = true
        }
        redraw()
        if !moving { link.invalidate(); self.link = nil }
    }

    // MARK: Gestures

    @objc private func panned(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began:
            glide = nil; velocity = .zero; isAtFit = false
        case .changed:
            let t = g.translation(in: self)
            g.setTranslation(.zero, in: self)
            viewport.u -= Double(t.x) / viewport.scale
            viewport.v -= Double(t.y) / viewport.scale
            redraw()
        case .ended:
            velocity = g.velocity(in: self)
            if !UIAccessibility.isReduceMotionEnabled { startLink() } else { velocity = .zero }
        default: break
        }
    }

    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        switch g.state {
        case .began: glide = nil; velocity = .zero; isAtFit = false
        case .changed:
            viewport = viewport.zoomed(to: viewport.scale * Double(g.scale), anchor: g.location(in: self), in: bounds.size, fitScale: fitScale)
            g.scale = 1
            redraw()
        default: break
        }
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        controller?.onSelect(node(near: g.location(in: self)))
    }

    @objc private func doubleTapped(_ g: UITapGestureRecognizer) {
        if let hit = node(near: g.location(in: self)) {
            controller?.onSelect(hit)
            controller?.onFocus(hit)
        }
    }

    /// The nearest shown page within a fingertip (at least 22 points). Among pages about as
    /// close, the better linked wins: it is the one that was drawn on top.
    private func node(near point: CGPoint) -> Int? {
        var best: (node: Int, score: CGFloat)?
        let size = bounds.size
        let boost = CGFloat(min(max(pow(viewport.scale / fitScale, 0.42), 0.8), 3.6))
        for node in 0..<scene.count {
            let kind = data.nodes[node].kind
            guard state.kindMask & (1 << UInt32(kind)) != 0 else { continue }
            let p = viewport.point(x: Double(scene.positions[node * 2]), y: Double(scene.positions[node * 2 + 1]), in: size)
            let dx = p.x - point.x, dy = p.y - point.y
            guard abs(dx) < 40, abs(dy) < 40 else { continue }
            let radius = CGFloat(GraphStyle.radius(degree: data.nodes[node].degree) * sizeScale) * boost
            let reach = max(22, radius + 8)
            let distance = (dx * dx + dy * dy).squareRoot()
            guard distance <= reach else { continue }
            let score = distance - radius * 0.6
            if score < (best?.score ?? .infinity) { best = (node, score) }
        }
        return best?.node
    }

    // MARK: Labels

    private var regularFont: UIFont { UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: 11, weight: .medium)) }
    private var boldFont: UIFont { UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: 11, weight: .bold)) }

    private func recycle(_ label: UILabel) { label.isHidden = true; labelPool.append(label) }

    private func color(_ c: SIMD4<Float>, alpha: CGFloat? = nil) -> UIColor {
        UIColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: alpha ?? CGFloat(c.w))
    }

    /// A label view for `node`, styled for the current colours.
    private func makeLabel(for node: Int, width: CGFloat, important: Bool) -> UILabel {
        let label = labelPool.popLast() ?? {
            let made = UILabel()
            made.textAlignment = .center
            made.layer.cornerRadius = 4
            made.layer.masksToBounds = true
            made.isUserInteractionEnabled = false
            labelHost.addSubview(made)
            return made
        }()
        let title = data.nodes[node].title
        label.text = title.count > 36 ? String(title.prefix(35)) + "…" : title
        label.bounds = CGRect(x: 0, y: 0, width: width, height: ceil(regularFont.lineHeight) + 2)
        style(label, important: important)
        return label
    }

    private func style(_ label: UILabel, important: Bool) {
        label.font = important ? boldFont : regularFont
        label.textColor = color(state.look.ink)
        label.backgroundColor = color(state.look.page, alpha: 0.82)
        label.layer.borderWidth = important ? 1.5 : 0
        label.layer.borderColor = color(state.look.accent).cgColor
    }

    private func labelWidth(of node: Int) -> CGFloat {
        if let known = widthCache[node] { return known }
        let title = data.nodes[node].title
        let text = (title.count > 36 ? String(title.prefix(35)) + "…" : title) as NSString
        let width = ceil(text.size(withAttributes: [.font: boldFont]).width) + 10
        widthCache[node] = width
        return width
    }

    /// Titles for the best-linked pages in view, as many as the zoom and the screen can hold
    /// without two overlapping: the selection first, then what it links to, then by degree.
    private func updateLabels() {
        guard scene.count > 0, bounds.width > 1 else { return }
        let size = bounds.size
        let zoom = viewport.scale / fitScale
        let areaFactor = min(max(Double(size.width * size.height) / (390 * 700), 1), 3)
        let (minDegree, budget): (Int, Int) = zoom < 2 ? (30, 20) : zoom < 5 ? (14, 40) : zoom < 12 ? (6, 80) : (2, 140)
        let limit = Int(Double(budget) * areaFactor)

        var wanted: [Int] = []
        var seen = Set<Int>()
        func want(_ node: Int) { if seen.insert(node).inserted { wanted.append(node) } }
        if let selected = state.selected { want(selected) }
        for node in state.lit.prefix(24) { want(node) }
        let mustHave = wanted.count
        for entry in scene.labelOrder {
            let node = Int(entry)
            if data.nodes[node].degree < minDegree { break }
            if state.kindMask & (1 << UInt32(data.nodes[node].kind)) == 0 { continue }
            if wanted.count >= limit + mustHave { break }
            want(node)
        }

        var taken: [CGRect] = []
        var keep = Set<Int>()
        let screen = bounds.insetBy(dx: 4, dy: 4)
        let boost = CGFloat(min(max(pow(viewport.scale / fitScale, 0.42), 0.8), 3.6))
        for node in wanted {
            let p = viewport.point(x: Double(scene.positions[node * 2]), y: Double(scene.positions[node * 2 + 1]), in: size)
            guard screen.contains(p) else { continue }
            let width = labelWidth(of: node), height = ceil(regularFont.lineHeight) + 2
            let radius = CGFloat(GraphStyle.radius(degree: data.nodes[node].degree) * sizeScale) * boost
            let frame = CGRect(x: p.x - width / 2, y: p.y + radius + 2, width: width, height: height)
            let important = node == state.selected
            if !important && taken.contains(where: { $0.intersects(frame.insetBy(dx: -2, dy: -1)) }) { continue }
            taken.append(frame)
            keep.insert(node)
            let label = labelViews[node] ?? makeLabel(for: node, width: width, important: important)
            labelViews[node] = label
            label.isHidden = false
            label.center = CGPoint(x: frame.midX, y: frame.midY)
        }
        for (node, label) in labelViews where !keep.contains(node) { labelViews[node] = nil; recycle(label) }
    }

    /// New colours or a new selection: every label on screen is restyled.
    private func restyleLabels() {
        for (node, label) in labelViews { style(label, important: node == state.selected) }
    }
}
