// History groups (AB-T-0686): several commands as one history step, none where nothing changed, and a way to take a
// group back. The scenarios are the ones PixelAgencyEditor's own grouping covers (`EditorModel.beginEdit`, `endEdit`,
// `abandonEdit`, `takeBackLastStep`), so the editor can use the engine's.

import Foundation
@testable import PCEngine
import PCDocument
import PCFoundation
import Testing

@Suite struct HistoryGroupTests {
    static func session() throws -> Session {
        let s = Session()
        try s.execute("file.new", ["width": 32, "height": 32, "background": "white"])
        return s
    }

    static func labels(_ s: Session) -> [String] { s.active?.history.entries ?? [] }
    static func past(_ s: Session) -> Int { s.active?.history.pastCount ?? -1 }
    /// A history's rows and where it stands in them (`History` isn't `Equatable`).
    static func shape(_ s: Session) -> String {
        guard let h = s.active?.history else { return "none" }
        return "\(h.entries) past \(h.pastCount) redo \(h.canRedo) \(h.redoLabels)"
    }

    @Test func severalCommandsAreOneStepUnderTheGroupsName() throws {
        let s = try Self.session()
        let before = try #require(s.active?.doc)
        let steps = Self.past(s)
        s.beginHistoryGroup("Drag")
        try s.execute("layer.new.layer")
        try s.execute("layer.setProps", ["opacity": 0.5])
        try s.execute("layer.setProps", ["opacity": 0.25])
        #expect(s.isInHistoryGroup)
        s.endHistoryGroup()
        #expect(!s.isInHistoryGroup)
        #expect(Self.past(s) == steps + 1)
        #expect(s.active?.history.undoLabel == "Drag")
        let after = try #require(s.active?.doc)
        #expect(after.layers.count == before.layers.count + 1 && after.layers.last?.opacity == 0.25)
        // One undo takes the whole group back, one redo brings it all again.
        #expect(s.undo())
        #expect(s.active?.doc == before)
        #expect(s.redo())
        #expect(s.active?.doc == after)
    }

    @Test func aGroupThatChangesNothingLeavesNoStepAndKeepsRedoAndTheSavedState() throws {
        let s = try Self.session()
        try s.execute("layer.new.layer")
        #expect(s.undo())
        let history = Self.shape(s)
        try s.updateActive { $0.savedRevision = $0.revision }
        #expect(s.active?.isDirty == false)

        // A command that records a step though nothing changed, and one that changes and one that changes back.
        s.beginHistoryGroup("Nothing")
        try s.edit("Touch") { _, _ in }
        try s.execute("layer.setProps", ["opacity": 0.5])
        try s.execute("layer.setProps", ["opacity": 1])
        s.endHistoryGroup()
        #expect(Self.shape(s) == history, "the history it had, redo included")
        #expect(s.active?.history.canRedo == true)
        #expect(s.active?.isDirty == false)

        // An empty group, and ending one that was never begun, do nothing.
        s.beginHistoryGroup("Empty")
        s.endHistoryGroup()
        s.endHistoryGroup()
        #expect(Self.shape(s) == history)
    }

    @Test func aCommandsOwnCoalesceKeyStillJoinsTheGroup() throws {
        let s = try Self.session()
        try s.execute("layer.new.layer")
        let steps = Self.past(s)
        // Without a group, a shared key makes one step of these two; a different key a second.
        s.beginHistoryGroup("Panel")
        try s.execute("layer.setProps", ["opacity": 0.75, "coalesce": "slider-a"])
        try s.execute("layer.setProps", ["opacity": 0.5, "coalesce": "slider-a"])
        try s.execute("layer.setProps", ["fillOpacity": 0.5, "coalesce": "slider-b"])
        s.endHistoryGroup()
        #expect(Self.past(s) == steps + 1 && s.active?.history.undoLabel == "Panel")
        // The group's step never merges into a later command's, whatever key that passes.
        try s.execute("layer.setProps", ["opacity": 0.25, "coalesce": "slider-a"])
        #expect(Self.past(s) == steps + 2)
    }

    @Test func undoRestoresTheLayersTargetedAtTheStartAndRedoTheOnesAtTheEnd() throws {
        let s = try Self.session()
        let background = try #require(s.active?.activeLayer)
        s.beginHistoryGroup("Add Two")
        try s.execute("layer.new.layer")
        try s.execute("layer.new.layer")
        s.endHistoryGroup()
        let top = try #require(s.active?.activeLayer)
        #expect(top != background)
        #expect(s.undo())
        #expect(s.active?.activeLayer == background)
        #expect(s.redo())
        #expect(s.active?.activeLayer == top)
    }

    @Test func nestedGroupsAreTheOutermostOnesStep() throws {
        let s = try Self.session()
        let steps = Self.past(s)
        s.beginHistoryGroup("Outer")
        try s.execute("layer.new.layer")
        s.beginHistoryGroup("Inner")
        try s.execute("layer.setProps", ["opacity": 0.5])
        s.endHistoryGroup()
        #expect(s.isInHistoryGroup)
        try s.execute("layer.setProps", ["fillOpacity": 0.5])
        s.endHistoryGroup()
        #expect(Self.past(s) == steps + 1 && s.active?.history.undoLabel == "Outer")
    }

    @Test func anAbandonedGroupLeavesTheDocumentAndItsHistoryAsTheyWere() throws {
        let s = try Self.session()
        try s.execute("layer.new.layer")
        #expect(s.undo())
        try s.updateActive { $0.savedRevision = $0.revision }
        let doc = try #require(s.active?.doc), history = Self.shape(s), target = s.active?.activeLayer
        s.beginHistoryGroup("Duplicate Drag")
        try s.execute("layer.new.layer")
        try s.execute("layer.setProps", ["opacity": 0.5])
        s.abandonHistoryGroup()
        #expect(!s.isInHistoryGroup)
        #expect(s.active?.doc == doc && Self.shape(s) == history && s.active?.activeLayer == target)
        #expect(s.active?.history.canRedo == true, "the redo it had, not the group's")
        #expect(s.active?.isDirty == false)
        // Inside a nested group, abandoning ends only that one.
        s.beginHistoryGroup("Outer")
        try s.execute("layer.new.layer")
        s.beginHistoryGroup("Inner")
        s.abandonHistoryGroup()
        #expect(s.isInHistoryGroup)
        s.endHistoryGroup()
        #expect(s.active?.history.undoLabel == "Outer")
    }

    @Test func anUndoInsideAGroupIsPartOfIt() throws {
        let s = try Self.session()
        try s.execute("layer.new.layer")
        let withLayer = try #require(s.active?.doc)
        let steps = Self.past(s)
        s.beginHistoryGroup("Step Back")
        #expect(s.undo())
        s.endHistoryGroup()
        #expect(Self.past(s) == steps + 1 && s.active?.history.undoLabel == "Step Back")
        #expect(s.undo())
        #expect(s.active?.doc == withLayer)
    }

    @Test func aFailureInsideTheWrapperKeepsWhatWasDoneAsOneStep() throws {
        let s = try Self.session()
        let steps = Self.past(s)
        #expect(throws: EngineError.self) {
            try s.withHistoryGroup("Script") {
                try s.execute("layer.new.layer")
                try s.execute("layer.setProps", ["opacity": 0.5])
                try s.execute("no.such.command")
            }
        }
        #expect(!s.isInHistoryGroup)
        #expect(Self.past(s) == steps + 1 && s.active?.history.undoLabel == "Script")
        #expect(s.active?.doc.layers.last?.opacity == 0.5)
    }

    @Test func eachDocumentTouchedGetsItsOwnStepAndAClosedOneIsSkipped() throws {
        let s = try Self.session()
        let first = try #require(s.active?.id)
        s.beginHistoryGroup("Both")
        try s.execute("layer.new.layer")
        try s.execute("file.new", ["width": 16, "height": 16, "background": "white"])
        let second = try #require(s.active?.id)
        try s.execute("layer.new.layer")
        try s.execute("layer.new.layer")
        s.endHistoryGroup()
        let docs = s.documents
        #expect(docs.first { $0.id == first }?.history.undoLabel == "Both")
        #expect(docs.first { $0.id == second }?.history.undoLabel == "Both")
        #expect(docs.first { $0.id == second }?.history.pastCount == 1)

        s.beginHistoryGroup("Closed")
        try s.execute("layer.new.layer")
        try s.execute("file.close", ["force": true])
        s.endHistoryGroup()
        #expect(!s.isInHistoryGroup)
    }
}
