// History groups: several commands as one history step (AB-T-0686).
//
// A host needs this for a drag that runs a command per mouse move, a dialog whose every change is a command, and an
// operation it composes from several commands. The commands record their steps as they always do; when the group ends,
// each document it touched has its history folded back to what it was when the group began, plus one step named after
// the group — or nothing at all, where the document ended as it started.
//
// After photocraft's `action_history.rs` (crates/engine-core/src/action_history.rs: `begin`, `before_edit`,
// `consolidate`, `finish`), which folds an action's steps this way for "Create Single History State". MIT OR Apache-2.0,
// © ArtCraft Team and the PhotoCraft contributors. Not ported from it: snapshots for the History Brush's source, history
// purges inside a group, and dialog continuations.

import PCDocument
import PCFoundation
import PCHistory

/// An open history group: its name, how deeply it is nested, and each document it has touched as it was before.
struct HistoryGroup {
    var name: String
    var depth = 1
    var before: [Before] = []

    /// A document's whole boundary: content, history, targeted layers, and whether it was saved.
    struct Before {
        var id: DocId
        var doc: Document
        var history: History
        var layers: LayerTarget
        var coalesce: String?
        var clean: Bool
    }
}

extension Session {
    /// Whether a history group is open.
    public var isInHistoryGroup: Bool { historyGroup != nil }

    /// Opens a history group named `name`: until the matching `endHistoryGroup`, everything that changes a document
    /// (commands, edits, commits, undo and redo) makes one history step in it, under that name, and none where the
    /// document ends as it began. Groups nest; the outermost one's name and boundary are the ones used.
    public func beginHistoryGroup(_ name: String) {
        if historyGroup != nil {
            historyGroup?.depth += 1
        } else {
            historyGroup = HistoryGroup(name: name)
            // The active document's boundary is the moment the group opens: the layers targeted now are the ones undo
            // restores, whatever a host targets before its first command. Other documents are taken when first changed.
            captureForHistoryGroup()
        }
    }

    /// Ends a history group. Ending the outermost one folds each touched document's history:
    /// - changed: the history it had when the group began, plus one step named after the group, whose undo restores the
    ///   document and the layers targeted then, and whose redo restores the layers targeted now;
    /// - unchanged: exactly the history it had, redo included, and still saved if it was.
    /// A document closed meanwhile is skipped. Does nothing when no group is open.
    public func endHistoryGroup() {
        guard var group = historyGroup else { return }
        group.depth -= 1
        guard group.depth == 0 else {
            historyGroup = group
            return
        }
        historyGroup = nil
        for before in group.before {
            guard let i = documents.firstIndex(where: { $0.id == before.id }) else { continue }
            var st = documents[i]
            var history = before.history
            history.maxStates = st.history.maxStates
            history.maxBytes = st.history.maxBytes
            // A canvas change that left the pixels alone (a blank canvas turned) is one all the same, for `BeforeImage`.
            if st.doc == before.doc && st.doc.canvasTrail.last === before.doc.canvasTrail.last {
                st.coalesce = before.coalesce
                if before.clean { st.savedRevision = st.revision }
            } else {
                history.setCurrentLayers(before.layers)
                history.record(group.name, before: before.doc, layers: st.layerTarget)
                st.coalesce = nil
            }
            st.history = history
            st.trimHistory()
            documents[i] = st
            hub.emit(.documentChanged(st.id, revision: st.revision, damage: .empty))
        }
    }

    /// Ends the outermost history group without what it changed: each touched document is as it was when the group
    /// began (content, history with its redo, targeted layers, saved state), as if the group's commands never ran.
    /// Inside a nested group it only ends that one, as `endHistoryGroup` does. A document closed meanwhile is skipped.
    public func abandonHistoryGroup() {
        guard let group = historyGroup else { return }
        guard group.depth == 1 else {
            endHistoryGroup()
            return
        }
        historyGroup = nil
        for before in group.before {
            guard let i = documents.firstIndex(where: { $0.id == before.id }) else { continue }
            var st = documents[i]
            let changed = st.doc != before.doc
            var history = before.history
            history.maxStates = st.history.maxStates
            history.maxBytes = st.history.maxBytes
            // Save As changes file identity outside history.
            var doc = before.doc
            if doc.name != st.doc.name { doc.name = st.doc.name }
            st.doc = doc
            st.history = history
            st.coalesce = before.coalesce
            st.restoreTarget(before.layers)
            st.revision += 1
            if before.clean { st.savedRevision = st.revision }
            st.lastDamage = changed ? nil : .empty
            st.lastTransaction = nil
            documents[i] = st
            if i == activeIndex { runViewFixups() }
            hub.emit(.documentChanged(st.id, revision: st.revision, damage: changed ? nil : .empty))
        }
    }

    /// Runs `body` as one history group. When `body` throws, the group still ends: what its commands did before the
    /// failure is one step (as photocraft keeps an action's completed prefix), and the error is rethrown.
    @discardableResult
    public func withHistoryGroup<R>(_ name: String, _ body: () throws -> R) rethrows -> R {
        beginHistoryGroup(name)
        defer { endHistoryGroup() }
        return try body()
    }

    /// Remembers the document at `index` (the active one by default) as it is, the first time an open group is about to
    /// change it (photocraft `before_edit`). Its coalescing key is cleared, so the group's first step never merges into
    /// the step before it.
    func captureForHistoryGroup(index: Int? = nil) {
        guard historyGroup != nil, let i = index ?? activeIndex, i < documents.count else { return }
        let st = documents[i]
        if historyGroup?.before.contains(where: { $0.id == st.id }) == true { return }
        historyGroup?.before.append(.init(id: st.id, doc: st.doc, history: st.history, layers: st.layerTarget, coalesce: st.coalesce,
                                          clean: !st.isDirty))
        documents[i].coalesce = nil
    }
}
