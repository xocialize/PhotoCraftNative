// Every cell of measurement batches M4, M5 (a layer's blend mode, its Fill and its effects) and M6 (strokes), drawn by Photoshop 28.1,
// against Photoshop's own picture, on the CPU and on Metal, with the app's rasterizer. The files are kept outside git:
// `PCENGINE_M4_DIR`, `PCENGINE_M5_DIR` and `PCENGINE_M6_DIR`, default `M4-effects`, `M5-effects-more` and `M6-strokes` in `<fixtures>/ps-measure`, `<fixtures>`
// being `PHOTOCRAFT_FIXTURES` or the PhotoCraftNative-Fixtures folder beside the repository; without them these tests are
// skipped.
// New in the port; no photocraft counterpart.

import Foundation
import PCDocument
@testable import PCEngine
import PCFoundation
import PCIO
import PCRender
import Testing

@Suite struct EffectOrderOracleTests {
    static func folder(_ variable: String, _ name: String) -> URL? {
        let env = ProcessInfo.processInfo.environment
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0 ..< 6 { root.deleteLastPathComponent() }
        let fixtures = env["PHOTOCRAFT_FIXTURES"].map { URL(fileURLWithPath: $0) } ?? root.appendingPathComponent("PhotoCraftNative-Fixtures")
        let dir = env[variable].map { URL(fileURLWithPath: $0) } ?? fixtures.appendingPathComponent("ps-measure/\(name)")
        return FileManager.default.fileExists(atPath: dir.appendingPathComponent("sheets.json").path) ? dir : nil
    }
    static let (directory, more) = (folder("PCENGINE_M4_DIR", "M4-effects"), folder("PCENGINE_M5_DIR", "M5-effects-more"))
    static let strokes = folder("PCENGINE_M6_DIR", "M6-strokes")

    struct Sheet: Decodable {
        struct Cell: Decodable { var name: String }
        var cells: [Cell], columns: Int, cell: Int
    }
    static func read(_ directory: URL?) -> [String: Sheet] {
        guard let d = directory, let data = try? Data(contentsOf: d.appendingPathComponent("sheets.json")) else { return [:] }
        return (try? JSONDecoder().decode([String: Sheet].self, from: data)) ?? [:]
    }
    static let (sheets, moreSheets, strokeSheets) = (read(directory), read(more), read(strokes))

    /// Where this renderer is known to differ, and by how much at most, in 8-bit levels.
    static let known: [String: Float] = {
        // Photoshop rounds to 8 bits before Hard Mix's threshold; here the sum is 254.9.
        var k: [String: Float] = ["core8group hardMix M100 f100": 255]
        // Colours beyond the Lab range, and rounding.
        k.merge(["adjustlab8 invert hardMix f50": 5, "lab16 vividLight f75": 5, "lab16 linearLight f75": 6, "lab16 linearLight f50": 6,
                 "lab16 hardMix f75": 23, "lab16 hardMix f50": 5, "lab8 multiply none f50": 5, "lab8 multiply strokeIn f100": 11,
                 "lab8 multiply strokeIn f50": 6, "lab8 color strokeIn f100": 7, "lab8 linearBurn strokeIn f100": 7, "lab8 linearBurn strokeIn f50": 12]) { $1 }
        // A stroke's gradient that fades out, along its steepest edge.
        for mode in ["normal", "multiply"] { for over in ["over0", "over1"] { k["more8 stroke fade \(mode) \(over)"] = 10 } }
        // A shadow under a see-through layer that knocks out: Photoshop shades what shows through the layer as well.
        k["more8 normal knockout deep shadow f50"] = 65
        // A shadow the layer doesn't knock out, with an outer glow: below 100 % Fill Photoshop lays the shadow down twice.
        for (mode, levels) in [("normal", Float(33)), ("multiply", 60), ("color", 81), ("linearBurn", 64)] { k["shadow8 \(mode) kept shadow+glow f50"] = levels }
        // Bevel geometry: the outer bevel's last pixel, embossed corners, pillow emboss over half-transparent pixels, and
        // Stroke Emboss, which shades the layer here and not its stroke.
        for mode in ["normal", "multiply", "linearBurn"] {
            for (style, levels) in [("OtrB", Float(24)), ("Embs", 12), ("PlEb", 22), ("strokeEmboss", 179)] {
                for fill in ["f100", "f50"] { k["bevel8 \(mode) \(style) \(fill)"] = levels }
            }
        }
        // Shape Burst: over half-transparent pixels, and beside a sharp colour stop.
        for position in ["Inside", "Center", "Outside"] { k["burst half \(position) 10"] = 12; k["burst stops \(position) 10"] = 53 }
        return k
    }()
    static let compositor = PCRender.DocumentCompositor(rasterizer: PlatformRasterizer(), backend: .metal)

    /// Within 4 levels of Photoshop at every pixel of the layer's own square (a neighbour's glow stays out of it).
    @Test(.enabled(if: directory != nil, "Photoshop batch M4 not present (set PHOTOCRAFT_FIXTURES or PCENGINE_M4_DIR)"),
          arguments: sheets.keys.sorted())
    func matchesPhotoshop(_ name: String) throws { try check(name, Self.sheets, Self.directory, 8 ..< 56) }

    /// Groups, smart objects, shapes, type, adjustment layers, patterns, bevels, strokes, knockouts and the other colour
    /// modes and depths; nothing reaches beyond a cell here.
    @Test(.enabled(if: more != nil, "Photoshop batch M5 not present (set PHOTOCRAFT_FIXTURES or PCENGINE_M5_DIR)"),
          arguments: moreSheets.keys.sorted())
    func matchesPhotoshopMore(_ name: String) throws { try check(name, Self.moreSheets, Self.more, 0 ..< 64) }

    /// Several strokes on a layer, with and without Overprint, and Shape Burst strokes of every width.
    @Test(.enabled(if: strokes != nil, "Photoshop batch M6 not present (set PHOTOCRAFT_FIXTURES or PCENGINE_M6_DIR)"),
          arguments: strokeSheets.keys.sorted())
    func matchesPhotoshopStrokes(_ name: String) throws { try check(name, Self.strokeSheets, Self.strokes, 0 ..< Int32(Self.strokeSheets[name]?.cell ?? 64)) }

    func check(_ name: String, _ sheets: [String: Sheet], _ directory: URL?, _ part: Range<Int32>) throws {
        let sheet = try #require(sheets[name])
        let url = try #require(directory).appendingPathComponent("psd/\(name).psd")
        let c = try #require(try PSDCompositeOracle.oracleCase(contentsOf: url))
        func white(_ p: SIMD4<Float>) -> SIMD3<Float> { SIMD3(p.x, p.y, p.z) * p.w + (1 - p.w) }
        for backend in [PCRender.DocumentCompositor.Backend.cpu, .metal] where backend == .cpu || Self.compositor.metal != nil {
            let ours = try Self.compositor.renderFlattened(c.document, region: c.document.bounds, over: SIMD3(1, 1, 1), backend: backend)
            for (i, cell) in sheet.cells.enumerated() {
                let (x0, y0) = (Int32(i % sheet.columns * sheet.cell), Int32(i / sheet.columns * sheet.cell))
                var worst: Float = 0, at = (Int32(0), Int32(0))
                for y in part {
                    for x in part {
                        let ps = c.reference.get(x0 + x, y0 + y), d = white(ours.get(x0 + x, y0 + y)) - (c.flattenedOver == nil ? white(ps) : SIMD3(ps.x, ps.y, ps.z))
                        let m = max(abs(d.x), abs(d.y), abs(d.z)) * 255
                        if m > worst { worst = m; at = (x, y) }
                    }
                }
                #expect(worst <= Self.known["\(name) \(cell.name)"] ?? 4.01, "\(name) \(cell.name) on \(backend): \(worst) levels at \(at)")
            }
        }
    }
}
