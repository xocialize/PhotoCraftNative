// The round tip's shape (`RoundTip`), against numbers read from single clicks of Photoshop 28.1 (measurement batch M8).
// `TipOracleTests` compares whole strokes when that batch is at hand.
// New in the port; no photocraft counterpart.

import PCFoundation
@testable import PCPaint
import Testing

@Suite struct RoundTipTests {
    /// The paint of one click in the middle of a pixel, `r` pixels to its right.
    static func click(_ size: Float, _ hardness: Float) -> (Int32) -> Float {
        let b = with(brush()) { $0.size = size; $0.hardness = hardness }
        let r = raster(b, Dab.round(PaintPoint(300.5, 300.5), size / 2, 1))
        return { at(r, 300 + $0, 300) }
    }

    @Test func aClickLaysPhotoshopsPaint() {
        let measured: [(size: Float, hardness: Float, paint: [(Int32, Float)])] = [
            (120, 0, [(0, 1), (20, 0.777), (40, 0.363), (60, 0.102), (80, 0.017)]),
            (120, 0.5, [(40, 0.994), (50, 0.63), (60, 0.192), (70, 0.028), (80, 0)]),
            (120, 0.9, [(56, 1), (58, 0.781), (60, 0.32), (62, 0.068), (66, 0)]),
            (40, 0, [(10, 0.565), (20, 0.102), (30, 0.012)]),
            (40, 0.5, [(14, 0.929), (18, 0.41), (22, 0.074), (26, 0.005)]),
            (13, 1, [(5, 1), (6, 0.781), (7, 0.106)]),
            (3, 0.5, [(0, 1), (1, 0.37), (2, 0.019)]),
            (1, 1, [(0, 1), (1, 0)]),
        ]
        for m in measured {
            let ours = Self.click(m.size, m.hardness)
            for (r, paint) in m.paint { #expect(abs(ours(r) - paint) < (m.hardness == 1 ? 0.07 : 0.03), "\(m.size) px, hardness \(m.hardness), \(r) px out: \(ours(r)), Photoshop \(paint)") }
        }
    }

    /// Between the pixels a small tip is its bitmap shared by its neighbours: on a corner a 1 px dab gives four a quarter each.
    @Test func aTipBetweenPixelsIsSharedByThem() {
        let b = with(brush()) { $0.size = 1 }
        let r = raster(b, Dab.round(PaintPoint(10, 10), 0.5, 1))
        for (x, y) in [(9, 9), (10, 9), (9, 10), (10, 10)] as [(Int32, Int32)] { #expect(abs(at(r, x, y) - 0.25) < 0.001) }
        #expect(abs(r.1.reduce(0, +) - 1) < 0.005)
        // The paint laid doesn't depend on the place, whatever the size and hardness.
        for (size, hardness) in [(3, 0), (12, 1), (40, 0.95)] as [(Float, Float)] {
            let b = with(brush()) { $0.size = size; $0.hardness = hardness }
            let sums = [(50.5, 50.5), (50.75, 50.5), (50, 50), (50.3, 50.8)].map { raster(b, Dab.round(PaintPoint($0.0, $0.1), size / 2, 1)).1.reduce(0, +) }
            #expect(sums.max()! - sums.min()! < 0.001 * sums.max()!, "\(size) px, hardness \(hardness): \(sums)")
        }
    }

    @Test func hardnessAndSizeChangeTheTipSmoothly() {
        for h in 0..<100 {
            let a = RoundTip(radius: 30, hardness: Float(h) / 100), b = RoundTip(radius: 30, hardness: Float(h + 1) / 100)
            #expect(b.core >= a.core && b.core - a.core < 0.7 && abs(b.shoulder - a.shoulder) < 0.4 && b.reach <= a.reach, "hardness \(h) %")
        }
        for h: Float in [0, 0.5, 1] {
            for d in 10..<200 {
                let a = RoundTip(radius: Float(d) / 20, hardness: h), b = RoundTip(radius: Float(d + 1) / 20, hardness: h)
                #expect(b.halfRadius > a.halfRadius && b.halfRadius - a.halfRadius < 0.2, "\(Float(d) / 10) px, hardness \(h): \(a.halfRadius) to \(b.halfRadius)")
            }
        }
        for v: Float in [.nan, .infinity, -.infinity, -1, 0] {
            for tip in [RoundTip(radius: v, hardness: 0.5), RoundTip(radius: 5, hardness: v), RoundTip(radius: 5, hardness: 0.5, squeeze: v)] {
                #expect(tip.core.isFinite && tip.shoulder > 0 && tip.reach.isFinite, "\(v): \(tip)")
            }
        }
    }

    /// Strokes at `smoothSpacing` have straight edges as wide as the brush, and never closer dabs than they need.
    @Test func smoothSpacingHidesTheDabs() {
        #expect(RoundTip.smoothSpacing(size: 60, hardness: 0) == 0.25 && RoundTip.smoothSpacing(size: 60, hardness: 0.5) == 0.25)
        #expect(abs(RoundTip.smoothSpacing(size: 60, hardness: 1) - 0.121) < 0.001)
        #expect(RoundTip.smoothSpacing(size: 2, hardness: 1) == 0.5 && RoundTip.smoothSpacing(size: .nan, hardness: .nan) == 1)
        for (size, hardness) in [(12, 1), (60, 0.95), (60, 1), (200, 0.9), (200, 1)] as [(Float, Float)] {
            let b = with(brush()) { $0.size = size; $0.hardness = hardness; $0.spacing = RoundTip.smoothSpacing(size: size, hardness: hardness) }
            let s = paint(b, line(0, 600, 150.3)), half = Int32(size / 2) + 8
            var widths: [Float] = []
            for x: Int32 in 250..<350 {
                let c = (150 - half...150 + half).map { s.rgba(x, $0).w }
                widths.append(c.reduce(0, +))
                #expect(c[c.count / 2] == 1)
            }
            let (least, most) = (widths.min()!, widths.max()!)
            #expect(most - least < 0.2, "\(size) px, hardness \(hardness): bumps of \(most - least) px")
            #expect(abs(most - size) < size * 0.02 + 0.3, "\(size) px, hardness \(hardness): \(most) px wide")
        }
    }

    /// While a stroke is drawn, a tile that only a Dual Brush dab changed is redrawn too: the piecewise result is the whole stroke's.
    @Test func aStrokeDrawnPieceByPieceShowsItsDualBrush() throws {
        let b = try #require(parityBrushes().first { $0.0 == "everything" }?.1)
        var pre = Surface(format: .rgba32f)
        pre.fill(PixelRect(x0: -40, y0: -40, x1: 300, y1: 220), with: [0.3, 0.6, 0.9, 1])
        var pieces = pre, whole = pre
        var r = StrokeRenderer(b, format: pre.format)
        for i in stride(from: 0, to: parityPoints.count, by: 7) {
            r.push(Array(parityPoints[i..<min(i + 7, parityPoints.count)]))
            r.composite(pre: pre, target: &pieces, all: false)
        }
        r.finish()
        r.composite(pre: pre, target: &pieces, all: false)
        r.composite(pre: pre, target: &whole, all: true)
        #expect(pieces.readRegion(r.bounds) == whole.readRegion(r.bounds))
    }
}
