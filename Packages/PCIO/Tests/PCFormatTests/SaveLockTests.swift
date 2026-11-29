// A directory save holds photocraft's `save.lock` for its whole span (AB-T-0694), so two saves of one bundle, by this
// port or by photocraft, take turns.
// After photocraft's directory writer (craft-pcraft-bundle `DirectoryWriter::save`; photocraft-format
// store/durability tests), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.

import Foundation
@testable import PCFormat
import PCDocument
import PCFoundation
import Testing

@Suite struct SaveLockTests {
    /// Another writer's hold on `dir`'s lock, as any process takes it: an exclusive `flock` on `save.lock`.
    final class Hold: @unchecked Sendable {
        let fd: Int32
        init(_ dir: URL) throws {
            fd = open(dir.appendingPathComponent("save.lock").path, O_RDWR | O_CREAT, 0o666)
            guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw FormatError.io(IOError(.other, "could not take the lock")) }
        }
        func release() { close(fd) }
    }

    static func smallDoc(_ name: String) -> Document {
        var d = Document.withBackground(name: name, size: PixelSize(width: 16, height: 16), mode: .rgb, depth: .u8, fill: .white)
        var paint = Layer.raster(name, format: d.pixelFormat)
        paint.withRaster { $0.setPixel(x: 3, y: 4, [1, 0.5, 0.25, 1]) }
        d.layers.append(paint)
        return d
    }

    @Test func aSaveLeavesAnEmptyLockFileThatALoadIgnores() throws {
        let dir = tempDir("lock")
        defer { remove(dir) }
        let doc = Self.smallDoc("One")
        try PcraftWriter().saveDir(doc, dir)
        let lock = dir.appendingPathComponent("save.lock")
        #expect(try Data(contentsOf: lock).isEmpty)
        #expect(try PcraftFormat.load(contentsOf: dir) == doc)
        // Free again once the save is over: a second save, and a second writer's, go straight through.
        try PcraftWriter().saveDir(doc, dir)
        _ = try Hold(dir)
    }

    @Test func aSaveWaitsForAnotherAndFailsCleanlyWhenItNeverEnds() throws {
        let dir = tempDir("lock-held")
        defer { remove(dir) }
        let first = Self.smallDoc("First"), second = Self.smallDoc("Second")
        try PcraftWriter().saveDir(first, dir)
        let manifest = try Data(contentsOf: dir.appendingPathComponent("manifest.json"))
        let objects = try FS.list(dir.appendingPathComponent("tiles").path).sorted()

        let hold = try Hold(dir)
        let w = PcraftWriter()
        w.lockWait = 0.2
        let started = Date()
        #expect { try w.saveDir(second, dir) } throws: { e in
            if case FormatError.io(let io) = e { return io.message.contains("another save") && io.message.contains("nothing was written") }
            return false
        }
        #expect(Date().timeIntervalSince(started) >= 0.19)
        // Nothing was written: the manifest and the objects are the first save's.
        #expect(try Data(contentsOf: dir.appendingPathComponent("manifest.json")) == manifest)
        #expect(try FS.list(dir.appendingPathComponent("tiles").path).sorted() == objects)
        #expect(try PcraftFormat.load(contentsOf: dir) == first)

        // Released while a save waits: the save goes through.
        // On a thread of its own: the shared queues can be busy for seconds when every suite runs at once.
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: 0.3)
            hold.release()
        }
        w.lockWait = 10
        let waited = Date()
        try w.saveDir(second, dir)
        #expect(Date().timeIntervalSince(waited) >= 0.25)
        #expect(try PcraftFormat.load(contentsOf: dir) == second)
    }

    @Test func aLockThatIsASymlinkIsRefusedBeforeAnythingIsWritten() throws {
        let dir = tempDir("lock-link")
        let outside = tempDir("lock-outside")
        defer { remove(dir); remove(outside) }
        let target = outside.appendingPathComponent("elsewhere")
        try Data("keep".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("save.lock"), withDestinationURL: target)
        #expect(throws: FormatError.self) { try PcraftWriter().saveDir(Self.smallDoc("One"), dir) }
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("manifest.json").path))
        #expect(try Data(contentsOf: target) == Data("keep".utf8))
    }

    /// Two writers saving different documents into one bundle at once: whichever publishes last, the bundle opens as
    /// one of the two whole documents, and neither save fails. (This also passes without the lock, three runs of three:
    /// it shows the lock costs nothing here, not that it is needed. The held-lock test is the evidence.)
    @Test func twoWritersTakingTurnsLeaveAWholeDocument() throws {
        let dir = tempDir("lock-race")
        defer { remove(dir) }
        let docs = [richDoc(.rgb, .u8), Self.smallDoc("Other")]
        let failures = Mutex<[String]>([])
        DispatchQueue.concurrentPerform(iterations: 2) { k in
            let w = PcraftWriter()
            for _ in 0 ..< 6 {
                do { try w.saveDir(docs[k], dir) } catch { failures.withLock { $0.append("\(error)") } }
            }
        }
        #expect(failures.withLock { $0 }.isEmpty)
        let loaded = try PcraftFormat.load(contentsOf: dir)
        #expect(loaded == docs[0] || loaded == docs[1])
    }
}

import Synchronization
