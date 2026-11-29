// The decoded-pixel budget of one Affinity import, across its embedded images and their resampled
// surfaces. Ported from photocraft (crates/io/src/affinity.rs tests, #5599, after this port's
// base), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.

import Foundation
@testable import PCAffinity
import PCDocument
import PCFoundation
@testable import PCIOAffinity
import PCIOCore
import Testing

@Suite struct AffinityPixelBudgetTests {
    /// A transparent 64×64 page holding one image node per entry; the identity transform maps each
    /// image onto the page's top-left corner.
    static func document(_ images: [(UInt32, UInt32, Affinity.Pixels)]) -> Affinity.Document {
        let nodes = images.enumerated().map { i, img in
            Affinity.Node(classTag: "ImgN", name: "Image \(i)", visible: true, locked: false, opacity: 1, blend: .normal,
                          kind: .image(Affinity.Image(width: img.0, height: img.1, pixels: img.2, transform: .identity)),
                          mask: nil, pixelMask: nil, children: [])
        }
        return Affinity.Document(dpi: 72, spreads: [Affinity.Spread(bounds: Affinity.Rect(x0: 0, y0: 0, x1: 64, y1: 64), pages: [], transparent: true, nodes: nodes)],
                                 savedBy: nil, warnings: [])
    }

    /// photocraft `the_pixel_budget_refuses_what_does_not_fit`.
    @Test func thePixelBudgetRefusesWhatDoesNotFit() throws {
        let b = try AffinityBuilder("budget", Self.document([]), renderer: nil, codec: ImageIOCodec())
        b.pixelBudget = 100
        #expect(b.charge(60))
        #expect(!b.charge(60), "a later image cannot overdraw the import's budget")
        #expect(b.pixelBudget == 40, "a refused charge leaves the budget alone")
    }

    /// photocraft `images_past_the_pixel_budget_are_left_out`: two 64×64 RGBA images cost 16 KiB
    /// each when resampled; a 16 KiB budget admits one and the second is dropped with a warning.
    @Test func imagesPastThePixelBudgetAreLeftOut() throws {
        let px = [UInt8](repeating: 0, count: 64 * 64 * 4)
        let d = Self.document([(64, 64, .rgba8(px)), (64, 64, .rgba8(px))])
        let b = try AffinityBuilder("budget", d, renderer: nil, codec: ImageIOCodec())
        b.pixelBudget = 64 * 64 * 4
        b.document(d)
        #expect(b.doc.layers.count == 1, "the image past the budget must not import")
        #expect(b.warnings.contains { $0.contains("pixel memory") }, "\(b.warnings)")
    }

    /// photocraft `embedded_images_past_the_pixel_budget_are_not_decoded_into_it`: an 8×8 embedded
    /// PNG costs 256 bytes decoded and 256 more resampled.
    @Test func embeddedImagesPastThePixelBudgetAreNotDecodedIntoIt() throws {
        let surface = Surface(format: .rgba8, rect: PixelRect(x0: 0, y0: 0, x1: 8, y1: 8), interleaved: [UInt8](repeating: 255, count: 8 * 8 * 4))
        let png = try ImageIOCodec().encode(surface, rect: PixelRect(x0: 0, y0: 0, x1: 8, y1: 8), as: .png, quality: nil, iccProfile: nil)
        let d = Self.document([(8, 8, .encoded(png))])
        let b = try AffinityBuilder("budget", d, renderer: nil, codec: ImageIOCodec())
        b.pixelBudget = 8 * 8 * 4 - 1
        b.document(d)
        #expect(b.doc.layers.isEmpty, "the embedded image must not import past the budget")
        #expect(b.warnings.contains { $0.contains("pixel memory") }, "\(b.warnings)")
        // The same image imports when the budget covers the decode and the resample.
        let ok = try AffinityBuilder("room", d, renderer: nil, codec: ImageIOCodec())
        ok.pixelBudget = 8 * 8 * 4 * 2
        ok.document(d)
        #expect(ok.doc.layers.count == 1, "within the budget the image imports")
    }
}
