// The live shapes photocraft added after the port's base: the triangle (#13350), a polygon's corner radius (#13308) and
// the arrow line (#6408, #13258).
// Ports photocraft-vector's tests (crates/vector/src/shapes.rs tests, triangle_box_geometry_tests.rs,
// line_arrow_concavity_tests.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.

import Foundation
import PCDocument
import PCFoundation
import Testing
@testable import PCPlatform

private func anchors(_ p: VectorPath, _ i: Int = 0) -> [SIMD2<Double>] { p.subpaths[i].knots.map { SIMD2($0.anchor.x, $0.anchor.y) } }
private func near(_ a: [SIMD2<Double>], _ b: [(Double, Double)], _ tol: Double) -> Bool {
    a.count == b.count && zip(a, b).allSatisfy { abs($0.x - $1.0) <= tol && abs($0.y - $1.1) <= tol }
}

@Suite struct LiveShapeKindsTests {
    // MARK: Triangle

    @Test func theTriangleFillsItsBoxApexThenBottomRightThenBottomLeft() {
        let p = LiveShape.triangle(400, 300, 200, 100)
        #expect(p.subpaths.count == 1 && p.subpaths[0].closed)
        #expect(near(anchors(p), [(500, 300), (600, 400), (400, 400)], 0))
        #expect(p.subpaths[0].knots.allSatisfy { $0.inCtrl == $0.anchor && $0.outCtrl == $0.anchor })
        #expect(near(anchors(LiveShape.triangle(400, 300, 100, 100)), [(450, 300), (500, 400), (400, 400)], 0))
        #expect(near(anchors(LiveShape.triangle(300, 250, 200, 100)), [(400, 250), (500, 350), (300, 350)], 0))
    }

    @Test func aNegativeSizeExtendsFromTheOriginWithTheApexStillUp() {
        #expect(LiveShape.triangle(600, 400, -200, -100) == LiveShape.triangle(400, 300, 200, 100))
    }

    @Test func aRadiusOf20RoundsWithArcsTangentToTheEdges() {
        let p = LiveShape.triangle(rect: SIMD4(400, 300, 200, 100), cornerRadius: 20).path
        #expect(near(anchors(p), [(485.858, 314.142), (514.142, 314.142), (565.858, 365.858), (551.716, 400), (448.284, 400), (434.142, 365.858)], 1e-3))
        let k = p.subpaths[0].knots
        #expect(k[1].outCtrl == k[1].anchor && k[2].inCtrl == k[2].anchor)
    }

    @Test func aHugeRadiusIsCappedAndZeroOrNaNStaysSharp() {
        let rect = SIMD4<Double>(400, 300, 200, 100)
        let huge = LiveShape.triangle(rect: rect, cornerRadius: 1e9).path
        #expect(huge.subpaths[0].knots.count == 6)
        #expect(huge.subpaths[0].knots.allSatisfy { $0.anchor.x.isFinite && $0.anchor.y.isFinite })
        for r in [0, Double.nan] {
            #expect(LiveShape.triangle(rect: rect, cornerRadius: r).path == LiveShape.triangle(400, 300, 200, 100))
        }
    }

    // MARK: Corner radius

    /// The point at `t` of the cubic leaving `a` towards `b`.
    private func at(_ a: Knot, _ b: Knot, _ t: Double) -> SIMD2<Double> {
        let u = 1 - t
        let w = [u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t]
        let p = [a.anchor, a.outCtrl, b.inCtrl, b.anchor]
        return SIMD2(zip(p, w).reduce(0) { $0 + $1.0.x * $1.1 }, zip(p, w).reduce(0) { $0 + $1.0.y * $1.1 })
    }

    @Test func aRoundedTriangleHasOneArcPerVertexOnATrueCircle() throws {
        let sharp = LiveShape.polygon(0, 0, 300, 300, 3, 1)
        #expect(sharp.subpaths[0].knots.count == 3)
        let k = LiveShape.roundCorners(sharp, 20) { _ in true }.subpaths[0].knots
        #expect(k.count == 6, "two knots per rounded vertex")
        let verts = anchors(sharp)
        for i in 0 ..< 3 {
            let f = try #require(LiveShape.fillet(verts[(i + 2) % 3], verts[i], verts[(i + 1) % 3], 20))
            #expect(abs(f.radius - 20) < 1e-9)
            #expect(SIMD2(k[2 * i].anchor.x, k[2 * i].anchor.y) == f.from)
            for t in [0.25, 0.5, 0.75] {
                let q = at(k[2 * i], k[2 * i + 1], t) - f.centre
                #expect(abs(hypot(q.x, q.y) - 20) < 0.1, "vertex \(i) t \(t)")
            }
        }
        // The edges between the arcs stay straight.
        #expect(k[1].outCtrl == k[1].anchor && k[2].inCtrl == k[2].anchor)
    }

    @Test func hugeRadiiAreCappedAndZeroStaysSharp() {
        let sharp = LiveShape.polygon(0, 0, 100, 100, 6, 1)
        #expect(LiveShape.roundCorners(sharp, 0) { _ in true } == sharp)
        #expect(LiveShape.roundCorners(sharp, .nan) { _ in true } == sharp)
        let k = LiveShape.roundCorners(sharp, 1e9) { _ in true }.subpaths[0].knots
        #expect(k.count == 12)
        // Capped: the tangent points of neighbouring vertices meet halfway along each edge.
        for i in stride(from: 1, to: k.count - 1, by: 2) {
            #expect(hypot(k[i].anchor.x - k[i + 1].anchor.x, k[i].anchor.y - k[i + 1].anchor.y) < 1e-6)
        }
        #expect(k.allSatisfy { $0.anchor.x.isFinite && $0.anchor.y.isFinite })
    }

    @Test func aStarRoundsItsOuterVerticesOnly() {
        let p = LiveShape.polygon(rect: SIMD4(0, 0, 200, 200), sides: 5, starRatio: 0.5, cornerRadius: 6).path
        #expect(p.subpaths[0].knots.count == 15)
        // Without a radius the path is what it was before the field existed.
        #expect(LiveShape.polygon(rect: SIMD4(0, 0, 200, 200), sides: 5, starRatio: 0.5).path == LiveShape.polygon(0, 0, 200, 200, 5, 0.5))
    }

    // MARK: Arrow line

    @Test func rejectsNonFiniteArrowheadCoordinates() {
        let p = LiveShape.arrowLine(SIMD2(1.5e308, 0), SIMD2(1.5e308, 200), 8, start: false, end: true, width: .greatestFiniteMagnitude, length: 50, concavity: 0)
        #expect(p.subpaths.isEmpty)
    }

    @Test func preservesScaledHeadDimensionsAboveTheUILimit() {
        let p = LiveShape.arrowLine(SIMD2(0, 0), SIMD2(20000, 0), 8, start: false, end: true, width: 5200, length: 5200, concavity: 0)
        let head = p.subpaths[1].knots
        #expect(abs(head[1].anchor.x - 14800) < 1e-6 && abs(head[1].anchor.y - 2600) < 1e-6)
    }

    @Test func aLiveArrowCanBeRegeneratedAfterAnEdit() {
        let before = LiveShape.arrowLine(from: SIMD2(10, 10), to: SIMD2(200, 10), weight: 4, start: false, end: true, width: 31, length: 31, concavity: 50).path
        #expect(before.subpaths.count == 2)
        let after = LiveShape.arrowLine(from: SIMD2(10, 10), to: SIMD2(200, 10), weight: 4, start: false, end: true, width: 60, length: 31, concavity: 50).path
        #expect(before != after)
    }

    @Test func withoutHeadsAnArrowIsTheOrdinaryLine() {
        let a = SIMD2<Double>(400, 300), b = SIMD2<Double>(600, 300)
        #expect(LiveShape.arrowLine(a, b, 4, start: false, end: false, width: 5, length: 10, concavity: 0) == LiveShape.line(a, b, 4))
        // Both heads: a shaft and two heads; a flat head's rear edge sits `length` behind its tip.
        let p = LiveShape.arrowLine(a, b, 4, start: true, end: true, width: 5, length: 10, concavity: 0)
        #expect(p.subpaths.count == 3)
        #expect(near(anchors(p, 2), [(600, 300), (590, 302.5), (590, 300), (590, 297.5)], 1e-9))
        // A positive concavity bends the rear edge's middle toward the tip by that share of the length.
        let bent = LiveShape.arrowLine(a, b, 4, start: false, end: true, width: 5, length: 10, concavity: 50)
        #expect(near([anchors(bent, 1)[2]], [(595, 300)], 1e-9))
        // Out-of-range values are clamped to ±50 %.
        #expect(LiveShape.arrowLine(a, b, 4, start: false, end: true, width: 5, length: 10, concavity: 100) == bent)
    }
}
