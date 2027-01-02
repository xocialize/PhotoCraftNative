# PcraftOracle

A round trip through photocraft itself: does a `.pcraft` that PhotoCraftNative opened and saved still hold everything
photocraft put in it? photocraft's format crate is the judge, so this needs a photocraft checkout and a Rust toolchain.
It is a hand-run check, not part of `swift test`.

## Setup

With photocraft checked out beside this repository (`../photocraft` from the repository root):

1. Append photocraft's `[patch.crates-io]` section (from its root `Cargo.toml`) to `Cargo.toml` here.
2. Copy photocraft's `Cargo.lock` and `rust-toolchain.toml` into this folder, so the build uses its pinned versions.
3. `cargo build`

## The round trip

`DIR` is any empty folder.

1. `PCRAFT_ORACLE_DIR=DIR swift test --filter PhotocraftCarryOracle` writes `DIR/base.pcraft`, a native document.
2. `pcraft-oracle make DIR/base.pcraft DIR/upstream.pcraft` opens it in photocraft (which is itself a check), adds the
   fields only photocraft writes, and saves `upstream.pcraft`.
3. The same `swift test` again opens `upstream.pcraft` natively and saves `resaved.pcraft` and the directory bundle
   `resaved-dir.pcraft`. `PCRAFT_ORACLE_DIR=DIR swift test --filter PhotocraftCarryHostOracle` does it through a
   session with one edit (the layer "Fill" at 50 % opacity) and saves `resaved-host.pcraft`.
4. `pcraft-oracle check DIR/upstream.pcraft DIR/resaved.pcraft` (and the other two) opens both in photocraft and prints
   every value that differs. Expected: none for the first two; for the host file, the edited opacity and nothing else.

## What it found

2026-11-29, photocraft 610c86b96: PhotoCraftNative 0.15.3 lost 23 values across 21 fields in step 4; with the change
for AB-T-0684 it loses none. When photocraft adds a field, add it to `patched` or `make` in `src/main.rs`, and the
check shows whether a native save keeps it.

2026-12-27, photocraft d91b3ffe44, with the forms it gained since (`add_newer`: seven filter layers, Light, Clarity and
Dehaze, Grain, RAW Develop, a Shape Burst stroke, a cylinder warp, a Selected Areas channel and some 40 members):
PhotoCraftNative 0.21.0 could not open the file. Now it opens, and both resaved files differ in nothing; the host file
differs in the edited opacity. Not covered: `lower_half`, a warp's `corners`, `committed_recovery`.

## Versions (AB-D-0304)

`PCRAFT_ORACLE_DIR=DIR swift test --filter PhotocraftCarryOracle` also writes `member.pcraft` (a plain document whose
manifest carries `x-xocialize.requires`), `filter.pcraft` (Grain, Add Noise, Gaussian Blur, Motion Blur and Light
layers) and `zip64.pcraft` (a ZIP64 archive). `pcraft-oracle open DIR/member.pcraft DIR/filter.pcraft DIR/zip64.pcraft`
prints what photocraft says to each.

2026-11-29, photocraft 610c86b96: the first and the third open (9 layers each); the second is refused with
``manifest JSON: unknown variant `Filter`, expected one of `BrightnessContrast`, …``. The ZIP64 file is a small one with
every ZIP64 field forced; a real one over 4 GiB was not tried.

2026-12-27, photocraft d91b3ffe44, with those layers written in photocraft's form (`PhotocraftForm`): all three open.
`pcraft-oracle resave DIR/filter.pcraft DIR/filter-photocraft.pcraft` prints the layers as photocraft holds them and saves
the file from there, without the members it skips; the same `swift test` again then compares it with the original: all
settings the same, but for Grain, which comes back as the nearest to photocraft's (Amount 40, Size 3.5 on a small canvas,
where photocraft's largest cell is 1.15 px: 39.4 and 1.15). photocraft keeps a filter's extra members, so Add Noise's
exact Amount comes back.

## The same look

`PCRAFT_ORACLE_DIR=DIR swift test --filter PhotocraftLookOracle` writes ten small documents, `DIR/look-*.pcraft`: one
picture, plain and under each layer `PhotocraftForm` writes. `pcraft-oracle render DIR/look-*.pcraft` has photocraft's
compositor and filters draw them (its engine's reading of the filter settings is copied into `main.rs`), and the same
`swift test` again draws them natively and compares.

2026-12-27, photocraft d91b3ffe44, 8-bit RGB, in levels of 255: Gaussian Blur within 3; Motion Blur 2.5 on average (an
even streak there, a Gaussian one of the same width here); Add Noise and Grain, whose patterns differ, equally strong on
mid grey within 0.5 %. This found that the same Amount of Add Noise is two (Uniform) or three (Gaussian) times as strong
in photocraft, so the form converts it. Light with Exposure, Contrast, Whites and Blacks set is within 7 levels on this
picture, and each alone within 9; photocraft measures the whole image for it, so another picture may differ more. Its
Highlights and Shadows are kept but not drawn here. Past the canvas, photocraft repeats the edge for a blur, and here it
is clear, so the comparison leaves the edges out. Only RGB was compared: 8-bit, and one blur at 16-bit with a mask and
opacity.

2027-01-01, photocraft e54de8c508, with Unsharp Mask, High Pass and Surface Blur layers (AB-T-0848), 8-bit RGB: Unsharp
Mask at 120 % and 1.2 px within 3 levels (0.06 on average; the two model small radii differently), High Pass at 2 px
within 1, and Unsharp Mask at 12 px, High Pass at 80 px and Surface Blur the same but for single levels. The others as before.

2027-01-02, the same with the small radii refitted to Photoshop 28.1.0 (AB-R-1473), which blurs a little wider from 1.5 px on
than the Photoshop photocraft was measured in: High Pass at 2 px is now within 6 (0.6 on average), on purpose, and at
80 px within 1, as its grey in 8 bits is level 128 and not half a level less. Unsharp Mask as before.

## Through the editor (AB-T-0693)

PixelAgencyEditor's hosted test `PhotocraftCarryEditorOracle` does the host half with the editor's own tools: Free
Transform on each shape kind, the layer style panel's replace, the adjustment panel's set. Its test host is sandboxed, so
`upstream.pcraft` goes in as a resource (copy it into `App/PixelAgencyEditorTests/` for the run and remove it after) and
the saved file comes out as a test attachment (`xcrun xcresulttool export attachments`). Then `pcraft-oracle check` as
above.

2026-11-29: every difference was an edit the test made. One loss was found and fixed on the way: `layer.setAdjustment`
dropped a Gradient Map's `source` when only Reverse changed.

## The save lock (AB-T-0694)

A directory save holds an OS lock on the bundle's `save.lock`, photocraft's and the port's alike. From photocraft's side:
`pcraft-oracle hold DIR/lock-bundle 25000` takes it as a photocraft save does and keeps it 25 s;
`pcraft-oracle savedir DIR/upstream.pcraft DIR/lock-bundle 300` is photocraft's own directory save, waiting 300 ms. From
the port's side, `PCRAFT_ORACLE_DIR=DIR PCRAFT_ORACLE_LOCK=save swift test --filter PhotocraftCarryOracle/lock` saves
once (outcome in `native-lock.txt`), and `PCRAFT_ORACLE_LOCK=hold` holds the lock for 8 s (`native-holding` appears when
it is held).

2026-11-29, photocraft 610c86b96, all four as expected: the native save is refused while photocraft holds the lock and
goes through once it is free; photocraft's save is refused while the port holds it, and with a longer wait goes through
when the port lets go.
