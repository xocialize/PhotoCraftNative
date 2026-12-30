// How a layer's blend mode, its Fill and its effects combine in Photoshop 28.1 (measurement batches M4, M5 and M6,
// Fixtures/ps-measure/M4-effects, M5-effects-more and M6-strokes). A few of their cells, copied here; all of them are checked by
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

    // MARK: Batch M5

    /// A column of the M4 document, stripe by stripe from `first`, against Photoshop's colours.
    static func expect(_ d: Document, x: Int32, first: Int32 = 0, _ photoshop: [SIMD3<Float>], _ name: String, _ location: SourceLocation = #_sourceLocation) {
        let r = DT.render(d, name: name)
        for (i, want) in photoshop.enumerated() {
            let y = first + Int32(i), p = r.get(x, y * 8 + 4) * 255
            #expect(max(abs(p.x - want.x), abs(p.y - want.y), abs(p.z - want.z)) <= 2 && p.w == 255, "\(name), stripe \(y): \(p), Photoshop \(want)",
                    sourceLocation: location)
        }
    }

    static func green(_ opacity: Float, overprint: Bool = false) -> Effects {
        var s = StrokeFx(common: FxCommon(.normal, opacity), size: 4, position: .inside, paint: .color(.rgb(30.0 / 255, 200.0 / 255, 90.0 / 255)))
        s.overprint = overprint
        return Effects(enabled: true, items: [.stroke(s)])
    }

    /// The half-transparent column lies wholly in the stroke. Without Overprint the stroke blends with the backdrop as if the
    /// layer weren't there; with it, with the layer.
    @Test func aStrokeWithoutOverprintTakesTheLayersPlace() {
        for (overprint, photoshop) in [
            (false, [SIMD3<Float>(8, 50, 23), SIMD3(52, 118, 53), SIMD3(103, 146, 118), SIMD3(157, 103, 60), SIMD3(75, 163, 187), SIMD3(198, 241, 213)]),
            (true, [SIMD3(8, 50, 23), SIMD3(50, 106, 44), SIMD3(99, 129, 91), SIMD3(150, 94, 49), SIMD3(72, 143, 141), SIMD3(190, 207, 160)]),
        ] {
            var d = Self.document(.u8, .multiply, fill: 1, grouped: false, overlay: nil)
            d.layers[1].effects = Self.green(0.5, overprint: overprint)
            Self.expect(d, x: 40, photoshop, "overprint \(overprint)")
        }
    }

    /// Two half-opaque strokes, red 3 px over green 8 px, both inside or both outside a layer. Without Overprint each takes the place of
    /// what it covers, the other stroke included; one enabled stroke with it, whichever, and both blend with what they cover.
    @Test(arguments: [StrokePosition.inside, .outside], [BlendMode.normal, .multiply])
    func oneOverprintCountsForEveryStroke(_ position: StrokePosition, _ mode: BlendMode) {
        func stroke(_ size: Float, _ color: SIMD3<Float>, overprint: Bool, enabled: Bool = true) -> Effect {
            var s = StrokeFx(common: FxCommon(.normal, 0.5), size: size, position: position, paint: .color(.rgb(color.x / 255, color.y / 255, color.z / 255)))
            s.overprint = overprint
            s.common.enabled = enabled
            return .stroke(s)
        }
        let (red, green) = (SIMD3<Float>(230, 25, 26), SIMD3<Float>(26, 204, 89))
        let apart = [SIMD3<Float>(147, 57, 32), SIMD3(45, 147, 64)]
        let together: [SIMD3<Float>] = switch (position, mode) {
        case (.inside, .normal): [SIMD3(176, 93, 45), SIMD3(121, 160, 64)]
        case (.inside, _): [SIMD3(135, 74, 37), SIMD3(40, 122, 48)]
        default: [SIMD3(138, 86, 45), SIMD3(45, 147, 64)]
        }
        for (upper, lower, photoshop) in [(false, false, apart), (true, false, together), (false, true, together), (true, true, together)] {
            var d = Document(name: "M6", size: PixelSize(width: 64, height: 64), mode: .rgb, depth: .u8)
            d.layers = [DT.solidLayer("Backdrop", d.bounds, SIMD4(64.0 / 255, 89.0 / 255, 38.0 / 255, 1)),
                        DT.solidLayer("Layer", DT.rect(16, 16, 48, 48), SIMD4(217.0 / 255, 115.0 / 255, 38.0 / 255, 1))]
            d.layers[1].blend = mode
            // The disabled one's Overprint doesn't count.
            d.layers[1].effects = Effects(enabled: true, items: [stroke(3, red, overprint: upper), stroke(8, green, overprint: lower), stroke(5, green, overprint: true, enabled: false)])
            let r = DT.render(d, name: "\(position) \(mode) \(upper) \(lower)")
            for (x, want) in zip(position == .inside ? [Int32(17), 21] : [14, 10], photoshop) {
                let p = r.get(x, 32) * 255
                #expect(max(abs(p.x - want.x), abs(p.y - want.y), abs(p.z - want.z)) <= 2 && p.w == 255, "Overprint \(upper) over \(lower), x \(x): \(p), Photoshop \(want)")
            }
        }
    }

    /// A stroke whose pattern the document hasn't got leaves the layer as it is.
    @Test func aStrokeWithAMissingPatternDoesntEraseTheLayer() {
        var d = Self.document(.u8, .multiply, fill: 1, grouped: false, overlay: nil)
        let bare = DT.render(d, name: "no stroke")
        d.layers[1].effects = Effects(enabled: true, items: [.stroke(StrokeFx(common: FxCommon(.normal, 1), size: 4, position: .inside,
                                                                             paint: .pattern(.init(name: "Gone", id: "gone", scale: 1))))])
        #expect(DT.maxDiff(DT.render(d, name: "missing pattern"), bare).d <= 1.0 / 255)
    }

    /// A group takes an inside stroke as a pixel layer does.
    @Test func aGroupsHalfTransparentPartTakesAnInsideStrokeWhole() {
        var d = Self.document(.u8, .normal, fill: 1, grouped: false, overlay: nil)
        var g = Layer.group("group", [d.layers[1]])
        g.blend = .normal
        g.fillOpacity = 0.5
        g.effects = Self.green(1)
        d.layers[1] = g
        Self.expect(d, x: 40, [SIMD3(15, 100, 45), SIMD3(45, 145, 65), SIMD3(79, 164, 109), SIMD3(115, 135, 70), SIMD3(60, 175, 155), SIMD3(142, 227, 172)], "stroke")
    }

    /// Without a fill the stroke is the shape's content: Fill, an overlay and clipped layers all reach it.
    @Test func theStrokeOfAShapeWithoutAFillIsItsContent() {
        func document(_ overlay: Bool, clipped: Bool) -> Document {
            var d = DT.docWhite(48, 48)
            let stroke = ShapeStroke(width: 4, paint: .solid(.rgb(20.0 / 255, 60.0 / 255, 200.0 / 255)), align: .inside)
            var sh = ShapeLayer(path: DT.polygon([(8, 8), (40, 8), (40, 40), (8, 40)]), fill: nil, stroke: stroke)
            sh.cache = DT.rasterizer.renderShape(sh, format: DT.rgba8, clip: d.bounds)
            var l = Layer(name: "shape", content: .shape(sh))
            l.fillOpacity = Self.half
            if overlay { l.effects = Effects(enabled: true, items: [.colorOverlay(.init(common: FxCommon(.normal, 0.5), color: .rgb(200.0 / 255, 40.0 / 255, 160.0 / 255)))]) }
            d.layers.append(l)
            if clipped {
                d.layers[1].fillOpacity = 1
                var c = DT.solidLayer("clipped", d.bounds, SIMD4(240.0 / 255, 220.0 / 255, 60.0 / 255, 1))
                c.clipped = true
                d.layers.append(c)
            }
            return d
        }
        for (overlay, clipped, want) in [(false, false, SIMD4<Float>(137, 157, 227, 255)), (true, false, SIMD4(169, 98, 193, 255)), (false, true, SIMD4(240, 220, 60, 255))] {
            let r = DT.render(document(overlay, clipped: clipped), name: "open shape, overlay \(overlay), clipped \(clipped)")
            #expect(DT.close4(r.get(10, 24), want / 255, 1.5 / 255), "stroke \(r.get(10, 24) * 255)")
            #expect(r.get(24, 24) == SIMD4(1, 1, 1, 1), "middle \(r.get(24, 24))")
        }
    }

    /// A knockout reaches through half-transparent pixels as far as they cover, whatever the Fill.
    @Test func aKnockoutReachesThroughByTheLayersCoverage() {
        var d = Self.document(.u8, .normal, fill: 0.5, grouped: false, overlay: nil)
        d.layers[0].locks.transparency = true
        d.layers[0].locks.position = true
        d.layers.insert(DT.solidLayer("over", d.bounds, SIMD4(240.0 / 255, 220.0 / 255, 60.0 / 255, 1)), at: 1)
        d.layers[2].advanced.knockout = .deep
        Self.expect(d, x: 40, first: 1, [SIMD3(190, 162, 50), SIMD3(207, 172, 72), SIMD3(225, 157, 52), SIMD3(197, 177, 95)], "half covered")
        Self.expect(d, x: 8, first: 1, [SIMD3(140, 105, 40), SIMD3(174, 124, 84), SIMD3(210, 95, 45), SIMD3(155, 135, 130)], "covered")
    }

    /// With Transparency Shapes Layer off, a layer without effects blends its transparency as Fill in the special modes too.
    @Test func withoutTransparencyShapingHalfCoverageIsHalfFill() {
        for mode in [BlendMode.difference, .linearBurn, .colorDodge] {
            var whole = Self.document(.u8, mode, fill: Self.half, grouped: false, overlay: nil), partial = Self.document(.u8, mode, fill: 1, grouped: false, overlay: nil)
            whole.layers[1].advanced.transparencyShapes = false
            partial.layers[1].advanced.transparencyShapes = false
            let (w, p) = (DT.render(whole, name: "\(mode) half Fill"), DT.render(partial, name: "\(mode) half covered"))
            for i in Int32(0)..<6 { #expect(DT.close4(w.get(8, i * 8 + 4), p.get(40, i * 8 + 4), 1.01 / 255), "\(mode), stripe \(i)") }
        }
    }

    /// Type below 100 % Fill: a plain mix, not one in the text blending space, but in Normal mode.
    @Test func typeTakesItsFillPlainly() {
        let space = BlendSpace(lab: false, hdr: false, ps8: true)
        for (back, want) in [(Self.stripes[2], SIMD3<Float>(119, 94, 74)), (Self.stripes[3], SIMD3(186, 51, 29)), (Self.stripes[4], SIMD3(84, 110, 127))] {
            let p = PSBlend.compositeFill(.multiply, SIMD4(back / 255, 1), SIMD4(Self.a / 255, 1), opacity: 1, fill: 0.5, gamma: 1.45, space) * 255
            #expect(max(abs(p.x - want.x), abs(p.y - want.y), abs(p.z - want.z)) <= 1, "\(p), Photoshop \(want)")
        }
        let (b, s) = (SIMD4(Self.stripes[1] / 255, 1), SIMD4(Self.a / 255, 1))
        #expect(PSBlend.compositeFill(.normal, b, s, opacity: 1, fill: 0.5, gamma: 1.45, space) == PSBlend.compositeGamma(.normal, b, s, 0.5, 1.45, space))
    }

    /// Fill in Lab pulls a and b toward no colour: a vanishing layer leaves the backdrop's colours, not only its lightness.
    @Test func inLabFillKeepsTheBackdropsColour() {
        let lab = BlendSpace(lab: false, hdr: false, native: .lab, ps8: true), (b, s) = (SIMD3<Float>(0.4, 0.7, 0.3), SIMD3<Float>(0.6, 0.35, 0.8))
        for mode in [BlendMode.linearBurn, .linearDodge] {
            let none = PSBlend.blendRGBFill(mode, b, s, fill: 0, lab), half = PSBlend.blendRGBFill(mode, b, s, fill: 0.5, lab)
            #expect(simd_reduce_max(abs(none - b)) < 1e-5, "\(mode): \(none)")
            #expect(abs(half.y - (b.y + (s.y - 128 / 255) / 2)) < 1e-5 && abs(half.z - (b.z + (s.z - 128 / 255) / 2)) < 1e-5, "\(mode): \(half)")
        }
    }

    /// Difference has Fill in its blend in 8-bit documents alone.
    @Test func differenceTakesFillAsOpacityButIn8Bit() {
        #expect(PSBlend.fillJoinsBlend(.difference, BlendSpace(lab: false, hdr: false, ps8: true)))
        for space in [BlendSpace(lab: false, hdr: false, ps8: false), BlendSpace(lab: false, hdr: true, ps8: false)] {
            #expect(!PSBlend.fillJoinsBlend(.difference, space) && PSBlend.fillJoinsBlend(.linearBurn, space))
        }
    }
}
