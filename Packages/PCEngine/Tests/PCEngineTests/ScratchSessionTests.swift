// `ScratchSession` (AB-T-0686): a native addition, no photocraft tests to port.

import Foundation
import PCDocument
@testable import PCEngine
import PCFoundation
import Testing

@Suite struct ScratchSessionTests {
    /// A 64×48 document whose active pixel layer holds a red block with a green patch in it (at 16, 12, 8 wide).
    func session(_ services: EngineServices = EngineServices()) throws -> Session {
        let s = Session(services: services)
        try s.execute("file.new", ["width": 64, "height": 48])
        try s.execute("layer.new.layer")
        try s.edit("paint") { doc, a in
            guard let id = a else { throw EngineError.other("no layer") }
            doc.withRaster(of: id) {
                $0.fill(PixelRect(x: 8, y: 8, width: 32, height: 24), with: [1, 0, 0, 1])
                $0.fill(PixelRect(x: 16, y: 12, width: 8, height: 8), with: [0, 1, 0, 1])
            }
        }
        return s
    }

    func surface(_ doc: Document, _ s: Session) throws -> Surface {
        let id = try #require(s.active?.activeLayer)
        return try #require(doc.layer(id)?.surface)
    }

    /// A run leaves its result in the copy and nothing in the session; the commit of the same command makes the same.
    @Test func thePreviewIsTheCommit() throws {
        let s = try session()
        let before = try #require(s.active)
        let scratch = try ScratchSession(of: s)
        let shown = try scratch.run("filter.blur.gaussianBlur", ["radius": 3])
        #expect(shown != scratch.base && scratch.document == shown && scratch.base == before.doc)
        #expect(s.active?.doc == before.doc && s.active?.revision == before.revision && s.active?.history.pastCount == before.history.pastCount)
        #expect(scratch.revision == before.revision)
        try s.execute("filter.blur.gaussianBlur", ["radius": 3])
        let made = try #require(s.active?.doc)
        #expect(try surface(made, s) == surface(shown, s))
    }

    /// Every run starts from the base: a rerun does not stack on the last.
    @Test func rerunsStartFromTheBase() throws {
        let s = try session()
        let scratch = try ScratchSession(of: s)
        let once = try scratch.run("filter.blur.gaussianBlur", ["radius": 2])
        let again = try scratch.run("filter.blur.gaussianBlur", ["radius": 2])
        #expect(try surface(once, s) == surface(again, s))
        let layers = scratch.base.allLayerIds.count
        try scratch.run("layer.new.layer")
        #expect(try scratch.run("layer.new.layer").allLayerIds.count == layers + 1)
    }

    /// A rerun starts from the base's targets, tool state and module state too, not the last run's.
    @Test func rerunsStartFromTheBasesTargetsAndState() throws {
        let s = try session()
        let active = try #require(s.active?.activeLayer)
        let scratch = try ScratchSession(of: s)
        try scratch.run { session in
            try session.execute("select.all")
            try session.execute("edit.copy")
            try session.execute("layer.new.layer")
            session.tools.foreground = SIMD4(0, 1, 1, 1)
        }
        #expect(scratch.disabledReason("edit.pasteSpecial.pasteInPlace") != nil, "the last run's copy is gone")
        let filled = try scratch.run("edit.fillForeground")
        #expect(filled.allLayerIds.count == scratch.base.allLayerIds.count)
        #expect(filled.layer(active)?.surface?.rgba(x: 2, y: 2) == SIMD4(0, 0, 0, 1), "the base's active layer, in the base's foreground colour")
    }

    /// The copy has the session's targeted layer, selection, tool colours and module state.
    @Test func targetsSelectionToolsAndStateComeAlong() throws {
        let s = try session()
        try s.execute("select.rect", ["x": 8, "y": 8, "width": 8, "height": 8])
        try s.execute("edit.copy")
        try s.execute("select.rect", ["x": 50, "y": 40, "width": 6, "height": 4])
        s.tools.foreground = SIMD4(0, 0, 1, 1)
        let scratch = try ScratchSession(of: s)
        let filled = try surface(try scratch.run("edit.fillForeground"), s)
        #expect(filled.rgba(x: 52, y: 42) == SIMD4(0, 0, 1, 1), "the foreground colour, on the active layer")
        #expect(filled.rgba(x: 48, y: 42).w == 0, "inside the selection only")
        // The session clipboard is module state: Paste in the copy has it.
        #expect(scratch.disabledReason("edit.paste") == nil)
        #expect(try scratch.run("edit.paste").allLayerIds.count == scratch.base.allLayerIds.count + 1)
    }

    /// Several commands as one run; a run that is refused throws and leaves the last result standing.
    @Test func severalCommandsAndARefusedRun() throws {
        let s = try session()
        let scratch = try ScratchSession(of: s)
        let both = try scratch.run { session in
            try session.execute("layer.new.layer", ["name": "Above"])
            try session.execute("edit.fill", ["color": "#00ff00"])
        }
        #expect(both.allLayerIds.count == scratch.base.allLayerIds.count + 1)
        #expect(scratch.disabledReason("edit.pasteSpecial.pasteInPlace") != nil)
        #expect(throws: EngineError.self) { try scratch.run("edit.pasteSpecial.pasteInPlace") }
        #expect(scratch.document == both)
    }

    /// A preview stays off the system clipboard, and keeps the session's command gate.
    @Test func theSystemClipboardIsLeftAloneAndTheGateKept() throws {
        let os = FakeClipboard()
        let s = try session(EngineServices(clipboard: os))
        let scratch = try ScratchSession(of: s)
        try scratch.run("edit.copy")
        #expect(os.writes == 0 && os.reads == 0)
        s.authorize = { id, _ in if id == "edit.fill" { throw EngineError.other("refused by the gate") } }
        let gated = try ScratchSession(of: s)
        #expect(throws: EngineError.self) { try gated.run("edit.fill", ["color": "#00ff00"]) }
        try gated.run("layer.new.layer")
    }

    /// `stop` ends the run under way, for a command that checks (a job command); the next run is its own.
    @Test func stopEndsTheRunUnderWay() throws {
        let s = try session()
        try s.execute("select.rect", ["x": 16, "y": 12, "width": 8, "height": 8])
        let scratch = try ScratchSession(of: s)
        let stop = scratch.stop
        stop()
        #expect(throws: EngineError.self) {
            try scratch.run { session in
                stop()
                try session.execute("paint.contentAwareMove", ["offset": [20, 0]])
            }
        }
        #expect(scratch.document == scratch.base)
        #expect(try scratch.run("paint.contentAwareMove", ["offset": [20, 0]]) != scratch.base, "a stop before a run does not reach it")
    }

    /// A job command awaited, and a copy made from a seed on another thread.
    @Test func aJobCommandAndACopyMadeElsewhere() async throws {
        let s = try session()
        try s.execute("select.rect", ["x": 16, "y": 12, "width": 8, "height": 8])
        let seed = try s.scratchSeed()
        let base = seed.document.doc
        let filled = try await Task.detached { () -> Document in
            let scratch = try ScratchSession(seed)
            return try await scratch.runAsync("edit.contentAwareFill")
        }.value
        #expect(filled != base && s.active?.doc == base)
    }

    @Test func noDocumentNoCopy() {
        #expect(throws: EngineError.self) { _ = try ScratchSession(of: Session()) }
    }
}
