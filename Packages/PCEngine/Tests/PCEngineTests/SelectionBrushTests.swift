// Port of photocraft's tests of `select.brush` (crates/engine-paint/src/cmd/selection_brush_cmds_tests.rs and
// selection_brush_closed_fill_tests.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors. The values are
// their measurements of Photoshop on an 800 × 600 RGB document (#20337, #20338). The live stroke's tests are the port's own.

import Foundation
import PCDocument
@testable import PCEngine
import PCFoundation
import PCPaint
import Testing

@Suite struct SelectionBrushTests {
    static let cmd = SelectionBrushCommands.brush
    static let canvas = PixelRect(x0: 0, y0: 0, x1: 800, y1: 600)

    func session(_ w: Int = 800, _ h: Int = 600) throws -> Session {
        let s = Session()
        try s.execute("file.new", ["width": .int(w), "height": .int(h), "background": "white"])
        return s
    }

    /// The selection value (0 to 255) at a pixel; 0 without a selection.
    func at(_ s: Session, _ x: Int32, _ y: Int32) -> Int {
        s.active?.doc.selection.map { Int(($0.sampleChannel(x: x, y: y, 0) * 255).rounded()) } ?? 0
    }
    func values(_ s: Session, _ r: PixelRect = canvas) -> [UInt8] { s.active?.doc.selection?.readInterleaved(r) ?? [] }
    func past(_ s: Session) -> Int { s.active?.history.pastCount ?? -1 }

    func expectBounds(_ s: Session, _ want: [Int32], _ line: Int = #line) throws {
        let r = try #require(s.active?.doc.selection).contentBounds
        let got = [r.x0, r.y0, r.x1, r.y1]
        #expect(zip(got, want).allSatisfy { abs($0 - $1) <= 1 }, "line \(line): bounds \(got), measured \(want)")
    }
    func expectProfile(_ got: [Int], _ want: [Int], within margin: Int, _ what: String) {
        #expect(zip(got, want).allSatisfy { abs($0 - $1) <= margin }, "\(what): \(got), measured \(want)")
    }

    static func points(_ p: [(Double, Double)]) -> JSONValue { .array(p.map { [.number($0.0), .number($0.1)] }) }
    @discardableResult
    func stroke(_ s: Session, _ p: [(Double, Double)], _ more: [String: JSONValue] = [:]) throws -> JSONValue {
        try s.execute(Self.cmd, .object(["points": Self.points(p)].merging(more) { $1 }))
    }

    // MARK: The tip

    @Test func aHardClickIsADiscCutAtTheCanvas() throws {
        let s = try session()
        try stroke(s, [(600, 500)], ["size": 200, "hardness": 100])
        try expectBounds(s, [498, 398, 702, 600])
        let px = values(s)
        let full = px.count { $0 == 255 }, partial = px.count { $0 > 0 && $0 < 255 }
        #expect(abs(full - 30_300) <= 400, "fully selected \(full)")
        #expect(abs(partial - 2_100) <= 500, "partly selected \(partial)")
        let t = try session()
        try stroke(t, [(200, 500)], ["size": 100, "hardness": 100])
        try expectBounds(t, [149, 449, 252, 552])
    }

    /// How far the port's tip may be from the values measured with a soft Selection Brush, in levels of 255. It is a little
    /// wider than they say, as photocraft's own tip is (which its tests allow 4).
    static let softMargin = 5

    @Test func aSoftClickFollowsTheBrushsTip() throws {
        let s = try session()
        try stroke(s, [(600, 501)], ["size": 100, "hardness": 0])
        let got = (0..<17).map { at(s, 600 + 5 * Int32($0), 501) }
        expectProfile(got, [255, 247, 228, 202, 170, 138, 106, 78, 55, 37, 23, 14, 9, 5, 2, 1, 0], within: Self.softMargin, "soft click every 5 px")
        try expectBounds(s, [520, 421, 680, 581])
        #expect(at(s, 660, 501) > 0, "it reaches past the nominal radius")
    }

    @Test func dabsBuildUpAndOpacityAppliesOnceAStroke() throws {
        func across(_ s: Session, _ x: Int32) -> [Int] { (0..<9).map { at(s, x, 300 + 10 * Int32($0)) } }
        let line = [(200.0, 300.0), (600.0, 300.0)]
        let s = try session()
        try stroke(s, line, ["size": 100, "hardness": 0, "opacity": 100])
        expectProfile(across(s, 400), [255, 255, 254, 240, 190, 109, 46, 12, 0], within: Self.softMargin, "soft drag at x 400")
        expectProfile(across(s, 200), [255, 255, 246, 214, 141, 74, 28, 9, 0], within: Self.softMargin, "soft drag at its start")
        // The largest of the dabs would give only 255 228 170 106 55 23 9 2 0.
        #expect(at(s, 400, 320) > 170 + 50 && at(s, 400, 330) > 106 + 50, "the dabs build up")
        let t = try session()
        try stroke(t, line, ["size": 100, "hardness": 0, "opacity": 50])
        expectProfile(across(t, 400), [128, 128, 127, 121, 95, 55, 23, 6, 0], within: Self.softMargin / 2, "the same drag at 50 %")
        #expect(values(t).allSatisfy { $0 <= 128 }, "50 % never selects more than half")
    }

    @Test func aFlatHalfOpacityStrokeIsExactly128() throws {
        let s = try session()
        try stroke(s, [(200, 300), (600, 300)], ["size": 100, "hardness": 100, "opacity": 50])
        #expect(Set(values(s, PixelRect(x0: 200, y0: 270, x1: 600, y1: 330))) == [128])
    }

    @Test func halvesRoundUpAtEveryOpacity() throws {
        let s = try session()
        try stroke(s, [(200, 300), (600, 300)], ["size": 100, "opacity": 70])
        #expect(at(s, 400, 300) == 179, "70 % over nothing")
        try s.execute("select.all")
        try stroke(s, [(200, 300), (600, 300)], ["size": 100, "opacity": 30, "mode": "subtract"])
        #expect(at(s, 400, 300) == 179, "30 % off everything")
    }

    // MARK: Over a selection

    @Test func strokesGoOverTheSelection() throws {
        let s = try session(), half: [String: JSONValue] = ["size": 100, "hardness": 100, "opacity": 50]
        for (points, want) in [([(200.0, 500.0)], 128), ([(200, 500)], 192), ([(190, 500), (210, 500)], 224)] {
            try stroke(s, points, half)
            #expect(at(s, 200, 500) == want)
        }
    }

    @Test func subtractTakesTheBrushesShapeAndCanLeaveNoSelection() throws {
        let s = try session()
        try s.execute("select.rect", ["x": 100, "y": 100, "width": 400, "height": 300])
        try stroke(s, [(300, 250)], ["size": 100, "mode": "subtract"])
        #expect(at(s, 300, 250) == 0 && at(s, 300, 330) == 255 && at(s, 120, 120) == 255)
        let t = try session()
        try stroke(t, [(300, 300)], ["size": 50])
        #expect(try stroke(t, [(300, 300)], ["size": 200, "mode": "subtract"])["selected"] == false)
        #expect(t.active?.doc.selection == nil)
    }

    // MARK: The command

    @Test func withoutParamsItIsAHardFull200PixelTip() throws {
        let s = try session()
        try stroke(s, [(400, 300)])
        let b = try #require(s.active?.doc.selection).contentBounds
        #expect(abs(b.width - 202) <= 3, "\(b.width) px wide")
        #expect(at(s, 400, 300) == 255 && at(s, 480, 300) == 255)
    }

    @Test func badParamsAreRefusedWithoutAStep() throws {
        let s = try session(), before = past(s)
        let one: JSONValue = [[1, 1]]
        let bad: [JSONValue] = [
            [:], ["points": []], ["points": [["a", 1]]], ["points": [[1]]], ["points": [[1e300, 0]]],
            ["points": one, "size": 0], ["points": one, "size": 5001], ["points": one, "hardness": -1], ["points": one, "hardness": 101],
            ["points": one, "opacity": 0], ["points": one, "opacity": "50"], ["points": one, "mode": "replace"], ["points": one, "mode": true],
            ["points": one, "includeEndpoint": true], ["points": one, "includeEndpoint": 1], [1, 2],
        ]
        for p in bad { #expect(throws: (any Error).self, "\(p)") { try s.execute(Self.cmd, p) } }
        let many = JSONValue.array([JSONValue](repeating: [1, 1], count: SelectionBrushCommands.maxPoints + 1))
        #expect(throws: (any Error).self, "too many points") { try s.execute(Self.cmd, ["points": many]) }
        #expect(past(s) == before && s.active?.doc.selection == nil)
        #expect(throws: (any Error).self, "no document") { try Session().execute(Self.cmd, ["points": one]) }
    }

    /// The same selection in every mode and depth, whatever the active layer is; the active layer locked or hidden too.
    @Test(arguments: ["", "image.mode.bits16", "image.mode.bits32", "image.mode.cmyk", "image.mode.lab", "image.mode.grayscale",
                      "image.mode.indexedColor", "locked", "hidden"])
    func theImageNeverMatters(_ setup: String) throws {
        let p: [String: JSONValue] = ["size": 120, "hardness": 40, "opacity": 70], line = [(200.0, 300.0), (500.0, 350.0)]
        let plain = try session(), s = try session()
        try stroke(plain, line, p)
        switch setup {
        case "": break
        case "locked", "hidden":
            try s.execute("layer.new.layer")
            try s.edit("Setup") { doc, active in
                let id = try #require(active)
                doc.updateLayer(id) { if setup == "locked" { $0.locks.all = true } else { $0.visible = false } }
            }
        default: try s.execute(setup)
        }
        try stroke(s, line, p)
        #expect(values(s) == values(plain) && !values(s).isEmpty)
    }

    @Test func aBitmapIsRefused() throws {
        let s = try session()
        try s.execute("image.mode.grayscale")
        try s.execute("image.mode.bitmap")
        let before = past(s)
        #expect { try s.execute(Self.cmd, ["points": [[100, 100]]]) } throws: { "\($0)".contains("Convert the image to Grayscale") }
        #expect(throws: (any Error).self) { try LiveSelectionStroke.begin(s, [:]) }
        #expect(past(s) == before && s.active?.doc.selection == nil)
    }

    @Test func aStrokeIsOneStepAndUndoRestoresTheSelection() throws {
        let s = try session()
        try s.execute("select.rect", ["x": 100, "y": 100, "width": 300, "height": 200])
        try stroke(s, [(100, 100)], ["size": 90, "hardness": 0, "opacity": 40, "mode": "subtract"])
        let before = values(s), steps = past(s)
        try stroke(s, [(300, 200), (600, 400)], ["size": 80, "hardness": 30, "opacity": 60])
        #expect(past(s) == steps + 1 && s.active?.history.undoLabel == "Selection Brush")
        #expect(s.journal.last?.id == Self.cmd)
        try s.execute("edit.undo")
        #expect(values(s) == before)
    }

    @Test func aStrokeThatChangesNothingIsNoStep() throws {
        let s = try session(), steps = past(s)
        #expect(try stroke(s, [(300, 300)], ["mode": "subtract"])["changed"] == false)
        #expect(try stroke(s, [(-500, -500), (-400, -900)], ["size": 100])["changed"] == false)
        #expect(past(s) == steps)
        try s.execute("select.all")
        #expect(try stroke(s, [(300, 300)])["changed"] == false, "adding to everything")
        #expect(past(s) == steps + 1)
    }

    /// A Shift-click's line ends in a dab on the click, where the spacing would stop short of it.
    @Test func aConnectedLineReachesItsEnd() throws {
        let line = [(100.0, 300.0), (505.0, 300.0)], p: [String: JSONValue] = ["size": 100]
        let short = try session(), full = try session()
        try stroke(short, line, p)
        try stroke(full, line, p.merging(["includeEndpoint": true]) { $1 })
        let a = try #require(short.active?.doc.selection).contentBounds.x1, b = try #require(full.active?.doc.selection).contentBounds.x1
        #expect(b - a == 5, "ends at \(a) and \(b)")
        let even = try session(), both = try session()
        try stroke(even, [(100, 300), (500, 300)], ["size": 100, "hardness": 0])
        try stroke(both, [(100, 300), (500, 300)], ["size": 100, "hardness": 0, "includeEndpoint": true])
        #expect(values(even) == values(both), "no second dab where the spacing already reached")
    }

    // MARK: Closed strokes

    /// Points round a circle, every degree.
    func arc(_ c: (Double, Double), _ radius: Double, _ from: Double, _ to: Double) -> [(Double, Double)] {
        let steps = Int(abs(to - from).rounded(.up))
        return (0...steps).map {
            let a = (from + (to - from) * Double($0) / Double(steps)) * .pi / 180
            return (c.0 + radius * cos(a), c.1 + radius * sin(a))
        }
    }
    var circle: [(Double, Double)] { arc((400, 300), 150, 0, 360) }

    @Test func aClosedLoopSelectsItsInside() throws {
        let s = try session(), steps = past(s)
        #expect(try stroke(s, circle, ["size": 20])["filled"] == true)
        #expect(past(s) == steps + 1, "the stroke and its fill are one step")
        #expect(at(s, 400, 300) == 255 && at(s, 400, 200) == 255 && at(s, 550, 300) == 255 && at(s, 600, 300) == 0)
        try expectBounds(s, [238, 138, 561, 461])
        let t = try session()
        try stroke(t, [(200, 150), (600, 150), (600, 450), (200, 450), (200, 150)], ["size": 20])
        #expect(at(t, 400, 300) == 255)
        try expectBounds(t, [188, 138, 611, 461])
    }

    /// A square with a corner cut off: the gap closes with a straight stroke, and the corner past it stays empty.
    @Test func theGapClosesWithAStraightLine() throws {
        let s = try session()
        try stroke(s, [(200, 400), (200, 150), (600, 150), (600, 450), (250, 450)], ["size": 20])
        #expect(at(s, 400, 300) == 255 && at(s, 210, 440) == 0)
        #expect(at(s, 220, 431) == 255, "8 px past the closing line")
        #expect(at(s, 215, 434) == 0, "13 px past it")
    }

    @Test func aSoftLoopIsFullInsideAndAsAnOpenStrokeOutside() throws {
        let s = try session()
        try stroke(s, circle, ["size": 100, "hardness": 0])
        for r in [0, 20, 60, 100, 149] as [Int32] { #expect(at(s, 400 + r, 300) == 255, "\(r) px from the middle") }
        let open = SelectionStroke(circle.map { SIMD2($0.0, $0.1) }, size: 100, hardness: 0, fillsClosed: false, canvas: Self.canvas)
        for d in [5, 15, 30, 45, 60, 75] as [Int32] {
            let want = Int((open.values(PixelRect(x0: 550 + d, y0: 300, x1: 551 + d, y1: 301))[0] * 255).rounded())
            #expect(abs(at(s, 550 + d, 300) - want) <= 5, "\(d) px outside")
        }
    }

    @Test func theFillTakesTheStrokesOpacity() throws {
        let s = try session()
        try stroke(s, circle, ["size": 20, "opacity": 50])
        #expect((127...128).contains(at(s, 400, 300)) && (127...128).contains(at(s, 550, 300)))
        let t = try session()
        try t.execute("select.rect", ["x": 300, "y": 200, "width": 100, "height": 200])
        try stroke(t, circle, ["size": 20, "opacity": 50])
        #expect(at(t, 350, 300) == 255 && (127...128).contains(at(t, 450, 300)))
    }

    @Test func aLineThatCrossesItselfFillsEvenOdd() throws {
        let star = [0, 2, 4, 1, 3, 0].map { i -> (Double, Double) in
            let a = (Double(i) * 72 - 90) * .pi / 180
            return (400 + 200 * cos(a), 300 + 200 * sin(a))
        }
        let s = try session()
        try stroke(s, star, ["size": 10])
        #expect(at(s, 400, 300) == 0 && at(s, 400, 150) == 255 && at(s, 520, 261) == 255)
        let t = try session()
        try stroke(t, arc((300, 300), 100, 0, 360) + arc((500, 300), 100, 180, -180), ["size": 10])
        #expect(at(t, 300, 300) == 255 && at(t, 500, 300) == 255, "both halves of an 8")
    }

    @Test func subtractNeverFillsNorDoesALineOutAndBack() throws {
        let s = try session()
        try s.execute("select.all")
        try stroke(s, circle, ["size": 20, "mode": "subtract"])
        #expect(at(s, 550, 300) == 0 && at(s, 400, 300) == 255)
        let t = try session()
        try stroke(t, [(200, 300), (600, 300), (200, 300)], ["size": 20])
        #expect(at(t, 400, 300) == 255 && at(t, 400, 330) == 0)
    }

    /// Loop radius, size, the largest gap Photoshop still filled and the smallest it didn't. The rule is a fit, up to 5 px on
    /// the wrong side of these (150 px and 20 or 100: too small; 60 and 50: too large), so it is tested 5 px away, as there.
    @Test(arguments: [(60.0, 20, 34.5, 39.3), (60, 50, 55.8, 58.4), (150, 20, 83.9, 86.7), (150, 50, 102.9, 107.6), (150, 100, 143.8, 148.2),
                      (250, 20, 128.5, 133.4)])
    func theGapItAllowsIsTheMeasuredOne(radius: Double, size: Int, fills: Double, not: Double) throws {
        for (gap, want) in [(fills - 5, true), (not + 5, false)] {
            let missing = 2 * asin(gap / (2 * radius)) * 180 / .pi
            let s = try session()
            try stroke(s, arc((400, 300), radius, 45 + missing / 2, 405 - missing / 2), ["size": .int(size)])
            #expect((at(s, 400, 300) == 255) == want, "a gap of \(gap) px")
        }
    }

    @Test func aHugeLoopFillsOnlyItsInside() throws {
        let s = try session(256, 256)
        try stroke(s, [(-600_000, -600_000), (600_000, 600_001), (600_000, -600_000), (-600_000, -600_000)], ["size": 1])
        #expect(at(s, 200, 10) == 255 && at(s, 10, 200) == 0)
    }

    /// photocraft's test takes 10 000 px and size 200, which a debug build is slow at.
    @Test func aLoopRoundALargeCanvasStaysCheap() throws {
        let s = try session(4000, 4000)
        try stroke(s, [(0, 0), (4000, 0), (4000, 4000), (0, 4000), (0, 0)], ["size": 60])
        let sel = try #require(s.active?.doc.selection)
        #expect(at(s, 2000, 2000) == 255 && at(s, 3990, 20) == 255)
        // The full tiles inside are one tile, shared.
        let inside = (2...12).flatMap { y in (2...12).compactMap { sel.tile(TileCoord(tx: $0, ty: y))?.generation } }
        #expect(inside.count == 121 && Set(inside).count == 1)
    }

    // MARK: The stroke as it is drawn

    /// What the live stroke shows at every step is what the command makes of the points so far; for a click too.
    @Test(arguments: [("add", 0, 100), ("add", 100, 60), ("subtract", 30, 50), ("subtract", 100, 100)])
    func theLiveStrokeShowsWhatTheCommandSelects(mode: String, hardness: Int, opacity: Int) throws {
        let p: [String: JSONValue] = ["size": 90, "hardness": .int(hardness), "opacity": .int(opacity), "mode": .string(mode)]
        let line = (0..<12).map { (120 + 47.3 * Double($0), 300 + 90 * sin(Double($0) * 0.8)) }
        let s = try session()
        try s.execute("select.rect", ["x": 250, "y": 220, "width": 300, "height": 200])
        let steps = past(s)
        var live = try LiveSelectionStroke.begin(s, .object(p))
        var shown = live.selection.readInterleaved(Self.canvas)
        for n in 1...line.count {
            let changed = try live.push([SIMD2(line[n - 1].0, line[n - 1].1)])
            let now = live.selection.readInterleaved(Self.canvas)
            for i in now.indices where now[i] != shown[i] {
                let (x, y) = (Int32(i % 800), Int32(i / 800))
                #expect(x >= changed.x0 && x < changed.x1 && y >= changed.y0 && y < changed.y1, "a change outside what the push reported")
                if x < changed.x0 || x >= changed.x1 || y < changed.y0 || y >= changed.y1 { return }
            }
            shown = now
            if n == 1 || n == 2 || n == line.count {
                let t = try session()
                try t.execute("select.rect", ["x": 250, "y": 220, "width": 300, "height": 200])
                try stroke(t, Array(line.prefix(n)), p)
                #expect(now == values(t), "after \(n) points")
            }
        }
        #expect(past(s) == steps, "drawing it changes nothing yet")
    }

    /// In Quick Mask it selects like the other selection tools and leaves the mask alone; a floating piece is dropped first,
    /// and the live stroke starts on the selection where the piece is shown.
    @Test func quickMaskAndFloatingPixels() throws {
        let p: [String: JSONValue] = ["size": 60], s = try session()
        try s.execute("select.rect", ["x": 10, "y": 10, "width": 50, "height": 50])
        try s.execute("select.editInQuickMaskMode")
        let mask = try #require(s.active?.doc.quickMask)
        try stroke(s, [(300, 300)], p)
        #expect(at(s, 300, 300) == 255 && s.active?.doc.quickMask == mask)

        let t = try session()
        try t.execute("select.rect", ["x": 100, "y": 100, "width": 50, "height": 50])
        try t.execute("select.float", ["dx": 200, "dy": 0])
        var live = try LiveSelectionStroke.begin(t, .object(p))
        try live.push([SIMD2(500, 300)])
        try stroke(t, [(500, 300)], p)
        #expect(FloatCommands.floating(try #require(t.active)) == nil)
        #expect(at(t, 325, 125) == 255 && at(t, 125, 125) == 0 && at(t, 500, 300) == 255)
        #expect(live.selection.readInterleaved(Self.canvas) == values(t))
    }

    /// The command goes on from an offered live stroke and selects the same; it takes only the stroke it was asked for.
    @Test(arguments: ["add", "subtract"]) func anOfferedLiveStrokeIsTheCommit(mode: String) throws {
        for (points, hardness) in [(circle, 0), (circle, 100), ([(250.0, 300.0)], 30), ([(150, 200), (420, 330), (600, 210)], 0)] as [([(Double, Double)], Int)] {
            let p: [String: JSONValue] = ["size": 60, "hardness": .int(hardness), "opacity": 70, "mode": .string(mode)]
            let s = try session(), t = try session()
            for x in [s, t] { try x.execute("select.rect", ["x": 250, "y": 150, "width": 300, "height": 250]) }
            var live = try LiveSelectionStroke.begin(s, .object(p))
            for q in points { try live.push([SIMD2(q.0, q.1)]) }
            LiveSelectionStroke.offer(s, live)
            let r = try stroke(s, points, p)
            try stroke(t, points, p)
            #expect(r["fromLive"] == true && values(s) == values(t))
            #expect(try stroke(s, points, p)["fromLive"] == nil, "an offer is taken once")
            LiveSelectionStroke.offer(t, live)
            #expect(try stroke(t, points, p.merging(["size": 61]) { $1 })["fromLive"] == nil, "another tip")
        }
    }

    /// A drag round a large canvas rewrites only what each piece reaches.
    @Test func aPushStaysNearItsPiece() throws {
        let s = try session(3000, 2000)
        var live = try LiveSelectionStroke.begin(s, ["size": 200, "hardness": 50])
        try live.push([SIMD2(500, 500)])
        for i in 1...14 {
            let r = try live.push([SIMD2(500 + 120 * Double(i), 500 + 70 * Double(i))])
            #expect(r.width < 700 && r.height < 700, "\(r)")
        }
    }

    @Test func theLiveStrokeRefusesWhatTheCommandDoes() throws {
        let s = try session()
        #expect(throws: (any Error).self) { try LiveSelectionStroke.begin(s, ["size": 0]) }
        var live = try LiveSelectionStroke.begin(s, [:])
        try live.push([SIMD2(100, 100)])
        let before = live.selection
        #expect(throws: (any Error).self) { try live.push([SIMD2(.nan, 0)]) }
        #expect(throws: (any Error).self) { try live.push([SIMD2](repeating: SIMD2(1, 1), count: SelectionBrushCommands.maxPoints)) }
        #expect(live.selection == before && live.points.count == 1)
        var line = try LiveSelectionStroke.begin(s, ["includeEndpoint": true, "points": [[10, 10], [300, 200]]])
        #expect(throws: (any Error).self) { try line.push([SIMD2(1, 1)]) }
    }
}
