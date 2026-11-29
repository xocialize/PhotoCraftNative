// Stroke cost limits: the clip rectangle and the dab-area budget.
// Ported from photocraft (crates/paint/src/render/budget_tests.rs, d98b9ea17 and efd725cc8, after
// this port's base), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.

import Foundation
import PCFoundation
@testable import PCPaint
import Testing

@Suite struct StrokeBudgetTests {
    static func brush(_ size: Float, _ spacing: Float) -> BrushSettings {
        var b = BrushSettings()
        b.size = size
        b.spacing = spacing
        b.hardness = 0.5
        return b
    }

    static func line(_ r: inout StrokeRenderer, _ from: Double, _ to: Double) {
        r.push([StrokePoint(from, 50, 1), StrokePoint(to, 50, 1)])
        r.finish()
    }

    /// photocraft `clip_skips_far_dabs_and_leaves_the_pixels_inside_unchanged`.
    @Test func clipSkipsFarDabsAndLeavesThePixelsInsideUnchanged() {
        let b = Self.brush(20, 0.25)
        let clip = PixelRect(x0: 0, y0: 0, x1: 200, y1: 100)
        var plain = StrokeRenderer(b, format: nil), clipped = StrokeRenderer(b, format: nil).withClip(clip)
        // A path that runs 20,000 px, almost all of it far outside the clip.
        Self.line(&plain, -100, 20_000)
        Self.line(&clipped, -100, 20_000)
        #expect(plain.dabCount == clipped.dabCount)
        var same = true
        for y in clip.y0 ..< clip.y1 { for x in clip.x0 ..< clip.x1 where plain.coverageAt(x, y).bitPattern != clipped.coverageAt(x, y).bitPattern { same = false } }
        #expect(same, "pixels inside the clip are as without it")
        #expect(plain.coverage.tileKeys.count > 20 * clipped.coverage.tileKeys.count, "\(plain.coverage.tileKeys.count) vs \(clipped.coverage.tileKeys.count)")
        #expect(clipped.coverageAt(10_000, 50) == 0)
        #expect(clipped.bounds.x1 < 400, "\(clipped.bounds)")
    }

    /// photocraft `a_dab_that_straddles_the_clip_edge_is_painted_in_full_inside`.
    @Test func aDabThatStraddlesTheClipEdgeIsPaintedInFullInside() {
        let b = Self.brush(40, 0.25)
        var plain = StrokeRenderer(b, format: nil), clipped = StrokeRenderer(b, format: nil).withClip(PixelRect(x0: 0, y0: 0, x1: 100, y1: 100))
        plain.push([StrokePoint(110, 50, 1)]); clipped.push([StrokePoint(110, 50, 1)])
        plain.finish(); clipped.finish()
        #expect(plain.coverageAt(95, 50) > 0)
        #expect(plain.coverageAt(95, 50).bitPattern == clipped.coverageAt(95, 50).bitPattern)
    }

    /// photocraft `a_huge_brush_at_the_finest_spacing_over_a_long_path_stays_cheap_with_a_clip`: a
    /// 500 px brush at the minimum spacing over 2·10⁶ px; only the dabs reaching the clip are rasterized.
    @Test(.timeLimit(.minutes(2))) func aHugeBrushAtTheFinestSpacingOverALongPathStaysCheapWithAClip() {
        var r = StrokeRenderer(Self.brush(500, 0), format: nil).withClip(PixelRect(x0: 0, y0: 0, x1: 256, y1: 256))
        Self.line(&r, -1_000_000, 1_000_000)
        #expect(r.dabCount > 100_000, "\(r.dabCount)")
        #expect(r.coverage.tileKeys.count < 1000, "\(r.coverage.tileKeys.count)")
        #expect(!r.budgetExhausted)
    }

    /// photocraft `the_budget_stops_painting_but_keeps_counting_dabs`.
    @Test func theBudgetStopsPaintingButKeepsCountingDabs() {
        // A 20 px brush has a dab rectangle of about 30 × 30; room for about ten of them.
        var r = StrokeRenderer(Self.brush(20, 0.25), format: nil).withDabAreaBudget(10_000)
        Self.line(&r, 0, 2_000)
        #expect(r.budgetExhausted)
        #expect(r.dabCount > 300, "\(r.dabCount)")
        #expect(r.coverageAt(1_000, 50) == 0)
        #expect(r.bounds.x1 < 200, "\(r.bounds)")
        #expect(r.coverageAt(2, 50) > 0, "the first dabs did paint")
        let tiles = r.coverage.tileKeys.count
        r.push([StrokePoint(2_000, 50, 1), StrokePoint(4_000, 50, 1)])
        #expect(r.coverage.tileKeys.count == tiles, "further input adds nothing")
    }

    /// photocraft `dual_dabs_are_charged_apart_and_chunking_does_not_change_the_result`.
    @Test func dualDabsAreChargedApartAndChunkingDoesNotChangeTheResult() throws {
        var b = Self.brush(20, 0.25)
        b.dualBrush.enabled = true
        b.dualBrush.size = 10
        let pts = (0 ..< 200).map { StrokePoint(Double($0) * 7, 50, 1) }
        func run(_ chunk: Int) -> StrokeRenderer {
            var r = StrokeRenderer(b, format: nil).withDabAreaBudget(20_000)
            var i = 0
            while i < pts.count { r.push(Array(pts[i ..< min(i + chunk, pts.count)])); i += chunk }
            r.finish()
            return r
        }
        let whole = run(1000), chunked = run(3)
        #expect(whole.budgetExhausted)
        let wd = try #require(whole.dualCoverage), cd = try #require(chunked.dualCoverage)
        var same = true
        for x in Int32(0) ..< 1400 {
            if whole.coverageAt(x, 50).bitPattern != chunked.coverageAt(x, 50).bitPattern { same = false }
            if wd.get(x, 50).bitPattern != cd.get(x, 50).bitPattern { same = false }
        }
        #expect(same)
        #expect(wd.get(2, 50) > 0)
    }

    /// photocraft `a_dab_too_big_for_what_is_left_does_not_end_the_stroke`.
    @Test func aDabTooBigForWhatIsLeftDoesNotEndTheStroke() {
        var left: UInt64 = 1000
        var refused = false
        #expect(!StrokeRenderer.admit(nil, &left, &refused, PixelRect(x0: 0, y0: 0, x1: 100, y1: 100)))
        #expect(refused && left == 1000)
        #expect(StrokeRenderer.admit(nil, &left, &refused, PixelRect(x0: 0, y0: 0, x1: 10, y1: 10)))
        #expect(left == 900)
    }

    /// photocraft `everyday_strokes_use_a_small_part_of_the_budget`: how much of the budget
    /// everyday strokes use, so a limit change is judged against numbers.
    @Test func everydayStrokesUseASmallPartOfTheBudget() {
        for (size, spacing, len) in [(Float(100), Float(0.01), 6_000.0), (500, 0.05, 20_000), (20, 0.25, 1.0e6)] {
            // The clip rejects every dab, so this measures the generator and `dabRect` only.
            var r = StrokeRenderer(Self.brush(size, spacing), format: nil).withClip(PixelRect(x0: 0, y0: 0, x1: 1, y1: 1)).recordingDabs()
            r.push([StrokePoint(0, 0, 1), StrokePoint(len, 0, 1)])
            r.finish()
            let used = r.dabs.map { r.ctx.dabRect($0, dual: false) }.reduce(UInt64(0)) { $0 + UInt64($1.width) * UInt64($1.height) }
            #expect(used < StrokeRenderer.maxStrokeDabArea / 4, "size \(size) spacing \(spacing) len \(len): \(r.dabCount) dabs, \(used) px")
        }
    }
}
