// Bounds on the work a crafted document can ask of the compositor.
// Ported from the tests photocraft added after this port's base (#8949 `6ca5bf359`,
// crates/compose/src/tests.rs and proxy.rs), MIT OR Apache-2.0, © ArtCraft Team and the
// PhotoCraft contributors.

import Foundation
import PCDocument
import PCFoundation
@testable import PCRender
import Testing

@Suite struct HostileRenderTests {

    /// photocraft `nested_blend_if_groups_do_not_double_the_work_at_every_level`: each Blend If
    /// group re-renders its children for its own colour; 40 levels would be 2^40.
    @Test(.timeLimit(.minutes(2))) func nestedBlendIfGroupsDoNotDoubleTheWorkAtEveryLevel() throws {
        // Forty groups deep recurses past a test thread's default stack.
        try Self.onLargeStack(Self.nestedBlendIfBody)
    }

    static func onLargeStack(_ body: @escaping @Sendable () throws -> Void) throws {
        nonisolated(unsafe) var failure: (any Error)?
        let done = DispatchSemaphore(value: 0)
        let t = Thread {
            do { try body() } catch { failure = error }
            done.signal()
        }
        t.stackSize = 64 << 20
        t.start()
        done.wait()
        if let failure { throw failure }
    }

    static func nestedBlendIfBody() throws {
        var inner = DT.solidLayer("dot", DT.rect(0, 0, 4, 4), SIMD4(1, 1, 1, 1))
        inner.blendIf.set(0, BlendRangePair(DT.range(SIMD2(10, 10), SIMD2(255, 255)), .full))
        var layers = [inner]
        for _ in 0 ..< 40 {
            var g = Layer.group("g", layers)
            g.blendIf.set(0, BlendRangePair(DT.range(SIMD2(10, 10), SIMD2(255, 255)), .full))
            layers = [g]
        }
        // A black backdrop: the asserted white can only come through the whole group chain.
        var d = Document.withBackground(name: "t", size: PixelSize(width: 4, height: 4), mode: .rgb, depth: .u8, fill: .black)
        d.layers.append(contentsOf: layers)
        let b = try DT.cpu.render(d, region: d.bounds)
        #expect(DT.close4(b.get(1, 1), SIMD4(1, 1, 1, 1)), "\(b.get(1, 1))")
    }

    /// A feathered mask with something in two far corners of a 200,000² canvas: only what the render sees is built, where
    /// all of it is 160 GB a plane. The part drawn equals the same mask's on a small canvas.
    @Test(.timeLimit(.minutes(2))) func aFeatheredMaskOnAHugeCanvasIsBuiltWhereItIsDrawn() throws {
        func doc(_ side: Int) -> Document {
            var d = Document(name: "big", size: PixelSize(width: side, height: side), mode: .rgb, depth: .u8)
            var l = DT.solidLayer("soft", DT.rect(0, 0, 64, 64), SIMD4(1, 0, 0, 1))
            var m = Surface(format: .gray8, defaultPixel: [0])
            m.fill(DT.rect(10, 10, 40, 40), with: [1])
            if side > 1000 { m.fill(DT.rect(Int32(side) - 9, Int32(side) - 9, Int32(side) - 1, Int32(side) - 1), with: [1]) }
            l.mask = LayerMask(surface: m, feather: 6)
            d.layers.append(l)
            return d
        }
        let r = DT.rect(0, 0, 64, 64)
        let big = try DT.cpu.render(doc(200_000), region: r), small = try DT.cpu.render(doc(500), region: r)
        #expect(big.get(25, 25).w > 0.9 && big.get(60, 60).w < 0.01)
        for y in r.y0..<r.y1 { for x in r.x0..<r.x1 { #expect(DT.close4(big.get(x, y), small.get(x, y)), "\(x), \(y)") } }
    }

    /// Renders side by side over a canvas past the dense limit draw what one within it does.
    @Test func partsOfALargeFeatheredMaskMeetWithoutASeam() throws {
        var d = Document(name: "parts", size: PixelSize(width: 400, height: 300), mode: .rgb, depth: .u8)
        var l = DT.solidLayer("soft", DT.rect(0, 0, 400, 300), SIMD4(1, 0.5, 0, 1))
        var m = Surface(format: .gray8, defaultPixel: [0])
        m.fill(DT.rect(60, 40, 330, 250), with: [1])
        l.mask = LayerMask(surface: m, feather: 9)
        d.layers.append(l)
        let whole = try DT.cpu.render(d, region: d.bounds)
        let c = DocumentCompositor(rasterizer: DT.rasterizer, backend: .cpu, metal: nil)
        c.cpu.maxDenseMask = 1000
        for r in [DT.rect(0, 0, 200, 300), DT.rect(200, 0, 400, 150), DT.rect(200, 150, 400, 300)] {
            let part = try c.render(d, region: r)
            for y in r.y0..<r.y1 { for x in r.x0..<r.x1 { #expect(DT.close4(part.get(x, y), whole.get(x, y)), "\(x), \(y)") } }
        }
    }

    /// photocraft `effect_maps_over_distant_pixels_are_not_built_over_the_canvas`: two pixels
    /// 190,000 apart, so the effect's source region spans 3.6·10¹⁰ px.
    @Test(.timeLimit(.minutes(2))) func effectMapsOverDistantPixelsAreNotBuiltOverTheCanvas() throws {
        var d = Document(name: "big", size: PixelSize(width: 200_000, height: 200_000), mode: .rgb, depth: .u8)
        var l = DT.solidLayer("fx", DT.rect(0, 0, 1, 1), SIMD4(1, 0, 0, 1))
        l.withRaster { $0.fill(DT.rect(190_000, 190_000, 190_001, 190_001), with: [1, 0, 0, 1]) }
        l.effects.items = [.dropShadow(DT.shadow(5, 90))]
        l.effects.enabled = true
        d.layers.append(l)
        // CPU, compared with Metal: the effects are left out, the layer's own pixel is still drawn.
        let b = DT.render(d, DT.rect(0, 0, 4, 4))
        #expect(b.px.count == 16)
        #expect(DT.close4(b.get(0, 0), SIMD4(1, 0, 0, 1)), "\(b.get(0, 0))")
        #expect(b.get(2, 2).w == 0, "no shadow is drawn: \(b.get(2, 2))")
    }

    /// A split shape's stroke is fitted over the stored tiles of its three surfaces, not over the
    /// rectangle around two sparse regions (photocraft #8949, `fit_stroke`).
    @Test(.timeLimit(.minutes(1))) func fittingAStrokeOnSparseSurfacesDoesNotReadTheirUnion() {
        let far = DT.rect(250_000, 250_000, 250_004, 250_004), near = DT.rect(0, 0, 4, 4)
        var fill = Surface(format: DT.rgba8), stroke = Surface(format: DT.rgba8), cache = Surface(format: DT.rgba8)
        for r in [near, far] {
            fill.fill(r, with: [1, 0, 0, 0.5])
            cache.fill(r, with: [0, 0, 1, 1])
        }
        var dense = stroke
        ShapeSplit.fitStroke(fill: fill, stroke: &stroke, cache: cache, canvas: DT.rect(0, 0, 300_000, 300_000))
        // The same fit over each region alone gives the same pixels.
        ShapeSplit.fitStroke(fill: fill, stroke: &dense, cache: cache, over: near)
        ShapeSplit.fitStroke(fill: fill, stroke: &dense, cache: cache, over: far)
        #expect(stroke.readRegion(far) == dense.readRegion(far) && stroke.readRegion(near) == dense.readRegion(near))
        #expect(stroke.readRGBA(far)[0].w > 0.9, "the stroke got the cache's coverage")
        #expect(stroke.tileCount == 2)
    }

    /// One render is one buffer of its region: a region past the limit is refused, not allocated.
    @Test func aRenderPastThePixelLimitIsRefused() {
        let d = Document(name: "big", size: PixelSize(width: 200_000, height: 200_000), mode: .rgb, depth: .u8)
        #expect(throws: RenderLimitError.self) { try DT.cpu.render(d, region: d.bounds) }
    }

    /// A document may nest 100 groups; planning it recursed past a default 512 KiB thread stack (a
    /// release build between 40 and 60 levels, a debug build by 20). This test runs on such a
    /// thread, not on a large one.
    @Test(arguments: [false, true]) func aHundredNestedGroupsRenderOnADefaultThreadStack(passThrough: Bool) throws {
        var layers = [DT.solidLayer("dot", DT.rect(0, 0, 4, 4), SIMD4(1, 0, 0, 1))]
        for _ in 0 ..< maxGroupDepthLimit {
            var g = Layer.group("g", layers)
            g.blend = passThrough ? .passThrough : .normal
            layers = [g]
        }
        var d = DT.docWhite(4, 4)
        d.layers.append(contentsOf: layers)
        #expect(d.maxGroupDepth == maxGroupDepthLimit)
        let b = DT.render(d)
        #expect(DT.close4(b.get(1, 1), SIMD4(1, 0, 0, 1)), "\(b.get(1, 1))")
    }

    /// The large-stack thread is joined before its work closure is let go. An earlier helper, built
    /// on `Thread`, tripped the runtime's non-escaping check once in a full suite run; this loop
    /// did not reproduce that with it, so it guards the helper's results, not that race.
    @Test func theLargeStackThreadNeverOutlivesItsCall() {
        var total = 0
        for i in 0 ..< 3000 { total += DeepStack.run(depth: DeepStack.inlineDepth + 1) { i & 1 } }
        #expect(total == 1500)
    }
}
