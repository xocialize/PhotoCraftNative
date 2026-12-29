// Port of photocraft-compose (crates/compose/tests/it/clipped_pass_through_group.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// A pass-through group clipped to a layer or group: its adjustment layers act on the clipping base
// beneath it, inside the base's shape (photocraft #12612). Every render is checked on Metal too.

import Foundation
import Testing
import PCDocument
import PCFoundation
@testable import PCRender

@Suite struct ClippedPassThroughGroupTests {
    static let grey = SIMD4<Float>(0.4, 0.4, 0.4, 1), red = SIMD4<Float>(0.8, 0.2, 0.2, 1)
    static let inverted = SIMD4<Float>(0.2, 0.8, 0.8, 1)

    /// A grey background, a red base over the left half (a pixel layer, or a group holding one) and,
    /// clipped to it, a group holding an Invert adjustment layer.
    static func fixture(baseIsGroup: Bool, depth: SampleType = .u8, mode: ColorMode = .rgb, _ clip: (inout Layer) -> Void = { _ in }) -> Document {
        var d = Document(name: "clipped group", size: PixelSize(width: 4, height: 2), mode: mode, depth: depth)
        let r = DT.solidLayer("red", DT.rect(0, 0, 2, 2), red, format: d.pixelFormat)
        var g = Layer.group("B", [DT.adjustment(.invert)])
        g.clipped = true
        clip(&g)
        d.layers = [DT.solidLayer("background", d.bounds, grey, format: d.pixelFormat), baseIsGroup ? Layer.group("A", [r]) : r, g]
        return d
    }

    static func close(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> Bool { DT.close4(a, b, 1.5 / 255) }

    /// Inside the base the colour is inverted; outside it the background is left alone.
    @Test func adjustmentsInAClippedPassThroughGroupReachTheBase() {
        for depth in [SampleType.u8, .u16, .f32] {
            for baseIsGroup in [true, false] {
                let out = DT.render(Self.fixture(baseIsGroup: baseIsGroup, depth: depth))
                #expect(Self.close(out.get(0, 0), Self.inverted), "\(depth) group base \(baseIsGroup): \(out.get(0, 0)) is the inverted red")
                #expect(Self.close(out.get(3, 0), Self.grey), "\(depth) group base \(baseIsGroup): \(out.get(3, 0)) keeps the background")
            }
        }
    }

    /// A pass-through group inside the clipped one passes its adjustment on too.
    @Test func aNestedPassThroughGroupReachesTheBase() {
        let d = Self.fixture(baseIsGroup: false) { g in g.withChildren { $0 = [Layer.group("C", [DT.adjustment(.invert)])] } }
        #expect(Self.close(DT.px(d, 0, 0), Self.inverted), "\(DT.px(d, 0, 0))")
        let hidden = Self.fixture(baseIsGroup: false) { g in g.withChildren { $0[0].visible = false } }
        #expect(Self.close(DT.px(hidden, 0, 0), Self.red), "\(DT.px(hidden, 0, 0))")
    }

    /// The group's opacity and its mask mix the adjusted base with the unadjusted one.
    @Test func theGroupsOpacityAndMaskMixItsAdjustment() {
        let half = DT.px(Self.fixture(baseIsGroup: true) { $0.opacity = 0.5 }, 0, 0)
        #expect(Self.close(half, SIMD4(0.5, 0.5, 0.5, 1)), "\(half)")
        let masked = DT.render(Self.fixture(baseIsGroup: true) {
            var m = Surface(format: PixelFormat(mode: .grayscale, sample: .u8, alpha: false))
            m.fill(DT.rect(0, 0, 1, 2), with: [0.25])
            $0.mask = LayerMask(surface: m)
        })
        #expect(Self.close(masked.get(0, 0), SIMD4(0.65, 0.35, 0.35, 1)), "\(masked.get(0, 0))")
        #expect(Self.close(masked.get(1, 0), Self.red), "\(masked.get(1, 0)) is masked out")
    }

    /// A half-transparent base keeps its alpha; its colour is adjusted.
    @Test func aSoftBaseKeepsItsAlpha() {
        var d = Self.fixture(baseIsGroup: false, depth: .f32)
        d.layers = [DT.solidLayer("red", DT.rect(0, 0, 2, 2), SIMD4(0.8, 0.2, 0.2, 0.5), format: d.pixelFormat), d.layers[2]]
        let p = DT.px(d, 0, 0)
        #expect(DT.close4(p, SIMD4(0.2, 0.8, 0.8, 0.5), 1e-3), "\(p)")
    }

    /// An isolated (Normal) group renders on its own: its adjustment has nothing beneath it. So do the
    /// cases that isolate an unclipped pass-through group.
    @Test func anIsolatedClippedGroupKeepsItsAdjustmentToItself() {
        let isolating: [(String, (inout Layer) -> Void)] = [("Normal", { $0.blend = .normal }), ("Fill", { $0.fillOpacity = 0.9 }),
                                                            ("Blend If", { $0.blendIf.set(0, BlendRangePair(DT.range(SIMD2(1, 1), SIMD2(255, 255)), .full)) }),
                                                            ("a filter layer inside", { g in g.withChildren { $0.append(FilterFixtures.layer(.gaussianBlur(.init(radius: 1)))) } })]
        for (name, edit) in isolating {
            let p = DT.px(Self.fixture(baseIsGroup: true, edit), 0, 0)
            #expect(Self.close(p, Self.red), "\(name): \(p) stays red")
        }
    }

    /// A group of pixel layers without an adjustment is blended as one layer, as before.
    @Test func aClippedGroupOfPixelsStaysIsolated() {
        func doc(_ blend: BlendMode) -> Document {
            Self.fixture(baseIsGroup: false) { g in
                g.blend = blend; g.opacity = 0.6
                g.withChildren { c in
                    var l = DT.solidLayer("blue", DT.rect(0, 0, 1, 2), SIMD4(0.1, 0.2, 0.9, 0.7))
                    l.blend = .screen
                    c = [l]
                }
            }
        }
        #expect(DT.render(doc(.passThrough)) == DT.render(doc(.normal)))
    }

    /// A deep knockout inside the group leaves its pixels transparent there: the base shows through, not a
    /// black hole painted with the knocked-out pixel's colour.
    @Test func aKnockoutInAClippedPassThroughGroupShowsTheBase() {
        let d = Self.fixture(baseIsGroup: false) { g in
            g.withChildren { c in
                var hole = DT.solidLayer("hole", DT.rect(0, 0, 1, 2), SIMD4(0, 0, 1, 1))
                hole.advanced.knockout = .deep
                hole.fillOpacity = 0
                c.append(hole)
            }
        }
        let out = DT.render(d)
        #expect(Self.close(out.get(0, 0), Self.red), "\(out.get(0, 0)) shows the red base")
        #expect(Self.close(out.get(1, 0), Self.inverted), "\(out.get(1, 0)) is still adjusted")
    }

    /// A small result survives full coverage over a huge 32-bit base: `p + (o − p)·k` loses it to float rounding.
    @Test func aSmallResultOverAHugeBaseIsKept() throws {
        let r = DT.rect(0, 0, 2, 2), format = PixelFormat(mode: .rgb, sample: .f32, alpha: true)
        let base = LeafID(layer: 1, role: .content), result = LeafID(layer: 2, role: .content)
        let src = LeafTable(leaves: [base: .surface(TS.surface(r, format: format) { _, _ in SIMD4(1e8, 1e8, 1e8, 1) }),
                                     result: .surface(TS.surface(r, format: format) { _, _ in SIMD4(0.5, 0.5, 0.5, 1) })])
        let plan = RenderPlan(context: RenderContext(canvas: r, depth: .f32), ops: [
            .drawTiles(DrawTiles(leaf: base)), .pushGroup(.clippedPassThrough), .drop, .drawTiles(DrawTiles(leaf: result)),
            .popGroup(.clippedPassThrough(opacity: 1, mask: nil)),
        ])
        let (cpu, gpu) = try TS.both(plan, r, src)
        #expect(cpu.get(0, 0) == SIMD4(0.5, 0.5, 0.5, 1), "\(cpu.get(0, 0))")
        if let gpu { #expect(gpu.get(0, 0) == SIMD4(0.5, 0.5, 0.5, 1), "\(gpu.get(0, 0))") }
    }

    /// Lab and CMYK documents composite in their own model.
    @Test func labAndCMYKDocumentsAdjustTheBase() {
        for mode in [ColorMode.lab, .cmyk] {
            var direct = Self.fixture(baseIsGroup: false, mode: mode)
            var inv = DT.adjustment(.invert)
            inv.clipped = true
            direct.layers[2] = inv
            let (got, want) = (DT.px(Self.fixture(baseIsGroup: false, mode: mode), 0, 0), DT.px(direct, 0, 0))
            #expect(Self.close(got, want), "\(mode): \(got) vs an Invert clipped on its own \(want)")
        }
    }

    /// The group reads the same at a level of detail, with a feathered mask.
    @Test func aLevelOfDetailMatches() throws {
        var d = Document(name: "level", size: PixelSize(width: 64, height: 64), mode: .rgb, depth: .u8)
        var g = Layer.group("B", [DT.adjustment(.invert)])
        g.clipped = true; g.opacity = 0.8
        var m = Surface(format: PixelFormat(mode: .grayscale, sample: .u8, alpha: false))
        m.fill(DT.rect(0, 0, 32, 64), with: [1])
        g.mask = LayerMask(surface: m, feather: 6)
        d.layers = [DT.solidLayer("background", d.bounds, Self.grey), DT.solidLayer("red", DT.rect(0, 0, 64, 32), Self.red), g]
        let full = DT.render(d)
        #expect(Self.close(full.get(4, 8), SIMD4(0.32, 0.68, 0.68, 1)), "\(full.get(4, 8))")
        for level in [1, 2] {
            let c = try DT.cpu.render(d, region: d.bounds, level: level)
            for x in [Int32(4), 32, 60] { #expect(DT.close4(c.get(x >> level, 8 >> level), full.get(x, 8), 14.0 / 255), "level \(level) x \(x)") }
            if let gpu = DT.gpu { #expect(DT.maxDiff(c, try gpu.render(d, region: d.bounds, level: level)).d <= 1.0 / 255, "level \(level)") }
        }
    }
}
