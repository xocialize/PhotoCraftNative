// Port of photocraft-engine (crates/engine-core/src/cmd/file_cmds/tests.rs: `openraster_holds_a_document_only_when_it_drops_nothing`, `only_the_native_format_holds_a_clarity_and_dehaze_layer`) and photocraft's save identity rules (crates/ui-egui/src/app/files.rs `saves_copy`), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// A file becomes the document's own only when its format keeps the whole document. Else the save is
// a copy: the document keeps its file and still counts as unsaved, and Save doesn't write over the
// layered original with less than it had.

import CoreGraphics
import Foundation
@testable import PCEngine
import PCDocument
import PCFormat
import PCFoundation
import Testing

@Suite struct SaveHoldsTests {
    /// A clean document with a Background and an empty layer: every layered format holds it.
    func plain(_ mode: ColorMode = .rgb) -> Session {
        let s = Session()
        var doc = Document.withBackground(name: "plain", size: PixelSize(width: 16, height: 12), mode: mode, depth: .u8, fill: .white)
        doc.layers.append(Layer(name: "Layer 1", content: .raster(Surface(format: doc.pixelFormat))))
        s.addDocument(doc)
        return s
    }

    func edit(_ s: Session, _ body: (inout Document) -> Void) throws { try s.edit("edit") { doc, _ in body(&doc) } }

    func clarity() -> Layer {
        Layer(name: "Clarity", content: .adjustment(.carried(CarriedLayerTests.clarity)))
    }

    /// A document with one smart object whose embedded native contents are `contents`.
    func smart(_ contents: Document) throws -> Document {
        let source = SmartSource.embedded(fileName: "contents.pcraft", bytes: try PcraftFormat.save(contents))
        var d = Document(name: "parent", size: contents.size, mode: contents.mode, depth: contents.depth)
        d.layers = [Layer(name: "smart", content: .smart(SmartObject(source: source, transform: .identity, cache: nil)))]
        return d
    }

    @Test func openRasterHoldsADocumentOnlyWhenItDropsNothing() throws {
        let s = plain()
        let doc = try #require(s.active?.doc)
        for p in ["a.psd", "a.psb", "a.pcraft", "a.ora", "A.ORA"] {
            #expect(EngineIO.holds(doc, at: p) && EngineIO.losses(doc, at: p).isEmpty, "\(p): \(EngineIO.losses(doc, at: p))")
        }
        for p in ["a.png", "a.tif", "a", ""] { #expect(!EngineIO.holds(doc, at: p), "\(p)") }
        try s.execute("layer.newAdjustmentLayer.invert")
        let adjusted = try #require(s.active?.doc)
        #expect(EngineIO.holds(adjusted, at: "a.psd") && EngineIO.losses(adjusted, at: "a.psd").isEmpty)
        #expect(!EngineIO.holds(adjusted, at: "a.ora"))
        #expect(EngineIO.losses(adjusted, at: "a.ora").contains { $0.contains("adjustment layers") })
    }

    /// Everything of a document that OpenRaster has no place for makes the save a copy.
    @Test func openRasterNamesWhatItDrops() throws {
        let cases: [(String, (inout Document) -> Void)] = [
            ("clipping masks", { $0.layers[1].clipped = true }),
            ("Lock Position", { $0.layers[1].locks.position = true }),
            ("Lock All", { $0.layers[1].locks.pixels = true }),
            ("channel blending restrictions", { $0.layers[1].excludedChannels = 1 }),
            ("colour labels", { $0.layers[1].label = .red }),
            ("layer links", { $0.layers[1].linkGroup = 1 }),
            ("vector masks", { $0.layers[1].vectorMask = VectorMask(path: VectorPath()); $0.layers[1].vectorMask?.enabled = false }),
            ("disabled layer masks", { d in
                var m = LayerMask(surface: Surface(format: .gray8))
                m.enabled = false
                d.layers[1].mask = m
            }),
            ("fill opacity", { $0.layers[1].fillOpacity = 0.5 }),
            ("guides", { $0.guides.horizontal = [4] }),
            ("alpha channels", { $0.channels = [AlphaChannel(name: "Alpha 1", surface: Surface(format: .gray8))] }),
            ("metadata", { $0.metadata.text = [MetadataText("Author", "x")] }),
        ]
        for (words, change) in cases {
            let s = plain()
            try edit(s, change)
            let doc = try #require(s.active?.doc)
            let lost = EngineIO.losses(doc, at: "a.ora")
            #expect(lost.contains { $0.contains(words) }, "\(words): \(lost)")
            #expect(!EngineIO.holds(doc, at: "a.ora") && EngineIO.holds(doc, at: "a.pcraft"), "\(words)")
            // The dry pass says what the export says.
            #expect(try EngineIO.export(doc, as: "ora", services: s.services).warnings == lost, "\(words)")
        }
        #expect(!EngineIO.holds(try #require(plain(.cmyk).active).doc, at: "a.ora"), "OpenRaster has no CMYK")
    }

    /// An sRGB profile is what readers assume, so leaving it out loses nothing; another profile is lost.
    @Test func anSRGBProfileIsNoLoss() throws {
        for (space, kept) in [(CGColorSpace.sRGB, true), (CGColorSpace.displayP3, false), (CGColorSpace.adobeRGB1998, false)] {
            let s = plain()
            let icc = try #require(CGColorSpace(name: space)?.copyICCData()) as Data
            try edit(s) { $0.iccProfile = [UInt8](icc) }
            #expect(EngineIO.holds(try #require(s.active).doc, at: "a.ora") == kept, "\(space)")
        }
        let s = plain()
        try s.execute("edit.assignProfile", ["profile": "srgb"])
        #expect(EngineIO.holds(try #require(s.active).doc, at: "a.ora"))
    }

    /// A layer of a newer photocraft is written to a PSD as an empty pixel layer, so only .pcraft
    /// holds the document, also when it is inside a smart object.
    @Test func onlyTheNativeFormatHoldsAKeptLayer() throws {
        let doc = try #require(plain().active?.doc)
        var kept = doc
        kept.layers.append(.group("Group", [clarity()]))
        for p in ["a.psd", "a.psb", "a.ora"] {
            #expect(!EngineIO.holds(kept, at: p) && !EngineIO.losses(kept, at: p).isEmpty, "\(p)")
        }
        #expect(EngineIO.losses(kept, at: "a.psd").contains { $0.contains("Clarity and Dehaze") })
        #expect(!EngineIO.losses(kept, at: "a.tif").isEmpty)
        #expect(EngineIO.holds(kept, at: "a.pcraft"))

        let inside = try smart(kept)
        #expect(!EngineIO.holds(inside, at: "a.psd"), "in a smart object")
        #expect(!EngineIO.holds(try smart(inside), at: "a.psd"), "in a smart object's smart object")
        #expect(EngineIO.holds(try smart(try smart(doc)), at: "a.psd"), "without the layer")
        // The export writes contents nested past its limit as pixels, whatever they hold.
        let nested = { (levels: Int) in try (0..<levels).reduce(doc) { d, _ in try smart(d) } }
        #expect(EngineIO.holds(try nested(8), at: "a.psd"), "as deep as the export converts")
        #expect(!EngineIO.holds(try nested(9), at: "a.psd"), "one deeper")
        var both = try nested(9)
        both.layers += kept.layers
        #expect(EngineIO.losses(try smart(both), at: "a.psd").count == 2, "both losses are named")
    }

    /// photocraft's surface mockups are a Displace smart filter with settings of its own, which a PSD drops.
    @Test func aSurfaceMockupIsHeldByTheNativeFormatOnly() throws {
        var doc = Document(name: "mockup", size: PixelSize(width: 8, height: 8), mode: .rgb, depth: .u8)
        for (on, held) in [(true, false), (false, true)] {
            var sm = SmartObject(source: .embedded(fileName: "a.png", bytes: [1]), transform: .identity, cache: nil)
            sm.smartFilters = [SmartFilter(command: "filter.distort.displace", params: ["__mockupSurface": .bool(on)])]
            doc.layers = [Layer(name: "label", content: .smart(sm))]
            #expect(EngineIO.holds(doc, at: "a.pcraft"))
            for p in ["a.psd", "a.psb"] { #expect(EngineIO.holds(doc, at: p) == held, "\(p) \(on)") }
        }
    }

    /// photocraft's Content Credentials setting isn't modelled, but only a .pcraft keeps it.
    @Test func aContentCredentialsSettingIsHeldByTheNativeFormatOnly() throws {
        var doc = try #require(plain().active?.doc)
        for (on, held) in [("true", false), ("false", true)] {
            doc.carried = CarriedMembers(json: Array(#"{"o":{"content_credentials":{"=":\#(on)}}}"#.utf8))
            #expect(EngineIO.holds(doc, at: "a.pcraft"))
            for p in ["a.psd", "a.ora"] { #expect(EngineIO.holds(doc, at: p) == held, "\(p) \(on)") }
        }
    }

    /// Saving to a file that drops part of the document leaves it unsaved, with the file it had.
    @Test func aSaveThatDropsPartOfTheDocumentIsACopy() throws {
        let dir = try ioDir("holds-copy")
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = { (name: String) in dir.appendingPathComponent(name).path }
        let drop: [(String, String, (inout Document) -> Void)] = [
            ("a.ora", "styles", { $0.layers[1].fillOpacity = 0.5 }),
            ("a.psd", "a kept layer", { $0.layers.append(self.clarity()) }),
            ("a.psb", "a kept layer", { $0.layers.append(self.clarity()) }),
            ("a.tif", "a kept layer", { $0.layers.append(self.clarity()) }),
        ]
        for (name, what, change) in drop {
            let s = plain()
            try s.execute("file.save", ["path": .string(path("own.pcraft"))])
            try edit(s, change)
            let saved = try s.saveDocument(to: path(name))
            #expect(saved.copy, "\(name), \(what)")
            #expect(s.active?.path == path("own.pcraft") && s.active?.isDirty == true, "\(name), \(what)")
            #expect(FileManager.default.fileExists(atPath: path(name)))
            // Undone, the same format holds the document and takes over as its file.
            _ = s.undo()
            #expect(try !s.saveDocument(to: path(name)).copy, "\(name)")
            #expect(s.active?.path == path(name) && s.active?.isDirty == false, "\(name)")
        }
    }

    /// Lab and Multichannel TIFFs are written flat: the layers stay unsaved.
    @Test func aTIFFThatIsWrittenFlatIsACopy() throws {
        let dir = try ioDir("holds-tiff")
        defer { try? FileManager.default.removeItem(at: dir) }
        for (mode, copy) in [(ColorMode.rgb, false), (.lab, true)] {
            let s = plain(mode)
            try edit(s) { $0.name = "edited" }
            let path = dir.appendingPathComponent("\(mode).tif").path
            #expect(try s.saveDocument(to: path).copy == copy, "\(mode)")
            #expect(s.active?.isDirty == copy, "\(mode)")
        }
    }

    /// Save without a path doesn't write a lesser file over the document's own: it is refused with
    /// what would be lost, and the save plan asks for a .pcraft.
    @Test func saveDoesNotWriteALesserFileOverTheOriginal() throws {
        let dir = try ioDir("holds-inplace")
        defer { try? FileManager.default.removeItem(at: dir) }
        for (name, words, change) in [
            ("a.ora", "adjustment layers", { $0.layers.append(Layer(name: "Invert", content: .adjustment(.invert))) }),
            ("a.psd", "Clarity and Dehaze", { $0.layers.append(self.clarity()) }),
        ] as [(String, String, (inout Document) -> Void)] {
            let s = plain()
            let path = dir.appendingPathComponent(name).path
            try s.saveDocument(to: path)
            #expect(try s.savePlan().path == path)
            try edit(s, change)
            let before = try Data(contentsOf: URL(fileURLWithPath: path))
            do {
                try s.execute("file.save")
                Issue.record("\(name): not refused")
            } catch {
                #expect("\(error)".contains("it can't keep") && "\(error)".contains(words), "\(name): \(error)")
            }
            #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == before, "\(name) is untouched")
            #expect(s.active?.isDirty == true && s.active?.path == path)
            let plan = try s.savePlan()
            #expect(plan.path == nil && plan.proposedName == "a.pcraft", "\(plan)")
            // Without the layer Save writes it back again.
            _ = s.undo()
            try edit(s) { $0.layers[1].opacity = 0.5 }
            try s.execute("file.save")
            #expect(s.active?.isDirty == false && s.active?.path == path, "\(name)")
        }
    }

    /// A document saved over a file that another open document came from takes that file: the other
    /// one has none any more and is unsaved, so its next Save can't write over the new file.
    @Test func savingOverAnotherOpenDocumentsFileDetachesThatDocument() throws {
        let dir = try ioDir("holds-over")
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("a.psd").path
        for copy in [false, true] {
            let s = plain()
            try s.saveDocument(to: path)
            s.addDocument(Document(name: "other", size: PixelSize(width: 4, height: 4), mode: .rgb, depth: .u8))
            #expect(s.activeIndex == 1)
            let r = try s.execute(copy ? "file.saveACopy" : "file.save", ["path": .string(path), "overwrite": true])
            #expect(r["warnings"]?.serialized().contains("document 0 ('") == true, "\(r.serialized())")
            #expect(s.documents[0].path == nil && s.documents[0].isDirty)
            #expect(s.activeIndex == 1 && s.documents[1].path == (copy ? nil : path))
            _ = s.setActive(0)
            #expect(throws: EngineError.self) { try s.execute("file.save") }
        }
        // Another spelling of the path is the same file where the volume says so; a file beside it is not.
        for other in ["A.PSD", "b.psd"] {
            let s = plain()
            try s.saveDocument(to: path)
            s.addDocument(Document(name: "other", size: PixelSize(width: 4, height: 4), mode: .rgb, depth: .u8))
            let target = dir.appendingPathComponent(other).path
            try s.execute("file.save", ["path": .string(target)])
            #expect((s.documents[0].path == nil) == FileCommands.sameFile(path, target), "\(other)")
        }
        // Its own file stays the document's.
        let s = plain()
        try s.saveDocument(to: path)
        let again = try s.execute("file.save", ["path": .string(path)])
        #expect(again["warnings"]?.serialized().contains("no longer has a file") == false)
        #expect(s.active?.path == path && s.active?.isDirty == false)
    }
}
