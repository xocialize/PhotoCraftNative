// Port of photocraft-engine-paint (crates/engine-paint/src/brush_selected_areas_channel_tests.rs, #17641), MIT OR Apache-2.0,
// © ArtCraft Team and the PhotoCraft contributors.
//
// A saved alpha channel stores the gray it shows. Selected Areas reads its black as selected, so every tool and blend mode
// paints it as it does a Masked Areas channel. (`targeted_object_form_loads_like_the_string_form` isn't ported: Load Selection
// doesn't take "targeted" here.)

import Foundation
import PCDocument
@testable import PCEngine
import PCFoundation
import Testing

@Suite struct SelectedAreasChannelTests {
    func session(_ indicates: String) throws -> Session {
        let s = Session()
        try s.execute("file.new", ["width": 64, "height": 32, "background": "white"])
        try s.execute("channel.new", ["name": "Alpha 1"])
        try s.execute("channel.options", ["channel": "Alpha 1", "indicates": .string(indicates)])
        return s
    }

    func doc(_ s: Session) -> Document { s.active!.doc }
    func plane(_ s: Session, _ i: Int = 0) -> [Float] { doc(s).channels[i].surface.readRegion(doc(s).bounds) }

    func loaded(_ s: Session) throws -> [Float] {
        try s.execute("select.loadSelection", ["channel": "Alpha 1"])
        return doc(s).selection?.readRegion(doc(s).bounds) ?? [Float](repeating: 0, count: plane(s).count)
    }

    func dab(_ x: Double, _ color: String, _ extra: JSONValue = [:]) -> JSONValue {
        JSONValue.object(["points": [[.number(x), 12.5]], "size": 7, "hardness": 1, "opacity": 1, "flow": 1, "color": .string(color)]).merging(extra)
    }

    @Test func switchingColorIndicatesInvertsThePlaneAndKeepsItsSelection() throws {
        let s = try session("masked")
        try s.execute("paint.stroke", dab(12.5, "#767676"))
        let masked = plane(s), selection = try loaded(s)
        try s.execute("channel.options", ["channel": "Alpha 1", "indicates": "selected"])
        let selected = plane(s)
        #expect(zip(masked, selected).allSatisfy { abs($0 + $1 - 1) <= 0.5 / 255 }, "the shown gray inverts: 118 reads 137, 0 reads 255")
        #expect(try loaded(s) == selection, "the channel loads the same selection")
        try s.execute("channel.options", ["channel": "Alpha 1", "indicates": "selected"])
        #expect(plane(s) == selected, "choosing the same option changes nothing")
        try s.execute("channel.options", ["channel": "Alpha 1", "indicates": "masked"])
        #expect(plane(s) == masked, "switching back restores the plane")
    }

    @Test func brushBlackSelectsOnSelectedAreasAndWhiteOnMaskedAreas() throws {
        for (indicates, black, white) in [("selected", Float(1), Float(0)), ("masked", 0, 1)] {
            let s = try session(indicates)
            for (color, x) in [("#000000", 12.5), ("#ffffff", 32.5)] {
                let p = dab(x, color)
                let live = try BrushCommands.LiveStroke.begin(s, p.setting("target", ["channel": 0]))
                try s.execute("paint.stroke", p)
                #expect(live.doc.channels[0].surface.readRegion(doc(s).bounds) == plane(s), "the live preview matches the stroke")
            }
            let sel = try loaded(s)
            let row = 12 * 64
            #expect(sel[row + 12] == black && sel[row + 32] == white && sel[row + 52] == 0, "\(indicates): black, white, untouched")
        }
    }

    /// Every writer paints the shown gray: on either option the same strokes leave the same plane (from the same shown gray),
    /// and the loaded selections are each other's inverse.
    @Test func everyToolAndBlendModePaintsTheShownGrayOnEitherOption() throws {
        let strokes: [(String, JSONValue)] = [
            ("paint.stroke", dab(8.5, "#000000")),
            ("paint.stroke", dab(20.5, "#666666", ["mode": "multiply"])),
            ("paint.stroke", dab(32.5, "#333333", ["mode": "screen"])),
            ("paint.stroke", dab(44.5, "#000000", ["mode": "lighten"])),
            ("paint.pencil", ["points": [[56.5, 12.5]], "size": 5, "color": "#000000"]),
            ("paint.stroke", dab(20.5, "#000000", ["erase": true])),
            ("paint.stroke", dab(32.5, "#000000", ["mode": "clear"])),
        ]
        var planes: [[Float]] = [], selections: [[Float]] = []
        for indicates in ["masked", "selected"] {
            let s = try session(indicates)
            // The same shown start, 50 % gray, under both options.
            try s.execute("edit.fill", ["color": "#808080", "target": ["channel": 0]])
            s.tools.foreground = SIMD4(0, 0, 0, 1)
            s.tools.background = SIMD4(0, 0, 0, 1)
            for (id, p) in strokes { try s.execute(id, p) }
            planes.append(plane(s))
            selections.append(try loaded(s))
        }
        #expect(planes[0] == planes[1], "the stored gray does not depend on Color Indicates")
        #expect(planes[0].contains { $0 < 0.25 } && planes[0].contains { $0 > 0.5 }, "the strokes changed the plane")
        #expect(zip(selections[0], selections[1]).allSatisfy { abs($0 + $1 - 1) <= 1.0 / 255 }, "Selected Areas loads the inverse")
    }

    @Test func saveSelectionCombinesStrengthsOnASelectedAreasChannel() throws {
        let s = try session("selected")
        try s.execute("select.rect", ["x": 2, "y": 2, "width": 8, "height": 8])
        try s.execute("select.saveSelection", ["channel": "Alpha 1", "operation": "replace"])
        #expect(doc(s).channels[0].surface.sampleChannel(x: 4, y: 4, 0) == 0, "the saved selection shows black")
        try s.execute("select.rect", ["x": 30, "y": 2, "width": 8, "height": 8])
        try s.execute("select.saveSelection", ["channel": "Alpha 1", "operation": "add"])
        try s.execute("select.deselect")
        let sel = try loaded(s)
        let row = 4 * 64
        #expect(sel[row + 4] == 1 && sel[row + 32] == 1 && sel[row + 20] == 0, "both rectangles load selected, the rest not")
    }

    @Test func aNewSelectedAreasChannelStartsWhiteWithNothingSelected() throws {
        let s = Session()
        try s.execute("file.new", ["width": 16, "height": 16])
        try s.execute("select.rect", ["x": 0, "y": 0, "width": 4, "height": 4])
        try s.execute("channel.new", ["name": "Alpha 1", "indicates": "selected"])
        #expect(plane(s).allSatisfy { $0 == 1 }, "an empty Selected Areas channel shows white")
        try s.execute("select.deselect")
        #expect(try loaded(s).allSatisfy { $0 == 0 }, "and loads nothing")

        try s.execute("select.rect", ["x": 0, "y": 0, "width": 4, "height": 4])
        try s.execute("channel.new", ["name": "Alpha 2", "indicates": "selected", "fill": "selection"])
        let c = doc(s).channels[1].surface
        #expect(c.sampleChannel(x: 1, y: 1, 0) == 0 && c.sampleChannel(x: 8, y: 8, 0) == 1, "the selection shows black")
    }
}
