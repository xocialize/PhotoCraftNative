// Port of photocraft-engine (crates/engine/src/clip_group.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// Clip groups follow layers as they are added, moved and deleted, as in Photoshop (#2203). A
// clipped layer clips to the nearest unclipped layer below it (its base); a base and the run of
// clipped layers directly above it form a clip group. Rules (Photoshop 27.11):
//
// 1. A layer added or moved joins the clip group it lands in: it is clipped when the layer directly
//    above its new slot is clipped (unless that layer travels with it in its own group).
// 2. A clipped layer moved stays clipped while it still sits on a clip group.
// 3. When a base is moved away or deleted, the layers clipped to it are released.
// 4. A clipped layer with nothing below it to clip to is released.
//
// Duplicate Layer is the exception to rule 1: its copy releases the clipped layers above it instead of joining them.
// Layer Via Copy of one layer is another: its copy is not clipped, and the layers above clip to it (Photoshop 28.1).

import PCDocument

public enum ClipGroup {
    /// The sibling list holding the layer at `path`, and its index.
    static func siblings(_ doc: Document, _ path: LayerPath) -> ([Layer], Int)? {
        guard let idx = path.last else { return nil }
        let parent = Array(path.dropLast())
        let list = parent.isEmpty ? doc.layers : (doc.layer(at: parent)?.children ?? [])
        return (list, idx)
    }

    /// The layer `delta` slots above (+) or below (−) `id` among its siblings.
    static func neighbour(_ doc: Document, _ id: LayerId, _ delta: Int) -> Layer? {
        guard let path = doc.path(of: id), let (list, idx) = siblings(doc, path) else { return nil }
        let j = idx + delta
        return j >= 0 && j < list.count ? list[j] : nil
    }

    /// The clip group `id` belongs to, base first (empty when it has none).
    public static func groupOf(_ doc: Document, _ id: LayerId) -> [LayerId] {
        guard let path = doc.path(of: id), let (list, idx) = siblings(doc, path) else { return [] }
        guard let base = list.prefix(idx + 1).lastIndex(where: { !$0.clipped }) else { return [] }
        var group: [LayerId] = []
        for (i, l) in list[base...].enumerated() {
            if i > 0 && !l.clipped { break }
            group.append(l.id)
        }
        return group.count > 1 ? group : []
    }

    /// The base `id` clips to (itself when it is a base), when it is in a clip group.
    public static func baseOf(_ doc: Document, _ id: LayerId) -> LayerId? { groupOf(doc, id).first }

    /// The layers clipped to `id` (the clipped run directly above it).
    public static func clippedTo(_ doc: Document, _ id: LayerId) -> [LayerId] {
        let g = groupOf(doc, id)
        guard let first = g.first, first == id else { return [] }
        return Array(g.dropFirst())
    }

    /// The clipped run directly above `id`, whether `id` is the base or clipped itself: what Release
    /// Clipping Mask takes out with it.
    public static func clippedAbove(_ doc: Document, _ id: LayerId) -> [LayerId] {
        guard let path = doc.path(of: id), let (list, idx) = siblings(doc, path) else { return [] }
        return list[(idx + 1)...].prefix { $0.clipped }.map(\.id)
    }

    /// Whether the run of sibling layers `placed` sits inside a clip group: the layer right above the topmost one is
    /// clipped, so a layer added there joins that group (rule 1).
    static func landsInsideGroup(_ doc: Document, _ placed: [LayerId]) -> Bool {
        let paths: [(LayerPath, LayerId)] = placed.compactMap { id in doc.path(of: id).map { ($0, id) } }
        guard let top = paths.max(by: { $0.0.lexicographicallyPrecedes($1.0) }) else { return false }
        return neighbour(doc, top.1, 1)?.clipped == true
    }

    /// Releases the clipped layers directly above the duplicate `copy`, as Photoshop does when Duplicate Layer puts a
    /// copy inside a clip group (photocraft #32898): they would clip to the copy, or past it to its base. The copy
    /// keeps the clipping it has. An artboard's copy changes nothing (not measured).
    static func releaseAboveCopy(_ doc: inout Document, _ copy: LayerId) { releaseAboveCopies(&doc, [copy], keep: []) }

    /// `releaseAboveCopy` for several copies at once, leaving the layers in `keep` clipped: the originals and copies of
    /// one Duplicate Layer, which keep their own clipping while other copies sit below them. Once a layer of a run is
    /// released, the layers above it in that run are released too, kept or not: they would clip to the released layer.
    static func releaseAboveCopies(_ doc: inout Document, _ copies: [LayerId], keep: [LayerId]) {
        let parents = Set(copies.compactMap { doc.path(of: $0).map { Array($0.dropLast()) } })
        let copies = Set(copies), keep = Set(keep)
        var release: [LayerId] = []
        for parent in parents {
            let list = parent.isEmpty ? doc.layers : (doc.layer(at: parent)?.children ?? [])
            // Whether only clipped layers lie between this one and a copy below it, and whether this run already lost
            // a layer.
            var aboveCopy = false, released = false
            for l in list {
                let inRun = aboveCopy && l.clipped
                if inRun, released || !keep.contains(l.id) {
                    release.append(l.id)
                    released = true
                }
                if !inRun { released = false }
                aboveCopy = inRun || (copies.contains(l.id) && l.artboard == nil)
            }
        }
        for id in release { setClipped(&doc, id, false) }
    }

    /// Clips a layer just inserted into another document's stack to the clip group it landed in, whose own layers would
    /// otherwise clip to it (photocraft `layer_place::insert_new`), and releases it when nothing is below it.
    static func joinInserted(_ doc: inout Document, _ id: LayerId) {
        guard let l = doc.layer(id) else { return }
        if neighbour(doc, id, 1)?.clipped == true {
            if !l.clipped { setClipped(&doc, id, true) }
        } else if l.clipped, neighbour(doc, id, -1) == nil {
            setClipped(&doc, id, false)
        }
    }

    /// The clip groups of layers about to move or be deleted, read before they leave their slots.
    public struct Before: Sendable {
        var moving: [LayerId] = []
        var clipped: [LayerId] = []
        var groups: [(LayerId, [LayerId])] = []
        var left: [LayerId] = []

        public init() {}

        public static func read(_ doc: Document, _ moving: [LayerId]) -> Before {
            var b = Before()
            b.moving = moving
            b.clipped = moving.filter { doc.layer($0)?.clipped == true }
            b.groups = moving.map { ($0, groupOf(doc, $0)) }.filter { !$0.1.isEmpty }
            var left: [LayerId] = []
            for id in moving { for c in clippedTo(doc, id) where !moving.contains(c) && left.last != c { left.append(c) } }
            b.left = left
            return b
        }

        /// The clip groups whose base travels with the copies, under the copies' ids. The originals stay where they are,
        /// so no layer is left behind to release. Only for copies that land outside a clip group (`landsInsideGroup`):
        /// copies dropped inside one join it.
        static func forCopies(_ doc: Document, _ sources: [LayerId], _ copies: [Layer]) -> Before {
            var b = Before()
            guard copies.count > 1, copies.contains(where: \.clipped) else { return b }
            let ids = Dictionary(zip(sources, copies.map(\.id)), uniquingKeysWith: { first, _ in first })
            b.moving = copies.map(\.id)
            for (source, copy) in zip(sources, copies) {
                let group = groupOf(doc, source)
                guard let base = group.first.flatMap({ ids[$0] }) else { continue }
                if copy.id != base { b.clipped.append(copy.id) }
                b.groups.append((copy.id, group.compactMap { ids[$0] }))
            }
            return b
        }

        func group(_ id: LayerId) -> [LayerId] { groups.first { $0.0 == id }?.1 ?? [] }
    }

    static func setClipped(_ doc: inout Document, _ id: LayerId, _ v: Bool) {
        doc.updateLayer(id) { $0.clipped = v }
    }

    /// After `placed` were added or moved (`before` read before they moved; empty for new layers):
    /// each placed layer joins or leaves clip groups by rules 1–2 (topmost first), or is clipped
    /// anyway when `force` (New Layer's Use Previous Layer to Create Clipping Mask). Then the layers
    /// that lost their base are released (rule 3), and orphans (rule 4).
    public static func settle(_ doc: inout Document, placed: [LayerId], before: Before = Before(), force: Bool = false) {
        var order: [(LayerPath, LayerId)] = placed.compactMap { id in doc.path(of: id).map { ($0, id) } }
        order.sort { $0.0.lexicographicallyPrecedes($1.0) }
        for (_, id) in order.reversed() {
            let group = before.group(id)
            let travelling = { (n: LayerId) in before.moving.contains(n) && group.contains(n) }
            let joins = neighbour(doc, id, 1).map { $0.clipped && !travelling($0.id) } ?? false
            let stays = before.clipped.contains(id) && (neighbour(doc, id, -1).map { $0.clipped || group.contains($0.id) } ?? false)
            setClipped(&doc, id, force || joins || stays)
        }
        for id in before.left where !placed.contains(id) { setClipped(&doc, id, false) }
        releaseOrphans(&doc)
    }

    /// Rule 4: release the clipped layers at the bottom of every sibling list.
    public static func releaseOrphans(_ doc: inout Document) {
        func fix(_ list: inout [Layer]) {
            var i = 0
            while i < list.count, list[i].clipped {
                list[i].clipped = false
                i += 1
            }
            for j in list.indices { list[j].withChildren { fix(&$0) } }
        }
        // Only touch the tree when something needs releasing (keeps the id index).
        var needed = false
        func check(_ list: [Layer]) {
            if list.first?.clipped == true { needed = true; return }
            for l in list { if let c = l.children { check(c) }; if needed { return } }
        }
        check(doc.layers)
        if needed { fix(&doc.layers) }
    }
}
