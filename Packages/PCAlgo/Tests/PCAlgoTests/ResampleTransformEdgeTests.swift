// Port of photocraft-algo's transform_bounds_tests.rs (reductions), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// The outline of a layer that Bicubic reduces: an upright box ends on whole, opaque pixels, any other
// is antialiased over about one pixel, and neither lets emptiness into the layer's own edge.

import Foundation
import PCFoundation
import Testing
@testable import PCAlgo

@Suite struct ResampleTransformEdgeTests {
    /// photocraft's test layer (#17885): 200 × 150 grey with a black line every 10 px, at (100, 75).
    static let area = PixelRect(x0: 100, y0: 75, x1: 300, y1: 225)
    static func layer(_ sample: SampleType = .u8, _ r: PixelRect = area) -> Surface {
        var s = Surface(format: PixelFormat(mode: .rgb, sample: sample, alpha: true))
        s.fill(r, with: [0.5, 0.5, 0.5, 1])
        for x in stride(from: r.x0, to: r.x1, by: 10) { s.fill(PixelRect(x0: x, y0: r.y0, x1: x + 1, y1: r.y1), with: [0, 0, 0, 1]) }
        for y in stride(from: r.y0, to: r.y1, by: 10) { s.fill(PixelRect(x0: r.x0, y0: y, x1: r.x1, y1: y + 1), with: [0, 0, 0, 1]) }
        return s
    }

    /// A scale about the layer's centre (200, 150), turned by `degrees`, then a move.
    static func about(_ sx: Double, _ sy: Double, _ dx: Double = 0, _ dy: Double = 0, turned degrees: Double = 0) -> Homography {
        let c = cos(degrees * .pi / 180), s = sin(degrees * .pi / 180)
        let (a, b, d, e) = (sx * c, -sy * s, sx * s, sy * c)
        return Homography([a, b, 200 - a * 200 - b * 150 + dx, d, e, 150 - d * 200 - e * 150 + dy, 0, 0, 1])
    }

    static func warp(_ s: Surface, _ h: Homography, _ backend: Backend, clip: PixelRect? = nil) -> Surface {
        TransformKit.warpSurface(s, srcRect: s.contentBounds, h: h, interp: .bicubic, clip: clip, backend: backend)
    }

    static func alphas(_ s: Surface, _ r: PixelRect) -> [Float] {
        let px = s.readRegion(r), n = s.format.channels
        return stride(from: n - 1, to: px.count, by: n).map { px[$0] }
    }

    /// The area of a quad.
    static func area(_ q: [(Double, Double)]) -> Double {
        abs((0..<4).reduce(0.0) { $0 + q[$1].0 * q[($1 + 1) % 4].1 - q[($1 + 1) % 4].0 * q[$1].1 }) / 2
    }

    /// Measured in the reference application (photocraft #25183, #28926): the layer reduced, or reduced
    /// along one axis and enlarged along the other, has these bounds at every depth, all opaque.
    @Test(arguments: [SampleType.u8, .u16, .f32], [Backend.cpu, .auto])
    func aReducedScaleHasOpaqueEdgesAtRoundedBounds(_ sample: SampleType, _ backend: Backend) {
        let src = Self.layer(sample)
        let measured: [(Homography, PixelRect)] = [
            (Self.about(0.57, 0.57), PixelRect(x0: 143, y0: 107, x1: 257, y1: 193)),
            (Self.about(0.913, 0.871, 0.37, 0.21), PixelRect(x0: 109, y0: 85, x1: 292, y1: 216)),
            (Self.about(1.303, 0.871), PixelRect(x0: 70, y0: 85, x1: 330, y1: 215)),
        ]
        for (i, (h, bounds)) in measured.enumerated() {
            let out = Self.warp(src, h, backend)
            #expect(out.contentBounds == bounds, "case \(i)")
            #expect(Self.alphas(out, bounds).allSatisfy { $0 > 1 - 1e-6 }, "case \(i): a partly transparent pixel")
            let clip = PixelRect(x0: bounds.x1 - 12, y0: bounds.y0 - 3, x1: bounds.x1 + 3, y1: bounds.y1 + 4)
            #expect(Self.warp(src, h, backend, clip: clip).readRegion(clip) == out.readRegion(clip), "case \(i): the clipped warp differs")
        }
    }

    /// A box reduced to a whole number of pixels is exactly that many, whatever rounding its matrix has
    /// been through: the editor maps the layer to a unit box and back, which leaves a trace.
    @Test(arguments: [Backend.cpu, .auto])
    func aLayerNarrowedToWholePixelsIsThatWide(_ backend: Backend) {
        let r = PixelRect(x: 10, y: 10, width: 300, height: 218), src = Self.layer(.u8, r)
        for w in [30.0, 77, 90, 91, 149, 150, 250, 299] {
            for e in [0, 1e-13, -1e-13] {
                let k = w / 300 * (1 + e), out = Self.warp(src, Homography([k, 0, 10 - 10 * k + e * 100, 0, 1, 0, 0, 0, 1]), backend)
                #expect(out.contentBounds == PixelRect(x: 10, y: 10, width: Int(w), height: 218), "\(w), off by \(e)")
                #expect(Self.alphas(out, out.contentBounds).allSatisfy { $0 == 1 }, "\(w), off by \(e)")
            }
        }
        // Halves on both sides, a hair short on one of them, round the same way.
        let h = Homography([299.0 / 300, 0, 160 - 160 * 299.0 / 300 - 1e-11, 0, 1, 0, 0, 0, 1])
        #expect(Self.warp(src, h, backend).contentBounds.width == 299)
    }

    /// Turned by a quarter or a half, or flipped, the box is upright still and ends on whole pixels too.
    @Test(arguments: [Backend.cpu, .auto])
    func quarterTurnsAndFlipsKeepHardEdges(_ backend: Backend) {
        let src = Self.layer()
        let upright = PixelRect(x0: 140, y0: 120, x1: 260, y1: 180), onSide = PixelRect(x0: 170, y0: 90, x1: 230, y1: 210)
        for (h, bounds) in [
            (Self.about(0.6, 0.4, turned: 180), upright), (Self.about(-0.6, 0.4), upright), (Self.about(0.6, -0.4), upright),
            (Self.about(0.6, 0.4, turned: 90), onSide), (Self.about(0.6, 0.4, turned: 270), onSide),
        ] {
            let out = Self.warp(src, h, backend)
            #expect(out.contentBounds == bounds, "\(h.m)")
            #expect(Self.alphas(out, bounds).allSatisfy { $0 == 1 }, "\(h.m)")
        }
    }

    /// A turned reduction, and a reducing Distort, cover exactly their quad: the alpha adds up to its
    /// area, no pixel is drawn beyond it, and one inside the outline is opaque.
    @Test(arguments: [Backend.cpu, .auto])
    func turnedAndDistortedReductionsAreAntialiasedOverOnePixel(_ backend: Backend) {
        let src = Self.layer(.f32), r = Self.area
        func quad(_ q: [SIMD2<Double>]) -> Homography { Homography.rectToQuad([100, 75, 300, 225], q)! }
        let maps = [5.0, 20, 30, 45, 61].flatMap { t in [Self.about(0.8, 0.8, turned: t), Self.about(0.4, 0.4, turned: t), Self.about(0.3, 0.9, turned: t)] } + [
            quad([SIMD2(120, 80), SIMD2(270, 95), SIMD2(255, 190), SIMD2(110, 205)]),
            quad([SIMD2(150, 100), SIMD2(200, 100), SIMD2(290, 200), SIMD2(105, 210)]),
            quad([SIMD2(100, 80), SIMD2(300, 75), SIMD2(290, 220), SIMD2(105, 225)]),
        ]
        for h in maps {
            let q = TransformKit.corners(r, h), out = Self.warp(src, h, backend), b = out.contentBounds
            let area = Self.area(q), sum = Double(Self.alphas(out, b).reduce(0, +))
            #expect(abs(sum - area) < 0.004 * area, "\(h.m): \(sum) for \(area)")
            let xs = q.map(\.0), ys = q.map(\.1)
            #expect(Double(b.x0) > xs.min()! - 1.5 && Double(b.x1) < xs.max()! + 1.5 && Double(b.y0) > ys.min()! - 1.5 && Double(b.y1) < ys.max()! + 1.5, "\(h.m): \(b)")
            let inv = h.inverse()!
            var faint = 0
            for (i, a) in Self.alphas(out, b).enumerated() where a < 0.999 {
                let x = Double(b.x0) + Double(i % b.width) + 0.5, y = Double(b.y0) + Double(i / b.width) + 0.5, (u, v) = inv.apply(x, y), j = inv.jacobian(x, y)
                let inside = u - (abs(j[0]) + abs(j[1])) > 100 && u + abs(j[0]) + abs(j[1]) < 300 && v - (abs(j[2]) + abs(j[3])) > 75 && v + abs(j[2]) + abs(j[3]) < 225
                if inside { faint += 1 }
            }
            #expect(faint == 0, "\(h.m): \(faint) see-through pixels inside")
        }
    }

    /// A smart object's box may lie between pixels, and its edges say so.
    @Test func aPlacedSmartObjectKeepsItsFractionalSize() {
        let src = Self.layer(.f32)
        for (sx, sy, dx) in [(0.57, 0.57, 0.0), (0.913, 0.871, 0.37), (0.301, 0.8, 0.5)] {
            let h = Self.about(sx, sy, dx, 0)
            let out = MeshWarp.placeSource(src, srcRect: Self.area, transform: CGAffineTransform(a: h.m[0], b: h.m[3], c: h.m[1], d: h.m[4], tx: h.m[2], ty: h.m[5]), on: .cpu)
            let area = 30000 * sx * sy, sum = Double(Self.alphas(out, out.contentBounds).reduce(0, +))
            #expect(abs(sum - area) < 0.002 * area, "\(sx) × \(sy): \(sum) for \(area)")
        }
    }

    /// What isn't reduced is drawn as before: an enlargement, a fractional move and Bilinear fade out.
    @Test func whatIsNotReducedKeepsItsSoftEdges() throws {
        let img = TestImage.make(PixelRect(x: 0, y: 0, width: 64, height: 48), channels: 4, alpha: true, seed: 3, eightBit: false)
        for (h, interp) in [(Homography([1.4, 0, 3, 0, 1.2, 0.5, 0, 0, 1]), Interp.bicubic), (Homography([1, 0, 0.25, 0, 1, 0, 0, 0, 1]), .bicubic),
                            (Homography([0.4, 0, 3.3, 0, 0.7, 0, 0, 0, 1]), .bilinear)] {
            let s = TransformKit.setup(srcRect: img.rect, h: h, clip: nil)!
            #expect(s.edge == .fade)
            #expect(try Transform.warp(img, h: h, interp: interp, on: .cpu) == TransformKit.warpCPU(img, s, interp: interp))
        }
    }

    /// A line scaled to a box that rounds to no pixel leaves a trace, at every depth.
    @Test(arguments: [SampleType.u8, .u16, .f32], [Backend.cpu, .auto])
    func aLineScaledBelowAPixelDoesNotVanish(_ sample: SampleType, _ backend: Backend) {
        var src = Surface(format: PixelFormat(mode: .rgb, sample: sample, alpha: true))
        src.fill(PixelRect(x0: 101, y0: 75, x1: 102, y1: 225), with: [0.5, 0.5, 0.5, 1])
        for h in [Homography([0.5, 0, 0, 0, 0.5, 0, 0, 0, 1]), Homography([0.3, 0, -0.2, 0, 2, 0, 0, 0, 1])] {
            #expect(!Self.warp(src, h, backend).contentBounds.isEmpty, "\(h.m)")
        }
    }

    /// Metal draws each kind of outline as the CPU does.
    @Test(.enabled(if: AlgoGPU.isAvailable))
    func metalDrawsTheSameOutline() throws {
        let img = TestImage.make(PixelRect(x: 7, y: 5, width: 90, height: 70), channels: 4, alpha: true, seed: 4, eightBit: false)
        for h in [Homography([0.6, 0, 2.2, 0, 0.45, 1.7, 0, 0, 1]), Homography([0.5, -0.3, 40, 0.3, 0.5, 0.4, 0, 0, 1]), Homography([0, -0.7, 90, 0.4, 0, 0.3, 0, 0, 1])] {
            let cpu = try Transform.warp(img, h: h, on: .cpu), gpu = try Transform.warp(img, h: h, on: .gpu)
            #expect(cpu.rect == gpu.rect && !cpu.rect.isEmpty)
            #expect(Parity.maxError(cpu, gpu, alpha: true) <= 1.0 / 255, "\(h.m): \(Parity.maxError(cpu, gpu, alpha: true))")
        }
    }

    /// The GPU stores each reduction in the surface's own depth, as the CPU's tiles do: an overshoot of
    /// the first axis that it carried into the second came out up to 4 levels off.
    @Test(.enabled(if: AlgoGPU.isAvailable), arguments: [SampleType.u8, .u16, .f32])
    func everyBackendStoresTheReductionsAlike(_ sample: SampleType) {
        let r = PixelRect(x0: 0, y0: 0, x1: 46, y1: 33), format = PixelFormat(mode: .rgb, sample: sample, alpha: true)
        var data: [Float] = []
        for y in r.y0..<r.y1 {
            for x in r.x0..<r.x1 {
                let v = Float((x * 7 + y * 13) % 23) / 22
                data += [v, 1 - v, x < 6 ? 0 : Float((x * y) % 7) / 6, (x + y) % 5 == 0 ? 0.5 : 1]
            }
        }
        var src = Surface(format: format)
        src.writeRegion(r, data)
        for h in [Homography([0.5, 0, 7.25, 0, 0.5, 5.5, 0, 0, 1]), Homography([0.4, 0, 10.25, 0, 0.7, 3.6, 0, 0, 1])] {
            for mode in [TransformKit.Mode.transform, .placed] {
                func go(_ b: Backend) -> Surface { TransformKit.warpSurface(src, srcRect: r, h: h, interp: .bicubic, clip: nil, mode: mode, backend: b) }
                let cpu = go(.cpu), gpu = go(.gpu)
                #expect(cpu.contentBounds == gpu.contentBounds)
                let worst = zip(cpu.readRegion(cpu.contentBounds), gpu.readRegion(cpu.contentBounds)).map { abs($0 - $1) }.max() ?? 1
                #expect(worst <= 1.01 / 255, "\(h.m) \(mode): \(worst * 255) levels")
            }
        }
    }
}
