// Port of photocraft-engine -paint (crates/engine-paint/src/cmd/redeye_cmds.rs `mod tests`, redeye_neutral_result_tests.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.

import Foundation
import PCDocument
@testable import PCEngine
import PCFoundation
import PCPaint
import Testing

@Suite struct RedEyeTests {
    func session(_ w: Int, _ h: Int, _ depth: Int, _ mode: String) throws -> Session {
        let s = Session()
        try s.execute("file.new", ["width": .int(w), "height": .int(h), "depth": .int(depth), "mode": .string(mode)])
        return s
    }

    func rgba(_ s: Session, _ x: Int32, _ y: Int32) -> SIMD4<Float> {
        guard let d = s.active, let id = d.activeLayer, let surf = d.doc.layer(id)?.surface else { return .zero }
        return surf.rgba(x: x, y: y)
    }

    func paintLayer(_ s: Session, _ f: (Int32, Int32) -> SIMD4<Float>) throws {
        try s.edit("setup") { doc, active in
            let b = doc.bounds
            guard let id = active else { return }
            _ = doc.withRaster(of: id) { surf in
                let fmt = surf.format
                var data: [Float] = []
                for y in b.y0..<b.y1 { for x in b.x0..<b.x1 { data += fromRGBA(fmt, f(x, y)) } }
                surf.writeRegion(b, data)
            }
        }
    }

    func redDisc(_ cx: Int32, _ cy: Int32, _ r: Int32) -> (Int32, Int32) -> SIMD4<Float> {
        { x, y in
            let d = hypot(Float(x - cx), Float(y - cy))
            if d <= 1.2 { return SIMD4(1, 1, 1, 1) }
            if d <= Float(r) { return SIMD4(0.95, 0.10, 0.10, 1) }
            return SIMD4(0.38, 0.28, 0.16, 1)
        }
    }

    @Test func redEyeCorrectsADiscAtEveryDepthAndUndoes() throws {
        for depth in [8, 16, 32] {
            let s = try session(64, 64, depth, "rgb")
            try paintLayer(s, redDisc(32, 32, 8))
            let before = rgba(s, 32, 26)
            #expect(before.x > 0.8, "setup \(before)")
            let r = try s.execute("paint.redEye", ["x": 32, "y": 32])
            #expect((r["pixels"]?.intValue ?? 0) > 0, "\(r)")
            let after = rgba(s, 32, 26)
            #expect(after.x < before.x - 0.2, "depth \(depth): \(after) vs \(before)")
            let catchlight = rgba(s, 32, 32)
            #expect(catchlight.x >= 0.9 && catchlight.y >= 0.9, "catchlight \(catchlight)")
            #expect(s.undo())
            let restored = rgba(s, 32, 26)
            for c in 0..<3 { #expect(abs(restored[c] - before[c]) < 0.02, "undo depth \(depth)") }
            #expect(s.redo())
            let redone = rgba(s, 32, 26)
            for c in 0..<3 { #expect(abs(redone[c] - after[c]) < 0.02, "redo depth \(depth)") }
        }
    }

    @Test func missAndBadParamsAreErrors() throws {
        let s = try session(32, 32, 8, "rgb")
        try paintLayer(s) { _, _ in SIMD4(0.1, 0.2, 0.8, 1) }
        #expect(throws: EngineError.other(RedEyeCommands.miss)) { try s.execute("paint.redEye", ["x": 16, "y": 16]) }
        let bad: [JSONValue] = [
            [:], ["x": nil, "y": 1], ["points": .array((0..<65).map { [.int($0), 0] })], ["x": "nope", "y": 1], ["points": []],
        ]
        for p in bad { #expect(throws: EngineError.self, "\(p)") { try s.execute("paint.redEye", p) } }
        do {
            try s.execute("paint.redEye", ["x": 8, "y": 8, "pupilSize": 10_000.0])
            Issue.record("window cap")
        } catch {
            #expect(String(describing: error).contains("512"), "window cap")
        }
        _ = try? s.execute("paint.redEye", ["x": 8, "y": 8, "pupilSize": 0])
        _ = try? s.execute("paint.redEye", ["x": 8, "y": 8, "pupilSize": 101])
        let t = try session(64, 64, 8, "rgb")
        try paintLayer(t, redDisc(32, 32, 8))
        #expect(throws: Never.self, "pupilSize 0 clamps") { try t.execute("paint.redEye", ["x": 32, "y": 32, "pupilSize": 0]) }
        #expect(t.undo())
        #expect(throws: Never.self, "pupilSize 101 clamps") { try t.execute("paint.redEye", ["x": 32, "y": 32, "pupilSize": 101]) }
    }

    /// The type-layer half of photocraft's test needs `type.create` (another module): a shape
    /// layer stands in.
    @Test func disabledWithoutAPaintableTarget() throws {
        #expect(!Session().isEnabled("paint.redEye"))
        let s = try session(32, 32, 8, "rgb")
        #expect(s.isEnabled("paint.redEye"))
        try s.execute("layer.setProps", ["locks": ["pixels": true]])
        #expect(!s.isEnabled("paint.redEye"), "locked pixels disable the tool")
        do {
            try s.execute("paint.redEye", ["x": 8, "y": 8])
            Issue.record("locked layer")
        } catch {
            #expect(String(describing: error).lowercased().contains("locked"), "\(error)")
        }
    }

    @Test func severalPointsAreOneHistoryStep() throws {
        let s = try session(80, 40, 8, "rgb")
        try paintLayer(s) { x, y in
            (abs(x - 20) <= 6 && abs(y - 20) <= 6) || (abs(x - 60) <= 6 && abs(y - 20) <= 6) ? SIMD4(0.95, 0.1, 0.1, 1) : SIMD4(0.2, 0.2, 0.2, 1)
        }
        let past = s.active!.history.pastCount
        try s.execute("paint.redEye", ["points": [[20, 20], [60, 20]]])
        #expect(s.active!.history.pastCount == past + 1)
        #expect(rgba(s, 20, 20).x < 0.7)
        #expect(rgba(s, 60, 20).x < 0.7)
    }

    @Test func cmykDocumentKeepsUntouchedPixelsBitExact() throws {
        let s = try session(64, 64, 8, "cmyk")
        #expect(s.active!.doc.pixelFormat.mode == .cmyk)
        // Rich black (all four inks) around the eye: a naive RGBA round trip regenerates K.
        let disc = redDisc(32, 32, 8)
        try s.edit("setup") { doc, active in
            let b = doc.bounds
            _ = doc.withRaster(of: active!) { surf in
                let fmt = surf.format, n = fmt.channels
                var data: [Float] = []
                for y in b.y0..<b.y1 {
                    for x in b.x0..<b.x1 {
                        if abs(x - 32) <= 10 && abs(y - 32) <= 10 {
                            data += fromRGBA(fmt, disc(x, y))
                        } else {
                            var px: [Float] = [0.6, 0.5, 0.5, 0.7]
                            while px.count < n { px.append(1) }
                            data += px.prefix(n)
                        }
                    }
                }
                surf.writeRegion(b, data)
            }
        }
        func raw(_ x: Int32, _ y: Int32) -> [Float] {
            s.active!.doc.layer(s.active!.activeLayer!)!.surface!.readRegion(PixelRect(x0: x, y0: y, x1: x + 1, y1: y + 1))
        }
        let probes: [(Int32, Int32)] = [(32, 18), (2, 2), (50, 40)]
        let before = probes.map { raw($0.0, $0.1) }
        let r = try s.execute("paint.redEye", ["x": 32, "y": 32])
        #expect((r["pixels"]?.intValue ?? 0) > 0, "\(r)")
        for (i, p) in probes.enumerated() { #expect(raw(p.0, p.1) == before[i], "untouched CMYK pixel \(p) inside the window changed") }
        #expect(rgba(s, 32, 26).x < 0.7, "pupil corrected")
    }

    @Test func grayDocumentMisses() throws {
        let s = try session(24, 24, 16, "gray")
        try paintLayer(s) { _, _ in SIMD4(0.5, 0.5, 0.5, 1) }
        #expect(s.active!.doc.pixelFormat.mode == .grayscale)
        #expect(throws: EngineError.self) { try s.execute("paint.redEye", ["x": 12, "y": 12]) }
    }
}

/// photocraft #12567: a click turns the pupil dark and neutral, darkest in the middle, on the issue's
/// test document, at 8, 16 and 32 bit and in Lab (read back in RGB).
@Suite struct RedEyeResultTests {
    /// Eye A row y = 200 at Pupil 50 / Darken 50 in the reference (`x`, R, G, B).
    static let row5050: [(Int32, SIMD3<Int>)] = [
        (182, [70, 64, 64]), (186, [55, 49, 49]), (190, [37, 34, 35]), (194, [25, 24, 24]), (198, [20, 20, 20]),
        (202, [22, 21, 21]), (206, [30, 29, 29]), (210, [45, 42, 42]), (214, [64, 54, 54]),
    ]

    /// Every mode and depth the reference gives the same values in.
    static let cases: [(ColorMode, SampleType)] = [(.rgb, .u8), (.rgb, .u16), (.rgb, .f32), (.lab, .u8), (.lab, .u16)]

    static func inDisc(_ x: Int32, _ y: Int32, _ cx: Float, _ cy: Float, _ r: Float) -> Bool { hypotf(Float(x) + 0.5 - cx, Float(y) + 0.5 - cy) <= r }

    /// A `w` × `h` document whose only layer shows `px` (8-bit RGB) over `area`, `fill` elsewhere.
    static func session(_ w: Int, _ h: Int, _ mode: ColorMode, _ depth: SampleType, fill: SIMD3<Float>, _ area: PixelRect = .empty,
                        _ px: (Int32, Int32) -> SIMD3<Float> = { _, _ in .zero }) throws -> Session {
        let f = fill / 255
        var doc = Document.withBackground(name: "t", size: PixelSize(width: w, height: h), mode: mode, depth: depth, fill: .rgb(f.x, f.y, f.z))
        let id = try #require(doc.layers.first?.id)
        if !area.isEmpty {
            doc.withRaster(of: id) { surf in
                let fmt = surf.format
                var data: [Float] = []
                for y in area.y0..<area.y1 { for x in area.x0..<area.x1 { data += fromRGBA(fmt, SIMD4(px(x, y) / 255, 1)) } }
                surf.writeRegion(area, data)
            }
        }
        let s = Session()
        _ = s.addDocument(doc)
        return s
    }

    /// An eye centred on `c`: white r = 40, `pupil` r = 18, on skin 200, 150, 120, and a 4 × 4
    /// highlight up and right of the centre.
    static func eye(_ c: Int32, _ pupil: SIMD3<Float>) -> (Int32, Int32) -> SIMD3<Float> {
        { x, y in
            if (c + 4..<c + 8).contains(x) && (c - 8..<c - 4).contains(y) { return SIMD3(255, 255, 255) }
            return inDisc(x, y, Float(c), Float(c), 18) ? pupil : inDisc(x, y, Float(c), Float(c), 40) ? SIMD3(255, 255, 255) : skin
        }
    }

    static let skin = SIMD3<Float>(200, 150, 120), red = SIMD3<Float>(210, 40, 40)

    /// The issue's 800 × 600 document with Eye A at (200, 200).
    static func eyeA(_ mode: ColorMode, _ depth: SampleType, pupil: SIMD3<Float> = red) throws -> Session {
        try session(800, 600, mode, depth, fill: skin, PixelRect(x: 160, y: 160, width: 80, height: 80), eye(200, pupil))
    }

    /// Layer pixels read back as 8-bit RGB.
    static func rgb8(_ s: Session, _ r: PixelRect) throws -> [SIMD3<Int>] {
        let d = try #require(s.active)
        let surf = try #require(d.activeLayer.flatMap { d.doc.layer($0) }?.surface)
        return surf.readRGBA(r).map { p in SIMD3((0..<3).map { Int((min(max(p[$0], 0), 1) * 255).rounded()) }) }
    }

    static func rgb8(_ s: Session, _ x: Int32, _ y: Int32) throws -> SIMD3<Int> {
        try #require(rgb8(s, PixelRect(x0: x, y0: y, x1: x + 1, y1: y + 1)).first)
    }

    static let area = PixelRect(x: 160, y: 160, width: 80, height: 80)

    static func near(_ a: SIMD3<Int>, _ b: SIMD3<Int>, _ tol: Int) -> Bool { (0..<3).allSatisfy { abs(a[$0] - b[$0]) <= tol } }
    static func neutral(_ p: SIMD3<Int>) -> Bool { abs(p.x - p.y) <= 10 && abs(p.x - p.z) <= 10 }

    @Test(arguments: cases) func eyeATurnsDarkAndNeutral(_ mode: ColorMode, _ depth: SampleType) throws {
        let s = try Self.eyeA(mode, depth)
        let before = try Self.rgb8(s, Self.area)
        let r = try s.execute("paint.redEye", ["x": 200, "y": 200, "pupilSize": 50, "darken": 50])
        #expect((r["pixels"]?.intValue ?? 0) > 900, "\(r)")
        for (x, want) in Self.row5050 {
            let got = try Self.rgb8(s, x, 200)
            #expect(Self.near(got, want, 15), "x \(x) \(got) vs reference \(want)")
        }
        let centre = try Self.rgb8(s, 199, 200)
        #expect(centre.max() <= 30, "centre \(centre)")
        let changed = zip(before, try Self.rgb8(s, Self.area)).filter { !Self.near($0, $1, 1) }
        #expect(changed.allSatisfy { Self.neutral($0.1) }, "a changed pixel is not neutral")
        #expect(!changed.contains { $0.0.min() >= 240 }, "the white sclera or the highlight changed")
        #expect(!changed.contains { Self.near($0.0, [200, 150, 120], 2) }, "the skin changed")
        // A second click moves nothing by more than 5.
        let once = try Self.rgb8(s, Self.area)
        _ = try? s.execute("paint.redEye", ["x": 200, "y": 200])
        #expect(zip(once, try Self.rgb8(s, Self.area)).allSatisfy { Self.near($0, $1, 5) }, "second click")
    }

    @Test func anOrangePupilTurnsNeutralGrey() throws {
        for (mode, depth) in Self.cases {
            let s = try Self.eyeA(mode, depth, pupil: SIMD3(230, 120, 60))
            try s.execute("paint.redEye", ["x": 200, "y": 200])
            let c = try Self.rgb8(s, 200, 200)
            #expect(Self.neutral(c) && Self.near(c, [70, 69, 69], 15), "\(mode) \(depth): centre \(c)")
        }
    }

    @Test func pupilSizeAndDarkenChangeTheWholePupilAndKeepTheReferenceOrder() throws {
        func centre(_ pupil: Int, _ darken: Int) throws -> Int {
            let s = try Self.eyeA(.rgb, .u8)
            try s.execute("paint.redEye", ["x": 200, "y": 200, "pupilSize": .int(pupil), "darken": .int(darken)])
            let px = try Self.rgb8(s, Self.area)
            let tinted = px.indices.filter { i in Self.inDisc(Int32(160 + i % 80), Int32(160 + i / 80), 200, 200, 17) && !Self.neutral(px[i]) }
            #expect(tinted.isEmpty, "\(pupil)/\(darken): \(tinted.count) pupil pixels keep their red")
            return px[40 * 80 + 39].x
        }
        let p1 = try centre(1, 50), p50 = try centre(50, 50), p100 = try centre(100, 50)
        #expect(p100 < p50 && p50 < p1, "Pupil 1 → \(p1), 50 → \(p50), 100 → \(p100)")
        let d1 = try centre(50, 1), d100 = try centre(50, 100)
        #expect(abs(d1 - 68) <= 15 && d100 <= 15, "Darken 1 centre \(d1), 100 centre \(d100)")
    }

    /// The search reaches ⅛ of the document's shorter side whatever the Pupil Size (photocraft #12568):
    /// from beside the eye (30 px from the pupil's centre) in a document of 800 × 600.
    @Test func aClickBesideTheEyeFindsThePupilAtEveryPupilSize() throws {
        for pupil in [1, 50, 100] {
            let s = try Self.eyeA(.rgb, .u8)
            try s.execute("paint.redEye", ["x": 230, "y": 200, "pupilSize": .int(pupil)])
            let c = try Self.rgb8(s, 199, 200)
            #expect(Self.neutral(c) && c.x < 100, "Pupil \(pupil): \(c)")
        }
    }

    /// The read window is clipped to the 64 × 64 canvas, so the click is a miss, not a pupil.
    @Test func aClickOnSkinFillingASmallCanvasLeavesItAlone() throws {
        let s = try Self.session(64, 64, .rgb, .u8, fill: Self.skin)
        #expect(throws: EngineError.other(RedEyeCommands.miss)) { try s.execute("paint.redEye", ["x": 32, "y": 32]) }
        #expect(try Self.rgb8(s, PixelRect(x: 0, y: 0, width: 64, height: 64)).allSatisfy { $0 == [200, 150, 120] })
    }

    /// Plain skin only loses some of its colour around the click, fading out to the search's edge; it
    /// used to turn grey.
    @Test func aClickOnPlainSkinOnlySoftensIt() throws {
        let s = try Self.session(800, 600, .rgb, .u8, fill: Self.skin)
        try s.execute("paint.redEye", ["x": 400, "y": 300])
        let row = try Self.rgb8(s, PixelRect(x: 300, y: 300, width: 200, height: 1))
        #expect(Self.near(row[100], [170, 159, 152], 3), "the click \(row[100])")
        #expect(row[24] == [200, 150, 120] && row[176] == [200, 150, 120], "past the search")
        #expect((1..<200).allSatisfy { Self.near(row[$0], row[$0 - 1], 6) }, "no step")
    }

    /// Darken 0 changes nothing, and neither does a click on a clear pixel beside a pupil.
    @Test func darkenZeroAndAClickOnNothingChangeNothing() throws {
        let s = try Self.eyeA(.rgb, .u8)
        #expect(throws: EngineError.other(RedEyeCommands.miss)) { try s.execute("paint.redEye", ["x": 200, "y": 200, "darken": 0]) }
        for depth in [SampleType.u8, .u16, .f32] {
            // Pixels erased to zero alpha keep their red and reach the edge of the canvas. They are not
            // visible, so they do not join the pupil's region, and the opaque pupil is corrected.
            var doc = Document(name: "t", size: PixelSize(width: 64, height: 64), mode: .rgb, depth: depth)
            var l = Layer.raster("Eye", format: doc.pixelFormat)
            let b = doc.bounds
            l.withRaster { surf in
                var data: [Float] = []
                for y in b.y0..<b.y1 { for x in b.x0..<b.x1 { data += [0.95, 0.10, 0.10, hypotf(Float(x - 32), Float(y - 32)) <= 8 ? 1 : 0] } }
                surf.writeRegion(b, data)
            }
            doc.layers = [l]
            let s = Session()
            _ = s.addDocument(doc)
            #expect(throws: EngineError.other(RedEyeCommands.miss), "\(depth): a clear pixel") { try s.execute("paint.redEye", ["x": 41, "y": 32]) }
            let r = try s.execute("paint.redEye", ["x": 32, "y": 32])
            #expect((r["pixels"]?.intValue ?? 0) > 0, "\(depth): \(r)")
            let p = try Self.rgb8(s, 32, 32)
            #expect(Self.neutral(p) && p.x < 120, "\(depth): pupil \(p)")
            let edge = try #require(s.active?.doc.layers.first?.surface).rgba(x: 0, y: 0)
            #expect(edge.w == 0 && edge.x > 0.9, "\(depth): erased pixel \(edge)")
        }
    }
}
