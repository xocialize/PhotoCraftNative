// Port of photocraft-paint (crates/paint/src/dynamics.rs `CornerCurve`), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.

import Foundation

/// Longest straight piece, in pixels, a `CornerCurve` arc is split into.
private let curveStepPx: Double = 2
/// Most pieces one `CornerCurve` arc is split into.
private let maxCurveSteps = 64
/// Longest arc handle, as a multiple of the shorter chord at its point. Centripetal Catmull-Rom handles can outgrow a
/// short chord between two long ones, and a long chord's handle can swing far out to meet the heading a short chord next
/// to it sets. Capped by both chords at the point, a short arc can't loop, and a corner is rounded only within its
/// shorter leg.
private let maxHandlePerChord: Double = 1.5

/// Rounds the corners of the pointer's path (photocraft #2138). Pointer samples arrive far apart on a fast stroke, and
/// joining them with straight lines turns a quick curve into a polygon. This joins them with a centripetal Catmull-Rom
/// spline: the path passes through every point, heading at each one along the line from the point before it to the point
/// after it, so the direction of travel never jumps. Straight input stays straight.
///
/// It runs on the smoother's output, so above 0 % it joins the smoothed positions. There, as in the reference
/// application, a stretch between two points whose turns go opposite ways (a zigzag's legs, the middle of an S) stays
/// straight: the path is rounded only where it keeps turning one way. At 0 % every stretch is rounded.
///
/// The arc into a point waits for the point after it, since that decides the heading there. The live stroke's tail
/// preview (`DabGenerator.finish` on a copy) draws that last arc every frame, so the brush doesn't visibly trail the
/// pointer by a sample. A held pointer repeating its point, and the end of the stroke, draw the waiting arc at once.
struct CornerCurve: Sendable {
    /// Start of the arc that waits for the next point (with `pending`).
    private var prev: StrokePoint?
    /// The newest point.
    private var last: StrokePoint?
    /// The path's velocity (per unit of centripetal knot) at the start of the next arc, when it is already fixed: by the
    /// arc drawn into that point. Nil starts along the chord.
    private var startVel: SIMD2<Double>?
    /// Length of the chord that ends where the next arc starts, which caps that arc's start handle. Nil: no chord before.
    private var startChord: Double?
    /// The arc `prev` → `last` is not drawn yet.
    private(set) var pending = false
    /// Longest leg time, in ms, that is still split into an arc. A longer leg stays one straight chord, so the walker's
    /// stalled-backlog guard sees the whole gap rather than one piece of it.
    private let maxGapMs: Double?
    /// Draw a stretch straight where the turns at its ends go opposite ways (Smoothing above 0 %). So is the first
    /// stretch, which has no turn before it to go by, as in the reference.
    private let straightAtFlips: Bool
    /// Which way the path turns at the point before `prev` and at `prev` (see `turnSign`), once known.
    private var turnBefore: Int?
    private var turnAtPrev: Int?

    init(maxGapMs: Double?, straightAtFlips: Bool) {
        self.maxGapMs = maxGapMs
        self.straightAtFlips = straightAtFlips
    }

    private static func at(_ p: StrokePoint) -> SIMD2<Double> { SIMD2(p.x, p.y) }
    private static func length(_ v: SIMD2<Double>) -> Double { hypot(v.x, v.y) }

    /// Which way the path `a` → `b` → `c` turns at `b`: 1 or -1, or 0 when it goes straight on.
    private static func turnSign(_ a: StrokePoint, _ b: StrokePoint, _ c: StrokePoint) -> Int {
        let u = at(b) - at(a), v = at(c) - at(b)
        let cross = u.x * v.y - u.y * v.x
        if abs(cross) <= 1e-9 * length(u) * length(v) { return 0 }
        return cross > 0 ? 1 : -1
    }

    /// The next arc sets off along the chord `a` → `b`.
    private mutating func leaveAlong(_ a: StrokePoint, _ b: StrokePoint) {
        let d = Self.at(b) - Self.at(a)
        startVel = d / Self.length(d).squareRoot()
    }

    /// Feed one point; appends the path points up to the newest one whose heading is known.
    mutating func push(_ p: StrokePoint, _ out: inout [StrokePoint]) {
        guard let b = last else {
            last = p
            out.append(p)
            return
        }
        let chord = Self.at(p) - Self.at(b), len = Self.length(chord)
        if len <= 1e-9 {
            // Held still: the waiting arc ends here.
            finish(&out)
            last = p
            out.append(p)
            return
        }
        if let g = maxGapMs, p.time - b.time > g {
            // A long gap is one straight chord; the next arc starts along it.
            finish(&out)
            leaveAlong(b, p)
            startChord = len
            last = p
            out.append(p)
            return
        }
        if pending, let a = prev {
            let atB = Self.turnSign(a, b, p)
            let flips = straightAtFlips && (turnAtPrev.map { $0 != 0 && atB != 0 && $0 != atB } ?? true)
            (turnBefore, turnAtPrev) = (turnAtPrev, atB)
            let into = Self.at(b) - Self.at(a), intoLen = Self.length(into)
            if flips {
                out.append(b)
                leaveAlong(a, b)
            } else {
                // Now the heading at `b` is known: along `a` → `p`, with centripetal weights.
                let h0 = intoLen.squareRoot(), h1 = len.squareRoot()
                let v = into / h0 - (into + chord) / (h0 + h1) + chord / h1
                startVel = arc(a, b, arriving: (v, len), &out)
            }
            startChord = intoLen
        }
        prev = b
        last = p
        pending = true
    }

    /// Draws the waiting arc, with a natural end (see `arc`). With `straightAtFlips` it is straight when the path turned
    /// the other way at its start than just before (or hasn't turned yet): with no point after it, that is all there is
    /// to go by.
    mutating func finish(_ out: inout [StrokePoint]) {
        if pending, let a = prev, let b = last {
            var flips = false
            if straightAtFlips {
                if let z = turnBefore, let atA = turnAtPrev { flips = z != 0 && atA != 0 && z != atA } else { flips = turnAtPrev == nil }
            }
            if flips {
                out.append(b)
                leaveAlong(a, b)
            } else {
                startVel = arc(a, b, arriving: nil, &out)
            }
            startChord = Self.length(Self.at(b) - Self.at(a))
        }
        pending = false
    }

    /// The arc `a` → `b` leaving `a` at `startVel` and arriving at a velocity (with the length of the chord after `b`),
    /// as path points after `a` up to and including `b`; returns the velocity it arrives with. An end without a velocity
    /// (the stroke's first point, the newest one) is natural: it bends as the other end does, not straight along the
    /// chord, which put a slight S into the first arc.
    private func arc(_ a: StrokePoint, _ b: StrokePoint, arriving: (v: SIMD2<Double>, next: Double)?, _ out: inout [StrokePoint]) -> SIMD2<Double> {
        let pa = Self.at(a), pb = Self.at(b), d = pb - pa
        let len = Self.length(d), h = len.squareRoot()
        // Bézier handles: a third of each end's derivative over this knot interval, capped by the shorter chord at that
        // end (this one, or its neighbour).
        func handle(_ v: SIMD2<Double>, _ other: Double?) -> SIMD2<Double> {
            let e = v * h / 3, m = Self.length(e)
            let cap = minR(len, other ?? len) * maxHandlePerChord / 3
            return m > cap && m.isFinite ? e * cap / m : e
        }
        // A natural end's derivative is (3·chord − m)/2, m the other end's, so the curve's second derivative is zero
        // there: as handles (a third of each), (chord − other handle)/2.
        func natural(_ other: SIMD2<Double>) -> SIMD2<Double> { (d - other) / 2 }
        let s: SIMD2<Double>, e: SIMD2<Double>
        switch (startVel.map { handle($0, startChord) }, arriving.map { handle($0.v, $0.next) }) {
        case let (.some(x), .some(y)): (s, e) = (x, y)
        case let (.some(x), nil): (s, e) = (x, natural(x))
        case let (nil, .some(y)): (s, e) = (natural(y), y)
        case (nil, nil): (s, e) = (d / 3, d / 3)
        }
        let c1 = pa + s, c2 = pb - e
        // How far the handles sit off the chord: straight input stays a single straight piece.
        func off(_ c: SIMD2<Double>) -> Double { abs((c.x - pa.x) * d.y - (c.y - pa.y) * d.x) / len }
        let bend = maxR(off(c1), off(c2))
        let reach = Self.length(s) + Self.length(c2 - c1) + Self.length(e)
        let n = reach.isNaN ? 1 : Int(minR(maxR((reach / curveStepPx).rounded(.up), 1), Double(maxCurveSteps)))
        let arrive = e * 3 / h
        if bend.isNaN || bend <= 0.05 || n == 1 {
            out.append(b)
            return arrive
        }
        for i in 1..<n {
            let f = Double(i) / Double(n), g = 1 - f
            let (w0, w1, w2, w3) = (g * g * g, 3 * g * g * f, 3 * g * f * f, f * f * f)
            // Only the position follows the arc; pose and time run evenly from `a` to `b`, barrel rotation the shorter
            // way round, not back through 180° at 0°/360°.
            var q = lerpPoint(a, b, f)
            q.x = w0 * pa.x + w1 * c1.x + w2 * c2.x + w3 * pb.x
            q.y = w0 * pa.y + w1 * c1.y + w2 * c2.y + w3 * pb.y
            q.rotation = remEuclid(a.rotation + turnBetween(a.rotation, b.rotation) * Float(f), 360)
            out.append(q)
        }
        out.append(b)
        return arrive
    }
}
