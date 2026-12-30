// Port of photocraft-compose (crates/compose/src/tests.rs `clipped_layer_fill_blends_like_an_unclipped_one`, advanced_tests.rs `clipped_transparency_shapes_off_blends_alpha_as_fill`), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// A clipped layer's Fill in the eight special blend modes (photocraft #15696, #24130). Every render
// is checked on Metal too.

import Foundation
import Testing
import PCDocument
import PCFoundation
@testable import PCRender

@Suite struct ClippedLayerFillTests {
    static let modes = BlendMode.allCases.filter(PSBlend.fillIsSpecial)

    static func doc(_ depth: SampleType, base: SIMD4<Float>, top: SIMD4<Float>, _ edit: (inout Layer) -> Void) -> Document {
        var d = Document(name: "clip fill", size: PixelSize(width: 12, height: 8), mode: .rgb, depth: depth)
        d.layers.append(DT.solidLayer("base", d.bounds, base, format: d.pixelFormat))
        var l = DT.solidLayer("top", d.bounds, top, format: d.pixelFormat)
        edit(&l)
        d.layers.append(l)
        return d
    }

    static func tol(_ depth: SampleType) -> Float { depth == .f32 ? 1e-4 : 1.0 / 255 }

    /// Clipping an opaque layer to an opaque base that it covers hides nothing, so its Fill keeps the
    /// special eight's blend instead of reading as Opacity, in every depth.
    @Test func clippedLayerFillBlendsLikeAnUnclippedOne() {
        #expect(Self.modes.count == 8)
        for depth in [SampleType.u8, .u16, .f32] {
            for mode in Self.modes {
                for (fill, opacity) in [(Float(0.3), Float(1)), (0.3, 0.6), (0, 1)] {
                    func px(_ clipped: Bool) -> SIMD4<Float> {
                        let d = Self.doc(depth, base: SIMD4(90.0 / 255, 110.0 / 255, 130.0 / 255, 1), top: SIMD4(200.0 / 255, 150.0 / 255, 80.0 / 255, 1)) {
                            $0.blend = mode; $0.fillOpacity = fill; $0.opacity = opacity; $0.clipped = clipped
                        }
                        return DT.px(d, 3, 3, name: "\(mode) \(depth) clipped \(clipped)")
                    }
                    let (u, c) = (px(false), px(true))
                    #expect(DT.close4(c, u, 1e-4), "\(depth) \(mode) fill \(fill) opacity \(opacity): \(c) vs \(u)")
                }
            }
        }
    }

    /// Over a base with soft edges the blend is the same and the base's alpha is kept.
    @Test func clippedFillKeepsTheBasesAlpha() {
        let (b, t) = (SIMD3<Float>(0.35, 0.45, 0.5), SIMD3<Float>(0.8, 0.6, 0.3))
        for mode in Self.modes {
            let d = Self.doc(.f32, base: SIMD4(b, 0.5), top: SIMD4(t, 0.8)) {
                $0.blend = mode; $0.fillOpacity = 0.4; $0.opacity = 0.7; $0.clipped = true
            }
            let got = DT.px(d, 3, 3, name: "\(mode) soft")
            let space = BlendSpace(lab: false, hdr: true), (opacity, fill) = PSBlend.opacityAndFill(mode, opacity: 0.7, fill: 0.4, space)
            let want = PSBlend.compositeFill(mode, SIMD4(b, 1), SIMD4(t, 0.8), opacity: opacity, fill: fill, gamma: 1, space)
            #expect(DT.close4(got, SIMD4(want.x, want.y, want.z, 0.5), 1e-4), "\(mode): \(got) vs \(want)")
        }
    }

    /// The other modes take a clipped layer's Fill as coverage.
    @Test func otherModesTakeClippedFillAsCoverage() {
        for mode in [BlendMode.normal, .multiply, .screen, .overlay, .luminosity] {
            func px(_ fill: Float, _ opacity: Float) -> SIMD4<Float> {
                DT.px(Self.doc(.u8, base: SIMD4(0.35, 0.45, 0.5, 0.7), top: SIMD4(0.8, 0.6, 0.3, 0.8)) {
                    $0.blend = mode; $0.fillOpacity = fill; $0.opacity = opacity; $0.clipped = true
                }, 3, 3)
            }
            #expect(px(0.5, 1) == px(1, 0.5), "\(mode)")
        }
    }

    /// Transparency Shapes Layer off (photocraft #24130): the masks carry the coverage and the layer's own
    /// alpha enters the blend as Fill, with and without a mask.
    @Test func clippedTransparencyShapesOffBlendsAlphaAsFill() {
        let b = SIMD3<Float>(20, 20, 25) / 255, t = SIMD3<Float>(128, 0, 128) / 255
        let (alpha, opacity, fill, reveal) = (Float(77.0 / 255), Float(135.0 / 255), Float(128.0 / 255), Float(179.0 / 255))
        for depth in [SampleType.u8, .u16, .f32] {
            for mode in Self.modes {
                for masked in [false, true] {
                    let d = Self.doc(depth, base: SIMD4(b, 1), top: SIMD4(t, alpha)) {
                        $0.blend = mode; $0.opacity = opacity; $0.fillOpacity = fill; $0.clipped = true
                        $0.advanced.transparencyShapes = false
                        if masked {
                            var m = Surface(format: PixelFormat(mode: .grayscale, sample: .u8, alpha: false))
                            m.fill(DT.rect(0, 0, 12, 8), with: [reveal])
                            $0.mask = LayerMask(surface: m)
                        }
                    }
                    let got = DT.px(d, 3, 3, name: "\(mode) \(depth) shapeless mask \(masked)")
                    let space = BlendSpace(lab: false, hdr: depth == .f32, native: .none, ps8: depth == .u8)
                    // Difference beyond 8 bits takes Fill as opacity, and the layer's own alpha with it.
                    let want = PSBlend.fillJoinsBlend(mode, space)
                        ? PSBlend.compositeFill(mode, SIMD4(b, 1), SIMD4(t, masked ? reveal : 1), opacity: opacity, fill: fill * alpha, gamma: 1, space)
                        : PSBlend.composite(mode, SIMD4(b, 1), SIMD4(t, (masked ? reveal : 1) * alpha), opacity * fill, space)
                    // The stored alpha is rounded to the depth.
                    #expect(DT.close4(got, want, 1.0 / 255), "\(depth) \(mode) mask \(masked): \(got) vs \(want)")
                    // The same layer over the same opaque base, not clipped to it (Photoshop: Fixtures/ps-measure/M5-effects-more).
                    var free = d
                    free.layers[1].clipped = false
                    let over = DT.px(free, 3, 3, name: "\(mode) \(depth) unclipped mask \(masked)")
                    #expect(DT.close4(over, want, 1.0 / 255), "\(depth) \(mode) mask \(masked), unclipped: \(over) vs \(want)")
                }
            }
        }
    }

    /// A feathered mask is read feathered, at full size and at a level of detail.
    @Test func clippedTransparencyShapesOffReadsAFeatheredMask() throws {
        let b = SIMD4<Float>(0.2, 0.3, 0.4, 1), t = SIMD4<Float>(0.7, 0.2, 0.6, 0.6)
        func doc(_ base: SIMD4<Float>, _ top: SIMD4<Float>, _ edit: (inout Layer) -> Void) -> Document {
            var d = Document(name: "feather", size: PixelSize(width: 96, height: 64), mode: .rgb, depth: .u8)
            d.layers.append(DT.solidLayer("base", d.bounds, base, format: d.pixelFormat))
            var l = DT.solidLayer("top", d.bounds, top, format: d.pixelFormat)
            var m = Surface(format: PixelFormat(mode: .grayscale, sample: .u8, alpha: false))
            m.fill(DT.rect(0, 0, 48, 64), with: [1])
            l.mask = LayerMask(surface: m, feather: 8)
            edit(&l)
            d.layers.append(l)
            return d
        }
        // White over black shows the mask's own values.
        let mask = DT.render(doc(DT.black, DT.white) { _ in })
        #expect((0.3...0.7).contains(mask.get(48, 32).x), "\(mask.get(48, 32))")
        let d = doc(b, t) { $0.blend = .linearDodge; $0.fillOpacity = 0.7; $0.clipped = true; $0.advanced.transparencyShapes = false }
        let full = DT.render(d)
        for x in stride(from: Int32(30), to: 66, by: 3) {
            let want = PSBlend.compositeFill(.linearDodge, b, SIMD4(t.x, t.y, t.z, mask.get(x, 32).x), opacity: 1, fill: 0.7 * 0.6, gamma: 1,
                                             BlendSpace(lab: false, hdr: false, native: .none, ps8: true))
            #expect(DT.close4(full.get(x, 32), want, 1.5 / 255), "x \(x): \(full.get(x, 32)) vs \(want)")
        }
        for level in [1, 2] {
            let c = try DT.cpu.render(d, region: d.bounds, level: level)
            for x in [Int32(8), 48, 88] { #expect(DT.close4(c.get(x >> level, 32 >> level), full.get(x, 32), 12.0 / 255), "level \(level) x \(x)") }
            if let g = DT.gpu { #expect(DT.maxDiff(c, try g.render(d, region: d.bounds, level: level)).d <= 1.0 / 255, "level \(level)") }
        }
    }
}
