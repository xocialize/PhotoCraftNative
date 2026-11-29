// Port of photocraft architecture §11 ("Services injected into Session": FileSystem, Clipboard, FontSource, ModelStore, Clock, Notifier), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// What the session needs from the platform, injected so tests, the CLI, the MCP server and the app
// each supply their own: file access (the automation layer passes a capability-scoped one), the
// system clipboard, the clock, notifications, the renderer (PCRender with PCPlatform's
// rasterizer) and the AI tier (PCIntelligence's provider registry).

import Foundation
import PCDocument
import PCFormat
import PCIntelligence

/// File access for commands that read or write files (place, export, presets).
public protocol FileSystemService: Sendable {
    func read(_ path: String) throws -> Data
    func write(_ path: String, _ data: Data) throws
    func exists(_ path: String) -> Bool
    /// The names of a folder's entries (batch inputs, image sequences); default: unsupported.
    func list(_ dir: String) throws -> [String]
    /// Creates a folder and its parents (export destinations); default: unsupported.
    func createDirectory(_ path: String) throws
    /// Whether `path` is a folder.
    func isDirectory(_ path: String) -> Bool
    /// The local file URL behind `path` when this file system is the local disk, for files read
    /// and written piece by piece rather than whole: `.pcraft` packages (folders saved object by
    /// object). nil (the default): whole files only, so `.pcraft` saves are single files.
    func localURL(_ path: String) -> URL?
    /// Whether a path stored in a document (a linked smart object's file) may be read through
    /// this file system's host. False where only named files are granted (untrusted automation):
    /// a stored path is document data, so an export embeds no file it names (photocraft
    /// `read_linked_files`).
    var readsDocumentPaths: Bool { get }
}

extension FileSystemService {
    public func list(_ dir: String) throws -> [String] { throw EngineError.other("\(dir): listing folders is not available here") }
    public func createDirectory(_ path: String) throws { throw EngineError.other("\(path): creating folders is not available here") }
    public func isDirectory(_ path: String) -> Bool { false }
    public func localURL(_ path: String) -> URL? { nil }
    public var readsDocumentPaths: Bool { true }
}

/// The local file system (the app and `pccli run`, which name host paths themselves).
public struct LocalFileSystem: FileSystemService {
    public init() {}
    public func read(_ path: String) throws -> Data {
        // Regular files only: a device or FIFO path (a profile, script or footage path a
        // document or caller names) would be read until it ends, which it never does.
        do { return Data(try FileRead.readFile(URL(fileURLWithPath: path))) } catch {
            let why = "\(error)"
            throw EngineError.other(why.hasPrefix(path) ? why : "\(path): \(why)")
        }
    }
    /// Written atomically and durably (temporary file, full sync, rename: photocraft-format's
    /// `atomic_write`), so a crash never leaves half a document.
    public func write(_ path: String, _ data: Data) throws {
        do { try PcraftFormat.atomicWrite(URL(fileURLWithPath: path), [UInt8](data)) } catch {
            throw EngineError.other("\(path): \(error)")
        }
    }
    public func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
    public func list(_ dir: String) throws -> [String] {
        do { return try FileManager.default.contentsOfDirectory(atPath: dir).sorted() } catch {
            throw EngineError.other("\(dir): \(error.localizedDescription)")
        }
    }
    public func createDirectory(_ path: String) throws {
        do { try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true) } catch {
            throw EngineError.other("\(path): \(error.localizedDescription)")
        }
    }
    public func isDirectory(_ path: String) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
    }
    public func localURL(_ path: String) -> URL? { URL(fileURLWithPath: path) }
}

/// No file access (untrusted automation without granted roots).
public struct DeniedFileSystem: FileSystemService {
    public init() {}
    public func read(_ path: String) throws -> Data { throw EngineError.other("automation filesystem access is not granted: read authority is absent") }
    public func write(_ path: String, _ data: Data) throws { throw EngineError.other("automation filesystem access is not granted: write authority is absent") }
    public func exists(_ path: String) -> Bool { false }
    public var readsDocumentPaths: Bool { false }
}

/// The system clipboard; the session keeps its own pixel clipboard either way. With one in `EngineServices`, Copy, Cut
/// and Copy Merged put their pixels on it (photocraft's Export Clipboard preference), and Paste, Paste in Place and New
/// from Clipboard take an image another app put there (`Commands/SystemClipboard.swift`). It is read only by those
/// three commands, and never by a session with a command gate.
public protocol ClipboardService: Sendable {
    /// Puts a PNG on the system clipboard. Throws when it could not: the session then knows its copy did not go out.
    func writeImage(png: Data) throws
    /// The image on the system clipboard, in any still format `ImageCodecs` reads (PNG, TIFF, …); nil when it holds
    /// none. Throws when the clipboard could not be read, which says nothing about what it holds.
    func readImage() throws -> Data?
    /// A number that changes whenever the clipboard's contents do (`NSPasteboard.changeCount`), read right after a
    /// write and right before a read; nil when the system has none. With it the session recognises its own image
    /// without reading it back. Without it, it compares the pixels, which an app that re-encodes them can change.
    var changeCount: Int? { get }
}

extension ClipboardService {
    public var changeCount: Int? { nil }
}

/// Everything injected into a session.
public struct EngineServices: Sendable {
    public var fileSystem: any FileSystemService
    public var clipboard: (any ClipboardService)?
    public var clock: @Sendable () -> Date
    /// Status-bar messages (also sent as `SessionEvent.toast`).
    public var notifier: (@Sendable (String) -> Void)?
    /// Composites documents (canvas, exports, thumbnails, AI sources).
    public var renderer: EngineRenderer
    /// The AI tier: one provider slot per capability; the app registers ForgeCore's providers.
    /// PCAlgo's PatchMatch is its built-in classical inpaint tier, under the `inpaint` slot.
    public var intelligence: PCIntelligence

    public init(fileSystem: any FileSystemService = LocalFileSystem(), clipboard: (any ClipboardService)? = nil,
                clock: @escaping @Sendable () -> Date = { Date() }, notifier: (@Sendable (String) -> Void)? = nil,
                renderer: EngineRenderer = .shared, intelligence: PCIntelligence? = nil) {
        self.fileSystem = fileSystem
        self.clipboard = clipboard
        self.clock = clock
        self.notifier = notifier
        self.renderer = renderer
        let ai = intelligence ?? PCIntelligence(compositor: renderer.intelligenceCompositor)
        // PCAlgo's PatchMatch is the classical inpaint tier (Remove, Content-Aware Fill) while no
        // model is registered. It goes under the slot, not in it: a host that empties the slot when
        // its model isn't ready (PixelAgencyEditor's built-in models module does) would otherwise
        // leave EraseKit's diffusion, a smooth membrane, still reported as classical (AB-T-0304).
        if ai.registry.builtInName(.inpaint) == nil { ai.registry.setBuiltIn(inpaint: PatchMatchInpaintProvider()) }
        self.intelligence = ai
    }
}
