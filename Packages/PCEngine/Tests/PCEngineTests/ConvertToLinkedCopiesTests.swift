// Port of photocraft-engine (crates/engine-core/src/cmd/smart_cmds/convert_to_linked_copies_tests.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// photocraft #26917: Convert to Linked on one of several layers that share embedded contents links
// only that layer. The others stay embedded, keep their file and no longer share contents with it.
// Relink to File and Replace Contents still change every copy.

import Foundation
@testable import PCEngine
import PCDocument
import PCFoundation
import Testing

@Suite struct ConvertToLinkedCopiesTests {
    typealias F = SmartFixture
    let toLinked = "layer.smartObjects.convertToLinked"

    /// Two layers that share one embedded content: a smart object and its duplicate.
    func twoCopies() throws -> (Session, LayerId, LayerId) {
        let s = try F.session(8)
        try paint(s, PixelRect(x0: 8, y0: 6, x1: 40, y1: 30), SIMD4(0.8, 0.3, 0.1, 1))
        let first = try F.convert(s)
        let second = LayerId(try #require(try s.execute("layer.duplicate")["layer"]?.uint64Value))
        #expect(try smart(s, first).contentsId == smart(s, second).contentsId, "the fixture shares contents")
        return (s, first, second)
    }

    func paint(_ s: Session, _ r: PixelRect, _ c: SIMD4<Float>) throws {
        try s.edit("setup") { doc, active in
            let fmt = doc.pixelFormat
            doc.withRaster(of: try #require(active)) { $0.fill(r, with: fmt.components(fromRGBA: c)) }
        }
    }

    func layer(_ s: Session, _ id: LayerId) throws -> Layer { try #require(s.active?.doc.layer(id)) }
    func smart(_ s: Session, _ id: LayerId) throws -> SmartObject { try F.smart(try #require(s.active).doc, id) }
    func isLinked(_ s: Session, _ id: LayerId) throws -> Bool {
        if case .linked = try smart(s, id).source { true } else { false }
    }

    @Test func convertingOneCopyLeavesTheOtherEmbeddedAndUnchanged() throws {
        // Either copy can be the converted one, named or active.
        for (named, secondConverts) in [(true, false), (true, true), (false, true)] {
            let (s, first, second) = try twoCopies()
            let (converted, kept) = secondConverts ? (second, first) : (first, second)
            let dir = try F.dir("to-linked")
            defer { try? FileManager.default.removeItem(at: dir) }
            let before = try layer(s, kept)
            let steps = try #require(s.active).history.pastCount
            var p: [String: JSONValue] = ["path": .string(dir.appendingPathComponent("linked.pcraft").path)]
            if named { p["layer"] = .id(converted) }
            let r = try s.execute(toLinked, .object(p))
            #expect(r["instances"] == .ids([converted]), "only the target is reported as changed")
            #expect(try isLinked(s, converted), "the target is linked")
            #expect(try layer(s, kept) == before, "the other copy keeps its embedded file, contents id and pixels")
            #expect(try smart(s, converted).contentsId != smart(s, kept).contentsId, "they no longer share contents")
            #expect(s.active?.history.pastCount == steps + 1, "one history state")
        }
    }

    @Test func editingTheEmbeddedCopyAfterwardsLeavesTheLinkedOneAndItsFileAlone() throws {
        let (s, converted, kept) = try twoCopies()
        let dir = try F.dir("to-linked-edit")
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("linked.pcraft")
        try s.execute(toLinked, ["layer": .id(converted), "path": .string(path.path)])
        let linked = try layer(s, converted), embedded = try smart(s, kept)
        let file = try Data(contentsOf: path)

        try s.execute("layer.smartObjects.editContents", ["layer": .id(kept)])
        try paint(s, PixelRect(x0: 0, y0: 0, x1: 10, y1: 10), SIMD4(0, 0, 1, 1))
        try s.execute("layer.smartObjects.saveContents")
        _ = s.setActive(0)

        #expect(try smart(s, kept).cache != embedded.cache, "the edit reaches the embedded copy")
        #expect(try layer(s, converted) == linked, "the linked layer is as it was")
        #expect(try Data(contentsOf: path) == file, "its file too")
    }

    @Test func oneUndoMakesThemCopiesThatShareContentsAgainAndRedoLinksTheOne() throws {
        let (s, converted, kept) = try twoCopies()
        let before = try #require(s.active).doc.layers
        let dir = try F.dir("to-linked-undo")
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("linked.pcraft").path
        try s.execute(toLinked, ["layer": .id(converted), "path": .string(path)])

        #expect(s.undo())
        #expect(try !isLinked(s, converted) && !isLinked(s, kept))
        #expect(try smart(s, converted).contentsId == smart(s, kept).contentsId, "they share contents again")
        #expect(s.active?.doc.layers == before, "both layers are as they were")
        #expect(FileManager.default.fileExists(atPath: path), "the written file stays on disk")

        #expect(s.redo())
        #expect(try isLinked(s, converted) && !isLinked(s, kept), "redo links the one layer")
    }

    @Test func relinkAndReplaceContentsStillChangeEveryCopy() throws {
        let dir = try F.dir("relink-all")
        defer { try? FileManager.default.removeItem(at: dir) }
        let green = dir.appendingPathComponent("green.png")
        try Data(try F.png(F.solid("green", 8, 8, .rgb(0, 200.0 / 255, 0)))).write(to: green)
        for cmd in ["layer.smartObjects.relinkToFile", "layer.smartObjects.replaceContents"] {
            let (s, first, second) = try twoCopies()
            let old = try smart(s, first).source
            let r = try s.execute(cmd, ["layer": .id(first), "path": .string(green.path)])
            #expect(r["instances"] == .ids([first, second]), "\(cmd)")
            #expect(try smart(s, second).source != old, "\(cmd): the copy follows")
            #expect(try smart(s, first).source == smart(s, second).source, "\(cmd)")
            #expect(try smart(s, first).contentsId == smart(s, second).contentsId, "\(cmd): they still share contents")
        }
    }

    @Test func anOpenContentsEditorKeepsSavingIntoTheCopiesThatStayedEmbedded() throws {
        // The editor is opened from either copy; the converted one is the layer it was opened from or not.
        for fromConverted in [true, false] {
            let (s, converted, kept) = try twoCopies()
            try s.execute("layer.smartObjects.editContents", ["layer": .id(fromConverted ? converted : kept)])
            let editor = try #require(s.activeIndex)
            let dir = try F.dir("to-linked-open")
            defer { try? FileManager.default.removeItem(at: dir) }
            let path = dir.appendingPathComponent("linked.pcraft")
            _ = s.setActive(0)
            try s.execute(toLinked, ["layer": .id(converted), "path": .string(path.path)])
            #expect(SmartCommands.smartLinks(s).map(\.layer) == [kept], "the editor stays registered for the copy that kept the contents")

            let linked = try layer(s, converted), embedded = try smart(s, kept)
            let file = try Data(contentsOf: path)
            _ = s.setActive(editor)
            try paint(s, PixelRect(x0: 0, y0: 0, x1: 10, y1: 10), SIMD4(0, 0, 1, 1))
            _ = try? s.execute("layer.smartObjects.saveContents")
            _ = s.setActive(0)
            #expect(try smart(s, kept).cache != embedded.cache, "the editor's save reaches the embedded copy")
            #expect(try layer(s, converted) == linked, "and not the linked one")
            #expect(try Data(contentsOf: path) == file, "nor its file")
        }
    }
}
