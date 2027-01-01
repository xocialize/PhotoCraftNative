// Smudge against strokes Photoshop 28.1 smeared with the same settings (measurement batch M10, AB-T-0826): a black and
// white edge at six sizes, lines, stripes, short drags, a slant and a corner. The files are kept outside git:
// `PCENGINE_M10_DIR`, default `ps-measure/M10-smudge` in `PHOTOCRAFT_FIXTURES` or in the PhotoCraftNative-Fixtures folder
// beside the repository; without them this test is skipped. `SmudgeTests` holds a few of the same numbers.
// New in the port; no photocraft counterpart.

import Foundation
import PCDocument
@testable import PCEngine
import PCFoundation
import Testing

private func abs4(_ v: SIMD4<Float>) -> SIMD4<Float> { v.replacing(with: -v, where: v .< 0) }

@Suite struct SmudgeOracleTests {
    struct Case: Decodable, Sendable {
        var id: String, size, hardness, spacing, strength: Double
        var lines: [[[Double]]], width, height, bits, channels, offset: Int
        var rects: [Fill]
        struct Fill: Decodable, Sendable {
            var box: PixelRect, color: [Double]
            init(from d: any Decoder) throws {
                var u = try d.unkeyedContainer()
                let v = try (0..<4).map { _ in try u.decode(Int32.self) }
                box = PixelRect(x0: v[0], y0: v[1], x1: v[2], y1: v[3])
                color = try u.decode([Double].self).map { $0 / 255 }
            }
        }
        var sheet: String { String(id.prefix { $0 != "-" }) }
    }
    static let directory: URL? = {
        let env = ProcessInfo.processInfo.environment
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0 ..< 6 { root.deleteLastPathComponent() }
        let fixtures = env["PHOTOCRAFT_FIXTURES"].map { URL(fileURLWithPath: $0) } ?? root.appendingPathComponent("PhotoCraftNative-Fixtures")
        let d = env["PCENGINE_M10_DIR"].map { URL(fileURLWithPath: $0) } ?? fixtures.appendingPathComponent("ps-measure/M10-smudge")
        return FileManager.default.fileExists(atPath: d.appendingPathComponent("oracle.json").path) ? d : nil
    }()
    static let cases: [Case] = {
        guard let d = directory, let data = try? Data(contentsOf: d.appendingPathComponent("oracle.json")) else { return [] }
        return (try? JSONDecoder().decode([Case].self, from: data)) ?? []
    }()
    static let levels: [UInt16] = {
        guard let d = directory, let data = try? Data(contentsOf: d.appendingPathComponent("oracle.bin")) else { return [] }
        return data.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }
    }()
    static let sheets = Set(cases.map(\.sheet)).sorted()

    /// The most a smear may differ from Photoshop's over the pixels either changed, in levels of 255: on average, and anywhere.
    static func limit(_ c: Case) -> (mean: Double, most: Double) {
        // In 8-bit Photoshop leaves a film up to 17 levels dark along a large smear, which the port doesn't.
        if c.bits == 8 { return c.size >= 80 ? (12, 42) : (4, 18) }
        // The rest is the tip: a few pixels across, and a hard one's rim (`TipOracleTests`).
        if c.size <= 5 { return (4.5, 13) }
        return c.hardness == 100 ? (c.strength == 90 ? 4.6 : 2.7, c.size == 80 ? 41 : 26) : (c.size == 200 ? 3.1 : 2, c.size == 200 ? 36 : 15)
    }

    @Test(.enabled(if: directory != nil, "Photoshop batch M10 not present (set PHOTOCRAFT_FIXTURES or PCENGINE_M10_DIR)"), arguments: sheets)
    func matchesPhotoshop(_ sheet: String) throws {
        for c in Self.cases where c.sheet == sheet {
            let s = Session()
            try s.execute("file.new", ["width": .number(Double(c.width)), "height": .number(Double(c.height)), "depth": .number(Double(c.bits))])
            let box = PixelRect(x: 0, y: 0, width: c.width, height: c.height)
            let id = try #require(s.active?.activeLayer)
            try s.edit("Picture") { doc, _ in
                doc.withRaster(of: id) { r in for f in c.rects { r.fillRect(f.box, f.color.map { Float($0) } + [1]) } }
            }
            func picture() throws -> [SIMD4<Float>] {
                guard case .raster(let r) = s.active?.doc.layer(id)?.content else { throw EngineError.noDocument }
                return r.readRGBA(box)
            }
            let before = try picture()
            for l in c.lines {
                try s.execute("paint.smudge", ["points": .array(l.map { [.number($0[0]), .number($0[1])] }), "size": .number(c.size), "hardness": .number(c.hardness),
                                               "spacing": .number(c.spacing), "strength": .number(c.strength), "smoothing": false])
            }
            let after = try picture()
            var sum: Float = 0, count: Float = 0, most: Float = 0
            Self.levels.withUnsafeBufferPointer { theirs in
                before.withUnsafeBufferPointer { was in
                    after.withUnsafeBufferPointer { now in
                        for i in 0..<box.area {
                            let at = c.offset + i * c.channels, one = Float(theirs[at]), grey = c.channels == 1
                            let p = SIMD4(one, grey ? one : Float(theirs[at + 1]), grey ? one : Float(theirs[at + 2]), 65535) / 65535
                            let b = was[i], o = now[i], off = abs4(p - o)
                            if abs4(p - b).max() <= 0.002 && abs4(o - b).max() <= 0.002 { continue }
                            sum += (off.x + off.y + off.z) / 3; count += 1; most = max(most, off.max())
                        }
                    }
                }
            }
            let mean = count > 0 ? 255 * Double(sum / count) : 0, limit = Self.limit(c)
            #expect(mean <= limit.mean && 255 * Double(most) <= limit.most, "\(c.id): \(mean) levels off on average, \(255 * most) at most")
        }
    }
}
