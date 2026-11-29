// PSD export and the files a linked smart object names. The path comes from the document, so what
// it points at is checked before it is read or embedded.
// Ported from the tests photocraft added after this port's base (crates/io/src/psd_export.rs
// `a_linked_fifo_is_not_read`, crates/engine/src/doc_path/tests.rs), MIT OR Apache-2.0, © ArtCraft
// Team and the PhotoCraft contributors.

import Foundation
import PCDocument
import PCFormat
import PCFoundation
import Testing
@testable import PCIO

@Suite struct LinkedSourceSafetyTests {
    typealias Kit = FlatKit

    static func tempDir(_ tag: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pcio-linked-\(tag)-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func docLinking(_ path: String) -> Document {
        var d = genDoc(.rgb, .u8, .pixels)
        let so = SmartObject(source: .linked(path: path), transform: .identity, cache: pattern(d.pixelFormat, rect(1, 1, 6, 4), 42, true))
        d.layers.append(Layer(name: "Linked", content: .smart(so)))
        return d
    }

    /// photocraft `712d463f8` `a_linked_fifo_is_not_read`: opening a FIFO for reading blocks until
    /// a writer appears, so the export would never return. It finishes and writes the layer as
    /// pixels, saying why.
    @Test(.timeLimit(.minutes(1))) func aLinkedFifoIsNotRead() throws {
        let dir = try Self.tempDir("fifo")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fifo = dir.appendingPathComponent("link.png").path
        #expect(mkfifo(fifo, 0o600) == 0, "mkfifo failed")
        let out = try Kit.export(Self.docLinking(fifo), "x.psd")
        #expect(out.warnings.contains { $0.contains("smart object written as pixels") && $0.contains("not a regular file") }, "\(out.warnings)")
    }

    /// A device that never ends is refused the same way.
    @Test(.timeLimit(.minutes(1))) func aLinkedDeviceIsNotRead() throws {
        let out = try Kit.export(Self.docLinking("/dev/zero"), "x.psd")
        #expect(out.warnings.contains { $0.contains("smart object written as pixels") && $0.contains("not a regular file") }, "\(out.warnings)")
    }

    /// photocraft `5ca6fc776`: a linked file no importer can decode (a text or settings file the
    /// link happened to point at) is not embedded in the export.
    @Test func aLinkedFileThatIsNotAnImageIsNotEmbedded() throws {
        let dir = try Self.tempDir("text")
        defer { try? FileManager.default.removeItem(at: dir) }
        let secret = "not-an-image-0123456789-do-not-embed"
        let file = dir.appendingPathComponent("notes.txt")
        try Data(secret.utf8).write(to: file)
        let out = try Kit.export(Self.docLinking(file.path), "x.psd")
        #expect(out.warnings.contains { $0.contains("smart object written as pixels") && $0.contains("is not an image") }, "\(out.warnings)")
        #expect(out.bytes.firstRange(of: Array(secret.utf8)) == nil, "the file's bytes are in the export")
    }

    /// photocraft `b4d6d3f63`: with `readLinkedFiles` off (automation, where a stored path is
    /// document data and not a granted file) the linked file is not opened, and the layer is
    /// written as pixels. On, as by default, it is embedded as before.
    @Test(.timeLimit(.minutes(1))) func aLinkedFileIsNotReadWhenTheExportMayNot() throws {
        let dir = try Self.tempDir("notread")
        defer { try? FileManager.default.removeItem(at: dir) }
        let png = try Kit.export(genDoc(.rgb, .u8, .pixels), "x.png").bytes
        let file = dir.appendingPathComponent("linked.png")
        try Data(png).write(to: file)
        let doc = Self.docLinking(file.path)
        let trusted = try Kit.export(doc, "x.psd")
        #expect(trusted.bytes.firstRange(of: png) != nil, "a trusted export embeds the linked file")
        var o = Kit.options()
        o.readLinkedFiles = false
        let out = try Kit.export(doc, "x.psd", options: o)
        #expect(out.warnings.contains { $0.contains("smart object written as pixels") && $0.contains("is not read for this export") }, "\(out.warnings)")
        #expect(out.bytes.firstRange(of: png) == nil, "the file's bytes are in the export")
        // Layered TIFF takes the same option (a nested PSB's export copies its parent's options).
        var layered = Kit.options()
        layered.tiffLayers = true
        #expect(try Kit.export(doc, "x.tif", options: layered).bytes.firstRange(of: png) != nil, "a trusted layered TIFF embeds the linked file")
        o.tiffLayers = true
        #expect(try Kit.export(doc, "x.tif", options: o).bytes.firstRange(of: png) == nil)
        // A path that would block if opened is never opened.
        let fifo = dir.appendingPathComponent("link.png").path
        #expect(mkfifo(fifo, 0o600) == 0)
        _ = try Kit.export(Self.docLinking(fifo), "x.psd", options: o)
    }

    /// The reader itself: regular files only, a directory keeps its own error.
    @Test func readFileRefusesWhatIsNotARegularFile() throws {
        #expect(throws: IOError.self) { try FileRead.readFile(URL(fileURLWithPath: "/dev/null")) }
        #expect(throws: IOError.self) { try FileRead.readFile(FileManager.default.temporaryDirectory) }
        let dir = try Self.tempDir("plain")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.bin")
        try Data([1, 2, 3]).write(to: file)
        #expect(try FileRead.readFile(file) == [1, 2, 3])
    }

    /// photocraft #8955: a PSD layer record is one dense rectangle, so a layer of two pixels far
    /// apart is not gathered as the box around them. Past the cap it is saved empty, said so.
    @Test(.timeLimit(.minutes(2))) func aLayerSpanningAHugeSparseBoxIsSavedWithoutItsPixels() throws {
        var d = Document(name: "sparse", size: PixelSize(width: 64, height: 64), mode: .rgb, depth: .u8)
        var s = Surface(format: d.pixelFormat)
        s.fill(PixelRect(x0: 0, y0: 0, x1: 2, y1: 2), with: [1, 0, 0, 1])
        s.fill(PixelRect(x0: 200_000, y0: 200_000, x1: 200_002, y1: 200_002), with: [1, 0, 0, 1])
        d.layers = [Layer.raster("far", surface: s)]
        let out = try Kit.export(d, "x.psb")
        #expect(out.warnings.contains { $0.contains("too large to write") && $0.contains("far") }, "\(out.warnings)")
        #expect(out.bytes.count < 4 << 20, "the file holds no 160 GB layer: \(out.bytes.count) bytes")
    }
}
