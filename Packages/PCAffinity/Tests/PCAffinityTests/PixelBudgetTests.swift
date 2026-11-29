// Aggregate materialized-pixel admission. The entry limits bound what the archive extracts; these
// cover what the decoded layers and their working planes cost, which is declared by each bitmap's
// `BmpW`/`BmpH` and needs no tile data at all.
// Ported from photocraft (crates/affinity/src/container.rs `mod pixels`, #5266, after this port's
// base), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.

import Foundation
import Testing
@testable import PCAffinity
import PCAffinitySynth

@Suite struct PixelBudgetTests {
    typealias F = Synth.F

    /// A `Rstr` pixel layer whose bitmap declares `w`×`h` pixels and holds no tiles.
    static func layer(_ id: UInt32, _ w: Int32, _ h: Int32) -> F {
        .def(id, ["Rstr"], [
            ("Desc", .str("Layer \(id)")),
            ("Bitm", .def(id + 1, ["DyBm"], [("BmpW", .i32(w)), ("BmpH", .i32(h)), ("Frmt", .enumeration(0, 0))])),
        ])
    }

    /// A document whose one page holds a pixel layer per `sizes` entry.
    static func document(_ sizes: [(Int32, Int32)]) -> [UInt8] {
        let children = sizes.enumerated().map { layer(UInt32(10 + 2 * $0.offset), $0.element.0, $0.element.1) }
        let data = Synth.stream([("DocR", .def(1, ["DocN"], [("Chld", .shared([
            .def(2, ["Sprd"], [("SprB", .f64s([0, 0, 256, 256])), ("Chld", .shared(children))]),
        ]))]))])
        return Synth.container([("doc.dat", data, .zlib)])
    }

    static func importedLayers(_ d: Affinity.Document) -> Int {
        d.spreads[0].nodes.filter { if case .image = $0.kind { true } else { false } }.count
    }

    /// A 64×64 layer costs 16 KiB of RGBA and 16 KiB of planes, so 40 KiB admits one and not two.
    static let oneLayer = 40 << 10

    /// photocraft `a_pixel_layer_within_the_budget_imports`.
    @Test func aPixelLayerWithinTheBudgetImports() throws {
        let d = try Affinity.read(Self.document([(64, 64)]), limits: Affinity.Limits(maxPixelBytes: Self.oneLayer))
        #expect(Self.importedLayers(d) == 1, "\(d.warnings)")
    }

    /// photocraft `layers_past_the_pixel_budget_are_rejected_before_they_are_allocated`.
    @Test func layersPastThePixelBudgetAreRejectedBeforeTheyAreAllocated() throws {
        // The document is a few hundred bytes: the sizes are in the headers, not the entries.
        let bytes = Self.document([(64, 64), (64, 64)])
        #expect(bytes.count < 4096, "the fixture is \(bytes.count) bytes")
        #expect(throws: AffinityError.self) { try Affinity.read(bytes, limits: Affinity.Limits(maxPixelBytes: Self.oneLayer)) }
        // Two layers fit once the budget covers their pixels together.
        let room = try Affinity.read(bytes, limits: Affinity.Limits(maxPixelBytes: Self.oneLayer + (32 << 10)))
        #expect(Self.importedLayers(room) == 2)
    }

    /// photocraft `a_declared_size_larger_than_the_budget_is_rejected_on_its_own`: 2048×2048 is
    /// 16 MiB of RGBA and 16 MiB of planes, past a 1 MiB budget.
    @Test func aDeclaredSizeLargerThanTheBudgetIsRejectedOnItsOwn() {
        #expect(throws: AffinityError.self) { try Affinity.read(Self.document([(2048, 2048)]), limits: Affinity.Limits(maxPixelBytes: 1 << 20)) }
    }

    /// photocraft `curve_records_are_charged_across_the_document` (#8938).
    @Test func curveRecordsAreChargedAcrossTheDocument() throws {
        var archive = try Affinity.Archive(Self.document([]), limits: .default)
        let r = Affinity.Reader(try Affinity.Stream.parse(try archive.read("doc.dat")), archive)
        #expect(r.chargeOutlineRecords(Affinity.Reader.maxOutlineRecords))
        #expect(!r.chargeOutlineRecords(1))
    }

    /// A shared layer's name is copied for every occurrence: its bytes are charged across the document.
    @Test func layerNamesAreChargedAcrossTheDocument() throws {
        var archive = try Affinity.Archive(Self.document([]), limits: .default)
        let r = Affinity.Reader(try Affinity.Stream.parse(try archive.read("doc.dat")), archive)
        let name = String(repeating: "n", count: 1 << 20)
        for _ in 0 ..< 64 { try r.chargeName(name) }
        #expect(throws: AffinityError.self) { try r.chargeName("x") }
    }

    static func reader() throws -> Affinity.Reader {
        var archive = try Affinity.Archive(document([]), limits: .default)
        return Affinity.Reader(try Affinity.Stream.parse(try archive.read("doc.dat")), archive)
    }

    /// The document-wide charges of photocraft #9257: raw array slots, page rectangles, font names.
    @Test func slotsPagesAndFontNamesAreChargedAcrossTheDocument() throws {
        let r = try Self.reader()
        try r.chargeSlots(Affinity.Reader.maxChildSlots)
        #expect(throws: AffinityError.self) { try r.chargeSlots(1) }
        try r.chargePages(Affinity.Reader.maxPages)
        #expect(throws: AffinityError.self) { try r.chargePages(1) }
        #expect(r.chargeFontName(Affinity.Reader.maxFontNameBytes))
        #expect(!r.chargeFontName(1))
    }

    /// A page listed in a spread is charged; a document within the limits still reads its pages.
    @Test func aSpreadsPagesAreReadWithinTheBudget() throws {
        let page: F = .def(30, ["PagR"], [("rctp", .f64s([0, 0, 100, 100]))])
        let data = Synth.stream([("DocR", .def(1, ["DocN"], [("Chld", .shared([
            .def(2, ["Sprd"], [("SprB", .f64s([0, 0, 200, 100])), ("SpMd", .def(3, ["SpMD"], [("PagR", .shared([page]))])), ("Chld", .shared([]))]),
        ]))]))])
        let d = try Affinity.read(Synth.container([("doc.dat", data, .zlib)]))
        #expect(d.spreads.first?.pages.count == 1, "\(d.spreads.first?.pages ?? [])")
    }
}
