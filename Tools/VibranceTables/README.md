# Vibrance tables

`pack.py` writes `Packages/PCRender/Sources/PCRender/Tables/vibrance.xz`: what Photoshop's Vibrance adjustment makes of a
33-level grid of colours, at 188 settings. `VibranceResponse.swift` reads it.

```
python3 Tools/VibranceTables/pack.py <measurements> <photocraft's tables> Packages/PCRender/Sources/PCRender/Tables/vibrance.xz
```

| Settings | Tables | From |
|---|---|---|
| Vibrance alone, Saturation alone | 25 each | photocraft, `crates/compose/src/adjust/vibrance_modern.bin` |
| Temperature alone, Tint alone | 20 each | photocraft, `crates/compose/src/adjust/temperature_tint.bin` |
| Vibrance with a positive Saturation | 50 | measured for the port |
| Temperature with Tint | 36 | measured for the port |
| Cooling with a magenta tint, near the line where blue falls | 12 | measured for the port |

photocraft's two files are at its revision bd86784f15 (MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors).

The pairs were measured in Photoshop 28.1 on 2026-12-31: an 8-bit sRGB document whose pixels are the grid (levels 0, 8 … 248,
255 a channel, red fastest, 216 pixels a row), one Vibrance adjustment layer with Use Legacy off, flattened and saved as TIFF.
The pictures are `<fixtures>/ps-measure/M9-vibrance/tif`, kept outside git with the script that made them. Two near the line stay out
of the tables, so that the tests have settings the tables don't know: Temperature −100 with Tint 12, and −50 with 80.
`PhotoshopVibranceTests` compares the engine with them and with pictures of other settings and colours.
