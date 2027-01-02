// The "before" of a compare view: the document as it was opened or created, carried along with every change of the canvas
// (rotation, flip, Image Size, Crop, Trim, Canvas Size), so an unedited pixel sits at the same place in it and in the
// current image. After photocraft's crates/engine-core/src/cmd/before_image_cmds.rs (#28251), MIT OR Apache-2.0, © ArtCraft
// Team and the PhotoCraft contributors, which has Photoshop's behaviour as measured there.
//
// A `DocState` keeps the opened document, whose tiles are shared with the current one. Every edit that changes the canvas
// puts a `CanvasChange` on the document's `CanvasTrail`, linked to the one before it, so undo, redo, a chosen snapshot and
// a step taken back need nothing here. The image is made only when it is asked for, by making the same changes on the
// opened document.
//
// photocraft keeps the layers and gives each what ends it at the opened canvas. Here, once a change uncovers area that the
// opened image doesn't have, the changes are made on the opened image as one layer: all of it looks as opened, and the new
// area is transparent, whatever the layers are.

import Foundation
import PCAlgo
import PCDocument
import PCFoundation
import PCHistory
import Synchronization

/// Image Size's new size in pixels, and how it gets there.
struct ImageResample: Sendable {
    var size: PixelSize
    var filter: Resample
}

/// One change of the canvas, with every setting resolved against the document it was made in.
enum CanvasStep: Sendable {
    /// Image Rotation by a right angle, or a flip.
    case turn(CanvasGeometry.Turn)
    /// Image Rotation by any other angle, clockwise.
    case rotate(degrees: Double, interpolation: Interp)
    /// A new resolution (ppi), then a new size in pixels.
    case resize(ImageResample?, resolution: Float?)
    /// The canvas gets `size`, with the old one's origin at `shift`.
    case canvas(shift: SIMD2<Int32>, size: PixelSize)
    /// Crop or Trim to a rectangle, then a new size and resolution. `delete`: the pixels outside are gone.
    case crop(PixelRect, delete: Bool, target: ImageCommands.CropTarget)
    /// Perspective Crop of the quad `corners`, which `map` takes onto a canvas of `size`.
    case perspective(corners: [SIMD2<Double>], map: Homography, size: PixelSize, interpolation: Interp, resolution: Float?)

    /// Whether the change leaves a document with the canvas `canvas` as it is.
    func isNothing(on canvas: PixelSize) -> Bool {
        switch self {
        case .resize(let to, let resolution): resolution == nil && (to == nil || to?.size == canvas)
        case .canvas(let shift, let size): shift == .zero && size == canvas
        default: false
        }
    }

    /// Whether the new canvas can have area the old one hadn't. A Perspective Crop counts: it maps pixels, so the image goes
    /// through it as one layer, as the command rasterizes the layers it is given.
    func uncovers(from canvas: PixelRect) -> Bool {
        switch self {
        case .turn, .resize: false
        case .rotate(let degrees, _): degrees.truncatingRemainder(dividingBy: 90) != 0
        case .perspective: true
        case .canvas(let shift, let size): !canvas.offsetBy(dx: shift.x, dy: shift.y).contains(PixelRect(size: size))
        case .crop(let r, _, _): !canvas.contains(r)
        }
    }
}

extension CanvasStep {
    /// Whether the change can leave pixels past the new canvas, for a later one to bring back.
    func hides(from canvas: PixelRect) -> Bool {
        switch self {
        case .canvas(let shift, let size): !PixelRect(size: size).contains(canvas.offsetBy(dx: shift.x, dy: shift.y))
        case .crop(let r, let delete, _): !delete && !r.contains(canvas)
        default: false
        }
    }

    /// Whether the change deletes the pixels past the new canvas. Shapes and fills have none to delete.
    var deletes: Bool { if case .crop(_, true, _) = self { true } else { false } }
}

/// The opened image on its way through the canvas changes.
struct BeforeWork: Sendable {
    /// Its layers, or one layer with all of them, and then the hidden ones it carries along.
    var doc: Document
    /// All but the Background, for the area where a change covers the Background and not the layers above it.
    var above: LayerId?
    /// The shapes and fills alone, for the area where a change deletes the pixels of the other layers.
    var live: LayerId?

    /// The image itself.
    var image: Document {
        var doc = doc
        doc.layers.removeAll { $0.id == above || $0.id == live }
        return doc
    }

    func surface(_ id: LayerId?) -> Surface? { id.flatMap { id in doc.layers.first { $0.id == id }?.surface } }

    /// Cuts the image to `canvas`, with `other` past it.
    mutating func cut(_ index: Int, to canvas: PixelRect, over other: Surface?) {
        guard let s = doc.layers[index].surface else { return }
        doc.updateLayer(at: [index]) { l in l.withRaster { $0 = s.cut(to: canvas, over: other) } }
    }
}

/// A canvas change a document has had, and the one before it. Immutable, and shared by every copy of the document that had it.
/// The first one is the document as it was opened, with no step: every `DocState` begins its own.
final class CanvasChange: Sendable {
    /// Only `deinit` changes it.
    nonisolated(unsafe) private(set) var previous: CanvasChange?
    let step: CanvasStep?
    /// Which `DocState`'s trail this is.
    private let origin: Origin
    let uncovers: Bool
    let hides: Bool
    /// The document had a Background, which the change gave the new area its colour: what an earlier change only hid of it is
    /// gone there. The layers above it show again what was hidden of them.
    let coversBackground: Bool

    private final class Origin: Sendable {}

    private init() {
        previous = nil
        step = nil
        origin = Origin()
        uncovers = false
        hides = false
        coversBackground = false
    }

    private init(_ step: CanvasStep, after previous: CanvasChange, on before: Document) {
        self.previous = previous
        self.step = step
        origin = previous.origin
        uncovers = step.uncovers(from: before.bounds)
        hides = step.hides(from: before.bounds)
        switch step {
        case .canvas, .crop: coversBackground = uncovers && before.background != nil
        default: coversBackground = false
        }
    }

    /// Frees a long trail link by link: each link freeing the next takes stack for every one.
    deinit {
        var link = previous.take()
        while isKnownUniquelyReferenced(&link) { link = link?.previous.take() }
    }

    /// The trail of a document just opened.
    static func opened() -> CanvasTrail {
        var trail = CanvasTrail()
        trail.last = CanvasChange()
        return trail
    }

    /// Where `after` stands, made of `before` by an edit that changed the canvas by `step`, or that names no change: then
    /// what it did to the canvas by itself (artboards) counts as a Canvas Size.
    static func trail(from before: Document, to after: Document, by step: CanvasStep?) -> CanvasTrail {
        let last = before.canvasTrail.last as? CanvasChange ?? CanvasChange()
        // An earlier state of the document put in place (a snapshot) brings its own. One the edit built anew, or took from
        // another document, has nothing to bring: it follows on `before`.
        if let own = after.canvasTrail.last as? CanvasChange, own !== last, own.origin === last.origin {
            var trail = CanvasTrail()
            trail.last = own
            return trail
        }
        let step = step ?? .canvas(shift: after.canvasTrail.shift, size: after.size)
        var trail = CanvasTrail()
        trail.last = step.isNothing(on: before.size) ? last : CanvasChange(step, after: last, on: before)
        return trail
    }

    /// Makes the change on `work`: the opened document, or one of `BeforeImage.flattened`.
    func run(on work: inout BeforeWork) throws {
        if coversBackground, !work.doc.layers.isEmpty {
            work.cut(0, to: work.doc.bounds, over: work.surface(work.above ?? work.live))
        }
        var step = step
        if case .crop(let r, true, let target) = step, let live = work.surface(work.live) {
            work.cut(0, to: r, over: live)
            if let i = work.doc.layers.firstIndex(where: { $0.id == work.above }) { work.cut(i, to: r, over: live) }
            step = .crop(r, delete: false, target: target)
        }
        try Self.make(step, on: &work.doc)
        // A Perspective Crop leaves pixel layers only.
        if case .perspective = step, work.live != nil {
            work.doc.layers.removeAll { $0.id == work.live }
            work.live = nil
        }
    }

    private static func make(_ step: CanvasStep?, on doc: inout Document) throws {
        let cmd = BeforeImageCommands.read
        switch step {
        case nil:
            break
        case .turn(let turn):
            CanvasGeometry.turnCanvas(&doc, turn)
        case .rotate(let degrees, let interpolation):
            try ModeCommands.rotateDocument(&doc, degrees, interpolation, background: .zero)
        case .resize(let to, let resolution):
            if let resolution { doc.resolutionDpi = resolution }
            if let to, to.size != doc.size {
                // The opened image can have more bytes a pixel than the one the command changed.
                try ImageCommands.checkResampleBudget(cmd, doc, to.size.width, to.size.height, "")
                ImageCommands.resampleDocument(&doc, to.size.width, to.size.height, to.filter)
            }
        case .canvas(let shift, let size):
            try ImageCommands.translateDocument(&doc, cmd, shift.x, shift.y)
            doc.size = size
            CanvasGeometry.refresh(&doc, .shapes)
        case .crop(let r, let delete, let target):
            try ImageCommands.cropDocument(&doc, cmd, r, deletePixels: delete, extension: .zero)
            if let (w, h) = target.size { try ImageCommands.checkResampleBudget(cmd, doc, w, h, "") }
            target.apply(&doc)
        case .perspective(let corners, let map, let size, let interpolation, let resolution):
            PerspectiveCropCommands.apply(&doc, corners, map, (size.width, size.height), interpolation, .zero)
            if let resolution { doc.resolutionDpi = resolution }
        }
    }
}

/// The document as it was opened or created, which its `DocState` keeps.
struct OpenedImage: Sendable {
    /// nil once `release` gave it up.
    private(set) var document: Document?
    /// The canvas the document's file has, which Revert goes back to.
    var saved: CanvasTrail
    /// The last image made from it.
    fileprivate let made = Made()

    init(_ document: Document) {
        self.document = document
        saved = document.canvasTrail
    }

    /// The documents it keeps in memory: `work` has every layer of the image made, and what it carries along.
    var documents: [Document] { [document, made.value.withLock { $0?.work.doc }].compactMap { $0 } }

    /// Drops the last image made, which can be made again.
    func releaseMade() { made.value.withLock { $0 = nil } }

    /// Gives up the opened document too, which frees the tiles nothing else holds. No image can be made after that.
    mutating func release() {
        document = nil
        releaseMade()
    }

    /// The last image made and the change it stands at. Shared by the copies of a `DocState`: changes are told apart by
    /// identity, so what one copy made is right for any.
    fileprivate final class Made: Sendable {
        /// The layers the changes are made on.
        enum Form: Equatable { case layers, flat(above: Bool, live: Live) }
        /// Which layers a Crop that deletes pixels leaves whole.
        enum Live: Equatable { case none, drawn, drawnAndStoredFills }
        struct Image: Sendable {
            var change: CanvasChange
            var document: Document
            /// What the next change goes on from.
            var work: BeforeWork
            var form: Form
        }
        let value = Mutex<Image?>(nil)
        /// One image is made at a time: a second request waits for the first one's.
        let making = Mutex<Void>(())
    }
}

/// The image of a document as it was opened or created, with the canvas changes the document has had since: rotation,
/// flips, Image Size, Crop, Trim and Canvas Size. The area they added is transparent. It does not depend on the history or
/// its snapshots. Get one from `Session.beforeImage()` where the session lives, and make its `document()` anywhere.
public struct BeforeImage: Sendable {
    private let opened: Document
    private let change: CanvasChange
    /// The document's canvas, which the image has to have.
    private let size: PixelSize
    private let made: OpenedImage.Made
    private let renderer: EngineRenderer

    fileprivate init?(_ state: DocState, _ renderer: EngineRenderer) {
        guard let document = state.opened.document, let last = state.doc.canvasTrail.last as? CanvasChange else { return nil }
        opened = document
        change = last
        size = state.doc.size
        made = state.opened.made
        self.renderer = renderer
    }

    /// Whether both are the same image, so one that is shown needs no change.
    public func isSame(as other: BeforeImage) -> Bool { change === other.change && made === other.made }

    /// The image, if it is at hand: without a canvas change it always is, and else after `document()` made it.
    public var ready: Document? {
        if change.step == nil { return opened.size == size ? Self.picture(opened) : nil }
        return made.value.withLock { $0?.change === change ? $0?.document : nil }
    }

    /// The image as a document: the opened one, or one made of it. Making it takes about what the canvas changes took, so
    /// call it off the main thread unless it is `ready`. It is kept until another one is made. Throws when it is too large.
    public func document() throws -> Document {
        if let ready { return ready }
        return try made.making.withLock { _ in
            if let ready { return ready }
            return try make()
        }
    }

    /// Drops the image made, which can be made again: a view that ends does this.
    public func discard() { made.value.withLock { $0 = nil } }

    private func make() throws -> Document {
        var changes: [CanvasChange] = []
        var at: CanvasChange? = change
        while let c = at, c.step != nil {
            changes.append(c)
            at = c.previous
        }
        changes.reverse()
        var form = OpenedImage.Made.Form.layers
        if let uncovered = changes.lastIndex(where: \.uncovers) {
            let hidden = changes.firstIndex(where: \.hides), deleted = changes.firstIndex { $0.step?.deletes == true }
            // Rotate Canvas drops the pixels a file stored for a fill: the current image draws it anew from then on.
            let redrawn = changes.contains { if case .rotate = $0.step { true } else { false } }
            let live = deleted.map { $0 < uncovered } == true && Self.hasLive(opened, storedFills: redrawn)
            form = .flat(above: hidden.map { changes[$0...].contains(where: \.coversBackground) } == true && opened.layers.count > 1 && opened.background != nil,
                         live: !live ? .none : redrawn ? .drawnAndStoredFills : .drawn)
        }
        var work: BeforeWork
        // The last image made is where to go on from, when it is on the way.
        if let held = made.value.withLock({ $0 }), held.form == form, let i = changes.firstIndex(where: { $0 === held.change }) {
            work = held.work
            changes.removeFirst(i + 1)
        } else {
            work = BeforeWork(doc: Self.picture(opened))
            if case .flat(let above, let live) = form { work = try Self.flattened(work.doc, renderer, above: above, live: live) }
        }
        for c in changes { try c.run(on: &work) }
        var doc = work.image
        if doc.size != size {
            throw EngineError.other("internal error: the image as opened came out \(doc.size.width) × \(doc.size.height), the document is \(size.width) × \(size.height)")
        }
        doc.canvasTrail = CanvasTrail()
        made.value.withLock { $0 = .init(change: change, document: doc, work: work, form: form) }
        return doc
    }

    /// Without the view and tool state a document can be opened with.
    private static func picture(_ doc: Document) -> Document {
        var doc = doc
        doc.selection = nil
        doc.quickMask = nil
        doc.quickMaskUnselected = false
        return doc
    }

    /// `doc` as one layer that ends at its canvas, and hidden ones with a part of its layers.
    private static func flattened(_ doc: Document, _ renderer: EngineRenderer, above: Bool, live: OpenedImage.Made.Live) throws -> BeforeWork {
        var work = BeforeWork(doc: doc)
        work.doc.layers = [Layer(name: "Layer 0", content: .raster(try pixels(of: doc, renderer)))]
        func carry(_ name: String, _ part: Document) throws -> LayerId {
            var l = Layer(name: name, content: .raster(try pixels(of: part, renderer)))
            l.visible = false
            work.doc.layers.append(l)
            return l.id
        }
        let background = doc.background?.id
        var rest = doc
        rest.layers.removeAll { $0.id == background }
        if above { work.above = try carry("Above the Background", rest) }
        if live != .none {
            // The others stay as empty layers: what is clipped to one shows nowhere.
            ImageCommands.forEachLayer(&rest.layers) { l in
                if !l.isLive(storedFills: live == .drawnAndStoredFills), l.holdsPixels { l.content = .raster(Surface(format: doc.pixelFormat)); l.fillCache = nil }
            }
            work.live = try carry("Shapes and fills", rest)
        }
        return work
    }

    /// Whether a Crop that deletes pixels leaves a layer that a larger canvas shows whole again. Artboards have no compare view.
    private static func hasLive(_ doc: Document, storedFills: Bool) -> Bool {
        doc.artboards.isEmpty && doc.walk().contains { $0.layer.isLive(storedFills: storedFills) }
    }

    private static func pixels(of doc: Document, _ renderer: EngineRenderer) throws -> Surface {
        if doc.layers.count == 1, case .raster(let own)? = doc.layers.first?.content, doc.layers[0].showsPlainPixels {
            // One layer is its own composite: its pixels stay the file's.
            return own.cut(to: doc.bounds)
        }
        let (w, h) = (doc.size.width, doc.size.height)
        if UInt64(max(w, 0)) * UInt64(max(h, 0)) > FileCommands.maxFlattenPixels {
            throw EngineError.other("the image as it was opened, \(w) × \(h) pixels, is too large to draw")
        }
        return try renderer.compositeToSurface(doc, format: doc.pixelFormat)
    }
}

extension Session {
    /// The image of a document (the active one by default) as it was opened, to compare it with. Throws without one, and
    /// once the opened document was given up to keep the history within its memory limit.
    public func beforeImage(_ index: Int? = nil) throws -> BeforeImage {
        guard let i = index ?? activeIndex, documents.indices.contains(i) else { throw EngineError.noDocument }
        guard let image = BeforeImage(documents[i], services.renderer) else {
            throw EngineError.other("The image as it was opened is gone: it was released to keep the history within its memory limit")
        }
        return image
    }
}

extension DocState {
    /// The document as it was opened or created. nil once it was given up to keep the history within its memory limit.
    public var openedDocument: Document? { opened.document }

    /// Keeps the history within its memory limit (`History.trim`), and then the image as opened: the last one made goes, and
    /// then the opened document itself, when the tiles only they hold go past the limit. They never cost an undo step.
    mutating func trimHistory() {
        history.trim(doc)
        guard history.maxBytes > 0, opened.document != nil else { return }
        let images = opened.documents
        // The first state has the opened image's tiles, until it is dropped.
        if history.holdsTiles(of: images) || history.pixelBytes(doc, and: images) <= history.maxBytes { return }
        opened.releaseMade()
        let all = history.pixelBytes(doc, and: opened.documents)
        if all > history.maxBytes && all > history.pixelBytes(doc) { opened.release() }
    }
}

extension Surface {
    /// The pixels inside `canvas` with an alpha channel, and outside it nothing, or what `other` has there. Also for a surface
    /// that came without alpha or with an opaque default pixel. Whole tiles inside stay shared.
    fileprivate func cut(to canvas: PixelRect, over other: Surface? = nil) -> Surface {
        var s = self
        if !s.format.alpha { s = s.converted(to: PixelFormat(mode: format.mode, sample: format.sample, alpha: true)) }
        s = s.withTransparentDefault(within: canvas)
        var out = Surface(format: s.format)
        if let other {
            out = other.format == s.format ? other : other.converted(to: s.format)
            for c in out.tileCoords where s.tile(c) == nil {
                let r = c.rect.intersect(canvas)
                if !r.isEmpty { out.writeInterleaved(r, [UInt8](repeating: 0, count: r.area * s.format.bytesPerPixel)) }
            }
        } else if canvas.contains(s.tileBounds) {
            return s
        }
        var whole: [(TileCoord, Tile)] = []
        s.forEachTile { c, t in
            let r = c.rect.intersect(canvas)
            if r == c.rect { whole.append((c, t)) } else if !r.isEmpty { out.writeInterleaved(r, s.readInterleaved(r)) }
        }
        out.putTiles(whole)
        return out
    }
}

extension Layer {
    /// A shape, or a fill without stored pixels of its settings: drawn anew for every canvas. Type and smart objects keep what was drawn of them.
    fileprivate func isLive(storedFills: Bool) -> Bool {
        switch content {
        case .shape: true
        case .fill(let fill): storedFills || fillCache?.fill != fill
        default: false
        }
    }

    fileprivate var holdsPixels: Bool {
        switch content {
        case .group, .adjustment: false
        default: true
        }
    }

    /// Whether a document of this pixel layer alone shows its pixels as they are.
    fileprivate var showsPlainPixels: Bool {
        visible && opacity == 1 && fillOpacity == 1 && !clipped && blend == .normal && mask == nil && vectorMask == nil && effects.items.isEmpty
            && excludedChannels == 0 && blendIf.isDefault && advanced == AdvancedBlending()
    }
}
