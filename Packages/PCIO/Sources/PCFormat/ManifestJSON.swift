// Manifest ⇄ JSON text, one layer at a time.
//
// Foundation's coders recurse through the whole layer tree, kilobytes of stack per group level,
// and a bundle may nest groups 100 deep. So, as photocraft's `layers_from_json` does for loading,
// each layer is coded on its own with its group children taken out, and the tree is assembled
// as a `JSONTree` by small recursive functions. The text is written in serde_json's pretty style
// (`"key": value`, two-space indent), keys sorted.
// Port of photocraft-format (crates/format/src/store.rs: `read_manifest`, `layers_from_json`,
// `layer_from_json`, `take_array`; `prepare`'s `to_vec_pretty`), MIT OR Apache-2.0, © ArtCraft
// Team and the PhotoCraft contributors.

import Foundation
import PCDocument
import PCFoundation

enum ManifestJSON {
    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }

    // MARK: Tile lists

    static let tileListsKey = CodingUserInfoKey(rawValue: "pcraft.tileLists")!

    /// The surfaces' tile lists of one manifest being encoded (AB-T-0255). A save's manifest is mostly `{hash, tx, ty}`
    /// objects, thousands of them: through `JSONEncoder`, a `JSONTree` and the pretty text, each cost 2–3 KB while the
    /// manifest was built. `SurfaceM` hands its list here instead and encodes a placeholder string, unique to this
    /// encode; `expand` writes the lists in place of their placeholders, as `writePretty` would have.
    final class TileLists: @unchecked Sendable {
        /// Never in a document's own strings: a random UUID per encode.
        let prefix = "pcraft-tiles-\(UUID().uuidString)-"
        private(set) var lists: [[TileRef]] = []

        func placeholder(_ tiles: [TileRef]) -> String {
            lists.append(tiles)
            return prefix + String(lists.count - 1)
        }

        /// The list that `placeholder` stands for.
        func list(_ placeholder: String) -> [TileRef]? {
            guard placeholder.hasPrefix(prefix), let i = Int(placeholder.dropFirst(prefix.count)), lists.indices.contains(i) else { return nil }
            return lists[i]
        }

        /// `text` (pretty, with placeholders) with each placeholder replaced by its list, written in serde_json's
        /// pretty style at the placeholder's indent: `{"hash", "tx", "ty"}` objects, keys sorted. The result is sized
        /// exactly first, so its buffer never regrows (a doubled buffer would stay with the save's manifest).
        func expand(_ text: [UInt8]) -> [UInt8] {
            if lists.isEmpty { return text }
            let quoted = Array(("\"" + prefix).utf8)
            // Where each placeholder is (its quotes included), the indent level of its line, and its list.
            var found: [(range: Range<Int>, level: Int, list: Int)] = []
            var i = 0, lineStart = 0
            let n = text.count, q = quoted.count
            while i < n {
                let b = text[i]
                if b == 0x0A { lineStart = i + 1 }
                if b == 0x22, i + q <= n, text[i ..< i + q].elementsEqual(quoted) {
                    var j = i + q, index = 0
                    while j < n, text[j] >= 0x30, text[j] <= 0x39 {
                        index = index * 10 + Int(text[j] - 0x30)
                        j += 1
                    }
                    if j < n, text[j] == 0x22, index < lists.count {
                        var spaces = 0
                        while lineStart + spaces < n, text[lineStart + spaces] == 0x20 { spaces += 1 }
                        found.append((i ..< j + 1, spaces / 2, index))
                        i = j + 1
                        continue
                    }
                }
                i += 1
            }
            var size = text.count
            for f in found { size += Self.length(lists[f.list], level: f.level) - f.range.count }
            var out: [UInt8] = []
            out.reserveCapacity(size)
            var from = 0
            for f in found {
                out.append(contentsOf: text[from ..< f.range.lowerBound])
                Self.write(lists[f.list], level: f.level, &out)
                from = f.range.upperBound
            }
            out.append(contentsOf: text[from...])
            assert(out.count == size)
            return out
        }

        /// The bytes `write` writes for `tiles` at `level`.
        static func length(_ tiles: [TileRef], level: Int) -> Int {
            if tiles.isEmpty { return 2 }
            let line = { (level: Int) in 1 + 2 * level }
            // "{" and "}" lines, the three members' lines, `"hash": ` + `,`, `"tx": ` + `,`, `"ty": `.
            let fixed = 2 * (line(level + 1) + 1) + 3 * line(level + 2) + 9 + 7 + 6
            var total = 1 + line(level) + 1 + (tiles.count - 1)
            for t in tiles {
                total += fixed + escapedLength(t.hash) + decimalLength(t.tx) + decimalLength(t.ty)
            }
            return total
        }

        /// `JSONTree.writeString`'s output length.
        static func escapedLength(_ s: String) -> Int {
            var n = 2
            for b in s.utf8 {
                switch b {
                case UInt8(ascii: "\""), UInt8(ascii: "\\"), 0x0A, 0x0D, 0x09: n += 2
                case 0 ..< 0x20: n += 6
                default: n += 1
                }
            }
            return n
        }

        static func decimalLength(_ v: Int32) -> Int {
            var m = v.magnitude, n = v < 0 ? 2 : 1
            while m >= 10 {
                m /= 10
                n += 1
            }
            return n
        }

        /// One tile list as the value of a member at `level`, as `JSONTree.render` writes an array of objects.
        static func write(_ tiles: [TileRef], level: Int, _ out: inout [UInt8]) {
            if tiles.isEmpty {
                out += [UInt8(ascii: "["), UInt8(ascii: "]")]
                return
            }
            func newline(_ level: Int) {
                out.append(0x0A)
                out.append(contentsOf: repeatElement(0x20, count: 2 * level))
            }
            func member(_ key: StaticString, _ last: Bool, _ value: (inout [UInt8]) -> Void) {
                newline(level + 2)
                out.append(UInt8(ascii: "\""))
                key.withUTF8Buffer { out.append(contentsOf: $0) }
                out += [UInt8(ascii: "\""), UInt8(ascii: ":"), 0x20]
                value(&out)
                if !last { out.append(UInt8(ascii: ",")) }
            }
            out.append(UInt8(ascii: "["))
            for (k, t) in tiles.enumerated() {
                if k > 0 { out.append(UInt8(ascii: ",")) }
                newline(level + 1)
                out.append(UInt8(ascii: "{"))
                member("hash", false) { JSONTree.writeString(t.hash, &$0) }
                member("tx", false) { $0.append(contentsOf: String(t.tx).utf8) }
                member("ty", true) { $0.append(contentsOf: String(t.ty).utf8) }
                newline(level + 1)
                out.append(UInt8(ascii: "}"))
            }
            newline(level)
            out.append(UInt8(ascii: "]"))
        }
    }

    static func tree<T: Encodable>(_ value: T, _ e: JSONEncoder) throws(FormatError) -> JSONTree {
        let data: Data
        do { data = try e.encode(value) } catch { throw .json(FormatError.jsonMessage(error)) }
        do throws(JSONTree.ParseError) { return try JSONTree.parse([UInt8](data)) } catch { throw .json(error.description) }
    }

    /// The manifest as pretty JSON text.
    static func encode(_ m: Manifest) throws(FormatError) -> [UInt8] {
        let e = encoder()
        let lists = TileLists()
        e.userInfo[tileListsKey] = lists
        var shallow = m
        shallow.document.layers = []
        var t = try tree(shallow, e)
        if let c = m.document.carried {
            var d = t["document"]
            Carry.merge(try Carry.parse(c), into: &d, path: "document", lists: lists)
            t["document"] = d
        }
        var layers: [JSONTree] = []
        layers.reserveCapacity(m.document.layers.count)
        for l in m.document.layers { layers.append(try layerTree(l, canvas: m.document.size, e, lists)) }
        t["document"]["layers"] = .array(layers)
        var out: [UInt8] = []
        t.writePretty(&out, indent: 0)
        return lists.expand(out)
    }

    static func layerTree(_ l: LayerM, canvas: PixelSize, _ e: JSONEncoder, _ lists: TileLists?) throws(FormatError) -> JSONTree {
        // Children first, from this small frame.
        var kids: [JSONTree] = []
        if case .group(let g) = l.content {
            kids.reserveCapacity(g.children.count)
            for c in g.children { kids.append(try layerTree(c, canvas: canvas, e, lists)) }
        }
        return try layerTreeWith(l, kids, canvas: canvas, e, lists)
    }

    /// One layer, given its already converted group children.
    @inline(never)
    static func layerTreeWith(_ l: LayerM, _ kids: [JSONTree], canvas: PixelSize, _ e: JSONEncoder, _ lists: TileLists?) throws(FormatError) -> JSONTree {
        var t = try ownTree(l, canvas: canvas, e)
        if let c = l.carried { Carry.merge(try Carry.parse(c), into: &t, path: "layer", lists: lists) }
        if case .group = l.content { t["content"]["children"] = .array(kids) }
        return t
    }

    /// One layer without its children and without what only `carried` holds.
    static func ownTree(_ l: LayerM, canvas: PixelSize, _ e: JSONEncoder) throws(FormatError) -> JSONTree {
        var shallow = l
        if case .group(var g) = shallow.content {
            g.children = []
            shallow.content = .group(g)
        }
        guard case .adjustment(let a) = l.content else { return try tree(shallow, e) }
        let content: JSONTree?
        if case .carried(let c) = a {
            // Kept as its file wrote it, so it goes in as that text: `Codable` would only write it approximately.
            let kept = try Carry.parse(c.json)
            content = c.form == .content ? kept : .object([JSONMember(key: "adjustment", value: kept), JSONMember(key: "kind", value: .string("adjustment"))])
        } else {
            content = try PhotocraftForm.content(a, canvas: canvas, e)
        }
        guard let content else { return try tree(shallow, e) }
        shallow.content = .adjustment(.invert)
        var t = try tree(shallow, e)
        t["content"] = content
        return t
    }

    /// Decodes a (migrated) manifest tree.
    static func decode(_ tree: JSONTree) throws(FormatError) -> Manifest {
        var t = tree
        let layers = take(&t, "document", "layers")
        var m: Manifest = try decodeValue(t)
        let (e, lists) = readingEncoder()
        m.document.carried = Carry.residue(t["document"], beyond: try Self.tree(m.document, e), path: "document", lists: lists)?.bytes
        m.document.layers = try layersFrom(layers, canvas: m.document.size)
        return m
    }

    /// An encoder to compare what was decoded with the file, tile lists kept out of the JSON as in a save.
    private static func readingEncoder() -> (JSONEncoder, TileLists) {
        let e = encoder(), lists = TileLists()
        e.userInfo[tileListsKey] = lists
        return (e, lists)
    }

    static func decodeValue<T: Decodable>(_ t: JSONTree) throws(FormatError) -> T {
        do {
            return try JSONDecoder().decode(T.self, from: Data(t.bytes))
        } catch {
            throw .json(FormatError.jsonMessage(error))
        }
    }

    /// Decodes layers one at a time, group children first.
    static func layersFrom(_ values: [JSONTree], canvas: PixelSize) throws(FormatError) -> [LayerM] {
        var out: [LayerM] = []
        out.reserveCapacity(values.count)
        for v in values {
            var v = v
            // Only a group's children are layers to this build: another kind's stay in the JSON it is kept as.
            let children = v["content"]["kind"] == .string("group") ? try layersFrom(take(&v, "content", "children"), canvas: canvas) : []
            out.append(try layerFrom(v, children, canvas: canvas))
        }
        return out
    }

    /// One layer without its children (out of line, so its large locals stay off the recursion).
    @inline(never)
    static func layerFrom(_ v: JSONTree, _ children: [LayerM], canvas: PixelSize) throws(FormatError) -> LayerM {
        var known = v, file = v
        var read = try PhotocraftForm.adjustment(v["content"], canvas: canvas)
        if read == nil { read = unknownContent(v["content"]).map(Adjustment.carried) }
        if read != nil { known["content"] = .object([JSONMember(key: "kind", value: .string("adjustment")), JSONMember(key: "adjustment", value: .string("Invert"))]) }
        var layer: LayerM = try decodeValue(known)
        if let read { layer.content = .adjustment(read) }
        let (e, lists) = readingEncoder()
        let own = try ownTree(layer, canvas: canvas, e)
        // Up to 0.21.0 this port wrote these layers in a form of its own: nothing in it is photocraft's to keep.
        if read == nil, case .adjustment(let a) = layer.content, try PhotocraftForm.content(a, canvas: canvas, e) != nil { file["content"] = own["content"] }
        layer.carried = Carry.residue(file, beyond: own, path: "layer", lists: lists)?.bytes
        if case .group(var g) = layer.content {
            g.children = children
            layer.content = .group(g)
        }
        return layer
    }

    /// A layer's content when it is of a kind this build has no model for: a content `kind` or an adjustment that a newer
    /// photocraft added without raising the format version. Anything else, damaged or not, is for the decoder.
    static func unknownContent(_ content: JSONTree) -> CarriedAdjustment? {
        guard case .string(let kind)? = content.get("kind") else { return nil }
        if !ContentM.kinds.contains(kind) {
            var name = kind
            if kind == "filter", case .string(let command)? = content["filter"].get("command") { name = command }
            return CarriedAdjustment(form: .content, kind: name, json: content.bytes)
        }
        guard kind == "adjustment", let a = content.get("adjustment") else { return nil }
        let tag: String
        switch a {
        case .string(let s): tag = s
        case .object(let m) where m.count == 1: tag = m[0].key
        default: return nil
        }
        return Adjustment.tags.contains(tag) ? nil : CarriedAdjustment(form: .adjustment, kind: tag, json: a.bytes)
    }

    /// Takes the array at `a`/`b` out of `v`, leaving an empty one (nothing if absent or not an
    /// array).
    static func take(_ v: inout JSONTree, _ a: String, _ b: String) -> [JSONTree] {
        guard case .array(let arr) = v[a][b] else { return [] }
        v[a][b] = .array([])
        return arr
    }
}
