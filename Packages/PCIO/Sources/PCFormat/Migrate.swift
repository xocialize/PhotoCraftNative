// Manifest migrations. Each step upgrades the raw JSON from version `n` to `n + 1`, so old
// bundles keep loading as the schema evolves.
// Port of photocraft-format (crates/format/src/migrate.rs), MIT OR Apache-2.0, © ArtCraft Team
// and the PhotoCraft contributors.

enum Migrate {
    typealias Step = @Sendable (inout JSONTree) throws(FormatError) -> Void

    /// `steps[i]` upgrades version `i + 1` to `i + 2`. Empty while version 1 is the only version, as photocraft's are:
    /// a step is added here when photocraft adds one, ported from it.
    static let steps: [Step] = []

    /// The mark every PhotoCraftNative writer has put in `generator` since its first release.
    static let nativeGeneratorMark = "(PhotoCraftNative PCFormat)"

    /// PhotoCraftNative up to 0.16.0 wrote 2 (a ZIP64 single file) and 3 (a filter adjustment layer) in photocraft's
    /// number space (AB-D-0137, AB-D-0142). Neither changed the schema, so such a manifest is a version 1 one, with
    /// the filter layer named in `x-xocialize.requires` where it said 3. Only a manifest written by this port is read
    /// so: the same number from photocraft is its own, newer format (AB-D-0304). Returns the version found, or nil.
    static func legacyNative(_ v: inout JSONTree) -> UInt32? {
        guard let raw = v.get("format_version")?.asU64, raw == UInt64(pcraftZip64FormatVersion) || raw == UInt64(pcraftFilterFormatVersion),
              case .string(let generator)? = v.get("generator"), generator.contains(nativeGeneratorMark) else { return nil }
        v["format_version"] = .number(String(pcraftPhotocraftFormatVersion))
        if raw == UInt64(pcraftFilterFormatVersion), v.get(Manifest.requiresKey) == nil {
            v[Manifest.requiresKey] = .array([.string(Manifest.filterAdjustmentFeature)])
        }
        return UInt32(raw)
    }

    /// Refuses a manifest that names something in `x-xocialize.requires` this build does not understand.
    static func checkRequires(_ v: JSONTree) throws(FormatError) {
        guard let member = v.get(Manifest.requiresKey) else { return }
        guard case .array(let names) = member else { throw .corrupt("`\(Manifest.requiresKey)` is not a list") }
        for name in names {
            guard case .string(let s) = name else { throw .corrupt("`\(Manifest.requiresKey)` holds a value that is not a name") }
            if !Manifest.knownFeatures.contains(s) {
                throw .unsupported("this document needs `\(s)`, which this version does not read; it was written by a newer version")
            }
        }
    }

    /// Upgrades `v` in place to `target` using `steps`; returns the version found.
    @discardableResult
    static func migrateWith(_ v: inout JSONTree, _ steps: [Step], target: UInt32) throws(FormatError) -> UInt32 {
        guard let raw = v.get("format_version")?.asU64 else { throw .corrupt("manifest has no format_version") }
        guard let found = UInt32(exactly: raw) else { throw .corrupt("format_version out of range") }
        if found == 0 { throw .corrupt("format_version 0 is invalid") }
        if found > target { throw .tooNew(found: found, supported: target) }
        var ver = found
        while ver < target {
            let i = Int(ver) - 1
            guard i < steps.count else { throw .unsupported("no migration from format \(ver)") }
            try steps[i](&v)
            v["format_version"] = .number(String(ver + 1))
            ver += 1
        }
        return found
    }

    /// The version found: for a legacy native manifest the number it said (2 or 3).
    @discardableResult
    static func migrate(_ v: inout JSONTree) throws(FormatError) -> UInt32 {
        let legacy = legacyNative(&v)
        let found = try migrateWith(&v, steps, target: pcraftFormatVersion)
        try checkRequires(v)
        return legacy ?? found
    }
}
