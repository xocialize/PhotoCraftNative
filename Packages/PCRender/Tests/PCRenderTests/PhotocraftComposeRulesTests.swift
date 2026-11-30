// Compositing rules photocraft measured against Photoshop after the port's base (AB-T-0685), ported with
// upstream's tests. Each document renders on the CPU and is checked against Metal (`DT.render`).
// Port of photocraft-compose tests, MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.

import Foundation
import Testing
import PCDocument
import PCFoundation
@testable import PCRender

@Suite struct PhotocraftComposeRulesTests {
    /// photocraft #7360: a gloss contour that starts high (Rolling Slope - Descending) left a
    /// bevelled shape's flat face at the full Overlay highlight, (255, 40, 42) on a (151, 22, 23)
    /// fill, where Photoshop leaves the face at the fill colour. The contour maps the shading, so the
    /// flat face stays neutral and only the slopes are shaded.
    @Test func aGlossContourLeavesTheFlatFaceOfABevelUnlit() {
        let fill = DT.rgba(151.0 / 255, 22.0 / 255, 23.0 / 255)
        let rolling = Contour.custom(.init(name: "Rolling Slope - Descending", points: [(0.0078, 1.0), (0.2078, 0.3922), (0.3804, 0.4196),
                                                                                       (0.7020, 0.6), (0.9882, 0.0)]
            .map { CurvePoint(input: Float($0.0), output: Float($0.1)) }))
        func doc(_ gloss: Contour) -> Document {
            var d = DT.docWhite(40, 40)
            var l = DT.solidLayer("sq", DT.rect(10, 10, 30, 30), fill)
            l.effects.items = [.bevelEmboss(Bevel(style: .innerBevel, technique: .chiselHard, depth: 1.47, up: false, size: 3, soften: 0,
                                                  angle: 90, altitude: 30, useGlobalLight: false, glossContour: gloss,
                                                  highlight: FxCommon(.overlay, 1), highlightColor: .white,
                                                  shadow: FxCommon(.overlay, 0.16), shadowColor: .black))]
            d.layers.append(l)
            return d
        }
        let d = DT.render(doc(rolling))
        for (x, y) in [(Int32(20), Int32(20)), (16, 22), (24, 16)] {
            #expect(DT.close4(d.get(x, y), fill), "flat face (\(x),\(y)) keeps the fill: \(d.get(x, y) * 255)")
        }
        #expect(DT.close4(DT.render(doc(.linear)).get(20, 20), fill), "Linear leaves the flat face too")
        #expect(!DT.close4(d.get(20, 11), fill), "the slopes are still shaded")
    }

    /// photocraft #5304: Layer Knocks Out Drop Shadow keeps the shadow out from under the layer's shape. In
    /// Normal an opaque layer covers it anyway; in a mode that blends with what is beneath, the shadow
    /// showed through: a white Exclusion square on white read white (white over the black shadow)
    /// instead of black, and a red Multiply square read black instead of red.
    @Test func shadowKnockoutBeneathALayerInABlendingMode() {
        for (blend, colour, inside) in [(BlendMode.exclusion, DT.white, DT.black), (.multiply, DT.rgba(1, 0, 0), DT.rgba(1, 0, 0))] {
            for depth in [SampleType.u8, .u16, .f32] {
                var d = DT.docWhite(40, 40, depth: depth)
                var l = DT.solidLayer("sq", DT.rect(10, 10, 30, 30), colour, format: d.pixelFormat)
                l.blend = blend
                l.effects.items = [.dropShadow(DT.shadow(0, 90))]
                d.layers.append(l)
                #expect(DT.close4(DT.render(d).get(20, 20), inside), "\(blend) \(depth): \(DT.render(d).get(20, 20))")
                // Not knocked out, the shadow shows through the blend, as in Photoshop with the box unticked.
                if case .dropShadow(var s) = d.layers[1].effects.items[0] { s.knocksOut = false; d.layers[1].effects.items[0] = .dropShadow(s) }
                #expect(!DT.close4(DT.render(d).get(20, 20), inside), "\(blend) \(depth) without knockout")
            }
        }
    }

    /// photocraft #9501: an adjustment layer at 40 % Fill in Color Dodge or Linear Burn blends a result
    /// pulled toward the mode's neutral colour, as a pixel layer does, instead of fading the blend by
    /// Fill. Photoshop: a constant 0.5 look over (64, 128, 192) gives (80, 160, 240) and (13, 77, 141).
    @Test func adjustmentFillChangesTheSpecialBlendModes() {
        for (mode, want) in [(BlendMode.colorDodge, SIMD3<Float>(80, 160, 240)), (.linearBurn, SIMD3(13, 77, 141))] {
            for clipped in [false, true] {
                var d = DT.docWhite(1, 1)
                d.layers.append(DT.solidLayer("b", DT.rect(0, 0, 1, 1), DT.rgba(64.0 / 255, 128.0 / 255, 192.0 / 255)))
                var adj = DT.adjustment(.colorLookup(name: "half", lut: [Float](repeating: 0.5, count: 24), size: 2, tetrahedral: false, dither: false))
                adj.blend = mode
                adj.fillOpacity = 0.4
                adj.clipped = clipped
                d.layers.append(adj)
                let p = DT.render(d).get(0, 0)
                let got = [p.x, p.y, p.z].map { ($0 * 255).rounded() }
                #expect((0..<3).allSatisfy { abs(got[$0] - want[$0]) <= 1 }, "\(mode) clipped \(clipped): \(got) vs Photoshop \(want)")
            }
        }
    }

    /// photocraft #10386: the special-eight Fill rule on a CMYK document's ink planes too. Under the old
    /// rule Fill was coverage, so Fill 40 % and Opacity 40 % gave the same inks; Fill is now part of the
    /// blend and Opacity alone mixes it in, so in the non-linear modes they differ (and Metal matches the CPU, `DT.render`).
    @Test func cmykAdjustmentLayersKeepTheSpecialFillRule() {
        // The non-linear modes: in Linear Burn, Linear Dodge and Linear Light, pulling the source toward the
        // neutral colour and fading by coverage are the same sum (upstream's Linear Burn point agrees too).
        for mode in [BlendMode.colorBurn, .colorDodge, .vividLight, .hardMix, .difference] {
            func doc(opacity: Float, fill: Float) -> Document {
                var d = Document(name: "c", size: PixelSize(width: 2, height: 2), mode: .cmyk, depth: .u8)
                var l = Layer.raster("base", format: d.pixelFormat)
                l.withRaster { $0.fill(DT.rect(0, 0, 2, 2), with: [0.2, 0.45, 0.7, 0.1, 1]) }
                d.layers.append(l)
                var adj = DT.adjustment(.invert)
                adj.blend = mode
                adj.opacity = opacity
                adj.fillOpacity = fill
                d.layers.append(adj)
                return d
            }
            let byFill = DT.render(doc(opacity: 1, fill: 0.4)).get(0, 0), byOpacity = DT.render(doc(opacity: 0.4, fill: 1)).get(0, 0)
            #expect(!DT.close4(byFill, byOpacity, 1.0 / 255), "\(mode): Fill 40 % \(byFill * 255) vs Opacity 40 % \(byOpacity * 255)")
        }
    }

    /// photocraft #9542: an adjustment layer's "This Layer" range judges its result at full strength,
    /// before Opacity mixes it in. Photoshop: Invert at 40 % over (64, 128, 192) with Red / This Layer
    /// black at 150 keeps the effect, (115, 128, 140), as Invert's red (191) passes 150; with white at
    /// 150 it drops it. Judged after Opacity (red 115) the two came out the other way round.
    @Test func adjustmentBlendIfJudgesTheResultBeforeOpacity() {
        for (black, white, want) in [(UInt8(150), UInt8(255), [Float(115), 128, 140]), (0, 150, [64, 128, 192])] {
            var d = DT.docWhite(1, 1)
            d.layers.append(DT.solidLayer("base", DT.rect(0, 0, 1, 1), DT.rgba(64.0 / 255, 128.0 / 255, 192.0 / 255)))
            var inv = DT.adjustment(.invert)
            inv.opacity = 0.4
            inv.blendIf.set(1, BlendRangePair(DT.range(SIMD2(black, black), SIMD2(white, white)), .full))
            d.layers.append(inv)
            let p = DT.render(d).get(0, 0)
            let got = [p.x, p.y, p.z].map { ($0 * 255).rounded() }
            #expect((0..<3).allSatisfy { abs(got[$0] - want[$0]) <= 1 }, "black \(black) white \(white): \(got) vs Photoshop \(want)")
        }
    }

    /// photocraft #9554: a Pass Through group with Blend If renders isolated, as Photoshop does: an Invert
    /// inside it leaves the layer beneath alone. Photoshop: (64, 128, 192) under such a group with Red ›
    /// Underlying Layer white at 110 stays (64, 128, 192); without the Blend If it is inverted.
    @Test func passThroughGroupWithBlendIfIsIsolated() {
        for (gated, want) in [(true, [Float(64), 128, 192]), (false, [191, 127, 63])] {
            var d = DT.docWhite(1, 1)
            d.layers.append(DT.solidLayer("base", DT.rect(0, 0, 1, 1), DT.rgba(64.0 / 255, 128.0 / 255, 192.0 / 255)))
            var g = Layer(name: "group", content: .group(LayerGroup(children: [DT.adjustment(.invert)])))
            g.blend = .passThrough
            if gated { g.blendIf.set(1, BlendRangePair(.full, DT.range(SIMD2(0, 0), SIMD2(110, 110)))) }
            d.layers.append(g)
            let p = DT.render(d).get(0, 0)
            let got = [p.x, p.y, p.z].map { ($0 * 255).rounded() }
            #expect((0..<3).allSatisfy { abs(got[$0] - want[$0]) <= 1 }, "Blend If \(gated): \(got) vs Photoshop \(want)")
        }
    }

    /// photocraft #5272: a pass-through group with an adjustment layer reaches the layers beneath, unless
    /// the group is the base of a clipping group: then Photoshop renders it isolated, and an adjustment
    /// with no content of its own in the group changes nothing (psd-tools
    /// passthrough_clipping_mask_adjustment).
    @Test func aPassThroughClippingBaseKeepsItsAdjustmentsInside() {
        func doc(clipped: Bool) -> Document {
            var d = DT.docWhite(4, 4)
            var g = Layer(name: "group", content: .group(LayerGroup(children: [DT.adjustment(.invert)])))
            g.blend = .passThrough
            d.layers.append(g)
            if clipped {
                var clip = Layer.raster("clipped", format: DT.rgba8)
                clip.clipped = true
                d.layers.append(clip)
            }
            return d
        }
        #expect(DT.close4(DT.render(doc(clipped: false)).get(1, 1), DT.black), "unclipped: the invert reaches the white background")
        #expect(DT.close4(DT.render(doc(clipped: true)).get(1, 1), DT.white), "with a layer clipped to the group: the background stays white")
    }

    /// AB-T-0685: below radius 1 the Gaussian Blur adjustment layer samples the width whose kernel has the
    /// variance radius², as the destructive filter does (photocraft #8544), so the two agree. Sampled at
    /// whole pixels, 0.3 had a variance of 0.008 and almost no blur. An impulse through the adjustment
    /// layer spreads with that variance, on the CPU and Metal (`DT.render`).
    @Test func smallGaussianBlurAdjustmentHasTheVarianceOfItsRadius() {
        for radius in [Float(0.2), 0.3, 0.5, 0.8] {
            let w = FilterMath.gaussianWeights(sigma: FilterMath.gaussianBlurSigma(radius: radius))
            let c = Float(w.count / 2)
            let v = w.enumerated().reduce(Float(0)) { $0 + $1.element * (Float($1.offset) - c) * (Float($1.offset) - c) }
            #expect(abs(v - radius * radius) < 1e-4, "\(radius): kernel variance \(v)")
            var d = Document(name: "g", size: PixelSize(width: 15, height: 15), mode: .rgb, depth: .f32)
            d.layers.append(DT.solidLayer("black", DT.rect(0, 0, 15, 15), DT.black, format: d.pixelFormat))
            d.layers.append(DT.solidLayer("dot", DT.rect(7, 7, 8, 8), DT.white, format: d.pixelFormat))
            d.layers.append(FilterFixtures.layer(.gaussianBlur(.init(radius: radius))))
            let r = DT.render(d)
            var total: Float = 0, second: Float = 0
            for x in Int32(0)..<15 { let col = (0..<15).reduce(Float(0)) { $0 + r.get(x, Int32($1)).x }; total += col; second += col * Float((x - 7) * (x - 7)) }
            #expect(abs(second / total - radius * radius) < 2e-3, "\(radius): rendered variance \(second / total)")
        }
        // From 1 up the sampled kernel is unchanged.
        #expect(FilterMath.gaussianBlurSigma(radius: 1.5) == 1.5 && FilterMath.gaussianBlurSigma(radius: 0.02) == 0.02)
    }

    /// photocraft #9522: Blend If's Gray is Photoshop's (30 R + 59 G + 11 B) / 100 rounded half down, measured
    /// in Photoshop 2025 with a white layer over one 8-bit backdrop colour and a hard Gray point on Underlying
    /// Layer. Rec. 601 luma rounded half up hid both of the reporter's colours.
    @Test func blendIfGrayFollowsPhotoshopsWeightsAndRounding() {
        func shown(_ rgb: SIMD3<Float>, _ black: UInt8, _ white: UInt8) -> Bool {
            var d = DT.docWhite(1, 1)
            d.layers.append(DT.solidLayer("under", DT.rect(0, 0, 1, 1), SIMD4(rgb / 255, 1)))
            var l = DT.solidLayer("top", DT.rect(0, 0, 1, 1), DT.white)
            l.blendIf.set(0, BlendRangePair(.full, DT.range(SIMD2(black, black), SIMD2(white, white))))
            d.layers.append(l)
            let p = DT.render(d).get(0, 0)
            return p.x > 0.999 && p.z > 0.999
        }
        for (cut, below, at) in [(UInt8(20), SIMD3<Float>(65, 0, 0), SIMD3<Float>(66, 0, 0)), (25, SIMD3(81, 0, 0), SIMD3(82, 0, 0)),
                                 (28, SIMD3(91, 0, 0), SIMD3(92, 0, 0)), (20, SIMD3(0, 33, 0), SIMD3(0, 34, 0)), (28, SIMD3(0, 46, 0), SIMD3(0, 47, 0)),
                                 (20, SIMD3(0, 0, 177), SIMD3(0, 0, 178)), (28, SIMD3(0, 0, 250), SIMD3(0, 0, 251))] {
            #expect(!shown(below, cut, 255), "\(below) hidden by black \(cut)")
            #expect(shown(at, cut, 255), "\(at) shown by black \(cut)")
        }
        #expect(shown(SIMD3(123, 126, 151), 128, 255), "127.85 is 128")
        #expect(shown(SIMD3(120, 129, 149), 0, 128), "128.5 is 128")
        #expect(!shown(SIMD3(121, 129, 149), 0, 128), "128.8 is 129")
    }

    /// photocraft #9584: Photoshop compares Blend If at its 16-bit precision, so a value on the step
    /// round(c · 32768 / 255) is exactly level c, inside a black and a white point there (the reporter's RGB16
    /// 32895 passes a hard black point at 128; 32894 doesn't).
    @Test func blendIfSnapsSixteenBitValuesToPhotoshopsSteps() {
        func shown(_ v16: UInt32, _ black: UInt8, _ white: UInt8) -> Bool {
            let v = Float(v16) / 65535
            var d = DT.docWhite(1, 1, depth: .u16)
            d.layers.append(DT.solidLayer("under", DT.rect(0, 0, 1, 1), SIMD4(v, v, v, 1), format: d.pixelFormat))
            var l = DT.solidLayer("top", DT.rect(0, 0, 1, 1), DT.white, format: d.pixelFormat)
            l.blendIf.set(3, BlendRangePair(.full, DT.range(SIMD2(black, black), SIMD2(white, white))))
            d.layers.append(l)
            return DT.render(d).get(0, 0).x > 0.999
        }
        func at(_ n: UInt32) -> UInt32 { (n * 65535 + 16384) / 32768 }
        for (c, step) in [(UInt8(1), UInt32(129)), (64, 8224), (128, 16448), (200, 25700)] {
            #expect(shown(at(step), c, 255), "black \(c): step \(step) shows")
            #expect(!shown(at(step - 1), c, 255), "black \(c): step \(step - 1) hides")
            #expect(shown(at(step), 0, c), "white \(c): step \(step) shows")
            #expect(!shown(at(step + 1), 0, c), "white \(c): step \(step + 1) hides")
        }
        #expect(shown(32895, 128, 255) && !shown(32894, 128, 255), "the reporter's RGB16 boundary")
    }

    /// photocraft #5163 / #9476 (`feather_sigma_widens_only_small_feathers`): small feathers spread wider
    /// than sigma = feather (Photoshop's 1 px feather has the variance 1.18), larger ones barely change.
    @Test func featherSigmaWidensOnlySmallFeathers() {
        let half = MaskSpec.featherSigma(0.5)
        #expect(half.isFinite && MaskSpec.featherSigma(0) < half && half < MaskSpec.featherSigma(1), "0.5 px: \(half)")
        #expect(abs(MaskSpec.featherSigma(1) * MaskSpec.featherSigma(1) - (1 + 1.0 / 6)) < 1e-5)
        for f in [Float(3), 6] { #expect(abs(MaskSpec.featherSigma(f) - f) < 0.05, "\(f) px") }
    }

    /// photocraft #5163 (`feather_blur_has_the_exact_variance`): three extended-box passes blur an impulse
    /// with exactly the variance sigma² and keep its total (whole boxes reach only r(r + 1)/3 per pass).
    @Test func featherBlurHasTheExactVariance() {
        for sigma in [Float(0.3), 1, 2.6, 3, 6, 13.7, 40] {
            let (w, c) = (801, 400)
            var v = [Float](repeating: 0, count: w)
            v[c] = 1
            MaskMath.gaussian(&v, w, 1, sigma)
            let reach = Int(8 * sigma) + 4
            var variance = 0.0
            for i in (c - reach)...(c + reach) { variance += Double(v[i]) * Double((i - c) * (i - c)) }
            #expect(abs(variance.squareRoot() - Double(sigma)) < 1e-3 * Double(max(sigma, 1)), "sigma \(sigma): \(variance.squareRoot())")
            #expect(abs(v.reduce(0, +) - 1) < 1e-4, "sigma \(sigma) keeps the total")
        }
        #expect(MaskMath.boxPass(0) == nil && MaskMath.boxPass(.nan) == nil)
        if let p = MaskMath.boxPass(.greatestFiniteMagnitude) { #expect(p.r < 2000 && p.end >= 0 && p.end < 1) } else { Issue.record("no pass for the cap") }
    }

    /// A feathered pixel mask renders the same on the CPU and Metal (`DT.render`), at a small and a large
    /// feather.
    @Test func featheredPixelMaskParity() {
        for feather in [Float(1), 4.5] {
            var d = DT.docWhite(40, 40)
            var l = DT.solidLayer("sq", DT.rect(0, 0, 40, 40), DT.rgba(0.1, 0.3, 0.8))
            var m = Surface(format: PixelFormat(mode: .grayscale, sample: .u8, alpha: false))
            m.fill(DT.rect(0, 0, 40, 40), with: [0])
            m.fill(DT.rect(10, 10, 30, 30), with: [1])
            l.mask = LayerMask(surface: m, feather: feather)
            d.layers.append(l)
            _ = DT.render(d, tol: 1.5 / 255)
        }
    }

    /// photocraft #14934 (`anti_aliased_gaussian_gives_both_measured_profiles`): the issue's document, 400 × 300,
    /// an orange (255, 128, 0) rectangle at x 100…299, y 75…224 with a black Inner Shadow, Normal 100 %, Size 10,
    /// Distance 0, Choke 0, Gaussian contour. G read from each edge inwards: with Anti-aliased the reference
    /// application's top and left edges are 65 89 107 118 124 126 127 127 128 and its bottom and right 49 74
    /// 96 112 121 125 126 127 128 (within 3 levels, upstream's tolerance); without it every edge stays at
    /// 58 81 103 116 122 125 126 127 128.
    @Test func antiAliasedInnerShadowGivesBothMeasuredProfiles() {
        let pts: [(Float, Float)] = [(0, 0), (0.117, 0.023), (0.172, 0.055), (0.234, 0.117), (0.305, 0.234), (0.383, 0.414),
                                     (0.523, 0.688), (0.617, 0.812), (0.703, 0.891), (0.805, 0.953), (1, 1)]
        let gaussian = Contour.custom(.init(name: "Gaussian", points: pts.map { CurvePoint(input: $0.0, output: $0.1) },
                                            corners: (0..<pts.count).map { $0 > 0 && $0 < pts.count - 1 }))
        func ramps(antiAlias: Bool) -> [[Float]] {
            var d = DT.docWhite(400, 300)
            var l = DT.solidLayer("orange", DT.rect(100, 75, 300, 225), DT.rgba(1, 128.0 / 255, 0))
            l.effects.items = [.innerShadow(Shadow(common: FxCommon(.normal, 1), color: .black, angle: 0, useGlobalLight: false, distance: 0,
                                                   spread: 0, size: 10, contour: gaussian, antiAlias: antiAlias, noise: 0, knocksOut: false))]
            d.layers.append(l)
            let r = DT.render(d)
            func line(_ x: Int32, _ y: Int32, _ dx: Int32, _ dy: Int32) -> [Float] { (0..<9).map { k in (r.get(x + Int32(k) * dx, y + Int32(k) * dy).y * 255).rounded() } }
            return [line(200, 75, 0, 1), line(100, 150, 1, 0), line(200, 224, 0, -1), line(299, 150, -1, 0)]
        }
        let tl: [Float] = [65, 89, 107, 118, 124, 126, 127, 127, 128], br: [Float] = [49, 74, 96, 112, 121, 125, 126, 127, 128]
        for (side, (got, want)) in zip(["top", "left", "bottom", "right"], zip(ramps(antiAlias: true), [tl, tl, br, br])) {
            #expect(zip(got, want).allSatisfy { abs($0 - $1) <= 3 }, "Anti-aliased, \(side): \(got) vs measured \(want)")
        }
        let today: [Float] = [58, 81, 103, 116, 122, 125, 126, 127, 128]
        for (side, got) in zip(["top", "left", "bottom", "right"], ramps(antiAlias: false)) {
            #expect(zip(got, today).allSatisfy { abs($0 - $1) <= 1 }, "without Anti-aliased, \(side): \(got)")
        }
    }

    /// photocraft #3646 (`a_wide_outside_stroke_is_round_not_a_polygon`): a point source with a 60 px outside
    /// stroke must stay a circle. The 5 × 5 chamfer's octagonal level set made the boundary swing about 2.5 px
    /// at this radius (about 10 px at 245 px); the exact distance keeps it within 2. On the CPU and Metal.
    @Test func aWideOutsideStrokeIsRoundNotAPolygon() {
        var d = DT.docWhite(170, 170)
        var l = DT.solidLayer("dot", DT.rect(85, 85, 86, 86), DT.rgba(1, 0, 0))
        l.effects.items = [DT.stroke(60, .outside)]
        d.layers.append(l)
        let buf = DT.render(d)
        func strokeAt(_ x: Int32, _ y: Int32) -> Bool {
            guard x >= 0 && y >= 0 && x < 170 && y < 170 else { return false }
            let p = buf.get(x, y)
            return p.z > 0.5 && p.x < 0.5
        }
        var (lo, hi) = (Double.greatestFiniteMagnitude, 0.0)
        for k in 0..<72 {
            let th = Double(k) * 2 * .pi / 72
            var (r, t) = (0.0, 0.0)
            while t < 84 {
                if strokeAt(Int32((85 + cos(th) * t).rounded()), Int32((85 + sin(th) * t).rounded())) { r = t }
                t += 0.25
            }
            lo = min(lo, r); hi = max(hi, r)
        }
        #expect(hi - lo <= 2, "the 60 px stroke boundary swings \(lo)…\(hi) px: a polygon, not a circle")
        #expect(!EffectMath.strokeOutsideExact(18) && EffectMath.strokeOutsideExact(EffectMath.strokeChamferMax) && EffectMath.strokeOutsideExact(60))
    }
}
