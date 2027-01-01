// Photoshop's Vibrance by its newer method (Use Legacy off), and Temperature and Tint with either method.
//
// No formula we or photocraft fitted comes within a few levels of it, so these are its measured answers: what Photoshop
// makes of a 33-level grid of colours (`Tables/vibrance.xz`, written by Tools/VibranceTables/pack.py). One setting becomes one
// table (`table(for:)`), which the CPU and the `pcr_adjust` kernel read tetrahedrally.
//
// Single sliders: from photocraft (crates/compose/src/adjust/vibrance_modern.rs, temperature_tint.rs), MIT OR Apache-2.0,
// © ArtCraft Team and the PhotoCraft contributors. New in the port: the measured pairs, and how settings between them are
// filled in. photocraft draws Vibrance and Saturation together by the older method, and Temperature then Tint.
//
// Measured in sRGB documents of 8 and 16 bits. Other colour modes and 32 bits, where Photoshop has no such layer, keep the
// older formula without Temperature and Tint; other RGB profiles use the same tables, unmeasured.

import Foundation
import PCDocument
import PCFoundation
import os
import simd

enum VibranceResponse {
    /// Grid levels a channel: 0, 8 … 248, 255.
    static let size = 33

    /// Whether the tables draw `v` in a document of this kind. A nil depth reads as 8 bits.
    static func covers(depth: SampleType?, mode: ColorMode) -> Bool { mode == .rgb && depth != .f32 }

    /// The setting's table: 33³ RGB triplets, red fastest. Nil if it leaves colours alone, and for Vibrance and Saturation of
    /// the older method, whose formula runs after this table.
    static func table(for v: Adjustment.Vibrance) -> [Float]? {
        func slider(_ x: Float) -> Float { x.isNaN ? 0 : min(max(x, -100), 100) }
        let key = SIMD4(slider(v.temperature), slider(v.tint), v.useLegacy ? 0 : slider(v.vibrance), v.useLegacy ? 0 : slider(v.saturation))
        if key == .zero { return nil }
        if let hit = cache.withLock({ c in c.first { $0.key == key }?.table }) { return hit }
        guard let m = measured else { return nil }
        let table = m.build(key)
        cache.withLock { c in
            c.removeAll { $0.key == key }
            c.append((key, table))
            if c.count > 8 { c.removeFirst() }
        }
        return table
    }

    /// `c` through a table of `table(for:)`.
    @inline(__always) static func apply(_ table: UnsafeBufferPointer<Float>, _ c: SIMD3<Float>) -> SIMD3<Float> {
        AdjustMath.lut3DSample(table, size, onGrid(c), tetrahedral: true)
    }

    /// Where `c` falls on the grid as an evenly spaced one, 0…1: the grid's last step is 7 levels, not 8.
    @inline(__always) static func onGrid(_ c: SIMD3<Float>, _ n: Int = size) -> SIMD3<Float> {
        let step = Float(256 / (n - 1)), last = Float(n - 2) * step
        let x = simd_clamp(c, .zero, .one) * 255
        let position = (x / step).replacing(with: Float(n - 2) + (x - last) / (255 - last), where: x .> last)
        return position / Float(n - 1)
    }

    private static let cache = OSAllocatedUnfairLock<[(key: SIMD4<Float>, table: [Float])]>(uncheckedState: [])
    static let measured = Measured()

    // MARK: The measured answers

    struct Measured: Sendable {
        /// A table in `bytes`: `n`³ RGB triplets from `start`.
        struct Table { let start: Int, n: Int }
        /// One slider one way: its measured values, ascending, and their tables.
        struct Run { let values: [Float], tables: [Table] }

        static let up: [Float] = [1, 2, 3, 5, 7, 10, 15, 20, 25, 30, 40, 50, 60, 70, 80, 90, 100]
        static let down: [Float] = [1, 3, 10, 25, 50, 75, 90, 100]
        static let tone: [Float] = [1, 5, 10, 25, 40, 50, 60, 75, 90, 100]
        /// The pairs' values, 0 included: there the single sliders answer.
        static let vibrances: [Float] = [-100, -75, -50, -25, -10, 0, 10, 25, 50, 75, 100]
        static let saturations: [Float] = [0, 10, 25, 50, 75, 100]
        static let tones: [Float] = [-100, -50, -25, 0, 25, 50, 100]

        let bytes: [UInt8]
        /// Vibrance +, −, Saturation +, −, Temperature +, −, Tint +, −.
        let runs: [Run]
        /// By Vibrance then Saturation, and by Temperature then Tint, without the zeros.
        let sliderPairs: [Table], tonePairs: [Table]
        /// Cooling with a magenta tint: the pairs of `tonePairs` and those near the line where blue falls, by Temperature.
        let cooled: [Cooled]

        /// The pictures at one Temperature below 0, by Tint above 0.
        struct Cooled {
            let temperature: Float
            /// The Tint at which blue falls.
            let line: Float
            let tints: [Float], tables: [Table]
        }
        /// Each Temperature's line, its Tints in `tonePairs` and those measured near the line.
        static let cooling: [(temperature: Float, line: Float, pairs: [Float], near: [Float])] =
            [(-100, 20.6, [25, 50, 100], [8, 16, 20]), (-75, 40.2, [], [25, 32, 40, 50]), (-50, 65.1, [25, 50, 100], [57, 65, 72]), (-25, 97.7, [25, 50, 100], [75, 88])]

        init?() {
            guard let url = Bundle.module.url(forResource: "vibrance", withExtension: "xz", subdirectory: "Tables"),
                  let packed = try? Data(contentsOf: url), let data = try? (packed as NSData).decompressed(using: .lzma) as Data else { return nil }
            var groups: [(values: [Float], sizes: [Int])] = [Self.up, Self.down, Self.up, Self.down].map { ($0, $0.map { _ in 33 }) }
            groups += (0..<4).map { _ in (Self.tone, Self.tone.map { [25, 50, 100].contains($0) ? 33 : 17 }) }
            groups += [([], Array(repeating: 33, count: 10 * 5)), ([], Array(repeating: 33, count: 6 * 6))]
            groups.append(([], Array(repeating: 33, count: Self.cooling.reduce(0) { $0 + $1.near.count })))
            guard data.count == groups.reduce(0, { $0 + $1.sizes.reduce(0) { $0 + $1 * $1 * $1 * 3 } }) else { return nil }
            var bytes = [UInt8](data), at = 0
            let tables = groups.map { g in g.sizes.map { n in defer { at += n * n * n * 3 }; return Table(start: at, n: n) } }
            bytes.withUnsafeMutableBufferPointer { whole in
                nonisolated(unsafe) let b = whole.baseAddress!
                DispatchQueue.concurrentPerform(iterations: tables.count) { g in
                    var last: [Int: Int] = [:]
                    for t in tables[g] {
                        // Kept as the change from the group's last table of this size, and that as the change along red.
                        let p = b + t.start, line = t.n * 3, count = line * t.n * t.n
                        var i = 0
                        while i < count {
                            var (r, g, b) = (p[i], p[i + 1], p[i + 2])
                            for k in stride(from: i + 3, to: i + line, by: 3) {
                                r &+= p[k]; g &+= p[k + 1]; b &+= p[k + 2]
                                (p[k], p[k + 1], p[k + 2]) = (r, g, b)
                            }
                            i += line
                        }
                        if let before = last[t.n] {
                            let q = b + before
                            for i in 0..<count { p[i] &+= q[i] }
                        }
                        last[t.n] = t.start
                    }
                }
            }
            self.bytes = bytes
            runs = zip(groups, tables).prefix(8).map { Run(values: $0.values, tables: $1) }
            sliderPairs = tables[8]
            tonePairs = tables[9]
            var near = tables[10][...]
            cooled = Self.cooling.map { row in
                let pairs = row.pairs.map { i in tables[9][Self.tones.firstIndex(of: row.temperature)! * 6 + Self.tones.firstIndex(of: i)! - 1] }
                let all = zip(row.pairs + row.near, pairs + near.prefix(row.near.count)).sorted { $0.0 < $1.0 }
                near = near.dropFirst(row.near.count)
                return Cooled(temperature: row.temperature, line: row.line, tints: all.map(\.0), tables: all.map(\.1))
            }
        }

        // MARK: One setting's table

        /// What Temperature and Tint, or Vibrance and Saturation, make of grid colour `i`: one entry of `build`'s table.
        func entry(_ s: SIMD4<Float>, _ i: Int) -> SIMD3<Float> {
            bytes.withUnsafeBufferPointer { b in
                let r = Reader(b: b, m: self), c = Reader.colour(i)
                return simd_clamp(s.x != 0 || s.y != 0 ? r.tone(s.x, s.y, i, c) : r.slider(s.z, s.w, i, c), .zero, .one)
            }
        }

        /// Temperature, Tint, Vibrance, Saturation → its table.
        func build(_ s: SIMD4<Float>) -> [Float] {
            bytes.withUnsafeBufferPointer { b in
                let r = Reader(b: b, m: self)
                let tones = s.x != 0 || s.y != 0 ? r.grid { r.tone(s.x, s.y, $0, $1) } : nil
                guard s.z != 0 || s.w != 0 else { return tones! }
                let sliders = r.grid { r.slider(s.z, s.w, $0, $1) }
                guard let tones else { return sliders }
                return sliders.withUnsafeBufferPointer { t in
                    r.grid { i, _ in VibranceResponse.apply(t, SIMD3(tones[i * 3], tones[i * 3 + 1], tones[i * 3 + 2])) }
                }
            }
        }
    }

    /// The Tint at which blue falls for a Temperature below 0: a cubic through the four measured ones.
    static func line(_ t: Float) -> Float {
        let rows = Measured.cooling
        return rows.indices.reduce(0) { sum, a in
            sum + rows.indices.reduce(rows[a].line) { w, b in a == b ? w : w * (t - rows[b].temperature) / (rows[a].temperature - rows[b].temperature) }
        }
    }

    /// The nearest values of `values` at or around `v`, with their share.
    private static func around(_ values: [Float], _ v: Float) -> (lo: Int, hi: Int, w: Float) {
        let hi = values.firstIndex { $0 >= v } ?? values.count - 1
        if hi == 0 || values[hi] == v { return (hi, hi, 0) }
        return (hi - 1, hi, (v - values[hi - 1]) / (values[hi] - values[hi - 1]))
    }

    /// Reads the measured tables. `i` is a grid colour's place in a 33-level table and `c` that colour.
    private struct Reader {
        let b: UnsafeBufferPointer<UInt8>
        let m: Measured

        static func level(_ i: Int) -> Float { Float(min(i * 8, 255)) / 255 }

        static func colour(_ i: Int) -> SIMD3<Float> {
            let n = VibranceResponse.size
            return SIMD3(level(i % n), level(i / n % n), level(i / (n * n)))
        }

        /// A table of `f`, its blue slices on all cores: a slider being dragged needs a new one for every step.
        func grid(_ f: (Int, SIMD3<Float>) -> SIMD3<Float>) -> [Float] {
            let n = VibranceResponse.size
            return [Float](unsafeUninitializedCapacity: n * n * n * 3) { out, count in
                nonisolated(unsafe) let (out, f) = (out, f)
                DispatchQueue.concurrentPerform(iterations: n) { z in
                    for i in z * n * n..<(z + 1) * n * n {
                        let o = simd_clamp(f(i, Self.colour(i)), .zero, .one)
                        (out[i * 3], out[i * 3 + 1], out[i * 3 + 2]) = (o.x, o.y, o.z)
                    }
                }
                count = n * n * n * 3
            }
        }

        func at(_ t: Measured.Table, _ i: Int) -> SIMD3<Float> {
            let k = t.start + i * 3
            return SIMD3(Float(b[k]), Float(b[k + 1]), Float(b[k + 2])) / 255
        }

        /// A table at any colour, tetrahedrally (`AdjustMath.lut3DSample` on bytes).
        func sample(_ t: Measured.Table, _ c: SIMD3<Float>) -> SIMD3<Float> {
            let n = t.n, p = VibranceResponse.onGrid(c, n) * Float(n - 1)
            let i = SIMD3<Int>(min(Int(p.x), n - 2), min(Int(p.y), n - 2), min(Int(p.z), n - 2)), f = p - SIMD3(Float(i.x), Float(i.y), Float(i.z))
            let place = (i.z * n + i.y) * n + i.x, steps = [1, n, n * n]
            var order = (0, 1, 2)
            if f[order.0] < f[order.1] { swap(&order.0, &order.1) }
            if f[order.1] < f[order.2] { swap(&order.1, &order.2) }
            if f[order.0] < f[order.1] { swap(&order.0, &order.1) }
            let p1 = place + steps[order.0], p2 = p1 + steps[order.1], p3 = p2 + steps[order.2]
            let (a, q, r) = (f[order.0], f[order.1], f[order.2])
            return (1 - a) * at(t, place) + (a - q) * at(t, p1) + (q - r) * at(t, p2) + r * at(t, p3)
        }

        /// `c` through one slider; between two measured values it blends what they make of it.
        func single(_ slider: Int, _ v: Float, _ c: SIMD3<Float>) -> SIMD3<Float> {
            if v == 0 { return c }
            let run = m.runs[slider * 2 + (v < 0 ? 1 : 0)], x = abs(v), hi = run.values.firstIndex { $0 >= x } ?? run.values.count - 1
            let above = sample(run.tables[hi], c)
            if run.values[hi] == x { return above }
            let lo = hi > 0 ? run.values[hi - 1] : 0, below = hi > 0 ? sample(run.tables[hi - 1], c) : c
            return below + (above - below) * ((x - lo) / (run.values[hi] - lo))
        }

        // MARK: Temperature and Tint

        func toneChain(_ t: Float, _ i: Float, _ c: SIMD3<Float>) -> SIMD3<Float> { single(3, i, single(2, t, c)) }

        func tonePair(_ t: Int, _ i: Int, _ at: Int) -> SIMD3<Float> {
            self.at(m.tonePairs[(t > 3 ? t - 1 : t) * 6 + (i > 3 ? i - 1 : i)], at)
        }

        /// Temperature then Tint, plus what the measured pairs around them differ from that.
        func tone(_ t: Float, _ i: Float, _ place: Int, _ c: SIMD3<Float>) -> SIMD3<Float> {
            var o = toneChain(t, i, c)
            if t == 0 || i == 0 { return o }
            if t < 0 && i > 0 { return o + cooled(t, i, place, c, o) }
            let (ts, tis) = (VibranceResponse.around(Measured.tones, t), VibranceResponse.around(Measured.tones, i))
            for (a, p) in [(ts.lo, 1 - ts.w), (ts.hi, ts.w)] where p > 0 && a != 3 {
                for (b, q) in [(tis.lo, 1 - tis.w), (tis.hi, tis.w)] where q > 0 && b != 3 {
                    o += p * q * (tonePair(a, b, place) - toneChain(Measured.tones[a], Measured.tones[b], c))
                }
            }
            return o
        }

        // MARK: Cooling with a magenta tint

        // Photoshop's blue, at 255 for most colours here, falls to 0 within about ten steps of Tint, along a line that runs from
        // Temperature −100 and Tint 21 to −25 and 98. Between two measured Temperatures the same happens the same way from the
        // line, not at the same Tint, so that is how their pictures are put together (ps-measure/M9-vibrance/line.py).

        /// How far from the line a picture still moves with it, in Tint; past `over` blue has fallen.
        static let near: Float = 8, over: Float = 4
        /// The fall's shape by the distance from the line: slow at first, then steep, and done at `over` (22 % of colours have fallen
        /// 2.3 past it, at −25 and 100; all that do have at 4.4, at −100 and 25).
        static func fall(_ d: Float) -> Float { 1 / (6 - min(d, over)) }

        /// What Photoshop's answer differs from `chain`, Temperature then Tint, by: from the measured Temperatures on both sides.
        func cooled(_ t: Float, _ i: Float, _ place: Int, _ c: SIMD3<Float>, _ chain: SIMD3<Float>) -> SIMD3<Float> {
            let hi = m.cooled.firstIndex { $0.temperature >= t } ?? m.cooled.count, to = hi < m.cooled.count ? m.cooled[hi].temperature : 0
            if to == t { return change(hi, i, place, c, chain) }
            let w = (t - m.cooled[hi - 1].temperature) / (to - m.cooled[hi - 1].temperature), line = VibranceResponse.line(t)
            var sum = SIMD3<Float>.zero
            // At Temperature 0 there is nothing to add.
            for (row, p) in [(hi - 1, 1 - w), (hi, w)] where row < m.cooled.count {
                let its = m.cooled[row].line
                sum += p * change(row, i >= line - Self.near ? i - line + its : i * (its - Self.near) / (line - Self.near), place, c, chain)
            }
            return sum
        }

        /// The same at a measured Temperature, for any Tint.
        func change(_ row: Int, _ i: Float, _ place: Int, _ c: SIMD3<Float>, _ chain: SIMD3<Float>) -> SIMD3<Float> {
            let r = m.cooled[row], last = r.tints.count - 1
            func measured(_ row: Int, _ k: Int) -> SIMD3<Float> {
                let r = m.cooled[row]
                // Past the fall a picture counts as it is: blue is 0 there, whatever `chain` has.
                return at(r.tables[k], place) - (r.tints[k] - r.line >= Self.over ? chain : toneChain(r.temperature, r.tints[k], c))
            }
            guard let hi = r.tints.firstIndex(where: { $0 >= i }) else {
                switch row {
                case 1:
                    // Nothing was measured at −75 past Tint 50: from there it goes to the middle of −100 and −50 at 100.
                    let w = min((i - r.tints[last]) / (100 - r.tints[last]), 1), end = (measured(0, m.cooled[0].tints.count - 1) + measured(2, m.cooled[2].tints.count - 1)) / 2
                    return measured(row, last) * (1 - w) + end * w
                case 3:
                    // At −25 Tint ends within the fall: −50, as far past its line, has the rest of it.
                    let d = i - r.line, from = Self.fall(r.tints[last] - r.line), w = (Self.fall(d) - from) / (Self.fall(Self.over) - from)
                    return measured(row, last) * (1 - w) + change(2, m.cooled[2].line + max(d, Self.over), place, c, chain) * w
                default: return measured(row, last)
                }
            }
            if r.tints[hi] == i { return measured(row, hi) }
            let lo = hi > 0 ? r.tints[hi - 1] : 0, straight = lo - r.line >= Self.over || r.tints[hi] - r.line < -Self.near
            let w = straight ? (i - lo) / (r.tints[hi] - lo)
                : (Self.fall(i - r.line) - Self.fall(lo - r.line)) / (Self.fall(r.tints[hi] - r.line) - Self.fall(lo - r.line))
            let above = measured(row, hi) * w
            return hi > 0 ? measured(row, hi - 1) * (1 - w) + above : above
        }

        // MARK: Vibrance and Saturation

        func sliderChain(_ v: Float, _ s: Float, _ c: SIMD3<Float>) -> SIMD3<Float> { single(0, v, single(1, s, c)) }

        func sliderPair(_ v: Int, _ s: Int, _ at: Int) -> SIMD3<Float> { self.at(m.sliderPairs[(v > 5 ? v - 1 : v) * 5 + s - 1], at) }

        /// Saturation then Vibrance is right for a negative Saturation. A positive one takes the measured pairs.
        func slider(_ v: Float, _ s: Float, _ place: Int, _ c: SIMD3<Float>) -> SIMD3<Float> {
            if s <= 0 || v == 0 { return sliderChain(v, s, c) }
            let (vs, ss) = (VibranceResponse.around(Measured.vibrances, v), VibranceResponse.around(Measured.saturations, s))
            if v < 0 { return dulled(vs, ss, s, place, c) }
            var o = sliderChain(v, s, c)
            for (a, p) in [(vs.lo, 1 - vs.w), (vs.hi, vs.w)] where p > 0 && a != 5 {
                for (b, q) in [(ss.lo, 1 - ss.w), (ss.hi, ss.w)] where q > 0 && b != 0 {
                    o += p * q * (sliderPair(a, b, place) - sliderChain(Measured.vibrances[a], Measured.saturations[b], c))
                }
            }
            return o
        }

        /// A negative Vibrance with a positive Saturation: the measured pairs around them, blended in linear light. There a
        /// channel falls almost evenly with Saturation until it clips at 0, so a clipped one goes on along its last step:
        /// blending with the 0 itself would leave too much of it.
        func dulled(_ vs: (lo: Int, hi: Int, w: Float), _ ss: (lo: Int, hi: Int, w: Float), _ s: Float, _ place: Int, _ c: SIMD3<Float>) -> SIMD3<Float> {
            func linear(_ x: SIMD3<Float>) -> SIMD3<Float> {
                SIMD3(ColorConvert.srgbToLinear(x.x), ColorConvert.srgbToLinear(x.y), ColorConvert.srgbToLinear(x.z))
            }
            func row(_ v: Int) -> SIMD3<Float> {
                var steps: [SIMD3<Float>] = [], beyond = SIMD3<Int32>(repeating: 0) .!= 0
                for j in 0...ss.hi {
                    let x = j == 0 ? single(0, Measured.vibrances[v], c) : v == 5 ? single(1, Measured.saturations[j], c) : sliderPair(v, j, place)
                    var l = linear(x)
                    if j > 1 {
                        let clipped = x .< 0.002
                        beyond = clipped .& (beyond .| (steps[j - 1] .> 0))
                        let k = (Measured.saturations[j] - Measured.saturations[j - 1]) / (Measured.saturations[j - 1] - Measured.saturations[j - 2])
                        l.replace(with: simd_min(steps[j - 1] + (steps[j - 1] - steps[j - 2]) * k, .zero), where: beyond)
                    }
                    steps.append(l)
                }
                func between(_ s: Float) -> SIMD3<Float> {
                    let a = VibranceResponse.around(Measured.saturations, s)
                    return steps[a.lo] + (steps[a.hi] - steps[a.lo]) * a.w
                }
                guard v == 5 else { return between(s) }
                // Without Vibrance the single table knows this Saturation itself. Where it is clipped, the way down starts at 0 at
                // the measured Saturation that first clips, so that nothing jumps there.
                let x = single(1, s, c)
                var l = linear(x)
                let run = m.runs[2]
                for k in 0..<3 where x[k] < 0.002 {
                    let first = run.values.indices.first { at(run.tables[$0], place)[k] < 0.002 } ?? 0
                    l[k] = min(between(s)[k] - between(min(run.values[first], s))[k], 0)
                }
                return l
            }
            let l = simd_clamp(vs.w == 0 ? row(vs.hi) : row(vs.lo) + (row(vs.hi) - row(vs.lo)) * vs.w, .zero, .one)
            return SIMD3(ColorConvert.linearToSRGB(l.x), ColorConvert.linearToSRGB(l.y), ColorConvert.linearToSRGB(l.z))
        }
    }
}
