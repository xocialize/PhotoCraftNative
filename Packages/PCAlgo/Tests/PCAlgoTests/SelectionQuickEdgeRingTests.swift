// Port of photocraft-algo (crates/algo/src/segment/quick_edge_ring_tests.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// #12920: a Quick Selection worked at half resolution (documents above 512 × 512 pixels) ends at a
// hard-edged shape's edge. Its soft rim lies inside the shape (191 on the edge pixels, 143 at the
// corners) and no pixel outside the shape is selected, as measured in the reference application.

import Foundation
import Testing
@testable import PCAlgo
import PCFoundation

@Suite struct SelectionQuickEdgeRingTests {
    static let red = SIMD3<Float>(220, 30, 30) / 255, blue = SIMD3<Float>(30, 30, 220) / 255

    /// The issue's 800 × 600 test document as one composite: white, red rectangles 100,100–300,250
    /// ("red 1") and 500,100–600,200 ("red 2"), a grey ramp of ten 40 px blocks (100, 105, …, 145)
    /// over 100,350–500,450 and a blue square 600,350–700,450.
    static func document() -> SegmentRGBImage {
        SegmentRGBImage(w: 800, h: 600) { x, y in
            func inside(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> Bool { x >= x0 && x < x1 && y >= y0 && y < y1 }
            if inside(100, 100, 300, 250) || inside(500, 100, 600, 200) { return red }
            if inside(100, 350, 500, 450) { return SIMD3(repeating: Float(100 + 5 * ((x - 100) / 40)) / 255) }
            return inside(600, 350, 700, 450) ? blue : SIMD3(1, 1, 1)
        }
    }

    /// What the issue reports for a selection: the bounds of its selected pixels, how many are
    /// fully selected, and the 8-bit value of each partly selected one with its count.
    struct Summary: Equatable {
        var bounds: PixelRect
        var full: Int
        var partial: [UInt8: Int]
    }

    /// A click with the default 30 px brush at `(x, y)`.
    static func click(_ x: Float, _ y: Float, _ tuning: QuickSelection.Tuning = .init()) -> Summary {
        let img = document()
        let r = QuickSelection.quickSelect(ImageSegmentSampler(img), canvas: PixelRect(x: 0, y: 0, width: img.w, height: img.h), points: [SIMD2(x, y)],
                                           size: 30, tuning: tuning)!
        var s = Summary(bounds: .empty, full: 0, partial: [:])
        for y in 0..<r.bbox.height {
            for x in 0..<r.bbox.width {
                let v = r.mask[y * r.bbox.width + x]
                if v == 0 { continue }
                s.bounds = s.bounds.union(PixelRect(x: Int(r.bbox.x0) + x, y: Int(r.bbox.y0) + y, width: 1, height: 1))
                if v == 255 { s.full += 1 } else { s.partial[v, default: 0] += 1 }
            }
        }
        return s
    }

    @Test func aClickOnRed1EndsAtItsEdgeWithTheRimInside() {
        // 198 × 148 full pixels, the 1 px rim of 2 × (198 + 148) at 191 and the 4 corners at 143.
        #expect(Self.click(200, 175) == Summary(bounds: PixelRect(x0: 100, y0: 100, x1: 300, y1: 250), full: 29304, partial: [143: 4, 191: 692]))
    }

    @Test func aClickOnRed2EndsAtItsEdgeWithTheRimInside() {
        #expect(Self.click(550, 150) == Summary(bounds: PixelRect(x0: 500, y0: 100, x1: 600, y1: 200), full: 9604, partial: [143: 4, 191: 392]))
    }

    @Test func aClickOnTheRampTakesItWholeWithTheRimInside() {
        #expect(Self.click(120, 400) == Summary(bounds: PixelRect(x0: 100, y0: 350, x1: 500, y1: 450), full: 39004, partial: [143: 4, 191: 992]))
    }

    /// 4 × 3 working pixels with the middle two of the middle row selected, step 2, and a frame
    /// whose last column and row fall in a half cell (7 × 5).
    static func rows(rimInside: Bool) -> [[UInt8]] {
        let low = [false, false, false, false, false, true, true, false, false, false, false, false]
        let out = QuickSelection.upsample(low, lw: 4, lh: 3, step: 2, w: 7, h: 5, rimInside: rimInside)
        return stride(from: 0, to: 35, by: 7).map { Array(out[$0..<($0 + 7)]) }
    }

    @Test func upsamplingKeepsUnselectedWorkingPixelsEmpty() {
        let none = [UInt8](repeating: 0, count: 7), row: [UInt8] = [0, 0, 143, 191, 191, 143, 0]
        #expect(Self.rows(rimInside: true) == [none, none, row, row, none])
        // Full resolution is the working selection as it is.
        #expect(QuickSelection.upsample([true, false, false, true], lw: 2, lh: 2, step: 1, w: 2, h: 2) == [255, 0, 0, 255])
    }

    /// 32-bit documents were not measured for #12920 and keep the plain bilinear edge: 25 % on the
    /// unselected pixels next to it (19 % and 6 % at the corners), the same rim inside.
    @Test func withoutTheRimInsideTheEdgeIsBilinearOnBothSides() {
        let none = [UInt8](repeating: 0, count: 7)
        let outer: [UInt8] = [0, 16, 48, 64, 64, 48, 16], inner: [UInt8] = [0, 48, 143, 191, 191, 143, 48]
        #expect(Self.rows(rimInside: false) == [none, outer, inner, inner, outer])
    }

    /// The fit for 32-bit documents differs from the default only in the edge's scale-up.
    @Test func the32BitTuningKeepsTheBilinearEdge() {
        #expect(QuickSelection.Tuning().rimInside && QuickSelection.Tuning.forDepth(float: false).rimInside)
        #expect(!QuickSelection.Tuning.forDepth(float: true).rimInside)
        // The ring outside red 1: bounds one pixel wider, 64 on the edges, 48 and 16 at the corners.
        let ring: [UInt8: Int] = [16: 4, 48: 8, 64: 692, 143: 4, 191: 692]
        #expect(Self.click(200, 175, .forDepth(float: true)) == Summary(bounds: PixelRect(x0: 99, y0: 99, x1: 301, y1: 251), full: 29304, partial: ring))
    }
}
