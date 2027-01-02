// Port of photocraft-algo (crates/algo/src/high_pass_small_radius_tests.rs, unsharp_mask_small_radius_tests.rs, high_pass_lab16_neutral_tests.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// #30321, #32356: High Pass and Unsharp Mask at small radii against the values photocraft measured in Photoshop in 8 bits;
// #32355: how Unsharp Mask's Threshold works there. The blur here is a model fitted to our own measurements of Photoshop
// 28.0.0 and 28.1.0, which agree (`BlurCore.smallRadiusKernel`, AB-R-1239, AB-R-1473). Up to radius 1 its edges agree with photocraft's; from 1.5 on
// that Photoshop blurs a little wider than the one photocraft measured, so the bounds on its values are wider there.

import Foundation
import Testing
@testable import PCAlgo
import PCFoundation

@Suite struct SmallRadiusTests {
    static let area = PixelRect(x: 0, y: 0, width: 60, height: 60)

    static func picture(turned: Bool = false, _ level: (Int32, Int32) -> Int) -> Surface {
        var s = Surface(format: PixelFormat(mode: .rgb, sample: .u8, alpha: false))
        var data: [Float] = []
        for y in area.y0..<area.y1 { for x in area.x0..<area.x1 { let v = Float(turned ? level(y, x) : level(x, y)) / 255; data += [v, v, v] } }
        s.writeRegion(area, data)
        return s
    }

    /// The levels of `s` after `f` from `x` on along row 30 (down column 30 when `turned`).
    static func row<F: Filter>(_ s: Surface, _ f: F, turned: Bool = false, from x: Int32, _ count: Int32, tile: Int = 16) throws -> [Int] {
        var out = s
        try FilterEngine.apply(f, to: &out, area: area, bounds: area, extent: area, on: .cpu, tile: tile)
        return (x..<x + count).map { i in
            let p = turned ? PixelRect(x: 30, y: Int(i), width: 1, height: 1) : PixelRect(x: Int(i), y: 30, width: 1, height: 1)
            return Int((out.readRegion(p)[1] * 255).rounded())
        }
    }

    static func edge(_ lo: Int, _ hi: Int, turned: Bool = false) -> Surface { picture(turned: turned) { x, _ in x < 30 ? lo : hi } }

    @Test func highPassOfAnEdgeAndADotIsAsMeasured() throws {
        let table: [(Float, [Int], [Int])] = [
            (0.1, [128, 128, 128, 128], [128, 128, 128, 128, 128]),
            (0.2, [128, 123, 133, 128], [128, 121, 155, 121, 128]),
            (0.3, [128, 107, 149, 128], [128, 108, 224, 108, 128]),
            (0.5, [128, 96, 160, 128], [128, 103, 255, 103, 128]),
            (0.7, [124, 89, 167, 132], [126, 106, 255, 106, 126]),
            (1.0, [116, 81, 175, 140], [123, 110, 255, 110, 123]),
            (1.5, [105, 74, 182, 151], [122, 116, 255, 116, 122]),
            (2.0, [95, 70, 186, 161], [123, 120, 255, 120, 123]),
            (2.5, [89, 66, 190, 167], [124, 123, 255, 123, 124]),
            (2.55, [89, 66, 190, 167], [124, 123, 255, 123, 124]),
        ]
        for (radius, edge, dot) in table {
            for turned in [false, true] {
                let gotEdge = try Self.row(Self.edge(50, 200, turned: turned), HighPass(radius: radius), turned: turned, from: 28, 4)
                let gotDot = try Self.row(Self.picture(turned: turned) { x, y in x == 30 && y == 30 ? 200 : 0 }, HighPass(radius: radius), turned: turned, from: 28, 5)
                func off(_ a: [Int], _ b: [Int]) -> Int { zip(a, b).map { abs($0 - $1) }.max() ?? 0 }
                // photocraft's own bound is 1. Photoshop 28.1.0 itself is up to 3 off its dots, and from 1.5 on 2 to 4 off its edges.
                #expect(off(gotEdge, edge) <= (radius <= 1 ? 1 : radius < 2 ? 2 : radius < 2.5 ? 3 : 4) && off(gotDot, dot) <= 3,
                        "radius \(radius), down \(turned): \(gotEdge) and \(gotDot), not \(edge) and \(dot)")
            }
        }
    }

    @Test func aLargerHighPassRadiusNeverGivesAWeakerEdge() throws {
        var before = try Self.row(Self.edge(50, 200), HighPass(radius: 0.1), from: 28, 4)
        for tenth in 2..<60 {
            let now = try Self.row(Self.edge(50, 200), HighPass(radius: Float(tenth) / 10), from: 28, 4)
            for i in 0..<4 { #expect(i < 2 ? now[i] <= before[i] + 1 : now[i] + 1 >= before[i], "\(tenth): \(before), then \(now)") }
            before = zip(0..., zip(now, before)).map { $0 < 2 ? min($1.0, $1.1) : max($1.0, $1.1) }
        }
    }

    @Test func unsharpMaskOfAnEdgeIsAsMeasured() throws {
        let table: [(Float, Float, Int32, [Int], Int)] = [
            (100, 0.5, 29, [36, 219], 2), (200, 1, 27, [62, 44, 0, 255, 212, 194], 2),
            // Five times the blur's own difference.
            (500, 1, 27, [59, 14, 0, 255, 242, 197], 3),
        ]
        for (amount, radius, from, want, bound) in table {
            for turned in [false, true] {
                let got = try Self.row(Self.edge(64, 192, turned: turned), UnsharpMask(amount: amount, radius: radius, threshold: 0), turned: turned, from: from, Int32(want.count))
                #expect(zip(got, want).allSatisfy { abs($0 - $1) <= bound }, "\(amount) %, \(radius) px, down \(turned): \(got), not \(want)")
            }
        }
        // Radius 0.1 changes nothing.
        #expect(try Self.row(Self.edge(64, 192), UnsharpMask(amount: 100, radius: 0.1, threshold: 0), from: 0, 60) == Array(repeating: 64, count: 30) + Array(repeating: 192, count: 30))
    }

    /// The threshold comes off the boost: an edge just past it is sharpened a little.
    @Test func unsharpMaskTakesTheThresholdOffTheBoost() throws {
        let cases: [(Float, Float, Float, Int32, [Int])] = [
            (100, 2, 10, 26, [64, 61, 46, 24, 231, 210, 195, 192]), (100, 2, 20, 28, [56, 34, 221, 200]), (200, 2, 10, 27, [48, 18, 0, 255]), (50, 2, 10, 28, [60, 49, 206]),
        ]
        for (amount, radius, threshold, from, want) in cases {
            let got = try Self.row(Self.edge(64, 192), UnsharpMask(amount: amount, radius: radius, threshold: threshold), from: from, Int32(want.count))
            // Photoshop 28.1.0 itself is 3 off these values, 4 at 200 %; the model is within 1 of it.
            #expect(zip(got, want).allSatisfy { abs($0 - $1) <= (amount > 100 ? 5 : 3) }, "\(amount) %, \(radius) px, threshold \(threshold): \(got), not \(want)")
        }
        // A step of ten levels is sharpened at threshold 3 and left alone from 4 on.
        func step(_ t: Float) throws -> [Int] { try Self.row(Self.edge(120, 130), UnsharpMask(amount: 100, radius: 2, threshold: t), from: 29, 2) }
        #expect(try step(3) != [120, 130])
        #expect(try step(4) == [120, 130] && step(50) == [120, 130])
    }

    /// The blur's spread (variance) beyond radius²: nothing at 0.1, about 0.2 from 0.3 to 1.5, 0.4 to 0.55 from 2 to 2.5,
    /// and nothing again from 3 on, but for the tails the sampled Gaussian cuts off.
    @Test func theBlurIsWiderThanItsRadius() {
        func beyond(_ radius: Float) -> Float { let s = BlurCore.smallRadiusSigma(radius); return s * s - radius * radius }
        #expect(BlurCore.smallRadiusSigma(0.1) == 0)
        for radius: Float in [0.3, 0.5, 0.8, 1, 1.25, 1.5] { #expect(abs(beyond(radius) - 0.2) < 0.06, "\(radius): \(beyond(radius))") }
        for radius: Float in [2, 2.25, 2.5] { #expect((0.38...0.57).contains(beyond(radius)), "\(radius): \(beyond(radius))") }
        #expect(beyond(3) < 0 && beyond(3) > -0.4)
    }

    /// Level 128 in 8 bits, 127 of ink in CMYK, which counts from white down; a half in 16 bits (AB-R-1473).
    @Test func highPassOfAFlatPictureIsPhotoshopsMiddleGrey() throws {
        let r = PixelRect(x: 0, y: 0, width: 160, height: 8)
        for on in [Backend.cpu, .gpu] {
            for (mode, sample, want): (ColorMode, SampleType, Float) in [(.rgb, .u8, 128), (.grayscale, .u8, 128), (.lab, .u8, 128), (.cmyk, .u8, 127), (.rgb, .u16, 127.5), (.cmyk, .u16, 127.5)] {
                for radius: Float in [0.5, 3, 64] {
                    var s = Surface(format: PixelFormat(mode: mode, sample: sample, alpha: false))
                    s.writeRegion(r, [Float](repeating: 77.0 / 255, count: r.area * mode.colorChannels))
                    try FilterEngine.apply(HighPass(radius: radius), to: &s, area: r, bounds: r, extent: r, on: on)
                    #expect(s.readRegion(r).allSatisfy { abs($0 * 255 - want) < 0.01 }, "\(mode) \(sample) \(radius) \(on): \(s.readRegion(r)[0] * 255)")
                }
            }
        }
    }

    @Test func fromRadiusThreeUnsharpMaskUsesTheSampledGaussian() throws {
        for (amount, radius): (Float, Float) in [(200, 3), (100, 4), (500, 5)] {
            let got = try Self.row(Self.edge(64, 192), UnsharpMask(amount: amount, radius: radius, threshold: 0), from: 0, 60)
            let k = BlurCore.gaussianKernel(radius), r = Int32(k.count / 2)
            let want = (Int32(0)..<60).map { x -> Int in
                let blur = k.enumerated().reduce(Float(0)) { $0 + $1.element * (x + Int32($1.offset) - r < 30 ? 64 : 192) }
                let o: Float = x < 30 ? 64 : 192
                return Int(min(max(o + amount / 100 * (o - blur), 0), 255).rounded())
            }
            #expect(zip(got, want).allSatisfy { abs($0 - $1) <= 1 }, "\(amount) %, \(radius) px: \(got), \(want)")
        }
    }

    @Test func theKernelIsWholeSymmetricAndMeetsTheGaussian() {
        for r in stride(from: Float(0.05), through: 4, by: 0.05) {
            let k = BlurCore.smallRadiusKernel(r)
            #expect(k.count % 2 == 1 && abs(k.reduce(0, +) - 1) < 1e-5 && k.allSatisfy { $0 >= 0 }, "\(r)")
            #expect(k == Array(k.reversed()), "\(r)")
            #expect(HighPass(radius: r).halo(bounds: Self.area) == UnsharpMask(amount: 1, radius: r, threshold: 0).halo(bounds: Self.area))
            if case .radius(let h) = HighPass(radius: r).halo(bounds: Self.area) { #expect(Int(h) >= k.count / 2, "\(r)") }
        }
        #expect(BlurCore.smallRadiusKernel(0.1) == [1])
        #expect(BlurCore.smallRadiusKernel(3) == BlurCore.gaussianKernel(3) && BlurCore.smallRadiusKernel(40) == BlurCore.gaussianKernel(40))
        // The model reaches a pixel further, where next to nothing is left.
        let near = BlurCore.smallRadiusKernel(2.999), g = [0] + BlurCore.gaussianKernel(2.999) + [0]
        #expect(near.count == g.count && zip(near, g).allSatisfy { abs($0 - $1) < 6e-4 })
    }

    @Test func tilesMatchTheWholePicture() throws {
        for radius: Float in [0.1, 0.25, 0.5, 0.71, 1.01, 1.51, 1.99, 2, 2.01, 2.5, 3] {
            let f = UnsharpMask(amount: 200, radius: radius, threshold: 0)
            #expect(try Self.row(Self.edge(64, 192), f, from: 0, 60) == Self.row(Self.edge(64, 192), f, from: 0, 60, tile: 2048), "\(radius)")
        }
    }

    /// Sharpen, Sharpen More, Sharpen Edges and Smart Sharpen keep the sampled Gaussian and, where they have one, a
    /// threshold that switches a pixel on or off.
    @Test func theOtherSharpenersKeepTheirBlur() throws {
        for (preset, amount, radius, threshold): (SharpenPreset.Strength, Float, Float, Float) in [(.sharpen, 60, 0.5, 0), (.sharpenMore, 150, 0.6, 0), (.sharpenEdges, 100, 0.8, 6)] {
            let got = try Self.row(Self.edge(64, 192), SharpenPreset(preset), from: 20, 20)
            let k = BlurCore.gaussianKernel(radius), r = Int32(k.count / 2)
            let want = (Int32(20)..<40).map { x -> Int in
                let blur = k.enumerated().reduce(Float(0)) { $0 + $1.element * (x + Int32($1.offset) - r < 30 ? 64 : 192) }
                let o: Float = x < 30 ? 64 : 192, d = o - blur
                return Int(min(max(abs(d) >= threshold ? o + amount / 100 * d : o, 0), 255).rounded())
            }
            #expect(got == want, "\(preset)")
        }
    }

    /// #30324: no colour in a and b is 128/255. High Pass of a flat 16-bit Lab picture is neutral grey at every radius, on
    /// both sides of the switch to boxes, and a and b are still filtered.
    @Test func highPassOfLab16StaysNeutral() throws {
        let neutral: Float = 128.0 / 255, step: Float = 2.0 / 65535, r = PixelRect(x: 0, y: 0, width: 160, height: 8)
        func run(_ radius: Float, _ on: Backend, _ fill: (Int) -> [Float]) throws -> [Float] {
            var s = Surface(format: PixelFormat(mode: .lab, sample: .u16, alpha: false))
            s.writeRegion(r, (0..<r.area).flatMap { fill($0 % r.width) })
            try FilterEngine.apply(HighPass(radius: radius), to: &s, area: r, bounds: r, extent: r, on: on)
            return s.readRegion(r)
        }
        for on in [Backend.cpu, .gpu] {
            // The reference reads three radii around the picture, slow in a debug build.
            for radius: Float in on == .cpu ? [0.5, 3, 63, 64] : [0.5, 3, 63, 64, 1000] {
                let out = try run(radius, on) { _ in [0, neutral, neutral] }
                #expect(zip(0..., out).allSatisfy { abs($1 - ($0 % 3 == 0 ? 0.5 : neutral)) < step }, "\(radius) \(on)")
            }
            let edge = try run(3, on) { $0 < 80 ? [0.5, neutral, neutral] : [0.5, 166.0 / 255, 175.0 / 255] }
            #expect(abs(edge[80 * 3 + 1] - neutral) > 0.02)
        }
    }

    /// A reduced view of the filter against the filter's result reduced: a smooth picture, so both can hold it. Near the
    /// picture's edge the two repeat different pixels, the reduced one a mean of the last few.
    @Test func reducedFiltersMatchTheReducedResult() throws {
        let big = PixelRect(x: 0, y: 0, width: 144, height: 144), ctx = FilterContext(bounds: big, mode: .rgb, alpha: true, sample: .f32)
        func image(_ r: PixelRect) -> FloatImage {
            var im = FloatImage(rect: r, channels: 4)
            for y in r.y0..<r.y1 { for x in r.x0..<r.x1 {
                let v = 0.5 + 0.2 * sinf(Float(x) / 9) * cosf(Float(y) / 11), i = im.index(x: x, y: y)
                im.data[i] = v; im.data[i + 1] = 1 - v; im.data[i + 2] = v * v; im.data[i + 3] = 1
            } }
            return im
        }
        func reduced(_ im: FloatImage, _ n: Int32) -> FloatImage {
            var out = FloatImage(rect: PixelRect(x: 0, y: 0, width: im.rect.width / Int(n), height: im.rect.height / Int(n)), channels: 4)
            for y in out.rect.y0..<out.rect.y1 { for x in out.rect.x0..<out.rect.x1 { for c in 0..<4 {
                var sum: Float = 0
                for j in 0..<n { for i in 0..<n { sum += im.get(x * n + i, y * n + j, c) } }
                out.data[out.index(x: x, y: y) + c] = sum / Float(n * n)
            } } }
            return out
        }
        let src = image(big)
        func check<F: Filter>(_ f: F, _ base: ReducedFilter.Base) {
            let full = FilterEngine.applyRepeatingEdges(f, to: src, output: big, context: ctx)
            for n: Int32 in [2, 4] {
                let want = reduced(full, n), small = reduced(src, n)
                let got = FilterEngine.applyRepeatingEdges(ReducedFilter(base, scale: 1 / Float(n)), to: small, output: small.rect, context: ctx)
                guard case .radius(let reach) = ReducedFilter(base, scale: 1 / Float(n)).halo(bounds: small.rect) else { continue }
                let middle = small.rect.inset(by: reach)
                #expect(!middle.isEmpty)
                var inside: Float = 0, edge: Float = 0
                for y in small.rect.y0..<small.rect.y1 { for x in small.rect.x0..<small.rect.x1 { for c in 0..<4 {
                    let d = abs(got.get(x, y, c) - want.get(x, y, c)) * 255
                    if middle.contains(x: x, y: y) { inside = max(inside, d) } else { edge = max(edge, d) }
                } } }
                // Surface Blur's window is a whole number of reduced pixels wide.
                #expect(inside <= (f is SurfaceBlur ? 5 : 1) && edge <= 6, "\(f.label) 1/\(n): \(inside) levels, \(edge) at the edge")
            }
        }
        for r: Float in [0.5, 1, 4, 10] {
            check(UnsharpMask(amount: 150, radius: r, threshold: 0), .unsharpMask(UnsharpMask(amount: 150, radius: r, threshold: 0)))
            check(HighPass(radius: r), .highPass(HighPass(radius: r)))
        }
        check(SurfaceBlur(radius: 8, threshold: 60), .surfaceBlur(SurfaceBlur(radius: 8, threshold: 60)))
    }
}
