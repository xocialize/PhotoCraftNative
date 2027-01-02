// Port of photocraft's tests of the "before" image (crates/engine-core/src/compare_before_image_tests.rs, #28251), MIT OR
// Apache-2.0, © ArtCraft Team and the PhotoCraft contributors: the expected squares are Photoshop's measured ones, at a
// tenth of the size. The tests under "The port's own" are not photocraft's.

import Foundation
import PCDocument
@testable import PCEngine
import PCFoundation
import PCHistory
import PCPlatform
import Testing

/// 80 × 60 pictures and what the tests read of them.
enum BeforeKit {
    static let red = SIMD4<Float>(1, 0, 0, 1), green = SIMD4<Float>(0, 1, 0, 1)
    static let square = PixelRect(x0: 10, y0: 15, x1: 30, y1: 35)
    static let page = PixelRect(x0: 0, y0: 0, x1: 80, y1: 60)

    static func rect(_ x0: Int32, _ y0: Int32, _ x1: Int32, _ y1: Int32) -> PixelRect { PixelRect(x0: x0, y0: y0, x1: x1, y1: y1) }

    static func fill(_ s: inout Surface, _ r: PixelRect, _ c: SIMD4<Float>) { s.fill(r, with: s.format.components(fromRGBA: c)) }

    /// A white Background with a red square.
    static func picture() -> Document {
        var doc = Document.withBackground(name: "picture", size: PixelSize(width: 80, height: 60), mode: .rgb, depth: .u8, fill: .white)
        doc.updateLayer(at: [0]) { l in l.withRaster { fill(&$0, square, red) } }
        return doc
    }

    /// An empty 80 × 60 document with `layers`.
    static func document(_ layers: [Layer] = [], mode: ColorMode = .rgb) -> Document {
        var doc = Document(name: "page", size: PixelSize(width: 80, height: 60), mode: mode, depth: .u8)
        doc.layers = layers
        return doc
    }

    static func pixels(_ r: PixelRect, _ c: SIMD4<Float> = green, name: String = "Pixels") -> Layer {
        var l = Layer.raster(name, format: PixelFormat(mode: .rgb, sample: .u8, alpha: true))
        l.withRaster { fill(&$0, r, c) }
        return l
    }

    static func path(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> VectorPath {
        VectorPath([Subpath.polygon([(x0, y0), (x1, y0), (x1, y1), (x0, y1)])])
    }

    static func open(_ doc: Document) -> Session {
        let s = Session()
        s.addDocument(doc)
        return s
    }

    /// `picture` open, with a green square painted after it was opened.
    static func painted() throws -> Session {
        let s = open(picture())
        try paint(s)
        return s
    }

    static func paint(_ s: Session) throws {
        try s.edit("Paint") { doc, _ in
            let bottom = doc.layers[0].id
            doc.withRaster(of: bottom) { fill(&$0, rect(40, 40, 50, 50), green) }
        }
    }

    static func before(_ s: Session) throws -> Document { try s.beforeImage().document() }

    static func flat(_ doc: Document) throws -> [SIMD4<Float>] { try EngineRenderer.shared.render(doc, region: doc.bounds).px }

    /// The bounds of the composite's pixels closest to `colour`, a pure red or green.
    static func bounds(_ doc: Document, _ colour: SIMD4<Float>) throws -> PixelRect {
        let w = doc.size.width
        var out = PixelRect.empty
        for (i, p) in try flat(doc).enumerated() where (0..<4).allSatisfy({ abs(p[$0] - colour[$0]) < 0.5 }) {
            let at = PixelRect(x: i % w, y: i / w, width: 1, height: 1)
            out = out.isEmpty ? at : out.union(at)
        }
        return out
    }

    static func alpha(_ doc: Document, _ x: Int32, _ y: Int32) throws -> Float {
        try EngineRenderer.shared.render(doc, region: rect(x, y, x + 1, y + 1)).px[0].w
    }

    /// Both images have the red square at the same place on a canvas of the same size; the green one is only in the
    /// current image. Returns where the square is.
    @discardableResult
    static func aligned(_ s: Session, _ what: String) throws -> PixelRect {
        let now = try #require(s.active?.doc), was = try before(s)
        #expect(was.size == now.size, "\(what)")
        let at = try bounds(was, red)
        #expect(!at.isEmpty, "\(what): no square in before")
        let current = try bounds(now, red)
        #expect(at == current, "\(what): the square is at \(at) in before, \(current) now")
        #expect(try bounds(was, green).isEmpty, "\(what): an edit shows in before")
        return at
    }

    /// Every canvas command with where it leaves the square (nil: only that both images agree).
    static let changes: [(String, JSONValue, PixelRect?)] = [
        ("image.imageRotation.90cw", [:], rect(25, 10, 45, 30)),
        ("image.imageRotation.90ccw", [:], rect(15, 50, 35, 70)),
        ("image.imageRotation.180", [:], rect(50, 25, 70, 45)),
        ("image.imageRotation.flipCanvasHorizontal", [:], rect(50, 15, 70, 35)),
        ("image.imageRotation.flipCanvasVertical", [:], rect(10, 25, 30, 45)),
        ("image.rotation.arbitrary", ["angle": 20], nil),
        ("image.rotation.arbitrary", ["angle": 90], rect(25, 10, 45, 30)),
        ("image.imageSize", ["width": 160, "height": 120, "resample": "nearest"], rect(20, 30, 60, 70)),
        ("image.imageSize", ["width": 57], nil),
        ("image.crop", ["x": 5, "y": 5, "width": 70, "height": 50], rect(5, 10, 25, 30)),
        ("image.crop", ["x": -5, "y": 5, "width": 70, "height": 50, "deleteCroppedPixels": false], rect(15, 10, 35, 30)),
        ("image.crop", ["x": 5, "y": 5, "width": 60, "height": 50, "angle": 12], nil),
        ("image.crop", ["x": 5, "y": 5, "width": 60, "height": 50, "targetWidth": 120, "targetHeight": 100, "resample": "nearest"], rect(10, 20, 50, 60)),
        ("image.canvasSize", ["width": 100, "height": 70], rect(20, 20, 40, 40)),
        ("image.canvasSize", ["width": 60, "height": 50, "anchor": "topLeft"], square),
        ("image.perspectiveCrop", ["corners": [[5, 5], [70, 8], [75, 55], [2, 50]], "width": 70, "height": 50], nil),
    ]

    /// Makes the canvas of `doc`, 80 × 60, 100 wide: its "before" shows nothing in the added area and what the opened image
    /// showed in the rest.
    static func addedAreaStaysTransparent(_ what: String, _ doc: Document) throws {
        let opened = try flat(doc)
        #expect(opened.contains { $0.w > 0.2 }, "\(what): the opened image shows it")
        let s = open(doc)
        try s.execute("image.canvasSize", ["width": 100, "height": 60, "anchor": "topLeft"])
        let was = try flat(before(s))
        var added = 0, worst: Float = 0, at = (0, 0)
        for y in 0..<60 {
            for x in 0..<100 {
                let p = was[y * 100 + x]
                if x >= 80 { if p.w != 0 { added += 1 }; continue }
                let q = opened[y * 80 + x]
                // Colour counts as far as it shows.
                let d = max(abs(p.w - q.w), (0..<3).map { abs(p[$0] * p.w - q[$0] * q.w) }.max() ?? 0)
                if d > worst { worst = d; at = (x, y) }
            }
        }
        #expect(added == 0, "\(what): \(added) pixels show in the added area")
        #expect(worst < 0.01, "\(what): \(worst) off at \(at)")
    }
}

@Suite struct BeforeImageTests {
    typealias K = BeforeKit

    // MARK: The canvas

    @Test(arguments: BeforeKit.changes.indices)
    func everyCanvasChangeKeepsBeforeAlignedThroughUndoAndRedo(_ i: Int) throws {
        let (id, p, expected) = K.changes[i]
        let what = "\(id) \(p.serialized())"
        let s = try K.painted()
        try s.execute(id, p)
        let at = try K.aligned(s, what)
        if let expected { #expect(at == expected, "\(what): \(at)") }
        #expect(s.undo())
        #expect(try K.aligned(s, "\(what), undone") == K.square)
        #expect(s.redo())
        #expect(try K.aligned(s, "\(what), redone") == at)
        // A second change starts from the first one's canvas.
        try s.execute("image.imageRotation.90cw")
        try K.aligned(s, "\(what), then turned")
    }

    /// Trim's result depends on the current pixels, not on those of "before".
    @Test func trimCutsBeforeToTheCurrentImage() throws {
        let s = K.open(K.document([K.pixels(K.square, K.red)]))
        try K.paint(s)
        try s.execute("image.trim")
        #expect(try K.before(s).size == PixelSize(width: 40, height: 35))
        #expect(try K.aligned(s, "trim") == K.rect(0, 0, 20, 20))
    }

    @Test func areaAddedByCanvasSizeIsTransparentInBeforeOnly() throws {
        let s = try K.painted()
        try s.execute("image.canvasSize", ["width": 100, "height": 70])
        #expect(try K.alpha(K.before(s), 2, 2) == 0)
        #expect(try K.alpha(#require(s.active?.doc), 2, 2) == 1)
        #expect(try K.alpha(K.before(s), 15, 10) == 1, "the opened canvas keeps its white")
        // What a smaller canvas cut off the Background does not come back with a larger one, as in the current image.
        let t = try K.painted()
        try t.execute("image.canvasSize", ["width": 20, "height": 60, "anchor": "topLeft"])
        try t.execute("image.canvasSize", ["width": 80, "height": 60, "anchor": "topLeft"])
        #expect(try K.aligned(t, "smaller, then larger") == K.rect(10, 15, 20, 35))
        #expect(try K.alpha(K.before(t), 25, 20) == 0)
    }

    /// What a smaller canvas cut off comes back in "before" where it does in the current image, and nowhere else: a free
    /// rotation and a Perspective Crop read the Background's hidden pixels, a larger canvas covers them.
    @Test(arguments: [false, true]) func whatASmallerCanvasCutOffComesBackAsInTheCurrentImage(_ layered: Bool) throws {
        let after: [(String, JSONValue)] = [
            ("image.rotation.arbitrary", ["angle": 20]), ("image.rotation.arbitrary", ["angle": 90]),
            ("image.crop", ["x": 2, "y": 5, "width": 16, "height": 50, "angle": 12]), ("image.crop", ["x": -5, "y": 5, "width": 60, "height": 50, "angle": 12]),
            ("image.perspectiveCrop", ["corners": [[2, 5], [60, 8], [65, 55], [0, 50]], "width": 60, "height": 50]),
            ("image.crop", ["x": 0, "y": 0, "width": 60, "height": 60]), ("image.canvasSize", ["width": 80, "height": 60, "anchor": "topLeft"]),
        ]
        for cut in [("image.canvasSize", ["width": 20, "height": 60, "anchor": "topLeft"] as JSONValue),
                    ("image.crop", ["x": 0, "y": 0, "width": 20, "height": 60, "deleteCroppedPixels": false]), ("image.crop", ["x": 0, "y": 0, "width": 20, "height": 60]),
                    // The whole canvas, turned: the corners go past the new one.
                    ("image.crop", ["x": 0, "y": 0, "width": 60, "height": 60, "angle": 12, "deleteCroppedPixels": false])] {
            for (id, p) in after {
                let what = "\(cut.0) \(cut.1.serialized()), then \(id) \(p.serialized())"
                var doc = K.picture()
                if layered { doc.layers.append(K.pixels(K.rect(14, 38, 50, 52))) }
                let s = K.open(doc)
                try s.execute(cut.0, cut.1)
                try s.execute(id, p)
                let now = try K.flat(#require(s.active?.doc)), was = try K.flat(K.before(s))
                #expect(now.count == was.count, "\(what)")
                // Where "before" is opaque the two are the same, and it has no colour the current image hasn't.
                var off = 0, lost = 0
                for (a, b) in zip(now, was) {
                    if b.w > 0.999, (0..<3).contains(where: { abs(a[$0] - b[$0]) > 0.1 }) { off += 1 }
                    let coloured = { (c: SIMD4<Float>) in c.w > 0.9 && (min(c.x, c.y, c.z) < 0.1) }
                    if coloured(a) && !coloured(b) || coloured(b) && !coloured(a) { lost += 1 }
                }
                // Edges the rotation softens are mixed with white in one and with nothing in the other.
                #expect(off <= 12 && lost <= 60, "\(what): \(off) pixels differ, \(lost) coloured in one only")
            }
        }
    }

    /// A Crop that deletes pixels deletes those of pixel layers, and what was drawn of type. A larger canvas brings a shape and
    /// a fill back whole, in "before" too, and nothing of a fill clipped to deleted pixels.
    @Test(arguments: ["shape", "fill", "pixels", "clipped fill", "shape under pixels", "type", "smart object", "stored fill", "outdated stored fill"]) func whatADeletingCropLeavesComesBack(_ kind: String) throws {
        let green = Fill.solid(.rgb(0, 1, 0)), bar = K.pixels(K.rect(14, 38, 50, 52))
        func shape(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> Layer {
            Layer(name: "Shape", content: .shape(ShapeLayer(path: K.path(x0, y0, x1, y1), fill: green)))
        }
        for background in [true, false] {
            var layers: [Layer]
            switch kind {
            case "shape": layers = [shape(14, 38, 50, 52)]
            case "fill": layers = [Layer(name: "Fill", content: .fill(green))]
            case "clipped fill":
                var f = Layer(name: "Fill", content: .fill(green))
                f.clipped = true
                layers = [bar, f]
            case "stored fill", "outdated stored fill":
                var f = Layer(name: "Fill", content: .fill(green))
                f.fillCache = FillCache(fill: kind == "stored fill" ? green : .solid(.white), surface: try #require(K.pixels(K.page).surface))
                layers = [f]
            case "shape under pixels": layers = [shape(10, 30, 55, 58), bar]
            default: layers = [bar]
            }
            var doc = K.document()
            if background { doc = K.picture(); doc.layers += layers } else { doc.layers = layers }
            CanvasGeometry.refresh(&doc, .shapes)
            if kind == "type" {
                let t = K.open(doc)
                try t.execute("type.create", ["text": "HHHH", "size": 30, "x": 4, "y": 34, "color": "#00ff00"])
                doc = try #require(t.active?.doc)
            } else if kind == "smart object" {
                let t = K.open(doc)
                try t.execute("layer.select", ["layer": .id(#require(t.active?.doc.layers.last).id)])
                try t.execute("layer.smartObjects.convertToSmartObject")
                doc = try #require(t.active?.doc)
                #expect(doc.walk().contains { if case .smart = $0.layer.content { true } else { false } })
            }
            for (delete, angle) in [(true, 0.0), (false, 0), (true, 12)] {
                // A free rotation draws type and smart objects anew in the current image, and not in "before".
                let turned: [[(String, JSONValue)]] = !["type", "smart object"].contains(kind) ? [[("image.rotation.arbitrary", ["angle": 20])]] : []
                for after in turned + [[("image.canvasSize", ["width": 80, "height": 60, "anchor": "topLeft"] as JSONValue)], [("image.crop", ["x": -10, "y": 0, "width": 80, "height": 60])],
                              [("image.imageRotation.90cw", [:]), ("image.canvasSize", ["width": 90, "height": 90, "anchor": "center"])],
                              // Deleted once more, from what came back.
                              [("image.canvasSize", ["width": 60, "height": 60, "anchor": "topLeft"]), ("image.crop", ["x": 0, "y": 0, "width": 30, "height": 45]),
                               ("image.canvasSize", ["width": 80, "height": 60, "anchor": "topLeft"])]] {
                    let what = "\(kind), \(background ? "on a Background" : "alone"), \(delete ? "deleting" : "hiding"), \(angle)°, then \(after.map { "\($0.0) \($0.1.serialized())" })"
                    let s = K.open(doc)
                    try s.execute("image.crop", ["x": 0, "y": 0, "width": 20, "height": 60, "angle": .number(angle), "deleteCroppedPixels": .bool(delete)])
                    for (id, p) in after { try s.execute(id, p) }
                    let now = try K.flat(#require(s.active?.doc)), was = try K.flat(K.before(s))
                    #expect(now.count == was.count, "\(what)")
                    func isGreen(_ c: SIMD4<Float>) -> Bool { c.w > 0.9 && c.y > 0.9 && c.x < 0.1 && c.z < 0.1 }
                    // A fill covers every canvas and "before" ends at the opened one, so it is compared with a crop that only hides.
                    // So does one the file stored, once a turn by any angle had it drawn anew.
                    let covers = kind == "fill" || kind == "outdated stored fill" || kind == "stored fill" && (angle != 0 || after[0].0 == "image.rotation.arbitrary")
                    if covers, delete {
                        let h = K.open(doc)
                        try h.execute("image.crop", ["x": 0, "y": 0, "width": 20, "height": 60, "angle": .number(angle), "deleteCroppedPixels": false])
                        for (id, p) in after { try h.execute(id, p) }
                        let hidden = try K.flat(K.before(h))
                        #expect(hidden.count == was.count && zip(hidden, was).allSatisfy { a, b in (0..<4).allSatisfy { abs(a[$0] - b[$0]) < 0.02 } }, "\(what): not as hidden")
                        #expect(was.contains(where: isGreen), "\(what)")
                    }
                    var off = 0, onlyNow = 0, onlyWas = 0
                    for (a, b) in zip(now, was) {
                        if b.w > 0.999, (0..<3).contains(where: { abs(a[$0] - b[$0]) > 0.1 }) { off += 1 }
                        if isGreen(a), !isGreen(b), !covers { onlyNow += 1 }
                        if isGreen(b), !isGreen(a) { onlyWas += 1 }
                    }
                    // A turned edge is drawn sharp in one and resampled in the other, and a soft edge of type can round either way.
                    let slack = angle == 0 && after[0].0 != "image.rotation.arbitrary" ? (kind == "type" ? 2 : 0) : 90
                    #expect(off <= slack && onlyNow <= slack && onlyWas <= slack, "\(what): \(off) differ, \(onlyNow) green only now, \(onlyWas) only before")
                }
            }
        }
    }

    /// A flat file's Background can come without an alpha channel, whose empty area would read as opaque.
    @Test func aBackgroundWithoutAlphaGetsTransparentNewAreaToo() throws {
        var doc = K.picture()
        doc.updateLayer(at: [0]) { l in l.withRaster { $0 = $0.converted(to: PixelFormat(mode: .rgb, sample: .u8, alpha: false)) } }
        let s = K.open(doc)
        try s.execute("image.canvasSize", ["width": 100, "height": 70])
        #expect(try K.alpha(K.before(s), 2, 2) == 0)
        #expect(try K.alpha(K.before(s), 15, 10) == 1)
        try K.aligned(s, "canvas size")
    }

    /// An artboard added past the canvas origin moves everything over to make room; before moves along.
    @Test func beforeMovesWithTheCanvasAnArtboardShifts() throws {
        let s = K.open(K.document([K.pixels(K.square, K.red)]))
        let board = try #require(try s.execute("layer.new.artboardFromLayers")["layer"])
        try s.execute("layer.artboard.addBeside", ["layer": board, "side": "left"])
        let at = try K.bounds(K.before(s), K.red)
        #expect(at == (try K.bounds(#require(s.active?.doc), K.red)) && at.x0 > K.square.x0, "the canvas grew on the left: \(at)")
        #expect(try K.before(s).size == s.active?.doc.size)
        #expect(s.undo())
        #expect(try K.aligned(s, "undone") == K.square)
    }

    /// A rotation drops the guides here (photocraft's turn with it), and so does its "before"; the other changes keep both.
    @Test func beforeHasTheGuidesTheCurrentImageHas() throws {
        for (id, p, kept) in [("image.crop", ["x": 5, "y": 5, "width": 60, "height": 50, "angle": 12] as JSONValue, false),
                              ("image.rotation.arbitrary", ["angle": 20], false), ("image.imageRotation.90cw", [:], true),
                              ("image.canvasSize", ["width": 100, "height": 70], true)] {
            var doc = K.picture()
            doc.guides.vertical.append(20)
            doc.guides.horizontal.append(30)
            let s = K.open(doc)
            try s.execute(id, p)
            let now = try #require(s.active?.doc.guides)
            #expect((now.vertical.isEmpty && now.horizontal.isEmpty) != kept, "\(id)")
            #expect(try K.before(s).guides == now, "\(id)")
        }
    }

    /// A crop that only hid pixels leaves them in the opened image; a Perspective Crop whose corners reach back over them
    /// shows them again, in "before" too.
    @Test func aPerspectiveCropReadsThePixelsAnEarlierCropOnlyHid() throws {
        let s = try K.painted()
        try s.execute("image.crop", ["x": 20, "y": 5, "width": 60, "height": 50, "deleteCroppedPixels": false])
        try s.execute("image.perspectiveCrop", ["corners": [[-20, 5], [50, 5], [50, 45], [-20, 45]], "width": 70, "height": 40])
        try K.aligned(s, "perspective crop over hidden pixels")
    }

    /// What a crop only hid of a shape shows in "before" where a Perspective Crop reaches back over it. (The current image
    /// loses it here: Perspective Crop makes pixels of what the shape shows on the canvas. photocraft keeps the shape.)
    @Test func aPerspectiveCropReadsThePartOfAShapeAnEarlierCropHid() throws {
        var doc = K.document([Layer(name: "Shape", content: .shape(ShapeLayer(path: K.path(10, 10, 50, 40), fill: .solid(.rgb(0, 1, 0)))))])
        CanvasGeometry.refresh(&doc, .shapes)
        let s = K.open(doc)
        try s.execute("image.crop", ["x": 20, "y": 5, "width": 60, "height": 50, "deleteCroppedPixels": false])
        try s.execute("image.perspectiveCrop", ["corners": [[-20, 5], [50, 5], [50, 45], [-20, 45]], "width": 70, "height": 40])
        #expect(try K.bounds(#require(s.active?.doc), K.green) == K.rect(20, 0, 50, 30))
        #expect(try K.bounds(K.before(s), K.green) == K.rect(10, 0, 50, 30))
    }

    /// A canvas change that runs in the background takes "before" along when it lands, and no edit of another document made
    /// meanwhile does.
    @Test func aCanvasChangeInTheBackgroundMovesBeforeOfItsOwnDocument() throws {
        for (id, p) in [("image.imageSize", ["width": 40] as JSONValue), ("image.rotation.arbitrary", ["angle": 7]), ("image.imageRotation.90cw", [:]),
                        ("image.canvasSize", ["width": 100, "height": 70]), ("image.crop", ["x": 5, "y": 5, "width": 60, "height": 50, "angle": 12])] {
            let inline = K.open(K.picture())
            try inline.execute(id, p)
            let s = K.open(K.picture())
            let started = try s.start(id, p)
            s.addDocument(K.picture())
            try K.paint(s)
            let other = try K.before(s)
            if case .job(let job) = started { _ = try s.waitJob(job) }
            #expect(try K.before(s) == other, "\(id): the other document's")
            let was = try s.beforeImage(0).document()
            #expect(try K.flat(was) == K.flat(K.before(inline)), "\(id)")
        }
    }

    /// A small crop of a canvas past the limit for drawing it whole has a "before" as long as the opened image is one layer.
    /// What would have to be drawn first refuses, and says so.
    @Test func aHugeCanvasHasABeforeWhereItNeedNotBeDrawnWhole() throws {
        var doc = K.document([K.pixels(K.square, K.red)])
        doc.size = PixelSize(width: 60_000, height: 60_000)
        for (id, p) in [("image.crop", ["x": 0, "y": 0, "width": 60, "height": 50, "angle": 12] as JSONValue),
                        ("image.perspectiveCrop", ["corners": [[5, 5], [70, 8], [75, 55], [2, 50]], "width": 70, "height": 50])] {
            let s = K.open(doc)
            try s.execute(id, p)
            try K.aligned(s, id)
        }
        doc.layers.append(Layer(name: "Gradient", content: .fill(.gradient(GradientFill(stops: [ColorStop(0, .black), ColorStop(1, .white)], angle: 0,
                                                                                         scale: 1, style: .linear, reverse: false, align: false)))))
        let s = K.open(doc)
        #expect(try s.beforeImage().document().size == doc.size, "as opened")
        try s.execute("image.canvasSize", ["width": 60_100, "height": 60_000, "anchor": "topLeft"])
        #expect(throws: (any Error).self) { try s.beforeImage().document() }
        #expect(throws: (any Error).self) { try s.execute("document.before") }
    }

    // MARK: What does not move it

    @Test func beforeNeedsNoSnapshotAndNoEarlyHistoryState() throws {
        let s = Session()
        try s.execute("prefs.set", ["path": "performance.historyStates", "value": 2])
        s.addDocument(K.picture())
        try s.execute("image.imageRotation.90cw")
        for _ in 0..<4 { try K.paint(s) }
        let states = try #require(s.active?.history.entries.count)
        #expect(states == 3 && s.active?.history.snapshots.isEmpty == true)
        try K.aligned(s, "history dropped")
        #expect(s.active?.history.entries.count == states, "asking for before is no step")
    }

    /// A snapshot brings its own canvas back, and before follows it.
    @Test func beforeFollowsTheCanvasOfAChosenSnapshot() throws {
        let s = try K.painted()
        let first = try #require(try s.execute("history.newSnapshot")["snapshot"])
        try s.execute("image.imageRotation.90cw")
        let turned = try #require(try s.execute("history.newSnapshot")["snapshot"])
        try s.execute("history.selectSnapshot", ["snapshot": first])
        #expect(try K.aligned(s, "the first snapshot") == K.square)
        try s.execute("history.selectSnapshot", ["snapshot": turned])
        #expect(try K.aligned(s, "the turned snapshot") == K.rect(25, 10, 45, 30))
    }

    @Test func savingLeavesBeforeAndRevertGoesBackToTheSavedCanvas() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "before-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func path(_ name: String) -> String { dir.appending(path: name).path }
        let s = try K.painted()
        try s.execute("image.imageRotation.180")
        try s.saveDocument(to: path("own.pcraft"), pcraftForm: .singleFile)
        let turned = try K.aligned(s, "saved")
        // The turn keeps the canvas size, so nothing but the saved trail tells the two canvases apart.
        try s.execute("image.imageRotation.180")
        try s.execute("file.saveACopy", ["path": .string(path("other.pcraft"))])
        try s.execute("file.revert")
        #expect(try K.aligned(s, "a copy elsewhere changes nothing") == turned)
        #expect(s.undo())
        #expect(try K.aligned(s, "the revert undone") == K.square)
        try s.execute("file.saveACopy", ["path": .string(path("own.pcraft")), "overwrite": true])
        try s.execute("image.imageRotation.90cw")
        try s.execute("file.revert")
        #expect(try K.aligned(s, "the copy over the own file") == K.square)
        // What a save wrote is the document as its job took it, whatever edit came after.
        try s.execute("image.imageRotation.180")
        let job = try s.saveJob(to: path("own.pcraft"))
        let written = try job.run()
        try s.execute("image.imageRotation.180")
        try s.finishSave(job, written)
        #expect(s.active?.isDirty == true)
        try s.execute("file.revert")
        #expect(try K.aligned(s, "a save that took a while") == turned)
        // Opened again, before is the file: the painted square is in it.
        let t = Session()
        try t.execute("file.open", ["path": .string(path("own.pcraft"))])
        #expect(try !K.bounds(K.before(t), K.green).isEmpty)
    }

    /// A refused canvas change, and one taken back with its compound step, leave before where it was.
    @Test func aFailedChangeDoesNotMoveBefore() throws {
        let s = try K.painted()
        #expect(throws: (any Error).self) { try s.execute("image.crop", ["x": .int(Int(Int32.min)), "y": 0, "width": 10, "height": 10]) }
        #expect(throws: (any Error).self) {
            try AnalysisCommands.compound(s, "Both") { s in
                try s.execute("image.imageRotation.90cw")
                throw EngineError.other("no")
            }
        }
        #expect(try K.aligned(s, "failed") == K.square)
        try s.execute("image.imageRotation.180")
        #expect(try K.aligned(s, "after the failure") == K.rect(50, 25, 70, 45))
    }

    /// Steps grouped into one history state keep a turn that leaves the pixels as they were: the blank canvas is turned.
    @Test func aGroupTurnsBeforeOnABlankCanvasAndAnAbandonedOneDoesNot() throws {
        let s = K.open(K.picture())
        try s.edit("Fill") { doc, _ in
            let id = doc.layers[0].id
            doc.withRaster(of: id) { K.fill(&$0, K.page, SIMD4(1, 1, 1, 1)) }
        }
        s.beginHistoryGroup("Turn")
        try s.execute("image.imageRotation.180")
        s.endHistoryGroup()
        #expect(try K.bounds(K.before(s), K.red) == K.rect(50, 25, 70, 45))
        #expect(s.undo())
        #expect(try K.bounds(K.before(s), K.red) == K.square)
        s.beginHistoryGroup("Turn")
        try s.execute("image.imageRotation.90cw")
        s.abandonHistoryGroup()
        #expect(try K.bounds(K.before(s), K.red) == K.square)
    }

    /// Reading "before" is no edit: a moved selection stays afloat in the document it belongs to.
    @Test func readingBeforeLeavesAFloatingSelectionAfloat() throws {
        let s = try K.painted()
        try s.execute("select.rect", ["x": 10, "y": 15, "width": 20, "height": 20])
        try s.execute("select.float", ["dx": 15, "dy": 0])
        let i = try #require(s.activeIndex), steps = s.documents[i].history.pastCount
        try s.execute("document.before", ["x": 12, "y": 17])
        try s.execute("document.openBefore")
        #expect(s.documents[i].view[FloatCommands.FloatingKey.self] != nil)
        #expect(s.documents[i].history.pastCount == steps)
    }

    // MARK: Commands

    @Test func theCommandsDescribeAndOpenBefore() throws {
        let s = try K.painted()
        try s.execute("image.imageRotation.90cw")
        let r = try s.execute("document.before", ["x": 30, "y": 15])
        #expect(r["width"] == 60 && r["height"] == 80 && r["mode"] == "Rgb" && r["depth"] == 8 && r["layers"] == 1)
        #expect(r["pixel"]?.arrayValue?.compactMap(\.doubleValue) == [1, 0, 0, 1])
        #expect(throws: (any Error).self, "half a point") { try s.execute("document.before", ["x": 30]) }
        let source = s.active?.id
        try s.execute("document.openBefore")
        let copy = try #require(s.active)
        #expect(copy.id != source && copy.doc.name == "picture before" && copy.isDirty)
        #expect(try K.bounds(copy.doc, K.red) == K.rect(25, 10, 45, 30))
        // The copy is a document of its own: its before starts as it was made.
        #expect(try K.aligned(s, "the copy") == K.rect(25, 10, 45, 30))
        #expect(throws: (any Error).self, "no document") { try Session().execute("document.before") }
    }

    /// A document can be added with a selection: it is not part of its picture.
    @Test func theOpenedSelectionIsNotInTheOpenedBefore() throws {
        let s = try K.painted()
        try s.execute("select.all")
        let selected = try #require(s.active?.doc)
        #expect(selected.selection != nil)
        s.addDocument(selected)
        #expect(try K.before(s).selection == nil)
        try s.execute("document.openBefore")
        #expect(s.active?.doc.selection == nil)
    }

    // MARK: The added area

    /// A fill layer has no edge of its own; in "before" it ends where the opened canvas did.
    @Test func aFillLayerLeavesTheAddedAreaTransparent() throws {
        var doc = K.picture()
        doc.layers.append(Layer(name: "Fill", content: .fill(.solid(.white))))
        let s = K.open(doc)
        try s.execute("image.canvasSize", ["width": 100, "height": 60, "anchor": "topLeft"])
        #expect(try K.alpha(K.before(s), 90, 10) == 0)
        #expect(try K.alpha(K.before(s), 79, 59) == 1)
        try s.execute("image.imageRotation.90cw")
        #expect(try K.alpha(K.before(s), 10, 90) == 0)
        #expect(try K.alpha(K.before(s), 10, 10) == 1)
    }

    static func shadow(angle: Float) throws -> Effects {
        let p: JSONValue = ["distance": 30, "size": 4, "angle": .number(Double(angle)), "useGlobalLight": false, "opacity": 100]
        return Effects(enabled: true, items: [try #require(LayerStyleCommands.effectFromParams("dropShadow", p))])
    }

    /// What a layer shows past the opened canvas is not part of the picture as opened, whichever masks it has, and nothing
    /// inside the canvas changes for it: a shadow thrown into it from outside stays.
    @Test func whatReachesPastTheCanvasDoesNotShowInTheAddedArea() throws {
        let from = try Self.shadow(angle: 0), out = try Self.shadow(angle: 180)
        let outside = K.rect(82, 20, 98, 40), across = K.rect(30, 20, 98, 40)
        func with(_ l: Layer, _ f: (inout Layer) -> Void) -> Layer { var l = l; f(&l); return l }
        func mask() -> LayerMask { var m = LayerMask.revealAll(); m.surface.fill(K.rect(0, 0, 50, 60), with: [0.5]); return m }
        let wide = VectorMask(path: K.path(40, 10, 110, 40)), narrow = VectorMask(path: K.path(40, 10, 100, 40))
        let fill = Layer(name: "Fill", content: .fill(.solid(.white)))
        let shape = Layer(name: "Shape", content: .shape(ShapeLayer(path: K.path(60, 10, 120, 40), fill: .solid(.rgb(0, 1, 0)))))
        var text = TextLayer()
        text.cache = K.pixels(across).surface
        let cases: [(String, Layer)] = [
            ("a shadow from outside", with(K.pixels(outside)) { $0.effects = from }),
            ("pixels across the edge", K.pixels(across)),
            ("a shape across the edge", shape),
            ("type across the edge", Layer(name: "Type", content: .text(text))),
            ("a group with a shadow", with(Layer.group("Group", [K.pixels(K.rect(30, 20, 70, 40))])) { $0.effects = out }),
            ("a vector mask", with(K.pixels(across)) { $0.vectorMask = narrow }),
            ("both masks and a shadow thrown out", with(K.pixels(across)) { $0.vectorMask = narrow; $0.mask = mask(); $0.effects = out }),
            ("both masks and a shadow from across the edge", with(K.pixels(K.rect(72, 20, 98, 40))) { $0.vectorMask = wide; $0.mask = mask(); $0.effects = from }),
            ("a feathered, half dense mask", with(K.pixels(across)) { var m = mask(); m.feather = 6; m.density = 0.5; $0.mask = m }),
            ("a fill with a shadow", with(fill) { $0.effects = out }),
            ("a fill with both masks and a shadow", with(fill) { $0.vectorMask = wide; $0.mask = mask(); $0.effects = out }),
        ]
        // What it is clipped to, what is clipped to it, and what is beneath its group where it knocks out to that.
        let across2 = K.rect(5, 5, 98, 55)
        let soft = { (c: SIMD4<Float>) in
            with(K.pixels(K.rect(20, 20, 65, 40), c)) {
                $0.vectorMask = VectorMask(path: K.path(20, 10, 90, 40), feather: 4)
                $0.mask = .revealAll()
                $0.effects = out
                $0.advanced.vectorMaskHidesEffects = true
            }
        }
        let clipped = { (l: Layer) in with(l) { $0.clipped = true; $0.blend = .multiply } }
        let hole = with(soft(K.green)) { $0.fillOpacity = 0; $0.advanced.knockout = .shallow }
        for (what, layers) in [("clipped to a base", [K.pixels(across2), clipped(soft(K.red))]),
                               ("a base with a layer clipped to it", [soft(K.green), clipped(K.pixels(across2, K.red))]),
                               ("a knockout in a group", [K.pixels(across2, K.red), Layer.group("Group", [K.pixels(across2), hole])])] {
            try K.addedAreaStaysTransparent(what, K.document(layers))
        }
        for (what, layer) in cases {
            var doc = K.document([layer])
            CanvasGeometry.refresh(&doc, .shapes)
            try K.addedAreaStaysTransparent(what, doc)
        }
    }

    /// A filter layer filters what is beneath it over the whole canvas.
    @Test func aFilterLayerEndsAtTheOpenedCanvas() throws {
        let s = K.open(K.document([K.pixels(K.rect(50, 10, 80, 50))]))
        try s.execute("layer.newAdjustmentLayer.gaussianBlur", ["radius": 4])
        try K.addedAreaStaysTransparent("a blur", #require(s.active?.doc))
    }

    /// A layer that knocks out to the Background still does in "before".
    @Test func aKnockoutStillShowsTheBackgroundInBefore() throws {
        for knockout in [Knockout.shallow, .deep] {
            var doc = Document.withBackground(name: "page", size: PixelSize(width: 80, height: 60), mode: .rgb, depth: .u8, fill: .rgb(1, 0, 0))
            var top = K.pixels(K.rect(20, 20, 60, 40))
            top.fillOpacity = 0
            top.advanced.knockout = knockout
            doc.layers += [K.pixels(K.page), top]
            #expect(try K.bounds(doc, K.red) == K.rect(20, 20, 60, 40), "\(knockout): the opened image shows the Background through both layers")
            let s = K.open(doc)
            for width in [100, 120] {
                try s.execute("image.canvasSize", ["width": .int(width), "height": 60, "anchor": "topLeft"])
                #expect(try K.bounds(K.before(s), K.red) == K.rect(20, 20, 60, 40), "\(knockout), \(width) wide")
                #expect(try K.alpha(K.before(s), 90, 30) == 0, "\(knockout), \(width) wide: the added area")
            }
        }
    }

    /// A gradient is laid out in the canvas, or in what its masks show of it: neither changes inside the opened canvas when
    /// the canvas grows, and the area it gains stays empty. In a CMYK document it mixes the inks of its stops.
    @Test func aGradientKeepsItsLayoutWhenTheCanvasGrows() throws {
        func gradient(_ a: PCColor, _ b: PCColor, align: Bool = true, dither: Bool = false) -> Layer {
            Layer(name: "Gradient", content: .fill(.gradient(GradientFill(stops: [ColorStop(0, a), ColorStop(1, b)], angle: 0, scale: 1, style: .linear,
                                                                          reverse: false, dither: dither, align: align))))
        }
        var masked = gradient(.black, .rgb(0, 1, 0))
        var m = LayerMask.hideAll()
        m.surface.fill(K.rect(10, 10, 70, 50), with: [1])
        m.feather = 6
        masked.mask = m
        masked.effects = try Self.shadow(angle: 180)
        for (what, layer) in [("a gradient", gradient(.black, .rgb(0, 1, 0))), ("one not aligned with the layer", gradient(.black, .rgb(0, 1, 0), align: false)),
                              ("one with a feathered mask and a shadow", masked), ("a dithered one", gradient(.black, .rgb(0, 0.1, 0), dither: true))] {
            try K.addedAreaStaysTransparent(what, K.document([layer]))
        }
        let inks = gradient(PCColor.rgb(0, 1, 1).converted(to: .cmyk), PCColor.rgb(1, 1, 0).converted(to: .cmyk))
        try K.addedAreaStaysTransparent("a CMYK gradient", K.document([inks], mode: .cmyk))
    }

    /// A gradient of a CMYK document mixes the inks of its stops, in "before" as in the opened image: black ink alone stays
    /// so, also on a canvas so wide that it is drawn in bands, and with the document's own profile.
    @Test func aCMYKGradientKeepsItsInksWhenTheCanvasGrows() throws {
        func ink(_ c: Float, _ m: Float, _ y: Float, _ k: Float) -> PCColor { PCColor(mode: .cmyk, c: SIMD4(c, m, y, k), alpha: 1) }
        for (a, b) in [(ink(0, 0, 0, 1), ink(0, 0, 0, 0.2)), (ink(1, 0, 0, 0), ink(0, 0, 1, 0))] {
            for (w, h, icc) in [(80, 60, nil), (40_000, 2, nil), (80, 60, [UInt8](BuiltinProfile.coatedCMYK.profile.data))] as [(Int, Int, [UInt8]?)] {
                var doc = Document(name: "page", size: PixelSize(width: w, height: h), mode: .cmyk, depth: .u8)
                doc.iccProfile = icc
                doc.layers = [Layer(name: "Gradient", content: .fill(.gradient(GradientFill(stops: [ColorStop(0, a), ColorStop(1, b)], angle: 0, scale: 1,
                                                                                            style: .linear, reverse: false))))]
                let renderer = EngineRenderer.shared, row = PixelRect(x: 0, y: 0, width: w, height: 1)
                let opened = try renderer.compositeToSurface(doc, format: doc.pixelFormat).readRegion(row)
                let s = K.open(doc)
                try s.execute("image.canvasSize", ["width": .int(w + 20), "height": .int(h), "anchor": "topLeft"])
                let was = try #require(K.before(s).layers.first?.surface).readRegion(row)
                #expect(was.count == opened.count && was == opened, "\(w) wide, profile \(icc != nil)")
                if a.c.w == 1 { #expect(stride(from: 0, to: was.count, by: 5).allSatisfy { was[$0] == 0 && was[$0 + 1] == 0 && was[$0 + 2] == 0 }, "black ink only") }
            }
        }
    }

    /// The opened image shows the pixels the file stored for a fill, so "before" does on any canvas.
    @Test func everyCanvasKeepsTheStoredPixelsOfAFill() throws {
        for (id, p, want) in [("image.canvasSize", ["width": 60, "height": 50, "anchor": "topLeft"] as JSONValue, K.rect(0, 0, 60, 50)),
                              ("image.canvasSize", ["width": 100, "height": 70, "anchor": "topLeft"], K.page),
                              ("image.imageSize", ["width": 160, "height": 120, "resample": "nearest"], K.rect(0, 0, 160, 120))] {
            var l = Layer(name: "Fill", content: .fill(.solid(.white)))
            l.fillCache = FillCache(fill: .solid(.white), surface: try #require(K.pixels(K.page).surface))
            let s = K.open(K.document([l]))
            try s.execute(id, p)
            #expect(try K.bounds(K.before(s), K.green) == want, "\(id)")
        }
    }

    /// A white layer with `over` above it, whose fill the file stored as all green.
    static func storedFill(_ fill: Fill) throws -> Document {
        var l = Layer(name: "over", content: .fill(fill))
        l.fillCache = FillCache(fill: fill, surface: try #require(K.pixels(K.page).surface))
        return K.document([K.pixels(K.page, SIMD4(1, 1, 1, 1), name: "white"), l])
    }

    /// A turn by any angle draws a fill again from its settings, but "before" turns the pixels the file stored for it.
    @Test func aTurnByAnyAngleKeepsTheStoredPixelsOfAFill() throws {
        let s = K.open(try Self.storedFill(.solid(.white)))
        try s.execute("image.rotation.arbitrary", ["angle": 20])
        let was = try K.before(s)
        let (x, y) = (Int32(was.size.width / 2), Int32(was.size.height / 2))
        #expect(try EngineRenderer.shared.render(was, region: K.rect(x, y, x + 1, y + 1)).px[0] == K.green)
        #expect(try K.alpha(was, 0, 0) == 0, "the added corner")
    }

    /// A new size that changes the proportions draws a pattern again, but "before" resizes the pixels the file stored for it.
    @Test func aNewSizeKeepsTheStoredPixelsOfAPattern() throws {
        for (id, p) in [("image.imageSize", ["width": 160, "height": 60, "resample": "nearest"] as JSONValue),
                        ("image.crop", ["x": 0, "y": 0, "width": 80, "height": 60, "targetWidth": 160, "targetHeight": 60, "resample": "nearest"])] {
            let s = K.open(try Self.storedFill(.pattern(PatternFill(name: "Checker", id: "checker"))))
            try s.execute(id, p)
            #expect(try K.bounds(K.before(s), K.green) == K.rect(0, 0, 160, 60), "\(id)")
        }
    }

    /// What a crop deleted of an artboard's white must not come back with a larger canvas. What it only hid does. (Here the
    /// current image keeps its artboard at the old size either way; photocraft's crop fits it to the frame.)
    @Test(arguments: [true, false]) func aCropCutsTheCanvasArtboardOfBefore(_ delete: Bool) throws {
        let s = K.open(K.document())
        try s.execute("layer.new.artboard", ["rect": [0, 0, 80, 60]])
        s.addDocument(try #require(s.active?.doc))
        try s.execute("image.crop", ["x": 0, "y": 0, "width": 40, "height": 40, "deleteCroppedPixels": .bool(delete)])
        try s.execute("image.canvasSize", ["width": 80, "height": 60, "anchor": "topLeft"])
        #expect(try K.alpha(K.before(s), 20, 20) == 1)
        #expect(try K.alpha(K.before(s), 60, 20) == (delete ? 0 : 1))
        #expect(try K.alpha(#require(s.active?.doc), 60, 20) == 1)
    }

    // MARK: Linked files

    /// The file a smart object links to can change after the document was opened, or be one the session may not open.
    /// "Before" shows it as it was, whatever the canvas went through.
    @Test func aChangedLinkedFileLeavesBeforeAsOpenedAndUnread() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "before-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appending(path: "linked.png").path
        func write(_ c: PCColor) throws {
            let doc = Document.withBackground(name: "linked", size: PixelSize(width: 80, height: 60), mode: .rgb, depth: .u8, fill: c)
            try EngineRenderer.shared.png(doc, maxSide: 0).write(to: URL(filePath: path))
        }
        // Not the shared renderer, which notes what it could not draw for everybody.
        let renderer = EngineRenderer()
        for (id, p) in [("image.imageSize", ["width": 160, "height": 120] as JSONValue), ("image.imageRotation.90cw", [:]), ("image.rotation.arbitrary", ["angle": 90]),
                        ("image.rotation.arbitrary", ["angle": 20]), ("image.canvasSize", ["width": 100, "height": 70]), ("image.crop", ["x": 5, "y": 5, "width": 60, "height": 50])] {
            try write(.rgb(1, 0, 0))
            let s = Session(services: EngineServices(renderer: renderer))
            s.addDocument(K.document())
            try s.execute("file.placeLinked", ["path": .string(path)])
            s.addDocument(try #require(s.active?.doc))
            try write(.rgb(0, 1, 0))
            try s.execute(id, p)
            let was = try K.before(s), mid = (Int32(was.size.width / 2), Int32(was.size.height / 2))
            #expect(try renderer.render(was, region: K.rect(mid.0, mid.1, mid.0 + 1, mid.1 + 1)).px[0] == K.red, "\(id): as opened")
            // Placed again without its pixels: nothing may be read for them here.
            try write(.rgb(1, 0, 0))
            var bare = try #require(s.documents.first?.doc)
            for i in bare.layers.indices { bare.updateLayer(at: [i]) { l in if case .smart = l.content { l.withSmartObject { $0.cache = nil } } } }
            s.addDocument(bare)
            try s.execute(id, p)
            let unread = try K.before(s)
            #expect(try renderer.render(unread, region: unread.bounds).px.allSatisfy { $0.w == 0 }, "\(id): read a linked file")
        }
    }

    // MARK: Memory

    @Test func beforeSharesTheUnchangedTiles() throws {
        let s = K.open(Document.withBackground(name: "wide", size: PixelSize(width: 1200, height: 40), mode: .rgb, depth: .u8, fill: .white))
        try K.paint(s)
        func tiles(_ d: Document?) throws -> [TileCoord: UInt64] {
            let surface = try #require(d?.layers.first?.surface)
            return Dictionary(uniqueKeysWithValues: surface.tileCoords.compactMap { c in surface.tile(c).map { (c, $0.generation) } })
        }
        let now = try tiles(s.active?.doc), was = try tiles(K.before(s))
        #expect(now.count > 3 && now.filter { was[$0.key] != $0.value }.count == 1, "only the painted tile is held twice")
        // A canvas change that moves no pixel copies none.
        try s.execute("image.imageSize", ["resolution": 300])
        #expect(try K.before(s).resolutionDpi == 300)
        #expect(try tiles(K.before(s)) == was)
    }

    /// The before image last made can be made again, so it takes no undo state out of a full history and goes itself.
    @Test func makingBeforeCostsNoUndoState() throws {
        let s = try K.painted()
        try s.execute("image.imageRotation.90cw")
        try K.paint(s)
        let st = try #require(s.active)
        let full = st.history.pixelBytes(st.doc)
        try s.updateActive { st in
            st.history.maxBytes = full
            st.trimHistory()
        }
        #expect(s.active?.history.pastCount == 3, "the states fit")
        let image = try s.beforeImage()
        _ = try image.document()
        #expect(image.ready != nil)
        try s.updateActive { $0.trimHistory() }
        #expect(s.active?.history.pastCount == 3 && image.ready == nil, "the image went, no state did")
        try K.aligned(s, "made again")
    }

    /// Once the history dropped the state of the opened image, only the kept copy holds its pixels: it is released instead
    /// of costing the undo states that fit, and `document.before` says it is gone.
    @Test func theOpenedImageIsReleasedBeforeItCostsAnUndoState() throws {
        let s = K.open(Document.withBackground(name: "wide", size: PixelSize(width: 1200, height: 40), mode: .rgb, depth: .u8, fill: .white))
        for c in [K.red, K.green, SIMD4(0, 0, 1, 1)] {
            try s.edit("Fill") { doc, _ in
                let id = doc.layers[0].id, all = doc.bounds
                doc.withRaster(of: id) { K.fill(&$0, all, c) }
            }
        }
        let st = try #require(s.active)
        let opened = try #require(st.openedDocument)
        // Room for all but the opened image: the current picture and three states have tiles of their own.
        let own = History().pixelBytes(opened)
        #expect(own > 0 && st.history.pastCount == 3)
        try s.updateActive { st in
            st.history.maxBytes = st.history.pixelBytes(st.doc) - own
            st.trimHistory()
        }
        let now = try #require(s.active)
        #expect(now.history.pastCount == 2, "only the state of the opened image went")
        #expect(now.openedDocument == nil)
        #expect(throws: (any Error).self) { try s.beforeImage() }
        #expect(throws: (any Error).self) { try s.execute("document.before") }
        #expect(throws: (any Error).self) { try s.execute("document.openBefore") }
    }

    /// Purge Undo reports only what it gave back: the opened document's pixels stay for "before".
    @Test func purgeUndoDoesNotCountThePixelsBeforeKeeps() throws {
        let s = try K.painted()
        #expect(try s.execute("edit.purge.undo")["bytes"] == 0)
        #expect(try K.aligned(s, "purged") == K.square)
    }

    // MARK: The port's own

    /// A document nobody edited looks the same in "before" as it does now, on the canvas it had: whatever a command does to
    /// the layers, "before" has had it too.
    @Test(arguments: BeforeKit.changes.indices)
    func anUneditedDocumentAndItsBeforeLookTheSame(_ i: Int) throws {
        let (id, p, _) = K.changes[i]
        var doc = K.picture()
        var soft = K.pixels(K.rect(20, 10, 60, 40), SIMD4(0, 0, 1, 0.5))
        soft.blend = .multiply
        var shape = Layer(name: "Shape", content: .shape(ShapeLayer(path: K.path(44, 20, 70, 50), fill: .solid(.rgb(0.9, 0.6, 0.1)))))
        shape.opacity = 0.7
        doc.layers += [Layer.group("Group", [soft]), shape]
        CanvasGeometry.refresh(&doc, .shapes)
        // A free rotation and a Perspective Crop turn and bend the picture "before" is, shadow and all. A layer's shadow
        // keeps its light in the current image, so there the two differ.
        let bends = ["image.rotation.arbitrary", "image.perspectiveCrop"].contains(id) && p["angle"] != 90 || p["angle"] != nil && p["angle"] != 90
        if !bends { doc.layers[1].withChildren { c in if let fx = try? Self.shadow(angle: 120) { c[0].effects = fx } } }
        let s = K.open(doc)
        try s.execute(id, p)
        let now = try #require(s.active?.doc), was = try K.before(s)
        #expect(was.size == now.size)
        let a = try K.flat(now), b = try K.flat(was)
        // Shown as far as "before" has something there; its edge after a free rotation is a mix with nothing.
        var off: [Float] = []
        for (p, q) in zip(a, b) where q.w > 0.999 { off.append((0..<3).map { abs(p[$0] - q[$0]) }.max() ?? 0) }
        off.sort()
        #expect(off.count > a.count / 3)
        // They take the layers through the filter one by one, and "before" the picture: edges differ a little.
        let (median, most) = (off[off.count / 2], off[off.count - 1])
        #expect(median < 0.004 && most < (bends ? 0.1 : 0.004), "\(id) \(p.serialized()): median \(median), largest \(most)")
    }

    /// The canvas draws the document and its before one after the other through one renderer. Both share the ids of their
    /// layers, so neither may be given what the renderer kept for the other.
    @Test func oneRendererDrawsBothInTurn() throws {
        var layer = K.pixels(K.rect(10, 10, 50, 40))
        layer.effects = try Self.shadow(angle: 120)
        var mask = LayerMask.revealAll()
        mask.surface.fill(K.rect(10, 10, 20, 40), with: [0.3])
        layer.mask = mask
        layer.vectorMask = VectorMask(path: K.path(5, 5, 45, 45))
        var gradient = Layer(name: "Fill", content: .fill(.gradient(GradientFill(stops: [ColorStop(0, .black), ColorStop(1, .white)], angle: 0, scale: 1,
                                                                                 style: .linear, reverse: false))))
        gradient.opacity = 0.4
        var opened = K.picture()
        opened.layers += [layer, gradient]
        let s = K.open(opened)
        try s.edit("Everything") { doc, _ in
            doc.updateLayer(layer.id) { l in
                l.mask?.surface.fill(K.rect(20, 10, 40, 40), with: [0.6])
                l.vectorMask = VectorMask(path: K.path(5, 5, 35, 45))
                l.effects = (try? Self.shadow(angle: 0)) ?? l.effects
                l.withRaster { K.fill(&$0, K.rect(15, 15, 30, 30), K.red) }
            }
        }
        for step in ["as opened", "turned", "larger"] {
            if step == "turned" { try s.execute("image.imageRotation.90cw") }
            if step == "larger" { try s.execute("image.canvasSize", ["width": 90, "height": 110]) }
            let now = try #require(s.active?.doc), was = try K.before(s)
            let shared = s.services.renderer
            var drawn: [[SIMD4<Float>]] = []
            for d in [now, was, now, was] { drawn.append(try shared.render(d, region: d.bounds).px) }
            for (d, got) in [(now, drawn[0]), (was, drawn[1]), (now, drawn[2]), (was, drawn[3])] {
                let fresh = try EngineRenderer().render(d, region: d.bounds).px
                #expect(got == fresh, "\(step)")
            }
            #expect(drawn[0] != drawn[1], "\(step): the edit shows in one of them")
        }
    }

    /// A copy, a scratch session and another document have a before of their own.
    @Test func everyDocumentHasItsOwn() throws {
        let s = try K.painted()
        try s.execute("image.imageRotation.90cw")
        let scratch = try ScratchSession(of: s)
        let shown = try scratch.run("image.canvasSize", ["width": 100, "height": 100])
        #expect(shown.size == PixelSize(width: 100, height: 100))
        try scratch.run { t in
            try t.execute("image.canvasSize", ["width": 100, "height": 100])
            #expect(try K.aligned(t, "in the scratch copy") == K.rect(45, 20, 65, 40))
        }
        #expect(try K.aligned(s, "its source") == K.rect(25, 10, 45, 30))
        try s.execute("image.duplicate")
        #expect(try !K.bounds(K.before(s), K.green).isEmpty, "the copy was made with the edit")
        #expect(try K.before(s).size == PixelSize(width: 60, height: 80))
    }

    /// A view asks for the image with every frame: it is made once a canvas, and says when it's another one.
    @Test func theImageIsMadeOnceAndSaysWhenItChanged() throws {
        let s = try K.painted()
        let first = try s.beforeImage()
        #expect(first.ready?.size == PixelSize(width: 80, height: 60), "at hand without a canvas change")
        try s.execute("image.canvasSize", ["width": 100, "height": 70])
        let grown = try s.beforeImage()
        #expect(!grown.isSame(as: first) && grown.ready == nil)
        let made = try grown.document()
        try K.paint(s)
        let after = try s.beforeImage()
        #expect(after.isSame(as: grown) && after.ready?.layers.first?.id == made.layers.first?.id, "an edit keeps it")
        try s.execute("image.canvasSize", ["width": 100, "height": 70])
        #expect(try s.beforeImage().isSame(as: grown), "a Canvas Size to the same size is none")
        after.discard()
        #expect(grown.ready == nil)
        #expect(try grown.document().size == made.size, "and can be made again")
        // Two that are far from each other are made from wherever the last one stands.
        #expect(s.undo() && s.undo() && s.undo())
        try K.aligned(s, "undone")
    }

    /// Image Size through the enlarger runs in the background: before is enlarged without it, when the job lands.
    @Test func anEnlargedImageTakesBeforeAlongWhenItsJobLands() throws {
        let log = EnlargeLog()
        let services = EngineServices()
        services.intelligence.registry.register(enlarger: MarkingEnlarger(log: log, delay: .milliseconds(30)))
        let s = Session(services: services)
        s.addDocument(K.picture())
        guard case .job(let id) = try s.start("image.imageSize", ["width": 160, "height": 120, "enlarger": true]) else {
            Issue.record("expected a job"); return
        }
        #expect(try K.before(s).size == PixelSize(width: 80, height: 60))
        #expect(try s.waitJob(id)["enlarger"]?["used"] == true)
        let was = try K.before(s)
        #expect(was.size == s.active?.doc.size && was.size == PixelSize(width: 160, height: 120))
        let at = try K.bounds(was, K.red)
        #expect(abs(at.x0 - 20) <= 1 && abs(at.y0 - 30) <= 1 && abs(at.x1 - 60) <= 1 && abs(at.y1 - 70) <= 1, "\(at)")
    }

    /// An edit can hand back a document it built anew, or one of another document's: the canvas changes before it stay.
    @Test func anEditThatReplacesTheDocumentKeepsItsTrail() throws {
        let other = try K.painted()
        try other.execute("image.imageRotation.180")
        let foreign = try #require(other.active?.doc)
        for (what, trail) in [("built anew", CanvasTrail()), ("another document's", foreign.canvasTrail)] {
            let s = try K.painted()
            try s.execute("image.imageRotation.90cw")
            try s.edit("Rebuild") { doc, _ in
                var out = Document(name: doc.name, size: doc.size, mode: doc.mode, depth: doc.depth)
                out.layers = doc.layers
                out.canvasTrail = trail
                doc = out
            }
            #expect(try K.aligned(s, what) == K.rect(25, 10, 45, 30))
            // One with another canvas counts as a Canvas Size.
            try s.edit("Rebuild") { doc, _ in
                var out = Document(name: doc.name, size: PixelSize(width: 70, height: 90), mode: doc.mode, depth: doc.depth)
                out.layers = doc.layers
                out.canvasTrail = trail
                doc = out
            }
            #expect(try K.aligned(s, "\(what), larger") == K.rect(25, 10, 45, 30))
            #expect(s.undo() && s.undo() && s.undo())
            #expect(try K.aligned(s, "\(what), undone") == K.square)
        }
    }

    /// A script can turn a canvas any number of times: freeing the trail takes no stack for each.
    @Test func aVeryLongTrailIsFreedWithoutRecursion() {
        let doc = K.document()
        var at = doc
        for _ in 0..<200_000 { at.canvasTrail = CanvasChange.trail(from: at, to: at, by: .turn(.rotate180)) }
        let held = at
        at = doc
        #expect(held.canvasTrail.last != nil && at.canvasTrail.last == nil)
    }

    /// The trail is no content: documents that stand elsewhere are equal, and a file has none.
    @Test func theTrailIsNoContent() throws {
        let s = K.open(K.picture())
        let opened = try #require(s.active?.doc)
        try s.execute("image.imageRotation.180")
        try s.execute("image.imageRotation.180")
        #expect(s.active?.doc == opened && s.active?.doc.canvasTrail.last !== opened.canvasTrail.last)
        #expect(s.active?.doc.canvasTrail.shift == SIMD2(0, 0))
        try s.execute("image.canvasSize", ["width": 100, "height": 70])
        #expect(s.active?.doc.canvasTrail.shift == SIMD2(0, 0))
    }
}
