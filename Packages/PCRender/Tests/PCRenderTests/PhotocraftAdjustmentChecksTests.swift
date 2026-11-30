// The AB-T-0685 "check" items photocraft measured against Photoshop after the port's base, taken where
// the port had no Photoshop fit of its own, with upstream's measured points as tests.
// Port of photocraft-compose tests, MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.

import Foundation
import Testing
import PCDocument
import PCFoundation
@testable import PCRender

@Suite struct PhotocraftAdjustmentChecksTests {
    /// One colour through `adj` on the CPU (display RGB, sRGB transfer).
    static func apply(_ adj: Adjustment, _ c: SIMD3<Float>, depth: SampleType? = .u8, mode: ColorMode = .rgb) -> SIMD3<Float> {
        var b = RGBABuffer(rect: PixelRect(x: 0, y: 0, width: 1, height: 1), filled: SIMD4(c, 1))
        PreparedAdjustment(adj, transfer: depth == .f32 ? .gamma(1) : .srgb, depth: depth, mode: mode).apply(to: &b)
        let p = b.px[0]
        return SIMD3(p.x, p.y, p.z)
    }

    /// The same colours through `adj` as an adjustment layer, on the CPU and checked against Metal.
    static func renderBoth(_ adj: Adjustment, _ colours: [SIMD3<Float>], depth: SampleType = .u8, tol: Float = 1.0 / 255) {
        var d = Document(name: "c", size: PixelSize(width: colours.count, height: 1), mode: .rgb, depth: depth)
        for (i, c) in colours.enumerated() {
            d.layers.append(DT.solidLayer("c\(i)", DT.rect(Int32(i), 0, Int32(i) + 1, 1), SIMD4(c, 1), format: d.pixelFormat))
        }
        d.layers.append(DT.adjustment(adj))
        _ = DT.render(d, tol: tol)
    }

    /// photocraft #4645: Photoshop's own render (psd-tools huesaturation_lightness_rgb.psd, "Hue/Saturation 1"):
    /// a dull magenta gets the whole range edit, as a vivid one does. Greys have no hue, so the ranges leave
    /// them alone and only the master Lightness moves them.
    @Test func hueRangesApplyInFullToDullColours() {
        func range(_ lightness: Float, _ b: SIMD4<Float>) -> HueRange { HueRange(lightness: lightness, bounds: b) }
        let ranges = [range(-11, SIMD4(-57, 4, 82, 175)), range(100, SIMD4(12, 45, 75, 105)), HueRange.neutral(2), HueRange.neutral(3),
                      HueRange.neutral(4), range(100, SIMD4(-117, -50, 39, 104))]
        let a = Adjustment.hueSaturation(.init(lightness: 17, ranges: ranges))
        let measured: [(SIMD3<Float>, Float)] = [(SIMD3(126, 97, 120), 148), (SIMD3(131, 103, 125), 152), (SIMD3(95, 69, 90), 122)]
        for (input, want) in measured {
            let got = Self.apply(a, input / 255) * 255
            #expect((0..<3).allSatisfy { abs(got[$0] - want) <= 2 }, "\(input): \(got) vs Photoshop \(want)")
        }
        let g = Self.apply(a, SIMD3(repeating: 0.4))
        #expect(abs(g.x - g.y) < 1e-6 && abs(g.y - g.z) < 1e-6 && abs(g.x - (0.4 + 0.6 * 0.17)) < 1e-4, "\(g)")
        Self.renderBoth(a, measured.map { $0.0 / 255 } + [SIMD3(repeating: 0.4)])
    }
}
