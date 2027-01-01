// Adjustment layers Photoshop can hold. Photoshop 27.11 opens an adjustment layer whose kind it
// doesn't offer in the document's mode and depth ("that content type is not supported for this
// color mode") as an empty pixel layer, and also a Color Lookup whose table comes without the colour
// profile Photoshop draws it from (written since AB-T-0830); a Color Lookup with no table chosen
// opens when written as Photoshop writes it. Measured by the Photoshop oracle (C′); new in the
// port. MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.

import Foundation
import PCDocument
import PCFoundation
import PCIOCore
import PCIOFormats
import PCIOMaps
import PCPSD
import Testing
@testable import PCIO

@Suite struct AdjustmentAvailabilityTests {
    init() { ExportSweep.install() }

    /// The kinds Photoshop refused to create in the ps-corpus builder (its notes for
    /// `adj-stack-cmyk-8`, `-lab-8`, `-gray-16`, `-rgb-32`), and every other kind offered.
    @Test func theTableIsPhotoshopsBuilderNotes() {
        let all: [FourCC] = ["levl", "curv", "brit", "hue2", "blnc", "blwh", "mixr", "expA", "grdm", "nvrt", "phfl", "post", "selc", "thrs", "vibA", "clrL"]
        let refused: [(ColorMode, SampleType, Set<FourCC>)] = [
            (.cmyk, .u8, ["blwh", "expA", "vibA"]),
            (.lab, .u8, ["blwh", "mixr", "expA", "selc", "vibA"]),
            (.grayscale, .u16, ["hue2", "blnc", "blwh", "mixr", "phfl", "selc", "vibA", "clrL"]),
            (.rgb, .f32, ["grdm", "nvrt", "post", "thrs", "vibA"]),
            (.rgb, .u16, []),
            (.rgb, .u8, []),
        ]
        for (mode, depth, missing) in refused {
            for k in all { #expect(AdjustMap.photoshopOffers(k, mode: mode, depth: depth) == !missing.contains(k), "\(mode) \(depth) \(k.string)") }
        }
        #expect(!AdjustMap.photoshopOffers("hue ", mode: .grayscale, depth: .u8), "the legacy Hue/Saturation key too")
        #expect(AdjustMap.photoshopOffers("zzzz", mode: .lab, depth: .f32), "unknown keys are not judged")
    }

    /// Every kind in every mode/depth the export writes: a warning names the layer exactly when
    /// Photoshop will open it as a pixel layer, and the block is still written and read back.
    @Test(arguments: BlendModeAcceptanceTests.kinds.indices) func unofferedKindsWarnAndStillRoundTrip(_ i: Int) throws {
        let (mode, depth) = BlendModeAcceptanceTests.kinds[i]
        for (adj, _) in AdjustBlendRoundtripTests.adjustments() {
            if case .unsupported = adj { continue }
            guard let key = AdjustMap.psdKey(adj) else { continue }
            var d = Document(name: "a", size: PixelSize(width: 6, height: 4), mode: mode, depth: depth)
            d.layers = [rasterLayer("Background", d.pixelFormat, d.bounds, 1, false), Layer(name: "adj", content: .adjustment(adj))]
            let offered = AdjustMap.photoshopOffers(key, mode: mode, depth: depth)
            // What Photoshop can't hold stays out of the acceptance set.
            let options = IOOptions(compositor: MapsKit.compositor)
            let r = offered ? try DocumentIO.export(d, as: "a.psd", options: options)
                : try ExportSweep.excluded { try DocumentIO.export(d, as: "a.psd", options: options) }
            let warned = r.warnings.contains { $0.contains("\"adj\"") && $0.contains("opens the layer as an empty pixel layer") }
            #expect(warned == !offered, "\(mode) \(depth) \(key.string): \(r.warnings)")
            let rec = try #require(try PSDFile(bytes: r.bytes).layers.last)
            #expect(rec.block(key) != nil, "\(mode) \(depth) \(key.string): written")
        }
    }

    /// The generated test document (the acceptance exports' source) holds only what Photoshop
    /// offers, in every mode and depth.
    @Test(arguments: BlendModeAcceptanceTests.kinds.indices) func generatedDocumentsHoldOnlyOfferedAdjustments(_ i: Int) throws {
        let (mode, depth) = BlendModeAcceptanceTests.kinds[i]
        let r = try DocumentIO.export(genDoc(mode, depth, .all), as: "g.psd", options: photocraftOptions())
        let f = try PSDFile(bytes: r.bytes)
        let written: SampleType = f.header.depth == 32 ? .f32 : f.header.depth == 16 ? .u16 : .u8
        for rec in f.layers {
            guard let b = rec.blocks.first(where: { AdjustMap.adjustmentKeys.contains($0.key) }) else { continue }
            #expect(AdjustMap.photoshopOffers(b.key, mode: mode, depth: written), "\(mode) \(depth): \(b.key.string)")
        }
        #expect(!r.warnings.contains { $0.contains("empty pixel layer") }, "\(r.warnings)")
    }

    /// A Color Lookup with no table chosen is written as Photoshop writes it and read back as
    /// itself; Photoshop's own block reads as that lookup and is kept byte for byte.
    @Test func colorLookupWithoutATableIsPhotoshopsBlock() throws {
        let none = Adjustment.colorLookup(.init(name: "", lut: nil, size: 0))
        #expect(AdjustMap.write(none).map(\.key) == ["clrL"])
        #expect(AdjustMap.write(none).first?.data == AdjustMap.photoshopEmptyLookup)
        #expect(AdjustMap.parse("clrL", AdjustMap.photoshopEmptyLookup, nil, .rgb) == none)
        #expect(AdjustMap.unreadableReason("clrL", AdjustMap.photoshopEmptyLookup) == nil)
        guard let url = Corpus.psFiles.first(where: { $0.lastPathComponent == "adj-colorLookup.psd" }) else { return }
        let ps = try #require(try PSDFile(contentsOf: url).layers.first { $0.block("clrL") != nil }?.block("clrL"))
        #expect([UInt8](ps.data) == AdjustMap.photoshopEmptyLookup, "Photoshop's own block")
        let imp = try DocumentIO.importFile(contentsOf: url, options: IOOptions(compositor: StoredPixelsCompositor()))
        #expect(imp.document.layers.contains { $0.content == .adjustment(none) })
        #expect(!imp.warnings.contains { $0.contains("Color Lookup") }, "\(imp.warnings)")
    }

    static func lookupDocument(_ adj: Adjustment, _ depth: SampleType = .u8, mode: ColorMode = .rgb) -> Document {
        var d = Document(name: "a", size: PixelSize(width: 6, height: 4), mode: mode, depth: depth)
        d.layers = [rasterLayer("Background", d.pixelFormat, d.bounds, 1, false), Layer(name: "lut", content: .adjustment(adj))]
        return d
    }

    /// A Color Lookup with a table is written with the colour profile Photoshop draws it from, zero-padded inside the
    /// block's length (Photoshop refuses a file whose block is short, photocraft #8839), and reads back as itself.
    @Test(arguments: [SampleType.u8, .u16]) func colorLookupWithATableHasItsProfile(_ depth: SampleType) throws {
        let options = IOOptions(compositor: StoredPixelsCompositor())
        for name in ["a", "ab", "abc", "abcd"] { // every length of block before padding
            let lut: [Float] = (0 ..< 8).flatMap { i in [Float(i & 1), Float((i >> 1) & 1), Float((i >> 2) & 1)] }
            let adj = Adjustment.colorLookup(.init(name: name, lut: lut, size: 2, tetrahedral: false, dither: false))
            let r = try DocumentIO.export(Self.lookupDocument(adj, depth), as: "a.psd", options: options)
            #expect(!r.warnings.contains { $0.contains("\"lut\"") }, "\(r.warnings)")
            let block = try #require(try PSDFile(bytes: r.bytes).layers.last?.block("clrL"))
            #expect(block.data.count % 4 == 0, "\(name): \(block.data.count) bytes")
            #expect(!AdjustMap.lookupLacksProfile([UInt8](block.data)))
            #expect(try DocumentIO.importFile(name: "a.psd", bytes: r.bytes, options: options).document.layers.last?.content == .adjustment(adj))
        }
    }

    /// Photoshop 28.1 refuses a CMYK or Lab file whose Color Lookup has an RGB profile, so none is written there, and one
    /// a Photoshop file brought is emptied when its document has been converted.
    @Test(arguments: [(ColorMode.cmyk, SampleType.u8), (.cmyk, .u16), (.lab, .u8), (.lab, .u16), (.grayscale, .u8), (.grayscale, .u16), (.grayscale, .f32)])
    func noRGBProfileOutsideRGB(_ mode: ColorMode, _ depth: SampleType) throws {
        let options = IOOptions(compositor: MapsKit.compositor)
        let lut: [Float] = (0 ..< 8).flatMap { i in [Float(i & 1), Float((i >> 1) & 1), Float((i >> 2) & 1)] }
        let adj = Adjustment.colorLookup(.init(name: "id.cube", lut: lut, size: 2, tetrahedral: false, dither: false))
        let withProfile = try #require(AdjustMap.write(adj).first?.data)
        for kept in [nil, withProfile] {
            var d = Self.lookupDocument(adj, depth, mode: mode)
            if let kept { d.layers[1].psdBlocks = [PSDLayerBlock(key: FourCC("clrL").psdKey, data: kept)] }
            let r = try DocumentIO.export(d, as: "a.psd", options: options)
            let block = try #require(try PSDFile(bytes: r.bytes).layers.last?.block("clrL"))
            #expect(AdjustMap.lookupLacksProfile([UInt8](block.data)) && block.data.count % 4 == 0, "\(mode) \(depth)")
            #expect(r.warnings.filter { $0.contains("\"lut\"") && $0.contains("empty pixel layer") }.count == 1, "\(r.warnings)")
            #expect(try DocumentIO.importFile(name: "a.psd", bytes: r.bytes, options: options).document.layers.last?.content == .adjustment(adj))
        }
    }

    /// A layered TIFF holds the same Color Lookup as a PSD: with the profile in RGB, without one in CMYK.
    @Test(arguments: [(ColorMode.rgb, SampleType.u8), (.rgb, .u16), (.cmyk, .u8)])
    func aLayeredTIFFHoldsTheSameLookup(_ mode: ColorMode, _ depth: SampleType) throws {
        var options = IOOptions(compositor: MapsKit.compositor)
        options.tiffLayers = true
        let lut: [Float] = (0 ..< 8).flatMap { i in [Float((i >> 2) & 1), Float(i & 1), Float((i >> 1) & 1)] }
        let d = Self.lookupDocument(.colorLookup(.init(name: "turn.cube", lut: lut, size: 2, tetrahedral: false, dither: false)), depth, mode: mode)
        let psd = try #require(try PSDFile(bytes: DocumentIO.export(d, as: "a.psd", options: options).bytes).layers.last?.block("clrL"))
        let tags = try #require(LayeredTIFF.photoshopTags(DocumentIO.export(d, as: "a.tif", options: options).bytes)?.layers)
        let tiff = try #require(try PSDTIFF.ImageSourceData.fromBytes(tags).data.layerInfo?.layers.last?.block("clrL"))
        #expect(tiff.data == psd.data && AdjustMap.lookupLacksProfile([UInt8](tiff.data)) == (mode != .rgb), "\(mode) \(depth)")
    }

    /// A file saved before the profile was written gets one on its next save, though the layer didn't change. A block
    /// that has a profile is kept byte for byte.
    @Test func aLookupSavedWithoutItsProfileIsRepaired() throws {
        let options = IOOptions(compositor: StoredPixelsCompositor())
        let lut: [Float] = (0 ..< 8).flatMap { i in [Float((i >> 2) & 1), Float(i & 1), Float((i >> 1) & 1)] }
        let adj = Adjustment.colorLookup(.init(name: "old.cube", lut: lut, size: 2, tetrahedral: false, dither: false))
        let now = try #require(AdjustMap.write(adj).first?.data)
        var desc = try #require(Blocks.parsePrefixVersioned(Array(now[2...])))
        let i = try #require(desc.items.firstIndex { $0.key == PSDDescriptor.ID("profile") })
        for (profile, kept) in [(Data(), false), (Data("another maker's profile".utf8), true)] {
            desc.items[i].value = .rawData(profile)
            let stored = [0, 1] + Blocks.versionedBytes(desc)
            var d = Self.lookupDocument(adj)
            d.layers[1].psdBlocks = [PSDLayerBlock(key: FourCC("clrL").psdKey, data: stored)]
            let r = try ExportSweep.excluded { try DocumentIO.export(d, as: "a.psd", options: options) }
            let block = try #require(try PSDFile(bytes: r.bytes).layers.last?.block("clrL"))
            let want = kept ? stored : now
            #expect([UInt8](block.data.prefix(want.count)) == want, "profile of \(profile.count) bytes")
        }
    }

    /// A .pcraft from before Photoshop's interpolation was the default says trilinear. Its layer, otherwise as the PSD
    /// brought it, still keeps Photoshop's own block; an edited one doesn't.
    @Test func anOlderInterpolationKeepsPhotoshopsBlock() throws {
        let options = IOOptions(compositor: StoredPixelsCompositor())
        let lut: [Float] = (0 ..< 27).flatMap { (i: Int) -> [Float] in [Float(i / 9), Float(i % 3), Float(i / 3 % 3)].map { $0 / 2 } }
        let now = Adjustment.ColorLookup(name: "turn.cube", lut: lut, size: 3)
        let written = try #require(AdjustMap.write(.colorLookup(now)).first?.data)
        var desc = try #require(Blocks.parsePrefixVersioned(Array(written[2...])))
        let i = try #require(desc.items.firstIndex { $0.key == PSDDescriptor.ID("profile") })
        desc.items[i].value = .rawData(Data("another maker's profile.".utf8))
        let stored = [0, 1] + Blocks.versionedBytes(desc)
        var old = now, edited = now
        old.tetrahedral = false
        edited.dither = true
        for (layer, kept) in [(now, true), (old, true), (edited, false)] {
            var d = Self.lookupDocument(.colorLookup(layer))
            d.layers[1].psdBlocks = [PSDLayerBlock(key: FourCC("clrL").psdKey, data: stored)]
            let r = try ExportSweep.excluded { try DocumentIO.export(d, as: "a.psd", options: options) }
            let block = try #require(try PSDFile(bytes: r.bytes).layers.last?.block("clrL"))
            #expect(([UInt8](block.data.prefix(stored.count)) == stored) == kept, "tetrahedral \(layer.tetrahedral), dither \(layer.dither)")
        }
    }

    /// The Photoshop oracle's C′ run (when its results are on disk): of every adjustment layer in
    /// the files Photoshop opened, the ones it turned into pixel layers are exactly the ones the
    /// table (plus a Color Lookup with a table) predicts, except fixtures damaged on purpose.
    /// The oracle's results: `PCIO_PS_ORACLE`, default `<fixtures>/ps-oracle`.
    static var oracleDirectory: URL? { Fixtures.directory("PCIO_PS_ORACLE", default: "ps-oracle") }

    @Test(.enabled(if: AdjustmentAvailabilityTests.oracleDirectory.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent("pcio-c2/pcio-c2.json").path) } ?? false,
                   "Photoshop oracle run C′ not present (set PHOTOCRAFT_FIXTURES or PCIO_PS_ORACLE)"))
    func photoshopOracleRunAgreesWithTheTable() throws {
        let root = try #require(Self.oracleDirectory).path
        let runs = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: "\(root)/pcio-c2/pcio-c2.json"))) as? [[String: Any]] ?? []
        var layers = 0, pixel = 0, predicted = 0
        var disagree: [String] = []
        for e in runs {
            guard (e["opened"] as? Bool) == true, let name = e["file"] as? String,
                  let f = try? PSDFile(contentsOf: URL(fileURLWithPath: "\(root)/pcio-snapshot-c2/\(name)")) else { continue }
            let converted = Set((e["mismatches"] as? [[String: Any]] ?? []).filter {
                ($0["field"] as? String) == "kind" && (($0["pcpsd"] as? String) ?? "").hasPrefix("adjustment") && ($0["photoshop"] as? String) == "pixel"
            }.compactMap { $0["record"] as? Int })
            let mode: ColorMode = switch f.header.colorMode { case .grayscale: .grayscale; case .cmyk: .cmyk; case .lab: .lab; default: .rgb }
            let depth: SampleType = f.header.depth == 32 ? .f32 : f.header.depth == 16 ? .u16 : .u8
            for (i, r) in f.layers.enumerated() {
                guard let b = r.blocks.first(where: { AdjustMap.adjustmentKeys.contains($0.key) || $0.key == "hue " }) else { continue }
                layers += 1
                let table = b.key == "clrL" && [UInt8](b.data) != AdjustMap.photoshopEmptyLookup
                let expect = !AdjustMap.photoshopOffers(b.key, mode: mode, depth: depth) || table
                if converted.contains(i) { pixel += 1 }
                if expect { predicted += 1 }
                if expect != converted.contains(i) { disagree.append("\(name) #\(i) \(b.key.string)") }
            }
        }
        print("MEASURE oracle C′ adjustment layers: \(layers) in opened files; Photoshop made \(pixel) pixel layers; the table predicts \(predicted); disagreements \(disagree)")
        // The one exception: a truncated Levels block kept verbatim on purpose.
        #expect(disagree.allSatisfy { $0.hasPrefix("synthetic-unreadableAdjustmentsWarnOnOpen") }, "\(disagree)")
        #expect(layers > 1000 && pixel > 200)
    }
}
