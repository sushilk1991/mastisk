import CoreaderKit
import Foundation
import QuartzCore
import UIKit

/// Times the map the way a person uses it: when the first frame appears, then frame times while
/// the view is panned and zoomed by a script. Runs only when the app is launched with
/// `COREADER_GRAPH_BENCH` set (it opens the wiki graph by itself), and writes `graph-bench.json` to the app's
/// Documents folder. Used for the numbers in the docs; it does nothing otherwise.
@MainActor
enum GraphBench {
    /// The variable's value is the path of a saved `/api/graph/compact` answer to load instead of asking Mastisk.
    /// Debug builds only, like the other debug hooks: Release ignores the variable.
    static var isRequested: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["COREADER_GRAPH_BENCH"] != nil
        #else
        false
        #endif
    }
    static var fileURL: URL? {
        guard isRequested else { return nil }
        return ProcessInfo.processInfo.environment["COREADER_GRAPH_BENCH"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
    }
    private static var running = false
    /// Set by the map when the first frame of a graph has finished on the GPU.
    static var firstFrameAt: CFTimeInterval?

    static func run(controller: GraphMapController, openedAt: CFTimeInterval, loaded: () -> GraphStore.Loaded) async {
        guard !running else { return }
        running = true
        // Time to the first frame: from the screen opening to the first picture finished on the GPU.
        for _ in 0..<600 where firstFrameAt == nil { try? await Task.sleep(for: .milliseconds(50)) }
        try? await Task.sleep(for: .seconds(1.5))
        guard let first = firstFrameAt, let fit = controller.viewport else { running = false; return }

        let log = controller.frameLog
        log?.start()
        let driver = Driver(controller: controller, fit: fit, fitScale: controller.fitScale)
        let intervals = await driver.run(seconds: 9)
        let gpu = log?.stop()

        func stats(_ values: [Double]) -> [String: Double] {
            guard !values.isEmpty else { return [:] }
            let sorted = values.sorted()
            func p(_ q: Double) -> Double { sorted[min(sorted.count - 1, Int(Double(sorted.count) * q))] }
            return ["frames": Double(values.count), "mean": values.reduce(0, +) / Double(values.count), "p50": p(0.5), "p95": p(0.95), "p99": p(0.99), "max": sorted.last!]
        }
        let loaded = loaded()
        let target = 1000.0 / Double(UIScreen.main.maximumFramesPerSecond)
        let result: [String: Any] = [
            "pages": loaded.data?.nodes.count ?? 0, "links": loaded.data?.edgeCount ?? 0,
            "screenOpenToFirstFrameMs": (first - openedAt) * 1000,
            "decodeMs": loaded.timings.decodeMs, "layoutMs": loaded.timings.layoutMs, "layoutWasCached": loaded.timings.layoutWasCached,
            "displayHz": UIScreen.main.maximumFramesPerSecond,
            "frameIntervalMs": stats(intervals), "gpuMs": stats(gpu?.gpu ?? []), "cpuEncodeMs": stats(gpu?.cpu ?? []),
            "framesLongerThan1p5xTarget": intervals.filter { $0 > target * 1.5 }.count,
        ]
        if let json = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("graph-bench.json")
            try? json.write(to: url)
            NSLog("GRAPH_BENCH %@", String(decoding: json, as: UTF8.self).replacingOccurrences(of: "\n", with: " "))
        }
        running = false
    }

    /// Pans and zooms for a few seconds, one step per display refresh, and returns how long each
    /// refresh took.
    @MainActor private final class Driver: NSObject {
        let controller: GraphMapController
        let fit: GraphViewport
        let fitScale: Double
        private var link: CADisplayLink?
        private var start = 0.0
        private var last = 0.0
        private var seconds = 0.0
        private var intervals: [Double] = []
        private var finish: CheckedContinuation<[Double], Never>?

        init(controller: GraphMapController, fit: GraphViewport, fitScale: Double) {
            self.controller = controller; self.fit = fit; self.fitScale = fitScale
        }

        func run(seconds: Double) async -> [Double] {
            self.seconds = seconds
            return await withCheckedContinuation { continuation in
                finish = continuation
                let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
                link.add(to: .main, forMode: .common)
                self.link = link
            }
        }

        @objc private func tick(_ link: CADisplayLink) {
            if start == 0 { start = link.timestamp; last = link.timestamp; return }
            intervals.append((link.timestamp - last) * 1000)
            last = link.timestamp
            let t = link.timestamp - start
            if t >= seconds {
                link.invalidate()
                finish?.resume(returning: intervals)
                finish = nil
                return
            }
            // 0-3 s a slow circle around the whole map; 3-6 s zoom in to 8x while drifting; 6-9 s
            // zoom back out to 3x and sweep across.
            let phase = t < 3 ? 0 : t < 6 ? 1 : 2
            let local = phase == 0 ? t / 3 : phase == 1 ? (t - 3) / 3 : (t - 6) / 3
            let zoom = phase == 0 ? 1.0 : phase == 1 ? pow(8, local) : 8 * pow(3.0 / 8, local)
            let angle = t * 2.1
            let radius = (phase == 0 ? 0.15 : 0.6) * 1.0
            controller.drive { _, _ in
                var next = fit
                next.scale = fitScale * zoom
                next.u = fit.u + cos(angle) * radius * 1.4 / zoom
                next.v = fit.v + sin(angle) * radius / zoom
                return next
            }
        }
    }
}
