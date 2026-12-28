// Photoshop's Cylinder warp (#4112): the warp commands, and a PSD's cylinder read, drawn again from its contents and written
// back. Port of photocraft-engine-core (crates/engine-core/src/cmd/warp_cmds/tests.rs) and photocraft-io
// (crates/io/tests/it/cylinder_warp.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors. Added:
// `anOlderDocumentKeepsAPSDsCylinder`.

import Foundation
import PCAlgo
import PCDocument
@testable import PCEngine
@testable import PCFormat
import PCFoundation
@testable import PCIO
import PCIOCore
import PCPSD
import Testing

@Suite struct CylinderWarpTests {
    /// The seven values of a cylinder over the session's painted box (x 10..<60, y 10..<40).
    static let values: JSONValue = [10, 40, 60, 10, 0.3, 0.3, 0.5]
    static let numbers: [Double] = [10, 40, 60, 10, 0.3, 0.3, 0.5]
    static let box: JSONValue = [10, 10, 60, 40]

    let kit = WarpTests()

    // MARK: Commands

    /// `style: "cylinder"` takes its seven values; anything that isn't a horizontal cylinder is refused, never a silent no-op,
    /// and the layer is left alone.
    @Test func theStyleNeedsItsValues() throws {
        let s = try kit.session(8)
        let before = kit.activeSurface(s)
        let v = Self.values, b = Self.box
        for p in [
            ["style": "cylinder"],
            ["style": "cylinder", "values": [10, 40, 60, 10, 0.3, 0.3]],
            ["style": "cylinder", "values": [60, 40, 10, 10, 0.3, 0.3, 0.5]],
            ["style": "cylinder", "values": [10, 40, 60, 10, 0.3, 0.3, "x"]],
            ["style": "cylinder", "values": "seven"],
            ["style": "cylinder", "values": v, "vertical": true],
            ["style": "cylinder", "values": v, "hDistort": 10],
            ["warp": ["style": "cylinder", "bounds": b]],
            ["warp": ["style": "cylinder", "values": v, "bounds": b, "vertical": true]],
            ["warp": ["style": "cylinder", "values": v, "bounds": b, "hDistort": 10]],
            ["warp": ["style": "cylinder", "values": v, "bounds": b, "vDistort": -5]],
        ] as [JSONValue] {
            do {
                try s.execute("edit.transform.warp", p)
                Issue.record("accepted \(p)")
            } catch { #expect("\(error)".contains("cylinder"), "\(p): \(error)") }
        }
        #expect(kit.activeSurface(s) == before)
        // On type it is refused like a custom mesh: Warp Text has no cylinder.
        try s.execute("type.create", ["x": 10, "y": 50, "text": "Hi"])
        #expect(throws: EngineError.self) { try s.execute("edit.transform.warp", ["style": "cylinder", "values": v]) }
    }

    @Test func itWarpsPixelsAtEveryDepth() throws {
        for depth in [8, 16, 32] {
            let s = try kit.session(depth)
            let r = try s.execute("edit.transform.warp", ["style": "cylinder", "values": Self.values])
            #expect(r["changed"] == true, "\(depth)")
            let after = kit.activeSurface(s), b = after.contentBounds
            // Between the silhouettes, the edges bowed down by the ellipses.
            #expect(b.x0 >= 9 && b.x1 <= 61 && b.y0 >= 9 && b.y1 > 40, "\(depth): \(b)")
            // The same cylinder as a full warp object (its mesh rebuilt from the values) agrees.
            let t = try kit.session(depth)
            var bare = try #require(Warp.cylinder(Self.numbers, bounds: SIMD4(10, 10, 60, 40)))
            bare.mesh = nil
            try t.execute("edit.transform.warp", ["warp": .encoded(bare)])
            #expect(kit.activeSurface(t) == after, "\(depth)")
        }
    }

    /// On a smart object the cylinder is stored in source space: still a cylinder (so it goes to PSD as one) when the placement
    /// only scales and moves, its mesh when it rotates.
    @Test func aSmartObjectsCylinderIsStoredInSourceSpace() throws {
        func placed(_ transform: JSONValue?, _ v: JSONValue, _ rect: JSONValue) throws -> (warp: Warp, source: PCAffine) {
            let s = try kit.session(8)
            try s.execute("layer.smartObjects.convertToSmartObject")
            if let transform { try s.execute("edit.transform", transform) }
            try s.execute("layer.smartObjects.warp", ["style": "cylinder", "values": v, "rect": rect])
            let sm = try #require(kit.smart(s))
            return (try #require(sm.warp), try #require(sm.transform.inverse))
        }
        let (w, inv) = try placed(nil, Self.values, Self.box)
        #expect(w.style == .cylinder)
        let a = inv.apply(SIMD2<Double>(10, 10)), b = inv.apply(SIMD2<Double>(60, 40))
        for (got, want) in zip(w.values, [a.x, b.y, b.x, a.y, 0.3, 0.3, 0.5]) { #expect(abs(got - want) < 1e-9, "\(w.values)") }
        // Twice as wide: the silhouettes double, the ellipses' depth (in half axes) halves.
        let (wide, back) = try placed(["matrix": [2, 0, 0, 1, -35, 0]], [-15, 40, 85, 10, 0.3, 0.3, 0.5], [-15, 10, 85, 40])
        #expect(wide.style == .cylinder)
        #expect(abs(wide.values[4] - 0.6) < 1e-9 && abs(wide.values[5] - 0.6) < 1e-9, "\(wide.values)")
        // The silhouettes land on the source's own edges (its contents span the scaled box).
        #expect(abs(wide.values[0] - back.apply(SIMD2<Double>(-15, 10)).x) < 1e-9 && abs(wide.values[2] - back.apply(SIMD2<Double>(85, 10)).x) < 1e-9, "\(wide.values)")
        // Rotated: a custom mesh.
        let (turned, _) = try placed(["matrix": [0.8660254037844387, 0.5, -0.5, 0.8660254037844387, 17.2, -14.2]], Self.values, Self.box)
        #expect(turned.style == .custom && turned.values.isEmpty)
    }

    // MARK: PSD

    /// Silhouettes at x 10 and 90, edges at y 20 and 80, ellipses 0.3 deep, wrapped as little as Photoshop allows (a sixth of the
    /// contents on the back on each side).
    static let label: [Double] = [10, 80, 90, 20, 0.3, 0.3, 0]
    static let source = PixelRect(x0: 0, y0: 0, x1: 100, y1: 100)

    /// A 100 × 100 source: a red band at the left and a blue band at the right (both on the back of the cylinder), green in
    /// between.
    static func contents() -> Surface {
        var s = Surface(format: .rgba8)
        s.fill(source, with: [0, 1, 0, 1])
        s.fill(PixelRect(x0: 0, y0: 0, x1: 5, y1: 100), with: [1, 0, 0, 1])
        s.fill(PixelRect(x0: 95, y0: 0, x1: 100, y1: 100), with: [0, 0, 1, 1])
        return s
    }

    /// The smart object drawn from its contents.
    static func render(_ sm: SmartObject) throws -> Surface {
        try #require(EngineIO.placeSource(contents(), source, sm.transform, sm.perspective, sm.warp))
    }

    static func document(_ transform: PCAffine, perspective: [Double]? = nil) throws -> (doc: Document, warp: Warp) {
        var art = Document(name: "label", size: PixelSize(width: 100, height: 100), mode: .rgb, depth: .u8)
        art.layers.append(Layer(name: "art", content: .raster(contents())))
        let warp = try #require(Warp.cylinder(label, bounds: SIMD4(0, 0, 100, 100)))
        var sm = SmartObject(source: .embedded(fileName: "label.pcraft", bytes: try PcraftFormat.save(art)), transform: transform, cache: nil)
        sm.warp = warp
        sm.perspective = perspective
        sm.cache = try render(sm)
        var d = Document(name: "jar", size: PixelSize(width: 160, height: 160), mode: .rgb, depth: .u8)
        d.layers.append(Layer(name: "label", content: .smart(sm)))
        return (d, warp)
    }

    static func smart(_ d: Document) throws -> SmartObject {
        guard case .smart(let sm) = try #require(d.layers.last).content else { throw EngineError.other("not a smart object") }
        return sm
    }

    /// `d` through a PSD: the written placed-layer block and the document read back.
    static func roundTrip(_ d: Document) throws -> (block: [UInt8], doc: Document) {
        let options = EngineIO.options(Session().services)
        let out = try DocumentIO.export(d, as: "jar.psd", options: options)
        #expect(!out.warnings.contains { $0.contains("warp") || $0.contains("written as pixels") }, "\(out.warnings)")
        let block = try #require(try PSDFile(bytes: out.bytes).layers.last?.block("SoLd"))
        return ([UInt8](block.data), try DocumentIO.importFile(name: "jar.psd", bytes: out.bytes, options: options).document)
    }

    /// Opaque pixels of `s` that are mostly `channel` (0 red, 1 green, 2 blue).
    static func count(_ s: Surface, _ channel: Int) -> Int {
        let px = s.readRegion(s.contentBounds)
        return stride(from: 0, to: px.count, by: 4).count { i in px[i + 3] > 0.5 && (0..<3).allSatisfy { ($0 == channel) == (px[i + $0] > 0.5) } }
    }

    /// A cylinder used to be read as no warp: drawing the contents again laid them flat, the bands that wrap round the back
    /// included. Now the PSD keeps the cylinder, the back is hidden and the front is centred between the silhouettes.
    @Test func itSurvivesAPSDAndWrapsTheContentsAgain() throws {
        let move = PCAffine.translate(30, 20)
        let (doc, warp) = try Self.document(move)
        let (block, back) = try Self.roundTrip(doc)
        let sm = try Self.smart(back)
        #expect(sm.warp == warp)
        #expect(zip(sm.transform.m, move.m).allSatisfy { abs($0 - $1) < 1e-9 }, "\(sm.transform)")
        let out = try Self.render(sm)
        #expect(Self.count(out, 0) == 0 && Self.count(out, 2) == 0, "the bands on the back are hidden")
        #expect(Self.count(out, 1) > 3000, "the front is drawn")
        // Between the silhouettes (x 10 and 90, moved by 30) and no further.
        let b = out.contentBounds
        #expect(b.x0 >= 39 && b.x1 <= 121, "\(b)")
        let mid = out.pixel(x: 80, y: 60)
        #expect(mid[1] > 0.9 && mid[3] > 0.9, "the middle of the contents is at the front: \(mid)")
        #expect(try Self.roundTrip(back).block == block, "unchanged, the block is written as it was read")
    }

    /// Mockups usually place the label in perspective: that placement and the cylinder both come back.
    @Test func inPerspectiveItSurvivesAPSD() throws {
        let cb = try #require(Warp.cylinder(Self.label, bounds: SIMD4(0, 0, 100, 100))?.mesh).controlBounds
        let quad = [SIMD2<Double>(20, 20), SIMD2(140, 30), SIMD2(135, 150), SIMD2(25, 140)]
        let h = try #require(Homography.rectToQuad([cb.x, cb.y, cb.z, cb.w], quad)).m
        let (doc, warp) = try Self.document(.identity, perspective: h)
        let sm = try Self.smart(try Self.roundTrip(doc).doc)
        #expect(sm.warp == warp)
        let p = try #require(sm.perspective, "still projective")
        for (a, b) in zip(p.map { $0 / p[8] }, h.map { $0 / h[8] }) { #expect(abs(a - b) < 1e-9 * (1 + abs(b)), "\(p) vs \(h)") }
        let out = try Self.render(sm)
        #expect(Self.count(out, 0) == 0 && Self.count(out, 2) == 0 && Self.count(out, 1) > 3000)
    }

    /// A `.pcraft` saved from a PSD before cylinders were read holds the PSD's own block and no warp. Saved as a PSD again it
    /// keeps that block, cylinder and all, while the placement is untouched.
    @Test func anOlderDocumentKeepsAPSDsCylinder() throws {
        let (block, back) = try Self.roundTrip(try Self.document(PCAffine.translate(30, 20)).doc)
        var old = back
        var sm = try Self.smart(back)
        sm.warp = nil
        sm.transform = Blocks.parseSmart("SoLd", block, cylinders: false).transform
        old.layers[old.layers.count - 1].content = .smart(sm)
        let again = try Self.roundTrip(old)
        #expect(again.block == block)
        #expect(try Self.smart(again.doc).warp?.style == .cylinder)
    }
}
