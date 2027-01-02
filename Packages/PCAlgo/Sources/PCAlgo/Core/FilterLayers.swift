// The Filter menu's filters on a compositor's own pixels: a filter layer (PCRender) runs the same kernels on the composite
// beneath it as the command runs on a layer. New; photocraft's compositor calls its engine's filters the same way
// (crates/engine-core/src/filter_layer.rs, `EngineFilters`).
//
// The pixels are straight RGBA in one float4 texture or buffer. A source that ends at the canvas counts as repeating its
// edge pixels outward, as the command reads a layer there (`FilterEngine.apply(_:to:area:bounds:extent:)`).

import Foundation
import Metal
import PCFoundation

extension FilterEngine {
    /// `filter` of `src`, whose edge pixels repeat outward, over `output` on the CPU.
    public static func applyRepeatingEdges<F: Filter>(_ filter: F, to src: FloatImage, output: PixelRect, context: FilterContext) -> FloatImage {
        if output.isEmpty || src.rect.isEmpty { return FloatImage(rect: output, channels: src.channels) }
        let need: PixelRect
        switch filter.halo(bounds: context.bounds) {
        case .radius(let r): need = output.outset(by: r)
        case .bounds: need = context.bounds.union(output)
        }
        return filter.cpu(src.rect.contains(need) ? src : src.repeatingEdges(over: need), out: output, ctx: context)
    }

    /// Encodes `filter` of `source` (covering `sourceRect`, edges repeated) into `destination` (covering `output`) on
    /// `commandBuffer`, which may belong to any queue of the shared device. Both textures are float4, straight RGBA.
    /// Throws `.gpuUnsupported` where the filter has no kernel for `context`.
    public static func encode<F: Filter>(_ filter: F, into commandBuffer: any MTLCommandBuffer, source: any MTLTexture, sourceRect: PixelRect,
                                         destination: any MTLTexture, output: PixelRect, context ctx: FilterContext) throws {
        if output.isEmpty || sourceRect.isEmpty { return }
        guard filter.gpuChannels != .none, filter.supportsGPU(ctx, channels: 4) else {
            throw FilterError.gpuUnsupported("\(filter.label) on a layer's backdrop")
        }
        let gpu = try AlgoGPU.shared()
        var frame = PCAFrame(srcOrigin: SIMD2(sourceRect.x0, sourceRect.y0), srcSize: SIMD2(Int32(sourceRect.width), Int32(sourceRect.height)),
                             outOrigin: SIMD2(output.x0, output.y0), outSize: SIMD2(Int32(output.width), Int32(output.height)),
                             boundsOrigin: SIMD2(ctx.bounds.x0, ctx.bounds.y0), boundsSize: SIMD2(Int32(ctx.bounds.width), Int32(ctx.bounds.height)),
                             alpha: 1, mode: ctx.gpuModeCode, ncomp: 3, plane: 0, colorChannels: 3, firstChannel: 0)
        frame.repeatEdges = 1
        let pass = GPUPass(gpu: gpu, commandBuffer: commandBuffer, src: source, dst: destination, frame: frame, ctx: ctx, srcRect: sourceRect,
                           out: output, plane: 0, planeChannels: [0, 1, 2])
        // Kept from reuse until the commands that write them have run, a failed encoding's too.
        defer {
            let used = UnsafeSendable(pass.allocated)
            commandBuffer.addCompletedHandler { _ in gpu.releaseTextures(used.value) }
        }
        try filter.encodeGPU(pass)
    }
}

extension FloatImage {
    /// The image over `r`, its edge pixels repeated past its own rectangle.
    func repeatingEdges(over r: PixelRect) -> FloatImage {
        var out = FloatImage(rect: r, channels: channels)
        let n = channels, w = r.width, own = rect
        data.withUnsafeBufferPointer { s in
            out.data.withUnsafeMutableBufferPointer { d in
                let sp = UnsafeSendable(s), dp = UnsafeSendable(d)
                parallelChunks(r.height, minChunk: 16) { rows in
                    for row in rows {
                        let y = Int(min(max(r.y0 + Int32(row), own.y0), own.y1 - 1) - own.y0) * own.width
                        for col in 0..<w {
                            let x = Int(min(max(r.x0 + Int32(col), own.x0), own.x1 - 1) - own.x0)
                            for c in 0..<n { dp.value[(row * w + col) * n + c] = sp.value[(y + x) * n + c] }
                        }
                    }
                }
            }
        }
        return out
    }
}
