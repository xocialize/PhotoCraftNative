// Port of photocraft's app clipboard tests (crates/ui-egui/src/app/clipboard_tests.rs), MIT OR Apache-2.0, © ArtCraft
// Team and the PhotoCraft contributors, for the system clipboard on the session (AB-T-0686, `SystemClipboard.swift`).
//
// Skipped: the SVG clipboard tests (Paste As path or shape is not ported), `idle_frames_never_read_the_os_clipboard`
// (an egui frame loop; the read counters below cover "only an explicit paste reads"), the New dialog and status-bar
// parts, and the mask-target tests, which EditCommandsTests has. Photocraft places a foreign image at the view centre
// from its app; here the engine centres it on the canvas unless the host passes `center`.
//
// Added: a service with a change count, one that re-encodes what it is given, a gated session, the decode limits,
// colour, and the host's read ahead of a paste.

import Foundation
import PCDocument
@testable import PCEngine
import PCFoundation
import PCPlatform
import Testing

/// A system clipboard in memory.
final class FakeClipboard: ClipboardService, @unchecked Sendable {
    struct Failure: Error, CustomStringConvertible { var description: String }

    private let lock = NSLock()
    private var held: Data?
    private var changes = 0
    private var readCount = 0
    private var writeCount = 0
    private var failsRead: String?
    private var failsWrite = false
    /// Reports a change count, as `NSPasteboard` does.
    let counts: Bool
    /// Hands back a re-encoded image (8 bits, premultiplied on the way), as an app that redraws what it is given.
    let reencodes: Bool

    init(counts: Bool = false, reencodes: Bool = false) {
        self.counts = counts
        self.reencodes = reencodes
    }

    private func locked<R>(_ body: () -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    var image: Data? {
        get { locked { held } }
        set { locked { held = newValue; changes += 1 } }
    }
    var reads: Int { locked { readCount } }
    var writes: Int { locked { writeCount } }
    var readFailure: String? {
        get { locked { failsRead } }
        set { locked { failsRead = newValue } }
    }
    var writeFails: Bool {
        get { locked { failsWrite } }
        set { locked { failsWrite = newValue } }
    }

    func writeImage(png: Data) throws {
        try locked { () -> Result<Void, Failure> in
            if failsWrite { return .failure(Failure(description: "clipboard unavailable")) }
            held = png
            changes += 1
            writeCount += 1
            return .success(())
        }.get()
    }

    func readImage() throws -> Data? {
        let data = try locked { () -> Result<Data?, Failure> in
            readCount += 1
            if let why = failsRead { return .failure(Failure(description: why)) }
            return .success(held)
        }.get()
        guard reencodes, let data, let image = try? ImageCodecs.decode(data) else { return data }
        let r = PixelRect(x: 0, y: 0, width: image.raster.width, height: image.raster.height)
        var px = image.surface.readRGBA(r)
        for i in px.indices {
            let a = px[i].w
            // Premultiplied at 8 bits and back: what a redraw through a bitmap context does to soft edges.
            let pre = SIMD3<Float>(px[i].x, px[i].y, px[i].z) * a
            let q = (pre * 255).rounded(.toNearestOrAwayFromZero) / 255
            px[i] = a > 0 ? SIMD4<Float>(q / a, a) : SIMD4<Float>(repeating: 0)
        }
        var out = Surface(format: .rgba8)
        out.writeRGBA(r, px)
        return try? ImageCodecs.encode(out, rect: r, as: .png)
    }

    var changeCount: Int? { counts ? locked { changes } : nil }
}

@Suite struct SystemClipboardTests {
    typealias Sys = EditCommands.SystemClip

    func session(_ os: FakeClipboard, width: Int = 64, height: Int = 64) throws -> Session {
        let s = Session(services: EngineServices(clipboard: os))
        try s.execute("file.new", ["width": .int(width), "height": .int(height)])
        return s
    }

    /// A `w`×`h` image of one colour, as another app would put it on the clipboard.
    static func png(_ w: Int, _ h: Int, _ c: [Float], format: PixelFormat = .rgba8, profile: ICCProfile? = nil) throws -> Data {
        var surface = Surface(format: format)
        let r = PixelRect(x: 0, y: 0, width: w, height: h)
        surface.fill(r, with: c)
        return try ImageCodecs.encode(surface, rect: r, as: .png, profile: profile)
    }

    func clip(_ s: Session) -> EditCommands.Clip? { EditCommands.clipboard(s) }
    func sys(_ s: Session) -> Sys { s.state[EditCommands.SystemClipKey.self] }

    func activeSurface(_ s: Session) throws -> Surface {
        let st = try #require(s.active)
        let id = try #require(st.activeLayer)
        return try #require(st.doc.layer(id)?.surface)
    }

    func isShape(_ s: Session) -> Bool {
        guard let st = s.active, let id = st.activeLayer, case .shape = st.doc.layer(id)?.content else { return false }
        return true
    }

    func layerCount(_ s: Session) -> Int { s.active?.doc.allLayerIds.count ?? 0 }

    static let pasteIds = ["edit.paste", "edit.pasteSpecial.pasteInPlace", "file.newFromClipboard"]

    // MARK: photocraft's tests

    /// `os_clipboard_bridge`, with and without a change count.
    @Test(arguments: [false, true]) func bridge(counts: Bool) throws {
        let os = FakeClipboard(counts: counts)
        let s = try session(os)
        try s.execute("edit.fill", ["color": "#00ff00"])
        try s.execute("select.rect", ["x": 0, "y": 0, "width": 8, "height": 4])
        try s.execute("edit.copy")
        let written = try #require(os.image)
        let out = try ImageCodecs.decode(written)
        #expect(out.raster.width == 8 && out.raster.height == 4)
        #expect(out.surface.rgba(x: 3, y: 2) == SIMD4(0, 1, 0, 1))
        // Our own image comes back unchanged: no re-import.
        #expect(try !EditCommands.importSystemClipboard(s))
        #expect(clip(s) != nil && !s.clipboardIsExternal)
        // Text copied elsewhere replaces our image: nothing to paste, not the stale image.
        let ours = os.image
        os.image = nil
        #expect(try !EditCommands.importSystemClipboard(s))
        #expect(clip(s) == nil)
        os.image = ours
        try s.execute("edit.copy")
        // Another app puts a 3×2 red image on the clipboard: Paste takes it.
        os.image = try Self.png(3, 2, [1, 0, 0, 1])
        try s.execute("edit.paste")
        let surf = try activeSurface(s)
        #expect(surf.contentBounds.width == 3 && surf.contentBounds.height == 2)
        #expect(surf.rgba(x: surf.contentBounds.x0, y: surf.contentBounds.y0) == SIMD4(1, 0, 0, 1))
        #expect(s.clipboardIsExternal)
    }

    /// `os_clipboard_honours_export_clipboard_preference`.
    @Test func exportClipboardPreference() throws {
        let os = FakeClipboard()
        let s = try session(os, width: 32, height: 32)
        try s.execute("prefs.set", ["values": ["general.exportClipboard": false]])
        try s.execute("edit.fill", ["color": "#ff0000"])
        try s.execute("select.rect", ["x": 0, "y": 0, "width": 8, "height": 4])
        try s.execute("edit.copy")
        #expect(os.image == nil && os.writes == 0, "Copy does not go out when Export Clipboard is off")
        #expect(sys(s).unmirrored)
    }

    /// `failed_clipboard_reads_preserve_editable_contents_until_retry`.
    @Test(arguments: pasteIds) func failedReadsKeepTheCopyUntilRetry(id: String) throws {
        let os = FakeClipboard()
        let s = try session(os, width: 80, height: 60)
        try s.execute("shape.create", ["kind": "rect", "rect": [10, 10, 40, 20], "fill": "#ff0000"])
        try s.execute("edit.copy")
        try s.execute("file.new", ["width": 80, "height": 60])
        let mark = sys(s).mark
        #expect(mark != nil)
        let before = layerCount(s)
        os.readFailure = "clipboard is busy"
        #expect { try s.execute(id) } throws: { "\($0)".contains("clipboard is busy") }
        #expect(s.documents.count == 2 && layerCount(s) == before)
        #expect(sys(s).mark == mark)
        #expect(clip(s)?.layers != nil)
        os.readFailure = nil
        try s.execute("edit.pasteSpecial.pasteInPlace")
        #expect(isShape(s))
    }

    /// `internal_only_clipboard_remains_usable_when_native_access_fails`.
    @Test(arguments: [true, false], pasteIds) func anUnexportedCopySurvivesAFailingClipboard(export: Bool, id: String) throws {
        let os = FakeClipboard()
        os.writeFails = true
        os.readFailure = "clipboard unavailable"
        let s = try session(os, width: 80, height: 60)
        try s.execute("prefs.set", ["values": ["general.exportClipboard": .bool(export)]])
        try s.execute("shape.create", ["kind": "rect", "rect": [10, 10, 40, 20], "fill": "#ff0000"])
        try s.execute("edit.copy")
        try s.execute("file.new", ["width": 80, "height": 60])
        #expect(sys(s).mark == nil && !sys(s).external)
        let bounds = try #require(clip(s)?.bounds)
        try s.execute(id)
        #expect(clip(s)?.layers != nil)
        if id == "file.newFromClipboard" {
            #expect(s.documents.count == 3)
            let size = try #require(s.active?.doc.size)
            #expect(size.width == bounds.width && size.height == bounds.height)
        } else {
            #expect(s.documents.count == 2)
            #expect(isShape(s))
        }
        try s.execute("edit.purge.clipboard")
        #expect(clip(s) == nil)
        #expect(throws: (any Error).self, "purged content must not be a fallback") { try s.execute("edit.paste") }
        // The fallback is only for failed reads: a later image from another app wins.
        os.image = try Self.png(3, 2, [0, 0, 1, 1])
        os.readFailure = nil
        try s.execute("edit.paste")
        #expect(sys(s).external && sys(s).mark != nil)
        let c = try #require(clip(s))
        #expect(c.layers == nil && c.bounds.width == 3 && c.bounds.height == 2)
    }

    /// `newer_unexported_copies_do_not_track_an_older_os_signature`.
    @Test(arguments: [true, false], [true, false]) func aNewerUnexportedCopyIsNotTiedToAnOlderImage(imported: Bool, disableExport: Bool) throws {
        for copyId in ["edit.copy", "edit.cut", "edit.copyMerged"] {
            let os = FakeClipboard()
            let s = try session(os, width: 8, height: 8)
            if imported {
                os.image = try Self.png(2, 2, [1, 0, 0, 1])
                #expect(try EditCommands.importSystemClipboard(s))
            } else {
                try s.execute("edit.fill", ["color": "#ff0000"])
                try s.execute("edit.copy")
            }
            let old = sys(s).mark
            #expect(old != nil && !sys(s).unmirrored)
            try s.execute("file.new", ["width": 8, "height": 8])
            try s.execute("layer.new.layer")
            try s.execute("edit.fill", ["color": "#0000ff"])
            os.writeFails = true
            try s.execute("prefs.set", ["values": ["general.exportClipboard": .bool(!disableExport)]])
            try s.execute(copyId)
            let copied = try #require(clip(s))
            #expect(sys(s).unmirrored && !sys(s).external)
            #expect(sys(s).mark == old)
            #expect(copied.surface.rgba(x: 0, y: 0) == SIMD4(0, 0, 1, 1))
            // An old successful export or import must not block the newer copy.
            os.readFailure = "clipboard unavailable"
            try s.execute("edit.pasteSpecial.pasteInPlace")
            #expect(sys(s).mark == old && sys(s).unmirrored && !sys(s).external)
            os.readFailure = nil
            #expect(try !EditCommands.importSystemClipboard(s), "the unchanged old image must not overwrite the newer copy")
            #expect(clip(s)?.surface.rgba(x: 0, y: 0) == SIMD4(0, 0, 1, 1))
            os.image = nil
            #expect(try !EditCommands.importSystemClipboard(s), "an empty system clipboard must not discard an unexported copy")
            #expect(sys(s).mark == nil && sys(s).unmirrored)
            #expect(clip(s)?.surface.rgba(x: 0, y: 0) == SIMD4(0, 0, 1, 1))
            // A different image from another app supersedes the copy and ends the fallback.
            os.image = try Self.png(3, 2, [0, 1, 0, 1])
            #expect(try EditCommands.importSystemClipboard(s))
            #expect(sys(s).external && !sys(s).unmirrored)
            #expect(clip(s)?.bounds.width == 3 && clip(s)?.bounds.height == 2)
            os.readFailure = "clipboard unavailable"
            #expect(throws: (any Error).self, "\(copyId)") { try s.execute("edit.paste") }
        }
    }

    /// `failed_clipboard_reads_do_not_paste_an_external_or_missing_copy`.
    @Test(arguments: [true, false]) func failedReadsPasteNeitherAForeignNorAMissingCopy(external: Bool) throws {
        let os = FakeClipboard()
        os.image = try Self.png(3, 2, [1, 0, 0, 1])
        let s = try session(os, width: 80, height: 60)
        if external { #expect(try EditCommands.importSystemClipboard(s)) }
        let mark = sys(s).mark
        let before = layerCount(s)
        os.readFailure = "clipboard unavailable"
        for id in Self.pasteIds {
            #expect { try s.execute(id) } throws: { "\($0)".contains("clipboard unavailable") }
            #expect(s.documents.count == 1 && layerCount(s) == before)
            #expect(sys(s).mark == mark)
            #expect((clip(s) != nil) == external && sys(s).external == external)
        }
    }

    /// `external_clipboard_enables_and_centres_paste`: enabled by the service alone, one read for the paste, the
    /// image centred where the host says.
    @Test func aForeignImageEnablesAndCentresPaste() throws {
        let os = FakeClipboard()
        let s = try session(os)
        os.image = try Self.png(4, 4, [1, 0, 0, 1])
        #expect(clip(s) == nil)
        #expect(s.isEnabled("edit.paste") && s.isEnabled("edit.pasteSpecial.pasteInPlace") && s.isEnabled("file.newFromClipboard"))
        #expect(os.reads == 0, "enablement never reads the clipboard")
        let r = try s.execute("edit.paste", ["center": [40, 20]])
        #expect(r["offset"] == [38, 18], "\(r.serialized())")
        #expect(os.reads == 1, "one read for an explicit paste")
        // With no `center` it is centred on the canvas, not left at the top left corner.
        let again = try s.execute("edit.paste")
        #expect(again["offset"] == [30, 30], "\(again.serialized())")
        // In place keeps it where the image itself starts.
        #expect(try s.execute("edit.pasteSpecial.pasteInPlace")["offset"] == [0, 0])
        // Without a clipboard service Paste is disabled until something is copied in the session.
        let plain = Session()
        try plain.execute("file.new", ["width": 8, "height": 8])
        #expect(!plain.isEnabled("edit.paste") && !plain.isEnabled("edit.pasteSpecial.pasteInPlace"))
    }

    /// `os_clipboard_image_becomes_a_new_document` (#368).
    @Test func aForeignImageBecomesANewDocument() throws {
        let os = FakeClipboard()
        let s = Session(services: EngineServices(clipboard: os))
        #expect(s.isEnabled("file.newFromClipboard") && s.isEnabled("edit.paste"))
        #expect(!s.isEnabled("edit.pasteSpecial.pasteInPlace"), "Paste in Place needs a document")
        #expect(os.reads == 0)
        // An empty clipboard is a quiet no-op.
        #expect(try s.execute("file.newFromClipboard")["pasted"] == false)
        #expect(s.documents.isEmpty)
        // Paste with nothing open makes the document.
        os.image = try Self.png(5, 3, [0, 0, 1, 1])
        try s.execute("edit.paste")
        let d = try #require(s.active?.doc)
        #expect(d.size.width == 5 && d.size.height == 3 && d.layers.count == 1)
        // New from Clipboard with a document open adds another.
        try s.execute("file.newFromClipboard")
        #expect(s.documents.count == 2)
    }

    /// `pasting_an_empty_or_non_image_os_clipboard_is_a_quiet_no_op`.
    @Test func anEmptyOrNonImageClipboardIsAQuietNoOp() throws {
        let os = FakeClipboard()
        let s = try session(os)
        let layers = layerCount(s)
        #expect(try s.execute("edit.paste")["pasted"] == false)
        #expect(try s.execute("edit.pasteSpecial.pasteInPlace")["pasted"] == false)
        os.image = Data("not an image".utf8)
        #expect(try s.execute("edit.paste")["pasted"] == false)
        #expect(layerCount(s) == layers && clip(s) == nil)
    }

    // MARK: Added

    /// A whole layer copied and pasted through a system clipboard that re-encodes its image keeps the layer and its
    /// place, when the service has a change count to recognise the image by.
    @Test func aReencodedCopyIsStillTheSessionsOwn() throws {
        let os = FakeClipboard(counts: true, reencodes: true)
        let s = try session(os, width: 80, height: 60)
        try s.execute("shape.create", ["kind": "ellipse", "rect": [10, 10, 40, 20], "fill": "#ff0000"])
        try s.execute("edit.copy")
        let before = try #require(clip(s))
        let r = try s.execute("edit.paste")
        #expect(os.reads == 0, "its own image is not read back")
        #expect(r["offset"] == [0, 0] && isShape(s))
        #expect(clip(s) == before && !s.clipboardIsExternal)
    }

    /// Without a change count the pixels are compared: a soft-edged copy that comes back as written is still the
    /// session's own, at 8 and at 16 bits.
    @Test(arguments: [8, 16, 32]) func aSoftCopyComesBackAsItsOwn(depth: Int) throws {
        let os = FakeClipboard()
        let s = Session(services: EngineServices(clipboard: os))
        try s.execute("file.new", ["width": 64, "height": 64, "depth": .int(depth)])
        try s.execute("layer.new.layer")
        try s.execute("edit.fill", ["color": "#3070c0"])
        try s.execute("select.rect", ["x": 8, "y": 8, "width": 40, "height": 30])
        try s.execute("select.modify.feather", ["radius": 4])
        try s.execute("edit.copy")
        let before = try #require(clip(s))
        #expect(os.writes == 1)
        #expect(try !EditCommands.importSystemClipboard(s))
        #expect(clip(s) == before && !s.clipboardIsExternal)
        let r = try s.execute("edit.paste")
        #expect(r["offset"] == [0, 0], "its own copy stays in place: \(r.serialized())")
    }

    /// A session with a command gate neither writes to the system clipboard nor reads it.
    @Test func aGatedSessionLeavesTheSystemClipboardAlone() throws {
        let os = FakeClipboard()
        os.image = try Self.png(4, 4, [1, 0, 0, 1])
        let s = try session(os)
        s.authorize = { _, _ in }
        #expect(!s.isEnabled("edit.paste"), "the service does not enable Paste for a gated session")
        #expect(throws: (any Error).self) { try s.execute("edit.paste") }
        try s.execute("edit.fill", ["color": "#00ff00"])
        try s.execute("edit.copy")
        try s.execute("edit.paste")
        #expect(try !s.importSystemClipboard())
        #expect(os.reads == 0 && os.writes == 0)
        #expect(try activeSurface(s).rgba(x: 5, y: 5) == SIMD4(0, 1, 0, 1), "the session's own copy")
    }

    /// An image past the decode limits is not taken.
    @Test func anImagePastTheLimitsIsNotTaken() throws {
        let os = FakeClipboard()
        let s = try session(os)
        // A PNG header claiming 400,000 × 2 pixels: wider than the limit allows.
        var surface = Surface(format: .rgba8)
        surface.fill(PixelRect(x: 0, y: 0, width: 2, height: 2), with: [1, 0, 0, 1])
        var bytes = [UInt8](try ImageCodecs.encode(surface, rect: PixelRect(x: 0, y: 0, width: 2, height: 2), as: .png))
        bytes.replaceSubrange(16 ..< 20, with: [0x00, 0x06, 0x1A, 0x80])
        os.image = Data(bytes)
        #expect(try s.execute("edit.paste")["pasted"] == false)
        #expect(clip(s) == nil)
    }

    /// A Display P3 image pasted into an sRGB document is converted, not relabelled.
    @Test func aTaggedImageIsConvertedToTheDocumentsColour() throws {
        let os = FakeClipboard()
        let s = try session(os)
        os.image = try Self.png(4, 4, [1, 0, 0, 1], profile: BuiltinProfile.displayP3.profile)
        try s.execute("edit.paste")
        let p3 = try activeSurface(s)
        let c = p3.rgba(x: p3.contentBounds.x0, y: p3.contentBounds.y0)
        #expect(c.x == 1 && c.y == 0 && c.z == 0, "P3 red is outside sRGB and clips to its red: \(c)")
        os.image = try Self.png(4, 4, [0.5, 0.5, 0.2, 1], format: .rgba16, profile: BuiltinProfile.displayP3.profile)
        try s.execute("edit.paste")
        let mid = try activeSurface(s)
        let m = mid.rgba(x: mid.contentBounds.x0, y: mid.contentBounds.y0)
        #expect(abs(m.x - 0.5) > 0.004 || abs(m.z - 0.2) > 0.004, "an in-gamut P3 colour has other sRGB values: \(m)")
        // Untagged pixels are taken as they are (another first byte: photocraft's signature samples every 997th byte, so
        // of an image this small it sees the size and that byte alone, and would call this the image already taken).
        os.image = try Self.png(4, 4, [0.75, 0.5, 0.25, 1], format: .rgba16)
        try s.execute("edit.paste")
        let plain = try activeSurface(s)
        let q = plain.rgba(x: plain.contentBounds.x0, y: plain.contentBounds.y0)
        #expect(abs(q.x - 0.75) < 0.003 && abs(q.z - 0.25) < 0.003, "\(q)")
    }

    /// A copy from an RGB document goes out tagged with its profile, 16 bits from a 16-bit document.
    @Test func aCopyGoesOutInTheDocumentsDepthAndProfile() throws {
        let os = FakeClipboard()
        let s = Session(services: EngineServices(clipboard: os))
        try s.execute("file.new", ["width": 16, "height": 16, "depth": 16])
        try s.execute("edit.fill", ["color": "#804020"])
        try s.execute("edit.copy")
        let written = try #require(os.image)
        let out = try ImageCodecs.decode(written)
        let doc = try #require(s.active?.doc)
        #expect(out.raster.format.sample == .u16)
        #expect(out.profile?.data == ColorCommands.documentProfile(doc).data)
    }

    /// A host that reads ahead of its paste, to place it, costs no second read.
    @Test func aHostsReadAheadCountsAsThePastesRead() throws {
        let os = FakeClipboard()
        let s = try session(os)
        os.image = try Self.png(6, 4, [1, 0, 0, 1])
        #expect(try s.importSystemClipboard())
        #expect(s.clipboardIsExternal && s.clipboardBounds == PixelRect(x: 0, y: 0, width: 6, height: 4))
        try s.execute("edit.paste", ["center": [10, 10]])
        #expect(os.reads == 1)
        // The next paste reads again.
        try s.execute("edit.paste")
        #expect(os.reads == 2)
    }

    /// The read ahead counts for the next command alone: a paste refused before it ran, or another command in
    /// between, leaves the following paste to read for itself.
    @Test(arguments: [true, false]) func aReadAheadDoesNotOutliveTheNextCommand(refused: Bool) throws {
        let os = FakeClipboard()
        let s = try session(os)
        os.image = try Self.png(6, 4, [1, 0, 0, 1])
        #expect(try s.importSystemClipboard())
        if refused {
            #expect(throws: (any Error).self) { try s.execute("edit.paste", ["target": ["channel": 99]]) }
        } else {
            try s.execute("select.all")
        }
        os.image = try Self.png(9, 5, [0, 0, 1, 1])
        try s.execute("edit.paste")
        #expect(os.reads == 2)
        #expect(try activeSurface(s).contentBounds.width == 9, "the image copied since")
    }

    /// A session whose file system reads no document paths is restricted too.
    @Test func aSessionWithoutDocumentPathsLeavesTheSystemClipboardAlone() throws {
        let os = FakeClipboard()
        os.image = try Self.png(4, 4, [1, 0, 0, 1])
        let s = Session(services: EngineServices(fileSystem: DeniedFileSystem(), clipboard: os))
        try s.execute("file.new", ["width": 16, "height": 16])
        #expect(!s.isEnabled("edit.paste"))
        try s.execute("edit.fill", ["color": "#00ff00"])
        try s.execute("edit.copy")
        try s.execute("edit.paste")
        #expect(os.reads == 0 && os.writes == 0)
    }

    /// Paste Into runs Paste as a step of its own: it takes the session clipboard as it is.
    @Test func pasteIntoDoesNotReadTheSystemClipboard() throws {
        let os = FakeClipboard()
        let s = try session(os)
        try s.execute("edit.fill", ["color": "#00ff00"])
        try s.execute("select.rect", ["x": 0, "y": 0, "width": 8, "height": 8])
        try s.execute("edit.copy")
        os.image = try Self.png(3, 3, [1, 0, 0, 1])
        try s.execute("select.rect", ["x": 20, "y": 20, "width": 16, "height": 16])
        try s.execute("edit.pasteSpecial.pasteInto")
        #expect(os.reads == 0)
        #expect(try activeSurface(s).contentBounds.width == 8, "the session's own 8-pixel copy")
    }
}
