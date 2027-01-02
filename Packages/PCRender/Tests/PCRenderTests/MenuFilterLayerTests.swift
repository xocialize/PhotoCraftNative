// Filter layers that run the Filter menu's filters (AB-T-0848): Unsharp Mask, High Pass and Surface Blur. Each against the
// filter itself on the same picture, up to the canvas's edge, in every depth and in Lab and CMYK documents. New; no
// photocraft counterpart. Parity, regions, bakes and levels of detail: the suites over `FilterFixtures.kinds`, at small
// radii, as the CPU reference is slow in a debug build; larger ones here.

import Foundation
import Testing
import PCAlgo
import PCDocument
import PCFoundation
@testable import PCRender

@Suite struct MenuFilterLayerTests {
    static let kinds: [(FilterAdjustment, AnyFilter)] = [
        (.unsharpMask(.init(amount: 150, radius: 1.5)), AnyFilter(UnsharpMask(amount: 150, radius: 1.5, threshold: 0))),
        (.unsharpMask(.init(amount: 200, radius: 12, threshold: 6)), AnyFilter(UnsharpMask(amount: 200, radius: 12, threshold: 6))),
        (.highPass(.init(radius: 0.8)), AnyFilter(HighPass(radius: 0.8))),
        (.highPass(.init(radius: 25)), AnyFilter(HighPass(radius: 25))),
        // Past radius 64 High Pass blurs with boxes.
        (.highPass(.init(radius: 70)), AnyFilter(HighPass(radius: 70))),
        (.surfaceBlur(.init(radius: 3, threshold: 30)), AnyFilter(SurfaceBlur(radius: 3, threshold: 30))),
        (.surfaceBlur(.init(radius: 9, threshold: 120)), AnyFilter(SurfaceBlur(radius: 9, threshold: 120))),
    ]

    /// One layer with texture, edges, a clear corner and a soft one, up to the canvas's edge on every side.
    static func picture(_ mode: ColorMode, _ depth: SampleType) -> Document {
        var d = Document(name: "p", size: PixelSize(width: 72, height: 54), mode: mode, depth: depth)
        let fmt = d.pixelFormat, b = d.bounds
        var rng = Rng(11), data: [Float] = []
        for y in b.y0..<b.y1 { for x in b.x0..<b.x1 {
            let s: Float = (x / 11 + y / 9) % 2 == 0 ? 0.8 : 0.25
            let a: Float = x < 12 && y < 9 ? 0 : x > 60 && y > 42 ? 0.5 : 1
            data += a == 0 ? [Float](repeating: 0, count: fmt.channels) : fmt.components(fromRGBA: SIMD4(s, rng.float(0.2, 0.9), 1 - s, a))
        } }
        var s = Surface(format: fmt)
        s.writeRegion(b, data)
        d.layers.append(Layer.raster("picture", surface: s))
        return d
    }

    /// The colours weighted by what shows of them: the command leaves some in clear pixels.
    static func seen(_ b: RGBABuffer) -> RGBABuffer { RGBABuffer(rect: b.rect, px: b.px.map { SIMD4($0.x * $0.w, $0.y * $0.w, $0.z * $0.w, $0.w) }) }

    /// The layer draws what the command leaves: the same picture with the filter run on it.
    @Test(arguments: [(ColorMode.rgb, SampleType.u8), (.rgb, .u16), (.rgb, .f32), (.cmyk, .u8), (.lab, .u8), (.lab, .u16)])
    func drawsWhatTheCommandLeaves(_ mode: ColorMode, _ depth: SampleType) throws {
        for (layer, filter) in Self.kinds {
            let d = Self.picture(mode, depth)
            var live = d
            live.layers.append(FilterFixtures.layer(layer))
            var run = d
            _ = run.layers[0].withRaster { s in
                try? FilterEngine.apply(filter.filter, to: &s, area: d.bounds, bounds: d.bounds, extent: d.bounds, on: .cpu)
            }
            let want = try DT.cpu.render(run, region: d.bounds)
            for (name, c) in [("CPU", DT.cpu), ("GPU", DT.gpu)] {
                guard let c else { continue }
                let got = try c.render(live, region: d.bounds)
                let diff = DT.maxDiff(Self.seen(got), Self.seen(want))
                // One of the document's levels: the layer reads the composite, not the stored one. Through Lab and CMYK a
                // level spreads over the conversion.
                let bound: Float = mode != .rgb ? 4 / 255 : depth == .u8 ? 1.01 / 255 : 2e-4
                if mode == .lab, depth == .u8, case .highPass(let h) = layer, h.radius >= 64 {
                    // The boxes' sums differ in the last bits on the GPU, so a value half-way between two levels may round either
                    // way, and next to black one level of a or b is ten of red.
                    let pairs = zip(Self.seen(got).px, Self.seen(want).px)
                    let off = pairs.count { p in
                        let e: SIMD4<Float> = p.0 - p.1
                        return max(e.max(), -e.min()) > bound
                    }
                    #expect(off <= 2 && diff.d <= 12 / 255, "\(layer.label) \(mode) \(depth) \(name): \(off) pixels, \(diff)")
                } else {
                    #expect(diff.d <= bound, "\(layer.label) \(mode) \(depth) \(name): \(diff)")
                }
            }
        }
    }

    /// The canvas's edge pixels repeat outward: a flat picture stays flat there, and nothing turns clear.
    @Test func aFlatPictureStaysFlatAtTheCanvasEdge() {
        for (f, want): (FilterAdjustment, Float) in [(.unsharpMask(.init(amount: 500, radius: 8)), 0.4), (.highPass(.init(radius: 8)), 0.5), (.surfaceBlur(.init(radius: 9, threshold: 50)), 0.4)] {
            var d = Document(name: "flat", size: PixelSize(width: 50, height: 40), mode: .rgb, depth: .u16)
            d.layers.append(DT.solidLayer("flat", d.bounds, DT.rgba(0.4, 0.4, 0.4)))
            d.layers.append(FilterFixtures.layer(f))
            let out = DT.render(d, tol: 2e-4)
            #expect(out.px.allSatisfy { DT.close4($0, SIMD4(want, want, want, 1), 1e-3) }, "\(f.label) \(out.get(0, 0))")
        }
    }

    /// The layer keeps what it covers: clear pixels stay clear and a soft edge keeps its softness.
    @Test func coverageStays() throws {
        for (f, _) in Self.kinds {
            let d = Self.picture(.rgb, .u16)
            var live = d
            live.layers.append(FilterFixtures.layer(f))
            let a = try DT.cpu.render(d, region: d.bounds), b = try DT.cpu.render(live, region: d.bounds)
            #expect(zip(a.px, b.px).allSatisfy { abs($0.w - $1.w) < 1e-5 }, "\(f.label)")
        }
    }

    /// Stored levels end at black and white before the layer's opacity: half a layer is half-way to the filter's result,
    /// which 8 and 16 bits clip and 32 bits don't.
    @Test func clipsBeforeOpacityOutside32Bit() {
        for depth in [SampleType.u16, .f32] {
            var d = Document(name: "edge", size: PixelSize(width: 40, height: 20), mode: .rgb, depth: depth)
            d.layers.append(DT.solidLayer("dark", d.bounds, DT.rgba(0.1, 0.1, 0.1)))
            d.layers.append(DT.solidLayer("light", PixelRect(x0: 20, y0: 0, x1: 40, y1: 20), DT.rgba(0.9, 0.9, 0.9)))
            var l = FilterFixtures.layer(.unsharpMask(.init(amount: 500, radius: 2)))
            l.opacity = 0.5
            d.layers.append(l)
            let out = DT.render(d, tol: 2e-4).get(20, 10).x
            #expect(depth == .f32 ? out > 1.2 : abs(out - 0.95) < 1e-3, "\(depth): \(out)")
        }
    }

    /// The grey a High Pass layer leaves of a flat 8-bit picture is the command's: level 128, or 127 of ink (AB-R-1473).
    @Test(arguments: [(ColorMode.rgb, Float(128)), (.lab, 128), (.cmyk, 127)])
    func highPassLeavesLevel128In8Bits(_ mode: ColorMode, _ want: Float) throws {
        for radius: Float in [2, 70] {
            var d = Document(name: "flat", size: PixelSize(width: 50, height: 40), mode: mode, depth: .u8)
            var s = Surface(format: d.pixelFormat)
            let n = d.pixelFormat.channels
            s.writeRegion(d.bounds, (0..<d.bounds.area * n).map { $0 % n == n - 1 ? 1 : 77.0 / 255 })
            d.layers.append(Layer.raster("flat", surface: s))
            let l = FilterFixtures.layer(.highPass(.init(radius: radius)))
            d.layers.append(l)
            for (name, c) in [("CPU", DT.cpu), ("GPU", DT.gpu)] {
                guard let c else { continue }
                let baked = try #require(try c.bakeFilterLayer(d, layer: l.id)), v = baked.readRegion(d.bounds), k = baked.format.channels
                let off = v.indices.filter { $0 % k != k - 1 }.map { abs(v[$0] * 255 - want) }.max() ?? 1
                #expect(off < 0.02, "\(mode) \(radius) px \(name) baked: \(v[0] * 255)")
                guard mode == .rgb else { continue }
                let out = try c.render(d, region: d.bounds).px.map { abs($0.x * 255 - want) }.max() ?? 1
                #expect(out < 0.02, "\(radius) px \(name): \(out) off")
            }
        }
    }

    /// High Pass of 16-bit Lab leaves no colour at 128/255 in a and b, half an 8-bit level from the middle: in the document
    /// as drawn and in the pixels a PSD gets.
    @Test func highPassStaysNeutralIn16BitLab() throws {
        var d = Document(name: "lab", size: PixelSize(width: 48, height: 36), mode: .lab, depth: .u16)
        var s = Surface(format: d.pixelFormat)
        s.writeRegion(d.bounds, (0..<d.bounds.area).flatMap { [$0 % 48 < 24 ? 0.3 : 0.7, 128.0 / 255, 128.0 / 255, 1] as [Float] })
        d.layers.append(Layer.raster("grey", surface: s))
        let l = FilterFixtures.layer(.highPass(.init(radius: 2)))
        d.layers.append(l)
        for (name, c) in [("CPU", DT.cpu), ("GPU", DT.gpu)] {
            guard let c else { continue }
            let out = try c.render(d, region: d.bounds)
            let cast = out.px.map { max(abs($0.x - $0.y), abs($0.y - $0.z)) }.max() ?? 1
            #expect(cast < 4e-4, "\(name): \(cast * 255) levels of colour")
            let baked = try #require(try c.bakeFilterLayer(d, layer: l.id)), v = baked.readRegion(d.bounds), n = baked.format.channels
            let off = (0..<d.bounds.area).map { max(abs(v[$0 * n + 1] - 128.0 / 255), abs(v[$0 * n + 2] - 128.0 / 255)) }.max() ?? 1
            #expect(off < 1e-4, "\(name) baked: \(off * 255) levels")
        }
    }

    /// A canvas draws in tiles: with a wide blur too, a part is the same pixels as in the whole.
    @Test func partsMatchTheWholeWithAWideBlur() throws {
        guard let gpu = DT.gpu else { return }
        var d = Document(name: "wide", size: PixelSize(width: 640, height: 480), mode: .rgb, depth: .u8)
        d.layers.append(DT.solidLayer("dark", d.bounds, DT.rgba(0.2, 0.3, 0.4)))
        for i in 0..<12 { d.layers.append(DT.solidLayer("s\(i)", PixelRect(x: i * 53, y: (i * 97) % 400, width: 31, height: 70), DT.rgba(0.9, Float(i) / 12, 0.5))) }
        for f: FilterAdjustment in [.highPass(.init(radius: 64)), .highPass(.init(radius: 90)), .unsharpMask(.init(amount: 200, radius: 70, threshold: 3)),
                                    .surfaceBlur(.init(radius: 40, threshold: 90))] {
            var l = d
            l.layers.append(FilterFixtures.layer(f))
            let whole = try gpu.render(l, region: l.bounds)
            for part in [PixelRect(x: 0, y: 0, width: 200, height: 160), PixelRect(x: 251, y: 173, width: 130, height: 97), PixelRect(x: 500, y: 390, width: 140, height: 90)] {
                let got = try gpu.render(l, region: part), diff = DT.maxDiff(got, whole.cropped(to: part))
                #expect(diff.d < 1e-4, "\(f.label) \(part): \(diff)")
            }
        }
    }

    /// A radius several times the canvas.
    @Test func aRadiusPastTheCanvas() {
        for f: FilterAdjustment in [.unsharpMask(.init(amount: 100, radius: 120)), .highPass(.init(radius: 120)), .surfaceBlur(.init(radius: 40, threshold: 255))] {
            var d = Document(name: "small", size: PixelSize(width: 24, height: 16), mode: .rgb, depth: .u8)
            d.layers.append(DT.solidLayer("dark", d.bounds, DT.rgba(0.2, 0.3, 0.4)))
            d.layers.append(DT.solidLayer("light", PixelRect(x0: 9, y0: 5, x1: 24, y1: 16), DT.rgba(0.8, 0.6, 0.7)))
            d.layers.append(FilterFixtures.layer(f))
            _ = DT.render(d, tol: 1.01 / 255)
        }
    }

    /// Only the blurs that soften edges make the layers' shape larger; all of them carry a change beneath further.
    @Test func reachOfShapeAndOfChanges() {
        let d = [FilterFixtures.layer(.unsharpMask(.init(amount: 100, radius: 2))), FilterFixtures.layer(.surfaceBlur(.init(radius: 7)))]
        let sharpen = FilterMath.reach(FilterSpec(.unsharpMask(.init(amount: 100, radius: 2))))
        let surface = FilterMath.reach(FilterSpec(.surfaceBlur(.init(radius: 7))))
        #expect(sharpen >= 5 && surface >= 7 && LayerGeometry.filterReach(d) == sharpen + surface)
        #expect(LayerGeometry.filterReach(d, coverage: true) == 0)
        let blur = [FilterFixtures.layer(.gaussianBlur(.init(radius: 2)))]
        #expect(LayerGeometry.filterReach(blur, coverage: true) == LayerGeometry.filterReach(blur))
    }

    /// Large Surface Blurs are drawn in bands that cover the region once.
    @Test func largeSurfaceBlursAreDrawnInBands() {
        let region = PixelRect(x0: -10, y0: 5, x1: 2550, y1: 1605)
        for r: Float in [1, 15, 100] {
            let bands = FilterMath.menuPieces(SurfaceBlur(radius: r, threshold: 15), region)
            #expect(bands.first?.y0 == 5 && bands.last?.y1 == 1605 && bands.allSatisfy { $0.x0 == -10 && $0.x1 == 2550 && !$0.isEmpty })
            #expect(zip(bands, bands.dropFirst()).allSatisfy { $0.y1 == $1.y0 && $1.height <= $0.height })
        }
        #expect(FilterMath.menuPieces(SurfaceBlur(radius: 100, threshold: 15), region).count > 20)
        #expect(FilterMath.menuPieces(UnsharpMask(amount: 100, radius: 100, threshold: 0), region) == [region])
    }
}
