// Port of photocraft-engine (crates/engine/src/pixels.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// Destructive pixel operations on layers: Image › Adjustments through PCRender's adjustment kernels
// (the same `PreparedAdjustment` adjustment layers composite with), fills and clears through the
// selection, pixel remaps (flips, rotations), and merging layers through the compositor.
// Untouched pixels are never re-encoded (a CMYK pixel round-tripped through RGB would drift), and
// work runs tile by tile in parallel.

import Dispatch
import Foundation
import PCDocument
import PCFoundation
import PCRender
import Synchronization

public enum Pixels {
    /// Composite `solo`'s visible layers inside their composite bounds (effects included) into a
    /// surface of `format` (photocraft `composite_layers`).
    public static func compositeLayers(_ solo: Document, format: PixelFormat, background: SIMD3<Float>? = nil,
                                       renderer: EngineRenderer = .shared) throws -> Surface {
        let canvas = solo.bounds
        var area = PixelRect.empty
        for l in solo.layers where l.visible {
            let b = LayerGeometry.compositeBounds(l, canvas: canvas, light: solo.globalLight, pixels: { renderer.rasterizer.surfaceFor($0, solo) }) ?? canvas
            if !b.isEmpty { area = area.isEmpty ? b : area.union(b) }
        }
        area = area.intersect(canvas)
        if area.isEmpty { return Surface(format: format) }
        return try renderer.compositeToSurface(solo, rect: area, format: format, background: background)
    }

    /// `compositeLayers` without cropping to the canvas: merging layers keeps their pixels outside it (photocraft
    /// #5067 `composite_layers_uncropped`).
    public static func compositeLayersUncropped(_ solo: Document, format: PixelFormat, renderer: EngineRenderer = .shared) throws -> Surface {
        let canvas = solo.bounds
        var area = PixelRect.empty
        for l in solo.layers where l.visible {
            let b = LayerGeometry.compositeBoundsUncropped(l, canvas: canvas, light: solo.globalLight, pixels: { renderer.rasterizer.surfaceFor($0, solo) }) ?? canvas
            if !b.isEmpty { area = area.isEmpty ? b : area.union(b) }
        }
        if area.isEmpty { return Surface(format: format) }
        try checkRenderArea(area, format)
        return try renderer.compositeToSurface(solo, rect: area, format: format, effectArea: area)
    }

    /// Most bytes of tiles one new layer may take (photocraft `MAX_LAYER_BYTES`).
    static let maxLayerBytes: UInt64 = 32 << 30

    /// Refuses, before anything is rendered, a merge whose layer would be past `maxLayerBytes`, or whose bands (the
    /// area's full width) would be past the compositor's limit: layers millions of pixels apart (photocraft
    /// `check_render_area`).
    static func checkRenderArea(_ area: PixelRect, _ format: PixelFormat, _ what: String = "merging the layers") throws {
        let (w, h) = (UInt64(Int64(area.x1) - Int64(area.x0)), UInt64(Int64(area.y1) - Int64(area.y0)))
        let rows = min(h, UInt64(DocumentCompositor.bandRows(width: Int(w), requested: 0)))
        let perTile = UInt64(tileSize) * UInt64(tileSize) * UInt64(format.bytesPerPixel)
        // One more tile a side: the area may straddle their edges.
        let (tiles, o1) = (w / UInt64(tileSize) + 2).multipliedReportingOverflow(by: h / UInt64(tileSize) + 2)
        let (bytes, o2) = tiles.multipliedReportingOverflow(by: perTile)
        if w * rows > DocumentCompositor.maxRenderPixels || o1 || o2 || bytes > maxLayerBytes {
            throw EngineError.other("\(what) would render a \(w) × \(h) px area, more than one layer can hold; the document was not changed")
        }
    }

    /// Runs `body` over the tiles of `r` in parallel and writes each tile's output back.
    static func perTile(_ s: inout Surface, _ r: PixelRect, _ body: @Sendable (PixelRect, [Float]) -> [Float]?) {
        perTile(&s, r, r.tiles, body)
    }

    /// `perTile` over the given tiles only, each cut to `r`.
    static func perTile(_ s: inout Surface, _ r: PixelRect, _ tiles: [TileCoord], _ body: @Sendable (PixelRect, [Float]) -> [Float]?) {
        let src = s
        let results = Mutex<[(PixelRect, [Float])]>([])
        DispatchQueue.concurrentPerform(iterations: tiles.count) { i in
            let tr = tiles[i].rect.intersect(r)
            if tr.isEmpty { return }
            if let out = body(tr, src.readRegion(tr)) { results.withLock { $0.append((tr, out)) } }
        }
        for (tr, out) in results.withLock({ $0 }) { s.writeRegion(tr, out) }
    }

    /// Applies `adj` destructively to a surface (any model and depth, via straight RGBA) through
    /// the selection; `mode` is the document's (photocraft `adjust_surface`).
    /// Most bytes of tiles an adjustment may materialize beyond the ones a surface stores: two
    /// distant tiles make the content bounds a grid of millions of tiles that hold nothing
    /// (photocraft #8954 `MAX_UNSTORED_BYTES`).
    static let maxUnstoredBytes: UInt64 = 1 << 30

    /// Bytes the tiles of the grid over `r` take beyond the `stored` ones, in format `fmt`.
    static func unstoredBytes(_ r: PixelRect, stored: UInt64, _ fmt: PixelFormat) -> UInt64 {
        let tiles = r.tileCount >= stored ? r.tileCount - stored : 0
        let perTile = UInt64(tileSize) * UInt64(tileSize) * UInt64(fmt.bytesPerPixel)
        let (bytes, over) = tiles.multipliedReportingOverflow(by: perTile)
        return over ? .max : bytes
    }

    public static let tooSparse = "the adjustment would have to fill too large an area around the pixels the layer holds"

    /// The surface's stored tiles that reach into `r`.
    static func storedTiles(_ s: Surface, in r: PixelRect) -> [TileCoord] {
        s.tileCoords.filter { !$0.rect.intersect(r).isEmpty }
    }

    public static func adjustSurface(_ s: inout Surface, _ adj: Adjustment, selection: Surface?, mode: ColorMode) throws {
        var r = s.contentBounds
        // Pixels outside the selection keep their tiles (shared with history).
        if let sel = selection { r = r.intersect(sel.contentBounds) }
        if r.isEmpty { return }
        let fmt = s.format
        // Two distant tiles make the content bounds a grid of millions of tiles that hold nothing.
        // Past a budget a transparent default needs only the stored tiles adjusted (the gaps stay
        // transparent); an opaque default would change under the adjustment everywhere in that
        // grid, so the adjustment is refused rather than left half applied.
        let stored = storedTiles(s, in: r)
        let transparent = fmt.alpha && (s.defaultPixelValue.last ?? 1) <= 0
        let over = unstoredBytes(r, stored: UInt64(stored.count), fmt) > maxUnstoredBytes
        if over && !transparent { throw EngineError.other(tooSparse) }
        let prepared = prepare(adj, fmt, mode)
        perTile(&s, r, over ? stored : r.tiles) { tr, raw in
            let out = adjusted(raw, tr, fmt, prepared, selection)
            return out == raw ? nil : out
        }
    }

    /// Applies `adj` to a layer mask through the selection. Without a selection the default pixel
    /// changes too (a mask reaches past the canvas): Invert turns reveal-all into hide-all (#780).
    public static func adjustMask(_ s: inout Surface, _ adj: Adjustment, selection: Surface?) throws {
        let fmt = s.format
        let prepared = prepare(adj, fmt, .grayscale)
        if let sel = selection {
            let r = sel.contentBounds
            if r.isEmpty { return }
            // Tile by tile, and only where the selection stores something (it is unselected, so
            // unchanged, elsewhere): its content bounds can span a grid of mostly nothing.
            let sparse = sel.defaultPixelValue.allSatisfy { $0 == 0 }
            let tiles: [PixelRect]
            if sparse {
                tiles = storedTiles(sel, in: r).map { $0.rect.intersect(r) }
            } else {
                // Unselected pixels count too, so every tile of the span is adjusted, one at a
                // time, and the span is bounded by what that writes.
                if unstoredBytes(r, stored: 0, fmt) > maxUnstoredBytes { throw EngineError.other(tooSparse) }
                tiles = r.tiles.map { $0.rect.intersect(r) }
            }
            for t in tiles where !t.isEmpty { s.writeRegion(t, adjusted(s.readRegion(t), t, fmt, prepared, sel)) }
            if !tiles.isEmpty { s.prune() }
            return
        }
        let unit = PixelRect(x: 0, y: 0, width: 1, height: 1)
        let def = adjusted(s.defaultPixelValue, unit, fmt, prepared, nil)
        var out = Surface.withDefault(fmt, def)
        // Everything the mask doesn't store reads as its default, which `out` already holds
        // adjusted. So only the stored tiles are adjusted, not the rectangle around them.
        for c in s.tileCoords { out.writeRegion(c.rect, adjusted(s.readRegion(c.rect), c.rect, fmt, prepared, nil)) }
        out.prune()
        s = out
    }

    static func prepare(_ adj: Adjustment, _ fmt: PixelFormat, _ mode: ColorMode) -> PreparedAdjustment {
        // 32-bit documents get the float behaviour of an adjustment layer there (Levels doesn't
        // clip); integer depths keep the unrounded, clipped curves.
        let depth: SampleType? = fmt.sample == .f32 ? .f32 : nil
        return PreparedAdjustment(adj, transfer: Transfer.forDocument(mode: mode, depth: fmt.sample), depth: depth, mode: mode)
    }

    /// `raw` (pixels of `r` in `fmt`) with the adjustment applied through the selection, encoded.
    static func adjusted(_ raw: [Float], _ r: PixelRect, _ fmt: PixelFormat, _ adj: PreparedAdjustment, _ selection: Surface?) -> [Float] {
        let orig = PixelCodec.toRGBA(fmt, raw: raw)
        var buf = RGBABuffer(rect: r, px: orig)
        adj.apply(to: &buf)
        let cov = selection.map { $0.coverage(r) }
        var mixed = buf.px
        if let cov {
            for i in mixed.indices {
                let k = cov[i]
                mixed[i] = orig[i] + (buf.px[i] - orig[i]) * k
            }
        }
        // Pixels the adjustment left alone keep their exact encoding.
        var out = PixelCodec.fromRGBA(fmt, rgba: mixed)
        let ch = fmt.channels
        for i in mixed.indices where mixed[i] == orig[i] {
            for k in 0..<ch { out[i * ch + k] = raw[i * ch + k] }
        }
        return out
    }

    /// Fills `area` with a straight RGBA colour through the selection's coverage (photocraft
    /// `try_fill_surface`); `lockTransparency` keeps alpha.
    public static func fillSurface(_ s: inout Surface, _ area: PixelRect, color: SIMD4<Float>, selection: Surface?, lockTransparency: Bool) {
        let fmt = s.format
        let r = area
        if r.isEmpty { return }
        perTile(&s, r) { tr, raw in
            let cov = selection.map { $0.coverage(tr) }
            var out = raw
            var changed = false
            let ch = fmt.channels
            raw.withUnsafeBufferPointer { p in
                for i in 0..<tr.area {
                    let k = cov?[i] ?? 1
                    if k <= 0 { continue }
                    let d = PixelCodec.toRGBA(fmt, p, i * ch)
                    let sa = color.w * k
                    let oa = sa + d.w * (1 - sa)
                    var o = SIMD4<Float>(0, 0, 0, 0)
                    if oa > 0 {
                        let rgb = (SIMD3(color.x, color.y, color.z) * sa + SIMD3(d.x, d.y, d.z) * d.w * (1 - sa)) / oa
                        o = SIMD4(rgb, 0)
                    }
                    o.w = lockTransparency ? d.w : oa
                    let enc = fmt.components(fromRGBA: o)
                    for c in 0..<ch { out[i * ch + c] = enc[c] }
                    changed = true
                }
            }
            return changed ? out : nil
        }
    }

    /// Clears pixels (makes them transparent) within the selection (photocraft `try_clear_surface`).
    public static func clearSurface(_ s: inout Surface, _ area: PixelRect, selection: Surface?) {
        let fmt = s.format
        guard fmt.alpha, !area.isEmpty else { return }
        let ch = fmt.channels
        perTile(&s, area) { tr, raw in
            let cov = selection.map { $0.coverage(tr) }
            var out = raw
            var changed = false
            for i in 0..<tr.area {
                let k = cov?[i] ?? 1
                if k <= 0 { continue }
                let a = raw[i * ch + ch - 1] * (1 - k)
                if a <= 0 {
                    for c in 0..<ch { out[i * ch + c] = 0 }
                } else {
                    out[i * ch + ch - 1] = a
                }
                changed = true
            }
            return changed ? out : nil
        }
        s.prune()
    }

    /// Remaps a surface through a pixel-coordinate permutation (flips, right-angle rotations):
    /// the content rectangle's image is computed from its corners (photocraft `remap_surface`).
    public static func remapSurface(_ s: Surface, _ map: (Int32, Int32) -> (Int32, Int32)) -> Surface {
        var out = Surface.withDefault(s.format, s.defaultPixelValue)
        let r = s.contentBounds
        if r.isEmpty { return out }
        let corners = [map(r.x0, r.y0), map(r.x1 - 1, r.y0), map(r.x0, r.y1 - 1), map(r.x1 - 1, r.y1 - 1)]
        let dst = PixelRect(x0: corners.map(\.0).min()!, y0: corners.map(\.1).min()!, x1: corners.map(\.0).max()! + 1, y1: corners.map(\.1).max()! + 1)
        guard dst.area == r.area else {
            // Not a permutation of the rectangle: fall back to pixel writes.
            let n = s.channels, raw = s.readRegion(r), w = r.width
            for i in 0..<r.area {
                let (x, y) = (r.x0 + Int32(i % w), r.y0 + Int32(i / w))
                let (nx, ny) = map(x, y)
                out.setPixel(x: nx, y: ny, Array(raw[(i * n)..<(i * n + n)]))
            }
            out.prune()
            return out
        }
        let bpp = s.format.bytesPerPixel
        let src = s.readInterleaved(r)
        var bytes = [UInt8](repeating: 0, count: dst.area * bpp)
        let w = r.width, dw = dst.width
        src.withUnsafeBytes { sp in
            bytes.withUnsafeMutableBytes { dp in
                for i in 0..<r.area {
                    let (x, y) = (r.x0 + Int32(i % w), r.y0 + Int32(i / w))
                    let (nx, ny) = map(x, y)
                    let o = (Int(ny - dst.y0) * dw + Int(nx - dst.x0)) * bpp
                    dp.baseAddress!.advanced(by: o).copyMemory(from: sp.baseAddress!.advanced(by: i * bpp), byteCount: bpp)
                }
            }
        }
        out.writeInterleaved(dst, bytes)
        out.prune()
        return out
    }

    /// Merge `upper` onto `lower`, producing a pixel layer that keeps `lower`'s id, name, blend
    /// mode and locks (Layer › Merge Down).
    public static func mergeDown(_ doc: Document, lower: Layer, upper: Layer, renderer: EngineRenderer = .shared) throws -> Layer {
        let format = doc.pixelFormat
        // The pair is rendered with the document's own global light, patterns and colour profile.
        var tmp = doc
        tmp.layers = [lower, upper]
        // A Background stays canvas-sized; any other layer keeps the pixels outside the canvas (photocraft #5067).
        let s = doc.isBackground(lower.id) ? try compositeLayers(tmp, format: format, renderer: renderer)
            : try compositeLayersUncropped(tmp, format: format, renderer: renderer)
        var merged = Layer(name: lower.name, content: .raster(s))
        merged.id = lower.id
        merged.blend = lower.blend
        merged.opacity = 1
        merged.locks = lower.locks
        return merged
    }

    /// `color` (straight RGBA) converted to a format's channels.
    public static func encoded(_ fmt: PixelFormat, _ color: SIMD4<Float>) -> [Float] { fmt.components(fromRGBA: color) }
}

extension PlatformRasterizer {
    /// A layer's pixels for bounds computations: stored, else rendered (type, shapes).
    func surfaceFor(_ l: Layer, _ doc: Document) -> Surface? {
        if let s = l.surface { return s }
        switch l.content {
        case .text, .shape, .smart: return rasterize(l, in: doc)
        default: return nil
        }
    }
}
