// What a rebuilt EngineData keeps from the file's: the keys of its style and paragraph runs the
// model has no field for (language, no-break, stroke, kinsoku, composer, spacing, hyphenation
// limits…), and its fonts' own metadata.
// Port of photocraft-text (crates/text/src/psd/build.rs: `font_set`, `template_runs`, `OffsetMap`,
// `style_runs`, `run_index`, `affordable`, `over`; crates/text/src/psd/edit.rs: `all_copies_fit`,
// `compact`, `fits_budget`), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.

import PCPSD

extension PSDText {
    /// A run of the template (the file's EngineData): its UTF-16 start offset and its dictionary.
    typealias TemplateRun = (start: Int64, run: E)

    /// One output style run: the index of its model data, the template run it keeps keys from,
    /// whether it starts a model run, and its UTF-16 length.
    typealias StylePiece = (data: Int, old: Int?, startsModelRun: Bool, len: Int64)

    /// The template's runs of `EngineDict/<key>`. A template whose lengths don't pair up with its
    /// runs (missing, short, not numbers or not positive) gives no runs: its starts can't be
    /// trusted to say which run covers a place.
    static func templateRuns(_ e: E, _ key: String) -> [TemplateRun] {
        let runs = e.at("EngineDict", key, "RunArray")?.arr ?? []
        let lens = e.at("EngineDict", key, "RunLengthArray")?.arr ?? []
        guard runs.count == lens.count else { return [] }
        var at: Int64 = 0
        var out: [TemplateRun] = []
        out.reserveCapacity(runs.count)
        for (r, n) in zip(runs, lens) {
            guard let n = n.f64, n.isFinite, n >= 1 else { return [] }
            out.append((at, r))
            let (next, o) = at.addingReportingOverflow(sat(n))
            at = o ? .max : next
        }
        return out
    }

    /// Maps UTF-16 offsets between the template's text and the new text, which differ by one edit:
    /// the common prefix and suffix line up, and the changed middle maps position by position
    /// (clamped to the other side's middle).
    struct OffsetMap {
        let prefix: Int64, suffix: Int64, oldLen: Int64, newLen: Int64

        /// A template without text maps every offset to itself.
        init(old: String?, new: String) {
            let new = Array(new.utf16)
            let old = old.map { Array($0.utf16) } ?? new
            let room = min(old.count, new.count)
            var p = 0
            while p < room && old[p] == new[p] { p += 1 }
            var s = 0
            while s < room - p && old[old.count - 1 - s] == new[new.count - 1 - s] { s += 1 }
            (prefix, suffix, oldLen, newLen) = (Int64(p), Int64(s), Int64(old.count), Int64(new.count))
        }

        func old(of new: Int64) -> Int64 {
            if new >= newLen - suffix { return new + oldLen - newLen }
            return new <= prefix ? new : prefix + min(new - prefix, oldLen - prefix - suffix)
        }

        func new(of old: Int64) -> Int64 {
            if old >= oldLen - suffix { return old + newLen - oldLen }
            return old <= prefix ? old : prefix + min(old - prefix, newLen - prefix - suffix)
        }
    }

    /// The number of template runs starting at or before UTF-16 offset `at`.
    static func runsStarting(_ runs: [TemplateRun], upTo at: Int64) -> Int {
        var (lo, hi) = (0, runs.count)
        while lo < hi {
            let mid = (lo + hi) / 2
            if runs[mid].start <= at { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// The index of the template run covering UTF-16 offset `at` (the last one past the old text's end).
    static func runIndex(_ runs: [TemplateRun], _ at: Int64) -> Int? {
        runs.isEmpty ? nil : max(runsStarting(runs, upTo: at) - 1, 0)
    }

    /// The output style runs and their lengths for `pieces`; adjacent pieces of one model run that
    /// come out the same merge.
    static func styleRuns(_ datas: [E], _ pieces: [StylePiece], _ old: [TemplateRun]) -> ([E], [E]) {
        let sheets = affordable(old.map { $0.run.at("StyleSheet", "StyleSheetData") }, pieces.map(\.old))
        let drop = opentypeKeys.map(\.key)
        var runs: [E] = []
        var lens: [Int64] = []
        for p in pieces {
            guard let data = datas[safe: p.data] else { continue }
            let sheet = p.old.flatMap { sheets[safe: $0] ?? nil }
            let run = E.d([("StyleSheet", .d([("StyleSheetData", over(sheet, data, drop: drop))]))])
            if !p.startsModelRun, let last = runs.last, last.sameValue(run) {
                lens[lens.count - 1] += p.len
            } else {
                runs.append(run)
                lens.append(p.len)
            }
        }
        return (runs, lens.map { .int($0) })
    }

    /// `model` over `old`: `old`'s keys, minus `drop`, then every key of `model` (in `old`'s order
    /// for keys both have). `old` that isn't a dictionary adds nothing.
    static func over(_ old: E?, _ model: E, drop: [String] = []) -> E {
        guard case let .dict(items)? = old else { return model }
        var out = E.dict(items.filter { item in !drop.contains { same($0, item.key) } })
        for item in model.entries ?? [] { out.put(item.key, item.value) }
        return out
    }

    // MARK: - The copy budget

    /// The most values and key/string bytes a rebuild copies out of the template into its runs, all
    /// copies together: a run is copied once per run that starts from it, and a file's run can hold
    /// anything.
    static let maxCopiedNodes = 1 << 22
    static let maxCopiedBytes = 64 << 20
    /// Values at most this large survive `compact`: far above any style value Photoshop writes.
    static let smallNodes = 256
    static let smallBytes = 4096

    /// The template values `uses` copies (by index, one copy per output run), as many as fit the
    /// copy budget: whole, else with their oversized values left out, else none (the output then
    /// has the model's keys alone).
    static func affordable(_ values: [E?], _ uses: [Int?]) -> [E?] {
        func fit(_ vs: [E?]) -> Bool {
            var (nodes, bytes) = (maxCopiedNodes, maxCopiedBytes)
            return uses.allSatisfy { i in
                guard let i, let v = vs[safe: i] ?? nil else { return true }
                return fitsBudget(v, &nodes, &bytes)
            }
        }
        if fit(values) { return values }
        let small = values.map { $0.flatMap(compact) }
        return fit(small) ? small : Array(repeating: nil, count: values.count)
    }

    /// `v` without its oversized values; nil when `v` is not a dictionary.
    static func compact(_ v: E) -> E? {
        guard case let .dict(items) = v else { return nil }
        return .dict(items.filter { item in
            var (nodes, bytes) = (smallNodes, smallBytes)
            return item.key.utf8.count <= smallBytes && fitsBudget(item.value, &nodes, &bytes)
        })
    }

    /// Whether `v` fits within the remaining `(nodes, bytes)` budget, deducting its nodes and
    /// string bytes as it walks (stops at the first one over).
    static func fitsBudget(_ v: E, _ nodes: inout Int, _ bytes: inout Int) -> Bool {
        func take(_ n: Int, _ from: inout Int) -> Bool {
            guard from >= n else { return false }
            from -= n
            return true
        }
        guard take(1, &nodes) else { return false }
        switch v {
        case let .dict(items):
            for item in items { guard take(item.key.utf8.count, &bytes), fitsBudget(item.value, &nodes, &bytes) else { return false } }
        case let .array(items):
            for x in items { guard fitsBudget(x, &nodes, &bytes) else { return false } }
        case let .string(s), let .name(s): return take(s.utf8.count, &bytes)
        case let .hex(b): return take(b.count, &bytes)
        default: break
        }
        return true
    }

    // MARK: - Fonts

    /// The `FontSet` for `names`, keeping the metadata of the file's own entries (`original`) at the
    /// requested font indices. New fonts use the normal defaults; duplicate records are consumed
    /// once before reusing the first match.
    static func fontSet(_ names: [String], original: E?) -> E {
        let entries = original?.arr ?? []
        // Keep a queue per name (by bytes, as fonts compare) so differently ordered
        // ResourceDict/DocumentResources do not collapse distinct duplicate metadata.
        var byName: [[UInt8]: (first: Int, next: Int, all: [Int])] = [:]
        for (i, entry) in entries.enumerated() {
            guard let name = entry.get("Name")?.str else { continue }
            byName[Array(name.utf8), default: (i, 0, [])].all.append(i)
        }
        var used = Array(repeating: false, count: entries.count)
        return .array(names.enumerated().map { i, name in
            let key = Array(name.utf8)
            guard var queue = byName[key] else { return fontEntry(name) }
            var selected: Int?
            if let entry = entries[safe: i], same(entry.get("Name")?.str, name), !used[i] {
                selected = i
            } else {
                while selected == nil, let index = queue.all[safe: queue.next] {
                    queue.next += 1
                    if !used[index] { selected = index }
                }
                byName[key] = queue
            }
            if let selected { used[selected] = true }
            return entries[selected ?? queue.first]
        })
    }
}
