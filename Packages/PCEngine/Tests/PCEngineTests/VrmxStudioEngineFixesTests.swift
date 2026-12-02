// The four engine gaps VRMX Studio's tools hit (AB-A-0368 P2–P5), each closed by porting photocraft's own fix:
// P2 creating the box-filling triangle (#13350), P3 the retouching commands' `smoothing` (#11887), P4 `path.set`'s
// `historyName` for the Pen's steps (#12890), P5 the History Brush restoring transparency (#14701).
// After photocraft's `triangle_box_geometry_tests.rs`, `retouch_cmds/tests.rs`, `triangle_history_names_tests.rs` and
// `history_brush_transparency_tests.rs`, MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.

import Foundation
import PCDocument
@testable import PCEngine
import PCFoundation
import PCPaint
import Testing

@Suite struct TriangleCreateTests {
    static let big: [SIMD2<Double>] = [SIMD2(500, 300), SIMD2(600, 400), SIMD2(400, 400)]

    func session() throws -> Session {
        let s = Session()
        try s.execute("file.new", ["width": 800, "height": 600, "background": "white"])
        return s
    }

    func create(_ s: Session, _ p: JSONValue) throws -> Int {
        try #require(try s.execute("shape.create", p)["layer"]?.intValue)
    }

    func info(_ s: Session, _ id: Int) throws -> JSONValue { try s.execute("shape.info", ["layer": .int(id)]) }

    func anchors(_ v: JSONValue) -> [SIMD2<Double>] {
        (v["path"]?["subpaths"]?.arrayValue?.first?["knots"]?.arrayValue ?? []).compactMap { k in
            guard let a = k["anchor"]?.arrayValue, let x = a[0].doubleValue, let y = a[1].doubleValue else { return nil }
            return SIMD2(x, y)
        }
    }

    func close(_ a: [SIMD2<Double>], _ b: [SIMD2<Double>], _ tol: Double) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { abs($0.x - $1.x) <= tol && abs($0.y - $1.y) <= tol }
    }

    @Test func aTriangleFillsItsBox() throws {
        let s = try session()
        let id = try create(s, ["kind": "triangle", "rect": [400, 300, 200, 100], "fill": "#000000"])
        let v = try info(s, id)
        #expect(anchors(v) == Self.big)
        #expect(v["kind"]?.stringValue == "triangle")
        guard case .shape(let sh)? = s.active?.doc.layer(LayerId(UInt64(id)))?.content else { Issue.record("not a shape layer"); return }
        #expect(sh.live == .triangle(rect: SIMD4(400, 300, 200, 100), cornerRadius: 0))
        #expect(s.active?.doc.layer(LayerId(UInt64(id)))?.name.hasPrefix("Triangle") == true)
        let c = try #require(sh.cache)
        #expect(c.rgba(x: 598, y: 399).w > 0.9 && c.rgba(x: 402, y: 399).w > 0.9, "the base corners are filled")
        #expect(c.rgba(x: 410, y: 310).w < 0.01, "above the left edge is empty")
    }

    @Test func thePreviewAndTheLayerAgree() throws {
        let s = try session()
        let cases: [([Double], [SIMD2<Double>])] = [
            ([400, 300, 200, 100], Self.big),
            ([400, 300, 100, 100], [SIMD2(450, 300), SIMD2(500, 400), SIMD2(400, 400)]),
            ([300, 250, 200, 100], [SIMD2(400, 250), SIMD2(500, 350), SIMD2(300, 350)]),
        ]
        for (rect, want) in cases {
            let p: JSONValue = ["kind": "triangle", "rect": .array(rect.map { .number($0) })]
            let preview = try VectorCommands.shapePath(p)
            #expect(preview.subpaths[0].knots.map { SIMD2($0.anchor.x, $0.anchor.y) } == want)
            let id = try create(s, p)
            guard case .shape(let sh)? = s.active?.doc.layer(LayerId(UInt64(id)))?.content else { Issue.record("not a shape layer"); return }
            #expect(sh.path == preview)
        }
    }

    @Test func aNegativeRectGivesTheSameTriangleApexUp() throws {
        let s = try session()
        let id = try create(s, ["kind": "triangle", "rect": [600, 400, -200, -100]])
        #expect(anchors(try info(s, id)) == Self.big)
    }

    @Test func theRadiusIsSetAndKeptThroughABoxEdit() throws {
        let s = try session()
        let round: [SIMD2<Double>] = [SIMD2(485.858, 314.142), SIMD2(514.142, 314.142), SIMD2(565.858, 365.858),
                                      SIMD2(551.716, 400), SIMD2(448.284, 400), SIMD2(434.142, 365.858)]
        let id = try create(s, ["kind": "triangle", "rect": [400, 300, 200, 100], "cornerRadius": 20])
        #expect(close(anchors(try info(s, id)), round, 1e-3))
        try s.execute("shape.edit", ["layer": .int(id), "rect": [10, 10, 50, 80]])
        guard case .shape(let sh)? = s.active?.doc.layer(LayerId(UInt64(id)))?.content else { Issue.record("not a shape layer"); return }
        #expect(sh.live == .triangle(rect: SIMD4(10, 10, 50, 80), cornerRadius: 20))
        // A hostile radius never lands: clamped, or the previous one kept.
        for r: JSONValue in [-5, 1e300, "x"] {
            _ = try? s.execute("shape.edit", ["layer": .int(id), "cornerRadius": r])
            guard case .shape(let sh)? = s.active?.doc.layer(LayerId(UInt64(id)))?.content,
                  case .triangle(_, let c)? = sh.live else { Issue.record("not a triangle"); return }
            #expect(c.isFinite && c >= 0 && c <= 1e6, "\(c)")
        }
    }

    @Test func aThreeSidedPolygonIsUnchanged() throws {
        let s = try session()
        let id = try create(s, ["kind": "polygon", "rect": [400, 300, 200, 100], "sides": 3])
        let v = try info(s, id)
        #expect(close(anchors(v), [SIMD2(500, 300), SIMD2(586.603, 375), SIMD2(413.397, 375)], 1e-3))
        #expect(v["kind"]?.stringValue == "polygon")
    }
}

@Suite struct RetouchSmoothingParamTests {
    /// `smoothing` (the options bar's %) overrides the tool brush's amount and keeps its other options; without it the
    /// stroke takes the tool brush's. A ⇧-click line sends 0.
    @Test func strokeBrushTakesTheSmoothingParam() {
        var base = BrushSettings()
        base.smoothing.amount = 0.6
        base.smoothing.pulledString = true
        #expect(RetouchCommands.strokeBrush(base, [:]).smoothing == base.smoothing)
        let line = RetouchCommands.strokeBrush(base, ["smoothing": 0]).smoothing
        #expect(line.amount == 0 && line.pulledString)
        #expect(RetouchCommands.strokeBrush(base, ["smoothing": 25]).smoothing.amount == 0.25)
        #expect(RetouchCommands.strokeBrush(base, ["smoothing": 1e9]).smoothing.amount == 1)
        #expect(RetouchCommands.strokeBrush(base, ["smoothing": -5]).smoothing.amount == 0)
    }

    /// With the tool brush's pulled string on, a stroke sent with `smoothing: 0` reaches its last point.
    @Test func aStrokeWithNoSmoothingReachesItsEnd() throws {
        for cmd in ["paint.dodge", "paint.blur", "paint.historyBrush"] {
            let s = Session()
            try s.execute("file.new", ["width": 200, "height": 40, "depth": 8, "mode": "rgb"])
            s.tools.brush.smoothing.amount = 0.5
            s.tools.brush.smoothing.pulledString = true
            let r = try s.execute(cmd, ["points": [[10, 20], [190, 20]], "size": 6, "hardness": 100, "smoothing": 0])
            let x1 = try #require(r["damage"]?["x1"]?.intValue ?? r["damage"]?.arrayValue.map { Int($0[0].doubleValue! + $0[2].doubleValue!) },
                                  "\(cmd): \(r)")
            #expect(x1 >= 190, "\(cmd): the stroke stops at \(x1)")
        }
    }
}

@Suite struct PathSetHistoryNameTests {
    func session() throws -> Session {
        let s = Session()
        try s.execute("file.new", ["width": 100, "height": 100])
        return s
    }

    static let square: JSONValue = ["subpaths": [["closed": true, "knots": [["anchor": [10, 10]], ["anchor": [50, 10]], ["anchor": [50, 50]]]]]]

    @Test func aSavedPathEditTakesThePenStepName() throws {
        let s = try session()
        try s.execute("path.set", ["name": "Path 1", "path": Self.square])
        #expect(s.active?.history.entries.last == "Save Path")
        try s.execute("path.set", ["name": "Path 1", "path": Self.square, "historyName": "New Anchor Point"])
        #expect(s.active?.history.entries.last == "New Anchor Point")
        try s.execute("path.set", ["name": "Path 1", "path": Self.square, "historyName": "Drag Anchor Point"])
        #expect(s.active?.history.entries.last == "Drag Anchor Point")
        try s.execute("path.set", ["path": Self.square, "historyName": .null])
        #expect(s.active?.history.entries.last == "Work Path")
    }

    @Test func anUnknownNameIsRefusedBeforeAnyEdit() throws {
        let s = try session()
        let before = s.active?.history.entries.count
        for bad: JSONValue in ["Save Path", "Bogus", 7] {
            #expect(throws: EngineError.self) { try s.execute("path.set", ["name": "Path 1", "path": Self.square, "historyName": bad]) }
        }
        #expect(s.active?.history.entries.count == before)
        #expect(s.active?.doc.paths.isEmpty == true)
    }
}

@Suite struct HistoryBrushTransparencyTests {
    static let (w, h): (Int32, Int32) = (48, 16)
    static let red = SIMD4<Float>(0.8, 0.1, 0.1, 1)

    /// A layer over the Background with a red subject on its left half (History row 2), then moved to the right half
    /// (row 3, the current state).
    func moved(_ depth: Int) throws -> Session {
        let s = Session()
        try s.execute("file.new", ["width": .int(Int(Self.w)), "height": .int(Int(Self.h)), "depth": .int(depth), "mode": "rgb"])
        try s.execute("layer.new.layer")
        for left in [true, false] {
            try s.edit("setup") { doc, active in
                let b = doc.bounds
                _ = doc.withRaster(of: active!) { surf in
                    let fmt = surf.format
                    var data: [Float] = []
                    for _ in b.y0..<b.y1 { for x in b.x0..<b.x1 { data += fromRGBA(fmt, (x < Self.w / 2) == left ? Self.red : .zero) } }
                    surf.writeRegion(b, data)
                }
            }
        }
        return s
    }

    func stroke(_ extra: [String: JSONValue] = [:]) -> JSONValue {
        var p: [String: JSONValue] = ["points": [[0, 8], [48, 8]], "size": 40, "hardness": 100, "state": 2]
        p.merge(extra) { $1 }
        return .object(p)
    }

    func rgba(_ s: Session, _ x: Int32, _ y: Int32) -> SIMD4<Float> {
        guard let d = s.active, let id = d.activeLayer, let surf = d.doc.layer(id)?.surface else { return SIMD4(repeating: -1) }
        return surf.rgba(x: x, y: y)
    }

    func close(_ a: SIMD4<Float>, _ b: SIMD4<Float>, _ tol: Float) -> Bool { ((a - b).replacing(with: -(a - b), where: a .< b).max() <= tol) }

    @Test func itRestoresTheSourceStatesTransparency() throws {
        for depth in [8, 16, 32] {
            let s = try moved(depth)
            try s.execute("paint.historyBrush", stroke())
            let (left, right) = (rgba(s, 8, 8), rgba(s, 40, 8))
            #expect(close(left, Self.red, 0.01), "depth \(depth): the subject comes back on the left: \(left)")
            #expect(right.w < 0.01, "depth \(depth): the moved subject is cleared, no ghost: \(right)")
        }
    }

    @Test func itRestoresAtTheStrokeOpacity() throws {
        for depth in [8, 16, 32] {
            let s = try moved(depth)
            try s.execute("paint.historyBrush", stroke(["opacity": 50]))
            let (left, right) = (rgba(s, 8, 8), rgba(s, 40, 8))
            let opaque = { (p: SIMD4<Float>) in SIMD4(p.x, p.y, p.z, 1) }
            #expect(abs(left.w - 0.5) < 0.01 && close(opaque(left), Self.red, 0.01), "depth \(depth): half the subject back: \(left)")
            #expect(abs(right.w - 0.5) < 0.01 && close(opaque(right), Self.red, 0.01), "depth \(depth): half cleared: \(right)")
        }
    }

    @Test func otherModesAndLockedTransparencyKeepCompositing() throws {
        let s = try moved(8)
        try s.execute("paint.historyBrush", stroke(["mode": "multiply"]))
        #expect(close(rgba(s, 40, 8), Self.red, 0.01), "multiply of a transparent source changes nothing")
        let t = try moved(8)
        try t.edit("Lock") { doc, active in _ = doc.updateLayer(active!) { $0.locks.transparency = true } }
        try t.execute("paint.historyBrush", stroke())
        #expect(close(rgba(t, 40, 8), Self.red, 0.01), "locked transparency: nothing cleared")
        #expect(rgba(t, 8, 8).w < 0.01, "locked transparency: nothing restored")
    }
}
