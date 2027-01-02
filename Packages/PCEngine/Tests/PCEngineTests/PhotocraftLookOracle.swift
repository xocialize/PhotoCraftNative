// Whether the layers `PhotocraftForm` writes look the same in photocraft: the second half of `pcraft-oracle render`
// (Tools/PcraftOracle). Run by hand: once to write the documents, once more to compare after photocraft drew them. Does
// nothing unless `PCRAFT_ORACLE_DIR` names a folder.

import Foundation
import PCDocument
import PCFoundation
@testable import PCFormat
@testable import PCEngine
import PCRender
import Testing

@Suite struct PhotocraftLookOracle {
    typealias F = FilterAdjustment
    static let flat = PixelRect(x0: 20, y0: 20, x1: 160, y1: 340)
    static let layers: [(name: String, adjustment: Adjustment?)] = [
        ("none", nil),
        ("gaussian", .filter(.gaussianBlur(.init(radius: 6)))),
        ("motion", .filter(.motionBlur(.init(angle: 30, distance: 40)))),
        ("noise-uniform", .filter(.addNoise(.init(amount: 30, seed: 5)))),
        ("noise-gaussian", .filter(.addNoise(.init(amount: 30, gaussian: true, seed: 5)))),
        ("noise-mono", .filter(.addNoise(.init(amount: 60, monochromatic: true, seed: 5)))),
        ("grain", .filter(.grain(.init(amount: 50, size: 1.15, roughness: 30, seed: 5)))),
        ("grain-rough", .filter(.grain(.init(amount: 30, size: 1.05, roughness: 90, seed: 5)))),
        ("unsharp", .filter(.unsharpMask(.init(amount: 120, radius: 1.2)))),
        ("unsharp-wide", .filter(.unsharpMask(.init(amount: 80, radius: 12)))),
        ("high-pass", .filter(.highPass(.init(radius: 2)))),
        ("high-pass-wide", .filter(.highPass(.init(radius: 80)))),
        ("surface", .filter(.surfaceBlur(.init(radius: 6, threshold: 90)))),
        // Without Highlights and Shadows, which aren't drawn here.
        ("masked", .filter(.gaussianBlur(.init(radius: 6)))),
        ("light", .brightnessContrast(.init(contrast: 20, mode: .light, exposure: 0.5, whites: -10, blacks: 5))),
    ]

    /// Mid grey at the left, blocks of colour in the middle, a ramp at the right.
    static func doc(_ a: Adjustment?, masked: Bool) -> Document {
        var d = Document(name: "look", size: PixelSize(width: 480, height: 360), mode: .rgb, depth: masked ? .u16 : .u8)
        var paint = Layer.raster("Paint", format: d.pixelFormat)
        paint.withRaster { s in
            var px: [Float] = []
            for y in 0..<360 {
                for x in 0..<480 {
                    if x < 180 { px += [0.5, 0.5, 0.5, 1] } else if x < 330 {
                        let k = (x - 180) / 30 + y / 30
                        px += [k % 2 == 0 ? 0.8 : 0.2, k % 3 == 0 ? 0.7 : 0.3, k % 5 == 0 ? 0.9 : 0.4, 1]
                    } else { let v = Float(x - 330) / 149; px += [v, v, v, 1] }
                }
            }
            s.writeRegion(PixelRect(x0: 0, y0: 0, x1: 480, y1: 360), px)
        }
        d.layers = [paint]
        guard let a else { return d }
        var look = Layer(name: "Look", content: .adjustment(a))
        if masked {
            // 16-bit, at 60 %, and only below the middle.
            var shown = Surface(format: .gray8)
            shown.fill(PixelRect(x0: 0, y0: 180, x1: 480, y1: 360), with: [1])
            look.mask = LayerMask(surface: shown)
            look.opacity = 0.6
        }
        d.layers.append(look)
        return d
    }

    @Test func looks() throws {
        guard let path = ProcessInfo.processInfo.environment["PCRAFT_ORACLE_DIR"] else { return }
        let dir = URL(fileURLWithPath: path), all = PixelRect(x0: 0, y0: 0, x1: 480, y1: 360)
        let compositor = DocumentCompositor(rasterizer: PlatformRasterizer(), backend: .cpu, metal: nil)
        for (name, a) in Self.layers {
            let d = Self.doc(a, masked: name == "masked"), file = dir.appendingPathComponent("look-\(name).pcraft"), drawn = file.appendingPathExtension("f32")
            guard let raw = try? Data(contentsOf: drawn) else {
                try Data(try PcraftWriter().saveZip(d).0).write(to: file)
                continue
            }
            let theirs = raw.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            let ours = try compositor.render(d, region: all).px.flatMap { [$0.x, $0.y, $0.z, $0.w] }
            try #require(theirs.count == ours.count)
            func spread(_ v: [Float]) -> Double {
                var s = 0.0, q = 0.0, n = 0.0
                for y in Int(Self.flat.y0)..<Int(Self.flat.y1) { for x in Int(Self.flat.x0)..<Int(Self.flat.x1) { for c in 0..<3 {
                    let p = Double(v[(y * 480 + x) * 4 + c]) * 255
                    s += p; q += p * p; n += 1
                } } }
                return max(0, q / n - (s / n) * (s / n)).squareRoot()
            }
            // Away from the canvas's edges, which the two repeat and fade.
            var worst = 0.0, sum = 0.0, n = 0.0
            for y in 60..<300 { for x in 60..<420 { for c in 0..<3 {
                let e = Double(abs(ours[(y * 480 + x) * 4 + c] - theirs[(y * 480 + x) * 4 + c])) * 255
                worst = max(worst, e); sum += e; n += 1
            } } }
            let (a, b) = (spread(ours), spread(theirs))
            print("look", name, "grey spread ours", a, "photocraft", b, "| difference mean", sum / n, "worst", worst)
            switch name {
            case "none": #expect(worst == 0)
            // The patterns differ, so only their strength compares.
            case let n where n.hasPrefix("noise") || n.hasPrefix("grain"): #expect(a > 5 && abs(a - b) < 0.03 * b, "\(name)")
            // A Gaussian streak here, an even one there, equally wide.
            case "motion": #expect(sum / n < 4)
            case "light": #expect(worst <= 8)
            // Both follow a Photoshop they were measured in, and ours blurs a little wider from 1.5 px on (AB-R-1473).
            case "high-pass": #expect(worst <= 7)
            default: #expect(worst <= 4, "\(name)")
            }
        }
    }
}
