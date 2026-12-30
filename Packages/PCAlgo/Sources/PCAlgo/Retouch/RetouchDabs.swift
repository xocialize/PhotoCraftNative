// The Dodge, Burn, Sponge, Blur and Sharpen tools on 8- and 16-bit pixels, as Photoshop 28.1 paints them: rules fitted to
// 302 strokes it drew (2026-12-29). `Retouch.swift` keeps the earlier ones for 32-bit documents, where Photoshop wasn't
// measured, and for Blur and Sharpen with a radius of their own.
//
// The curves of Dodge and Burn with Protect Tones on are photocraft's fits (crates/algo/src/retouch.rs, #12663, #12680),
// MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors; the rest is new in the port.
//
// Dodge, Burn and Sponge work on a pixel's colour from before the stroke and the coverage the stroke has built up there:
// 1 − ∏(1 − gain·tip) over its dabs. Blur and Sharpen work dab after dab.

import Foundation

extension Retouch {
    /// A full dab's coverage in the rules that build up by it (all but Protect Tones).
    public static let dabGain: Float = 100 / 255

    // MARK: Dodge and Burn

    /// One channel (0…1, 1 the lightest) toned without Protect Tones at built-up coverage `k`. Within 0.01 level of
    /// Photoshop at 16 bits.
    public static func tone(_ value: Float, _ k: Float, _ range: ToneRange, burn: Bool) -> Float {
        let v = clampf(value, 0, 1)
        switch (range, burn) {
        case (.shadows, false): return v + k / 2 * (1 - v)
        case (.midtones, false):
            // Soft Light's lightening curve.
            let light = v <= 0.25 ? ((16 * v - 12) * v + 4) * v : v.squareRoot()
            return v + k * (light - v)
        case (.highlights, false): return min(v / (1 - k / 2), 1)
        case (.shadows, true): return max(1 - (1 - v) / (1 - k / 2), 0)
        case (.midtones, true): return v - k * v * (1 - v)
        case (.highlights, true): return v * (1 - k / 2)
        }
    }

    /// An RGB colour toned with Protect Tones at built-up coverage `e` (here a dab's gain is the Exposure itself). The
    /// lowest and the highest channel follow the curve and the middle one keeps its place between them, so the hue stays;
    /// a colour pushed past white is scaled back until its highest channel is white. Within 1.6 levels of Photoshop.
    public static func protectedTone(_ c: SIMD3<Float>, _ e: Float, _ range: ToneRange, burn: Bool) -> SIMD3<Float> {
        let lo = c.min(), hi = c.max()
        let newLo = protectedCurve(lo, e, range, burn: burn), newHi = hi > lo ? protectedCurve(hi, e, range, burn: burn) : newLo
        let scale = hi > lo ? (newHi - newLo) / (hi - lo) : 0
        return (SIMD3(repeating: newLo) + (c - SIMD3(repeating: lo)) * scale) / max(newHi, 1)
    }

    /// Black stays black, and only Highlights moves white.
    static func protectedCurve(_ v: Float, _ e: Float, _ range: ToneRange, burn: Bool) -> Float {
        if v <= 0 { return v }
        let u = min(v, 1)
        func smooth(_ from: Float, _ to: Float) -> Float {
            let t = clampf((u - from) / (to - from), 0, 1)
            return t * t * (3 - 2 * t)
        }
        let share: Float
        switch (range, burn) {
        case (.shadows, false): share = 0.459 * powf(1 - powf(u, 1.747), 4.8)
        case (.midtones, false): share = 0.709 * powf(1 - u, 1.249) * smooth(-0.065, 0.619)
        case (.highlights, false):
            let k = powf(u, 4.916)
            share = 0.511 * k / (k + powf(0.402, 4.916))
        case (.shadows, true): share = 0.926 * powf(1 - powf(u, 1.709), 4.684)
        case (.midtones, true): share = 0.73 * powf(1 - u, 1.276) * smooth(-0.075, 0.637)
        case (.highlights, true): share = 0.196 * smooth(0.09, 0.7)
        }
        return v + (burn ? -1 : 1) * clampf(e, 0, 1) * v * share
    }

    // MARK: Sponge

    /// An RGB colour after the Sponge at built-up coverage `k`. Greys never change. Without Vibrance its distance to luma
    /// grows by `k` as far as the gamut goes, or shrinks by half of `k`; with it, see `VibranceTable`.
    public static func spongeRGB(_ c: SIMD3<Float>, _ k: Float, saturate: Bool, vibrance: Bool) -> SIMD3<Float> {
        if k <= 0 { return c }
        if vibrance { return (c + VibranceTable.change(c, saturate: saturate) * k).clamped(lowerBound: .zero, upperBound: .one) }
        let l = luma(c), grey = SIMD3(repeating: l)
        return compressGamut(grey + (c - grey) * (saturate ? 1 + k : 1 - k / 2), l)
    }

    /// A single channel after the Sponge, which there changes contrast: Desaturate moves it toward mid-grey, Saturate
    /// toward an Overlay of itself.
    public static func spongeGray(_ v: Float, _ k: Float, saturate: Bool) -> Float {
        if !saturate { return 0.5 + (v - 0.5) * (1 - k / 2) }
        let overlay = v <= 0.5 ? 2 * v * v : 1 - 2 * (1 - v) * (1 - v)
        return v + k * (overlay - v)
    }

    // MARK: Blur and Sharpen

    public enum Focus: Sendable, Equatable {
        /// A 3 × 3 blur (1 2 1 / 2 4 2 / 1 2 1), whatever the tip's size.
        case blur
        /// Half the difference to the mean of the 8 neighbours.
        case sharpen
        /// Protect Detail: a wide, weak unsharp mask. An approximation: about 1 level off on average where Photoshop's own
        /// change is 3, for hard tips of 40 and 1600 px. How it weakens below that rests on one soft 13 px tip, which barely
        /// sharpens.
        case sharpenProtected(sigma: Float, amount: Float)

        /// Protect Detail's mask for a tip `diameter` pixels wide.
        public static func protected(diameter: Float) -> Focus {
            let size = clampf(diameter / 40, 0, 1)
            return .sharpenProtected(sigma: max(4 * size, 0.5), amount: 0.18 * size.squareRoot())
        }

        var kernel: [Float] {
            switch self {
            case .blur: return [0.25, 0.5, 0.25]
            case .sharpen: return [1 / 3, 1 / 3, 1 / 3]
            case let .sharpenProtected(sigma, _):
                let r = Focus.reach(sigma: sigma)
                let k = (-r...r).map { expf(-Float($0 * $0) / (2 * sigma * sigma)) }
                let sum = k.reduce(0, +)
                return k.map { $0 / sum }
            }
        }

        /// How far the mask of `sigma` reads.
        static func reach(sigma: Float) -> Int { max(Int((sigma * 3).rounded(.up)), 1) }

        /// How far around a dab the tool reads.
        public var reach: Int { if case let .sharpenProtected(sigma, _) = self { return Focus.reach(sigma: sigma) } else { return 1 } }
    }

    /// The window `[x0, x1) × [y0, y1)` of an interleaved `w × h × ch` buffer after one Blur or Sharpen dab whose strength
    /// at each pixel of the window is `strength`. Works on the channels as they are stored, colour weighted by the `alpha`
    /// channel, which is blurred or sharpened with it. A neighbour outside `bounds` repeats the nearest pixel inside, so
    /// the canvas's edge doesn't fade. The window lies inside `bounds`, and those inside the buffer; if not, it's empty.
    public static func focusDab(_ data: [Float], width w: Int, height h: Int, channels ch: Int, alpha: Int?, window: (Int, Int, Int, Int),
                                bounds: (Int, Int, Int, Int), strength: [Float], _ focus: Focus) -> [Float] {
        let (x0, y0, x1, y1) = window, (bx0, by0, bx1, by1) = bounds
        let ow = x1 - x0, oh = y1 - y0
        guard ow > 0, oh > 0, ch > 0, bx0 >= 0, by0 >= 0, bx1 <= w, by1 <= h, x0 >= bx0, y0 >= by0, x1 <= bx1, y1 <= by1,
              data.count >= w * h * ch, strength.count == ow * oh, alpha.map({ $0 >= 0 && $0 < ch }) ?? true else { return [] }
        let kernel = focus.kernel, r = kernel.count / 2, stride = ow * ch, rows = oh + 2 * r
        var across = [Float](repeating: 0, count: rows * stride), line = [Float](repeating: 0, count: (ow + 2 * r) * ch)
        var sum = [Float](repeating: 0, count: stride), out = [Float](repeating: 0, count: oh * stride)
        data.withUnsafeBufferPointer { src in
            across.withUnsafeMutableBufferPointer { across in
                line.withUnsafeMutableBufferPointer { line in
                    for row in 0..<rows {
                        let y = min(max(y0 + row - r, by0), by1 - 1)
                        for i in 0..<(ow + 2 * r) {
                            let from = (y * w + min(max(x0 + i - r, bx0), bx1 - 1)) * ch, to = i * ch
                            let weight = alpha.map { src[from + $0] } ?? 1
                            for c in 0..<ch { line[to + c] = src[from + c] * weight }
                            if let alpha { line[to + alpha] = weight }
                        }
                        let into = across.baseAddress! + row * stride
                        for (i, k) in kernel.enumerated() {
                            let from = line.baseAddress! + i * ch
                            for j in 0..<stride { into[j] += from[j] * k }
                        }
                    }
                }
                sum.withUnsafeMutableBufferPointer { sum in
                    out.withUnsafeMutableBufferPointer { out in
                        for oy in 0..<oh {
                            for j in 0..<stride { sum[j] = 0 }
                            for (i, k) in kernel.enumerated() {
                                let from = across.baseAddress! + (oy + i) * stride
                                for j in 0..<stride { sum[j] += from[j] * k }
                            }
                            for ox in 0..<ow {
                                let from = ((y0 + oy) * w + x0 + ox) * ch, to = (oy * ow + ox) * ch
                                focusPixel(src.baseAddress! + from, UnsafePointer(sum.baseAddress! + ox * ch), out.baseAddress! + to, ch, alpha,
                                           clampf(strength[oy * ow + ox], 0, 1), focus)
                            }
                        }
                    }
                }
            }
        }
        return out
    }

    /// One pixel `p` of a dab at strength `k`, `m` the weighted mean around it (premultiplied), into `out`.
    @inline(__always)
    private static func focusPixel(_ p: UnsafePointer<Float>, _ m: UnsafePointer<Float>, _ out: UnsafeMutablePointer<Float>, _ ch: Int, _ alpha: Int?,
                                   _ k: Float, _ focus: Focus) {
        if k <= 0 {
            for c in 0..<ch { out[c] = p[c] }
            return
        }
        let a = alpha.map { p[$0] } ?? 1
        if focus == .blur {
            let around = alpha.map { m[$0] } ?? 1
            let mixed = a + k * (around - a)
            for c in 0..<ch where c != alpha { out[c] = mixed > 1e-6 ? (p[c] * a + k * (m[c] - p[c] * a)) / mixed : p[c] }
            if let alpha { out[alpha] = mixed }
            return
        }
        // The mean the pixel is moved away from, and how far: the 8 neighbours', or the mask's.
        let (whole, own, amount): (Float, Float, Float)
        if case let .sharpenProtected(_, share) = focus { (whole, own, amount) = (1, 0, share) } else { (whole, own, amount) = (9 / 8, 1 / 8, 0.5) }
        let around = alpha.map { m[$0] * whole - a * own } ?? 1
        for c in 0..<ch where c != alpha {
            let v = p[c], mean = around > 1e-6 ? (m[c] * whole - v * a * own) / around : v
            out[c] = v + k * (clampf(v + amount * (v - mean), 0, 1) - v)
        }
        if let alpha { out[alpha] = a + k * (clampf(a + amount * (a - around), 0, 1) - a) }
    }
}
