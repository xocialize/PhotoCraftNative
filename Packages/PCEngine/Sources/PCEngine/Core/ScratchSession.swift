// A scratch copy of a session's document, for previews that are the engine's own result (AB-T-0686). A tool or a
// dialog runs its command here, on the document as it was when it opened, and the host shows what that leaves; the
// commit runs the same command with the same params on the real session, so what was shown is what the step makes.
// photocraft has no general form of this: it has a preview function per feature (`preview_move`,
// `preview_shape_stroke`, `FadePreview`).

import Foundation
import PCDocument
import PCFoundation
import Synchronization

/// A session's active document, with everything a command run on a copy of it needs. Sendable: take it where the
/// session lives and make the `ScratchSession` wherever the preview should run, off the main thread included.
public struct ScratchSeed: Sendable {
    public var registry: CommandRegistry
    public var services: EngineServices
    public var preferences: Preferences
    public var tools: ToolState
    public var state: StateStore
    public var authorize: (@Sendable (String, JSONValue) throws -> Void)?
    /// The document with its targeted layers and view state.
    public var document: DocState
}

extension Session {
    /// The active document as a scratch copy starts from it. Throws with no document open.
    public func scratchSeed() throws -> ScratchSeed {
        guard let document = active else { throw EngineError.noDocument }
        var services = services
        // A preview never touches the system clipboard.
        services.clipboard = nil
        return ScratchSeed(registry: registry, services: services, preferences: preferences, tools: tools, state: state,
                           authorize: authorize, document: document)
    }
}

/// A session of its own holding a copy of a document: the same registry, services (less the system clipboard),
/// preferences, tool state, module state and command gate, and the same targeted layers, selection and view state.
/// Every run starts again from `base`, and its history keeps one state, so nothing piles up across reruns.
public final class ScratchSession {
    private let session: Session
    private let seed: ScratchSeed
    /// The document the copy was made from.
    public let base: Document
    /// What the last run left, or `base` before one. A run that threw leaves it as it was.
    public private(set) var document: Document
    /// The base document's revision in the session it came from: a host compares it to know the copy is stale.
    public let revision: UInt64
    /// Stops the run under way from any thread: Sendable, so it can leave the scratch copy's own thread or actor.
    /// It reaches the commands that check for it, which are the job commands (`Session.runJob`, `runAsyncJob`); any
    /// other command runs to its end.
    public let stop = Stop()

    /// The handle that stops a scratch copy's run.
    public final class Stop: Sendable {
        fileprivate let current = Mutex<JobContext?>(nil)
        /// Stops the run under way at its next check. With none under way it does nothing.
        public func callAsFunction() { current.withLock { $0?.cancel() } }
    }

    public init(_ seed: ScratchSeed) throws {
        var preferences = seed.preferences
        try? preferences.set("performance.historyStates", .int(1))
        session = Session(registry: seed.registry, services: seed.services, preferences: preferences)
        session.authorize = seed.authorize
        session.addDocument(seed.document.doc)
        self.seed = seed
        let from = seed.document
        base = from.doc
        document = from.doc
        revision = from.revision
        try reset()
    }

    /// A scratch copy of `session`'s active document.
    public convenience init(of session: Session) throws { try self.init(session.scratchSeed()) }

    /// Why `id` with `params` can't run on the document, or nil.
    public func disabledReason(_ id: String, _ params: JSONValue = .object([:])) -> String? { session.disabledReason(id, params) }

    /// Runs `id` on `base` and returns what it leaves. Throws what the engine refuses, and `EngineError.cancelled`
    /// when `cancel` stopped it.
    @discardableResult
    public func run(_ id: String, _ params: JSONValue = .object([:])) throws -> Document {
        try run { _ = try $0.execute(id, params) }
    }

    /// Runs several commands on `base`, one after the other, through `body`'s session.
    @discardableResult
    public func run(_ body: (Session) throws -> Void) throws -> Document {
        try begin()
        defer { end() }
        try body(session)
        document = session.active?.doc ?? base
        return document
    }

    /// `run` for a command whose work is a background job, awaited without blocking a thread.
    @discardableResult
    public nonisolated(nonsending) func runAsync(_ id: String, _ params: JSONValue = .object([:])) async throws -> Document {
        try begin()
        defer { end() }
        _ = try await session.executeAsync(id, params)
        document = session.active?.doc ?? base
        return document
    }

    /// Stops the run under way at its next check (`stop`, for another thread).
    public func cancel() { stop() }

    private func begin() throws {
        let context = JobContext()
        stop.current.withLock { $0 = context }
        session.setInlineJobContext(context)
        try reset()
    }

    /// Back to the base once the result is taken, so `disabledReason` between runs answers for the base too.
    private func end() {
        stop.current.withLock { $0 = nil }
        session.setInlineJobContext(nil)
        try? reset()
    }

    /// All of the seed, not the document alone: a run may have targeted another layer, changed a tool colour or left
    /// module state behind.
    private func reset() throws {
        session.tools = seed.tools
        session.state = seed.state
        let from = seed.document
        try session.updateActive { scratch in
            scratch.doc = from.doc
            scratch.activeLayer = from.activeLayer
            scratch.selectedLayerIds = from.selectedLayerIds
            scratch.layerAnchor = from.layerAnchor
            scratch.view = from.view
            scratch.opened = from.opened
        }
    }
}
