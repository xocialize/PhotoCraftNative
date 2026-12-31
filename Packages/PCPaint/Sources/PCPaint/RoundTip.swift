// The round tip's shape: how much paint one dab lays at each distance from its centre.
// New in the port. photocraft's measured tip (crates/paint/src/lib.rs, cf804c4b27) has the same form, a solid core and a
// Gaussian shoulder, but scales both with the size alone; Photoshop's edge also has a part in pixels.

import Foundation
import PCFoundation

/// Photoshop's computed round tip, measured from single clicks (28.1, measurement batch M8: hardness 0 to 100 in steps of
/// 5, 1 to 400 px): solid out to `core`, then `exp(−((d − core) / shoulder)²)`. It reaches past its size: at hardness 0 the
/// radius is only where a tenth of the paint is left.
///
/// Photoshop makes a bitmap of the tip centred on a pixel and shifts it to the dab's place, sharing each value between
/// the pixels it falls on (`onGrid`). A flattened tip is the round one squeezed.
public struct RoundTip: Equatable, Sendable {
    /// Radius of the solid middle, and the width of the shoulder around it, in pixels across the tip's short side.
    public let core: Float
    public let shoulder: Float

    /// `core = c · R − d` and `shoulder = a · R + b` at hardness 0, 0.05, … 1; `b` and `d` are in pixels.
    static let a: [Float] = [0.6667, 0.6205, 0.5786, 0.5347, 0.4936, 0.4543, 0.4156, 0.3757, 0.3403, 0.3019, 0.2684,
                             0.2356, 0.2025, 0.1723, 0.1422, 0.1116, 0.0872, 0.0637, 0.0409, 0.0203, 0]
    static let c: [Float] = [0, 0.0772, 0.1525, 0.2281, 0.2991, 0.3650, 0.4303, 0.4937, 0.5503, 0.6066, 0.6609,
                             0.7119, 0.7563, 0.7991, 0.8359, 0.8753, 0.9030, 0.9338, 0.9559, 0.9762, 0.9990]

    /// The tip of a brush `2 · radius` pixels across; `squeeze` is its roundness.
    public init(radius: Float, hardness: Float, squeeze: Float = 1) {
        let r: Float = radius.isFinite ? maxR(radius, 0.5) : 0.5
        let h: Float = hardness.isNaN ? 0 : clampR(hardness, 0, 1)
        let i = min(Int(h * 20), 19)
        let t = h * 20 - Float(i)
        let a = Self.a[i] + (Self.a[i + 1] - Self.a[i]) * t, c = Self.c[i] + (Self.c[i + 1] - Self.c[i]) * t
        var core = maxR(c * r - minR(1.75 * h, 1.08), 0), shoulder = a * r + minR(1.3 * h, 1.03)
        // Up to 3 px across every hardness gives the same tip, without a core.
        if r <= 1 {
            (core, shoulder) = (0, 0.35 + 0.9 * (r - 0.5))
        } else if r <= 1.5 {
            (core, shoulder) = (0, 0.8 + 0.4 * (r - 1))
        } else if r < 2.5 {
            core *= r <= 2 ? 1.56 * (r - 1.5) : 0.78 + 0.44 * (r - 2)
        }
        let s: Float = squeeze.isFinite ? clampR(squeeze, 1e-3, 1) : 1
        self.core = core * s
        self.shoulder = shoulder * s
    }

    /// How far the tip paints: past this under 0.1 % of the paint is left, and none is laid.
    public var reach: Float { core + 2.6 * shoulder }

    /// Whether the shift by part of a pixel shows (over 1 %), so that the dab has to be laid as Photoshop lays it.
    var onGrid: Bool { shoulder < 5 }

    /// The paint at distance `d` from the centre, 0 to 1. `exp(−u)` is `(1 − u/64)⁶⁴`, the same bits on every processor.
    @inline(__always) public func coverage(_ d: Float) -> Float {
        let x = (d - core) / shoulder
        var g = clampR(1 - x * x / 64, 0, 1)
        g *= g; g *= g; g *= g; g *= g; g *= g; g *= g
        return d <= core ? 1 : d < reach ? g : 0
    }

    /// A dab spacing for a brush `size` pixels across, as a share of its size (`BrushSettings.spacing`), whose strokes have
    /// smooth edges at every size and hardness: Photoshop's own 25 % where the edge is soft enough to hide the dabs, less
    /// where a hard edge would show them as bumps (12 % at 60 px and full hardness), and at least a pixel. How heavy a
    /// soft stroke comes out follows its spacing: at a tenth of this one it is a third wider.
    public static func smoothSpacing(size: Float, hardness: Float) -> Float {
        let d: Float = size.isFinite ? maxR(size, 1) : 1
        let tip = RoundTip(radius: d / 2, hardness: hardness)
        return maxR(minR(0.25 * d, (0.85 * d * tip.shoulder).squareRoot()), 1) / d
    }

    /// Distance from the centre where half the paint is left.
    public var halfRadius: Float { core + shoulder * (64 * (1 - powf(0.5, 1 / 64))).squareRoot() }
}

/// A dab's place on the pixel grid: the tip's bitmap is centred on pixel `(x, y)` and shared with the pixels before it by `gx`, `gy`.
struct GridPlace {
    let x: Float, y: Float, gx: Float, gy: Float
    init(_ cx: Float, _ cy: Float) {
        x = (cx - 0.5).rounded(.up); y = (cy - 0.5).rounded(.up)
        gx = x - (cx - 0.5); gy = y - (cy - 0.5)
    }
}

/// From `a` to `b` by `t`; exactly `a` where both are the same.
@inline(__always) func mix(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }

extension BrushSettings {
    /// How far a dab of the brush's full size reaches from its centre.
    public var tipReach: Float {
        let r = maxR(size, 1) / 2
        if case .round = tip, !aliased { return RoundTip(radius: r, hardness: hardness).reach }
        return r
    }
}
