// Port of photocraft-algo (crates/algo/src/transform/per_direction_tests.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// Bicubic by a perspective map (a Distort) filters every pixel for its own reduction (#4864, #27069).

import Foundation
import Testing
@testable import PCAlgo
import PCFoundation

@Suite struct ResampleTransformPerspectiveTests {
    typealias PD = ResampleTransformPerDirectionTests
    typealias Quad = [(Double, Double)]

    /// The reporter's kind of Distort (#4864): a long, nearly vertical left side, converging into
    /// a thin sliver at the bottom right; 1000 × 750 → (50,50), (880,600), (900,650), (60,700).
    static func wedge(_ w: Double, _ h: Double) -> Quad {
        [(0.05 * w, h / 15), (0.88 * w, 0.8 * h), (0.9 * w, 0.8 * h + h / 15), (0.06 * w, 0.8 * h + 2 * h / 15)]
    }

    /// The left side magnified 2.2× across x, converging to the right: 1000 × 750 → (20,0),
    /// (300,330), (300,420), (0,750).
    static func q6(_ w: Double, _ h: Double) -> Quad { [(0.02 * w, 0), (0.3 * w, 0.44 * h), (0.3 * w, 0.56 * h), (0, h)] }

    static func trapezoid(_ w: Double, _ h: Double) -> Quad { [(0, 0), (w, 0), (0.75 * w, 0.375 * h), (0.25 * w, 0.375 * h)] }

    static func map(_ q: (Double, Double) -> Quad, _ w: Int, _ h: Int) -> Homography { PD.map(Double(w), Double(h), q(Double(w), Double(h))) }

    static func warp(_ s: Surface, _ r: PixelRect, _ h: Homography, _ interp: Interp = .bicubic, clip: PixelRect? = nil, _ backend: Backend = .cpu) -> Surface {
        TransformKit.warpSurface(s, srcRect: r, h: h, interp: interp, clip: clip, backend: backend)
    }

    /// The reporter's kind of test card, 1000 × 750: white, a 4 px black border, and 50 px red
    /// and blue bars across rows 150..<600.
    static func testCard() -> Surface {
        PD.paint(1000, 750, .u8) { x, y in
            if x < 4 || y < 4 || x >= 996 || y >= 746 { return SIMD4(0, 0, 0, 1) }
            if (150..<600).contains(y) { return (x / 50) % 2 == 0 ? SIMD4(1, 0.2, 0.2, 1) : SIMD4(0.2, 0.2, 1, 1) }
            return SIMD4(1, 1, 1, 1)
        }
    }

    /// Where along row `y` (over `xs`) the source column `ue` lands.
    static func crossing(_ inv: Homography, _ y: Int, _ xs: Range<Int>, _ ue: Double) -> Double {
        var last: (Int, Double)?
        for x in xs {
            let u = inv.apply(Double(x) + 0.5, Double(y) + 0.5).0
            if let (x0, u0) = last, (u0 - ue) * (u - ue) <= 0 { return Double(x0) + 0.5 + (ue - u0) / (u - u0) }
            last = (x, u)
        }
        return .nan
    }

    /// An edge in a row profile (first pixel `x0`) within ±45 px of `xe`: its 10-90 % width in
    /// pixels, between the profile's own extremes there.
    static func edgeWidth(_ prof: [Float], _ x0: Int, _ xe: Double) -> Double {
        let n = prof.enumerated().map { (x0 + $0.offset, Double($0.element)) }.filter { abs(Double($0.0) - xe) <= 45 }
        let mn = n.map(\.1).min()!, mx = n.map(\.1).max()!
        func cross(_ level: Double) -> Double {
            let lv = mn + level * (mx - mn)
            for (a, b) in zip(n, n.dropFirst()) where (a.1 - lv) * (b.1 - lv) <= 0 && a.1 != b.1 { return Double(a.0) + (lv - a.1) / (b.1 - a.1) }
            return .nan
        }
        return abs(cross(0.9) - cross(0.1))
    }

    /// The reporter's Distort. Its long left side magnifies the source across x, so the black
    /// border should stay about as crisp as a direct (Bilinear) sample. One factor for the whole
    /// warp, taken at the centre where the source shrinks, blurred it into a wide ramp that only
    /// darkened to 0.34 and softened the outline to a 41 px alpha ramp.
    @Test(arguments: [Backend.cpu, .auto])
    func theWideSideOfADistortIsSharp(_ backend: Backend) {
        let card = Self.testCard(), r = PixelRect(x: 0, y: 0, width: 1000, height: 750)
        let h = Self.map(Self.wedge, 1000, 750), inv = h.inverse()!
        let bic = Self.warp(card, r, h, .bicubic, backend), bil = Self.warp(card, r, h, .bilinear, backend)
        for v0 in [80.0, 375, 680] {
            let (xd, yd) = h.apply(0, v0)
            let y = Int(yd.rounded(.down)), x0 = Int(xd.rounded(.down)), xs = (x0 - 10)..<(x0 + 400)
            let red = PD.row(bic, y, xs), alpha = PD.row(bic, y, xs, channel: 3)
            let xe = Self.crossing(inv, y, xs, 4)
            let wb = Self.edgeWidth(red, xs.lowerBound, xe), wl = Self.edgeWidth(PD.row(bil, y, xs), xs.lowerBound, xe)
            let outline = Self.crossing(inv, y, xs, 0)
            // The border's darkest value, over the pixels inside the outline: a transparent pixel's
            // colour reads 0 and says nothing.
            let darkest = red.indices.filter { (0..<45).contains(Double(xs.lowerBound + $0) - outline) && alpha[$0] > 0.5 }.map { red[$0] }.min() ?? 1
            let ramp = alpha.indices.filter { abs(Double(xs.lowerBound + $0) - outline) < 40 && alpha[$0] > 0.05 && alpha[$0] < 0.95 }.count
            let within = alpha[Int((outline + 3).rounded(.down)) - xs.lowerBound]
            #expect(wb <= 1.25 * wl, "v = \(v0): border 10-90 width \(wb) px, Bilinear \(wl)")
            #expect(darkest <= 0.05, "v = \(v0): the border only darkens to \(darkest)")
            #expect(ramp <= 3 && within >= 0.98, "v = \(v0): alpha ramp \(ramp) px, \(within) 3 px inside")
        }
    }

    /// A Distort that keeps its top edge's width and flattens keeps columns there, and still shows no
    /// moiré from 1 px patterns where it shrinks the source by more than half.
    @Test func aDistortKeepsColumnsWhereItDoesNotShrinkThemAndDoesNotAlias() {
        let r = PixelRect(x: 0, y: 0, width: 600, height: 450)
        let h = Self.map(Self.trapezoid, 600, 450), inv = h.inverse()!
        let bars = PD.paint(600, 450, .u8) { x, _ in SIMD4(Float((x / 2) % 2), 0, 0, 1) }
        let row = PD.row(Self.warp(bars, r, h), 3, 60..<540)
        let contrast = (0..<477).map { row[$0..<$0 + 4].max()! - row[$0..<$0 + 4].min()! }.reduce(0, +) / 477
        #expect(contrast > 0.8, "the columns near the top keep \(contrast) of their contrast")
        let patterns: [(Int, Int) -> Int] = [{ ($0 + $1) % 2 }, { x, _ in x % 2 }, { _, y in y % 2 }]
        for (i, pattern) in patterns.enumerated() {
            let src = PD.paint(600, 450, .u8) { x, y in SIMD4(Float(pattern(x, y)), 0, 0, 1) }
            func spread(_ interp: Interp) -> Double {
                let o = Self.warp(src, r, h, interp), b = o.contentBounds
                let px = o.readRegion(b)
                var sum = 0.0, count = 0
                for y in b.y0..<b.y1 {
                    for x in b.x0..<b.x1 {
                        let (u, v) = inv.apply(Double(x) + 0.5, Double(y) + 0.5)
                        guard v > 380, v < 440, u > 10, u < 590 else { continue }
                        let off = Double(px[(Int(y - b.y0) * b.width + Int(x - b.x0)) * 4]) - 0.5
                        sum += off * off
                        count += 1
                    }
                }
                #expect(count > 1000)
                return (sum / Double(count)).squareRoot()
            }
            let bicubic = spread(.bicubic), bilinear = spread(.bilinear)
            #expect(bicubic < 0.1 && bicubic < bilinear, "pattern \(i): \(bicubic) off grey, Bilinear \(bilinear)")
        }
    }

    /// Every drawn pixel of `o` is finite, its alpha within 0...1 and its colour within 2.5/255 of
    /// `col` (alpha last).
    static func expectFlat(_ o: Surface, _ col: [Float], _ what: @autoclosure () -> String, within: Float = 2.5 / 255) {
        let m = o.channels, px = o.readRegion(o.contentBounds)
        var worst: Float = 0, sound = true
        for i in stride(from: 0, to: px.count, by: m) {
            for c in 0..<m where !px[i + c].isFinite { sound = false }
            let a = px[i + m - 1]
            if !(0...1).contains(a) { sound = false }
            if a > 0 { for c in 0..<m - 1 { worst = max(worst, abs(px[i + c] - col[c])) } }
        }
        #expect(sound, "\(what()): a value that isn't finite or an alpha outside 0...1")
        #expect(worst < within, "\(what()): colour drifts by \(worst)")
    }

    struct Flat: Sendable { var mode: ColorMode, sample: SampleType, alpha: Bool }

    /// A Distort of a layer smaller than a tile, down to 1 px, anywhere in the document (far
    /// and negative offsets, ±1.5·10⁹), shrunk, magnified and mirrored, keeps flat colour flat in
    /// every channel count and depth.
    @Test(arguments: [Flat(mode: .rgb, sample: .u8, alpha: true), Flat(mode: .grayscale, sample: .f32, alpha: true),
                      Flat(mode: .cmyk, sample: .u16, alpha: false), Flat(mode: .lab, sample: .f32, alpha: true)])
    func flatColourStaysFlatOnTinyFarAndMirroredLayers(_ f: Flat) {
        let small: [(Int32, Int32)] = [(1, 1), (1, 2), (3, 1), (2, 2), (5, 7)], large: [(Int32, Int32)] = [(255, 3), (3, 257), (300, 40)]
        let offsets: [(Int32, Int32)] = [(0, 0), (-37, -101), (1_000_003, 7), (1_500_000_000, 1_500_000_000), (-1_500_000_000, -64)]
        let some = [offsets[3], offsets[4], offsets[1]]
        let fmt = PixelFormat(mode: f.mode, sample: f.sample, alpha: f.alpha), n = fmt.channels
        let col = (0..<n).map { fmt.alpha && $0 == n - 1 ? Float(1) : 0.2 + 0.15 * Float($0) }
        let opaque = Array(col.prefix(fmt.mode.colorChannels)) + [1]
        let rgb8 = f.sample == .u8 && f.mode == .rgb
        for (w, h) in small + (rgb8 ? large : []) {
            for (oi, (ox, oy)) in (rgb8 && max(w, h) < 200 ? offsets : some).enumerated() {
                let r = PixelRect(x0: ox, y0: oy, x1: ox + w, y1: oy + h)
                var s = Surface(format: fmt)
                s.fill(r, with: col)
                let fw = Double(w), fh = Double(h)
                for (i, scale) in [0.3, 4, rgb8 ? 200 / max(fw, fh) : 40].enumerated() {
                    let mirror = (oi + i) % 2 == 1
                    let q = Self.wedge(fw * scale, fh * scale).map { mirror ? SIMD2(50 - $0.0, $0.1 + 5) : SIMD2($0.0 + 5, $0.1 + 5) }
                    let map = Homography.rectToQuad([Double(ox), Double(oy), Double(ox) + fw, Double(oy) + fh], q)!
                    let o = Self.warp(s, r, map), what = "\(w) × \(h) at (\(ox), \(oy)), ×\(scale), mirrored \(mirror)"
                    if scale >= 4 { #expect(!o.contentBounds.isEmpty, "\(what): magnified flat layer drew nothing") }
                    Self.expectFlat(o, opaque, what)
                }
            }
        }
    }

    /// Perspective sampling must un-premultiply by the raw alpha just as the affine sampler does, or
    /// ringing above one brightens a soft-edged sprite (#6203).
    @Test(arguments: [ColorMode.grayscale, .rgb, .cmyk, .lab])
    func aSoftEdgedSpriteKeepsItsColour(_ mode: ColorMode) {
        let r = PixelRect(x: 0, y: 0, width: 32, height: 32)
        // Upstream's enlarging map, and one that reduces.
        for h in [Homography([2, 0, 0.25, 0, 2, 0.25, 0.001, 0, 1]), Homography([0.6, 0, 0.25, 0, 0.4, 0.25, 0.001, 0, 1])] {
            for sample in SampleType.allCases {
                let fmt = PixelFormat(mode: mode, sample: sample, alpha: true), n = fmt.channels
                var col = (0..<n - 1).map { 0.2 + 0.15 * Float($0) } + [1]
                if sample == .f32 && mode == .rgb { col = [3.5, -0.25, 12, 1] }
                var src = Surface(format: fmt)
                src.fill(r, with: Array(col.dropLast()) + [0.5])
                src.fill(PixelRect(x0: 1, y0: 1, x1: 31, y1: 31), with: col)
                let out = Self.warp(src, r, h)
                #expect(!out.contentBounds.isEmpty, "\(fmt)")
                let tolerance: Float = sample == .u8 ? 1.0 / 255 : sample == .u16 ? 1.0 / 65535 : 1e-5
                Self.expectFlat(out, src.pixel(x: 16, y: 16), "\(fmt) \(h.m)", within: tolerance.nextUp)
            }
        }
    }

    /// 32-bit colours past 0...1 and a translucent layer stay flat.
    @Test func hdrAndTranslucentColourStaysFlat() {
        let r = PixelRect(x: 0, y: 0, width: 400, height: 300)
        for (col, quads) in [([3.5, -0.25, 12, 1] as [Float], [Self.wedge, Self.trapezoid]), ([0.5, 0.5, 0.5, 0.4], [Self.q6, Self.trapezoid])] {
            var s = Surface(format: PixelFormat(mode: .rgb, sample: .f32, alpha: true))
            s.fill(r, with: col)
            for (i, q) in quads.enumerated() {
                let o = Self.warp(s, r, Self.map(q, 400, 300))
                Self.expectFlat(o, col, "\(col) \(i)", within: 1e-4)
                let px = o.readRegion(o.contentBounds), most = stride(from: 3, to: px.count, by: 4).map { px[$0] }.max() ?? 0
                #expect(most <= col[3] + 1e-5, "\(col) \(i): alpha \(most), past the layer's own")
            }
        }
    }

    /// A tile is skipped only when no source tile lies within a filter's reach, so a source
    /// whose transparent tiles are missing draws exactly what it draws with them written.
    @Test(arguments: 0..<3)
    func aSparseSourceMatchesADenseOne(_ i: Int) {
        let r = PixelRect(x: 0, y: 0, width: 800, height: 600), fmt = PixelFormat(mode: .rgb, sample: .f32, alpha: true)
        func blobs(_ s: inout Surface) {
            s.fill(PixelRect(x0: 300, y0: 220, x1: 500, y1: 370), with: [0.9, 0.3, 0.1, 1])
            s.fill(PixelRect(x0: 690, y0: 200, x1: 750, y1: 400), with: [0.1, 0.8, 0.4, 1])
            s.fill(PixelRect(x0: 780, y0: 590, x1: 800, y1: 600), with: [0.2, 0.2, 0.9, 1])
        }
        var sparse = Surface(format: fmt), dense = Surface(format: fmt)
        blobs(&sparse)
        dense.writeRegion(r, [Float](repeating: 0, count: r.area * 4))
        blobs(&dense)
        #expect(dense.tileCoords.count > sparse.tileCoords.count)
        let h = Self.map([Self.wedge, Self.q6, Self.trapezoid][i], 800, 600)
        let a = Self.warp(sparse, r, h), b = Self.warp(dense, r, h), u = a.contentBounds.union(b.contentBounds)
        #expect(!u.isEmpty && a.readRegion(u) == b.readRegion(u), "sparse and dense sources draw differently")
    }

    static let extremes: [Quad] = [
        [(0, 0), (200, 0), (100.01, 150), (99.99, 150)],
        [(0, 0), (200, 0), (1e6, 1e6), (0, 150)],
        [(0, 0), (200, 0), (0, 150), (200, 150)],
        [(0, 0), (600, 0), (120, 120), (0, 600)],
        [(0, 0), (600, 0), (310, 310), (0, 600)],
        [(0, 0), (2000, 0), (2000, 3), (0, 1)],
    ]

    /// Distorts at the edge of what a map can do (a corner pinched to 0.02 px, one thrown a million
    /// pixels away, a bow tie, quads past the horizon, a 2000 × 3 px sliver) stay finite and flat, in
    /// 8 and 16 bit near the layer only, and in 32 bit a clip keeps the pixels of a larger one
    /// (#2271, #4863).
    @Test(arguments: 0..<6)
    func extremeMapsStayFlatAndClipConsistently(_ i: Int) {
        let r = PixelRect(x: 0, y: 0, width: 200, height: 150), col: [Float] = [0.3, 0.6, 0.9, 1], q = Self.extremes[i]
        func source(_ sample: SampleType) -> Surface {
            var s = Surface(format: PixelFormat(mode: .rgb, sample: sample, alpha: true))
            s.fill(r, with: col)
            return s
        }
        let s = source(.f32), h = PD.map(200, 150, q)
        let whole = Self.warp(s, r, h, clip: PixelRect(x0: -60, y0: -50, x1: 2100, y1: 620))
        #expect(!whole.contentBounds.isEmpty, "nothing drawn")
        Self.expectFlat(whole, col, "\(q)")
        // Far out, where the quad with the corner a million pixels away reaches.
        let far = Self.warp(s, r, h, clip: PixelRect(x0: 1900, y0: 1800, x1: 2100, y1: 2000))
        #expect(q[2].0 < 1e6 || !far.contentBounds.isEmpty, "nothing drawn far out")
        Self.expectFlat(far, col, "far \(q)")
        for sample in [SampleType.u8, .u16] {
            let o = Self.warp(source(sample), r, h, clip: PixelRect(x0: -50, y0: -40, x1: 230, y1: 260))
            #expect(!o.contentBounds.isEmpty, "\(sample): nothing drawn")
            Self.expectFlat(o, col, "\(sample) \(q)")
        }
        for clip in [PixelRect(x0: -50, y0: -40, x1: 230, y1: 260), PixelRect(x0: 90, y0: 60, x1: 130, y1: 160), PixelRect(x0: 1500, y0: -3, x1: 2050, y1: 9)] {
            let part = Self.warp(s, r, h, clip: clip)
            #expect(whole.readRegion(clip) == part.readRegion(clip), "\(q) \(clip)")
        }
    }

    /// A reduced thin strip whose centre falls just past the source rect but whose pixel footprint
    /// still overlaps it must stay visible.
    @Test func aThinStripKeepsThePixelsItOverlaps() {
        let r = PixelRect(x: 0, y: 0, width: 3, height: 64), col: [Float] = [0.2, 0.6, 0.8, 1]
        var src = Surface(format: PixelFormat(mode: .rgb, sample: .u8, alpha: true))
        src.fill(r, with: col)
        let out = Self.warp(src, r, Homography([0.125, 0, 0, 0, 1, 0, 0, 0.00001, 1]))
        #expect(out.pixel(x: 0, y: 20)[3] > 0.2, "column 0 strip pixel dropped: \(out.pixel(x: 0, y: 20))")
        Self.expectFlat(out, col, "reduced 3 × 64 perspective strip")
    }

    /// A Bicubic warp by a degenerate map, or one that shrinks a single axis far below the 1/64 the
    /// prefilter stops at, returns finite pixels instead of trapping (32-bit, where a NaN would show).
    @Test func degenerateAndExtremeMapsReturnFinitePixels() {
        var s = Surface(format: PixelFormat(mode: .rgb, sample: .f32, alpha: true))
        s.fill(PixelRect(x: 0, y: 0, width: 40, height: 30), with: [0.3, 0.6, 0.9, 1])
        let flat: [[Double]] = [
            [Double](repeating: 0, count: 9), [Double](repeating: .nan, count: 9),
            [1e-300, 0, 0, 0, 1e-300, 0, 0, 0, 1], [1, 0, 0, 0, 1, 0, 0, 0, -1],
            [1, 0, 0, 0, 1e-9, 0, 0, 0, 1], [1e-9, 0, 0, 0, 1, 0, 0, 0, 1],
            [1, 0, 0, 0, 0.001, 0, 0, 0, 1], [0.001, 0, 0, 0, 1, 0, 0, 0, 1],
        ]
        let tilted: [[Double]] = [
            [1, 3, 0, 0, 0.01, 0, 0, 0, 1], [-0.25, 0, 0, 0, -0.5, 0, 0, 0, 1],
            [0.5, 0, 0, 0, 0.5, 0, 0.05, 0, 1], [0.5, 0, 0, 0, 0.5, 0, -0.05, -0.05, 1],
        ]
        // A strong perspective, the reporter's wedge, and wedges squeezed far below the 1/64 the
        // per-pixel filter stops at.
        let quads: [Quad] = [
            [(0, 0), (12, 10.5), (12, 19.5), (0, 30)], Self.wedge(40, 30),
            [(0, 0), (0.4, 10), (0.4, 10.3), (0, 30)], [(0, 0), (5000, 2000), (5000, 2000.01), (0, 30)],
        ]
        for h in (flat + tilted).map({ Homography($0) }) + quads.map({ PD.map(40, 30, $0) }) {
            for clip in [nil, PixelRect(x0: -50, y0: -50, x1: 50, y1: 50)] {
                let o = Self.warp(s, s.contentBounds, h, clip: clip)
                let finite = o.readRegion(o.contentBounds).allSatisfy { $0.isFinite }
                #expect(finite, "\(h.m)")
            }
        }
    }

    /// Next to the horizon a pixel's extent, estimated at its centre, reaches the source though the
    /// pixel doesn't. Whether it is drawn must not depend on the tile it is drawn in.
    @Test func everyPixelNearTheHorizonIsTheSameInAClipOfItsOwn() {
        let r = PixelRect(x: 0, y: 0, width: 1400, height: 64)
        var s = Surface(format: PixelFormat(mode: .rgb, sample: .u8, alpha: true))
        s.fill(r, with: [0.2, 0.6, 0.8, 1])
        let h = Homography([0.01, 0.05, 0, 0, 1, 0, 0.001, 0, 1])
        let full = Self.warp(s, r, h)
        #expect(!full.contentBounds.isEmpty)
        for y in Array(0..<8) + Array(stride(from: 8, to: 64, by: 8)) {
            for x in 0..<10 {
                let one = Self.warp(s, r, h, clip: PixelRect(x: x, y: y, width: 1, height: 1))
                #expect(one.pixel(x: Int32(x), y: Int32(y)) == full.pixel(x: Int32(x), y: Int32(y)), "(\(x), \(y))")
            }
        }
    }

    /// The dense warp draws a reducing Distort as the surface warp does, says that Metal can't, and
    /// leaves it to the CPU by default.
    @Test func theDenseWarpDrawsWhatTheSurfaceWarpDraws() throws {
        let rect = PixelRect(x0: -20, y0: 7, x1: 180, y1: 157), fmt = PixelFormat(mode: .rgb, sample: .f32, alpha: true)
        let img = TestImage.make(rect, channels: 4, alpha: true, seed: 5, eightBit: false), s = RS.surface(img, fmt)
        for (i, q) in [Self.wedge, Self.q6, Self.trapezoid].enumerated() {
            let h = Homography.rectToQuad([-20, 7, 180, 157], q(200, 150).map { SIMD2($0.0, $0.1) })!
            let a = Self.warp(s, rect, h), b = try Transform.warp(img, h: h, interp: .bicubic, on: .cpu)
            #expect(!a.contentBounds.isEmpty && a.readRegion(b.rect) == b.data, "map \(i)")
            if AlgoGPU.isAvailable { #expect(throws: FilterError.self) { try Transform.warp(img, h: h, interp: .bicubic, on: .gpu) } }
            let auto = try Transform.warp(img, h: h, interp: .bicubic, on: .auto)
            #expect(auto.rect == b.rect && RS.maxDiff(auto.data, b.data) <= 1.0 / 255, "map \(i): \(RS.maxDiff(auto.data, b.data))")
        }
    }

    /// A perspective map that reduces nowhere is drawn by the direct sampler, on Metal too.
    @Test func anEnlargingDistortKeepsTheDirectSampler() throws {
        let rect = PixelRect(x: 0, y: 0, width: 64, height: 48)
        let img = TestImage.make(rect, channels: 4, alpha: true, seed: 9, eightBit: false)
        let h = PD.map(64, 48, [(0, 0), (150, 4), (170, 130), (-9, 120)])
        let s = TransformKit.setup(srcRect: rect, h: h, clip: nil)!
        let direct = TransformKit.warpCPU(img, s, interp: .bicubic)
        let cpu = try Transform.warp(img, h: h, interp: .bicubic, on: .cpu)
        #expect(cpu == direct)
        if AlgoGPU.isAvailable {
            let gpu = try Transform.warp(img, h: h, interp: .bicubic, on: .gpu)
            #expect(Parity.maxError(direct, gpu, alpha: true) <= 1.0 / 255)
        }
    }

    /// The bound that hands an enlarging map to the direct sampler holds only where no point that
    /// samples, up to 1 px off the source, is reduced, and does hold for an ordinary enlargement.
    @Test func theBoundOnAnEnlargingMapIsSafe() {
        let r = PixelRect(x: 0, y: 0, width: 2000, height: 1500)
        var held = 0
        for scale in [0.6, 0.9, 0.99, 1, 1.01, 1.1, 1.5, 4] {
            for q in [Self.wedge, Self.q6, Self.trapezoid, { w, h in [(0, 0), (1.1 * w, 0.02 * h), (1.15 * w, 1.2 * h), (-0.05 * w, 1.1 * h)] }] {
                let h = PD.map(2000, 1500, q(2000 * scale, 1500 * scale))
                guard let map = TransformKit.PerPixel(srcRect: r, h: h, clip: nil), map.enlarges() else { continue }
                held += 1
                for v in stride(from: -1.0, through: 1501, by: 1502.0 / 30) {
                    for u in stride(from: -1.0, through: 2001, by: 2002.0 / 40) {
                        let least = TransformKit.stretches(h.jacobian(u, v)).least
                        #expect(least >= 1 - 1e-9, "×\(scale) at (\(u), \(v)): \(least)")
                    }
                }
            }
        }
        #expect(held >= 3)
    }
}
