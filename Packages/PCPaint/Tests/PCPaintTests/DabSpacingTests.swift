// Port of photocraft-paint's brush_spacing_fade_size_tests.rs, brush_size_fade_end_tests.rs and
// brush_spacing_elliptic_tip_tests.rs (#17310, #17311, #17312), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft
// contributors: dabs are spaced by the tip's size as Size Fade shrinks it and by a flattened tip's short axis, and a
// fade to nothing ends the stroke. The centres were measured in the reference application.

import Foundation
import PCFoundation
@testable import PCPaint
import Testing

@Suite struct DabSpacingTests {
    static let line = [StrokePoint(100, 100, 1), StrokePoint(700, 100, 1)]

    func fading(_ steps: UInt32, minimum: Float = 0) -> BrushSettings {
        var b = BrushSettings()
        b.size = 30
        b.spacing = 1.5
        b.seed = 17311
        b.shapeDynamics.enabled = true
        b.shapeDynamics.size = Dynamic(control: .fade, fadeSteps: steps, minimum: minimum)
        return b
    }

    func centres(_ b: BrushSettings, _ pts: [StrokePoint] = line) -> [Double] { dabs(Stroke(brush: b, points: pts)).map(\.center.x) }

    /// photocraft's `endpoint_dab_fills_a_shortfall_without_doubling_a_nearby_step` (da6ea15bd6).
    @Test(arguments: [399.99997, 400, 400.00001, 405.25]) func theEndDabFillsAShortfallWithoutDoublingANearbyStep(span: Double) {
        var b = BrushSettings()
        b.size = 100
        b.spacing = 0.1
        b.spacingEnabled = true
        b.smoothing = Smoothing(enabled: false)
        func centres(_ generator: DabGenerator) -> [Double] {
            var g = generator, dabs: [Dab] = [], dual: [Dab] = []
            g.push([.withoutPressure(100, 550), .withoutPressure(100 + span, 550)], &dabs, &dual)
            g.finish(&dabs, &dual)
            return dabs.map(\.center.x)
        }
        let plain = DabGenerator(brush: b, zoom: 1)
        let xs = centres(plain.withEndpointDab())
        #expect(xs.count { abs($0 - (100 + span)) < 0.01 } == 1, "exactly one dab at the end")
        #expect(abs(xs[1] - 110) < 1e-9, "the spacing before it is unchanged")
        #expect(Array(xs.prefix(centres(plain).count)) == centres(plain))
    }

    @Test func sizeFadeSpacingTracksTheMeasuredCentres() {
        let xs = centres(fading(10))
        let measured: [Double] = [100, 144, 185, 221, 252, 280, 302, 320, 334, 342]
        #expect(xs.count == measured.count)
        for (x, want) in zip(xs, measured) { #expect(abs(x - want) <= 1.0001, "\(x), measured \(want)") }
    }

    @Test func aPositiveMinimumKeepsSpacingWithTheFadedSizeAcrossInputChunks() throws {
        let brush = fading(10, minimum: 0.3)
        let whole = dabs(Stroke(brush: brush, points: Self.line))
        #expect(whole.count == 32)
        for (a, b) in zip(whole, whole.dropFirst()) { #expect(abs(b.center.x - a.center.x - Double(a.radius * 2 * brush.spacing)) < 1e-4) }
        let last = try #require(whole.last)
        #expect(last.center.x > 680 && abs(last.radius * 2 - 9) < 1e-4)
        var gen = DabGenerator(brush: brush, zoom: 1)
        var chunked: [Dab] = [], dual: [Dab] = []
        for x in stride(from: 100.0, through: 700, by: 50) { gen.push([StrokePoint(x, 100, 1)], &chunked, &dual) }
        gen.finish(&chunked, &dual)
        #expect(chunked.count == whole.count)
        for (a, b) in zip(chunked, whole) { #expect(abs(a.center.x - b.center.x) < 1e-4 && a.radius == b.radius) }
    }

    @Test func otherFadesDoNotChangeSpacing() {
        var plain = fading(10)
        plain.shapeDynamics.size.control = .off
        let expected = centres(plain), fade = Dynamic(control: .fade, fadeSteps: 3)
        for control in 0..<4 {
            var b = plain
            switch control {
            case 0: b.transfer.enabled = true; b.transfer.opacity = fade
            case 1: b.transfer.enabled = true; b.transfer.flow = fade
            case 2: b.shapeDynamics.angle = fade
            default: b.shapeDynamics.roundness = fade
            }
            #expect(centres(b) == expected, "\(control)")
        }
    }

    @Test func aSizeFadeToNothingEndsTheStroke() throws {
        for count: UInt32 in [5, 10] {
            let brush = fading(count)
            let steps = dabs(Stroke(brush: brush, points: Self.line))
            #expect(steps.count == Int(count))
            for (i, d) in steps.enumerated() { #expect(abs(d.radius * 2 - 30 * (1 - Float(i) / Float(count))) < 1e-4) }
            var surface = Surface(format: .rgba32f)
            renderStroke(&surface, brush, Self.line)
            let last = try #require(steps.last)
            #expect(surface.rgba(x: Int32(last.center.x.rounded()), y: 100).w > 0)
            let tail = Int32((last.center.x + Double(last.radius) + 4).rounded(.up))
            let px = surface.readRegion(PixelRect(x0: tail, y0: 75, x1: 701, y1: 126))
            #expect(px.allSatisfy { $0 == 0 }, "a tail past the last dab, Fade \(count)")
        }
        let kept = dabs(Stroke(brush: fading(10, minimum: 0.3), points: Self.line))
        #expect(kept.count > 10 && kept.dropFirst(10).allSatisfy { abs($0.radius - 4.5) < 1e-4 }, "a minimum keeps painting")
    }

    @Test func zeroPressureAndARoundnessFadeKeepTheirFloors() {
        var pressure = BrushSettings()
        pressure.size = 30
        pressure.pressureSize = true
        let faint = dabs(Stroke(brush: pressure, points: [StrokePoint(0, 0, 0), StrokePoint(10, 0, 0)]))
        #expect(!faint.isEmpty && faint.allSatisfy { $0.radius == 0.5 })
        var b = fading(10)
        b.shapeDynamics.roundness = b.shapeDynamics.size
        b.shapeDynamics.size.control = .off
        let steps = dabs(Stroke(brush: b, points: Self.line))
        #expect(steps.count > 10 && steps.dropFirst(10).allSatisfy { $0.radius == 15 && $0.roundness == 0.01 })
    }

    func flat(_ roundness: Float = 0.2) -> BrushSettings {
        var b = BrushSettings()
        b.size = 40
        b.roundness = roundness
        b.spacing = 1.5
        b.seed = 17310
        return b
    }

    @Test func aFlattenedTipIsSpacedByItsShortAxis() {
        for angle: Float in [0, 90] {
            for vertical in [false, true] {
                var b = flat()
                b.angle = angle
                let end = vertical ? StrokePoint(100, 400, 1) : StrokePoint(400, 100, 1)
                let steps = dabs(Stroke(brush: b, points: [StrokePoint(100, 100, 1), end]))
                #expect(steps.count == 26, "\(angle)°, vertical \(vertical)")
                for (i, d) in steps.enumerated() { #expect(abs((vertical ? d.center.y : d.center.x) - (100 + 12 * Double(i))) < 1e-4) }
            }
        }
        // Half roundness leaves no gaps, and a round tip is spaced as before.
        var surface = Surface(format: .rgba32f)
        let line = [StrokePoint(100, 100, 1), StrokePoint(400, 100, 1)]
        renderStroke(&surface, flat(0.5), line)
        #expect((100...400).allSatisfy { surface.rgba(x: $0, y: 100).w > 0.5 })
        var round = flat(1)
        round.size = 20
        round.spacing = 2
        let xs = centres(round, line)
        #expect(xs.count == 8 && abs((xs.last ?? 0) - 380) < 1e-4)
    }

    @Test func theBlockAndSpacingUncheckedIgnoreRoundness() {
        let line = [StrokePoint(100, 100, 1), StrokePoint(400, 100, 1)]
        var block = flat()
        block.aliased = true
        block.square = true
        let pitch = zip(centres(block, line), centres(block, line).dropFirst()).map { $1 - $0 }
        #expect(!pitch.isEmpty && pitch.allSatisfy { abs($0 - 60) < 1e-4 }, "the Block draws a full square")
        var unchecked = flat(), round = flat(1)
        unchecked.spacingEnabled = false
        round.spacingEnabled = false
        #expect(centres(unchecked, line) == [100, 160, 220, 280, 340, 400])
        for (ms, count) in [(400.0, 51), (40.0, 6)] {
            let timed = [line[0], line[1].with(time: ms)]
            #expect(centres(unchecked, timed).count == count, "\(ms) ms")
            #expect(centres(unchecked, timed) == centres(round, timed))
        }
    }
}
