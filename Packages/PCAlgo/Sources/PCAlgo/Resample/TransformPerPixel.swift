// Port of photocraft-algo (crates/algo/src/transform/per_pixel.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// Bicubic by a perspective map (a Distort): each destination pixel is filtered for its own reduction,
// along each source axis, because no single prefilter fits a map that shrinks every part of the
// source by a different amount (photocraft #4864, #27069).
//
// The source is reduced by 2⁻ᵃ along x and 2⁻ᵇ along y into octave cells (a, b), (0, 0) being the
// source itself. A pixel samples, along each axis, the finest octave no smaller than its own factor,
// with the sampler's kernel widened by what that octave leaves, and fades into the next octave before
// the kernel gets twice as wide. Cells are built only where a pixel reads them. Taps past the source
// repeat its edge, and a pixel's coverage alone antialiases the outline.
//
// CPU only: the Metal warp reads one source image, so `.auto` draws a map that reduces nowhere on the
// GPU and any other here.

import Foundation
import PCFoundation

/// What the octave cells are made of: a surface or a dense image, with alpha and transparent outside.
protocol OctaveSource: Sendable {
    /// Whether something is stored in `r`.
    func hasData(in r: PixelRect) -> Bool
    /// The pixels in `r`, nothing outside it.
    func cropped(to r: PixelRect) -> Self
    /// Image Size (Bicubic) by (`sx`, `sy`) about the document origin, the edge of `canvas` repeating.
    func reduced(sx: Double, sy: Double, canvas: PixelRect) throws -> Self
    /// `r` as straight samples, alpha last.
    func samples(_ r: PixelRect) -> [Float]
}

/// Reduced on the CPU: a surface's tiles cost more to hand to Metal than the reduction takes.
struct SurfaceCell: OctaveSource {
    let surface: Surface
    func hasData(in r: PixelRect) -> Bool { !r.isEmpty && r.tiles.contains { surface.tile($0) != nil } }
    func cropped(to r: PixelRect) -> SurfaceCell {
        var out = Surface(format: surface.format)
        var whole: [(TileCoord, Tile)] = []
        for c in r.tiles {
            guard let t = surface.tile(c) else { continue }
            let inside = c.rect.intersect(r)
            if inside == c.rect { whole.append((c, t)) } else { out.writeInterleaved(inside, surface.readInterleaved(inside)) }
        }
        out.putTiles(whole)
        return SurfaceCell(surface: out)
    }
    func reduced(sx: Double, sy: Double, canvas: PixelRect) -> SurfaceCell {
        SurfaceCell(surface: Resample.resizeSurfaceInCanvas(surface, sx: sx, sy: sy, filter: .bicubic, canvas: canvas, on: .cpu))
    }
    func samples(_ r: PixelRect) -> [Float] { surface.readRegion(r) }
}

struct ImageCell: OctaveSource {
    let image: FloatImage
    let context: FilterContext
    let backend: Backend
    func hasData(in r: PixelRect) -> Bool { !r.intersect(image.rect).isEmpty }
    func cropped(to r: PixelRect) -> ImageCell { ImageCell(image: image.crop(r.intersect(image.rect)), context: context, backend: backend) }
    func reduced(sx: Double, sy: Double, canvas: PixelRect) throws -> ImageCell {
        if image.rect.isEmpty { return self }
        return ImageCell(image: try Resample.resize(image, sx: sx, sy: sy, filter: .bicubic, canvas: canvas, context: context, on: backend),
                         context: context, backend: backend)
    }
    func samples(_ r: PixelRect) -> [Float] { image.crop(r).data }
}

extension TransformKit {
    /// The per-pixel Bicubic of one perspective map (photocraft `per_pixel::Map`).
    struct PerPixel {
        /// Octaves per axis: the last one, 2⁻⁶, is the 1/64 every prefilter stops at.
        static let levels = 7
        /// Where in an octave the cross-fade into the next one starts: its top quarter.
        static let fadeStart = 0.75
        /// How far a pixel can read from its source point, in source pixels, at the coarsest octave: a
        /// cell's own filter reaches 2 · 2ᵃ + 4, and the sampler's widened kernel under 4 · 2ᵃ.
        static let reach: Int32 = 6 * 64 + 8
        /// The most taps of a kernel widened to twice its size.
        static let maxTaps = 9

        let h: Homography
        let setup: Setup
        /// The columns and rows of every octave's cells.
        let columns: [(lo: Int32, hi: Int32)]
        let rows: [(lo: Int32, hi: Int32)]

        /// nil when nothing is drawn.
        init?(srcRect: PixelRect, h: Homography, clip: PixelRect?) {
            guard let s = TransformKit.setup(srcRect: srcRect, h: h, clip: clip) else { return nil }
            self.h = h
            setup = s
            let cells = (0..<Self.levels).map { Resample.scaledRect(srcRect, sx: Self.scale($0), sy: Self.scale($0)) }
            columns = cells.map { ($0.x0, $0.x1) }
            rows = cells.map { ($0.y0, $0.y1) }
        }

        /// Octave `a`'s reduction, 2⁻ᵃ.
        @inline(__always)
        static func scale(_ a: Int) -> Double { Double(sign: .plus, exponent: -a, significand: 1) }

        func cell(_ a: Int, _ b: Int) -> PixelRect { PixelRect(x0: columns[a].lo, y0: rows[b].lo, x1: columns[a].hi, y1: rows[b].hi) }

        /// One axis of a pixel's filter: the octave it samples, the factor (1 to 2) its kernel is
        /// widened by there, and the weight of the next octave, whose kernel is the plain one.
        struct Axis {
            var octave: Int
            var widen: Double
            var next: Double

            /// The filter for a reduction by `f` (1/64…1).
            @inline(__always)
            init(_ f: Double) {
                if f >= 1 { (octave, widen, next) = (0, 1, 0); return }
                let e = min(-log2(f), Double(PerPixel.levels - 1)), a = e.rounded(.down), t = e - a
                octave = Int(a)
                widen = exp2(t)
                next = Int(a) + 1 < PerPixel.levels ? max((t - PerPixel.fadeStart) / (1 - PerPixel.fadeStart), 0) : 0
            }

            /// Entry `i` (0 or 1): its octave, kernel factor and weight, 0 for one it doesn't read.
            @inline(__always)
            func entry(_ i: Int) -> (a: Int, r: Double, w: Double) { i == 0 ? (octave, widen, 1 - next) : (octave + 1, 1, next) }
        }

        /// A destination pixel's filter: its source point, each axis's octaves, and how much of the
        /// pixel the warped source covers (the outline's antialiasing).
        struct PixelFilter {
            var u: Double
            var v: Double
            var x: Axis
            var y: Axis
            var coverage: Double
        }

        /// The filter of destination pixel (`x`, `y`), or nil when it draws nothing.
        @inline(__always)
        func filter(_ x: Int32, _ y: Int32) -> PixelFilter? {
            let px = Double(x) + 0.5, py = Double(y) + 0.5
            if let side = setup.side, !(side * setup.inv.w(px, py) > 0) { return nil }
            let (u, v) = setup.inv.apply(px, py)
            guard u.isFinite, v.isFinite else { return nil }
            // The pixel's extent in source pixels, and the share of it that lies on the source.
            let back = setup.inv.jacobian(px, py), r = setup.srcRect
            func share(_ p: Double, _ extent: Double, _ lo: Int32, _ hi: Int32) -> Double {
                let e = extent.isFinite && extent > 1e-12 ? extent : 1
                return min(max((min(p + e / 2, Double(hi)) - max(p - e / 2, Double(lo))) / e, 0), 1)
            }
            let coverage = share(u, abs(back[0]) + abs(back[1]), r.x0, r.x1) * share(v, abs(back[2]) + abs(back[3]), r.y0, r.y1)
            guard coverage > 0 else { return nil }
            // Close to the horizon the extent at the pixel's centre reaches much further than the pixel
            // does. Tiles are skipped by their exact footprint, so a pixel must be too, or a clip would
            // change it.
            let centred = u >= Double(r.x0) && u <= Double(r.x1) && v >= Double(r.y0) && v <= Double(r.y1)
            if !centred, TransformKit.footprint(setup, PixelRect(x0: x, y0: y, x1: x + 1, y1: y + 1), margin: 0) == nil { return nil }
            // Unlike a whole-layer factor, one just below 1 isn't rounded to 1: the filter must change
            // continuously from pixel to pixel.
            let (fx, fy) = TransformKit.axisFactors(h.jacobian(u, v)) { $0.isFinite && $0 > 0 ? min(max($0, 1.0 / 64), 1) : 1 }
            // Further out than a filter reaches, every tap is the edge pixel. Next to the horizon the point
            // can lie so far away that a `Double` no longer tells one tap from the next.
            func near(_ p: Double, _ lo: Int32, _ hi: Int32) -> Double { min(max(p, Double(lo) - Double(Self.reach)), Double(hi) + Double(Self.reach)) }
            return PixelFilter(u: near(u, r.x0, r.x1), v: near(v, r.y0, r.y1), x: Axis(fx), y: Axis(fy), coverage: coverage)
        }

        /// Where a kernel widened by `r` reads in octave `a` for the source coordinate `u`: its centre
        /// and the first and last pixel, before the cell's edge clamps them.
        @inline(__always)
        static func span(_ u: Double, _ a: Int, _ r: Double) -> (p: Double, first: Int, last: Int) {
            let p = u * scale(a) - 0.5
            return (p, Int((p - 2 * r).rounded(.down)) + 1, Int((p + 2 * r).rounded(.up)) - 1)
        }

        /// Pixel `i` of a row `lo..<hi`, whose edges repeat outwards (photocraft's pixel stretch, #3773).
        @inline(__always)
        static func edge(_ i: Int, _ range: (lo: Int32, hi: Int32)) -> Int { max(min(i, Int(range.hi) - 1), Int(range.lo)) }

        /// What one destination tile reads: per cell, the box of every tap its pixels take there.
        struct Plan {
            var tile: PixelRect
            /// By `a * levels + b`.
            var boxes: [PixelRect]
        }

        func plan(_ tile: PixelRect, _ src: some OctaveSource) -> Plan? {
            guard TransformKit.footprint(setup, tile) != nil, let reads = TransformKit.footprint(setup, tile, margin: 3 + Self.reach), src.hasData(in: reads)
            else { return nil }
            // Bounds as (x0, y0, −x1, −y1), so one `min` grows them.
            let none = SIMD4<Int32>(repeating: .max)
            var bounds = [SIMD4<Int32>](repeating: none, count: Self.levels * Self.levels)
            for y in tile.y0..<tile.y1 {
                for x in tile.x0..<tile.x1 {
                    guard let f = filter(x, y) else { continue }
                    for i in 0..<2 {
                        let ex = f.x.entry(i)
                        guard ex.w > 0 else { continue }
                        let sx = Self.span(f.u, ex.a, ex.r), cx = columns[ex.a]
                        for j in 0..<2 {
                            let ey = f.y.entry(j)
                            guard ey.w > 0 else { continue }
                            let sy = Self.span(f.v, ey.a, ey.r), cy = rows[ey.a]
                            let box = SIMD4<Int32>(Int32(Self.edge(sx.first, cx)), Int32(Self.edge(sy.first, cy)),
                                                   Int32(-Self.edge(sx.last, cx) - 1), Int32(-Self.edge(sy.last, cy) - 1))
                            let k = ex.a * Self.levels + ey.a
                            bounds[k] = pointwiseMin(bounds[k], box)
                        }
                    }
                }
            }
            if bounds.allSatisfy({ $0 == none }) { return nil }
            let boxes = bounds.enumerated().map { k, b in
                b == none ? PixelRect.empty : PixelRect(x0: b.x, y0: b.y, x1: -b.z, y1: -b.w).intersect(cell(k / Self.levels, k % Self.levels))
            }
            return Plan(tile: tile, boxes: boxes)
        }

        /// The source pixels an octave `a` reduction reads for its pixels `lo..<hi`: its filter reaches
        /// under 2 · 2ᵃ past a pixel's own.
        static func reads(_ a: Int, _ lo: Int32, _ hi: Int32) -> (Int32, Int32) {
            let pad = a > 0 ? (2 << a) + 4 : 0
            return (Int32(clamping: (Int(lo) << a) - pad), Int32(clamping: (Int(hi) << a) + pad))
        }

        /// The cells with the pixels of `parts` (by `a * levels + b`), those of one `a` sharing the
        /// reduction along x. Cell (0, 0) is `src`. Reductions repeat the source rect's edges, so that
        /// only a pixel's coverage softens the outline.
        func cells<S: OctaveSource>(_ src: S, _ parts: [PixelRect]) throws -> [S?] {
            var out = [S?](repeating: nil, count: parts.count)
            if !parts[0].isEmpty { out[0] = src }
            for a in 0..<Self.levels {
                let wanted = (0..<Self.levels).filter { (a, $0) != (0, 0) && !parts[a * Self.levels + $0].isEmpty }
                func strip(_ b: Int) -> PixelRect {
                    let p = parts[a * Self.levels + b], (y0, y1) = Self.reads(b, p.y0, p.y1)
                    return PixelRect(x0: p.x0, y0: y0, x1: p.x1, y1: y1)
                }
                let need = wanted.reduce(PixelRect.empty) { $0.union(strip($1)) }
                if need.isEmpty { continue }
                let (x0, x1) = Self.reads(a, need.x0, need.x1)
                var shared = src.cropped(to: PixelRect(x0: x0, y0: need.y0, x1: x1, y1: need.y1).intersect(setup.srcRect))
                if a > 0 { shared = try shared.reduced(sx: Self.scale(a), sy: 1, canvas: setup.srcRect) }
                for b in wanted {
                    let part = shared.cropped(to: strip(b).intersect(cell(a, 0)))
                    out[a * Self.levels + b] = b > 0 ? try part.reduced(sx: 1, sy: Self.scale(b), canvas: cell(a, 0)) : part
                }
            }
            return out
        }

        /// The normalised weights of the bicubic kernel widened by `r` around `p` for the pixels it reads
        /// of a row `range`, and the first and last of those. A tap past the row's edge counts on the
        /// outermost pixel.
        @inline(__always)
        static func weights(_ s: (p: Double, first: Int, last: Int), _ r: Double, _ range: (lo: Int32, hi: Int32),
                            _ w: UnsafeMutablePointer<Double>) -> (first: Int, last: Int) {
            let a = edge(s.first, range), b = edge(s.last, range)
            for i in 0...(b - a) { w[i] = 0 }
            var sum = 0.0
            for i in s.first...s.last {
                let k = ResampleKit.keysWeight((s.p - Double(i)) / r, -0.5)
                w[edge(i, range) - a] += k
                sum += k
            }
            for i in 0...(b - a) { w[i] /= sum }
            return (a, b)
        }

        /// Adds what a pixel reads of its octave cells' `windows` to `acc`. `tmp` holds
        /// 2 · `maxTaps` + `n` values.
        @inline(__always)
        private func filtered(_ f: PixelFilter, _ windows: [[Float]], _ boxes: [PixelRect], _ n: Int, _ acc: UnsafeMutablePointer<Double>,
                              _ tmp: UnsafeMutablePointer<Double>) {
            let wx = tmp, wy = wx + Self.maxTaps, line = wy + Self.maxTaps
            for i in 0..<2 {
                let ex = f.x.entry(i)
                guard ex.w > 0 else { continue }
                let (x0, x1) = Self.weights(Self.span(f.u, ex.a, ex.r), ex.r, columns[ex.a], wx)
                for j in 0..<2 {
                    let ey = f.y.entry(j)
                    guard ey.w > 0 else { continue }
                    let k = ex.a * Self.levels + ey.a, box = boxes[k]
                    if windows[k].isEmpty { continue }
                    let (y0, y1) = Self.weights(Self.span(f.v, ey.a, ey.r), ey.r, rows[ey.a], wy)
                    windows[k].withUnsafeBufferPointer { px in
                        for ty in y0...y1 {
                            let row = px.baseAddress! + ((ty - Int(box.y0)) * box.width + x0 - Int(box.x0)) * n
                            let w = wy[ty - y0] * ex.w * ey.w
                            if n == 4 {
                                var sum = SIMD4<Double>.zero
                                for tx in 0...(x1 - x0) {
                                    sum += SIMD4(SIMD4(row[tx * 4], row[tx * 4 + 1], row[tx * 4 + 2], row[tx * 4 + 3])) * wx[tx]
                                }
                                for c in 0..<4 { acc[c] += sum[c] * w }
                                continue
                            }
                            for c in 0..<n { line[c] = 0 }
                            for tx in 0...(x1 - x0) {
                                let k = wx[tx]
                                for c in 0..<n { line[c] += Double(row[tx * n + c]) * k }
                            }
                            for c in 0..<n { acc[c] += line[c] * w }
                        }
                    }
                }
            }
        }

        /// The straight pixels of a planned tile, `n` channels each (alpha last), or nil when it stays
        /// empty.
        func render<S: OctaveSource>(_ plan: Plan, _ cells: [S?], n: Int) -> [Float]? {
            let tile = plan.tile, a = n - 1
            var windows = [[Float]](repeating: [], count: cells.count)
            var any = false
            for (k, box) in plan.boxes.enumerated() where !box.isEmpty {
                guard let cell = cells[k], cell.hasData(in: box) else { continue }
                windows[k] = cell.samples(box)
                premultiply(&windows[k], n, true)
                any = true
            }
            if !any { return nil }
            var out = [Float](repeating: 0, count: tile.area * n)
            var drawn = false
            withUnsafeTemporaryAllocation(of: Double.self, capacity: 2 * Self.maxTaps + 2 * n) { tmp in
                let acc = tmp.baseAddress!, rest = acc + n
                for y in tile.y0..<tile.y1 {
                    for x in tile.x0..<tile.x1 {
                        guard let f = filter(x, y) else { continue }
                        for c in 0..<n { acc[c] = 0 }
                        filtered(f, windows, plan.boxes, n, acc, rest)
                        let alpha = min(max(acc[a] * f.coverage, 0), 1)
                        if !(alpha > 0) { continue }
                        drawn = true
                        let o = (Int(y - tile.y0) * tile.width + Int(x - tile.x0)) * n
                        // The colour is divided by the unclamped alpha, which can overshoot 1 (photocraft #6203).
                        for c in 0..<a { out[o + c] = Float(acc[c] / acc[a]) }
                        out[o + a] = Float(alpha)
                    }
                }
            }
            return drawn ? out : nil
        }

        /// Whether a bound shows that no pixel is reduced: the direct samplers, which draw nothing more
        /// than 1 px off the source, draw such a map. It asks about the whole source, not a clip, so a
        /// clip is drawn as the whole warp is. With J the Jacobian and w²J linear in the source point,
        /// J⁻¹ is w · adj(w²J) / det H: over a patch its norm is at most the corners' largest |w| times
        /// their largest |w²J|, over |det H|, and where that is at most 1 every direction keeps its size.
        func enlarges() -> Bool {
            let r = setup.srcRect, m = 1.0, steps = 16, k = h.m
            let det = abs(k[0] * (k[4] * k[8] - k[5] * k[7]) - k[1] * (k[3] * k[8] - k[5] * k[6]) + k[2] * (k[3] * k[7] - k[4] * k[6]))
            let dx = (Double(r.width) + 2 * m) / Double(steps), dy = (Double(r.height) + 2 * m) / Double(steps)
            var grid: [(w: Double, norm: Double)] = []
            for j in 0...steps {
                for i in 0...steps {
                    let u = Double(r.x0) - m + Double(i) * dx, v = Double(r.y0) - m + Double(j) * dy, w = h.w(u, v)
                    grid.append((w, TransformKit.stretches(h.jacobian(u, v)).most * w * w))
                }
            }
            guard grid.allSatisfy({ $0.w > 0 }) || grid.allSatisfy({ $0.w < 0 }), grid.allSatisfy({ $0.norm > 0 }) else { return false }
            return (0..<steps * steps).allSatisfy { p in
                let a = p / steps * (steps + 1) + p % steps, corners = [grid[a], grid[a + 1], grid[a + steps + 1], grid[a + steps + 2]]
                return corners.map { abs($0.w) }.max()! * corners.map(\.norm).max()! <= det
            }
        }

        /// What every destination tile reads, or nil for a map that the direct samplers draw.
        func plans(_ src: some OctaveSource) -> [Plan]? {
            if enlarges() { return nil }
            let tiles = TransformKit.tiles(setup.dst)
            return Self.concurrently(tiles.count) { plan(tiles[$0], src) }.compactMap { $0 }
        }

        /// The planned tiles that aren't empty, as straight pixels of `n` channels.
        func draw<S: OctaveSource>(_ plans: [Plan], _ src: S, n: Int) throws -> [(PixelRect, [Float])] {
            var parts = [PixelRect](repeating: .empty, count: Self.levels * Self.levels)
            for p in plans { for (k, b) in p.boxes.enumerated() where !b.isEmpty { parts[k] = parts[k].union(b) } }
            let cells = try cells(src, parts)
            return Self.concurrently(plans.count) { i in render(plans[i], cells, n: n).map { (plans[i].tile, $0) } }.compactMap { $0 }
        }

        /// `body` over `0..<n` in parallel, in order.
        static func concurrently<T>(_ n: Int, _ body: (Int) -> T?) -> [T?] {
            var out = [T?](repeating: nil, count: n)
            out.withUnsafeMutableBufferPointer { b in
                let o = UnsafeSendable(b)
                parallelFor(n) { o.value[$0] = body($0) }
            }
            return out
        }
    }
}
