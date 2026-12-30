// Port of photocraft-compose (crates/compose/src/lib.rs planner semantics) and photocraft-gpu (crates/gpu/src/plan.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// The plan both compositors execute (architecture §7.1): a linear DrawOp program over a stack of
// straight-alpha RGBA buffers covering the render region. It is the only place Photoshop layer
// semantics are encoded — pass-through vs isolated groups, clipping, fill vs opacity, Blend If,
// knockout — so the CPU reference and the Metal compositor cannot diverge on them. Leaves (layer
// pixels, masks, effect shapes) are referenced by `LeafID` and supplied by a `RenderSource`
// (`DocumentPlanner` builds both from a PCDocument).
//
// photocraft's GPU planner emits passes over numbered slots; this port keeps the architecture's
// stack form, which a recursive tree walk emits directly (DocumentPlanner.swift maps compose's
// `composite_stack` / `composite_layer` / `composite_atop` to these ops).

import PCDocument
import PCFoundation

/// Identifies a leaf (layer content, pixel mask, vector-mask coverage, effect shape …).
public struct LeafID: Hashable, Sendable, CustomStringConvertible {
    public let raw: UInt64
    public init(raw: UInt64) { self.raw = raw }
    /// A layer's leaf of `role` (56 bits of layer id, 8 of role).
    public init(layer: UInt64, role: LeafRole) { raw = layer << 8 | UInt64(role.rawValue) }
    public var description: String { "leaf(\(raw >> 8).\(raw & 0xff))" }
}

public enum LeafRole: UInt8, Sendable {
    case content, mask, vectorMask, fillCache, shapeFill, shapeStroke, effectShape, background, other
    /// Part of a layer's leaf that one place in the plan asks for (its id is of the part, not the layer).
    case window
}

/// The pixels of a leaf.
public enum RenderLeaf: Sendable {
    /// Tiled document pixels (any colour model / depth; read as straight RGBA, or channel 0 for masks
    /// and shapes). Missing tiles read as the surface's default pixel. GPU-resident per
    /// (leaf, tile, `Tile.generation`).
    case surface(Surface)
    /// Pixels rendered over `image.rect` (1–4 channels: grey, grey+alpha, RGB, RGBA); `outside`
    /// beyond it (RGBA for content, `.x` for masks and shapes). `version` changes with the pixels.
    case image(FloatImage, outside: SIMD4<Float>, version: UInt64)
    /// A surface at a level of detail: pixel (x, y) is the block mean of the surface over
    /// [x·2^level, (x+1)·2^level) × [y·2^level, (y+1)·2^level) (TileReduction.swift), reduced lazily
    /// per tile where it is read, and GPU-resident per (leaf, level cell) by tile generation.
    /// `sampled`: the block's centre pixel instead of its mean (a quick preview that reads one pixel
    /// in 4^level).
    case reduced(Surface, level: Int, sampled: Bool = false)
}

/// Supplies the leaves and patterns a plan references (phase 2: a PCDocument adaptor).
public protocol RenderSource: Sendable {
    func leaf(_ id: LeafID) -> RenderLeaf?
    func pattern(id: String, name: String) -> PatternTile?
    /// The identity of a leaf's pixels without building it (cache keys for effect maps and
    /// feathered masks); nil for an unknown leaf.
    func leafVersion(_ id: LeafID) -> UInt64?
}

extension RenderSource {
    public func leafVersion(_ id: LeafID) -> UInt64? { leaf(id).map(LeafReader.version) }
}

/// A dictionary-backed `RenderSource` (tests, tools, simple callers).
public struct LeafTable: RenderSource {
    public var leaves: [LeafID: RenderLeaf]
    public var patterns: [PatternTile]
    public init(leaves: [LeafID: RenderLeaf] = [:], patterns: [PatternTile] = []) { self.leaves = leaves; self.patterns = patterns }
    public func leaf(_ id: LeafID) -> RenderLeaf? { leaves[id] }
    /// Looked up by id, then by name (photocraft-doc `pattern::find`).
    public func pattern(id: String, name: String) -> PatternTile? {
        if !id.isEmpty, let p = patterns.first(where: { $0.id == id }) { return p }
        return patterns.first { $0.name == name }
    }
}

/// A layer's effective mask: pixel mask with density and feather × vector-mask coverage with its
/// feather (`compose::mask_vals` / `masks::combined_mask`).
public struct MaskSpec: Hashable, Sendable {
    /// Grayscale mask (channel 0); outside its pixels its default (`surface`) or `outside.x` (`image`).
    public var pixel: LeafID?
    public var density: Float
    public var feather: Float
    /// Vector-mask coverage (channel 0), rendered by the source over the path bounds (+2 px).
    public var vector: LeafID?
    public var vectorFeather: Float

    public init(pixel: LeafID? = nil, density: Float = 1, feather: Float = 0, vector: LeafID? = nil, vectorFeather: Float = 0) {
        self.pixel = pixel; self.density = density; self.feather = feather; self.vector = vector; self.vectorFeather = vectorFeather
    }

    /// Gaussian sigma of a feather of `px` pixels (photocraft #5163 / #9476, `feather_sigma`): the feather,
    /// widened for small ones. Photoshop's 1 px feather has the variance 1.18, not 1, and from 1 to 10 px
    /// sigma² = feather² + 1/6 keeps its edge within 2 levels (sigma = feather was 8 off at 1 px); below
    /// 1 px the extra variance shrinks with the feather. Capped at 1000.
    public static func featherSigma(_ px: Float) -> Float {
        guard px.isFinite && px > 0 else { return 0 }
        let f = min(px, 1000)
        return min((f * f + min(f, 1) / 6).squareRoot(), 1000)
    }

    /// How far a mask feather spreads a mask's edge (a Gaussian of sigma = feather, or three box
    /// passes approximating it), with room to spare.
    public static func featherReach(_ feather: Float) -> Int32 {
        let s = featherSigma(feather)
        return s > 0 ? Int32((4 * s).rounded(.up)) + 2 : 0
    }

    /// Whether the mask is built canvas-wide (a feathered pixel or vector mask).
    public var hasFeather: Bool {
        (pixel != nil && MaskSpec.featherSigma(feather) > 0) || (vector != nil && MaskSpec.featherSigma(vectorFeather) > 0)
    }
}

/// How a layer's buffer blends into the backdrop.
public struct LayerBlend: Hashable, Sendable {
    public var mode: BlendMode
    public var opacity: Float
    /// Fill opacity (part of the blend for the "special eight", coverage otherwise).
    public var fill: Float
    /// Text blending gamma of type layers (1 = off).
    public var textGamma: Float
    public init(_ mode: BlendMode = .normal, opacity: Float = 1, fill: Float = 1, textGamma: Float = 1) {
        self.mode = mode; self.opacity = opacity; self.fill = fill; self.textGamma = textGamma
    }
}

/// A leaf drawn as a layer's own pixels.
public struct DrawTiles: Hashable, Sendable {
    /// `nil`: an empty (transparent) layer.
    public var leaf: LeafID?
    public var mask: MaskSpec?
    public init(leaf: LeafID?, mask: MaskSpec? = nil) { self.leaf = leaf; self.mask = mask }
}

/// A fill layer's content.
public struct FillOp: Hashable, Sendable {
    public var fill: Fill
    /// The frame gradients and linked patterns are laid out in (`compose::fill_frame`).
    public var frame: PixelRect
    public var mask: MaskSpec?
    public init(fill: Fill, frame: PixelRect, mask: MaskSpec? = nil) { self.fill = fill; self.frame = frame; self.mask = mask }
}

/// An adjustment layer's result mixed back over the backdrop.
public struct AdjustMix: Hashable, Sendable {
    public var mode: BlendMode
    /// Opacity × fill, or opacity alone when `fill` is below 1.
    public var opacity: Float
    /// The layer's Fill, below 1 only in one of the special eight blend modes, which blend a result
    /// pulled toward the mode's neutral colour (`PSBlend.blendRGBFill`, photocraft #9501); every
    /// other mode takes Fill in `opacity`.
    public var fill: Float = 1
    public var mask: MaskSpec?
    /// The result's coverage differs from the backdrop's (a blur spreads into clear pixels and thins
    /// at the canvas edge): Normal then mixes premultiplied colour and coverage, as Compositor draws
    /// these layers; the other modes blend colours and keep the backdrop's coverage.
    public var coverage: Bool
    public init(mode: BlendMode = .normal, opacity: Float = 1, fill: Float = 1, mask: MaskSpec? = nil, coverage: Bool = false) {
        self.mode = mode; self.opacity = opacity; self.fill = fill; self.mask = mask; self.coverage = coverage
    }
}

/// A filter adjustment as a plan applies it: `filter` (clamped to its ranges) at `scale` plan
/// pixels per document pixel (1 at full resolution, 2^-level at a level of detail), so lengths
/// shrink with the plan and patterns stay fixed in the document.
public struct FilterSpec: Hashable, Sendable {
    public var filter: FilterAdjustment
    public var scale: Float
    public init(_ filter: FilterAdjustment, scale: Float = 1) { self.filter = filter.clamped; self.scale = scale }

    /// The filter in a plan at level of detail `level` (one plan pixel per 2^level document pixels).
    public func atLevel(_ level: Int) -> FilterSpec {
        var f = self
        f.scale = scale / Float(1 << min(max(level, 0), 30))
        return f
    }
}

/// A filter that reads around each pixel (the blurs) applied to the backdrop beneath its layer.
/// Tiles and cells can't see past their own pixels, so the backdrop has a program of its own:
/// `program` is the plan up to the layer (the ops that made the backdrop, then `.remove` and
/// `.dropFloor` until it is alone on the stack). The compositor runs it once per render, over the
/// render region plus the filter's reach within the canvas, filters that, and each tile or cell
/// reads its part (Filters.swift).
public struct BackdropFilter: Hashable, Sendable {
    public var spec: FilterSpec
    public var program: [DrawOp]
    /// The op also pushes the backdrop itself, beneath the result: the planner dropped the ops that
    /// made it (the layer sat alone on the root stack), so the program's render stands in for them.
    public var pushesBackdrop: Bool
    public init(spec: FilterSpec, program: [DrawOp], pushesBackdrop: Bool) {
        self.spec = spec; self.program = program; self.pushesBackdrop = pushesBackdrop
    }
}

/// Channel restrictions and Blend If applied to a finished layer composite.
public struct FinishLayer: Hashable, Sendable {
    /// Per-channel weights (1 = the layer's result, 0 = the backdrop's value kept); `nil` = all blend.
    public var channels: SIMD3<Float>?
    public var blendIf: BlendIf?
    /// The stack holds the layer's own colours (`render_content`) under the result; adjustment
    /// layers have none ("This Layer" is judged by the result).
    public var hasOwn: Bool
    public init(channels: SIMD3<Float>? = nil, blendIf: BlendIf? = nil, hasOwn: Bool = false) {
        self.channels = channels; self.blendIf = blendIf; self.hasOwn = hasOwn
    }
}

public enum GroupKind: Hashable, Sendable {
    /// Children composite onto a fresh transparent buffer.
    case isolated
    /// Children composite onto (a copy of) the backdrop itself.
    case passThrough
    /// Children composite onto a copy of the clipping base made opaque.
    case clippedPassThrough
}

public enum PopGroup: Hashable, Sendable {
    /// The group's buffer (top) becomes its content: masked, then blended by a following op.
    case isolated(mask: MaskSpec?)
    /// [before, after] → `after` mixed back toward `before` by opacity × mask (premultiplied).
    case passThrough(opacity: Float, mask: MaskSpec?)
    /// [base, after] → `base` with its colour mixed toward `after`'s by opacity × mask × after's alpha, keeping its
    /// own alpha (a pass-through group of adjustments clipped to the base, photocraft #12612).
    case clippedPassThrough(opacity: Float, mask: MaskSpec?)
}

/// One instruction. Stack effects are written `[inputs] → [outputs]`, top last; every buffer covers
/// the render region.
public enum DrawOp: Hashable, Sendable {
    // Groups and buffers
    /// `.isolated`: [] → [transparent]; `.passThrough`: [b] → [b, b]; `.clippedPassThrough`: [b] → [b, b with alpha 1].
    case pushGroup(GroupKind)
    /// See `PopGroup`.
    case popGroup(PopGroup)
    /// [] → [transparent].
    case pushTransparent
    /// [… x(n) … top] → [… top, x(n)]: a copy of the element `n` below the top (0 = duplicate).
    case pick(Int)
    /// [x] → [].
    case drop
    /// [a, b] → [b, a].
    case swap
    /// Removes the element `n` below the top (0 = drop).
    case remove(Int)

    // Leaves
    /// [] → [layer pixels with masks].
    case drawTiles(DrawTiles)
    /// [] → [fill content with masks].
    case fill(FillOp)
    /// [] → [(0, 0, 0, mask)] (all ones without a mask): knockout shapes, clips, hiding masks.
    case pushMaskShape(MaskSpec?)
    /// [x] → [x with alpha × mask].
    case mask(MaskSpec)

    // Blending
    /// [backdrop, src] → [src blended into backdrop] (`blend_into_fill`, Dissolve included).
    case composite(LayerBlend)
    /// Marker: the top is a clipping base; `.clipped` ops follow (no stack effect).
    case beginClipBase
    /// [base, src] → [src composited atop base, keeping its alpha] (`composite_atop`).
    case clipped(LayerBlend)
    /// `clipped` for a layer in one of the special eight with Transparency Shapes Layer off: `mask`, which src's
    /// alpha already holds, is the coverage, and the rest of that alpha blends as Fill (photocraft #24130).
    case clippedShapeless(LayerBlend, mask: MaskSpec?)
    /// [x] → [x adjusted] (`adjust::apply_in`; transparent pixels untouched).
    case adjust(Adjustment)
    /// [x] → [x filtered]: a filter adjustment on the buffer itself (Grain and Add Noise read each
    /// pixel alone; a blur here sees clear pixels past the buffer). Transparent pixels untouched by
    /// the pointwise kinds.
    case filter(FilterSpec)
    /// [] → [filtered backdrop], or [backdrop, filtered backdrop] (`pushesBackdrop`): see
    /// `BackdropFilter`.
    case backdropFilter(BackdropFilter)
    /// [backdrop, adjusted] → [backdrop + (blend(backdrop, adjusted) − backdrop) × opacity × mask].
    case adjustMix(AdjustMix)
    /// [x] → [x rounded to `q` steps per unit] (adjustment results in integer documents).
    case quantize(Float)
    /// [before, (own), after] → [after with channel restrictions, then Blend If].
    case finishLayer(FinishLayer)
    /// [backdrop, content] → [content and its effects composited]; `atop`: [base, content] →
    /// effects over the base treated as opaque, keeping its alpha (clipped layers).
    case effect(EffectsSpec, atop: Bool)

    // Advanced blending
    /// Saves a copy of the top as the current stack's knockout floor (no stack effect).
    case saveFloor
    /// [] → [floor].
    case pushFloor
    /// Forgets the innermost floor.
    case dropFloor
    /// [target, shape, backdrop] → [before, shape, knocked, knocked]: where the shape has alpha
    /// the backdrop becomes the target; `clipAlpha` keeps alpha from growing (clipped layers). A Dissolve layer
    /// (`dissolved`) draws whole pixels: there the target weighs in by the shape's alpha.
    case knockoutBegin(clipAlpha: Bool, dissolved: Bool)
    /// [before, shape, knocked, after] → [result]: the shape's alpha × layer opacity sets the knockout's strength.
    case knockoutEnd(opacity: Float, dissolved: Bool)
    /// [before, after, shape] → [mix(before, after, shape.alpha × k)] (`advanced::mix`): clipped layers
    /// blended individually, masks hiding effects.
    case mixBy(Float)
    /// [a, with, without] → [a + with − without] premultiplied (layers clipped to pass-through groups).
    case addDifference
    /// [before, after] → [after inside `rect`, before outside] (artboards).
    case restrictTo(PixelRect)
}

/// Document-level inputs of a plan.
public struct RenderContext: Hashable, Sendable {
    public var canvas: PixelRect
    public var mode: ColorMode
    public var depth: SampleType
    public var globalLight: GlobalLight
    /// What the buffers hold (display RGB, or a Lab / CMYK document's own channels).
    public var native: NativeSpace

    public init(canvas: PixelRect, mode: ColorMode = .rgb, depth: SampleType = .u8, globalLight: GlobalLight = GlobalLight(),
                native: NativeSpace = .none) {
        self.canvas = canvas; self.mode = mode; self.depth = depth; self.globalLight = globalLight; self.native = native
    }

    public var transfer: Transfer { Transfer.forDocument(mode: mode, depth: depth) }
    public var space: BlendSpace { BlendSpace(lab: mode == .lab && native == .none, hdr: depth == .f32, native: native, ps8: depth == .u8) }
    public var quantum: Float? { adjustmentQuantum(depth) }
    /// Steps per unit of the document's stored samples (fill layers render at this depth, as a
    /// PSD stores their pixels); nil for 32-bit.
    public var storageQuantum: Float? {
        switch depth {
        case .u8: 255
        case .u16: 65535
        case .f32: nil
        }
    }
}

/// A DrawOp program and its document context.
public struct RenderPlan: Hashable, Sendable {
    public var context: RenderContext
    public var ops: [DrawOp]
    public init(context: RenderContext, ops: [DrawOp]) { self.context = context; self.ops = ops }

    /// The stack depth and saved floors after `ops` run from an empty stack (no checks: see
    /// `validate`).
    static func stackState(_ ops: [DrawOp]) -> (depth: Int, floors: Int) {
        var depth = 0, floors = 0
        for op in ops {
            switch op {
            case .pushGroup(.isolated), .pushTransparent, .drawTiles, .fill, .pushMaskShape, .pushGroup(.passThrough), .pushGroup(.clippedPassThrough), .pick, .pushFloor:
                depth += 1
            case .backdropFilter(let b): depth += b.pushesBackdrop ? 2 : 1
            case .popGroup(.passThrough), .popGroup(.clippedPassThrough), .drop, .remove, .composite, .clipped, .clippedShapeless, .adjustMix, .effect,
                 .restrictTo: depth -= 1
            case .finishLayer(let f): depth -= f.hasOwn ? 2 : 1
            case .knockoutBegin: depth += 1
            case .knockoutEnd: depth -= 3
            case .mixBy, .addDifference: depth -= 2
            case .saveFloor: floors += 1
            case .dropFloor: floors -= 1
            case .popGroup(.isolated), .swap, .mask, .adjust, .filter, .quantize, .beginClipBase: break
            }
        }
        return (depth, floors)
    }

    /// Checks the program's stack discipline: no underflow, one buffer at the end, floors balanced.
    public func validate() throws(PlanError) {
        var depth = 0, floors = 0
        func need(_ n: Int, _ i: Int) throws(PlanError) { if depth < n { throw .stackUnderflow(op: i) } }
        for (i, op) in ops.enumerated() {
            switch op {
            case .pushGroup(.isolated), .pushTransparent, .drawTiles, .fill, .pushMaskShape: depth += 1
            case .pushGroup(.passThrough), .pushGroup(.clippedPassThrough): try need(1, i); depth += 1
            case .popGroup(.isolated): try need(1, i)
            case .popGroup(.passThrough), .popGroup(.clippedPassThrough): try need(2, i); depth -= 1
            case .pick(let n): try need(n + 1, i); depth += 1
            case .drop: try need(1, i); depth -= 1
            case .swap: try need(2, i)
            case .remove(let n): try need(n + 1, i); depth -= 1
            case .mask, .adjust, .filter, .quantize: try need(1, i)
            case .backdropFilter(let b): depth += b.pushesBackdrop ? 2 : 1
            case .beginClipBase: try need(1, i)
            case .composite, .clipped, .clippedShapeless, .adjustMix, .effect, .restrictTo: try need(2, i); depth -= 1
            case .finishLayer(let f): try need(f.hasOwn ? 3 : 2, i); depth -= f.hasOwn ? 2 : 1
            case .saveFloor: try need(1, i); floors += 1
            case .pushFloor: if floors == 0 { throw .noFloor(op: i) }; depth += 1
            case .dropFloor: if floors == 0 { throw .noFloor(op: i) }; floors -= 1
            case .knockoutBegin: try need(3, i); depth += 1
            case .knockoutEnd: try need(4, i); depth -= 3
            case .mixBy, .addDifference: try need(3, i); depth -= 2
            }
        }
        if depth != 1 { throw .unbalanced(finalDepth: depth) }
        if floors != 0 { throw .floorsLeft(floors) }
    }
}

public enum PlanError: Error, Equatable, CustomStringConvertible {
    case stackUnderflow(op: Int)
    case unbalanced(finalDepth: Int)
    case noFloor(op: Int)
    case floorsLeft(Int)
    case missingLeaf(LeafID)

    public var description: String {
        switch self {
        case .stackUnderflow(let i): "plan: stack underflow at op \(i)"
        case .unbalanced(let d): "plan: \(d) buffers left at the end (want 1)"
        case .noFloor(let i): "plan: no knockout floor at op \(i)"
        case .floorsLeft(let n): "plan: \(n) floors left"
        case .missingLeaf(let l): "plan: missing \(l)"
        }
    }
}
