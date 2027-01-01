// The colour profile of a Color Lookup layer with a table (`clrL`'s `profile`): the same table as an ICC device link,
// RGB in and RGB out. Photoshop draws the layer from this profile alone, not from the LUT file beside it: without one it
// opens the layer as an empty pixel layer (AB-T-0830).
//
// New in the port (photocraft writes an empty `profile`, its issue #8839). Written from the ICC specification
// (ICC.1:2010, profile version 4.3: 7.2 header, 8.6 DeviceLink, 10.12 lutAToBType). That Photoshop wants a device link,
// and its `mAB ` layout, are facts from Patchy's docs/adjustment-kinds.md (MIT, © Seth A. Robinson) and the measurements
// in photocraft #8839. No bytes of a Photoshop profile were used. MIT OR Apache-2.0.

import Foundation
import PCIOCore
import PCPSD

extension AdjustMap {
    enum LookupProfile {
        /// The device link for a `size`³ table (RGB triplets in 0...1, red varying fastest), or nil when ICC can't hold
        /// it (a grid has at most 255 points a side) or the table is short.
        ///
        /// One `A2B0` tag of type `mAB `: identity A curves, the table as a 16-bit CLUT, identity M curves, an identity
        /// matrix and identity B curves. Values outside 0...1 are clamped; a NaN is written as 0.
        static func deviceLink(size n: Int, table: [Float]) -> [UInt8]? {
            guard (2 ... 255).contains(n), table.count >= n * n * n * 3 else { return nil }
            let tags: [(String, [UInt8])] = [
                ("desc", localized("Color Lookup")),
                ("cprt", localized("No copyright claimed for this profile. Generated from the layer's lookup table.")),
                ("pseq", sequence()),
                ("A2B0", lutAToB(n, table)),
            ]
            let tableEnd = 128 + 4 + 12 * tags.count
            var directory = u32(UInt32(tags.count)), body: [UInt8] = []
            body.reserveCapacity(tags.reduce(0) { $0 + $1.1.count + 3 })
            for (key, data) in tags {
                directory += Array(key.utf8) + u32(UInt32(tableEnd + body.count)) + u32(UInt32(data.count))
                body += data
                pad4(&body)
            }
            return header(size: tableEnd + body.count) + directory + body
        }

        // MARK: Parts

        /// 7.2: 128 bytes. The data space and the "PCS" of a device link are the spaces it goes from and to. The date is
        /// fixed, so the same table always gives the same bytes; the profile ID is left 0 (not calculated).
        private static func header(size: Int) -> [UInt8] {
            var h = u32(UInt32(size)) + u32(0) + u32(0x0430_0000)
            h += Array("linkRGB RGB ".utf8)
            for v: UInt16 in [2026, 1, 1, 0, 0, 0] { h += u16(v) }
            h += Array("acsp".utf8)
            h += [UInt8](repeating: 0, count: 28) // platform, flags, manufacturer, model, attributes, intent 0 (perceptual)
            for v: UInt32 in [0xF6D6, 0x1_0000, 0xD32D] { h += u32(v) } // the PCS illuminant, D50
            return h + [UInt8](repeating: 0, count: 128 - h.count)
        }

        /// 10.13 `mluc` with one record, US English.
        private static func localized(_ s: String) -> [UInt8] {
            let text = s.utf16.flatMap(u16)
            return Array("mluc".utf8) + u32(0) + u32(1) + u32(12) + Array("enUS".utf8) + u32(UInt32(text.count)) + u32(28) + text
        }

        /// 10.17 `pseq`, required in a device link: one unnamed description, since the table comes from no profile.
        private static func sequence() -> [UInt8] {
            let unnamed = localized("")
            return Array("pseq".utf8) + u32(0) + u32(1) + [UInt8](repeating: 0, count: 20) + unnamed + unnamed
        }

        /// 10.12 `mAB `. Offsets count from the start of the tag, and every element starts on a multiple of 4.
        private static func lutAToB(_ n: Int, _ table: [Float]) -> [UInt8] {
            /// 10.5 `curv` with no entries: the identity.
            let identity = Array("curv".utf8) + u32(0) + u32(0)
            /// 10.15 `para`, function 0 (Y = X^g) with g = 1.
            let gammaOne = Array("para".utf8) + u32(0) + u16(0) + u16(0) + u32(0x1_0000)
            let b = identity + identity + identity
            let matrix = [1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0].flatMap { u32($0 == 1 ? 0x1_0000 : 0) }
            let m = b
            let bAt = 32, matrixAt = bAt + b.count, mAt = matrixAt + matrix.count, clutAt = mAt + m.count
            var clut = [UInt8](repeating: UInt8(n), count: 3) + [UInt8](repeating: 0, count: 13) + [2, 0, 0, 0]
            clut.reserveCapacity(20 + n * n * n * 6 + 2)
            // ICC varies the last channel (blue) fastest; the document's table varies red fastest.
            for r in 0 ..< n {
                for g in 0 ..< n {
                    for b in 0 ..< n {
                        let at = ((b * n + g) * n + r) * 3
                        for k in 0 ..< 3 {
                            let v = unit16(table[at + k])
                            clut.append(UInt8(v >> 8))
                            clut.append(UInt8(v & 0xFF))
                        }
                    }
                }
            }
            pad4(&clut)
            var out = Array("mAB ".utf8) + u32(0) + [3, 3, 0, 0]
            for at in [bAt, matrixAt, mAt, clutAt, clutAt + clut.count] { out += u32(UInt32(at)) }
            return out + b + matrix + m + clut + gammaOne + gammaOne + gammaOne
        }

        private static func unit16(_ v: Float) -> UInt16 { v.isNaN ? 0 : UInt16((min(max(v, 0), 1) * 65535).rounded()) }
        private static func u16(_ v: UInt16) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xFF)] }
        private static func u32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
        private static func pad4(_ b: inout [UInt8]) { while b.count % 4 != 0 { b.append(0) } }
    }

    /// Whether `data` is a `clrL` block with a LUT file but no profile, as this writer made them up to PhotoCraftNative
    /// 0.29.0 and photocraft still does. Photoshop opens such a layer as an empty pixel layer.
    public static func lookupLacksProfile(_ data: [UInt8]) -> Bool {
        guard data.count > 2, data[0] == 0, data[1] == 1, let desc = Blocks.parsePrefixVersioned(Array(data[2...])),
              case let .rawData(file)? = desc["LUT3DFileData"], !file.isEmpty else { return false }
        if case let .rawData(profile)? = desc["profile"] { return profile.isEmpty }
        return desc["profile"] == nil
    }

    /// `data`, a `clrL` block, with its profile emptied if that is an RGB one, and nil for any other block. Photoshop
    /// 28.1 refuses a whole CMYK or Lab file for such a profile, and opens it without one (AB-T-0830).
    public static func lookupWithoutRGBProfile(_ data: [UInt8]) -> [UInt8]? {
        guard data.count > 2, data[0] == 0, data[1] == 1, var desc = Blocks.parsePrefixVersioned(Array(data[2...])),
              let i = desc.items.firstIndex(where: { $0.key == PSDDescriptor.ID("profile") }), case let .rawData(profile) = desc.items[i].value,
              profile.count >= 20, Array(profile)[16 ..< 20].elementsEqual("RGB ".utf8) else { return nil }
        desc.items[i].value = .rawData(Data())
        return [0, 1] + Blocks.versionedBytes(desc)
    }
}
