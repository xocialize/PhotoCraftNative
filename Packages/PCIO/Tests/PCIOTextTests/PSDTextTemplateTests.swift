// What a rebuilt `TySh` keeps from the file's (photocraft #6129): the keys of its runs the model has
// no field for, and its fonts' metadata.
// Port of photocraft-text's tests of them (crates/text/src/tests.rs), MIT OR Apache-2.0,
// © ArtCraft Team and the PhotoCraft contributors. The port's model has no word spacing, so the
// file's is kept where photocraft writes its model's; and a template must be Photoshop-complete, so
// malformed run lengths go to `buildEngineData` directly.

import Foundation
import PCDocument
import PCFoundation
import PCPSD
import Testing
@testable import PCIOText

@Suite struct PSDTextTemplateTests {
    // MARK: Helpers

    /// `layer` whose `TySh` EngineData is `edit`ed from what `layer` builds, as a file would hold it.
    func withEngineData(_ layer: TextLayer, _ edit: (inout E) -> Void) throws -> TextLayer {
        var tysh = try #require(PSDText.parseTySh(build(layer)))
        var e = try #require(PSDText.engineData(tysh.text))
        edit(&e)
        tysh.text.set("EngineData", .rawData(Data(PSDText.engineDataBytes(e))))
        var out = layer
        out.psdRaw = PSDText.writeTySh(tysh)
        return out
    }

    /// The EngineData `layer` rebuilds, in a record Photoshop can still open.
    func rebuilt(_ layer: TextLayer) throws -> E {
        let raw = build(layer)
        #expect(try PSDTypeTool(bytes: Data(raw)).missingPhotoshopStructures().isEmpty, "the record stays Photoshop-complete")
        return try #require(PSDText.parseTySh(raw).flatMap { PSDText.engineData($0.text) })
    }

    /// Runs `body` on the data of every `run` ("StyleRun", "ParagraphRun") of `e`.
    func editRuns(_ e: inout E, _ run: String, _ body: (Int, inout E) -> Void) {
        let (sheet, data) = run == "StyleRun" ? ("StyleSheet", "StyleSheetData") : ("ParagraphSheet", "Properties")
        var runs = e.at("EngineDict", run, "RunArray")?.arr ?? []
        for i in runs.indices { runs[i].update(sheet) { $0.update(data) { body(i, &$0) } } }
        e.update("EngineDict") { $0.update(run) { $0.put("RunArray", .array(runs)) } }
    }

    func runs(_ e: E, _ run: String) -> [E] {
        let (sheet, data) = run == "StyleRun" ? ("StyleSheet", "StyleSheetData") : ("ParagraphSheet", "Properties")
        return (e.at("EngineDict", run, "RunArray")?.arr ?? []).compactMap { $0.at(sheet, data) }
    }

    func paragraphs(_ aligns: [(Int, TextAlign)]) -> [ParagraphRun] {
        aligns.map { ParagraphRun(len: $0.0, style: ParagraphStyle(align: $0.1)) }
    }

    func sized(_ runs: [(Int, Float)]) -> [TextRun] { runs.map { TextRun(len: $0.0, style: charStyle(family: "Inter", size: $0.1)) } }

    // MARK: Runs

    /// #6129: an edit rebuilds the paragraph runs from the model, which has no spacing, kinsoku
    /// order, composer or leading type. Each paragraph keeps the file's values for those, while
    /// the keys the model holds take the edited values.
    @Test func rebuildKeepsParagraphKeysTheModelDoesNotHold() throws {
        var source = point("One\nTwo", 20)
        source.paragraphs = paragraphs([(4, .right), (3, .left)])
        var edited = try withEngineData(source) { e in
            editRuns(&e, "ParagraphRun") { i, p in
                p.put("WordSpacing", .array([.real(0.5), .real(1), .real(1.5)]))
                p.put("KinsokuOrder", .int(30 + Int64(i)))
                p.put("EveryLineComposer", .bool(true))
                p.put("LeadingType", .int(1))
            }
        }
        // The edit: new words, and the first paragraph centred.
        edited.text = "Uno\nDos"
        edited.paragraphs = paragraphs([(4, .center), (3, .left)])
        let props = runs(try rebuilt(edited), "ParagraphRun")
        #expect(props.count == 2)
        for (i, p) in props.enumerated() {
            #expect(p.get("KinsokuOrder")?.i64 == 30 + Int64(i), "paragraph \(i) keeps its own kinsoku order")
            #expect(p.get("LeadingType")?.i64 == 1)
            #expect(p.get("EveryLineComposer")?.flag == true)
            #expect(arrF(p.get("WordSpacing")) == [0.5, 1, 1.5])
        }
        #expect(props.map { $0.get("Justification")?.i64 } == [2, 0], "the edited alignment is written")
    }

    /// #6129: the kept keys follow their text when an edit changes its length, not the offset
    /// where the paragraph or style run now starts.
    @Test func rebuildKeepsKeysWithTheirTextWhenTheLengthChanges() throws {
        var source = point("One\nTwo", 20)
        source.paragraphs = paragraphs([(4, .left), (3, .right)])
        let paragraphFile = try withEngineData(source) { e in editRuns(&e, "ParagraphRun") { i, p in p.put("KinsokuOrder", .int(30 + Int64(i))) } }
        func orders(_ text: String, _ lens: [Int]) throws -> [Int64?] {
            var t = paragraphFile
            t.text = text
            t.paragraphs = paragraphs(lens.map { ($0, .left) })
            return runs(try rebuilt(t), "ParagraphRun").map { $0.get("KinsokuOrder")?.i64 }
        }
        #expect(try orders("Zero\nOne\nTwo", [5, 4, 3])[1...] == [30, 31], "text inserted before the paragraphs")
        #expect(try orders("Two", [3]) == [31], "the first paragraph deleted")

        var styles = point("XXAB", 20)
        styles.runs = sized([(3, 20), (1, 30)])
        let styleFile = try withEngineData(styles) { e in editRuns(&e, "StyleRun") { i, d in d.put("Language", .int(Int64(i) + 1)) } }
        func languages(_ text: String, _ lens: [(Int, Float)]) throws -> [Int64?] {
            var t = styleFile
            t.text = text
            t.runs = sized(lens)
            return runs(try rebuilt(t), "StyleRun").map { $0.get("Language")?.i64 }
        }
        #expect(try languages("AB", [(1, 20), (1, 30)]) == [1, 2], "text deleted before the runs")
        #expect(try languages("XXXXXAB", [(6, 20), (1, 30)]) == [1, 2], "text inserted before the runs")
    }

    /// #6129: a template whose run lengths don't pair up with its runs can't say which run covers
    /// a place, so no keys are kept from it.
    @Test func rebuildIgnoresATemplateWithMalformedRunLengths() throws {
        var t = point("AB", 20)
        t.runs = sized([(1, 20), (1, 30)])
        var template = PSDText.buildEngineData(t, template: nil, dpi: 72)
        editRuns(&template, "StyleRun") { i, d in d.put("NoBreak", .bool(i == 0)) }
        t.text = "AC"
        func kept(_ lens: E) -> Int {
            var e = template
            e.update("EngineDict") { $0.update("StyleRun") { $0.put("RunLengthArray", lens) } }
            return runs(PSDText.buildEngineData(t, template: e, dpi: 72), "StyleRun").filter { $0.get("NoBreak") != nil }.count
        }
        #expect(kept(.array([.int(1), .int(2)])) == 2, "well-formed lengths keep the keys")
        for bad: E in [.array([.int(1)]), .array([.int(0), .int(3)]), .array([.int(-1), .int(4)]), .array([.string("1"), .int(2)]), .null] {
            #expect(kept(bad) == 0, "\(bad)")
        }
        #expect(kept(.array([.real(1e300), .real(1e300)])) == 2, "absurd lengths: the first run covers the text")
    }

    /// #6129: when an edit splits a style run, every new run keeps the style keys the model doesn't
    /// hold from the run it came from, and an OpenType feature the model turned off is not revived.
    @Test func rebuildSplitRunsKeepStyleKeysTheModelDoesNotHold() throws {
        let swash = charStyle { $0.features = [FontFeature(tag: "swsh", value: 1)] }
        var edited = try withEngineData(styled("Hello", swash)) { e in
            editRuns(&e, "StyleRun") { _, d in
                d.put("Language", .int(14))
                d.put("NoBreak", .bool(true))
                #expect(d.get("Swash")?.flag == true)
            }
        }
        edited.runs = [TextRun(len: 2, style: charStyle()), TextRun(len: 3, style: charStyle { $0.tracking = 200 })]
        let sheets = runs(try rebuilt(edited), "StyleRun")
        #expect(sheets.count >= 2, "the edit splits the run")
        for d in sheets {
            #expect(d.get("Language")?.i64 == 14)
            #expect(d.get("NoBreak")?.flag == true)
            #expect(d.get("Swash")?.flag != true, "swash was turned off")
        }
        #expect(Set(sheets.compactMap { $0.get("Tracking")?.i64 }) == [0, 200], "the edited tracking is written")
    }

    /// #6129: a platform anti-alias mode keeps the file's own EngineData number (7 in photocraft's
    /// corpora), which no named mode uses; a switch to a named mode writes that mode's number, and
    /// only a whole number in the range the format uses is kept.
    @Test func rebuildKeepsThePlatformAntialiasNumber() throws {
        var source = point("Type", 20)
        source.antialias = .windows
        func number(_ n: E, _ antialias: AntiAlias) throws -> Int64? {
            var t = try withEngineData(source) { $0.update("EngineDict") { $0.put("AntiAlias", n) } }
            t.text = "Edited"
            t.antialias = antialias
            return try rebuilt(t).at("EngineDict", "AntiAlias")?.i64
        }
        #expect(try number(.int(7), .windows) == 7)
        #expect(try number(.int(7), .crisp) == 1)
        for bad in [-5, 7.5, 1e300, 4.5] { #expect(try number(.real(bad), .windows) == 3, "\(bad)") }
    }

    /// #6129: the model can merge characters whose file runs differ only in keys it doesn't hold.
    /// A rebuild splits its run where the file's runs split, so each character keeps its own value,
    /// and a second rebuild from that output keeps them too.
    @Test func rebuildSplitsRunsWhereTheFileRunsDiffer() throws {
        var edited = try withEngineData(point("AB", 20)) { e in
            e.update("EngineDict") { $0.update("StyleRun") { sr in
                sr.put("RunArray", .array(Array(repeating: sr.get("RunArray")!.arr![0], count: 2)))
                sr.put("RunLengthArray", .array([.int(1), .int(2)]))
            } }
            editRuns(&e, "StyleRun") { i, d in d.put("NoBreak", .bool(i == 0)) }
        }
        func noBreak(_ e: E, at: Int) -> Bool? {
            var end = 0
            for (d, n) in zip(runs(e, "StyleRun"), arrF(e.at("EngineDict", "StyleRun", "RunLengthArray"))) {
                end += Int(n)
                if at < end { return d.get("NoBreak")?.flag }
            }
            return nil
        }
        edited.paragraphs = paragraphs([(2, .center)])
        let once = try rebuilt(edited)
        #expect([noBreak(once, at: 0), noBreak(once, at: 1)] == [true, false])
        edited.psdRaw = build(edited)
        let twice = try rebuilt(edited)
        #expect([noBreak(twice, at: 0), noBreak(twice, at: 1)] == [true, false], "a second rebuild keeps them")
    }

    /// #6129: the file's run starts are offsets in the old text. After `A`, or `AB`, becomes an
    /// emoji, the start at 1 lands inside the emoji's surrogate pair; cutting there would make a run
    /// the importer reads as a whole character, and the last letter would take the emoji's size.
    @Test func rebuildNeverCutsACharacterInTwo() throws {
        for old in ["AB", "ABC"] {
            var t = point(old, 20)
            t.runs = sized(old.map { (1, $0 == old.last ? 30 : 20) })
            t = try withEngineData(t) { e in editRuns(&e, "StyleRun") { i, d in d.put("Language", .int(Int64(i))) } }
            t.text = "\u{1F600}" + old.suffix(1)
            t.runs = sized([(4, 20), (1, 30)])
            let back = try #require(load(build(t)))
            #expect(back.charRuns().map(\.len) == [4, 1], "\(old)")
            #expect(back.charRuns().map(\.style.sizePt) == [20, 30], "\(old)")
        }
    }

    /// #6129: every rebuilt style run copies the keys its template run holds that the model does
    /// not. A large kept value, copied into each of many runs, stays within the copy budget: the
    /// oversized value is left out, while the small kept keys still come through.
    @Test func rebuildBoundsTheKeptKeysCopiedIntoEachRun() throws {
        let text = String(repeating: "x", count: 200)
        var template = PSDText.buildEngineData(point(text, 20), template: nil, dpi: 72)
        editRuns(&template, "StyleRun") { _, d in
            d.put("NoBreak", .bool(true))
            d.put("Huge", .string(String(repeating: "y", count: 1 << 20)))
        }
        var edited = point(text, 20)
        #expect(runs(PSDText.buildEngineData(edited, template: template, dpi: 72), "StyleRun").allSatisfy { $0.get("Huge") != nil }, "one copy fits")
        edited.runs = sized((0 ..< 200).map { (1, $0 % 2 == 0 ? 20 : 30) })
        let sheets = runs(PSDText.buildEngineData(edited, template: template, dpi: 72), "StyleRun")
        #expect(sheets.count > 100, "the edit splits the run: \(sheets.count)")
        #expect(!sheets.contains { $0.get("Huge") != nil }, "the 1 MiB value is not copied into all \(sheets.count) runs")
        #expect(sheets.allSatisfy { $0.get("NoBreak")?.flag == true }, "small kept keys stay")
    }

    // MARK: The transform

    /// #7278: a transformed record takes the change into its own transform and nothing else.
    @Test func transformTyShComposesOnlyTheTransform() throws {
        var t = point("Hello!", 26)
        t.transform = PCAffine(m: [1.5, 0, 0, 1.5, 80, 340])
        let tysh = build(t, ink: SIMD4(0, -20, 300, 4))
        let a = PCAffine(m: [0, 2, -2, 0, 12.5, -7])
        let turned = try #require(PSDText.transformTySh(tysh, a))
        // The change is applied to the record's own transform, not written over it.
        #expect(PSDText.parseTySh(turned)?.transform.m == a.mul(t.transform).m)
        // Everything but the 48 transform bytes is unchanged.
        #expect(turned.count == tysh.count)
        #expect(turned[..<2] == tysh[..<2] && turned[50...] == tysh[50...])
        #expect(PSDText.transformTySh(Array(tysh[..<40]), a) == nil, "a truncated block is refused")
        let big = Double.greatestFiniteMagnitude
        #expect(PSDText.transformTySh(tysh, PCAffine(m: [big, 0, 0, big, 0, 0])) == nil, "a transform past 32 bits is refused")
        #expect(PSDText.transformTySh(tysh, PCAffine(m: [.nan, 0, 0, 1, 0, 0])) == nil, "so is one that isn't a number")
    }

    /// #1317, #6129: a record whose place is partly in its `Txt2` frame says all of it when it is
    /// written without the `Txt2`, its bounds in the layer's text space; one that says it alone is
    /// left as it is.
    @Test func aRecordWithoutItsTxt2FrameSaysWhereTheLayerIs() throws {
        var t = point("2", 100)
        t.transform = .translate(-1000, -2000)
        let tysh = withTextIndex(build(t, ink: SIMD4(1100, 1980, 1160, 2050)), 0)
        let txt2 = try #require(PSDText.parseTxt2(txt2WithFrame("2", (1000, 2100), [1, 0, 0, 1, 100, -50])))
        var l = try #require(load(tysh))
        PSDText.applyTxt2Frame(&l, tysh: tysh, txt2: txt2)
        l.psdRaw = tysh
        let alone = try #require(PSDText.unframedTySh(l, dpi: 72))
        #expect(load(alone)?.transform == l.transform)
        #expect(PSDText.parseTySh(alone).flatMap { PSDText.descriptorRect($0.text, "bounds") } == [0, -70, 60, 0])
        #expect(try PSDTypeTool(bytes: Data(alone)).missingPhotoshopStructures().isEmpty)
        l.psdRaw = alone
        #expect(PSDText.unframedTySh(l, dpi: 72) == nil)
        l.psdRaw = nil
        #expect(PSDText.unframedTySh(l, dpi: 72) == nil)
    }

    // MARK: Fonts

    func font(_ name: String, _ marker: Int64) -> E { .d([("Name", .string(name)), ("PrivateFontFlag", .int(marker))]) }

    /// The fonts of the file keep their metadata through an edit, in both resource dictionaries.
    @Test func rebuildKeepsTheFontsMetadata() throws {
        var t = try withEngineData(point("Original", 24)) { e in
            for (key, marker) in [("ResourceDict", Int64(17)), ("DocumentResources", 29)] {
                e.update(key) { rd in
                    rd.put("FontSet", .array(rd.get("FontSet")!.arr!.map { f in
                        var f = f
                        f.put("Script", .int(4))
                        f.put("FontType", .int(2))
                        f.put("PrivateFontFlag", .int(marker))
                        return f
                    }))
                }
            }
        }
        let file = try #require(t.psdRaw.flatMap(PSDText.parseTySh).flatMap { PSDText.engineData($0.text) })
        t.text = "Edited"
        let raw = build(t)
        let styled = try #require(PSDStyles.writeStyleSheets(raw, t, TextStyles(), dpi: 72))
        for b in [raw, styled] {
            let e = try #require(PSDText.parseTySh(b).flatMap { PSDText.engineData($0.text) })
            for key in ["ResourceDict", "DocumentResources"] {
                #expect(e.at(key, "FontSet").map { $0.sameValue(file.at(key, "FontSet")!) } == true, "\(key)")
            }
            #expect(load(b)?.text == "Edited")
        }
    }

    /// Fonts keep their entry when the list grows or is reordered, and equal names their own ones.
    @Test func fontSetKeepsEntriesByNameAndPlace() {
        func expect(_ names: [String], _ original: E?, _ want: [E], _ what: Comment) {
            #expect(PSDText.fontSet(names, original: original).sameValue(.array(want)), what)
        }
        let (a1, a2, b, new) = (font("A", 1), font("A", 2), font("B", 3), PSDText.fontEntry("New"))
        let original = E.array([a1, a2, b])
        expect(["A", "A", "B", "New"], original, [a1, a2, b, new], "a new font is appended")
        expect(["B", "A"], original, [b, a2], "reordered")
        expect(["New", "B", "A"], original, [new, b, a1], "a duplicate at another place uses the first record")
        expect(["A", "A", "A", "A"], original, [a1, a2, a1, a1], "a used-up name starts over")
        expect([""], .array([.int(0), font("", 9)]), [font("", 9)], "an empty name")
        expect(["New"], nil, [new], "no list")
        expect(["New"], .int(0), [new], "not a list")
        // The two resource dictionaries can list the same fonts in another order.
        let document = [font("B", 30), font("A", 10), font("A", 20)]
        expect(["A", "A", "B"], .array(document), [document[1], document[2], document[0]], "distinct records stay distinct")
        expect(Array(repeating: "", count: 10_000), .array(Array(repeating: .int(0), count: 10_000)),
               Array(repeating: PSDText.fontEntry(""), count: 10_000), "a long nameless list")
    }
}
