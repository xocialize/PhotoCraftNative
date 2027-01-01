// What photocraft added to `.pcraft` after the port's base is kept through a native open and save (AB-T-0684): the
// fields a save used to drop, the live triangle and arrow beside `live`, and the rules for data that can go stale.
// Ports photocraft-format's tests (crates/format/tests/it/triangle_live.rs; manifest.rs
// `older_shapes_load_at_full_density_without_feather`), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft
// contributors. The round trip through photocraft itself is `PhotocraftCarryOracle`.

import Foundation
@testable import PCFormat
import PCDocument
import PCFoundation
import PCIOCore
import Testing

/// `carryBaseDoc` with every carried field set.
func carryDoc() -> Document {
    var d = carryBaseDoc()
    d.rulerOrigin = SIMD2(12.5, -3)
    d.patterns[0].sourceMode = .rgb
    d.metadata.importConversion = .init(schemaVersion: 9, record: Array("{\"future\":true}".utf8), attachments: [[1, 2, 3], Array("second".utf8)])
    func edit(_ name: String, _ body: (inout Layer) -> Void) {
        let id = d.walk().first { $0.layer.name == name }!.layer.id
        d.updateLayer(id, body)
    }
    edit("Paint") { l in
        l.xmp = "<x:layer/>"
        for i in l.effects.items.indices {
            if case .gradientOverlay(var o) = l.effects.items[i] {
                o.interpolation = ["method": "perceptual", "smoothness": 0.75, "stops": []]
                l.effects.items[i] = .gradientOverlay(o)
            }
        }
    }
    edit("Group") { l in
        l.frame = Frame(path: VectorPath([.polygon([(0, 0), (1, 0), (1, 1), (0, 1)])]), transform: PCAffine.translate(10, 20),
                        stroke: ShapeStroke(width: 2))
        l.withGroup { $0.frameStroke = ShapeStroke(width: 3) }
    }
    edit("Type") { l in
        guard case .text(var t) = l.content else { return }
        t.runs[0].style.baseline = .superscript
        t.runs[0].style.rotateRoman = true
        l.content = .text(t)
    }
    edit("Shape") { l in
        guard case .shape(var s) = l.content else { return }
        s.density = 0.6
        s.feather = 2.5
        s.useAlignedRendering = true
        l.content = .shape(s)
    }
    edit("Smart") { l in
        guard case .smart(var s) = l.content else { return }
        s.vectorPreview = .init(sourceHash: [UInt8](repeating: 7, count: 32), svg: Array("<svg/>".utf8))
        l.content = .smart(s)
    }
    edit("Mixer") { l in
        guard case .adjustment(.channelMixer(var m)) = l.content else { return }
        m.cmyk = [[1, 0, 0, 0, 0], [0, 0.5, 0.25, 0, 0.125], [0, 0, 1, 0, 0], [0, 0, 0, 1, -0.25]]
        l.content = .adjustment(.channelMixer(m))
    }
    edit("Lookup") { l in
        guard case .adjustment(.colorLookup(var c)) = l.content else { return }
        c.source = .init(format: "cube", bytes: Array("LUT_3D\n".utf8))
        l.content = .adjustment(.colorLookup(c))
    }
    edit("Map") { l in
        guard case .adjustment(.gradientMap(var g)) = l.content else { return }
        g.source = ["stops": [[0, [0, 0, 0]], [1, [1, 1, 1]]], "midpoints": [0.25], "smoothness": 1, "method": "classic"]
        l.content = .adjustment(.gradientMap(g))
    }
    edit("Styled") { l in
        for i in l.effects.items.indices {
            switch l.effects.items[i] {
            case .stroke(var s): s.overprint = true; l.effects.items[i] = .stroke(s)
            case .bevelEmboss(var b): b.glossAntiAlias = true; l.effects.items[i] = .bevelEmboss(b)
            default: break
            }
        }
    }
    edit("Poly") { l in
        guard case .shape(var s) = l.content else { return }
        s.live = .polygon(rect: SIMD4(10, 10, 80, 70), sides: 5, starRatio: 1, cornerRadius: 6)
        l.content = .shape(s)
    }
    edit("Tri") { l in
        guard case .shape(var s) = l.content else { return }
        s.live = .triangle(rect: SIMD4(400, 300, 200, 100), cornerRadius: 20)
        l.content = .shape(s)
    }
    edit("Arrow") { l in
        guard case .shape(var s) = l.content else { return }
        s.live = .arrowLine(from: SIMD2(10, 10), to: SIMD2(200, 10), weight: 4, start: false, end: true, width: 31, length: 31, concavity: 25)
        l.content = .shape(s)
    }
    let paint = d.walk().first { $0.layer.name == "Paint" }!.layer
    if case .raster(let pixels) = paint.content {
        var indices = Surface(format: .gray8)
        indices.setPixel(x: 1, y: 0, [1])
        d.colorIndices = .init(layer: paint.id, pixels: pixels, indices: indices)
    }
    return d
}

@Suite struct PhotocraftCarryTests {
    /// The manifest of `d` saved, as Foundation JSON, and one layer's object in it.
    static func saved(_ d: Document) throws -> [String: Any] { try RoundtripTests.docJSON(try PcraftFormat.readManifest(try save(d))) }

    static func layer(_ v: [String: Any], _ name: String) -> [String: Any] {
        func find(_ layers: [Any]) -> [String: Any]? {
            for case let l as [String: Any] in layers {
                if l["name"] as? String == name { return l }
                if let c = l["content"] as? [String: Any], let kids = c["children"] as? [Any], let hit = find(kids) { return hit }
            }
            return nil
        }
        return find(v["layers"] as? [Any] ?? []) ?? [:]
    }

    static func content(_ v: [String: Any], _ name: String) -> [String: Any] { layer(v, name)["content"] as? [String: Any] ?? [:] }

    @Test func everyCarriedFieldSurvivesASaveAndLoad() throws {
        let doc = carryDoc()
        #expect(try load(try save(doc)) == doc)
        let dir = tempDir("carry")
        try PcraftWriter().saveDir(doc, dir)
        #expect(try PcraftFormat.load(contentsOf: dir) == doc)
        remove(dir)
    }

    /// A Color Lookup keeps the interpolation it was saved with, also where new layers now use the other (AB-T-0833):
    /// older files hold trilinear tables of any size.
    @Test(arguments: [UInt32(2), 3, 17], [true, false]) func aColorLookupKeepsItsInterpolation(_ size: UInt32, _ tetrahedral: Bool) throws {
        let table = [Float](repeating: 0.25, count: Int(size * size * size) * 3)
        var d = richDoc(.rgb, .u8)
        d.layers.append(Layer(name: "Look", content: .adjustment(.colorLookup(.init(name: "L", lut: table, size: size, tetrahedral: tetrahedral)))))
        #expect(try JSONSerialization.data(withJSONObject: Self.content(Self.saved(d), "Look")).contains("\"tetrahedral\":\(tetrahedral)".utf8))
        guard case .adjustment(.colorLookup(let c))? = try load(try save(d)).layers.last?.content else { Issue.record("no lookup"); return }
        #expect(c.tetrahedral == tetrahedral && c.size == size && c.lut == table)
    }

    @Test func theyAreWrittenUnderPhotocraftsNames() throws {
        let v = try Self.saved(carryDoc())
        #expect(v["ruler_origin"] as? [Double] == [12.5, -3])
        #expect((v["color_indices"] as? [String: Any])?["indices"] != nil)
        #expect(((v["patterns"] as? [[String: Any]])?[0])?["source_mode"] as? String == "Rgb")
        let report = (v["metadata"] as? [String: Any])?["import_conversion"] as? [String: Any]
        #expect(report?["schema_version"] as? Int == 9)
        #expect((report?["attachments"] as? [String])?.count == 2 && (report?["record"] as? String)?.count == 64)
        #expect(Self.layer(v, "Paint")["xmp"] as? String == "<x:layer/>")
        #expect((Self.layer(v, "Group")["frame"] as? [String: Any])?["transform"] != nil)
        #expect(Self.content(v, "Group")["frame_stroke"] != nil)
        let shape = Self.content(v, "Shape")
        #expect(abs((shape["density"] as? Double ?? 0) - 0.6) < 1e-6 && shape["feather"] as? Double == 2.5 && shape["use_aligned_rendering"] as? Bool == true)
        let preview = Self.content(v, "Smart")["vector_preview"] as? [String: Any]
        #expect((preview?["source_hash"] as? [Int])?.count == 32 && (preview?["svg"] as? String)?.count == 64)
        let style = (((Self.content(v, "Type")["runs"] as? [[String: Any]])?[0])?["style"]) as? [String: Any]
        #expect(style?["baseline"] as? String == "Superscript" && style?["rotate_roman"] as? Bool == true)
        func adjustment(_ name: String, _ kind: String) -> [String: Any] {
            ((Self.content(v, name)["adjustment"] as? [String: Any])?[kind] as? [String: Any]) ?? [:]
        }
        #expect((adjustment("Mixer", "ChannelMixer")["cmyk"] as? [[Double]])?.map(\.count) == [5, 5, 5, 5])
        #expect((adjustment("Lookup", "ColorLookup")["source"] as? [String: Any])?["format"] as? String == "cube")
        #expect((adjustment("Map", "GradientMap")["source"] as? [String: Any])?["method"] as? String == "classic")
        let items = (Self.layer(v, "Styled")["effects"] as? [String: Any])?["items"] as? [[String: Any]] ?? []
        #expect(items.contains { ($0["Stroke"] as? [String: Any])?["overprint"] as? Bool == true })
        #expect(items.contains { ($0["BevelEmboss"] as? [String: Any])?["gloss_anti_alias"] as? Bool == true })
        let overlays = (Self.layer(v, "Paint")["effects"] as? [String: Any])?["items"] as? [[String: Any]] ?? []
        #expect(overlays.contains { (($0["GradientOverlay"] as? [String: Any])?["interpolation"] as? [String: Any])?["method"] as? String == "perceptual" })
        #expect((Self.content(v, "Poly")["live"] as? [String: Any])?["corner_radius"] as? Double == 6)
    }

    /// A document that uses none of them saves exactly the members it saved before they existed.
    @Test func aDocumentWithoutThemWritesNoneOfThem() throws {
        let text = String(decoding: try ManifestJSON.encode(try PcraftFormat.readManifest(try save(carryBaseDoc()))), as: UTF8.self)
        for key in ["ruler_origin", "color_indices", "source_mode", "import_conversion", "\"frame\"", "frame_stroke",
                    "use_aligned_rendering", "arrow_live", "triangle_live", "corner_radius", "vector_preview", "cmyk", "overprint", "gloss_anti_alias",
                    "interpolation", "baseline\"", "rotate_roman"] {
            #expect(!text.contains(key), "\(key)")
        }
        // `density` and `feather` are layer mask members too, and the document has its own `xmp`: checked where they sit.
        let v = try Self.saved(carryBaseDoc())
        let shape = Self.content(v, "Shape")
        #expect(shape["density"] == nil && shape["feather"] == nil)
        #expect(Self.layer(v, "Paint")["name"] != nil && Self.layer(v, "Paint")["xmp"] == nil)
    }

    // MARK: Live triangle and arrow (triangle_live.rs)

    nonisolated(unsafe) static let triangleJSON: [String: Any] = ["kind": "triangle", "rect": [400.0, 300.0, 200.0, 100.0], "corner_radius": 20.0]
    nonisolated(unsafe) static let arrowJSON: [String: Any] = ["kind": "arrowLine", "from": [0.0, 0.0], "to": [9.0, 0.0], "weight": 1.0, "start": false, "end": true,
                                           "width": 5.0, "length": 5.0, "concavity": 0.0]
    nonisolated(unsafe) static let rectJSON: [String: Any] = ["kind": "rect", "rect": [1.0, 2.0, 3.0, 4.0], "radii": [0.0, 0.0, 0.0, 0.0]]

    static func triangleDoc(_ live: LiveShape) -> Document {
        var d = Document(name: "Triangle", size: PixelSize(width: 800, height: 600), mode: .rgb, depth: .u8)
        d.layers.append(Layer(name: "Triangle 1", content: .shape(ShapeLayer(
            path: VectorPath([.polygon([(500, 300), (600, 400), (400, 400)])]), fill: .solid(.black), live: live))))
        return d
    }

    static func live(_ json: [String: Any]) throws -> LiveShape {
        try JSONDecoder().decode(LiveShape.self, from: try JSONSerialization.data(withJSONObject: json))
    }

    /// The live shape a load gives a triangle document saved with `members` set on its shape's content: what no save
    /// writes.
    static func loadedLive(_ members: [String: Any]) throws -> LiveShape? {
        var v = try saved(triangleDoc(try live(triangleJSON)))
        var layers = v["layers"] as! [[String: Any]]
        var c = layers[0]["content"] as! [String: Any]
        for (k, value) in members { c[k] = value }
        layers[0]["content"] = c
        v["layers"] = layers
        guard case .shape(let s) = try RoundtripTests.docM(v).layers[0].content else { return nil }
        return s.live
    }

    @Test func aLiveTriangleRoundTripsThroughPcraft() throws {
        let doc = Self.triangleDoc(try Self.live(Self.triangleJSON))
        #expect(try load(try save(doc)) == doc)
    }

    @Test func aLiveTriangleIsWrittenBesideLiveSoOlderBuildsOpenTheFile() throws {
        let c = Self.content(try Self.saved(Self.triangleDoc(try Self.live(Self.triangleJSON))), "Triangle 1")
        #expect(c["live"] is NSNull)
        #expect((c["triangle_live"] as? NSDictionary) == Self.triangleJSON as NSDictionary)
        #expect(c["path"] != nil && c["arrow_live"] == nil)
        let arrow = Self.content(try Self.saved(Self.triangleDoc(try Self.live(Self.arrowJSON))), "Triangle 1")
        #expect(arrow["live"] is NSNull && (arrow["arrow_live"] as? NSDictionary) == Self.arrowJSON as NSDictionary && arrow["triangle_live"] == nil)
    }

    @Test func aThreeSidedPolygonFromAnOlderFileStaysAPolygon() throws {
        let doc = Self.triangleDoc(.polygon(rect: SIMD4(400, 300, 200, 100), sides: 3, starRatio: 1))
        let c = Self.content(try Self.saved(doc), "Triangle 1")
        #expect((c["live"] as? [String: Any])?["kind"] as? String == "polygon")
        #expect(c["triangle_live"] == nil)
        #expect(try load(try save(doc)) == doc)
    }

    @Test func theNewKindsUseTheseJSONNames() throws {
        func json(_ l: LiveShape) throws -> NSDictionary { try JSONSerialization.jsonObject(with: try JSONEncoder().encode(l)) as! NSDictionary }
        #expect(try json(try Self.live(Self.triangleJSON)) == Self.triangleJSON as NSDictionary)
        #expect(try json(try Self.live(Self.arrowJSON)) == Self.arrowJSON as NSDictionary)
        let bare = try Self.live(["kind": "triangle", "rect": [0.0, 0.0, 10.0, 10.0]])
        #expect(try json(bare)["corner_radius"] as? Double == 0)
    }

    /// No save writes these, but a hand-made or damaged file can hold them: the arrow member wins over the triangle
    /// member, which wins over `live`; a member holding another kind is ignored; a value that is no live shape fails
    /// the load.
    @Test func bothMembersAWrongKindAndJunkNeverCrash() throws {
        let triangle = try Self.live(Self.triangleJSON), arrow = try Self.live(Self.arrowJSON), rect = try Self.live(Self.rectJSON)
        #expect(try Self.loadedLive(["arrow_live": Self.arrowJSON]) == arrow)
        #expect(try Self.loadedLive(["live": Self.rectJSON]) == triangle)
        #expect(try Self.loadedLive(["triangle_live": Self.rectJSON]) == nil)
        #expect(try Self.loadedLive(["triangle_live": Self.arrowJSON, "live": Self.rectJSON]) == rect)
        #expect(try Self.loadedLive(["arrow_live": Self.triangleJSON, "triangle_live": NSNull()]) == nil)
        let junk: [Any] = [7, "x", [String: Any](), ["kind": "hexagon"], ["kind": "triangle"], ["kind": "triangle", "rect": [1, 2, 3]],
                           ["kind": "triangle", "rect": [0, 0, "w", 10]]]
        for j in junk {
            #expect(throws: (any Error).self, "\(j)") { _ = try Self.loadedLive(["triangle_live": j]) }
        }
    }

    /// Shapes saved before Density and Feather load at 100 % and no feather.
    @Test func olderShapesLoadAtFullDensityWithoutFeather() throws {
        let old: [String: Any] = ["kind": "shape", "fill": NSNull(), "cache": NSNull(), "psd_raw": NSNull()]
        guard case .shape(let s) = try JSONDecoder().decode(ContentM.self, from: try JSONSerialization.data(withJSONObject: old)) else {
            Issue.record("a shape")
            return
        }
        #expect(s.density == 1 && s.feather == 0 && !s.useAlignedRendering)
    }

    // MARK: Data that can go stale

    @Test func colourIndicesAreSavedOnlyWhileTheLayersPixelsAreTheRecordedOnes() throws {
        var doc = carryDoc()
        #expect(try Self.saved(doc)["color_indices"] != nil)
        // The layer is painted on: the indices no longer describe it.
        let id = try #require(doc.colorIndices?.layer)
        doc.updateLayer(id) { $0.withRaster { $0.setPixel(x: 100, y: 100, [1, 0, 0, 1]) } }
        #expect(try Self.saved(doc)["color_indices"] == nil)
        // No colour table: not an Indexed Color document any more.
        var plain = carryDoc()
        plain.colorTable = nil
        #expect(try Self.saved(plain)["color_indices"] == nil)
        // Indices for a layer the file doesn't hold are dropped on load, not an error.
        var v = try Self.saved(carryDoc())
        var indices = try #require(v["color_indices"] as? [String: Any])
        indices["layer"] = 123_456_789
        v["color_indices"] = indices
        #expect(try RoundtripTests.docM(v).colorIndices?.layer == 123_456_789)
    }

    @Test func aChangedGradientOrMixerDropsWhatPhotocraftWouldReadInstead() {
        var map = Adjustment.GradientMap(stops: [GradientMapStop(0, SIMD3(0, 0, 0)), GradientMapStop(1, SIMD3(1, 1, 1))])
        map.source = ["method": "classic"]
        map.reverse = true
        #expect(map.source != nil)
        map.stops[1] = GradientMapStop(1, SIMD3(1, 0, 0))
        #expect(map.source == nil)

        var mixer = Adjustment.ChannelMixer(matrix: [SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0)])
        mixer.cmyk = [[1, 0, 0, 0, 0]]
        let same = mixer.matrix
        mixer.matrix = same
        #expect(mixer.cmyk != nil)
        mixer.matrix[0] = SIMD4(0.5, 0, 0, 0)
        #expect(mixer.cmyk == nil)

        var overlay = Effect.GradientOverlay(common: FxCommon(.normal, 1), gradient: StyleGradient())
        overlay.interpolation = ["method": "smooth"]
        overlay.gradient.angle = 30
        #expect(overlay.interpolation != nil)
        overlay.gradient.stops = [ColorStop(0, .white), ColorStop(1, .black)]
        #expect(overlay.interpolation == nil)
    }

    @Test func anImportReportPastPhotocraftsLimitsIsRefused() throws {
        var doc = carryDoc()
        doc.metadata.importConversion?.attachments = [[UInt8]](repeating: [], count: 4_097)
        let bytes = try save(doc)
        #expect(throws: FormatError.self) { _ = try load(bytes) }
    }

    /// A vector preview is display-only: one whose blob is missing or whose hash is not 32 bytes is dropped on load.
    @Test func aDamagedVectorPreviewIsDroppedNotAnError() throws {
        func preview(_ d: Document) -> SmartObject.VectorPreview? {
            d.walk().lazy.compactMap { e -> SmartObject.VectorPreview? in if case .smart(let s) = e.layer.content { s.vectorPreview } else { nil } }.first
        }
        let doc = carryDoc()
        #expect(preview(doc) != nil)
        // The archive again without the preview's blob.
        let bytes = try save(doc)
        let v = try Self.saved(doc)
        let hash = try #require((Self.content(v, "Smart")["vector_preview"] as? [String: Any])?["svg"] as? String)
        let zip = try ZipReader(bytes)
        var out = ZipWriter()
        for e in zip.entries where !e.name.contains(hash) { try out.add(e.name, try zip.read(e, max: 1 << 30)) }
        let loaded = try load(try out.finish())
        #expect(preview(loaded) == nil)
        #expect(loaded.layers.count == doc.layers.count)
    }

    /// photocraft's full-size composite is a picture of the document as it saved it: a native save writes none and
    /// removes the old one, so nothing stale is left beside the new manifest.
    @Test func aDirectorySaveRemovesPhotocraftsFullComposite() throws {
        let dir = tempDir("full")
        let doc = carryBaseDoc()
        try PcraftWriter().saveDir(doc, dir)
        let composite = dir.appendingPathComponent("composite")
        try FileManager.default.createDirectory(at: composite, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: composite.appendingPathComponent("full.png"))
        try PcraftWriter().saveDir(doc, dir)
        #expect(!FileManager.default.fileExists(atPath: composite.appendingPathComponent("full.png").path))
        #expect(try PcraftFormat.load(contentsOf: dir) == doc)
        remove(dir)
    }
}
