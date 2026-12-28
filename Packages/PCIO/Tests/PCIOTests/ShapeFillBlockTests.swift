// Port of photocraft-io (crates/io/tests/it/vector.rs: the #1281 tests), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// photocraft #1281: a shape whose fill lives in `vscg`, as in every shape Photoshop CS6 and later writes, saves it there
// alone, never with a `SoCo` / `GdFl` / `PtFl` beside it.

import Foundation
import PCDocument
import PCFoundation
import PCIOCore
import PCIOMaps
import PCPSD
import Testing
@testable import PCIO

@Suite struct ShapeFillBlockTests {
    init() { ExportSweep.install() }

    static let red = Fill.solid(.rgb(1, 0, 0)), blue = Fill.solid(.rgb(0, 0, 1))
    static func gradient(_ a: PCColor, _ b: PCColor) -> Fill {
        .gradient(.init(stops: [ColorStop(0, a), ColorStop(1, b)], angle: 45, scale: 0.5, style: .radial, reverse: true))
    }

    /// A document with one shape filled with `fill`, holding the blocks `kept`.
    static func shape(_ fill: Fill, kept: [PSDLayerBlock]) -> Document {
        var d = Document.withBackground(name: "t", size: PixelSize(width: 64, height: 64), mode: .rgb, depth: .u8, fill: .white)
        var l = MapsKit.shapeLayer("Shape", ShapeLayer(path: VectorPath([.polygon([(8, 8), (56, 8), (56, 56), (8, 56)])]), fill: fill), canvas: d.bounds)
        l.psdBlocks = kept
        d.layers.append(l)
        return d
    }

    static func block(_ key: String, _ data: [UInt8]) -> PSDLayerBlock {
        PSDLayerBlock(key: FourCC(key).psdKey, data: data + [UInt8](repeating: 0, count: (4 - data.count % 4) % 4))
    }

    static func fills(_ f: PSDFile) throws -> [PSDTaggedBlock] {
        let r = try #require(f.layers.first { $0.block("vmsk") != nil || $0.block("vsms") != nil })
        return r.blocks.filter { ["vscg", "SoCo", "GdFl", "PtFl"].contains($0.key) }
    }

    @Test(arguments: [("x.psd", false), ("x.psd", true), ("x.psb", true)])
    func aFillInVscgIsNotDoubledByAFillBlock(_ name: String, _ photoshop: Bool) throws {
        let cases = [(Self.red, Self.blue), (Self.gradient(.rgb(1, 0, 0), .rgb(0, 0, 1)), Self.gradient(.rgb(0, 1, 0), .rgb(0, 0, 1))), (Self.red, Self.gradient(.rgb(0, 1, 0), .black))]
        for (fill, edited) in cases {
            let kept = Self.block("vscg", VectorMap.vscgBytes(fill))
            // An earlier save left a standalone block too.
            let stale = Blocks.writeFill(fill)
            for blocks in [[kept], [kept, Self.block(stale.0.string, stale.1)]] {
                for want in [fill, edited] {
                    var d = Self.shape(fill, kept: blocks)
                    guard case .shape(var sh) = d.layers[1].content else { return }
                    sh.fill = want
                    d.layers[1].content = .shape(sh)
                    let out = try MapsKit.export(d, name, options: MapsKit.options(photoshop: photoshop))
                    let written = try Self.fills(PSDFile(bytes: out.bytes))
                    #expect(written.map(\.key) == ["vscg"], "\(name) \(fill) → \(want): \(written.map(\.key))")
                    #expect(written.first.flatMap { VectorMap.fillFromVscg([UInt8]($0.data)) } == want)
                    guard case .shape(let back) = try MapsKit.importFile(out.bytes, name).document.layers[1].content else {
                        Issue.record("not a shape")
                        continue
                    }
                    #expect(back.fill == want)
                }
            }
        }
    }
}
