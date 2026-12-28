// Port of photocraft-io (crates/io/tests/it/psd_rle_row_recovery.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// photocraft #24132: one layer row whose PackBits run overflows the row no longer empties the layer: that row is clipped
// and the import says so. A row cut short still empties the layer.

import Foundation
import PCDocument
import PCFoundation
import PCIOCore
import PCPSD
import Testing
@testable import PCIO

@Suite struct PSDRowRecoveryTests {
    init() { ExportSweep.install() }

    static let w = 8, h = 6, value: UInt8 = 200
    static let good = PackBits.encode([UInt8](repeating: value, count: w))
    /// A run of 9 samples in a row of 8.
    static let overflowing: [UInt8] = [UInt8(bitPattern: -8), value]

    /// A document with one painted 8×6 layer, `top` rows down, whose `channels` hold `bad` as row 2.
    static func psd(_ channels: [(Int16, [UInt8])], top: Int = 0, psb: Bool = false, mask: Bool = false) throws -> [UInt8] {
        var d = Document.withBackground(name: "t", size: PixelSize(width: w, height: h + top), mode: .rgb, depth: .u8, fill: .white)
        var l = Layer.raster("art", format: .rgba8)
        let area = rect(0, Int32(top), Int32(w), Int32(top + h))
        l.withRaster { $0.fill(area, with: [0.5, 0.25, 0.75, 1]) }
        if mask {
            var m = LayerMask.hideAll()
            m.surface.fill(area, with: [0.5])
            l.mask = m
        }
        d.layers.append(l)
        let name = psb ? "x.psb" : "x.psd"
        var file = try PSDFile(bytes: PSDKit.export(d, name).bytes)
        var layers = file.layers
        let i = try #require(layers.lastIndex { $0.rect.height == h && $0.rect.top == Int32(top) })
        for (id, bad) in channels {
            let rows = (0 ..< h).map { $0 == 2 ? bad : good }
            let table: [UInt8] = rows.flatMap { r -> [UInt8] in (psb ? [0, 0] : []) + [UInt8(r.count >> 8), UInt8(r.count & 0xFF)] }
            let c = try #require(layers[i].channels.firstIndex { $0.id == id })
            layers[i].channels[c] = PSDChannel(id: id, compression: .rle, data: Data(table + Array(rows.joined())))
        }
        file.layers = layers
        return [UInt8](try file.serialized())
    }

    /// The layer's red samples (empty when the layer was emptied), and the import's warnings.
    static func red(_ bytes: [UInt8], top: Int = 0, psb: Bool = false) throws -> (rows: [Float], mask: Float?, warnings: [String]) {
        let r = try PSDKit.importFile(psb ? "x.psb" : "x.psd", bytes)
        let l = try #require(r.document.layers.last)
        let s = try #require(l.surface)
        let m = l.mask?.surface.pixel(x: 0, y: Int32(top)).first
        if s.contentBounds.isEmpty { return ([], m, r.warnings) }
        return ((top ..< top + h).flatMap { y in (0 ..< w).map { s.pixel(x: Int32($0), y: Int32(y))[0] } }, m, r.warnings)
    }

    @Test(arguments: [(0, false), (37, false), (300, false), (0, true)])
    func aRowWhoseRunOverflowsItIsClippedAndTheLayerKept(_ top: Int, _ psb: Bool) throws {
        let (rows, _, warnings) = try Self.red(Self.psd([(0, Self.overflowing)], top: top, psb: psb), top: top, psb: psb)
        #expect(rows.count == Self.w * Self.h, "the layer keeps its pixels: \(warnings)")
        #expect(rows.allSatisfy { abs($0 - Float(Self.value) / 255) < 1e-3 })
        #expect(warnings.contains { $0.contains("\"art\"") && $0.contains("channel 0 has 1 row ") && $0.contains("clipped") }, "\(warnings)")
    }

    /// A literal cut short, a row of too few samples, no data, only a no-op, and a cut packet after an overflowing run.
    @Test(arguments: [[7, 200, 200, 200], [0, 200], [], [128], [248, 200, 7, 200, 200, 200]] as [[UInt8]])
    func aRowThatEndsShortStillEmptiesTheLayer(_ row: [UInt8]) throws {
        let (rows, _, warnings) = try Self.red(Self.psd([(0, row)]))
        #expect(rows.isEmpty, "\(row): nothing is made up")
        #expect(warnings.contains { $0.contains("\"art\"") && $0.contains("could not be decoded") }, "\(warnings)")
    }

    @Test func aLayerEmptiedByALaterChannelSaysNothingWasClipped() throws {
        let (rows, _, warnings) = try Self.red(Self.psd([(0, Self.overflowing), (1, [7, 200, 200, 200])]))
        #expect(rows.isEmpty)
        #expect(!warnings.contains { $0.contains("clipped") }, "\(warnings)")
        #expect(warnings.contains { $0.contains("channel 1 could not be decoded") }, "\(warnings)")
    }

    @Test func aMaskRowIsClippedToo() throws {
        let (rows, mask, warnings) = try Self.red(Self.psd([(PSDChannelID.userMask, Self.overflowing)], mask: true))
        #expect(rows.count == Self.w * Self.h)
        #expect(mask.map { abs($0 - Float(Self.value) / 255) < 1e-3 } == true)
        #expect(warnings.contains { $0.contains("channel -2 has 1 row ") }, "\(warnings)")
    }
}
