// Port of photocraft-algo (crates/algo/src/segment/quick_ramp_tests.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// #12921: on a layer whose shapes sit on transparency, a Quick Selection click or drag on a soft grey
// ramp (ten 40 px blocks, 100 to 145 in 5-level steps) selects the whole ramp instead of stopping at
// the steps: transparency is an edge for the cut. A click on a red rectangle still selects it alone.

import Foundation
import Testing
@testable import PCAlgo
import PCFoundation

@Suite struct SelectionQuickRampTests {
    static let ramp = PixelRect(x0: 100, y0: 350, x1: 500, y1: 450), canvas = PixelRect(x: 0, y: 0, width: 800, height: 600)
    static let red1 = PixelRect(x0: 100, y0: 100, x1: 300, y1: 250), red2 = PixelRect(x0: 500, y0: 100, x1: 600, y1: 200)

    /// The issue's layer: transparent but for the two red rectangles and the ramp. `composite` puts it
    /// over white, as the document's composite reads.
    struct LayerSampler: SegmentSampler {
        var composite = false

        func rgba(_ r: PixelRect) -> [SIMD4<Float>] {
            (r.y0..<r.y1).flatMap { y in
                (r.x0..<r.x1).map { x -> SIMD4<Float> in
                    if red1.contains(x: x, y: y) || red2.contains(x: x, y: y) { return SIMD4(220.0 / 255, 30.0 / 255, 30.0 / 255, 1) }
                    if ramp.contains(x: x, y: y) { return SIMD4(SIMD3(repeating: Float(100 + 5 * ((x - 100) / 40)) / 255), 1) }
                    return composite ? SIMD4(1, 1, 1, 1) : .zero
                }
            }
        }
    }

    static func select(_ sampler: any SegmentSampler, _ points: [SIMD2<Float>], _ size: Float = 30) throws -> SelectionRegion {
        try #require(QuickSelection.quickSelect(CutSampler(sampler), canvas: canvas, points: points, size: size))
    }

    static func value(_ r: SelectionRegion, _ x: Int32, _ y: Int32) -> UInt8 {
        r.bbox.contains(x: x, y: y) ? r.mask[Int(y - r.bbox.y0) * r.bbox.width + Int(x - r.bbox.x0)] : 0
    }

    /// Whether the region reaches `rect`'s sides to a pixel.
    static func fits(_ r: SelectionRegion, _ rect: PixelRect) -> Bool {
        abs(r.bbox.x0 - rect.x0) <= 1 && abs(r.bbox.y0 - rect.y0) <= 1 && abs(r.bbox.x1 - rect.x1) <= 1 && abs(r.bbox.y1 - rect.y1) <= 1
    }

    /// Every pixel of the ramp fully selected, 2 px in from its outline (which is soft at the half
    /// resolution an 800 × 600 document is cut at).
    static func coversRamp(_ r: SelectionRegion) -> Bool {
        stride(from: ramp.y0 + 2, to: ramp.y1 - 2, by: 3).allSatisfy { y in stride(from: ramp.x0 + 2, to: ramp.x1 - 2, by: 3).allSatisfy { value(r, $0, y) == 255 } }
    }

    static let strokes: [[SIMD2<Float>]] = [[SIMD2(120, 400)], [SIMD2(280, 400)], (0...16).map { SIMD2(180 + 10 * Float($0), 400) }]

    /// A click on the first block, a click on the 120 block and a drag along the ramp.
    @Test(arguments: strokes) func aStrokeOnTheRampSelectsTheWholeRamp(_ points: [SIMD2<Float>]) throws {
        let r = try Self.select(LayerSampler(), points)
        #expect(Self.coversRamp(r) && Self.fits(r, Self.ramp), "bounds \(r.bbox)")
    }

    /// The 100 px brush disc also reaches over the ramp's outline onto transparency, and the footprint
    /// is always selected, so only the ramp and the disc may be.
    @Test func size100OnTheFirstBlockSelectsTheWholeRamp() throws {
        let r = try Self.select(LayerSampler(), [SIMD2(120, 400)], 100)
        #expect(Self.coversRamp(r), "bounds \(r.bbox)")
        // The 50 px radius grown by about 8.5 px, plus the soft half-resolution edge.
        let past = (r.bbox.y0..<r.bbox.y1).contains { y in
            (r.bbox.x0..<r.bbox.x1).contains { x in
                Self.value(r, x, y) > 0 && !Self.ramp.outset(by: 1).contains(x: x, y: y) && hypotf(Float(x) - 120, Float(y) - 400) > 62
            }
        }
        #expect(!past, "nothing past the ramp but the brush disc")
    }

    @Test func aClickOnRed1SelectsRed1Alone() throws {
        let r = try Self.select(LayerSampler(), [SIMD2(200, 175)])
        #expect(Self.fits(r, Self.red1), "\(r.bbox)")
        #expect(Self.value(r, 550, 150) == 0 && Self.value(r, 120, 400) == 0)
    }

    /// Opaque everywhere: the cut sampler changes nothing, the ramp was already whole.
    @Test func theCompositeReadsAsBefore() throws {
        let layer = LayerSampler(composite: true)
        let plain = try #require(QuickSelection.quickSelect(layer, canvas: Self.canvas, points: [SIMD2(180, 400)], size: 30))
        let cut = try Self.select(layer, [SIMD2(180, 400)])
        #expect(plain == cut && Self.coversRamp(cut) && Self.fits(cut, Self.ramp))
    }

    /// Partly transparent pixels lie between their colour and the transparent one, in proportion, also
    /// when the image is read at half resolution; a broken alpha reads as transparent.
    @Test func transparencyReadsAsAFarColour() {
        struct Row: SegmentSampler {
            func rgba(_ r: PixelRect) -> [SIMD4<Float>] {
                let px = [SIMD4<Float>(0.4, 1.5, -1, 1), SIMD4(0.4, 0.5, 0.6, 0.5), SIMD4(0.4, 0.5, 0.6, 0), SIMD4(0.4, 0.5, 0.6, .nan)]
                return (r.y0..<r.y1).flatMap { _ in (r.x0..<r.x1).map { px[Int($0)] } }
            }
        }
        let row = CutSampler(Row()).rgb(PixelRect(x: 0, y: 0, width: 4, height: 1)).px
        let want: [SIMD3<Float>] = [SIMD3(0.4, 1, 0), SIMD3(-0.8, -0.75, -0.7), SIMD3(-2, -2, -2), SIMD3(-2, -2, -2)]
        for (a, b) in zip(row, want) { for c in 0..<3 { #expect(abs(a[c] - b[c]) < 1e-6, "\(row)") } }
        #expect(CutSampler(Row()).rgbScaled(PixelRect(x: 0, y: 0, width: 4, height: 2), step: 2).px[1] == SIMD3(-2, -2, -2))
    }
}
