import CoreaderKit
import Metal
import MetalKit
import simd
import UIKit

/// Mirrors `GraphUniforms` in GraphShaders.metal field for field.
struct GraphUniforms {
    var viewSize = SIMD2<Float>(0, 0)
    var centre = SIMD2<Float>(0, 0)
    var scale: Float = 1
    var zoomBoost: Float = 1
    var transposed: UInt32 = 0
    var kindMask: UInt32 = 0
    var dimOthers: UInt32 = 0
    var edgeWidth: Float = 1
    var edgeColor = SIMD4<Float>(0, 0, 0, 0)
    var ink = SIMD4<Float>(0, 0, 0, 1)
    var page = SIMD4<Float>(1, 1, 1, 1)
    var kindColors = (SIMD4<Float>(), SIMD4<Float>(), SIMD4<Float>(), SIMD4<Float>(),
                      SIMD4<Float>(), SIMD4<Float>(), SIMD4<Float>(), SIMD4<Float>())
}

/// What the GPU is told to draw besides the picture itself.
struct GraphLook: Equatable {
    var kindColors: [SIMD4<Float>] = []
    var edge = SIMD4<Float>(0, 0, 0, 0.2)
    var accent = SIMD4<Float>(0, 0, 0, 1)
    var ink = SIMD4<Float>(0, 0, 0, 1)
    var page = SIMD4<Float>(1, 1, 1, 1)
}

/// How long the last frames took, for the benchmark and for finding a slow device.
final class GraphFrameLog: @unchecked Sendable {
    private let lock = NSLock()
    private var cpu: [Double] = [], gpu: [Double] = []
    private(set) var isRecording = false

    func start() { lock.lock(); cpu = []; gpu = []; isRecording = true; lock.unlock() }
    func stop() -> (cpu: [Double], gpu: [Double]) {
        lock.lock(); defer { lock.unlock() }
        isRecording = false
        return (cpu, gpu)
    }
    func add(cpu value: Double) { lock.lock(); if isRecording { cpu.append(value) }; lock.unlock() }
    func add(gpu value: Double) { lock.lock(); if isRecording { gpu.append(value) }; lock.unlock() }
}

/// Draws a `GraphMapScene` with Metal: links first (one instanced draw), then pages (one
/// instanced draw), then the selected page's own links in the accent colour. Nothing is
/// rebuilt while panning: the view only changes the uniforms and asks for a redraw.
@MainActor
final class GraphRenderer: NSObject, MTKViewDelegate {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let nodePipeline: MTLRenderPipelineState
    private let edgePipeline: MTLRenderPipelineState

    private var positions: MTLBuffer?
    private var order: MTLBuffer?
    private var kinds: MTLBuffer?
    private var sizes: MTLBuffer?
    private var flags: MTLBuffer?
    private var edges: MTLBuffer?
    private var litEdges: MTLBuffer?
    private var nodeCount = 0, edgeCount = 0, litEdgeCount = 0

    var uniforms = GraphUniforms()
    var look = GraphLook()
    var viewport = GraphViewport(scale: 1, u: 0, v: 0, transposed: false)
    var fitScale = 1.0
    var kindMask: UInt32 = 0
    var dimOthers = false
    let frameLog = GraphFrameLog()
    /// Called once, on the main actor, when the first frame of a scene has reached the screen.
    var onFirstFrame: (() -> Void)?
    private var firstFramePending = false

    init?(view: MTKView) {
        guard let device = view.device ?? MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary() else { return nil }
        self.device = device
        self.queue = queue
        func pipeline(_ vertex: String, _ fragment: String) -> MTLRenderPipelineState? {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: vertex)
            descriptor.fragmentFunction = library.makeFunction(name: fragment)
            let colour = descriptor.colorAttachments[0]!
            colour.pixelFormat = view.colorPixelFormat
            colour.isBlendingEnabled = true
            colour.rgbBlendOperation = .add
            colour.alphaBlendOperation = .add
            colour.sourceRGBBlendFactor = .sourceAlpha
            colour.destinationRGBBlendFactor = .oneMinusSourceAlpha
            colour.sourceAlphaBlendFactor = .one
            colour.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try? device.makeRenderPipelineState(descriptor: descriptor)
        }
        guard let nodes = pipeline("nodeVertex", "nodeFragment"), let links = pipeline("edgeVertex", "edgeFragment") else { return nil }
        nodePipeline = nodes
        edgePipeline = links
        super.init()
        view.device = device
        view.delegate = self
    }

    // MARK: Data

    /// Uploads a scene. `sizes` is each page's dot radius at the fit zoom.
    func load(_ scene: GraphMapScene, kinds kindList: [UInt8], sizes sizeList: [Float]) {
        nodeCount = scene.count
        edgeCount = scene.edges.count / 2
        func buffer<T>(_ values: [T]) -> MTLBuffer? {
            values.isEmpty ? device.makeBuffer(length: 16, options: .storageModeShared)
                : values.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
        }
        positions = buffer(scene.positions)
        order = buffer(scene.paintOrder)
        kinds = buffer(kindList)
        sizes = buffer(sizeList)
        flags = buffer([UInt8](repeating: 0, count: max(nodeCount, 1)))
        edges = buffer(scene.edges)
        litEdges = nil
        litEdgeCount = 0
        firstFramePending = nodeCount > 0
    }

    /// 1 selected, 2 lit. Only the pages named are rewritten.
    func setFlags(clear: [Int], set: [(Int, UInt8)]) {
        guard let flags, nodeCount > 0 else { return }
        let pointer = flags.contents().bindMemory(to: UInt8.self, capacity: nodeCount)
        for node in clear where node < nodeCount { pointer[node] = 0 }
        for (node, value) in set where node < nodeCount { pointer[node] = value }
    }

    /// The links to draw over the rest in the accent colour: pairs of page indexes.
    func setLitEdges(_ pairs: [UInt32]) {
        litEdgeCount = pairs.count / 2
        litEdges = pairs.isEmpty ? nil : pairs.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
    }

    // MARK: Drawing

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let started = CACurrentMediaTime()
        guard nodeCount > 0, let positions, let order, let kinds, let sizes, let flags, let edges,
              let drawable = view.currentDrawable, let pass = view.currentRenderPassDescriptor,
              let buffer = queue.makeCommandBuffer() else { return }
        let size = view.bounds.size
        var u = uniforms
        u.viewSize = SIMD2(Float(size.width), Float(size.height))
        u.centre = SIMD2(Float(viewport.u), Float(viewport.v))
        u.scale = Float(viewport.scale)
        // Dots grow with the zoom, but slower than the map, so they do not merge into a blanket.
        u.zoomBoost = Float(min(max(pow(viewport.scale / fitScale, 0.42), 0.8), 3.6))
        u.transposed = viewport.transposed ? 1 : 0
        u.kindMask = kindMask
        u.dimOthers = dimOthers ? 1 : 0
        u.ink = look.ink
        u.page = look.page
        for (i, colour) in look.kindColors.prefix(8).enumerated() {
            withUnsafeMutableBytes(of: &u.kindColors) { $0.storeBytes(of: colour, toByteOffset: i * MemoryLayout<SIMD4<Float>>.stride, as: SIMD4<Float>.self) }
        }

        let page = look.page
        pass.colorAttachments[0].clearColor = MTLClearColor(red: Double(page.x), green: Double(page.y), blue: Double(page.z), alpha: 1)
        pass.colorAttachments[0].loadAction = .clear
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }

        // Links: faint, so a dense region reads as a darker patch rather than a wall.
        encoder.setRenderPipelineState(edgePipeline)
        u.edgeWidth = Float(min(max(0.55 * pow(viewport.scale / fitScale, 0.25), 0.55), 1.4))
        let zoomed = Float(min(max(viewport.scale / fitScale, 1), 6))
        u.edgeColor = look.edge
        u.edgeColor.w = min(look.edge.w * (1 + 0.3 * (zoomed - 1)), 0.16) * (dimOthers ? 0.35 : 1)
        encoder.setVertexBytes(&u, length: MemoryLayout<GraphUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&u, length: MemoryLayout<GraphUniforms>.stride, index: 0)
        encoder.setVertexBuffer(positions, offset: 0, index: 1)
        encoder.setVertexBuffer(edges, offset: 0, index: 2)
        encoder.setVertexBuffer(kinds, offset: 0, index: 3)
        if edgeCount > 0 {
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: edgeCount)
        }

        // The selected page's links, on top of the faded rest.
        if litEdgeCount > 0, let litEdges {
            u.edgeWidth = 2
            u.edgeColor = look.accent
            encoder.setVertexBytes(&u, length: MemoryLayout<GraphUniforms>.stride, index: 0)
            encoder.setFragmentBytes(&u, length: MemoryLayout<GraphUniforms>.stride, index: 0)
            encoder.setVertexBuffer(litEdges, offset: 0, index: 2)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: litEdgeCount)
        }

        encoder.setRenderPipelineState(nodePipeline)
        encoder.setVertexBytes(&u, length: MemoryLayout<GraphUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&u, length: MemoryLayout<GraphUniforms>.stride, index: 0)
        encoder.setVertexBuffer(positions, offset: 0, index: 1)
        encoder.setVertexBuffer(order, offset: 0, index: 2)
        encoder.setVertexBuffer(kinds, offset: 0, index: 3)
        encoder.setVertexBuffer(sizes, offset: 0, index: 4)
        encoder.setVertexBuffer(flags, offset: 0, index: 5)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: nodeCount)
        encoder.endEncoding()

        buffer.present(drawable)
        let log = frameLog
        let first = firstFramePending
        firstFramePending = false
        buffer.addCompletedHandler { [weak self] finished in
            if log.isRecording { log.add(gpu: (finished.gpuEndTime - finished.gpuStartTime) * 1000) }
            if first { Task { @MainActor in self?.onFirstFrame?() } }
        }
        buffer.commit()
        if log.isRecording { log.add(cpu: (CACurrentMediaTime() - started) * 1000) }
    }
}
