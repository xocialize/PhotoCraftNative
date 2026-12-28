// Port of photocraft-engine (crates/engine-core/src/cmd/new_document_unsaved_tests.rs, channel_cmds/duplicate_new_unsaved_tests.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// A command that makes a new document leaves one that no file holds, so it counts as unsaved:
// closing it asks, and crash recovery keeps it (reported for Photomerge in photocraft #14089).

import Foundation
@testable import PCEngine
import PCDocument
import PCFoundation
import Testing

@Suite struct NewDocumentUnsavedTests {
    /// A flat RGB document: `fill` paints each rectangle over white.
    func flat(_ name: String, _ w: Int, _ h: Int, _ fill: [(PixelRect, SIMD3<Float>)], mode: ColorMode = .rgb) -> Document {
        var doc = Document.withBackground(name: name, size: PixelSize(width: w, height: h), mode: mode, depth: .u8, fill: .white)
        for (area, c) in fill {
            doc.withRaster(of: doc.layers[0].id) { $0.fill(area, with: $0.format.components(fromRGBA: SIMD4(c, 1))) }
        }
        return doc
    }

    func session(_ docs: [Document]) -> Session {
        let s = Session()
        for d in docs { s.addDocument(d) }
        return s
    }

    /// A document with a color picture and one alpha channel.
    func picture() throws -> Session {
        let s = session([flat("picture", 40, 30, [(PixelRect(x0: 5, y0: 5, x1: 25, y1: 20), SIMD3(0.8, 0.3, 0.1))])])
        try s.execute("channel.new", ["name": "Alpha 1", "fill": "white"])
        return s
    }

    /// Runs `cmd` on documents that count as saved: it must open new ones, each unsaved with no
    /// path, and leave the others saved.
    func makesUnsaved(_ s: Session, _ cmd: String, _ params: JSONValue = .object([:]), sourceLocation: SourceLocation = #_sourceLocation) throws {
        for i in s.documents.indices { try s.updateDocument(at: i) { $0.savedRevision = $0.revision } }
        _ = s.setActive(0)
        let old = Set(s.documents.map(\.id))
        let reply = try s.execute(cmd, params)
        let made = s.documents.indices.filter { !old.contains(s.documents[$0].id) }
        #expect(!made.isEmpty, "\(cmd) opens a document: \(reply.serialized())", sourceLocation: sourceLocation)
        for (i, st) in s.documents.enumerated() {
            #expect(st.isDirty == made.contains(i), "\(cmd): \(st.doc.name)", sourceLocation: sourceLocation)
        }
        for i in made { #expect(s.documents[i].path == nil, sourceLocation: sourceLocation) }
        // Undoing everything there is doesn't make it a saved document either.
        while s.undo() {}
        #expect(s.active?.isDirty == true, "\(cmd), undone", sourceLocation: sourceLocation)
    }

    @Test func splitAndMergeChannels() throws {
        try makesUnsaved(session([flat("p", 16, 12, [])]), "channel.split", ["closeOriginal": false])
        let gray = ["r", "g", "b"].map { flat($0, 16, 12, [], mode: .grayscale) }
        try makesUnsaved(session(gray), "channel.merge", ["mode": "rgb", "documents": [0, 1, 2]])
    }

    @Test func calculationsAndDuplicateChannelToANewDocument() throws {
        try makesUnsaved(picture(), "image.calculations",
                         ["source1": ["channel": "red"], "source2": ["channel": 0], "blending": "multiply", "result": "newDocument"])
        try makesUnsaved(picture(), "channel.duplicate", ["channel": 0, "document": "new"])
    }

    @Test func selectAndMaskToANewDocument() throws {
        for output in ["newDocument", "newDocumentWithMask"] {
            let s = try picture()
            try s.execute("select.rect", ["x": 5, "y": 5, "width": 20, "height": 15])
            try makesUnsaved(s, "select.refineEdge", ["output": .string(output)])
        }
    }

    @Test func aDuplicateAndANewDocumentFromAHistoryState() throws {
        try makesUnsaved(picture(), "history.newDocument")
        try makesUnsaved(picture(), "image.duplicate")
        try makesUnsaved(picture(), "image.duplicate", ["mergedOnly": true])
    }

    @Test func newFromClipboard() throws {
        let s = try picture()
        try s.execute("edit.copy")
        try makesUnsaved(s, "file.newFromClipboard")
    }

    @Test func photomerge() throws {
        let photos = PhotoCommandsTests()
        let scene = photos.scene(520, 220, 5)
        let docs = [0, 130].map { photos.docFrom("img\($0)", photos.crop(scene, 520, $0, 10, 220, 200, 1), 220, 200, .u8) }
        try makesUnsaved(session(docs), "file.automate.photomerge", ["useOpenDocuments": true, "layout": "reposition"])
    }

    @Test func mergeToHDRPro() throws {
        let docs = [("dark", Float(0.2)), ("middle", 0.4), ("light", 0.8)].map { name, v in
            flat(name, 32, 24, [(PixelRect(x0: 0, y0: 0, x1: 32, y1: 24), SIMD3(v, v, v))])
        }
        try makesUnsaved(session(docs), "file.automate.mergeToHdrPro", ["useOpenDocuments": true, "exposures": [0, 1, 2], "align": false])
    }

    @Test func cropAndStraightenPhotos() throws {
        let scan = flat("scan", 300, 220, [(PixelRect(x0: 20, y0: 40, x1: 130, y1: 160), SIMD3(0.2, 0.25, 0.3)),
                                           (PixelRect(x0: 170, y0: 40, x1: 280, y1: 160), SIMD3(0.5, 0.2, 0.2))])
        try makesUnsaved(session([scan]), "file.automate.cropAndStraightenPhotos")
    }

    @Test func loadFilesIntoStack() throws {
        let dir = try ioDir("unsaved-stack")
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = try ["a.png", "b.png"].map { name -> String in
            let s = session([flat("texture", 96, 72, [(PixelRect(x0: 10, y0: 10, x1: 40, y1: 30), SIMD3(0.5, 0.4, 0.1))])])
            let path = dir.appendingPathComponent(name).path
            try s.saveDocument(to: path, forceCopy: true)
            return path
        }
        for smart in [false, true] {
            let s = Session()
            try makesUnsaved(s, "file.scripts.loadFilesIntoStack", ["paths": .strings(files), "createSmartObject": .bool(smart)])
        }
    }

    /// Documents a file holds, or that start empty, still count as saved.
    @Test func newAndOpenedDocumentsStillCountAsSaved() throws {
        let dir = try ioDir("unsaved-open")
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = Session()
        try s.execute("file.new", ["width": 8, "height": 6])
        #expect(s.active?.isDirty == false)
        let path = dir.appendingPathComponent("a.png").path
        try s.saveDocument(to: path, forceCopy: true)
        try s.openFile(path)
        #expect(s.active?.isDirty == false)
        try s.execute("layer.new.layer")
        try s.execute("edit.fill", ["color": "#ff0000"])
        try SmartFixture.convert(s)
        try s.execute("layer.smartObjects.editContents")
        #expect(s.active?.isDirty == false, "contents just opened hold no edit yet")
    }
}
