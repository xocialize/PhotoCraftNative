// Port of photocraft-paint (crates/paint/src/dynamics.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// From input points to dabs: smoothing, brush pose, path walking (spacing, airbrush build-up) and
// the per-dab dynamics (shape, scattering, transfer, colour, texture depth). Everything is
// incremental (feed points in any chunking, get the same dabs) and deterministic: jitter comes
// from `PaintRNG` keyed by the stroke seed and the step/dab index.

import Foundation

/// Maximum pulled-string length at 100 % smoothing, in screen pixels: 150 px at 50 %, as measured in the reference
/// application (photocraft #11888).
public let maxStringPx: Double = 300
/// How far exponential smoothing moves the brush towards the pointer per pointer sample, by Smoothing amount, as
/// photocraft measured it in the reference application (5933b25db5) with pen samples 8, 16 and 32 ms apart: the same pull
/// at each, so it counts samples, not time. Between the measured amounts the pull is interpolated on a log scale; from
/// about 55 % on it stays at its floor.
private let smoothingPulls: [(amount: Double, pull: Double)] = [(0.01, 0.47), (0.03, 0.43), (0.05, 0.40), (0.10, 0.31), (0.25, 0.158),
                                                                (0.50, 0.066), (0.75, 0.05), (1.0, 0.05)]
/// While the pointer brings no new position, Stroke Catch-Up takes one more step towards it every this many
/// milliseconds (measured: 6 steps in a 320 ms hold, 13 in 600 ms).
public let catchUpStepMs: Double = 50
/// A mouse reports faster than the reference application reads it, and it reads the newest position about once a frame: a
/// mouse sample this soon (ms) after the last step only moves the target. Pen samples each take their step. With moves
/// 8 ms apart this reproduces the lags and the wobble damping measured with a mouse (photocraft #17732).
public let mouseSampleMs: Double = 16
/// Most catch-up steps one report takes (a pointer held for minutes has caught up long before).
private let maxCatchUpSteps: Double = 400

/// The fraction of the way to the pointer exponential smoothing moves per pointer sample at `amount` (see
/// `smoothingPulls`). At 0 (or NaN) it is 1: no smoothing.
public func smoothingPull(_ amount: Double) -> Double {
    if amount.isNaN || amount <= 0 { return 1 }
    let a = min(amount, 1)
    let first = smoothingPulls[0]
    if a <= first.amount { return first.pull }
    for (lo, hi) in zip(smoothingPulls, smoothingPulls.dropFirst()) where a <= hi.amount {
        return exp(log(lo.pull) + (log(hi.pull) - log(lo.pull)) * (a - lo.amount) / (hi.amount - lo.amount))
    }
    return smoothingPulls[smoothingPulls.count - 1].pull
}

/// From barrel rotation `a` to `b` the shorter way round, in degrees (-180...180).
func turnBetween(_ a: Float, _ b: Float) -> Float { remEuclid(b - a + 540, 360) - 180 }

/// The smoothed brush moved `f` of the way from `brush` towards the pointer `p`. Its pose (pressure, tilt, rotation,
/// wheel) moves with it, so the lagging brush paints with the pose the pen had along the way, not the pointer's newest
/// one: a fast stroke's lift would thin the brush while it still trails far behind (photocraft #5713). Time is the
/// pointer's.
func pulled(_ brush: StrokePoint, to p: StrokePoint, _ f: Double) -> StrokePoint {
    let ff = Float(f)
    return StrokePoint(x: brush.x + (p.x - brush.x) * f, y: brush.y + (p.y - brush.y) * f,
                       pressure: brush.pressure + (p.pressure - brush.pressure) * ff,
                       tiltX: brush.tiltX + (p.tiltX - brush.tiltX) * ff, tiltY: brush.tiltY + (p.tiltY - brush.tiltY) * ff,
                       rotation: remEuclid(brush.rotation + turnBetween(brush.rotation, p.rotation) * ff, 360),
                       wheel: brush.wheel + (p.wheel - brush.wheel) * ff, time: p.time,
                       pressurePresent: brush.pressurePresent || p.pressurePresent)
}

/// Does the brush's pose (pressure, tilt, rotation, wheel) differ from `p`'s by more than `eps`? A pen that only
/// changes pressure or tilt in place leaves the brush behind too (photocraft #7747).
func poseDiffers(_ brush: StrokePoint, _ p: StrokePoint, _ eps: Float) -> Bool {
    let dr = turnBetween(brush.rotation, p.rotation)
    return abs(p.pressure - brush.pressure) > eps || abs(p.tiltX - brush.tiltX) > eps || abs(p.tiltY - brush.tiltY) > eps
        || abs(dr) > eps || abs(p.wheel - brush.wheel) > eps
}

/// Most steps one distance-spaced segment emits: two far-apart points at a quarter-pixel spacing would otherwise be
/// billions of steps (photocraft #8957).
let maxDistanceStepsPerSegment = 1 << 20
/// Most steps one stroke emits in total, over all its segments and spacing modes; later ones are dropped (a real
/// stroke is orders of magnitude shorter; photocraft #11195).
let maxStepsPerStroke: UInt64 = 1 << 21
/// With Spacing unchecked, one dab per this many milliseconds of stroke time.
public let speedSpacingMs: Double = 8
/// Longest pixel-grid segment (in pixels) before falling back to distance spacing.
let maxGridSteps: Double = 1e7
/// Densest speed spacing, in pixels between dabs.
let minSpeedStep: Double = 0.5
/// Maximum airbrush catch-up dabs for one input segment.
let maxAirbrushDabsPerSegment = 512

@inline(__always) func lerpPoint(_ a: StrokePoint, _ b: StrokePoint, _ f: Double) -> StrokePoint {
    let ff = Float(f)
    return StrokePoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f,
                       pressure: a.pressure + (b.pressure - a.pressure) * ff,
                       tiltX: a.tiltX + (b.tiltX - a.tiltX) * ff, tiltY: a.tiltY + (b.tiltY - a.tiltY) * ff,
                       rotation: a.rotation + (b.rotation - a.rotation) * ff, wheel: a.wheel + (b.wheel - a.wheel) * ff,
                       time: a.time + (b.time - a.time) * f, pressurePresent: a.pressurePresent || b.pressurePresent)
}

// MARK: - Smoothing

/// Incremental stroke smoothing: exponential (with optional Stroke Catch-Up) or pulled string.
public struct Smoother: Sendable {
    var cfg: Smoothing
    var zoom: Double
    var pos: StrokePoint?
    var lastInput: StrokePoint?
    /// Has time passed between two input points? Then the stroke is timed, and a later point with no time since the
    /// last one moves the brush no further (not by the untimed pull; photocraft #12246).
    var timed = false
    /// Timed input: the pointer sample the brush steps towards. A sample's step goes towards the one before it, so the
    /// newest sample's step waits for the next report (measured: a released stroke ends one step short of where the last
    /// sample would have taken it).
    private var target: StrokePoint?
    /// Timed input: when the pointer last moved, and how many Stroke Catch-Up steps (`catchUpStepMs`) the brush has taken
    /// since.
    private var movedAt: Double = 0
    private var catchUpSteps: Double = 0
    /// Timed input: when the brush last took a sample's step (see `mouseSampleMs`).
    private var steppedAt: Double = 0

    /// `zoom` is the view zoom (only used with `adjustForZoom`).
    public init(_ cfg: Smoothing, zoom: Float) {
        self.cfg = cfg
        self.zoom = Double(maxR(zoom, 0.01))
    }

    var active: Bool { cfg.enabled && cfg.amount > 0 }

    /// Where smoothing has the brush now, once the stroke has begun (nil with smoothing off).
    var brushPosition: StrokePoint? { pos }

    /// The newest sample is where the brush heads next, and it moved just now.
    private mutating func aim(at p: StrokePoint, stepped: Bool) {
        target = p
        movedAt = p.time
        catchUpSteps = 0
        if stepped { steppedAt = p.time }
    }

    /// Feed one input point; appends the brush positions to paint through. A point without pen pressure
    /// (`StrokePoint.pressurePresent`) is a mouse sample.
    public mutating func push(_ p: StrokePoint, _ out: inout [StrokePoint]) {
        // A point without a position is dropped: kept, it would make every later smoothed position NaN.
        guard p.x.isFinite, p.y.isFinite else { return }
        let prevInput = lastInput
        lastInput = p
        if !active { out.append(p); return }
        guard let pos else {
            self.pos = p
            aim(at: p, stepped: true)
            out.append(p)
            return
        }
        let amount = Double(clampR(cfg.amount, 0, 1))
        if cfg.pulledString {
            var len = amount * maxStringPx
            if cfg.adjustForZoom { len /= zoom }
            let dx = p.x - pos.x, dy = p.y - pos.y
            let d = (dx * dx + dy * dy).squareRoot()
            if d > len {
                // With the pointer's own pose, unlike photocraft (#5713): how the reference application's string carries a
                // pen's pressure wasn't measured, and on a long string it would take hundreds of pixels to arrive.
                let k = (d - len) / d
                let np = p.with(x: pos.x + dx * k, y: pos.y + dy * k)
                self.pos = np
                out.append(np)
            }
            return
        }
        // Exponential, as measured in the reference application: each pointer sample moves the brush `smoothingPull` of
        // the way towards the sample before it, whatever the time between them, so a fast stroke lags by samples, not by
        // time. With Stroke Catch-Up, every `catchUpStepMs` without a new position takes one more step.
        let dt = prevInput.map { p.time - $0.time } ?? 0
        let still = prevInput.map { $0.x == p.x && $0.y == p.y } ?? false
        // Without Stroke Catch-Up the brush stops while the pointer pauses (Photoshop).
        if still && !cfg.catchUp { return }
        let hasTime = dt > 0 && dt.isFinite
        timed = timed || hasTime
        if !timed {
            // Input without timestamps was never measured: one step per point with the pull it always had. The newest
            // sample is the target, so the first timed step heads on from it.
            let cur = pulled(pos, to: p, 1 - minR(amount, 0.95))
            self.pos = cur
            out.append(cur)
            aim(at: p, stepped: true)
            return
        }
        // Every pen sample is a sample of its own: a canvas may stamp the samples of one frame with the frame's time. A
        // mouse move is a new sample once time has passed since the last move; the canvas repeats a held position every
        // frame while the brush catches up, and the next move can carry that repeat's time.
        let sinceMove = p.time - movedAt
        let isNew = still ? hasTime : p.pressurePresent || (sinceMove > 0 && sinceMove.isFinite)
        if !isNew {
            // No time passed: the same report as the last one, so its position is the newest sample without a step.
            if !still { target = p }
            return
        }
        let a = smoothingPull(amount)
        let towards = target ?? p
        // Stroke Catch-Up's steps for the time since the pointer last moved, towards where it was. At most
        // `maxCatchUpSteps` per report; the rest of a long gap is skipped, not owed, so a pointer held for minutes keeps
        // stepping (and an airbrush keeps building up).
        let since = sinceMove / catchUpStepMs
        let due = cfg.catchUp && since.isFinite ? maxR(since.rounded(.down), 0) : 0
        var cur = pos
        for _ in 0..<Int(minR(maxR(due - catchUpSteps, 0), maxCatchUpSteps)) {
            // A step taken while the pointer is held happens now: it carries this report's time, not the older sample's.
            cur = pulled(cur, to: towards, a)
            cur.time = p.time
            out.append(cur)
        }
        catchUpSteps = maxR(catchUpSteps, due)
        if still {
            // The pose may still change in place (photocraft #7747): the next step takes it along.
            target = p
        } else {
            let steps = p.pressurePresent || p.time - steppedAt >= mouseSampleMs
            if steps {
                cur = pulled(cur, to: towards, a)
                out.append(cur)
            }
            aim(at: p, stepped: steps)
        }
        self.pos = cur
    }

    /// Is Stroke Catch-Up still pulling the brush towards a pointer that has stopped?
    public var lagging: Bool {
        guard active && cfg.catchUp && !cfg.pulledString, let pos, let last = lastInput else { return false }
        return abs(pos.x - last.x) + abs(pos.y - last.y) > 0.01 || poseDiffers(pos, last, 1e-3)
    }

    /// The string between the brush and the pointer (brush, pointer) while smoothing holds the
    /// brush back from the last input point; nil when they coincide (or smoothing is off).
    public var string: (brush: SIMD2<Double>, pointer: SIMD2<Double>)? {
        guard let pos, let last = lastInput else { return nil }
        guard active && (pos.x != last.x || pos.y != last.y) else { return nil }
        return (SIMD2(pos.x, pos.y), SIMD2(last.x, last.y))
    }

    /// End of stroke: with Catch-Up On Stroke End the brush finishes at the last pointer position and pose. Not in
    /// Pulled String Mode: the brush stays the string's length behind the pointer (measured, photocraft #11888).
    public mutating func finish(_ out: inout [StrokePoint]) {
        if !active || !cfg.catchUpOnEnd || cfg.pulledString { return }
        if let pos, let last = lastInput, pos.x != last.x || pos.y != last.y || poseDiffers(pos, last, 0) {
            self.pos = last
            out.append(last)
        }
    }
}

/// Smooth a whole point list with the brush's smoothing settings.
public func smoothPoints(_ cfg: Smoothing, zoom: Float, _ pts: [StrokePoint]) -> [StrokePoint] {
    var s = Smoother(cfg, zoom: zoom)
    var out: [StrokePoint] = []
    out.reserveCapacity(pts.count)
    for p in pts { s.push(p, &out) }
    s.finish(&out)
    return out
}

// MARK: - Path walking

/// One spacing (or airbrush time) step along the path.
public struct StepInput: Sendable {
    public var point: StrokePoint
    /// Visual (counter-clockwise, y-up) direction of travel in radians.
    public var direction: Float
    public var initialDirection: Float
    /// Sequential step number (0 = first).
    public var step: UInt64
}

/// Walks a polyline and emits steps every `stepLen(point)` pixels, plus airbrush steps in time.
public struct PathWalker: Sendable {
    var last: StrokePoint?
    /// Path distance from `last` to the next step.
    var nextAt: Double = 0
    /// First point, emitted lazily once the initial direction is known.
    var pendingFirst: StrokePoint?
    /// Hold the first step until the path moves, so it has a direction. With Smoothing on, the press point can arrive
    /// twice before the path sets off (photocraft #35266).
    var aimFirst = false
    var initialDir: Float?
    var dir: Float = 0
    var step: UInt64 = 0
    /// Airbrush interval in ms (nil = off).
    var interval: Double?
    var timeAcc: Double = 0
    /// Speed spacing (Spacing unchecked): one step per this many ms of stroke time.
    var speed: Double?
    var speedAcc: Double = 0
    /// Pixel-grid stepping for small aliased tips: the dab-centre offset inside a pixel.
    var grid: Double?
    /// Step on the stroke's last point too, unless the last step was within this many pixels of it (photocraft
    /// `end_step_tolerance`, da6ea15bd6).
    var endTolerance: Double?
    /// Where the last step was, for `endTolerance`.
    var stepped: SIMD2<Double>?

    public init(buildUpIntervalMs: Double?) { interval = buildUpIntervalMs }

    /// Step pixel by pixel instead of by distance (a small aliased tip draws a clean 8-connected
    /// staircase, photocraft #2139). `offset` is 0.5 for odd tip diameters, 0 for even ones.
    public func pixelGrid(_ offset: Double) -> PathWalker {
        var w = self
        w.grid = offset
        return w
    }

    /// Space steps by stroke time instead of distance: faster movement spreads them out.
    public func speedSpacing(_ intervalMs: Double) -> PathWalker {
        var w = self
        w.speed = maxR(intervalMs, 0.1)
        return w
    }

    mutating func emit(_ point: StrokePoint, _ out: (StepInput) -> Void) {
        if step >= maxStepsPerStroke { return }
        let s = StepInput(point: point, direction: dir, initialDirection: initialDir ?? dir, step: step)
        step += 1
        stepped = SIMD2(point.x, point.y)
        out(s)
    }

    /// Emits the pixel steps from `a` to `p`; false (emitting nothing) when the span is not finite
    /// or implausibly long, so distance spacing takes over.
    mutating func gridSteps(_ a: StrokePoint, _ p: StrokePoint, _ offset: Double, _ out: (StepInput) -> Void) -> Bool {
        func cell(_ v: Double) -> Double { offset > 0 ? v.rounded(.down) : v.rounded() }
        let x0 = cell(a.x), y0 = cell(a.y)
        let dx = cell(p.x) - x0, dy = cell(p.y) - y0
        let n = maxR(abs(dx), abs(dy))
        if !n.isFinite || n > maxGridSteps { return false }
        let steps = asU64(n)
        if steps >= 1 {
            for i in 1...steps {
                let fi = Double(i)
                var q = lerpPoint(a, p, fi / n)
                q.x = x0 + (dx * fi / n).rounded() + offset
                q.y = y0 + (dy * fi / n).rounded() + offset
                emit(q, out)
            }
        }
        return true
    }

    public mutating func push(_ p: StrokePoint, stepLen: (StrokePoint) -> Double, out: (StepInput) -> Void) {
        push(p, stepLenAfter: { q, _ in stepLen(q) }, out: out)
    }

    /// `push`, with a step length that also takes the index of the step before the gap, the first one's being zero
    /// (Size Fade; photocraft #17311).
    mutating func push(_ p: StrokePoint, stepLenAfter stepLen: (StrokePoint, UInt64) -> Double, out: (StepInput) -> Void) {
        guard let a = last else {
            last = p
            pendingFirst = p
            nextAt = stepLen(p, 0)
            return
        }
        let dx = p.x - a.x, dy = p.y - a.y
        let len = (dx * dx + dy * dy).squareRoot()
        if len > 1e-9 {
            dir = Float(atan2(-dy, dx))
            if initialDir == nil { initialDir = dir }
        }
        if let f = pendingFirst, !aimFirst || initialDir != nil {
            pendingFirst = nil
            emit(f, out)
        }
        if len > 1e-9 {
            // Speed spacing needs the segment's duration; without timestamps the segment is spaced
            // by distance instead.
            let dt = p.time - a.time
            if let iv = speed, dt > 0 && dt.isFinite {
                speedAcc += dt
                let maxN = asUsize(maxR((len / minSpeedStep).rounded(.up), 1))
                var n = 0
                while speedAcc >= iv && n < maxN && step < maxStepsPerStroke {
                    speedAcc -= iv
                    let f = clampR((dt - speedAcc) / dt, 0, 1)
                    emit(lerpPoint(a, p, f), out)
                    n += 1
                }
                if n == maxN { speedAcc = remEuclid(speedAcc, iv) }
            } else {
                var done = false
                if let g = grid { done = gridSteps(a, p, g, out) }
                if !done {
                    var emitted = 0
                    while nextAt <= len + 1e-9 && emitted < maxDistanceStepsPerSegment && step < maxStepsPerStroke {
                        let q = lerpPoint(a, p, minR(nextAt / len, 1))
                        emit(q, out)
                        nextAt += maxR(stepLen(q, step - min(step, 1)), 0.25)
                        emitted += 1
                    }
                    // Cut short: the rest of the segment is skipped and spacing restarts at its end; only when the cap
                    // held back a step still due, so a segment that ends right at the cap keeps its carry-over.
                    let cutShort = emitted == maxDistanceStepsPerSegment && nextAt <= len + 1e-9
                    nextAt = cutShort ? maxR(stepLen(p, step - min(step, 1)), 0.25) : nextAt - len
                }
            }
        }
        if let iv = interval {
            let dt = p.time - a.time
            if dt > 0 && dt.isFinite {
                if dt > iv * Double(maxAirbrushDabsPerSegment) {
                    // A stalled or hostile timestamp must not replay an arbitrarily long backlog.
                    timeAcc = 0
                    emit(p, out)
                    last = p
                    return
                }
                timeAcc += dt
                var n = 0
                while timeAcc >= iv && n < maxAirbrushDabsPerSegment {
                    timeAcc -= iv
                    let f = clampR((dt - timeAcc) / dt, 0, 1)
                    emit(lerpPoint(a, p, f), out)
                    n += 1
                }
            }
        }
        last = p
    }

    public mutating func finish(_ out: (StepInput) -> Void) {
        if let f = pendingFirst {
            pendingFirst = nil
            emit(f, out)
        }
        if let last, let tolerance = endTolerance, stepped.map({ hypot(last.x - $0.x, last.y - $0.y) > tolerance }) ?? true {
            emit(last, out)
        }
    }
}

// MARK: - Dynamics

/// Scalar control value in 0…1.
public func controlValue(_ c: Control, _ fadeSteps: UInt32, _ s: StepInput) -> Float {
    let p = s.point
    switch c {
    case .off, .initialDirection, .direction: return 1
    case .fade: return 1 - minR(Float(s.step) / Float(max(fadeSteps, 1)), 1)
    case .penPressure: return clampR(p.pressure, 0, 1)
    // Upright pen = 1, flat pen = 0 (a mouse reports no tilt, so paints at full value).
    case .penTilt: return 1 - clampR(hypotf(p.tiltX, p.tiltY) / 90, 0, 1)
    case .stylusWheel: return clampR(p.wheel, 0, 1)
    case .rotation: return remEuclid(p.rotation, 360) / 360
    }
}

/// Angle contributed by a control, in degrees (counter-clockwise).
public func controlAngle(_ c: Control, _ fadeSteps: UInt32, _ s: StepInput) -> Float {
    let p = s.point
    switch c {
    case .off: return 0
    case .fade: return 360 * minR(Float(s.step) / Float(max(fadeSteps, 1)), 1)
    case .penPressure: return 360 * clampR(p.pressure, 0, 1)
    case .penTilt: return (p.tiltX == 0 && p.tiltY == 0) ? 0 : toDegrees(atan2f(-p.tiltY, p.tiltX))
    case .stylusWheel: return 360 * clampR(p.wheel, 0, 1)
    case .rotation: return p.rotation
    case .initialDirection: return toDegrees(s.initialDirection)
    case .direction: return toDegrees(s.direction)
    }
}

/// A 0…1 multiplier from a dynamic: control lerps from `minimum` to 1, jitter reduces randomly,
/// never below `minimum`.
func scalar(_ d: Dynamic, _ s: StepInput, _ r: Float) -> Float {
    if !d.isActive { return 1 }
    let mn = clampR(d.minimum, 0, 1)
    let cv = controlValue(d.control, d.fadeSteps, s)
    let v = (mn + (1 - mn) * cv) * (1 - clampR(d.jitter, 0, 1) * r)
    return maxR(v, mn)
}

func rgbToHSV(_ c: SIMD3<Float>) -> SIMD3<Float> {
    let mx = maxR(maxR(c.x, c.y), c.z)
    let mn = minR(minR(c.x, c.y), c.z)
    let d = mx - mn
    let h: Float
    if d <= 0 {
        h = 0
    } else if mx == c.x {
        h = remEuclid((c.y - c.z) / d, 6) / 6
    } else if mx == c.y {
        h = ((c.z - c.x) / d + 2) / 6
    } else {
        h = ((c.x - c.y) / d + 4) / 6
    }
    return SIMD3(h, mx > 0 ? d / mx : 0, mx)
}

func hsvToRGB(_ h: Float, _ s: Float, _ v: Float) -> SIMD3<Float> {
    let h6 = remEuclid(h, 1) * 6
    let i = h6.rounded(.down)
    let f = h6 - i
    let p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
    switch asI32(i) {
    case 0: return SIMD3(v, t, p)
    case 1: return SIMD3(q, v, p)
    case 2: return SIMD3(p, v, t)
    case 3: return SIMD3(p, q, v)
    case 4: return SIMD3(t, p, v)
    default: return SIMD3(v, p, q)
    }
}

/// Colour Dynamics for one dab (or once per stroke, with `index = 0`).
public func dynamicColor(_ b: BrushSettings, _ s: StepInput, seed: UInt64, index: UInt64) -> SIMD4<Float> {
    let cd = b.colorDynamics
    let fg = b.color, bg = b.background
    func r(_ st: UInt64) -> Float { PaintRNG.rand01(seed, index, st) }
    let base: Float = cd.fgBg.control != .off ? 1 - controlValue(cd.fgBg.control, cd.fgBg.fadeSteps, s) : 0
    let t = clampR(base + (1 - base) * clampR(cd.fgBg.jitter, 0, 1) * r(PaintRNG.Stream.fgBg), 0, 1)
    let rgb = SIMD3(fg.x + (bg.x - fg.x) * t, fg.y + (bg.y - fg.y) * t, fg.z + (bg.z - fg.z) * t)
    var hsv = rgbToHSV(rgb)
    hsv.x += PaintRNG.randSigned(seed, index, PaintRNG.Stream.hue) * clampR(cd.hueJitter, 0, 1) * 0.5
    var sat = clampR(hsv.y + PaintRNG.randSigned(seed, index, PaintRNG.Stream.sat) * clampR(cd.saturationJitter, 0, 1), 0, 1)
    let pu = clampR(cd.purity, -1, 1)
    sat = pu >= 0 ? sat + (1 - sat) * pu : sat * (1 + pu)
    let v = clampR(hsv.z + PaintRNG.randSigned(seed, index, PaintRNG.Stream.bright) * clampR(cd.brightnessJitter, 0, 1), 0, 1)
    let o = hsvToRGB(hsv.x, sat, v)
    return SIMD4(o.x, o.y, o.z, fg.w + (bg.w - fg.w) * t)
}

/// Base (pre-jitter) diameter at a step: size × size control (pressure etc.). Drives spacing.
public func baseDiameter(_ b: BrushSettings, _ s: StepInput) -> Float {
    let sd = b.shapeDynamics
    var f: Float = 1
    if sd.enabled && sd.size.control != .off {
        let mn = clampR(sd.size.minimum, 0, 1)
        f = mn + (1 - mn) * controlValue(sd.size.control, sd.size.fadeSteps, s)
    } else if b.pressureSize {
        f = clampR(s.point.pressure, 0, 1)
    }
    return b.size * f
}

/// Builds the primary dabs of a step (Shape Dynamics, Scattering, Transfer, Color, Texture depth).
public struct DabBuilder: Sendable {
    public var brush: BrushSettings
    public var seed: UInt64
    /// Per-stroke colour (Color Dynamics with per-tip off), computed at the first step.
    var strokeColor: SIMD4<Float>?
    var nextIndex: UInt64 = 0
    /// A tool's own distance between dabs, in pixels, in place of the brush's Spacing (`Smudge.step`).
    let every: Double?

    public init(_ brush: BrushSettings, every: Double? = nil) {
        self.brush = brush
        self.seed = brush.seed
        self.every = every
    }

    public func stepLen(_ p: StrokePoint) -> Double { stepLen(p, after: 0) }

    /// Distance after the dab of step `step` at `p`: its diameter before jitter, Size Fade included, times the spacing.
    /// A flattened tip is spaced by its short axis, whichever way it points, so its dabs still overlap (photocraft
    /// #17310). The Block's square ignores roundness, and so does Spacing unchecked, which falls back to distance where
    /// a segment has no usable timestamps.
    func stepLen(_ p: StrokePoint, after step: UInt64) -> Double {
        if let every { return every }
        let s = StepInput(point: p, direction: 0, initialDirection: 0, step: step)
        let d = maxR(baseDiameter(brush, s), 1)
        let across = !brush.spacingEnabled || (brush.aliased && brush.square) ? d : d * clampR(brush.roundness, 0.01, 1)
        return maxR(Double(across * maxR(brush.spacing, 0.01)), 0.5)
    }

    public mutating func build(_ s: StepInput, _ out: inout [Dab]) {
        let b = brush
        let seed = self.seed
        let sd = b.shapeDynamics
        let sc = b.scattering
        let count: UInt32
        if sc.enabled {
            let n = Float(min(max(sc.count, 1), 16))
            let k = scalar(sc.countJitter, s, PaintRNG.rand01(seed, s.step, PaintRNG.Stream.count))
            count = min(max(asU32((n * k).rounded()), 1), 16)
        } else {
            count = 1
        }
        let baseD = baseDiameter(b, s)
        // A Size Fade that reaches zero ends the stroke; pressure, jitter and other fades keep their floors (photocraft
        // #17312).
        if sd.enabled, sd.size.control == .fade, sd.size.minimum <= 0, baseD <= 0 { return }
        for _ in 0..<count {
            let i = nextIndex
            nextIndex += 1
            func r(_ st: UInt64) -> Float { PaintRNG.rand01(seed, i, st) }
            // Shape.
            var diameter = baseD
            var angle = b.angle
            var roundness = clampR(b.roundness, 0.01, 1)
            var fx = b.flipX, fy = b.flipY
            if sd.enabled {
                if sd.size.jitter > 0 {
                    let mn = clampR(sd.size.minimum, 0, 1)
                    let f = maxR(1 - clampR(sd.size.jitter, 0, 1) * r(PaintRNG.Stream.size), mn)
                    diameter *= f
                }
                angle += controlAngle(sd.angle.control, sd.angle.fadeSteps, s)
                    + PaintRNG.randSigned(seed, i, PaintRNG.Stream.angle) * clampR(sd.angle.jitter, 0, 1) * 180
                roundness = clampR(roundness * scalar(sd.roundness, s, r(PaintRNG.Stream.roundness)), 0.01, 1)
                if sd.flipXJitter && r(PaintRNG.Stream.flipX) < 0.5 { fx.toggle() }
                if sd.flipYJitter && r(PaintRNG.Stream.flipY) < 0.5 { fy.toggle() }
            }
            // Tilt Scale and Brush Projection (Shape Dynamics).
            var projAngle: Float = 0, projScale: Float = 1
            if sd.enabled {
                let tilt = clampR(hypotf(s.point.tiltX, s.point.tiltY), 0, 90)
                if sd.size.control == .penTilt && sd.tiltScale > 0 {
                    let k = 1 - clampR(sd.tiltScale, 0, 2) * 0.5 * tilt / 90
                    roundness = clampR(roundness * k, 0.01, 1)
                }
                if sd.brushProjection {
                    angle += s.point.rotation
                    if tilt > 0 {
                        projAngle = atan2f(-s.point.tiltY, s.point.tiltX)
                        projScale = maxR(cosf(toRadians(tilt)), 0.05)
                    }
                }
            }
            let radius = maxR(diameter / 2, 0.5)
            // Scatter.
            var c = PaintPoint(s.point.x, s.point.y)
            if sc.enabled && sc.scatter.jitter > 0 {
                let cv = controlValue(sc.scatter.control, sc.scatter.fadeSteps, s)
                let amt = Double(sc.scatter.jitter * cv * radius)
                let ox = Double(PaintRNG.randSigned(seed, i, PaintRNG.Stream.scatterX)) * amt
                let oy = Double(PaintRNG.randSigned(seed, i, PaintRNG.Stream.scatterY)) * amt
                if sc.bothAxes {
                    c.x += ox
                    c.y += oy
                } else {
                    // Perpendicular to the direction of travel (y-down image space).
                    let dx = Double(cosf(s.direction)), dy = -Double(sinf(s.direction))
                    c.x += -dy * ox
                    c.y += dx * ox
                }
            }
            // Transfer.
            let tr = b.transfer
            var opacity: Float = 1, flow = b.flow
            if tr.enabled {
                opacity = scalar(tr.opacity, s, r(PaintRNG.Stream.opacity))
                flow *= scalar(tr.flow, s, r(PaintRNG.Stream.flow))
            }
            let wet: Float, mix: Float
            if tr.enabled {
                wet = scalar(tr.wetness, s, r(PaintRNG.Stream.wet))
                mix = scalar(tr.mix, s, r(PaintRNG.Stream.mix))
            } else {
                wet = 1; mix = 1
            }
            if b.pressureOpacity && !(tr.enabled && tr.opacity.control != .off) {
                opacity *= clampR(s.point.pressure, 0, 1)
            }
            // Colour.
            let color: SIMD4<Float>
            if b.colorDynamics.enabled {
                if b.colorDynamics.perTip {
                    color = dynamicColor(b, s, seed: seed, index: i)
                } else {
                    if strokeColor == nil { strokeColor = dynamicColor(b, s, seed: seed, index: 0) }
                    color = strokeColor!
                }
            } else {
                color = b.color
            }
            // Texture depth (per tip).
            let tx = b.texture
            let depth = (tx.enabled && tx.eachTip)
                ? clampR(tx.depth, 0, 1) * scalar(tx.depthJitter, s, r(PaintRNG.Stream.depth))
                : clampR(tx.depth, 0, 1)
            out.append(Dab(center: c, radius: radius, alpha: clampR(flow, 0, 1), angle: toRadians(angle), roundness: roundness,
                           flipX: fx, flipY: fy, opacity: clampR(opacity, 0, 1), color: color, depth: depth, index: i,
                           projAngle: projAngle, projScale: projScale, wet: wet, mix: mix))
        }
    }
}

/// Builds Dual Brush dabs (the second tip: size, spacing, scatter, count, flip).
public struct DualBuilder: Sendable {
    public var brush: BrushSettings
    var nextIndex: UInt64 = 0

    public init(_ brush: BrushSettings) { self.brush = brush }

    public func stepLen(_ p: StrokePoint) -> Double {
        let d = brush.dualBrush
        return maxR(Double(maxR(d.size, 1) * maxR(d.spacing, 0.01)), 0.5)
    }

    public mutating func build(_ s: StepInput, _ out: inout [Dab]) {
        let d = brush.dualBrush
        let seed = brush.seed ^ 0xD0A1
        for _ in 0..<min(max(d.count, 1), 16) {
            let i = nextIndex
            nextIndex += 1
            let radius = maxR(d.size / 2, 0.5)
            let amt = Double(d.scatter * radius)
            let ox = Double(PaintRNG.randSigned(seed, i, PaintRNG.Stream.dualX)) * amt
            let oy = Double(PaintRNG.randSigned(seed, i, PaintRNG.Stream.dualY)) * amt
            var c = PaintPoint(s.point.x, s.point.y)
            if d.bothAxes {
                c.x += ox
                c.y += oy
            } else {
                let dx = Double(cosf(s.direction)), dy = -Double(sinf(s.direction))
                c.x += -dy * ox
                c.y += dx * ox
            }
            let flip = d.flip && PaintRNG.rand01(seed, i, PaintRNG.Stream.dualFlip) < 0.5
            out.append(Dab(center: c, radius: radius, alpha: 1, angle: toRadians(d.angle), roundness: clampR(d.roundness, 0.01, 1),
                           flipX: flip, flipY: false, opacity: 1, color: SIMD4(0, 0, 0, 1), depth: 1, index: i))
        }
    }
}

/// Apply Brush Pose to an input point.
public func applyPose(_ b: BrushSettings, _ p0: StrokePoint) -> StrokePoint {
    var p = p0
    let pose = b.pose
    if pose.enabled {
        if pose.overrideTilt { p.tiltX = pose.tiltX; p.tiltY = pose.tiltY }
        if pose.overrideRotation { p.rotation = pose.rotation }
        if pose.overridePressure { p.pressure = pose.pressure }
    }
    return p
}

/// Incremental dab generation for a whole brush (primary and optional dual dabs).
public struct DabGenerator: Sendable {
    var smoother: Smoother
    /// Rounds the corners of the smoothed path while Smoothing is on (see `CornerCurve`).
    var curve: CornerCurve?
    /// Where the last input point was, so a held pointer (the same point again) is known.
    var lastInput: SIMD2<Double>?
    var walker: PathWalker
    var dualWalker: PathWalker?
    public private(set) var builder: DabBuilder
    var dual: DualBuilder?

    /// `every`: a tool's own distance between dabs, in pixels, in place of the brush's Spacing (`Smudge.step`).
    public init(brush brush0: BrushSettings, zoom: Float, every: Double? = nil) {
        let brush = brush0.boundedForRender()
        let interval: Double? = brush.buildUp ? 1000 / Double(clampR(brush.buildUpRate, 0.1, 1000)) : nil
        let dualOn = brush.dualBrush.enabled
        var walker = brush.spacingEnabled ? PathWalker(buildUpIntervalMs: interval)
            : PathWalker(buildUpIntervalMs: interval).speedSpacing(speedSpacingMs)
        // A small aliased tip whose dabs are at most a pixel apart steps pixel by pixel (#2139).
        if brush.aliased && every ?? Double(brush.size * maxR(brush.spacing, 0.01)) <= 1 {
            walker = walker.pixelGrid(Double(gridCenter(0, 0, brush.size).0))
        }
        // Build-up lays dabs in time from the press on, before there is a direction, as in the reference.
        let angle = brush.shapeDynamics.angle.control
        walker.aimFirst = brush.shapeDynamics.enabled && (angle == .direction || angle == .initialDirection) && brush.smoothing.enabled
            && interval == nil
        smoother = Smoother(brush.smoothing, zoom: zoom)
        // Not in Pulled String Mode, whose rounding wasn't measured: its strokes stay as they were.
        if brush.smoothing.enabled && !(smoother.active && brush.smoothing.pulledString) {
            curve = CornerCurve(maxGapMs: interval.map { $0 * Double(maxAirbrushDabsPerSegment) }, straightAtFlips: smoother.active)
        }
        self.walker = walker
        dualWalker = dualOn ? PathWalker(buildUpIntervalMs: nil) : nil
        builder = DabBuilder(brush, every: every)
        dual = dualOn ? DualBuilder(brush) : nil
    }

    /// Lay a dab where the stroke ends, if the spacing stopped short of it. A dab within 1/256 px counts as there, or the
    /// rounding of a screen position would lay a second one on top (photocraft `with_endpoint_dab`).
    func withEndpointDab() -> DabGenerator {
        var g = self
        g.walker.endTolerance = 1.0 / 256
        return g
    }

    /// Does the stroke change with time while the pointer is held still (airbrush Build-up, or
    /// smoothing still catching up)? The canvas then keeps feeding it the held point.
    public var wantsTime: Bool { walker.interval != nil || smoother.lagging }

    /// See `Smoother.string`.
    public var smoothingString: (brush: SIMD2<Double>, pointer: SIMD2<Double>)? { smoother.string }

    mutating func walk(_ pts: [StrokePoint], _ dabs: inout [Dab], _ dual: inout [Dab]) {
        var steps: [StepInput] = []
        let b = builder
        for p0 in pts {
            let p = applyPose(b.brush, p0)
            steps.removeAll(keepingCapacity: true)
            walker.push(p, stepLenAfter: { b.stepLen($0, after: $1) }, out: { steps.append($0) })
            for s in steps { builder.build(s, &dabs) }
            if dualWalker != nil, let db = self.dual {
                steps.removeAll(keepingCapacity: true)
                dualWalker!.push(p, stepLen: { db.stepLen($0) }, out: { steps.append($0) })
                for s in steps { self.dual!.build(s, &dual) }
            }
        }
    }

    /// Feed one input point through the smoother and then the corner curve.
    private mutating func smooth(_ p: StrokePoint, _ sm: inout [StrokePoint]) {
        guard curve != nil else {
            smoother.push(p, &sm)
            return
        }
        var positions: [StrokePoint] = []
        smoother.push(p, &positions)
        for q in positions { curve!.push(q, &sm) }
        // A held pointer draws the arc that waits for the next point, also when the smoother has no step to add.
        guard p.x.isFinite, p.y.isFinite else { return }
        let at = SIMD2(p.x, p.y)
        if lastInput == at { curve!.finish(&sm) }
        lastInput = at
    }

    /// Smoothing that holds the brush still (a paused pointer without Stroke Catch-Up, a slack string) gives the walker
    /// nothing, so Build-up would see no time pass. The brush stays where it is, and the time still elapses there.
    private mutating func rest(at p: StrokePoint, held: Bool, emitted: Bool, _ sm: inout [StrokePoint]) {
        guard walker.interval != nil, p.time.isFinite, p.x.isFinite, p.y.isFinite, var brush = smoother.brushPosition else { return }
        brush.time = p.time
        guard curve != nil else {
            if !emitted { sm.append(brush) }
            return
        }
        // A waiting arc carries the time once the next point draws it: a rest here would cut it to a chord. A held
        // pointer's arc is drawn already, with the older sample's time, so the rest still has to follow it.
        if curve!.pending || (emitted && !(held && (sm.last.map { $0.time < p.time } ?? false))) { return }
        curve!.push(brush, &sm)
        curve!.finish(&sm)
    }

    /// Feed input points; appends the new primary and dual dabs.
    public mutating func push(_ pts: [StrokePoint], _ dabs: inout [Dab], _ dual: inout [Dab]) {
        var sm: [StrokePoint] = []
        sm.reserveCapacity(pts.count)
        for p in pts {
            let before = sm.count, held = lastInput == SIMD2(p.x, p.y)
            smooth(p, &sm)
            rest(at: p, held: held, emitted: sm.count > before, &sm)
        }
        walk(sm, &dabs, &dual)
    }

    /// End of stroke.
    public mutating func finish(_ dabs: inout [Dab], _ dual: inout [Dab]) {
        var sm: [StrokePoint] = []
        if curve != nil {
            var positions: [StrokePoint] = []
            smoother.finish(&positions)
            for q in positions { curve!.push(q, &sm) }
            curve!.finish(&sm)
        } else {
            smoother.finish(&sm)
        }
        walk(sm, &dabs, &dual)
        var steps: [StepInput] = []
        walker.finish { steps.append($0) }
        for s in steps { builder.build(s, &dabs) }
        if dualWalker != nil, self.dual != nil {
            steps.removeAll()
            dualWalker!.finish { steps.append($0) }
            for s in steps { self.dual!.build(s, &dual) }
        }
    }
}
