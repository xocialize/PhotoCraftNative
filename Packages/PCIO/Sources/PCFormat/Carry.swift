// The members of a manifest that this build has no model for, kept through a load and a save.
//
// photocraft adds members without raising `format_version`, so a file never says that it holds newer ones, and a save
// that wrote only what it knows would drop them. They are found by comparison: a layer that was just decoded is encoded
// again, and what the file has beyond that is what nothing here holds. Each is kept with its path. A save puts them back
// into the tree it encoded, where the path still leads somewhere and what the member describes is unchanged.
//
// A kept tree is JSON itself, so that PCDocument can hold it as text:
//   {"=": value, "?": digest}      a member this build doesn't know; `?` is the digest it holds for, where it has one
//   {"w": value, "?": digest}      one of `wholes`: what the file has for a member this build writes, whose digest is `?`
//   {"o": {name: node, …}}         an object with such members somewhere inside
//   {"a": [{"i": index, "n": node, "k": identity, "d": digest, "c": count}, …]}   an array with them

import PCDocument

enum Carry {
    /// When a member this build doesn't know goes back into a saved file.
    enum Rule {
        /// Never kept: it describes the file, not the document.
        case drop
        /// While what it sits in is there: a setting of its own.
        case keep
        /// While these members beside it are as they were.
        case with([String])
        /// While every member beside it but these is as it was.
        case besides([String])
        /// While this holds of what it sits in.
        case when(@Sendable (JSONTree) -> Bool)
    }

    /// Identities that a load may renumber: no member depends on them.
    static let identities: Set<String> = ["id", "contents_id"]

    /// photocraft's members newer than this port, by path (`[]` for an array's element, a leading `*` for any place).
    /// One that isn't here is kept: on a layer or the document it is taken for a setting of its own; deeper down it is
    /// kept only while the members beside it are unchanged, since nothing says what it describes.
    static let rules: [String: Rule] = [
        // The bounds a PSD recorded for the pixels, and Generative Fill's variations: placed where the pixels were.
        "layer.psd_rect": .with(["content"]),
        "layer.generative": .with(["content"]),
        "layer.content.fractional_widths": .keep,
        "layer.content.dynamic": .keep,
        // Says that the paragraphs hold every hyphenation limit; without it photocraft reads them from the PSD record.
        "layer.content.hyphenation_limits": .when { text in
            guard case .array(let runs) = text["paragraphs"] else { return false }
            return runs.allSatisfy { $0["style"].get("hyphenate_limit") != nil }
        },
        "layer.content.shape.Path.lower_half": .keep,
        "layer.content.source_size": .with(["source"]),
        "layer.content.svgz_as_vector": .with(["source"]),
        "layer.content.interpolation": .keep,
        "layer.content.drawn_interpolation": .with(["cache"]),
        "layer.content.adjustment.Vibrance.temperature": .keep,
        "layer.content.adjustment.Vibrance.tint": .keep,
        // Absent means the older look, so this must outlast an edit of the sliders beside it.
        "layer.content.adjustment.Vibrance.use_legacy": .keep,
        // The other of the two sets of sliders that Colorize switches between.
        "layer.content.adjustment.HueSaturation.inactive": .with(["colorize"]),
        "layer.content.live.fills_box": .besides(["rect"]),
        "*Stroke.fill": .keep,
        "*Gradient.aspect_ratio": .keep,
        "*Gradient.interpolation": .with(["stops"]),
        // A save's private record of the file it replaced.
        "document.committed_recovery": .drop,
    ]

    static func rule(_ path: String) -> Rule {
        if let r = rules[path] { return r }
        let parts = path.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count >= 2, let r = rules["*" + parts.suffix(2).joined(separator: ".")] { return r }
        return parts.count <= 2 ? .keep : .besides([])
    }

    /// Members left out here at their default, which photocraft writes always. What they say is known, so they aren't
    /// kept.
    static let omittedAtDefault: Set<String> = [
        "layer.excluded_channels", "layer.blend_if", "layer.advanced",
        "layer.content.use_aligned_rendering", "layer.content.density", "layer.content.feather",
        "layer.content.runs[].style.baseline", "layer.content.runs[].style.rotate_roman",
        "document.quick_mask_unselected", "document.file_encoding", "document.slices", "document.ruler_origin",
        "document.metadata.text",
    ]

    /// Members this build writes in a form derived from its own settings (`PhotocraftForm`): the file's own text goes back,
    /// whatever it says and however it says it, until those settings change.
    static let wholes: Set<String> = ["layer.content.filter", "layer.content.adjustment.Light", "layer.content.adjustment.Grain"]

    // MARK: Finding them

    /// What `file` holds beyond `known`, the same thing decoded and encoded again; nil when nothing.
    static func residue(_ file: JSONTree, beyond known: JSONTree, path: String, lists: ManifestJSON.TileLists?) -> JSONTree? {
        switch (file, known) {
        case (.object(let members), .object):
            var out: [JSONMember] = []
            for m in members {
                let at = path + "." + m.key
                if let k = known.get(m.key) {
                    if wholes.contains(at) {
                        let own = digest(k, lists)
                        if digest(m.value, lists) != own { out.append(JSONMember(key: m.key, value: .object([JSONMember(key: "w", value: m.value), JSONMember(key: "?", value: .string(own))]))) }
                    } else if let r = residue(m.value, beyond: k, path: at, lists: lists) { out.append(JSONMember(key: m.key, value: r)) }
                } else if m.value != .null, !omittedAtDefault.contains(at) {
                    var node = [JSONMember(key: "=", value: m.value)]
                    switch rule(at) {
                    case .drop: continue
                    case .keep, .when: break
                    case .with(let names): node.append(JSONMember(key: "?", value: .string(digest(of: known, only: Set(names), lists))))
                    case .besides(let names): node.append(JSONMember(key: "?", value: .string(digest(of: known, besides: Set(names), lists))))
                    }
                    out.append(JSONMember(key: m.key, value: .object(node)))
                }
            }
            // By name: a save writes them after the members it knows, and the document must read back the same.
            return out.isEmpty ? nil : .object([JSONMember(key: "o", value: .object(out.sorted { $0.key < $1.key }))])
        case let (.array(items), .array(these)) where items.count == these.count:
            var out: [JSONTree] = []
            for i in items.indices {
                guard let r = residue(items[i], beyond: these[i], path: path + "[]", lists: lists) else { continue }
                var e = [JSONMember(key: "i", value: .number(String(i))), JSONMember(key: "n", value: r),
                         JSONMember(key: "d", value: .string(digest(these[i], lists))), JSONMember(key: "c", value: .number(String(items.count)))]
                if let k = identity(these[i]) { e.append(JSONMember(key: "k", value: k)) }
                out.append(.object(e))
            }
            return out.isEmpty ? nil : .object([JSONMember(key: "a", value: .array(out))])
        default:
            return nil
        }
    }

    /// What tells an array's element from the others, when it says so itself.
    static func identity(_ element: JSONTree) -> JSONTree? { element.get("id") ?? element.get("name") }

    // MARK: Putting them back

    /// Puts what `node` keeps back into `known`, which was encoded from the document as it is now.
    static func merge(_ node: JSONTree, into known: inout JSONTree, path: String, lists: ManifestJSON.TileLists?) {
        if case .object(let members)? = node.get("o") {
            guard case .object = known else { return }
            let before = known
            for m in members {
                let at = path + "." + m.key
                if let value = m.value.get("=") {
                    // What this build writes itself wins.
                    guard before.get(m.key) == nil, holds(rule(at), before, m.value.get("?"), lists) else { continue }
                    known[m.key] = value
                } else if let value = m.value.get("w") {
                    if let k = before.get(m.key), m.value["?"] == .string(digest(k, lists)) { known[m.key] = value }
                } else if var inner = before.get(m.key) {
                    merge(m.value, into: &inner, path: at, lists: lists)
                    known[m.key] = inner
                }
            }
        } else if case .array(let kept)? = node.get("a") {
            guard case .array(var items) = known else { return }
            let before = items
            var taken = Set<Int>()
            for e in kept {
                guard let n = e.get("n"), let i = place(e, in: before, taken, lists) else { continue }
                taken.insert(i)
                merge(n, into: &items[i], path: path + "[]", lists: lists)
            }
            known = .array(items)
        }
    }

    /// Where the kept element `e` is now: under its own id or name; else where an equal element is, its own place first;
    /// else at its own place, in an array that is as long as it was.
    static func place(_ e: JSONTree, in items: [JSONTree], _ taken: Set<Int>, _ lists: ManifestJSON.TileLists?) -> Int? {
        let at = e["i"].asU64.flatMap(Int.init(exactly:)) ?? 0
        let free = items.indices.filter { !taken.contains($0) }
        let order = free.contains(at) ? [at] + free.filter { $0 != at } : Array(free)
        if let k = e.get("k") { return order.first { identity(items[$0]) == k } }
        if case .string(let d) = e["d"], let i = order.first(where: { digest(items[$0], lists) == d }) { return i }
        return e["c"].asU64 == UInt64(items.count) && free.contains(at) ? at : nil
    }

    static func holds(_ rule: Rule, _ beside: JSONTree, _ was: JSONTree?, _ lists: ManifestJSON.TileLists?) -> Bool {
        switch rule {
        case .drop: false
        case .keep: true
        case .with(let names): was == .string(digest(of: beside, only: Set(names), lists))
        case .besides(let names): was == .string(digest(of: beside, besides: Set(names), lists))
        case .when(let test): test(beside)
        }
    }

    // MARK: Digests

    static func digest(of object: JSONTree, only names: Set<String>, _ lists: ManifestJSON.TileLists? = nil) -> String {
        guard case .object(let m) = object else { return "" }
        return digest(.object(m.filter { names.contains($0.key) }), lists)
    }

    static func digest(of object: JSONTree, besides names: Set<String>, _ lists: ManifestJSON.TileLists? = nil) -> String {
        guard case .object(let m) = object else { return "" }
        return digest(.object(m.filter { !names.contains($0.key) }), lists)
    }

    /// The digest of what `v` says: members in any order, tiles in any order, numbers by value (another writer spells 1 as
    /// 1.0, or 83.33 with 17 digits), identities left out.
    static func digest(_ v: JSONTree, _ lists: ManifestJSON.TileLists? = nil) -> String {
        String(PcraftCodec.digest(canonical(v, lists).bytes).hex.prefix(32))
    }

    private static func canonical(_ v: JSONTree, _ lists: ManifestJSON.TileLists?) -> JSONTree {
        switch v {
        case .object(let members):
            return .object(members.filter { !identities.contains($0.key) && $0.value != .null }.sorted { $0.key < $1.key }.map {
                JSONMember(key: $0.key, value: $0.key == "tiles" ? tiles($0.value, lists) : canonical($0.value, lists))
            })
        case .array(let a): return .array(a.map { canonical($0, lists) })
        case .number(let s):
            // A whole number stays as written: a u64 may not fit a Double.
            guard s.contains(where: { ".eE".contains($0) }), let d = Double(s), d.isFinite else { return v }
            return .number(abs(d) < 0x1p53 && d == d.rounded() ? String(Int64(d)) : "\(d)")
        default: return v
        }
    }

    /// A surface's tile list in tile order, whether it is written out or a placeholder stands for it.
    private static func tiles(_ v: JSONTree, _ lists: ManifestJSON.TileLists?) -> JSONTree {
        if case .string(let s) = v, let l = lists?.list(s) { return list(l) }
        guard case .array(let a) = v else { return canonical(v, lists) }
        return list(a.compactMap { t in
            guard case .string(let hash) = t["hash"], case .number(let x) = t["tx"], case .number(let y) = t["ty"], let tx = Int32(x), let ty = Int32(y)
            else { return nil }
            return TileRef(tx: tx, ty: ty, hash: hash)
        })
    }

    private static func list(_ l: [TileRef]) -> JSONTree {
        .array(l.sorted { ($0.ty, $0.tx) < ($1.ty, $1.tx) }.map { .string("\($0.tx),\($0.ty),\($0.hash)") })
    }

    // MARK: Objects

    /// The tiles and blobs `v` refers to: `{hash, tx, ty}` objects name tiles; any other text that reads as a hash may
    /// name a blob.
    static func references(_ v: JSONTree) -> [(isTile: Bool, hash: String)] {
        var out: [(Bool, String)] = []
        var seen = Set<String>()
        var stack = [v]
        while let t = stack.popLast() {
            switch t {
            case .object(let m):
                if case .string(let h)? = t.get("hash"), t.get("tx") != nil, t.get("ty") != nil {
                    if seen.insert("t" + h).inserted { out.append((true, h)) }
                } else {
                    stack += m.map(\.value)
                }
            case .array(let a): stack += a
            case .string(let s) where Convert.isValidHash(s):
                if seen.insert("b" + s).inserted { out.append((false, s)) }
            default: break
            }
        }
        return out
    }

    static func parse(_ json: [UInt8]) throws(FormatError) -> JSONTree {
        do throws(JSONTree.ParseError) { return try JSONTree.parse(json) } catch { throw .json(error.description) }
    }

    /// The objects that kept JSON refers to, read from the bundle.
    static func objects(_ json: [UInt8], _ fetch: any FormatFetch) throws(FormatError) -> [CarriedObject] {
        var out: [CarriedObject] = []
        for r in references(try parse(json)) {
            if let bytes = try fetch.object(isTile: r.isTile, r.hash) { out.append(CarriedObject(isTile: r.isTile, hash: r.hash, bytes: bytes)) }
        }
        return out
    }
}
