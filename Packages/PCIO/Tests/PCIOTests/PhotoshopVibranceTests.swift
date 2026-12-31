// Photoshop 28.1's own Vibrance layers: seven PSDs it saved (ps-oracle batch M9, `PCIO_M9_DIR`, default
// `<fixtures>/ps-measure/M9-vibrance`; skipped without it). Each reads back as what was set there, and the block we write for
// those settings is Photoshop's, byte for byte but for the descriptor's empty name.
// New in the port; no photocraft counterpart.

import Foundation
import PCDocument
import Testing
@testable import PCIO
@testable import PCIOMaps

enum M9Batch {
    static var directory: URL? { Fixtures.directory("PCIO_M9_DIR", default: "ps-measure/M9-vibrance") }
}

@Suite(.enabled(if: M9Batch.directory != nil, "Photoshop batch M9 not present (set PHOTOCRAFT_FIXTURES or PCIO_M9_DIR)"))
struct PhotoshopVibranceTests {
    typealias V = Adjustment.Vibrance

    static func vibrance(_ d: Document) -> V? {
        for e in d.walk() { if case .adjustment(.vibrance(let v)) = e.layer.content { return v } }
        return nil
    }

    /// The data of the file's one `vibA` block.
    static func block(_ d: [UInt8]) -> [UInt8]? {
        let name = Array("8BIMvibA".utf8)
        guard let at = d.indices.dropLast(12).first(where: { d[$0] == name[0] && Array(d[$0..<$0 + 8]) == name }) else { return nil }
        let n = d[at + 8..<at + 12].reduce(0) { $0 << 8 | Int($1) }
        return Array(d[at + 12..<at + 12 + n])
    }

    @Test(arguments: [("new-v50", V(vibrance: 50, useLegacy: false)), ("new-s50", V(saturation: 50, useLegacy: false)), ("new-v30-s-60", V(vibrance: 30, saturation: -60, useLegacy: false)),
                      ("new-v50-s50", V(vibrance: 50, saturation: 50, useLegacy: false)), ("new-all4", V(vibrance: 40, saturation: 20, temperature: 25, tint: -25, useLegacy: false)),
                      ("new-zero", V(useLegacy: false)), ("old-v50-s50", V(vibrance: 50, saturation: 50))])
    func photoshopsLayers(_ name: String, _ want: V) throws {
        let bytes = [UInt8](try Data(contentsOf: try #require(M9Batch.directory).appendingPathComponent("psd/\(name).psd")))
        let doc = try MapsKit.importFile(bytes, "x.psd", options: MapsKit.options(photoshop: true)).document
        #expect(Self.vibrance(doc) == want, "\(name)")
        var photoshops = try #require(Self.block(bytes))
        let ours = AdjustMap.write(.vibrance(want))[0].data
        // An empty name is one null character to Photoshop and no characters to our descriptor writer; it reads both.
        #expect(photoshops[4..<10].elementsEqual([0, 0, 0, 1, 0, 0]) && ours[4..<8].elementsEqual([0, 0, 0, 0]))
        photoshops.replaceSubrange(4..<10, with: [0, 0, 0, 0])
        // Photoshop pads the block to a multiple of 4 inside its length.
        #expect(Array(photoshops.prefix(ours.count)) == ours && photoshops.dropFirst(ours.count).allSatisfy { $0 == 0 } && photoshops.count - ours.count < 4,
                "\(name): \(photoshops) \(ours)")
        let saved = try MapsKit.export(doc, "x.psd", options: MapsKit.options(photoshop: true)).bytes
        #expect(Self.vibrance(try MapsKit.importFile(saved, "x.psd", options: MapsKit.options(photoshop: true)).document) == want, "\(name): round trip")
    }
}
