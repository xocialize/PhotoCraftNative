// What a layered file format can't keep of a document, told before anything is written. A file becomes a document's own
// only when nothing is lost; otherwise the save is a copy and the document stays unsaved.
// Port of photocraft-engine (crates/engine-core/src/cmd/file_cmds/paths.rs `holds`, `losses_at`, `ContentsScan`;
// crates/io/src/tiff_layers.rs `keeps_layers`), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// Not counted, as in photocraft: what a PSD bakes into pixels but shows the same (filter layers), and linked files.

import PCDocument
import PCFormat
import PCIOFormats

extension DocumentIO {
    /// What a save of `doc` as a file with the lower-case extension `ext` leaves out, one phrase each: for OpenRaster
    /// the warnings its export gives, for PSD, PSB and layered TIFF the layers they have no block for, and for every
    /// format but `.pcraft`, which keeps everything, a Content Credentials setting that is on. That a flat format
    /// doesn't keep layers goes without saying. `isSRGB` is whether the document's colour profile is sRGB, which
    /// OpenRaster readers assume.
    public static func losses(_ doc: Document, as ext: String, isSRGB: Bool = false) -> [String] {
        var out: [String]
        switch ext {
        case "ora": out = OpenRaster.losses(doc, isSRGB: isSRGB)
        case "psd", "psb", "tif", "tiff": out = photoshopLosses(doc)
        case PcraftFormat.fileExtension: return []
        default: out = []
        }
        if PcraftFormat.contentCredentialsOn(doc) { out.append("the Content Credentials setting") }
        return out
    }

    /// Whether a TIFF of `doc` keeps all of its layers: it has none, or nothing beyond a Background, or its colour mode
    /// is one a layered TIFF holds. A Lab or Multichannel document is written flat.
    public static func tiffKeepsLayers(_ doc: Document) -> Bool {
        doc.layers.isEmpty || !TIFFLayers.wouldWriteLayers(doc) || TIFFLayers.layeredMode(doc)
    }

    /// What Photoshop's layer blocks (a PSD's, or a layered TIFF's) can't keep of `doc`.
    static func photoshopLosses(_ doc: Document) -> [String] {
        var scan = ContentsScan()
        let lost = scan.document(doc, depth: PSDExport.maxNesting)
        var out: [String] = []
        // photocraft's mockup placements are a Displace filter with settings only it knows, kept as they are.
        var mockups = false
        doc.forEachLayer { _, _, l in
            if case .smart(let sm) = l.content, sm.smartFilters.contains(where: { $0.params["__mockupSurface"]?.boolValue == true }) { mockups = true }
        }
        if mockups { out.append("editable surface mockups") }
        out += lost.kept.sorted().map { "\($0) layers" }
        if lost.tooDeep { out.append("smart objects nested more than \(PSDExport.maxNesting) deep") }
        return out
    }

    /// Looks through a document and the native contents of its smart objects, which a PSD holds converted, so they lose
    /// what the document would. Linked files are left alone: they keep their own.
    private struct ContentsScan {
        struct Loss {
            /// The kinds of the layers kept from a newer photocraft (`CarriedAdjustment.label`), written as empty
            /// pixel layers.
            var kept: Set<String> = []
            /// Contents nested deeper than the export converts, which are written as pixels.
            var tooDeep = false

            mutating func add(_ other: Loss) {
                kept.formUnion(other.kept)
                tooDeep = tooDeep || other.tooDeep
            }
        }

        struct Key: Hashable {
            var hash: Int
            var count: Int
            var depth: Int
        }

        /// Contents already looked at: instances share them.
        private var seen: [Key: Loss] = [:]

        mutating func document(_ doc: Document, depth: Int) -> Loss {
            var lost = Loss()
            var contents: [[UInt8]] = []
            doc.forEachLayer { _, _, l in
                switch l.content {
                case .adjustment(.carried(let c)): lost.kept.insert(c.label)
                case .smart(let sm):
                    if case .embedded(_, let bytes) = sm.source, PcraftFormat.isPcraft(bytes) { contents.append(bytes) }
                default: break
                }
            }
            for bytes in contents { lost.add(look(bytes, depth)) }
            return lost
        }

        private mutating func look(_ bytes: [UInt8], _ depth: Int) -> Loss {
            if depth == 0 { return Loss(tooDeep: true) }
            let key = Key(hash: bytes.hashValue, count: bytes.count, depth: depth)
            if let known = seen[key] { return known }
            let lost = read(bytes, depth)
            seen[key] = lost
            return lost
        }

        /// From the manifest; the file is loaded only when it holds smart objects of its own.
        private mutating func read(_ bytes: [UInt8], _ depth: Int) -> Loss {
            guard let manifest = try? PcraftFormat.readManifest(bytes) else { return Loss() }
            var own = Loss(), nested = false
            func walk(_ layers: [LayerM]) {
                for l in layers {
                    switch l.content {
                    case .adjustment(.carried(let c)): own.kept.insert(c.label)
                    case .group(let g): walk(g.children)
                    case .smart(let sm): if case .embedded = sm.source { nested = true }
                    default: break
                    }
                }
            }
            walk(manifest.document.layers)
            guard nested, let doc = try? PcraftFormat.load(bytes) else { return own }
            own.add(document(doc, depth: depth - 1))
            return own
        }
    }
}
