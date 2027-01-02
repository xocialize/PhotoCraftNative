// Filter adjustment layers (AB-T-0258): Grain, Add Noise, Gaussian Blur and Motion Blur over the
// composite beneath them, live. New; no photocraft counterpart. The kinds, their settings, ranges
// and defaults are Compositor's (Document/LayerAdjustment.swift, ImageAdjustments.swift,
// Filters.swift; Compositor is MIT, © 2026 Wonder Assembly LLC). Evaluation lives in the
// compositor (PCRender, Filters.swift there).
//
// Unsharp Mask, High Pass and Surface Blur (AB-T-0848) are photocraft's filter layers (#11408), with its settings; each
// draws what the Filter menu's filter of the name does (PCAlgo).

import Foundation

/// A filter an adjustment layer applies to the composite beneath it, as any adjustment applies its
/// colour change: within its group (or to its clipping base), inside its mask, at its opacity and in
/// its blend mode. The blurs and sharpeners read the backdrop around each pixel; Grain and Add Noise add a pattern
/// fixed in document space by their seed, so every tile, band and level of detail draws the same one.
///
/// Photoshop has no such layer (only the destructive filters and smart filters of the same names):
/// a PSD keeps none of them. photocraft has them all, so `.pcraft` holds them in its form (AB-D-0304): all but one as its
/// filter layers, Grain as its adjustment of the same name, whose pattern and scale are photocraft's own.
public enum FilterAdjustment: Hashable, Sendable, Codable {
    case grain(Grain)
    case addNoise(AddNoise)
    case gaussianBlur(GaussianBlur)
    case motionBlur(MotionBlur)
    case unsharpMask(UnsharpMask)
    case highPass(HighPass)
    case surfaceBlur(SurfaceBlur)

    public enum Kind: String, Hashable, Sendable, Codable, CaseIterable {
        case grain, addNoise, gaussianBlur, motionBlur, unsharpMask, highPass, surfaceBlur
    }

    /// Film grain: brightness noise, strongest in the midtones, smooth at `size` and roughened by
    /// smaller detail.
    public struct Grain: Hashable, Sendable, Codable {
        public static let amountRange: ClosedRange<Float> = 0...100
        public static let sizeRange: ClosedRange<Float> = 0.5...20
        public static let roughnessRange: ClosedRange<Float> = 0...100
        /// Strength, 0–100.
        public var amount: Float
        /// The grain's scale in document pixels, 0.5–20.
        public var size: Float
        /// How much smaller, irregular detail roughens the grain, 0–100.
        public var roughness: Float
        /// The pattern.
        public var seed: UInt32

        public init(amount: Float = 25, size: Float = 1.5, roughness: Float = 50, seed: UInt32 = 0) {
            self.amount = amount; self.size = size; self.roughness = roughness; self.seed = seed
        }

        enum CodingKeys: String, CodingKey { case amount, size, roughness, seed }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            amount = try c.decode(.amount, or: 25)
            size = try c.decode(.size, or: 1.5)
            roughness = try c.decode(.roughness, or: 50)
            seed = try c.decode(.seed, or: 0)
        }
    }

    /// Photoshop's Add Noise: each pixel's channels moved by a random amount.
    public struct AddNoise: Hashable, Sendable, Codable {
        public static let amountRange: ClosedRange<Float> = 0.1...400
        /// Strength as Photoshop's percentage, 0.1–400.
        public var amount: Float
        /// Gaussian distribution (more speckled) instead of uniform.
        public var gaussian: Bool
        /// Brightness only: the same amount on every channel.
        public var monochromatic: Bool
        /// The pattern.
        public var seed: UInt32

        public init(amount: Float = 10, gaussian: Bool = false, monochromatic: Bool = false, seed: UInt32 = 0) {
            self.amount = amount; self.gaussian = gaussian; self.monochromatic = monochromatic; self.seed = seed
        }

        enum CodingKeys: String, CodingKey { case amount, gaussian, monochromatic, seed }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            amount = try c.decode(.amount, or: 10)
            gaussian = try c.decode(.gaussian, or: false)
            monochromatic = try c.decode(.monochromatic, or: false)
            seed = try c.decode(.seed, or: 0)
        }
    }

    public struct GaussianBlur: Hashable, Sendable, Codable {
        public static let radiusRange: ClosedRange<Float> = 0.1...250
        /// The blur's standard deviation in document pixels, 0.1–250.
        public var radius: Float

        public init(radius: Float = 10) { self.radius = radius }

        enum CodingKeys: String, CodingKey { case radius }

        public init(from decoder: any Decoder) throws {
            radius = try decoder.container(keyedBy: CodingKeys.self).decode(.radius, or: 10)
        }
    }

    /// A streak along `angle` with the spread of an even streak `distance` long.
    public struct MotionBlur: Hashable, Sendable, Codable {
        public static let angleRange: ClosedRange<Float> = -90...90
        public static let distanceRange: ClosedRange<Float> = 1...2000
        /// Direction in degrees, counterclockwise from horizontal as in Photoshop, −90–90.
        public var angle: Float
        /// Streak length in document pixels, 1–2000.
        public var distance: Float

        public init(angle: Float = 0, distance: Float = 10) { self.angle = angle; self.distance = distance }

        enum CodingKeys: String, CodingKey { case angle, distance }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            angle = try c.decode(.angle, or: 0)
            distance = try c.decode(.distance, or: 10)
        }
    }

    /// Photoshop's Unsharp Mask: each channel moved away from its blur, which sharpens edges.
    public struct UnsharpMask: Hashable, Sendable, Codable {
        public static let amountRange: ClosedRange<Float> = 1...500
        public static let radiusRange: ClosedRange<Float> = 0.1...1000
        public static let thresholdRange: ClosedRange<Float> = 0...255
        /// Strength in percent, 1–500.
        public var amount: Float
        /// The blur's radius in document pixels, 0.1–1000.
        public var radius: Float
        /// Levels taken off the sharpening, so that faint differences stay as they are, 0–255.
        public var threshold: Float

        public init(amount: Float = 50, radius: Float = 1, threshold: Float = 0) { self.amount = amount; self.radius = radius; self.threshold = threshold }

        enum CodingKeys: String, CodingKey { case amount, radius, threshold }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            amount = try c.decode(.amount, or: 50)
            radius = try c.decode(.radius, or: 1)
            threshold = try c.decode(.threshold, or: 0)
        }
    }

    /// Photoshop's High Pass: what the blur leaves out, around middle grey. In Overlay, Soft Light or Linear Light it
    /// sharpens the layers beneath.
    public struct HighPass: Hashable, Sendable, Codable {
        public static let radiusRange: ClosedRange<Float> = 0.1...1000
        /// The blur's radius in document pixels, 0.1–1000.
        public var radius: Float

        public init(radius: Float = 10) { self.radius = radius }

        enum CodingKeys: String, CodingKey { case radius }

        public init(from decoder: any Decoder) throws {
            radius = try decoder.container(keyedBy: CodingKeys.self).decode(.radius, or: 10)
        }
    }

    /// Photoshop's Surface Blur: smooths each channel with the neighbours close to it in value, so edges stay.
    public struct SurfaceBlur: Hashable, Sendable, Codable {
        public static let radiusRange: ClosedRange<Float> = 1...100
        public static let thresholdRange: ClosedRange<Float> = 2...255
        /// Half the window's side in document pixels, 1–100.
        public var radius: Float
        /// How far from a pixel's own value its neighbours still count, in levels, 2–255.
        public var threshold: Float

        public init(radius: Float = 5, threshold: Float = 15) { self.radius = radius; self.threshold = threshold }

        enum CodingKeys: String, CodingKey { case radius, threshold }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            radius = try c.decode(.radius, or: 5)
            threshold = try c.decode(.threshold, or: 15)
        }
    }

    public var kind: Kind {
        switch self {
        case .grain: .grain
        case .addNoise: .addNoise
        case .gaussianBlur: .gaussianBlur
        case .motionBlur: .motionBlur
        case .unsharpMask: .unsharpMask
        case .highPass: .highPass
        case .surfaceBlur: .surfaceBlur
        }
    }

    public var label: String { kind.label }

    /// Whether the filter reads the pixels around each one (the blurs and sharpeners), not each pixel alone.
    public var samplesNeighbours: Bool { kind.samplesNeighbours }

    /// Whether the filter moves coverage as well as colour (the blurs that soften the edges of what lies beneath). The
    /// rest keep the backdrop's.
    public var changesCoverage: Bool { kind.changesCoverage }

    /// A new filter of `kind` with its default settings; Grain and Add Noise take `seed`.
    public static func defaults(_ kind: Kind, seed: UInt32 = 0) -> FilterAdjustment {
        switch kind {
        case .grain: .grain(Grain(seed: seed))
        case .addNoise: .addNoise(AddNoise(seed: seed))
        case .gaussianBlur: .gaussianBlur(GaussianBlur())
        case .motionBlur: .motionBlur(MotionBlur())
        case .unsharpMask: .unsharpMask(UnsharpMask())
        case .highPass: .highPass(HighPass())
        case .surfaceBlur: .surfaceBlur(SurfaceBlur())
        }
    }

    /// The settings within their ranges, a non-finite one at its default (what a render uses).
    public var clamped: FilterAdjustment {
        func c(_ v: Float, _ r: ClosedRange<Float>, _ fallback: Float) -> Float { v.isFinite ? min(max(v, r.lowerBound), r.upperBound) : fallback }
        switch self {
        case .grain(let g):
            return .grain(Grain(amount: c(g.amount, Grain.amountRange, 25), size: c(g.size, Grain.sizeRange, 1.5),
                                roughness: c(g.roughness, Grain.roughnessRange, 50), seed: g.seed))
        case .addNoise(let n):
            return .addNoise(AddNoise(amount: c(n.amount, AddNoise.amountRange, 10), gaussian: n.gaussian, monochromatic: n.monochromatic, seed: n.seed))
        case .gaussianBlur(let b):
            return .gaussianBlur(GaussianBlur(radius: c(b.radius, GaussianBlur.radiusRange, 10)))
        case .motionBlur(let m):
            return .motionBlur(MotionBlur(angle: c(m.angle, MotionBlur.angleRange, 0), distance: c(m.distance, MotionBlur.distanceRange, 10)))
        case .unsharpMask(let u):
            return .unsharpMask(UnsharpMask(amount: c(u.amount, UnsharpMask.amountRange, 50), radius: c(u.radius, UnsharpMask.radiusRange, 1),
                                            threshold: c(u.threshold, UnsharpMask.thresholdRange, 0)))
        case .highPass(let h):
            return .highPass(HighPass(radius: c(h.radius, HighPass.radiusRange, 10)))
        case .surfaceBlur(let s):
            return .surfaceBlur(SurfaceBlur(radius: c(s.radius, SurfaceBlur.radiusRange, 5), threshold: c(s.threshold, SurfaceBlur.thresholdRange, 15)))
        }
    }

    // MARK: Codable (serde externally tagged, as `Adjustment`)

    public init(from decoder: any Decoder) throws {
        let v = try TaggedVariant(from: decoder)
        switch v.tag {
        case "Grain": self = .grain(try v.payload())
        case "AddNoise": self = .addNoise(try v.payload())
        case "GaussianBlur": self = .gaussianBlur(try v.payload())
        case "MotionBlur": self = .motionBlur(try v.payload())
        case "UnsharpMask": self = .unsharpMask(try v.payload())
        case "HighPass": self = .highPass(try v.payload())
        case "SurfaceBlur": self = .surfaceBlur(try v.payload())
        default: throw v.unknown()
        }
    }

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .grain(let p): try Tagged.variant("Grain", p, to: encoder)
        case .addNoise(let p): try Tagged.variant("AddNoise", p, to: encoder)
        case .gaussianBlur(let p): try Tagged.variant("GaussianBlur", p, to: encoder)
        case .motionBlur(let p): try Tagged.variant("MotionBlur", p, to: encoder)
        case .unsharpMask(let p): try Tagged.variant("UnsharpMask", p, to: encoder)
        case .highPass(let p): try Tagged.variant("HighPass", p, to: encoder)
        case .surfaceBlur(let p): try Tagged.variant("SurfaceBlur", p, to: encoder)
        }
    }
}

extension FilterAdjustment.Kind {
    public var label: String {
        switch self {
        case .grain: "Grain"
        case .addNoise: "Add Noise"
        case .gaussianBlur: "Gaussian Blur"
        case .motionBlur: "Motion Blur"
        case .unsharpMask: "Unsharp Mask"
        case .highPass: "High Pass"
        case .surfaceBlur: "Surface Blur"
        }
    }

    public var samplesNeighbours: Bool { self != .grain && self != .addNoise }

    public var changesCoverage: Bool { self == .gaussianBlur || self == .motionBlur }
}

extension Adjustment {
    /// The filter of a filter adjustment layer; nil for every other adjustment.
    public var asFilter: FilterAdjustment? {
        if case .filter(let f) = self { return f }
        return nil
    }
}
