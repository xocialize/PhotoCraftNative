// Smudge as Photoshop 28.1 smears (AB-T-0826): a dab on every pixel of the path whatever Spacing says, which picks the
// colour up before it lays its own down. The distances were measured there; `SmudgeOracleTests` compares whole strokes.
// The colour, transparency and Finger Painting rows are photocraft's measurements (its issue #12956).

import Foundation
import PCDocument
@testable import PCEngine
import PCFoundation
import PCPaint
import Testing

@Suite struct SmudgeTests {
    static let black: [Float] = [0, 0, 0, 1], white: [Float] = [1, 1, 1, 1]

    /// A document with `fills` on its only layer (transparent when `clear`).
    static func session(_ w: Int, _ h: Int, depth: Double = 16, clear: Bool = false, _ fills: [(PixelRect, [Float])]) throws -> Session {
        let s = Session()
        try s.execute("file.new", ["width": .number(Double(w)), "height": .number(Double(h)), "depth": .number(depth), "background": clear ? "transparent" : "white"])
        let id = try #require(s.active?.activeLayer)
        try s.edit("Picture") { doc, _ in doc.withRaster(of: id) { r in for (b, c) in fills { r.fillRect(b, c) } } }
        return s
    }
    static func pixels(_ s: Session, _ r: PixelRect) throws -> [SIMD4<Float>] {
        guard let st = s.active, let id = st.activeLayer, case .raster(let sf) = st.doc.layer(id)?.content else { throw EngineError.noDocument }
        return sf.readRGBA(r)
    }
    static func row(_ s: Session, _ y: Int, _ w: Int) throws -> [SIMD4<Float>] { try pixels(s, PixelRect(x: 0, y: y, width: w, height: 1)) }

    /// How far past a black and white edge a smear is half faded, and how wide it is 5 px past the edge (where it is half
    /// as dark as its middle): Photoshop's, in pixels.
    static let measured: [(size: Double, hardness: Double, strength: Double, half: Double, width: Int)] = [
        (20, 100, 25, 5.8, 14), (20, 100, 50, 18.9, 18), (20, 100, 75, 57.3, 20), (20, 0, 50, 10.6, 12), (20, 0, 80, 44.2, 18),
        (80, 0, 25, 14.9, 52), (80, 0, 50, 46.2, 76), (80, 0, 80, 185.4, 94), (80, 0, 100, 440.8, 108), (80, 50, 50, 70.5, 80),
        (80, 100, 25, 25.8, 78), (80, 100, 50, 79.0, 80), (80, 100, 80, 315.4, 80), (80, 100, 100, 439.2, 82),
        (200, 0, 50, 117.1, 226), (200, 100, 50, 200.0, 200),
    ]

    @Test(arguments: measured.indices)
    func smearsAsFarAsPhotoshop(_ i: Int) throws {
        let m = Self.measured[i], back = max(50, (1.3 * m.size).rounded()), edge = Int(back + m.size) + 10
        let run = m.size == 20 ? 160 : m.size == 80 ? 400 : 600, h = 2 * (Int((0.8 * m.size).rounded()) + 12), w = edge + run + Int(m.size)
        let s = try Self.session(w, h, [(PixelRect(x: 0, y: 0, width: edge, height: h), Self.black)])
        try s.execute("paint.smudge", ["points": [[.number(Double(edge) - back), .number(Double(h / 2))], [.number(Double(edge + run)), .number(Double(h / 2))]],
                                       "size": .number(m.size), "hardness": .number(m.hardness), "strength": .number(m.strength), "smoothing": false])
        let line = try Self.row(s, h / 2, w).map { Double($0.x) }
        let x = try #require((edge - 5..<w).first { line[$0] >= 0.502 })
        let half = Double(x - edge) - (line[x] - 0.502) / (line[x] - line[x - 1])
        #expect(abs(half - m.half) < max(1, m.half * 0.01), "\(m): half faded after \(half) px")
        let column = try Self.pixels(s, PixelRect(x: edge + 5, y: 0, width: 1, height: h)).map { 1 - Double($0.x) }
        let wide = column.filter { $0 >= column[h / 2] / 2 }.count
        #expect(abs(wide - m.width) <= 4, "\(m): \(wide) px wide")
    }

    /// Photoshop's Smudge pays Spacing no heed: 1 to 50 % gave the same picture here, and 1000 % in photocraft's #2140.
    @Test func spacingChangesNothing() throws {
        func run(_ settings: Float, _ spacing: JSONValue?) throws -> [SIMD4<Float>] {
            let s = try Self.session(160, 60, [(PixelRect(x: 0, y: 0, width: 60, height: 60), [1, 0, 0, 1])])
            s.tools.brush.spacing = settings
            var p: JSONValue = ["points": [[40, 30], [90, 34], [120, 20]], "size": 24, "hardness": 60, "strength": 70, "smoothing": false]
            if let spacing { p = p.setting("spacing", spacing) }
            try s.execute("paint.smudge", p)
            return try Self.pixels(s, PixelRect(x: 0, y: 0, width: 160, height: 60))
        }
        let base = try run(0.25, nil)
        #expect(base[30 * 160 + 64].y < 0.9, "it smears")
        for (a, b) in [(0.01, nil), (10, nil), (0.25, 1), (0.25, 50), (0.25, 1000)] as [(Float, JSONValue?)] { #expect(try run(a, b) == base, "\(a), \(String(describing: b))") }
    }

    /// Scattering and Shape Dynamics change from dab to dab, so there Spacing still counts (not measured in Photoshop).
    @Test func spacingStillCountsWhereDabsVary() throws {
        func run(_ spacing: Float, scatter: Bool) throws -> [SIMD4<Float>] {
            let s = try Self.session(160, 60, [(PixelRect(x: 0, y: 0, width: 60, height: 60), Self.black)])
            s.tools.brush.spacing = spacing
            if scatter { s.tools.brush.scattering.enabled = true; s.tools.brush.scattering.scatter.jitter = 0.5 } else {
                s.tools.brush.shapeDynamics.enabled = true; s.tools.brush.shapeDynamics.size.jitter = 0.5
            }
            try s.execute("paint.smudge", ["points": [[40, 30], [120, 30]], "size": 24, "hardness": 60, "strength": 70, "smoothing": false])
            return try Self.pixels(s, PixelRect(x: 0, y: 0, width: 160, height: 60))
        }
        for scatter in [true, false] { #expect(try run(0.05, scatter: scatter) != run(0.5, scatter: scatter)) }
    }

    @Test func aClickChangesNothing() throws {
        for depth in [8.0, 16] {
            let s = try Self.session(80, 60, depth: depth, clear: true, [(PixelRect(x: 0, y: 0, width: 40, height: 60), [0.9, 0.3, 0.1, 1])])
            let box = PixelRect(x: 0, y: 0, width: 80, height: 60), before = try Self.pixels(s, box)
            try s.execute("paint.smudge", ["points": [[41, 30]], "size": 30, "hardness": 0, "strength": 50])
            #expect(try Self.pixels(s, box) == before)
        }
    }

    /// Out of an opaque red square into nothing, 20 px hard at 50 %. The value at 126 is 9 off, the others within 3: in
    /// Photoshop an opaque smear reads 40 there, and alpha fades as an opaque one does (`everyKindOfPixelSmearsAlike`).
    @Test func transparencyFadesAsInPhotoshop() throws {
        let s = try Self.session(260, 80, depth: 8, clear: true, [(PixelRect(x: 0, y: 0, width: 100, height: 80), [1, 0, 0, 1])])
        try s.execute("paint.smudge", ["points": [[50, 40], [150, 40]], "size": 20, "hardness": 100, "strength": 50, "smoothing": false])
        let line = try Self.row(s, 40, 260)
        for (x, a) in [(102, 254), (106, 252), (110, 239), (114, 200), (118, 138), (122, 77), (126, 44), (130, 17), (135, 3)] as [(Int, Float)] {
            #expect(abs(line[x].w * 255 - a) <= 10, "\(x): \(line[x].w * 255), Photoshop \(a)")
            if line[x].w > 0.02 { #expect(line[x].x > 0.99 && line[x].y < 0.01, "red stays red at \(x): \(line[x])") }
        }
    }

    /// One smear on colour, on transparency, in grayscale, CMYK and on a layer mask: the same fade.
    @Test func everyKindOfPixelSmearsAlike() throws {
        func run(_ mode: String, clear: Bool = false, mask: Bool = false) throws -> [Float] {
            let s = Session(), box = PixelRect(x: 0, y: 0, width: 200, height: 60)
            try s.execute("file.new", ["width": 200, "height": 60, "depth": 16, "mode": .string(mode), "background": clear ? "transparent" : "white"])
            let id = try #require(s.active?.activeLayer), left = PixelRect(x: 0, y: 0, width: 80, height: 60)
            var p: JSONValue = ["points": [[40, 30], [130, 32]], "size": 24, "hardness": 40, "strength": 60, "smoothing": false]
            if mask {
                try s.execute("layer.layerMask.revealAll")
                try s.edit("Mask") { doc, _ in _ = doc.updateLayer(id) { l in if var m = l.mask { m.surface.fillRect(left, [0]); l.mask = m } } }
                p = p.setting("target", "mask")
            } else {
                let dark: [Float] = mode == "gray" ? [0, 1] : mode == "cmyk" ? [0, 0, 0, 0, 1] : [0, 0, 0, 1]
                try s.edit("Picture") { doc, _ in doc.withRaster(of: id) { r in
                    // CMYK's channels are set directly: cyan alone tells the two sides apart.
                    r.fillRect(left, mode == "cmyk" ? [0, 1, 1, 1, 1] : dark)
                    if mode == "cmyk" { r.fillRect(PixelRect(x: 80, y: 0, width: 120, height: 60), [1, 1, 1, 1, 1]) }
                } }
            }
            try s.execute("paint.smudge", p)
            let layer = try #require(s.active?.doc.layer(id))
            if mask { return try #require(layer.mask).surface.readRegion(box) }
            guard case .raster(let sf) = layer.content else { throw EngineError.noDocument }
            let n = sf.format.channels, v = sf.readRegion(box)
            return stride(from: clear ? n - 1 : 0, to: v.count, by: n).map { clear ? 1 - v[$0] : v[$0] }
        }
        let rgb = try run("rgb")
        #expect(rgb[30 * 200 + 85] < 0.2 && rgb[30 * 200 + 79] == 0 && rgb[30 * 200 + 190] == 1)
        for (name, other) in [("transparency", try run("rgb", clear: true)), ("gray", try run("gray")), ("transparent gray", try run("gray", clear: true)), ("CMYK", try run("cmyk")), ("mask", try run("rgb", mask: true))] {
            // A mask may be kept in 8 bits.
            let most = zip(rgb, other).map { abs($0 - $1) }.max() ?? 1
            #expect(other.count == rgb.count && most < (name == "mask" ? 0.6 / 255 : 2.0 / 65535), "\(name): \(most * 255)")
        }
    }

    /// Red into blue, 20 px hard at 50 %.
    @Test func coloursMixAsInPhotoshop() throws {
        let c = { (r: Float, g: Float, b: Float) in [r / 255, g / 255, b / 255, 1] }
        let s = try Self.session(260, 80, depth: 8, [(PixelRect(x: 0, y: 0, width: 100, height: 80), c(200, 40, 40)), (PixelRect(x: 100, y: 0, width: 160, height: 80), c(40, 40, 200))])
        try s.execute("paint.smudge", ["points": [[50, 40], [150, 40]], "size": 20, "hardness": 100, "strength": 50, "smoothing": false])
        let line = try Self.row(s, 40, 260)
        for (x, r, b) in [(100, 200, 40), (110, 191, 48), (120, 108, 133), (130, 49, 191), (140, 42, 197), (155, 41, 200)] as [(Int, Float, Float)] {
            #expect(abs(line[x].x * 255 - r) <= 6 && abs(line[x].y * 255 - 40) <= 1 && abs(line[x].z * 255 - b) <= 6, "\(x): \(line[x] * 255)")
        }
    }

    /// Finger Painting starts with the foreground colour, which overlapping dabs don't deepen.
    @Test func fingerPaintingLaysAnEvenStart() throws {
        for strength in [50.0, 100] {
            let s = try Self.session(260, 80, depth: 8, [])
            try s.execute("tools.setColors", ["foreground": "#00a000"])
            try s.execute("paint.smudge", ["points": [[50, 40], [150, 40]], "size": 20, "hardness": 100, "strength": .number(strength), "fingerPainting": true, "smoothing": false])
            let line = try Self.row(s, 40, 260).map { $0 * 255 }
            if strength == 100 {
                for x in 42..<158 { #expect(line[x].x < 1 && abs(line[x].y - 160) < 1, "\(x): \(line[x])") }
            } else {
                for x in 42..<62 { #expect(abs(line[x].x - 127) <= 4 && abs(line[x].y - 207) <= 4, "\(x): \(line[x])") }
                #expect(line.allSatisfy { $0.y - $0.x <= 84 }, "nowhere greener than it starts")
                #expect(line[95].x >= 245, "faded by 45 px: \(line[95])")
            }
        }
    }

    /// The same smear drawn live in pieces and in one go, with and without transparency, for brushes of several kinds.
    @Test(arguments: [0, 1, 2, 3, 4, 5])
    func liveMatchesTheCommand(_ kind: Int) throws {
        func make() throws -> Session {
            let s = try Self.session(420, 260, depth: kind == 1 ? 8 : 16, clear: true,
                                     [(PixelRect(x: 20, y: 20, width: 150, height: 200), [0.9, 0.3, 0.1, 1]), (PixelRect(x: 200, y: 40, width: 60, height: 180), [0, 0.2, 0.8, 0.5])])
            if kind == 2 { s.tools.brush.scattering.enabled = true; s.tools.brush.scattering.scatter.jitter = 0.4 }
            if kind == 3 { s.tools.brush.pressureSize = true }
            if kind == 4 { s.tools.brush.noise = true }
            return s
        }
        // The last runs in and out over the canvas's edges.
        let pts: [StrokePoint] = (0..<60).map { i in
            let t = Double(i), wave = sin(t / 9)
            if kind == 5 { return StrokePoint(-20 + 8 * t, 130 + 150 * wave, 1) }
            return StrokePoint(60.3 + 5.1 * t, 130.7 + 60 * wave, kind == 3 ? 0.4 + 0.5 * Float(i % 20) / 20 : 1)
        }
        let params: JSONValue = ["size": kind == 0 ? 180 : 40, "hardness": 30, "strength": 65, "smoothing": false]
        func json(_ p: ArraySlice<StrokePoint>) -> JSONValue { .array(p.map { [.number($0.x), .number($0.y), .number(Double($0.pressure))] }) }
        let a = try make(), b = try make(), box = PixelRect(x: 0, y: 0, width: 420, height: 260)
        try a.execute("paint.smudge", params.setting("points", json(pts[...])))
        var live = try LiveRetouchStroke.begin(b, "paint.smudge", params.setting("points", json(pts[0..<1])))
        var at = 1
        for n in [1, 3, 7, 2, 20, 26] { try live.push(Array(pts[at..<at + n])); at += n }
        #expect(at == pts.count)
        try LiveRetouchStroke.offer(b, live)
        #expect(try b.execute("paint.smudge", params.setting("points", json(pts[...])))["fromLive"] == true)
        #expect(try Self.pixels(a, box) == Self.pixels(b, box))
    }
}
