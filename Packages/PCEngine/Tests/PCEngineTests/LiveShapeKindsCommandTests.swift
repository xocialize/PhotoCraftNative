// The live shapes photocraft added after the port's base (triangle #13350, polygon corner radius #13308, arrow line
// #6408) keep their kind and parameters through the commands that already edit a live shape (AB-T-0684). Creating them
// and setting their own parameters (`cornerRadius`, the arrow fields) is not ported.
// After photocraft-engine's `transform_shape` and `live_from_params` (crates/engine-core/src/cmd/vector_cmds), MIT OR
// Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.

import Foundation
@testable import PCEngine
import PCDocument
import PCFoundation
import PCPlatform
import Testing

@Suite struct LiveShapeKindsCommandTests {
    static func shape(_ live: LiveShape) -> ShapeLayer { ShapeLayer(path: live.path, fill: .solid(.black), live: live) }

    static func close(_ a: VectorPath, _ b: VectorPath) -> Bool {
        let p = a.subpaths.flatMap(\.knots), q = b.subpaths.flatMap(\.knots)
        return p.count == q.count && zip(p, q).allSatisfy { k, m in
            zip([k.anchor, k.inCtrl, k.outCtrl], [m.anchor, m.inCtrl, m.outCtrl]).allSatisfy { abs($0.x - $1.x) < 1e-6 && abs($0.y - $1.y) < 1e-6 }
        }
    }

    @Test func aScaledTriangleAndRoundedPolygonStayLiveWithTheirRadiusScaled() {
        var tri = Self.shape(.triangle(rect: SIMD4(400, 300, 200, 100), cornerRadius: 20))
        VectorCommands.transformShape(&tri, PCAffine(a: 2, b: 0, c: 0, d: 3, e: 10, f: -5))
        #expect(tri.live == .triangle(rect: SIMD4(810, 895, 400, 300), cornerRadius: 40))
        var poly = Self.shape(.polygon(rect: SIMD4(0, 0, 100, 100), sides: 6, starRatio: 1, cornerRadius: 8))
        VectorCommands.transformShape(&poly, PCAffine(a: 0.5, b: 0, c: 0, d: 0.5, e: 0, f: 0))
        #expect(poly.live == .polygon(rect: SIMD4(0, 0, 50, 50), sides: 6, starRatio: 1, cornerRadius: 4))
        // An even scale keeps the path the live shape regenerates.
        #expect(Self.close(poly.path, poly.live!.path))
    }

    @Test func anArrowStaysLiveOnlyWhereRegeneratingItGivesTheTransformedPath() throws {
        let slanted = LiveShape.arrowLine(from: SIMD2(10, 10), to: SIMD2(200, 110), weight: 4, start: true, end: true, width: 30, length: 40, concavity: 25)
        var even = Self.shape(slanted)
        VectorCommands.transformShape(&even, PCAffine(a: 2, b: 0, c: 0, d: 2, e: 5, f: 5))
        #expect(even.live == .arrowLine(from: SIMD2(25, 25), to: SIMD2(405, 225), weight: 8, start: true, end: true, width: 60, length: 80, concavity: 25))
        #expect(Self.close(even.path, try #require(even.live).path))
        // Stretched off its axis the heads would skew: the path keeps the exact transform and the shape stops being live.
        var skewed = Self.shape(slanted)
        VectorCommands.transformShape(&skewed, PCAffine(a: 2, b: 0, c: 0, d: 1, e: 0, f: 0))
        #expect(skewed.live == nil)
        #expect(Self.close(skewed.path, slanted.path.transform(PCAffine(a: 2, b: 0, c: 0, d: 1, e: 0, f: 0))))
        // Along an axis a stretch only lengthens the shaft and the head.
        let flat = LiveShape.arrowLine(from: SIMD2(10, 10), to: SIMD2(200, 10), weight: 4, start: false, end: true, width: 30, length: 40, concavity: 0)
        var stretched = Self.shape(flat)
        VectorCommands.transformShape(&stretched, PCAffine(a: 2, b: 0, c: 0, d: 1, e: 0, f: 0))
        #expect(stretched.live == .arrowLine(from: SIMD2(20, 10), to: SIMD2(400, 10), weight: 4, start: false, end: true, width: 30, length: 80, concavity: 0))
        #expect(Self.close(stretched.path, try #require(stretched.live).path))
    }

    @Test func editingAnOpenedTriangleOrArrowKeepsItsKindAndParameters() throws {
        let s = Session()
        try s.execute("file.new", ["width": 800, "height": 600, "background": "white"])
        func add(_ live: LiveShape) throws -> LayerId {
            try s.edit("Add") { doc, _ in doc.insertAbove(nil, Layer(name: "Shape", content: .shape(Self.shape(live)))) }
        }
        func live(_ id: LayerId) throws -> ShapeLayer {
            let doc = try #require(s.active?.doc)
            guard case .shape(let sh)? = doc.layer(id)?.content else { throw EngineError.other("not a shape") }
            return sh
        }
        let tri = try add(.triangle(rect: SIMD4(400, 300, 200, 100), cornerRadius: 20))
        #expect(try s.execute("shape.info", ["layer": .int(Int(tri.rawValue))])["kind"]?.stringValue == "triangle")
        try s.execute("shape.edit", ["layer": .int(Int(tri.rawValue)), "rect": [100, 100, 300, 200]])
        let edited = try live(tri)
        #expect(edited.live == .triangle(rect: SIMD4(100, 100, 300, 200), cornerRadius: 20))
        #expect(edited.path == edited.live?.path)

        let arrow = try add(.arrowLine(from: SIMD2(10, 10), to: SIMD2(200, 10), weight: 4, start: false, end: true, width: 31, length: 31, concavity: 25))
        try s.execute("shape.edit", ["layer": .int(Int(arrow.rawValue)), "to": [300, 10], "weight": 6])
        let longer = try live(arrow)
        #expect(longer.live == .arrowLine(from: SIMD2(10, 10), to: SIMD2(300, 10), weight: 6, start: false, end: true, width: 31, length: 31, concavity: 25))
        #expect(longer.path == longer.live?.path && longer.path.subpaths.count == 2)

        // Creating a triangle is not ported: the kind is refused where there is no triangle to edit.
        #expect(throws: EngineError.self) { try s.execute("shape.create", ["kind": "triangle", "rect": [0, 0, 10, 10]]) }
        #expect(throws: EngineError.self) { try s.execute("shape.edit", ["layer": .int(Int(arrow.rawValue)), "kind": "triangle", "rect": [0, 0, 10, 10]]) }

        let poly = try add(.polygon(rect: SIMD4(0, 0, 200, 200), sides: 5, starRatio: 1, cornerRadius: 6))
        try s.execute("shape.edit", ["layer": .int(Int(poly.rawValue)), "sides": 6])
        #expect(try live(poly).live == .polygon(rect: SIMD4(0, 0, 200, 200), sides: 6, starRatio: 1, cornerRadius: 6))
        #expect(try live(poly).path.subpaths[0].knots.count == 12)
    }
}

/// The host half of the round trip through photocraft (see PCFormatTests' `PhotocraftCarryOracle` and
/// Tools/PcraftOracle): photocraft's file opened by a session, one unrelated edit, saved as an archive. Does nothing
/// unless `PCRAFT_ORACLE_DIR` names a folder holding `upstream.pcraft`.
@Suite struct PhotocraftCarryHostOracle {
    @Test func openEditSave() throws {
        guard let dir = ProcessInfo.processInfo.environment["PCRAFT_ORACLE_DIR"].map({ URL(fileURLWithPath: $0) }) else { return }
        let source = dir.appendingPathComponent("upstream.pcraft")
        guard FileManager.default.fileExists(atPath: source.path) else { return }
        let s = Session()
        try s.execute("file.open", ["path": .string(source.path)])
        let doc = try #require(s.active?.doc)
        let fill = try #require(doc.walk().first { $0.layer.name == "Fill" }?.layer.id)
        try s.execute("layer.setProps", ["layer": .int(Int(fill.rawValue)), "opacity": 0.5])
        try s.execute("file.saveAs", ["path": .string(dir.appendingPathComponent("resaved-host.pcraft").path)])
    }
}
