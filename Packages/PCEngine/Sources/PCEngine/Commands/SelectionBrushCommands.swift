// Port of photocraft's Selection Brush (crates/engine-paint/src/cmd/selection_brush_cmds.rs: 95deb64156, a354b3e658,
// c99789d857, da6ea15bd6), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// A round brush stroke painted straight into the document's selection (AB-T-0838). The rules are photocraft's measurements
// of Photoshop (its issues #20337 and #20338): dabs every 10 % of the size build up over each other, the stroke's opacity
// is applied once after that, and the stroke goes over the old selection (Add: old + o·c·(1 − old); Subtract:
// old·(1 − o·c)). An Add stroke that ends near its start also selects what it encloses. The pixels of the image never
// matter. The tip is ours (`RoundTip`, measured apart), within 5 levels of 255 of photocraft's figures for soft strokes.

import Foundation
import PCAlgo
import PCDocument
import PCFoundation
import PCPaint

public enum SelectionBrushCommands: CommandModule {
    public static let name = "selection_brush_cmds"
    static let m = "selection_brush_cmds"
    public static let brush = "select.brush"
    /// The history step of a stroke.
    public static let label = "Selection Brush"
    static let bitmapRefusal = "The Selection Brush can't paint a selection in a Bitmap image. Convert the image to Grayscale first."
    /// The most points one call takes: far more than a long drag sends.
    static let maxPoints = 100_000

    public static func register(into r: inout CommandRegistry) {
        r.add(CommandSpec(brush, label,
                          params: #"{"points":[[x,y],…] (document pixels),"size":1..5000=200,"hardness":0..100=100,"opacity":1..100=100,"mode":"add|subtract"="add","includeEndpoint":bool=false (two points: the line ends in a dab at the second)} → {changed, selected, filled?, bounds?, fromLive?} (paints a round brush stroke into the selection; an Add stroke that ends near its start also selects its inside; one history step for a stroke that changes the selection)"#,
                          module: m, enabled: Pre.hasDoc, run: run))
    }

    /// A stroke as the command's params give it.
    struct Params {
        var points: [SIMD2<Double>]
        var size: Float, hardness: Float, opacity: Float
        var subtract: Bool, includesEndpoint: Bool

        /// `points` may be empty for a live stroke, which gets them later.
        init(_ p: JSONValue, needsPoints: Bool = true) throws {
            func bad(_ why: String) -> EngineError { .bad(brush, why) }
            func number(_ key: String, _ d: Double, _ range: ClosedRange<Double>) throws -> Float {
                guard let v = p[key], v != .null else { return Float(d) }
                guard let n = v.doubleValue else { throw bad("`\(key)` must be a number") }
                guard range.contains(n) else { throw bad("`\(key)` must be between \(Int(range.lowerBound)) and \(Int(range.upperBound))") }
                return Float(n)
            }
            guard p.objectValue != nil else { throw bad("params must be an object") }
            let given = p["points"]?.arrayValue
            if needsPoints {
                guard let given else { throw bad("`points` must be an array of [x, y] points") }
                if given.isEmpty { throw bad("`points` is empty") }
            }
            points = try (given ?? []).map { q in
                guard let a = q.arrayValue, a.count >= 2, let x = a[0].doubleValue, let y = a[1].doubleValue else {
                    throw bad("every point must be [x, y]")
                }
                return SIMD2(x, y)
            }
            try SelectionBrushCommands.check(points, after: 0)
            size = try number("size", 200, 1...5000)
            hardness = try number("hardness", 100, 0...100) / 100
            opacity = try number("opacity", 100, 1...100) / 100
            switch p["mode"] {
            case nil, .null?, "add"?: subtract = false
            case "subtract"?: subtract = true
            default: throw bad("`mode` must be \"add\" or \"subtract\"")
            }
            switch p["includeEndpoint"] {
            case nil, .null?: includesEndpoint = false
            case .bool(let on)?: includesEndpoint = on
            default: throw bad("`includeEndpoint` must be a boolean")
            }
            if includesEndpoint, needsPoints, points.count != 2 { throw bad("`includeEndpoint` requires two points") }
        }
    }

    static func check(_ points: [SIMD2<Double>], after count: Int) throws {
        guard count + points.count <= maxPoints else { throw EngineError.bad(brush, "`points` takes at most \(maxPoints) points") }
        let most = BrushCommands.maxCoord
        guard points.allSatisfy({ abs($0.x) <= most && abs($0.y) <= most }) else {
            throw EngineError.bad(brush, "point coordinates must be finite and within ±\(Int(most))")
        }
    }

    /// The document a stroke may go to. Bitmap mode refuses the tool, as Photoshop does.
    static func document(_ s: Session) throws -> Document {
        guard let doc = s.active?.doc else { throw EngineError.noDocument }
        if doc.mode == .bitmap { throw EngineError.other(bitmapRefusal) }
        return doc
    }

    static func run(_ s: Session, _ p: JSONValue) throws -> JSONValue {
        let doc = try document(s)
        let q = try Params(p)
        // Subtract never fills a closed stroke.
        let live = LiveSelectionStroke.take(s, q, canvas: doc.bounds)
        let stroke = live.map { SelectionStroke($0.renderer, q.points, size: q.size, fillsClosed: !q.subtract, canvas: doc.bounds) }
            ?? SelectionStroke(q.points, size: q.size, hardness: q.hardness, fillsClosed: !q.subtract, canvas: doc.bounds,
                               includesEndpoint: q.includesEndpoint)
        if let outline = stroke.outline,
           Selection.polygonEdgeSamples(outline, area: stroke.bounds, antiAlias: true) > Selection.maxEdgeSamples {
            throw EngineError.bad(brush, "the outline has too many edges over too many rows to fill")
        }
        guard let after = stroke.applied(to: doc.selection, opacity: q.opacity, subtract: q.subtract) else {
            return ["changed": false, "selected": .bool(doc.selection != nil)]
        }
        let selected = try s.edit(label) { doc, _ -> Bool in
            doc.selection = after.contentBounds.isEmpty ? nil : after
            return doc.selection != nil
        }
        let b = stroke.bounds
        let r: JSONValue = ["changed": true, "selected": .bool(selected), "filled": .bool(stroke.outline != nil),
                            "bounds": [.int(Int(b.x0)), .int(Int(b.y0)), .int(b.width), .int(b.height)]]
        return live == nil ? r : r.setting("fromLive", true)
    }
}

/// The coverage of one Selection Brush stroke over the canvas, before its opacity: the dabs built up along the points and,
/// for a closed Add stroke, the inside of its line.
public struct SelectionStroke: Sendable {
    let renderer: StrokeRenderer
    /// The line a closed stroke fills (even-odd), closed by a straight line back to its start, which the tip paints too.
    public let outline: [SIMD2<Float>]?
    let canvas: PixelRect

    /// The stroke along `points` (document pixels) with a tip `size` px wide and `hardness` 0 to 1, kept to `canvas`.
    /// `fillsClosed`: fill the inside if the stroke `closes`. `includesEndpoint`: lay a dab on the last point as well.
    public init(_ points: [SIMD2<Double>], size: Float, hardness: Float, fillsClosed: Bool, canvas: PixelRect, includesEndpoint: Bool = false) {
        var r = Self.tip(size: size, hardness: hardness, canvas: canvas)
        if includesEndpoint { r = r.withEndpointDab() }
        r.push(points.map { .withoutPressure($0.x, $0.y) })
        self.init(r, points, size: size, fillsClosed: fillsClosed, canvas: canvas)
    }

    /// The stroke `drawn` already painted along `points`, with what ending it adds.
    init(_ drawn: StrokeRenderer, _ points: [SIMD2<Double>], size: Float, fillsClosed: Bool, canvas: PixelRect) {
        var r = drawn
        let closed = fillsClosed && Self.closes(points, size: size)
        if closed { r.push([.withoutPressure(points[0].x, points[0].y)]) }
        r.finish()
        renderer = r
        outline = closed ? points.map { SIMD2(Float($0.x), Float($0.y)) } : nil
        self.canvas = canvas
    }

    /// The tool's brush: a round tip with a dab every 10 % of its size. Without Smoothing, which would round the corners
    /// off the line that is filled.
    static func tip(size: Float, hardness: Float, canvas: PixelRect) -> StrokeRenderer {
        var b = BrushSettings()
        b.size = size
        b.hardness = min(max(hardness, 0), 1)
        b.spacing = 0.1
        b.spacingEnabled = true
        b.opacity = 1
        b.flow = 1
        b.smoothing = Smoothing(enabled: false)
        return StrokeRenderer(b, format: nil, zoom: 1).withClip(canvas)
    }

    /// Whether a stroke ends close enough to its start to fill. The gap Photoshop allows grows with the loop and the tip;
    /// photocraft's fit is within about 5 px of each of its measurements: half the loop's radius (a quarter of its box's
    /// width and height together) plus 0.7 tip sizes, less 6 px.
    public static func closes(_ points: [SIMD2<Double>], size: Float) -> Bool {
        guard points.count >= 3, let first = points.first, let last = points.last else { return false }
        var lo = first, hi = first
        for p in points {
            lo = SIMD2(min(lo.x, p.x), min(lo.y, p.y))
            hi = SIMD2(max(hi.x, p.x), max(hi.y, p.y))
        }
        let radius = ((hi.x - lo.x) + (hi.y - lo.y)) / 4
        return hypot(last.x - first.x, last.y - first.y) <= 0.5 * radius + 0.7 * Double(size) - 6
    }

    /// The canvas area the stroke can change.
    public var bounds: PixelRect {
        var b = renderer.bounds
        if let outline { b = b.union(Self.box(outline)) }
        return b.intersect(canvas)
    }

    /// The coverage over `r` (inside the canvas), 0 to 1, one value per pixel in rows.
    public func values(_ r: PixelRect) -> [Float] {
        var v = renderer.touches(r) ? renderer.denseCoverage(over: r) : [Float](repeating: 0, count: r.area)
        if let outline, !Self.box(outline).intersect(r).isEmpty {
            let inside = Selection.polygon(outline, area: r, antiAlias: true)
            for i in v.indices { v[i] = max(v[i], inside[i]) }
        }
        return v
    }

    /// The coverage over `r` if it is the same everywhere there: away from the line, wholly inside (1) or outside (0) what
    /// the stroke fills. Nil where the line may pass.
    func uniform(_ r: PixelRect) -> Float? {
        if renderer.touches(r) || renderer.budgetExhausted { return nil }
        guard let outline else { return 0 }
        // The tip paints every edge only as far as its step caps allow, so the edges are checked themselves.
        var inside = false
        let x = (Float(r.x0) + Float(r.x1)) / 2, y = (Float(r.y0) + Float(r.y1)) / 2
        for i in outline.indices {
            let a = outline[i], b = outline[i + 1 == outline.count ? 0 : i + 1]
            if Self.meets(a, b, r) { return nil }
            if (a.y > y) != (b.y > y), x < a.x + (y - a.y) / (b.y - a.y) * (b.x - a.x) { inside.toggle() }
        }
        return inside ? 1 : 0
    }

    /// The selection after the stroke at `opacity` (0 to 1) over `old` (nil: no selection), or nil when nothing changes. It
    /// is empty when Subtract leaves nothing.
    public func applied(to old: Surface?, opacity: Float, subtract: Bool) -> Surface? {
        let area = bounds
        if area.isEmpty || (subtract && old == nil) { return nil }
        let before = old.map { $0.format == .gray8 ? $0 : $0.converted(to: .gray8) }
        var out = before ?? Surface(format: .gray8)
        var changed = false
        // In squares of the selection's own tiles. The whole ones inside a loop all hold the same value: they share one tile.
        var full: Tile?
        let tiles = area.tiles, across = tiles.prefix { $0.ty == tiles[0].ty }.count
        for start in stride(from: 0, to: tiles.count, by: across) {
            var line: [PixelRect] = []
            for tile in tiles[start..<start + across] {
                let r = tile.rect.intersect(area)
                guard let c = uniform(r) else {
                    line.append(r)
                    continue
                }
                if c == 0 { continue }
                if before?.tile(tile) == nil, before?.defaultPixelValue.first ?? 0 == 0 {
                    let v = Self.over(0, c, opacity, subtract: subtract)
                    if v == 0 { continue }
                    changed = true
                    if r == tile.rect, let full {
                        out.putTiles([(tile, full)])
                    } else {
                        out.fill(r, with: [Float(v) / 255])
                        if r == tile.rect { full = out.tile(tile) }
                    }
                } else if Self.compose(before, &out, r, [Float](repeating: c, count: r.area), opacity, subtract) {
                    changed = true
                }
            }
            // The fill once for the whole row: its cost is the outline's edges, not the squares.
            let span = line.reduce(PixelRect.empty) { $0.union($1) }
            let fill = line.isEmpty ? [] : outline.map { Selection.polygon($0, area: span, antiAlias: true) } ?? []
            for r in line {
                var c = renderer.denseCoverage(over: r)
                if !fill.isEmpty {
                    for y in 0..<r.height {
                        let from = (Int(r.y0 - span.y0) + y) * span.width + Int(r.x0 - span.x0), to = y * r.width
                        for x in 0..<r.width { c[to + x] = max(c[to + x], fill[from + x]) }
                    }
                }
                if Self.compose(before, &out, r, c, opacity, subtract) { changed = true }
            }
        }
        if !changed { return nil }
        out.prune()
        return out
    }

    /// Writes `r` of the selection after a stroke of coverage `c` over `old` into `out`; whether that changed `out`.
    static func compose(_ old: Surface?, _ out: inout Surface, _ r: PixelRect, _ c: [Float], _ opacity: Float, _ subtract: Bool) -> Bool {
        let before = old?.readInterleaved(r)
        var after = [UInt8](repeating: 0, count: c.count)
        for i in c.indices { after[i] = over(before?[i] ?? 0, c[i], opacity, subtract: subtract) }
        if after == out.readInterleaved(r) { return false }
        out.writeInterleaved(r, after)
        return true
    }

    /// One 8-bit selection value after a stroke of coverage `c` at `opacity`. Halves round up (50 % over nothing is 128,
    /// 70 % is 179): `c · opacity` is a Float a hair under such a value, which the small addition makes up for.
    @inline(__always) static func over(_ old: UInt8, _ c: Float, _ opacity: Float, subtract: Bool) -> UInt8 {
        let a = Double(min(max(c * opacity, 0), 1)), o = Double(old)
        let v = subtract ? o * (1 - a) : o + a * (255 - o)
        return UInt8(min(max((v + 0.5 + 1e-4).rounded(.down), 0), 255))
    }

    static func box(_ p: [SIMD2<Float>]) -> PixelRect {
        guard var lo = p.first else { return .empty }
        var hi = lo
        for q in p {
            lo = SIMD2(min(lo.x, q.x), min(lo.y, q.y))
            hi = SIMD2(max(hi.x, q.x), max(hi.y, q.y))
        }
        return PixelRect(x0: Int32(lo.x.rounded(.down)), y0: Int32(lo.y.rounded(.down)),
                         x1: Int32(hi.x.rounded(.up)) + 1, y1: Int32(hi.y.rounded(.up)) + 1)
    }

    /// Whether the line from `a` to `b` meets `r` (Liang–Barsky clipping).
    static func meets(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ r: PixelRect) -> Bool {
        let (ax, ay) = (Double(a.x), Double(a.y)), (dx, dy) = (Double(b.x) - Double(a.x), Double(b.y) - Double(a.y))
        var t0 = 0.0, t1 = 1.0
        for (p, q) in [(-dx, ax - Double(r.x0)), (dx, Double(r.x1) - ax), (-dy, ay - Double(r.y0)), (dy, Double(r.y1) - ay)] {
            if p == 0 {
                if q < 0 { return false }
            } else {
                if p < 0 { t0 = max(t0, q / p) } else { t1 = min(t1, q / p) }
                if t0 > t1 { return false }
            }
        }
        return true
    }
}

/// A Selection Brush stroke while it is drawn: the selection as `select.brush` would leave it for the points so far, but
/// for the inside of a closed stroke, which Photoshop fills on release too. Begin it with the command's params and `push` more
/// points as they come. To commit, run the command with the same params and every point pushed, after `offer`: it then goes
/// on from this stroke instead of painting it again.
public struct LiveSelectionStroke: Sendable {
    /// The selection with the stroke so far (GRAY8, empty where nothing is selected).
    public private(set) var selection: Surface
    /// The selection the stroke started on.
    let before: Surface?
    var renderer: StrokeRenderer
    /// What ending the stroke now would add (the dab of a click), and the area it covers.
    var tail: StrokeRenderer?
    var tailArea = PixelRect.empty
    var points: [SIMD2<Double>] = []
    let size: Float, hardness: Float, includesEndpoint: Bool
    let opacity: Float
    let subtract: Bool
    let canvas: PixelRect

    /// Start a stroke on the active document with `select.brush`'s params; their `points`, if any, are drawn.
    public static func begin(_ s: Session, _ p: JSONValue) throws -> LiveSelectionStroke {
        let doc = try SelectionBrushCommands.document(s)
        let q = try SelectionBrushCommands.Params(p, needsPoints: false)
        // A floating piece takes its selection along, and running the command drops it there first.
        let floating = s.active.flatMap(FloatCommands.floating)
        let old = doc.selection.map { o in floating.map { o.shifted(dx: $0.offset.x, dy: $0.offset.y) } ?? o }
        var live = LiveSelectionStroke(old, q, canvas: doc.bounds)
        try live.push(q.points)
        return live
    }

    private init(_ old: Surface?, _ q: SelectionBrushCommands.Params, canvas: PixelRect) {
        before = old.map { $0.format == .gray8 ? $0 : $0.converted(to: .gray8) }
        selection = before ?? Surface(format: .gray8)
        let tip = SelectionStroke.tip(size: q.size, hardness: q.hardness, canvas: canvas)
        renderer = q.includesEndpoint ? tip.withEndpointDab() : tip
        (size, hardness, includesEndpoint) = (q.size, q.hardness, q.includesEndpoint)
        (opacity, subtract, self.canvas) = (q.opacity, q.subtract, canvas)
    }

    /// Draw the next points (document pixels); returns the area of `selection` that may have changed. Points the command
    /// would refuse change nothing.
    @discardableResult
    public mutating func push(_ more: [SIMD2<Double>]) throws -> PixelRect {
        try SelectionBrushCommands.check(more, after: points.count)
        if more.isEmpty { return .empty }
        if includesEndpoint, points.count + more.count > 2 { throw EngineError.bad(SelectionBrushCommands.brush, "`includeEndpoint` requires two points") }
        points += more
        renderer.push(more.map { .withoutPressure($0.x, $0.y) })
        var changed = renderer.takeDirtyRect().union(tailArea)
        tail = renderer.tailPreview()
        tailArea = tail?.takeDirtyRect() ?? .empty
        changed = changed.union(tailArea).intersect(canvas)
        if changed.isEmpty || (subtract && before == nil) { return .empty }
        for tile in changed.tiles {
            let r = tile.rect.intersect(changed)
            _ = SelectionStroke.compose(before, &selection, r, coverage(r), opacity, subtract)
        }
        return changed
    }

    enum OfferKey: StateKey { static let defaultValue: LiveSelectionStroke? = nil }

    /// Offer a finished live stroke to the command that commits it. It is taken when the points, the tip and the canvas are
    /// the same, and changes nothing but the time: a large soft stroke takes as long to paint again as it took to draw.
    public static func offer(_ s: Session, _ live: LiveSelectionStroke) { s.state[OfferKey.self] = live }

    /// Withdraw an offer the command didn't take.
    public static func clearOffer(_ s: Session) { s.state[OfferKey.self] = nil }

    /// The offered stroke, if it is the one `q` asks for (any offer is withdrawn).
    static func take(_ s: Session, _ q: SelectionBrushCommands.Params, canvas: PixelRect) -> LiveSelectionStroke? {
        guard let live = s.state[OfferKey.self] else { return nil }
        s.state[OfferKey.self] = nil
        let same = live.points == q.points && live.size == q.size && live.hardness == q.hardness
            && live.includesEndpoint == q.includesEndpoint && live.canvas == canvas
        return same ? live : nil
    }

    /// The coverage over `r` as it would be if the stroke ended now.
    func coverage(_ r: PixelRect) -> [Float] {
        var v = renderer.denseCoverage(over: r)
        // The tail holds finished copies of the tiles it touches, so it is the larger value there.
        if let tail, tail.touches(r) {
            let t = tail.denseCoverage(over: r)
            for i in v.indices { v[i] = max(v[i], t[i]) }
        }
        return v
    }
}
