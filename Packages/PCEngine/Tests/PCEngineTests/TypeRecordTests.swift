// The type record (`TySh`) of a layer read from a Photoshop file, through the engine's edits
// (photocraft #6129). Beside photocraft's record tests (crates/text/src/tests.rs, ported in
// PCIOTextTests); the reopen-at-the-`Txt2`-frame checks follow photocraft-engine
// (crates/engine-core/src/cmd/transform_cmds/tests.rs), MIT OR Apache-2.0, © ArtCraft Team and the
// PhotoCraft contributors.

import Foundation
import PCDocument
@testable import PCEngine
import PCFoundation
@testable import PCIOText
import PCPSD
import PCRender
import Testing

@Suite struct TypeRecordTests {
    typealias Value = PSDEngineData
    typealias Edit = @Sendable (Session, LayerId) throws -> Void

    // MARK: The file

    /// Style keys the model has no field for, as Photoshop writes them.
    static let styleKeys: [(String, Value)] = [
        ("NoBreak", .bool(true)), ("Language", .int(14)), ("OutlineWidth", .real(2.5)),
        ("StrokeColor", .dict([.init("Type", .int(1)), .init("Values", .array([.real(1), .real(0.25), .real(0.5), .real(0.75)]))])),
    ]
    /// Paragraph keys the model has no field for.
    static let paragraphKeys: [(String, Value)] = [
        ("HyphenatedWordSize", .int(9)), ("PreHyphen", .int(4)), ("PostHyphen", .int(5)), ("ConsecutiveHyphens", .int(3)), ("Zone", .real(48)),
        ("WordSpacing", .array([.real(0.5), .real(1), .real(1.5)])), ("LetterSpacing", .array([.real(-0.1), .real(0), .real(0.25)])),
        ("GlyphSpacing", .array([.real(0.9), .real(1), .real(1.1)])), ("KinsokuOrder", .int(1)), ("EveryLineComposer", .bool(true)),
    ]

    static func layer(_ text: String, at: PCAffine) -> TextLayer {
        var st = CharStyle(fontFamily: "Helvetica Neue", sizePt: 24, color: .rgb(0.2, 0.4, 0.6, 1))
        st.postscriptName = "HelveticaNeue"
        var t = TextLayer(text: text, fontFamily: st.fontFamily, sizePt: st.sizePt)
        t.runs = [TextRun(len: text.utf8.count, style: st)]
        t.paragraphs = [ParagraphRun(len: text.utf8.count, style: ParagraphStyle(align: .center))]
        t.transform = at
        t.syncSummary()
        return t
    }

    /// `t` as Photoshop saves it: a complete record holding `styleKeys` and `paragraphKeys`, drawn
    /// at `bounds` of its text space, text object `index` of the document's `Txt2`.
    static func record(_ t: TextLayer, dpi: Float, bounds: SIMD4<Float>? = nil, index: Int32 = 0) throws -> [UInt8] {
        var tysh = try #require(PSDText.parseTySh(PSDText.buildTySh(t, dpi: dpi, ink: bounds)))
        var e = try #require(PSDText.engineData(tysh.text))
        func edit(_ run: String, _ sheet: String, _ data: String, _ keys: [(String, Value)]) {
            e.update("EngineDict") { $0.update(run) { r in
                r.put("RunArray", .array((r.get("RunArray")?.arr ?? []).map { item in
                    var item = item
                    item.update(sheet) { $0.update(data) { d in for (k, v) in keys { d.put(k, v) } } }
                    return item
                }))
            } }
        }
        edit("StyleRun", "StyleSheet", "StyleSheetData", styleKeys)
        edit("ParagraphRun", "ParagraphSheet", "Properties", paragraphKeys)
        tysh.text.set("EngineData", .rawData(Data(PSDText.engineDataBytes(e))))
        tysh.text.set("TextIndex", .integer(index))
        return PSDText.writeTySh(tysh)
    }

    /// A 200×100 document holding `layers`, saved and opened again as a Photoshop file.
    static func opened(_ layers: [TextLayer], dpi: Float = 72, txt2: [UInt8]? = nil) throws -> (Session, [LayerId]) {
        var d = Document(name: "t", size: PixelSize(width: 200, height: 100), mode: .rgb, depth: .u8)
        d.resolutionDpi = dpi
        for t in layers {
            var t = t
            var c = Surface(format: d.pixelFormat)
            c.fill(PixelRect(x0: 20, y0: 30, x1: 40, y1: 40), with: [1, 0, 0, 1])
            t.cache = c
            d.layers.append(Layer(name: t.text, content: .text(t)))
        }
        if let txt2 { d.metadata.psdGlobalBlocks.append(PSDGlobalBlock(signature: "8BIM", key: "Txt2", data: txt2)) }
        let s = Session()
        _ = s.addDocument(try reopened(d))
        return (s, try #require(s.active?.doc.layers.map(\.id)))
    }

    static func reopened(_ doc: Document) throws -> Document {
        let services = EngineServices()
        return try EngineIO.importFile(name: "t.psd", bytes: try EngineIO.export(doc, as: "t.psd", services: services).bytes, services: services).document
    }

    static func text(_ doc: Document?, _ i: Int = 0) throws -> TextLayer {
        guard let doc, case let .text(t) = doc.layers[i].content else { throw EngineError.other("not a type layer") }
        return t
    }

    // MARK: Checks

    /// The keys of every style and paragraph run of `t`'s record the model has no field for, and
    /// whether Photoshop can open the record.
    static func checkRecord(_ t: TextLayer, _ what: String) throws {
        let raw = try #require(t.psdRaw, "\(what): the record is kept")
        #expect(try PSDTypeTool(bytes: Data(raw)).missingPhotoshopStructures().isEmpty, "\(what): Photoshop can open the record")
        let e = try #require(PSDText.parseTySh(raw).flatMap { PSDText.engineData($0.text) })
        for (run, sheet, data, keys) in [("StyleRun", "StyleSheet", "StyleSheetData", styleKeys), ("ParagraphRun", "ParagraphSheet", "Properties", paragraphKeys)] {
            let runs = try #require(e.at("EngineDict", run, "RunArray")?.arr)
            #expect(!runs.isEmpty)
            for r in runs {
                let d = r.at(sheet, data)
                for (k, v) in keys { #expect(d?.get(k)?.sameValue(v) == true, "\(what): \(run) keeps \(k), got \(String(describing: d?.get(k)))") }
            }
        }
    }

    static func close(_ a: PCAffine, _ b: PCAffine, _ eps: Double = 1e-3) -> Bool { zip(a.m, b.m).allSatisfy { abs($0 - $1) <= eps } }

    /// `back`, reopened from a save of `live`, is the layer `live` is.
    static func checkSame(_ back: TextLayer, _ live: TextLayer, _ what: String) {
        #expect(back.text == live.text && back.shape == live.shape, "\(what)")
        #expect(close(back.transform, live.transform), "\(what): \(live.transform) reopened as \(back.transform)")
        let (a, b) = (back.charRuns(), live.charRuns())
        #expect(a.map(\.len) == b.map(\.len), "\(what)")
        for (x, y) in zip(a, b) {
            #expect(abs(x.style.sizePt - y.style.sizePt) < 0.01, "\(what): \(y.style.sizePt) pt reopened as \(x.style.sizePt)")
            #expect(x.style.tracking == y.style.tracking, "\(what)")
            #expect((0 ..< 4).allSatisfy { abs(x.style.color.c[$0] - y.style.color.c[$0]) < 0.01 }, "\(what): \(y.style.color) reopened as \(x.style.color)")
        }
        #expect(back.paragraphRuns().map(\.style.align) == live.paragraphRuns().map(\.style.align), "\(what)")
    }

    // MARK: Tests

    /// Every edit that changes a type layer: its name and what it runs.
    static let edits: [(String, Edit)] = [
        ("edit text", { try $0.execute("type.edit", ["layer": .id($1), "text": "Goodbye"]) }),
        ("replace characters", { try $0.execute("type.edit", ["layer": .id($1), "replace": ["start": 1, "end": 3, "text": "u"]]) }),
        ("style a range", { try $0.execute("type.setStyle", ["layer": .id($1), "range": [1, 3], "size": 30, "tracking": 50]) }),
        ("move in the type tool", { try $0.execute("type.edit", ["layer": .id($1), "move": [7, 9]]) }),
        ("move", { try $0.execute("layer.translate", ["layer": .id($1), "dx": 12, "dy": -5]) }),
        ("move in the Move tool's preview", { s, id in try s.edit("Move") { doc, _ in doc = try LayerMulti.moved(doc, [id], 12, -5) } }),
        ("free transform", { try $0.execute("edit.transform", ["layer": .id($1), "matrix": [0, 2, -2, 0, 90, 10]]) }),
        ("rotate the image", { s, _ in try s.execute("image.rotation.arbitrary", ["angle": 30]) }),
        ("flip the image", { s, _ in try s.execute("image.imageRotation.flipCanvasHorizontal") }),
        ("resize the image", { s, _ in try s.execute("image.imageSize", ["width": 100, "height": 50]) }),
        ("resize the image at another resolution", { s, _ in try s.execute("image.imageSize", ["width": 400, "height": 200, "resolution": 144]) }),
        ("change the resolution, then transform", { s, id in
            try s.execute("image.imageSize", ["resolution": 300, "resample": "none"])
            try s.execute("edit.transform", ["layer": .id(id), "matrix": [1, 0, 0, 1, 5, 5]])
        }),
        ("crop", { s, _ in try s.execute("image.crop", ["x": 10, "y": 5, "width": 150, "height": 90]) }),
        ("convert to CMYK", { s, _ in try s.execute("image.mode.cmyk") }),
        ("shift into a smart object's contents", { s, id in
            _ = try s.edit("Shift") { doc, _ in doc.updateLayer(id) { SmartCommands.shiftLayer(&$0, -12, 5) } }
        }),
        ("apply a data set", { s, id in
            try s.execute("image.variables.define", ["defs": [["name": "headline", "layer": .id(id), "type": "textReplacement"]]])
            try s.execute("image.variables.dataSets", ["dataSets": [["name": "row", "values": [["variable": "headline", "kind": "text", "value": "BYE"]]]]])
            try s.execute("image.applyDataSet", ["name": "row"])
        }),
        ("find and replace", { s, _ in try s.execute("edit.findAndReplaceText", ["find": "ell", "replace": "ipp"]) }),
    ]

    /// #6129: an edit or a move of a type layer keeps what its Photoshop record holds beyond the
    /// model (no-break, language, stroke, spacing, hyphenation limits…), and the record a save
    /// writes still says what the layer shows.
    @Test(arguments: [Float(72), 144], [TextShape.point, .box(.init(x: 0, y: 0, width: 120, height: 60))])
    func editsKeepWhatThePhotoshopRecordHolds(_ dpi: Float, _ shape: TextShape) throws {
        for (name, run) in Self.edits {
            var t = Self.layer("Hello", at: .translate(60, 50))
            t.shape = shape
            t.psdRaw = try Self.record(t, dpi: dpi)
            let (s, ids) = try Self.opened([t], dpi: dpi)
            try Self.checkRecord(try Self.text(s.active?.doc), "opened")
            let before = try Self.text(s.active?.doc)
            do { try run(s, ids[0]) } catch { Issue.record("\(name): \(error)"); continue }
            let live = try Self.text(s.active?.doc)
            var (a, b) = (before, live)
            (a.cache, b.cache, a.psdRaw, b.psdRaw) = (nil, nil, nil, nil)
            #expect(a != b || live.cache != before.cache, "\(name) changes the layer")
            let back = try Self.text(try Self.reopened(try #require(s.active?.doc)))
            do { try Self.checkRecord(back, "\(name) at \(dpi) ppi") } catch { Issue.record("\(name): \(error)") }
            Self.checkSame(back, live, "\(name) at \(dpi) ppi")
        }
    }

    // MARK: The `Txt2` frame

    /// A `Txt2` as recent Photoshop writes it (#1317): text object i of `texts` in frame i, whose
    /// anchor is the text-space `points[i]` and whose matrix is `matrix`.
    static func txt2(_ texts: [String], _ points: [(Double, Double)], _ matrix: [Double]) -> [UInt8] {
        let m = matrix.map { String(format: "%.5f", $0) }.joined(separator: " ")
        var v = Array("\n\n/98 << /0 14 >> /0 << /8 << /0 [ ".utf8)
        for p in points { v += Array(String(format: "<< /0 << /0 [ %.5f %.5f ] /2 << /2 [ \(m) ] >> >> >> ", p.0, p.1).utf8) }
        v += Array("] >> >> /1 << /1 [ ".utf8)
        for (i, text) in texts.enumerated() {
            v += Array("<< /0 << /0 (".utf8) + [0xFE, 0xFF] + (text + "\r").utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
            v += Array(") /6 << /0 [ << /0 << /0 << /0 (\u{fe}\u{ff}) /6 << /0 0 /11 1 >> >> >> /1 \(text.utf16.count + 1) >> ] >> >> /1 << /2 [ << /6 [ << /10 \(i) >> ] >> ] >> >> ".utf8)
        }
        return v + Array("] >>".utf8)
    }

    /// Two type layers whose records say (-1000, -2000) and whose anchor (100, 50) only the
    /// `Txt2` frame holds, opened.
    static func framed() throws -> (Session, [LayerId]) {
        let layers = try ["Hello", "World"].enumerated().map { i, text in
            var t = layer(text, at: .translate(-1000, -2000))
            t.psdRaw = try record(t, dpi: 72, bounds: SIMD4(1100, 1980, 1160, 2050), index: Int32(i))
            return t
        }
        let (s, ids) = try opened(layers, txt2: txt2(["Hello", "World"], [(1000, 2100), (1000, 2100)], [1, 0, 0, 1, 100, -50]))
        for i in 0 ..< 2 {
            let t = try text(s.active?.doc, i)
            #expect(close(t.transform, .translate(100, 50)), "opened at the frame's anchor: \(t.transform)")
            let raw = try #require(t.psdRaw.flatMap(PSDText.parseTySh))
            #expect(raw.transform.m == [1, 0, 0, 1, -1000, -2000], "the record has its own transform")
        }
        return (s, ids)
    }

    /// The edits of the first framed layer and where its anchor then is.
    static let framedEdits: [(String, PCAffine, Edit)] = [
        ("untouched", .translate(100, 50), { _, _ in }),
        ("edit text", .translate(100, 50), { try $0.execute("type.edit", ["layer": .id($1), "text": "Goodbye"]) }),
        ("style only", .translate(100, 50), { try $0.execute("type.setStyle", ["layer": .id($1), "size": 30]) }),
        ("move", .translate(125, 55), { try $0.execute("layer.translate", ["layer": .id($1), "dx": 25, "dy": 5]) }),
        ("move in the Move tool's preview", .translate(125, 55), { s, id in try s.edit("Move") { doc, _ in doc = try LayerMulti.moved(doc, [id], 25, 5) } }),
        ("free transform", PCAffine(m: [2, 0, 0, 2, 190, 90]), { try $0.execute("edit.transform", ["layer": .id($1), "matrix": [2, 0, 0, 2, -10, -10]]) }),
        ("move, then edit text", .translate(125, 55), {
            try $0.execute("layer.translate", ["layer": .id($1), "dx": 25, "dy": 5])
            try $0.execute("type.edit", ["layer": .id($1), "text": "Goodbye"])
        }),
        ("edit text, then move", .translate(125, 55), {
            try $0.execute("type.edit", ["layer": .id($1), "text": "Goodbye"])
            try $0.execute("layer.translate", ["layer": .id($1), "dx": 25, "dy": 5])
        }),
        ("style only, then move", .translate(125, 55), {
            try $0.execute("type.setStyle", ["layer": .id($1), "size": 30])
            try $0.execute("layer.translate", ["layer": .id($1), "dx": 25, "dy": 5])
        }),
    ]

    /// #6129, #7278: a type layer whose anchor is only in its `Txt2` frame reopens where it is after
    /// an edit or a move: the frame is neither lost nor applied twice, for that layer and for the
    /// one beside it, edited or not.
    @Test func aLayerWithATxt2FrameReopensWhereItIs() throws {
        for (name, at, run) in Self.framedEdits {
            for (other, edit) in [("untouched", false), ("edited", true)] {
                let (s, ids) = try Self.framed()
                try run(s, ids[0])
                if edit { try s.execute("type.edit", ["layer": .id(ids[1]), "text": "Everyone"]) }
                let doc = try #require(s.active?.doc)
                let live = try Self.text(doc)
                #expect(Self.close(live.transform, at), "\(name): \(live.transform)")
                let back = try Self.reopened(doc)
                for i in 0 ..< 2 {
                    let what = "\(name), the other \(other), layer \(i)"
                    let t = try Self.text(back, i)
                    #expect(Self.close(t.transform, i == 0 ? at : .translate(100, 50)), "\(what): reopened at \(t.transform)")
                    #expect(t.text == (try Self.text(doc, i).text), "\(what)")
                    do { try Self.checkRecord(t, what) } catch { Issue.record("\(what): \(error)") }
                }
            }
        }
    }

    /// #6129: nor is it applied twice to type whose lines an indent moves off its anchor, past the
    /// place the frame gave it.
    @Test func anIndentedLayerDoesNotTakeItsTxt2FrameTwice() throws {
        var t = Self.layer("Hello", at: .translate(60, 50))
        t.paragraphs = [ParagraphRun(len: 5, style: ParagraphStyle(align: .left))]
        t.psdRaw = try Self.record(t, dpi: 72, bounds: SIMD4(38, -20, 98, 5))
        let (s, ids) = try Self.opened([t], txt2: Self.txt2(["Hello"], [(40, 0)], [1, 0, 0, 1, 0, 0]))
        #expect(Self.close(try Self.text(s.active?.doc).transform, .translate(100, 50)), "opened at the frame's anchor")
        try s.execute("type.setStyle", ["layer": .id(ids[0]), "startIndent": 36])
        let doc = try #require(s.active?.doc)
        let back = try Self.reopened(doc)
        #expect(!Self.hasTxt2(back))
        let at = try Self.text(back).transform
        #expect(Self.close(at, .translate(100, 50)), "reopened at \(at)")
    }

    // MARK: The `Txt2` styles

    static func hasTxt2(_ d: Document) -> Bool { d.metadata.psdGlobalBlocks.contains { $0.key == "Txt2" } }

    /// Edits of a type layer that leave its text as it is, and whether they change its styles.
    static let styleEdits: [(String, Bool, Edit)] = [
        ("untouched", false, { _, _ in }),
        ("move", false, { try $0.execute("layer.translate", ["layer": .id($1), "dx": 12, "dy": -5]) }),
        ("free transform", false, { try $0.execute("edit.transform", ["layer": .id($1), "matrix": [2, 0, 0, 2, -10, -10]]) }),
        ("rebuilt as it is", false, { s, id in
            try s.edit("Refresh") { doc, _ in
                let snapshot = doc
                doc.updateLayer(id) { l in l.withText { TypeCommands.refresh(snapshot, &$0) } }
            }
        }),
        ("size", true, { try $0.execute("type.setStyle", ["layer": .id($1), "size": 30]) }),
        ("tracking of a range", true, { try $0.execute("type.setStyle", ["layer": .id($1), "range": [1, 3], "tracking": 50]) }),
        ("colour", true, { try $0.execute("type.setStyle", ["layer": .id($1), "color": "#ff0000"]) }),
        ("alignment", true, { try $0.execute("type.setStyle", ["layer": .id($1), "align": "right"]) }),
        ("convert to CMYK", true, { s, _ in try s.execute("image.mode.cmyk") }),
    ]

    /// Photoshop takes a layer's styles from the document's `Txt2` over its record (measured with 28.1), so a `Txt2` read
    /// before a style was changed isn't written: the text is the same, the size in it isn't. It stays while no style
    /// changed, and comes back with an undo. A save as `.pcraft` in between makes no difference.
    @Test func aStyleEditDoesNotLeaveAStaleTxt2() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("txt2-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for (name, changes, run) in Self.styleEdits {
            var t = Self.layer("Hello", at: .translate(60, 50))
            t.psdRaw = try Self.record(t, dpi: 72)
            let (s, ids) = try Self.opened([t], txt2: Self.txt2(["Hello"], [(0, 0)], [1, 0, 0, 1, 60, 50]))
            #expect(Self.hasTxt2(try Self.reopened(try #require(s.active?.doc))), "an unedited file keeps its Txt2")
            try run(s, ids[0])
            let doc = try #require(s.active?.doc)
            let back = try Self.reopened(doc)
            #expect(Self.hasTxt2(back) == !changes, "\(name)")
            Self.checkSame(try Self.text(back), try Self.text(doc), name)

            let services = EngineServices()
            let native = try EngineIO.export(doc, as: "t.pcraft", services: services).bytes
            let again = try EngineIO.importFile(name: "t.pcraft", bytes: native, services: services).document
            #expect(Self.hasTxt2(try Self.reopened(again)) == !changes, "\(name), through .pcraft")
            guard changes else { continue }
            try s.execute("edit.undo")
            #expect(Self.hasTxt2(try Self.reopened(try #require(s.active?.doc))), "\(name), undone")
        }
    }
}
