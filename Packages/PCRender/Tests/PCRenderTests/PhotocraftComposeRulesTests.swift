// Compositing rules photocraft measured against Photoshop after the port's base (AB-T-0685), ported with
// upstream's tests. Each document renders on the CPU and is checked against Metal (`DT.render`).
// Port of photocraft-compose tests, MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.

import Foundation
import Testing
import PCDocument
import PCFoundation
@testable import PCRender

@Suite struct PhotocraftComposeRulesTests {
    /// photocraft #7360: a gloss contour that starts high (Rolling Slope - Descending) left a
    /// bevelled shape's flat face at the full Overlay highlight, (255, 40, 42) on a (151, 22, 23)
    /// fill, where Photoshop leaves the face at the fill colour. The contour maps the shading, so the
    /// flat face stays neutral and only the slopes are shaded.
    @Test func aGlossContourLeavesTheFlatFaceOfABevelUnlit() {
        let fill = DT.rgba(151.0 / 255, 22.0 / 255, 23.0 / 255)
        let rolling = Contour.custom(.init(name: "Rolling Slope - Descending", points: [(0.0078, 1.0), (0.2078, 0.3922), (0.3804, 0.4196),
                                                                                       (0.7020, 0.6), (0.9882, 0.0)]
            .map { CurvePoint(input: Float($0.0), output: Float($0.1)) }))
        func doc(_ gloss: Contour) -> Document {
            var d = DT.docWhite(40, 40)
            var l = DT.solidLayer("sq", DT.rect(10, 10, 30, 30), fill)
            l.effects.items = [.bevelEmboss(Bevel(style: .innerBevel, technique: .chiselHard, depth: 1.47, up: false, size: 3, soften: 0,
                                                  angle: 90, altitude: 30, useGlobalLight: false, glossContour: gloss,
                                                  highlight: FxCommon(.overlay, 1), highlightColor: .white,
                                                  shadow: FxCommon(.overlay, 0.16), shadowColor: .black))]
            d.layers.append(l)
            return d
        }
        let d = DT.render(doc(rolling))
        for (x, y) in [(Int32(20), Int32(20)), (16, 22), (24, 16)] {
            #expect(DT.close4(d.get(x, y), fill), "flat face (\(x),\(y)) keeps the fill: \(d.get(x, y) * 255)")
        }
        #expect(DT.close4(DT.render(doc(.linear)).get(20, 20), fill), "Linear leaves the flat face too")
        #expect(!DT.close4(d.get(20, 11), fill), "the slopes are still shaded")
    }
}
