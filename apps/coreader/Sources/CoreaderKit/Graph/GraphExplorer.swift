import Foundation

/// The part of a graph on screen, and the live physics that arranges it. A wiki is tens of
/// thousands of pages; a phone shows a neighbourhood of it (a few dozen to a few hundred),
/// grown on request, the way the web graph reads once you have zoomed in: hubs with their
/// spokes, not the whole cloud.
///
/// Positions are in points at zoom 1. `tick()` is a small d3-force: links as springs, every
/// pair pushing apart (and never overlapping), each kind drawn gently toward its own spot, and
/// a node being dragged pinned to the finger. Nodes already on screen keep their place when
/// the set changes, so showing more grows the picture instead of reshuffling it.
public final class GraphExplorer {
    public let data: GraphData
    /// Indexes into `data` of what is on screen.
    public private(set) var members: [Int] = []
    public private(set) var x: [Float] = []
    public private(set) var y: [Float] = []
    /// Radius in points at zoom 1, by how linked the page is.
    public private(set) var radius: [Float] = []
    /// Links among the members, as positions in `members`.
    public private(set) var links: [(a: Int32, b: Int32)] = []
    /// Positions in `members`, least linked first, so hubs are painted over the rest.
    public private(set) var paintOrder: [Int32] = []
    /// Kinds that may be shown.
    public private(set) var kinds: Set<Int>
    public private(set) var alpha: Float = 0

    private var vx: [Float] = [], vy: [Float] = []
    private var localDegree: [Float] = []
    private var slot: [Int: Int] = [:]
    private var alphaTarget: Float = 0
    private var pinned: (index: Int, x: Float, y: Float)?
    private let kindCentre: [(x: Float, y: Float)]

    /// Most pages the physics will move at once.
    public static let limit = 800

    /// `aspect` is the screen's height over its width: a tall phone spreads the kinds up and down.
    public init(_ data: GraphData, aspect: Float = 1) {
        self.data = data
        kinds = Set(data.kinds.map(\.id))
        let count = max(data.kinds.count, 1)
        kindCentre = (0..<count).map { k in
            let angle = Float(k) / Float(count) * 2 * .pi - .pi / 2
            let tall = min(max(aspect, 0.7), 1.7)
            return (x: cos(angle) * 120 / tall.squareRoot(), y: sin(angle) * 120 * tall.squareRoot())
        }
    }

    public var isSettled: Bool { alpha < 0.002 && alphaTarget == 0 }
    public func index(of node: Int) -> Int? { slot[node] }
    public func contains(_ node: Int) -> Bool { slot[node] != nil }

    public static func radius(degree: Int) -> Float { 6 + 14 * min(1, (Float(degree) / 40).squareRoot()) }

    // MARK: What is shown

    /// Carries what `old` shows over to a newer copy of the same graph (matched by id), keeping
    /// positions, so a refresh of the wiki does not throw the picture away.
    public func adopt(_ old: GraphExplorer) {
        var carried: [Int: (Float, Float, Float, Float)] = [:]
        var list: [Int] = []
        for (i, node) in old.members.enumerated() {
            guard let now = data.index(of: old.data.nodes[node].id), allowed(now) else { continue }
            carried[now] = (old.x[i], old.y[i], old.vx[i], old.vy[i]); list.append(now)
        }
        guard !list.isEmpty else { showHubs(); return }
        members = list
        x = list.map { carried[$0]!.0 }; y = list.map { carried[$0]!.1 }
        vx = list.map { carried[$0]!.2 }; vy = list.map { carried[$0]!.3 }
        replace(with: list, fresh: false)
        alpha = 0
    }

    /// The best-linked pages and the pages that tie them together.
    public func showHubs(count: Int = 56) {
        let seeds = ranked { _ in true }.prefix(6)
        replace(with: grown(from: Array(seeds), to: count), fresh: true)
    }

    /// The pages touched most recently (the wiki lists them newest first), with their surroundings.
    public func showRecent(count: Int = 56) {
        let seeds = data.nodes.indices.lazy.filter { self.allowed($0) && self.data.nodes[$0].degree >= 3 }.prefix(6)
        replace(with: grown(from: Array(seeds), to: count), fresh: true)
    }

    /// A page and what it links to, filled out to `count`.
    public func showAround(_ node: Int, count: Int = 48) {
        guard data.nodes.indices.contains(node) else { return }
        let near = data.neighbours(of: node).filter(allowed).sorted { data.nodes[$0].degree > data.nodes[$1].degree }
        replace(with: grown(from: [node] + near.prefix(count / 2), to: count), fresh: true, keeping: [node])
    }

    /// A random well-linked page and its surroundings.
    public func surprise(count: Int = 48) {
        var pool = data.nodes.indices.filter { allowed($0) && data.nodes[$0].degree >= 8 && !contains($0) }
        if pool.isEmpty { pool = data.nodes.indices.filter { allowed($0) && data.nodes[$0].degree >= 1 } }
        guard let pick = pool.randomElement() else { return }
        showAround(pick, count: count)
    }

    /// More of what is around the current set, best tied in first.
    public func grow(by extra: Int = 60) {
        let target = min(members.count + extra, Self.limit)
        replace(with: grown(from: members, to: target), fresh: false)
    }

    /// The pages `node` links to that are not shown yet (the best linked first).
    @discardableResult
    public func expand(_ node: Int, by extra: Int = 24) -> Int {
        let capacity = Self.limit - members.count
        guard capacity > 0 else { return 0 }
        let new = data.neighbours(of: node).filter { allowed($0) && !contains($0) }
            .sorted { data.nodes[$0].degree > data.nodes[$1].degree }.prefix(min(extra, capacity))
        guard !new.isEmpty else { return 0 }
        replace(with: members + new, fresh: false)
        return new.count
    }

    /// Makes sure `node` is shown (with a few of its neighbours when it was not).
    public func reveal(_ node: Int) {
        guard data.nodes.indices.contains(node) else { return }
        if !kinds.contains(data.nodes[node].kind) { kinds.insert(data.nodes[node].kind) }
        guard !contains(node) else { return }
        let near = data.neighbours(of: node).filter(allowed).sorted { data.nodes[$0].degree > data.nodes[$1].degree }
        // At the limit, the least linked page on screen makes room for this one.
        var kept = members
        if kept.count >= Self.limit, let least = kept.indices.min(by: { data.nodes[kept[$0]].degree < data.nodes[kept[$1]].degree }) {
            kept.remove(at: least)
        }
        let room = max(0, Self.limit - kept.count - 1)
        replace(with: kept + [node] + near.filter { !contains($0) }.prefix(min(8, room)), fresh: false)
    }

    /// Shows or hides a kind; what is on screen of the others stays.
    public func setKinds(_ next: Set<Int>) {
        guard !next.isEmpty, next != kinds else { return }
        let added = !next.subtracting(kinds).isEmpty
        kinds = next
        let kept = members.filter(allowed)
        replace(with: added ? grown(from: kept, to: kept.count + max(8, kept.count / 3)) : kept, fresh: false)
    }

    private func allowed(_ node: Int) -> Bool { kinds.contains(data.nodes[node].kind) }

    private func ranked(_ keep: (Int) -> Bool) -> [Int] {
        data.nodes.indices.filter { allowed($0) && keep($0) }
            .sorted { data.nodes[$0].degree != data.nodes[$1].degree ? data.nodes[$0].degree > data.nodes[$1].degree : $0 < $1 }
    }

    /// `seeds` plus the pages most tied to them, in rounds, until there are `count`: a page
    /// linked to several of the set comes before one linked to a single hub.
    private func grown(from seeds: [Int], to count: Int) -> [Int] {
        var order: [Int] = [], set = Set<Int>()
        for seed in seeds where allowed(seed) && set.insert(seed).inserted { order.append(seed) }
        let goal = min(count, Self.limit)
        while order.count < goal {
            var ties: [Int: Int] = [:]
            for node in order { for other in data.neighbours(of: node) where !set.contains(other) && allowed(other) { ties[other, default: 0] += 1 } }
            if ties.isEmpty {
                // Nothing links on from here: start another cluster at the best page left.
                guard let next = ranked({ !set.contains($0) }).first else { break }
                order.append(next); set.insert(next)
                continue
            }
            let best = ties.sorted { l, r in
                if l.value != r.value { return l.value > r.value }
                let dl = data.nodes[l.key].degree, dr = data.nodes[r.key].degree
                return dl != dr ? dl > dr : l.key < r.key
            }.prefix(max(6, (goal - order.count) / 2)).prefix(goal - order.count)
            for (node, _) in best { order.append(node); set.insert(node) }
        }
        return order
    }

    private func jitter(_ node: Int, _ salt: Int) -> Float {
        var h = UInt64(truncatingIfNeeded: node) &* 0x9E37_79B9_7F4A_7C15 &+ UInt64(salt) &* 0xBF58_476D_1CE4_E5B9
        h ^= h >> 31; h = h &* 0x94D0_49BB_1331_11EB; h ^= h >> 29
        return Float(h >> 40) / Float(1 << 24)
    }

    /// Makes `nodes` the set on screen. Pages that stay keep their position; a new page starts
    /// beside a neighbour that is already there, else near its kind's spot.
    private func replace(with nodes: [Int], fresh: Bool, keeping: [Int] = []) {
        var old: [Int: (Float, Float, Float, Float)] = [:]
        if !fresh { for (i, node) in members.enumerated() { old[node] = (x[i], y[i], vx[i], vy[i]) } }
        var unique = Set<Int>()
        let list = nodes.filter { data.nodes.indices.contains($0) && unique.insert($0).inserted }
        members = list
        slot = Dictionary(uniqueKeysWithValues: list.enumerated().map { ($1, $0) })
        x = []; y = []; vx = []; vy = []
        x.reserveCapacity(list.count); y.reserveCapacity(list.count)
        for node in list {
            if let was = old[node] { x.append(was.0); y.append(was.1); vx.append(was.2); vy.append(was.3); continue }
            let anchor = data.neighbours(of: node).first { old[$0] != nil }
            if let anchor, let at = old[anchor] {
                let angle = jitter(node, 1) * 2 * .pi
                x.append(at.0 + cos(angle) * 40); y.append(at.1 + sin(angle) * 40)
            } else {
                let kind = data.nodes[node].kind
                let centre = kindCentre[min(kind, kindCentre.count - 1)]
                let angle = jitter(node, 2) * 2 * .pi, spread = 40 + 120 * jitter(node, 3)
                x.append(centre.x + cos(angle) * spread); y.append(centre.y + sin(angle) * spread)
            }
            vx.append(0); vy.append(0)
        }
        radius = list.map { Self.radius(degree: data.nodes[$0].degree) }
        paintOrder = list.indices.sorted { data.nodes[list[$0]].degree != data.nodes[list[$1]].degree ? data.nodes[list[$0]].degree < data.nodes[list[$1]].degree : $0 < $1 }.map(Int32.init)
        var pairs: [(a: Int32, b: Int32)] = []
        var degree = [Float](repeating: 0, count: list.count)
        for (i, node) in list.enumerated() {
            for other in data.neighbours(of: node) {
                guard let j = slot[other], j > i else { continue }
                pairs.append((Int32(i), Int32(j))); degree[i] += 1; degree[j] += 1
            }
        }
        links = pairs
        localDegree = degree
        pinned = nil
        // Settle most of the way at once, so the picture opens already readable, then finish live.
        let warm = fresh ? min(160, max(40, 60_000 / max(1, list.count * list.count / 8))) : 20
        alpha = fresh ? 1 : 0.6
        alphaTarget = 0
        for _ in 0..<warm { step() }
        alpha = max(alpha, fresh ? 0.35 : 0.5)
    }

    // MARK: Physics

    /// One step of the simulation; call about once a frame while not `isSettled`.
    public func tick() { step() }

    private func step() {
        let n = members.count
        guard n > 0 else { return }
        alpha += (alphaTarget - alpha) * 0.026
        if alpha < 0.0005 && alphaTarget == 0 { alpha = 0; return }
        let a = alpha
        x.withUnsafeMutableBufferPointer { x in
        y.withUnsafeMutableBufferPointer { y in
        vx.withUnsafeMutableBufferPointer { vx in
        vy.withUnsafeMutableBufferPointer { vy in
        radius.withUnsafeBufferPointer { radius in
            // Every pair pushes apart (about 1/distance, out to 420 points) and may not overlap.
            let reach: Float = 420 * 420
            for i in 0..<n {
                let xi = x[i], yi = y[i], ri = radius[i]
                var fx: Float = 0, fy: Float = 0
                for j in (i + 1)..<n {
                    var dx = x[j] - xi, dy = y[j] - yi
                    var d2 = dx * dx + dy * dy
                    if d2 > reach { continue }
                    if d2 < 0.01 { dx = Float(i % 7) - 3; dy = Float(j % 5) - 2; d2 = dx * dx + dy * dy + 0.5 }
                    let push = 240 * a / d2
                    fx -= dx * push; fy -= dy * push
                    vx[j] += dx * push; vy[j] += dy * push
                    let touch = ri + radius[j] + 6
                    if d2 < touch * touch {
                        // Overlap is pushed out whatever the heat, so a settled map never has pages on top of each other.
                        let d = d2.squareRoot(), move = (touch - d) / d * 0.35
                        fx -= dx * move; fy -= dy * move
                        vx[j] += dx * move; vy[j] += dy * move
                    }
                }
                vx[i] += fx; vy[i] += fy
            }
            for link in links {
                let i = Int(link.a), j = Int(link.b)
                var dx = x[j] + vx[j] - x[i] - vx[i], dy = y[j] + vy[j] - y[i] - vy[i]
                var d = (dx * dx + dy * dy).squareRoot()
                if d < 0.01 { dx = 1; dy = 0; d = 1 }
                let rest = 64 + radius[i] + radius[j]
                let k = (d - rest) / d * a / max(1, min(localDegree[i], localDegree[j])) * 0.9
                let share = localDegree[i] / max(1, localDegree[i] + localDegree[j])
                vx[i] += dx * k * (1 - share); vy[i] += dy * k * (1 - share)
                vx[j] -= dx * k * share; vy[j] -= dy * k * share
            }
        }}}}}
        for i in 0..<n {
            let centre = kindCentre[min(data.nodes[members[i]].kind, kindCentre.count - 1)]
            vx[i] += ((centre.x - x[i]) * 0.045 - x[i] * 0.01) * a
            vy[i] += ((centre.y - y[i]) * 0.045 - y[i] * 0.01) * a
            vx[i] *= 0.5; vy[i] *= 0.5
            x[i] += vx[i]; y[i] += vy[i]
        }
        if let pinned, pinned.index < n { x[pinned.index] = pinned.x; y[pinned.index] = pinned.y; vx[pinned.index] = 0; vy[pinned.index] = 0 }
    }

    /// Holds a node at a point (a finger) and keeps the rest moving around it.
    public func drag(_ index: Int, to point: (x: Float, y: Float)) {
        guard members.indices.contains(index) else { return }
        pinned = (index, point.x, point.y)
        x[index] = point.x; y[index] = point.y
        alphaTarget = 0.3
        alpha = max(alpha, 0.3)
    }

    public func release() {
        pinned = nil
        alphaTarget = 0
    }

    /// The box around what is shown (or around `indexes` of it).
    public func bounds(of indexes: [Int]? = nil) -> (minX: Float, maxX: Float, minY: Float, maxY: Float)? {
        let list = indexes ?? Array(members.indices)
        guard !list.isEmpty else { return nil }
        var box = (minX: Float.infinity, maxX: -Float.infinity, minY: Float.infinity, maxY: -Float.infinity)
        for i in list where members.indices.contains(i) {
            box.minX = min(box.minX, x[i] - radius[i]); box.maxX = max(box.maxX, x[i] + radius[i])
            box.minY = min(box.minY, y[i] - radius[i]); box.maxY = max(box.maxY, y[i] + radius[i])
        }
        return box.minX.isFinite ? box : nil
    }
}
