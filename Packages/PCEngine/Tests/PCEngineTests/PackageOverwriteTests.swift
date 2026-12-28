// Port of photocraft-engine (crates/engine-core/src/cmd/print_cmds/package_overwrite_tests.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// Package into a folder that already holds the package (photocraft #14075): an error naming the
// folder without `overwrite`, writing nothing; with it the old package folder is replaced as a
// whole, and nothing next to it is touched.

import Foundation
@testable import PCEngine
import PCDocument
import PCFoundation
import Testing

@Suite struct PackageOverwriteTests {
    struct Fixture {
        var dir: String
        var s: Session
        var dest: String { "\(dir)/dest" }
        var folder: String { "\(dest)/pkg-test" }
    }

    static var fm: FileManager { .default }

    func picture(_ path: String, _ w: Int, _ h: Int, _ color: String) throws {
        let l = Session()
        try l.execute("file.new", ["width": .int(w), "height": .int(h), "background": .string(color)])
        try l.saveDocument(to: path, forceCopy: true)
    }

    /// Places a file as a linked smart object above the active layer.
    func placeLinked(_ s: Session, _ path: String, at index: Int? = nil) throws {
        let image = try EngineIO.importPath(path, services: s.services).document
        try s.edit("place linked") { doc, active in
            var cache = Surface(format: doc.pixelFormat)
            cache.fill(image.bounds, with: PixelCodec.fromRGBA(doc.pixelFormat, SIMD4(1, 1, 1, 1)))
            let l = Layer(name: FileCommands.stem(path), content: .smart(SmartObject(source: .linked(path: path), transform: .identity, cache: cache)))
            if let index { doc.layers.insert(l, at: index); active = l.id } else { active = doc.insertAbove(active, l) }
        }
    }

    /// A saved `pkg-test.pcraft` in `<dir>/src` with two linked PNGs, `link-red.png` and
    /// `link-blue.png`, placed in that order.
    func document(_ tag: String) throws -> Fixture {
        let dir = try ioDir("pkg-overwrite-\(tag)").path
        try Self.fm.createDirectory(atPath: "\(dir)/src", withIntermediateDirectories: true)
        let s = Session()
        try s.execute("file.new", ["width": 200, "height": 150, "name": "pkg-test.pcraft", "background": "#ffffff"])
        for (name, color) in [("link-red.png", "#ff0000"), ("link-blue.png", "#0000ff")] {
            try picture("\(dir)/src/\(name)", 40, 30, color)
            try placeLinked(s, "\(dir)/src/\(name)")
        }
        try s.saveDocument(to: "\(dir)/src/pkg-test.pcraft")
        return Fixture(dir: dir, s: s)
    }

    /// `dest` with `sibling.txt`, packaged once, then `marker.txt` and `Links/stale.png` added to
    /// the package as leftovers.
    func packagedOnce(_ tag: String) throws -> Fixture {
        let f = try document(tag)
        try Self.fm.createDirectory(atPath: f.dest, withIntermediateDirectories: true)
        try write("\(f.dest)/sibling.txt", "keep me")
        let r = try f.s.execute("file.package", ["dir": .string(f.dest)])
        #expect(r["folder"] == .string(f.folder))
        try write("\(f.folder)/marker.txt", "old")
        try write("\(f.folder)/Links/stale.png", "old")
        return f
    }

    func write(_ path: String, _ text: String) throws { try Data(text.utf8).write(to: URL(fileURLWithPath: path)) }
    func text(_ path: String) -> String? { Self.fm.contents(atPath: path).map { String(decoding: $0, as: UTF8.self) } }

    /// Every file and folder under `root`, sorted, files with their bytes.
    func listing(_ root: String) -> [String: Data] {
        var out: [String: Data] = [:]
        for case let rel as String in Self.fm.enumerator(atPath: root) ?? .init() { out[rel] = Self.fm.contents(atPath: "\(root)/\(rel)") ?? Data() }
        return out
    }

    /// The names under `root`; what a `.pcraft` holds is its own business.
    func names(_ root: String) -> [String] { listing(root).keys.filter { !$0.contains(".pcraft/") }.sorted() }

    let packaged = ["pkg-test", "pkg-test/Links", "pkg-test/Links/link-blue.png", "pkg-test/Links/link-red.png", "pkg-test/pkg-test.pcraft"]

    func linkedPaths(_ doc: Document) -> [String] {
        doc.walk().compactMap { e in
            guard case .smart(let so) = e.layer.content, case .linked(let path) = so.source else { return nil }
            return path
        }
    }

    func open(_ s: Session, _ path: String) throws -> Document { try EngineIO.importPath(path, services: s.services).document }

    @Test func anExistingPackageFolderWithoutOverwriteIsAnErrorNamingItAndWritesNothing() throws {
        let f = try packagedOnce("refuse")
        defer { try? Self.fm.removeItem(atPath: f.dir) }
        let before = listing(f.dest)
        let revision = f.s.active?.revision
        for extra in [[:], ["overwrite": false], ["overwrite": .null]] as [[String: JSONValue]] {
            do {
                try f.s.execute("file.package", .object(extra.merging(["dir": .string(f.dest)]) { $1 }))
                Issue.record("\(extra): packaged into an existing folder")
            } catch {
                let e = "\(error)"
                #expect(e.contains(f.folder) && e.contains("already exists") && e.contains("overwrite"), "\(extra): \(e)")
            }
            #expect(listing(f.dest) == before, "\(extra): nothing is written")
        }
        #expect(f.s.active?.revision == revision, "the document is unchanged")
    }

    @Test func overwriteLeavesExactlyTheNewPackageWithPlainLinkNames() throws {
        let f = try packagedOnce("replace")
        defer { try? Self.fm.removeItem(atPath: f.dir) }
        let r = try f.s.execute("file.package", ["dir": .string(f.dest), "overwrite": true])
        #expect(names(f.dest) == packaged + ["sibling.txt"], "no leftovers, no numbered copies, the sibling kept")
        #expect(r["links"] == .strings(["\(f.folder)/Links/link-red.png", "\(f.folder)/Links/link-blue.png"]))
        #expect(text("\(f.dest)/sibling.txt") == "keep me")
        // The packaged document points at the plain-named copies.
        let doc = try open(f.s, try #require(r["document"]?.stringValue))
        #expect(linkedPaths(doc).sorted() == ["\(f.folder)/Links/link-blue.png", "\(f.folder)/Links/link-red.png"])
    }

    @Test func overwriteWithoutAnExistingFolderPackagesAsUsual() throws {
        let f = try document("fresh")
        defer { try? Self.fm.removeItem(atPath: f.dir) }
        try f.s.execute("file.package", ["dir": .string(f.dest), "overwrite": true])
        #expect(names(f.dest) == packaged)
    }

    @Test func aFileInPlaceOfThePackageFolderIsRefusedAndKept() throws {
        let f = try document("file")
        defer { try? Self.fm.removeItem(atPath: f.dir) }
        try Self.fm.createDirectory(atPath: f.dest, withIntermediateDirectories: true)
        try write(f.folder, "not a folder")
        for overwrite in [false, true] {
            do {
                try f.s.execute("file.package", ["dir": .string(f.dest), "overwrite": .bool(overwrite)])
                Issue.record("packaged over a file")
            } catch { #expect("\(error)".contains(f.folder) && "\(error)".contains("a file"), "\(error)") }
            #expect(text(f.folder) == "not a folder")
            #expect(names(f.dest) == ["pkg-test"])
        }
        #expect(f.s.documents.count == 1, "the document stays open")
    }

    @Test func aSymbolicLinkInPlaceOfThePackageFolderIsRefusedAndItsTargetKept() throws {
        let f = try document("symlink")
        defer { try? Self.fm.removeItem(atPath: f.dir) }
        let elsewhere = "\(f.dir)/elsewhere"
        for d in [f.dest, elsewhere] { try Self.fm.createDirectory(atPath: d, withIntermediateDirectories: true) }
        try write("\(elsewhere)/precious.txt", "keep")
        try Self.fm.createSymbolicLink(atPath: f.folder, withDestinationPath: elsewhere)
        for overwrite in [false, true] {
            do {
                try f.s.execute("file.package", ["dir": .string(f.dest), "overwrite": .bool(overwrite)])
                Issue.record("packaged through a symbolic link")
            } catch { #expect("\(error)".contains("symbolic link"), "\(error)") }
        }
        #expect(names(elsewhere) == ["precious.txt"] && text("\(elsewhere)/precious.txt") == "keep")
        #expect((try? Self.fm.destinationOfSymbolicLink(atPath: f.folder)) == elsewhere)
    }

    /// The folder's name alone doesn't say whose it is: one without this document's file in it is
    /// somebody's folder, not a package to replace.
    @Test func overwriteRefusesAFolderThatIsNotThisDocumentsPackage() throws {
        let f = try document("other")
        defer { try? Self.fm.removeItem(atPath: f.dir) }
        try Self.fm.createDirectory(atPath: f.folder, withIntermediateDirectories: true)
        try write("\(f.folder)/holiday.txt", "mine")
        do {
            try f.s.execute("file.package", ["dir": .string(f.dest), "overwrite": true])
            Issue.record("replaced a folder that isn't a package")
        } catch { #expect("\(error)".contains("does not hold the package"), "\(error)") }
        #expect(names(f.dest) == ["pkg-test", "pkg-test/holiday.txt"])
    }

    @Test func aWrongTypeOverwriteIsAnErrorAndWritesNothing() throws {
        let f = try packagedOnce("badparam")
        defer { try? Self.fm.removeItem(atPath: f.dir) }
        let before = listing(f.dest)
        for v in ["yes", 1, [true], ["x": 1]] as [JSONValue] {
            do {
                try f.s.execute("file.package", ["dir": .string(f.dest), "overwrite": v])
                Issue.record("\(v) is taken")
            } catch { #expect("\(error)".contains("overwrite"), "\(v): \(error)") }
            #expect(listing(f.dest) == before)
        }
    }

    /// The opened package's links live in the folder that `overwrite` replaces: they are read
    /// before the old folder goes, not reported missing.
    @Test func repackagingAnOpenedPackageIntoItsOwnFolderCopiesItsLinks() throws {
        let f = try packagedOnce("reopen")
        defer { try? Self.fm.removeItem(atPath: f.dir) }
        try f.s.openFile("\(f.folder)/pkg-test.pcraft")
        let r = try f.s.execute("file.package", ["dir": .string(f.dest), "overwrite": true])
        #expect(r["missing"] == .array([]) && r["links"]?.arrayValue?.count == 2, "\(r.serialized())")
        #expect(names(f.dest) == packaged + ["sibling.txt"], "the new package alone, no temporary folder left")
        let links = linkedPaths(try open(f.s, "\(f.folder)/pkg-test.pcraft"))
        #expect(links.sorted() == ["\(f.folder)/Links/link-blue.png", "\(f.folder)/Links/link-red.png"])
        for l in links { _ = try open(f.s, l) }
        // The open document's links still resolve to those files.
        #expect(try f.s.execute("layer.smartObjects.updateAllModifiedContent")["updated"]?.arrayValue?.count == 2)
    }

    /// The reopened package links to `Links/link-red.png`; another link elsewhere has the same
    /// file name. Whichever is copied first, the open document's link must still find its own file.
    @Test func repackagingKeepsTheOpenDocumentsLinksOnTheirFilesWhenAnotherSharesAName() throws {
        let f = try packagedOnce("samename")
        defer { try? Self.fm.removeItem(atPath: f.dir) }
        try f.s.openFile("\(f.folder)/pkg-test.pcraft")
        try Self.fm.createDirectory(atPath: "\(f.dir)/other", withIntermediateDirectories: true)
        let green = "\(f.dir)/other/link-red.png"
        try picture(green, 64, 48, "#00ff00")
        try placeLinked(f.s, green, at: 0)
        func bytes() throws -> [String: Data] {
            Dictionary(uniqueKeysWithValues: linkedPaths(try #require(f.s.active).doc).map { ($0, Self.fm.contents(atPath: $0) ?? Data()) })
        }
        let before = try bytes()
        #expect(before.count == 3)
        let r = try f.s.execute("file.package", ["dir": .string(f.dest), "overwrite": true])
        #expect(r["missing"] == .array([]))
        #expect(try bytes() == before, "every link of the open document still reads the same file: \(r.serialized())")
    }

    /// Link names that differ only in case are one file on the Mac's default file system, so the
    /// copies get names that differ in more than that.
    @Test func linksWhoseNamesDifferOnlyInCaseEachKeepTheirFile() throws {
        let f = try document("case")
        defer { try? Self.fm.removeItem(atPath: f.dir) }
        try Self.fm.createDirectory(atPath: "\(f.dir)/other", withIntermediateDirectories: true)
        let green = "\(f.dir)/other/LINK-RED.png"
        try picture(green, 64, 48, "#00ff00")
        try placeLinked(f.s, green)
        let r = try f.s.execute("file.package", ["dir": .string(f.dest)])
        let links = try #require(r["links"]?.arrayValue).compactMap(\.stringValue)
        #expect(Set(links.map { $0.lowercased() }).count == 3, "\(links)")
        let sizes = try links.map { try open(f.s, $0).size.width }.sorted()
        #expect(sizes == [40, 40, 64], "each link has its own file: \(links)")
    }

    @Test func aFailedReplacementKeepsTheOldPackageAndLeavesNothingBehind() throws {
        let f = try packagedOnce("readonly")
        defer { try? Self.fm.removeItem(atPath: f.dir) }
        let before = listing(f.dest)
        try Self.fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: f.dest)
        defer { try? Self.fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.dest) }
        #expect(throws: (any Error).self) { try f.s.execute("file.package", ["dir": .string(f.dest), "overwrite": true]) }
        try Self.fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.dest)
        #expect(listing(f.dest) == before, "the old package is intact and nothing else is written")
    }

    /// What took the folder's place while the package was being built is refused and left there,
    /// and the finished package is not put anywhere.
    @Test func aLinkOrFileThatTakesTheFoldersPlaceMeanwhileIsKept() throws {
        let dir = try ioDir("pkg-late").path
        defer { try? Self.fm.removeItem(atPath: dir) }
        let (built, folder, elsewhere) = ("\(dir)/.package-new", "\(dir)/pkg-test", "\(dir)/elsewhere")
        for d in [built, elsewhere] { try Self.fm.createDirectory(atPath: d, withIntermediateDirectories: true) }
        try write("\(elsewhere)/precious.txt", "keep")
        try Self.fm.createSymbolicLink(atPath: folder, withDestinationPath: elsewhere)
        for existed in [true, false] {
            #expect(throws: EngineError.self) { try PrintCommands.installPackage(built, folder, existed: existed) }
            #expect((try? Self.fm.destinationOfSymbolicLink(atPath: folder)) == elsewhere)
            #expect(text("\(elsewhere)/precious.txt") == "keep")
        }
        try Self.fm.removeItem(atPath: folder)
        try write(folder, "a file")
        for existed in [true, false] {
            #expect(throws: EngineError.self) { try PrintCommands.installPackage(built, folder, existed: existed) }
            #expect(text(folder) == "a file")
        }
        #expect(names(dir) == [".package-new", "elsewhere", "elsewhere/precious.txt", "pkg-test"], "nothing else is left behind")
    }

    /// A file service that only reads and writes whole files can't move a folder, so there an
    /// existing package is never replaced or written into.
    @Test func whereFoldersCannotBeMovedAnExistingPackageIsNeverReplaced() throws {
        let f = try packagedOnce("whole-files")
        defer { try? Self.fm.removeItem(atPath: f.dir) }
        let s = Session(services: EngineServices(fileSystem: WholeFilesOnly()))
        s.addDocument(try #require(f.s.active).doc, path: "\(f.dir)/src/pkg-test.pcraft")
        let before = listing(f.dest)
        for overwrite in [false, true] {
            do {
                try s.execute("file.package", ["dir": .string(f.dest), "overwrite": .bool(overwrite)])
                Issue.record("overwrite \(overwrite): packaged into an existing folder")
            } catch { #expect("\(error)".contains("already exists"), "\(error)") }
            #expect(listing(f.dest) == before, "overwrite \(overwrite)")
        }
        // A new folder works as before.
        try s.execute("file.package", ["dir": .string("\(f.dir)/dest2")])
        #expect(names("\(f.dir)/dest2") == packaged)
    }

    /// PSD and PSB embed linked files, read while the package is written: the copies must be
    /// readable then, for a new folder and over an existing one.
    @Test func aPSDPackageEmbedsTheLinkCopies() throws {
        let f = try document("psd")
        defer { try? Self.fm.removeItem(atPath: f.dir) }
        for (format, overwrite) in [("psd", false), ("psd", true), ("psb", false)] {
            let dest = "\(f.dest)-\(format)-\(overwrite)"
            let p: [String: JSONValue] = ["dir": .string(dest), "format": .string(format)]
            if overwrite { try f.s.execute("file.package", .object(p)) }
            let r = try f.s.execute("file.package", .object(p.merging(["overwrite": .bool(overwrite)]) { $1 }))
            let warnings = (r["warnings"]?.arrayValue ?? []).compactMap(\.stringValue)
            #expect(!warnings.contains { $0.contains("can't be read") || $0.contains("not opened") }, "\(format) \(overwrite): \(warnings)")
            let back = try open(f.s, try #require(r["document"]?.stringValue))
            let sources = back.walk().compactMap { e -> [UInt8]? in
                guard case .smart(let so) = e.layer.content else { return nil }
                return SmartCommands.sourceBytes(back.metadata, so.source, fs: DeniedFileSystem())?.1
            }
            #expect(sources.count == 2, "\(format) \(overwrite): both files are embedded")
        }
    }
}
