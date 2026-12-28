// Port of photocraft-engine (crates/engine-core/src/cmd/lens_batch_overlap_tests.rs and the source checks of file_cmds/image_processor_tiff_tests.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// A batch refuses a list where one file's output is another listed file, before writing anything:
// the list can hold `/photos/a.png` and `/photos/results/a.psd`, and with the destination
// `/photos/results` and format PSD the first result would replace the second source before it is
// read. Batch, Lens Correction and Image Processor share the check.

import Foundation
@testable import PCEngine
import PCDocument
import PCFoundation
import Testing

@Suite struct BatchOverlapTests {
    typealias F = SmartFixture

    struct Fixture {
        var dir: URL
        var a: String
        var psd: String
        var results: String
    }

    /// `<dir>/a.png` and `<dir>/results/a.psd` (different images), and the destination `<dir>/results`.
    func fixture() throws -> Fixture {
        let dir = try F.dir("overlap")
        let results = dir.appendingPathComponent("results")
        try FileManager.default.createDirectory(at: results, withIntermediateDirectories: true)
        let f = Fixture(dir: dir, a: dir.appendingPathComponent("a.png").path, psd: results.appendingPathComponent("a.psd").path, results: results.path)
        try save(40, 30, "#808080", f.a)
        try save(24, 16, "#204060", f.psd)
        return f
    }

    func save(_ w: Int, _ h: Int, _ color: String, _ path: String) throws {
        let s = Session()
        try s.execute("file.new", ["width": .int(w), "height": .int(h), "background": .string(color)])
        try s.saveDocument(to: path, forceCopy: true)
    }

    func listing(_ dir: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted() }
    func bytes(_ path: String) throws -> Data { try Data(contentsOf: URL(fileURLWithPath: path)) }

    /// The three batch commands, each with what it needs besides the files.
    let commands: [(String, [String: JSONValue])] = [
        ("file.automate.lensCorrection", [:]), ("file.automate.batch", ["steps": .array([])]), ("file.scripts.imageProcessor", [:]),
    ]

    func run(_ cmd: (String, [String: JSONValue]), _ input: [String], _ output: String, _ format: String) throws -> JSONValue {
        try Session().execute(cmd.0, .object(cmd.1.merging(["input": .strings(input), "output": .string(output), "format": .string(format)]) { $1 }))
    }

    @Test func anOutputThatWouldReplaceAnotherSourceIsRefusedBeforeWriting() throws {
        for cmd in commands {
            for laterSource in [true, false] {
                let f = try fixture()
                defer { try? FileManager.default.removeItem(at: f.dir) }
                let before = try bytes(f.psd)
                do {
                    let r = try run(cmd, laterSource ? [f.a, f.psd] : [f.psd, f.a], f.results, "psd")
                    Issue.record("\(cmd.0): not refused: \(r.serialized())")
                } catch {
                    let e = "\(error)"
                    #expect(e.contains(f.a) && e.contains(f.psd), "\(cmd.0): names both files: \(e)")
                }
                #expect(try bytes(f.psd) == before, "\(cmd.0): the other source is untouched")
                #expect(listing(f.results) == ["a.psd"], "\(cmd.0): nothing was written")
            }
        }
    }

    /// The check is only about other listed files: outputs apart from the sources run, and a file
    /// whose output is its own path (corrected in place, read before it is written) is not refused.
    @Test func outputsApartFromTheSourcesAndInPlaceOutputsStillRun() throws {
        for cmd in commands {
            let f = try fixture()
            defer { try? FileManager.default.removeItem(at: f.dir) }
            let out = f.dir.appendingPathComponent("out").path
            let r = try run(cmd, [f.a], out, "tif")
            #expect(r["errors"] == .array([]), "\(cmd.0): \(r.serialized())")
            #expect(listing(out) == ["a.tif"])
        }
        for cmd in commands.dropLast() {
            let f = try fixture()
            defer { try? FileManager.default.removeItem(at: f.dir) }
            let r = try run(cmd, [f.psd], f.results, "psd")
            #expect(r["errors"] == .array([]), "\(cmd.0): \(r.serialized())")
            #expect(r["files"] == .strings([f.psd]))
        }
    }

    /// The output can be another source under a different name (photocraft #24487):
    /// `results/b.psd` is a link to the listed `results/a.psd`, and the output of `b.png` would
    /// write through it or replace it.
    @Test func anOutputThatIsALinkToAnotherSourceIsRefusedBeforeWriting() throws {
        for cmd in commands {
            let f = try fixture()
            defer { try? FileManager.default.removeItem(at: f.dir) }
            let b = f.dir.appendingPathComponent("b.png").path
            try FileManager.default.copyItem(atPath: f.a, toPath: b)
            let link = "\(f.results)/b.psd"
            try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: f.psd)
            let before = try bytes(f.psd)
            #expect(throws: EngineError.self, "\(cmd.0)") { try run(cmd, [b, f.psd], f.results, "psd") }
            #expect(try bytes(f.psd) == before, "\(cmd.0): the linked source is untouched")
            #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link)) == f.psd, "\(cmd.0): the link is left as it was")
            #expect(listing(f.results) == ["a.psd", "b.psd"], "\(cmd.0): nothing was written")
        }
    }

    /// Another spelling of a source's name is the same file on a file system that ignores case
    /// (the Mac's default), and is refused on any.
    @Test func anOutputThatDiffersFromAnotherSourceOnlyInCaseIsRefused() throws {
        for cmd in commands {
            let f = try fixture()
            defer { try? FileManager.default.removeItem(at: f.dir) }
            let upper = f.dir.appendingPathComponent("A.png").path
            let source = FileManager.default.fileExists(atPath: upper) ? f.dir.appendingPathComponent("sub/A.png").path : upper
            try FileManager.default.createDirectory(atPath: (source as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try save(10, 10, "#ffffff", source)
            let before = try bytes(f.psd)
            #expect(throws: EngineError.self, "\(cmd.0)") { try run(cmd, [source, f.psd], f.results, "psd") }
            #expect(try bytes(f.psd) == before, "\(cmd.0)")
        }
    }

    /// Two hard links of one file are not one source to protect: the save puts a new file in place
    /// of the output name and the other name keeps its content.
    @Test func hardLinkedSourcesCorrectedInPlaceAreNotRefused() throws {
        for cmd in commands.dropLast() {
            let f = try fixture()
            defer { try? FileManager.default.removeItem(at: f.dir) }
            let b = f.dir.appendingPathComponent("b.png").path
            try FileManager.default.linkItem(atPath: f.a, toPath: b)
            let r = try run(cmd, [f.a, b], f.dir.path, "same")
            #expect(r["errors"] == .array([]), "\(cmd.0): \(r.serialized())")
        }
    }

    /// Image Processor makes resized copies, so a result never replaces the file it was made from
    /// (photocraft #15238): that file is reported, and the others are still processed.
    @Test func imageProcessorNeverWritesAResultOverItsOwnSource() throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.dir) }
        let tif = f.dir.appendingPathComponent("t.tif").path
        try save(40, 30, "#336699", tif)
        let before = try bytes(tif)
        let r = try Session().execute("file.scripts.imageProcessor", ["input": .strings([tif, f.a]), "output": .string(f.dir.path), "format": "tif", "width": 20])
        let errors = try #require(r["errors"]?.arrayValue)
        #expect(errors.count == 1 && errors[0]["file"] == .string(tif), "\(r.serialized())")
        #expect(errors.first?["error"]?.stringValue?.contains("would replace a source file") == true, "\(r.serialized())")
        #expect(try bytes(tif) == before, "the source is untouched")
        #expect(r["files"] == .strings([f.dir.appendingPathComponent("a.tif").path]))
    }
}
