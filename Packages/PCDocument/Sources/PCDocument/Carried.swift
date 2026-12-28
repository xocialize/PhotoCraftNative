// What a `.pcraft` file holds that this version has no model for, kept so that a save writes it back. photocraft adds
// members, adjustments and layer kinds without raising its format version, so a file gives no warning that it holds
// one. PCFormat finds them while it loads a manifest and puts them back while it writes one; everything here is opaque
// to the rest of the engine.

import Foundation

/// A tile or blob that only carried JSON refers to, as it is stored: named by the hash of its bytes.
public struct CarriedObject: Hashable, Sendable {
    public var isTile: Bool
    /// The hex BLAKE3 hash of `bytes`, which is the object's name in the bundle.
    public var hash: String
    public var bytes: [UInt8]

    public init(isTile: Bool, hash: String, bytes: [UInt8]) { self.isTile = isTile; self.hash = hash; self.bytes = bytes }

    /// The hash names the bytes, so they are never compared or hashed themselves.
    public static func == (a: CarriedObject, b: CarriedObject) -> Bool { a.isTile == b.isTile && a.hash == b.hash }

    public func hash(into h: inout Hasher) {
        h.combine(isTile)
        h.combine(hash)
    }
}

/// The members of one layer, or of the document around its layers, that this version has no model for.
public struct CarriedMembers: Hashable, Sendable {
    /// Where each member stood, its value, and what it depends on: JSON text in PCFormat's own shape (`Carry`).
    public var json: [UInt8]
    public var objects: [CarriedObject]

    public init(json: [UInt8], objects: [CarriedObject] = []) { self.json = json; self.objects = objects }
}

/// An adjustment, filter or other layer this version can't draw, kept as its file wrote it (`Adjustment.carried`). It
/// changes nothing beneath it, can't be edited, and is written back unchanged by a `.pcraft` save.
public struct CarriedAdjustment: Hashable, Sendable {
    /// Which part of the layer `json` is.
    public enum Form: Hashable, Sendable {
        /// The value of an adjustment layer's `adjustment` member: serde's `{"Kind": {…}}`, or `"Kind"`.
        case adjustment
        /// The layer's whole `content` object, of a `kind` this version doesn't know.
        case content
    }

    public var form: Form
    /// What the file calls it: the adjustment's tag (`ClarityDehaze`), a filter layer's command
    /// (`filter.blur.surfaceBlur`), or the content's `kind`.
    public var kind: String
    /// The JSON text, numbers as they were written.
    public var json: [UInt8]
    public var objects: [CarriedObject]

    public init(form: Form, kind: String, json: [UInt8], objects: [CarriedObject] = []) {
        self.form = form; self.kind = kind; self.json = json; self.objects = objects
    }

    /// The name to show: photocraft's for the kinds known here, else `kind`'s last part in words ("Surface Blur").
    public var label: String {
        switch kind {
        case "ClarityDehaze": return "Clarity and Dehaze"
        case "RawDevelop": return "RAW Develop"
        default: break
        }
        var out = ""
        for c in kind.split(separator: ".").last.map(String.init) ?? kind {
            if c == "_" || c == "-" { out.append(" "); continue }
            if c.isUppercase, let last = out.last, last != " " { out.append(" ") }
            out.append(out.isEmpty || out.last == " " ? Character(c.uppercased()) : c)
        }
        return out.isEmpty ? "Adjustment" : out
    }
}

extension Decoder {
    /// The members of this object whose names are none of `known`'s, by name; nulls are left out.
    func members<K: CodingKey & CaseIterable>(besides known: K.Type) throws -> [String: JSONValue] {
        let c = try container(keyedBy: TagKey.self)
        var out: [String: JSONValue] = [:]
        for key in c.allKeys where K(stringValue: key.stringValue) == nil {
            let v = try c.decode(JSONValue.self, forKey: key)
            if v != .null { out[key.stringValue] = v }
        }
        return out
    }
}

extension Encoder {
    func encodeMembers(_ members: [String: JSONValue]) throws {
        if members.isEmpty { return }
        var c = container(keyedBy: TagKey.self)
        for (k, v) in members { try c.encode(v, forKey: TagKey(k)) }
    }
}
