// Port of photocraft-engine-core (crates/engine-core/src/damage.rs and pixels.rs, the distant drop shadow tests), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// Steps on layers whose drop shadow lands far away (photocraft #23928): what is repainted reaches the
// shadow, and merging or rasterizing keeps it.

import Foundation
import PCDocument
@testable import PCEngine
import PCFoundation
import PCRender
import Testing

@Suite struct DistantShadowTests {
    static func rect(_ x0: Int32, _ y0: Int32, _ x1: Int32, _ y1: Int32) -> PixelRect { PixelRect(x0: x0, y0: y0, x1: x1, y1: y1) }

    static func shadow(_ distance: Float, _ angle: Float = 180, size: Float = 0, global: Bool = false) -> Effect {
        .dropShadow(Shadow(common: FxCommon(.normal, 1), angle: angle, useGlobalLight: global, distance: distance, size: size))
    }

    static func session(_ w: Int, _ h: Int) throws -> Session {
        let s = Session()
        try s.execute("file.new", ["width": .int(w), "height": .int(h), "depth": 8])
        return s
    }

    /// A new pixel layer holding a red rectangle and `effects`.
    static func layer(_ s: Session, _ r: PixelRect, _ effects: [Effect] = []) throws -> LayerId {
        let id = LayerId(try #require(try s.execute("layer.new.layer")["layer"]?.uint64Value))
        try s.edit("paint") { doc, _ in
            doc.withRaster(of: id) { $0.fill(r, with: [1, 0, 0, 1]) }
            doc.updateLayer(id) { $0.effects.items = effects }
        }
        return id
    }

    static func group(_ s: Session, _ ids: [LayerId], _ effects: [Effect]) throws -> LayerId {
        try s.execute("layer.select", ["layer": .id(ids[0])])
        for id in ids.dropFirst() { try s.execute("layer.select", ["layer": .id(id), "mode": "toggle"]) }
        let g = LayerId(try #require(try s.execute("layer.groupLayers")["layer"]?.uint64Value))
        try s.edit("fx") { doc, _ in doc.updateLayer(g) { $0.effects.items = effects } }
        return g
    }

    static func doc(_ s: Session) throws -> Document { try #require(s.active).doc }
    static func render(_ s: Session, _ d: Document) throws -> RGBABuffer { try s.services.renderer.render(d, region: d.bounds) }

    static func changed(_ a: RGBABuffer, _ b: RGBABuffer) -> PixelRect {
        var out = PixelRect.empty
        let w = Int32(a.rect.width)
        for (i, (p, q)) in zip(a.px, b.px).enumerated() where (0 ..< 4).contains(where: { abs(p[$0] - q[$0]) >= 1.0 / 1024 }) {
            let (x, y) = (a.rect.x0 + Int32(i) % w, a.rect.y0 + Int32(i) / w)
            out = out.union(PixelRect(x0: x, y0: y, x1: x + 1, y1: y + 1))
        }
        return out
    }

    /// Runs `step` and checks that its damage, and its undo's and redo's, holds every pixel it changed, among them (x, y).
    @discardableResult
    static func covered(_ s: Session, _ what: String, at x: Int32, _ y: Int32, _ step: () throws -> Void) throws -> PixelRect {
        let before = try render(s, try doc(s))
        try step()
        let moved = changed(before, try render(s, try doc(s)))
        #expect(moved.contains(x: x, y: y), "\(what): (\(x), \(y)) didn't change, \(moved) did")
        var damages: [PixelRect] = []
        for part in ["", "undo ", "redo "] {
            if part == "undo " { s.undo() } else if part == "redo " { s.redo() }
            let last = s.active?.lastDamage
            let d = try #require(last, "\(part)\(what): unbounded damage")
            #expect(d.intersect(moved) == moved, "\(part)\(what): \(moved) changed, \(d) is repainted")
            damages.append(d)
        }
        return damages[0]
    }

    // MARK: Damage

    @Test func aStepOnALayerDamagesWhereItsShadowLands() throws {
        let s = try Self.session(1400, 220)
        let id = try Self.layer(s, Self.rect(32, 50, 132, 150), [Self.shadow(1000)])
        try Self.covered(s, "erase", at: 1085, 100) {
            try s.edit("erase") { doc, _ in doc.withRaster(of: id) { $0.fill(Self.rect(80, 90, 90, 110), with: [0, 0, 0, 0]) } }
        }
        let d = try Self.covered(s, "distance", at: 785, 100) {
            try s.edit("fx") { doc, _ in doc.updateLayer(id) { $0.effects.items = [Self.shadow(700)] } }
        }
        #expect(d.contains(x: 1105, y: 100) && d.contains(x: 785, y: 100), "\(d)")
        // A brush reports its own dab.
        try s.execute("layer.select", ["layer": .id(id)])
        let dab = try Self.covered(s, "brush", at: 885, 30) {
            try s.execute("paint.stroke", ["points": [[180, 30], [190, 30]], "size": 8, "hardness": 1])
        }
        // The dab and its shadow, not everything as far away on every side.
        #expect(dab.y1 < 120, "\(dab)")
    }

    /// The document's light turns the shadow; the damage follows it.
    @Test func damageFollowsTheDocumentsLight() throws {
        let s = try Self.session(200, 1000)
        try s.edit("light") { doc, _ in doc.globalLight.angle = 90 }
        let id = try Self.layer(s, Self.rect(40, 40, 100, 100), [Self.shadow(800, 0, global: true)])
        try s.execute("layer.select", ["layer": .id(id)])
        let dab = try Self.covered(s, "brush", at: 150, 860) {
            try s.execute("paint.stroke", ["points": [[150, 60], [155, 60]], "size": 8, "hardness": 1])
        }
        #expect(dab.x0 > 120, "\(dab)")
    }

    @Test func aStepInsideAGroupDamagesWhereTheGroupsShadowLands() throws {
        let s = try Self.session(2000, 160)
        let a = try Self.layer(s, Self.rect(20, 20, 60, 60))
        let b = try Self.layer(s, Self.rect(100, 40, 140, 80), [Self.shadow(600)])
        let g = try Self.group(s, [a, b], [Self.shadow(900)])
        try Self.covered(s, "paint", at: 950, 100) {
            try s.edit("paint") { doc, _ in doc.withRaster(of: a) { $0.fill(Self.rect(40, 90, 60, 110), with: [1, 0, 0, 1]) } }
        }
        try s.execute("layer.select", ["layer": .id(b)])
        // The child's shadow (600 px), carried on by the group's (900 px).
        try Self.covered(s, "brush", at: 1675, 120) {
            try s.execute("paint.stroke", ["points": [[170, 120], [180, 120]], "size": 8, "hardness": 1])
        }
        try Self.covered(s, "opacity", at: 1620, 60) { try s.execute("layer.setProps", ["layer": .id(b), "opacity": 0.3]) }
        try Self.covered(s, "hide the group", at: 1620, 60) { try s.execute("layer.setProps", ["layer": .id(g), "visible": false]) }
        s.undo()
        try Self.covered(s, "delete", at: 1620, 60) { try s.execute("layer.delete", ["layer": .id(b)]) }
    }

    /// A layer far off the canvas whose shadow, or whose group's, falls on it.
    @Test func anOffCanvasLayerDamagesItsShadowOnTheCanvas() throws {
        let s = try Self.session(200, 160)
        let a = try Self.layer(s, Self.rect(-3000, 20, -2960, 60), [Self.shadow(3050)])
        try Self.covered(s, "opacity", at: 70, 40) { try s.execute("layer.setProps", ["layer": .id(a), "opacity": 0.3]) }
        let b = try Self.layer(s, Self.rect(-3000, 80, -2960, 120))
        let g = try Self.group(s, [b], [Self.shadow(3050)])
        try Self.covered(s, "paint", at: 105, 100) {
            try s.edit("paint") { doc, _ in doc.withRaster(of: b) { $0.fill(Self.rect(-2950, 90, -2940, 110), with: [1, 0, 0, 1]) } }
        }
        try Self.covered(s, "hide", at: 70, 100) { try s.execute("layer.setProps", ["layer": .id(g), "visible": false]) }
    }

    // MARK: Merging and rasterizing

    /// Merging keeps a shadow that lands past the canvas: moved into view, it is where the unmerged one would be.
    @Test func mergingKeepsADistantShadow() throws {
        for inAGroup in [false, true] {
            let s = try Self.session(140, 140)
            try s.edit("light") { doc, _ in doc.globalLight.angle = 180 }
            var a = try Self.layer(s, Self.rect(20, 20, 120, 120), [Self.shadow(3000, 90, global: true)])
            if inAGroup { a = try Self.group(s, [a], [Self.shadow(3000, 90, global: true)]) }
            let b = try Self.layer(s, Self.rect(0, 0, 10, 10))
            try s.execute("layer.select", ["layer": .id(a)])
            try s.execute("layer.select", ["layer": .id(b), "mode": "toggle"])
            let m = LayerId(try #require(try s.execute("layer.mergeLayers")["layer"]?.uint64Value))
            let px = try #require(try Self.doc(s).layer(m)?.rasterSurface)
            #expect(px.contentBounds == Self.rect(0, 0, inAGroup ? 6120 : 3120, 120), "\(px.contentBounds)")
            for x in inAGroup ? [Int32(3020), 6020] : [3020] {
                #expect(px.pixel(x: x, y: 20) == [0, 0, 0, 1] && px.pixel(x: x + 99, y: 119) == [0, 0, 0, 1], "shadow at \(x)")
                #expect(px.pixel(x: x - 1, y: 20)[3] == 0 && px.pixel(x: x + 100, y: 119)[3] == 0, "past the shadow at \(x)")
            }
        }
    }

    @Test func rasterizingTheLayerStyleKeepsADistantShadow() throws {
        let s = try Self.session(900, 160)
        let stroke = Effect.stroke(StrokeFx(common: FxCommon(.normal, 1), size: 2, position: .outside, paint: .color(.rgb(0, 0, 1))))
        let id = try Self.layer(s, Self.rect(20, 20, 60, 60), [Self.shadow(700, 170, size: 12), Self.shadow(5000), stroke])
        let before = try Self.render(s, try Self.doc(s))
        try s.execute("layer.rasterize.layerStyle", ["layer": .id(id)])
        let after = try Self.render(s, try Self.doc(s))
        let worst = zip(before.px, after.px).map { p, q in (0 ..< 4).map { abs(p[$0] - q[$0]) }.max() ?? 0 }.max() ?? 1
        #expect(worst <= 2.5 / 255, "the picture changed by \(worst)")
        let px = try #require(try Self.doc(s).layer(id)?.rasterSurface)
        #expect(px.pixel(x: 5040, y: 40) == [0, 0, 0, 1], "the shadow past the canvas")
        #expect(px.contentBounds.x1 == 5060, "\(px.contentBounds)")
    }

    /// A shadow further away than one layer can hold is refused before anything is rendered.
    @Test func aShadowTooFarToHoldIsRefused() throws {
        let s = try Self.session(100, 100)
        let a = try Self.layer(s, Self.rect(20, 20, 60, 60), [Self.shadow(2e9, 135)])
        let b = try Self.layer(s, Self.rect(0, 0, 10, 10))
        #expect(throws: EngineError.self) { try s.execute("layer.rasterize.layerStyle", ["layer": .id(a)]) }
        try s.execute("layer.select", ["layer": .id(a)])
        try s.execute("layer.select", ["layer": .id(b), "mode": "toggle"])
        #expect(throws: EngineError.self) { try s.execute("layer.mergeLayers") }
        let kept = try #require(try Self.doc(s).layer(a))
        #expect(kept.effects.items.count == 1 && kept.rasterSurface?.contentBounds == Self.rect(20, 20, 60, 60))
    }
}
