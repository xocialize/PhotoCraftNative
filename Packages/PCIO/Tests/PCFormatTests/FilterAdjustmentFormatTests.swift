// Filter adjustment layers in `.pcraft` (AB-T-0258, AB-T-0848): every kind round-trips in both containers, and a document
// holding one is photocraft's format 1 and needs nothing beyond it (AB-D-0304). Their form is `PhotocraftFormTests`'.

import Foundation
@testable import PCFormat
import PCDocument
import PCFoundation
import PCIOCore
import Testing

@Suite struct FilterAdjustmentFormatTests {
    /// `richDoc` plus the filter adjustment layers: at the root (masked, at an opacity, in a
    /// blend mode), inside a group, clipped, and hidden.
    static func doc() -> Document {
        var d = richDoc(.rgb, .u8)
        var grain = Layer(name: "Grain", content: .adjustment(.filter(.grain(.init(amount: 40, size: 3.5, roughness: 20, seed: 0xfeed_beef)))))
        grain.opacity = 0.75
        grain.blend = .overlay
        var mask = Surface(format: PixelFormat(mode: .grayscale, sample: .u8, alpha: false))
        mask.fill(PixelRect(x0: 2, y0: 2, x1: 9, y1: 7), with: [0.5])
        grain.mask = LayerMask(surface: mask, enabled: true, linked: true, density: 1, feather: 1.5)
        d.layers.append(grain)
        var noise = Layer(name: "Noise", content: .adjustment(.filter(.addNoise(.init(amount: 250, gaussian: true, monochromatic: true, seed: 12)))))
        noise.clipped = true
        d.layers.append(noise)
        d.layers.append(Layer.group("Blurs", [Layer(name: "Gaussian", content: .adjustment(.filter(.gaussianBlur(.init(radius: 7.25)))))]))
        var motion = Layer(name: "Motion", content: .adjustment(.filter(.motionBlur(.init(angle: -45, distance: 120)))))
        motion.visible = false
        d.layers.append(motion)
        d.layers.append(Layer(name: "Sharpen", content: .adjustment(.filter(.unsharpMask(.init(amount: 120, radius: 0.6, threshold: 3))))))
        var pass = Layer(name: "High Pass", content: .adjustment(.filter(.highPass(.init(radius: 2.5)))))
        pass.blend = .overlay
        d.layers.append(pass)
        d.layers.append(Layer(name: "Surface", content: .adjustment(.filter(.surfaceBlur(.init(radius: 7, threshold: 15.5))))))
        return d
    }

    @Test func roundTripsInBothContainersAsFormat1() throws {
        let d = Self.doc()
        let bytes = try save(d)
        #expect(try load(bytes) == d)
        #expect(try Format2Tests.manifestText(bytes).contains("\"format_version\": 1,"))
        #expect(try !Format2Tests.manifestText(bytes).contains(Manifest.requiresKey))
        #expect(try Format2Tests.manifestText(bytes).contains("\"filter.blur.gaussianBlur\""))
        // A package, and a single file streamed to disk, read back the same.
        let dir = tempDir("filters")
        defer { remove(dir) }
        for (name, container) in [("p.pcraft", PcraftFormat.Container.package), ("s.pcraft", .singleFile)] {
            let url = dir.appendingPathComponent(name)
            _ = try PcraftWriter().save(d, to: url, as: container)
            #expect(try PcraftFormat.load(contentsOf: url) == d, "\(container)")
        }
        // ZIP64 too: the same manifest.
        let w = PcraftWriter()
        w.forceZip64 = true
        let (big, _) = try w.saveZip(d)
        #expect(try ZipReader(big).isZip64)
        #expect(try Format2Tests.manifestText(big) == Format2Tests.manifestText(bytes))
        #expect(try load(big) == d)
    }
}
