// Port of photocraft-algo (crates/algo/src/transform/per_direction_tests.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// A transform reduces each direction of its source only as much as it shrinks it (#4864, #27069).

import Foundation
import Testing
@testable import PCAlgo
import PCFoundation

@Suite struct ResampleTransformPerDirectionTests {
    typealias Quad = [(Double, Double)]

    static func map(_ w: Double, _ h: Double, _ q: Quad) -> Homography {
        Homography.rectToQuad([0, 0, w, h], q.map { SIMD2($0.0, $0.1) })!
    }

    /// `w` × `h` RGB with alpha at `sample` depth whose pixel (x, y) is `f(x, y)`.
    static func paint(_ w: Int, _ h: Int, _ sample: SampleType, _ f: (Int, Int) -> SIMD4<Float>) -> Surface {
        var s = Surface(format: PixelFormat(mode: .rgb, sample: sample, alpha: true))
        var px = [Float](repeating: 0, count: w * h * 4)
        for y in 0..<h { for x in 0..<w { let v = f(x, y); for c in 0..<4 { px[(y * w + x) * 4 + c] = v[c] } } }
        s.writeRegion(PixelRect(x: 0, y: 0, width: w, height: h), px)
        return s
    }

    /// 64 × 64 opaque white lines on black, `width` px wide every `period` px: columns when
    /// `vertical`, rows otherwise.
    static func lines(_ sample: SampleType, vertical: Bool, width: Int, period: Int) -> Surface {
        paint(64, 64, sample) { x, y in
            let v: Float = (vertical ? x : y) % period >= period - width ? 1 : 0
            return SIMD4(v, v, v, 1)
        }
    }

    /// Channel `c` of row `y` of `s` over `xs`.
    static func row(_ s: Surface, _ y: Int, _ xs: Range<Int>, channel c: Int = 0) -> [Float] {
        let px = s.readRegion(PixelRect(x: xs.lowerBound, y: y, width: xs.count, height: 1))
        return stride(from: c, to: px.count, by: s.channels).map { px[$0] }
    }

    static func skip(_ backend: Backend) -> Bool { backend == .gpu && !AlgoGPU.isAvailable }

    /// 100 % × 25 % shrinks only y, so 1 px columns keep their full contrast along x. One factor for
    /// both axes, √|det J|, averaged them to flat grey below 25 %, where it falls under a half. The
    /// shrunk axis is still prefiltered: rows 3 px apart come out an even third grey instead of
    /// aliasing into bands (as they did at 25 %, where the one factor reduced nothing).
    @Test(arguments: [Backend.cpu, .gpu])
    func aOneAxisReductionKeepsTheOtherAxisSharp(_ backend: Backend) {
        if Self.skip(backend) { return }
        for height in [16, 12] {
            let h = Self.map(64, 64, [(0, 0), (64, 0), (64, Double(height)), (0, Double(height))])
            for sample in SampleType.allCases {
                let columns = Self.lines(sample, vertical: true, width: 1, period: 2)
                let o = Transform.warpSurface(columns, srcRect: columns.contentBounds, h: h, interp: .bicubic, on: backend)
                let r = Self.row(o, height / 2, 4..<61)
                let least = zip(r, r.dropFirst()).map { abs($0 - $1) }.min()!
                #expect(least > 0.9, "\(sample), 64 × \(height): neighbouring columns only \(least) apart")
                if height == 16 {
                    let rows = Self.lines(sample, vertical: false, width: 1, period: 3)
                    let p = Transform.warpSurface(rows, srcRect: rows.contentBounds, h: h, interp: .bicubic, on: backend)
                    let off = (2..<14).map { abs(p.pixel(x: 32, y: Int32($0))[0] - 1.0 / 3) }.max()!
                    #expect(off < 0.1, "\(sample): a row \(off) off a third grey")
                }
            }
        }
    }

    /// Both axes shrink, by different amounts (87.5 % × 25 %). Each needs its own filter: one
    /// designed for 25 % blurs 4 px bars that only shrink to 87.5 % along x.
    @Test(arguments: [Backend.cpu, .gpu])
    func unequalReductionsFilterEachAxisForItsOwnScale(_ backend: Backend) {
        if Self.skip(backend) { return }
        let h = Self.map(64, 64, [(0, 0), (56, 0), (56, 16), (0, 16)])
        for sample in SampleType.allCases {
            let s = Self.lines(sample, vertical: true, width: 4, period: 8)
            let r = Self.row(Transform.warpSurface(s, srcRect: s.contentBounds, h: h, interp: .bicubic, on: backend), 8, 4..<51)
            let steepest = zip(r, r.dropFirst()).map { abs($0 - $1) }.max()!
            #expect(steepest > 0.8, "\(sample): bar edges blurred along x, steepest step \(steepest)")
        }
    }

    /// Squashed to 100 % × 25 % and less, the layer's left and right edges stay as crisp as a direct
    /// (Bilinear) sample. The one factor also reduced x and softened them.
    @Test(arguments: [Backend.cpu, .gpu])
    func aOneAxisReductionKeepsTheSideEdgesSharp(_ backend: Backend) {
        if Self.skip(backend) { return }
        for height in [16.0, 12] {
            let h = Self.map(64, 64, [(10, 0), (74, 0), (74, height), (10, height)])
            for sample in SampleType.allCases {
                let s = Self.paint(64, 64, sample) { _, _ in SIMD4(0.5, 0.5, 0.5, 1) }
                let bc = Transform.warpSurface(s, srcRect: s.contentBounds, h: h, interp: .bicubic, on: backend)
                let bl = Transform.warpSurface(s, srcRect: s.contentBounds, h: h, interp: .bilinear, on: backend)
                for x in [Int32(9), 10, 11, 72, 73, 74] {
                    let a = bc.pixel(x: x, y: 6)[3], b = bl.pixel(x: x, y: 6)[3]
                    #expect(abs(a - b) < 0.02, "\(sample), 64 × \(height), x \(x): Bicubic alpha \(a), Bilinear \(b)")
                }
            }
        }
    }

    /// A rhombus squashed to 25 % along its diagonal (rotated 45°, then squashed vertically). Both
    /// columns of the map are 73 % long, so prefiltering each axis by its column alone left the warp
    /// a 34 % reduction along the slant, and 2 px diagonal stripes came out as moiré (standard
    /// deviation 0.27 around the 0.5 grey they average to, at 8 bits).
    @Test(arguments: [Backend.cpu, .gpu])
    func aSquashAlongASlantDoesNotAlias(_ backend: Backend) {
        if Self.skip(backend) { return }
        let k = 0.5.squareRoot() * 128
        let h = Self.map(128, 128, [(0, 0), (k, k / 4), (0, k / 2), (-k, k / 4)])
        for sample in SampleType.allCases {
            let s = Self.paint(128, 128, sample) { x, y in let v: Float = (x + y) % 4 < 2 ? 1 : 0; return SIMD4(v, v, v, 1) }
            let o = Transform.warpSurface(s, srcRect: s.contentBounds, h: h, interp: .bicubic, on: backend)
            let b = o.contentBounds, px = o.readRegion(b), w = b.width
            var v: [Double] = []
            for y in 1..<(b.height - 1) {
                for x in 1..<(w - 1) where (-1...1).allSatisfy({ j in (-1...1).allSatisfy { i in px[((y + j) * w + x + i) * 4 + 3] > 0.999 } }) {
                    v.append(Double(px[(y * w + x) * 4]))
                }
            }
            let mean = v.reduce(0, +) / Double(v.count)
            let sd = (v.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(v.count)).squareRoot()
            #expect(v.count > 1000 && abs(mean - 0.5) < 0.02 && sd < 0.1, "\(sample): \(v.count) pixels, mean \(mean), sd \(sd)")
        }
    }

    /// A uniform reduction, turned or not, keeps one factor for both axes, whatever rounding leaves
    /// in the lengths of its columns.
    @Test func aUniformScaleKeepsOneFactorAtEveryAngle() {
        let r = PixelRect(x: 0, y: 0, width: 6000, height: 4000)
        for degrees in stride(from: 0, to: 360, by: 7) {
            let (s, c) = (sin(Double(degrees) * .pi / 180), cos(Double(degrees) * .pi / 180))
            let quad: Quad = [(0.0, 0.0), (6000, 0), (6000, 4000), (0, 4000)].map { (0.5 * (c * $0.0 - s * $0.1) + 17.3, 0.5 * (s * $0.0 + c * $0.1) - 4.1) }
            let h = Self.map(6000, 4000, quad)
            let one = h.localScale(3000, 2000)
            let k = TransformKit.affineScales(h, r, one: one)
            #expect(k?.x == one && k?.y == one, "\(degrees) degrees: \(String(describing: k))")
        }
    }

    /// A skew that also flattens keeps the detail across its columns.
    @Test(arguments: [Backend.cpu, .gpu])
    func aFlatteningSkewKeepsItsColumns(_ backend: Backend) {
        if Self.skip(backend) { return }
        for height in [16, 12] {
            let h = Self.map(64, 64, [(0, 0), (64, 0), (70, Double(height)), (6, Double(height))])
            let s = Self.lines(.u8, vertical: true, width: 1, period: 3)
            let r = Self.row(Transform.warpSurface(s, srcRect: s.contentBounds, h: h, interp: .bicubic, on: backend), height / 2, 10..<60)
            let (lo, hi) = (r.min()!, r.max()!)
            #expect(hi - lo > 0.8, "64 × \(height): columns only span \(lo) to \(hi)")
        }
    }

    /// The reduction lands where the map says for a factor that is no fraction of the size: an edge
    /// at x = 120 of 200 px, brought to 37 % along x and moved by 5.25, is half covered at 49.65.
    @Test(arguments: [Backend.cpu, .gpu])
    func aReductionByAnOddFactorStaysInPlace(_ backend: Backend) {
        if Self.skip(backend) { return }
        let s = Self.paint(200, 80, .f32) { x, _ in x < 120 ? SIMD4(1, 1, 1, 1) : SIMD4(0, 0, 0, 1) }
        for (sx, sy) in [(0.37, 1.0), (0.37, 0.61), (0.37, 2.0)] {
            let o = Transform.warpSurface(s, srcRect: s.contentBounds, h: Homography([sx, 0, 5.25, 0, sy, 0, 0, 0, 1]), interp: .bicubic, on: backend)
            // The area under the profile is the edge's position, whatever the filter's width.
            let edge = 30 + Double(Self.row(o, 20, 30..<65).reduce(0, +))
            #expect(abs(edge - (120 * sx + 5.25)) < 0.05, "\(sx) × \(sy): the edge is at \(edge)")
        }
    }

    /// Bilinear and Nearest sample the source as it is; Perspective Crop keeps one factor for both axes.
    @Test func onlyBicubicIsReducedFirst() {
        let r = PixelRect(x: 0, y: 0, width: 64, height: 64)
        func steps(_ sx: Double, _ sy: Double, _ interp: Interp, crop: Bool = false) -> [[Double]] {
            TransformKit.reductions(srcRect: r, h: Homography([sx, 0, 0, 0, sy, 0, 0, 0, 1]), interp: interp, clip: nil, mode: crop ? .crop : .transform).map { [$0.sx, $0.sy] }
        }
        #expect(steps(1, 0.25, .bicubic) == [[1, 0.25]])
        #expect(steps(0.875, 0.25, .bicubic) == [[0.875, 1], [1, 0.25]])
        #expect(steps(-0.5, 3, .bicubic) == [[0.5, 1]])
        #expect(steps(0.001, 1, .bicubic) == [[1.0 / 64, 1]])
        for (sx, sy) in [(1.0, 1.0), (-1, 1), (1.7, 1.7), (1, 3), (0.9995, 1)] { #expect(steps(sx, sy, .bicubic).isEmpty, "\(sx) × \(sy)") }
        #expect(steps(0.1, 0.1, .bilinear).isEmpty && steps(0.1, 0.1, .nearest).isEmpty)
        #expect(steps(0.25, 0.25, .bilinear, crop: true) == [[0.25, 0.25]])
        #expect(steps(1, 0.2, .bicubic, crop: true) == [[0.5, 0.5]])
        #expect(steps(0.9, 0.9, .bicubic, crop: true).isEmpty)
    }
}
