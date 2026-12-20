import Foundation

/// Where every page of a graph sits on the map: all of them, not a sample. A force layout
/// with a Barnes-Hut tree (so 23,000 pages and 97,000 links take about a second), each kind
/// pulled toward its own region so kinds read as separate clouds, links pulling a page
/// toward the pages it cites. Same graph, same picture; the result is cached on disk by
/// `GraphMap.fingerprint`, so the work happens once per change of the wiki.
public enum GraphMap {
    /// Region of the 0...1 map (as fractions of its width and height) each kind is pulled to.
    /// Named kinds sit where the web graph puts them; others share an ellipse.
    private static let regions: [String: (x: Float, y: Float)] = [
        "Concept": (0.30, 0.34), "Concepts": (0.30, 0.34),
        "Synthesis": (0.72, 0.32),
        "Entity": (0.74, 0.74),
        "Source": (0.28, 0.74), "Passages": (0.28, 0.74),
        "Books": (0.5, 0.5),
    ]

    /// Bump when the layout changes, so saved layouts of the old one are not reused.
    private static let layoutVersion: UInt8 = 3

    /// `[x0, y0, x1, y1, ...]`, both in 0...1; the longer side of the picture spans it, the
    /// shorter is centred. Call it off the main actor.
    public static func layout(_ data: GraphData, iterations: Int = 150) -> [Float] {
        let n = data.nodes.count
        guard n > 0 else { return [] }
        guard n > 1 else { return [0.5, 0.5] }

        let links = data.edgePairs()
        let linkCount = links.count / 2
        let kindCount = data.kinds.count
        // One disc per kind, sized by its page count and placed where `regions` says, pushed
        // apart until the discs clear each other. Pages are held inside their own disc, so the
        // kinds read as separate clouds whatever the links do.
        var radius = [Float](repeating: 1, count: kindCount)
        var anchorX = [Float](repeating: 0, count: kindCount), anchorY = anchorX
        for kind in data.kinds {
            let angle = Float(kind.id) / Float(max(kindCount, 1)) * 2 * .pi
            let fraction = regions[kind.name] ?? (x: 0.5 + 0.28 * cos(angle), y: 0.5 + 0.28 * sin(angle))
            anchorX[kind.id] = (fraction.x - 0.5) * 1.5
            anchorY[kind.id] = fraction.y - 0.5
            radius[kind.id] = (Float(max(kind.count, 1)) * 1.7 / .pi).squareRoot()
        }
        var stretch: Float = 1
        for a in 0..<kindCount {
            for b in (a + 1)..<kindCount {
                let d = ((anchorX[a] - anchorX[b]) * (anchorX[a] - anchorX[b]) + (anchorY[a] - anchorY[b]) * (anchorY[a] - anchorY[b])).squareRoot()
                if d > 1e-4 { stretch = max(stretch, 1.3 * (radius[a] + radius[b]) / d) }
            }
        }
        for k in 0..<kindCount { anchorX[k] *= stretch; anchorY[k] *= stretch }

        let x = UnsafeMutablePointer<Float>.allocate(capacity: n)
        let y = UnsafeMutablePointer<Float>.allocate(capacity: n)
        let vx = UnsafeMutablePointer<Float>.allocate(capacity: n)
        let vy = UnsafeMutablePointer<Float>.allocate(capacity: n)
        let fx = UnsafeMutablePointer<Float>.allocate(capacity: n)
        let fy = UnsafeMutablePointer<Float>.allocate(capacity: n)
        defer { x.deallocate(); y.deallocate(); vx.deallocate(); vy.deallocate(); fx.deallocate(); fy.deallocate() }

        // Seed: around the kind's anchor, the better linked nearer its middle.
        var rng = SplitMix(seed: 7)
        let maxDegree = Float(max(data.nodes.map(\.degree).max() ?? 1, 1))
        for i in 0..<n {
            let kind = data.nodes[i].kind
            let angle = rng.unit() * 2 * .pi
            let bias = 1 - 0.7 * (Float(data.nodes[i].degree) / maxDegree).squareRoot()
            let r = rng.unit().squareRoot() * radius[kind] * (0.4 + 0.6 * bias)
            x[i] = anchorX[kind] + cos(angle) * r
            y[i] = anchorY[kind] + sin(angle) * r
            vx[i] = 0; vy[i] = 0
        }

        let degree = data.nodes.map { Float(max($0.degree, 1)) }
        let tree = BarnesHut(capacity: n)
        var alpha: Float = 0.6
        let alphaDecay = 1 - pow(0.02, 1 / Float(iterations))
        for _ in 0..<iterations {
            for i in 0..<n { fx[i] = 0; fy[i] = 0 }
            tree.build(x: x, y: y, count: n)
            tree.repel(x: x, y: y, fx: fx, fy: fy, count: n, strength: 0.03)
            var l = 0
            while l < linkCount {
                let a = Int(links[l * 2]), b = Int(links[l * 2 + 1])
                l += 1
                let dx = x[b] - x[a], dy = y[b] - y[a]
                let d = max((dx * dx + dy * dy).squareRoot(), 0.01)
                // Rest length grows with how many pages the two share, so hubs keep room.
                let rest: Float = 1.4 + 0.18 * (degree[a] * degree[b]).squareRoot().squareRoot()
                let k = 0.3 / min(degree[a], degree[b]).squareRoot()
                let pull = (d - rest) / d * k
                fx[a] += dx * pull; fy[a] += dy * pull
                fx[b] -= dx * pull; fy[b] -= dy * pull
            }
            for i in 0..<n {
                let kind = data.nodes[i].kind
                let ox = x[i] - anchorX[kind], oy = y[i] - anchorY[kind]
                let out = (ox * ox + oy * oy).squareRoot()
                // A mild pull to the middle of the disc, a hard one past its edge.
                let wall = max(out - radius[kind] * 0.8, 0) / max(out, 1e-3)
                // A page with no links has nothing holding it, and the others' push would carry it
                // to the edge of the disc: it is pulled in harder.
                let gravity: Float = data.nodes[i].degree == 0 ? 0.12 : 0.02
                fx[i] -= ox * gravity + ox * wall * 0.6
                fy[i] -= oy * gravity + oy * wall * 0.6
                vx[i] = (vx[i] + fx[i] * alpha) * 0.6
                vy[i] = (vy[i] + fy[i] * alpha) * 0.6
                // A page never jumps more than a few units in a step: a hub with a hundred
                // links would otherwise throw its leaves across the map.
                let speed = (vx[i] * vx[i] + vy[i] * vy[i]).squareRoot()
                if speed > 4 { vx[i] *= 4 / speed; vy[i] *= 4 / speed }
                x[i] += vx[i]; y[i] += vy[i]
            }
            alpha *= 1 - alphaDecay
        }

        // Fit: the 0.5% and 99.5% quantiles set the scale so a few strays cannot shrink the rest.
        func bounds(_ v: UnsafeMutablePointer<Float>) -> (Float, Float) {
            let sorted = (0..<n).map { v[$0] }.sorted()
            return n >= 200 ? (sorted[n / 200], sorted[n - 1 - n / 200]) : (sorted[0], sorted[n - 1])
        }
        let (minX, maxX) = bounds(x), (minY, maxY) = bounds(y)
        let span = max(maxX - minX, maxY - minY, 1e-6)
        let offsetX = (1 - (maxX - minX) / span) / 2, offsetY = (1 - (maxY - minY) / span) / 2
        var out = [Float](repeating: 0, count: n * 2)
        for i in 0..<n {
            out[i * 2] = (x[i] - minX) / span + offsetX
            out[i * 2 + 1] = (y[i] - minY) / span + offsetY
        }
        return out
    }

    /// A short name for this exact graph (its pages, kinds and links), for the layout cache.
    public static func fingerprint(_ data: GraphData) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        func mix(_ byte: UInt8) { hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211 }
        mix(layoutVersion)
        for node in data.nodes {
            for byte in node.id.utf8 { mix(byte) }
            mix(UInt8(truncatingIfNeeded: node.kind)); mix(UInt8(truncatingIfNeeded: node.degree))
        }
        for pair in data.edgePairs() { for shift in stride(from: 0, to: 32, by: 8) { mix(UInt8(truncatingIfNeeded: pair >> UInt32(shift))) } }
        return String(hash, radix: 16)
    }
}

/// Everything a renderer needs to draw a graph in one go: where each page sits, every link
/// as a pair of positions, the order to paint pages in (best linked last, so hubs lie on top)
/// and the order to label them in (best linked first).
public struct GraphMapScene: Sendable {
    /// `[x0, y0, x1, y1, ...]`.
    public let positions: [Float]
    /// `[a0, b0, a1, b1, ...]`, indexes of pages.
    public let edges: [UInt32]
    public let paintOrder: [UInt32]
    public let labelOrder: [Int32]
    /// Where most of the pages are (the middle 99%), for fitting the view.
    public let box: (minX: Float, maxX: Float, minY: Float, maxY: Float)

    public static let empty = GraphMapScene(GraphData(kinds: [], nodes: [], links: []), positions: [])

    public init(_ data: GraphData, positions: [Float]) {
        self.positions = positions
        edges = data.edgePairs()
        let byDegree = data.nodes.indices.sorted { data.nodes[$0].degree != data.nodes[$1].degree ? data.nodes[$0].degree > data.nodes[$1].degree : $0 < $1 }
        labelOrder = byDegree.map(Int32.init)
        paintOrder = byDegree.reversed().map(UInt32.init)
        let n = positions.count / 2
        if n == 0 { box = (0, 1, 0, 1); return }
        let xs = (0..<n).map { positions[$0 * 2] }.sorted(), ys = (0..<n).map { positions[$0 * 2 + 1] }.sorted()
        let cut = n / 200
        box = (xs[cut], xs[n - 1 - cut], ys[cut], ys[n - 1 - cut])
    }

    public var count: Int { positions.count / 2 }
}

/// Saved layouts: one file per graph, in a folder the system may empty at any time.
public struct GraphMapCache: Sendable {
    public var folder: URL
    public init(folder: URL) { self.folder = folder }

    private func file(_ name: String, _ fingerprint: String) -> URL { folder.appendingPathComponent("map-\(name)-\(fingerprint).f32") }

    public func load(_ name: String, fingerprint: String, count: Int) -> [Float]? {
        guard let data = try? Data(contentsOf: file(name, fingerprint)), data.count == count * 2 * 4 else { return nil }
        return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    /// Saves `positions` and removes this graph's older layouts.
    public func save(_ positions: [Float], _ name: String, fingerprint: String) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let keep = file(name, fingerprint)
        for old in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where old.lastPathComponent.hasPrefix("map-\(name)-") && old != keep { try? FileManager.default.removeItem(at: old) }
        try? positions.withUnsafeBytes { try Data($0).write(to: keep, options: .atomic) }
    }
}

private struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func unit() -> Float {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Float((z ^ (z >> 31)) >> 40) / Float(1 << 24)
    }
}

/// A quadtree over the points, rebuilt every step, that sums the push of far groups of
/// points as one (theta 0.9) so the push on each point costs about log n.
private final class BarnesHut {
    private let cx, cy, mass, half: UnsafeMutablePointer<Float>
    private let middleX, middleY: UnsafeMutablePointer<Float>
    private let child: UnsafeMutablePointer<Int32>   // 4 per cell, -1 none
    private let leaf: UnsafeMutablePointer<Int32>    // point index in a leaf, -1 for an inner cell
    private var used = 0
    private let cells: Int
    private let stack = UnsafeMutablePointer<Int32>.allocate(capacity: 512)

    init(capacity: Int) {
        cells = capacity * 4 + 16
        cx = .allocate(capacity: cells); cy = .allocate(capacity: cells); mass = .allocate(capacity: cells)
        half = .allocate(capacity: cells); middleX = .allocate(capacity: cells); middleY = .allocate(capacity: cells)
        child = .allocate(capacity: cells * 4); leaf = .allocate(capacity: cells)
    }

    deinit {
        cx.deallocate(); cy.deallocate(); mass.deallocate(); half.deallocate(); middleX.deallocate(); middleY.deallocate()
        child.deallocate(); leaf.deallocate(); stack.deallocate()
    }

    private func newCell(x: Float, y: Float, half h: Float) -> Int32 {
        let c = used
        used += 1
        middleX[c] = x; middleY[c] = y; half[c] = h
        cx[c] = 0; cy[c] = 0; mass[c] = 0; leaf[c] = -1
        for q in 0..<4 { child[c * 4 + q] = -1 }
        return Int32(c)
    }

    func build(x: UnsafeMutablePointer<Float>, y: UnsafeMutablePointer<Float>, count: Int) {
        used = 0
        var lowX = Float.infinity, highX = -Float.infinity, lowY = Float.infinity, highY = -Float.infinity
        for i in 0..<count {
            lowX = min(lowX, x[i]); highX = max(highX, x[i]); lowY = min(lowY, y[i]); highY = max(highY, y[i])
        }
        let size = max(highX - lowX, highY - lowY, 1e-3) / 2 + 1e-3
        _ = newCell(x: (lowX + highX) / 2, y: (lowY + highY) / 2, half: size)
        for i in 0..<count { insert(i, x: x, y: y) }
    }

    private func insert(_ point: Int, x: UnsafeMutablePointer<Float>, y: UnsafeMutablePointer<Float>) {
        var c = 0
        var depth = 0
        while true {
            // Every cell on the way holds the running centre of mass.
            let m = mass[c]
            cx[c] = (cx[c] * m + x[point]) / (m + 1)
            cy[c] = (cy[c] * m + y[point]) / (m + 1)
            mass[c] = m + 1
            if m == 0 && leaf[c] == -1 && child[c * 4] == -1 && child[c * 4 + 1] == -1 && child[c * 4 + 2] == -1 && child[c * 4 + 3] == -1 {
                leaf[c] = Int32(point)
                return
            }
            depth += 1
            if leaf[c] >= 0 {
                // A leaf receiving a second point: push the first one down.
                let other = Int(leaf[c])
                if depth > 40 || (x[other] == x[point] && y[other] == y[point]) { return }   // coincident: counted in the mass
                leaf[c] = -1
                let q = quadrant(c, x[other], y[other])
                let k = openChild(c, q)
                leaf[Int(k)] = Int32(other)
                cx[Int(k)] = x[other]; cy[Int(k)] = y[other]; mass[Int(k)] = 1
            }
            let q = quadrant(c, x[point], y[point])
            let existing = child[c * 4 + q]
            if existing >= 0 { c = Int(existing) } else {
                let k = openChild(c, q)
                leaf[Int(k)] = Int32(point)
                cx[Int(k)] = x[point]; cy[Int(k)] = y[point]; mass[Int(k)] = 1
                return
            }
        }
    }

    @inline(__always) private func quadrant(_ c: Int, _ px: Float, _ py: Float) -> Int {
        (px >= middleX[c] ? 1 : 0) + (py >= middleY[c] ? 2 : 0)
    }

    private func openChild(_ c: Int, _ q: Int) -> Int32 {
        if child[c * 4 + q] >= 0 { return child[c * 4 + q] }
        let h = half[c] / 2
        let k = newCell(x: middleX[c] + (q & 1 == 1 ? h : -h), y: middleY[c] + (q & 2 == 2 ? h : -h), half: h)
        child[c * 4 + q] = k
        return k
    }

    func repel(x: UnsafeMutablePointer<Float>, y: UnsafeMutablePointer<Float>, fx: UnsafeMutablePointer<Float>, fy: UnsafeMutablePointer<Float>,
               count: Int, strength: Float) {
        for i in 0..<count {
            stack[0] = 0
            var top = 1
            let px = x[i], py = y[i]
            var ax: Float = 0, ay: Float = 0
            while top > 0 {
                top -= 1
                let c = Int(stack[top])
                let dx = px - cx[c], dy = py - cy[c]
                var d2 = dx * dx + dy * dy
                if leaf[c] >= 0 || (half[c] * 2) * (half[c] * 2) < 0.81 * d2 {
                    if leaf[c] == Int32(i) { continue }
                    if d2 < 0.25 { d2 = 0.25 }
                    // Push falls off as 1/d, like the usual many-body charge.
                    let f = strength * mass[c] / d2
                    ax += dx * f; ay += dy * f
                } else {
                    for q in 0..<4 where child[c * 4 + q] >= 0 {
                        stack[top] = child[c * 4 + q]
                        top += 1
                    }
                }
            }
            fx[i] += ax; fy[i] += ay
        }
    }
}
