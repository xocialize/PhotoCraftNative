// `.pcraft` containers (AB-T-0240) and versions (AB-D-0304): ZIP64 single files, photocraft's format version in every
// form, the legacy native numbers 2 and 3, the `x-xocialize.requires` member, the package form's type declarations and
// incremental saves.

import Foundation
@testable import PCFormat
import PCDocument
import PCFoundation
import PCIOCore
import Testing

@Suite struct Format2Tests {
    static func manifestText(_ bytes: [UInt8]) throws -> String {
        String(decoding: try ZipReader(bytes).read(named: "manifest.json", max: .max), as: UTF8.self)
    }

    /// A bundle that fits classic ZIP is photocraft's format 1, byte for byte the layout it reads.
    @Test func classicSingleFilesStayFormat1() throws {
        let bytes = try save(richDoc(.rgb, .u8))
        #expect(try !ZipReader(bytes).isZip64)
        #expect(try Self.manifestText(bytes).contains("\"format_version\": 1,"))
    }

    /// A single file that needs ZIP64 still says photocraft's format 1 (the container says what it is) and reopens
    /// equal (forced here; the real thing is `Zip64BigTests`).
    @Test func zip64SingleFilesStayFormat1AndRoundTrip() throws {
        let doc = richDoc(.cmyk, .u16)
        let w = PcraftWriter()
        w.forceZip64 = true
        let (bytes, stats) = try w.saveZip(doc)
        #expect(stats.tilesWritten == stats.tilesTotal)
        let zip = try ZipReader(bytes)
        #expect(zip.isZip64)
        #expect(zip.entries.first?.name == "manifest.json")
        #expect(try Self.manifestText(bytes).contains("\"format_version\": 1,"))
        // The manifest is the one a classic archive of the document holds.
        #expect(try Self.manifestText(bytes) == Self.manifestText(try save(doc)))
        #expect(PcraftFormat.isPcraft(bytes))
        #expect(try load(bytes) == doc)
        #expect(try PcraftFormat.readManifest(bytes).formatVersion == 1)
        // An incremental resave reuses every object (and its CRC).
        let (again, s2) = try w.saveZip(doc)
        #expect(s2.tilesWritten == 0 && s2.tilesReused == s2.tilesTotal)
        #expect(again == bytes)
    }

    /// The number space is photocraft's: this build reads what photocraft reads (1). The 2 and 3 PhotoCraftNative wrote
    /// up to 0.16.0 open only with its generator; the same number from photocraft is its own newer format.
    @Test func format1OpensAndANewerPhotocraftFormatIsRefused() throws {
        #expect(PcraftFormat.formatVersion == 1)
        let doc = richDoc(.rgb, .f32)
        let v1 = try save(doc)
        #expect(try Self.manifestText(v1).contains("\"format_version\": 1,"))
        #expect(try load(v1) == doc)
        let m = try PcraftFormat.readManifest(v1)
        #expect(m.formatVersion == 1 && m.requires.isEmpty)
        // Written by this port, 2 and 3 are the legacy native numbers: the same document.
        for legacy in [2, 3] {
            let old = try withManifest(v1) { $0["format_version"] = legacy }
            #expect(try load(old) == doc)
            #expect(try PcraftFormat.readManifest(old).document == m.document)
        }
        // Written by photocraft, they are formats this build has no migration for.
        for version in [2, 3] {
            let theirs = try withManifest(v1) { $0["format_version"] = version; $0["generator"] = "photocraft-format 0.30.0" }
            #expect { try load(theirs) } throws: { e in
                if case FormatError.tooNew(found: UInt32(version), supported: 1) = e { return true }
                return false
            }
        }
        let v4 = try withManifest(v1) { $0["format_version"] = 4 }
        #expect { try load(v4) } throws: { e in
            if case FormatError.tooNew(found: 4, supported: 1) = e { return true }
            return false
        }
    }

    /// The files 0.16.0 wrote, as they were on disk, still open.
    @Test func filesWrittenAsFormat2And3StillOpen() throws {
        #expect(try Self.manifestText(LegacyNativeFormat.format3).contains("\"format_version\": 3,"))
        let three = try load(LegacyNativeFormat.format3)
        #expect(three.layers.map(\.name) == ["Background", "Paint", "Blur"])
        guard case .adjustment(.filter(.gaussianBlur(let blur))) = three.layers[2].content else {
            Issue.record("the filter adjustment layer")
            return
        }
        #expect(blur.radius == 7.25)
        let m3 = try PcraftFormat.readManifest(LegacyNativeFormat.format3)
        #expect(m3.formatVersion == 1 && m3.requires == [Manifest.filterAdjustmentFeature])

        #expect(try Self.manifestText(LegacyNativeFormat.format2Zip64).contains("\"format_version\": 2,"))
        #expect(try ZipReader(LegacyNativeFormat.format2Zip64).isZip64)
        let two = try load(LegacyNativeFormat.format2Zip64)
        #expect(two.layers.map(\.name) == ["Background", "Paint"])
        #expect(try PcraftFormat.readManifest(LegacyNativeFormat.format2Zip64).requires.isEmpty)
        // Saved again they are format 1, and the same documents.
        #expect(try Self.manifestText(try save(three)).contains("\"format_version\": 1,"))
        #expect(try load(try save(three)) == three && (try load(try save(two))) == two)
    }

    /// `x-xocialize.requires` names what a reader must understand beyond photocraft's format. A name this build does
    /// not know refuses the file; the member's absence decides nothing.
    @Test func anUnknownRequirementIsRefusedAndAMissingMemberIsNot() throws {
        let doc = FilterAdjustmentFormatTests.doc()
        let bytes = try withManifest(try save(doc)) { $0["x-xocialize.requires"] = ["filter_adjustment"] }
        #expect(try PcraftFormat.readManifest(bytes).requires == ["filter_adjustment"])
        #expect(try load(bytes) == doc)
        let future = try withManifest(bytes) { $0["x-xocialize.requires"] = ["filter_adjustment", "something_later"] }
        #expect { try load(future) } throws: { e in
            if case FormatError.unsupported(let m) = e { return m.contains("something_later") }
            return false
        }
        // A writer that does not know the member drops it (photocraft would): the document still opens.
        let dropped = try withManifest(bytes) { $0["x-xocialize.requires"] = nil }
        #expect(try load(dropped) == doc)
        for junk: Any in [7, "filter_adjustment", [1], ["a": 1]] {
            let bad = try withManifest(bytes) { $0["x-xocialize.requires"] = junk }
            #expect(throws: FormatError.self, "\(junk)") { _ = try load(bad) }
        }
    }

    /// There are no migration steps, as in photocraft: reading changes nothing in a manifest.
    @Test func readingAManifestChangesNothingInIt() throws {
        let text = #"{"format_version":1,"generator":"photocraft-format 0.1.0","document":{"id":18446744073709551615,"x":0.30000001192092896}}"#
        var v = try JSONTree.parse(Array(text.utf8))
        let before = v
        #expect(try Migrate.migrate(&v) == 1)
        #expect(v == before)
        #expect(Migrate.steps.isEmpty)
    }

    @Test func packageAndSingleFileFormsSaveAndReopen() throws {
        let doc = richDoc(.rgb, .u16)
        let dir = tempDir("forms")
        defer { remove(dir) }
        let package = dir.appendingPathComponent("a.pcraft"), single = dir.appendingPathComponent("b.pcraft")
        #expect(PcraftFormat.container(at: package) == nil)
        try PcraftWriter().save(doc, to: package, as: .package)
        try PcraftWriter().save(doc, to: single, as: .singleFile)
        #expect(PcraftFormat.container(at: package) == .package)
        #expect(PcraftFormat.container(at: single) == .singleFile)
        #expect(try PcraftFormat.load(contentsOf: package) == doc)
        #expect(try PcraftFormat.load(contentsOf: single) == doc)
        // A package is photocraft's format 1 too.
        let manifest = try String(contentsOf: package.appendingPathComponent("manifest.json"), encoding: .utf8)
        #expect(manifest.contains("\"format_version\": 1,"))
    }

    /// A package save writes only the tiles that changed: every other object file keeps its inode
    /// and modification time, also for a fresh writer (the document reopened later).
    @Test func packageSavesWriteOnlyNewTiles() throws {
        var doc = richDoc(.rgb, .u8)
        let dir = tempDir("incremental").appendingPathComponent("doc.pcraft")
        defer { remove(dir.deletingLastPathComponent()) }
        let first = try PcraftWriter().save(doc, to: dir, as: .package)
        let tiles = dir.appendingPathComponent("tiles")
        func snapshot() throws -> [String: [String]] {
            var out: [String: [String]] = [:]
            for name in try FS.list(tiles.path) {
                let a = try FileManager.default.attributesOfItem(atPath: tiles.appendingPathComponent(name).path)
                out[name] = ["\(a[.systemFileNumber] ?? "")", "\((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"]
            }
            return out
        }
        let before = try snapshot()
        #expect(before.count == first.tilesTotal)
        let id = doc.layers[1].id
        doc.withRaster(of: id) { $0.setPixel(x: 3, y: 3, [0.5, 0.25, 0.75, 1]) }
        let stats = try PcraftWriter().save(doc, to: dir, as: .package)
        #expect(stats.tilesWritten == 1)
        #expect(stats.tilesReused == stats.tilesTotal - 1)
        #expect(stats.objectsRemoved == 1, "the edited tile's old version is collected")
        let after = try snapshot()
        let added = Set(after.keys).subtracting(before.keys), removed = Set(before.keys).subtracting(after.keys)
        #expect(added.count == 1 && removed.count == 1)
        for (name, sig) in after where !added.contains(name) { #expect(before[name] == sig, "\(name) was rewritten") }
        #expect(try PcraftFormat.load(contentsOf: dir) == doc)
    }
}

@Suite struct PcraftTypeTests {
    /// The Info.plist a correctly declared app carries.
    static var goodInfo: [String: Any] {
        [
            "UTExportedTypeDeclarations": [PcraftFormat.exportedTypeDeclaration],
            "UTImportedTypeDeclarations": [PcraftFormat.importedTypeDeclaration],
            "CFBundleDocumentTypes": PcraftFormat.documentTypeDeclarations,
        ]
    }

    @Test func thePackageTypeIsADocumentPackage() throws {
        #expect(PcraftFormat.Container.package.typeIdentifier == "com.xocialize.pcraft.package")
        #expect(PcraftFormat.packageType.identifier == PcraftFormat.packageTypeIdentifier)
        #expect(PcraftFormat.packageConformsTo.map(\.identifier) == ["com.apple.package", "public.composite-content"])
        #expect(PcraftFormat.exportedTypeDeclaration["UTTypeConformsTo"] as? [String] == ["com.apple.package", "public.composite-content"])
        // The single file is photocraft's type, declared as photocraft declares it.
        #expect(PcraftFormat.Container.singleFile.typeIdentifier == "ai.storyteller.photocraft.document")
        #expect(PcraftFormat.importedTypeDeclaration["UTTypeConformsTo"] as? [String] == ["public.data", "public.image"])
        // Both claim the extension, and the declarations are valid property lists.
        for d in [PcraftFormat.exportedTypeDeclaration, PcraftFormat.importedTypeDeclaration] {
            #expect((d["UTTypeTagSpecification"] as? [String: Any])?["public.filename-extension"] as? [String] == ["pcraft"])
        }
        let data = try PropertyListSerialization.data(fromPropertyList: Self.goodInfo, format: .xml, options: 0)
        let back = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        #expect(PcraftFormat.declarationProblems(in: back ?? [:]).isEmpty)
    }

    @Test func declarationProblemsNameWhatIsWrong() {
        #expect(PcraftFormat.declarationProblems(in: [:]).count == 4)
        var flat = PcraftFormat.exportedTypeDeclaration
        flat["UTTypeConformsTo"] = ["public.data"]
        var info = Self.goodInfo
        info["UTExportedTypeDeclarations"] = [flat, PcraftFormat.importedTypeDeclaration]
        #expect(PcraftFormat.declarationProblems(in: info) == [
            "com.xocialize.pcraft.package does not conform to com.apple.package",
            "com.xocialize.pcraft.package does not conform to public.composite-content",
            "ai.storyteller.photocraft.document is photocraft's: import it, don't export it",
        ])
    }
}
