// Dodge, Burn, Sponge, Blur and Sharpen against strokes Photoshop 28.1 painted with the same settings (measurement batch
// M7): the commands run on pixels sampled from its sheets, and the result is compared with its own. The files are kept
// outside git: `PCENGINE_M7_DIR`, default `ps-measure/M7-retouch` in `PHOTOCRAFT_FIXTURES` or in the
// PhotoCraftNative-Fixtures folder beside the repository; without them this test is skipped. `RetouchDabTests` holds a few
// of the same numbers.
// New in the port; no photocraft counterpart.

import Foundation
import PCDocument
@testable import PCEngine
import PCFoundation
import Testing

@Suite struct RetouchOracleTests {
    struct Case: Decodable, Sendable {
        var id, name, sheet, mode, command: String
        var bits, channels, width, height, dabs, before, after: Int
        var params: JSONValue, lines: [[[Double]]], check: [Int]
    }
    static let directory: URL? = {
        let d = EffectOrderOracleTests.folder("PCENGINE_M7_DIR", "M7-retouch")
        return d.flatMap { FileManager.default.fileExists(atPath: $0.appendingPathComponent("oracle.json").path) ? $0 : nil }
    }()
    static let cases: [String: [Case]] = {
        guard let d = directory, let data = try? Data(contentsOf: d.appendingPathComponent("oracle.json")),
              let all = try? JSONDecoder().decode([Case].self, from: data) else { return [:] }
        return Dictionary(grouping: all, by: \.sheet)
    }()
    static let pixels: [Float] = {
        guard let d = directory, let data = try? Data(contentsOf: d.appendingPathComponent("oracle.bin")) else { return [] }
        return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }()

    /// The most a stroke may differ, in 8-bit levels: on average over its pixels, and anywhere.
    static func limits(_ c: Case, ownChange: Float) -> (mean: Float, largest: Float) {
        // Protect Detail is an approximation: at worst (four dabs on one spot) half of Photoshop's own change.
        if c.command == "paint.sharpen" && c.params["protectDetail"] == true { return (0.1 + ownChange / 2, 255) }
        // Photoshop's soft tip fades more slowly than ours and reaches past its size, whatever the tool; hard tips differ
        // along their rim.
        if c.sheet == "control" { return (0.1 + ownChange * 0.55, 13) }
        if c.sheet == "clicks8" { return (0.15, 10) }
        // Along the edge of a see-through area.
        if c.sheet == "falpha8" { return (0.3, 28) }
        switch c.name {
        // The table between its colours, and Photoshop's own 8-bit rounding of colours that reach the gamut's edge.
        case let n where n.contains("-sponge-sat-on-"): return (0.6, 6)
        case "s8-sponge-sat-off-100", "s8-sponge-sat-off-50": return (0.6, 9.1)
        case let n where n.contains("-sponge-des-on-"): return (0.6, 3)
        // Rounded to 8 bits dab by dab.
        case let n where n.hasPrefix("f8-") && c.dabs > 1: return (0.6, 5.1)
        default: return (0.65, 2.05)
        }
    }

    @Test(.enabled(if: directory != nil, "Photoshop batch M7 not present (set PHOTOCRAFT_FIXTURES or PCENGINE_M7_DIR)"), arguments: cases.keys.sorted())
    func matchesPhotoshop(_ sheet: String) throws {
        for c in try #require(Self.cases[sheet]) {
            let count = c.width * c.height * c.channels
            let before = Array(Self.pixels[c.before..<c.before + count]), after = Array(Self.pixels[c.after..<c.after + count])
            let ours = try paint(c, before)
            // A transparent sheet's colours are stored multiplied by its alpha.
            let alpha = c.mode == "rgb" && c.channels == 4
            var sum: Float = 0, worst: Float = 0, own: Float = 0, at = (0, 0, 0), n: Float = 0
            for y in c.check[1]..<c.check[3] {
                for x in c.check[0]..<c.check[2] {
                    let i = y * c.width + x
                    for ch in 0..<c.channels {
                        let got = ours[i * (alpha ? 4 : c.channels + 1) + ch] * (alpha && ch < 3 ? ours[i * 4 + 3] : 1)
                        let d = abs(got - after[i * c.channels + ch]) * 255
                        sum += d; n += 1
                        own += abs(before[i * c.channels + ch] - after[i * c.channels + ch]) * 255
                        if d > worst { worst = d; at = (x, y, ch) }
                    }
                }
            }
            let limit = Self.limits(c, ownChange: own / n)
            if ProcessInfo.processInfo.environment["PCENGINE_M7_PRINT"] != nil {
                print("M7", c.name, String(format: "mean %.2f largest %.1f own %.2f at", sum / n, worst, own / n), at)
            }
            #expect(sum / n <= limit.mean && worst <= limit.largest, "\(c.name): mean \(sum / n), largest \(worst) at \(at); Photoshop's own change \(own / n)")
        }
    }

    /// The case's strokes painted by its command on `before`; the layer's pixels, alpha last.
    func paint(_ c: Case, _ before: [Float]) throws -> [Float] {
        let s = Session()
        try s.execute("file.new", ["width": .int(c.width), "height": .int(c.height), "depth": .int(c.bits), "mode": .string(c.mode), "background": "transparent"])
        let box = PixelRect(x: 0, y: 0, width: c.width, height: c.height)
        try s.edit("Pixels") { doc, layer in
            _ = doc.withRaster(of: layer!) { surface in
                var data: [Float] = []
                for i in 0..<c.width * c.height {
                    let p = before[i * c.channels..<(i + 1) * c.channels]
                    if c.mode == "rgb" && c.channels == 4 {
                        let a = p.last!
                        data += p.dropLast().map { a > 0 ? $0 / a : 0 } + [a]
                    } else { data += p + [1] }
                }
                surface.writeRegion(box, data)
            }
        }
        for line in c.lines { try s.execute(c.command, c.params.setting("points", .array(line.map { .array($0.map { .number($0) }) }))) }
        return s.active!.doc.layer(s.active!.activeLayer!)!.rasterSurface!.readRegion(box)
    }
}
