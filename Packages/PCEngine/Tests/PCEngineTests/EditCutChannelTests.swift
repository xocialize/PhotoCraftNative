// Port of photocraft-engine (crates/engine-core/src/cmd/edit_cut_channel_tests.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// photocraft #31169: Edit › Cut in Quick Mask, or with an alpha channel targeted, cuts that channel and leaves every
// layer alone.

import Foundation
import PCDocument
@testable import PCEngine
import PCFoundation
import Testing

struct EditCutChannelTests {
    /// A white Background below a layer with a red square from 4,4 to 12,12, in `mode` and `depth`.
    func session(_ mode: String = "rgb", _ depth: Int = 8) throws -> Session {
        let s = Session()
        try s.execute("file.new", ["width": 32, "height": 32, "mode": .string(mode), "depth": .int(depth)])
        try s.execute("layer.new.layer")
        try s.execute("select.rect", ["x": 4, "y": 4, "width": 8, "height": 8])
        try s.execute("edit.fill", ["contents": "color", "color": "#c81e28"])
        try s.execute("select.deselect")
        return s
    }

    func select(_ s: Session, _ at: Int, _ size: Int) throws {
        try s.execute("select.rect", ["x": .int(at), "y": .int(at), "width": .int(size), "height": .int(size)])
    }

    func doc(_ s: Session) throws -> Document { try #require(s.active).doc }
    func quick(_ s: Session, _ at: Int32) throws -> Float { try #require(try doc(s).quickMask?.surface.pixel(x: at, y: at).first) }
    func clip(_ s: Session, _ at: Int32) -> [Float] { EditCommands.clipboard(s)?.surface.pixel(x: at, y: at) ?? [] }
    func steps(_ s: Session) -> Int { s.active?.history.entries.count ?? 0 }

    @Test(arguments: [("rgb", 8), ("rgb", 16), ("rgb", 32), ("cmyk", 8), ("grayscale", 8)])
    func cutInQuickMaskCutsTheMaskAndKeepsTheLayers(_ mode: String, _ depth: Int) throws {
        let s = try session(mode, depth)
        // The mask is white from 0,0 to 8,8. The cut area overlaps it and lies on the red square.
        try select(s, 0, 8)
        try s.execute("select.editInQuickMaskMode", ["on": true])
        try select(s, 4, 8)
        s.tools.background = SIMD4(0, 0, 0, 1)
        let layers = try doc(s).layers
        let before = steps(s)
        #expect(try quick(s, 5) == 1 && quick(s, 10) == 0)
        #expect(s.isEnabled("edit.cut"))

        try s.execute("edit.cut")
        #expect(try quick(s, 5) == 0, "the selected part takes the background colour")
        #expect(try quick(s, 1) == 1, "the rest of the mask stays")
        #expect(try doc(s).layers == layers, "no layer changes")
        #expect(clip(s, 5) == [1, 1] && clip(s, 10) == [0, 1], "the old grey values")
        #expect(steps(s) == before + 1, "one step")

        #expect(s.undo())
        #expect(try quick(s, 5) == 1, "one undo restores the mask")
    }

    @Test func cutInQuickMaskWithoutASelectionIsGreyedAndChangesNothing() throws {
        let s = try session()
        try s.execute("edit.copy")
        let copied = try #require(EditCommands.clipboard(s)?.surface)
        try s.execute("select.editInQuickMaskMode", ["on": true])
        let before = try doc(s), count = steps(s)
        #expect(!s.isEnabled("edit.cut"))
        #expect(s.isEnabled("edit.copy"), "Copy takes the whole mask")
        #expect(throws: (any Error).self) { try s.execute("edit.cut") }
        #expect(try doc(s) == before)
        #expect(EditCommands.clipboard(s)?.surface == copied)
        #expect(steps(s) == count)
    }

    @Test func copyInQuickMaskTakesTheMask() throws {
        let s = try session()
        try select(s, 0, 8)
        try s.execute("select.editInQuickMaskMode", ["on": true])
        try s.execute("edit.copy")
        #expect(clip(s, 5) == [1, 1] && clip(s, 10) == [0, 1])
    }

    /// The channel targeted in the Channels panel, then one named in the call.
    @Test func cutWithAnAlphaChannelAsTheTargetCutsOnlyThatChannel() throws {
        let cases: [(JSONValue, JSONValue)] = [(["alpha": 0], [:]), ("composite", ["target": ["channel": 0]])]
        for (panel, params) in cases {
            let s = try session()
            for _ in 0..<2 { try s.execute("channel.new", ["fill": "white"]) }
            try s.execute("channel.target", ["channel": panel])
            try select(s, 4, 8)
            s.tools.background = SIMD4(0, 0, 0, 1)
            let layers = try doc(s).layers
            try s.execute("edit.cut", params)
            func channel(_ i: Int, _ at: Int32) throws -> Float { try #require(try doc(s).channels[i].surface.pixel(x: at, y: at).first) }
            #expect(try channel(0, 5) == 0 && channel(0, 20) == 1 && channel(1, 5) == 1, "\(panel) \(params)")
            #expect(try doc(s).layers == layers, "\(panel) \(params): no layer changes")
            #expect(clip(s, 5) == [1, 1], "\(panel) \(params)")
        }
    }

    @Test func cutOnAMissingChannelIsRefused() throws {
        let s = try session()
        try select(s, 4, 8)
        let before = try doc(s)
        let targets: [JSONValue] = ["quickMask", ["channel": 3]]
        for target in targets {
            let params: JSONValue = ["target": target]
            #expect(!s.isEnabled("edit.cut", params), "\(params)")
            #expect(throws: (any Error).self, "\(params)") { try s.execute("edit.cut", params) }
            #expect(try doc(s) == before, "\(params)")
        }
    }

    @Test(arguments: [8, 16, 32]) func cutWithAWhiteBackgroundLeavesNoInkInASpotChannel(_ depth: Int) throws {
        for command in ["edit.cut", "edit.clear"] {
            let s = try session("rgb", depth)
            try select(s, 0, 16)
            try s.execute("channel.newSpot")
            try s.execute("channel.target", ["channel": ["alpha": 0]])
            try select(s, 4, 8)
            s.tools.background = SIMD4(1, 1, 1, 1)
            func ink(_ at: Int32) throws -> Float { try #require(try doc(s).channels[0].surface.pixel(x: at, y: at).first) }
            #expect(try ink(5) == 1 && ink(14) == 1)
            try s.execute(command)
            #expect(try ink(5) == 0 && ink(14) == 1 && ink(20) == 0, "\(command): only the cut area loses its ink")
            if command == "edit.cut" { #expect(clip(s, 5) == [0, 1], "the clip holds the ink's tone") }
        }
    }

    @Test func anEmptyCutKeepsTheClipboardAndTheMask() throws {
        let s = try session()
        try s.execute("edit.copy")
        let held = try #require(EditCommands.clipboard(s)?.surface)
        try s.execute("select.editInQuickMaskMode", ["on": true])
        try s.edit("off the canvas") { doc, _ in
            var m = Surface(format: .gray8)
            m.fill(PixelRect(x0: 40, y0: 40, x1: 50, y1: 50), with: [1])
            doc.selection = m
        }
        let before = try doc(s)
        #expect(throws: (any Error).self) { try s.execute("edit.cut") }
        #expect(EditCommands.clipboard(s)?.surface == held)
        #expect(try doc(s) == before)
    }
}
