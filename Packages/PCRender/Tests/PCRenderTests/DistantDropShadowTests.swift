// Port of photocraft-compose (crates/compose/src/tests.rs, the distant drop shadow tests) and photocraft-gpu (crates/gpu/tests/it/parity.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// Drop shadows cast further than an effect map reaches (photocraft #23928): the map lies where the
// shadow lands and is read from the layer, with nothing built between. Renders are checked on Metal too.

import Foundation
import simd
import Testing
import PCDocument
import PCFoundation
@testable import PCRender

@Suite struct DistantDropShadowTests {
    static let red = SIMD4<Float>(1, 0, 0, 1)

    /// A red rectangle on `d` casting `effects`.
    static func add(_ r: PixelRect, _ effects: [Effect], to d: inout Document, _ edit: (inout Layer) -> Void = { _ in }) {
        var l = DT.solidLayer("source", r, red, format: d.pixelFormat)
        l.effects.items = effects
        edit(&l)
        d.layers.append(l)
    }

    static func drop(_ distance: Float, _ angle: Float, spread: Float = 1, size: Float = 0, global: Bool = false, color: PCColor = .black) -> Effect {
        var s = DT.shadow(distance, angle, spread: spread, size: size, global: global)
        s.color = color
        return .dropShadow(s)
    }

    static func group(_ children: [Layer], _ effects: [Effect]) -> Layer {
        var g = Layer.group("group", children)
        g.effects.items = effects
        return g
    }

    static func expect(_ b: RGBABuffer, _ x: Int32, _ y: Int32, _ want: SIMD4<Float>, _ what: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(DT.close4(b.get(x, y), want), "\(what): \(b.get(x, y)) at \(x), \(y)", sourceLocation: sourceLocation)
    }

    @Test func aShadowLandsAtAnyDistance() {
        for distance in [Int32(300), 500, 600, 1000, 5000] {
            var d = DT.docWhite(max(1400, Int(distance) + 200), 200)
            Self.add(DT.rect(32, 50, 132, 150), [Self.drop(Float(distance), 180)], to: &d)
            // Only the pixels asked for: tiles holding the shadow alone, and the gap.
            let shadow = DT.render(d, DT.rect(distance + 20, 40, distance + 140, 160))
            Self.expect(shadow, 82 + distance, 100, DT.black, "\(distance) px shadow")
            Self.expect(shadow, 32 + distance, 50, DT.black, "\(distance) px shadow's corner")
            Self.expect(shadow, 31 + distance, 50, DT.white, "\(distance) px shadow's edge")
            Self.expect(shadow, 131 + distance, 149, DT.black, "\(distance) px shadow's far corner")
            Self.expect(shadow, 132 + distance, 149, DT.white, "\(distance) px shadow's far edge")
            Self.expect(DT.render(d, DT.rect(76 + distance / 2, 90, 92 + distance / 2, 110)), 82 + distance / 2, 100, DT.white, "\(distance) px gap")
        }
    }

    /// The layer lies 30,000 px off the canvas; its shadow follows the document's light onto it.
    @Test func aLayerFarOffTheCanvasCastsOntoIt() {
        var d = DT.docWhite(200, 200)
        d.globalLight.angle = 180
        Self.add(DT.rect(-29_968, 50, -29_868, 150), [Self.drop(30_000, 0, global: true)], to: &d)
        let out = DT.render(d)
        Self.expect(out, 82, 100, DT.black, "shadow")
        Self.expect(out, 20, 100, DT.white, "beside it")
    }

    /// The layer's other effects stay with the layer; none of their maps is needed where the shadow lands.
    @Test func otherEffectsStayWithTheLayer() {
        let others: [Effect] = [DT.stroke(4, .outside), .outerGlow(DT.glow(.softer, .edge, size: 10)), .innerGlow(DT.glow(.softer, .edge, size: 6)),
                                .innerShadow(DT.shadow(5, 180, size: 4)), .bevelEmboss(.init())]
        for source in [DT.rect(40, 40, 100, 100), DT.rect(-660, 40, -600, 100)] {
            var d = DT.docWhite(900, 140)
            Self.add(source, others + [Self.drop(720, 180, spread: 0, size: 12)], to: &d)
            let out = DT.render(d)
            Self.expect(out, source.x0 + 750, 70, DT.black, "shadow")
            Self.expect(out, source.x0 + 660, 70, DT.white, "gap")
            var alone = d
            alone.layers[1].effects.items.removeLast()
            let near = DT.render(alone)
            // Everything left of the shadow's blur is the layer without its shadow.
            for y in stride(from: Int32(0), to: 140, by: 7) {
                for x in stride(from: Int32(0), to: source.x0 + 700, by: 11) where x >= 0 {
                    #expect(out.get(x, y) == near.get(x, y), "\(x), \(y)")
                }
            }
        }
    }

    /// Two distant shadows of one layer in one render, each where its own offset puts it.
    @Test func twoDistantShadowsKeepTheirOwnOffsets() {
        var d = DT.docWhite(900, 200)
        Self.add(DT.rect(32, 50, 132, 150), [Self.drop(600, 180), Self.drop(715, 180, color: .rgb(0, 0, 1))], to: &d)
        let out = DT.render(d)
        Self.expect(out, 300, 100, DT.white, "gap")
        Self.expect(out, 682, 100, DT.black, "600 px")
        Self.expect(out, 740, 100, DT.white, "between them")
        Self.expect(out, 760, 100, SIMD4(0, 0, 1, 1), "715 px")
    }

    /// The spread's distances don't depend on how much of the shadow a render covers.
    @Test func spreadAgreesBetweenOverlappingWindows() {
        var d = DT.docWhite(1160, 2000)
        Self.add(DT.rect(32, 100, 33, 101), [Self.drop(1000, 180, size: 1000)], to: &d) { l in
            l.withRaster { $0.fill(DT.rect(32, 1900, 33, 1901), with: [1, 0, 0, 1]) }
        }
        let wide = DT.render(d, DT.rect(1032, 580, 1033, 702))
        Self.expect(wide, 1032, 580, DT.black, "inside the bounded spread")
        let separate = DT.render(d, DT.rect(1032, 700, 1033, 701)).get(1032, 700)
        #expect(DT.close4(separate, DT.white), "outside the bounded spread: \(separate)")
        #expect(DT.close4(wide.get(1032, 700), separate), "\(wide.get(1032, 700)) in the taller render")
    }

    /// A soft, contoured and noisy distant shadow is the same shadow in the whole render, in a tile and moved close by.
    @Test func aSoftShadowIsTheSameInEveryTile() {
        for (size, spread) in [(Float(24), Float(0)), (24, 0.4), (9, 1)] {
            var s = DT.shadow(1000, 180, spread: spread, size: size)
            s.contour = .custom(.init(name: "half round", points: [CurvePoint(input: 0, output: 0), CurvePoint(input: 0.25, output: 0.65),
                                                               CurvePoint(input: 1, output: 1)]))
            s.antiAlias = true
            s.noise = 0.1
            var d = DT.docWhite(1200, 180)
            Self.add(DT.rect(32, 50, 112, 130), [.dropShadow(s)], to: &d)
            let whole = DT.render(d)
            let tile = DT.rect(1024, 64, 1088, 128)
            let part = DT.render(d, tile)
            var worst: Float = 0
            for y in tile.y0 ..< tile.y1 { for x in tile.x0 ..< tile.x1 { worst = max(worst, simd_reduce_max(simd_abs(whole.get(x, y) - part.get(x, y)))) } }
            #expect(worst <= 0.5 / 255, "size \(size), spread \(spread): a tile is off by \(worst * 255) levels")
            Self.expect(whole, 600, 90, DT.white, "gap")
        }
        // Without noise (it is laid out over the document), it is the short shadow further away.
        func strip(_ distance: Float) -> RGBABuffer {
            var d = DT.docWhite(1200, 180)
            Self.add(DT.rect(32, 50, 112, 130), [Self.drop(distance, 180, spread: 0.3, size: 24)], to: &d)
            return DT.render(d, DT.rect(Int32(distance), 0, Int32(distance) + 150, 180))
        }
        let (near, far) = (strip(200), strip(1000))
        let worst = zip(near.px, far.px).map { simd_reduce_max(simd_abs($0 - $1)) }.max() ?? 1
        #expect(worst <= 0.5 / 255, "off by \(worst * 255) levels")
    }

    // MARK: Groups

    @Test func aGroupsShadowIncludesAChildsDistantShadow() {
        var d = DT.docWhite(800, 120)
        var l = DT.solidLayer("source", DT.rect(30, 20, 110, 100), Self.red)
        l.effects.items = [Self.drop(600, 180)]
        d.layers.append(Self.group([l], [Self.drop(20, 180)]))
        let out = DT.render(d)
        Self.expect(out, 720, 60, DT.black, "only the group casts this shadow")
        Self.expect(out, 500, 60, DT.white, "gap")
    }

    /// The child's shadow falls left of the canvas; the group's carries it back onto it.
    @Test func opposingChildAndGroupShadowsMeetOffTheCanvas() {
        var d = DT.docWhite(200, 100)
        var l = DT.solidLayer("source", DT.rect(82, 40, 102, 60), Self.red)
        l.effects.items = [Self.drop(600, 0)]
        d.layers.append(Self.group([l], [Self.drop(550, 180)]))
        let out = DT.render(d)
        Self.expect(out, 42, 50, DT.black, "the child's shadow, carried back")
        Self.expect(out, 92, 50, Self.red, "the child")
        Self.expect(out, 65, 50, DT.white, "gap")
        d.layers[1].withChildren { $0[0].effects.items = [] }
        Self.expect(DT.render(d), 42, 50, DT.white, "without the child's shadow")
    }

    /// A layer wider than the distance lies over its own shadow, which shows through a Fill of 0 unless it is knocked out.
    @Test func aDistantShadowUnderItsOwnLayerIsKnockedOut() {
        for knocksOut in [true, false] {
            var s = DT.shadow(600, 180, spread: 0, size: 0)
            s.knocksOut = knocksOut
            var d = DT.docWhite(1600, 60)
            Self.add(DT.rect(10, 10, 910, 50), [.dropShadow(s)], to: &d) { $0.fillOpacity = 0 }
            let out = DT.render(d)
            Self.expect(out, 300, 30, DT.white, "the layer, before the shadow")
            Self.expect(out, 800, 30, knocksOut ? DT.white : DT.black, "the shadow under the layer, knocked out: \(knocksOut)")
            Self.expect(out, 1400, 30, DT.black, "the shadow past the layer")
        }
    }

    /// The group's distant shadow reads effects its child has past the canvas: a shadow, and a stroke whose maps need the whole layer.
    @Test func aGroupsDistantShadowReadsItsChildsEffectsPastTheCanvas() {
        var d = DT.docWhite(100, 100)
        var l = DT.solidLayer("child", DT.rect(700, 30, 720, 50), Self.red)
        l.effects.items = [Self.drop(20, 180)]
        d.layers.append(Self.group([l], [Self.drop(700, 0)]))
        let out = DT.render(d)
        Self.expect(out, 10, 40, DT.black, "the child")
        Self.expect(out, 30, 40, DT.black, "the child's shadow at x = 730")
        Self.expect(out, 50, 40, DT.white, "past it")

        let ramp = StyleGradient(stops: [ColorStop(0, .rgb(1, 0, 0)), ColorStop(1, .rgb(0, 0, 1))])
        d.layers[1].withChildren {
            $0[0].effects.items = [.stroke(StrokeFx(common: FxCommon(.normal, 1), size: 6, position: .outside, paint: .gradient(ramp)))]
        }
        let stroked = DT.render(d)
        Self.expect(stroked, 23, 40, DT.black, "the child's gradient stroke")
        Self.expect(stroked, 30, 40, DT.white, "past the stroke")
    }

    /// So does what is planned over the canvas alone elsewhere: a stroked shape's two parts, and a vector mask.
    @Test func aGroupsDistantShadowReadsShapesAndMasksPastTheCanvas() {
        // 690 px up and to the left.
        let cast = [Self.drop(975.8, -45)]
        let vs = ShapeStroke(width: 4, paint: .solid(.rgb(0, 1, 0)), align: .inside)
        let shape = DocumentShapeTests.shape(700, 740, fill: .solid(.rgb(1, 0, 0)), stroke: vs, canvas: DT.rect(600, 600, 800, 800))
        var clip = DT.solidLayer("clip", DT.rect(690, 690, 720, 750), DT.rgba(0, 0, 1))
        clip.clipped = true
        var d = DT.docWhite(100, 100)
        d.layers.append(Self.group([shape, clip], cast))
        let out = DT.render(d)
        for at in [Int32(11), 30, 48] { Self.expect(out, at, at, DT.black, "the shape's shadow") }
        Self.expect(out, 9, 30, DT.white, "beside it")
        Self.expect(out, 51, 30, DT.white, "past it")

        var masked = DT.solidLayer("masked", DT.rect(700, 700, 740, 740), Self.red)
        masked.vectorMask = VectorMask(path: DT.polygon([(690, 690), (720, 690), (720, 750), (690, 750)]))
        for effects in [[], [DT.stroke(3, .outside)]] {
            masked.effects.items = effects
            d.layers[1] = Self.group([masked], cast)
            let half = DT.render(d)
            Self.expect(half, 15, 30, DT.black, "inside the vector mask")
            Self.expect(half, 35, 30, DT.white, "outside the vector mask")
        }
    }

    /// Groups in groups, each casting a distant shadow, in a small render of where they land.
    @Test func nestedDistantShadowsAddUp() {
        var d = DT.docWhite(2000, 100)
        var l = DT.solidLayer("source", DT.rect(20, 30, 60, 70), Self.red)
        l.effects.items = [Self.drop(520, 180)]
        d.layers.append(Self.group([Self.group([l], [Self.drop(600, 180)])], [Self.drop(700, 180)]))
        for x in [Int32(540), 620, 720, 1140, 1240, 1320, 1840] {
            Self.expect(DT.render(d, DT.rect(x + 10, 40, x + 26, 56)), x + 18, 50, DT.black, "shadow at \(x)")
        }
        for x in [Int32(300), 900, 1500, 1920] { Self.expect(DT.render(d, DT.rect(x, 40, x + 16, 56)), x + 8, 50, DT.white, "gap at \(x)") }
    }

    /// A clipped layer's distant shadow stays inside the base, as its short one does.
    @Test func aClippedLayersDistantShadowFallsOnTheBase() {
        var d = DT.docWhite(900, 100)
        d.layers.append(DT.solidLayer("base", DT.rect(0, 0, 700, 100), SIMD4(0, 1, 0, 1)))
        Self.add(DT.rect(20, 30, 120, 70), [Self.drop(620, 180)], to: &d) { $0.clipped = true }
        let out = DT.render(d)
        Self.expect(out, 660, 50, DT.black, "on the base")
        Self.expect(out, 720, 50, DT.white, "past the base")
        Self.expect(out, 400, 50, SIMD4(0, 1, 0, 1), "gap")
    }

    // MARK: Other ways to render

    /// Lab and CMYK composite in their own model.
    @Test func labAndCMYKDocumentsCastDistantShadows() {
        for mode in [ColorMode.lab, .cmyk, .grayscale] {
            var d = DT.docWhite(900, 100, mode: mode)
            Self.add(DT.rect(20, 30, 60, 70), [Self.drop(700, 180)], to: &d)
            let out = DT.render(d)
            #expect(out.get(740, 50).x < 0.2, "\(mode): \(out.get(740, 50))")
            Self.expect(out, 400, 50, DT.white, "\(mode) gap")
        }
    }

    /// At a level of detail the shadow lies where the full-size one does.
    @Test func aLevelOfDetailCastsTheSameShadow() throws {
        var d = DT.docWhite(2048, 256)
        var l = DT.solidLayer("source", DT.rect(33, 65, 161, 193), Self.red)
        l.effects.items = [DT.stroke(6, .outside), Self.drop(1203, 175, spread: 0.25, size: 40)]
        d.layers.append(l)
        d.layers.append(Self.group([DT.solidLayer("grouped", DT.rect(300, 20, 340, 60), Self.red)], [Self.drop(1001, 180)]))
        for level in 1 ... 4 {
            let full = try DT.cpu.renderReduced(d, width: 2048 >> level, height: 256 >> level)
            // The whole canvas, and one tile of it where only shadows land.
            for region in [d.bounds, DT.rect(1024, 0, 1536, 256)] {
                let cpu = try DT.cpu.render(d, region: region, level: level)
                // Where only the shadows lie: a level's thin stroke differs from the full-size one by itself.
                var worst: Float = 0
                for y in cpu.rect.y0 ..< cpu.rect.y1 { for x in max(cpu.rect.x0, 1024 >> Int32(level)) ..< cpu.rect.x1 { worst = max(worst, abs(cpu.get(x, y).y - full.get(x, y).y)) } }
                // Half a level pixel's shift of a hard edge, and the wider rounding of a small blur.
                #expect(worst <= 0.55, "level \(level) over \(region): \(worst)")
                let at = (Int32(1320) >> Int32(level), Int32(40) >> Int32(level))
                #expect(cpu.get(at.0, at.1).x < 0.05, "level \(level): the group's shadow, \(cpu.get(at.0, at.1))")
                if let gpu = DT.gpu {
                    let g = try gpu.render(d, region: region, level: level)
                    let m = DT.maxDiff(cpu, g)
                    #expect(m.d <= 1.0 / 255, "level \(level) over \(region): GPU vs CPU \(m.d * 255) levels at \(m.at)")
                }
            }
        }
    }

    /// Distances and angles no file should hold: nothing traps, and what can't be placed isn't drawn.
    @Test func hostileDistancesAndAnglesRender() {
        for (distance, angle, size) in [(Float(1e30), Float(0), Float(0)), (.infinity, 0, 0), (.nan, 0, 0), (-.infinity, 90, 4), (2_147_483_000, 37, 1e9),
                                        (3e9, 180, 0), (700, .nan, 0), (700, .infinity, 4), (700, 1e30, 4), (700, 180, .nan), (700, 180, -5), (1e6, 45, 0)] {
            var d = DT.docWhite(64, 32)
            Self.add(DT.rect(8, 8, 24, 24), [Self.drop(distance, angle, size: size)], to: &d)
            let out = DT.render(d)
            Self.expect(out, 16, 16, Self.red, "distance \(distance), angle \(angle), size \(size)")
        }
        // A distance backwards casts the other way.
        var d = DT.docWhite(900, 60)
        Self.add(DT.rect(840, 20, 860, 40), [Self.drop(-700, 180)], to: &d)
        Self.expect(DT.render(d), 150, 30, DT.black, "-700 px")
    }

    // MARK: Memory

    /// Every effect map a render of `region` builds, nested ones included: the layers' own and the distant shadows'.
    static func maps(_ d: Document, _ region: PixelRect) -> (own: [PixelRect], distant: [PixelRect]) {
        let built = DocumentPlanner.build(document: d, region: region, rasterizer: DT.rasterizer)
        var out = (own: [PixelRect](), distant: [PixelRect]())
        func walk(_ ops: [DrawOp]) {
            for case .effect(let spec, _) in ops {
                out.own.append(spec.region)
                out.distant += spec.distant.map(\.region)
                for id in [spec.shape] + spec.distant.map(\.shape) { if let p = built.source.alphaProgram(id) { walk(p.plan.ops) } }
            }
        }
        walk(built.plan.ops)
        return out
    }

    /// A shadow's map covers what is drawn of it and its blur, whatever the distance and the layer's size (photocraft
    /// `distant_shadow_maps_stay_bounded`).
    @Test func aDistantShadowsMapIsAsLargeAsWhatIsDrawn() throws {
        for distance in [Float(2000), 5000, 1_000_000] {
            var d = Document(name: "large", size: PixelSize(width: 12_000, height: 8000), mode: .rgb, depth: .u8)
            let x0 = Int32(clamping: Int64(6500) - Int64(distance))
            Self.add(PixelRect(x0: x0, y0: 0, x1: x0 + 6000, y1: 6000), [Self.drop(distance, 180, spread: 0, size: 40)], to: &d)
            let tile = DT.rect(8192, 2048, 9216, 3072)
            let (own, distant) = Self.maps(d, tile)
            // The tile and the blur's 40 + 2 px around it.
            let window = tile.outset(by: 42)
            #expect(distant == [window], "\(distance) px: \(distant)")
            #expect(own.count == 1 && own[0].width <= 6004, "\(distance) px: \(own)")
            // A tile it doesn't reach has none.
            let elsewhere = Self.maps(d, DT.rect(0, 7000, 512, 7512)).distant
            #expect(elsewhere.filter { !$0.isEmpty } == [])
        }
        // 32 px of a hard shadow: under 32 KB with its shape.
        var d = DT.docWhite(1200, 100)
        Self.add(DT.rect(0, 0, 100, 100), [Self.drop(1000, 180)], to: &d)
        let small = try #require(Self.maps(d, DT.rect(1030, 30, 1062, 62)).distant.first)
        #expect(small.area * 4 * 2 < 32 * 1024, "\(small)")
    }

    /// The maps of a group's children, off the canvas, are of what the group's distant shadow shows too.
    @Test func mapsInsideACastingGroupStayBounded() {
        var d = Document(name: "group", size: PixelSize(width: 4000, height: 4000), mode: .rgb, depth: .u8)
        var child = DT.solidLayer("child", DT.rect(-9000, 0, -5000, 4000), Self.red)
        child.effects.items = [DT.stroke(10, .outside), Self.drop(700, 180, spread: 0, size: 20)]
        d.layers.append(Self.group([child], [Self.drop(9000, 180, spread: 0, size: 30)]))
        let tile = DT.rect(1024, 1024, 1536, 1536)
        let (own, distant) = Self.maps(d, tile)
        #expect(distant.count >= 2)
        // The group's shape is read over the tile and its blur, with room for a level's pixels (twice 256).
        for r in distant + own.dropFirst() { #expect(r.width <= 512 + 2 * (32 + 512 + 24), "\(r)") }
    }

    /// What Metal keeps for a tile under a distant shadow.
    @Test func metalMapsStayBounded() throws {
        guard DT.gpu != nil else { return }
        var d = Document(name: "large", size: PixelSize(width: 12_000, height: 4000), mode: .rgb, depth: .u8)
        Self.add(DT.rect(0, 0, 6000, 4000), [Self.drop(5000, 180, spread: 0, size: 40)], to: &d)
        let metal = try MetalCompositor()
        let tile = DT.rect(8192, 1024, 9216, 2048)
        let built = DocumentPlanner.build(document: d, region: tile, rasterizer: DT.rasterizer)
        _ = try metal.render(built.plan, region: tile, source: built.source)
        let bytes = metal.fxCache.values.map { $0.maps.region.area * 4 }
        #expect(!bytes.isEmpty && bytes.allSatisfy { $0 <= 1108 * 1108 * 4 }, "\(bytes)")
        // The layer lies elsewhere: its shape is never built for the tile.
        for case .effect(let spec, _) in built.plan.ops {
            let shape = built.source.derived[spec.shape]
            #expect(shape != nil && shape?.value == nil)
        }
    }

    // MARK: Bounds

    /// Where a layer's effects draw: with the document's light, no more than its shadow; without, any side.
    @Test func boundsFollowTheShadow() throws {
        var l = DT.solidLayer("source", DT.rect(20, 20, 120, 120), Self.red)
        l.effects.items = [Self.drop(30_000, 0, global: true)]
        let light = GlobalLight(angle: 180, altitude: 30)
        let canvas = DT.rect(0, 0, 200, 200)
        #expect(LayerGeometry.outputBounds(l, DT.rect(20, 20, 120, 120), light: light) == DT.rect(18, 18, 30_122, 122))
        #expect(LayerGeometry.compositeBoundsUncropped(l, canvas: canvas, light: light) == DT.rect(18, 18, 30_122, 122))
        #expect(LayerGeometry.outputBounds(l, DT.rect(20, 20, 120, 120)) == DT.rect(-29_982, -29_982, 30_122, 30_122))
        #expect(LayerGeometry.boundsMargin(l) == 30_002 && LayerGeometry.margin(l) == 514)
        #expect(LayerGeometry.outputBounds(l, .empty, light: light).isEmpty)
        // A group's shadow of its child's.
        let g = Self.group([l], [Self.drop(30_000, 180)])
        #expect(LayerGeometry.compositeBoundsUncropped(g, canvas: canvas, light: light) == DT.rect(16, 16, 60_124, 124))
        // On the canvas, a layer far off it counts for its shadow alone.
        var far = DT.solidLayer("far", DT.rect(-29_980, 20, -29_880, 120), Self.red)
        far.effects.items = [Self.drop(30_000, 180)]
        let b = try #require(LayerGeometry.compositeBounds(far, canvas: canvas, light: light))
        #expect(canvas.intersect(b) == b && b.contains(x: 60, y: 60), "\(b)")
        let (onCanvas, between) = (LayerGeometry.emptyIn(far, canvas, light: light), LayerGeometry.emptyIn(far, DT.rect(-2000, 0, -1000, 200), light: light))
        #expect(!onCanvas && between)
        // Without a distant shadow everything is as `margin` says.
        far.effects.items = [Self.drop(500, 180, size: 4)]
        #expect(LayerGeometry.outputBounds(far, canvas, light: light) == canvas.outset(by: LayerGeometry.margin(far)))
        #expect(LayerGeometry.boundsMargin(far) == LayerGeometry.margin(far))
    }
}
