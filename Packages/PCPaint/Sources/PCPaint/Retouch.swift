// Port of photocraft-paint (crates/paint/src/retouch.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// Generic dab-driven stroke machinery for the retouching tools (Clone Stamp, Healing Brush, Spot
// Healing, Dodge/Burn/Sponge, Blur/Sharpen, Smudge, History Brush). Two stroke shapes cover every
// retouching tool:
//
// * Accumulate, then composite (`strokeCoverage` + `applyCoverage`): the stroke's dabs build up
//   one coverage map (flow builds up, capped at 1), and a *paint image* computed once from the
//   pre-stroke state (a cloned source, a healed patch, an earlier history state…) is composited
//   through it at the stroke's opacity. Pixels painted earlier in the same stroke are never
//   re-sampled.
// * Sequential dabs (`applyDabStroke`): each dab edits a working copy in place (so dab n sees the
//   result of dab n − 1, as Dodge, Blur or Smudge need), and the finished working copy is mixed
//   back at the stroke's opacity.
//
// All pixel data here is the surface's native channels as normalised Float (any depth, any colour
// model); colour-space-specific work happens in the callbacks.

import Dispatch
import PCFoundation

/// The box a stroke's points span, grown as a live stroke is pushed to (photocraft `PointBounds`).
public struct PointBounds: Sendable {
    var x0 = Double.infinity, y0 = Double.infinity, x1 = -Double.infinity, y1 = -Double.infinity

    public init() {}

    public mutating func add(_ points: [StrokePoint]) {
        for p in points {
            x0 = Double.minimum(x0, p.x); y0 = Double.minimum(y0, p.y)
            x1 = Double.maximum(x1, p.x); y1 = Double.maximum(y1, p.y)
        }
    }

    /// Pixels in the box with `pad` added on every side; `UInt64.max` for more than that holds, 0 without points.
    public func pixels(grownBy pad: Double) -> UInt64 {
        func side(_ lo: Double, _ hi: Double) -> UInt64 {
            let v = Double.maximum(hi - lo + 2 * pad, 0).rounded(.up)
            return v < 1.8e19 ? UInt64(v) : .max
        }
        if !(x0 <= x1 && y0 <= y1) { return 0 }
        let (area, over) = side(x0, x1).multipliedReportingOverflow(by: side(y0, y1))
        return over ? .max : area
    }
}

/// A rectangle of native-channel pixels (`rect.width × rect.height × ch` floats, row-major).
public struct Region: Equatable, Sendable {
    public var rect: PixelRect
    public var ch: Int
    public var data: [Float]

    /// A zeroed region.
    public init(rect: PixelRect, ch: Int) {
        self.rect = rect; self.ch = ch
        data = [Float](repeating: 0, count: rect.area * ch)
    }

    public init(rect: PixelRect, ch: Int, data: [Float]) {
        self.rect = rect; self.ch = ch; self.data = data
    }

    /// Read `rect` from a surface.
    public static func read(_ s: Surface, _ rect: PixelRect) -> Region {
        Region(rect: rect, ch: s.channels, data: rect.isEmpty ? [] : s.readRegion(rect))
    }

    public var width: Int { rect.width }
    public var height: Int { rect.height }

    /// Pixel index of document coordinate (x, y) (must lie inside `rect`).
    @inline(__always) public func index(_ x: Int32, _ y: Int32) -> Int { Int(y - rect.y0) * width + Int(x - rect.x0) }

    public func px(_ x: Int32, _ y: Int32) -> ArraySlice<Float> {
        let i = index(x, y) * ch
        return data[i..<i + ch]
    }

    /// Mutable access to one pixel's channels.
    @inline(__always) public mutating func withPixel<R>(_ x: Int32, _ y: Int32, _ body: (UnsafeMutableBufferPointer<Float>) -> R) -> R {
        let i = index(x, y) * ch
        let n = ch
        return data.withUnsafeMutableBufferPointer { body(UnsafeMutableBufferPointer(rebasing: $0[i..<i + n])) }
    }

    /// Copy of the sub-rectangle `r` (clipped to this region).
    public func crop(_ r0: PixelRect) -> Region {
        let r = r0.intersect(rect)
        var out = Region(rect: r, ch: ch)
        let w = r.width, n = ch
        if r.isEmpty { return out }
        for y in r.y0..<r.y1 {
            let s = index(r.x0, y) * n
            let d = Int(y - r.y0) * w * n
            for i in 0..<(w * n) { out.data[d + i] = data[s + i] }
        }
        return out
    }

    /// Write this region into a surface.
    public func write(_ s: inout Surface) {
        var d = data
        s.writeRegionSafe(rect, &d)
    }
}

/// One dab's footprint: coverage (hardness falloff × dab alpha) over its bounding rectangle.
public struct Footprint: Equatable, Sendable {
    public var dab: Dab
    /// Position of the dab in the stroke (0 = first).
    public var index: Int
    public var rect: PixelRect
    /// `rect.width × rect.height` coverage values in 0…1 (already multiplied by flow/pressure).
    public var cov: [Float]

    @inline(__always) public func at(_ x: Int32, _ y: Int32) -> Float {
        cov[Int(y - rect.y0) * rect.width + Int(x - rect.x0)]
    }
}

public enum Retouch {
    /// Bounding rectangle of a dab (1 px of slack included); without `hardness`, of the widest tip its size can have.
    public static func dabRect(_ d: Dab, hardness: Float = 0) -> PixelRect {
        rectAround(d, d.radius.isFinite ? RoundTip(radius: d.radius, hardness: hardness).reach : d.radius)
    }

    /// Rasterise one dab's coverage (round tip).
    public static func footprint(_ d: Dab, index: Int, hardness: Float) -> Footprint {
        let rect = dabRect(d, hardness: hardness)
        var cov = [Float](repeating: 0, count: rect.area)
        if !rect.isEmpty {
            var round = d
            round.roundness = 1
            cov.withUnsafeMutableBufferPointer { rasterizeRound(round, rect, $0, hardness, false) }
        }
        return Footprint(dab: d, index: index, rect: rect, cov: cov)
    }

    /// Union of the dabs' rectangles.
    public static func strokeBounds(_ ds: [Dab], hardness: Float = 0) -> PixelRect { ds.reduce(.empty) { $0.union(dabRect($1, hardness: hardness)) } }

    /// Accumulated coverage of a whole stroke: dabs build up (`c ← c + d·(ceil − c)`), capped at each
    /// dab's opacity ceiling; stroke-level masks (dual brush, texture) applied. Returns the stroke
    /// bounds and `width × height` coverage values. Uses the full brush engine.
    ///
    /// The buffer covers the box around the whole stroke, whatever the brush touches of it. For a stroke that comes
    /// from outside, use the form with `maxPixels`.
    public static func strokeCoverage(_ stroke: Stroke) -> (PixelRect, [Float]) {
        var r = StrokeRenderer(stroke.brush, format: nil, zoom: 1)
        r.push(stroke.points)
        r.finish()
        return r.denseCoverage()
    }

    /// The most pixels the box around a stroke may hold where a tool needs all of it at once (8192², so a stroke
    /// corner to corner across a 24–36 MP canvas fits; photocraft `MAX_STROKE_PIXELS`).
    public static let maxStrokePixels: UInt64 = 67_108_864

    /// `strokeCoverage`, or nil when the box around the stroke holds more than `maxPixels` (photocraft
    /// `stroke_coverage_within`, #4961, #8707).
    public static func strokeCoverage(_ stroke: Stroke, maxPixels: UInt64) -> (PixelRect, [Float])? {
        renderedStroke(stroke, maxPixels: maxPixels)?.denseCoverage()
    }

    /// The whole stroke's coverage tiles, or nil when the box around them holds more than `maxPixels`. The points are
    /// checked before anything is drawn, as a stroke across the accepted coordinate range fills gigabytes of tiles;
    /// the box itself is read once tips, dynamics and scattering have placed every dab.
    public static func renderedStroke(_ stroke: Stroke, maxPixels: UInt64) -> StrokeRenderer? {
        if pointsExtent(stroke) > maxPixels { return nil }
        var r = StrokeRenderer(stroke.brush, format: nil, zoom: 1)
        r.push(stroke.points)
        r.finish()
        return pixels(r.bounds) > maxPixels ? nil : r
    }

    /// Pixels in the box the stroke's points span, grown by the radius the renderer draws at (never under half a pixel):
    /// what the stroke covers at least, but for a few radii of scatter (photocraft `points_extent`).
    static func pointsExtent(_ stroke: Stroke) -> UInt64 {
        var box = PointBounds()
        box.add(stroke.points.filter { $0.x.isFinite && $0.y.isFinite })
        return box.pixels(grownBy: Double.maximum(Double(stroke.brush.size) / 2, 0.5))
    }

    @inline(__always) static func pixels(_ r: PixelRect) -> UInt64 { UInt64(r.width) * UInt64(r.height) }

    /// Composite a paint image through a coverage map onto `target`. `paint` must cover `rect`;
    /// `cov` has one value per pixel of `rect`. The per-pixel weight is `cov × opacity × selection`.
    /// Non-normal blend modes composite in straight RGBA (W3C formula). With `replace` (the History Brush, photocraft
    /// #14701), Normal mode mixes the paint in at the weight, alpha included, so a transparent paint pixel clears what
    /// is there; other modes, locked transparency and targets without alpha composite as usual.
    @discardableResult
    public static func applyCoverage(_ target: inout Surface, rect: PixelRect, cov: [Float], opacity: Float, selection: Surface?,
                                     lockTransparency: Bool, paint: Region, blend: BlendMode, replace: Bool = false) -> PixelRect {
        if rect.isEmpty { return .empty }
        let fmt = target.format
        let n = fmt.channels
        var region = target.readRegion(rect)
        let w = rect.width
        let a = alphaIndex(fmt)
        let sel = selection.map { $0.readChannel0(rect) }
        var enc = [Float](repeating: 0, count: 8)
        region.withUnsafeMutableBufferPointer { reg in
            paint.data.withUnsafeBufferPointer { pd in
                for (i, c) in cov.enumerated() {
                    let x = rect.x0 + Int32(i % w), y = rect.y0 + Int32(i / w)
                    let s = sel?[i] ?? 1
                    let k = minR(c * opacity * s, 1)
                    if k <= 0 { continue }
                    let px = reg.baseAddress! + i * n
                    if lockTransparency, let a, px[a] <= 0 { continue }
                    let src = pd.baseAddress! + paint.index(x, y) * paint.ch
                    if blend == .normal {
                        if replace, !lockTransparency, let a {
                            mixPremultiplied(UnsafeMutableBufferPointer(start: px, count: n), UnsafeBufferPointer(start: src, count: n), a, k)
                        } else {
                            overNative(fmt, px, src, k, lockTransparency)
                        }
                    } else {
                        let d = toRGBA(fmt, px)
                        let sr = toRGBA(fmt, src)
                        var o = Blend.composite(blend, backdrop: d, source: sr, opacity: k)
                        if lockTransparency { o.w = d.w }
                        enc.withUnsafeMutableBufferPointer { e in
                            _ = fromRGBA(fmt, o, into: e.baseAddress!)
                            for ch in 0..<n { px[ch] = e[ch] }
                        }
                    }
                }
            }
        }
        target.writeRegionSafe(rect, &region)
        return rect
    }

    /// The most a sequential-dab stroke's working plane may take. The mix back adds at most a row of tiles.
    public static let maxDabStrokeBytes: Int64 = 4 << 30

    /// Whether `applyDabStroke` can run `stroke` on a surface of `channels`: past its budget it paints nothing, so a
    /// command asks first and says so (photocraft `dab_stroke_area`, #8666).
    public static func dabStrokeFits(_ stroke: Stroke, halo: Int32, channels: Int) -> Bool {
        let ctx = BrushContext(stroke.brush)
        return dabStrokeFits(dabs(stroke).reduce(PixelRect.empty) { $0.union(ctx.dabRect($1, dual: false)) }, halo: halo, channels: channels)
    }

    /// Whether a dab stroke over `bounds` grown by `halo` fits `maxDabStrokeBytes`, without overflowing on the way.
    public static func dabStrokeFits(_ bounds: PixelRect, halo: Int32, channels: Int) -> Bool {
        let h = Int64(max(halo, 0))
        let (w, ht) = (Int64(bounds.x1) - Int64(bounds.x0) + 2 * h, Int64(bounds.y1) - Int64(bounds.y0) + 2 * h)
        guard w > 0, ht > 0 else { return true }
        // Coordinates must stay in Int32 once grown.
        guard Int64(bounds.x0) - h >= Int64(Int32.min), Int64(bounds.x1) + h <= Int64(Int32.max),
              Int64(bounds.y0) - h >= Int64(Int32.min), Int64(bounds.y1) + h <= Int64(Int32.max) else { return false }
        let (area, o1) = w.multipliedReportingOverflow(by: ht)
        let (bytes, o2) = area.multipliedReportingOverflow(by: Int64(max(channels, 1)) * 4)
        return !o1 && !o2 && bytes <= maxDabStrokeBytes
    }

    /// Run a sequential-dab stroke: `effect(work, footprint)` edits the working copy for each dab in
    /// order; the result is mixed back at `stroke.brush.opacity × selection`. The working copy
    /// covers the stroke bounds grown by `halo` pixels so neighbourhood effects (blur, sharpen) can
    /// read around each dab; only the stroke bounds are written back. Returns the damage.
    @discardableResult
    public static func applyDabStroke(_ target: inout Surface, _ stroke: Stroke, selection: Surface?, lockTransparency: Bool, halo: Int32,
                                      _ effect: (inout Region, Footprint) -> Void) -> PixelRect {
        applyDabs(&target, dabs(stroke), brush: stroke.brush, selection: selection, lockTransparency: lockTransparency, halo: halo, effect)
    }

    /// `applyDabStroke` for dabs the tool placed itself. `stamps`: they lie on whole pixels, so the same dab is drawn once
    /// and moved.
    public static func applyDabs(_ target: inout Surface, _ ds: [Dab], brush: BrushSettings, selection: Surface?, lockTransparency: Bool, halo: Int32,
                                 stamps: Bool = false, _ effect: (inout Region, Footprint) -> Void) -> PixelRect {
        if ds.isEmpty { return .empty }
        let ctx = BrushContext(brush)
        var stamp = StampCache()
        let bounds = ds.reduce(PixelRect.empty) { $0.union(ctx.dabRect($1, dual: false)) }
        // The working copy is dense and sized by the area between the dabs, not by what they paint: two distant
        // points on a sparse document would ask for gigabytes. Past the budget nothing is painted (photocraft #11070,
        // which reports it as an error; here the damage is empty, and the commands ask `dabStrokeFits` first).
        guard dabStrokeFits(bounds, halo: halo, channels: target.format.channels) else { return .empty }
        let outer = PixelRect(bounds.x0 - halo, bounds.y0 - halo, bounds.x1 + halo, bounds.y1 + halo)
        // One plane: the originals stay in `target`, which no effect writes, and the mix back reads them again a row of
        // tiles at a time (photocraft #11135).
        var work = Region.read(target, outer)
        for (i, d) in ds.enumerated() { effect(&work, stamps ? stamp.footprint(ctx, d, index: i) : ctx.footprint(d, index: i)) }
        for band in tileRows(bounds) {
            mixBack(&target, orig: Region.read(target, band), work: work, rect: band, opacity: brush.opacity, selection: selection,
                    lockTransparency: lockTransparency)
        }
        return bounds
    }

    /// `r` cut along a surface's rows of tiles, so each tile is written once.
    public static func tileRows(_ r: PixelRect) -> [PixelRect] {
        if r.isEmpty { return [] }
        return (divEuclid(r.y0, tileSize)...divEuclid(r.y1 - 1, tileSize)).map { row in
            let top = Int64(row) * Int64(tileSize)
            return PixelRect(x0: r.x0, y0: max(r.y0, Int32(clamping: top)), x1: r.x1, y1: min(r.y1, Int32(clamping: top + Int64(tileSize))))
        }
    }

    /// Mix a sequential-dab stroke's working pixels `work` back over the original `orig` at
    /// `opacity × selection` inside `rect`, and write that area to `target`.
    public static func mixBack(_ target: inout Surface, orig: Region, work: Region, rect: PixelRect, opacity: Float, selection: Surface?,
                               lockTransparency: Bool) {
        let fmt = target.format
        let a = alphaIndex(fmt)
        var out = orig.crop(rect)
        let n = out.ch
        let op = clampR(opacity, 0, 1)
        let sel = selection.map { $0.readChannel0(out.rect) }
        if out.rect.isEmpty { return }
        let ow = out.rect.width
        out.data.withUnsafeMutableBufferPointer { od in
            work.data.withUnsafeBufferPointer { wd in
                for y in out.rect.y0..<out.rect.y1 {
                    for x in out.rect.x0..<out.rect.x1 {
                        let li = Int(y - out.rect.y0) * ow + Int(x - out.rect.x0)
                        let k = op * (sel?[li] ?? 1)
                        if k <= 0 { continue }
                        let wv = wd.baseAddress! + work.index(x, y) * work.ch
                        let o = od.baseAddress! + li * n
                        if let a, !lockTransparency {
                            // Alpha changes: mix premultiplied, so colour under transparent pixels doesn't bleed in.
                            mixPremultiplied(UnsafeMutableBufferPointer(start: o, count: n), UnsafeBufferPointer(start: wv, count: n), a, k)
                        } else {
                            for c in 0..<n {
                                if lockTransparency && c == a { continue }
                                o[c] += (wv[c] - o[c]) * k
                            }
                        }
                    }
                }
            }
        }
        out.write(&target)
    }

    /// `dst ← lerp(dst, src, k)` in premultiplied space (straight in, straight out; `a` = alpha
    /// index). Where the result is fully transparent the colour is mixed straight.
    public static func mixPremultiplied(_ dst: UnsafeMutableBufferPointer<Float>, _ src: UnsafeBufferPointer<Float>, _ a: Int, _ k: Float) {
        guard a < dst.count, a < src.count else { return }
        let da = dst[a], sa = src[a]
        let oa = da + (sa - da) * k
        for c in 0..<min(dst.count, src.count) where c != a {
            dst[c] = oa > 1e-6 ? (dst[c] * da + (src[c] * sa - dst[c] * da) * k) / oa : dst[c] + (src[c] - dst[c]) * k
        }
        dst[a] = oa
    }

    public static func mixPremultiplied(_ dst: inout [Float], _ src: [Float], _ a: Int, _ k: Float) {
        dst.withUnsafeMutableBufferPointer { d in src.withUnsafeBufferPointer { s in mixPremultiplied(d, s, a, k) } }
    }

    /// Premultiply a straight pixel in place (no-op without alpha).
    static func premultiply(_ px: inout [Float], _ alpha: Int?) {
        guard let a = alpha, a < px.count else { return }
        let pa = px[a]
        for c in px.indices where c != a { px[c] *= pa }
    }
}

/// The footprint of the last dab on whole pixels. The next one is the same picture moved, unless the dab itself or
/// something that stays with the document (noise, a texture in each tip) changes it.
public struct StampCache: Sendable {
    private var dab: Dab?
    private var print: Footprint?

    public init() {}

    public mutating func footprint(_ ctx: BrushContext, _ d: Dab, index: Int) -> Footprint {
        let (x, y) = (d.center.x, d.center.y), b = ctx.brush
        guard x == x.rounded(), y == y.rounded(), abs(x) < 1e9, abs(y) < 1e9, !b.noise, !b.aliased, !(b.texture.enabled && b.texture.eachTip) else {
            return ctx.footprint(d, index: index)
        }
        // Drawn at the origin always, so it doesn't matter which dab of the stroke was drawn first.
        var still = d
        still.center = PaintPoint(0, 0)
        still.index = 0
        if dab != still { (dab, print) = (still, ctx.footprint(still, index: 0)) }
        var f = print!
        f.dab = d
        f.index = index
        f.rect = f.rect.offsetBy(dx: asI32(x), dy: asI32(y))
        return f
    }
}

/// Smudge as Photoshop 28.1 smears (measured, AB-T-0826): a dab on every pixel of the path (`step`, `placed`), each of
/// which picks up the colour under it and then lays down what it carried there. Picking up first is what makes the
/// colour trail the brush: at Strength s it moves s times as fast, so a hard smear is half faded s / (1 − s) brush sizes
/// on. Use with `Retouch.applyDabs`.
public struct Smudge: Sendable {
    /// 0…1: how much carried colour each dab lays down (and keeps).
    public var strength: Float
    /// Finger painting: start the stroke with this native-channel colour.
    public var finger: [Float]?
    var radius: Int32
    /// Alpha channel index: when set, the carried colour is premultiplied.
    var alpha: Int?
    /// The colour carried at each pixel around the dab's middle (premultiplied when `alpha` is set).
    var carry: [Float]?

    /// For a brush up to `maxBrushSize` across with a tip of `hardness` (the softest reaches furthest).
    public init(strength: Float, finger: [Float]?, maxBrushSize: Float, hardness: Float = 0) {
        self.strength = clampR(strength, 0, 1)
        self.finger = finger
        radius = Self.carryRadius(maxBrushSize: maxBrushSize, hardness: hardness)
    }

    /// The distance between dabs, in pixels: one, whatever Spacing says. Brushes over 1000 px, not measured, take a
    /// thousandth of their size, which changes how far a smear reaches by nothing and how it fades by little. Nil where
    /// the brush's own spacing counts: with Spacing off (the pointer's speed), and with Scattering or Shape Dynamics,
    /// whose dabs differ from each other (not measured).
    public static func step(_ brush: BrushSettings) -> Double? {
        if !brush.spacingEnabled || brush.scattering.enabled || brush.shapeDynamics.enabled || !brush.size.isFinite { return nil }
        return max(1, Double(brush.size) / 1000)
    }

    /// `d` where the tool puts it: on the nearest whole pixel (an aliased tip has its own grid).
    public static func placed(_ d: Dab, _ brush: BrushSettings) -> Dab {
        if brush.aliased { return d }
        var p = d
        // A path along the half pixels doesn't jump between its neighbours by a rounding error.
        p.center.x = (d.center.x + 0.5 + 1e-6).rounded(.down)
        p.center.y = (d.center.y + 0.5 + 1e-6).rounded(.down)
        return p
    }

    /// How far from a dab's middle colour is carried and picked up: as far as the tip leaves any paint.
    public static func carryRadius(maxBrushSize: Float, hardness: Float) -> Int32 {
        let r = maxBrushSize / 2
        return asI32((r.isFinite ? maxR(r, RoundTip(radius: r, hardness: hardness).reach) : r).rounded(.up)) &+ 2
    }

    /// Mix in premultiplied space using alpha channel `a` (the format's `alphaIndex`).
    public func withAlpha(_ a: Int?) -> Smudge {
        var s = self
        s.alpha = a
        return s
    }

    /// Apply one dab to the working copy.
    public mutating func dab(_ work: inout Region, _ fp: Footprint) {
        let r = radius, n = work.ch, side = Int(2 * r + 1), wr = work.rect
        if n == 0 || wr.isEmpty { return }
        let cx = asI32(fp.dab.center.x.rounded(.down)), cy = asI32(fp.dab.center.y.rounded(.down))
        let alpha = self.alpha.flatMap { $0 < n ? $0 : nil }
        if carry == nil { carry = loaded(work, cx, cy, alpha) }
        // The part of the square around the dab that lies in the working copy, and the part of that the tip covers.
        let box = PixelRect(x0: cx - r, y0: cy - r, x1: cx + r + 1, y1: cy + r + 1).intersect(wr)
        if box.isEmpty { return }
        let tip = fp.rect.intersect(box), strength = strength
        carry!.withUnsafeMutableBufferPointer { cr in
            work.data.withUnsafeMutableBufferPointer { wd in
                fp.cov.withUnsafeBufferPointer { cov in
                    let rows = Rows(strength: strength, channels: n, alpha: alpha, box: box, tip: tip, work: wd.baseAddress!, workRect: wr, carry: cr.baseAddress!,
                                    side: side, origin: (cx - r, cy - r), cov: cov.baseAddress, covRect: fp.rect)
                    let h = box.height
                    // Rows don't read each other, so a large dab is shared between the cores.
                    let bands = h * box.width < 30_000 ? 1 : min(h, 8)
                    if bands == 1 { rows.run(0, h) } else {
                        DispatchQueue.concurrentPerform(iterations: bands) { rows.run($0 * h / bands, ($0 + 1) * h / bands) }
                    }
                }
            }
        }
    }

    /// What the stroke starts with: the pixels around its first dab, or the finger's colour.
    private func loaded(_ work: Region, _ cx: Int32, _ cy: Int32, _ alpha: Int?) -> [Float] {
        let side = Int(2 * radius + 1), n = work.ch, wr = work.rect
        var c = [Float](repeating: 0, count: side * side * n)
        if var f = finger {
            f = f.count < n ? f + [Float](repeating: 1, count: n - f.count) : Array(f[0..<n])
            Retouch.premultiply(&f, alpha)
            for i in c.indices { c[i] = f[i % n] }
            return c
        }
        for qy in 0..<side {
            let y = min(max(cy + Int32(qy) - radius, wr.y0), wr.y1 - 1)
            for qx in 0..<side {
                let p = work.index(min(max(cx + Int32(qx) - radius, wr.x0), wr.x1 - 1), y) * n, q = (qy * side + qx) * n
                let pa = alpha.map { work.data[p + $0] } ?? 1
                for k in 0..<n { c[q + k] = k == alpha ? pa : work.data[p + k] * pa }
            }
        }
        return c
    }

    /// One dab's work on the rows of `box`. Each row reads and writes only its own pixels and carried colours.
    private struct Rows: @unchecked Sendable {
        let strength: Float, channels: Int, alpha: Int?
        let box: PixelRect, tip: PixelRect
        let work: UnsafeMutablePointer<Float>, workRect: PixelRect
        let carry: UnsafeMutablePointer<Float>, side: Int, origin: (Int32, Int32)
        let cov: UnsafePointer<Float>?, covRect: PixelRect

        func run(_ from: Int, _ to: Int) {
            for i in from..<to {
                let y = box.y0 + Int32(i), n = channels
                let p = work + (Int(y - workRect.y0) * workRect.width + Int(box.x0 - workRect.x0)) * n
                let q = carry + (Int(y - origin.1) * side + Int(box.x0 - origin.0)) * n
                // Columns of `box` the tip may paint in this row; the rest only picks up.
                let painted = y >= tip.y0 && y < tip.y1 && !tip.isEmpty
                let a = painted ? Int(tip.x0 - box.x0) : box.width, b = painted ? Int(tip.x1 - box.x0) : box.width
                // Full Strength keeps what it carries.
                if strength < 1 { pickUp(p, q, 0, a); pickUp(p, q, b, box.width) }
                if painted {
                    let c = cov! + Int(y - covRect.y0) * covRect.width + Int(tip.x0 - covRect.x0)
                    if n == 4 && (alpha == nil || alpha == 3) { smear4(p, q, c, a, b) } else { smear(p, q, c, a, b) }
                }
            }
        }

        /// carried += (pixel − carried) × (1 − Strength): equal colours stay equal to the last bit.
        func pickUp(_ p: UnsafeMutablePointer<Float>, _ q: UnsafeMutablePointer<Float>, _ a: Int, _ b: Int) {
            let n = channels, s = strength
            if a >= b { return }
            guard let al = alpha else {
                for i in a * n..<b * n { q[i] = p[i] + (q[i] - p[i]) * s }
                return
            }
            for x in a..<b {
                let pa = p[x * n + al]
                for c in 0..<n {
                    let i = x * n + c, v = c == al ? pa : p[i] * pa
                    q[i] = v + (q[i] - v) * s
                }
            }
        }

        /// Pixels `a..<b` under the tip: each is picked up as it was, and takes the carried colour by coverage × Strength.
        func smear(_ p: UnsafeMutablePointer<Float>, _ q: UnsafeMutablePointer<Float>, _ cov: UnsafePointer<Float>, _ a: Int, _ b: Int) {
            let n = channels, s = strength
            for x in a..<b {
                let px = p + x * n, cr = q + x * n, k = cov[x - a] * s
                guard let al = alpha else {
                    for c in 0..<n {
                        let old = px[c], carried = cr[c]
                        px[c] = old + (carried - old) * k
                        cr[c] = old + (carried - old) * s
                    }
                    continue
                }
                let pa = px[al], na = pa + (cr[al] - pa) * k
                for c in 0..<n where c != al {
                    let old = px[c] * pa, carried = cr[c]
                    let new = old + (carried - old) * k
                    if k > 0 && na > 1e-6 && (new != old || na != pa) { px[c] = new / na }
                    cr[c] = old + (carried - old) * s
                }
                px[al] = na
                cr[al] = pa + (cr[al] - pa) * s
            }
        }

        /// `smear` for four channels, the last of them alpha or none.
        func smear4(_ p: UnsafeMutablePointer<Float>, _ q: UnsafeMutablePointer<Float>, _ cov: UnsafePointer<Float>, _ a: Int, _ b: Int) {
            let s = strength, pr = UnsafeMutableRawPointer(p), qr = UnsafeMutableRawPointer(q), straight = alpha == nil
            for x in a..<b {
                let k = cov[x - a] * s
                let px = pr.loadUnaligned(fromByteOffset: x * 16, as: SIMD4<Float>.self)
                let carried = qr.loadUnaligned(fromByteOffset: x * 16, as: SIMD4<Float>.self)
                var old = px
                if !straight { old *= px.w; old.w = px.w }
                let d = carried - old
                if k > 0 {
                    let new = old + d * k
                    if new != old {
                        var out = new
                        if !straight { out = new.w > 1e-6 ? new / new.w : px; out.w = new.w }
                        pr.storeBytes(of: out, toByteOffset: x * 16, as: SIMD4<Float>.self)
                    }
                }
                if s < 1 { qr.storeBytes(of: old + d * s, toByteOffset: x * 16, as: SIMD4<Float>.self) }
            }
        }
    }
}
