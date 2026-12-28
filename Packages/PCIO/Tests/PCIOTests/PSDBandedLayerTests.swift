// Port of photocraft-io (crates/io/src/psd_export/tests.rs: the #5333, #8612 and #10262 tests), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// Layers and masks past the gather size are saved a band of rows at a time, to the bytes of ones gathered whole; ones past
// what a PSD layer may span are left out with a warning.

import Foundation
import PCDocument
import PCFoundation
import PCIOCore
import PCPSD
import Testing
@testable import PCIO

@Suite struct PSDBandedLayerTests {
    init() { ExportSweep.install() }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        var count: Int { lock.withLock { n } }
        func add() { lock.withLock { n += 1 } }
    }

    /// A noisy, translucent layer with a mask, both inset from the canvas.
    static func document(_ mode: ColorMode, _ depth: SampleType, _ w: Int, _ h: Int) -> Document {
        var d = Document(name: "banded", size: PixelSize(width: w, height: h), mode: mode, depth: depth)
        var state: UInt32 = 0x2545_F491
        func noise(_ n: Int, _ ch: Int) -> [Float] {
            (0 ..< n).map { i in
                state ^= state << 13
                state ^= state >> 17
                state ^= state << 5
                // Runs as well as noise, so RLE packs both kinds of row.
                let v: Float = (i / (ch * 40)) % 3 == 0 ? 0.5 : Float(state >> 20) / 4095
                return i % ch == ch - 1 ? max(v, 0.25) : v
            }
        }
        let r = rect(5, 3, Int32(w) - 7, Int32(h) - 2)
        var s = Surface(format: d.pixelFormat)
        s.writeRegion(r, noise(r.area * s.format.channels, s.format.channels))
        var l = Layer.raster("Layer 1", surface: s)
        var m = LayerMask(surface: Surface(format: PixelFormat(mode: .grayscale, sample: depth, alpha: false)))
        m.surface.writeRegion(r, noise(r.area, 1))
        l.mask = m
        d.layers = [l]
        return d
    }

    /// The file of `d`, layers and masks saved in bands of about `rows` rows (nil: whole), and how many bands that took.
    static func file(_ d: Document, psb: Bool = false, rows: Int?) -> (file: PSDFile, warnings: [String], bands: Int) {
        var o = PSDKit.exportOptions(false)
        o.forcePSB = psb
        let bands = Counter()
        if let rows { o.banding = PSDBanding(from: 0, bytes: rows * d.size.width * d.pixelFormat.bytesPerPixel + 3, onBand: { bands.add() }) }
        let r = PSDExport.file(d, options: o)
        return (r.file, r.warnings, bands.count)
    }

    @Test(arguments: [(ColorMode.rgb, SampleType.u8), (.rgb, .u16), (.rgb, .f32), (.cmyk, .u8), (.lab, .u16), (.grayscale, .u8)])
    func bandedLayersWriteTheBytesOfWholeOnes(_ mode: ColorMode, _ depth: SampleType) throws {
        let d = Self.document(mode, depth, 203, 157)
        for psb in [false, true] {
            let whole = Self.file(d, psb: psb, rows: nil)
            #expect(whole.bands == 0)
            for rows in [1, 7, 1000] {
                let banded = Self.file(d, psb: psb, rows: rows)
                #expect(banded.bands > 0 && banded.warnings == whole.warnings)
                let (a, b) = (banded.file.layers[0], whole.file.layers[0])
                #expect(a.rect == b.rect && a.mask == b.mask && a.channels.map(\.id) == b.channels.map(\.id))
                if depth == .f32 {
                    // One zlib stream fed in parts packs differently: the samples are compared.
                    for c in a.channels.map(\.id) {
                        let (x, y) = (try a.decodeChannel(c, depth: 32, version: psb ? .psb : .psd), try b.decodeChannel(c, depth: 32, version: psb ? .psb : .psd))
                        #expect(x == y, "channel \(c), \(rows) rows a band")
                    }
                } else {
                    #expect(a.channels == b.channels, "\(rows) rows a band, psb \(psb)")
                }
            }
        }
    }

    @Test(arguments: [SampleType.u8, .u16, .f32]) func bandedLayersRoundTrip(_ depth: SampleType) throws {
        let d = Self.document(.rgb, depth, 181, 133)
        let (file, warnings, _) = Self.file(d, rows: 5)
        #expect(warnings.isEmpty, "\(warnings)")
        let back = try PSDImport.document(PSDFile(bytes: [UInt8](try file.serialized()))).document
        #expect(back.layers[0].surface?.readRegion(d.bounds) == d.layers[0].surface?.readRegion(d.bounds))
        #expect(back.layers[0].mask?.surface.readRegion(d.bounds) == d.layers[0].mask?.surface.readRegion(d.bounds))
    }

    /// A frame painted on a reveal-all mask: its tiles cover little of the box.
    @Test func anEdgeOnlyMaskIsWrittenInBands() throws {
        var d = Document(name: "t", size: PixelSize(width: 600, height: 600), mode: .rgb, depth: .u8)
        var l = Layer.raster("Framed", format: .rgba8)
        var m = LayerMask.revealAll()
        for r in [rect(0, 0, 600, 8), rect(0, 592, 600, 600), rect(0, 8, 8, 592), rect(592, 8, 600, 592)] { m.surface.fill(r, with: [0.25]) }
        l.mask = m
        d.layers = [l]
        let (whole, banded) = (Self.file(d, rows: nil), Self.file(d, rows: 12))
        #expect(banded.bands > 1)
        #expect(banded.file.layers[0].channels == whole.file.layers[0].channels)
    }

    @Test func aCancelledSaveStopsBetweenBands() throws {
        for depth in [SampleType.u8, .f32] {
            let d = Self.document(.rgb, depth, 109, 38)
            let bands = Counter()
            var o = PSDKit.exportOptions(false)
            o.banding = PSDBanding(from: 0, bytes: 1, onBand: { bands.add() })
            o.interrupt = .cancelOnly { bands.count >= 2 }
            let r = PSDExport.file(d, options: o)
            #expect(bands.count == 2, "\(depth): stops at the band after the cancel, and doesn't encode again raw")
            #expect(!r.warnings.contains { $0.contains("could not") || $0.contains("too large") }, "\(r.warnings)")
        }
    }

    // MARK: Limits

    static func sparse(_ x: Int32, _ y: Int32, _ surface: Surface) -> Surface {
        var s = surface
        let one = [Float](repeating: 1, count: s.format.channels)
        s.fill(rect(0, 0, 1, 1), with: one)
        s.fill(rect(x - 1, y - 1, x, y), with: one)
        return s
    }

    @Test func theLimitsHoldAtTheirExtremes() {
        #expect(PSDExport.withinLayerLimits(rect(0, 0, 300_000, 1), sampleBytes: 4) && PSDExport.withinLayerLimits(rect(0, 0, 1, 300_000), sampleBytes: 4))
        #expect(!PSDExport.withinLayerLimits(rect(0, 0, 300_001, 1), sampleBytes: 1) && !PSDExport.withinLayerLimits(rect(0, 0, 1, 300_001), sampleBytes: 1))
        #expect(PSDExport.withinLayerLimits(rect(1_000_000, 0, 1_300_000, 1), sampleBytes: 1), "the span, not the coordinates")
        #expect(!PSDExport.withinLayerLimits(rect(.min, .min, .max, .max), sampleBytes: 4) && PSDExport.withinLayerLimits(.empty, sampleBytes: 4))
        #expect(PSDExport.withinLayerLimits(rect(0, 0, 90_000, 90_000), sampleBytes: 1) && !PSDExport.withinLayerLimits(rect(0, 0, 90_000, 90_000), sampleBytes: 2),
                "the reader decodes no more than 8 GiB of a channel")
    }

    /// A layer wider than the reader's 300,000 px is saved without its pixels and says so; one at the limit keeps them.
    @Test(.timeLimit(.minutes(1))) func aLayerPastTheSizeLimitIsSavedWithoutItsPixels() throws {
        for (width, kept) in [(Int32(300_000), true), (300_001, false)] {
            var d = Document(name: "wide", size: PixelSize(width: 64, height: 64), mode: .rgb, depth: .u8)
            d.layers = [Layer.raster("Wide", surface: Self.sparse(width, 1, Surface(format: d.pixelFormat)))]
            let out = try PSDKit.export(d, "x.psb")
            #expect(out.warnings.contains { $0.contains("\"Wide\"") && $0.contains("saved without its pixels") } != kept, "\(out.warnings)")
            let back = try PSDKit.importFile("x.psb", out.bytes)
            #expect(back.document.layers[0].surface?.contentBounds == (kept ? rect(0, 0, width, 1) : .empty))
        }
    }

    /// A mask too large to write is left out with a warning, without gathering it, and the vector mask's density and
    /// feather are still written.
    @Test(.timeLimit(.minutes(1))) func aMaskPastTheLimitsIsLeftOutAndSaid() throws {
        let formats = [PixelFormat.gray8, PixelFormat(mode: .grayscale, sample: .u8, alpha: true), .rgba8]
        for (x, y) in [(Int32(300_001), Int32(1)), (200_000, 200_000)] {
            for format in formats {
                var d = Document(name: "t", size: PixelSize(width: 64, height: 64), mode: .rgb, depth: .u8)
                var l = Layer.raster("Masked", format: .rgba8)
                l.withRaster { $0.fill(rect(0, 0, 8, 8), with: [1, 0, 0, 1]) }
                l.mask = LayerMask(surface: Self.sparse(x, y, Surface(format: format)))
                l.vectorMask = VectorMask(path: VectorPath([.polygon([(0, 0), (32, 0), (32, 32)])]), density: 0.5, feather: 3)
                d.layers = [l]
                let (file, warnings, _) = Self.file(d, rows: nil)
                #expect(warnings.contains { $0.contains("\"Masked\"") && $0.contains("saved without its layer mask") }, "\(warnings)")
                let rec = file.layers[0]
                #expect(rec.channel(PSDChannelID.userMask) == nil && rec.rect.width == 8)
                #expect(rec.layerMask?.parameters?.vectorDensity != nil && rec.layerMask?.parameters?.vectorFeather != nil)
            }
        }
    }

    /// A mask in another layout is reduced tile by tile, not over the box around its tiles.
    @Test(.timeLimit(.minutes(1))) func aSparseMaskInAnotherLayoutIsSaved() throws {
        var d = Document(name: "t", size: PixelSize(width: 64, height: 64), mode: .rgb, depth: .u8)
        var l = Layer.raster("Masked", format: .rgba8)
        l.mask = LayerMask(surface: Self.sparse(4_000, 4_000, Surface(format: PixelFormat(mode: .grayscale, sample: .u8, alpha: true))))
        d.layers = [l]
        let back = try PSDKit.importFile("x.psb", PSDKit.export(d, "x.psb").bytes).document
        let m = try #require(back.layers[0].mask)
        #expect(m.surface.contentBounds == rect(0, 0, 4_000, 4_000) && m.surface.pixel(x: 3_999, y: 3_999) == [1] && m.surface.pixel(x: 5, y: 5) == [0])
    }
}
