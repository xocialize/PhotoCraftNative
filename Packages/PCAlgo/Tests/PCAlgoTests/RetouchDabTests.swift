// The Dodge, Burn, Sponge, Blur and Sharpen rules (`RetouchDabs`) against numbers read from Photoshop 28.1 (measurement
// batch M7; the one-click greys and colours are photocraft's, #12659, #12663, #12664, #12680, #12640, #12675, which it
// confirmed). PCEngine's `RetouchOracleTests` replays the whole strokes where the measurement files are present.
// New in the port.

import Foundation
@testable import PCAlgo
import Testing

@Suite struct RetouchDabTests {
    struct Tone: Sendable, CustomStringConvertible {
        var burn: Bool, range: ToneRange, exposure: Float, protect: Bool, greys: [Float], colours: [[Float]]
        init(_ burn: Bool, _ range: ToneRange, _ exposure: Float, protect: Bool, _ greys: [Float], _ colours: [[Float]]) {
            (self.burn, self.range, self.exposure, self.protect, self.greys, self.colours) = (burn, range, exposure / 100, protect, greys, colours)
        }
        var description: String { "\(burn ? "Burn" : "Dodge") \(range) \(exposure)\(protect ? ", Protect Tones" : "")" }

        /// `c` (0…255) after `dabs` full dabs.
        func callAsFunction(_ c: SIMD3<Float>, dabs: Int = 1) -> SIMD3<Float> {
            let k = 1 - powf(1 - (protect ? exposure : exposure * Retouch.dabGain), Float(dabs)), v = c / 255
            if protect { return Retouch.protectedTone(v, k, range, burn: burn) * 255 }
            return SIMD3(Retouch.tone(v.x, k, range, burn: burn), Retouch.tone(v.y, k, range, burn: burn), Retouch.tone(v.z, k, range, burn: burn)) * 255
        }
    }
    static let greys: [Float] = [0, 32, 64, 96, 128, 160, 192, 224, 255]
    static let colours: [SIMD3<Float>] = [[200, 40, 40], [40, 160, 60], [40, 60, 200], [220, 170, 140], [230, 200, 40], [90, 50, 30], [180, 200, 230], [128, 64, 192], [255, 0, 0]]
    /// One click of a hard tip on 8-bit pixels.
    static let tones: [Tone] = [
        Tone(true, .shadows, 50, protect: true, [0, 19, 45, 79, 117, 156, 191, 224, 255],
             [[199, 25, 25], [25, 156, 47], [25, 47, 199], [220, 165, 132], [230, 198, 25], [72, 36, 18], [178, 199, 230], [118, 45, 191], [255, 0, 0]]),
        Tone(true, .shadows, 100, protect: true, [0, 6, 27, 63, 107, 151, 190, 224, 255],
             []),
        Tone(true, .midtones, 50, protect: true, [0, 30, 57, 82, 111, 143, 180, 218, 255],
             [[190, 37, 37], [37, 143, 55], [37, 56, 190], [214, 157, 122], [225, 196, 37], [78, 45, 28], [166, 190, 225], [118, 57, 180], [255, 0, 0]]),
        Tone(true, .midtones, 100, protect: true, [0, 29, 50, 69, 93, 127, 168, 213, 255],
             []),
        Tone(true, .highlights, 50, protect: true, [0, 32, 63, 92, 118, 145, 173, 202, 229],
             [[180, 40, 40], [40, 145, 58], [40, 58, 180], [198, 154, 128], [207, 181, 40], [87, 49, 30], [163, 180, 207], [118, 63, 173], [229, 0, 0]]),
        Tone(true, .highlights, 100, protect: true, [0, 32, 63, 88, 108, 131, 155, 180, 204],
             []),
        Tone(true, .shadows, 50, protect: false, [0, 8, 44, 79, 115, 150, 186, 221, 255],
             [[195, 17, 17], [17, 150, 39], [17, 39, 195], [217, 161, 128], [228, 195, 17], [73, 28, 6], [172, 195, 228], [115, 44, 186], [255, 0, 0]]),
        Tone(true, .shadows, 100, protect: false, [0, 0, 18, 58, 98, 137, 177, 217, 255],
             []),
        Tone(true, .midtones, 50, protect: false, [0, 27, 55, 84, 115, 148, 183, 219, 255],
             [[192, 33, 33], [33, 148, 51], [33, 51, 192], [214, 159, 128], [225, 192, 33], [79, 42, 25], [170, 192, 225], [115, 55, 183], [255, 0, 0]]),
        Tone(true, .midtones, 100, protect: false, [0, 21, 45, 72, 103, 136, 174, 213, 255],
             []),
        Tone(true, .highlights, 50, protect: false, [0, 29, 58, 87, 115, 144, 173, 202, 230],
             [[180, 36, 36], [36, 144, 54], [36, 54, 180], [198, 153, 126], [207, 180, 36], [81, 45, 27], [162, 180, 207], [115, 58, 173], [230, 0, 0]]),
        Tone(true, .highlights, 100, protect: false, [0, 26, 51, 77, 103, 129, 154, 180, 205],
             []),
        Tone(false, .shadows, 50, protect: true, [0, 38, 73, 104, 133, 162, 193, 224, 255],
             [[200, 48, 48], [48, 162, 67], [48, 67, 200], [220, 173, 144], [230, 201, 48], [99, 57, 36], [181, 201, 230], [133, 73, 193], [255, 0, 0]]),
        Tone(false, .shadows, 100, protect: true, [0, 45, 83, 113, 139, 164, 193, 224, 255],
             []),
        Tone(false, .midtones, 50, protect: true, [0, 34, 71, 110, 145, 177, 204, 230, 255],
             [[210, 43, 43], [43, 177, 65], [43, 64, 210], [226, 183, 158], [235, 204, 43], [102, 55, 32], [194, 210, 235], [138, 71, 204], [255, 0, 0]]),
        Tone(false, .midtones, 100, protect: true, [0, 35, 78, 123, 163, 193, 216, 235, 255],
             []),
        Tone(false, .highlights, 50, protect: true, [0, 32, 65, 106, 153, 197, 239, 255, 255],
             [[249, 40, 40], [40, 197, 66], [40, 66, 249], [255, 193, 157], [255, 220, 35], [98, 53, 30], [198, 221, 255], [152, 65, 239], [255, 0, 0]]),
        Tone(false, .highlights, 100, protect: true, [0, 32, 67, 117, 177, 233, 255, 255, 254],
             []),
    ]

    @Test(arguments: tones) func aClickTonesAsPhotoshopDoes(_ t: Tone) {
        for (v, want) in zip(Self.greys, t.greys) {
            let got = t(SIMD3(repeating: v)).x
            #expect(abs(got - want) <= 1.6, "\(t) on grey \(v): \(got), Photoshop \(want)")
        }
        for (c, want) in zip(Self.colours, t.colours) {
            let got = t(c), d = got - SIMD3(want[0], want[1], want[2])
            #expect(max(d.max(), -d.min()) <= 2.1, "\(t) on \(c): \(got), Photoshop \(want)")
        }
    }

    @Test func overlappingDabsBuildUpToTheFullExposure() {
        // Exposure 50 on grey 128: a click, a drag at 25 % spacing (four dabs on a pixel) and eight passes.
        let dodge = Tone(false, .midtones, 50, protect: true, [], []), burn = Tone(true, .midtones, 50, protect: true, [], [])
        for (dabs, light, dark) in [(1, Float(145), Float(111)), (4, 161, 96), (32, 163, 93)] {
            #expect(abs(dodge(SIMD3(repeating: 128), dabs: dabs).x - light) <= 1.5)
            #expect(abs(burn(SIMD3(repeating: 128), dabs: dabs).x - dark) <= 1.5)
        }
    }

    @Test func tonesStayInOrderAndInRange() {
        for t in Self.tones {
            for dabs in [1, 5, 60] {
                var last: Float = -1
                for v in 0...255 {
                    let got = t(SIMD3(repeating: Float(v)), dabs: dabs).x
                    #expect(got >= last - 0.01 && got >= 0 && got <= 255.001, "\(t), \(dabs) dabs on \(v): \(got) after \(last)")
                    last = got
                }
            }
        }
    }

    struct Sponge: Sendable {
        var saturate: Bool, vibrance: Bool, flow: Float, dabs: Int, after: [[Float]]
        init(saturate: Bool, vibrance: Bool, flow: Float, dabs: Int, _ after: [[Float]]) {
            (self.saturate, self.vibrance, self.flow, self.dabs, self.after) = (saturate, vibrance, flow / 100, dabs, after)
        }
    }
    /// Ten colours in 63rds, and what one dab or four made of them on 16-bit pixels.
    static let spongeColours: [SIMD3<Float>] = [[50, 10, 10], [10, 40, 15], [10, 15, 50], [55, 42, 35], [57, 50, 10], [22, 12, 7], [45, 50, 57], [32, 16, 48], [30, 33, 31], [8, 3, 12]]
    static let sponges: [Sponge] = [
        Sponge(saturate: false, vibrance: false, flow: 50, dabs: 1, [[190.9, 44.8, 44.8], [47.3, 157.3, 66.2], [43.0, 61.9, 189.1], [219.1, 171.2, 146.0], [227.3, 201.1, 55.0], [86.0, 49.9, 31.0], [183.7, 201.7, 227.9], [126.9, 68.3, 184.6], [121.8, 133.5, 125.4], [31.0, 13.0, 46.4]]),
        Sponge(saturate: false, vibrance: false, flow: 50, dabs: 4, [[169.0, 54.1, 54.1], [61.6, 148.1, 76.5], [48.8, 63.7, 163.6], [211.3, 173.7, 153.9], [219.9, 199.3, 84.5], [80.2, 51.8, 36.9], [187.0, 201.2, 221.7], [120.9, 74.8, 166.2], [123.4, 132.6, 126.2], [29.1, 14.9, 41.2]]),
        Sponge(saturate: false, vibrance: false, flow: 100, dabs: 1, [[179.8, 49.5, 49.5], [54.6, 152.6, 71.4], [45.9, 62.8, 176.2], [215.1, 172.5, 150.0], [223.5, 200.2, 70.0], [83.1, 50.9, 34.0], [185.4, 201.4, 224.8], [123.9, 71.6, 175.3], [122.6, 133.0, 125.8], [30.1, 14.0, 43.7]]),
        Sponge(saturate: false, vibrance: true, flow: 50, dabs: 1, [[195.3, 40.3, 40.3], [41.0, 156.6, 60.9], [40.4, 60.5, 195.3], [215.8, 170.4, 146.4], [227.7, 199.5, 41.8], [85.8, 48.3, 28.7], [185.8, 202.1, 225.9], [127.8, 67.5, 187.2], [121.9, 132.2, 125.1], [31.8, 12.1, 48.5]]),
        Sponge(saturate: false, vibrance: true, flow: 50, dabs: 4, [[182.1, 41.0, 41.0], [42.9, 146.0, 60.6], [41.1, 59.4, 182.2], [201.7, 171.2, 155.1], [221.1, 194.4, 45.4], [79.5, 47.0, 30.0], [193.2, 202.4, 215.8], [123.5, 72.3, 173.8], [123.8, 128.7, 125.3], [31.3, 12.3, 47.5]]),
        Sponge(saturate: false, vibrance: true, flow: 100, dabs: 1, [[188.6, 40.7, 40.7], [41.9, 151.2, 60.7], [40.8, 59.9, 188.6], [208.7, 170.8, 150.8], [224.3, 196.9, 43.7], [82.6, 47.7, 29.3], [189.6, 202.3, 220.7], [125.6, 69.9, 180.4], [122.9, 130.4, 125.2], [31.5, 12.2, 48.0]]),
        Sponge(saturate: true, vibrance: false, flow: 50, dabs: 1, [[224.2, 30.5, 30.5], [25.4, 171.4, 50.5], [34.1, 59.2, 227.8], [230.9, 167.5, 134.0], [238.5, 203.8, 10.0], [94.9, 47.1, 22.0], [178.6, 202.5, 237.2], [136.1, 58.4, 212.7], [119.4, 135.0, 124.2], [33.9, 10.0, 54.3]]),
        Sponge(saturate: true, vibrance: false, flow: 50, dabs: 4, [[255.0, 17.3, 17.3], [0.0, 187.7, 32.3], [27.9, 57.3, 255.0], [246.4, 162.5, 118.2], [241.0, 204.4, 0.0], [106.6, 43.4, 10.1], [172.0, 203.6, 249.5], [148.2, 45.4, 249.5], [116.3, 136.8, 122.6], [37.8, 6.1, 64.7]]),
        Sponge(saturate: true, vibrance: false, flow: 100, dabs: 1, [[246.5, 20.9, 20.9], [10.9, 180.7, 40.1], [28.2, 57.4, 253.7], [238.8, 165.0, 126.0], [241.0, 204.4, 0.0], [100.9, 45.2, 16.0], [175.3, 203.1, 243.5], [142.3, 51.8, 231.4], [117.8, 135.9, 123.4], [35.9, 8.1, 59.6]]),
        Sponge(saturate: true, vibrance: true, flow: 50, dabs: 1, [[212.4, 39.8, 39.8], [39.8, 174.0, 62.9], [39.8, 62.1, 212.4], [229.3, 168.8, 136.8], [235.7, 205.7, 38.1], [96.3, 51.4, 27.9], [177.8, 201.4, 235.7], [134.9, 62.8, 206.0], [120.5, 136.4, 125.4], [32.7, 12.1, 50.2]]),
        Sponge(saturate: true, vibrance: true, flow: 50, dabs: 4, [[232.9, 39.5, 39.5], [39.3, 197.6, 66.6], [39.3, 64.4, 232.9], [241.6, 166.4, 126.7], [245.0, 213.0, 34.4], [110.6, 56.2, 27.7], [169.6, 200.3, 245.0], [144.7, 58.5, 229.5], [119.5, 141.1, 126.2], [34.1, 12.2, 52.7]]),
        Sponge(saturate: true, vibrance: true, flow: 100, dabs: 1, [[222.8, 39.7, 39.7], [39.6, 186.0, 64.8], [39.5, 63.3, 222.8], [235.5, 167.6, 131.7], [240.4, 209.4, 36.2], [103.6, 53.9, 27.8], [173.6, 200.9, 240.4], [139.9, 60.6, 217.9], [120.0, 138.8, 125.8], [33.4, 12.1, 51.5]]),
    ]

    @Test(arguments: sponges) func theSpongeMovesColoursAsPhotoshopDoes(_ s: Sponge) {
        let k = 1 - powf(1 - s.flow * Retouch.dabGain, Float(s.dabs))
        for (c, want) in zip(Self.spongeColours, s.after) {
            let got = Retouch.spongeRGB(c / 63, k, saturate: s.saturate, vibrance: s.vibrance) * 255, d = got - SIMD3(want[0], want[1], want[2])
            #expect(max(d.max(), -d.min()) <= 3, "\(s.saturate ? "Saturate" : "Desaturate") \(c), Vibrance \(s.vibrance): \(got), Photoshop \(want)")
        }
    }

    @Test func theSpongeLeavesGreysAloneAndStaysInRange() {
        for up in [false, true] {
            for vibrance in [false, true] {
                for v in stride(from: Float(0), through: 1, by: 0.05) {
                    let grey = Retouch.spongeRGB(SIMD3(repeating: v), 1, saturate: up, vibrance: vibrance)
                    #expect(max((grey - v).max(), (v - grey).max()) < 1e-6)
                    let c = Retouch.spongeRGB(SIMD3(1, v, 0), 1, saturate: up, vibrance: vibrance)
                    #expect(c.min() >= 0 && c.max() <= 1)
                }
            }
        }
        // On a single channel it changes contrast: a click at Flow 50.
        let k = 0.5 * Retouch.dabGain
        for (v, less, more) in [(32, 42, 26), (66, 72, 59), (96, 99, 91), (128, 128, 128), (159, 156, 164), (193, 187, 199), (224, 215, 229)] as [(Float, Float, Float)] {
            #expect(abs(Retouch.spongeGray(v / 255, k, saturate: false) * 255 - less) <= 1)
            #expect(abs(Retouch.spongeGray(v / 255, k, saturate: true) * 255 - more) <= 1.5)
        }
    }

    /// A `w × h` one-channel picture after one dab over all of it.
    func dab(_ data: [Float], _ w: Int, _ h: Int, _ strength: Float, _ focus: Retouch.Focus) -> [Float] {
        Retouch.focusDab(data, width: w, height: h, channels: 1, alpha: nil, window: (0, 0, w, h), bounds: (0, 0, w, h),
                         strength: [Float](repeating: strength, count: w * h), focus)
    }

    @Test func blurAndSharpenDrawAnEdgeAsPhotoshopDoes() {
        let (w, h) = (20, 9)
        func edge(_ a: Float, _ b: Float) -> [Float] { (0..<w * h).map { ($0 % w < 10 ? a : b) / 255 } }
        // The two pixels beside the edge; the top row too, whose neighbours above repeat it.
        for (strength, left, right) in [(25, 16, 239), (50, 32, 223), (100, 64, 191)] as [(Float, Float, Float)] {
            let out = dab(edge(0, 255), w, h, strength / 100, .blur)
            for row in [0, 4] { #expect(abs(out[row * w + 9] * 255 - left) <= 1 && abs(out[row * w + 10] * 255 - right) <= 1) }
        }
        for (strength, left, right) in [(25, 93, 163), (50, 90, 166), (100, 84, 172)] as [(Float, Float, Float)] {
            let out = dab(edge(96, 160), w, h, strength / 100, .sharpen)
            for row in [0, 4] { #expect(abs(out[row * w + 9] * 255 - left) <= 1 && abs(out[row * w + 10] * 255 - right) <= 1) }
        }
        // Protect Detail: a soft halo that fades over some pixels (94 94 92 91 90 | 164 163 161 161 160 for a 40 px tip).
        let out = dab(edge(96, 160), w, h, 1, .protected(diameter: 40)).map { $0 * 255 }
        #expect(out[4 * w + 9] < 92 && out[4 * w + 10] > 164 && out[4 * w + 6] < 96 && out[4 * w + 6] > out[4 * w + 9])
        #expect(out.min()! > 86 && out.max()! < 170)
    }

    @Test func protectDetailWeakensWithTheTip() {
        guard case let .sharpenProtected(wide, strong) = Retouch.Focus.protected(diameter: 500), case let .sharpenProtected(narrow, weak) = Retouch.Focus.protected(diameter: 10)
        else { Issue.record("not Protect Detail"); return }
        #expect(wide == 4 && strong == 0.18 && narrow == 1 && weak == 0.09)
        #expect(Retouch.Focus.protected(diameter: 0).reach >= 1)
    }

    @Test func transparentPixelsLendNoColour() {
        // Opaque red beside transparent green.
        let (w, ch) = (8, 4), data: [Float] = (0..<w).flatMap { x -> [Float] in x < 4 ? [1, 0, 0, 1] : [0, 1, 0, 0] }
        for focus in [Retouch.Focus.blur, .sharpen, .protected(diameter: 40)] {
            let out = Retouch.focusDab(data, width: w, height: 1, channels: ch, alpha: 3, window: (0, 0, w, 1), bounds: (0, 0, w, 1), strength: [Float](repeating: 1, count: w), focus)
            #expect(out.count == data.count)
            for i in stride(from: 0, to: out.count, by: ch) where out[i + 3] > 0.01 { #expect(out[i] > 0.99 && out[i + 1] < 0.01, "\(focus) \(Array(out[i..<i + 4]))") }
        }
        // Alpha is blurred with the colour, and sharpened: 192 beside nothing becomes 144, or 228.
        let half: [Float] = (0..<3 * w).flatMap { i -> [Float] in i % w < 4 ? [0.5, 0.5, 0.5, 192 / 255] : [0, 0, 0, 0] }
        for (focus, want) in [(Retouch.Focus.blur, Float(144)), (.sharpen, 228)] {
            let out = Retouch.focusDab(half, width: w, height: 3, channels: ch, alpha: 3, window: (0, 0, w, 3), bounds: (0, 0, w, 3), strength: [Float](repeating: 1, count: 3 * w), focus)
            #expect(abs(out[(w + 3) * ch + 3] * 255 - want) <= 1 && abs(out[(w + 3) * ch] - 0.5) < 1e-4)
        }
    }

    @Test func aDabOnlyChangesWhatItCovers() {
        let data = (0..<100).map { Float($0 * 37 % 100) / 100 }
        for focus in [Retouch.Focus.blur, .sharpen, .protected(diameter: 40)] {
            #expect(dab(data, 10, 10, 0, focus) == data)
            // A window that doesn't fit gives nothing back instead of trapping.
            #expect(Retouch.focusDab(data, width: 10, height: 10, channels: 1, alpha: nil, window: (0, 0, 11, 2), bounds: (0, 0, 10, 10), strength: [], focus).isEmpty)
            #expect(Retouch.focusDab(data, width: 10, height: 10, channels: 1, alpha: nil, window: (0, 0, 5, 5), bounds: (2, 2, 10, 10), strength: [Float](repeating: 1, count: 25), focus).isEmpty)
        }
    }
}
