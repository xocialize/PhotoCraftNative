// Port of photocraft-io (crates/io/tests/effects_multi.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
// Multiple instances of an effect (Photoshop CC's several strokes / shadows / overlays) and
// multi-subpath shape components survive a PSD round trip and render the same. The `lfx2`
// layout of several instances is checked at block level in PCIOMapsTests' EffectsMapTests;
// here the whole document goes through export and import and is composited by PCRender (with the
// CoreGraphics stand-in for photocraft-vector's shape rendering).

import Foundation
import PCDocument
import PCFoundation
import PCIOCore
import PCIOMaps
import PCPSD
import Testing
@testable import PCIO

@Suite struct EffectsMultiTests {
    init() { ExportSweep.install() }
    static func stroke(_ size: Float, _ position: StrokePosition, _ paint: FxPaint, _ opacity: Float) -> Effect {
        .stroke(StrokeFx(common: FxCommon(.normal, opacity), size: size, position: position, paint: paint))
    }

    /// Max premultiplied difference of the two composites (photocraft's local `max_diff`).
    static func maxDiff(_ a: Document, _ b: Document) throws -> Float {
        let (x, y) = (try MapsKit.flatten(a).px, try MapsKit.flatten(b).px)
        #expect(x.count == y.count)
        var m: Float = 0
        for (p, q) in zip(x, y) { for c in 0 ..< 4 { m = max(m, abs(p[c] * p.w - q[c] * q.w)) } }
        return m
    }

    /// A Shape Burst stroke is Photoshop's `shapeburst`, not Linear (photocraft #14999).
    @Test(arguments: [false, true]) func aShapeBurstStrokeRoundtrips(_ photoshop: Bool) throws {
        var d = Document.withBackground(name: "t", size: PixelSize(width: 64, height: 48), mode: .rgb, depth: .u8, fill: .white)
        var l = Layer.raster("blob", format: .rgba8)
        l.withRaster { $0.fill(rect(20, 14, 44, 34), with: [0.8, 0.2, 0.1, 1]) }
        let grad = StyleGradient(stops: [ColorStop(0, .rgb(0, 0, 1)), ColorStop(1, .rgb(1, 1, 0))], style: .shapeBurst, angle: 90, reverse: true)
        l.effects.items = [Self.stroke(8, .outside, .gradient(grad), 1)]
        d.layers.append(l)
        let options = MapsKit.options(photoshop: photoshop)
        let bytes = try MapsKit.export(d, options: options).bytes
        let block = try #require(MapsKit.layerBlock(try PSDFile(bytes: bytes), "blob", "lfx2"))
        #expect(Data(block).range(of: Data("shapeburst".utf8)) != nil, "written under Photoshop's name")
        let back = try MapsKit.importFile(bytes, options: options).document
        guard case .stroke(let s)? = back.layers.last?.effects.items.first, case .gradient(let g) = s.paint else { Issue.record("a gradient stroke"); return }
        #expect(g.style == .shapeBurst && g.reverse)
        #expect(try Self.maxDiff(d, back) <= 1.0 / 255)
    }

    @Test(arguments: [false, true]) func severalStrokesAndShadowsRoundtrip(_ photoshop: Bool) throws {
        var d = Document.withBackground(name: "t", size: PixelSize(width: 64, height: 48), mode: .rgb, depth: .u8, fill: .white)
        var l = Layer.raster("blob", format: .rgba8)
        l.withRaster { $0.fill(rect(20, 14, 44, 34), with: [0.8, 0.2, 0.1, 1]) }
        let grad = StyleGradient(stops: [ColorStop(0, .rgb(0, 0, 1)), ColorStop(1, .rgb(1, 1, 0))], angle: 30)
        guard case let .dropShadow(base) = Effect.defaultDropShadow() else {
            Issue.record("the default drop shadow is a drop shadow")
            return
        }
        var moved = base
        moved.distance = 9
        moved.angle = 45
        moved.useGlobalLight = false
        let shadow = Effect.dropShadow(moved)
        l.effects.items = [
            Self.stroke(2, .outside, .color(.rgb(1, 1, 1)), 1),
            Self.stroke(5, .outside, .gradient(grad), 0.8),
            Self.stroke(3, .inside, .color(.rgb(0, 0.5, 0)), 1),
            Self.stroke(4, .center, .color(.rgb(0, 0, 0)), 0.5),
            Effect.defaultDropShadow(),
            shadow,
        ]
        d.layers.append(l)
        let back = try MapsKit.roundtrip(d, options: MapsKit.options(photoshop: photoshop))
        let fx = back.layers[1].effects.items
        let strokes: [StrokeFx] = fx.compactMap { if case let .stroke(s) = $0 { s } else { nil } }
        #expect(strokes.count == 4)
        #expect(strokes.map(\.size) == [2, 5, 3, 4])
        #expect(strokes.map(\.position) == [.outside, .outside, .inside, .center])
        if strokes.count == 4 {
            if case .gradient = strokes[1].paint {} else { Issue.record("second stroke lost its gradient") }
            #expect(abs(strokes[3].common.opacity - 0.5) < 1e-3)
        }
        #expect(fx.filter { if case .dropShadow = $0 { true } else { false } }.count == 2)
        let m = try Self.maxDiff(d, back)
        #expect(m <= 1.0 / 255 + 1e-5, "render changed by \(m)")
    }

    @Test(arguments: [false, true]) func joinedShapeComponentsRoundtrip(_ photoshop: Bool) throws {
        var d = Document.withBackground(name: "t", size: PixelSize(width: 40, height: 40), mode: .rgb, depth: .u8, fill: .white)
        let outer = Subpath.polygon([(5, 5), (35, 5), (35, 35), (5, 35)])
        let hole = Subpath.polygon([(12, 12), (12, 28), (28, 28), (28, 12)]).withOp(.join)
        let sh = ShapeLayer(path: VectorPath([outer, hole]), fill: .solid(.rgb(0.2, 0.4, 0.9)))
        var l = MapsKit.shapeLayer("ring", sh, canvas: d.bounds)
        l.effects.items = [Self.stroke(2, .outside, .color(.rgb(1, 0, 0)), 1)]
        d.layers.append(l)
        // The hole is stroked too (the outline is the joined component).
        #expect(try MapsKit.pixel(d, 20, 20).y > 0.9, "hole shows the background")
        let inHole = try MapsKit.pixel(d, 20, 13)
        #expect(inHole.x > 0.9 && inHole.y < 0.1, "stroke inside the hole: \(inHole)")
        let back = try MapsKit.roundtrip(d, options: MapsKit.options(photoshop: photoshop))
        guard case let .shape(bsh) = back.layers[1].content else {
            Issue.record("shape layer: \(back.layers[1].content.kindName)")
            return
        }
        #expect(bsh.path.subpaths.map(\.op) == [.combine, .join])
        let m = try Self.maxDiff(d, back)
        #expect(m <= 1.0 / 255 + 1e-5, "render changed by \(m)")
    }

    // MARK: Legacy effects beside, or without, modern ones (photocraft #23841, #23858)

    static let lrfx = FourCC("lrFX").psdKey

    static func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }

    /// A legacy `dsdw` drop shadow record.
    static var shadowRecord: [UInt8] {
        var rec = be32(2) + be32(7 << 16) + be32(0) + be32(90 << 16) + be32(4 << 16)
        rec += [0, 0, 0xFF, 0xFF, 0, 0, 0, 0, 0, 0]
        rec += Array("8BIMmul ".utf8) + [1, 1, 128] + [UInt8](repeating: 0, count: 10)
        return Array("8BIMdsdw".utf8) + be32(UInt32(rec.count)) + rec
    }

    /// A legacy `lrFX` drop shadow, as Photoshop writes beside `lfx2`.
    static var legacyShadow: [UInt8] { [0, 0, 0, 1] + shadowRecord }

    /// A bevel, which the importer skips, then the drop shadow.
    static var legacyBevelAndShadow: [UInt8] { [0, 0, 0, 2] + Array("8BIMbevl".utf8) + be32(6) + [1, 2, 3, 4, 5, 6] + shadowRecord }

    static func art(_ effects: Effects = Effects(), legacy: [UInt8]? = nil) -> Document {
        var d = Document.withBackground(name: "t", size: PixelSize(width: 64, height: 48), mode: .rgb, depth: .u8, fill: .white)
        var l = Layer.raster("art", format: .rgba8)
        l.withRaster { $0.fill(rect(20, 14, 44, 34), with: [0.8, 0.2, 0.1, 1]) }
        l.effects = effects
        if let legacy { l.psdBlocks.append(PSDLayerBlock(key: lrfx, data: legacy)) }
        d.layers.append(l)
        return d
    }

    static func legacy(_ d: Document, _ i: Int = 1) -> [UInt8]? { d.layers[i].psdBlocks.first { $0.key == lrfx }?.data }

    @Test(arguments: [false, true]) func aClearedStyleDoesNotComeBackFromTheLegacyEffectsBlock(_ photoshop: Bool) throws {
        let o = MapsKit.options(photoshop: photoshop)
        let items = [Effect.defaultDropShadow(), Self.stroke(3, .outside, .color(.black), 1)]
        // As a Photoshop file reads: effects from `lfx2` (kept as read), the legacy block beside them.
        var read = try MapsKit.roundtrip(Self.art(Effects(enabled: true, items: items, psdRaw: nil, reference: nil)), options: o)
        #expect(read.layers[1].effects.psdRaw != nil)
        read.layers[1].psdBlocks.append(PSDLayerBlock(key: Self.lrfx, data: Self.legacyShadow))
        #expect(Self.legacy(try MapsKit.roundtrip(read, options: o)) != nil, "an unchanged style keeps its legacy block")

        var cleared = read
        cleared.layers[1].effects = Effects()
        let back = try MapsKit.roundtrip(cleared, options: o)
        #expect(back.layers[1].effects.items.isEmpty, "no effects after Clear Layer Style")
        #expect(Self.legacy(back) == nil)
    }

    /// A style kept in the legacy block alone (Photoshop 5 to CS) stays there while it is unedited, with the bevel the
    /// importer can't read; clearing or editing it drops the block.
    @Test(arguments: [false, true]) func aLegacyOnlyStyleKeepsItsBlockUntilItIsEdited(_ photoshop: Bool) throws {
        let o = MapsKit.options(photoshop: photoshop)
        let block = Self.legacyBevelAndShadow
        let (enabled, items) = try #require(EffectsMap.parseLrfx(block))
        #expect(items.count == 1)
        var d = Self.art(Effects(enabled: enabled, items: items, psdRaw: nil, reference: nil), legacy: block)
        for _ in 0 ..< 2 {
            d = try MapsKit.roundtrip(d, options: o)
            #expect(Self.legacy(d)?.starts(with: block) == true, "the unread bevel is still in the file")
            #expect(d.layers[1].effects.psdRaw == nil && d.layers[1].effects.items == items)
        }
        var cleared = d
        cleared.layers[1].effects = Effects()
        let back = try MapsKit.roundtrip(cleared, options: o)
        #expect(back.layers[1].effects.items.isEmpty && Self.legacy(back) == nil)

        var edited = d
        edited.layers[1].effects.items = [.colorOverlay(.init(common: FxCommon(.normal, 1), color: .rgb(1, 0, 0)))]
        let again = try MapsKit.roundtrip(edited, options: o)
        #expect(again.layers[1].effects.items == edited.layers[1].effects.items)
        #expect(again.layers[1].effects.psdRaw != nil && Self.legacy(again) == nil)
    }

    /// A styled group as Photoshop writes it, `lfxs` with an `lrFX` beside it: both stay while the style is unedited
    /// (upstream drops the `lrFX` on open), an edited style takes the place of both, and a cleared one leaves neither:
    /// Photoshop 28.1 draws a group's `lrFX` when there is no `lfxs`.
    @Test func aStyledGroupKeepsItsLegacyBlockUntilItsStyleIsEdited() throws {
        var d = Self.art()
        var g = Layer.group("set", [d.layers.removeLast()])
        g.effects = Effects(enabled: true, items: [Self.stroke(3, .outside, .color(.black), 1)], psdRaw: nil, reference: nil)
        d.layers.append(g)
        var read = try MapsKit.roundtrip(d)
        #expect(read.layers[1].effects.psdRaw != nil)
        read.layers[1].psdBlocks.append(PSDLayerBlock(key: Self.lrfx, data: Self.legacyShadow))
        let same = try MapsKit.roundtrip(read)
        #expect(Self.legacy(same)?.starts(with: Self.legacyShadow) == true && same.layers[1].effects.psdRaw == read.layers[1].effects.psdRaw)

        var edited = read
        edited.layers[1].effects.items = [Self.stroke(5, .outside, .color(.black), 1)]
        let back = try MapsKit.roundtrip(edited)
        #expect(back.layers[1].effects.items == edited.layers[1].effects.items && Self.legacy(back) == nil)

        var cleared = read
        cleared.layers[1].effects = Effects()
        let none = try MapsKit.roundtrip(cleared)
        #expect(none.layers[1].effects.items.isEmpty && Self.legacy(none) == nil, "no effects after Clear Layer Style")
    }

    /// A group whose style is in the legacy block alone has that style, as in Photoshop 28.1, and keeps the block until
    /// the style is edited.
    @Test func aGroupsLegacyOnlyStyleIsRead() throws {
        let block = Self.legacyBevelAndShadow
        let (enabled, items) = try #require(EffectsMap.parseLrfx(block))
        var d = Self.art()
        var g = Layer.group("set", [d.layers.removeLast()])
        g.effects = Effects(enabled: enabled, items: items, psdRaw: nil, reference: nil)
        g.psdBlocks.append(PSDLayerBlock(key: Self.lrfx, data: block))
        d.layers.append(g)
        for _ in 0 ..< 2 {
            d = try MapsKit.roundtrip(d)
            #expect(d.layers[1].isGroup && d.layers[1].effects.items == items && d.layers[1].effects.psdRaw == nil)
            #expect(Self.legacy(d)?.starts(with: block) == true)
        }
        d.layers[1].effects.items = [Self.stroke(5, .outside, .color(.black), 1)]
        let edited = try MapsKit.roundtrip(d)
        #expect(edited.layers[1].effects.items == d.layers[1].effects.items && Self.legacy(edited) == nil)
    }

    @Test func aLegacyBlockNoEffectsWereReadFromSurvivesAnUnchangedSave() throws {
        // One that can't be decoded.
        let garbage: [UInt8] = [0, 0, 0, 1, 88, 89]
        let back = try MapsKit.roundtrip(try MapsKit.roundtrip(Self.art(legacy: garbage)))
        #expect(Self.legacy(back)?.starts(with: garbage) == true && back.layers[1].effects.items.isEmpty)
        // One beside an `lfx2` that can't be decoded, until a style is added.
        let d = Self.art(Effects(enabled: true, items: [], psdRaw: [0, 0], reference: nil), legacy: Self.legacyShadow)
        // (Not through `MapsKit.export`: its linter refuses the broken block, as it should.)
        func resave(_ d: Document) throws -> Document {
            let o = PSDExportOptions(compositor: MapsKit.compositor, photoshopRecordConventions: false)
            return try MapsKit.psdToDocument(PSDFile(bytes: MapsKit.bytes(PSDExport.file(d, options: o).file)))
        }
        var beside = try resave(d)
        #expect(Self.legacy(beside)?.starts(with: Self.legacyShadow) == true)
        #expect(beside.layers[1].effects.items.isEmpty && beside.layers[1].effects.psdRaw != nil)
        beside.layers[1].effects.items = [Self.stroke(3, .outside, .color(.black), 1)]
        let edited = try resave(beside)
        #expect(edited.layers[1].effects.items.count == 1, "the new style is written")
        #expect(Self.legacy(edited) == nil)
    }
}
