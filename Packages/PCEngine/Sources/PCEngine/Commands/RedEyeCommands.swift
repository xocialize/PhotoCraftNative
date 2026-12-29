// Port of photocraft-engine-paint (crates/engine-paint/src/cmd/redeye_cmds.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// Red Eye tool: click a pupil to neutralize the flash reflection. Toolbar-only (`paint.redEye`,
// empty menu path). The kernel (`RedEye`) runs on a window around each click plus a halo; only the
// pixels whose RGB it changed are re-encoded, so CMYK (K) and Lab values outside the corrected pupil
// stay bit-exact.

import Foundation
import PCAlgo
import PCDocument
import PCFoundation
import PCPaint

enum RedEyeCommands: CommandModule {
    static let name = "redeye_cmds"
    static let cmd = "paint.redEye"
    static let miss = "no red-eye pixels near the click"

    static func bad(_ msg: String) -> EngineError { .bad(cmd, msg) }

    static func num(_ p: JSONValue, _ key: String, _ fallback: Float) throws -> Float {
        guard let v = p[key] else { return fallback }
        guard let x = v.doubleValue, x.isFinite else { throw bad("`\(key)` must be a finite number (got \(v.serialized()))") }
        return Float(x)
    }

    static func coord(_ v: JSONValue) -> Double? { v.doubleValue.flatMap { $0.isFinite ? $0 : nil } }

    static func pixel(_ x: Double, _ y: Double) throws -> (Int32, Int32) {
        guard x.isFinite, y.isFinite else { throw bad("click coordinates must be finite") }
        func clamp(_ v: Double) -> Int32 { Int32(min(max(v, Double(Int32.min)), Double(Int32.max)).rounded(.down)) }
        return (clamp(x), clamp(y))
    }

    /// One click, or a batch of clicks, as document pixels.
    static func clicks(_ p: JSONValue) throws -> [(Int32, Int32)] {
        if let arr = p["points"]?.arrayValue {
            if arr.isEmpty { throw bad("`points` is empty") }
            if arr.count > RedEye.maxPoints { throw bad("at most \(RedEye.maxPoints) points") }
            return try arr.map { q in
                guard let a = q.arrayValue, a.count == 2 else { throw bad("bad point \(q.serialized()) (want [x, y])") }
                guard let x = coord(a[0]), let y = coord(a[1]) else { throw bad("bad point \(q.serialized()) (want [x, y])") }
                return try pixel(x, y)
            }
        }
        switch (p["x"].flatMap(coord), p["y"].flatMap(coord)) {
        case let (x?, y?): return [try pixel(x, y)]
        case (nil, nil) where p["x"] == nil && p["y"] == nil: throw bad("missing `x`,`y` or `points`")
        default: throw bad("`x` and `y` must be finite numbers")
        }
    }

    static func readRect(_ cx: Int32, _ cy: Int32, _ radius: Float) throws -> PixelRect {
        let r: Int32 = radius.isFinite ? Int32(min(max(radius.rounded(.up), 0), 256)) : 64
        let ext = r &+ RedEye.haloRadius()
        let area = PixelRect(x0: sat(Int(cx) - Int(ext)), y0: sat(Int(cy) - Int(ext)), x1: sat(Int(cx) + Int(ext) + 1), y1: sat(Int(cy) + Int(ext) + 1))
        let cap = Int(RedEye.maxWindow)
        if area.isEmpty || area.width * area.height > cap * cap {
            throw bad("pupil window is larger than \(RedEye.maxWindow)² px")
        }
        return area
    }

    static func sat(_ v: Int) -> Int32 { Int32(clamping: v) }

    /// Write back only the pixels whose RGBA changed. Untouched pixels keep their original channel
    /// data, so CMYK (K) and Lab values outside the corrected pupil are never re-encoded.
    static func writeRGBA(_ surf: inout Surface, _ area: PixelRect, _ before: [SIMD4<Float>], _ px: [SIMD4<Float>]) {
        if area.isEmpty { return }
        let fmt = surf.format
        let n = fmt.channels
        let need = area.area
        guard px.count >= need, before.count >= need, n > 0 else { return }
        var data = surf.readRegion(area)
        guard data.count == need * n else { return }
        var enc = [Float](repeating: 0, count: 8)
        for i in 0..<need where rgbChanged(before[i], px[i]) {
            let o = i * n
            let alpha = data[o + n - 1]
            enc.withUnsafeMutableBufferPointer { e in _ = fromRGBA(fmt, px[i], into: e.baseAddress!) }
            for c in 0..<n { data[o + c] = enc[c] }
            if fmt.alpha { data[o + n - 1] = alpha }
        }
        surf.writeRegionSafe(area, &data)
    }

    static func rgbChanged(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> Bool {
        abs(a.x - b.x) > 1e-5 || abs(a.y - b.y) > 1e-5 || abs(a.z - b.z) > 1e-5
    }

    static func mixSelection(_ orig: [SIMD4<Float>], _ px: inout [SIMD4<Float>], _ area: PixelRect, _ sel: Surface) {
        let w = area.width
        if w == 0 { return }
        let cover = sel.coverage(area)
        for i in 0..<min(px.count, orig.count, cover.count) {
            let k = min(max(cover[i], 0), 1)
            if k >= 1 { continue }
            let o = orig[i]
            if k <= 0 { px[i] = o; continue }
            var p = px[i]
            p.x = o.x + (p.x - o.x) * k
            p.y = o.y + (p.y - o.y) * k
            p.z = o.z + (p.z - o.z) * k
            p.w = o.w
            px[i] = p
        }
    }

    static func restoreLocked(_ orig: [SIMD4<Float>], _ px: inout [SIMD4<Float>]) {
        for i in 0..<min(px.count, orig.count) where orig[i].w <= 1e-5 { px[i] = orig[i] }
    }

    static func countChanged(_ orig: [SIMD4<Float>], _ px: [SIMD4<Float>]) -> UInt32 {
        UInt32(clamping: zip(orig, px).filter { rgbChanged($0, $1) }.count)
    }

    static func applyClick(_ surf: inout Surface, _ sel: Surface?, _ lock: Bool, _ click: (Int32, Int32), _ pupil: Float, _ darken: Float,
                           _ clip: PixelRect) throws -> (PixelRect, UInt32) {
        // How far the click searches follows the document's size, not Pupil Size (photocraft #12568); a
        // pupil is measured in at least `RedEye.searchRadius` around it.
        let radius = RedEye.searchRadius(width: clip.width, height: clip.height)
        let area = try readRect(click.0, click.1, max(radius, RedEye.searchRadius)).intersect(clip)
        if area.isEmpty { return (.empty, 0) }
        var px = surf.readRGBA(area)
        let orig = px
        let n = RedEye.applyInWindow(&px, width: area.width, height: area.height, click: click, origin: (area.x0, area.y0), radius: radius,
                                     pupilSize: pupil, darken: darken)
        if n == 0 { return (area, 0) }
        if let sel { mixSelection(orig, &px, area, sel) }
        if lock { restoreLocked(orig, &px) }
        let changed = countChanged(orig, px)
        if changed == 0 { return (area, 0) }
        writeRGBA(&surf, area, orig, px)
        return (area, changed)
    }

    /// photocraft `commands::has_paintable`, then the layer's pixel lock.
    static let enabled: CommandEnabled = { s, _ in
        if Channels.editsChannel(s) { return nil }
        let l: Layer
        switch s.activeLayer() {
        case .failure(let e): return e.description
        case .success(let x): l = x
        }
        if case .raster = l.content {} else if l.mask == nil {
            return "active layer is \(l.content.article) \(l.content.kindName) layer without a mask"
        }
        guard let d = s.active, let id = d.activeLayer else { return "no active layer" }
        let locks = d.doc.effectiveLocks(id)
        if locks.pixels || locks.all { return "the layer \"\(d.doc.layer(id)?.name ?? "layer")\" is locked" }
        return nil
    }

    static func redEye(_ s: Session, _ p: JSONValue) throws -> JSONValue {
        let pts = try clicks(p)
        let pupilRaw = try num(p, "pupilSize", 50)
        let darken0 = try num(p, "darken", 50)
        if RedEye.unclampedWindowSide(pupilRaw) == nil { throw bad("pupil window is larger than \(RedEye.maxWindow)² px") }
        let pupil = min(max(pupilRaw, 1), 100)
        let darken = min(max(darken0, 0), 100)
        let id = Params.layerId(p) ?? s.active?.activeLayer
        let (damage, total) = try s.edit("Red Eye") { doc, active in
            let canvas = doc.bounds
            let sel = doc.selection
            return try Channels.withTargetSurface(&doc, layer: id ?? active, p) { surf, lock in
                var total: UInt32 = 0
                var damage = PixelRect.empty
                for c in pts {
                    let (area, n) = try applyClick(&surf, sel, lock, c, pupil, darken, canvas)
                    total = total &+ n
                    damage = damage.isEmpty ? area : damage.union(area)
                }
                if total == 0 { throw EngineError.other(miss) }
                return (damage, total)
            }
        }
        s.noteDamage(damage)
        return ["damage": .rect(damage), "pixels": .int(Int(total))]
    }

    static func register(into r: inout CommandRegistry) {
        r.add(CommandSpec(cmd, "Red Eye",
                          params: #"{"x":px, "y":px} | {"points":[[x,y],…] (at most 64)},"pupilSize":1..100=50,"darken":0..100=50,"layer":id?=active,"target":"pixels"|"mask"|"quickMask"|{"channel":i} → {"damage":[x,y,w,h], "pixels":n}"#,
                          module: name, enabled: enabled, run: redEye))
    }
}
