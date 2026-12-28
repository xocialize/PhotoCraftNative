// Port of photocraft-engine (crates/engine-core/src/cmd/{transform_cmds/tests,mode_cmds/tests,
// type_missing_face_tests,type_extra_cmds/tests}.rs), MIT OR Apache-2.0, © ArtCraft Team and the
// PhotoCraft contributors.
//
// Type whose font isn't installed keeps the pixels it came with: Free Transform (#7278), Image Size
// and Image Rotation › Arbitrary (#8860) map them instead of setting the text in a substitute font.
// A family installed without the face the file stored counts as a missing font (#10142).

import Foundation
import PCAlgo
import PCDocument
@testable import PCEngine
import PCFoundation
import PCFormat
@testable import PCIOText
import PCPlatform
import Testing

@Suite struct MissingFontTests {
    static let family = "Face Gap Probe"
    static let regular = "FaceGapProbe-Regular"
    static let black = "FaceGapProbe-Black"

    // MARK: Fonts

    /// Courier New with its name table replaced: `family`'s Regular face, called `ps`.
    static func renamedFace(_ family: String, _ ps: String) throws -> Data {
        func be16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
        func be32(_ v: Int) -> [UInt8] { be16(v >> 16) + be16(v) }
        var bytes = [UInt8](try Data(contentsOf: URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Courier New.ttf")))
        let count = Int(bytes[4]) << 8 | Int(bytes[5])
        let record = try #require((0 ..< count).map { 12 + $0 * 16 }.first { Array(bytes[$0 ..< $0 + 4]) == Array("name".utf8) })
        let names = [(1, family), (2, "Regular"), (4, family), (6, ps), (16, family), (17, "Regular")]
        var table = [0, names.count, 6 + names.count * 12].flatMap(be16)
        var strings: [UInt8] = []
        for (id, value) in names {
            let encoded = value.utf16.flatMap { be16(Int($0)) }
            table += [3, 1, 0x409, id, encoded.count, strings.count].flatMap(be16)
            strings += encoded
        }
        table += strings
        bytes.replaceSubrange(record + 8 ..< record + 12, with: be32(bytes.count))
        bytes.replaceSubrange(record + 12 ..< record + 16, with: be32(table.count))
        return Data(bytes + table)
    }

    /// Registers `family` with one face, a Regular called `ps`.
    static func install(_ family: String, _ ps: String) throws {
        FontCatalog.register(fontData: try renamedFace(family, ps))
        #expect(FontCatalog.faces(family: family).map(\.postScriptName) == [ps], "the test face is registered")
    }

    static func style(_ ps: String?, _ weight: UInt16, family: String = Self.family) -> CharStyle {
        var s = CharStyle()
        s.fontFamily = family
        s.postscriptName = ps
        s.weight = weight
        s.sizePt = 26
        return s
    }

    static func missingName(_ s: CharStyle) -> String? { FontCatalog.missingName(s, installed: FontCatalog.installedFamilies()) }

    /// #10142: an installed family without the face the file stored is a missing font, reported by
    /// its family and face.
    @Test func anInstalledFamilyWithoutTheStoredFaceIsMissing() throws {
        try Self.install(Self.family, Self.regular)
        #expect(Self.missingName(Self.style(Self.black, 900)) == "Face Gap Probe Black")
        // Each of these is drawn in a face the family has, or names no face of it.
        for (what, s) in [
            ("the stored face itself", Self.style(Self.regular, 400)),
            ("another name at an installed weight and slant", Self.style("FaceGapProbe-Book", 400)),
            ("a weight set without a PostScript name", Self.style(nil, 900)),
            ("a PostScript name of another family", Self.style("SomeOtherFamily-Black", 900)),
        ] {
            #expect(Self.missingName(s) == nil, "\(what) is not missing")
        }
        // The style label is informational (a PDF import labels every heavy weight "Bold").
        var labelled = Self.style(Self.black, 900)
        labelled.fontStyle = "Bold"
        #expect(Self.missingName(labelled) == "Face Gap Probe Black")
        var italic = Self.style("FaceGapProbe-Italic", 400)
        italic.italic = true
        #expect(Self.missingName(italic) == "Face Gap Probe Italic")
    }

    @Test func aFamilyNamedWithAVendorTagCanMissAFace() throws {
        let tagged = "Face Gap Probe MT"
        try Self.install(tagged, "FaceGapProbeMT")
        #expect(Self.missingName(Self.style("FaceGapProbeMT-Bold", 700, family: tagged)) == "Face Gap Probe MT Bold")
        #expect(Self.missingName(Self.style("FaceGapProbeMT", 400, family: tagged)) == nil)
        #expect(Self.missingName(Self.style("FaceGapProbe-Bold", 700, family: tagged)) == nil, "the name of the family without the tag")
    }

    /// An installed face the PostScript name says exactly isn't missing, whatever family the import
    /// guessed from the name (#5044: `BMDoHyeon` is of "BM DoHyeon", `Daum_SemiBold` of "Daum").
    @Test func anExactPostScriptFaceOutsideTheGuessedFamilyIsNotMissing() throws {
        try Self.install("Exact Only Test", "UnrelatedPS30")
        #expect(Self.missingName(Self.style("UnrelatedPS30", 400, family: "Imported Wrong Family")) == nil)
        #expect(Self.missingName(Self.style("UnrelatedPS31", 400, family: "Imported Wrong Family")) == "Imported Wrong Family")
        for (ps, family) in [("BMDoHyeon", "BM DoHyeon"), ("Daum_SemiBold", "Daum")] {
            try Self.install(family, ps)
            let guess = FontCatalog.guess(postScriptName: ps).family
            #expect(guess != family, "\(ps) is guessed as \(guess)")
            #expect(Self.missingName(Self.style(ps, 400, family: guess)) == nil, "\(ps) stored as \(guess)")
        }
    }

    /// #10142: the type commands warn of a missing face by its full name, and replace it.
    @Test func theTypeCommandsReportAndReplaceAMissingFace() throws {
        try Self.install(Self.family, Self.regular)
        let s = Session()
        try s.execute("file.new", ["width": 300, "height": 120])
        let r = try s.execute("type.create", ["x": 20, "y": 70, "text": "Ab", "size": 36, "font": .string(Self.family), "weight": 900,
                                              "postscriptName": .string(Self.black)])
        #expect(r["warnings"]?[0]?.stringValue?.contains("Face Gap Probe Black") == true, "\(r)")
        #expect(try s.execute("type.resolveMissingFonts", [:])["missing"] == ["Face Gap Probe Black"])
        let out = try s.execute("type.resolveMissingFonts", ["map": ["Face Gap Probe Black": .string(Self.family)]])
        #expect(out["replaced"] == 1, "\(out)")
        #expect(try s.execute("type.resolveMissingFonts", [:])["missing"] == [])
        let t = try text(s, try #require(s.active?.activeLayer))
        #expect(t.runs.map { FontCatalog.resolveFace($0.style).postScriptName } == [Self.regular], "the replacement is the family's installed face")
    }

    // MARK: Transforms

    func text(_ s: Session, _ id: LayerId) throws -> TextLayer {
        guard case let .text(t)? = s.active?.doc.layer(id)?.content else { throw EngineError.other("not a type layer") }
        return t
    }

    static let block = PixelRect(x0: 20, y0: 30, x1: 40, y1: 40)

    /// A type layer in `style` as a file brings it: its pixels, a block, are ones no font would draw.
    func session(_ style: CharStyle, fromFile: Bool? = true, depth: Int = 8, grouped: Bool = false,
                 _ edit: (inout TextLayer) throws -> Void = { _ in }) throws -> (Session, LayerId) {
        let s = Session()
        try s.execute("file.new", ["width": 100, "height": 100, "depth": .int(depth)])
        var id: LayerId?
        try s.edit("type") { doc, active in
            var t = TextLayer(text: "Hi", fontFamily: style.fontFamily, sizePt: style.sizePt)
            t.runs = [TextRun(len: 2, style: style)]
            t.transform = .translate(10, 50)
            var c = Surface(format: doc.pixelFormat)
            c.fill(Self.block, with: [1, 0, 0, 1])
            t.cache = c
            t.cacheFromFile = fromFile
            try edit(&t)
            let l = Layer(name: "Hi", content: .text(t))
            _ = doc.insertAbove(nil, grouped ? Layer.group("Group", [l]) : l)
            id = l.id
            active = l.id
        }
        return (s, try #require(id))
    }

    func missing(_ family: String = "NoSuchFamily7278") -> CharStyle { Self.style(nil, 400, family: family) }

    /// #7278: a type layer whose font is missing keeps the pixels it shows through a transform, as
    /// Photoshop does, instead of being set again in a substitute font. It stays a type layer. So
    /// does one of an older native file, which doesn't say where its pixels are from; pixels drawn
    /// here in the substitute are drawn again.
    @Test func aTypeLayerWithAMissingFontTransformsItsPixels() throws {
        for (fromFile, kept) in [(true, true), (nil, true), (false, false)] as [(Bool?, Bool)] {
            let (s, id) = try session(missing(), fromFile: fromFile)
            try s.execute("edit.transform", ["layer": .id(id), "matrix": [1, 0, 0, 1, 25, 5]])
            let t = try text(s, id)
            #expect(t.transform == .translate(35, 55))
            #expect((t.cache?.contentBounds == PixelRect(x0: 45, y0: 35, x1: 65, y1: 45)) == kept, "\(String(describing: fromFile))")
            #expect(((t.cache?.pixel(x: 55, y: 40)[0] ?? 0) > 0.99) == kept)
            #expect(t.cacheFromFile == fromFile)
        }
    }

    /// #10142: so does type in an installed family without the face the file stored, through Free
    /// Transform and Image Size; type in the installed face is set again.
    @Test func aTypeLayerWithAMissingFaceTransformsItsPixels() throws {
        try Self.install(Self.family, Self.regular)
        for (ps, weight, kept) in [(Self.black, 900, true), (Self.regular, 400, false)] as [(String, UInt16, Bool)] {
            let (s, id) = try session(Self.style(ps, weight))
            try s.execute("edit.transform", ["layer": .id(id), "matrix": [1, 0, 0, 1, 25, 5]])
            #expect((try text(s, id).cache?.contentBounds == PixelRect(x0: 45, y0: 35, x1: 65, y1: 45)) == kept, "\(ps)")
            #expect((try text(s, id).cacheFromFile == true) == kept, "\(ps)")
            let (z, zid) = try session(Self.style(ps, weight))
            try z.execute("image.imageSize", ["width": 50, "height": 50, "resample": "bilinear"])
            #expect((try text(z, zid).cache?.contentBounds == PixelRect(x0: 10, y0: 15, x1: 20, y1: 20)) == kept, "\(ps)")
            #expect((try text(z, zid).cacheFromFile == true) == kept, "\(ps)")
        }
    }

    /// #8860: Image Rotation › Arbitrary turns the pixels of type in a missing font too, inside
    /// groups as well. Type in an installed font is set again.
    @Test(arguments: [8, 16, 32]) func rotatingTheImageKeepsThePixelsOfTypeInAMissingFont(_ depth: Int) throws {
        for (font, kept) in [("No Such Font 8860", true), ("Helvetica Neue", false)] {
            let (s, id) = try session(missing(font), depth: depth, grouped: true)
            let (before, old) = (try text(s, id), try #require(s.active?.doc.size))
            try s.execute("image.rotation.arbitrary", ["angle": 30, "interpolation": "bilinear"])
            let t = try text(s, id)
            let a = ModeCommands.rotation(old, try #require(s.active?.doc.size), 30)
            let cache = try #require(before.cache)
            let turned = TransformCommands.warp(cache, cache.contentBounds, TransformCommands.affineHomography(a), .bilinear)
            #expect((t.cache == turned) == kept, "font \(font), depth \(depth)")
            #expect(t.transform == a.mul(before.transform))
        }
    }

    /// #7278: the saved record follows the transform and keeps the boxes the file has, measured
    /// with the real font.
    @Test func aMissingFontTypeRecordKeepsItsDescriptorsThroughATransform() throws {
        let edits: [(String, TypeRecordTests.Edit)] = [
            ("free transform", { try $0.execute("edit.transform", ["layer": .id($1), "matrix": [1, 0, 0, 1, 25, 5]]) }),
            ("rotate the image", { s, _ in try s.execute("image.rotation.arbitrary", ["angle": 30]) }),
            ("resize the image", { s, _ in try s.execute("image.imageSize", ["width": 50, "height": 50]) }),
        ]
        for (name, run) in edits {
            let (s, id) = try session(missing()) { $0.psdRaw = PSDText.buildTySh($0, dpi: 72, ink: SIMD4(-3, -61, 517, 19)) }
            let before = try #require(try text(s, id).psdRaw)
            try run(s, id)
            let t = try text(s, id)
            let after = try #require(t.psdRaw)
            #expect(PSDText.parseTySh(after)?.transform == t.transform, "\(name): the transform follows")
            #expect(after[50...] == before[50...], "\(name): the descriptors are the file's")
        }
    }

    /// #7659: a Photoshop type layer whose place lives partly in its `Txt2` frame opens with the
    /// frame folded into its transform. Transformed with its font missing, the record keeps that
    /// frame, so it takes the change and not the model transform: reopened, the frame is applied
    /// again and the type lands where its kept pixels are.
    @Test func aMissingFontTypeLayerWithATxt2FrameReopensOnItsTransformedPixels() throws {
        var t = TextLayer(text: "Hi", fontFamily: "NoSuchFamily7278", sizePt: 20)
        t.runs = [TextRun(len: 2, style: missing())]
        t.transform = .translate(-1000, -2000)
        t.psdRaw = try TypeRecordTests.record(t, dpi: 72, bounds: SIMD4(1100, 1980, 1160, 2050))
        let (s, ids) = try TypeRecordTests.opened([t], txt2: TypeRecordTests.txt2(["Hi"], [(1000, 2100)], [1, 0, 0, 1, 100, -50]))
        let opened = try text(s, ids[0])
        #expect(opened.cacheFromFile == true && CanvasGeometry.keepsOwnPixels(opened), "the font is missing and the file's pixels are kept")
        #expect(TypeRecordTests.close(opened.transform, .translate(100, 50)), "opened at the frame's anchor: \(opened.transform)")
        try s.execute("edit.transform", ["layer": .id(ids[0]), "matrix": [1, 0, 0, 1, 25, 5]])
        #expect(try text(s, ids[0]).cache?.contentBounds == PixelRect(x0: 45, y0: 35, x1: 65, y1: 45), "the pixels moved")
        let back = try TypeRecordTests.text(try TypeRecordTests.reopened(try #require(s.active?.doc)))
        #expect(back.cache?.contentBounds == PixelRect(x0: 45, y0: 35, x1: 65, y1: 45), "the pixels are kept")
        #expect(TypeRecordTests.close(back.transform, .translate(125, 55)), "reopened with the pixels: \(back.transform)")
        try TypeRecordTests.checkRecord(back, "reopened")
    }

    /// The port's own render in a substitute font is drawn again at the transformed size, after a
    /// native save and reopen as well: resampling it would keep the old glyphs' pixels.
    @Test func nativeFallbackTextRedrawsAtItsTransformedSize() throws {
        let s = Session()
        try s.execute("file.new", ["width": 200, "height": 100])
        try s.execute("type.create", ["x": 8, "y": 24, "text": "SALE", "size": 12, "font": "NoSuchFamily22433"])
        let id = try #require(s.active?.activeLayer)
        _ = s.addDocument(try PcraftFormat.load(try PcraftFormat.save(try #require(s.active?.doc))))
        let old = try #require(try text(s, id).cache)
        #expect(!old.contentBounds.isEmpty, "the substitute was drawn")
        try s.execute("edit.transform", ["layer": .id(id), "matrix": [2.25, 0, 0, 2.25, 0.5, 0.25]])
        let t = try text(s, id)
        var redrawn = t
        TypeCommands.refresh(try #require(s.active?.doc), &redrawn)
        let stretched = TransformCommands.warp(old, old.contentBounds, Homography([2.25, 0, 0.5, 0, 2.25, 0.25, 0, 0, 1]), .bicubic)
        #expect(redrawn.cache != stretched, "a redraw differs from stretching the old pixels")
        #expect(t.cache == redrawn.cache)
    }

    /// Convert to Layers places a smart object's type the same way: the file's pixels are mapped,
    /// the port's own are drawn again.
    @Test func convertingSmartObjectLayersRedrawsLocalTypeAndKeepsFilePixels() throws {
        let h = Homography([2.25, 0, 0.5, 0, 2.25, 0.25, 0, 0, 1])
        for fromFile in [false, true] {
            let (s, id) = try session(missing(), fromFile: fromFile)
            let original = try #require(try text(s, id).cache)
            try s.execute("layer.smartObjects.convertToSmartObject", ["layer": .id(id)])
            let smart = try #require(s.active?.activeLayer)
            // Its contents are the layer where it was: place them as the transform would.
            var inner = PixelRect(x0: 0, y0: 0, x1: 0, y1: 0)
            try s.edit("place") { doc, _ in
                doc.updateLayer(smart) { l in
                    l.withSmartObject { sm in
                        inner = PixelRect(x: Int(sm.transform.e), y: Int(sm.transform.f), width: 0, height: 0)
                        TransformCommands.setPlacement(&sm, h)
                    }
                }
            }
            try s.execute("layer.smartObjects.convertToLayers", ["layer": .id(smart)])
            let doc = try #require(s.active?.doc)
            let t = try #require(doc.walk().compactMap { if case let .text(t) = $0.layer.content { t } else { nil } }.first)
            #expect(t.cacheFromFile == fromFile)
            if fromFile {
                let source = original.shifted(dx: -inner.x0, dy: -inner.y0)
                #expect(t.cache == TransformCommands.warp(source, source.contentBounds, h, .bicubic))
            } else {
                var redrawn = t
                TypeCommands.refresh(doc, &redrawn)
                #expect(t.cache == redrawn.cache && redrawn.cache?.contentBounds.isEmpty == false)
            }
        }
    }
}
