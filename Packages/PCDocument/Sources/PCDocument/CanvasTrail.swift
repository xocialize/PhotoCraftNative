// Where a document stands among the canvas changes made since it was opened (photocraft's `CanvasState`,
// crates/doc/src/lib.rs, #28251), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.

/// Where a document stands among the changes of its canvas since it was opened: what PCEngine's `BeforeImage` is made
/// from. Every copy of a document takes it along, so undo, redo, snapshots and history groups need nothing for it. It is
/// not part of the document's content: two documents are equal whatever theirs are, and no file holds it.
public struct CanvasTrail: Equatable, Sendable {
    /// The latest change, which knows the one before it (PCEngine's `CanvasChange`); nil for a document as it was opened.
    public var last: (any AnyObject & Sendable)?
    /// How far an edit under way has moved the whole document: zero between edits.
    public var shift = SIMD2<Int32>(0, 0)

    public init() {}

    public static func == (a: CanvasTrail, b: CanvasTrail) -> Bool { true }
}
