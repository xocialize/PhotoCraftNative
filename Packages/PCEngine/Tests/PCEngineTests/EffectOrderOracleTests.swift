// Every cell of measurement batch M4 (a layer's blend mode, its Fill and its effects, made in Photoshop 28.1) against
// Photoshop's own picture, on the CPU and on Metal, with the app's rasterizer. The files are kept outside git:
// `PCENGINE_M4_DIR`, default `<fixtures>/ps-measure/M4-effects`, `<fixtures>` being `PHOTOCRAFT_FIXTURES` or the
// PhotoCraftNative-Fixtures folder beside the repository; without them these tests are skipped.
// New in the port; no photocraft counterpart.

import Foundation
import PCDocument
@testable import PCEngine
import PCFoundation
import PCIO
import PCRender
import Testing

@Suite struct EffectOrderOracleTests {
    static let directory: URL? = {
        let env = ProcessInfo.processInfo.environment
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0 ..< 6 { root.deleteLastPathComponent() }
        let fixtures = env["PHOTOCRAFT_FIXTURES"].map { URL(fileURLWithPath: $0) } ?? root.appendingPathComponent("PhotoCraftNative-Fixtures")
        let dir = env["PCENGINE_M4_DIR"].map { URL(fileURLWithPath: $0) } ?? fixtures.appendingPathComponent("ps-measure/M4-effects")
        return FileManager.default.fileExists(atPath: dir.appendingPathComponent("sheets.json").path) ? dir : nil
    }()

    struct Sheet: Decodable {
        struct Cell: Decodable { var name: String }
        var cells: [Cell], columns: Int, cell: Int
    }
    static let sheets: [String: Sheet] = {
        guard let d = directory, let data = try? Data(contentsOf: d.appendingPathComponent("sheets.json")) else { return [:] }
        return (try? JSONDecoder().decode([String: Sheet].self, from: data)) ?? [:]
    }()

    /// Photoshop rounds to 8 bits before Hard Mix's threshold; here the sum is 254.9.
    static let rounding: Set<String> = ["core8group hardMix M100 f100"]
    static let compositor = PCRender.DocumentCompositor(rasterizer: PlatformRasterizer(), backend: .metal)

    /// Within 4 levels of Photoshop at every pixel of the layer's own square (a neighbour's glow stays out of it).
    @Test(.enabled(if: directory != nil, "Photoshop batch M4 not present (set PHOTOCRAFT_FIXTURES or PCENGINE_M4_DIR)"),
          arguments: sheets.keys.sorted())
    func matchesPhotoshop(_ name: String) throws {
        let sheet = try #require(Self.sheets[name])
        let url = try #require(Self.directory).appendingPathComponent("psd/\(name).psd")
        let c = try #require(try PSDCompositeOracle.oracleCase(contentsOf: url))
        func white(_ p: SIMD4<Float>) -> SIMD3<Float> { SIMD3(p.x, p.y, p.z) * p.w + (1 - p.w) }
        for backend in [PCRender.DocumentCompositor.Backend.cpu, .metal] where backend == .cpu || Self.compositor.metal != nil {
            let ours = try Self.compositor.renderFlattened(c.document, region: c.document.bounds, over: SIMD3(1, 1, 1), backend: backend)
            for (i, cell) in sheet.cells.enumerated() where !Self.rounding.contains("\(name) \(cell.name)") {
                let (x0, y0) = (Int32(i % sheet.columns * sheet.cell), Int32(i / sheet.columns * sheet.cell))
                var worst: Float = 0, at = (Int32(0), Int32(0))
                for y in Int32(8) ..< 56 {
                    for x in Int32(8) ..< 56 {
                        let ps = c.reference.get(x0 + x, y0 + y), d = white(ours.get(x0 + x, y0 + y)) - (c.flattenedOver == nil ? white(ps) : SIMD3(ps.x, ps.y, ps.z))
                        let m = max(abs(d.x), abs(d.y), abs(d.z)) * 255
                        if m > worst { worst = m; at = (x, y) }
                    }
                }
                #expect(worst <= 4.01, "\(name) \(cell.name) on \(backend): \(worst) levels at \(at)")
            }
        }
    }
}
