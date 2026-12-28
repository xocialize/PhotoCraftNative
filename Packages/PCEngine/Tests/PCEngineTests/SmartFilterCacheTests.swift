// Photoshop re-renders a smart object's filters from the picture stored before them (`FEid`). A
// file without that cache opens, but Photoshop then takes the filtered layer for the unfiltered
// one and applies the filters a second time as soon as anything changes (measured in 28.1).

import Foundation
@testable import PCEngine
import PCDocument
import PCFormat
import PCFoundation
import PCIOSmart
import PCPSD
import Testing

@Suite struct SmartFilterCacheTests {
    static let canvas = PixelRect(x0: 0, y0: 0, x1: 24, y1: 16)

    /// A document as a PSD import leaves it: a red smart object with a blur, its contents and its
    /// filter cache in the document's global blocks.
    func fixture() throws -> Document {
        let s = Session()
        try s.execute("file.new", ["width": 24, "height": 16])
        try s.execute("layer.new.layer")
        try s.edit("red") { doc, active in
            let fmt = doc.pixelFormat
            doc.withRaster(of: try #require(active)) { $0.fill(PixelRect(x0: 8, y0: 5, x1: 16, y1: 11), with: fmt.components(fromRGBA: SIMD4(1, 0, 0, 1))) }
        }
        try s.execute("layer.smartObjects.convertToSmartObject")
        try s.execute("filter.blur.gaussianBlur", ["radius": 2])
        return try reopened(try export(try document(s)))
    }

    func document(_ s: Session) throws -> Document { try #require(s.active).doc }

    func export(_ doc: Document, _ format: String = "psd") throws -> [UInt8] {
        let out = try EngineIO.export(doc, as: format, services: EngineServices())
        #expect(out.warnings.isEmpty, "\(out.warnings)")
        return out.bytes
    }

    func reopened(_ bytes: [UInt8]) throws -> Document {
        try EngineIO.importFile(name: "s.psd", bytes: bytes, services: EngineServices()).document
    }

    /// The placed id and `SoLd` bytes of each filtered smart object, and the cache items.
    func placed(_ bytes: [UInt8]) throws -> (layers: [(id: String, sold: Data)], cache: [PSDFilterEffectsItem]) {
        let file = try PSDFile(bytes: bytes)
        let layers = try file.layers.compactMap { l -> (String, Data)? in
            guard let b = l.blocks.first(where: { $0.key == "SoLd" }) else { return nil }
            return (try #require(SmartMap.parseSold([UInt8](b.data))).placed, b.data)
        }
        return (layers, try file.globalBlocks.filter { $0.key == "FEid" }.flatMap { try PSDFilterEffects(bytes: $0.data).items })
    }

    func session(_ doc: Document) throws -> (Session, LayerId) {
        let s = Session()
        let id = try #require(doc.walk().first { if case .smart = $0.layer.content { true } else { false } }).layer.id
        s.addDocument(doc)
        try s.selectLayer(id)
        return (s, id)
    }

    @Test func aCopiedSmartFilterTakesItsUnfilteredPicture() throws {
        let doc = try fixture()
        let original = try placed(try export(doc))
        #expect(original.cache.count == 1 && original.cache.first?.id == original.layers.first?.id)

        // Copy and Paste into a document of the same size, as .psd, .psb and by way of .pcraft.
        let (s, _) = try session(doc)
        try s.execute("edit.copy")
        try s.execute("file.new", ["width": 24, "height": 16])
        try s.execute("edit.paste")
        let pasted = try document(s)
        for (doc, format) in [(pasted, "psd"), (pasted, "psb"), (try PcraftFormat.load(try PcraftFormat.save(pasted)), "psd")] {
            let copy = try placed(try export(doc, format))
            #expect(copy.layers.map(\.sold) == original.layers.map(\.sold), "\(format): nothing else about the layer changes")
            #expect(copy.cache == original.cache, "\(format): the picture before the filter")
        }

        // Copy to Document, into one that has a filtered smart object of its own.
        let other = try fixture()
        let (t, id) = try session(doc)
        t.addDocument(other)
        try t.execute("layer.copyToDocument", ["document": 1, "source": 0, "layers": .ids([id])])
        let both = try placed(try export(try document(t)))
        #expect(both.layers.count == 2)
        #expect(Set(both.cache.map(\.id)) == Set(both.layers.map(\.id)) && both.cache.count == 2, "one cache for each")
        for item in both.cache { #expect(item.slots == original.cache.first?.slots) }
    }

    /// The stored planes are the old mode's: a 16-bit document can't use an 8-bit cache.
    @Test func aChangeOfModeOrDepthMakesTheCacheAnew() throws {
        for (command, depth, colours) in [("bits16", 16, 3), ("bits32", 32, 3), ("cmyk", 8, 4), ("grayscale", 8, 1), ("lab", 8, 3)] {
            let doc = try fixture()
            let old = try #require(try placed(try export(doc)).cache.first)
            let (s, _) = try session(doc)
            try s.execute("image.mode.\(command)")
            let out = try placed(try export(try document(s)))
            let item = try #require(out.cache.first, "\(command)")
            #expect(out.cache.count == 1 && item.id == out.layers.first?.id, "\(command)")
            #expect(item.depth == UInt32(depth), "\(command)")
            #expect(item.slots.dropLast().filter { $0 != nil }.count == colours, "\(command)")
            #expect(item.slots != old.slots, "\(command)")
        }
    }
}
