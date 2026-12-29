// Port of photocraft-algo (crates/algo/src/redeye.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// Click-local red-eye correction: replace a red pupil around a click with a dark neutral grey. The
// kernel never scans a full document: callers pass the search window (`searchRadius` around the
// click) plus a `haloRadius` margin. Pupil Size sets how wide the dark core is and Darken Amount how
// dark it gets; neither changes how far the click searches. The pupil edge is soft because the
// darkening fades out towards it, not because the mask is blurred: a blurred mask would tint the
// pixels around the pupil (sclera, iris) instead of leaving them alone. CPU only: the window is at
// most 512² and the pupil is found by a flood fill from the nearest red pixel (sequential), so a GPU
// round trip would cost more than the work.

import Foundation

public enum RedEye {
    /// Largest window (search + halo) the engine may allocate, in pixels on a side.
    public static let maxWindow: UInt32 = 512
    /// Clicks one command may apply in a single history step.
    public static let maxPoints = 64
    /// Half-width searched for callers without document dimensions; also the least context a pupil
    /// is measured in.
    public static let searchRadius: Float = 64

    /// Margin beyond the pupil measurement area, in pixels.
    public static func haloRadius() -> Int32 { 1 }

    /// Half-width of the click square in a document of `width` × `height` px (photocraft
    /// `search_radius`, #12568). Leaves space for both halo pixels and the centre.
    public static func searchRadius(width: Int, height: Int) -> Float {
        let limit = (Int(maxWindow) - 1) / 2 - Int(haloRadius())
        return Float(min(min(width, height) / 8, limit))
    }

    /// Range check for a raw Pupil Size: the read rect (4 + 1.2 × size + halo) the value would have
    /// needed when Pupil Size set the search radius, before clamping it to 1…100; nil when
    /// non-finite or larger than `maxWindow` (the engine keeps rejecting those).
    public static func unclampedWindowSide(_ pupilSize: Float) -> UInt32? {
        if !pupilSize.isFinite { return nil }
        let r = 4 + 1.20 * pupilSize
        if !r.isFinite { return nil }
        let half = abs(r) + Float(haloRadius())
        if !half.isFinite || half > Float(maxWindow) { return nil }
        let side = (2 * half + 1).rounded(.up)
        if !side.isFinite || side > Float(maxWindow) { return nil }
        return UInt32(side)
    }

    static func luma(_ p: SIMD4<Float>) -> Float { 0.2126 * p.x + 0.7152 * p.y + 0.0722 * p.z }

    /// Whether `p` is a visible red-eye pixel. One with zero (or NaN) alpha is never one, whatever RGB
    /// it still holds after erasing: otherwise it could join the pupil's region and run it out to the
    /// window edge, where `isPupilShaped` rejects the whole region.
    static func isRedEye(_ p: SIMD4<Float>) -> Bool {
        let r = p.x, g = p.y, b = p.z
        if !(r.isFinite && g.isFinite && b.isFinite && p.w > 0) { return false }
        if r <= g + 0.15 || r <= b + 0.15 { return false }
        if luma(p) >= 0.92 { return false }
        return max(r, g, b) - min(r, g, b) >= 0.08
    }

    /// The pixels of a click's window: their size, where they lie and how far the click reaches.
    struct Window {
        var w: Int
        var h: Int
        var origin: (Int32, Int32)
        var click: (Int32, Int32)
        /// Half-width searched, and the wider one a pupil is measured in.
        var radius: Float
        var context: Float

        /// The offset of pixel (`x`, `y`) from the click.
        @inline(__always)
        func offset(_ x: Int, _ y: Int) -> (Int, Int) { (Int(origin.0) + x - Int(click.0), Int(origin.1) + y - Int(click.1)) }

        /// Whether pixel (`x`, `y`) lies in the square of half-width `radius` around the click.
        @inline(__always)
        func within(_ x: Int, _ y: Int, _ radius: Float) -> Bool {
            let (dx, dy) = offset(x, y)
            return Float(max(abs(dx), abs(dy))) <= radius
        }
    }

    /// The pixel of `mask` nearest the click within its reach (the first of equals in raster order).
    static func nearestSeed(_ mask: [Bool], _ win: Window) -> Int? {
        var best: (Int, Int)? = nil
        for y in 0..<win.h {
            for x in 0..<win.w where mask[y * win.w + x] && win.within(x, y, win.radius) {
                let (dx, dy) = win.offset(x, y)
                let d2 = dx * dx + dy * dy
                if let b = best, d2 >= b.1 { continue }
                best = (y * win.w + x, d2)
            }
        }
        return best?.0
    }

    /// Keeps only the 4-connected region of `mask` around `seed`.
    static func floodKeep(_ mask: inout [Bool], _ w: Int, _ h: Int, _ seed: Int) {
        var keep = [Bool](repeating: false, count: mask.count)
        var stack = [seed]
        while let i = stack.popLast() {
            if keep[i] || !mask[i] { continue }
            keep[i] = true
            let x = i % w, y = i / w
            if x > 0 { stack.append(i - 1) }
            if x + 1 < w { stack.append(i + 1) }
            if y > 0 { stack.append(i - w) }
            if y + 1 < h { stack.append(i + w) }
        }
        mask = keep
    }

    /// Rejects an incomplete region at the measurement or canvas edge, a thin streak or a sparse mask.
    static func isPupilShaped(_ mask: [Bool], _ win: Window) -> Bool {
        var n = 0, x0 = Int.max, y0 = Int.max, x1 = 0, y1 = 0
        for y in 0..<win.h {
            for x in 0..<win.w where mask[y * win.w + x] {
                if !win.within(x, y, win.context - 1) || x == 0 || y == 0 || x + 1 >= win.w || y + 1 >= win.h { return false }
                n += 1
                (x0, y0, x1, y1) = (min(x0, x), min(y0, y), max(x1, x), max(y1, y))
            }
        }
        if n == 0 { return false }
        let long = Double(max(x1 - x0, y1 - y0) + 1), short = Double(min(x1 - x0, y1 - y0) + 1)
        return long <= 3 * short && Double(n) >= 0.25 * long * short
    }

    /// How red a pixel is: (R − max(G, B)) / R, 0…1.
    static func redness(_ p: SIMD4<Float>) -> Float { p.x > 1e-6 ? clampf((p.x - max(p.y, p.z)) / p.x, 0, 1) : 0 }

    /// Redness bars tried after the plain red mask, from the weakest. Pinkish skin under a flash
    /// (225, 160, 150) is about 0.29.
    static let rednessBars: [Float] = [0.30, 0.35, 0.40, 0.45, 0.50, 0.55, 0.60, 0.65, 0.70, 0.75, 0.80]

    /// The pupil region the click finds in the red mask `red`: the red pixels flood-filled from the
    /// one nearest the click, if shaped like a pupil. Flash-lit skin passes the red test too, and a
    /// pupil that touches it (an eyelid over the pupil, no white around the iris) floods into the skin
    /// and runs out of the search box. The reference still corrects that pupil, so the red mask is
    /// narrowed to ever redder pixels until the region is shaped like a pupil, less the skin it still
    /// holds (`peelSkin`; photocraft `find_pupil`, #25049).
    static func findPupil(_ px: [SIMD4<Float>], _ red: [Bool], _ win: Window) -> [Bool]? {
        guard let first = nearestSeed(red, win) else { return nil }
        var plain = red
        floodKeep(&plain, win.w, win.h, first)
        if isPupilShaped(plain, win) { return plain }
        for bar in rednessBars {
            var mask = red.indices.map { red[$0] && redness(px[$0]) >= bar }
            guard let seed = nearestSeed(mask, win) else { return nil }
            floodKeep(&mask, win.w, win.h, seed)
            if !isPupilShaped(mask, win) { continue }
            let leaked = mask.indices.map { plain[$0] && !mask[$0] }
            if !peelSkin(px, &mask, leaked, win.w) { continue }
            // Peeling can split the region; keep only the part nearest the click.
            guard let seed = nearestSeed(mask, win) else { continue }
            floodKeep(&mask, win.w, win.h, seed)
            if isPupilShaped(mask, win) { return mask }
        }
        return nil
    }

    /// How much redder (median) than the left-out skin a narrowed region must be to be a pupil. A
    /// pale pink pupil (235, 150, 160 to 190, 100, 110) on flash-lit skin beats it by about 0.08; a
    /// redder patch of that skin (225, 150, 140) by 0.044.
    static let pupilOverSkin: Float = 0.05

    static func medianRedness(_ px: [SIMD4<Float>], _ mask: [Bool]) -> Float? {
        let v = mask.indices.lazy.filter { mask[$0] }.map { redness(px[$0]) }.sorted()
        return v.isEmpty ? nil : v[v.count / 2]
    }

    /// Drops the skin the narrowed `region` still holds next to the skin it left out (`leaked`), such
    /// as a redder patch of lid against the pupil: from the region's pixels that touch the left-out
    /// skin, it removes those whose redness is nearer the skin's than the pupil's, and goes on inward
    /// through such pixels. False when the region is no pupil: its median redness does not beat the
    /// skin's by `pupilOverSkin`, as for that patch of lid alone on a second click.
    static func peelSkin(_ px: [SIMD4<Float>], _ region: inout [Bool], _ leaked: [Bool], _ w: Int) -> Bool {
        guard let skin = medianRedness(px, leaked), let core = medianRedness(px, region) else { return false }
        let n = region.count
        if w == 0 || core - skin < pupilOverSkin { return false }
        func nearSkin(_ i: Int) -> Bool { abs(redness(px[i]) - skin) < abs(redness(px[i]) - core) }
        func neighbours(_ i: Int) -> [Int] {
            var v: [Int] = []
            if i % w > 0 { v.append(i - 1) }
            if i % w + 1 < w { v.append(i + 1) }
            if i >= w { v.append(i - w) }
            if i + w < n { v.append(i + w) }
            return v
        }
        var stack = region.indices.filter { region[$0] && nearSkin($0) && neighbours($0).contains { leaked[$0] } }
        while let i = stack.popLast() {
            if !region[i] { continue }
            region[i] = false
            stack += neighbours(i).filter { region[$0] && nearSkin($0) }
        }
        return true
    }

    /// Darkening at the core for a Darken Amount fraction `t` in 0…1 (before the redness weight).
    static func depth(_ t: Float) -> Float {
        let u = 1 - clampf(t, 0, 1)
        return 0.13 + 0.81 * (1 - u * u)
    }

    /// What the click found: the flood-filled pupil's centroid in window pixel coordinates (pixel
    /// centres at +0.5), the radius of a disc with its area and its mean redness.
    struct Pupil {
        var centre: SIMD2<Float>
        var radius: Float
        var redness: Float
    }

    static func measure(_ px: [SIMD4<Float>], _ mask: [Bool], _ w: Int) -> Pupil? {
        var n = 0.0, sx = 0.0, sy = 0.0, red = 0.0
        for i in mask.indices where mask[i] {
            n += 1
            sx += Double(i % w) + 0.5
            sy += Double(i / w) + 0.5
            red += Double(redness(px[i]))
        }
        if n < 1 { return nil }
        let p = Pupil(centre: SIMD2(Float(sx / n), Float(sy / n)), radius: max(Float((n / Double.pi).squareRoot()), 0.5), redness: Float(red / n))
        return p.centre.x.isFinite && p.centre.y.isFinite && p.radius.isFinite && p.redness.isFinite ? p : nil
    }

    /// Warm, weak red. It can be nearer than the pupil; a dim pupil can have a small absolute gap
    /// too, but red at least twice as strong as green still belongs in the pupil mask.
    static func skinTone(_ p: SIMD4<Float>) -> Bool { p.y > p.z && p.x - p.y <= 0.25 && p.y > 0.5 * p.x }

    /// On plain skin the reference gently removes chroma around the click, regardless of the sliders
    /// (photocraft `soften_skin`, #12568). Tiny windows are left alone: there is too little room to
    /// fade to the edge without a visible step.
    static func softenSkin(_ px: inout [SIMD4<Float>], _ win: Window) -> UInt32 {
        if win.radius < 12 { return 0 }
        var changed: UInt32 = 0
        for y in 0..<win.h {
            for x in 0..<win.w {
                let (dx, dy) = win.offset(x, y)
                let t = hypotf(Float(dx), Float(dy)) / win.radius
                if t >= 1 { continue }
                // The measured row still changes by about three levels near the edge, even at 8 bits.
                let weight = expf(-2.5 * t * t)
                let i = y * win.w + x
                // Blend towards Rec. 601 luma to match the measured skin centre.
                let grey = 0.299 * px[i].x + 0.587 * px[i].y + 0.114 * px[i].z
                for c in 0..<3 { px[i][c] += clampf((grey - px[i][c]) * 0.78, -40.0 / 255, 40.0 / 255) * weight }
                changed += 1
            }
        }
        return changed
    }

    /// Corrects a window for callers without document dimensions (photocraft `apply`): `px` is
    /// row-major straight RGBA including the `haloRadius` border, `origin` the document coordinate of
    /// `px[0]`. Returns how many pixels changed.
    @discardableResult
    public static func apply(_ px: inout [SIMD4<Float>], width: Int, height: Int, click: (Int32, Int32), origin: (Int32, Int32),
                             pupilSize: Float, darken: Float) -> UInt32 {
        applyInWindow(&px, width: width, height: height, click: click, origin: origin, radius: searchRadius, pupilSize: pupilSize, darken: darken)
    }

    /// Searches a square of half-width `radius` around the click in document coordinates and corrects
    /// the nearest pupil only. A buffer wider than the search area lets a pupil that spans a small box
    /// be measured without writing outside it. Returns how many pixels changed (photocraft
    /// `apply_in_window`).
    @discardableResult
    public static func applyInWindow(_ px: inout [SIMD4<Float>], width w: Int, height h: Int, click: (Int32, Int32), origin: (Int32, Int32),
                                     radius: Float, pupilSize: Float, darken: Float) -> UInt32 {
        let n = w * h
        if w <= 0 || h <= 0 || px.count < n || !radius.isFinite || radius < 0 { return 0 }
        let win = Window(w: w, h: h, origin: origin, click: click, radius: radius, context: max(radius, searchRadius))
        let tAmt = darken.isFinite ? clampf(darken, 0, 100) / 100 : 0.5
        // Darken Amount 0 changes no pixel, as in the reference (photocraft #12573).
        if tAmt <= 0 { return 0 }
        // A click on a fully transparent pixel lands on nothing and corrects nothing, also when a red
        // pupil on the same layer is within reach (photocraft #12573).
        let cx = Int(click.0) - Int(origin.0), cy = Int(click.1) - Int(origin.1)
        if cx >= 0, cy >= 0, cx < w, cy < h, !(px[cy * w + cx].w > 0) { return 0 }
        let sPupil = pupilSize.isFinite ? clampf(pupilSize, 1, 100) / 100 : 0.5
        // A canvas-clipped patch does not establish that the full search box is skin.
        func fits(_ offset: Int, _ len: Int) -> Bool { Float(max(offset, 0)) >= radius && Float(max(offset, 0)) + radius < Float(len) }
        var plainSkin = fits(cx, w) && fits(cy, h)
        var hard = [Bool](repeating: false, count: n)
        for y in 0..<h {
            for x in 0..<w {
                let p = px[y * w + x]
                let red = isRedEye(p), skin = red && skinTone(p)
                if !skin && win.within(x, y, radius) { plainSkin = false }
                if red && !skin && win.within(x, y, win.context) { hard[y * w + x] = true }
            }
        }
        if plainSkin { return softenSkin(&px, win) }
        guard let region = findPupil(px, hard, win), let pupil = measure(px, region, w) else { return 0 }
        // Pupil Size widens the dark core and deepens it a little; Darken Amount sets the depth.
        let core = max(pupil.radius * (0.3 + 0.95 * sPupil), 0.5)
        let amp = depth(tAmt) * (0.75 + 0.5 * sPupil) * clampf(pupil.redness / 0.8, 0, 1)
        var changed: UInt32 = 0
        for y in 0..<h {
            for x in 0..<w where region[y * w + x] && win.within(x, y, radius) {
                let p = px[y * w + x]
                let d = hypotf(Float(x) + 0.5 - pupil.centre.x, Float(y) + 0.5 - pupil.centre.y) / core
                let dark = clampf(amp * expf(-(d * d * d)), 0, 0.97)
                let level = (0.2126 * p.x + 0.7874 * 0.5 * (p.y + p.z)) * (1 - dark)
                if !level.isFinite { continue }
                if abs(level - p.x) < 1e-6 && abs(level - p.y) < 1e-6 && abs(level - p.z) < 1e-6 { continue }
                px[y * w + x] = SIMD4(level, level, level, p.w)
                changed += 1
            }
        }
        return changed
    }
}
