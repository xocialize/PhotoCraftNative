// Filter and Light layers in photocraft's form (AB-D-0304, `PhotocraftForm`): what a save writes, what photocraft's own
// layers read as, and that nothing photocraft wrote changes until its settings do. The ranges and defaults are
// photocraft-engine's (crates/engine-core/src/filters.rs `params_for`, crates/doc/src/adjust.rs `GRAIN_DEFAULTS`), MIT OR
// Apache-2.0, © ArtCraft Team and the PhotoCraft contributors. photocraft itself opens these in `PhotocraftCarryOracle`.

import Foundation
@testable import PCFormat
import PCDocument
import PCFoundation
import Testing

@Suite struct PhotocraftFormTests {
    typealias J = [String: Any]
    typealias U = UnknownContentTests

    static func filter(_ command: String, _ params: Any) -> J { ["kind": "filter", "filter": ["command": command, "params": params] as J] }
    static func adjustment(_ tag: String, _ v: Any) -> J { ["kind": "adjustment", "adjustment": [tag: v]] }

    /// The adjustment that a layer with `content` opens as.
    static func read(_ content: J) throws -> Adjustment {
        guard case .adjustment(let a) = try U.layer(try load(try U.file([("New", content, "")])), "New").content else { throw FormatError.corrupt("not an adjustment") }
        return a
    }

    static func light(_ b: Adjustment.BrightnessContrast) -> Document {
        var d = richDoc(.rgb, .u8)
        d.layers.append(Layer(name: "Light", content: .adjustment(.brightnessContrast(b))))
        return d
    }

    // MARK: Written

    @Test func oursAreWrittenInPhotocraftsForm() throws {
        let d = FilterAdjustmentFormatTests.doc()
        func content(_ name: String) throws -> NSDictionary? { try U.saved(d, name)["content"] as? NSDictionary }
        #expect(try content("Gaussian") == Self.filter("filter.blur.gaussianBlur", ["radius": 7.25]) as NSDictionary)
        #expect(try content("Motion") == Self.filter("filter.blur.motionBlur", ["angle": -45, "distance": 120]) as NSDictionary)
        #expect(try content("Sharpen") == Self.filter("filter.sharpen.unsharpMask", ["amount": 120, "radius": 0.6, "threshold": 3]) as NSDictionary)
        #expect(try content("High Pass") == Self.filter("filter.other.highPass", ["radius": 2.5]) as NSDictionary)
        #expect(try content("Surface") == Self.filter("filter.blur.surfaceBlur", ["radius": 7, "threshold": 15.5]) as NSDictionary)
        #expect(try content("Noise") == Self.filter("filter.noise.addNoise", ["amount": 83.33, "distribution": "gaussian", "monochromatic": true, "seed": 12, "x-xocialize.amount": 250] as J) as NSDictionary)
        let grain = try #require((content("Grain")?["adjustment"] as? J)?["Grain"] as? J)
        #expect(Set(grain.keys) == ["amount", "size", "roughness", "seed", "x-xocialize.grain"])
        // The seed's bits, as photocraft's signed number; the exact settings beside it.
        #expect(grain["seed"] as? Int == Int(Int32(bitPattern: 0xfeed_beef)) && grain["roughness"] as? Double == 20)
        #expect(grain["x-xocialize.grain"] as? NSDictionary == ["amount": 40, "size": 3.5, "roughness": 20, "seed": 0xfeed_beef] as NSDictionary)

        let b = Adjustment.BrightnessContrast(contrast: 20, mode: .light, exposure: 1.5, whites: -10, blacks: 5, highlights: -30, shadows: 40)
        let l = Self.light(b)
        #expect(try U.saved(l, "Light")["content"] as? NSDictionary
            == Self.adjustment("Light", ["exposure": 1.5, "contrast": 20, "highlights": -30, "shadows": 40, "whites": -10, "blacks": 5]) as NSDictionary)
        #expect(try load(try save(l)) == l)
        // The Brightness of the other two modes, which Light ignores, is still there when the layer goes back to one.
        var held = b
        held.brightness = 33
        let h = Self.light(held)
        #expect(try load(try save(h)) == h)
        // Those two are photocraft's Brightness/Contrast, as before.
        for mode in [Adjustment.BrightnessContrast.Mode.legacy, .modern] {
            let d = Self.light(.init(brightness: 12, contrast: -8, mode: mode))
            #expect(try U.saved(d, "Light")["content"] as? NSDictionary
                == Self.adjustment("BrightnessContrast", ["brightness": 12, "contrast": -8, "legacy": mode == .legacy] as J) as NSDictionary)
            #expect(try load(try save(d)) == d)
        }
    }

    /// Another writer's spelling of a number isn't a change; another number is.
    @Test func numbersCompareByValue() {
        func digest(_ n: String) -> String { Carry.digest(.object([JSONMember(key: "v", value: .number(n))])) }
        for (a, b) in [("1", "1.0"), ("83.33", "83.329999999999998"), ("250", "2.5e2"), ("0", "-0.0")] { #expect(digest(a) == digest(b), "\(a) \(b)") }
        for (a, b) in [("1", "1.5"), ("83.33", "83.34"), ("18446744073709551615", "18446744073709551614"), ("1", "-1.0")] {
            #expect(digest(a) != digest(b), "\(a) \(b)")
        }
    }

    @Test func addNoiseComesBackExactly() throws {
        var d = richDoc(.rgb, .u8)
        for gaussian in [false, true] {
            for amount: Float in [0.1, 0.33, 10, 12.5, 33.3, 100.01, 400] {
                d.layers = [Layer(name: "Noise", content: .adjustment(.filter(.addNoise(.init(amount: amount, gaussian: gaussian, seed: 7)))))]
                #expect(try load(try save(d)) == d, "\(amount) \(gaussian)")
            }
        }
        // Halves need no exact Amount beside them.
        d.layers = [Layer(name: "Noise", content: .adjustment(.filter(.addNoise(.init(amount: 25)))))]
        #expect(try !Format2Tests.manifestText(try save(d)).contains("x-xocialize"))
    }

    /// Every setting comes back exactly, on any canvas, whatever photocraft's scale can hold of it.
    @Test func grainComesBackExactly() throws {
        for (w, h) in [(1, 1), (64, 48), (1920, 1080), (8000, 6000)] {
            for g in [FilterAdjustment.Grain(), .init(amount: 100, size: 20, roughness: 100, seed: .max), .init(amount: 0, size: 0.5, roughness: 0), .init(amount: 33.3, size: 1.7, roughness: 12.5, seed: 1 << 31)] {
                var d = Document(name: "g", size: PixelSize(width: w, height: h), mode: .rgb, depth: .u8)
                d.layers = [Layer(name: "Grain", content: .adjustment(.filter(.grain(g))))]
                #expect(try load(try save(d)) == d, "\(w)×\(h) \(g)")
                let p = PhotocraftForm.nearest(g, d.size)
                #expect((0...100).contains(p.amount) && (0...100).contains(p.size) && p.roughness == g.roughness)
            }
        }
    }

    /// Where photocraft's scale holds a grain, it has the same cells and the same strength at mid grey.
    @Test func grainKeepsItsLookWherePhotocraftsScaleHoldsIt() throws {
        let canvas = PixelSize(width: 6000, height: 4000)
        for g in [FilterAdjustment.Grain(amount: 25, size: 1.5, roughness: 50), .init(amount: 10, size: 2.5, roughness: 0), .init(amount: 30, size: 1, roughness: 100)] {
            let p = PhotocraftForm.nearest(g, canvas)
            #expect(abs(1 + p.size / 100 * 4000 / 1900 - g.size) < 0.001, "\(p)")
            let ours = g.amount * PhotocraftForm.spread(g), theirs = p.amount * PhotocraftForm.spread(size: p.size, roughness: p.roughness, 4000)
            #expect(abs(ours - theirs) < 0.01, "\(ours) \(theirs)")
            // Read back without the exact settings (photocraft drops them), it is the same grain to a slider's step.
            let back = PhotocraftForm.grain(p, canvas)
            #expect(abs(back.amount - g.amount) <= 0.15 && abs(back.size - g.size) <= 0.01 && back.roughness == g.roughness && back.seed == g.seed, "\(back)")
        }
    }

    /// The exact settings count only while photocraft's beside them are the ones they give: another program changed Grain.
    @Test func grainChangedElsewhereIsReadFromPhotocraftsSettings() throws {
        let d = FilterAdjustmentFormatTests.doc()
        let changed = try withManifest(try save(d)) { m in
            var doc = m["document"] as! J
            U.change(&doc, "Grain") { l in
                var c = l["content"] as! J, a = c["adjustment"] as! J, g = a["Grain"] as! J
                g["roughness"] = 75
                a["Grain"] = g
                c["adjustment"] = a
                l["content"] = c
            }
            m["document"] = doc
        }
        guard case .adjustment(.filter(.grain(let g))) = try U.layer(try load(changed), "Grain").content else { Issue.record("grain"); return }
        #expect(g.roughness == 75 && g.seed == 0xfeed_beef)
    }

    // MARK: Read

    @Test func photocraftsFilterLayersOpenAsOurs() throws {
        typealias F = FilterAdjustment
        let blur = "filter.blur.gaussianBlur", motion = "filter.blur.motionBlur", noise = "filter.noise.addNoise"
        let sharpen = "filter.sharpen.unsharpMask", pass = "filter.other.highPass", surface = "filter.blur.surfaceBlur"
        let cases: [(String, Any, F)] = [
            (blur, ["radius": 5], .gaussianBlur(.init(radius: 5))),
            (blur, NSNull(), .gaussianBlur(.init(radius: 1))),
            (blur, ["radius": "wide"], .gaussianBlur(.init(radius: 1))),
            (blur, ["radius": 1e9], .gaussianBlur(.init(radius: 1000))),
            (blur, ["radius": 0], .gaussianBlur(.init(radius: 0.1))),
            (motion, [:] as J, .motionBlur(.init(angle: 0, distance: 10))),
            (sharpen, [:] as J, .unsharpMask(.init(amount: 50, radius: 1, threshold: 0))),
            (sharpen, ["amount": 1, "radius": 1001, "threshold": -5], .unsharpMask(.init(amount: 1, radius: 1000, threshold: 0))),
            (pass, NSNull(), .highPass(.init(radius: 10))),
            (pass, ["radius": 0.3], .highPass(.init(radius: 0.3))),
            (surface, [:] as J, .surfaceBlur(.init(radius: 5, threshold: 15))),
            (surface, ["radius": 500, "threshold": 1], .surfaceBlur(.init(radius: 100, threshold: 2))),
            (motion, ["angle": 135, "distance": 40.5], .motionBlur(.init(angle: -45, distance: 40.5))),
            (motion, ["angle": -350, "distance": 0], .motionBlur(.init(angle: 10, distance: 1))),
            (motion, ["angle": 90], .motionBlur(.init(angle: 90, distance: 10))),
            (motion, ["angle": -180], .motionBlur(.init(angle: 0, distance: 10))),
            (noise, [:] as J, .addNoise(.init(amount: 25))),
            (noise, ["amount": 500, "distribution": "gaussian", "monochromatic": true, "seed": 4_294_967_295] as J, .addNoise(.init(amount: 400, gaussian: true, monochromatic: true, seed: .max))),
            (noise, ["amount": 3, "distribution": "uniform", "monochromatic": 1, "seed": -1] as J, .addNoise(.init(amount: 6, seed: .max))),
            (noise, ["amount": 10, "distribution": "gaussian", "x-xocialize.amount": 30.004] as J, .addNoise(.init(amount: 30.004, gaussian: true))),
            // Changed elsewhere since: the exact Amount no longer counts.
            (noise, ["amount": 11, "distribution": "gaussian", "x-xocialize.amount": 30.004] as J, .addNoise(.init(amount: 33, gaussian: true))),
        ]
        for (command, params, want) in cases { #expect(try Self.read(Self.filter(command, params)) == .filter(want), "\(command) \(params)") }
    }

    @Test func photocraftsGrainAndLightOpenAsOurs() throws {
        #expect(try Self.read(Self.adjustment("Light", ["exposure": -1, "contrast": 100, "highlights": 1, "shadows": 2, "whites": 3, "blacks": 4]))
            == .brightnessContrast(.init(contrast: 100, mode: .light, exposure: -1, whites: 3, blacks: 4, highlights: 1, shadows: 2)))
        guard case .filter(.grain(let g)) = try Self.read(Self.adjustment("Grain", ["amount": 40, "size": 100, "roughness": 0, "seed": -2])) else { Issue.record("grain"); return }
        #expect(g.roughness == 0 && g.seed == UInt32(bitPattern: -2) && g.size >= 1 && g.amount > 0)
        // photocraft's defaults for what isn't there: a new Grain layer does nothing yet.
        guard case .filter(.grain(let empty)) = try Self.read(Self.adjustment("Grain", [:] as J)) else { Issue.record("grain"); return }
        #expect(empty.amount == 0 && empty.roughness == 50 && empty.seed == 0)
        // photocraft requires all six of Light's.
        #expect(throws: (any Error).self) { _ = try Self.read(Self.adjustment("Light", ["exposure": 1])) }
    }

    /// What photocraft wrote goes back as it wrote it, extra settings and spellings included, until the layer's settings
    /// change here.
    @Test func whatPhotocraftWroteGoesBackUntilItChanges() throws {
        let contents: [(name: String, content: J, label: String)] = [
            ("Blur", Self.filter("filter.blur.gaussianBlur", ["radius": 3.14159265358979, "future": [1, 2]] as J), ""),
            ("Default", Self.filter("filter.blur.gaussianBlur", NSNull()), ""),
            ("Motion", Self.filter("filter.blur.motionBlur", ["angle": 135, "distance": 7]), ""),
            ("Grit", Self.adjustment("Grain", ["amount": 100, "size": 80, "roughness": 0] as J), ""),
            ("Lamp", Self.adjustment("Light", ["exposure": 1, "contrast": 2, "highlights": 3, "shadows": 4, "whites": 5, "blacks": 6, "future": true] as J), ""),
        ]
        let doc = try load(try U.file(contents))
        #expect(PcraftFormat.notices(for: doc).isEmpty, "they are drawn")
        for c in contents { #expect(try U.saved(doc, c.name)["content"] as? NSDictionary == c.content as NSDictionary, "\(c.name)") }
        #expect(try load(try save(doc)) == doc)

        var edited = doc
        try U.edit(&edited, "Blur") { $0.content = .adjustment(.filter(.gaussianBlur(.init(radius: 8)))) }
        try U.edit(&edited, "Motion") { $0.opacity = 0.5 }
        #expect(try U.saved(edited, "Blur")["content"] as? NSDictionary == Self.filter("filter.blur.gaussianBlur", ["radius": 8]) as NSDictionary)
        #expect(try U.saved(edited, "Motion")["content"] as? NSDictionary == contents[2].content as NSDictionary, "opacity isn't the filter's")
        #expect(try load(try save(edited)).walk().map(\.layer.content) == edited.walk().map(\.layer.content))
        // Another kind of layer in its place owes the old one nothing.
        try U.edit(&edited, "Lamp") { $0.content = .adjustment(.invert) }
        #expect(try U.saved(edited, "Lamp")["content"] as? NSDictionary == ["kind": "adjustment", "adjustment": "Invert"] as NSDictionary)
    }

    /// A photocraft Grain layer keeps its look here when the canvas changes: its settings are then the ones for the new one.
    @Test func grainFollowsACanvasChange() throws {
        var doc = try load(try U.file([("Grit", Self.adjustment("Grain", ["amount": 40, "size": 80, "roughness": 10]), "")]))
        doc.size = PixelSize(width: doc.size.width * 3, height: doc.size.height * 2)
        #expect(try load(try save(doc)).walk().map(\.layer.content) == doc.walk().map(\.layer.content))
    }

    // MARK: Older files

    /// 0.17.0 to 0.21.0 wrote these layers in a form of their own, the filters named in `x-xocialize.requires`. Such a file
    /// opens as it did, keeps nothing of the old form, and is saved in photocraft's.
    @Test func theOldNativeFormStillOpens() throws {
        var want = FilterAdjustmentFormatTests.doc()
        want.layers.append(Layer(name: "Light", content: .adjustment(.brightnessContrast(.init(brightness: 9, contrast: 20, mode: .light, exposure: 1.5, blacks: 5)))))
        let old = try withManifest(try save(want)) { m in
            var d = m["document"] as! J
            U.change(&d, "Grain") { $0["content"] = Self.adjustment("Filter", ["Grain": ["amount": 40, "size": 3.5, "roughness": 20, "seed": 0xfeed_beef]]) }
            U.change(&d, "Noise") { $0["content"] = Self.adjustment("Filter", ["AddNoise": ["amount": 250, "gaussian": true, "monochromatic": true, "seed": 12] as J]) }
            U.change(&d, "Gaussian") { $0["content"] = Self.adjustment("Filter", ["GaussianBlur": ["radius": 7.25]]) }
            U.change(&d, "Motion") { $0["content"] = Self.adjustment("Filter", ["MotionBlur": ["angle": -45, "distance": 120]]) }
            U.change(&d, "Light") {
                $0["content"] = Self.adjustment("BrightnessContrast", ["brightness": 9, "contrast": 20, "legacy": false, "mode": "light", "exposure": 1.5, "whites": 0, "blacks": 5, "highlights": 0, "shadows": 0] as J)
            }
            m["document"] = d
            m["x-xocialize.requires"] = ["filter_adjustment"]
        }
        let doc = try load(old)
        #expect(doc == want)
        #expect(doc.walk().allSatisfy { $0.layer.carried == nil })
        #expect(try Format2Tests.manifestText(try save(doc)) == Format2Tests.manifestText(try save(want)))
    }
}
