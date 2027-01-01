// Port of photocraft's crates/engine-core/src/cmd/before_image_cmds.rs (`document.before`, `document.openBefore`, #28251),
// MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors. The image itself is `BeforeImage`.

import PCDocument
import PCFoundation

enum BeforeImageCommands: CommandModule {
    static let name = "before_image_cmds"
    static let m = name

    static let read = "document.before"
    static let open = "document.openBefore"

    /// The `x` and `y` params, both or neither.
    static func point(_ p: JSONValue) throws -> (Int32, Int32)? {
        switch (try Params.i32(read, p, "x"), try Params.i32(read, p, "y")) {
        case let (x?, y?): (x, y)
        case (nil, nil): nil
        default: throw EngineError.bad(read, "`x` and `y` go together")
        }
    }

    static func describe(_ s: Session, _ p: JSONValue) throws -> JSONValue {
        let at = try point(p)
        let before = try s.beforeImage().document()
        var out: JSONValue = ["width": .int(before.size.width), "height": .int(before.size.height), "resolution": .float(before.resolutionDpi),
                              "mode": .string(Inspect.modeName(before.mode)), "depth": .int(before.depth.bits), "layers": .int(before.layers.count)]
        if let (x, y) = at {
            let px = try s.services.renderer.pixel(before, x: x, y: y)
            out = out.setting("pixel", .array([.float(px.x), .float(px.y), .float(px.z), .float(px.w)]))
        }
        return out
    }

    static func openBefore(_ s: Session) throws -> JSONValue {
        var doc = try s.beforeImage().document()
        doc.id = .fresh()
        doc.name = "\(doc.name) before"
        doc.reassignLayerIds()
        let name = doc.name
        return ["document": .int(s.addUnsavedDocument(doc)), "name": .string(name)]
    }

    static func register(into r: inout CommandRegistry) {
        r.add(CommandSpec(read, "Read Before Image",
                          params: #"{"x":i32?,"y":i32?} → {width,height,resolution,mode,depth,layers,pixel?}: the document as it was opened or created, turned, resized and cropped along with the canvas; `pixel` is its composite at (x, y)"#,
                          module: m, journal: false, enabled: Pre.hasDoc, run: describe))
        r.add(CommandSpec(open, "New Document from Before Image",
                          params: #"{} → {document,name}: the image `document.before` describes as a new untitled document, to render or export"#,
                          module: m, enabled: Pre.hasDoc) { s, _ in try openBefore(s) })
    }
}
