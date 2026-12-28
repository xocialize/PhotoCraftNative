// Port of photocraft-automation (crates/automation/tests/it/save_over_open_file.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// A document whose file another document is saved over no longer counts as that file (photocraft
// #27260). Not ported: the cases of a document read from another root than it is written to, which
// need the record of the file each document was read from.

import Foundation
@testable import PCAutomation
import PCDocument
import PCEngine
import PCFoundation
import Testing

@Suite struct SaveOverOpenFileTests {
    /// Document 0 opened from `name`, and an active document 1 of another size.
    func twoDocuments(_ h: Headless, _ name: String) throws {
        try h.commandRun("file.new", ["width": 8, "height": 8, "background": "white"])
        try h.save(index: nil, path: name, format: nil)
        _ = try h.close(nil)
        try h.open(name)
        try h.commandRun("file.new", ["width": 4, "height": 4, "background": "white"])
        #expect(h.session.documents[0].path != nil && !h.session.documents[0].isDirty)
    }

    /// Saves document 1 over document 0's file `name`: document 0 has no file then, and can't write
    /// over the new one.
    func saveOver(_ h: Headless, _ file: URL, _ name: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let replaced = h.session.documents[0].doc.name
        let saved = try h.save(index: nil, path: name, format: nil)
        #expect(saved["warnings"]?.serialized().contains("document 0 ('\(replaced)')") == true, "\(saved.serialized())", sourceLocation: sourceLocation)
        #expect(h.session.activeIndex == 1, "the saved document is still the active one", sourceLocation: sourceLocation)
        let written = try Data(contentsOf: file)
        #expect(h.session.documents[0].path == nil && h.session.documents[0].isDirty, sourceLocation: sourceLocation)
        do {
            try h.save(index: 0, path: nil, format: nil)
            Issue.record("a save without a file", sourceLocation: sourceLocation)
        } catch { #expect("\(error)".contains("document has no path"), "\(error)", sourceLocation: sourceLocation) }
        #expect(try Data(contentsOf: file) == written, "the new file is untouched", sourceLocation: sourceLocation)
    }

    @Test func aFullSaveTakesTheFileFromTheOtherDocument() throws {
        let (inside, _, _) = try workspaceRoots("save-over-full")
        let file = inside.appendingPathComponent("a.psd")
        let h = Headless.trustedLocal()
        try twoDocuments(h, file.path)
        try saveOver(h, file, file.path)
        #expect(h.session.documents[1].path == file.path && !h.session.documents[1].isDirty, "the saved document is the file now")
    }

    @Test func aCopyTakesTheFileFromTheOtherDocumentInsideAWorkspaceToo() throws {
        let (inside, _, workspace) = try workspaceRoots("save-over-copy")
        let h = Headless.withWorkspace(workspace)
        try twoDocuments(h, "a.png")
        try saveOver(h, inside.appendingPathComponent("a.png"), "a.png")
        #expect(h.session.documents[1].path == nil, "a flat copy does not become the document's file")
        #expect(try h.open("a.png")["width"] == 4, "opening the file reads the new one")
    }

    /// A workspace save replaces a link, not the file it points to, so the document opened through it lost its file.
    @Test func aDocumentOpenedThroughALinkIsNotTheFileThatReplacedTheLink() throws {
        let (inside, _, workspace) = try workspaceRoots("save-over-link")
        let h = Headless.withWorkspace(workspace)
        try h.commandRun("file.new", ["width": 8, "height": 8, "background": "white"])
        try h.save(index: nil, path: "original.psd", format: nil)
        _ = try h.close(nil)
        try FileManager.default.createSymbolicLink(atPath: inside.appendingPathComponent("alias.psd").path, withDestinationPath: "original.psd")
        try h.open("alias.psd")
        try h.commandRun("file.new", ["width": 4, "height": 4, "background": "white"])
        try saveOver(h, inside.appendingPathComponent("alias.psd"), "alias.psd")
    }

    /// The file behind a replaced link is another file, and a document open from it keeps it.
    @Test func aDocumentOpenFromTheFileBehindAReplacedLinkKeepsIt() throws {
        let (inside, _, _) = try workspaceRoots("save-over-behind")
        let (original, alias) = (inside.appendingPathComponent("original.psd"), inside.appendingPathComponent("alias.psd"))
        let h = Headless.trustedLocal()
        try twoDocuments(h, original.path)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: original)
        let before = try Data(contentsOf: original)
        try h.save(index: nil, path: alias.path, format: nil)
        let kept = try Data(contentsOf: original) == before
        #expect((h.session.documents[0].path != nil) == kept, "detached exactly when its file was written over")
    }

    /// A copy over the saver's own file leaves the saver as that file: only the other documents lose it.
    @Test func aCopyOverTheSaversOwnFileKeepsItsPath() throws {
        let (inside, _, _) = try workspaceRoots("save-over-own")
        let file = inside.appendingPathComponent("a.psd").path
        let h = Headless.trustedLocal()
        try h.commandRun("file.new", ["width": 8, "height": 8, "background": "white"])
        try h.save(index: nil, path: file, format: nil)
        _ = try h.close(nil)
        try h.open(file)
        let saved = try h.save(index: nil, path: file, format: "png")
        #expect(saved["warnings"]?.serialized().contains("no longer has a file") == false, "\(saved.serialized())")
        #expect(h.session.documents[0].path == file && !h.session.documents[0].isDirty)
    }

    /// A layered file that can't hold the document is a copy, and is never written back without a path.
    @Test func aLesserLayeredFileIsACopyHereToo() throws {
        let (inside, _, workspace) = try workspaceRoots("save-lesser")
        let h = Headless.withWorkspace(workspace)
        try h.commandRun("file.new", ["width": 8, "height": 8, "background": "white"])
        try h.save(index: nil, path: "a.ora", format: nil)
        #expect(h.session.active?.path == "a.ora" && h.session.active?.isDirty == false, "OpenRaster holds a plain document")
        try h.commandRun("layer.newAdjustmentLayer.invert")
        let before = try Data(contentsOf: inside.appendingPathComponent("a.ora"))
        do {
            try h.save(index: nil, path: nil, format: nil)
            Issue.record("a lesser file over the original")
        } catch { #expect("\(error)".contains("it can't keep") && "\(error)".contains("adjustment layers"), "\(error)") }
        #expect(try Data(contentsOf: inside.appendingPathComponent("a.ora")) == before)
        try h.save(index: nil, path: "b.ora", format: nil)
        #expect(h.session.active?.path == "a.ora" && h.session.active?.isDirty == true)
        try h.save(index: nil, path: "b.psd", format: nil)
        #expect(h.session.active?.path == "b.psd" && h.session.active?.isDirty == false)
    }
}
