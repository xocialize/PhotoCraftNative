// The AB-T-0685 "check" items photocraft measured against Photoshop after the port's base, taken where
// the port had no Photoshop fit of its own, with upstream's measured points as tests.
// Port of photocraft-compose tests, MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.

import Foundation
import Testing
import PCDocument
import PCFoundation
@testable import PCRender

@Suite struct PhotocraftAdjustmentChecksTests {
    /// One colour through `adj` on the CPU (display RGB, sRGB transfer).
    static func apply(_ adj: Adjustment, _ c: SIMD3<Float>, depth: SampleType? = .u8, mode: ColorMode = .rgb) -> SIMD3<Float> {
        var b = RGBABuffer(rect: PixelRect(x: 0, y: 0, width: 1, height: 1), filled: SIMD4(c, 1))
        PreparedAdjustment(adj, transfer: depth == .f32 ? .gamma(1) : .srgb, depth: depth, mode: mode).apply(to: &b)
        let p = b.px[0]
        return SIMD3(p.x, p.y, p.z)
    }

    /// The same colours through `adj` as an adjustment layer, on the CPU and checked against Metal.
    static func renderBoth(_ adj: Adjustment, _ colours: [SIMD3<Float>], depth: SampleType = .u8, tol: Float = 1.0 / 255) {
        var d = Document(name: "c", size: PixelSize(width: colours.count, height: 1), mode: .rgb, depth: depth)
        for (i, c) in colours.enumerated() {
            d.layers.append(DT.solidLayer("c\(i)", DT.rect(Int32(i), 0, Int32(i) + 1, 1), SIMD4(c, 1), format: d.pixelFormat))
        }
        d.layers.append(DT.adjustment(adj))
        _ = DT.render(d, tol: tol)
    }

    /// photocraft #4645: Photoshop's own render (psd-tools huesaturation_lightness_rgb.psd, "Hue/Saturation 1"):
    /// a dull magenta gets the whole range edit, as a vivid one does. Greys have no hue, so the ranges leave
    /// them alone and only the master Lightness moves them.
    @Test func hueRangesApplyInFullToDullColours() {
        func range(_ lightness: Float, _ b: SIMD4<Float>) -> HueRange { HueRange(lightness: lightness, bounds: b) }
        let ranges = [range(-11, SIMD4(-57, 4, 82, 175)), range(100, SIMD4(12, 45, 75, 105)), HueRange.neutral(2), HueRange.neutral(3),
                      HueRange.neutral(4), range(100, SIMD4(-117, -50, 39, 104))]
        let a = Adjustment.hueSaturation(.init(lightness: 17, ranges: ranges))
        let measured: [(SIMD3<Float>, Float)] = [(SIMD3(126, 97, 120), 148), (SIMD3(131, 103, 125), 152), (SIMD3(95, 69, 90), 122)]
        for (input, want) in measured {
            let got = Self.apply(a, input / 255) * 255
            #expect((0..<3).allSatisfy { abs(got[$0] - want) <= 2 }, "\(input): \(got) vs Photoshop \(want)")
        }
        let g = Self.apply(a, SIMD3(repeating: 0.4))
        #expect(abs(g.x - g.y) < 1e-6 && abs(g.y - g.z) < 1e-6 && abs(g.x - (0.4 + 0.6 * 0.17)) < 1e-4, "\(g)")
        Self.renderBoth(a, measured.map { $0.0 / 255 } + [SIMD3(repeating: 0.4)])
    }

    static func ch(_ ib: Float, _ iw: Float, _ g: Float, _ ob: Float, _ ow: Float) -> LevelsChannel {
        LevelsChannel(inBlack: ib / 255, inWhite: iw / 255, gamma: g, outBlack: ob / 255, outWhite: ow / 255)
    }

    /// photocraft #5143 (`levels_matches_photoshop`): Photoshop 2026 on a 0…255 ramp. Gamma 2 lifts the
    /// shadows along the toe (within 4 levels); gamma 0.5 is exact; white stays white.
    @Test func levelsMatchesPhotoshop() {
        func level(_ g: Float, _ x: Float) -> Float { (AdjustMath.levelsQ(LevelsChannel(gamma: g), x / 255, nil) * 255).rounded() }
        for (x, ps) in [(Float(1), Float(4)), (8, 30), (16, 55), (32, 90), (64, 128), (128, 181), (192, 221), (224, 239)] {
            #expect(abs(level(2, x) - ps) <= 4, "gamma 2 at \(x): \(level(2, x)) vs \(ps)")
        }
        for x in [Float(0), 32, 64, 128, 192, 255] { #expect(level(0.5, x) == (powf(x / 255, 2) * 255).rounded(), "gamma 0.5 at \(x)") }
        #expect(AdjustMath.levelsQ(LevelsChannel(gamma: 2.5), 0, nil) == 0 && abs(AdjustMath.levelsQ(LevelsChannel(gamma: 2.5), 1, nil) - 1) < 5e-4)
    }

    /// photocraft #5143 (`levels_steps_match_photoshop`): every Levels step lands on a whole level at 8 bits.
    /// Level → Photoshop's level, exact: psd-tools levels_rgb.psd (each channel, then the master), the
    /// photocraft corpus's rgb8 levels.psd and psd-tools levels_grayscale.psd.
    @Test func levelsStepsMatchPhotoshop() {
        let id = LevelsChannel()
        func run(_ adj: Adjustment, _ xs: [Float]) -> [SIMD3<Float>] { xs.map { (Self.apply(adj, SIMD3(repeating: $0 / 255)) * 255).rounded(.toNearestOrAwayFromZero) } }
        let rgb = Adjustment.levels(.init(master: Self.ch(0, 213, 1.22, 48, 255), perChannel: [Self.ch(0, 255, 0.47, 0, 194), id, Self.ch(61, 255, 0.47, 0, 213)]))
        let xs: [Float] = [2, 8, 9, 15, 16, 43, 45, 48, 55, 61, 72, 79, 84, 89, 90, 101, 106, 120, 150, 180, 200]
        let want: [[Float]] = [[48, 48, 48, 50, 50, 58, 58, 58, 63, 63, 69, 72, 76, 79, 79, 86, 89, 100, 123, 153, 174],
                               [51, 63, 63, 72, 72, 103, 106, 109, 116, 122, 133, 141, 145, 149, 150, 160, 165, 178, 204, 228, 244],
                               [48, 48, 48, 48, 48, 48, 48, 48, 48, 48, 50, 51, 54, 54, 54, 63, 63, 76, 102, 136, 164]]
        for (k, p) in run(rgb, xs).enumerated() {
            for c in 0..<3 { #expect(p[c] == want[c][k], "levels_rgb channel \(c) at \(xs[k]): \(p[c]) vs \(want[c][k])") }
        }
        let oracles: [(LevelsChannel, [Float], [Float])] = [
            (Self.ch(15, 230, 1.3, 10, 245), [0, 21, 22, 49, 82, 118, 154, 176, 195, 215, 235, 251], [10, 25, 27, 66, 106, 144, 178, 198, 215, 232, 245, 245]),
            (Self.ch(44, 214, 1.78, 0, 255), [44, 45, 46, 47, 48, 49, 50, 51, 53, 55, 57, 60, 65, 70, 80, 100, 150, 200, 214],
             [0, 7, 10, 17, 20, 26, 29, 35, 43, 51, 58, 66, 79, 89, 107, 137, 196, 243, 255]),
        ]
        for (c, xs, want) in oracles {
            for (p, (x, w)) in zip(run(.levels(.init(master: c)), xs), zip(xs, want)) { #expect(p.x == w, "levels at \(x): \(p.x) vs \(w)") }
        }
        Self.renderBoth(rgb, xs.map { SIMD3(repeating: $0 / 255) })
    }

    /// photocraft ae8809c02: the shadow toe stays a well-behaved curve for any gamma (rising, finite, never
    /// steeper than its initial slope 2^gamma); just above 1 it no longer turns black into NaN.
    @Test func levelsGammaToeIsMonotoneForAnyGamma() {
        for g in [Float(1.0001), 1.01, 1.0105422, 1.02, 1.05, 1.5, 3, 9.99, 1e6, .infinity] {
            var last: Float = 0
            for k in 0...4096 {
                let u = Float(k) / 4096
                let t = AdjustMath.levelsGamma(u, g)
                #expect(t.isFinite && t >= 0 && t <= 1 + 1e-6, "gamma \(g) at \(u): \(t)")
                #expect(t >= last - 1e-6, "gamma \(g) falls at \(u)")
                #expect(k == 0 || t - last <= powf(2, g) / 4096 + 1e-4, "gamma \(g) jumps at \(u)")
                last = t
            }
            #expect(abs(AdjustMath.levelsGamma(1, g) - 1) < 1e-6, "gamma \(g): white")
        }
    }

    static func pts(_ p: [(Float, Float)]) -> [CurvePoint] { p.map { CurvePoint(input: $0.0 / 255, output: $0.1 / 255) } }
    static let red = pts([(0, 0), (128, 64), (255, 255)])
    static let composite = pts([(0, 0), (128, 200), (255, 255)])
    static let straight = pts([(0, 0), (255, 255)])
    static func measuredCurves(_ space: ToneSpace = .rgb, black: [CurvePoint] = []) -> Adjustment {
        .curves(.init(master: composite, perChannel: [red, straight, straight], space: space, black: black))
    }

    /// photocraft #14446: in an 8-bit document a Curves channel curve lands on a whole level before the
    /// composite curve is applied (the reference application's grey 64 → (37, 114, 114), 128 → (114, 200,
    /// 200), 192 → (217, 241, 241)), and every level of the ramp is composite(round(red(x))).
    @Test func curvesRoundTheChannelBeforeTheCompositeAt8Bits() {
        let adj = Self.measuredCurves()
        for (g, want) in [(Float(64), SIMD3<Float>(37, 114, 114)), (128, SIMD3(114, 200, 200)), (192, SIMD3(217, 241, 241))] {
            let got = (Self.apply(adj, SIMD3(repeating: g / 255)) * 255 + 0.5).rounded(.down)
            #expect(got == want, "grey \(g): \(got) vs \(want)")
        }
        let red = AdjustMath.curveLUT(Self.red, count: 256), master = AdjustMath.curveLUT(Self.composite, count: 256)
        var bad = 0
        for x in 0..<256 {
            let got = (Self.apply(adj, SIMD3(repeating: Float(x) / 255)).x * 255 + 0.5).rounded(.down)
            let want = (master[Int((red[x] * 255 + 0.5).rounded(.down))] * 255 + 0.5).rounded(.down)
            if got != want { bad += 1 }
        }
        #expect(bad == 0, "\(bad) of 256 red levels differ from composite(round(red(x)))")
        Self.renderBoth(adj, [64, 128, 192].map { SIMD3(repeating: $0 / 255) })
    }

    /// Not measured, so unchanged: 16-bit, float and no-depth tables, and CMYK and Lab curves, keep the
    /// continuous chain; so do the RGB curves standing in for ink curves on a CMYK plane.
    @Test func otherCurvesKeepTheContinuousChain() {
        func chain(_ space: ToneSpace, black: [CurvePoint]) -> [[Float]] {
            let m = space == .lab ? AdjustMath.curveLUT([]) : AdjustMath.curveLUT(Self.composite)
            func c(_ p: [CurvePoint]) -> [Float] { AdjustMath.curveLUT(p).map { AdjustMath.lut(m, $0) } }
            return [c(Self.red), c(Self.straight), c(Self.straight), c(space == .cmyk ? black : [])]
        }
        func drift(_ a: [[Float]], _ b: [[Float]]) -> Float { zip(a, b).map { zip($0, $1).map { abs($0 - $1) }.max() ?? 0 }.max() ?? 0 }
        for depth in [nil, SampleType.u16, .f32] {
            #expect(drift(AdjustMath.toneLUTsDepth(Self.measuredCurves(), depth), chain(.rgb, black: [])) < 1e-6, "\(String(describing: depth))")
        }
        #expect(drift(AdjustMath.toneLUTsDepth(Self.measuredCurves(), .u8), chain(.rgb, black: [])) > 1e-4, "8-bit RGB rounds")
        #expect(drift(AdjustMath.toneLUTsDepth(Self.measuredCurves(), .u8, curveLevels: false), chain(.rgb, black: [])) < 1e-6, "ink stand-ins")
        for space in [ToneSpace.cmyk, .lab] {
            #expect(drift(AdjustMath.toneLUTsDepth(Self.measuredCurves(space, black: Self.red), .u8), chain(space, black: Self.red)) < 1e-6, "\(space)")
        }
    }

    /// photocraft #3423 / #5339 (`color_balance_whole_settings_match_photoshop`): Photoshop, measured on an
    /// 8-bit grey ramp, every channel, with the tones folded into one Levels per channel: the issue's
    /// midtones red +100 / magenta −100, its sequoia14 layer with Preserve Luminosity off and on, all nine
    /// sliders with it on, a black point past the white point, and lowered shadows with raised
    /// highlights (their gammas cancel). Within 1 level.
    @Test func colorBalanceWholeSettingsMatchPhotoshop() {
        let x: [Float] = [0, 4, 8, 16, 32, 64, 96, 128, 160, 192, 224, 255]
        typealias Case = ([SIMD3<Float>], Bool, [[Float]])
        let cases: [Case] = [
            ([.zero, SIMD3(100, -100, 0), .zero], false,
             [[0, 16, 30, 55, 90, 128, 156, 181, 202, 221, 239, 255], [0, 0, 0, 1, 4, 16, 36, 64, 100, 145, 197, 255], x]),
            ([SIMD3(-6, 22, 5), SIMD3(-1, -3, -8), SIMD3(-1, -4, -6)], false,
             [[0, 0, 2, 9, 25, 56, 89, 122, 156, 188, 222, 255], [0, 5, 9, 18, 35, 67, 100, 131, 163, 194, 225, 255],
              [0, 3, 7, 14, 29, 60, 91, 123, 156, 189, 222, 255]]),
            ([SIMD3(-6, 22, 5), SIMD3(-1, -3, -8), SIMD3(-1, -4, -6)], true,
             [[0, 0, 0, 0, 5, 42, 80, 117, 154, 189, 226, 255], [0, 4, 8, 16, 33, 66, 98, 130, 162, 195, 226, 255],
              [0, 0, 0, 0, 15, 48, 82, 116, 151, 186, 221, 255]]),
            ([SIMD3(40, -30, 20), SIMD3(-50, 25, 60), SIMD3(30, -70, 10)], true,
             [[0, 1, 3, 9, 25, 69, 126, 193, 255, 255, 255, 255], [0, 0, 0, 0, 0, 0, 46, 93, 136, 177, 217, 255],
              [0, 0, 0, 0, 44, 107, 156, 199, 238, 255, 255, 255]]),
            ([SIMD3(100, -100, 0), .zero, SIMD3(-100, 100, 0)], true,
             [x, [0, 0, 0, 0, 0, 255, 255, 255, 255, 255, 255, 255], [0, 0, 0, 0, 0, 0, 0, 130, 255, 255, 255, 255]]),
            ([SIMD3(-76, -2, 60), .zero, SIMD3(99, 0, -30)], false,
             [[0, 0, 0, 0, 0, 0, 71, 171, 255, 255, 255, 255], [0, 2, 6, 14, 29, 61, 94, 126, 158, 191, 224, 255],
              [0, 6, 11, 21, 39, 73, 106, 137, 168, 197, 227, 255]]),
        ]
        for (tones, preserve, want) in cases {
            for (ch, row) in want.enumerated() {
                for (xv, w) in zip(x, row) {
                    let got = (AdjustMath.colorBalanceChannel(tones, preserve, ch, xv / 255) * 255).rounded()
                    #expect(abs(got - w) <= 1, "\(tones) pl \(preserve) ch \(ch) at \(xv): \(got) vs Photoshop \(w)")
                }
            }
            let adj = Adjustment.colorBalance(.init(shadows: tones[0], midtones: tones[1], highlights: tones[2], preserveLuminosity: preserve))
            Self.renderBoth(adj, x.map { SIMD3(repeating: $0 / 255) })
        }
        for v in [Float.nan, -1, 2, .infinity] {
            let out = AdjustMath.colorBalanceChannel([SIMD3(.nan, 1e9, -1e9), SIMD3(.nan, 1e9, -1e9), SIMD3(.nan, 1e9, -1e9)], true, 7, v)
            #expect(out >= 0 && out <= 1, "\(v): \(out)")
        }
    }

    static func near(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ tol: Float) -> Bool { (0..<3).allSatisfy { abs(a[$0] - b[$0]) <= tol } }

    /// photocraft #5011 (`thirty_two_bit_adjustments_match_photoshop_unclipped`) and #8537: in 32-bit documents
    /// legacy Brightness/Contrast pivots at 127/255 without clipping, the Channel Mixer cuts each weight to
    /// 1/1024 and halves the constant without clipping, and the Black & White tint doesn't clip at 1 (the
    /// photocraft corpus's rgb32 files). 8- and 16-bit documents still clip.
    @Test func thirtyTwoBitAdjustmentsMatchPhotoshopUnclipped() {
        let bc = Adjustment.brightnessContrast(brightness: 25, contrast: 30, legacy: true)
        let g = Self.apply(bc, SIMD3(0.4910, 0.0009, 0.9301), depth: .f32)
        #expect(Self.near(g, SIMD3(0.6280, -0.0721, 1.2553), 2e-4), "\(g)")
        let mixer = Adjustment.channelMixer(.init(matrix: [SIMD4(0.8, 0.3, -0.1, 0), SIMD4(0.1, 0.9, 0, 0.05), SIMD4(0, 0.2, 0.7, 0)], monochrome: false))
        for (c, want) in [(SIMD3<Float>(1, 0, 0), SIMD3<Float>(0.7998047, 0.1245117, 0)), (SIMD3(0, 1, 0), SIMD3(0.2998047, 0.9243164, 0.1992188)),
                          (SIMD3(0, 0, 1), SIMD3(-0.0996094, 0.0249023, 0.6992188)), (SIMD3(0, 0, 0), SIMD3(0, 0.0249023, 0))] {
            let got = Self.apply(mixer, c, depth: .f32)
            #expect(Self.near(got, want, 1e-6), "mixer \(c): \(got)")
        }
        let bw = Adjustment.blackWhite(.init(weights: [40, 60, 40, 60, 20, 80], tint: SIMD3(0.88235295, 0.827451, 0.7019608)))
        let t = Self.apply(bw, SIMD3(repeating: 1), depth: .f32)
        #expect(Self.near(t, SIMD3(1.0522, 0.9973, 0.8718), 2e-4), "tint \(t)")
        for depth in [SampleType.u8, .u16] {
            #expect(Self.apply(bw, SIMD3(repeating: 1), depth: depth).max() <= 1, "\(depth) clips")
            #expect(Self.apply(bc, SIMD3(0.4910, 0.0009, 0.9301), depth: depth).max() <= 1, "\(depth) clips")
        }
        // #8537: 32-bit greys keep superwhites up to 16; negatives map to 0.
        let plain = Adjustment.blackWhite(.init(weights: [40, 60, 40, 60, 20, 80], tint: nil))
        #expect(abs(Self.apply(plain, SIMD3(repeating: 2), depth: .f32).x - 2) < 1e-5 && Self.apply(plain, SIMD3(repeating: 40), depth: .f32).x == 16)
        for adj in [bc, mixer, bw, plain] { Self.renderBoth(adj, [SIMD3(0.4910, 0.0009, 0.9301), SIMD3(1, 1, 1), SIMD3(1, 0, 0), SIMD3(0.2, 0.7, 0.4)], depth: .f32, tol: 2e-3) }
    }

    /// photocraft #5011 (`photo_filter_matches_photoshop`, the corpus's rgb32 photo-filter.psd, Warming Filter
    /// (85) at 40 % with Preserve Luminosity): 32-bit results aren't clipped, above 1 and below 0. Within 2.5
    /// of 255, upstream's tolerance.
    @Test func thirtyTwoBitPhotoFilterIsUnclipped() {
        let adj = Adjustment.photoFilter(.init(color: SIMD3(0.9664456, 0.7618063, 0), density: 0.4, preserveLuminosity: true))
        for (v, ps) in [(SIMD3<Float>(repeating: 0.2159), SIMD3<Float>(65.7, 53.4, 39.5)), (SIMD3(1, 1, 0), SIMD3(271.7, 250.9, -9.0)),
                        (SIMD3(1, 0, 0), SIMD3(262.2, -2.0, -1.2))] {
            let got = Self.apply(adj, v, depth: .f32) * 255
            #expect(Self.near(got, ps, 2.5), "\(v): \(got) vs Photoshop \(ps)")
        }
        Self.renderBoth(adj, [SIMD3(repeating: 0.2159), SIMD3(1, 1, 0), SIMD3(1, 0, 0)], depth: .f32, tol: 2e-3)
    }

    /// photocraft #8782: in a 32-bit RGB document an edited curve continues past 0…1 along its end slopes
    /// (Photoshop: `[[0, 0], [255, 128]]` maps −0.5, 0.5 and 2 to −0.250980407, 0.250980407 and 1.003921628).
    /// Grayscale documents keep the table's end; infinities don't become NaN.
    @Test func thirtyTwoBitCurvesContinuePastTheirEnds() {
        let line = [CurvePoint(input: 0, output: 0), CurvePoint(input: 1, output: 128.0 / 255)]
        let ident = [CurvePoint(input: 0, output: 0), CurvePoint(input: 1, output: 1)]
        let adj = Adjustment.curves(.init(master: line, perChannel: [ident, ident, ident]))
        for (v, want) in [(Float(-0.5), Float(-0.250980407)), (0.5, 0.250980407), (2, 1.003921628)] {
            let got = Self.apply(adj, SIMD3(repeating: v), depth: .f32)
            #expect(abs(got.x - want) < 2e-5 && abs(got.z - want) < 2e-5, "\(v): \(got)")
        }
        #expect(Self.apply(adj, SIMD3(repeating: 2), depth: .f32, mode: .grayscale).x <= 128.0 / 255 + 1e-4, "grayscale keeps the end")
        #expect(Self.apply(adj, SIMD3(repeating: .infinity), depth: .f32).x.isNaN == false)
        Self.renderBoth(adj, [SIMD3(repeating: 0.5), SIMD3(repeating: 2), SIMD3(0.2, 1.6, 0.9)], depth: .f32, tol: 2e-3)
    }

    /// photocraft #5000: in a CMYK document Hue/Saturation (not Colorize) and Color Balance run the RGB rule
    /// once on (1 − C, 1 − M, 1 − Y) and keep the black ink (upstream's test: inks (0.2, 0.7, 0.1, 0.3) at
    /// 16 bits). The port's ink plane holds exactly those values, so the document now stays on its inks.
    @Test func cmykHueSaturationAndColorBalanceKeepTheBlackInk() throws {
        let ink: [Float] = [0.2, 0.7, 0.1, 0.3]
        for adj in [Adjustment.hueSaturation(.init(hue: 40, saturation: 25, lightness: -10)),
                    .colorBalance(.init(shadows: SIMD3(10, -20, 5), midtones: SIMD3(-15, 30, 0), highlights: SIMD3(5, 0, -25), preserveLuminosity: false))] {
            var d = Document(name: "c", size: PixelSize(width: 2, height: 2), mode: .cmyk, depth: .u16)
            var l = Layer.raster("inks", format: d.pixelFormat)
            l.withRaster { $0.fill(DT.rect(0, 0, 2, 2), with: ink + [1]) }
            d.layers.append(l)
            d.layers.append(DT.adjustment(adj))
            #expect(NativeConvert.planeSafe(d.layers), "\(adj) keeps the document on its inks")
            let out = try DT.cpu.compositeToSurface(d, format: d.pixelFormat).pixel(x: 0, y: 0)
            let rgb = Self.apply(adj, SIMD3(1 - ink[0], 1 - ink[1], 1 - ink[2]), depth: .u16)
            let want = [1 - rgb.x, 1 - rgb.y, 1 - rgb.z, ink[3]]
            #expect((0..<4).allSatisfy { abs(out[$0] - want[$0]) < 2e-3 }, "\(adj): inks \(out) vs \(want)")
            _ = DT.render(d)
        }
    }
}
