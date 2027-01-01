// Port of photocraft-paint (crates/paint/src/brush_tests.rs, smoothing_lag_tests.rs, smoothing_long_stroke_lag_tests.rs), MIT OR Apache-2.0,
// © ArtCraft Team and the PhotoCraft contributors.
//
// Smoothing as photocraft measured it in the reference application (#2138, #17732, #35266): a step per pointer sample,
// rounded corners on the smoother's output, the brush's pose along the way, and the switch that turns it all off.

import Foundation
import Testing
import PCFoundation
@testable import PCPaint

/// The stroke measured for photocraft #17732: mouse moves 6 px and `stepMs` apart, then the pointer held still.
private func straight(_ stepMs: Double, hold: Double = 0) -> [StrokePoint] {
    func at(_ x: Double) -> StrokePoint { .withoutPressure(x, 300, time: (x - 100) * stepMs / 6) }
    var pts = (0...83).map { at(100 + Double($0) * 6) } + [at(600)]
    let end = pts.last!
    var t = 0.0
    while t < hold {
        t = min(t + 16, hold)
        pts.append(end.with(time: end.time + t))
    }
    return pts
}

private func lag(_ pts: [StrokePoint], _ amount: Float, catchUp: Bool) -> Double {
    600 - smoothPoints(Smoothing(amount: amount, catchUp: catchUp, catchUpOnEnd: false), zoom: 1, pts).last!.x
}

@Suite struct SmoothingLagTests {
    /// Distance behind the release point by speed and amount, as measured.
    @Test func longTimedStrokesCoverTheMeasuredLag() {
        let cases: [(Float, Double, Double)] = [(0.10, 8, 42), (0.10, 30, 25), (0.10, 60, 7), (0.25, 8, 77), (0.50, 8, 169), (0.50, 30, 95),
                                                (0.50, 60, 51), (0.75, 8, 213), (1, 8, 213), (1, 30, 121), (1, 60, 60)]
        for (amount, step, want) in cases {
            let pts = straight(step)
            #expect(lag(pts, 0, catchUp: false) == 0)
            // Within 25 %, or 4 px for the shortest lags: the reference's own 0 % edge varied over 8 px.
            let got = lag(pts, amount, catchUp: true)
            #expect(abs(got - want) <= max(want * 0.25, 4), "\(amount * 100) % at \(step) ms: \(got) px short, measured \(want)")
        }
    }

    @Test func aHeldPointerEasesInOnlyWithCatchUp() {
        #expect(lag(straight(8, hold: 300), 0.5, catchUp: true) > 60)
        #expect(lag(straight(8, hold: 2000), 0.5, catchUp: true) < 20)
        #expect(lag(straight(8, hold: 2000), 0.5, catchUp: false) == lag(straight(8), 0.5, catchUp: false))
    }

    /// A wave y = A sin(2πx / P), mouse moves every 4 px and 8 ms: peak to peak of the painted centre line, as measured.
    @Test func aWobblyStrokeIsDampedAsMeasured() {
        let cases: [(Double, Double, [(Float, Double)])] = [(30, 100, [(0.1, 37.7), (0.25, 21.5), (0.5, 9), (1, 8.1)]),
                                                            (15, 40, [(0.1, 9.6), (0.5, 3.1), (1, 1.7)])]
        for (amplitude, period, measured) in cases {
            let pts = (0...125).map { i -> StrokePoint in
                let x = 100 + Double(i) * 4
                return .withoutPressure(x, 300 + amplitude * sin(2 * .pi * x / period), time: Double(i) * 8)
            }
            for (amount, want) in measured {
                let ys = smoothPoints(Smoothing(amount: amount), zoom: 1, pts).filter { (200...500).contains($0.x) }.map(\.y)
                let got = ys.max()! - ys.min()!
                #expect(abs(got - want) <= want * 0.35 + 1, "A \(amplitude), P \(period) at \(amount): \(got) px, measured \(want)")
            }
        }
    }

    /// Two reports in one millisecond are one sample: the second moves nothing, and the next one steps towards it.
    @Test func aSameTimeReportMovesTheTargetNotTheBrush() {
        var s = Smoother(Smoothing(amount: 0.5, catchUpOnEnd: false), zoom: 1)
        var out: [StrokePoint] = []
        let pts = straight(16)
        for p in pts { s.push(p, &out) }
        let (before, count, last) = (out.last!.x, out.count, pts.last!)
        s.push(last.with(x: last.x + 30), &out)
        #expect(out.count == count, "no time passed")
        s.push(last.with(x: last.x + 36, time: last.time + 16), &out)
        #expect(out.count == count + 1, "the next timed report paints one step")
        #expect(abs((out[count].x - before) / (last.x + 30 - before) - smoothingPull(0.5)) < 1e-9)
    }

    /// A tablet reports several samples per frame, which a canvas may stamp with the frame's time: each takes its step.
    @Test func penSamplesThatShareAFramesTimeEachTakeTheirStep() {
        func run(_ time: (Int) -> Double) -> Double {
            smoothPoints(Smoothing(amount: 0.25, catchUpOnEnd: false), zoom: 1, (0...12).map { StrokePoint(Double($0) * 10, 0, 1).with(time: time($0)) }).last!.x
        }
        let own = run { Double($0) * 5 }, framed = run { Double(($0 + 2) / 3) * 16 }
        #expect(abs(own - framed) < 1e-9, "own times \(own), three per frame \(framed)")
    }

    @Test func aStrokeThatGainsTimestampsKeepsGoingForward() {
        let times = [0.0, 0, 0, 16, 32]
        let out = smoothPoints(Smoothing(amount: 0.5, catchUp: false, catchUpOnEnd: false), zoom: 1,
                               (0..<5).map { StrokePoint(Double($0) * 100, 0, 1).with(time: times[$0]) })
        #expect(zip(out, out.dropFirst()).allSatisfy { $1.x >= $0.x }, "the brush steps back: \(out.map(\.x))")
    }

    @Test func catchUpKeepsSteppingThroughALongHold() {
        var s = Smoother(Smoothing(amount: 0.5, catchUpOnEnd: false), zoom: 1)
        var out: [StrokePoint] = []
        s.push(StrokePoint(0, 0, 1), &out)
        var t = 16.0
        while t < 30_000 {
            s.push(StrokePoint(100, 0, 1).with(time: t), &out)
            t += 16
        }
        #expect(out.filter { $0.time > 25_000 }.count > 50)
    }
}

@Suite struct SmoothingPoseTests {
    /// A fast stroke at full pressure, lifted in the last sample: the trailing brush keeps the pressure of where it is, and
    /// the end catch-up tapers from there (photocraft #5713).
    @Test func aTrailingBrushKeepsItsPressureWhenThePenLifts() {
        let pts = (0...20).map { StrokePoint(Double($0) * 10, 0, $0 < 20 ? 1 : 0.05).with(time: Double($0) * 4) }
        let out = smoothPoints(Smoothing(amount: 0.8), zoom: 1, pts)
        #expect(out.last!.x == 200 && out.last!.pressure == 0.05, "the catch-up still ends at the pen's last sample")
        #expect(out[out.count - 2].x < 190, "the brush lags the pointer")
        #expect(out.dropLast().allSatisfy { $0.pressure > 0.5 })
    }

    /// Halfway there the brush has half the change in pose; barrel rotation goes the short way round.
    @Test func thePoseMovesWithTheBrush() throws {
        var a = StrokePoint(0, 0, 1), b = StrokePoint(100, 0, 0)
        a.rotation = 350
        b.rotation = 10
        b.tiltX = 40
        let p = try #require(smoothPoints(Smoothing(amount: 0.5, catchUpOnEnd: false), zoom: 1, [a, b]).last)
        #expect(abs(p.x - 50) < 1e-4 && abs(p.pressure - 0.5) < 1e-4 && abs(p.tiltX - 20) < 1e-3 && min(p.rotation, 360 - p.rotation) < 1e-3, "\(p)")
        // On a pulled string it has the pointer's own, as before: a 60 px string leaves it 40 % of the way.
        let s = try #require(smoothPoints(Smoothing(amount: 0.2, pulledString: true), zoom: 1, [a, b]).last)
        #expect(abs(s.x - 40) < 1e-4 && s.pressure == 0 && s.tiltX == 40 && s.rotation == 10, "\(s)")
    }

    /// Only the pressure changes while the pointer stands still: catch-up keeps running until the pose arrives (#7747).
    @Test func aBrushCatchesUpWithAPenLiftedInPlace() {
        var s = Smoother(Smoothing(amount: 0.8), zoom: 1)
        var out: [StrokePoint] = []
        s.push(StrokePoint(50, 50, 1), &out)
        s.push(StrokePoint(50, 50, 0).with(time: 32), &out)
        #expect(s.lagging, "a pose behind the pointer is still catching up")
        for i in 1...1000 { s.push(StrokePoint(50, 50, 0).with(time: 32 + Double(i) * 16), &out) }
        #expect(!s.lagging, "\(out.last!)")
        s.finish(&out)
        #expect(out.last!.pressure == 0)
    }
}

/// A circle the pointer reported only 12 times, `ms` apart (30°, 41 px per sample).
private func sparseCircle(_ ms: Double) -> [StrokePoint] {
    (0...12).map { i in
        let a = Double(i) * 2 * .pi / 12
        return StrokePoint(x: 100 + 80 * cos(a), y: 100 + 80 * sin(a), time: Double(i) * ms)
    }
}

/// `pts`, then the pointer held still for a second, so Stroke Catch-Up can bring the lagging brush in.
private func held(_ pts: [StrokePoint]) -> [StrokePoint] {
    pts + (1...60).map { pts.last!.with(time: pts.last!.time + Double($0) * 16) }
}

/// The turns between consecutive dab-to-dab steps, in degrees.
private func turns(_ d: [Dab]) -> [Double] {
    let steps = zip(d, d.dropFirst()).map { ($1.center.x - $0.center.x, $1.center.y - $0.center.y) }.filter { hypot($0.0, $0.1) > 1e-6 }
    return zip(steps, steps.dropFirst()).map { a, b in atan2(a.0 * b.1 - a.1 * b.0, a.0 * b.0 + a.1 * b.1) * 180 / .pi }
}

private func sharpest(_ d: [Dab]) -> Double { turns(d).map(abs).max() ?? 0 }

private func fine(_ smoothing: Smoothing) -> BrushSettings {
    with(brush()) { $0.size = 10; $0.spacing = 0.1; $0.smoothing = smoothing }
}

private func drawn(_ b: BrushSettings, _ pts: [StrokePoint]) -> [Dab] { dabs(Stroke(brush: b, points: pts)) }

@Suite struct CornerCurveTests {
    @Test func aFastStrokeIsRoundedWhereItKeepsTurning() {
        #expect(sharpest(drawn(fine(Smoothing(enabled: false)), sparseCircle(8))) > 25, "off, the samples are joined by straight lines")
        let zigzag = (0...8).map { StrokePoint(Double($0) * 40, $0 % 2 == 0 ? 0 : 60, 1).with(time: Double($0) * 16) }
        for amount: Float in [0.05, 0.2] {
            let b = fine(Smoothing(amount: amount, catchUpOnEnd: false))
            #expect(sharpest(drawn(b, held(sparseCircle(50)))) < 8, "\(amount): the circle is rounded")
            #expect(sharpest(drawn(b, zigzag)) > 20, "\(amount): a zigzag, turning left and right in turn, keeps its corners")
        }
        let d = drawn(fine(Smoothing(amount: 0, catchUpOnEnd: false)), held(sparseCircle(50)))
        #expect(sharpest(d) < 6, "0 %: the sharpest turn between dabs is \(sharpest(d))°")
        // Farther from the circle than any sample spacing could hide: it follows the circle, not a polygon in it.
        #expect(d.allSatisfy { abs(hypot($0.center.x - 100, $0.center.y - 100) - 80) < 1.5 })
    }

    @Test func aStraightStrokeStaysStraightAndEvenlySpaced() {
        let pts = (0...10).map { StrokePoint(Double($0) * 20, 50, 1).with(time: Double($0) * 8) }
        let d = drawn(with(fine(Smoothing())) { $0.spacing = 0.25 }, pts)
        #expect(d.allSatisfy { abs($0.center.y - 50) < 1e-4 })
        #expect(zip(d, d.dropFirst()).allSatisfy { abs($1.center.x - $0.center.x - 2.5) < 1e-6 })
        #expect(abs(d.last!.center.x - 200) < 2.5)
    }

    /// The arc into the newest sample waits for the one after it; a held pointer and the end of the stroke draw it at once.
    @Test func theNewestArcWaitsUntilThePointerMovesHoldsOrLifts() {
        let b = fine(Smoothing()), pts = sparseCircle(8)
        func reaches(_ d: [Dab], _ p: StrokePoint) -> Bool { d.contains { hypot($0.center.x - p.x, $0.center.y - p.y) < 1.5 } }
        var g = DabGenerator(brush: b, zoom: 1), d: [Dab] = [], dual: [Dab] = []
        for (k, p) in pts.enumerated() {
            g.push([p], &d, &dual)
            if (2..<12).contains(k) { #expect(reaches(d, pts[k - 1]) && !reaches(d, p), "sample \(k)") }
        }
        g = DabGenerator(brush: b, zoom: 1)
        d = []
        g.push(Array(pts[...6]), &d, &dual)
        #expect(!reaches(d, pts[6]))
        g.push([pts[6].with(time: pts[6].time + 16)], &d, &dual)
        #expect(reaches(d, pts[6]), "held: a repeated point draws the arc into it")
        g = DabGenerator(brush: b, zoom: 1)
        d = []
        g.push(Array(pts[..<12]), &d, &dual)
        #expect(!reaches(d, pts[11]))
        g.finish(&d, &dual)
        #expect(reaches(d, pts[11]) && d == drawn(b, Array(pts[..<12])), "lifted: live and committed dabs are the same")
    }

    @Test func theStrokeIsTheSameHoweverThePointsArrive() {
        for amount: Float in [0, 0.1] {
            let b = fine(Smoothing(amount: amount)), pts = sparseCircle(20), whole = drawn(b, pts)
            for chunk in [1, 2, 5] {
                var g = DabGenerator(brush: b, zoom: 1), d: [Dab] = [], dual: [Dab] = []
                for i in stride(from: 0, to: pts.count, by: chunk) { g.push(Array(pts[i..<min(i + chunk, pts.count)]), &d, &dual) }
                g.finish(&d, &dual)
                #expect(d == whole, "\(amount), chunks of \(chunk)")
            }
        }
    }

    /// A sharp corner, then a long straight run sampled every 20 px: the overshoot past the corner dies out.
    @Test func aCornerSettlesBackOntoAStraightLine() {
        let pts = ([StrokePoint(0, 0, 1), StrokePoint(60, 0, 1)] + (1...10).map { StrokePoint(60, Double($0) * 20, 1) }).enumerated()
            .map { $1.with(time: Double($0) * 8) }
        let tail = drawn(fine(Smoothing()), pts).filter { $0.center.y >= 120 }
        #expect(!tail.isEmpty && tail.allSatisfy { abs($0.center.x - 60) < 0.5 })
    }

    /// A fast circle drawn on a laptop touchpad, as photocraft's canvas recorded it: every sample turns the same way, and
    /// the stroke must too.
    @Test func aTouchpadCircleBendsOnlyOneWayRound() {
        let recorded: [(Double, Double, Double)] = [
            (0, 459, 919.7), (6.2, 502.4, 792.2), (12.5, 620.5, 634.8), (28.9, 813.4, 467.6), (45.6, 1026.7, 361), (62.4, 1214.6, 319.6),
            (79.1, 1345.2, 345.1), (95.7, 1421.3, 418.5), (112.4, 1464.9, 549.3), (129, 1451.3, 722.8), (145.8, 1360.8, 911.2),
            (154.1, 1193.8, 1095), (162.3, 972.4, 1253.1), (178.9, 756, 1325.2), (195.6, 612.1, 1331.9), (212.3, 536.6, 1301.7)]
        let pts = recorded.map { StrokePoint(x: $0.1, y: $0.2, time: $0.0) }
        for amount: Float in [0, 0.05, 0.1, 0.5] {
            let t = turns(drawn(fine(Smoothing(amount: amount, catchUpOnEnd: false)), pts))
            #expect(t.reduce(0, +) > 180, "\(amount): the stroke goes round the circle")
            #expect(t.min()! > -0.05, "\(amount): a step turns \(t.min()!)° against the circle")
        }
    }

    /// A long pause between two samples on a turn is one gap, which the airbrush's stalled-backlog guard drops.
    @Test func aLongBuildUpPauseIsNotReplayed() {
        let pts = [StrokePoint(0, 0, 1), StrokePoint(60, 0, 1).with(time: 8), StrokePoint(60, 60, 1).with(time: 60_000)]
        func count(_ on: Bool) -> Int {
            drawn(with(fine(Smoothing(enabled: on))) { $0.spacing = 0.25; $0.buildUp = true; $0.buildUpRate = 20 }, pts).count
        }
        #expect(count(true) < count(false) * 2)
    }

    @Test func hostilePointsAreDropped() {
        for amount: Float in [0, 0.1] {
            let d = drawn(fine(Smoothing(amount: amount)), [StrokePoint(0, 0, 1), StrokePoint(.nan, 5, 1), StrokePoint(1e300, -1e300, 1),
                                                           StrokePoint(.infinity, 0, 1), StrokePoint(3, 3, 1), StrokePoint(3, 3, 1)])
            #expect(d.allSatisfy { !$0.center.x.isNaN && !$0.center.y.isNaN })
        }
    }
}

@Suite struct SmoothingSwitchTests {
    @Test func offKeepsTheSettingsAndPaintsUnsmoothed() throws {
        let pts = [StrokePoint(10, 20, 1), StrokePoint(30, 8, 0.5), StrokePoint(50, 20, 0.8)]
        for string in [false, true] {
            let off = Smoothing(enabled: false, amount: 0.8, pulledString: string)
            #expect(smoothPoints(off, zoom: 1, pts) == pts)
            var back = try JSONDecoder().decode(Smoothing.self, from: JSONEncoder().encode(off))
            #expect(back == off)
            back.enabled = true
            #expect(smoothPoints(back, zoom: 1, pts) != pts)
        }
        // Brushes saved before the switch have smoothing on, as they had.
        let old = try JSONDecoder().decode(Smoothing.self, from: Data(#"{"amount":0.8,"pulledString":true}"#.utf8))
        #expect(old.enabled && old.amount == 0.8 && old.pulledString)
    }

    /// Above 0 % a pulled string runs straight from point to point: its rounding wasn't measured, and hosts that draw their
    /// own curve rely on it.
    @Test func aPulledStringHasNoCurve() {
        #expect(DabGenerator(brush: fine(Smoothing(amount: 0.5, pulledString: true)), zoom: 1).curve == nil)
        #expect(DabGenerator(brush: fine(Smoothing(enabled: false)), zoom: 1).curve == nil)
        #expect(DabGenerator(brush: fine(Smoothing(pulledString: true)), zoom: 1).curve != nil, "at 0 % there is no string")
        #expect(DabGenerator(brush: fine(Smoothing(amount: 0.5)), zoom: 1).curve != nil)
    }

    /// Smoothing repeats the press point before the brush moves on. With Angle Control on Direction the first dab waits for
    /// the direction; a click has none and keeps the tip's own angle (photocraft #35266).
    @Test func theFirstDabFollowsTheStrokesDirection() {
        func at(_ y: Double, _ t: Double) -> StrokePoint { StrokePoint(0, y, 1).with(time: t) }
        for control in [Control.direction, .initialDirection] {
            let b = with(brush()) {
                $0.shapeDynamics = ShapeDynamics(enabled: true, angle: .controlled(control))
                $0.smoothing = Smoothing(amount: 0.1)
            }
            let d = drawn(b, [at(0, 0), at(0, 30), at(10, 60), at(30, 90), at(60, 120)])
            #expect(d.count > 1 && d[0].center.y == 0 && d.allSatisfy { abs(toDegrees($0.angle) + 90) < 1e-3 }, "\(control)")
            let click = drawn(b, [at(0, 0), at(0, 30)])
            #expect(click.count == 1 && click[0].angle == 0)
        }
    }

    /// Build-up sees the time pass while Smoothing holds the brush still: a paused pointer without Stroke Catch-Up, a slack
    /// string, or a plain hold.
    @Test func aHeldAirbrushBuildsUpThroughSmoothing() {
        for s in [Smoothing(), Smoothing(amount: 0.5, catchUp: false), Smoothing(amount: 0.5, pulledString: true)] {
            func count(_ on: Bool) -> Int {
                drawn(with(fine(s)) { $0.buildUp = on; $0.buildUpRate = 20 }, [StrokePoint(50, 50, 1), StrokePoint(50, 50, 1).with(time: 2000)]).count
            }
            #expect(count(true) > count(false) + 20, "\(s): \(count(true)) dabs, \(count(false)) without build-up")
        }
    }

    @Test func aPointSaysWhetherItsPressureIsAPens() throws {
        func decode(_ s: String) throws -> StrokePoint { try JSONDecoder().decode(StrokePoint.self, from: Data(s.utf8)) }
        #expect(try decode(#"{"x":1,"y":2,"pressure":1}"#).pressurePresent && !decode(#"{"x":1,"y":2}"#).pressurePresent)
        let mouse = StrokePoint.withoutPressure(3, 4, time: 5)
        #expect(try JSONDecoder().decode(StrokePoint.self, from: JSONEncoder().encode(mouse)) == mouse)
        #expect(!PointerEvent(position: PaintPoint(1, 2)).strokePoint(originUs: 0).pressurePresent)
        #expect(PointerEvent(position: PaintPoint(1, 2), kind: .pen).strokePoint(originUs: 0).pressurePresent)
    }
}
