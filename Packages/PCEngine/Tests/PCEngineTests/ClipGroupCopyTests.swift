// Port of photocraft's tests for clip groups that are copied or grouped (clip_group.rs, layers_panel_parity_tests.rs,
// group_from_layers_clipping_tests.rs, layer_copy_cmds/tests.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft
// contributors: a drag with Option, Duplicate Layer, Group Layers and a copy into another document keep clipping masks
// whole, and an offset copy carries its unlinked masks.

import PCDocument
@testable import PCEngine
import PCFoundation
import Testing

struct ClipGroupCopyTests {
    /// A 16×16 document of the layers `names`, bottom to top; a trailing `*` clips the layer.
    private func stack(_ names: String, background: Bool = false) throws -> Session {
        let s = Session()
        try s.execute("file.new", ["width": 16, "height": 16, "background": background ? "white" : "transparent"])
        try add(s, names)
        if !background, let first = s.active?.doc.layers.first, !names.split(separator: " ").contains(Substring(first.name)) {
            try s.execute("layer.delete", ["layer": .id(first.id)])
        }
        #expect(shown(s) == (background ? "Background " : "") + names)
        return s
    }

    @discardableResult private func add(_ s: Session, _ names: String) throws -> [LayerId] {
        var ids: [LayerId] = []
        for n in names.split(separator: " ") {
            let clipped = n.hasSuffix("*")
            let id = try layerResult(try s.execute("layer.new.layer", ["name": .string(String(clipped ? n.dropLast() : n))]))
            if clipped { try s.execute("layer.setProps", ["layer": .id(id), "clipped": true]) }
            ids.append(id)
        }
        return ids
    }

    /// The stack bottom to top, `*` marking clipped layers and braces a group's children.
    private func shown(_ s: Session) -> String {
        func list(_ layers: some Sequence<Layer>) -> String {
            layers.map { l in l.name + (l.clipped ? "*" : "") + (l.children.map { "{" + list($0) + "}" } ?? "") }.joined(separator: " ")
        }
        return s.active.map { list($0.doc.layers) } ?? ""
    }

    private func id(_ s: Session, _ name: String) throws -> LayerId {
        var found: LayerId?
        try #require(s.active).doc.forEachLayer { _, _, l in if l.name == name { found = l.id } }
        return try #require(found, "no layer \(name)")
    }

    private func select(_ s: Session, _ names: [String]) throws {
        for (i, n) in names.enumerated() { try s.execute("layer.select", ["layer": .id(try id(s, n)), "mode": i == 0 ? "replace" : "add"]) }
    }

    /// Copies dropped together keep their clip group when the base is part of the drag, unless they are dropped inside
    /// another group, which they join (photocraft a52d2b6c1, 73142becb).
    @Test func copiesDraggedTogetherKeepTheirClipGroup() throws {
        let cases: [([String], String, String, String)] = [
            (["B", "C1"], "U", "above", "B C1* C2* U B copy C1 copy*"),
            (["C1"], "U", "above", "B C1* C2* U C1 copy"),
            (["B", "C1"], "C1", "above", "B C1* B copy* C1 copy* C2* U"),
            (["B", "C1"], "C2", "below", "B C1* B copy* C1 copy* C2* U"),
            (["B", "C1"], "B", "above", "B B copy* C1 copy* C1* C2* U"),
            (["B", "C1"], "C2", "above", "B C1* C2* B copy C1 copy* U"),
        ]
        for (names, target, position, want) in cases {
            let s = try stack("B C1* C2* U")
            let ids = try names.map { try id(s, $0) }
            try s.execute("layer.moveTo", ["layers": .ids(ids), "target": .id(try id(s, target)), "position": .string(position), "copy": true])
            #expect(shown(s) == want, "\(names) \(position) \(target)")
            #expect(s.undo())
            #expect(shown(s) == "B C1* C2* U", "undo")
        }
    }

    /// Duplicate Layer releases the clipped layers above the copies, which keep the clipping of their sources
    /// (photocraft #32898); several copies go above the topmost original as one block (#11915).
    @Test func duplicateLayerReleasesTheClippedLayersAboveTheCopies() throws {
        for (names, want) in [
            (["B"], "B B copy C1 C2"),
            (["C1"], "B C1* C1 copy* C2"),
            (["B", "C1"], "B C1* B copy C1 copy* C2"),
            (["B", "C1", "C2"], "B C1* C2* B copy C1 copy* C2 copy*"),
            (["C2"], "B C1* C2* C2 copy*"),
            (["C1", "C2"], "B C1* C2* C1 copy* C2 copy*"),
        ] {
            let s = try stack("B C1* C2*")
            try select(s, names)
            try s.execute("layer.duplicate")
            #expect(shown(s) == want, "\(names)")
            #expect(s.undo())
            #expect(shown(s) == "B C1* C2*", "\(names): undo")
        }
    }

    /// Layer Via Copy of one layer takes the copy out of its clip group and leaves the layers above clipped, now to the
    /// copy; of several layers it does what Duplicate Layer does (all measured in Photoshop 28.1).
    @Test func layerViaCopyReleasesTheCopyOfOneLayer() throws {
        for (names, want) in [
            (["C1"], "B C1* C1 copy C2*"),
            (["B"], "B B copy C1* C2*"),
            (["C2"], "B C1* C2* C2 copy"),
            (["B", "C1"], "B C1* B copy C1 copy* C2"),
            (["C1", "C2"], "B C1* C2* C1 copy* C2 copy*"),
            (["B", "C1", "C2"], "B C1* C2* B copy C1 copy* C2 copy*"),
        ] {
            let s = try stack("B C1* C2*")
            try select(s, names)
            try s.execute("layer.new.layerViaCopy")
            #expect(shown(s) == want, "\(names)")
            #expect(s.undo())
            #expect(shown(s) == "B C1* C2*", "\(names): undo")
        }
    }

    /// Layer Via Copy of a folder releases the clipped layers above its copy, as Duplicate Layer does (Photoshop 28.1).
    @Test func layerViaCopyOfAFolderReleasesTheLayersAbove() throws {
        for command in ["layer.new.layerViaCopy", "layer.duplicate"] {
            let s = try stack("B F U")
            try select(s, ["F"])
            try s.execute("layer.groupLayers", ["name": "G"])
            try s.execute("layer.setProps", ["layer": .id(try id(s, "U")), "clipped": true])
            #expect(shown(s) == "B G{F} U*")
            try select(s, ["G"])
            try s.execute(.init(command))
            #expect(shown(s).hasPrefix("B G{F} G copy{F") && shown(s).hasSuffix("} U"), "\(command): \(shown(s))")
        }
    }

    /// The layer made from selected pixels is never clipped, and the clipped layers above it stay clipped (measured in
    /// Photoshop 28.1).
    @Test func layersMadeFromSelectedPixelsAreNotClipped() throws {
        for command in ["layer.new.layerViaCopy", "layer.new.layerViaCut"] {
            for (name, want) in [("C1", "B C1* Layer 1 C2*"), ("B", "B Layer 1 C1* C2*"), ("C2", "B C1* C2* Layer 1")] {
                let s = try stack("B C1* C2*")
                try select(s, [name])
                try s.execute("edit.fill", ["contents": "color", "color": "#ff0000"])
                try s.execute("select.rect", ["x": 2, "y": 2, "width": 8, "height": 8])
                try s.execute(.init(command))
                #expect(shown(s) == want, "\(command) on \(name)")
            }
        }
    }

    /// The copy of a layer from another group joins the block in the topmost original's parent.
    @Test func copiesOfASelectionAcrossGroupsLandTogether() throws {
        let s = try stack("A B C")
        try select(s, ["A"])
        try s.execute("layer.groupLayers", ["name": "G"])
        #expect(shown(s) == "G{A} B C")
        try select(s, ["A", "B"])
        try s.execute("layer.duplicate")
        #expect(shown(s) == "G{A} B A copy B copy C")
        #expect(try LayerMulti.selected(s) == [id(s, "A copy"), id(s, "B copy")])
    }

    /// A base takes the layers clipped to it into the group, selected or not; a clipped layer that goes in without its
    /// base is released. The new group is never clipped (photocraft #14713, measured in Photoshop).
    @Test func groupingLayersKeepsClipGroupsWhole() throws {
        for command in ["layer.new.groupFromLayers", "layer.groupLayers"] {
            for (names, want) in [
                (["Green"], "Background Red G{Green} Blue"),
                (["Red"], "Background G{Red Green*} Blue"),
                (["Red", "Green"], "Background G{Red Green*} Blue"),
                (["Green", "Blue"], "Background Red G{Green Blue}"),
                (["Blue"], "Background Red Green* G{Blue}"),
            ] {
                let s = try stack("Red Green* Blue", background: true)
                try select(s, names)
                let past = pastCount(s)
                try s.execute(command, ["name": "G"])
                #expect(shown(s) == want, "\(command) on \(names)")
                #expect(pastCount(s) == past + 1, "one history step")
                #expect(s.undo())
                #expect(shown(s) == "Background Red Green* Blue", "undo")
            }
        }
        // Green, clipped to Red, must not end up clipped to Low.
        let s = try stack("Low Red Green* Blue", background: true)
        try select(s, ["Low", "Green"])
        try s.execute("layer.groupLayers", ["name": "G"])
        #expect(shown(s) == "Background Red G{Low Green} Blue")
    }

    /// Layers copied into another document join the clip group they land in: its layers would otherwise clip to them.
    @Test func layersCopiedIntoAClipGroupOfAnotherDocumentJoinIt() throws {
        for (active, want) in [("B", "B T* U* C1* C2*"), ("C2", "B C1* C2* T U*")] {
            let s = try stack("B C1* C2*")
            try select(s, [active])
            try s.execute("file.new", ["width": 16, "height": 16])
            let ids = try add(s, "T U*")
            try s.execute("layer.copyToDocument", ["document": 0, "layers": .ids(ids)])
            #expect(shown(s) == want, "\(active) active")
        }
    }

    /// An unlinked mask stays put when the layer moves, but a copy carries the whole layer, so an offset copy keeps its
    /// masks where they were on the content (photocraft #9684).
    @Test func anOffsetCopyCarriesUnlinkedMasksWithTheContent() throws {
        for grouped in [false, true] {
            let s = Session()
            try s.execute("file.new", ["width": 40, "height": 30])
            var source = try layerResult(try s.execute("layer.new.layer", ["name": "Paint"]))
            let paint = source
            try s.execute("edit.fill", ["contents": "color", "color": "#ff0000"])
            try s.execute("select.rect", ["x": 9, "y": 0, "width": 31, "height": 30])
            try s.execute("layer.layerMask.revealSelection")
            try s.execute("layer.layerMask.linked", ["linked": false])
            let square: JSONValue = ["subpaths": [["closed": true, "knots": [[0, 8], [40, 8], [40, 30], [0, 30]]]]]
            try s.execute("layer.vectorMask.add", ["path": square])
            try s.execute("layer.vectorMask.linked", ["linked": false])
            if grouped { source = try layerResult(try s.execute("layer.groupLayers", ["name": "G"])) }
            try s.execute("file.new", ["width": 40, "height": 30])
            let r = try s.execute("layer.copyToDocument", ["document": 1, "source": 0, "layers": [.id(source)], "offset": [20, 10]])
            let top = LayerId(try #require(r["layers"]?[0]?.uint64Value))
            let copied = try #require(s.documents[1].doc.layer(top))
            let l = try #require(grouped ? copied.children?.first : copied)
            let mask = try #require(l.mask)
            func reveals(_ m: LayerMask, _ x: Int32, _ y: Int32) -> Bool { m.surface.readRegion(PixelRect(x0: x, y0: y, x1: x + 1, y1: y + 1))[0] > 0.5 }
            #expect(!reveals(mask, 28, 20) && reveals(mask, 29, 20), "the bitmap mask's edge moved from x 9 to 29")
            #expect(!mask.linked, "and it stays unlinked")
            let vm = try #require(l.vectorMask)
            let b = try #require(vm.path.controlBounds)
            #expect(b == SIMD4(20, 18, 60, 40), "the vector mask moved with it: \(b)")
            #expect(!vm.linked)
            let src = try #require(s.documents[0].doc.layer(paint)?.mask)
            #expect(reveals(src, 9, 20), "the source is untouched")
        }
    }
}
