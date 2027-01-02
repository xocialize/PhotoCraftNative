// Layers that this port and photocraft both have but model differently, in the form photocraft writes (AB-D-0304): Gaussian
// Blur, Motion Blur, Add Noise, Unsharp Mask, High Pass and Surface Blur are its filter layers (#11408), Grain (#1748) and
// Light (#6543) its adjustments. A document holding one opens in photocraft, and photocraft's open here.
//
// All but Add Noise and Grain say the same thing in both. Add Noise is weaker here at the same Amount, so its Amount is
// converted. Grain is another pattern on another scale: photocraft's Size is a share of the canvas and its cells are at most about
// twice a small canvas's pixels, ours are 0.5 to 20 pixels wide. So a Grain layer is written with the nearest photocraft
// settings, the same strength at mid grey. Where a conversion doesn't come back exactly, the exact settings stand beside it
// in a member photocraft skips.
//
// What photocraft wrote goes back as it wrote it until the settings change here (`Carry.wholes`).

import Foundation
import PCDocument
import PCFoundation

enum PhotocraftForm {
    static let gaussianBlur = "filter.blur.gaussianBlur", motionBlur = "filter.blur.motionBlur", addNoise = "filter.noise.addNoise"
    static let unsharpMask = "filter.sharpen.unsharpMask", highPass = "filter.other.highPass", surfaceBlur = "filter.blur.surfaceBlur"

    // MARK: Forms

    private struct FilterContent<P: Encodable>: Encodable {
        struct Filter: Encodable { var command: String; var params: P }
        var kind = "filter"
        var filter: Filter
        init(_ command: String, _ params: P) { filter = Filter(command: command, params: params) }
    }

    private struct AdjustmentContent<P: Encodable>: Encodable {
        var kind = "adjustment"
        var adjustment: [String: P]
    }

    private struct NoiseParams: Encodable {
        var amount: Float, distribution: String, monochromatic: Bool, seed: UInt32
        /// The exact Amount here, where `amount` doesn't give it back.
        var exact: Float?
        enum CodingKeys: String, CodingKey { case amount, distribution, monochromatic, seed, exact = "x-xocialize.amount" }
    }

    private struct Light: Codable {
        var exposure: Float, contrast: Float, highlights: Float, shadows: Float, whites: Float, blacks: Float
        /// Light doesn't use it; the other two modes do again when the layer goes back to one.
        var brightness: Float?
        enum CodingKeys: String, CodingKey { case exposure, contrast, highlights, shadows, whites, blacks, brightness = "x-xocialize.brightness" }
    }

    struct Grain: Codable, Equatable {
        var amount: Float, size: Float, roughness: Float
        /// The seed's bits; absent reads as 0.
        var seed: Int32?
        /// The exact settings here.
        var exact: FilterAdjustment.Grain?
        enum CodingKeys: String, CodingKey { case amount, size, roughness, seed, exact = "x-xocialize.grain" }

        init(amount: Float, size: Float, roughness: Float, seed: Int32?, exact: FilterAdjustment.Grain? = nil) {
            self.amount = amount; self.size = size; self.roughness = roughness; self.seed = seed; self.exact = exact
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            amount = try c.decodeIfPresent(Float.self, forKey: .amount) ?? 0
            size = try c.decodeIfPresent(Float.self, forKey: .size) ?? 25
            roughness = try c.decodeIfPresent(Float.self, forKey: .roughness) ?? 50
            seed = try c.decodeIfPresent(Int32.self, forKey: .seed)
            exact = try? c.decodeIfPresent(FilterAdjustment.Grain.self, forKey: .exact)
        }
    }

    // MARK: Writing

    /// The layer content photocraft writes for `a`; nil when its form is this port's own.
    static func content(_ a: Adjustment, canvas: PixelSize, _ e: JSONEncoder) throws(FormatError) -> JSONTree? {
        switch a {
        case .filter(.gaussianBlur(let b)): return try ManifestJSON.tree(FilterContent(gaussianBlur, ["radius": b.radius]), e)
        case .filter(.motionBlur(let m)): return try ManifestJSON.tree(FilterContent(motionBlur, ["angle": m.angle, "distance": m.distance]), e)
        case .filter(.unsharpMask(let u)):
            return try ManifestJSON.tree(FilterContent(unsharpMask, ["amount": u.amount, "radius": u.radius, "threshold": u.threshold]), e)
        case .filter(.highPass(let h)): return try ManifestJSON.tree(FilterContent(highPass, ["radius": h.radius]), e)
        case .filter(.surfaceBlur(let s)): return try ManifestJSON.tree(FilterContent(surfaceBlur, ["radius": s.radius, "threshold": s.threshold]), e)
        case .filter(.addNoise(let n)):
            var p = NoiseParams(amount: noise(n.amount, gaussian: n.gaussian), distribution: n.gaussian ? "gaussian" : "uniform", monochromatic: n.monochromatic, seed: n.seed)
            if ownNoise(p.amount, gaussian: n.gaussian) != n.amount { p.exact = n.amount }
            return try ManifestJSON.tree(FilterContent(addNoise, p), e)
        case .filter(.grain(let g)):
            var p = nearest(g, canvas)
            p.exact = g
            return try ManifestJSON.tree(AdjustmentContent(adjustment: ["Grain": p]), e)
        case .brightnessContrast(let b) where b.mode == .light:
            let p = Light(exposure: b.exposure, contrast: b.contrast, highlights: b.highlights, shadows: b.shadows, whites: b.whites, blacks: b.blacks,
                          brightness: b.brightness == 0 ? nil : b.brightness)
            return try ManifestJSON.tree(AdjustmentContent(adjustment: ["Light": p]), e)
        default: return nil
        }
    }

    // MARK: Reading

    /// The adjustment `content` holds in photocraft's form; nil when it is in neither of its two forms, or of a filter this
    /// port has no layer for.
    static func adjustment(_ content: JSONTree, canvas: PixelSize) throws(FormatError) -> Adjustment? {
        switch content.get("kind") {
        case .string("filter")?:
            guard case .string(let command)? = content["filter"].get("command") else { return nil }
            return filter(command, content["filter"]["params"]).map(Adjustment.filter)
        case .string("adjustment")?:
            if let v = content["adjustment"].get("Light") {
                let l: Light = try ManifestJSON.decodeValue(v)
                return .brightnessContrast(.init(brightness: l.brightness ?? 0, contrast: l.contrast, mode: .light, exposure: l.exposure, whites: l.whites,
                                                 blacks: l.blacks, highlights: l.highlights, shadows: l.shadows))
            }
            if let v = content["adjustment"].get("Grain") { return .filter(.grain(grain(try ManifestJSON.decodeValue(v), canvas))) }
            return nil
        default: return nil
        }
    }

    /// A filter's settings as photocraft's engine reads them (`filters::params_for`): one that is absent or of another type
    /// is at photocraft's default, one out of range at the range's end.
    private static func filter(_ command: String, _ params: JSONTree) -> FilterAdjustment? {
        func number(_ key: String) -> Double? { if case .number(let s) = params[key] { Double(s) } else { nil } }
        func setting(_ key: String, _ range: ClosedRange<Double>, or fallback: Double) -> Double {
            min(max(number(key) ?? fallback, range.lowerBound), range.upperBound)
        }
        switch command {
        case gaussianBlur: return .gaussianBlur(.init(radius: Float(setting("radius", 0.1...1000, or: 1))))
        case motionBlur:
            // A streak has no front: 135° is −45°.
            var angle = setting("angle", -360...360, or: 0).truncatingRemainder(dividingBy: 180)
            if angle > 90 { angle -= 180 } else if angle < -90 { angle += 180 }
            return .motionBlur(.init(angle: Float(angle), distance: Float(setting("distance", 1...2000, or: 10))))
        case unsharpMask:
            return .unsharpMask(.init(amount: Float(setting("amount", 1...500, or: 50)), radius: Float(setting("radius", 0.1...1000, or: 1)),
                                      threshold: Float(setting("threshold", 0...255, or: 0))))
        case highPass: return .highPass(.init(radius: Float(setting("radius", 0.1...1000, or: 10))))
        case surfaceBlur:
            return .surfaceBlur(.init(radius: Float(setting("radius", 1...100, or: 5)), threshold: Float(setting("threshold", 2...255, or: 15))))
        case addNoise:
            var seed: UInt32 = 0
            if let s = number("seed") { seed = UInt32(exactly: s) ?? UInt32(bitPattern: Int32(min(max(s.rounded(), Double(Int32.min)), Double(Int32.max)))) }
            let gaussian = params["distribution"] == .string("gaussian"), theirs = Float(setting("amount", 0.1...400, or: 12.5))
            var amount = ownNoise(theirs, gaussian: gaussian)
            if let exact = number("x-xocialize.amount").map(Float.init), noise(exact, gaussian: gaussian) == theirs { amount = exact }
            return .addNoise(.init(amount: amount, gaussian: gaussian, monochromatic: params["monochromatic"] == .bool(true), seed: seed))
        default: return nil
        }
    }

    // MARK: Add Noise

    /// photocraft's Amount is a share of the whole range: Uniform spreads over ± Amount, and Gaussian's standard deviation is
    /// Amount (#27279). Here Uniform spreads over ± half of it, and Gaussian's deviation is a third (`FilterMath.Noise`).
    private static func noiseScale(gaussian: Bool) -> Float { gaussian ? 3 : 2 }

    /// photocraft's Amount for `amount` here, to its two decimals.
    static func noise(_ amount: Float, gaussian: Bool) -> Float {
        min(max((amount / noiseScale(gaussian: gaussian) * 100).rounded() / 100, 0.1), 400)
    }

    /// The Amount here for photocraft's; past the end of the range here, its end.
    static func ownNoise(_ amount: Float, gaussian: Bool) -> Float {
        let range = FilterAdjustment.AddNoise.amountRange
        return min(max((amount * noiseScale(gaussian: gaussian) * 100).rounded() / 100, range.lowerBound), range.upperBound)
    }

    // MARK: Grain

    /// photocraft's cell is a pixel wide at Size 0 and grows with Size and the canvas's short edge.
    private static let cellGrowth: Float = 1900

    /// The photocraft settings nearest to `g`: its cells as wide where photocraft's can be, as strong at mid grey.
    static func nearest(_ g: FilterAdjustment.Grain, _ canvas: PixelSize) -> Grain {
        func hundredths(_ v: Float) -> Float { (min(max(v, 0), 100) * 100).rounded() / 100 }
        let edge = shortEdge(canvas), size = hundredths((g.size - 1) * cellGrowth / edge * 100), roughness = min(max(g.roughness, 0), 100)
        let amount = g.amount * spread(g) / spread(size: size, roughness: roughness, edge)
        return Grain(amount: hundredths(amount), size: size, roughness: roughness, seed: Int32(bitPattern: g.seed))
    }

    /// The settings here for a photocraft Grain layer: the exact ones it was written with, while photocraft's beside them are
    /// still the ones they give; else the nearest.
    static func grain(_ p: Grain, _ canvas: PixelSize) -> FilterAdjustment.Grain {
        if let g = p.exact, nearest(g, canvas) == Grain(amount: p.amount, size: p.size, roughness: p.roughness, seed: p.seed) { return g }
        func percent(_ v: Float) -> Float { min(max(v, 0), 100) }
        let edge = shortEdge(canvas), sizes = FilterAdjustment.Grain.sizeRange
        var g = FilterAdjustment.Grain(size: 1 + percent(p.size) / 100 * edge / cellGrowth, roughness: percent(p.roughness), seed: UInt32(bitPattern: p.seed ?? 0))
        g.size = min(max((g.size * 100).rounded() / 100, sizes.lowerBound), sizes.upperBound)
        g.amount = percent((percent(p.amount) * spread(size: percent(p.size), roughness: g.roughness, edge) / spread(g) * 10).rounded() / 10)
        return g
    }

    private static func shortEdge(_ canvas: PixelSize) -> Float { Float(max(1, min(canvas.width, canvas.height))) }

    /// The standard deviation of `g`'s noise at mid grey and full Amount, as `FilterMath.grain` draws it: two fields of
    /// lattice values (triangular over −1…1, blended between lattice points) mixed by Roughness.
    static func spread(_ g: FilterAdjustment.Grain) -> Float {
        func field(_ size: Float) -> Float {
            // Pixels fall on the lattice at a few places only when `size` is small, so sample instead of integrating.
            var kept: Float = 0
            for n in 0..<64 {
                let p = (Float(n) + 0.5) / size, t = p - p.rounded(.down), s = t * t * (3 - 2 * t)
                kept += (1 - s) * (1 - s) + s * s
            }
            return 1.6 / Float(6).squareRoot() * kept / 64
        }
        let size = min(max(g.size, FilterAdjustment.Grain.sizeRange.lowerBound), FilterAdjustment.Grain.sizeRange.upperBound)
        let r = min(max(g.roughness, 0), 100) / 100, coarse = (1 - r) * field(size), fine = r * field(max(0.5, size * 0.35))
        return 0.35 * (coarse * coarse + fine * fine).squareRoot()
    }

    /// The same of a photocraft Grain layer (compose/src/adjust/grain.rs): even noise, the coarse octave twice as strong, less
    /// of both the wider the cells.
    static func spread(size: Float, roughness: Float, _ edge: Float) -> Float {
        let r = roughness / 100, gain = 1 / (1 + max(size / 100 * edge - 300, 0) / 600)
        return 0.557 * gain * ((1 - r) * (1 - r) / 3 + r * r / 12).squareRoot()
    }
}
