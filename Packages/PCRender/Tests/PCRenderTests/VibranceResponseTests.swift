// Vibrance's newer method, Temperature and Tint (`VibranceResponse`). New in the port; the single sliders' tables are
// photocraft's.
//
// The first suite runs anywhere. The second compares with Photoshop 28.1's own pictures, kept outside git: `PCRENDER_M9_DIR`,
// default `ps-measure/M9-vibrance` in the fixtures (its README.md says how they were made). `PCRENDER_M1_LOG=1` prints every fit.

import Foundation
import simd
import Testing
import PCDocument
import PCFoundation
@testable import PCRender

@Suite struct VibranceResponseTests {
    typealias V = Adjustment.Vibrance

    static func through(_ v: V, _ c: SIMD3<Float>, depth: SampleType = .u8, mode: ColorMode = .rgb) -> SIMD3<Float> {
        var b = RGBABuffer(transparent: PixelRect(x0: 0, y0: 0, x1: 1, y1: 1))
        b.px[0] = SIMD4(c, 1)
        PreparedAdjustment(.vibrance(v), transfer: Transfer.forDocument(mode: mode, depth: depth), depth: depth, mode: mode).apply(to: &b)
        return SIMD3(b.px[0].x, b.px[0].y, b.px[0].z)
    }
    static func levels(_ c: SIMD3<Float>) -> SIMD3<Float> { (c * 255).rounded(.toNearestOrAwayFromZero) }
    static func rgb(_ r: Float, _ g: Float, _ b: Float) -> SIMD3<Float> { SIMD3(r, g, b) / 255 }

    @Test func theTablesAreInTheBundle() throws {
        let m = try #require(VibranceResponse.measured)
        #expect(m.runs.map(\.tables.count) == [17, 8, 17, 8, 10, 10, 10, 10] && m.sliderPairs.count == 50 && m.tonePairs.count == 36)
        #expect(m.cooled.map(\.tints) == [[8, 16, 20, 25, 50, 100], [25, 32, 40, 50], [25, 50, 57, 65, 72, 100], [25, 50, 75, 88, 100]])
        let last = try #require(m.cooled.last?.tables[3])
        #expect(last.start + 33 * 33 * 33 * 3 == m.bytes.count)
    }

    /// Colours read from Photoshop's pictures: a single slider, both, Temperature with Tint.
    @Test func photoshopsColours() {
        let soft = Self.rgb(192, 128, 128), grey = Self.rgb(128, 128, 128)
        #expect(Self.levels(Self.through(V(vibrance: 50, useLegacy: false), soft)) == SIMD3(196, 126, 126))
        #expect(Self.levels(Self.through(V(saturation: -100, useLegacy: false), Self.rgb(255, 0, 0))) == SIMD3(133, 133, 133))
        #expect(Self.levels(Self.through(V(vibrance: 50, saturation: 50, useLegacy: false), soft)) == SIMD3(214, 113, 113))
        #expect(Self.levels(Self.through(V(vibrance: -50, saturation: 50, useLegacy: false), soft)) == SIMD3(180, 130, 130))
        #expect(Self.levels(Self.through(V(temperature: 25, tint: -25, useLegacy: false), grey)) == SIMD3(167, 160, 122))
        // Photoshop's own: under strong cooling blue falls as the tint goes to magenta, and the picture turns olive or green.
        #expect(Self.levels(Self.through(V(temperature: -75, tint: 32, useLegacy: false), grey)) == SIMD3(142, 160, 255))
        #expect(Self.levels(Self.through(V(temperature: -75, tint: 40, useLegacy: false), grey)) == SIMD3(100, 154, 200))
        #expect(Self.levels(Self.through(V(temperature: -75, tint: 50, useLegacy: false), grey)) == SIMD3(110, 156, 0))
        #expect(Self.levels(Self.through(V(temperature: -50, tint: 50, useLegacy: false), grey)) == SIMD3(133, 144, 255))
        #expect(Self.levels(Self.through(V(temperature: -50, tint: 100, useLegacy: false), grey)) == SIMD3(137, 128, 0))
    }

    @Test func greysStayGreyWithoutTemperatureAndTint() {
        for (v, s) in [(50, 0), (-70, 0), (0, 35), (0, -60), (37, 62), (-37, 62), (80, -40), (-80, -15)] as [(Float, Float)] {
            for l in [0, 3, 60, 128, 201, 252, 255] as [Float] {
                let o = Self.through(V(vibrance: v, saturation: s, useLegacy: false), Self.rgb(l, l, l)) * 255
                #expect(simd_reduce_max(simd_abs(o - SIMD3(repeating: l))) < 0.51, "Vibrance \(v) Saturation \(s) on \(l): \(o)")
            }
        }
    }

    /// The older method is untouched, and so are the documents the tables don't cover.
    @Test func theOlderFormulaWhereItBelongs() {
        let c = SIMD3<Float>(0.7, 0.35, 0.2)
        let tr = Transfer.forDocument(mode: .rgb, depth: .u8)
        #expect(Self.through(V(vibrance: 60, saturation: 20), c) == AdjustMath.vibrancePixel(c, 0.6, 0.2, tr, 1))
        #expect(Self.through(V(vibrance: 60, saturation: 20, useLegacy: false), c) != AdjustMath.vibrancePixel(c, 0.6, 0.2, tr, 1))
        for (depth, mode) in [(SampleType.f32, ColorMode.rgb), (.u8, .cmyk), (.u8, .lab), (.u16, .grayscale)] {
            let newer = Self.through(V(vibrance: 60, saturation: 20, temperature: 40, tint: 10, useLegacy: false), c, depth: depth, mode: mode)
            #expect(newer == Self.through(V(vibrance: 60, saturation: 20), c, depth: depth, mode: mode), "\(mode) \(depth)")
        }
    }

    /// Use Legacy keeps Temperature and Tint: they come first, then the older formula.
    @Test func temperatureBeforeTheOlderFormula() {
        let c = Self.rgb(200, 88, 104), tr = Transfer.forDocument(mode: .rgb, depth: .u8)
        let warm = Self.through(V(temperature: 50), c)
        #expect(warm != c)
        #expect(Self.through(V(vibrance: 50, temperature: 50), c) == AdjustMath.vibrancePixel(warm, 0.5, 0, tr, 1))
    }

    /// Moving a slider by one never jumps, over the zeros and the measured values, where the way of filling in changes.
    /// 0 stands for the single sliders and for Temperatures and Tints near the line where blue falls.
    @Test(arguments: [-100, -60, -30, -5, 0, 5, 30, 60, 100] as [Float])
    func aSliderMovesSmoothly(_ fixed: Float) throws {
        let m = try #require(VibranceResponse.measured), n = VibranceResponse.size
        let nodes = [(28, 22, 18), (8, 24, 8), (15, 22, 28), (28, 8, 8), (11, 11, 25), (16, 16, 16), (32, 0, 0), (24, 16, 16)].map { ($0.2 * n + $0.1) * n + $0.0 }
        /// The distance from the line where blue falls. Photoshop's own goes 40 to 50 levels a Tint there, and steeper at its end.
        func past(_ s: SIMD4<Float>) -> Float { s.x < 0 && s.y > 0 ? s.y - VibranceResponse.line(s.x) : -100 }
        func sweep(_ name: String, _ at: (Float) -> SIMD4<Float>) {
            var worst: Float = 0, place: Float = 0, what = "", steepest: Float = 0
            var last: [SIMD3<Float>]?
            for x in stride(from: -100, through: 100, by: 1) as StrideThrough<Float> {
                let now = nodes.map { m.entry(at(x), $0) }
                if let last { for (a, b) in zip(last, now) { let d = simd_reduce_max(simd_abs(a - b)) * 255; if (-10...5).contains(past(at(x))) { steepest = max(steepest, d / max(abs(past(at(x)) - past(at(x - 1))), 1)) } else if d > worst { (worst, place, what) = (d, x, "\(a * 255) to \(b * 255)") } } }
                last = now
            }
            M1.say("sweep \(name): largest step \(worst) at \(place), \(what); in the fall \(steepest)")
            // The largest are a nearly black channel reaching 0 beside a bright one (20 levels there are 0.7 % of the light).
            #expect(worst < 24, "\(name): \(worst) levels at \(place)")
            #expect(steepest < 140, "\(name): \(steepest) levels a Tint in the fall")
        }
        // Temperature, Tint, Vibrance, Saturation.
        if fixed == 0 {
            sweep("Saturation alone") { SIMD4(0, 0, 0, $0) }
            sweep("Vibrance alone") { SIMD4(0, 0, $0, 0) }
            for t in [-90, -75, -50, -40, -25, -15] as [Float] { sweep("Tint, Temperature \(t)") { SIMD4(t, $0, 0, 0) } }
            for i in [15, 20, 45, 75, 90] as [Float] { sweep("Temperature, Tint \(i)") { SIMD4($0, i, 0, 0) } }
        } else {
            sweep("Vibrance, Saturation \(fixed)") { SIMD4(0, 0, $0, fixed) }
            sweep("Saturation, Vibrance \(fixed)") { SIMD4(0, 0, fixed, $0) }
            sweep("Tint, Temperature \(fixed)") { SIMD4(fixed, $0, 0, 0) }
            sweep("Temperature, Tint \(fixed)") { SIMD4($0, fixed, 0, 0) }
        }
    }

    /// A dark green's red and blue reach 0 between Saturation 15 and 25: without a jump, also just below Vibrance 0.
    @Test func aChannelRunsOutEvenly() throws {
        let m = try #require(VibranceResponse.measured), n = VibranceResponse.size, green = (8 * n + 24) * n + 8
        for v in [-2, -5, -8, -10] as [Float] {
            let red = (10...30).map { m.entry(SIMD4(0, 0, v, Float($0)), green).x }
            for (a, b) in zip(red, red.dropFirst()) {
                #expect(b <= a && ColorConvert.srgbToLinear(a) - ColorConvert.srgbToLinear(b) < 0.005, "Vibrance \(v): \(red.map { ($0 * 255).rounded() })")
            }
        }
    }

    /// Where blue falls under strong cooling: along one line, at every Temperature, within a few steps of Tint and never back up.
    @Test func blueFallsAlongTheLine() throws {
        let m = try #require(VibranceResponse.measured), n = VibranceResponse.size, grey = (16 * n + 16) * n + 16
        for t in stride(from: -100, through: -20, by: 5) as StrideThrough<Float> {
            let blue = (0...100).map { m.entry(SIMD4(t, Float($0), 0, 0), grey).z * 255 }
            let line = VibranceResponse.line(t), before = Int(line - 9), after = Int((line + 4).rounded(.up))
            #expect(blue[before] > 240, "Temperature \(t), Tint \(before): \(blue[before])")
            if after <= 100 { for i in after...100 { #expect(blue[i] < 2, "Temperature \(t), Tint \(i): \(blue[i])") } }
            for i in before..<min(after, 100) { #expect(blue[i + 1] <= blue[i] + 0.5, "Temperature \(t), Tint \(i) to \(i + 1): \(blue[i]) to \(blue[i + 1])") }
        }
    }

    /// One entry is the table's.
    @Test func entriesAreTheTables() throws {
        let m = try #require(VibranceResponse.measured)
        for (v, s) in [(V(vibrance: -40, saturation: 35, useLegacy: false), SIMD4<Float>(0, 0, -40, 35)), (V(temperature: 12, tint: -30, useLegacy: false), SIMD4(12, -30, 0, 0))] {
            let t = try #require(VibranceResponse.table(for: v))
            for i in stride(from: 0, to: 33 * 33 * 33, by: 997) { #expect(m.entry(s, i) == SIMD3(t[i * 3], t[i * 3 + 1], t[i * 3 + 2])) }
        }
    }

    /// CPU and Metal agree, alone and over every way the table is made.
    @Test func cpuAndMetal() {
        for depth in [SampleType.u8, .u16] {
            for v in [V(vibrance: 63, useLegacy: false), V(vibrance: -40, saturation: 35, useLegacy: false), V(vibrance: 20, saturation: 45, temperature: 12, tint: -30, useLegacy: false),
                      V(vibrance: 55, saturation: -10, temperature: -20), V(useLegacy: false), V(vibrance: 30, saturation: 10)] {
                var d = DT.docWhite(32, 32, depth: depth)
                let format = PixelFormat(mode: .rgb, sample: depth, alpha: true)
                var s = Surface(format: format)
                var data: [Float] = []
                for i in 0..<1024 {
                    let c = SIMD3<Float>(Float(i % 32), Float(i / 32), Float(i * 7 % 32)) / 31
                    data += [c.x, c.y, c.z, 1]
                }
                s.writeRegion(d.bounds, data)
                d.layers.append(Layer.raster("c", surface: s))
                d.layers.append(DT.adjustment(.vibrance(v)))
                _ = DT.render(d, tol: M1.flip, name: "vibrance-\(depth)-\(v)")
            }
        }
    }
}

enum M9 {
    static let dir = Fixtures.directory("PCRENDER_M9_DIR", default: "ps-measure/M9-vibrance")
    static func image(_ id: String) throws -> M1.Image { try M1.image("tif/\(id).tif", root: dir) }

    /// Our picture of `v` over the picture `base`, against Photoshop's `id`: the average and the 99th percentile in levels.
    static func compare(_ id: String, _ v: Adjustment.Vibrance, over base: M1.Image) throws -> (mean: Float, most: Float) {
        let ps = try image(id)
        var d = M1.document(base)
        d.layers.append(DT.adjustment(.vibrance(v)))
        let ours = DT.render(d, tol: M1.flip, name: id)
        var off: [Float] = []
        for y in 0..<ps.h { for x in 0..<ps.w {
            let o = ours.get(Int32(x), Int32(y))
            off.append(simd_reduce_max(simd_abs(simd_clamp(SIMD3(o.x, o.y, o.z), .zero, .one) - ps.rgb(x, y))) * 255)
        } }
        off.sort()
        let r = (off.reduce(0, +) / Float(off.count), off[off.count * 99 / 100])
        M1.say("\(id): mean \(r.0) 99% \(r.1) worst \(off.last!)")
        return r
    }
}

@Suite(.enabled(if: M9.dir != nil, "measurement batch M9 not present (set PHOTOCRAFT_FIXTURES or PCRENDER_M9_DIR)"))
struct PhotoshopVibranceTests {
    typealias V = Adjustment.Vibrance
    static let base = Result { try M9.image("none-rgb8") }
    static let base16 = Result { try M9.image("none-rgb16") }
    static let grid = Result { try M9.image("none-grid33") }

    /// One slider, at measured values and at 75, which photocraft's tables only have for the negative side.
    @Test(arguments: [("new8-v100-s0", 100, 0), ("new8-v75-s0", 75, 0), ("new8-v50-s0", 50, 0), ("new8-v10-s0", 10, 0), ("new8-v-10-s0", -10, 0), ("new8-v-50-s0", -50, 0),
                      ("new8-v-100-s0", -100, 0), ("new8-v0-s100", 0, 100), ("new8-v0-s75", 0, 75), ("new8-v0-s25", 0, 25), ("new8-v0-s-50", 0, -50), ("new8-v0-s-100", 0, -100)] as [(String, Float, Float)])
    func oneSlider(_ id: String, _ v: Float, _ s: Float) throws {
        let f = try M9.compare(id, V(vibrance: v, saturation: s, useLegacy: false), over: Self.base.get())
        #expect(f.mean < 1 && f.most < 12, "\(id): \(f)")
    }

    @Test(arguments: [("new16-v100-s0", 100, 0), ("new16-v-50-s0", -50, 0), ("new16-v0-s50", 0, 50), ("new16-v50-s50", 50, 50)] as [(String, Float, Float)])
    func sixteenBits(_ id: String, _ v: Float, _ s: Float) throws {
        let f = try M9.compare(id, V(vibrance: v, saturation: s, useLegacy: false), over: Self.base16.get())
        #expect(f.mean < 1 && f.most < 12, "\(id): \(f)")
    }

    @Test(arguments: [(100, 100), (50, 50), (25, 10), (10, 80), (-50, 50), (-100, 100), (-50, -50), (100, -50), (50, -50), (30, -60)] as [(Float, Float)])
    func bothSliders(_ v: Float, _ s: Float) throws {
        let id = "both8-v\(Int(v))-s\(Int(s))"
        let f = try M9.compare(id, V(vibrance: v, saturation: s, useLegacy: false), over: Self.base.get())
        #expect(f.mean < 1.5 && f.most < 15, "\(id): \(f)")
    }

    @Test(arguments: [("temp8-v0-s0-temp100", 100, 0), ("temp8-v0-s0-temp25", 25, 0), ("temp8-v0-s0-temp-25", -25, 0), ("temp8-v0-s0-temp-100", -100, 0), ("temp8-v0-s0-tint100", 0, 100),
                      ("temp8-v0-s0-tint-25", 0, -25), ("temp8-v0-s0-tint-100", 0, -100), ("temp8-v0-s0-temp50-tint30", 50, 30)] as [(String, Float, Float)])
    func temperatureAndTint(_ id: String, _ t: Float, _ i: Float) throws {
        let f = try M9.compare(id, V(temperature: t, tint: i, useLegacy: false), over: Self.base.get())
        #expect(f.mean < 1 && f.most < 10, "\(id): \(f)")
    }

    /// Around the line where blue falls. The tables don't know the first three pictures, nor the colours of the fourth.
    @Test func aroundTheLine() throws {
        for (id, t, i, mean, most) in [("flipb-v0-s0-temp-100-tint12", -100, 12, 7, 80), ("flipa-v0-s0-temp-50-tint80", -50, 80, 6, 75), ("flipc-v0-s0-temp-50-tint80", -50, 80, 6, 75),
                                       ("flipc-v0-s0-temp-50-tint65", -50, 65, 1.5, 30)] as [(String, Float, Float, Float, Float)] {
            let f = try M9.compare(id, V(temperature: t, tint: i, useLegacy: false), over: (id.hasPrefix("flipc") ? Self.base16 : Self.grid).get())
            #expect(f.mean < mean && f.most < most, "\(id): \(f)")
        }
    }

    /// A negative Vibrance with a positive Saturation, between the pairs the tables know.
    @Test(arguments: [(-5, 15), (-15, 18), (-35, 35), (-40, 85), (-60, 60), (-85, 40)] as [(Float, Float)])
    func dulled(_ v: Float, _ s: Float) throws {
        let id = "dull-v\(Int(v))-s\(Int(s))-temp0-tint0"
        let f = try M9.compare(id, V(vibrance: v, saturation: s, useLegacy: false), over: Self.grid.get())
        #expect(f.mean < 3.5 && f.most < 65, "\(id): \(f)")
    }

    /// Temperature or Tint with the sliders: they come first, and what they clip the sliders no longer see.
    @Test func temperatureAndTintWithTheSliders() throws {
        for (id, v) in [("temp8-v50-s0-temp50", V(vibrance: 50, temperature: 50, useLegacy: false)), ("temp8-v0-s50-tint-50", V(saturation: 50, tint: -50, useLegacy: false)),
                        ("temp8old-v50-s0-temp50", V(vibrance: 50, temperature: 50))] {
            let f = try M9.compare(id, v, over: Self.base.get())
            #expect(f.mean < 2 && f.most < 25, "\(id): \(f)")
        }
        let f = try M9.compare("file-new-all4", V(vibrance: 40, saturation: 20, temperature: 25, tint: -25, useLegacy: false), over: Self.grid.get())
        #expect(f.mean < 3 && f.most < 32, "all four: \(f)")
    }

    @Test(arguments: [(-100, 0), (-50, -50), (50, 0), (50, 50)] as [(Float, Float)])
    func useLegacy(_ v: Float, _ s: Float) throws {
        let id = "old8-v\(Int(v))-s\(Int(s))"
        let f = try M9.compare(id, V(vibrance: v, saturation: s), over: Self.base.get())
        #expect(f.mean < 0.8 && f.most < 6, "\(id): \(f)")
    }
}
