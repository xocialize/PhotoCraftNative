// Port of photocraft-engine (crates/engine/tests/it/smart_clipboard_sources.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// A smart object from a PSD names its contents by a uuid in the document's linked-layer records
// (`lnk2`, `lnk3`, `lnkD`, `lnkE`). Copies take the records their layers name along, and only
// those, so the copy can still be opened and re-rendered in the document it lands in.

import Foundation
@testable import PCEngine
import PCDocument
import PCFormat
import PCFoundation
import PCIOSmart
import Testing

@Suite struct SmartClipboardSourcesTests {
    static let keys: [PSDKey] = ["lnk2", "lnk3", "lnkD", "lnkE"]
    static let red = SIMD4<Float>(1, 0, 0, 1)

    /// A document as a PSD import leaves it: a red smart object whose contents are in `lnk2`.
    func fixture(_ depth: Int) throws -> Document {
        let s = Session()
        try s.execute("file.new", ["width": 8, "height": 6, "depth": .int(depth)])
        try s.execute("layer.new.layer")
        try s.edit("synthetic color") { doc, active in
            let fmt = doc.pixelFormat
            doc.withRaster(of: try #require(active)) { $0.fill(PixelRect(x0: 0, y0: 0, x1: 8, y1: 6), with: fmt.components(fromRGBA: Self.red)) }
        }
        try s.execute("layer.smartObjects.convertToSmartObject")
        let bytes = try EngineIO.export(try #require(s.active).doc, as: "psd", services: s.services).bytes
        return try EngineIO.importFile(name: "synthetic.psd", bytes: bytes, services: s.services).document
    }

    func smartIds(_ doc: Document) -> [LayerId] {
        doc.walk().compactMap { e in if case .smart = e.layer.content { e.layer.id } else { nil } }
    }

    func contents(_ doc: Document, _ id: LayerId) throws -> [UInt8] {
        let sm = try SmartFixture.smart(doc, id)
        return try #require(SmartCommands.sourceBytes(doc.metadata, sm.source, fs: DeniedFileSystem()), "the contents of \(id) can be read").1
    }

    func linked(_ doc: Document) -> [PSDGlobalBlock] { doc.metadata.psdGlobalBlocks.filter { Self.keys.contains($0.key) } }
    func document(_ s: Session) throws -> Document { try #require(s.active).doc }
    func clip(_ s: Session) throws -> Document { try #require(EditCommands.clipboard(s)?.layers) }

    func session(_ doc: Document) throws -> (Session, LayerId) {
        let s = Session()
        let id = try #require(smartIds(doc).first)
        s.addDocument(doc)
        try s.selectLayer(id)
        return (s, id)
    }

    func newDocument(_ s: Session, _ depth: Int = 8, mode: String = "rgb") throws {
        try s.execute("file.new", ["width": 8, "height": 6, "depth": .int(depth), "mode": .string(mode)])
    }

    func paste(_ s: Session) throws -> LayerId { LayerId(try #require(try s.execute("edit.paste")["layer"]?.uint64Value)) }

    /// Edit Contents on `id` opens the red contents.
    func opensRed(_ s: Session, _ id: LayerId, _ why: String) throws {
        let parent = try #require(s.activeIndex)
        try s.execute("layer.smartObjects.editContents", ["layer": .id(id)])
        let px = try s.services.renderer.pixel(try document(s), x: 0, y: 0)
        #expect(px == Self.red, "\(why): \(px)")
        _ = s.setActive(parent)
    }

    func roundtrip(_ doc: Document, _ format: String) throws -> Document {
        if format == "pcraft" { return try PcraftFormat.load(try PcraftFormat.save(doc)) }
        let services = EngineServices()
        let out = try EngineIO.export(doc, as: format, services: services)
        #expect(out.warnings.isEmpty, "\(format): \(out.warnings)")
        return try EngineIO.importFile(name: "clipboard.\(format)", bytes: out.bytes, services: services).document
    }

    @Test func pastedPSDSmartObjectsOpenReopenAndUndo() throws {
        for (depth, key) in [(8, "lnk2" as PSDKey), (16, "lnk3"), (32, "lnkD")] {
            var doc = try fixture(depth)
            #expect(!linked(doc).isEmpty, "the fixture's contents are in a linked-layer record")
            for i in doc.metadata.psdGlobalBlocks.indices where Self.keys.contains(doc.metadata.psdGlobalBlocks[i].key) {
                doc.metadata.psdGlobalBlocks[i].key = key
            }
            let (s, original) = try session(doc)
            let expected = try contents(doc, original)
            try s.execute("edit.copy")
            try newDocument(s, depth)
            let before = try document(s)
            let pasted = try paste(s)
            #expect(try contents(document(s), pasted) == expected, "depth \(depth), \(key)")
            let after = try document(s)
            #expect(s.undo())
            #expect(try document(s) == before)
            #expect(s.redo())
            #expect(try document(s) == after)
            try opensRed(s, pasted, "depth \(depth)")
            for format in ["pcraft", "psd", "psb"] {
                let (reopened, id) = try session(try roundtrip(after, format))
                try opensRed(reopened, id, "depth \(depth), \(format)")
            }
        }
    }

    @Test func severalCopiesShareOneRecordAndPastingBackAddsNone() throws {
        for depth in [8, 16, 32] {
            let (s, original) = try session(try fixture(depth))
            let duplicate = LayerId(try #require(try s.execute("layer.duplicate", ["layer": .id(original)])["layer"]?.uint64Value))
            try s.execute("layer.select", ["layer": .id(original)])
            try s.execute("layer.select", ["layer": .id(duplicate), "mode": "add"])
            let expected = try contents(document(s), original)
            let blocks = try document(s).metadata.psdGlobalBlocks
            try s.execute("edit.copy")
            #expect(try linked(clip(s)) == linked(document(s)), "the clipboard holds the record")
            try s.execute("edit.paste")
            #expect(try document(s).metadata.psdGlobalBlocks == blocks, "a paste into the same document adds no record")
            for id in smartIds(try document(s)) { #expect(try contents(document(s), id) == expected) }
            try newDocument(s, depth)
            try s.execute("edit.paste")
            let ids = smartIds(try document(s))
            #expect(ids.count == 2)
            #expect(try linked(document(s)).count == 1)
            for id in ids {
                #expect(try contents(document(s), id) == expected)
                try opensRed(s, id, "depth \(depth)")
            }
        }
    }

    @Test func pastingIntoAnotherModeKeepsTheContents() throws {
        for (mode, depth) in [("rgb", 32), ("grayscale", 16), ("cmyk", 8), ("lab", 16)] {
            let (s, id) = try session(try fixture(16))
            let expected = try contents(document(s), id)
            try s.execute("edit.copy")
            try newDocument(s, depth, mode: mode)
            let pasted = try paste(s)
            #expect(try contents(document(s), pasted) == expected, "\(mode), depth \(depth)")
            try opensRed(s, pasted, mode)
            let back = try roundtrip(try document(s), "pcraft")
            #expect(try contents(back, try #require(smartIds(back).first)) == expected, "\(mode), reopened")
        }
    }

    @Test func aCopiedGroupKeepsItsNestedSources() throws {
        var doc = try fixture(16)
        let id = try #require(smartIds(doc).first)
        let expected = try contents(doc, id)
        let removed = doc.remove(id)
        let child = try #require(removed)
        let group = Layer.group("synthetic group", [child])
        doc.layers.append(group)
        let (s, _) = try session(doc)
        try s.selectLayer(group.id)
        try s.execute("edit.copy")
        try newDocument(s, 16)
        try s.execute("edit.paste")
        let pasted = try #require(smartIds(try document(s)).first)
        #expect(try contents(document(s), pasted) == expected)
        try opensRed(s, pasted, "nested")
    }

    /// Files may put copied and other entries in one record block: only the copied layer's goes.
    @Test func aCopyLeavesOtherSmartObjectsFilesBehind() throws {
        var doc = try fixture(8)
        let original = try #require(smartIds(doc).first)
        var other = try #require(doc.layer(original)).duplicate()
        other.name = "Unselected private synthetic document"
        other.visible = false
        other.withSmartObject { $0.source = .linked(path: "unselected-private-source") }
        doc.layers.append(other)
        let i = try #require(doc.metadata.psdGlobalBlocks.firstIndex { Self.keys.contains($0.key) })
        let selected = doc.metadata.psdGlobalBlocks[i].data
        let secret = Linked.LinkedFile(uuid: "unselected-private-source", fileName: "private-synthetic.psb", bytes: Array("private bytes".utf8))
        // An unrelated, unreadable tail follows both.
        doc.metadata.psdGlobalBlocks[i].data = selected + Linked.encodeLinkedFile(secret) + [0, 0, 0, 0, 0, 0, 1, 0, 9]
        let (s, _) = try session(doc)
        try s.execute("edit.copy")
        try newDocument(s)
        try s.execute("edit.paste")
        let back = try roundtrip(try document(s), "pcraft")
        #expect(Linked.findLinkedFile(back.metadata, "unselected-private-source") == nil, "the other smart object's file stays behind")
        #expect(linked(back).map(\.data) == [selected], "nor do unidentified tail bytes follow the copied record")
    }

    /// Records of external files and kinds this engine doesn't read go along byte for byte.
    @Test func aCopyKeepsExternalAndUnknownRecordsWithoutReadingThem() throws {
        for key in Self.keys {
            for kind in ["liFE", "liFA", "next"] {
                var doc = try fixture(8)
                let id = try #require(smartIds(doc).first)
                let source = try SmartFixture.smart(doc, id).source
                var selected = try #require(linked(doc).first).data
                selected.replaceSubrange(8..<12, with: Array(kind.utf8))
                selected.replaceSubrange(12..<16, with: [0, 0, 0, 42])
                let other = Linked.LinkedFile(uuid: "unselected-external", fileName: "unselected.psb", bytes: [UInt8](repeating: 9, count: 8))
                doc.metadata.psdGlobalBlocks.removeAll { Self.keys.contains($0.key) }
                doc.metadata.psdGlobalBlocks.append(PSDGlobalBlock(signature: "8BIM", key: key, data: Linked.encodeLinkedFile(other) + selected))
                let (s, _) = try session(doc)
                try s.execute("edit.copy")
                try newDocument(s)
                let pasted = try paste(s)
                #expect(try SmartFixture.smart(document(s), pasted).source == source, "\(key) \(kind)")
                let back = linked(try roundtrip(try document(s), "pcraft"))
                #expect(back == [PSDGlobalBlock(signature: "8BIM", key: key, data: selected)], "\(key) \(kind)")
            }
        }
    }

    @Test func aTruncatedRecordRefusesTheCopyAndKeepsTheClipboard() throws {
        let (s, _) = try session(try fixture(8))
        try s.execute("edit.copy")
        let before = try #require(EditCommands.clipboard(s))
        try s.edit("truncate selected linked record") { doc, _ in
            let i = try #require(doc.metadata.psdGlobalBlocks.firstIndex { Self.keys.contains($0.key) })
            doc.metadata.psdGlobalBlocks[i].data.replaceSubrange(0..<8, with: [UInt8](repeating: 0xFF, count: 8))
        }
        let doc = try document(s)
        do {
            try s.execute("edit.copy")
            Issue.record("a truncated record is copied")
        } catch { #expect("\(error)".contains("truncated"), "\(error)") }
        #expect(try document(s) == doc)
        #expect(EditCommands.clipboard(s) == before)
    }

    @Test func repeatedPastesIntoTheSameDocumentDoNotDuplicateEmbeddedFiles() throws {
        var doc = try fixture(16)
        let original = try #require(smartIds(doc).first)
        let expected = try contents(doc, original)
        let i = try #require(doc.metadata.psdGlobalBlocks.firstIndex { Self.keys.contains($0.key) })
        let selected = doc.metadata.psdGlobalBlocks[i].data
        doc.metadata.psdGlobalBlocks[i].data += Linked.encodeLinkedFile(Linked.LinkedFile(uuid: "unselected", fileName: "another.psb", bytes: expected))
        let blocks = doc.metadata.psdGlobalBlocks
        let (s, _) = try session(doc)
        try s.execute("edit.copy")
        #expect(try linked(clip(s)).map(\.data) == [selected])
        for _ in 0..<3 {
            let pasted = try paste(s)
            #expect(try contents(document(s), pasted) == expected)
            #expect(try document(s).metadata.psdGlobalBlocks == blocks, "a subset doesn't append a second block")
        }
        let ids = linked(try roundtrip(try document(s), "pcraft")).flatMap { Linked.blockUuids($0.data) }
        #expect(ids.count == 2, "one record per original file after a native save")
    }

    /// An empty source name refers to no record, so none goes along for it.
    @Test func anEmptySourceNameTakesNoRecordAlong() throws {
        let (s, _) = try session(try fixture(8))
        try s.edit("malformed empty source") { doc, active in
            try SmartCommands.updateSmart(&doc, try #require(active)) { $0.source = .linked(path: "") }
            doc.metadata.psdGlobalBlocks = [PSDGlobalBlock(signature: "8BIM", key: "lnk2",
                                                           data: Linked.encodeLinkedFile(Linked.LinkedFile(uuid: "", fileName: "unidentified.pcraft", bytes: [1, 2, 3])))]
        }
        try s.execute("edit.copy")
        try newDocument(s)
        try s.execute("edit.paste")
        #expect(try document(s).metadata.psdGlobalBlocks.isEmpty)
    }

    /// Two records whose ids aren't valid UTF-8 read as one name: which one the layer means can't
    /// be told, so the copy is refused rather than taking both.
    @Test func ambiguousRecordIdsRefuseTheCopyAndKeepTheClipboard() throws {
        let (s, _) = try session(try fixture(8))
        try s.execute("edit.copy")
        let before = try #require(EditCommands.clipboard(s))
        try s.edit("ambiguous source IDs") { doc, active in
            var first = Linked.encodeLinkedFile(Linked.LinkedFile(uuid: "x", fileName: "selected.pcraft", bytes: [1]))
            var second = Linked.encodeLinkedFile(Linked.LinkedFile(uuid: "x", fileName: "unrelated.pcraft", bytes: [2]))
            first[17] = 0xFF
            second[17] = 0xFE
            try SmartCommands.updateSmart(&doc, try #require(active)) { $0.source = .linked(path: "\u{FFFD}") }
            doc.metadata.psdGlobalBlocks = [PSDGlobalBlock(signature: "8BIM", key: "lnk2", data: first + second)]
        }
        do {
            try s.execute("edit.copy")
            Issue.record("an ambiguous source is copied")
        } catch { #expect("\(error)".contains("invalid UTF-8"), "\(error)") }
        #expect(EditCommands.clipboard(s) == before)
    }

    /// Dragging a layer onto another document's tab or window (photocraft #16933): the smart object
    /// can still be opened there, and it survives undo and redo.
    @Test func layersCopiedToAnotherDocumentKeepTheirSources() throws {
        for depth in [8, 16] {
            let (s, original) = try session(try fixture(depth))
            let expected = try contents(document(s), original)
            try newDocument(s, depth)
            let dest = try #require(s.activeIndex)
            let before = try document(s)
            let out = try s.execute("layer.copyToDocument", ["document": .int(dest), "source": 0, "layers": .ids([original])])
            let copied = LayerId(try #require(out["layers"]?[0]?.uint64Value))
            #expect(try contents(document(s), copied) == expected, "depth \(depth)")
            let after = try document(s)
            #expect(s.undo())
            #expect(try document(s) == before, "depth \(depth), after undo")
            #expect(s.redo())
            #expect(try document(s) == after, "depth \(depth), after redo")
            try opensRed(s, copied, "depth \(depth)")
            // Copied a second time, the record is there already.
            try s.execute("layer.copyToDocument", ["document": .int(dest), "source": 0, "layers": .ids([original])])
            #expect(try linked(document(s)).count == 1, "depth \(depth)")
        }
    }
}
