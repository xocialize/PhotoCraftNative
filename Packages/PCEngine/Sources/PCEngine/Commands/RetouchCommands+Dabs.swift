// Dodge, Burn and Sponge on 8- and 16-bit pixels (PCAlgo `RetouchDabs`): the stroke remembers each touched pixel's colour
// from before it and the coverage its dabs have built up there, and the tool works on those, so overlapping dabs build up
// as Photoshop's do, whatever the brush's spacing. Blur and Sharpen there work dab after dab.

import PCAlgo
import PCFoundation
import PCPaint

extension RetouchCommands {
    /// A Dodge, Burn or Sponge stroke's memory. A value, as `Smudge` is, so a live stroke can draw its tail from a copy.
    struct BuildUp {
        enum Tool {
            case tone(burn: Bool, range: ToneRange, protect: Bool)
            case sponge(saturate: Bool, vibrance: Bool)
        }
        /// The touched pixels, by cells of 64 × 64: the coverage so far (-1 where no dab has been) and the original pixel.
        struct Cell {
            var coverage: [Float]
            var original: [Float]
        }
        static let side: Int32 = 64

        let tool: Tool
        let format: PixelFormat
        /// What a dab at full coverage adds.
        let gain: Float
        var cells: [SIMD2<Int32>: Cell] = [:]

        /// `exposure` is Dodge's and Burn's; the Sponge's Flow is in its dabs' coverage. Nil for 32-bit pixels, where
        /// Photoshop wasn't measured and the earlier rules stay.
        init?(_ tool: Tool, exposure: Float, _ format: PixelFormat) {
            if format.sample == .f32 { return nil }
            (self.tool, self.format) = (tool, format)
            if case .tone(_, _, protect: true) = tool, Self.hasColour(format) { gain = exposure } else { gain = PCAlgo.Retouch.dabGain * exposure }
        }

        /// Protect Tones needs a colour to protect: on a single channel, and on Lab's lightness, Photoshop tones as without.
        static func hasColour(_ f: PixelFormat) -> Bool { f.mode.colorChannels > 1 && f.mode != .lab }

        mutating func dab(_ work: inout Region, _ fp: Footprint) {
            let r = fp.rect.intersect(work.rect)
            if r.isEmpty { return }
            let side = Self.side, n = format.channels
            func cell(_ v: Int32) -> Int32 { v >> 6 }
            for cy in cell(r.y0)...cell(r.y1 - 1) {
                for cx in cell(r.x0)...cell(r.x1 - 1) {
                    let (x0, y0) = (cx * side, cy * side), key = SIMD2(cx, cy)
                    let part = r.intersect(PixelRect(x0: x0, y0: y0, x1: x0 + side, y1: y0 + side))
                    if part.isEmpty { continue }
                    // Taken out while it's edited, so its arrays stay unique.
                    let size = Int(side * side)
                    var c = cells.removeValue(forKey: key) ?? Cell(coverage: [Float](repeating: -1, count: size), original: [Float](repeating: 0, count: size * n))
                    c.coverage.withUnsafeMutableBufferPointer { coverage in
                        c.original.withUnsafeMutableBufferPointer { original in
                            for y in part.y0..<part.y1 {
                                for x in part.x0..<part.x1 {
                                    let add = gain * clampR(fp.at(x, y), 0, 1)
                                    if add <= 0 { continue }
                                    let i = Int((y - y0) * side + (x - x0))
                                    work.withPixel(x, y) { px in
                                        if coverage[i] < 0 {
                                            // No dab has been here: the working pixel is the original.
                                            for ch in 0..<n { original[i * n + ch] = px[ch] }
                                            coverage[i] = 0
                                        }
                                        coverage[i] += add * (1 - coverage[i])
                                        apply(UnsafePointer(original.baseAddress! + i * n), coverage[i], px)
                                    }
                                }
                            }
                        }
                    }
                    cells[key] = c
                }
            }
        }

        /// The original pixel `o` at built-up coverage `k`, into `px` (alpha stays), in the document's own channels.
        @inline(__always)
        private func apply(_ o: UnsafePointer<Float>, _ k: Float, _ px: UnsafeMutableBufferPointer<Float>) {
            func colour(_ c: SIMD3<Float>) -> SIMD3<Float> {
                switch tool {
                case let .tone(burn, range, protect):
                    if protect { return PCAlgo.Retouch.protectedTone(c, k, range, burn: burn) }
                    return SIMD3(PCAlgo.Retouch.tone(c.x, k, range, burn: burn), PCAlgo.Retouch.tone(c.y, k, range, burn: burn), PCAlgo.Retouch.tone(c.z, k, range, burn: burn))
                case let .sponge(saturate, vibrance): return PCAlgo.Retouch.spongeRGB(c, k, saturate: saturate, vibrance: vibrance)
                }
            }
            func channel(_ v: Float) -> Float {
                switch tool {
                case let .tone(burn, range, _): return PCAlgo.Retouch.tone(v, k, range, burn: burn)
                case let .sponge(saturate, _): return PCAlgo.Retouch.spongeGray(v, k, saturate: saturate)
                }
            }
            switch format.mode {
            case .grayscale, .bitmap, .duotone:
                px[0] = channel(o[0])
            case .rgb, .indexed, .multichannel:
                let c = colour(SIMD3(o[0], o[1], o[2]))
                (px[0], px[1], px[2]) = (c.x, c.y, c.z)
            case .cmyk:
                // The inks as light. Black stays, but for toning without Protect Tones, which takes it as a channel of its own.
                let c = 1 - colour(SIMD3(1 - o[0], 1 - o[1], 1 - o[2]))
                (px[0], px[1], px[2]) = (c.x, c.y, c.z)
                if case let .tone(burn, range, protect: false) = tool { px[3] = 1 - PCAlgo.Retouch.tone(1 - o[3], k, range, burn: burn) }
            case .lab:
                switch tool {
                case .tone: px[0] = channel(o[0])
                case let .sponge(saturate, _):
                    let grey: Float = 128 / 255, scale = saturate ? 1 + k : 1 - k / 2
                    for ch in 1...2 { px[ch] = clampR(grey + (o[ch] - grey) * scale, 0, 1) }
                }
            }
        }
    }

    typealias Focus = PCAlgo.Retouch.Focus

    /// One Blur or Sharpen dab by Photoshop's kernels. On the canvas a neighbour beyond its edge repeats the edge's pixel;
    /// what a layer holds outside the canvas is worked on by itself, so nothing spreads across the edge.
    static func focusDab(_ work: inout Region, _ fp: Footprint, _ strength: Float, alpha: Int?, canvas c: PixelRect, _ focus: Focus) {
        let r = fp.rect.intersect(work.rect), all = work.rect
        if r.isEmpty { return }
        func local(_ q: PixelRect) -> (Int, Int, Int, Int) { (Int(q.x0 - all.x0), Int(q.y0 - all.y0), Int(q.x1 - all.x0), Int(q.y1 - all.y0)) }
        // The canvas, above it, below it, and beside it: the part the dab reaches, and where that part's neighbours lie.
        let areas = [c, PixelRect(x0: all.x0, y0: all.y0, x1: all.x1, y1: c.y0), PixelRect(x0: all.x0, y0: c.y1, x1: all.x1, y1: all.y1),
                     PixelRect(x0: all.x0, y0: c.y0, x1: c.x0, y1: c.y1), PixelRect(x0: c.x1, y0: c.y0, x1: all.x1, y1: c.y1)]
        let parts = areas.map { ($0.intersect(r), $0.intersect(all)) }.filter { !$0.0.isEmpty }
        // Every part from the pixels before the dab.
        let results = parts.map { window, bounds in
            var k = [Float](repeating: 0, count: window.area), i = 0
            for y in window.y0..<window.y1 { for x in window.x0..<window.x1 { k[i] = fp.at(x, y) * strength; i += 1 } }
            return PCAlgo.Retouch.focusDab(work.data, width: work.width, height: work.height, channels: work.ch, alpha: alpha, window: local(window),
                                           bounds: local(bounds), strength: k, focus)
        }
        for ((window, _), out) in zip(parts, results) where !out.isEmpty {
            let row = window.width * work.ch
            for y in window.y0..<window.y1 {
                let from = Int(y - window.y0) * row, to = work.index(window.x0, y) * work.ch
                work.data.withUnsafeMutableBufferPointer { d in for j in 0..<row { d[to + j] = out[from + j] } }
            }
        }
    }
}
