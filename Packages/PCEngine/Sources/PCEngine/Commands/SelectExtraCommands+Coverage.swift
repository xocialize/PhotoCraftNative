// `select.fromCoverage` (AB-T-0686): the selection from coverage a host worked out itself, such as a shape it
// rasterised or an object it traced. photocraft has no such command: its own tools all select inside the engine. It
// is a command, with the coverage in its params, so it is journaled and a script or a recorded action can run it.

import Foundation
import PCDocument
import PCFoundation
import PCPaint
import PCPlatform

extension SelectExtraCommands {
    public static let fromCoverage = "select.fromCoverage"

    static func registerCoverage(into r: inout CommandRegistry) {
        r.add(CommandSpec(fromCoverage, "Select from Coverage",
                          params: #"{"data":base64 image|null (its gray is the coverage, times its alpha when it has one; null = no coverage),"origin":[x,y]=[0,0] (where the image's top left sits on the canvas),"mode":"replace|add|subtract|intersect"="replace","label":str="Select" (the history step's name)} → {selected}"#,
                          module: m, enabled: hasDoc, run: selectFromCoverage))
    }

    static func selectFromCoverage(_ s: Session, _ p: JSONValue) throws -> JSONValue {
        let cmd = fromCoverage
        var shape = Surface(format: .gray8)
        // `data` must be there, if only as null: a call with no params (a command palette's) must not deselect.
        guard let given = p["data"] else { throw EngineError.bad(cmd, "give `data` (a base64 image, or null for no coverage)") }
        if given != .null, let d = Optional(given) {
            guard let text = d.stringValue else { throw EngineError.bad(cmd, "`data` must be a base64 string") }
            guard let bytes = Base64.decode(text) else { throw EngineError.bad(cmd, "`data` is not valid base64") }
            let origin = p["origin"]?.arrayValue?.compactMap(\.doubleValue) ?? [0, 0]
            guard origin.count == 2, origin.allSatisfy({ $0.isFinite && abs($0) < 1e9 && $0 == $0.rounded() }) else {
                throw EngineError.bad(cmd, "`origin` must be two whole numbers of pixels")
            }
            guard let canvas = s.active?.doc.bounds else { throw EngineError.noDocument }
            shape = try coverageSurface(cmd, Data(bytes), x: Int(origin[0]), y: Int(origin[1]), within: canvas)
        }
        let mode = SelectionMath.Mode.parse(p["mode"]?.stringValue ?? "replace")
        let selected = try s.edit(p["label"]?.stringValue ?? "Select") { doc, _ -> Bool in
            let area = doc.bounds
            doc.selection = SelectionMath.combine(doc.selection, SelectionMath.mask(from: shape, area), area, mode)
            return doc.selection != nil
        }
        return ["selected": .bool(selected)]
    }

    /// The image in `data` as 8-bit coverage, its top left at (`x`, `y`), kept to `canvas`. The image is untrusted
    /// input: it is decoded within the decode limits.
    static func coverageSurface(_ cmd: String, _ data: Data, x: Int, y: Int, within canvas: PixelRect) throws -> Surface {
        let image: DecodedImage
        do { image = try ImageCodecs.decode(data, options: DecodeOptions()) } catch { throw EngineError.bad(cmd, "`data` is not an image this build reads: \(error)") }
        let (w, h) = (image.raster.width, image.raster.height)
        var shape = Surface(format: .gray8)
        let placed = PixelRect(x0: Int32(clamping: x), y0: Int32(clamping: y), x1: Int32(clamping: x + w), y1: Int32(clamping: y + h))
        let area = placed.intersect(canvas)
        if area.isEmpty { return shape }
        let source = image.surface
        let gray = source.format.mode == .grayscale
        // A row at a time: the image may be the canvas's size.
        for row in area.y0 ..< area.y1 {
            let line = PixelRect(x0: area.x0, y0: row, x1: area.x1, y1: row + 1)
            let px = source.readRGBA(PixelRect(x0: area.x0 - placed.x0, y0: row - placed.y0, x1: area.x1 - placed.x0, y1: row - placed.y0 + 1))
            let values = px.map { q -> Float in (gray ? q.x : 0.299 * q.x + 0.587 * q.y + 0.114 * q.z) * q.w }
            shape.writeRegion(line, values)
        }
        shape.prune()
        return shape
    }
}

extension SelectExtraCommands {
    /// `select.fromCoverage`'s params for `coverage` (any surface: its coverage is read as a selection's is) on a
    /// canvas: the part on the canvas as a gray PNG with its place. For a host that runs commands its own way.
    public static func fromCoverageParams(_ coverage: Surface, within canvas: PixelRect, mode: SelectionMath.Mode = .replace,
                                          label: String = "Select") throws -> JSONValue {
        // No coverage on the canvas is said outright, as a null: the command refuses params without `data`.
        var params: [String: JSONValue] = ["data": .null, "mode": .string(mode.rawValue), "label": .string(label)]
        let area = coverage.contentBounds.intersect(canvas)
        guard !area.isEmpty else { return .object(params) }
        var gray = Surface(format: .gray8)
        gray.writeRegion(area, coverage.coverage(area))
        gray.prune()
        let b = gray.contentBounds
        guard !b.isEmpty else { return .object(params) }
        let png: Data
        do { png = try ImageCodecs.encode(gray, rect: b, as: .png) } catch { throw EngineError.other("\(error)") }
        params["data"] = .string(Base64.encode([UInt8](png)))
        params["origin"] = [.int(Int(b.x0)), .int(Int(b.y0))]
        return .object(params)
    }
}

extension Session {
    /// Sets the selection from `coverage` (any surface: its coverage is read as a selection's is), combined with the
    /// current one by `mode`, as one history step named `label`. It runs `select.fromCoverage`, so it is journaled.
    /// True when something is selected afterwards.
    @discardableResult
    public func select(coverage: Surface, mode: SelectionMath.Mode = .replace, label: String = "Select") throws -> Bool {
        guard let canvas = active?.doc.bounds else { throw EngineError.noDocument }
        let params = try SelectExtraCommands.fromCoverageParams(coverage, within: canvas, mode: mode, label: label)
        return try execute(SelectExtraCommands.fromCoverage, params)["selected"]?.boolValue ?? false
    }
}
