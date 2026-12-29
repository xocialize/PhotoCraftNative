// Port of the tests in photocraft-algo (crates/algo/tests/it/warp_clipped.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// `Transform.warpSurfaceClipped` leaves inside its clip exactly what `Transform.warpSurface` does:
// an app draws the part of a Free Transform in view with it and commits the whole. Perspective
// Crop's own warp reduces by one factor.

import Foundation
import Testing
import PCFoundation
import PCDocument
@testable import PCAlgo

@Suite struct ResampleTransformClippedTests {
    static func format(_ sample: SampleType) -> PixelFormat { PixelFormat(mode: .rgb, sample: sample, alpha: true) }

    /// 400×300 px of fine detail, different along each axis.
    static func pattern(_ w: Int = 400, _ h: Int = 300) -> Surface {
        var s = Surface(format: .rgba8)
        var px: [Float] = []
        px.reserveCapacity(Int(w * h) * 4)
        for y in 0..<h { for x in 0..<w { px += [Float((x * 7 + y * 3) % 23) / 22, Float((x / 3) & 1), Float((y / 2) & 1), 1] } }
        s.writeRegion(PixelRect(x: 0, y: 0, width: w, height: h), px)
        return s
    }

    @Test(arguments: [Backend.cpu, .auto])
    func clippedWarpMatchesTheWholeOneAtEveryDepth(_ backend: Backend) {
        for sample in [SampleType.u8, .u16, .f32] {
            var source = Surface(format: Self.format(sample))
            source.fill(PixelRect(x0: 8, y0: 12, x1: 40, y1: 44), with: [0.8, 0.2, 0.4, 0.7])
            source.fill(PixelRect(x0: 20, y0: 24, x1: 32, y1: 36), with: [0.1, 0.7, 0.3, 0.4])
            let clip = PixelRect(x0: 10, y0: 10, x1: 52, y1: 52), r = source.contentBounds
            for interp in [Interp.nearest, .bilinear, .bicubic] {
                for h in [Homography([1.2, -0.3, 7, 0.3, 1.2, -5, 0, 0, 1]), Homography([0.125, 0, 24, 0, 0.125, 30, 0, 0, 1])] {
                    let full = Transform.warpSurface(source, srcRect: r, h: h, interp: interp, on: backend)
                    let part = Transform.warpSurfaceClipped(source, srcRect: r, h: h, interp: interp, clip: clip, on: backend)
                    #expect(full.readRegion(clip) == part.readRegion(clip), "\(sample) \(interp) \(h)")
                    #expect(clip.contains(part.contentBounds))
                }
            }
        }
    }

    /// The maps Free Transform and Distort make: a turned reduction (the editor's own case), one axis
    /// alone, a slanted squash, a flip and a perspective that reduces. Every part of the result is
    /// the same alone.
    @Test(arguments: [Backend.cpu, .auto])
    func aPartOfATransformIsThatPartOfTheWhole(_ backend: Backend) throws {
        let s = Self.pattern(), r = s.contentBounds
        let (c, d) = (0.8 * cos(Double.pi / 6), 0.8 * sin(Double.pi / 6))
        let maps = [
            Homography([c, -d, 90, d, c, -20, 0, 0, 1]),
            Homography([0.4, 0, 10, 0, 1, 5, 0, 0, 1]),
            Homography([1, 0, 0, 0, 0.3, 40, 0, 0, 1]),
            Homography([0.5, 0.45, 0, 0.1, 0.2, 60, 0, 0, 1]),
            Homography([-0.7, 0, 300, 0, 0.7, 0, 0, 0, 1]),
            try #require(Homography.rectToQuad([0, 0, 400, 300], [SIMD2(20, 20), SIMD2(352, 240), SIMD2(360, 260), SIMD2(24, 280)])),
        ]
        for h in maps {
            let full = Transform.warpSurface(s, srcRect: r, h: h, on: backend)
            #expect(!full.contentBounds.isEmpty)
            for clip in [PixelRect(x0: 0, y0: 0, x1: 400, y1: 300), PixelRect(x0: 60, y0: 40, x1: 130, y1: 200), PixelRect(x0: 255, y0: 1, x1: 258, y1: 299)] {
                let part = Transform.warpSurfaceClipped(s, srcRect: r, h: h, clip: clip, on: backend)
                #expect(full.readRegion(clip) == part.readRegion(clip), "\(h) \(clip)")
                #expect(part.contentBounds.isEmpty || clip.contains(part.contentBounds))
            }
        }
    }

    /// Perspective Crop keeps its one factor, so it isn't the transform where an axis alone shrinks.
    @Test func perspectiveCropReducesByOneFactor() {
        let s = Self.pattern(), r = s.contentBounds
        let h = Homography([0.2, 0, 0, 0, 1, 0, 0, 0, 1]), clip = PixelRect(x0: 0, y0: 0, x1: 80, y1: 300)
        let crop = Transform.warpSurfaceClippedForCrop(s, srcRect: r, h: h, clip: clip, on: .cpu)
        #expect(crop.readRegion(clip) == TransformKit.warpSurface(s, srcRect: r, h: h, interp: .bicubic, clip: clip, mode: .crop, backend: .cpu).readRegion(clip))
        #expect(crop.readRegion(clip) != Transform.warpSurfaceClipped(s, srcRect: r, h: h, clip: clip, on: .cpu).readRegion(clip))
    }

    @Test func aHugeEnlargementAllocatesOnlyTheClip() {
        var source = Surface(format: .rgba8)
        source.fill(PixelRect(x0: 8, y0: 8, x1: 12, y1: 12), with: [0.2, 0.7, 0.4, 1])
        let clip = PixelRect(x0: 0, y0: 0, x1: 64, y1: 64), r = source.contentBounds
        let h = Homography([10_000, 0, -99_968, 0, 10_000, -99_968, 0, 0, 1])
        let out = Transform.warpSurfaceClipped(source, srcRect: r, h: h, clip: clip)
        #expect(clip.contains(out.contentBounds))
        #expect(out.readRegion(PixelRect(x: 32, y: 32, width: 1, height: 1)) == source.readRegion(PixelRect(x: 10, y: 10, width: 1, height: 1)))
        #expect(Transform.warpSurfaceClipped(source, srcRect: r, h: h, clip: .empty).contentBounds.isEmpty)
    }

    /// A strongly skewed inverse maps a small visible tile past the Int32 range, and a layer far from
    /// the origin has corners whose sum is past it.
    @Test func extremeFiniteMapsStayInTheClip() {
        var near = Surface(format: .rgba8)
        near.fill(PixelRect(x0: 0, y0: 0, x1: 8, y1: 8), with: [1, 0, 0, 1])
        let clip = PixelRect(x0: 0, y0: 0, x1: 32, y1: 32)
        let skewed = Transform.warpSurfaceClipped(near, srcRect: near.contentBounds, h: Homography([1, 1e12, 0, 0, 1, 0, 0, 0, 1]), interp: .nearest, clip: clip)
        #expect(skewed.contentBounds.isEmpty || clip.contains(skewed.contentBounds))

        // The far one crashed on the GPU, which took one image spanning the layer and the result.
        for o: Int32 in [100_000, 1_500_000_000] {
            var far = Surface(format: .rgba8)
            far.fill(PixelRect(x0: o, y0: o, x1: o + 4, y1: o + 4), with: [0.2, 0.7, 0.4, 1])
            let h = Homography([1, 0, -Double(o), 0, 1, -Double(o), 0, 0, 1])
            let at = PixelRect(x: 2, y: 2, width: 1, height: 1), color = far.readRegion(PixelRect(x0: o + 2, y0: o + 2, x1: o + 3, y1: o + 3))
            for interp in [Interp.nearest, .bicubic] {
                let part = Transform.warpSurfaceClipped(far, srcRect: far.contentBounds, h: h, interp: interp, clip: PixelRect(x0: 0, y0: 0, x1: 8, y1: 8))
                #expect(part.readRegion(at) == color, "\(o) \(interp)")
                #expect(Transform.warpSurface(far, srcRect: far.contentBounds, h: h, interp: interp).readRegion(at) == color, "\(o) \(interp)")
            }
        }
    }
}
