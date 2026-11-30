// photocraft #7074 (AB-T-0685): Minimum / Maximum in CMYK. Port of photocraft-algo's
// `minimum_maximum_treat_cmyk_as_ink`, MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.

import Foundation
import Testing
import PCFoundation
@testable import PCAlgo

@Suite struct InkPolarityTests {
    /// CMYK samples are ink, so Maximum spreads paper white and Minimum spreads ink, as Photoshop does:
    /// Maximum r 1 removes a 1-px C 100 % line on white, Minimum widens it to 3 px. Alpha keeps the usual
    /// polarity (Maximum grows opaque areas, Minimum grows transparent ones). On the CPU and on Metal.
    @Test func minimumMaximumTreatCMYKAsInk() throws {
        for depth in [SampleType.u8, .u16, .f32] {
            var s = QA.flat(depth, QA.R, [0, 0, 0, 0, 1], mode: .cmyk)
            s.fill(PixelRect(x0: 20, y0: 0, x1: 21, y1: 30), with: [1, 0, 0, 0, 1])
            s.setPixel(x: 5, y: 5, [0, 0, 0, 0, 0])
            for preserve in [Preserve.squareness, .roundness] {
                for b in QA.backends {
                    let mx = try QA.run(s, Maximum(radius: 1, preserve: preserve), on: b)
                    for x in Int32(17)..<24 {
                        #expect(abs(mx.pixel(x: x, y: 15)[0]) < 1e-6, "\(depth) \(preserve) \(b) Maximum C at x \(x): \(mx.pixel(x: x, y: 15))")
                    }
                    #expect(abs(mx.pixel(x: 5, y: 5)[4] - 1) < 1e-6, "\(depth) \(preserve) \(b) Maximum grows alpha")
                    let mn = try QA.run(s, Minimum(radius: 1, preserve: preserve), on: b)
                    for x in Int32(17)..<24 {
                        let want: Float = (19...21).contains(x) ? 1 : 0
                        #expect(abs(mn.pixel(x: x, y: 15)[0] - want) < 1e-6, "\(depth) \(preserve) \(b) Minimum C at x \(x): \(mn.pixel(x: x, y: 15))")
                    }
                    #expect(abs(mn.pixel(x: 6, y: 5)[4]) < 1e-6, "\(depth) \(preserve) \(b) Minimum shrinks alpha")
                }
            }
        }
    }

    /// Without alpha (one GPU plane holding C, M, Y and K): a K line spreads with Minimum and goes with
    /// Maximum, the same as the CPU.
    @Test func minimumMaximumTreatCMYKAsInkWithoutAlpha() throws {
        var s = QA.flat(.u8, QA.R, [0, 0, 0, 0], mode: .cmyk, alpha: false)
        s.fill(PixelRect(x0: 20, y0: 0, x1: 21, y1: 30), with: [0, 0, 0, 1])
        for b in QA.backends {
            let mx = try QA.run(s, Maximum(radius: 1, preserve: .squareness), on: b)
            #expect(abs(mx.pixel(x: 20, y: 15)[3]) < 1e-6, "\(b) Maximum K: \(mx.pixel(x: 20, y: 15))")
            let mn = try QA.run(s, Minimum(radius: 1, preserve: .squareness), on: b)
            #expect(abs(mn.pixel(x: 19, y: 15)[3] - 1) < 1e-6 && abs(mn.pixel(x: 18, y: 15)[3]) < 1e-6, "\(b) Minimum K: \(mn.pixel(x: 19, y: 15))")
        }
    }
}
