// Port of photocraft-compose (crates/compose/src/effects/stroke_shape_burst_tests.rs, #14999), MIT OR Apache-2.0,
// © ArtCraft Team and the PhotoCraft contributors. The numbers are Photoshop 28.1's (batch M6). `DT.render`
// also checks the GPU against the CPU reference on every render.

import Foundation
import Testing
import PCDocument
import PCFoundation
@testable import PCRender

@Suite struct StrokeShapeBurstTests {
    /// 400 × 300 RGB, a grey Background, an orange rectangle at x 100..<300, y 75..<225 with a black-to-white 20 px gradient
    /// stroke.
    static func fixture(_ position: StrokePosition, _ style: GradientStyle, reverse: Bool = false) -> Document {
        let grey: Float = 128.0 / 255
        var d = Document(name: "Shape Burst", size: PixelSize(width: 400, height: 300), mode: .rgb, depth: .u8)
        d.layers = [DT.solidLayer("Background", d.bounds, SIMD4(grey, grey, grey, 1)), DT.solidLayer("Orange", DT.rect(100, 75, 300, 225), SIMD4(1, grey, 0, 1))]
        let g = StyleGradient(stops: [ColorStop(0, .black), ColorStop(1, .white)], style: style, angle: 90, reverse: reverse)
        d.layers[1].effects.items = [.stroke(StrokeFx(common: FxCommon(.normal, 1), size: 20, position: position, paint: .gradient(g)))]
        return d
    }

    /// The red channel at each point, 0...255.
    static func red(_ d: Document, _ at: [(Int32, Int32)], name: String = #function) -> [Int] {
        let b = DT.render(d, name: name)
        return at.map { Int((b.get($0.0, $0.1).x * 255).rounded()) }
    }

    static func column(_ d: Document, _ x: Int32, _ ys: StrideTo<Int32>) -> [Int] { red(d, ys.map { (x, $0) }) }
    static func row(_ d: Document, _ y: Int32, _ xs: StrideTo<Int32>) -> [Int] { red(d, xs.map { ($0, y) }) }

    static func near(_ got: [Int], _ want: [Int], _ what: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(got.count == want.count && zip(got, want).allSatisfy { abs($0 - $1) <= 4 }, "\(what): \(got), expected \(want)", sourceLocation: sourceLocation)
    }

    static let rising = [13, 37, 61, 86, 110, 134, 158, 183, 207, 231], falling = [243, 219, 195, 171, 146, 122, 98, 73, 49, 25]

    /// Black at the outer edge, light next to the shape, on all four sides.
    @Test func outsideRunsTowardsTheShape() {
        let d = Self.fixture(.outside, .shapeBurst)
        Self.near(Self.column(d, 200, stride(from: 55, to: 74, by: 2)), Self.rising, "top band")
        Self.near(Self.column(d, 200, stride(from: 225, to: 244, by: 2)), Self.falling, "bottom band")
        Self.near(Self.row(d, 150, stride(from: 80, to: 99, by: 2)), Self.rising, "left band")
        Self.near(Self.row(d, 150, stride(from: 300, to: 319, by: 2)), Self.falling, "right band")
    }

    @Test func insideStartsAtTheLayersEdge() {
        Self.near(Self.column(Self.fixture(.inside, .shapeBurst), 200, stride(from: 75, to: 94, by: 2)), [12, 36, 60, 84, 109, 133, 157, 182, 206, 230], "top band")
    }

    @Test func centerRunsStraightAcrossTheEdge() {
        Self.near(Self.column(Self.fixture(.center, .shapeBurst), 200, stride(from: 65, to: 84, by: 2)), [12, 35, 58, 82, 105, 128, 151, 174, 198, 221], "top band")
    }

    @Test func itFollowsTheOutlineUnlikeLinear() {
        let sides: [(Int32, Int32)] = [(80, 150), (98, 150), (301, 150), (319, 150)]
        let burst = Self.red(Self.fixture(.outside, .shapeBurst), sides)
        #expect(burst[0] < burst[1] && burst[2] > burst[3], "\(burst)")
        let flat = Self.red(Self.fixture(.outside, .linear), sides)
        #expect(zip(flat, flat.dropFirst()).allSatisfy { abs($0 - $1) <= 2 }, "\(flat)")
    }

    @Test func reverseSwapsTheEnds() {
        let ends: [(Int32, Int32)] = [(200, 56), (200, 72)]
        let plain = Self.red(Self.fixture(.outside, .shapeBurst), ends), reversed = Self.red(Self.fixture(.outside, .shapeBurst, reverse: true), ends)
        #expect(plain[0] < plain[1] && reversed[0] > reversed[1], "\(plain) \(reversed)")
    }
}
