// Tests for fixes taken from photocraft after this port's base (184c226a), ported from the tests
// photocraft added with them (crates/algo/src/segment/maxflow/push_relabel/tests.rs, other.rs,
// crates/algo/tests/warp_clipped.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.

import Testing
@testable import PCAlgo
import PCFoundation

@Suite struct UpstreamFixTests {
    /// photocraft #4869 `stranded_excess_terminates_and_matches_bk`: source capacities far beyond
    /// Float precision (ulp 32 at 3e8) next to small links strand excess on nodes a global relabel
    /// finds reachable from neither terminal. Those nodes used to count as admissible for each
    /// other and passed the excess back and forth forever.
    @Test func strandedExcessTerminatesAndMatchesBK() {
        var g = SelectionKit.MaxFlowGraph(nodes: 6, edges: 7)
        let t: [(Float, Float)] = [(33123824.0, 0), (347622050.0, 0), (0, 5539047.5), (76592.22, 0), (3514.0022, 0), (0, 13670.268)]
        for (i, w) in t.enumerated() { g.addTWeights(i, w.0, w.1) }
        let e: [(Int, Int, Float)] = [(0, 1, 0), (0, 3, 0.0007301044), (1, 2, 2.803e-42), (1, 4, 8.160078), (2, 5, 3.1224866e-7), (3, 4, 28.512966), (4, 5, 4.099367)]
        for (i, j, c) in e { g.addEdge(i, j, c, c) }
        var bk = g
        var checks = 0
        let flow = g.pushRelabel { checks += 1; return checks > 1000 }
        let bkFlow = bk.maxflowBK()
        guard let flow else { Issue.record("push/relabel did not terminate"); return }
        #expect(abs(flow - bkFlow) <= 1e-6 * bkFlow)
        #expect((0..<6).map { g.inSource($0) } == (0..<6).map { bk.inSource($0) })
    }

    /// photocraft #4738 `offset_limits_match_equivalent_small_offsets_for_every_edge_policy`: an
    /// offset at the Int32 limits moves samples exactly as the equivalent small offset does.
    @Test func offsetLimitsMatchEquivalentSmallOffsets() {
        for b in [PixelRect(x0: 0, y0: 0, x1: 3, y1: 5), PixelRect(x0: -7, y0: 11, x1: -4, y1: 16)] {
            let img = FloatImage(rect: b, channels: 4, data: (0..<(3 * 5 * 4)).map { Float($0) * 0.125 - 2 })
            let ctx = FilterContext(bounds: b, mode: .rgb, alpha: true)
            for policy in UndefinedAreas.allCases {
                for dx in [Int32.min, Int32.max, -8, 0, 7] {
                    for dy in [Int32.min, Int32.max, -9, 0, 6] {
                        func reduce(_ d: Int32, _ size: Int32) -> Int32 {
                            policy == .wrap ? Int32(((Int64(d) % Int64(size)) + Int64(size)) % Int64(size)) : min(max(d, -100), 100)
                        }
                        let (rx, ry) = (reduce(dx, 3), reduce(dy, 5))
                        var expected: [Float] = []
                        for y in b.y0..<b.y1 {
                            for x in b.x0..<b.x1 {
                                for c in 0..<4 { expected.append(img.getEdge(x - rx, y - ry, c, policy.edge, b)) }
                            }
                        }
                        #expect(Offset(horizontal: dx, vertical: dy, undefined: policy).cpu(img, out: b, ctx: ctx).data == expected, "\(b) \(policy) \(dx) \(dy)")
                        // The offsets handed to the shader give the same picture and keep `x − dx` in 32 bits.
                        let (gx, gy) = (Offset.reduced(dx, b.width, policy), Offset.reduced(dy, b.height, policy))
                        #expect(Offset(horizontal: gx, vertical: gy, undefined: policy).cpu(img, out: b, ctx: ctx).data == expected)
                        #expect(abs(Int(gx)) <= b.width && abs(Int(gy)) <= b.height)
                    }
                }
            }
        }
    }

    /// photocraft #4738 `offset_wrap_handles_bounds_at_signed_coordinate_limits`.
    @Test func offsetWrapHandlesBoundsAtCoordinateLimits() {
        for start in [Int32.min, Int32.max - 3] {
            let b = PixelRect(x0: start, y0: start, x1: start + 3, y1: start + 3)
            let img = FloatImage(rect: b, channels: 1, data: (0..<9).map(Float.init))
            let out = Offset(horizontal: .min, vertical: .min, undefined: .wrap).cpu(img, out: b, ctx: FilterContext(bounds: b, mode: .grayscale, alpha: false))
            #expect(out.data == [8, 6, 7, 2, 0, 1, 5, 3, 4])
        }
    }

    /// photocraft #5451: the source-centre fallback of a far-origin source rect is summed without
    /// overflowing Int32.
    @Test func prefilterCentreOfAFarSourceRectDoesNotOverflow() {
        let far = PixelRect(x0: 1_500_000_000, y0: 1_500_000_000, x1: 1_500_000_032, y1: 1_500_000_032)
        #expect(TransformKit.prefilter(srcRect: far, h: .identity, interp: .bilinear, clip: nil) == nil)
    }

    /// A sprite whose edge pixels are half transparent (photocraft #6203).
    static func softEdgedSprite() -> Surface {
        var s = Surface(format: PixelFormat(mode: .rgb, sample: .u8, alpha: true))
        s.fill(PixelRect(x0: 10, y0: 10, x1: 30, y1: 30), with: [0.8, 0.6, 0.4, 0.5])
        s.fill(PixelRect(x0: 11, y0: 11, x1: 29, y1: 29), with: [0.8, 0.6, 0.4, 1])
        return s
    }

    static func worstColourOffset(_ out: Surface) -> Float {
        var worst: Float = 0
        let b = out.contentBounds
        for y in b.y0..<b.y1 {
            for x in b.x0..<b.x1 {
                let p = out.pixel(x: x, y: y)
                if p[3] > 0 { for i in 0..<3 { worst = max(worst, abs(p[i] - [0.8, 0.6, 0.4][i])) } }
            }
        }
        return worst
    }

    /// photocraft #6203 `rotation_keeps_the_colour_of_a_soft_edged_sprite`: a bicubic rotation
    /// overshoots the alpha past 1 next to partly transparent pixels; the colour must stay the
    /// sprite's and not grow with the overshoot into a light border.
    @Test(arguments: [Backend.cpu, .auto])
    func rotationKeepsTheColourOfASoftEdgedSprite(_ backend: Backend) throws {
        let s = Self.softEdgedSprite()
        let c = 20.0, k = 0.5.squareRoot() * 10
        let h = try #require(Homography.rectToQuad([10, 10, 30, 30], [SIMD2(c, c - 2 * k), SIMD2(c + 2 * k, c), SIMD2(c, c + 2 * k), SIMD2(c - 2 * k, c)]))
        for interp in [Interp.bicubic, .bilinear] {
            let out = Transform.warpSurface(s, srcRect: s.contentBounds, h: h, interp: interp, on: backend)
            #expect(Self.worstColourOffset(out) <= 1.0 / 255.0, "\(interp)")
        }
    }

    /// photocraft #6203 `a_rotated_soft_edged_sprite_keeps_its_colour` (mesh warp).
    @Test(arguments: [Backend.cpu, .auto])
    func meshRotationKeepsTheColourOfASoftEdgedSprite(_ backend: Backend) {
        let s = Self.softEdgedSprite()
        let k = 0.5.squareRoot()
        let out = MeshWarp.warpMeshSurface(s, srcRect: s.contentBounds, map: { x, y in
            (20 + (x - 20) * k - (y - 20) * k, 20 + (x - 20) * k + (y - 20) * k)
        }, interp: .bicubic, on: backend)
        #expect(Self.worstColourOffset(out) <= 1.0 / 255.0)
    }

    /// photocraft #3415: an edge tangent is an axis, so a link along an edge costs the same
    /// whichever way the gradient that defined the tangent points.
    @Test func magneticLassoDirectionCostIgnoresGradientPolarity() {
        let t = SIMD2<Float>(1, 0), r = SIMD2<Float>(-1, 0)
        let along = MagneticLasso.directionCost(t, t, 1, 0, 1)
        #expect(abs(along) < 1e-6)
        #expect(abs(MagneticLasso.directionCost(t, r, 1, 0, 1) - along) < 1e-6)
        #expect(abs(MagneticLasso.directionCost(r, t, 1, 0, 1) - along) < 1e-6)
        #expect(MagneticLasso.directionCost(t, t, 0, 1, 1) > 0.6)
    }

    /// photocraft #8544 `small_gaussian_radii_blur_smoothly`: below 1 the kernel's variance is the
    /// radius squared and grows smoothly; from 1 up the kernel is unchanged.
    @Test func smallGaussianRadiiBlurSmoothly() {
        func spread(_ k: [Float]) -> Float {
            let r = Float(k.count / 2)
            return k.enumerated().reduce(0) { $0 + $1.element * (Float($1.offset) - r) * (Float($1.offset) - r) }
        }
        var last: Float = 0
        for step in 1...20 {
            let radius = Float(step) * 0.05
            let k = BlurCore.gaussianBlurKernel(radius)
            #expect(abs(k.reduce(0, +) - 1) < 1e-5, "normalised at \(radius)")
            if radius < 1 { #expect(abs(spread(k) - radius * radius) < 1e-4, "variance at \(radius): \(spread(k))") }
            #expect(spread(k) > last, "grows at \(radius)")
            last = spread(k)
        }
        for radius: Float in [1, 1.5, 2.7, 4] { #expect(BlurCore.gaussianBlurKernel(radius) == BlurCore.gaussianKernel(radius)) }
    }

    /// photocraft #9959: the clouds' tails are compressed, not clipped onto the two colours, and
    /// the mid-tones keep their slope.
    @Test func cloudsDoNotClipToTheColours() {
        let b = PixelRect(x0: 0, y0: 0, x1: 256, y1: 256)
        let f = Clouds(seed: 7, difference: false, foreground: SIMD4(0, 0, 0, 1), background: SIMD4(1, 1, 1, 1))
        let src = FloatImage(rect: b, channels: 4)
        let out = f.cpu(src, out: b, ctx: FilterContext(bounds: b, mode: .rgb, alpha: true))
        var lo: Float = 1, hi: Float = 0, sum: Float = 0
        for i in stride(from: 0, to: out.data.count, by: 4) { lo = min(lo, out.data[i]); hi = max(hi, out.data[i]); sum += out.data[i] }
        let mean = sum / Float(out.data.count / 4)
        #expect(lo > 0 && hi < 1, "\(lo)…\(hi)")
        #expect(hi - lo > 0.6, "\(lo)…\(hi)")
        #expect(abs(mean - 0.5) < 0.1, "\(mean)")
    }

    /// photocraft #5745 `an_image_wholly_inside_the_composite_still_gets_its_side`: the first
    /// image covers the whole grid, the second only its right part, all of it overlap. It used to
    /// be skipped, so the first image kept everything.
    @Test func anImageWhollyInsideTheCompositeStillGetsItsSide() {
        let (w, h) = (120, 40)
        let luma = [[Float]](repeating: [Float](repeating: 0.5, count: w * h), count: 2)
        let cover = [[Bool](repeating: true, count: w * h), (0..<(w * h)).map { $0 % w >= 70 }]
        let labels = Panorama.seamLabels(width: w, height: h, luma: luma, cover: cover, order: [0, 1])
        for y in 0..<h {
            #expect(labels[y * w + 5] == 0 && labels[y * w + w - 1] == 1, "row \(y)")
            let row = Array(labels[(y * w)..<((y + 1) * w)])
            let first = row.firstIndex(of: 1) ?? 0
            #expect(first >= 70 && row[first...].allSatisfy { $0 == 1 }, "row \(y)")
        }
        // An image centred on the composite has no side: the first image keeps the overlap.
        let centred = [[Bool](repeating: true, count: w * h), (0..<(w * h)).map { (20..<100).contains($0 % w) }]
        #expect(Panorama.seamLabels(width: w, height: h, luma: luma, cover: centred, order: [0, 1]).allSatisfy { $0 == 0 })
        let same = [[Bool]](repeating: [Bool](repeating: true, count: w * h), count: 2)
        #expect(Panorama.seamLabels(width: w, height: h, luma: luma, cover: same, order: [0, 1]).allSatisfy { $0 == 0 })
    }

    // MARK: CMYK samples are ink

    /// A CMYK image without alpha: four inks per pixel, values in 0…1.
    static func cmyk(_ b: PixelRect, _ px: (Int32, Int32) -> [Float]) -> FloatImage {
        var data: [Float] = []
        for y in b.y0..<b.y1 { for x in b.x0..<b.x1 { data += px(x, y) } }
        return FloatImage(rect: b, channels: 4, data: data)
    }

    static func cmykCtx(_ b: PixelRect) -> FilterContext { FilterContext(bounds: b, mode: .cmyk, alpha: false) }

    /// photocraft #4222: Find Edges writes the edge strength as ink in CMYK, so a flat area is
    /// paper white (no ink), not 100 % ink; Solarize inverts the channels below 50 % ink.
    @Test func findEdgesAndSolarizeTreatCMYKAsInk() throws {
        let b = PixelRect(x0: 0, y0: 0, x1: 12, y1: 12)
        let flat = Self.cmyk(b) { _, _ in [0.3, 0.3, 0.3, 0.3] }
        let inner = PixelRect(x0: 2, y0: 2, x1: 10, y1: 10)
        let edges = try FilterEngine.apply(FindEdges(), to: flat, output: inner, context: Self.cmykCtx(b), on: .cpu)
        #expect(edges.data.allSatisfy { $0 == 0 }, "flat CMYK is no ink")
        let rgb = try FilterEngine.apply(FindEdges(), to: flat, output: inner, context: FilterContext(bounds: b, mode: .rgb, alpha: true), on: .cpu)
        #expect(rgb.data.enumerated().allSatisfy { $0.offset % 4 == 3 || $0.element == 1 }, "flat RGB is white")

        let sol = Solarize().cpu(Self.cmyk(b) { _, _ in [0.2, 0.8, 0.5, 0.4] }, out: b, ctx: Self.cmykCtx(b))
        #expect(Array(sol.data[0..<4]).enumerated().allSatisfy { abs($0.element - [0.8, 0.8, 0.5, 0.6][$0.offset]) < 1e-6 })

        let noisy = Self.cmyk(b) { x, y in [Float((x * 7 + y * 3) % 11) / 10, Float((x + y * 5) % 7) / 6, Float(x % 3) / 2, Float(y % 4) / 3] }
        try Parity.check(FindEdges(), src: noisy, out: inner, ctx: Self.cmykCtx(b))
        try Parity.check(Solarize(), src: noisy, ctx: Self.cmykCtx(b))
    }

    /// photocraft #7076: in CMYK the Custom filter runs on 1 − ink, so a positive offset brightens.
    @Test func customOffsetBrightensInCMYK() throws {
        let b = PixelRect(x0: 0, y0: 0, x1: 10, y1: 10)
        let src = Self.cmyk(b) { _, _ in [0.5, 0.5, 0.5, 0.5] }
        var k = [Float](repeating: 0, count: 25)
        k[12] = 1
        let f = CustomKernel(kernel: k, scale: 1, offset: 51)
        let inner = PixelRect(x0: 2, y0: 2, x1: 8, y1: 8)
        let out = try FilterEngine.apply(f, to: src, output: inner, context: Self.cmykCtx(b), on: .cpu)
        #expect(out.data.allSatisfy { abs($0 - 0.3) < 1e-5 }, "less ink: \(out.data[0])")
        let rgb = try FilterEngine.apply(f, to: src, output: inner, context: FilterContext(bounds: b, mode: .rgb, alpha: true), on: .cpu)
        #expect(abs(rgb.data[0] - 0.7) < 1e-5)
        try Parity.check(f, src: src, out: inner, ctx: Self.cmykCtx(b))
    }

    /// The Gaussian Blur filter itself below radius 1, CPU against Metal over the channel
    /// variants, with the source sized by the filter's halo: the wider kernel must fit in it.
    @Test func smallGaussianRadiiMatchOnMetal() throws {
        for radius: Float in [0.1, 0.3, 0.95] { try Parity.checkVariants(GaussianBlur(radius: radius)) }
    }

    /// CMYK with alpha is two planes on Metal, (c, m, y, a) and (k, 0, 0, a): the ink rules hold
    /// on both and alpha stays untouched.
    @Test func cmykWithAlphaMatchesOnMetal() throws {
        let b = PixelRect(x0: 0, y0: 0, x1: 12, y1: 12), inner = PixelRect(x0: 2, y0: 2, x1: 10, y1: 10)
        var data: [Float] = []
        for y in 0..<12 { for x in 0..<12 { data += [Float((x * 7 + y * 3) % 11) / 10, Float((x + y * 5) % 7) / 6, Float(x % 3) / 2, Float(y % 4) / 3, Float((x + y) % 5) / 4] } }
        let src = FloatImage(rect: b, channels: 5, data: data)
        let ctx = FilterContext(bounds: b, mode: .cmyk, alpha: true)
        var k = [Float](repeating: 0, count: 25)
        k[12] = 2; k[11] = -0.5; k[13] = -0.5
        try Parity.check(FindEdges(), src: src, out: inner, ctx: ctx)
        try Parity.check(Solarize(), src: src, ctx: ctx)
        try Parity.check(CustomKernel(kernel: k, scale: 1, offset: 20), src: src, out: inner, ctx: ctx)
        let sol = Solarize().cpu(src, out: b, ctx: ctx)
        #expect(stride(from: 4, to: sol.data.count, by: 5).allSatisfy { sol.data[$0] == src.data[$0] }, "alpha untouched")
    }

    /// photocraft #8946 `a_huge_canvas_gets_a_coarser_field_not_a_huge_one`: 400,000² px at 2 px per node would be
    /// 4·10¹⁰ nodes.
    @Test func aHugeCanvasGetsACoarserLiquifyField() {
        let f = LiquifyField(bounds: PixelRect(x0: 0, y0: 0, x1: 400_000, y1: 400_000), cell: 2)
        #expect(f.w * f.h <= LiquifyField.maxNodes && f.d.count == f.w * f.h && f.freeze.count == f.d.count)
        #expect(f.cell > 64)
        #expect(LiquifyField(bounds: PixelRect(x0: 0, y0: 0, x1: 100, y1: 100), cell: 2).cell == 2)
    }

    /// photocraft #8946: Smart Blur and Lens Blur size their source window by the 100 px their kernels use.
    @Test func blurHalosFollowTheKernelsClamp() {
        let b = PixelRect(x0: 0, y0: 0, x1: 10, y1: 10)
        #expect(SmartBlur(radius: 1e9).halo(bounds: b) == SmartBlur(radius: 100).halo(bounds: b))
        #expect(LensBlur(radius: 1e9).halo(bounds: b) == LensBlur(radius: 100).halo(bounds: b))
        #expect(SmartBlur(radius: 3).halo(bounds: b) == .radius(4))
    }

    /// photocraft #8946 `tiny_scales_do_not_get_a_weight_per_covered_sample`: a reduction by a
    /// tiny scale covers millions of source samples per output sample; only the ones in the
    /// content get a weight, the rest fold onto its ends or into `outside`.
    @Test func tinyScalesDoNotGetAWeightPerCoveredSample() {
        for kernel in [ResampleKit.Kernel.bilinear, .keys(a: -0.5, stretch: 1.0)] {
            for edge: (Int32, Int32)? in [nil, (0, 99)] {
                for t in ResampleKit.taps(0, 3, 1e-6, kernel, edge, (0, 99)) {
                    #expect(t.weights.count <= 100, "\(t.weights.count)")
                    let total = t.weights.reduce(0, +) + t.outside
                    #expect(abs(total - 1) < 1e-3, "\(total)")
                }
            }
        }
    }

    /// photocraft #8946 `a_thin_image_with_turned_variants_does_not_get_a_quadratic_mosaic`:
    /// 40000×1 plus its 90° copy (1×40000) is about 1.6 billion mosaic cells for 80000 pixels.
    @Test func aThinImageWithTurnedVariantsDoesNotGetAQuadraticMosaic() {
        #expect(InpaintKit.mosaicSize(40_000, 1, 8, [(1, 40_000)]) == nil)
        #expect(InpaintKit.mosaicSize(Int.max, 1, 8, [(1, 1)]) == nil)
        let ok = InpaintKit.mosaicSize(100, 100, 8, [(100, 100)])
        #expect(ok?.0 == 208 && ok?.1 == 108)
        #expect(InpaintKit.variantDims(40_000, 1, 90, 1) == (1, 40_000))
    }

    /// photocraft #8946 `a_mesh_flung_across_the_coordinate_range_gets_no_per_tile_bookkeeping`:
    /// about 8000 × 8000 destination tiles from three vertices.
    @Test(.timeLimit(.minutes(1))) func aMeshFlungAcrossTheCoordinateRangeGetsNoPerTileBookkeeping() {
        var src = Surface(format: PixelFormat(mode: .rgb, sample: .u8, alpha: true))
        let r = PixelRect(x0: 0, y0: 0, x1: 40, y1: 24)
        src.fill(r, with: [0.5, 0.5, 0.5, 1])
        let far = 1_000_000.0
        let verts = [MeshWarp.Vertex(dst: SIMD2(-far, -far), src: SIMD2(0, 0)), MeshWarp.Vertex(dst: SIMD2(far, -far), src: SIMD2(40, 0)),
                     MeshWarp.Vertex(dst: SIMD2(0, far), src: SIMD2(0, 24))]
        let out = MeshWarp.warpTriangles(src, srcRect: r, verts: verts, tris: [SIMD3(0, 1, 2)], interp: .nearest, on: .cpu)
        #expect(out.contentBounds.isEmpty)
        // An ordinary mesh still draws.
        let near = [MeshWarp.Vertex(dst: SIMD2(0, 0), src: SIMD2(0, 0)), MeshWarp.Vertex(dst: SIMD2(80, 0), src: SIMD2(40, 0)),
                    MeshWarp.Vertex(dst: SIMD2(0, 48), src: SIMD2(0, 24))]
        #expect(!MeshWarp.warpTriangles(src, srcRect: r, verts: near, tris: [SIMD3(0, 1, 2)], interp: .nearest, on: .cpu).contentBounds.isEmpty)
    }

    /// photocraft #8946 `zero_width_images_complete_without_sizing_by_height`: a zero-width image
    /// has no pixels however tall it is claimed to be.
    @Test(.timeLimit(.minutes(1))) func zeroWidthImagesCompleteWithoutWalkingTheirHeight() {
        #expect(InpaintKit.complete(width: 0, height: 1 << 40, channels: 3, image: [], hole: []) == [])
        #expect(InpaintKit.complete(width: 1 << 40, height: 0, channels: 3, image: [], hole: []) == [])
    }

    /// photocraft #8946: a windowed filter whose radius asks for a huge source window per tile is
    /// refused before the window is read; ordinary radii run.
    @Test func aHugeSourceWindowIsRefused() throws {
        var s = Surface(format: PixelFormat(mode: .rgb, sample: .u8, alpha: true))
        let r = PixelRect(x0: 0, y0: 0, x1: 16, y1: 16)
        s.fill(r, with: [0.5, 0.5, 0.5, 1])
        #expect(throws: FilterError.self) { try FilterEngine.apply(Minimum(radius: 1e9), to: &s, area: r, bounds: r, on: .cpu) }
        try FilterEngine.apply(Minimum(radius: 2), to: &s, area: r, bounds: r, on: .cpu)
        #expect(FilterEngine.fitsSourceWindow(PixelRect(x0: 0, y0: 0, x1: 30_000, y1: 30_000), tile: 2048, reach: 3001, channels: 5))
        #expect(!FilterEngine.fitsSourceWindow(r, tile: 2048, reach: .max, channels: 4))
    }
}
