// The session clipboard and the system's (AB-T-0686). photocraft keeps this in its app
// (crates/ui-egui/src/app/clipboard.rs: `export_os_clipboard`, `import_os_clipboard`); here it sits beside the
// commands, so every host gets it by handing the session a `ClipboardService`.
//
// The rules are photocraft's. A copy goes out when Export Clipboard is on. The system clipboard is read only by an
// explicit paste, never to decide whether Paste is enabled. An image the session put there, or already took from
// there, is not taken again, so a paste of the session's own copy keeps its layers and its place. Once the system
// clipboard no longer holds that image, the session's copy of it is stale and is dropped; a copy that never went out
// stays usable. A read that fails says nothing about the contents and changes nothing.
//
// Not here: photocraft's SVG clipboard (Paste As path or shape) and its "clipboard unreadable" notice.

import Foundation
import PCDocument
import PCFoundation
import PCPlatform

extension EditCommands {
    /// What the session knows about the system clipboard (photocraft `os_clip_sig`, `clip_external`,
    /// `clip_unmirrored`, `clip_read_for_paste`).
    struct SystemClip: Sendable, Equatable {
        /// How the image last written or taken is recognised: the service's change count when it has one, else a
        /// signature of the pixels.
        enum Mark: Sendable, Equatable { case count(Int), signature(UInt64) }
        var mark: Mark?
        /// The session clipboard came from another app.
        var external = false
        /// The session clipboard is a copy that did not go out (Export Clipboard off, or the write failed).
        var unmirrored = false
        /// The host read the system clipboard for the paste it is about to run: that paste does not read again.
        /// It holds for the very next command only, whatever becomes of it (`beforeCommand`).
        var readForPaste = false
        /// The command now running is that paste.
        var readForThis = false
        /// A command is running Paste as one of its own steps (Paste Into): that paste takes the session clipboard
        /// as it is, as photocraft's does, whose app reads the system clipboard for the three paste commands only.
        var inner = false
    }

    enum SystemClipKey: StateKey { static let defaultValue = SystemClip() }

    /// The service a session may use. A restricted session has none, as it reads no linked file (AB-T-0692): one
    /// with a command gate, or whose file system reads no document paths. Automation must not reach what the user
    /// last copied in another app, nor replace it.
    static func systemClipboard(_ s: Session) -> (any ClipboardService)? {
        s.authorize == nil && s.services.fileSystem.readsDocumentPaths ? s.services.clipboard : nil
    }

    static let pasteIds: Set<String> = ["edit.paste", "edit.pasteSpecial.pasteInPlace", "file.newFromClipboard"]

    /// At the top of every dispatch (`Session.dispatch`), before anything can refuse it: a host's read ahead counts for the next command alone, and only when that is a paste.
    /// A paste refused before it ran, or never issued, leaves nothing behind for a later one to skip its read on.
    static func beforeCommand(_ s: Session, _ id: String) {
        let st = s.state[SystemClipKey.self]
        guard st.readForPaste || st.readForThis, !st.inner else { return }
        var next = st
        next.readForThis = st.readForPaste && pasteIds.contains(id)
        next.readForPaste = false
        s.state[SystemClipKey.self] = next
    }

    /// The decode limits for an image from another app: photocraft's defaults.
    static let systemClipLimits = DecodeLimits()

    // MARK: Out

    /// After Copy, Cut or Copy Merged: the session clipboard onto the system's, when Export Clipboard is on.
    static func exportSystemClipboard(_ s: Session) {
        var st = s.state[SystemClipKey.self]
        st.external = false
        st.unmirrored = true
        st.readForPaste = false
        st.readForThis = false
        defer { s.state[SystemClipKey.self] = st }
        guard s.preferences["general.exportClipboard"]?.boolValue ?? true else { return }
        guard let service = systemClipboard(s), let clip = clipboard(s), !clip.bounds.isEmpty else { return }
        guard let out = try? systemImage(s, clip) else { return }
        do { try service.writeImage(png: out.png) } catch { return }
        st.mark = service.changeCount.map(SystemClip.Mark.count) ?? .signature(out.signature)
        st.unmirrored = false
    }

    /// The clip as a PNG for other apps: RGB with alpha, 8 bits a channel from an 8-bit clip and 16 from a deeper
    /// one, tagged with the document's profile when both are RGB.
    static func systemImage(_ s: Session, _ clip: Clip) throws -> (png: Data, signature: UInt64) {
        let from = clip.surface.format
        let to = PixelFormat(mode: .rgb, sample: from.sample == .u8 ? .u8 : .u16, alpha: true)
        let surface = from == to ? clip.surface : clip.surface.convertedAny(to: to)
        var profile: ICCProfile?
        if from.mode == .rgb, let doc = s.active?.doc, doc.mode == .rgb { profile = ColorCommands.documentProfile(doc) }
        let png = try ImageCodecs.encode(surface, rect: clip.bounds, as: .png, profile: profile)
        return (png, signature(surface, clip.bounds))
    }

    /// photocraft's `clip_signature`: the size and every 997th byte of the pixels as RGBA8, row by row.
    static func signature(_ surface: Surface, _ r: PixelRect) -> UInt64 {
        let (w, h) = (r.width, r.height)
        var sig = UInt64(UInt32(truncatingIfNeeded: w)) << 32 | UInt64(UInt32(truncatingIfNeeded: h))
        guard w > 0, h > 0 else { return sig }
        var row = -1
        var px: [SIMD4<Float>] = []
        var i = 0
        let n = w * h * 4
        while i < n {
            let (pixel, k) = (i / 4, i % 4)
            let y = pixel / w
            if y != row {
                row = y
                px = surface.readRGBA(PixelRect(x: Int(r.x0), y: Int(r.y0) + y, width: w, height: 1))
            }
            let x = pixel % w
            let v = x < px.count ? px[x][k] : 0
            let byte = UInt8((min(max(v.isNaN ? 0 : v, 0), 1) * 255).rounded())
            sig = (sig << 5 | sig >> 59) ^ UInt64(byte)
            i += 997
        }
        return sig
    }

    // MARK: In

    /// If the system clipboard holds an image that is not the one the session put there or already took, makes it
    /// the session clipboard; true when it did. Drops a mirrored or taken image the system clipboard no longer
    /// holds. Throws when the clipboard could not be read and there is no copy of the session's own to fall back on.
    @discardableResult
    static func importSystemClipboard(_ s: Session) throws -> Bool {
        guard let service = systemClipboard(s) else { return false }
        var st = s.state[SystemClipKey.self]
        defer { s.state[SystemClipKey.self] = st }
        let has = clipboard(s) != nil
        let count = service.changeCount
        if let count, st.mark == .count(count), has { return false }
        // A copy that never went out stays usable whatever the system clipboard says.
        let keepsOwn = st.unmirrored && !st.external && has
        let data: Data?
        do { data = try service.readImage() } catch {
            if keepsOwn { return false }
            throw EngineError.other("\(error)")
        }
        guard let image = data.flatMap(decodeSystemImage) else {
            if keepsOwn {
                st.mark = nil
                return false
            }
            if (st.mark != nil || st.external) && !st.unmirrored {
                s.state[ClipboardKey.self] = nil
                st.external = false
                st.unmirrored = true
            }
            st.mark = nil
            return false
        }
        let r = PixelRect(x: 0, y: 0, width: image.raster.width, height: image.raster.height)
        let mark = count.map(SystemClip.Mark.count) ?? .signature(signature(image.surface, r))
        if st.mark == mark, has { return false }
        var surface = inDestinationColour(s, image)
        surface.prune()
        s.state[ClipboardKey.self] = Clip(surface: surface, bounds: r, layers: nil)
        st.mark = mark
        st.external = true
        st.unmirrored = false
        return true
    }

    /// The image in `data`, within the decode limits; nil for anything that is not one.
    static func decodeSystemImage(_ data: Data) -> DecodedImage? {
        var o = DecodeOptions()
        o.limits = systemClipLimits
        guard let image = try? ImageCodecs.decode(data, options: o), image.raster.width > 0, image.raster.height > 0 else { return nil }
        return image
    }

    /// The image's pixels in the colour of the document a paste goes into (sRGB with nothing open), when the image
    /// carries a profile of its own and both are RGB; else as they are.
    static func inDestinationColour(_ s: Session, _ image: DecodedImage) -> Surface {
        let surface = image.surface
        guard surface.format.mode == .rgb, let source = image.profile, source.colorSpace == .rgb else { return surface }
        let dest: ICCProfile
        if let doc = s.active?.doc {
            guard doc.mode == .rgb else { return surface }
            dest = ColorCommands.documentProfile(doc)
        } else {
            dest = BuiltinProfile.srgb.profile
        }
        if source.data == dest.data { return surface }
        guard let t = try? ColorTransform(source: source, destination: dest, options: TransformOptions(intent: .relativeColorimetric, blackPointCompensation: true)) else {
            return surface
        }
        return ColorCommands.convertSurface(surface, from: .rgb, to: surface.format, t)
    }

    // MARK: The paste commands

    /// Before Paste, Paste in Place and New from Clipboard: takes what the system clipboard holds. Returns the
    /// quiet "nothing to paste" result when the command was enabled on the strength of the service alone and the
    /// clipboard held no image; nil to go on.
    static func beforePaste(_ s: Session) throws -> JSONValue? {
        guard systemClipboard(s) != nil, !s.state[SystemClipKey.self].inner else { return nil }
        if s.state[SystemClipKey.self].readForThis {
            s.state[SystemClipKey.self].readForThis = false
        } else {
            try importSystemClipboard(s)
        }
        if clipboard(s) != nil { return nil }
        s.toast("Nothing to paste: the clipboard holds no image")
        return ["pasted": false]
    }

    /// An image from another app is centred, on `center` when the host gives one and on the canvas otherwise, as
    /// photocraft's app does: it has no place of its own to keep.
    static func centringExternal(_ s: Session, _ p: JSONValue) -> JSONValue {
        let st = s.state[SystemClipKey.self]
        guard st.external, !st.inner, systemClipboard(s) != nil, p["center"] == nil, let canvas = s.active?.doc.bounds else { return p }
        var o = p.objectValue ?? [:]
        o["center"] = [.number((Double(canvas.x0) + Double(canvas.x1)) / 2), .number((Double(canvas.y0) + Double(canvas.y1)) / 2)]
        return .object(o)
    }

    /// Runs `body`, whose Paste is a step of another command, on the session clipboard alone.
    static func asInnerPaste<R>(_ s: Session, _ body: () throws -> R) rethrows -> R {
        let was = s.state[SystemClipKey.self].inner
        s.state[SystemClipKey.self].inner = true
        defer { s.state[SystemClipKey.self].inner = was }
        return try body()
    }

    /// Paste and New from Clipboard are enabled by a clipboard service alone, without a read.
    static func hasClipOrService(_ s: Session) -> Bool { clipboard(s) != nil || systemClipboard(s) != nil }
}

// MARK: For hosts

extension Session {
    /// Reads the system clipboard as a paste would, ahead of the paste: a host that places a paste by what is on the
    /// clipboard (in place when the copied area is in view, else centred in the view) calls this, looks at
    /// `clipboardBounds` and `clipboardIsExternal`, then runs the paste, which does not read a second time. True when
    /// a new image from another app was taken. A gated session, or one without a `ClipboardService`, reads nothing.
    @discardableResult
    public func importSystemClipboard() throws -> Bool {
        guard EditCommands.systemClipboard(self) != nil else { return false }
        let taken = try EditCommands.importSystemClipboard(self)
        state[EditCommands.SystemClipKey.self].readForPaste = true
        return taken
    }

    /// Where the pixels on the session clipboard came from; nil when it is empty.
    public var clipboardBounds: PixelRect? { EditCommands.clipboard(self)?.bounds }

    /// Whether the session clipboard holds an image taken from another app.
    public var clipboardIsExternal: Bool { EditCommands.clipboard(self) != nil && state[EditCommands.SystemClipKey.self].external }
}
