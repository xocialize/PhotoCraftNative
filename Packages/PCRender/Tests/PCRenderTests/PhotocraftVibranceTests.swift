// Port of photocraft-compose (crates/compose/src/adjust_vibrance_modern_tests.rs, adjust/vibrance_sixteen_bit_tests.rs), MIT OR
// Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// Its measured colours, which need no fixtures: Photoshop's answers in an 8-bit sRGB document. Left out: `unmeasured_cases_keep_
// the_older_maths` for Vibrance with Saturation, which the port has measured, and the White Balance eyedropper, which it doesn't have.

import Foundation
import simd
import Testing
import PCDocument
import PCFoundation
@testable import PCRender

@Suite struct PhotocraftVibranceTests {
    typealias V = Adjustment.Vibrance

    /// Red, green, blue, yellow, cyan, magenta, skin, muted, steel blue, hazy, hazy dark.
    static let samples: [SIMD3<Float>] = [[200, 40, 40], [40, 160, 60], [40, 60, 200], [220, 200, 40], [40, 190, 200], [190, 50, 180], [220, 170, 140], [140, 120, 100], [40, 80, 120], [160, 170, 185], [120, 125, 135]].map(colour)
    static func colour(_ c: [Float]) -> SIMD3<Float> { SIMD3(c[0], c[1], c[2]) }

    /// Vibrance, Saturation, and what each sample becomes.
    static let measured: [(Float, Float, [[Float]])] = [
        (100, 0, [[211, 0, 0], [0, 171, 0], [0, 0, 206], [227, 204, 0], [0, 192, 209], [202, 0, 190], [237, 163, 110], [157, 119, 68], [0, 54, 130], [120, 153, 192],
            [90, 109, 141]]),
        (50, 0, [[205, 21, 21], [0, 165, 11], [0, 25, 203], [224, 202, 0], [0, 192, 204], [196, 0, 185], [225, 169, 134], [146, 121, 93], [0, 72, 125], [151, 166, 188],
            [114, 122, 137]]),
        (-50, 0, [[176, 76, 76], [84, 141, 89], [98, 104, 188], [207, 192, 109], [123, 180, 185], [169, 93, 163], [196, 168, 154], [121, 111, 102], [68, 82, 103],
            [164, 169, 176], [121, 123, 127]]),
        (-100, 0, [[151, 89, 89], [94, 119, 96], [120, 123, 175], [193, 183, 134], [142, 165, 168], [147, 106, 143], [171, 160, 154], [102, 99, 97], [72, 77, 84],
            [163, 164, 165], [119, 119, 120]]),
        (0, 50, [[226, 0, 0], [0, 168, 0], [17, 54, 224], [224, 200, 0], [0, 196, 210], [212, 0, 200], [237, 161, 104], [147, 118, 86], [0, 82, 137], [156, 171, 192],
            [118, 125, 140]]),
        (0, 100, [[246, 0, 0], [0, 175, 0], [0, 50, 239], [224, 200, 0], [0, 201, 219], [229, 0, 215], [252, 152, 39], [154, 117, 70], [0, 84, 152], [152, 171, 198],
            [115, 125, 144]]),
        (0, -50, [[162, 78, 78], [103, 150, 107], [60, 68, 159], [209, 200, 157], [131, 183, 188], [159, 87, 153], [202, 177, 165], [132, 122, 112], [62, 78, 100],
            [164, 170, 177], [122, 125, 130]]),
        (0, -100, [[103, 103, 103], [139, 139, 139], [76, 76, 76], [200, 200, 200], [174, 174, 174], [112, 112, 112], [183, 183, 183], [124, 124, 124], [76, 76, 76],
            [169, 169, 169], [125, 125, 125]]),
    ]

    /// Temperature, Tint, Vibrance, Saturation, and what each sample becomes.
    static let withTemperatureAndTint: [(Float, Float, Float, Float, [[Float]])] = [
        (-40, 20, 60, 0, [[203, 0, 104], [0, 180, 142], [0, 1, 253], [191, 215, 112], [0, 165, 251], [141, 0, 246], [191, 172, 220], [89, 110, 189], [0, 58, 205],
            [121, 157, 245], [29, 108, 218]]),
        (30, -50, 0, 50, [[255, 16, 0], [0, 215, 0], [61, 97, 218], [241, 235, 0], [0, 240, 171], [255, 51, 177], [255, 198, 0], [186, 167, 0], [11, 122, 119],
            [184, 214, 161], [151, 175, 98]]),
        (25, 0, -50, 0, [[218, 95, 88], [116, 167, 97], [115, 115, 185], [242, 212, 126], [155, 198, 188], [201, 114, 165], [230, 191, 168], [156, 133, 110],
            [86, 95, 104], [190, 187, 182], [147, 140, 132]]),
    ]

    static func run(_ v: V, _ c: SIMD3<Float>, depth: SampleType = .u8) -> SIMD3<Float> {
        (VibranceResponseTests.through(v, c / 255, depth: depth) * 255).rounded(.toNearestOrAwayFromZero)
    }
    static func worst(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { simd_reduce_max(simd_abs(a - b)) }

    @Test func matchesTheMeasuredRows() {
        for (v, s, rows) in Self.measured {
            for (c, want) in zip(Self.samples, rows) {
                let got = Self.run(V(vibrance: v, saturation: s, useLegacy: false), c)
                #expect(Self.worst(got, Self.colour(want)) <= 3, "Vibrance \(v), Saturation \(s): \(c) to \(got), measured \(want)")
            }
            for g in [0, 36, 73, 109, 146, 182, 219, 255] as [Float] {
                #expect(Self.worst(Self.run(V(vibrance: v, saturation: s, useLegacy: false), SIMD3(repeating: g)), SIMD3(repeating: g)) <= 1, "grey \(g)")
            }
        }
    }

    @Test func useLegacyKeepsTheOlderFormula() {
        let tr = Transfer.forDocument(mode: .rgb, depth: .u8)
        for (v, s, _) in Self.measured {
            for c in Self.samples {
                let older = (AdjustMath.vibrancePixel(c / 255, v / 100, s / 100, tr, 1) * 255).rounded(.toNearestOrAwayFromZero)
                #expect(Self.run(V(vibrance: v, saturation: s), c) == older)
            }
        }
        // Saturation -100 greys blue to 76, and much darker the older way.
        let blue = SIMD3<Float>(40, 60, 200)
        #expect(Self.worst(Self.run(V(saturation: -100, useLegacy: false), blue), Self.run(V(saturation: -100), blue)) > 20)
    }

    @Test func betweenMeasuredValues() {
        for c in Self.samples {
            let at = { Self.run(V(saturation: $0, useLegacy: false), c) }
            let (lo, mid, hi) = (at(-40), at(-50), at(-60))
            #expect(all(mid .>= simd_min(lo, hi) - 1) && all(mid .<= simd_max(lo, hi) + 1), "\(c): \(lo) \(mid) \(hi)")
        }
    }

    /// Temperature, Tint and one slider, at settings the port's tables fill in: photocraft allows itself 3 where the slider
    /// desaturates, and only asks to be nearer than the older formula where it doesn't.
    @Test func temperatureAndTintWithASlider() {
        for (t, i, v, s, rows) in Self.withTemperatureAndTint {
            func off(_ legacy: Bool) -> [Float] {
                zip(Self.samples, rows).map { Self.worst(Self.run(V(vibrance: v, saturation: s, temperature: t, tint: i, useLegacy: legacy), $0), Self.colour($1)) }
            }
            let newer = off(false), older = off(true)
            let mean = newer.reduce(0, +) / 11
            M1.say("Temperature \(t) Tint \(i) Vibrance \(v) Saturation \(s): mean \(mean) each \(newer); older \(older.reduce(0, +) / 11)")
            #expect(mean < older.reduce(0, +) / 11)
            if v < 0 || s < 0 { #expect(newer.max()! <= 3) }
        }
    }

    // MARK: 16 bits

    @Test func sixteenBitsAsEight() {
        let blue = SIMD3<Float>(50, 50, 200) / 255
        for v in [V(vibrance: 40, useLegacy: false), V(saturation: -100, useLegacy: false)] {
            #expect(VibranceResponseTests.through(v, blue, depth: .u16) == VibranceResponseTests.through(v, blue, depth: .u8))
        }
    }

    @Test func sixteenBitsKeepFinerSteps() {
        // The 257 values of 16 bits from one 8-bit level of red to the next.
        let out = Set((0...256).map { i -> SIMD3<Int32> in
            let c = SIMD3<Float>(Float(140 * 257 + i) / 65535, 120.0 / 255, 100.0 / 255)
            let o = VibranceResponseTests.through(V(vibrance: 40, useLegacy: false), c, depth: .u16) * 65535
            return SIMD3(Int32(o.x.rounded()), Int32(o.y.rounded()), Int32(o.z.rounded()))
        })
        #expect(out.count > 64, "\(out.count) different results")
    }
}
