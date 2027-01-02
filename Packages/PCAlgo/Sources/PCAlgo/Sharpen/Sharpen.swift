// Port of photocraft-algo (crates/algo/src/sharpen.rs) and photocraft-engine's one-step presets
// (crates/engine/src/filters.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// Unsharp Mask, Smart Sharpen (basic), High Pass: each pixel's colour against its exact Gaussian
// blur (`conv_sep` with the full ⌈3σ⌉ kernel, premultiplied), transparent pixels untouched. Unsharp Mask
// and High Pass blur with `BlurCore.smallRadiusKernel` below radius 3 (photocraft #30321, #32356); Smart
// Sharpen and the one-step presets keep the sampled Gaussian, as photocraft's do.

import Metal
import PCFoundation

enum SharpenKit {
    enum Op: UInt32 {
        /// `presetUnsharp` is the one-step presets' form, whose threshold switches a pixel on or off.
        case unsharp = 0, smart = 1, highPass = 2, presetUnsharp = 3
    }

    /// What a sharpener blurs with: a kernel's weights along each axis, or the widths of running-sum boxes.
    enum Blur { case kernel([Float]), boxes([Int]) }

    /// High Pass's blur: from radius 64 on, three boxes as wide as Gaussian Blur's (photocraft's `box_widths`).
    static func highPassBlur(_ radius: Float) -> Blur {
        (64...1000).contains(radius) ? .boxes(BlurCore.boxesForGauss(radius, 3)) : .kernel(BlurCore.smallRadiusKernel(radius))
    }

    /// High Pass of `src`: what `blur` leaves out, around middle grey.
    static func highPass(_ src: FloatImage, _ out: PixelRect, _ ctx: FilterContext, _ blur: Blur) -> FloatImage {
        let grey = middleGrey(ctx)
        var res = withBlur(src, out, ctx, blur) { grey + ($0 - $1) }
        let extra = abExtra(ctx)
        if extra == 0 || res.channels < 3 { return res }
        let n = res.channels
        for i in 0..<out.area where !ctx.alpha || res.data[i * n + n - 1] > 0 { res.data[i * n + 1] += extra; res.data[i * n + 2] += extra }
        return res
    }

    /// High Pass's middle grey, as measured in Photoshop (AB-R-1473): level 128 in 8 bits, where CMYK counts from white
    /// down, so 127 of ink, and half at the other depths. Measured in RGB, Lab and CMYK; the one-channel modes and Indexed
    /// follow RGB unmeasured, and Multichannel keeps a half.
    static func middleGrey(_ ctx: FilterContext) -> Float {
        guard ctx.sample == .u8 else { return 0.5 }
        return switch ctx.mode { case .cmyk: 127.0 / 255; case .multichannel: 0.5; default: 128.0 / 255 }
    }

    /// No colour in a and b is 128/255 at every depth, half an 8-bit level above 0.5: what 16-bit Lab needs beyond
    /// `middleGrey` (photocraft #30324, and measured here).
    static func abExtra(_ ctx: FilterContext) -> Float { ctx.mode == .lab && ctx.sample == .u16 ? 128.0 / 255 - 0.5 : 0 }

    /// photocraft `with_blur`: `f(original, blurred)` on the colour channels of visible pixels.
    static func withBlur(_ src: FloatImage, _ out: PixelRect, _ ctx: FilterContext, _ blur: Blur, _ f: (Float, Float) -> Float) -> FloatImage {
        let blurred = switch blur {
        case .kernel(let k): BlurCore.convSep(src, out, k, k, ctx.alpha)
        case .boxes(let b): BlurCore.boxPasses(src, out, ctx.alpha, b)
        }
        var res = src.crop(out)
        let n = src.channels, cc = ctx.colorChannels(n)
        res.data.withUnsafeMutableBufferPointer { px in
            blurred.data.withUnsafeBufferPointer { bl in
                for i in 0..<out.area {
                    let b = i * n
                    if ctx.alpha && px[b + n - 1] <= 0 { continue }
                    for c in 0..<cc { px[b + c] = f(px[b + c], bl[b + c]) }
                }
            }
        }
        return res
    }

    /// The threshold is taken off the boost (`k` is Amount), as Photoshop does: an edge near it is sharpened a little
    /// instead of fully or not at all (photocraft #32355, measured there).
    static func unsharp(_ o: Float, _ b: Float, k: Float, t: Float) -> Float {
        let d = o - b
        if t <= 0 { return o + k * d }
        let boost = max(k * abs(d) - t, 0)
        return d < 0 ? o - boost : o + boost
    }

    static func presetUnsharp(_ o: Float, _ b: Float, k: Float, t: Float) -> Float {
        let d = o - b
        return abs(d) + 1e-6 >= t ? o + k * d : o
    }

    static func smart(_ o: Float, _ b: Float, k: Float, nr: Float) -> Float {
        let d = o - b
        let keep = 1 - nr * expf(-(abs(d) * 40))
        return o + k * d * keep
    }

    struct Params: BitwiseCopyable {
        var op: UInt32
        var k: Float
        var t: Float
        var nr: Float
    }

    /// Blurs the pass source exactly (`conv_sep`) and combines it with the original.
    static func encodeHighPass(_ pass: GPUPass, _ blur: Blur) throws {
        try encode(pass, blur, params: .init(op: Op.highPass.rawValue, k: middleGrey(pass.ctx), t: 0, nr: abExtra(pass.ctx)))
    }

    static func encode(_ pass: GPUPass, _ blur: Blur, params: Params) throws {
        let blurred = try pass.texture(pass.out)
        switch blur {
        case .kernel(let k): try pass.encodeConvSep(input: pass.src, inRect: pass.srcRect, output: blurred, outRect: pass.out, kx: k, ky: k)
        case .boxes(let b): try pass.encodeBoxPasses(input: pass.src, inRect: pass.srcRect, output: blurred, outRect: pass.out, boxes: b)
        }
        try pass.dispatchOut("pca_sharpen_combine", params: params, textures: [pass.src, blurred, pass.dst])
    }
}

/// Filter › Sharpen › Unsharp Mask: amount %, radius px (σ), threshold levels.
public struct UnsharpMask: Filter, Hashable {
    public var amount: Float
    public var radius: Float
    public var threshold: Float
    public init(amount: Float = 100, radius: Float = 1, threshold: Float = 0) {
        self.amount = amount; self.radius = radius; self.threshold = threshold
    }
    public var label: String { "Unsharp Mask" }
    public func halo(bounds: PixelRect) -> Halo { .gaussian(radius) }
    public func cpu(_ src: FloatImage, out: PixelRect, ctx: FilterContext) -> FloatImage {
        let k = amount / 100, t = threshold / 255
        return SharpenKit.withBlur(src, out, ctx, .kernel(BlurCore.smallRadiusKernel(radius))) { SharpenKit.unsharp($0, $1, k: k, t: t) }
    }
    public func encodeGPU(_ pass: GPUPass) throws {
        try SharpenKit.encode(pass, .kernel(BlurCore.smallRadiusKernel(radius)), params: .init(op: SharpenKit.Op.unsharp.rawValue, k: amount / 100, t: threshold / 255, nr: 0))
    }
}

/// Filter › Sharpen › Smart Sharpen (photocraft's basic form): amount %, radius px, noise
/// reduction % suppressing noise-level differences.
public struct SmartSharpen: Filter, Hashable {
    public var amount: Float
    public var radius: Float
    public var reduceNoise: Float
    public init(amount: Float = 100, radius: Float = 1, reduceNoise: Float = 10) {
        self.amount = amount; self.radius = radius; self.reduceNoise = reduceNoise
    }
    public var label: String { "Smart Sharpen" }
    public func halo(bounds: PixelRect) -> Halo { .gaussian(radius) }
    public func cpu(_ src: FloatImage, out: PixelRect, ctx: FilterContext) -> FloatImage {
        let k = amount / 100, nr = clampf(reduceNoise / 100, 0, 1)
        return SharpenKit.withBlur(src, out, ctx, .kernel(BlurCore.gaussianKernel(radius))) { SharpenKit.smart($0, $1, k: k, nr: nr) }
    }
    public func encodeGPU(_ pass: GPUPass) throws {
        try SharpenKit.encode(pass, .kernel(BlurCore.gaussianKernel(radius)), params: .init(op: SharpenKit.Op.smart.rawValue, k: amount / 100, t: 0, nr: clampf(reduceNoise / 100, 0, 1)))
    }
}

/// Filter › Other › High Pass: middle grey + (original − blur).
public struct HighPass: Filter, Hashable {
    public var radius: Float
    public init(radius: Float = 10) { self.radius = radius }
    public var label: String { "High Pass" }
    public func halo(bounds: PixelRect) -> Halo { .gaussian(radius) }
    public var processesWholeArea: Bool { if case .boxes = SharpenKit.highPassBlur(radius) { true } else { false } }
    public func cpu(_ src: FloatImage, out: PixelRect, ctx: FilterContext) -> FloatImage {
        SharpenKit.highPass(src, out, ctx, SharpenKit.highPassBlur(radius))
    }
    public func encodeGPU(_ pass: GPUPass) throws {
        try SharpenKit.encodeHighPass(pass, SharpenKit.highPassBlur(radius))
    }
}

/// Unsharp Mask, High Pass or Surface Blur on a picture reduced by `scale`, for a zoomed-out view of a filter layer: what
/// the filter at full size would leave after the reduction, as nearly as the reduced pixels tell. The sharpeners' blur has
/// the spread of the full-size one in reduced pixels; a Gaussian and the reduction change places with little error, so
/// without a threshold or clipping the two agree closely. Surface Blur's window shrinks with the picture.
public struct ReducedFilter: Filter, Hashable {
    public enum Base: Hashable, Sendable, Codable { case unsharpMask(UnsharpMask), highPass(HighPass), surfaceBlur(SurfaceBlur) }
    public var base: Base
    /// Reduced pixels per full-size pixel, 0–1.
    public var scale: Float
    public init(_ base: Base, scale: Float) { self.base = base; self.scale = scale }

    /// Whether each pixel reads a whole window of others, which takes long at a large radius.
    public var isWindowed: Bool { window != nil }

    private var window: SurfaceBlur? {
        guard case .surfaceBlur(let s) = base else { return nil }
        // The whole window's width shrinks, its middle pixel with it.
        return SurfaceBlur(radius: max(((2 * s.radius.rounded() + 1) * scale - 1) / 2, 0), threshold: s.threshold)
    }
    private func sigma(_ radius: Float) -> Float { BlurCore.smallRadiusSigma(radius) * scale }
    private var blur: SharpenKit.Blur {
        switch base {
        case .unsharpMask(let u): .kernel(BlurCore.gaussianBlurKernel(sigma(u.radius)))
        case .highPass(let h) where sigma(h.radius) >= 64: .boxes(BlurCore.boxesForGauss(sigma(h.radius), 3))
        case .highPass(let h): .kernel(BlurCore.gaussianBlurKernel(sigma(h.radius)))
        case .surfaceBlur: .kernel([1])
        }
    }
    public var label: String {
        switch base { case .unsharpMask(let f): f.label; case .highPass(let f): f.label; case .surfaceBlur(let f): f.label }
    }
    public func halo(bounds: PixelRect) -> Halo {
        if let window { return window.halo(bounds: bounds) }
        return switch blur {
        case .kernel(let k): .radius(Int32(k.count / 2))
        case .boxes(let b): .radius(Int32(b.reduce(0) { $0 + $1 / 2 }))
        }
    }
    public func cpu(_ src: FloatImage, out: PixelRect, ctx: FilterContext) -> FloatImage {
        switch base {
        case .unsharpMask(let u): SharpenKit.withBlur(src, out, ctx, blur) { SharpenKit.unsharp($0, $1, k: u.amount / 100, t: u.threshold / 255) }
        case .highPass: SharpenKit.highPass(src, out, ctx, blur)
        case .surfaceBlur: window!.cpu(src, out: out, ctx: ctx)
        }
    }
    public func encodeGPU(_ pass: GPUPass) throws {
        switch base {
        case .unsharpMask(let u):
            try SharpenKit.encode(pass, blur, params: .init(op: SharpenKit.Op.unsharp.rawValue, k: u.amount / 100, t: u.threshold / 255, nr: 0))
        case .highPass: try SharpenKit.encodeHighPass(pass, blur)
        case .surfaceBlur: try window!.encodeGPU(pass)
        }
    }
}

/// Filter › Sharpen › Sharpen / Sharpen More / Sharpen Edges: photocraft's one-step presets
/// (60 %/0.5/0, 150 %/0.6/0, 100 %/0.8/6), Unsharp Mask as it was before photocraft #32356: the sampled
/// Gaussian, and a threshold that switches a pixel on or off.
public struct SharpenPreset: Filter, Hashable {
    public enum Strength: String, Codable, Sendable, Hashable, CaseIterable {
        case sharpen, sharpenMore, sharpenEdges
    }
    public var strength: Strength
    public init(_ strength: Strength = .sharpen) { self.strength = strength }
    private var settings: UnsharpMask {
        switch strength {
        case .sharpen: UnsharpMask(amount: 60, radius: 0.5, threshold: 0)
        case .sharpenMore: UnsharpMask(amount: 150, radius: 0.6, threshold: 0)
        case .sharpenEdges: UnsharpMask(amount: 100, radius: 0.8, threshold: 6)
        }
    }
    public var label: String {
        switch strength { case .sharpen: "Sharpen"; case .sharpenMore: "Sharpen More"; case .sharpenEdges: "Sharpen Edges" }
    }
    public func halo(bounds: PixelRect) -> Halo { settings.halo(bounds: bounds) }
    public func cpu(_ src: FloatImage, out: PixelRect, ctx: FilterContext) -> FloatImage {
        let u = settings, k = u.amount / 100, t = u.threshold / 255
        return SharpenKit.withBlur(src, out, ctx, .kernel(BlurCore.gaussianKernel(u.radius))) { SharpenKit.presetUnsharp($0, $1, k: k, t: t) }
    }
    public func encodeGPU(_ pass: GPUPass) throws {
        let u = settings
        try SharpenKit.encode(pass, .kernel(BlurCore.gaussianKernel(u.radius)),
                              params: .init(op: SharpenKit.Op.presetUnsharp.rawValue, k: u.amount / 100, t: u.threshold / 255, nr: 0))
    }
}
