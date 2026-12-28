// Port of photocraft-compose (crates/compose/src/masks.rs, lib.rs `mask_vals`) and photocraft-gpu (compose.wgsl `mask_value`), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// Reading leaves on the CPU, and a layer's effective mask: the pixel mask with density times the
// vector-mask coverage, each blurred by its feather. A feathered mask blurs across tiles, so it is
// built once over the canvas (`combined_mask`) and stored at 16 bits, as photocraft's mask cache
// does. Pixel-mask feathers are three clamped box passes per axis (photocraft's approximation of a
// Gaussian of sigma = feather, which matches Photoshop); vector-mask feathers are an exact
// Gaussian of sigma = feather (what Photoshop does there; photocraft uses the box passes for both).

import Foundation
import PCDocument
import PCFoundation

enum LeafReader {
    /// Straight RGBA of `leaf` over `rect`.
    static func rgba(_ leaf: RenderLeaf, _ rect: PixelRect) -> [SIMD4<Float>] {
        switch leaf {
        case .surface(let s):
            return s.readRGBA(rect)
        case let .reduced(s, level, sampled):
            return TileReduction.surface(s, level: level, over: rect, sampled: sampled).readRGBA(rect)
        case let .image(img, outside, _):
            var out = [SIMD4<Float>](repeating: outside, count: rect.area)
            let inter = img.rect.intersect(rect)
            if inter.isEmpty { return out }
            let ch = img.channels
            img.data.withUnsafeBufferPointer { d in
                for y in inter.y0..<inter.y1 {
                    for x in inter.x0..<inter.x1 {
                        let s = img.index(x: x, y: y)
                        let o = Int(y - rect.y0) * rect.width + Int(x - rect.x0)
                        switch ch {
                        case 1: out[o] = SIMD4(d[s], d[s], d[s], 1)
                        case 2: out[o] = SIMD4(d[s], d[s], d[s], d[s + 1])
                        case 3: out[o] = SIMD4(d[s], d[s + 1], d[s + 2], 1)
                        default: out[o] = SIMD4(d[s], d[s + 1], d[s + 2], d[s + 3])
                        }
                    }
                }
            }
            return out
        }
    }

    /// Channel 0 of `leaf` over `rect` (masks, coverage, shapes).
    static func values(_ leaf: RenderLeaf, _ rect: PixelRect) -> [Float] {
        switch leaf {
        case .surface(let s):
            if s.channels == 1 { return s.readRegion(rect) }
            let raw = s.readRegion(rect), ch = s.channels
            return (0..<rect.area).map { raw[$0 * ch] }
        case let .reduced(s, level, sampled):
            return values(.surface(TileReduction.surface(s, level: level, over: rect, sampled: sampled)), rect)
        case let .image(img, outside, _):
            var out = [Float](repeating: outside.x, count: rect.area)
            let inter = img.rect.intersect(rect)
            if inter.isEmpty { return out }
            for y in inter.y0..<inter.y1 {
                for x in inter.x0..<inter.x1 {
                    out[Int(y - rect.y0) * rect.width + Int(x - rect.x0)] = img.data[img.index(x: x, y: y)]
                }
            }
            return out
        }
    }

    /// Default (outside) value of a mask / coverage leaf.
    static func outsideValue(_ leaf: RenderLeaf) -> Float {
        switch leaf {
        case .surface(let s), .reduced(let s, _, _): s.defaultPixelValue.first ?? 0
        case .image(_, let outside, _): outside.x
        }
    }

    /// Where a mask / coverage leaf can differ from its outside value.
    static func extent(_ leaf: RenderLeaf) -> PixelRect {
        switch leaf {
        case .surface(let s): ContentBounds.of(s)
        case let .reduced(s, level, _): LevelOfDetail.region(ContentBounds.of(s), level: level)
        case .image(let img, _, _): img.rect
        }
    }

    /// Identity of a leaf's pixels (tile generations or the image version).
    static func version(_ leaf: RenderLeaf) -> UInt64 {
        switch leaf {
        case .surface(let s): return ContentBounds.fingerprint(s)
        case let .reduced(s, level, sampled): return LevelOfDetail.version(ContentBounds.fingerprint(s), level, sampled: sampled)
        case .image(_, _, let v): return v
        }
    }
}

/// A feathered (or otherwise canvas-wide) mask: values over `area`, `outside` elsewhere.
struct CombinedMask: Sendable {
    let area: PixelRect
    let values: [Float]
    let outside: Float

    func read(_ rect: PixelRect) -> [Float] {
        var out = [Float](repeating: outside, count: rect.area)
        let inter = area.intersect(rect)
        if inter.isEmpty { return out }
        for y in inter.y0..<inter.y1 {
            let s = Int(y - area.y0) * area.width + Int(inter.x0 - area.x0)
            let d = Int(y - rect.y0) * rect.width + Int(inter.x0 - rect.x0)
            for k in 0..<inter.width { out[d + k] = values[s + k] }
        }
        return out
    }
}

enum MaskMath {
    /// The box pass whose three-fold repetition has exactly the variance sigma² (an "extended box",
    /// Gwosdek et al. 2011; photocraft #5163 `BoxPass::for_sigma`): weight 1 on ±r around each sample and
    /// `end` (0…1) on the two samples just beyond. Whole boxes only reach the variances r(r + 1)/3 per
    /// pass (12 at a 3 px feather against 9.17, 2 at 1 px against 1.17). Nil when there is nothing to blur.
    static func boxPass(_ sigma: Float) -> (r: Int, end: Float)? {
        guard sigma.isFinite && sigma > 0 else { return nil }
        let v = Double(min(sigma, 1000)) * Double(min(sigma, 1000)) / 3
        func varOf(_ r: Int) -> Double { Double(r) * Double(r + 1) / 3 }
        var r = max(Int(((12 * v + 1).squareRoot() - 1) / 2), 0)
        while r > 0 && varOf(r) > v { r -= 1 }
        while varOf(r + 1) <= v { r += 1 }
        let (rf, n) = (Double(r), 2 * Double(r) + 1)
        let end = (n * (rf * (rf + 1) / 3 - v)) / (2 * v - 2 * (rf + 1) * (rf + 1))
        return (r, Float(min(max(end, 0), 1)))
    }

    /// One clamped extended-box pass over a line (`boxPass`; running f32 sum, as photocraft).
    static func blurLine(_ line: UnsafeMutableBufferPointer<Float>, _ scratch: UnsafeMutableBufferPointer<Float>, _ r: Int, _ end: Float) {
        let n = line.count
        if n == 0 { return }
        for i in 0..<n { scratch[i] = line[i] }
        @inline(__always) func get(_ i: Int) -> Float { scratch[min(max(i, 0), n - 1)] }
        var acc: Float = 0
        for i in -r...r { acc += get(i) }
        let cnt = Float(2 * r + 1) + 2 * end
        var below = get(-r - 1)
        for i in 0..<n {
            let above = get(i + r + 1), leaving = get(i - r)
            line[i] = (acc + end * (below + above)) / cnt
            acc += above - leaving
            below = leaving
        }
    }

    /// Three clamped extended-box passes per axis: a Gaussian-like blur with exactly the variance sigma².
    static func gaussian(_ v: inout [Float], _ w: Int, _ h: Int, _ sigma: Float) {
        guard let (r, end) = boxPass(sigma), w > 0, h > 0, v.count == w * h else { return }
        func rows(_ buf: inout [Float], _ lw: Int, _ lh: Int) {
            buf.withUnsafeMutableBufferPointer { p in
                let P = UnsafeSendable(p)
                parallelChunks(lh, work: lw * lh) { range in
                    let scratch = UnsafeMutableBufferPointer<Float>.allocate(capacity: lw)
                    defer { scratch.deallocate() }
                    for y in range {
                        let line = UnsafeMutableBufferPointer(rebasing: P.value[(y * lw)..<(y * lw + lw)])
                        for _ in 0..<3 { blurLine(line, scratch, r, end) }
                    }
                }
            }
        }
        rows(&v, w, h)
        var t = EffectMath.transpose(v, w, h)
        rows(&t, h, w)
        v = EffectMath.transpose(t, h, w)
    }

    /// Weights of the exact Gaussian a vector-mask feather of `sigma` blurs with (radius ⌈3σ⌉,
    /// normalised).
    static func gaussianWeights(_ sigma: Float) -> [Float] {
        if !(sigma > 0) { return [1] }
        let r = Int((sigma * 3).rounded(.up))
        let k = (-r...r).map { exp(-Float($0 * $0) / (2 * sigma * sigma)) }
        let s = k.reduce(0, +)
        return k.map { $0 / s }
    }

    /// An exact separable Gaussian with clamped edges. Photoshop feathers vector masks this way
    /// (ps-corpus mask-vector-feather: sigma = feather, mean 0.22 levels; the three-box
    /// approximation pixel masks match is 3.5 px wide for a 3 px feather: 39 % of pixels off).
    static func exactGaussian(_ v: inout [Float], _ w: Int, _ h: Int, _ sigma: Float) {
        if !(sigma > 0) || w == 0 || h == 0 || v.count != w * h { return }
        let k = gaussianWeights(sigma)
        let r = k.count / 2
        func rows(_ buf: inout [Float], _ lw: Int, _ lh: Int) {
            let src = buf
            buf.withUnsafeMutableBufferPointer { p in
                let P = UnsafeSendable(p)
                src.withUnsafeBufferPointer { sp in
                    let S = UnsafeSendable(sp)
                    parallelChunks(lh, work: lw * lh * (2 * r + 1)) { range in
                        for y in range {
                            let row = y * lw
                            for x in 0..<lw {
                                var a: Float = 0
                                for j in -r...r { a += k[j + r] * S.value[row + min(max(x + j, 0), lw - 1)] }
                                P.value[row + x] = a
                            }
                        }
                    }
                }
            }
        }
        rows(&v, w, h)
        var t = EffectMath.transpose(v, w, h)
        rows(&t, h, w)
        v = EffectMath.transpose(t, h, w)
    }

    /// Rounds to the 16-bit mask format's levels.
    @inline(__always) static func q16(_ v: Float) -> Float {
        Float(UInt16(min(max(v, 0), 1) * 65535 + 0.5)) / 65535
    }

    /// The most pixels of canvas a feathered mask is built over in one piece: its three planes of floats take 512 MB
    /// (photocraft `MASK_BUDGET`). On a larger canvas only what a render sees is built (`near`).
    static let maxDense = (512 << 20) / 12

    /// The side of the squares of canvas `near` is rounded out to, so small renders side by side share a mask.
    static let cell: Int32 = 2048

    /// `region` rounded out to whole cells, on `canvas`.
    static func cells(_ region: PixelRect, canvas: PixelRect) -> PixelRect {
        func down(_ v: Int32) -> Int32 { Int32(clamping: Int64((Double(v) / Double(cell)).rounded(.down)) * Int64(cell)) }
        func up(_ v: Int32) -> Int32 { Int32(clamping: Int64((Double(v) / Double(cell)).rounded(.up)) * Int64(cell)) }
        return PixelRect(x0: down(region.x0), y0: down(region.y0), x1: up(region.x1), y1: up(region.y1)).intersect(canvas)
    }

    /// `masks::build_mask` over leaves: the combined, feathered mask over `canvas`, or over the part of it in `near`. That
    /// part is blurred with the feather's reach of mask around it, so it gets the whole mask's values to within a level
    /// or two of 65,535 (photocraft #17060).
    static func buildCombined(_ spec: MaskSpec, pixel: RenderLeaf?, vector: RenderLeaf?, canvas: PixelRect, near: PixelRect? = nil) -> CombinedMask {
        let sv = vector == nil ? 0 : MaskSpec.featherSigma(spec.vectorFeather)
        let sp = pixel == nil ? 0 : MaskSpec.featherSigma(spec.feather)
        let vOut: Float = vector.map(LeafReader.outsideValue) ?? 1
        let pDef: Float = pixel.map { 1 - spec.density * (1 - LeafReader.outsideValue($0)) } ?? 1
        func grow(_ r: PixelRect, _ sigma: Float) -> PixelRect { r.isEmpty ? r : r.outset(by: Int32((sigma * 3).rounded(.up)) + 2) }
        var area = vector.map { grow(LeafReader.extent($0), sv) } ?? .empty
        if let p = pixel, vOut > 0 {
            area = area.union(grow(LeafReader.extent(p), sp))
        }
        area = area.intersect(canvas)
        // Three box passes read 3(r + 1) past a pixel and the exact Gaussian 3 sigma, both under this.
        if let near { area = area.intersect(near.outset(by: Int32((max(sv, sp) * 4).rounded(.up)) + 2)) }
        let outside = q16(pDef * vOut)
        if area.isEmpty { return CombinedMask(area: .empty, values: [], outside: outside) }
        let (w, h) = (area.width, area.height)
        var v = vector.map { LeafReader.values($0, area) } ?? [Float](repeating: 1, count: w * h)
        exactGaussian(&v, w, h, sv)
        if let p = pixel {
            var pm = LeafReader.values(p, area)
            if spec.density < 1 { for i in pm.indices { pm[i] = 1 - spec.density * (1 - pm[i]) } }
            gaussian(&pm, w, h, sp)
            for i in v.indices { v[i] *= pm[i] }
        }
        let whole = CombinedMask(area: area, values: v.map(q16), outside: outside)
        guard let near, !near.contains(area) else { return whole }
        let part = area.intersect(near)
        return CombinedMask(area: part, values: whole.read(part), outside: outside)
    }
}

enum BlendIfMath {
    /// How much of a pixel shows through Blend If (`blend_if_weight`, refitted to Photoshop: the
    /// gray value is 0.30 R + 0.59 G + 0.11 B, rounded to a level in 8-bit documents, and a split
    /// slider ramps over `hi − lo + 1` levels starting one level below `lo` — see `rangeWeight`).
    static func weight(_ bi: BlendIf, rgbMode: Bool, this: SIMD4<Float>?, under: SIMD4<Float>?, ps8: Bool = false) -> Float {
        var k: Float = 1
        for (side, px) in [(0, this), (1, under)] {
            guard let p = px else { continue }
            func v(_ c: Int) -> Float { let x = level(p[c]); return ps8 ? x.rounded() : x }
            func range(_ i: Int) -> BlendRange { side == 0 ? bi.get(i).this : bi.get(i).underlying }
            if rgbMode {
                let gray = Self.gray(v(0), v(1), v(2))
                k *= rangeWeight(range(0), gray)
                for c in 0..<3 { k *= rangeWeight(range(c + 1), v(c)) }
            } else {
                k *= rangeWeight(range(0), v(0)) * rangeWeight(range(1), v(0))
            }
            if k <= 0 { return 0 }
        }
        return k
    }

    /// A channel value on Blend If's 0…255 scale (photocraft #9521 / #9584, `blend_if_level`). Photoshop
    /// compares Blend If at its 16-bit precision (0…32768): a value on the step `round(c · 32768 / 255)` is
    /// exactly level c, inside both a black and a white point there (RGB16 32895 passes a hard black point
    /// at 128; read as 127.996 it didn't). Every 8-bit level is on its own step.
    @inline(__always) static func level(_ x0: Float) -> Float {
        let x = min(max(x0, 0), 1)
        let v = x * 255, l = v.rounded()
        return (x * 32768).rounded() == (l * 32768 / 255).rounded() ? l : v
    }

    /// Blend If's Gray from channel levels (photocraft #9522, `blend_if_gray`): Photoshop's
    /// (30 R + 59 G + 11 B) / 100, rounded half down on whole levels, measured in Photoshop 2025: pure red
    /// passes a black point at 20 from 66 (19.8) but not 65 (19.5); (120, 129, 149) is 128 (128.5), where
    /// Rec. 601 luma rounded half up gave 129. Levels between whole ones keep the unrounded weighting.
    @inline(__always) static func gray(_ r: Float, _ g: Float, _ b: Float) -> Float {
        let sum = 30 * r + 59 * g + 11 * b
        if r == r.rounded(.down) && g == g.rounded(.down) && b == b.rounded(.down) { return ((sum + 49) / 100).rounded(.down) }
        return sum / 100
    }

    /// `BlendRange.weight` as Photoshop draws it (blendif-gray: 0.03 % of pixels off against
    /// 9 % with PCDocument's ramp). A split black point (lo, hi) shows (v − lo + 1) / (hi − lo + 1),
    /// a split white point mirrors it; unsplit points are the same steps as `BlendRange.weight`.
    @inline(__always) static func rangeWeight(_ r: BlendRange, _ v: Float) -> Float {
        @inline(__always) func ramp(_ lo: Float, _ hi: Float, _ x: Float) -> Float {
            if hi <= lo { return x >= lo ? 1 : 0 }
            return min(max((x - lo + 1) / (hi - lo + 1), 0), 1)
        }
        return ramp(Float(r.black[0]), Float(r.black[1]), v) * ramp(255 - Float(r.white[1]), 255 - Float(r.white[0]), 255 - v)
    }
}
