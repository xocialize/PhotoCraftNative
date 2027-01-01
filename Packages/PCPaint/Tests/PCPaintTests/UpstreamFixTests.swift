// Fixes taken from photocraft after PhotoCraftNative's base (184c226a), 2026-11-27: brush smoothing as measured in the
// reference application (#11888, #12246, #7747), stroke step caps (#8957, #11195) and procedural tip budgets (#8957).
// MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.

import Foundation
import Testing
import PCFoundation
@testable import PCPaint

@Suite struct UpstreamSmoothingTests {
    @Test func thePullGrowsWithLessSmoothingAndStaysAFraction() {
        #expect(smoothingPull(0) == 1 && smoothingPull(.nan) == 1, "no smoothing")
        let pulls = [0.01, 0.1, 0.25, 0.5, 0.75, 1].map { smoothingPull($0) }
        // From about 55 % on the pull stays at its measured floor (75 % and 100 % lag alike, photocraft #17732).
        #expect(zip(pulls, pulls.dropFirst()).prefix(3).allSatisfy { $0 > $1 } && pulls[4] == pulls[5], "\(pulls)")
        #expect(pulls.allSatisfy { $0 > 0 && $0 < 1 })
        #expect(abs(smoothingPull(0.1) - 0.31) < 1e-9 && abs(smoothingPull(0.5) - 0.066) < 1e-9)
    }

    /// The reference's lag: a 200 px drag in 40 moves 10 ms apart ends 19 px short at 10 % and 78 px short at 50 %.
    @Test func aDragLagsAsTheReferenceDoes() {
        func shortfall(_ amount: Float) -> Double {
            var s = Smoother(Smoothing(amount: amount, catchUp: true, catchUpOnEnd: false), zoom: 1)
            var out: [StrokePoint] = []
            for i in 0...40 { s.push(StrokePoint(Double(i) * 5, 0, 1).with(time: Double(i) * 10), &out) }
            return 200 - out.last!.x
        }
        // Within a quarter, as photocraft's own test of these measurements has it.
        #expect(abs(shortfall(0.1) - 19) <= 19 * 0.25, "\(shortfall(0.1))")
        #expect(abs(shortfall(0.5) - 78) <= 78 * 0.25, "\(shortfall(0.5))")
    }

    @Test func aTimedStrokeStaysPutOnAZeroTimeReport() {
        var s = Smoother(Smoothing(amount: 0.5, catchUp: true, catchUpOnEnd: false), zoom: 1)
        var out: [StrokePoint] = []
        s.push(.withoutPressure(0, 0), &out)
        s.push(.withoutPressure(50, 0, time: 20), &out)
        let at = out.last!.x
        s.push(.withoutPressure(60, 0, time: 20), &out) // same millisecond
        #expect(out.last!.x == at, "no time passed: the brush stays")
    }

    @Test func pulledStringDoesNotCatchUpAtTheEnd() {
        var s = Smoother(Smoothing(amount: 0.5, pulledString: true, catchUpOnEnd: true), zoom: 1)
        var out: [StrokePoint] = []
        s.push(StrokePoint(0, 0, 1), &out)
        s.push(StrokePoint(400, 0, 1), &out)
        s.finish(&out)
        #expect(abs(out.last!.x - 250) < 1e-6, "the brush stays 150 px behind: \(out.last!.x)")
    }

    @Test func aPenChangingPressureInPlaceStillCatchesUp() {
        var s = Smoother(Smoothing(amount: 0.5, catchUp: true, catchUpOnEnd: true), zoom: 1)
        var out: [StrokePoint] = []
        s.push(StrokePoint(0, 0, 0.2), &out)
        s.push(StrokePoint(0, 0, 0.9), &out)
        out.removeAll()
        s.finish(&out)
        // the position matches; the pose doesn't, so the end catches up to the last pressure
        #expect(out.last.map { abs($0.pressure - 0.9) < 1e-6 } ?? true)
    }
}

@Suite struct UpstreamStepCapTests {
    @Test func aStrokeOfFarSegmentsStopsAtTheTotalCap() {
        var steps: UInt64 = 0
        var w = PathWalker(buildUpIntervalMs: nil)
        w.push(StrokePoint(0, 0, 1), stepLen: { _ in 0.25 }) { _ in steps += 1 }
        for i in 1...8 { w.push(StrokePoint(1e9 * Double(i), 0, 1), stepLen: { _ in 0.25 }) { _ in steps += 1 } }
        #expect(steps <= maxStepsPerStroke, "\(steps)")
    }

    @Test func oneFarSegmentStopsAtTheSegmentCap() {
        var steps = 0
        var w = PathWalker(buildUpIntervalMs: nil)
        w.push(StrokePoint(0, 0, 1), stepLen: { _ in 0.25 }) { _ in steps += 1 }
        w.push(StrokePoint(1e12, 0, 1), stepLen: { _ in 0.25 }) { _ in steps += 1 }
        #expect(steps <= maxDistanceStepsPerSegment + 1, "\(steps)")
    }

    @Test func speedSpacingOverAbsurdTimestampsStops() {
        var steps: UInt64 = 0
        var w = PathWalker(buildUpIntervalMs: nil).speedSpacing(1)
        w.push(StrokePoint(0, 0, 1), stepLen: { _ in 1 }) { _ in steps += 1 }
        w.push(StrokePoint(1e9, 0, 1).with(time: 1e12), stepLen: { _ in 1 }) { _ in steps += 1 }
        #expect(steps <= maxStepsPerStroke, "\(steps)")
    }

    @Test func tipsWithAbsurdPrimitiveCountsStayCheap() {
        let t0 = Date()
        _ = Procedural.spatterTip(256, 1, .max)
        _ = Procedural.grassTip(256, 1, .max)
        _ = Procedural.rakeTip(256, 1, .max)
        #expect(Procedural.clampPrimitives(256, .max) <= Procedural.maxPrimitives)
        #expect(Procedural.clampPrimitives(4096, .max) == UInt32(Procedural.maxTipWork / (4096 * 4096)))
        #expect(Date().timeIntervalSince(t0) < 60)
    }
}

@Suite struct UpstreamBoundTests {
    /// photocraft #11070 `a_dab_stroke_between_distant_points_is_refused_before_reading`: two distant points would
    /// read gigabytes of working copy; nothing is painted and nothing is read.
    @Test(.timeLimit(.minutes(1))) func aDabStrokeBetweenDistantPointsIsRefusedBeforeReading() {
        #expect(Retouch.dabStrokeFits(PixelRect(x0: 0, y0: 0, x1: 4000, y1: 4000), halo: 8, channels: 4))
        #expect(!Retouch.dabStrokeFits(PixelRect(x0: 0, y0: 0, x1: 200_000, y1: 200_000), halo: 8, channels: 4))
        #expect(!Retouch.dabStrokeFits(PixelRect(x0: .min, y0: .min, x1: .max, y1: .max), halo: 100, channels: 4))
        var surface = Surface(format: .rgba8)
        surface.fill(PixelRect(x0: 0, y0: 0, x1: 8, y1: 8), with: [1, 0, 0, 1])
        let before = surface
        var brush = BrushSettings()
        brush.size = 10
        let stroke = Stroke(brush: brush, points: [StrokePoint(x: 4, y: 4), StrokePoint(x: 900_000_000, y: 900_000_000)])
        var calls = 0
        let damage = Retouch.applyDabStroke(&surface, stroke, selection: nil, lockTransparency: false, halo: 2) { _, _ in calls += 1 }
        #expect(damage.isEmpty && calls == 0 && surface == before)
    }

    static func stroke(_ size: Float, _ pts: [(Double, Double)]) -> Stroke {
        var b = BrushSettings()
        b.size = size
        b.hardness = 0.4
        return Stroke(brush: b, points: pts.map { StrokePoint(x: $0.0, y: $0.1) })
    }

    /// photocraft `a_stroke_wider_than_the_budget_is_refused_without_rendering`: coordinates the commands accept span
    /// 4e12 pixels.
    @Test(.timeLimit(.minutes(1))) func aStrokeWiderThanTheBudgetIsRefusedWithoutRendering() {
        let across = Self.stroke(20, [(-1e6, -1e6), (1e6, 1e6)])
        #expect(Retouch.strokeCoverage(across, maxPixels: Retouch.maxStrokePixels) == nil)
        // The one-shots paint nothing.
        var s = Surface(format: .rgba8)
        s.fill(PixelRect(x: 0, y: 0, width: 32, height: 32), with: [1, 0, 0, 1])
        let before = s
        #expect(Retouch.cloneStamp(&s, across, source: before, map: .offset(3, 0)).isEmpty && s == before)
        #expect(Retouch.historyBrush(&s, across, history: before).isEmpty && s == before)
        // Points that aren't numbers, or are past every integer, don't trap.
        for p in [(Double.nan, 0), (.infinity, 0), (1e300, 1e300)] as [(Double, Double)] {
            var box = PointBounds()
            box.add([StrokePoint(x: 0, y: 0), StrokePoint(x: p.0, y: p.1)])
            _ = box.pixels(grownBy: 10)
        }
    }

    /// photocraft `a_stroke_inside_the_budget_still_renders_its_real_extent`.
    @Test func aStrokeInsideTheBudgetStillRendersItsRealExtent() throws {
        let s = Self.stroke(20, [(10, 10), (60, 40)])
        let whole = Retouch.strokeCoverage(s)
        let within = try #require(Retouch.strokeCoverage(s, maxPixels: UInt64(whole.0.area)))
        #expect(within.0 == whole.0 && within.1 == whole.1)
        // The rendered box is what counts, not only the points.
        #expect(Retouch.strokeCoverage(s, maxPixels: UInt64(whole.0.area) - 1) == nil)
    }

    /// A stroke's parts hold everything it covers, each within the limit or one row of tiles, and little else.
    @Test func aStrokesPartsHoldItsCoverage() {
        var r = StrokeRenderer(Self.stroke(30, []).brush, format: nil, zoom: 1)
        r.push(Self.stroke(30, [(-40, -90), (500, 420), (90, 600)]).points)
        r.finish()
        let (b, dense) = r.denseCoverage()
        #expect(r.parts(of: b, maxPixels: UInt64(b.area)) == [b])
        for limit: UInt64 in [1, 20_000, 100_000] {
            let parts = r.parts(of: b, maxPixels: limit)
            #expect(parts.count > 1)
            var seen = Region(rect: b, ch: 1)
            for p in parts {
                #expect(p.height <= 64 || UInt64(p.area) <= limit, "\(p)")
                let c = r.denseCoverage(over: p)
                #expect(c == r.coverageIn(p))
                for y in p.y0..<p.y1 { for x in p.x0..<p.x1 { seen.data[seen.index(x, y)] += c[Int(y - p.y0) * p.width + Int(x - p.x0)] } }
            }
            #expect(seen.data == dense, "limit \(limit)")
        }
    }

    /// A live stroke redrawn part by part shows the pixels it shows redrawn whole, Smoothing's tail included: those the
    /// command would commit now. (The tail's box once hid the stroke in tiles the tail itself didn't reach.)
    @Test func aLiveStrokeRedrawnInPartsIsTheSame() {
        var layer = Surface(format: .rgba8)
        for i in 0..<40 { layer.fill(PixelRect(x: i * 10, y: i * 7, width: 60, height: 40), with: [Float(i) / 40, 0.5, 1 - Float(i) / 40, 1]) }
        var brush = Self.stroke(26, []).brush
        brush.smoothing = Smoothing(amount: 0.5)
        let map = CloneMapping(source: SIMD2(20, 12), anchor: SIMD2(0, 0), m: CloneMapping.transformMatrix(scale: SIMD2(80, 120), rotation: 20, flipH: false, flipV: false))
        var whole = LiveRetouch(brush: brush, layer: layer, paint: .clone(source: layer, map: map))
        var parts = whole
        parts.maxPixels = 1
        var all: [StrokePoint] = []
        for batch in [[(20.0, 20.0), (300.0, 260.0)], [(60.0, 290.0)], [(350.0, 30.0), (200.0, 200.0)]] {
            let pts = batch.map { StrokePoint(x: $0.0, y: $0.1) }
            all += pts
            _ = whole.push(pts)
            _ = parts.push(pts)
            let r = PixelRect(x: -40, y: -40, width: 480, height: 400)
            #expect(whole.surface.readRegion(r) == parts.surface.readRegion(r))
            var committed = layer
            Retouch.cloneStamp(&committed, Stroke(brush: brush, points: all), source: layer, map: map)
            #expect(whole.surface.readRegion(r) == committed.readRegion(r), "after \(all.count) points")
        }
        #expect(whole.surface != layer)
    }

    /// photocraft #8772: a stored tile's width × height is checked before it is used as a length.
    @Test func aTileWhoseExtentsOverflowIsRefused() {
        let json = Data(#"{"width": 4294967295, "height": 4294967295, "data": ""}"#.utf8)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(GrayTile.self, from: json) }
    }
}
