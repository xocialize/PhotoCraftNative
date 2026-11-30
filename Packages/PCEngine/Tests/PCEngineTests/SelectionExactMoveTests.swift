// Whole-pixel moves, flips and quarter turns of the selection through `select.transformSelection` (AB-T-0686 item 5):
// a host moving an outline expects every coverage value carried as it is, off the canvas and back included. The
// step-name test is photocraft's (crates/engine-core/src/cmd/select_extra_cmds.rs), MIT OR Apache-2.0, © ArtCraft Team
// and the PhotoCraft contributors.

import Foundation
import PCDocument
@testable import PCEngine
import PCFoundation
import Testing

@Suite struct SelectionExactMoveTests {
    /// A 40×30 document with a soft selection: a ramp of every tenth 8-bit value over 12×6 at (10, 8).
    func session() throws -> (Session, [Float]) {
        let s = Session()
        try s.execute("file.new", ["width": 40, "height": 30])
        var c = Surface(format: .gray8)
        var px = [Float]()
        for y in 0 ..< 6 { for x in 0 ..< 12 { px.append(Float(20 + x * 17 + y * 3) / 255) } }
        c.writeRegion(PixelRect(x: 10, y: 8, width: 12, height: 6), px)
        try s.select(coverage: c)
        return (s, px)
    }

    func values(_ s: Session, _ r: PixelRect) -> [Float] { SelectionMath.mask(from: s.active?.doc.selection, r) }

    /// photocraft `transform_selection_step_name_is_restricted`.
    @Test func theStepNameIsRestricted() throws {
        let s = Session()
        try s.execute("file.new", ["width": 60, "height": 40])
        try s.execute("select.rect", ["x": 10, "y": 10, "width": 20, "height": 20])
        try s.execute("select.transformSelection", ["dx": 5, "dy": 0])
        #expect(s.active?.history.undoLabel == "Transform Selection")
        try s.execute("select.transformSelection", ["dx": 5, "dy": 0, "stepName": "Move Selection"])
        #expect(s.active?.history.undoLabel == "Move Selection")
        let n = s.active?.history.pastCount
        for bad: JSONValue in ["Crop", "", 7] {
            #expect(throws: EngineError.self) { try s.execute("select.transformSelection", ["dx": 5, "dy": 0, "stepName": bad]) }
        }
        #expect(s.active?.history.pastCount == n)
    }

    @Test func aWholePixelMoveCarriesEveryValue() throws {
        let (s, px) = try session()
        let r = try s.execute("select.transformSelection", ["dx": 5, "dy": -3])
        #expect(r["changed"] == true)
        #expect(s.active?.doc.selection?.contentBounds == PixelRect(x: 15, y: 5, width: 12, height: 6))
        #expect(values(s, PixelRect(x: 15, y: 5, width: 12, height: 6)) == px)
    }

    @Test func aMoveOffTheCanvasComesBackWhole() throws {
        let (s, px) = try session()
        try s.execute("select.transformSelection", ["dx": 35, "dy": 0])
        #expect(s.active?.doc.selection?.contentBounds == PixelRect(x: 45, y: 8, width: 12, height: 6), "kept past the canvas")
        try s.execute("select.transformSelection", ["dx": -35, "dy": 0])
        #expect(values(s, PixelRect(x: 10, y: 8, width: 12, height: 6)) == px)
    }

    /// Off the left and top edges, into negative coordinates, and back.
    @Test func aMoveOffTheLeftAndTopComesBackWhole() throws {
        let (s, px) = try session()
        try s.execute("select.transformSelection", ["dx": -30, "dy": -20, "stepName": "Move Selection"])
        #expect(s.active?.doc.selection?.contentBounds == PixelRect(x0: -20, y0: -12, x1: -8, y1: -6))
        try s.execute("select.transformSelection", ["dx": 30, "dy": 20, "stepName": "Move Selection"])
        #expect(values(s, PixelRect(x: 10, y: 8, width: 12, height: 6)) == px)
    }

    /// A selection spanning several tiles, moved, flipped and turned.
    @Test func aSelectionAcrossTilesCarriesEveryValue() throws {
        let s = Session()
        try s.execute("file.new", ["width": 700, "height": 600])
        let r = PixelRect(x: 30, y: 40, width: 600, height: 500)
        var px = [Float]()
        for y in 0 ..< r.height { for x in 0 ..< r.width { px.append(Float((x * 7 + y * 13) % 256) / 255) } }
        var c = Surface(format: .gray8)
        c.writeRegion(r, px)
        try s.select(coverage: c)
        let start = values(s, r)
        try s.execute("select.transformSelection", ["dx": 37, "dy": -19])
        #expect(values(s, PixelRect(x: 67, y: 21, width: 600, height: 500)) == start)
        try s.execute("select.transformSelection", ["dx": -37, "dy": 19])
        // Flip across x = 350 twice, then a quarter turn and its inverse: each pair is the identity only if exact.
        try s.execute("select.transformSelection", ["matrix": [-1, 0, 0, 1, 700, 0]])
        let flipped = values(s, PixelRect(x: 70, y: 40, width: 600, height: 500))
        var want = [Float](repeating: 0, count: start.count)
        for y in 0 ..< 500 { for x in 0 ..< 600 { want[y * 600 + x] = start[y * 600 + (599 - x)] } }
        #expect(flipped == want)
        try s.execute("select.transformSelection", ["matrix": [-1, 0, 0, 1, 700, 0]])
        try s.execute("select.transformSelection", ["matrix": [0, 1, -1, 0, 600, 0]])
        try s.execute("select.transformSelection", ["matrix": [0, -1, 1, 0, 0, 600]])
        #expect(s.active?.doc.selection?.contentBounds == c.contentBounds)
        #expect(values(s, r) == start)
    }

    @Test func aFlipCarriesEveryValue() throws {
        let (s, px) = try session()
        // Flip horizontally across the canvas: x → 40 − x.
        try s.execute("select.transformSelection", ["matrix": [-1, 0, 0, 1, 40, 0]])
        let got = values(s, PixelRect(x: 18, y: 8, width: 12, height: 6))
        var want = [Float]()
        for y in 0 ..< 6 { for x in 0 ..< 12 { want.append(px[y * 12 + (11 - x)]) } }
        #expect(s.active?.doc.selection?.contentBounds == PixelRect(x: 18, y: 8, width: 12, height: 6))
        #expect(got == want)
    }

    @Test func aQuarterTurnCarriesEveryValue() throws {
        let (s, px) = try session()
        // A quarter turn clockwise about the origin, then back onto the canvas: (x, y) → (30 − y, x).
        try s.execute("select.transformSelection", ["matrix": [0, 1, -1, 0, 30, 0]])
        let b = try #require(s.active?.doc.selection?.contentBounds)
        #expect(b == PixelRect(x: 16, y: 10, width: 6, height: 12))
        let got = values(s, b)
        var want = [Float](repeating: 0, count: 72)
        for y in 0 ..< 6 { for x in 0 ..< 12 { want[x * 6 + (5 - y)] = px[y * 12 + x] } }
        #expect(got == want)
    }
}
