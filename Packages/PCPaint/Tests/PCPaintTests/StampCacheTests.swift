// A dab on whole pixels is drawn once and moved (`StampCache`): it has to be the picture a dab drawn in its place is.

import PCFoundation
@testable import PCPaint
import Testing

@Suite struct StampCacheTests {
    static let tip = GrayTile(width: 24, height: 16, data: (0..<384).map { UInt16(($0 * 37) % 101 * 655) })
    static let kinds: [(String, @Sendable (inout BrushSettings) -> Void)] = [
        ("soft", { $0.hardness = 0 }), ("hard", { $0.hardness = 1 }), ("1 px", { $0.size = 1 }), ("3.5 px", { $0.size = 3.5; $0.hardness = 0.8 }),
        ("200 px", { $0.size = 200; $0.hardness = 0.3 }), ("flat and turned", { $0.roundness = 0.4; $0.angle = 33 }), ("square", { $0.square = true }),
        ("aliased", { $0.aliased = true }), ("sampled", { $0.tip = .sampled(tip) }), ("sampled, turned", { $0.tip = .sampled(tip); $0.angle = 71; $0.roundness = 0.6 }),
        ("sampled, 5 px", { $0.tip = .sampled(tip); $0.size = 5 }), ("noise", { $0.noise = true; $0.hardness = 0.2 }), ("wet edges", { $0.wetEdges = true }),
        ("texture on the stroke", { $0.texture = Texture(enabled: true, pattern: .tile(tip), depth: 0.8) }),
        ("texture in each tip", { $0.texture = Texture(enabled: true, pattern: .tile(tip), eachTip: true, depth: 0.8) }),
        ("dual tip", { $0.dualBrush = DualBrush(enabled: true, size: 9, hardness: 0.4, spacing: 0.4) }),
        ("pressure sets the size", { $0.pressureSize = true }), ("jitter", { $0.shapeDynamics = ShapeDynamics(enabled: true, size: .jitter(0.6), angle: .jitter(0.5)) }),
    ]

    @Test(arguments: kinds.indices)
    func movedIsDrawnInPlace(_ k: Int) {
        let b = with(brush()) { $0.size = 31; $0.hardness = 0.6; $0.angle = 0; Self.kinds[k].1(&$0) }, ctx = BrushContext(b)
        // Across the origin, so places below zero too; 1 px apart, the pressure changing now and then.
        let pts = (0..<40).map { StrokePoint(-61 + 3 * Double($0), 25 - 2 * Double($0), $0 % 12 < 8 ? 1 : 0.5) }
        let ds = dabs(Stroke(brush: b, points: pts), every: 1).map { Smudge.placed($0, b) }
        var cache = StampCache()
        #expect(ds.count > 60)
        for (i, d) in ds.enumerated() {
            let moved = cache.footprint(ctx, d, index: i), drawn = ctx.footprint(d, index: i)
            let same = moved.rect == drawn.rect && moved.cov == drawn.cov && moved.index == drawn.index && moved.dab == drawn.dab
            #expect(same, "\(Self.kinds[k].0), dab \(i) at \(d.center)")
            if !same { return }
        }
    }
}
