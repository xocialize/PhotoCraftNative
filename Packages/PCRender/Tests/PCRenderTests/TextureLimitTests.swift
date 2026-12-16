// Regions, effect maps and leaves wider or taller than the GPU's largest texture (AB-A-0364): Metal
// aborts the process on such a descriptor, so the compositor refuses them and the CPU composites.

import Foundation
import Metal
import PCDocument
import PCFoundation
@testable import PCRender
import Testing

@Suite struct TextureLimitTests {
    /// Past every GPU's limit (32,768 on M5): needs no limit set by the test.
    @Test func aRegionPastThisDevicesLimitIsCompositedOnTheCPU() throws {
        guard let gpu = DT.gpu else { return }
        for (w, h) in [(40_000, 8), (8, 40_000)] {
            var d = DT.docWhite(w, h)
            d.layers.append(DT.solidLayer("end", DT.rect(Int32(w) - 4, Int32(h) - 4, Int32(w), Int32(h)), DT.rgba(1, 0, 0)))
            let b = try gpu.render(d, region: d.bounds)
            #expect(b.rect == d.bounds)
            #expect(DT.close4(b.get(Int32(w) - 1, Int32(h) - 1), DT.rgba(1, 0, 0)))
            #expect(DT.close4(b.get(0, 0), DT.white))
        }
    }

    /// A compositor on a context that takes textures of `side` at most (M1 to M4: 16,384).
    static func limited(_ side: Int) throws -> DocumentCompositor? {
        guard let context = MetalContext(maxTextureSide: side) else { return nil }
        return DocumentCompositor(rasterizer: DT.rasterizer, backend: .metal, metal: try MetalCompositor(context: context, chunkSize: 512))
    }

    /// The GPU refuses `region` of `d`, the document compositor returns the CPU's pixels for it, and the
    /// same compositor still renders on the GPU afterwards.
    func expectCPU(_ d: Document, _ region: PixelRect? = nil, side: Int, sourceLocation: SourceLocation = #_sourceLocation) throws {
        guard let gpu = try Self.limited(side), let metal = gpu.metal else { return }
        let r = region ?? d.bounds
        let p = gpu.plan(d, region: r)
        #expect(metal.unsupportedReason(p.plan) == nil, "refused for its size only", sourceLocation: sourceLocation)
        #expect(sourceLocation: sourceLocation) { _ = try metal.render(p.plan, region: r, source: p.source) } throws: {
            if case MetalCompositorError.unsupported = $0 { true } else { false }
        }
        let b = try gpu.render(d, region: r), c = try DT.cpu.render(d, region: r)
        #expect(b.rect == r && b.px == c.px, sourceLocation: sourceLocation)
        let small = DT.fxDoc([.dropShadow(DT.shadow(4, 120, size: 5))])
        let q = gpu.plan(small, region: small.bounds)
        let after = try metal.renderBuffer(q.plan, region: small.bounds, source: q.source)
        #expect(DT.maxDiff(after, try DT.cpu.render(small, region: small.bounds)).d <= 1.0 / 255, sourceLocation: sourceLocation)
    }

    /// The request's document: 20,000 px wide on a GPU that takes 16,384.
    @Test func aRegionPastAnM1sLimitIsCompositedOnTheCPU() throws {
        for (w, h) in [(20_000, 8), (8, 20_000)] {
            var d = DT.docWhite(w, h)
            d.layers.append(DT.solidLayer("end", DT.rect(Int32(w) - 4, Int32(h) - 4, Int32(w), Int32(h)), DT.rgba(1, 0, 0)))
            d.layers.append(DT.adjustment(.invert))
            try expectCPU(d, side: 16_384)
            let gpu = try #require(try Self.limited(16_384))
            let thumb = try gpu.renderReduced(d, width: max(w / 100, 1), height: max(h / 100, 1))
            #expect(DT.close4(thumb.get(0, 0), DT.black))
            #expect(throws: MetalCompositorError.self) { try gpu.renderMetal(d, region: d.bounds) }
        }
    }

    /// The limit itself is within it, and a level of detail is measured in its own pixels.
    @Test func whatFitsStaysOnTheGPU() throws {
        guard let gpu = try Self.limited(2048), let metal = gpu.metal else { return }
        let d = DT.docWhite(4096, 8)
        for (region, level) in [(DT.rect(0, 0, 2048, 8), 0), (d.bounds, 1)] {
            let p = gpu.plan(d, region: region)
            #expect(try metal.render(p.plan, region: region, level: level, source: p.source).rect.width == 2048)
        }
    }

    // What the region's render needs beside it may be larger than the region.

    @Test func effectMapsPastTheLimitAreBuiltOnTheCPU() throws {
        // The canvas fits; a shadow's maps with their reach don't.
        var d = DT.docWhite(2040, 16)
        var l = DT.solidLayer("wide", DT.rect(0, 0, 2040, 8), DT.rgba(1, 0, 0))
        l.effects.items = [.dropShadow(DT.shadow(4, 90, size: 30))]
        d.layers.append(l)
        try expectCPU(d, side: 2048)
        // A gradient stroke is laid out over the whole layer, however small the render.
        let ramp = StyleGradient(stops: [ColorStop(0, .black), ColorStop(1, .white)])
        d = DT.docWhite(3000, 16)
        l = DT.solidLayer("wide", DT.rect(0, 4, 3000, 12), DT.rgba(1, 0, 0))
        l.effects.items = [.stroke(StrokeFx(common: FxCommon(.normal, 1), size: 2, position: .outside, paint: .gradient(ramp)))]
        d.layers.append(l)
        try expectCPU(d, DT.rect(0, 0, 64, 16), side: 2048)
    }

    @Test func featheredMasksPastTheLimitAreBuiltOnTheCPU() throws {
        var d = DT.docWhite(3000, 8)
        var l = DT.solidLayer("k", d.bounds, DT.black)
        var m = LayerMask.hideAll()
        m.surface.fill(DT.rect(0, 0, 3000, 4), with: [1])
        m.feather = 8
        l.mask = m
        d.layers.append(l)
        try expectCPU(d, DT.rect(0, 0, 2040, 8), side: 2048)
    }

    /// A Lab or CMYK layer is one image, whatever the region.
    @Test func wholeLayerImagesPastTheLimitAreCompositedOnTheCPU() throws {
        for mode in [ColorMode.lab, .cmyk] {
            let d = DT.docWhite(3000, 8, mode: mode)
            try expectCPU(d, DT.rect(0, 0, 64, 8), side: 2048)
        }
    }

    @Test func backdropBlursPastTheLimitAreCompositedOnTheCPU() throws {
        var d = DT.docWhite(3000, 8)
        d.layers.append(FilterFixtures.layer(.gaussianBlur(.init(radius: 10))))
        try expectCPU(d, DT.rect(100, 0, 2140, 8), side: 2048)
    }

    /// Met while a cell is encoded: the render is refused there, its encoder ended.
    @Test func patternsPastTheLimitAreCompositedOnTheCPU() throws {
        var tile = Surface(format: DT.rgba8)
        tile.fill(DT.rect(0, 0, 3000, 2), with: [1, 0, 0, 1])
        let pat = Pattern(name: "wide", surface: tile, width: 3000, height: 2)
        var d = DT.fxDoc([.patternOverlay(.init(common: FxCommon(.normal, 1), name: "wide", id: pat.id, scale: 1, angle: 0, link: true, phase: .zero))])
        d.patterns.append(pat)
        try expectCPU(d, side: 2048)
    }
}
