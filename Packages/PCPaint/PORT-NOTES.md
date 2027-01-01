# PCPaint — port notes

Port of **photocraft-paint** (`crates/paint`, ~7.6 K lines of Rust, MIT OR Apache-2.0, © ArtCraft
Team and the PhotoCraft contributors) to Swift 6 + Metal for macOS 26+. Depends only on
`PCFoundation`.

**Status:** the whole crate is ported: brush model, presets, dynamics, the CPU reference
rasteriser/compositor, the frozen scalar reference, Mixer Brush, Color Replacement, Background
Eraser, retouch machinery, symmetry and cursor outlines. The clone/heal/history sampling sequence
the engine drives on top of `retouch.rs` was added too. A Metal renderer runs the same strokes
**bit-identically** to the CPU reference: same pixels, single pass or symmetry, live tail previews
included. `swift build` and `swift test` are clean (no warnings): 117 tests in 24 suites, ~50 s
wall in debug (2026-10-12, after PCFoundation's Debug-speed work; ~90 s before).

## File map

| Swift (`Sources/PCPaint/`) | photocraft source | Notes |
|---|---|---|
| `Brush.swift`, `BrushCoding.swift` | `brush.rs` | Model plus serde-compatible Codable: camelCase keys, `#[serde(default)]` per section, externally tagged enums, the `pressure_size`/`pressure_opacity` aliases, `square` omitted when off, loaded stored tiles encoded as their bitmap, blend modes as photocraft names (`"LinearDodge"`). |
| `Paint.swift` | `lib.rs` | `StrokePoint`, `Stroke`, `Dab`, `dabs()`, `tipFalloff`, `halfCoverageRadius`, `dabCoverage`, `applyStroke`, `smooth`. |
| `RoundTip.swift` | (new) | The round tip's shape, measured from Photoshop, and a dab spacing that hides its dabs. See "The round tip". |
| `Dynamics.swift` | `dynamics.rs` | Smoother (eased per sample/pulled string), PathWalker (spacing, speed spacing, pixel grid, airbrush), DabBuilder/DualBuilder, DabGenerator. |
| `CornerCurve.swift` | `dynamics.rs` | The curve that rounds a fast stroke's corners. |
| `Render.swift` | `render.rs` | BrushContext, `rasterizeInto` (with the computed-tip fast path), CoverageMap, StrokeRenderer (incremental composite, tail preview, `compositeUnionMany/Live`), StrokeCompositor, `renderStroke`. |
| `RenderReference.swift` | `render_reference.rs` | The frozen scalar oracle, kept as frozen. It still uses `maskCombine` for per-tip texture where production uses `textureCombine`; the two differ only for Subtract, Color Dodge/Burn and Height/Linear Height. |
| `MetalStrokeRenderer.swift`, `Shaders/PCPaint.metal` | (new) | GPU dab accumulate and composite kernels. |
| `StrokeSession.swift` | architecture §4.3/§6 | `PointerEvent` → `PaintStroke` → `StrokeUpdate` damage → `StrokeTransaction`. |
| `Presets.swift` | `presets.rs` | 36 built-ins in 4 groups. |
| `Procedural.swift` | `procedural.rs` | Patterns and generated tips. |
| `Tile.swift` | `tile.rs` | GrayTile (base64 LE u16 or float array), StoredTile, Mips, PatternImage, Base64. |
| `RNG.swift` | `rng.rs` | SplitMix64 counter hashes, streams. |
| `Mixer.swift` | `mixer.rs` | |
| `Replace.swift` | `replace.rs` | |
| `BackgroundEraser.swift` | `bg_erase.rs` | |
| `Retouch.swift` | `retouch.rs` | Region, Footprint, strokeCoverage, applyCoverage, applyDabStroke, mixBack, Smudge. |
| `CloneSource.swift` | engine `retouch_cmds.rs`, `presets/clone_source.rs` | CloneMapping (translation or affine resample), CloneSource (aligned anchor), cloneStamp, healingBrush (the Poisson solver is injected), historyBrush, LiveRetouch. |
| `Symmetry.swift` | `symmetry.rs` | |
| `Outline.swift` | `outline.rs` | Plus `tipOutlinePath` → `CGPath` for the cursor overlay. |
| `PixelOps.swift`, `Numerics.swift` | raster `to_rgba`/`from_rgba`, Rust numeric semantics | See "Numerics". |
| `Sources/PCPaintBench/main.swift` | `examples/bench_brush.rs` | Release benchmark. |

Tests (`Tests/PCPaintTests/`): `BrushTests` (all of `brush_tests.rs`), `LibTests` (lib, rng, tile,
procedural, symmetry, outline and presets tests), `RenderReferenceTests`, and `ToolTests`
(retouch, mixer, replace and bg_erase tests) are ports. `MetalParityTests`, `SessionTests`, `RoundTipTests` and
`TipOracleTests` (177 of Photoshop's own strokes, when the measurement batch is at hand) are new.

## Smudge

Measured in Photoshop 28.1 (batch M10, 105 strokes, 5 to 200 px; AB-T-0826). photocraft's Smudge, which the port had, picked
colour up after laying its own down and followed Spacing; its later rule (`transport_smudge`, 325192e9f8) is right at 20 px
only, as its step grows with the size.

- **A dab on every pixel of the path**, on whole pixels, whatever Spacing says (`Smudge.step`, `placed`): 1 to 50 % gave the
  same picture, and 1000 % in photocraft's #2140. With Spacing off the pointer's speed still sets it, and with Scattering or
  Shape Dynamics the brush's Spacing does; neither was measured. Nor were brushes over 200 px; over 1000 px the step is a
  thousandth of the size, to bound the work.
- **Pick up, then lay down.** Each pixel goes into the carried colour as it was before the dab. So at Strength s colour
  moves s times as fast as the brush, and a hard smear is half faded s / (1 − s) brush sizes on.
- **How close.** About one level of 255 on average in 16-bit (`SmudgeOracleTests`), 3 at 5 px. The largest differences are at
  a tip's rim. Transparency and Finger Painting follow photocraft's measurements at 20 px.
- **Left out.** In 8-bit Photoshop leaves a grey film along a large smear, up to 17 levels dark at 80 px and 50 %, which its
  16-bit result doesn't have.
- **Not measured:** strokes that touch the canvas's edge (they paint the same live and committed), pen pressure, and in
  Photoshop anything but colour and grey pixels. Here transparency, CMYK and masks fade exactly as colour does.
- **Speed.** Dabs on whole pixels are one picture moved (`StampCache`), rows are shared between the cores from 30,000 pixels.
  On a Mac Studio in release, with some other work running: against the old tool with dabs 1 px apart, as the editor drew it,
  a 10 px live move is faster at every size (200 px soft 6.2 to 1.9 ms, 600 px 28 to 13 ms). Against the old tool at 25 %
  Spacing a whole stroke takes longer, as there are more dabs (80 px soft 11 to 28 ms, 600 px 115 to 283 ms). Brushes whose
  dabs differ (noise, a texture in each tip, pressure on the size) are drawn dab by dab: with noise 200 px is a little
  faster, 600 px half as fast (31 to 48 ms a move).

## The round tip

photocraft's round tip ended at the brush's size. Photoshop's doesn't: `RoundTip` follows single clicks of Photoshop 28.1
(batch M8: every 5 % of hardness, 1 to 400 px), a solid core with a Gaussian shoulder around it.

- **Shape.** Core and shoulder each have a part that grows with the size and a part in pixels, which photocraft's own
  measured table (cf804c4b27) leaves out: without it large hard tips are 13 to 28 % off.
- **Reach.** At hardness 0 a tenth of the paint is left at the brush's radius, and some of it 1.7 radii out. Everything that
  bounds a dab (`dabRect`, footprints, damage, the stroke limits, the colour Smudge carries) uses `reach`; the size keeps
  its meaning elsewhere. What Spot Healing and Remove rebuild leaves out the rim under 2 %.
- **Between pixels.** Photoshop shifts the tip's bitmap to the dab's place, sharing each value between the pixels it
  falls on. The engine does the same where it shows (shoulder under 5 px), so a hard tip of 1 to 5 px is only solid when
  it sits on a pixel's middle.
- **Spacing.** Dabs build up, so a soft stroke's width follows its spacing. Photoshop's brushes use 25 %. A hard tip at 25 %
  shows bumps; `RoundTip.smoothSpacing` stays at 25 % while the edge hides them.
- **Not Photoshop's:** a flattened tip under 3 px thick (sampled by area, not measured), sizes with fractions (Photoshop
  paints whole ones), and hard tips over 200 px, whose edge lies up to 1.3 px further out than Photoshop's.
- Pencil, square and sampled tips are as they were.

## Smoothing

`Smoother` moves the brush, `CornerCurve` rounds the path it leaves, and `DabGenerator` runs both, so the CPU and Metal
renderers, the live tail and the commit share them. The numbers are photocraft's measurements of the reference
application (#2138, #11888, #17732, #35266; its 5933b25db5); none were taken again here.

- **Above 0 %, timed input:** each pen sample moves the brush a fixed share of the way (`smoothingPulls`: 31 % at 10 %
  Smoothing, 6.6 % at 50 %, 5 % from about 55 % on) towards the sample before it, however far apart in time. Mouse
  samples are merged to one per 16 ms. Stroke Catch-Up adds a step every 50 ms without a new position. This replaces the
  time constant of photocraft #11888 (`smoothingStepMs`, `smoothingTauMs` and `smoothingTauExp` are gone).
- **Untimed input** keeps one step per point, as before. Points fed in short untimed pieces barely lag: at 2 px a piece,
  2 px at 50 %. A host that wants the measured feel has to send the raw samples with their times.
- **Corners** are rounded with a centripetal Catmull-Rom spline through the smoother's output, also at 0 %. Above 0 % a
  stretch whose turns go opposite ways stays straight. The newest arc waits for the next point; the live tail draws it.
- **`Smoothing.enabled`** is the options bar's check. Off, points are joined with straight lines; the amount is kept.
- **A host that draws its own curve** should turn Smoothing off where it would send 0 %. Left on, each live update also
  redraws the waiting arc: 0.43 ms instead of 0.25 for a 30 px brush, 8.4 instead of 6.6 at the 95th percentile for a
  soft 400 px one (M5 Max, release, gpu_quiet=yes). Off, it costs and paints what 0 % did in 0.30.0.
- **Pen or mouse:** `StrokePoint.pressurePresent`. A point made with a pressure is a pen's; `withoutPressure` and a
  point decoded without `pressure` are a mouse's.

Where this differs from photocraft:

- A pulled string carries the pointer's own pose, as before; photocraft blends it along the string (#5713). How the
  reference application does that wasn't measured. Strings above 0 % therefore paint exactly as in 0.30.0.
- Catch-Up On Stroke End is still on by default; photocraft's is off (#11887). Off, a scripted stroke would end short.

Fixed on the way: `LiveRetouch` drew the tail's whole box with the tail's coverage alone, which erased the stroke in
the tiles of that box the tail didn't touch. A clone stroke at 50 % that crossed itself previewed up to 2,287 wrong
pixels; the commit was right. `coverageIn(_:over:)` takes the rest from the stroke.

## Numerics

Rust semantics are spelled out once in `Numerics.swift`, because Swift's own conversions trap where
Rust saturates:

- `clampR`: Rust `f32::clamp`, which lets NaN pass through.
- `minR`/`maxR`: IEEE minNum, which ignores a NaN operand.
- Saturating `as` casts: NaN becomes 0.
- `rem_euclid`/`div_euclid`, saturating `i32` arithmetic, and Rust's `to_degrees`/`to_radians` constants.

The hostile-input tests (NaN or infinite dab fields, huge scatter, far centres) pass. Integer-format
writes go through `Surface.writeRegionSafe`, which stores NaN as 0 the way Rust does (see FCR 1).

## Metal renderer

**Stroke-local tiles.** The stroke buffer is pooled 64×64 `r32Float` tiles in shared `MTLBuffer`s,
one plane each for coverage, wet-edge depth, per-dab native colour and dual-brush coverage. Only
touched tiles exist. Buffers were chosen over `MTLTexture` because they are CPU-visible without a
blit, they grow in place, and access costs the same on unified memory.

**Accumulate (`pcp_accumulate`).**
- Per batch, the CPU builds `PcpDab` records with exactly the per-dab set-up `rasterizeInto` does
  (trig, grid snapping, mip level, rectangle). It also builds per-tile dab bins in stroke order.
- Grid is 4096 × tiles. Each thread owns one pixel and walks its tile's bin in order, applying
  build-up (`c ← c + v·(ceil − c)`), the deepest wet-edge depth and the per-dab colour mix.
- Order is preserved, so there are no atomics and no races. Dual-brush dabs use the same kernel on
  their own pool.

**Composite (`pcp_composite`).**
- The pre-stroke 256² surface tiles (and the selection) are staged into a shared buffer.
- The kernel composites in place for every dirty coverage tile ∩ stroke bounds: stroke masks (wet
  edges, dual, texture), opacity × selection, Dissolve, erase, lock transparency, per-dab colour,
  Normal "over" in native channels or any blend mode via PCBlend's `pc_composite`, then the 8-bit
  dither and quantisation.
- The clipped rows are copied back into the target's tiles.
- Normal, Dissolve and erase run on the GPU in every colour model. Other blend modes run on the GPU
  in RGB and Gray. In CMYK and Lab they composite on the CPU from the GPU coverage
  (`cpuCompositeFallbacks`), because the managed CMYK transform is CPU-only.

**Symmetry.** Up to four passes share the pools, keyed (pass, tile). The kernel merges them per
pixel exactly as `CoverageMap.unionMax` does: first tile whole, later passes where greater, with
their colour, and the deepest depth.

**Live preview (`compositeLive`).**
- Copies the tiles that each pass's smoothing tail touches into scratch slots with a blit, and
  renders the tail dabs there.
- Composites with those slots and restores the previous tail's pixels.
- The result is exactly what `StrokeRenderer.compositeUnionLive` (and so `finish` + composite)
  gives.

**Bit-exactness.** I measured the GPU's float arithmetic against Swift on 1 M random inputs (M5 Max):

| Operation | Mismatches vs Swift |
|---|---|
| `x / y` | 0 (correctly rounded in safe mode) |
| `sqrt` | 32 % differ |
| `precise::sqrt` | 0 |
| `a * b + c` | 26 % differ (contracted to FMA) |
| `a * b + c` with `#pragma METAL fp contract(off)` | 0 |

So PCPaint compiles its library (key `pcpaint.shaders.v2`) as `#pragma METAL fp contract(off)` +
PCBlend.metal + PCPaint.metal, and uses `precise::sqrt`. The kernels also repeat the Swift reference's
operation order and `clamp` (NaN-passing) semantics.

## Parity (GPU vs CPU reference)

`MetalParityTests` renders the same chunked strokes through both renderers and compares the raw
stroke buffers (coverage, depth, colour, dual) and the composited pixels. The brief allowed up to
1/255 at 8-bit; every comparison is exact (difference 0):

- **Brushes (28 configurations).** Soft and hard round, small-tip area sampling, Pencil, 1 px Pencil,
  Block, Shape Dynamics (size/angle/roundness jitter, flips), Tilt Scale + Brush Projection,
  scatter/count, Transfer, sampled tips (normal, tiny, aliased), Noise, Wet Edges, stroke texture at
  scale ≠ 1 and = 1, per-tip Height texture with depth jitter, Dual Brush (round and sampled), Color
  Dynamics, erase, Dissolve, Multiply, Color, smoothing, airbrush, and everything at once.
- **Formats.** RGBA8/16/32f, RGB16 with no alpha, GrayA8, Gray8, Gray32f, CMYKA8, CMYKA32f, LabA8:
  0 differing samples.
- **Selection and lock transparency.** 0 differing.
- **Symmetry.** Dual, vertical and diagonal (rotated) passes, live after every chunk and finished:
  0 differing, including the CMYK CPU-fallback composite.
- **Live tail preview.** Equals finishing the stroke at that point, in both RGBA8 and RGBA32f.
- **Benchmark stroke** (4096² RGBA8): 0 of 67,108,864 bytes differ.
- **Presets.** `metalOneShotRenderEqualsTheCPUReference` renders all 36 built-ins byte-identically.
- **Fast path vs frozen reference.** The CPU fast path matches the frozen scalar reference bit for
  bit (`RenderReferenceTests`, ported).

## Benchmark

Command: `swift run -c release pcpaint-bench 7` (or `.build/out/Products/Release/pcpaint-bench 7`).

Setup: a 2,000-dab stroke with a 200 px soft brush (hardness 0, flow 0.6, Shape Dynamics: size
jitter 35 %, angle jitter 50 %, roundness jitter 40 % / min 60 %) on a materialised 4096² RGBA8
layer, 1,080 points. Times are the minimum of 7 warm runs after a warm-up, on an M5 Max:

| | CPU reference | Metal | Speed-up |
|---|---|---|---|
| One-shot: dabs + accumulate | 592 ms | 11.1 ms | |
| One-shot: composite | 75 ms | 6.3 ms | |
| **One-shot total** | **667 ms** | **17.6 ms** | **~38×** |
| 16-point chunks, composite after each: total | 727 ms | 38 ms | ~19× |
| 16-point chunks: worst chunk | 33 ms | 3.8 ms | |

That is with Photoshop's tip (2026-12-30), whose fully soft edge covers 2.9 times the area of the one before it: the same
stroke took 239 ms on the CPU and 12.3 ms in Metal then. Hard brushes take as long as they did, and at hardness 0.5 a
stroke takes about 1.7 times as long.

The GPU's chunked total is dominated by one wait per chunk, which suits a canvas that composites
once per frame.

## Canvas API (how a tool uses it)

```swift
let stroke = try PaintStroke(brush: b, layer: layerSurface, selection: sel, lockTransparency: lock,
                             zoom: viewZoom, symmetry: sym, backend: .auto)   // Metal when available
let u = try stroke.feed(coalescedPointerEvents)  // StrokeUpdate: damage rect + 256² tiles to re-upload
// draw stroke.surface's u.tiles; stroke.smoothingString for the lazy-mouse line
while stroke.wantsTime { try stroke.tick(timeUs: now) }   // airbrush build-up, smoothing catch-up
let txn = try stroke.end()   // StrokeTransaction: before/after tiles (shared storage); undo(&s)/redo(&s)
```

`PointerEvent` carries the architecture §4.3 fields: position, pressure, tilt, twist, time in µs,
buttons, mods and kind. A mouse reports full pressure and no tilt.

Lower-level entry points:

- **Renderers.** `StrokeRenderer` (CPU) and `MetalStrokeRenderer` (GPU), each with
  `push`/`finish`/`composite(all:)`. The CPU renderer also has `compositeUnionLive`; the GPU one has
  `compositeLive` and `push(passes:)`.
- **One-shot.** `renderStroke`, `renderStrokeMetal`, `dabs(Stroke)`.
- **A line that must reach its end.** `StrokeRenderer.withEndpointDab()` lays a dab on the stroke's last point, unless the
  spacing already put one within 1/256 px of it (photocraft da6ea15bd6; the Selection Brush's Shift-click, AB-T-0838).
- **Tools.** `MixerBrush.apply`, `ColorReplacement.apply`, `BackgroundEraser.apply`,
  `Retouch.cloneStamp` / `healingBrush(solver:)` / `historyBrush` / `applyDabStroke` /
  `applyCoverage`, `Smudge`, `LiveRetouch` (its `Paint.sampled` takes the paint image from the
  caller, as PCEngine's live Clone Stamp does for the composite, AB-T-0299).
- **Cursor and geometry.** `BrushOutline.tipOutline` / `tipOutlinePath`, `gridSquare` (Pencil
  cursor), `PresetSymmetry` (reflected passes, axis segments), `BrushPresets.builtin()`.

## What's left

- **Sequential-dab tools are CPU only.** These are the Mixer Brush, Color Replacement, Background
  Eraser, Smudge, and `applyDabStroke` for Dodge/Burn/Blur. Each dab reads the previous dab's
  result, so a GPU version needs one dispatch per dab.
- **The Healing Brush needs a solver.** It takes the seamless-clone solve as a closure, because
  photocraft-algo's `poisson::seamless_clone` belongs to PCAlgo.
- **Healing at edges** (photocraft #33229, #33232). The solve covers only pixels on the canvas that have a source
  (`Retouch.clipCoverage`); the others stay as they are.
- **Dab spacing follows the tip as drawn** (photocraft #17310–17312): its short axis, and its size after Size Fade.
  A fade that reaches zero ends the stroke.
- **`sinCos` in `Numerics.swift` stays out of line.** Both renderers must round a dab's angle alike, and the compiler
  merges some `sinf`/`cosf` pairs into a `sincosf` that rounds differently.
- **Clone sources.** Clone Source W/H/rotation is supported via `CloneMapping.transformMatrix`; the
  multi-slot Clone Source panel state is engine/tool state.
- **Staging copies.** The GPU composite stages pre-stroke tiles through CPU `memcpy`. A
  layer-resident tile cache (PCRender, keyed by `Tile.generation`) would remove those copies.
- **`PaintStroke.end()`** recomposites the finished stroke from the pre-stroke pixels. That is cheap
  on the GPU (~5 ms for the benchmark) and costs ~40 ms on the CPU.
- **Out of photocraft-paint's scope, so not here:** `.abr` import (photocraft-psd), pressure curves
  (platform/tools), and Photoshop's erodible/bristle tip kinds (not in photocraft either).

## Document CMYK profiles

A stroke converts its colour into a CMYK target through PCFoundation's `ColorConvert`, which now
consults a task-local converter (`ColorConvert.withCMYK`, photocraft `with_cmyk_space`) before the
process-wide one; PCEngine enters the document's own CMYK profile around `paint.*` commands and live
strokes. PCPaint needed no change: it runs on the caller's task (no `DispatchQueue` fan-out that
would lose the scope). `CMYKSpaceTests.parallelStrokesUseTheirTasksConverter` strokes in four
parallel tasks with two converters.

## Foundation change requests

1. **`writeSample` traps on NaN.** For integer formats, `UInt8(Float.nan)` traps, while photocraft's
   `as` saturates (NaN → 0). Please make it saturating. PCPaint routes its writes through
   `Surface.writeRegionSafe` until then.
2. **Compile with `#pragma METAL fp contract(off)`.** Please add it to `MetalContext.library` (or
   expose the compile options), and recommend `precise::sqrt` to MSL ports. Measured: default
   contraction makes 26 % of mul-adds differ from Swift and default `sqrt` 32 %. With both changes,
   ports can be bit-exact rather than within 1/255 (PCBlend's own parity test would tighten too).
3. **raster/geom conveniences.** `Surface.rgba(x,y)`, `sampleChannel`, a resizing
   `readRegion(_:into:)` (it currently requires a pre-sized buffer), and saturating
   `PixelRect.inflate`/`translate`. PCPaint has local extensions for these.

## Credits

Ideas only, from Compositor v1.5 (MIT, © 2026 Wonder Assembly LLC):

- Stroke-local GPU tile storage with no full-canvas allocation, and a replaceable live tail kept
  apart from permanent paint.
- Aligned/non-aligned Clone Stamp behaviour, reviewed against photocraft's clone-source mapping.

No Compositor code was copied. All maths follows photocraft.
