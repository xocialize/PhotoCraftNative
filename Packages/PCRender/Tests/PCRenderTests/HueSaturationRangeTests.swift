// Port of photocraft-compose (crates/compose/src/adjust/hue_saturation_range_multiply_tests.rs, adjust/tone_tests.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// Hue/Saturation's colour ranges (photocraft #14741): a range's Saturation multiplies the master's
// factor, overlapping ranges add the changes they make to that factor, and a range's Lightness comes
// before the hue and saturation change. Every colour is checked on Metal too.

import Foundation
import Testing
import PCDocument
import PCFoundation
@testable import PCRender

@Suite struct HueSaturationRangeTests {
    static func hueSat(_ master: Float, reds: Float) -> Adjustment {
        var ranges = HueRange.defaults
        ranges[0].saturation = reds
        return .hueSaturation(.init(saturation: master, ranges: ranges))
    }

    static func run(_ adj: Adjustment, _ c: SIMD3<Float>, depth: SampleType = .u8) -> SIMD3<Float> {
        PhotocraftAdjustmentChecksTests.apply(adj, c, depth: depth)
    }

    static func levels(_ c: SIMD3<Float>) -> SIMD3<Float> { (c * 255).rounded(.toNearestOrAwayFromZero) }

    static func within(_ got: SIMD3<Float>, _ want: SIMD3<Float>, _ tolerance: Float) -> Bool {
        let d = levels(got) - levels(want)
        return (0..<3).allSatisfy { abs(d[$0]) <= tolerance }
    }

    /// Measured: Master −50 with Reds −50 turns (255, 0, 0) into (159, 95, 95), a quarter of red's
    /// saturation. Adding the two made −100 and grey.
    @Test func masterAndRedsMinusFiftyKeepAQuarterOfRed() {
        let adj = Self.hueSat(-50, reds: -50), red = SIMD3<Float>(1, 0, 0)
        let got = Self.run(adj, red)
        #expect(Self.within(got, SIMD3(159, 95, 95) / 255, 1), "\(Self.levels(got))")
        PhotocraftAdjustmentChecksTests.renderBoth(adj, [red])
    }

    /// The 72-hue ramp of the measurement at HSL saturation 100 % and 50 %: no Reds cell turns grey, and
    /// away from the range's fades every cell has master × range of its saturation.
    @Test func rampCellsTakeTheProductOfBothFactors() {
        let adj = Self.hueSat(-50, reds: -50)
        var cells: [SIMD3<Float>] = []
        for s in [Float(1), 0.5] {
            for step in 0..<72 {
                let deg = Float(step) * 5
                let c = AdjustMath.hslToRGB(deg / 360, s, 0.5)
                cells.append(c)
                let got = Self.run(adj, c)
                let fromRed = min(deg, 360 - deg)
                if fromRed < 45 { #expect((got.max() - got.min()) * 255 >= 8, "hue \(deg) at \(s): \(Self.levels(got)) is grey") }
                if fromRed > 15 && fromRed < 45 { continue }
                let want = AdjustMath.hslToRGB(deg / 360, s * (fromRed <= 15 ? 0.25 : 0.5), 0.5)
                #expect(Self.within(got, want, 2), "hue \(deg) at \(s): \(Self.levels(got)), want \(Self.levels(want))")
            }
        }
        PhotocraftAdjustmentChecksTests.renderBoth(adj, cells)
    }

    /// Raised and mixed settings combine as the same factors applied in turn: +50 doubles the
    /// saturation, −50 halves it, +25 multiplies it by 4/3.
    @Test func raisedAndMixedSettingsMultiplyTheirFactors() {
        func red(_ s: Float) -> SIMD3<Float> { AdjustMath.hslToRGB(0, s, 0.5) }
        let cases: [(Float, Float, Float, Float)] = [(50, -50, 0.4, 0.4), (-50, 50, 0.4, 0.4), (25, 25, 0.3, 0.3 * 16 / 9), (50, 50, 0.4, 1), (-100, 50, 0.4, 0)]
        for (master, reds, s, want) in cases {
            let adj = Self.hueSat(master, reds: reds)
            let got = Self.run(adj, red(s))
            #expect(Self.within(got, red(want), 1), "master \(master), reds \(reds): \(Self.levels(got)), want \(Self.levels(red(want)))")
            PhotocraftAdjustmentChecksTests.renderBoth(adj, [red(s)])
        }
    }

    /// A range alone reaches the saturation step as a master of the same value does, bit for bit, on a
    /// colour inside the range.
    @Test func oneSettingAlonePassesThroughUnchanged() {
        let c = AdjustMath.hslToRGB(2.0 / 360, 0.6, 0.45)
        for depth in [SampleType.u8, .u16, .f32] {
            for v in (-20...20).map({ Float($0) * 5 }) + [99.5, 99.9, -99.9] {
                let range = Self.run(Self.hueSat(0, reds: v), c, depth: depth), master = Self.run(Self.hueSat(v, reds: 0), c, depth: depth)
                #expect((0..<3).allSatisfy { range[$0].bitPattern == master[$0].bitPattern }, "\(depth), \(v): \(range) vs \(master)")
            }
        }
    }

    /// Overlapping ranges add the changes their saturations make to the factor, not their amounts: Cyans
    /// +89 and Blues −92 over the same hues scale a dull blue's saturation about 8 times, where adding the
    /// amounts gave −3 (Photoshop's merged image of psd-tools huesaturation_saturation_rgb.psd).
    @Test func overlappingRangesAddTheirSaturationFactors() {
        var ranges = HueRange.defaults
        ranges[3] = HueRange(saturation: 89, bounds: SIMD4(188, 195, 286, 294))
        ranges[4] = HueRange(saturation: -92, bounds: SIMD4(188, 195, 286, 294))
        let adj = Adjustment.hueSaturation(.init(ranges: ranges))
        let measured: [(SIMD3<Float>, SIMD3<Float>)] = [(SIMD3(117, 132, 155), SIMD3(17, 111, 255)), (SIMD3(72, 76, 94), SIMD3(0, 30, 166))]
        for (input, want) in measured {
            let got = Self.run(adj, input / 255)
            #expect(Self.within(got, want / 255, 1), "\(input): \(Self.levels(got)), want \(want)")
        }
        PhotocraftAdjustmentChecksTests.renderBoth(adj, measured.map { $0.0 / 255 })
    }

    /// A +100 range counts as a large but limited factor where it adds to others: fading in over a −61
    /// range under a −97 master it raises pale greens only slightly ("Hue/Saturation 3" of psd-tools
    /// huesaturation_rgb.psd, Photoshop's merged image).
    @Test func aFullRangeAddsALimitedFactorOverOthers() {
        var ranges = HueRange.defaults
        ranges[3] = HueRange(saturation: -61, bounds: SIMD4(-81, 46, 107, 147))
        ranges[5] = HueRange(saturation: 100, bounds: SIMD4(82, 133, 151, 171))
        let adj = Adjustment.hueSaturation(.init(saturation: -97, ranges: ranges))
        let measured: [(SIMD3<Float>, SIMD3<Float>)] = [(SIMD3(224, 232, 222), SIMD3(221, 237, 217)), (SIMD3(218, 229, 219), SIMD3(205, 242, 208))]
        for (input, want) in measured {
            let got = Self.run(adj, input / 255)
            #expect(Self.within(got, want / 255, 1.5), "\(input): \(Self.levels(got)), want \(want)")
        }
        PhotocraftAdjustmentChecksTests.renderBoth(adj, measured.map { $0.0 / 255 })
    }

    /// Photoshop's own render (psd-tools huesaturation_rgb.psd, "Hue/Saturation 2" over cyans): Cyans lowers
    /// the Lightness by 91 and raises the Saturation by 20, so the cyan is darkened before its saturation
    /// is scaled; the other way round it came out about 10 levels too dark.
    @Test func aRangeLightensBeforeItsHueAndSaturationChange() {
        let ranges = [HueRange(hue: 19, saturation: 14, lightness: 26, bounds: SIMD4(-45, -15, 15, 90)),
                      HueRange(hue: -38, saturation: 93, lightness: 27, bounds: SIMD4(-30, -1, 29, 59)),
                      HueRange.neutral(2),
                      HueRange(hue: -17, saturation: 20, lightness: -91, bounds: SIMD4(135, 165, 195, 225)),
                      HueRange(hue: 38, saturation: -78, lightness: 43, bounds: SIMD4(222, 260, 353, 383)),
                      HueRange(hue: 36, saturation: 0, lightness: -26, bounds: SIMD4(-85, -49, 50, 137))]
        let adj = Adjustment.hueSaturation(.init(hue: -27, lightness: 10, ranges: ranges))
        let measured: [(SIMD3<Float>, SIMD3<Float>)] = [(SIMD3(128, 228, 235), SIMD3(139, 150, 143)), (SIMD3(79, 223, 234), SIMD3(94, 110, 99)),
                                                        (SIMD3(30, 222, 236), SIMD3(50, 71, 57))]
        for (input, want) in measured {
            let got = Self.run(adj, input / 255) * 255
            #expect((0..<3).allSatisfy { abs(got[$0] - want[$0]) <= 1.5 }, "\(input): \(got) vs \(want)")
        }
        PhotocraftAdjustmentChecksTests.renderBoth(adj, measured.map { $0.0 / 255 })
    }

    /// Master and ranges together, on the CPU and on Metal, in every depth and in CMYK, whose ink plane runs the
    /// same rule.
    @Test func everyDepthAndCMYKMatchMetal() {
        var ranges = HueRange.defaults
        ranges[0] = HueRange(hue: 20, saturation: 60, lightness: -15, bounds: ranges[0].bounds)
        ranges[1].saturation = -40
        ranges[4] = HueRange(hue: -30, saturation: 100, lightness: 25, bounds: SIMD4(180, 200, 290, 310))
        let adj = Adjustment.hueSaturation(.init(hue: 10, saturation: -30, lightness: 5, ranges: ranges))
        let colours = (0..<48).map { AdjustMath.hslToRGB(Float($0 % 24) / 24, $0 < 24 ? 0.9 : 0.35, 0.45) }
        for (mode, depth) in [(ColorMode.rgb, SampleType.u8), (.rgb, .u16), (.rgb, .f32), (.cmyk, .u8)] {
            var d = Document(name: "ranges", size: PixelSize(width: colours.count, height: 1), mode: mode, depth: depth)
            for (i, c) in colours.enumerated() {
                d.layers.append(DT.solidLayer("c\(i)", DT.rect(Int32(i), 0, Int32(i) + 1, 1), SIMD4(c, 1), format: d.pixelFormat))
            }
            let before = DT.render(d, name: "\(mode) \(depth) plain")
            d.layers.append(DT.adjustment(adj))
            #expect(DT.maxDiff(before, DT.render(d, name: "\(mode) \(depth) ranges")).d > 0.2, "\(mode) \(depth)")
        }
    }

    // MARK: The tables

    /// The saturation factor a hue-range table row stores, as the compositor reads it back.
    static func factor(_ s: Float) -> Float { s > 0 ? 1 / max(1 - s, 1.0 / 512) : 1 + s }

    /// The table row nearest `deg`.
    static func row(_ deg: Float) -> Int { Int((deg / 360 * Float(AdjustMath.lutSize - 1)).rounded()) }

    static func saturations(_ ranges: [HueRange], _ depth: SampleType = .u8) -> [Float] { AdjustMath.hueRangeTables(ranges, depth)[1] }

    /// A range near +100 has a lower limit in its fade than where it covers fully; the factor rises from
    /// one to the other with no step at the range's full edge.
    @Test func aFullRangeFadesIntoItsFactorWithoutAStep() {
        var ranges = HueRange.defaults
        ranges[0].saturation = 100
        let t = Self.saturations(ranges)
        let steps = zip(t, t.dropFirst()).map { abs(Self.factor($0) - Self.factor($1)) }
        #expect(steps.max()! < 32, "\(steps.max()!)")
    }

    /// Two +99 ranges over the same hues are 100 times each, 199 together, not the compositor's full 512.
    /// 32-bit documents still add the amounts: nothing shows how ranges combine there.
    @Test func overlappingRangesPastTheLimitKeepTheirSum() {
        var ranges = HueRange.defaults
        for i in 3..<5 { ranges[i] = HueRange(saturation: 99, bounds: SIMD4(188, 195, 286, 294)) }
        let f = Self.factor(Self.saturations(ranges)[Self.row(240)])
        #expect(abs(f - 199) < 0.5, "\(f)")
        #expect(abs(Self.saturations(ranges, .f32)[Self.row(240)] - 1.98) < 1e-5)
    }

    /// Raising another range's saturation never lowers it where the two overlap, and a range that starts
    /// to change saturation keeps the full factor of one that covers the hue.
    @Test func raisingAnOverlappingRangeNeverLowersSaturation() {
        var ranges = HueRange.defaults
        ranges[0].saturation = 100
        let alone = Self.saturations(ranges)
        ranges[5].saturation = 10
        let both = Self.saturations(ranges)
        #expect(zip(alone, both).allSatisfy { Self.factor($1) >= Self.factor($0) * (1 - 1e-6) })
        ranges[5] = HueRange(bounds: SIMD4(255, 285, 315, 375))
        let before = Self.factor(Self.saturations(ranges)[Self.row(5)])
        ranges[5].saturation = 1
        let after = Self.factor(Self.saturations(ranges)[Self.row(5)])
        #expect(after >= before, "\(before) then \(after)")
    }

    /// A range that changes only hue or lightness leaves saturation alone, also where it overlaps.
    @Test func hueAndLightnessEditsLeaveAnotherRangesSaturationAlone() {
        var ranges = HueRange.defaults
        ranges[0].saturation = 100
        let alone = Self.saturations(ranges)
        ranges[1].hue = 1
        ranges[2].lightness = 10
        #expect(Self.saturations(ranges) == alone)
    }

    @Test func hostileValuesStayFinite() {
        let settings: [(Float, Float)] = [(.infinity, -50), (-.infinity, 50), (100, 100), (-100, -100), (100, -100), (500, 500), (-500, 1e9)]
        for depth in [SampleType.u8, .f32] {
            for (m, r) in settings {
                let got = Self.run(Self.hueSat(m, reds: r), SIMD3(0.8, 0.1, 0.2), depth: depth)
                #expect((0..<3).allSatisfy { got[$0].isFinite }, "\(depth), \(m), \(r): \(got)")
            }
            _ = Self.run(Self.hueSat(.nan, reds: .nan), SIMD3(0.8, 0.1, 0.2), depth: depth)
        }
    }
}
