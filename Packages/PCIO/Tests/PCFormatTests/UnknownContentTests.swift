// What a photocraft newer than this port writes: layers and members this version has no model for open, are kept, and are
// written back; what a kept member describes decides whether an edit drops it. The shown-gray rule of saved channels is
// photocraft-format's (crates/format/tests/it/corruption.rs, #17641), MIT OR Apache-2.0, © ArtCraft Team and the
// PhotoCraft contributors. The round trip through photocraft itself is `PhotocraftCarryOracle`.

import Foundation
@testable import PCFormat
import PCDocument
import PCFoundation
import Testing

@Suite struct UnknownContentTests {
    typealias J = [String: Any]

    /// Layer contents of the kinds that used to stop a whole file from opening, by name.
    nonisolated(unsafe) static let newer: [(name: String, content: J, label: String)] = [
        ("Surface", ["kind": "filter", "filter": ["command": "filter.blur.surfaceBlur", "params": ["radius": 5, "threshold": 15.5]] as J], "Surface Blur"),
        ("Edges", ["kind": "filter", "filter": ["command": "filter.stylize.findEdges", "params": NSNull()] as J], "Find Edges"),
        ("Clarity", ["kind": "adjustment", "adjustment": ["ClarityDehaze": ["clarity": 30.5, "dehaze": -10]] as J], "Clarity and Dehaze"),
        ("RAW", ["kind": "adjustment", "adjustment": ["RawDevelop": ["settings": ["exposure": 0.25, "curve": [[0, 0], [1, 1]]] as J] as J] as J], "RAW Develop"),
        ("Unit", ["kind": "adjustment", "adjustment": "NightVision"], "Night Vision"),
        ("Hologram", ["kind": "hologram", "depth": 3, "beams": [["angle": 1.5] as J]], "Hologram"),
    ]

    /// `carryBaseDoc` saved, with one layer for each of `contents`, and `edit` applied to its document.
    static func file(_ contents: [(name: String, content: J, label: String)] = [], _ edit: (inout J) throws -> Void = { _ in }) throws -> [UInt8] {
        try withManifest(try save(carryBaseDoc())) { m in
            var d = m["document"] as! J
            var layers = d["layers"] as! [J]
            let mixer = layers.first { $0["name"] as? String == "Mixer" }!
            for (i, c) in contents.enumerated() {
                var l = mixer
                l["id"] = 900_001 + i
                l["name"] = c.name
                l["content"] = c.content
                layers.append(l)
            }
            d["layers"] = layers
            try edit(&d)
            m["document"] = d
        }
    }

    /// Changes the layer called `name` in the JSON of a document.
    static func change(_ d: inout J, _ name: String, _ body: (inout J) -> Void) {
        func walk(_ layers: inout [J]) -> Bool {
            for i in layers.indices {
                if layers[i]["name"] as? String == name { body(&layers[i]); return true }
                if var c = layers[i]["content"] as? J, var kids = c["children"] as? [J], walk(&kids) {
                    c["children"] = kids
                    layers[i]["content"] = c
                    return true
                }
            }
            return false
        }
        var layers = d["layers"] as! [J]
        #expect(walk(&layers), "\(name)")
        d["layers"] = layers
    }

    static func layer(_ d: Document, _ name: String) throws -> Layer { try #require(d.walk().first { $0.layer.name == name }?.layer) }

    static func edit(_ d: inout Document, _ name: String, _ body: (inout Layer) -> Void) throws {
        d.updateLayer(try layer(d, name).id, body)
    }

    /// The document object of `d` saved, as the file has it, and one layer in it.
    static func saved(_ d: Document) throws -> J { try #require(try manifestJSON(try save(d))["document"] as? J) }

    static func saved(_ d: Document, _ name: String) throws -> J { PhotocraftCarryTests.layer(try saved(d), name) }

    // MARK: Layers

    @Test func layersOfUnknownKindsOpenAndAreWrittenBackAsTheyWere() throws {
        let doc = try load(try Self.file(Self.newer))
        #expect(doc.walk().count == carryBaseDoc().walk().count + Self.newer.count)
        for n in Self.newer {
            guard case .adjustment(.carried(let c)) = try Self.layer(doc, n.name).content else { Issue.record("\(n.name)"); continue }
            #expect(c.label == n.label && c.form == (n.content["kind"] as? String == "adjustment" ? .adjustment : .content))
            #expect(try (Self.saved(doc, n.name)["content"] as? NSDictionary) == n.content as NSDictionary, "\(n.name)")
        }
        // Everything else about the layer is its own: an edit of it is saved beside the kept content.
        var edited = doc
        try Self.edit(&edited, "Clarity") { $0.opacity = 0.5; $0.name = "Clearer" }
        let v = try Self.saved(edited, "Clearer")
        #expect(v["opacity"] as? Double == 0.5 && (v["content"] as? NSDictionary) == Self.newer[2].content as NSDictionary)
        #expect(try load(try save(edited)) == edited)
    }

    @Test func aPersonIsToldWhichLayersAreNotShown() throws {
        let notices = PcraftFormat.notices(for: try load(try Self.file(Self.newer)))
        #expect(notices.count == Self.newer.count)
        for n in Self.newer { #expect(notices.contains { $0.contains("\"\(n.name)\"") && $0.contains(n.label) }, "\(n.name)") }
        #expect(PcraftFormat.notices(for: carryDoc()).isEmpty)
    }

    /// Damage is still damage: a kind this version knows, with a value that isn't one, fails the load.
    @Test func aKnownKindWithADamagedValueStillFails() throws {
        for content in [["kind": "adjustment", "adjustment": ["Levels": 7]], ["kind": "adjustment", "adjustment": [:] as J], ["kind": "raster"], ["kind": 4],
                        ["kind": "adjustment", "adjustment": ["Levels": [:] as J, "Curves": [:] as J] as J]] as [J] {
            #expect(throws: (any Error).self, "\(content)") { _ = try load(try Self.file([("Bad", content, "")])) }
        }
    }

    // MARK: Members

    /// A file this version wrote holds nothing it doesn't know.
    @Test func ourOwnFilesLeaveNothingToKeep() throws {
        var docs = [carryBaseDoc(), carryDoc()]
        for mode in [ColorMode.rgb, .cmyk, .lab, .grayscale] { docs.append(richDoc(mode, .u16)) }
        for d in docs {
            let back = try load(try save(d))
            #expect(back.carried == nil && back.walk().allSatisfy { $0.layer.carried == nil })
            #expect(back == d)
        }
    }

    static func withMembers() throws -> [UInt8] {
        try file { d in
            d["content_credentials"] = true
            d["mask_overlay"] = ["color": ["mode": "Rgb", "c": [1, 0, 0, 0], "alpha": 1] as J, "opacity": 0.25] as J
            d["future_setting"] = ["nested": [1, 2.5, "three"]] as J
            var meta = d["metadata"] as! J
            meta["linked_stamps"] = [["path": "/tmp/linked.psd", "size": 4096, "modified_secs": 1_700_000_000, "modified_nanos": 5] as J]
            d["metadata"] = meta
            change(&d, "Paint") { $0["psd_rect"] = ["x0": 1, "y0": 2, "x1": 30, "y1": 40]; $0["future_flag"] = "on" }
            change(&d, "Poly") { l in
                var c = l["content"] as! J, live = c["live"] as! J
                live["fills_box"] = true
                c["live"] = live
                l["content"] = c
            }
            change(&d, "Type") { l in
                var c = l["content"] as! J
                c["dynamic"] = ["layout": "Arch", "word_spacing": 1.5, "line_spacing": 0.5, "position": "Centered", "reverse": true] as J
                var runs = c["runs"] as! [J], style = runs[0]["style"] as! J
                style["digits"] = "Western"
                runs[0]["style"] = style
                c["runs"] = runs
                l["content"] = c
            }
            change(&d, "Styled") { l in
                var fx = l["effects"] as! J, items = fx["items"] as! [J]
                for i in items.indices {
                    if var s = items[i]["Stroke"] as? J {
                        s["fill"] = ["dither": true, "link": false, "phase": [3, -2]] as J
                        items[i]["Stroke"] = s
                    }
                }
                fx["items"] = items
                l["effects"] = fx
            }
        }
    }

    static func strokes(_ l: J) -> [J] { ((l["effects"] as? J)?["items"] as? [J] ?? []).compactMap { $0["Stroke"] as? J } }

    @Test func membersOfNewerVersionsAreWrittenBackWhereTheyStood() throws {
        let doc = try load(try Self.withMembers())
        let v = try Self.saved(doc)
        #expect(v["content_credentials"] as? Bool == true)
        #expect(PcraftFormat.contentCredentialsOn(doc) && !PcraftFormat.contentCredentialsOn(Document(name: "new", size: doc.size, mode: .rgb, depth: .u8)))
        #expect((v["mask_overlay"] as? J)?["opacity"] as? Double == 0.25)
        #expect((v["future_setting"] as? NSDictionary) == ["nested": [1, 2.5, "three"]] as J as NSDictionary)
        #expect(((v["metadata"] as? J)?["linked_stamps"] as? [J])?.first?["size"] as? Int == 4096)
        #expect(try Self.saved(doc, "Paint")["psd_rect"] != nil && Self.saved(doc, "Paint")["future_flag"] as? String == "on")
        #expect(try ((Self.saved(doc, "Poly")["content"] as? J)?["live"] as? J)?["fills_box"] as? Bool == true)
        let text = try Self.saved(doc, "Type")["content"] as? J
        #expect((text?["dynamic"] as? J)?["layout"] as? String == "Arch")
        #expect((((text?["runs"] as? [J])?[0])?["style"] as? J)?["digits"] as? String == "Western")
        #expect(try Self.strokes(Self.saved(doc, "Styled")).first?["fill"] != nil)
        #expect(try load(try save(doc)) == doc)
    }

    /// An edit drops what described the thing it changed, and nothing else.
    @Test func anEditDropsOnlyWhatDescribedWhatItChanged() throws {
        var doc = try load(try Self.withMembers())
        try Self.edit(&doc, "Paint") { $0.withRaster { $0.setPixel(x: 9, y: 9, [0, 1, 0, 1]) } }
        try Self.edit(&doc, "Styled") { l in
            l.name = "Renamed"
            for i in l.effects.items.indices {
                if case .stroke(var s) = l.effects.items[i] { s.size = 9; l.effects.items[i] = .stroke(s) }
            }
        }
        try Self.edit(&doc, "Poly") { l in
            guard case .shape(var s) = l.content, case .polygon(_, let sides, let star, let radius)? = s.live else { return }
            s.live = .polygon(rect: SIMD4(20, 20, 40, 40), sides: sides, starRatio: star, cornerRadius: radius)
            l.content = .shape(s)
        }
        let paint = try Self.saved(doc, "Paint")
        #expect(paint["psd_rect"] == nil, "the bounds of pixels that are gone")
        #expect(paint["future_flag"] as? String == "on", "a setting of the layer")
        let stroke = try #require(try Self.strokes(Self.saved(doc, "Renamed")).first)
        #expect(stroke["size"] as? Double == 9 && stroke["fill"] != nil, "the stroke's own settings outlast its size")
        #expect(try ((Self.saved(doc, "Poly")["content"] as? J)?["live"] as? J)?["fills_box"] as? Bool == true, "a moved polygon still fills its box")
        // Another number of sides is another polygon.
        try Self.edit(&doc, "Poly") { l in
            guard case .shape(var s) = l.content, case .polygon(let r, _, let star, let radius)? = s.live else { return }
            s.live = .polygon(rect: r, sides: 8, starRatio: star, cornerRadius: radius)
            l.content = .shape(s)
        }
        #expect(try ((Self.saved(doc, "Poly")["content"] as? J)?["live"] as? J)?["fills_box"] == nil)
        // An effect that was removed takes its members with it.
        try Self.edit(&doc, "Renamed") { $0.effects.items.removeAll() }
        #expect(try Self.strokes(Self.saved(doc, "Renamed")).isEmpty)
    }

    /// Pixels that only a kept member refers to stay in the file when the layer they were shared with is deleted.
    @Test func theTilesAKeptMemberNamesAreKept() throws {
        let bytes = try Self.file { d in
            var tiles: J = [:]
            Self.change(&d, "Styled") { tiles = ($0["content"] as! J)["surface"] as! J }
            Self.change(&d, "Paint") { $0["generative"] = ["prompt": "sky", "variations": [tiles], "selected": 0] as J }
        }
        var doc = try load(bytes)
        let kept = try #require(try Self.layer(doc, "Paint").carried)
        #expect(!kept.objects.isEmpty && kept.objects.allSatisfy(\.isTile))
        doc.layers.removeAll { $0.name == "Styled" }
        let again = try load(try save(doc))
        #expect(try Self.layer(again, "Paint").carried == kept)
        #expect(try (Self.saved(again, "Paint")["generative"] as? J)?["prompt"] as? String == "sky")
    }

    // MARK: Saved channels (#17641)

    /// A Selected Areas channel without photocraft's `shown_gray` mark holds the selection's strength, as every version
    /// before it wrote; with the mark, the gray it shows. Both load as the shown gray, and a save marks it.
    @Test func aSelectedAreasChannelLoadsAsTheGrayItShows() throws {
        var doc = richDoc(.rgb, .u8)
        var s = Surface(format: .gray8)
        s.fill(PixelRect(x0: 0, y0: 0, x1: Int32(doc.size.width), y1: Int32(doc.size.height)), with: [1])
        s.fill(PixelRect(x0: 2, y0: 2, x1: 6, y1: 6), with: [0])
        doc.channels = [AlphaChannel(name: "Shown", surface: s), AlphaChannel(name: "Masked", surface: s)]
        doc.channels[0].indicates = .selectedAreas
        let bytes = try save(doc)
        #expect(try load(bytes) == doc)
        let marks = (try manifestJSON(bytes)["document"] as? J)?["channels"] as? [J]
        #expect(marks?.count == 2 && marks!.allSatisfy { $0["shown_gray"] as? Bool == true })

        let old = try load(try withManifest(bytes) { m in
            var d = m["document"] as! J, channels = d["channels"] as! [J]
            for i in channels.indices { channels[i]["shown_gray"] = nil }
            d["channels"] = channels
            m["document"] = d
        })
        for (x, shown) in [(Int32(3), Float(1)), (10, 0)] {
            #expect(old.channels[0].surface.pixel(x: x, y: 3)[0] == shown, "the older file's selection, as its gray")
            #expect(old.channels[1].surface.pixel(x: x, y: 3)[0] == 1 - shown, "a Masked Areas channel is the same either way")
        }
        #expect(try load(try save(old)) == old, "converted once")
    }
}
