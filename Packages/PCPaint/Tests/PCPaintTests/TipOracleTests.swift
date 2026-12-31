// The round tip against strokes Photoshop 28.1 painted with the same settings (measurement batch M8): single clicks on and
// off the pixel grid, flattened tips, and drags at several spacings, opacities and flows, on the CPU and in Metal. The
// files are kept outside git: `PCPAINT_M8_DIR`, default `ps-measure/M8-brush` in `PHOTOCRAFT_FIXTURES` or in the
// PhotoCraftNative-Fixtures folder beside the repository; without them this test is skipped. `RoundTipTests` holds a few of
// the same numbers.
// New in the port; no photocraft counterpart.

import Foundation
import Metal
import PCFoundation
@testable import PCPaint
import Testing

@Suite struct TipOracleTests {
    struct Case: Decodable, Sendable {
        var id: String, size, hardness, spacing, roundness, angle, opacity, flow: Float
        var lines: [[[Double]]], width, height, offset: Int
        var clicks: Bool { lines.allSatisfy { $0.count == 1 } }
    }
    static let directory: URL? = {
        let env = ProcessInfo.processInfo.environment
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0 ..< 6 { root.deleteLastPathComponent() }
        let fixtures = env["PHOTOCRAFT_FIXTURES"].map { URL(fileURLWithPath: $0) } ?? root.appendingPathComponent("PhotoCraftNative-Fixtures")
        let d = env["PCPAINT_M8_DIR"].map { URL(fileURLWithPath: $0) } ?? fixtures.appendingPathComponent("ps-measure/M8-brush")
        return FileManager.default.fileExists(atPath: d.appendingPathComponent("oracle.json").path) ? d : nil
    }()
    static let cases: [Case] = {
        guard let d = directory, let data = try? Data(contentsOf: d.appendingPathComponent("oracle.json")) else { return [] }
        return (try? JSONDecoder().decode([Case].self, from: data)) ?? []
    }()
    static let paint: [UInt16] = {
        guard let d = directory, let data = try? Data(contentsOf: d.appendingPathComponent("oracle.bin")) else { return [] }
        return data.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }
    }()
    static let sizes = Set(cases.map(\.size)).sorted()

    /// The most a pixel may differ from Photoshop's, as a share of full paint, and the most a click's edge may lie off its, in pixels.
    static func limit(_ c: Case) -> (pixel: Float, edge: Double) {
        // Photoshop paints whole sizes (10.5 as 11, 20.4 as 20), and no dabs closer than a pixel.
        if c.size != c.size.rounded() { return (0.28, 0.35) }
        if !c.clicks && c.spacing * c.size < 100 { return (0.36, 0) }
        // Its hard rim isn't round: pixels as far from the centre differ by up to 18 %. The edge as a whole counts.
        if c.hardness == 100 { return c.size == 400 ? (0.6, 1.2) : (0.16, 0.15) }
        let edge = c.size == 400 ? 0.4 : c.size >= 120 ? 0.25 : 0.12
        if c.hardness >= 70 { return (0.085, edge) }
        return (c.size < 12 ? 0.061 : c.roundness < 100 ? 0.033 : 0.026, edge)
    }

    @Test(.enabled(if: directory != nil, "Photoshop batch M8 not present (set PHOTOCRAFT_FIXTURES or PCPAINT_M8_DIR)"), arguments: sizes)
    func matchesPhotoshop(_ size: Float) throws {
        for c in Self.cases where c.size == size {
            let box = PixelRect(x: 0, y: 0, width: c.width, height: c.height)
            let b = with(brush()) {
                $0.size = c.size; $0.hardness = c.hardness / 100; $0.spacing = c.spacing / 100
                $0.roundness = c.roundness / 100; $0.angle = c.angle; $0.opacity = c.opacity / 100; $0.flow = c.flow / 100
            }
            var cpu = Surface(format: .rgba32f), gpu = cpu
            for l in c.lines {
                let pts = l.map { StrokePoint($0[0], $0[1], 1) }
                renderStroke(&cpu, b, pts)
                if MTLCreateSystemDefaultDevice() != nil {
                    let r = try MetalStrokeRenderer(b, format: gpu.format)
                    let pre = gpu
                    try r.push(pts)
                    try r.finish()
                    try r.composite(pre: pre, target: &gpu, selection: nil, lockTransparency: false, all: true)
                }
            }
            let a = cpu.readRegion(box), g = gpu.readRegion(box)
            if MTLCreateSystemDefaultDevice() != nil { #expect(a == g, "\(c.id): Metal paints as the CPU") }
            var worst: Float = 0, at = (0, 0), ours = 0.0, theirs = 0.0
            for i in 0..<box.area {
                let p = Float(Self.paint[c.offset + i]) / 65535, o = a[i * 4 + 3]
                ours += Double(o); theirs += Double(p)
                if abs(o - p) > worst { worst = abs(o - p); at = (i % c.width, i / c.width) }
            }
            // How far our edge lies outside Photoshop's, in pixels, from the paint laid by a round click.
            let edge = c.clicks && c.roundness == 100 ? (ours - theirs) / Double(c.lines.count) / (.pi * Double(c.size)) : 0
            if ProcessInfo.processInfo.environment["PCPAINT_M8_PRINT"] != nil {
                print("M8", c.id, String(format: "largest %.1f %% at", worst * 100), at, String(format: "edge %+.2f px", edge))
            }
            let limit = Self.limit(c)
            #expect(worst <= limit.pixel && abs(edge) <= limit.edge, "\(c.id): \(worst) at \(at), edge \(edge) px")
        }
    }
}
