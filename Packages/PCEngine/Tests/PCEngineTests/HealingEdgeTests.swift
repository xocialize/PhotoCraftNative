// Port of photocraft-engine's heal_canvas_edge_tests.rs (#33229), heal_source_edge_tests.rs (#33232) and two of the
// retouch_cmds tests (#23964, #23527), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors: the Healing
// Brush at the canvas edge and with a source that ends inside the dab, a retouching stroke's own jitter seed, and
// Smudge paced by the pointer's speed.

import PCDocument
@testable import PCEngine
import PCFoundation
import PCPaint
import Testing

@Suite struct HealingEdgeTests {
    private func session(_ w: Int, _ h: Int) throws -> Session {
        let s = Session()
        try s.execute("file.new", ["width": .int(w), "height": .int(h), "depth": 8, "mode": "rgb"])
        try fill(s, 0, 0, w, h, "#808080")
        return s
    }

    private func fill(_ s: Session, _ x: Int, _ y: Int, _ w: Int, _ h: Int, _ color: String) throws {
        try s.execute("select.rect", ["x": .int(x), "y": .int(y), "width": .int(w), "height": .int(h)])
        try s.execute("edit.fill", ["contents": "color", "color": .string(color)])
        try s.execute("select.deselect")
    }

    private func levels(_ s: Session, _ layer: Int, _ r: PixelRect) throws -> [SIMD4<Int>] {
        let surf = try #require(s.active?.doc.layers[layer].surface)
        return surf.readRGBA(r).map { p in SIMD4(Int((p.x * 255).rounded()), Int((p.y * 255).rounded()), Int((p.z * 255).rounded()), Int((p.w * 255).rounded())) }
    }

    /// The empty area outside the canvas is no colour to heal towards.
    @Test func aSpotAtEachCanvasEdgeHealsToItsSurroundings() throws {
        for (at, source) in [((58, 32), (30, 32)), ((5, 32), (34, 32)), ((32, 58), (32, 30)), ((32, 5), (32, 34))] {
            let s = try session(64, 64)
            // Another colour than the surroundings, so a plain copy of the source fails too.
            try fill(s, source.0 - 13, source.1 - 13, 26, 26, "#28a03c")
            // The spot reaches the outermost pixels.
            try fill(s, at.0 - 6, at.1 - 6, 12, 12, "#000000")
            try s.execute("paint.healingBrush", ["points": [[.int(at.0), .int(at.1)]], "source": [.int(source.0), .int(source.1)], "size": 19, "hardness": 100])
            let around = PixelRect(x: at.0 - 10, y: at.1 - 10, width: 20, height: 20).intersect(PixelRect(x: 0, y: 0, width: 64, height: 64))
            let off = try levels(s, 0, around).filter { abs($0.x - 128) > 1 || abs($0.y - 128) > 1 || abs($0.z - 128) > 1 }
            #expect(off.isEmpty, "dab at \(at): \(off.count) pixels are not the surrounding grey, such as \(off.first ?? .zero)")
        }
    }

    /// The spot heals to the ground around it, with no smear where the source ends.
    @Test func aSourceThatEndsInsideTheDabLeavesNoSmear() throws {
        let canvas = PixelRect(x: 0, y: 0, width: 80, height: 60)
        for (what, layer, spot, source, click) in [("past the canvas edge", 0, (45, 25), (5, 30), (50, 30)), ("over transparency", 1, (40, 20), (25, 42), (45, 25))] {
            let s = try session(80, 60)
            if layer == 1 {
                try s.execute("layer.new.layer")
                try fill(s, 20, 5, 50, 50, "#808080")
            }
            let clean = try levels(s, layer, canvas)
            try fill(s, spot.0, spot.1, 10, 10, "#000000")
            #expect(try levels(s, layer, canvas) != clean, "\(what): the spot is there")
            try s.execute("paint.healingBrush", ["points": [[.int(click.0), .int(click.1)]], "source": [.int(source.0), .int(source.1)], "size": 24, "hardness": 100])
            let off = zip(try levels(s, layer, canvas), clean).enumerated().filter { $0.element.0 != $0.element.1 }.map { ($0.offset % 80, $0.offset / 80, $0.element.0) }
            #expect(off.isEmpty, "\(what): \(off.count) pixels differ, such as \(off.prefix(3))")
        }
    }

    /// Grey left half, green right half; the source ends 5 px into the dab, at x 55.
    @Test func aSourceOfAnotherTonePassesUnshiftedWhereItEnds() throws {
        let s = try session(80, 60)
        try fill(s, 40, 0, 40, 60, "#28a03c")
        try s.execute("paint.healingBrush", ["points": [[60, 30]], "source": [5, 30], "size": 24, "hardness": 100])
        let red = try levels(s, 0, PixelRect(x: 0, y: 30, width: 80, height: 1)).map(\.x)
        #expect(red[54] == 40, "no source: the green stays")
        #expect((110...128).contains(red[55]), "the source keeps its grey where it ends: \(red[55])")
        #expect(red[70] < 70, "the far side blends into the green: \(red[70])")
    }

    @Test func aRetouchingStrokeTakesItsSeedFromTheParamsOrItsFirstPoint() {
        var base = BrushSettings()
        base.seed = 7
        func seed(_ p: JSONValue) -> UInt64 { RetouchCommands.strokeBrush(base, p).seed }
        #expect(seed(["seed": 42, "points": [[1, 2], [3, 4]]]) == 42, "an explicit seed wins")
        let first = seed(["points": [[10, 10, 1.0], [20, 10, 1.0]]])
        #expect(first == seed(["points": [[10, 10, 1.0]]]), "the live stroke begins with the first point alone")
        #expect(first == seed(["points": [[.null, 10], ["x", 10], [10, 10], [20, 10]]]), "rows the parser skips don't count")
        #expect(first != seed(["points": [[11, 10], [20, 10]]]), "another stroke scatters differently")
        #expect(first != base.seed)
    }

    /// With Spacing unchecked, Smudge places a dab per 8 ms, as the Brush does, on replay and live.
    @Test func smudgeWithSpacingOffSpreadsItsDabsBySpeed() throws {
        func run(spacing: Bool, ms: Double, live: Bool = false) throws -> [SIMD4<Int>] {
            let s = Session()
            try s.execute("file.new", ["width": 160, "height": 48])
            try fill(s, 0, 0, 24, 48, "#ff0000")
            s.tools.brush.spacingEnabled = spacing
            s.tools.brush.spacing = 0.1
            s.tools.brush.size = 16
            s.tools.brush.hardness = 1
            s.tools.brush.smoothing.amount = 0
            let start: JSONValue = [12, 24, 1, 0, 0, 0, 0], end: JSONValue = [132, 24, 1, 0, 0, 0, .number(ms)]
            let p: JSONValue = ["points": [start, end], "strength": 100]
            if live {
                var stroke = try LiveRetouchStroke.begin(s, "paint.smudge", p.setting("points", [start]))
                try stroke.push([StrokePoint(132, 24, 1).with(time: ms)])
                try LiveRetouchStroke.offer(s, stroke)
                #expect(try s.execute("paint.smudge", p)["fromLive"] == true)
            } else {
                try s.execute("paint.smudge", p)
            }
            return try levels(s, 0, PixelRect(x: 0, y: 24, width: 160, height: 1))
        }
        let fast = try run(spacing: false, ms: 16), slow = try run(spacing: false, ms: 400), checked = try run(spacing: true, ms: 16)
        #expect(try run(spacing: false, ms: 16, live: true) == fast, "live and replayed strokes agree")
        // 120 px in 16 ms are two steps: dabs at 12, 72 and 132, with clean gaps between them.
        for x in [42, 102] {
            #expect(fast[x].y > 242 && fast[x].z > 242, "gap at \(x): \(fast[x])")
            #expect(slow[x].y < 128 && checked[x].y < 128, "smeared at \(x): \(slow[x]), \(checked[x])")
        }
        #expect(fast[72].y < 128 && fast[132].y < 128)
    }
}
