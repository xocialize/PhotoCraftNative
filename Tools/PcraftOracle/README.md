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

## Versions (AB-D-0304)

`PCRAFT_ORACLE_DIR=DIR swift test --filter PhotocraftCarryOracle` also writes `member.pcraft` (a plain document whose
manifest carries `x-xocialize.requires`), `filter.pcraft` (a filter adjustment layer) and `zip64.pcraft` (a ZIP64
archive). `pcraft-oracle open DIR/member.pcraft DIR/filter.pcraft DIR/zip64.pcraft` prints what photocraft says to each.

2026-11-29, photocraft 610c86b96: the first and the third open (9 layers each); the second is refused with
``manifest JSON: unknown variant `Filter`, expected one of `BrightnessContrast`, …``. The ZIP64 file is a small one with
every ZIP64 field forced; a real one over 4 GiB was not tried.

## Through the editor (AB-T-0693)

PixelAgencyEditor's hosted test `PhotocraftCarryEditorOracle` does the host half with the editor's own tools: Free
Transform on each shape kind, the layer style panel's replace, the adjustment panel's set. Its test host is sandboxed, so
`upstream.pcraft` goes in as a resource (copy it into `App/PixelAgencyEditorTests/` for the run and remove it after) and
the saved file comes out as a test attachment (`xcrun xcresulttool export attachments`). Then `pcraft-oracle check` as
above.

2026-11-29: every difference was an edit the test made. One loss was found and fixed on the way: `layer.setAdjustment`
dropped a Gradient Map's `source` when only Reverse changed.
