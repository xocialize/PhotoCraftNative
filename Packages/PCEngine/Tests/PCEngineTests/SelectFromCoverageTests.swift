// `select.fromCoverage` and `Session.select(coverage:)` (AB-T-0686): a native addition, no photocraft tests to port.

import Foundation
import PCDocument
@testable import PCEngine
import PCFoundation
import PCPaint
import PCPlatform
import Testing

@Suite struct SelectFromCoverageTests {
    func session(_ w: Int = 64, _ h: Int = 48) throws -> Session {
        let s = Session()
        try s.execute("file.new", ["width": .int(w), "height": .int(h)])
        return s
    }

    /// Coverage with every 8-bit value in it: a ramp across `r`, 0 at its left edge.
    func ramp(_ r: PixelRect) -> Surface {
        var c = Surface(format: .gray8)
        var px = [Float]()
        for _ in 0 ..< r.height { for x in 0 ..< r.width { px.append(Float(x % 256) / 255) } }
        c.writeRegion(r, px)
        return c
    }

    func selection(_ s: Session, _ r: PixelRect) -> [Float] { SelectionMath.mask(from: s.active?.doc.selection, r) }

    /// The host call selects exactly the coverage handed over, soft values included, as one named step that undoes.
    @Test func theCoverageBecomesTheSelectionExactly() throws {
        let s = try session(300, 20)
        let r = PixelRect(x: 20, y: 4, width: 256, height: 8)
        let c = ramp(r)
        let steps = s.active?.history.pastCount
        #expect(try s.select(coverage: c, label: "Object Selection"))
        let canvas = try #require(s.active?.doc.bounds)
        #expect(selection(s, canvas) == c.coverage(canvas))
        #expect(s.active?.history.pastCount == steps.map { $0 + 1 } && s.active?.history.undoLabel == "Object Selection")
        try s.execute("edit.undo")
        #expect(s.active?.doc.selection == nil)
    }

    /// Each mode combines as the engine's own selection commands do.
    @Test(arguments: SelectionMath.Mode.allCases) func modesCombineAsTheEnginesDo(mode: SelectionMath.Mode) throws {
        let s = try session()
        try s.execute("select.rect", ["x": 0, "y": 0, "width": 30, "height": 30])
        var c = Surface(format: .gray8)
        c.fill(PixelRect(x: 20, y: 20, width: 30, height: 20), with: [1])
        let selected = try s.select(coverage: c, mode: mode)
        let t = try session()
        try t.execute("select.rect", ["x": 0, "y": 0, "width": 30, "height": 30])
        try t.execute("select.rect", ["x": 20, "y": 20, "width": 30, "height": 20, "mode": .string(mode.rawValue)])
        let canvas = try #require(s.active?.doc.bounds)
        #expect(selection(s, canvas) == selection(t, canvas))
        #expect(selected == (t.active?.doc.selection != nil))
    }

    /// Coverage past the canvas is kept to it; none at all deselects, and says so.
    @Test func coverageIsKeptToTheCanvasAndNoneDeselects() throws {
        let s = try session()
        var c = Surface(format: .gray8)
        c.fill(PixelRect(x0: -10, y0: -10, x1: 10, y1: 10), with: [1])
        #expect(try s.select(coverage: c))
        #expect(s.active?.doc.selection?.contentBounds == PixelRect(x0: 0, y0: 0, x1: 10, y1: 10))
        #expect(try !s.select(coverage: Surface(format: .gray8)))
        #expect(s.active?.doc.selection == nil)
        var outside = Surface(format: .gray8)
        outside.fill(PixelRect(x: 500, y: 500, width: 4, height: 4), with: [1])
        #expect(try !s.select(coverage: outside, mode: .intersect))
    }

    /// It is journaled with the coverage in its params, and the journaled command run again selects the same.
    @Test func itIsJournaledAndReplays() throws {
        let s = try session()
        let c = ramp(PixelRect(x: 5, y: 5, width: 40, height: 10))
        try s.select(coverage: c, label: "Shape")
        let entry = try #require(s.journal.last)
        #expect(entry.id == "select.fromCoverage" && entry.params["data"]?.stringValue != nil && entry.params["origin"] == [6, 5])
        let t = try session()
        try t.execute(entry.id, entry.params)
        let canvas = try #require(s.active?.doc.bounds)
        #expect(selection(t, canvas) == selection(s, canvas))
        #expect(t.active?.history.undoLabel == "Shape")
    }

    /// A script's own image: an RGB image selects by its gray, an alpha channel multiplies it, `origin` places it.
    @Test func aScriptsImageSelectsByGrayTimesAlpha() throws {
        let s = try session()
        var image = Surface(format: .rgba8)
        image.fill(PixelRect(x: 0, y: 0, width: 4, height: 4), with: [1, 1, 1, 1])
        image.fill(PixelRect(x: 4, y: 0, width: 4, height: 4), with: [1, 1, 1, 0.5])
        image.fill(PixelRect(x: 0, y: 4, width: 8, height: 4), with: [0, 0, 0, 1])
        let png = try ImageCodecs.encode(image, rect: PixelRect(x: 0, y: 0, width: 8, height: 8), as: .png)
        let r = try s.execute("select.fromCoverage", ["data": .string(Base64.encode([UInt8](png))), "origin": [10, 20]])
        #expect(r["selected"] == true)
        let sel = try #require(s.active?.doc.selection)
        #expect(sel.contentBounds == PixelRect(x: 10, y: 20, width: 8, height: 4))
        #expect(sel.coverage(PixelRect(x: 10, y: 20, width: 1, height: 1)) == [1])
        #expect(abs(sel.coverage(PixelRect(x: 15, y: 21, width: 1, height: 1))[0] - 128.0 / 255) < 0.005)
    }

    /// Bad params are refused before anything changes.
    @Test func badParamsAreRefused() throws {
        let s = try session()
        try s.execute("select.rect", ["x": 0, "y": 0, "width": 10, "height": 10])
        let before = s.active?.doc.selection
        let steps = s.active?.history.pastCount
        #expect(throws: EngineError.self) { try s.execute("select.fromCoverage") }
        #expect(throws: EngineError.self) { try s.execute("select.fromCoverage", ["mode": "replace"]) }
        #expect(throws: EngineError.self) { try s.execute("select.fromCoverage", ["data": 3]) }
        #expect(throws: EngineError.self) { try s.execute("select.fromCoverage", ["data": "***"]) }
        #expect(throws: EngineError.self) { try s.execute("select.fromCoverage", ["data": .string(Base64.encode(Array("not an image".utf8)))]) }
        let png = try ImageCodecs.encode(ramp(PixelRect(x: 0, y: 0, width: 4, height: 4)), rect: PixelRect(x: 0, y: 0, width: 4, height: 4), as: .png)
        #expect(throws: EngineError.self) {
            try s.execute("select.fromCoverage", ["data": .string(Base64.encode([UInt8](png))), "origin": [0.5, 0]])
        }
        #expect(s.active?.doc.selection == before && s.active?.history.pastCount == steps)
        #expect(!Session().isEnabled("select.fromCoverage"))
    }

    /// It is a native id, reported as one.
    @Test func itIsNotAPhotocraftCommand() {
        #expect(PhotocraftCatalog.byId["select.fromCoverage"] == nil)
        #expect(CoverageReport(registry: .standard()).extra.contains("select.fromCoverage"))
    }
}
