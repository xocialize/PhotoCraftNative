// Port of photocraft-engine-core (crates/engine-core/src/cmd/smartselect_cmds/quick_edge_ring_depth_tests.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.

import Foundation
import PCDocument
@testable import PCEngine
import PCFoundation
import Testing

/// #12920: above 512 × 512 pixels a Quick Selection of a hard-edged shape ends at its edge in 8-
/// and 16-bit documents (the rim lies inside it). 32-bit documents were not measured for that, so
/// they keep the plain bilinear edge: a ring of partly selected pixels just outside the shape.
@Suite struct SmartSelectQuickEdgeRingTests {
    static let red1 = PixelRect(x0: 100, y0: 100, x1: 300, y1: 250)

    /// The issue's red 1 (100,100–300,250) on an 800 × 600 white document of `mode` and `depth`.
    func session(_ mode: ColorMode, _ depth: SampleType) throws -> Session {
        var doc = Document.withBackground(name: "t", size: PixelSize(width: 800, height: 600), mode: mode, depth: depth, fill: .rgb(1, 1, 1))
        let id = try #require(doc.layers.first?.id)
        doc.withRaster(of: id) { bg in
            bg.fill(Self.red1, with: bg.format.components(fromRGBA: SIMD4(220.0 / 255, 30.0 / 255, 30.0 / 255, 1)))
        }
        let s = Session()
        _ = s.addDocument(doc)
        return s
    }

    /// The bounds of the selected pixels, how many lie outside red 1 and how many are fully selected.
    struct Result: Equatable {
        var bounds: PixelRect
        var outside: Int
        var full: Int
    }

    /// A default click on red 1's centre in `s`.
    func click(_ s: Session, sampleAllLayers: Bool = false) throws -> Result {
        try s.execute("select.quick", ["points": [[200, 175]], "size": 30, "sampleAllLayers": .bool(sampleAllLayers)])
        let cover = try #require(s.active?.doc.selection).readRegion(PixelRect(x: 0, y: 0, width: 800, height: 600))
        var r = Result(bounds: .empty, outside: 0, full: 0)
        for (i, v) in cover.enumerated() where v >= 0.5 / 255 {
            let px = PixelRect(x: i % 800, y: i / 800, width: 1, height: 1)
            r.bounds = r.bounds.union(px)
            if v > 254.5 / 255 { r.full += 1 }
            if !Self.red1.contains(px) { r.outside += 1 }
        }
        return r
    }

    @Test func eightAndSixteenBitSelectionsEndAtTheEdge() throws {
        for depth in [SampleType.u8, .u16] {
            #expect(try click(session(.rgb, depth)) == Result(bounds: Self.red1, outside: 0, full: 29304), "\(depth)")
        }
    }

    /// Not measured for #12920: 32-bit keeps its ring, one pixel all round (2 × (200 + 150) + 4).
    @Test func a32BitSelectionKeepsItsRingOutsideTheEdge() throws {
        #expect(try click(session(.rgb, .f32)) == Result(bounds: PixelRect(x0: 99, y0: 99, x1: 301, y1: 251), outside: 704, full: 29304))
    }

    /// Lab, CMYK and Grayscale documents end at the edge as RGB does.
    @Test func everyColourModeEndsAtTheEdge() throws {
        for mode in [ColorMode.lab, .cmyk, .grayscale] {
            #expect(try click(session(mode, .u8)) == Result(bounds: Self.red1, outside: 0, full: 29304), "\(mode)")
        }
    }

    /// With Sample All Layers on, a layer above (a blue square away from red 1) does not bring the
    /// ring back.
    @Test func sampleAllLayersEndsAtTheEdgeToo() throws {
        let s = try session(.rgb, .u8)
        try s.edit("Blue") { doc, _ in
            var l = Layer.raster("Blue", format: doc.pixelFormat)
            l.withRaster { $0.fill(PixelRect(x0: 600, y0: 350, x1: 700, y1: 450), with: [30.0 / 255, 30.0 / 255, 220.0 / 255, 1]) }
            doc.layers.append(l)
        }
        let r = try click(s, sampleAllLayers: true)
        #expect(r.bounds == Self.red1 && r.outside == 0, "\(r)")
    }
}
