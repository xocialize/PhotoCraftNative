// Port of photocraft-algo (crates/algo/src/transform/per_pixel.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// Bicubic by a perspective map (a Distort): each destination pixel is filtered for its own reduction,
// along each source axis, because no single prefilter fits a map that shrinks every part of the
// source by a different amount (photocraft #4864, #27069).
//
// The source is reduced by 2⁻ᵃ along x and 2⁻ᵇ along y into octave cells (a, b), (0, 0) being the
// source itself. A pixel samples, along each axis, the finest octave no smaller than its own factor,
// with the sampler's kernel widened by what that octave leaves, and fades into the next octave before
// the kernel gets twice as wide. Cells are built only where a pixel reads them. A pixel that isn't
// reduced samples the source as `renderTile` does; where the outline is reduced it fades like the
// reduced image of an affine warp, over about one destination pixel.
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
    /// Image Size (Bicubic) by (`sx`, `sy`) about the document origin.
    func reduced(sx: Double, sy: Double) throws -> Self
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
    func reduced(sx: Double, sy: Double) -> SurfaceCell {
        SurfaceCell(surface: Resample.resizeSurface(surface, sx: sx, sy: sy, filter: .bicubic, on: .cpu))
    }
    func samples(_ r: PixelRect) -> [Float] { surface.readRegion(r) }
}

struct ImageCell: OctaveSource {
    let image: FloatImage
    let context: FilterContext
    let backend: Backend
    func hasData(in r: PixelRect) -> Bool { !r.intersect(image.rect).isEmpty }
    func cropped(to r: PixelRect) -> ImageCell { ImageCell(image: image.crop(r.intersect(image.rect)), context: context, backend: backend) }
    func reduced(sx: Double, sy: Double) throws -> ImageCell {
        if image.rect.isEmpty { return self }
        return ImageCell(image: try Resample.resize(image, sx: sx, sy: sy, filter: .bicubic, context: context, on: backend), context: context, backend: backend)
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
        /// The destination and the source, with `wLo` taken over all a drawn pixel can lie beyond the
        /// source, so that a tile is skipped only when none of its pixels draws.
        let setup: Setup
        /// The columns and rows of every octave's cells.
        let columns: [(lo: Int32, hi: Int32)]
        let rows: [(lo: Int32, hi: Int32)]

        /// nil when nothing is drawn.
        init?(srcRect: PixelRect, h: Homography, clip: PixelRect?) {
            guard var s = TransformKit.setup(srcRect: srcRect, h: h, clip: clip) else { return nil }
            if let side = s.side {
                let m = Double(Self.reach)
                let far = [(srcRect.x0, srcRect.y0, -m, -m), (srcRect.x1, srcRect.y0, m, -m), (srcRect.x1, srcRect.y1, m, m), (srcRect.x0, srcRect.y1, -m, m)]
                    .map { side * h.w(Double($0.0) + $0.2, Double($0.1) + $0.3) }
                s.wLo = 1 / far.reduce(0, max)
            }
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

            /// Not reduced: the sampler's own kernel on the source.
            @inline(__always)
            var plain: Bool { octave == 0 && widen == 1 && next == 0 }

            /// Entry `i` (0 or 1): its octave, kernel factor and weight, 0 for one it doesn't read.
            @inline(__always)
            func entry(_ i: Int) -> (a: Int, r: Double, w: Double) { i == 0 ? (octave, widen, 1 - next) : (octave + 1, 1, next) }
        }

        /// A destination pixel's filter: its source point and each axis's octaves.
        struct PixelFilter {
            var u: Double
            var v: Double
            var x: Axis
            var y: Axis
            var plain: Bool { x.plain && y.plain }
        }

        /// The filter of destination pixel (`x`, `y`), or nil when it draws nothing.
        @inline(__always)
        func filter(_ x: Int32, _ y: Int32) -> PixelFilter? {
            let px = Double(x) + 0.5, py = Double(y) + 0.5
            if let side = setup.side, !(side * setup.inv.w(px, py) > 0) { return nil }
            let (u, v) = setup.inv.apply(px, py)
            let r = setup.srcRect, m = Double(Self.reach)
            // No pixel further out than a filter reaches (nor a NaN) draws.
            guard u >= Double(r.x0) - m, u <= Double(r.x1) + m, v >= Double(r.y0) - m, v <= Double(r.y1) + m else { return nil }
            // Unlike a whole-layer factor, one just below 1 isn't rounded to 1: the filter must change
            // continuously from pixel to pixel.
            let (fx, fy) = TransformKit.axisFactors(h.jacobian(u, v)) { $0.isFinite && $0 > 0 ? min(max($0, 1.0 / 64), 1) : 1 }
            return PixelFilter(u: u, v: v, x: Axis(fx), y: Axis(fy))
        }

        /// Where a kernel widened by `r` reads in octave `a` for the source coordinate `u`: its centre
        /// and the first and last pixel, nil when it draws nothing because even the outermost pixel of
        /// the cell's `lo..<hi` lies beyond the kernel's positive part.
        @inline(__always)
        static func span(_ u: Double, _ a: Int, _ r: Double, _ range: (lo: Int32, hi: Int32)) -> (p: Double, first: Int, last: Int)? {
            let p = u * scale(a) - 0.5
            if p < Double(range.lo) - r || p > Double(range.hi) - 1 + r { return nil }
            return (p, Int((p - 2 * r).rounded(.down)) + 1, Int((p + 2 * r).rounded(.up)) - 1)
        }

        /// What one destination tile reads: per cell, the box of every tap its pixels take there.
        struct Plan {
            var tile: PixelRect
            /// By `a * levels + b`.
            var boxes: [PixelRect]
            /// Whether no pixel of the tile is reduced.
            var plain: Bool
        }

        func plan(_ tile: PixelRect, _ src: some OctaveSource) -> Plan? {
            guard let foot = TransformKit.footprint(setup, tile, margin: Self.reach), src.hasData(in: foot) else { return nil }
            // Bounds as (x0, y0, −x1, −y1), so one `min` grows them.
            let none = SIMD4<Int32>(repeating: .max)
            var bounds = [SIMD4<Int32>](repeating: none, count: Self.levels * Self.levels)
            var plain = true
            for y in tile.y0..<tile.y1 {
                for x in tile.x0..<tile.x1 {
                    guard let f = filter(x, y) else { continue }
                    for i in 0..<2 {
                        let ex = f.x.entry(i)
                        guard ex.w > 0, let sx = Self.span(f.u, ex.a, ex.r, columns[ex.a]) else { continue }
                        for j in 0..<2 {
                            let ey = f.y.entry(j)
                            guard ey.w > 0, let sy = Self.span(f.v, ey.a, ey.r, rows[ey.a]) else { continue }
                            let box = SIMD4<Int32>(Int32(clamping: sx.first), Int32(clamping: sy.first), Int32(clamping: -sx.last - 1), Int32(clamping: -sy.last - 1))
                            let k = ex.a * Self.levels + ey.a
                            if !f.plain { plain = false }
                            bounds[k] = pointwiseMin(bounds[k], box)
                        }
                    }
                }
            }
            if bounds.allSatisfy({ $0 == none }) { return nil }
            let boxes = bounds.enumerated().map { k, b in
                b == none ? PixelRect.empty : PixelRect(x0: b.x, y0: b.y, x1: -b.z, y1: -b.w).intersect(cell(k / Self.levels, k % Self.levels))
            }
            return Plan(tile: tile, boxes: boxes, plain: plain)
        }

        /// The source pixels an octave `a` reduction reads for its pixels `lo..<hi`: its filter reaches
        /// under 2 · 2ᵃ past a pixel's own.
        static func reads(_ a: Int, _ lo: Int32, _ hi: Int32) -> (Int32, Int32) {
            let pad = a > 0 ? (2 << a) + 4 : 0
            return (Int32(clamping: (Int(lo) << a) - pad), Int32(clamping: (Int(hi) << a) + pad))
        }

        /// The cells with the pixels of `parts` (by `a * levels + b`), those of one `a` sharing the
        /// reduction along x. Cell (0, 0) is `src`.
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
                if a > 0 { shared = try shared.reduced(sx: Self.scale(a), sy: 1) }
                for b in wanted {
                    let cell = shared.cropped(to: strip(b).intersect(cell(a, 0)))
                    out[a * Self.levels + b] = b > 0 ? try cell.reduced(sx: 1, sy: Self.scale(b)) : cell
                }
            }
            return out
        }

        /// The weights of the bicubic kernel widened by `r` around `p` for the pixels `first...last`,
        /// normalised.
        @inline(__always)
        static func weights(_ p: Double, _ r: Double, _ first: Int, _ last: Int, _ w: UnsafeMutablePointer<Double>) {
            var sum = 0.0
            for i in first...last {
                let k = ResampleKit.keysWeight((p - Double(i)) / r, -0.5)
                w[i - first] = k
                sum += k
            }
            for i in 0...(last - first) { w[i] /= sum }
        }

        /// Adds what an unreduced pixel reads of the source to `acc`, bit for bit as `renderTile` does, so
        /// that a clip without any reduced pixel, which that draws, matches a larger one.
        @inline(__always)
        private func direct(_ f: PixelFilter, _ px: [Float], _ box: PixelRect, _ n: Int, _ acc: UnsafeMutablePointer<Double>) {
            if px.isEmpty || Self.span(f.u, 0, 1, columns[0]) == nil || Self.span(f.v, 0, 1, rows[0]) == nil { return }
            let u = f.u - 0.5, v = f.v - 0.5, ix = Int(u.rounded(.down)), iy = Int(v.rounded(.down))
            let cx = catmullRom(u - Double(ix)), cy = catmullRom(v - Double(iy))
            let wx = SIMD4(cx.0, cx.1, cx.2, cx.3), wy = SIMD4(cy.0, cy.1, cy.2, cy.3)
            px.withUnsafeBufferPointer { p in
                for j in 0..<4 {
                    let y = iy - 1 + j
                    if y < Int(box.y0) || y >= Int(box.y1) { continue }
                    for i in 0..<4 {
                        let x = ix - 1 + i
                        if x < Int(box.x0) || x >= Int(box.x1) { continue }
                        let k = wx[i] * wy[j], o = ((y - Int(box.y0)) * box.width + x - Int(box.x0)) * n
                        for c in 0..<n { acc[c] += Double(p[o + c]) * k }
                    }
                }
            }
        }

        /// Adds what a reduced pixel reads of its octave cells' `windows` to `acc`. `tmp` holds
        /// 2 · `maxTaps` + `n` values.
        @inline(__always)
        private func filtered(_ f: PixelFilter, _ windows: [[Float]], _ boxes: [PixelRect], _ n: Int, _ acc: UnsafeMutablePointer<Double>,
                              _ tmp: UnsafeMutablePointer<Double>) {
            let wx = tmp, wy = wx + Self.maxTaps, line = wy + Self.maxTaps
            for i in 0..<2 {
                let ex = f.x.entry(i)
                guard ex.w > 0, let sx = Self.span(f.u, ex.a, ex.r, columns[ex.a]) else { continue }
                Self.weights(sx.p, ex.r, sx.first, sx.last, wx)
                for j in 0..<2 {
                    let ey = f.y.entry(j)
                    guard ey.w > 0, let sy = Self.span(f.v, ey.a, ey.r, rows[ey.a]) else { continue }
                    let k = ex.a * Self.levels + ey.a, box = boxes[k]
                    if windows[k].isEmpty { continue }
                    let x0 = max(sx.first, Int(box.x0)), x1 = min(sx.last, Int(box.x1) - 1)
                    let y0 = max(sy.first, Int(box.y0)), y1 = min(sy.last, Int(box.y1) - 1)
                    if x0 > x1 || y0 > y1 { continue }
                    Self.weights(sy.p, ey.r, sy.first, sy.last, wy)
                    windows[k].withUnsafeBufferPointer { px in
                        for ty in y0...y1 {
                            let row = px.baseAddress! + ((ty - Int(box.y0)) * box.width + x0 - Int(box.x0)) * n
                            let w = wy[ty - sy.first] * ex.w * ey.w
                            if n == 4 {
                                var sum = SIMD4<Double>.zero
                                for tx in 0...(x1 - x0) {
                                    sum += SIMD4(SIMD4(row[tx * 4], row[tx * 4 + 1], row[tx * 4 + 2], row[tx * 4 + 3])) * wx[x0 - sx.first + tx]
                                }
                                for c in 0..<4 { acc[c] += sum[c] * w }
                                continue
                            }
                            for c in 0..<n { line[c] = 0 }
                            for tx in 0...(x1 - x0) {
                                let k = wx[x0 - sx.first + tx]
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
                        if f.plain { direct(f, windows[0], plan.boxes[0], n, acc) } else { filtered(f, windows, plan.boxes, n, acc, rest) }
                        let alpha = min(max(acc[a], 0), 1)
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

        /// Whether a bound alone shows that no pixel is reduced, which spares a map that enlarges
        /// everywhere its plan. With J the Jacobian and w²J linear in the source point, J⁻¹ is
        /// w · adj(w²J) / det H: over a patch its norm is at most the corners' largest |w| times their
        /// largest |w²J|, over |det H|, and where that is at most 1 every direction keeps its size.
        func enlarges() -> Bool {
            let r = setup.srcRect, m = Double(Self.reach), steps = 16, k = h.m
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

        /// What every destination tile reads, or nil when no pixel is reduced: the direct samplers draw
        /// such a map.
        func plans(_ src: some OctaveSource) -> [Plan]? {
            if enlarges() { return nil }
            let tiles = TransformKit.tiles(setup.dst)
            let plans = Self.concurrently(tiles.count) { plan(tiles[$0], src) }.compactMap { $0 }
            return plans.allSatisfy(\.plain) ? nil : plans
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
