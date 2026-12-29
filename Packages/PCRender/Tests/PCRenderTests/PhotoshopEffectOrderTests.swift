// How a layer's blend mode, its Fill and its effects combine in Photoshop 28.1 (measurement batch M4,
// Fixtures/ps-measure/M4-effects). A few of its cells, copied here; every one of the 685 is checked by
// PCEngineTests' EffectOrderOracleTests where the fixtures are. New in the port; no photocraft counterpart.

import Foundation
import simd
import Testing
import PCDocument
import PCFoundation
@testable import PCRender

@Suite struct PhotoshopEffectOrderTests {
    /// Six stripes of backdrop, 8 px each, under one layer of three 16 px columns: colour A, colour B, A at half coverage.
    static let stripes: [SIMD3<Float>] = [SIMD3(0, 0, 0), SIMD3(60, 90, 40), SIMD3(128, 128, 128), SIMD3(200, 70, 50), SIMD3(90, 150, 220), SIMD3(255, 255, 255)]
    static let (a, b) = (SIMD3<Float>(220, 120, 40), SIMD3<Float>(70, 100, 180))

    static func document(_ depth: SampleType, _ mode: BlendMode, fill: Float, grouped: Bool, overlay: (BlendMode, Float)?) -> Document {
        var d = Document(name: "M4", size: PixelSize(width: 48, height: 48), mode: .rgb, depth: depth)
        var back = Layer.raster("stripes", format: d.pixelFormat)
        back.withRaster { r in
            for (i, c) in stripes.enumerated() { r.fill(DT.rect(0, Int32(i) * 8, 48, Int32(i) * 8 + 8), with: d.pixelFormat.components(fromRGBA: SIMD4(c / 255, 1))) }
        }
        var l = Layer.raster("layer", format: d.pixelFormat)
        l.withRaster { r in
            for (i, c) in [SIMD4(a / 255, 1), SIMD4(b / 255, 1), SIMD4(a / 255, 128.0 / 255)].enumerated() {
                r.fill(DT.rect(Int32(i) * 16, 0, Int32(i) * 16 + 16, 48), with: d.pixelFormat.components(fromRGBA: c))
            }
        }
        l.blend = mode
        l.fillOpacity = fill
        l.advanced.blendInterior = grouped
        if let (m, o) = overlay { l.effects = Effects(enabled: true, items: [.colorOverlay(.init(common: FxCommon(m, o), color: .rgb(200.0 / 255, 40.0 / 255, 160.0 / 255)))]) }
        d.layers = [back, l]
        return d
    }

    struct Cell: CustomTestStringConvertible, Sendable {
        var name: String, depth = SampleType.u8, mode: BlendMode, fill: Float = 1, grouped = false, overlay: BlendMode? = .normal, opacity: Float = 1, photoshop: String
        var testDescription: String { name }
    }

    static let half: Float = 128.0 / 255
    static let cells: [Cell] = [
        Cell(name: "Multiply, overlay Normal", mode: .multiply,
             photoshop: "C828A0 C828A0 C828A0 C828A0 C828A0 C828A0 C828A0 C828A0 C828A0 C828A0 C828A0 C828A0 641450 824164 A45490 C83769 915FBE E393CF"),
        Cell(name: "Multiply at half Fill, overlay at half opacity", mode: .multiply, fill: half, opacity: 0.5,
             photoshop: "641450 80355C A04375 C12D5F 8E4B90 DA719A 641450 773361 8D4087 A42C65 8148AD B56CBC 320A28 5E4742 90617A C43949 7470B6 ECB8CC"),
        Cell(name: "Color, overlay Overlay", mode: .color, overlay: .overlay, opacity: 0.7,
             photoshop: "000000 B72001 E23820 D52D07 E93D2E FFFFFF 000000 4027AE 8943D8 6C38C7 9A55E2 FFFFFF 000000 7A3D14 B15C50 CF391C A26985 FFFFFF"),
        Cell(name: "Linear Burn at half Fill, overlay at half opacity", mode: .linearBurn, fill: half, opacity: 0.5,
             photoshop: "641450 791F50 9B325A BF1550 883D88 DA719A 641450 641A51 762D7D 9A1456 6438AB B56CBC 320A28 5B3C3C 8E596D C32D41 7169B2 ECB8CC"),
        Cell(name: "Difference at half Fill, overlay Multiply", mode: .difference, fill: half, overlay: .multiply,
             photoshop: "56090D 27050D 0E0B44 470213 100E7D 721F93 1B0838 14061F 490C18 810319 2B1052 AD2068 2B0507 312F1A 474562 872422 3552AC B88FC9"),
        Cell(name: "Normal at half Fill, overlay Multiply", mode: .normal, fill: half, overlay: .multiply,
             photoshop: "56090D 6E1019 881335 A50F1C 7A1552 BA1D5C 1B0838 330F45 4E1261 6A0D48 3F147D 7F1C88 2B0507 553520 84495A B62A27 6A5597 DC8EAD"),
        Cell(name: "Normal at no Fill, overlay Overlay", mode: .normal, fill: 0, overlay: .overlay, opacity: 0.7,
             photoshop: "000000 542E2F B34396 DE243B 7E63E2 FFFFFF 000000 542E2F B34396 DE243B 7E63E2 FFFFFF 000000 48442C 9A618B D33537 6C7CDF FFFFFF"),
        Cell(name: "Multiply, overlay grouped", mode: .multiply, grouped: true, opacity: 0.5,
             photoshop: "000000 311C10 692832 A51614 4A2F56 D25064 000000 20191B 442355 6A1321 302993 8746AA 000000 363B1C 745459 B62E23 526299 E8A7B1"),
        Cell(name: "Linear Burn at half Fill, overlay grouped", mode: .linearBurn, fill: half, grouped: true, opacity: 0.5,
             photoshop: "000000 250200 692832 B10000 433E8E E8A7B1 000000 000000 442355 8C0007 1E39B1 C3A2D4 000000 302E14 745459 BC2319 4E6AB5 F3D3D8"),
        Cell(name: "Color Dodge at half Fill, overlay Multiply, grouped", mode: .colorDodge, fill: half, grouped: true, overlay: .multiply,
             photoshop: "000000 5B5E2A C28587 FF4935 899CE8 FFFFFF 000000 435D34 9084A5 E14840 659BFF FFFFFF 000000 4C5C29 A18384 E44834 7299E2 FFFFFF"),
        Cell(name: "16-bit Difference at half Fill, overlay at half opacity", depth: .u16, mode: .difference, fill: half, opacity: 0.5,
             photoshop: "9B325A 9B325A 9B3686 9B325F 9B41B4 AC75C5 762D7D 762D7D 933B7D B62D7D 804691 D27AA2 4E192D 6C4641 8E5B83 B13C49 7B6BC8 D6BAE2"),
        Cell(name: "16-bit Difference at half Fill", depth: .u16, mode: .difference, fill: half, overlay: nil,
             photoshop: "6E3C14 6E3C14 6E446C 6E3C1E 6E5AC8 91C3EB 23325A 23325A 5D4E5A A5325A 376482 DCCDA5 371E0A 554B1E 776276 9B4128 6478D2 C8E1F5"),
        Cell(name: "8-bit Difference at half Fill", mode: .difference, fill: half, overlay: nil,
             photoshop: "6E3C14 321E14 12446C 5A0A1E 145AC8 91C3EB 23325A 192832 5D4E26 A51428 376482 DCCDA5 371E0A 373C1E 496276 912828 3778D2 C8E1F5"),
    ]

    @Test(arguments: cells) func matchesPhotoshop(_ cell: Cell) {
        let d = Self.document(cell.depth, cell.mode, fill: cell.fill, grouped: cell.grouped, overlay: cell.overlay.map { ($0, cell.opacity) })
        let r = DT.render(d, name: cell.name)
        for (i, hex) in cell.photoshop.split(separator: " ").enumerated() {
            let v = UInt32(hex, radix: 16)!
            let want = SIMD3(Float(v >> 16), Float(v >> 8 & 255), Float(v & 255)), p = r.get(Int32(i / 6 * 16 + 8), Int32(i % 6 * 8 + 4)) * 255
            #expect(max(abs(p.x - want.x), abs(p.y - want.y), abs(p.z - want.z)) <= 2 && p.w == 255, "\(cell.name), column \(i / 6), stripe \(i % 6): \(p), Photoshop \(want)")
        }
    }

    /// Shadows and glows the layer knocks out leave no trace under it, however many there are and however see-through it is
    /// (ps-corpus fill-vs-opacity); a shadow it doesn't knock out is part of what it blends with.
    @Test func whatTheLayerKnocksOutLeavesNoTraceUnderIt() {
        func px(_ mode: BlendMode, _ items: [Effect], _ depth: SampleType) -> SIMD4<Float> {
            var d = DT.docWhite(96, 80, depth: depth)
            d.layers.append(DT.solidLayer("grey", d.bounds, SIMD4(0.6, 0.5, 0.4, 1), format: d.pixelFormat))
            var l = DT.solidLayer("layer", DT.rect(24, 20, 72, 60), SIMD4(0.2, 0.5, 0.7, 1), format: d.pixelFormat)
            l.blend = mode; l.fillOpacity = 0.4; l.effects = Effects(enabled: true, items: items)
            d.layers.append(l)
            return DT.px(d, 27, 57, name: "\(mode) \(depth) \(items.count)")
        }
        let glows = [FxFixtures.shadow(false), FxFixtures.shadow(false, distance: 12), FxFixtures.glow(false)]
        for mode in [BlendMode.normal, .multiply, .difference, .linearBurn] {
            for depth in [SampleType.u8, .u16] {
                let bare = px(mode, [], depth)
                #expect(DT.close4(px(mode, glows, depth), bare, 1.0 / 255), "\(mode) \(depth)")
                let kept = px(mode, [FxFixtures.shadow(false, knocks: false)], depth)
                #expect(kept.x < bare.x - 0.05 || mode == .difference, "\(mode) \(depth): \(kept) \(bare)")
            }
        }
    }

    /// Photoshop draws a shape's stroke whole at any Fill, with effects and without: 4 px inside, over the shape's own fill.
    @Test func aShapesStrokeKeepsOutOfFill() {
        for overlay in [false, true] {
            var d = DT.docWhite(48, 48)
            let stroke = ShapeStroke(width: 4, paint: .solid(.rgb(20.0 / 255, 60.0 / 255, 200.0 / 255)), align: .inside)
            var l = DocumentShapeTests.shape(8, 40, fill: .solid(.rgb(220.0 / 255, 120.0 / 255, 40.0 / 255)), stroke: stroke, canvas: d.bounds)
            l.fillOpacity = Self.half
            if overlay { l.effects = Effects(enabled: true, items: [.colorOverlay(.init(common: FxCommon(.normal, 0.5), color: .rgb(200.0 / 255, 40.0 / 255, 160.0 / 255)))]) }
            d.layers.append(l)
            let r = DT.render(d, name: "shape stroke, overlay \(overlay)")
            let (edge, middle) = (r.get(10, 24) * 255, r.get(24, 24) * 255)
            #expect(DT.close4(edge / 255, SIMD4(20, 60, 200, 255) / 255, 1.5 / 255), "stroke \(edge)")
            // Photoshop: ED BB 93 over white, DA 71 9A under the half-opaque overlay.
            #expect(DT.close4(middle / 255, (overlay ? SIMD4(218, 113, 154, 255) : SIMD4(237, 187, 147, 255)) / 255, 2.0 / 255), "fill \(middle)")
        }
    }

    /// An inside stroke covers a pixel layer's half-transparent part whole, and runs a stroke's width into the opaque one beside it.
    @Test func anInsideStrokeCoversTheHalfTransparentPartOfAPixelLayer() {
        let (w, h) = (48, 24)
        let s = FxMap(w: w, h: h, v: (0..<w * h).map { i in
            let (x, y) = (i % w, i / w)
            return y < 4 || y >= 20 || x < 4 || x >= 44 ? 0 : x < 28 ? 1 : 0.5
        })
        func band(_ raster: Bool, _ x: Int) -> Float { min(max(4.5 - DistanceFields.strokeInside(s, raster: raster)[12 * w + x], 0), 1) }
        for x in 28..<44 { #expect(band(true, x) == 1, "x \(x)") }
        for x in 25..<28 { #expect(band(true, x) == 1, "x \(x)") }
        #expect(band(true, 24) == 0.5 && band(true, 23) == 0 && band(true, 16) == 0 && band(true, 5) == 1)
        #expect(band(false, 36) == 0 && band(false, 42) == 1)
    }
}
