// Bounds on the memory and work one stroke or outline can ask for (the December review's batch 4), with the refusals'
// wording. Ported from the tests photocraft added with its limits (#4961, #8666, #8707) where it has one; the parts are
// this port's own. MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.

import Foundation
import PCDocument
@testable import PCEngine
import PCFoundation
import PCPaint
import Testing

@Suite struct StrokeLimitTests {
    func session(_ w: Int = 64, _ h: Int = 48) throws -> Session {
        let s = Session()
        try s.execute("file.new", ["width": .int(w), "height": .int(h), "background": "#808080"])
        try s.execute("cloneSource.set", ["source": [8, 8]])
        return s
    }

    func message(_ body: () throws -> Void) -> String {
        do { try body() } catch { return "\(error)" }
        return "ran"
    }

    static let far: JSONValue = [[-999_000, -999_000], [999_000, 999_000]]
    static let brushTools = ["paint.cloneStamp", "paint.healingBrush", "paint.spotHealing", "paint.historyBrush", "paint.patternStamp", "paint.dodge",
                             "paint.burn", "paint.sponge", "paint.blur", "paint.sharpen", "paint.smudge", "paint.mixerBrush", "paint.colorReplacement",
                             "paint.backgroundEraser"]

    /// Every tool that holds the box around its stroke refuses one across the coordinates it accepts, before anything
    /// that size is allocated, and changes nothing.
    @Test(.timeLimit(.minutes(2)), arguments: brushTools) func aStrokeAcrossTheAcceptedCoordinatesIsRefused(_ cmd: String) throws {
        let s = try session()
        let before = s.active!.doc, past = s.active!.history.pastCount
        let why = message { try s.execute(cmd, ["points": Self.far, "size": 20]) }
        #expect(why.contains("stroke too large (at most") || why.contains("px, at most"), "\(cmd): \(why)")
        #expect(s.active!.doc == before && s.active!.history.pastCount == past)
        // With Sample All Layers too.
        let all = message { try s.execute(cmd, ["points": Self.far, "size": 20, "sampleAllLayers": true]) }
        #expect(all.contains("stroke too large"), "\(cmd): \(all)")
    }

    /// The live form refuses the points the command would, keeps what it shows, and goes on.
    @Test(.timeLimit(.minutes(2)), arguments: LiveRetouchStroke.commands.sorted()) func aLiveStrokeRefusesWhatItsCommandWould(_ cmd: String) throws {
        let s = try session()
        var live = try LiveRetouchStroke.begin(s, cmd, ["points": [[10, 10], [20, 14]], "size": 12])
        let shown = live.doc, points = live.points
        let why = message { _ = try live.push([StrokePoint(x: 999_000, y: 999_000)]) }
        #expect(why.contains("stroke too large (at most"), "\(cmd): \(why)")
        #expect(live.doc == shown && live.points == points)
        try live.push([StrokePoint(x: 40, y: 30)])
        #expect(live.points.count == 3)
        #expect(message { _ = try LiveRetouchStroke.begin(s, cmd, ["points": Self.far, "size": 12]) }.contains("stroke too large"))
    }

    /// Clone Stamp and History Brush paint a stroke anywhere on the canvas, however large: the room they have is the
    /// canvas and the brush's reach past it, or the usual limit where that is more.
    @Test func aStrokeOnTheCanvasIsNeverTooLargeToClone() {
        var b = BrushSettings()
        b.size = 200
        let small = PixelRect(x: 0, y: 0, width: 6000, height: 4000), large = PixelRect(x: 0, y: 0, width: 30_000, height: 20_000)
        #expect(RetouchCommands.strokeRoom(small, b) == RetouchCommands.maxStrokePixels)
        #expect(RetouchCommands.strokeRoom(large, b) == 30_211 * 20_211)
        b.scattering.enabled = true
        b.scattering.scatter.jitter = 2
        #expect(RetouchCommands.strokeRoom(large, b) == 31_011 * 21_011)
    }

    /// Painted part by part, a stroke past the dense limit gives the pixels it gives painted whole.
    @Test func paintingInPartsGivesTheSamePixels() throws {
        let canvas = PixelRect(x: 0, y: 0, width: 320, height: 280)
        for fmt in [PixelFormat.rgba8, .rgba16, .rgba32f, PixelFormat(mode: .rgb, sample: .u8, alpha: false)] {
            var base = Surface(format: fmt)
            var data: [Float] = []
            for y in canvas.y0..<canvas.y1 { for x in canvas.x0..<canvas.x1 { data += fromRGBA(fmt, RetouchTests.texture(x, y)) } }
            base.writeRegion(canvas, data)
            var sel = Surface(format: .gray8)
            sel.fill(PixelRect(x: 30, y: 20, width: 250, height: 230), with: [0.8])
            var b = BrushSettings()
            b.size = 34
            b.opacity = 0.7
            let stroke = Stroke(brush: b, points: [StrokePoint(x: 10, y: 5), StrokePoint(x: 290, y: 250), StrokePoint(x: 40, y: 260)])
            let maps = [CloneMapping.offset(17, -9), CloneMapping(source: SIMD2(150, 90), anchor: SIMD2(60, 50),
                                                                  m: CloneMapping.transformMatrix(scale: SIMD2(130, 70), rotation: 33, flipH: true, flipV: false))]
            for map in maps {
                for replace in [false, true] {
                    func run(_ whole: UInt64) throws -> (Surface, PixelRect, Int) {
                        var s = base
                        let pre = base
                        var pieces = 0
                        let d = try RetouchCommands.paintThroughCoverage("t", &s, stroke, canvas: canvas, selection: sel, lock: false, mode: .normal,
                                                                         replace: replace, whole: whole) { r in
                            pieces += 1
                            return try #require(Retouch.cloneSample(pre, rect: r, map: map))
                        }
                        return (s, d, pieces)
                    }
                    let whole = try run(RetouchCommands.maxStrokePixels), parts = try run(1)
                    #expect(whole.2 == 1 && parts.2 > 3 && whole.1 == parts.1)
                    let r = canvas.outset(by: 40)
                    #expect(whole.0.readRegion(r) == parts.0.readRegion(r), "\(fmt) \(map) \(replace)")
                    #expect(whole.0 != base)
                }
            }
        }
    }

    /// Remove bounds the part of the strokes on the canvas; what lies off it isn't drawn.
    @Test(.timeLimit(.minutes(2))) func removeBoundsItsStrokes() throws {
        let canvas = PixelRect(x: 0, y: 0, width: 100, height: 80)
        var brush = PCPaint.BrushSettings()
        (brush.size, brush.hardness) = (10, 1)
        #expect(IntelligenceBridge.reach(of: [[10, 10], [20, 30]], brush, on: canvas) == PixelRect(x0: 1, y0: 1, x1: 29, y1: 39))
        #expect(IntelligenceBridge.reach(of: [[500, 500]], brush, on: canvas).isEmpty)
        brush.size = 5000
        #expect(IntelligenceBridge.reach(of: [[-9e5, -9e5], [9e5, 9e5]], brush, on: canvas) == canvas)

        let s = try session()
        #expect(message { try s.execute("paint.remove", ["points": [[1e300, 0]], "size": 20]) }.contains("point coordinates must be finite and within"))
        // 9,000 × 9,000 of a sparse canvas.
        try s.execute("file.new", ["width": 9000, "height": 9000, "background": "transparent"])
        let why = message { try s.execute("paint.remove", ["strokes": [[[5, 5], [30, 5]], [[8990, 8990]]], "size": 20]) }
        #expect(why.contains("the stroke is too large to remove ("), "\(why)")
    }

    /// Remove rebuilds what its brush paints, but not the faint rim of the tip: a pixel or so past a hard brush's circle.
    @Test func removesHoleIsWhatTheBrushPaints() {
        let canvas = PixelRect(x: 0, y: 0, width: 200, height: 160)
        var brush = PCPaint.BrushSettings()
        (brush.size, brush.hardness, brush.spacing, brush.pressureSize, brush.color) = (40, 1, 0.1, false, SIMD4(1, 1, 1, 1))
        func hole(_ strokes: [[[Double]]]) -> PixelRect { IntelligenceBridge.removeHole(strokes, brush, closeLoops: true, on: canvas).contentBounds }
        let hard = hole([[[60.5, 80.5, 1], [140.5, 80.5, 1]]])
        #expect((41...45).contains(hard.height) && (120...125).contains(hard.width), "\(hard)")
        brush.hardness = 0
        let soft = hole([[[60.5, 80.5, 1], [140.5, 80.5, 1]]])
        #expect((60...70).contains(soft.height), "\(soft)")
        brush.size = 10
        brush.hardness = 1
        let ring = IntelligenceBridge.removeHole([[[60, 40, 1], [140, 40, 1], [140, 120, 1], [60, 120, 1], [60, 42, 1]]], brush, closeLoops: true, on: canvas)
        #expect(ring.rgba(x: 100, y: 80).x == 1, "a closed loop is filled")
    }

    /// An outline whose edges cross too many rows is refused before it is rasterized (photocraft #27518).
    @Test(.timeLimit(.minutes(2))) func aLassoWithTooManyTallEdgesIsRefused() throws {
        let s = Session()
        try s.execute("file.new", ["width": 8, "height": 30_000, "background": "transparent"])
        let pts: JSONValue = .array((0..<6000).map { $0 % 2 == 0 ? [1, 0] : [6, 30_000] })
        let why = message { try s.execute("select.lasso", ["points": pts]) }
        #expect(why.contains("the outline has too many edges over too many rows to rasterize"), "\(why)")
        #expect(s.active!.doc.selection == nil)
        try s.execute("select.lasso", ["points": [[0, 0], [8, 0], [8, 20], [0, 20]]])
        #expect(s.active!.doc.selection?.contentBounds == PixelRect(x: 0, y: 0, width: 8, height: 20))
    }

    /// A `.pcraft` keeps a selection's pixel format, so one with four channels opens; the Magic Wand, the Lasso and the
    /// Quick Selection added one value a pixel to it and crashed (photocraft #25501).
    @Test func selectionToolsAddToAMultiChannelSelectionFromAFile() throws {
        let dir = try ioDir("multi-channel-selection")
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = try session()
        try s.edit("Selection") { doc, _ in
            var sel = Surface(format: .rgba8)
            sel.fill(PixelRect(x: 0, y: 0, width: 10, height: 10), with: [1, 1, 1, 1])
            doc.selection = sel
        }
        let path = dir.appendingPathComponent("sel.pcraft").path
        try FileCommands.saveDoc(s, s.active!.doc, path)
        for (mode, inside) in [("add", Float(1)), ("subtract", 0)] {
            for (cmd, p) in [("select.magicWand", ["x": 40, "y": 30, "tolerance": 10]), ("select.lasso", ["points": [[0, 0], [64, 0], [64, 48], [0, 48]]])]
                as [(String, [String: JSONValue])] {
                let t = Session()
                try t.execute("file.open", ["path": .string(path)])
                #expect(t.active!.doc.selection?.channels == 4)
                try t.execute(cmd, .object(p.merging(["mode": .string(mode)]) { $1 }))
                let sel = t.active!.doc.selection
                #expect((sel?.pixel(x: 5, y: 5)[0] ?? 0) == inside, "\(cmd) \(mode)")
                #expect((sel?.pixel(x: 40, y: 30)[0] ?? 0) == inside, "\(cmd) \(mode)")
            }
        }
    }
}
