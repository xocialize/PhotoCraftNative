// The device link of a Color Lookup layer (`AdjustMap.LookupProfile`, AB-T-0830), read back by ColorSync, which shares
// no code with the writer. New in the port. MIT OR Apache-2.0.

@preconcurrency import ColorSync
import Foundation
import PCDocument
import PCIOCore
import PCPSD
import Testing
@testable import PCIOMaps

@Suite struct LookupProfileTests {
    typealias A = Adjustment

    /// Every axis and every output differs, so a swapped axis or output can't hide.
    static func affine(_ c: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(0.10 + 0.50 * c.x + 0.20 * c.y, 0.05 + 0.60 * c.y + 0.10 * c.z, 0.15 + 0.55 * c.z + 0.10 * c.x)
    }

    static func bent(_ c: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(0.05 + 0.50 * c.x * c.y + 0.20 * c.z, 0.10 + 0.45 * c.y * c.z + 0.15 * c.x, 0.03 + 0.60 * c.z * c.x + 0.20 * c.y)
    }

    /// Runs 16-bit RGB colours through a device link with ColorSync.
    static func colorSync(_ profile: [UInt8], _ colors: [SIMD3<Float>]) throws -> [SIMD3<Float>] {
        var error: Unmanaged<CFError>?
        let made = ColorSyncProfileCreate(Data(profile) as CFData, &error)?.takeRetainedValue()
        let link = try #require(made, "ColorSync refused the profile: \(String(describing: error?.takeRetainedValue()))")
        let step: [CFString: Any] = [
            kColorSyncProfile.takeUnretainedValue(): link,
            kColorSyncRenderingIntent.takeUnretainedValue(): kColorSyncRenderingIntentPerceptual.takeUnretainedValue(),
            kColorSyncTransformTag.takeUnretainedValue(): kColorSyncTransformDeviceToDevice.takeUnretainedValue(),
        ]
        let options = [kColorSyncConvertQuality.takeUnretainedValue(): kColorSyncBestQuality.takeUnretainedValue()] as CFDictionary
        let transform = try #require(ColorSyncTransformCreate([step as CFDictionary] as CFArray, options)?.takeRetainedValue(), "no transform")
        let input = colors.flatMap { c in [c.x, c.y, c.z] }
        var output = [Float](repeating: 0, count: input.count)
        let row = colors.count * 12
        let layout = ColorSyncDataLayout(kColorSyncByteOrder32Little) | kColorSyncAlphaNone.rawValue
        let ok = input.withUnsafeBytes { src in
            output.withUnsafeMutableBytes { dst in
                ColorSyncTransformConvert(transform, colors.count, 1, dst.baseAddress!, kColorSync32BitFloat, layout, row,
                                          src.baseAddress!, kColorSync32BitFloat, layout, row, nil)
            }
        }
        #expect(ok, "ColorSync couldn't convert")
        return stride(from: 0, to: output.count, by: 3).map { SIMD3(output[$0], output[$0 + 1], output[$0 + 2]) }
    }

    /// Each node of the table comes back from the right place, at several sizes, for a table whose channels all differ.
    @Test(arguments: [2, 3, 5, 17, 33]) func colorSyncReadsEveryNode(_ n: Int) throws {
        for (name, f) in [("affine", Self.affine), ("bent", Self.bent)] {
            let file = AdjustMap.LutFile.fromFn(name, n, f)
            let profile = try #require(AdjustMap.LookupProfile.deviceLink(size: n, table: file.data))
            let nodes = (0 ..< n * n * n).map { i in SIMD3(Float(i % n), Float(i / n % n), Float(i / n / n)) / Float(n - 1) }
            let got = try Self.colorSync(profile, nodes)
            var worst: Float = 0
            for (c, o) in zip(nodes, got) { worst = max(worst, (o - f(c)).max(), (f(c) - o).max()) }
            #expect(worst < 1.0 / 4096, "\(name) \(n)³: \(worst * 255) levels of 255 off")
        }
    }

    @Test func theProfileIsAnRGBDeviceLink() throws {
        let p = try #require(AdjustMap.LookupProfile.deviceLink(size: 3, table: AdjustMap.LutFile.identity(3).data))
        func be32(_ at: Int) -> Int { p[at ..< at + 4].reduce(0) { $0 << 8 | Int($1) } }
        func text(_ at: Int) -> String { String(decoding: p[at ..< at + 4], as: UTF8.self) }
        #expect(be32(0) == p.count && p.count % 4 == 0)
        #expect([text(12), text(16), text(20), text(36)] == ["link", "RGB ", "RGB ", "acsp"])
        #expect(p[8] == 4, "profile version 4")
        var end = 128 + 4 + 12 * be32(128)
        var tags: [String] = []
        for i in 0 ..< be32(128) {
            let at = 132 + 12 * i, offset = be32(at + 4), length = be32(at + 8)
            tags.append(text(at))
            #expect(offset % 4 == 0 && offset == end, "\(text(at)) starts where the last one ended")
            end = offset + (length + 3) / 4 * 4
        }
        #expect(end == p.count)
        #expect(Set(tags) == ["desc", "cprt", "pseq", "A2B0"], "the tags ICC asks of a device link")
        #expect(AdjustMap.LookupProfile.deviceLink(size: 3, table: AdjustMap.LutFile.identity(3).data) == p, "the same bytes every time")
    }

    @Test func tablesICCCantHoldHaveNoProfile() throws {
        #expect(AdjustMap.LookupProfile.deviceLink(size: 1, table: [0, 0, 0]) == nil)
        #expect(AdjustMap.LookupProfile.deviceLink(size: 256, table: [Float](repeating: 0, count: 256 * 256 * 256 * 3)) == nil)
        #expect(AdjustMap.LookupProfile.deviceLink(size: 2, table: [0, 0, 0]) == nil, "a short table")
        // Values outside 0...1 are clamped, and a NaN is 0.
        let wild: [Float] = (0 ..< 8).flatMap { _ in [-1, 2, .nan] as [Float] }
        let out = try Self.colorSync(#require(AdjustMap.LookupProfile.deviceLink(size: 2, table: wild)), [SIMD3(0.3, 0.6, 0.9)])
        #expect(out == [SIMD3(0, 1, 0)])
    }

    /// The block holds the profile of its own table, under Photoshop's key for the name, and older blocks without one
    /// are told apart.
    @Test func theBlockCarriesTheProfile() throws {
        let file = AdjustMap.LutFile.fromFn("t", 5, Self.bent)
        let adj = A.colorLookup(A.ColorLookup(name: "Look", lut: file.data, size: 5, tetrahedral: false, dither: true))
        let block = try #require(AdjustMap.write(adj).first)
        let desc = try #require(Blocks.parsePrefixVersioned(Array(block.data[2...])))
        #expect(Blocks.textOf(desc, "Nm  ") == "Look")
        #expect(desc["profile"] == .rawData(Data(try #require(AdjustMap.LookupProfile.deviceLink(size: 5, table: file.data)))))
        #expect(!AdjustMap.lookupLacksProfile(block.data))
        #expect(!AdjustMap.lookupLacksProfile(AdjustMap.photoshopEmptyLookup), "no table chosen: Photoshop's own block")
        #expect(!AdjustMap.lookupLacksProfile([0, 2, 0, 0]) && !AdjustMap.lookupLacksProfile([]))
        for old in [desc.without("profile").with("profile", .rawData(Data())), desc.without("profile")] {
            #expect(AdjustMap.lookupLacksProfile([0, 1] + Blocks.versionedBytes(old)))
        }
    }
}

private extension PSDDescriptor {
    func without(_ key: String) -> PSDDescriptor {
        var d = self
        d.items.removeAll { $0.key == PSDDescriptor.ID(key) }
        return d
    }
}
