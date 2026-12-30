// Port of photocraft-compose (crates/compose/src/effects.rs `composite_with_effects`) and photocraft-gpu (compose.wgsl `fs_fxinit`, `fs_fxpaint`, `fs_fxstroke`, `fs_fxstrokeend`, `fs_fxmerge`), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// Compositing a layer with its effects on accumulator textures. Textures: 0 the buffer being
// painted (exterior W or layer L), 1 content / accumulated stroke colour, 2 the effect shape
// (r32Float, chunk space), 3 the vector stroke / the layer L, 4–5 masks, 6 an effect map (region
// space: `op.mapOrigin` / `op.mapSize`), 8 a pattern; out 7.

constant uint PCR_FX_SHAPELESS = 1u << 17; // Transparency Shapes Layer off
constant uint PCR_FX_OUTLINE = 1u << 18;   // filled-shape outline joins the shape
constant uint PCR_FX_VSTROKE = 1u << 19;   // a vector stroke is bound (3)
constant uint PCR_FX_RELATIVE = 1u << 20;  // layer alpha relative to the shape
constant uint PCR_FX_REPLACE = 1u << 21;   // a stroke without Overprint: blended with the backdrop 1, in the layer's place
constant uint PCR_FX_VECTOR = 1u << 23;    // shape layer: outside strokes never inside

constant float PCR_INSIDE_EPS = 0.5f / 255.0f;

inline float pcr_map(constant PCROp& op, texture2d<float, access::read> map, int2 d, float outside) {
    int2 q = d - op.mapOrigin;
    return pcr_inside(q, op.mapSize) ? map.read(uint2(q)).r : outside;
}

/// `GradientMath.shapeBurstT`.
inline float pcr_burst_t(float e, float width, bool center) {
    return clamp((e + 0.5f) / (width + (center ? 2.0f : 1.0f)), 0.0f, 1.0f);
}

/// The effect paint colour at document pixel `d`: aux.y = 0 colour, 1 gradient, 2 pattern, 4 a Shape Burst stroke `e` px
/// from its outer border (p6.z its width, p6.w 1 for a Center stroke).
inline float4 pcr_fx_color(constant PCROp& op, device const float4* stops, texture2d<float, access::read> pat, int2 d, float e) {
    int kind = op.aux.y;
    float px = float(d.x) + 0.5f, py = float(d.y) + 0.5f;
    if (kind == 1) return pcr_effect_ramp(stops, int(op.p[6].x), int(op.p[6].y), pcr_gradient_t(op.p[0], op.p[1], op.p[2].xy, px, py));
    if (kind == 2) return pcr_pattern(pat, op.p[4], op.p[5], px, py);
    if (kind == 4) {
        float t = pcr_burst_t(e, op.p[6].z, op.p[6].w > 0.0f);
        return pcr_effect_ramp(stops, int(op.p[6].x), int(op.p[6].y), op.p[0].z > 0.0f ? 1.0f - t : t);
    }
    return op.color;
}

/// The effect shape: the content's alpha (joined with the vector stroke and its mask), the outline
/// map, or (Transparency Shapes Layer off) the map alone.
kernel void pcr_fx_shape(constant PCROp& op [[buffer(0)]], uint2 gid [[thread_position_in_grid]], texture2d<float, access::read> content [[texture(1)]],
                         texture2d<float, access::read> vs [[texture(3)]], texture2d<float, access::read> mtex [[texture(4)]],
                         texture2d<float, access::read> vtex [[texture(5)]], texture2d<float, access::read> map [[texture(6)]],
                         texture2d<float, access::write> out [[texture(7)]]) {
    uint2 t; int2 d;
    if (!pcr_coords(op, gid, t, d)) return;
    float ca = content.read(t).a;
    float u = ca;
    if ((op.flags & PCR_FX_VSTROKE) != 0u) {
        float km = pcr_mask(op, mtex, vtex, d);
        u = km * (ca + vs.read(t).a * (1.0f - ca));
    }
    float v;
    if ((op.flags & PCR_FX_SHAPELESS) != 0u) v = pcr_map(op, map, d, 0.0f);
    else if ((op.flags & PCR_FX_OUTLINE) != 0u) v = max(pcr_map(op, map, d, 0.0f), u);
    else v = u;
    out.write(float4(v, 0.0f, 0.0f, 1.0f), t);
}

/// The layer before its interior effects: its colour, alpha 1 inside the shape (its own relative to
/// the shape within an outline / with a vector stroke).
kernel void pcr_fx_lay(constant PCROp& op [[buffer(0)]], uint2 gid [[thread_position_in_grid]], texture2d<float, access::read> content [[texture(1)]],
                       texture2d<float, access::read> shape [[texture(2)]], texture2d<float, access::read> mtex [[texture(4)]],
                       texture2d<float, access::read> vtex [[texture(5)]], texture2d<float, access::write> out [[texture(7)]]) {
    uint2 t; int2 d;
    if (!pcr_coords(op, gid, t, d)) return;
    float4 p = content.read(t);
    float a = shape.read(t).r;
    float alpha = 0.0f;
    if (a > PCR_INSIDE_EPS) {
        if ((op.flags & PCR_FX_RELATIVE) != 0u) {
            float km = (op.flags & PCR_FX_VSTROKE) != 0u ? pcr_mask(op, mtex, vtex, d) : 1.0f;
            alpha = min(km * p.a / a, 1.0f);
        } else {
            alpha = 1.0f;
        }
    }
    out.write(float4(p.rgb, alpha), t);
}

/// One effect paint into the buffer 0: coverage (aux.x: 0 map, 1 inside the shape, 2 map relative
/// to the shape, 3 inside-stroke band of width p3.y), then colour / gradient / pattern
/// (aux.y 0–2) or a glow's gradient (aux.y 3, gain p3.x) composited at coverage × opacity.
kernel void pcr_fx_paint(constant PCROp& op [[buffer(0)]], device const float4* stops [[buffer(1)]], uint2 gid [[thread_position_in_grid]],
                         texture2d<float, access::read> target [[texture(0)]], texture2d<float, access::read> beneath [[texture(1)]],
                         texture2d<float, access::read> shape [[texture(2)]],
                         texture2d<float, access::read> map [[texture(6)]], texture2d<float, access::read> pat [[texture(8)]],
                         texture2d<float, access::write> out [[texture(7)]]) {
    uint2 t; int2 d;
    if (!pcr_coords(op, gid, t, d)) return;
    float4 dst = target.read(t);
    float a = shape.read(t).r;
    bool inside = a > PCR_INSIDE_EPS;
    float m, e = 0.0f;
    switch (op.aux.x) {
        case 1: m = inside ? 1.0f : 0.0f; break;
        case 2: { float mm = pcr_map(op, map, d, op.p[3].w); m = inside ? min(mm / a, 1.0f) : 0.0f; break; }
        case 3: { float dv = pcr_map(op, map, d, 0.0f); m = inside ? clamp(op.p[3].y + 0.5f - dv, 0.0f, 1.0f) : 0.0f;
                  e = op.p[6].z - op.p[3].y + dv; break; }
        default: m = pcr_map(op, map, d, op.p[3].w); break;
    }
    bool lab = (op.flags & PCR_F_LAB) != 0u; uint hdr = pcr_sp(op);
    if (op.aux.y == 3) {
        float k = min(m * op.p[3].x, 1.0f) * op.opacity;
        if (k <= 0.0f) { out.write(dst, t); return; }
        float4 c = pcr_effect_ramp(stops, int(op.p[6].x), int(op.p[6].y), 1.0f - clamp(m, 0.0f, 1.0f));
        out.write(pcr_composite(op.mode, dst, float4(c.rgb, c.a * k), 1.0f, lab, hdr), t);
        return;
    }
    float k = m * op.opacity;
    if ((op.flags & PCR_FX_REPLACE) != 0u) {
        if (m <= 0.0f) { out.write(dst, t); return; }
        float4 c = pcr_fx_color(op, stops, pat, d, e);
        float4 over = pcr_composite(op.mode, beneath.read(t), float4(c.rgb, c.a * op.opacity), 1.0f, lab, hdr);
        out.write(pcr_mix_premul(dst, over, m), t);
        return;
    }
    if (k <= 0.0f) { out.write(dst, t); return; }
    float4 c = pcr_fx_color(op, stops, pat, d, e);
    out.write(pcr_composite(op.mode, dst, float4(c.rgb, c.a * k), 1.0f, lab, hdr), t);
}

/// Grouped interior effects drawn atop a layer without Transparency Shapes Layer: its content's own transparency within the shape.
kernel void pcr_fx_clip_interior(constant PCROp& op [[buffer(0)]], uint2 gid [[thread_position_in_grid]], texture2d<float, access::read> target [[texture(0)]],
                                 texture2d<float, access::read> content [[texture(1)]], texture2d<float, access::read> shape [[texture(2)]],
                                 texture2d<float, access::write> out [[texture(7)]]) {
    uint2 t; int2 d;
    if (!pcr_coords(op, gid, t, d)) return;
    float4 p = target.read(t);
    float a = shape.read(t).r;
    p.a *= a > PCR_INSIDE_EPS ? min(content.read(t).a / a, 1.0f) : 1.0f;
    out.write(p, t);
}

/// The layer 3 blended with the backdrop 0 in its mode at its Fill, before the effects painted over it.
/// Fill is `op.fill` where it joins the blend (then, with PCR_FX_SHAPELESS, so does the layer's own transparency), else `op.opacity`.
kernel void pcr_fx_premerge(constant PCROp& op [[buffer(0)]], uint2 gid [[thread_position_in_grid]], texture2d<float, access::read> beneath [[texture(0)]],
                            texture2d<float, access::read> shape [[texture(2)]], texture2d<float, access::read> lay [[texture(3)]],
                            texture2d<float, access::write> out [[texture(7)]]) {
    uint2 t; int2 d;
    if (!pcr_coords(op, gid, t, d)) return;
    float4 l = lay.read(t);
    if (shape.read(t).r > PCR_INSIDE_EPS) {
        float f = op.fill;
        if ((op.flags & PCR_FX_SHAPELESS) != 0u && l.a > 0.0f) { f *= l.a; l.a = 1.0f; }
        l = pcr_composite_fill(op.mode, beneath.read(t), l, op.opacity, f, op.gamma, (op.flags & PCR_F_LAB) != 0u, pcr_sp(op));
    }
    out.write(l, t);
}

/// A stroked shape's vector stroke over the layer, relative to the shape and outside its Fill, blended with the backdrop 1 in the
/// layer's mode.
kernel void pcr_fx_vstroke(constant PCROp& op [[buffer(0)]], uint2 gid [[thread_position_in_grid]], texture2d<float, access::read> target [[texture(0)]],
                           texture2d<float, access::read> beneath [[texture(1)]], texture2d<float, access::read> shape [[texture(2)]], texture2d<float, access::read> vs [[texture(3)]],
                           texture2d<float, access::read> mtex [[texture(4)]], texture2d<float, access::read> vtex [[texture(5)]],
                           texture2d<float, access::write> out [[texture(7)]]) {
    uint2 t; int2 d;
    if (!pcr_coords(op, gid, t, d)) return;
    float4 p = target.read(t);
    float4 s = vs.read(t);
    float a = shape.read(t).r;
    if (s.a > 0.0f && a > PCR_INSIDE_EPS) {
        float km = pcr_mask(op, mtex, vtex, d);
        float4 b = pcr_composite(op.mode, beneath.read(t), float4(s.rgb, 1.0f), 1.0f, (op.flags & PCR_F_LAB) != 0u, pcr_sp(op));
        p = pcr_mix_premul(p, b, min(km * s.a / a, 1.0f));
    }
    out.write(p, t);
}

/// One outside stroke (band of width p3.y; 6 = the outside distance field), blended with 1 and mixed over the exterior result 0. Under the
/// shape it covers the pixel whole, but for a shape layer's. 1 is the backdrop, or 0 itself with Overprint.
kernel void pcr_fx_outside_stroke(constant PCROp& op [[buffer(0)]], device const float4* stops [[buffer(1)]], uint2 gid [[thread_position_in_grid]],
                                  texture2d<float, access::read> w0 [[texture(0)]], texture2d<float, access::read> under [[texture(1)]],
                                  texture2d<float, access::read> shape [[texture(2)]], texture2d<float, access::read> map [[texture(6)]],
                                  texture2d<float, access::read> pat [[texture(8)]], texture2d<float, access::write> out [[texture(7)]]) {
    uint2 t; int2 d;
    if (!pcr_coords(op, gid, t, d)) return;
    float4 w = w0.read(t);
    float dv = pcr_map(op, map, d, 1.0e9f);
    float m = (op.flags & PCR_FX_OUTLINE) != 0u || shape.read(t).r <= PCR_INSIDE_EPS ? clamp(op.p[3].y + 0.5f - dv, 0.0f, 1.0f)
        : (op.flags & PCR_FX_VECTOR) != 0u ? 0.0f : 1.0f;
    if (m > 0.0f) {
        float4 c = pcr_fx_color(op, stops, pat, d, op.p[3].y - dv);
        float4 over = pcr_composite(op.mode, under.read(t), float4(c.rgb, c.a * op.opacity), 1.0f, (op.flags & PCR_F_LAB) != 0u, pcr_sp(op));
        w = pcr_mix_premul(w, over, m);
    }
    out.write(w, t);
}

/// The layer 3 with its interior effects, holding the backdrop already, mixed into the exterior result 0 by the
/// shape's coverage 2.
kernel void pcr_fx_mix(constant PCROp& op [[buffer(0)]], uint2 gid [[thread_position_in_grid]], texture2d<float, access::read> w0 [[texture(0)]],
                       texture2d<float, access::read> shape [[texture(2)]], texture2d<float, access::read> lay [[texture(3)]],
                       texture2d<float, access::write> out [[texture(7)]]) {
    uint2 t; int2 d;
    if (!pcr_coords(op, gid, t, d)) return;
    float4 w = w0.read(t);
    float a = shape.read(t).r;
    if (a > PCR_INSIDE_EPS) w = pcr_mix_premul_gamma(w, lay.read(t), min(a, 1.0f), op.gamma);
    out.write(w, t);
}

/// Layer opacity against the backdrop 1: mix_premul(backdrop, W 0, opacity); atop (clipped layer):
/// against the opaque base, keeping its alpha.
kernel void pcr_fx_final(constant PCROp& op [[buffer(0)]], uint2 gid [[thread_position_in_grid]], texture2d<float, access::read> w0 [[texture(0)]],
                         texture2d<float, access::read> backdrop [[texture(1)]], texture2d<float, access::write> out [[texture(7)]]) {
    uint2 t; int2 d;
    if (!pcr_coords(op, gid, t, d)) return;
    float4 w = w0.read(t), b = backdrop.read(t);
    if ((op.flags & PCR_F_ATOP) != 0u) {
        float4 o = pcr_mix_premul(float4(b.rgb, 1.0f), w, op.opacity);
        out.write(b.a > 0.0f ? float4(o.rgb, b.a) : b, t);
    } else {
        out.write(pcr_mix_premul(b, w, op.opacity), t);
    }
}

/// An opaque copy of the base 1 (effects of a clipped layer paint over it).
kernel void pcr_fx_opaque(constant PCROp& op [[buffer(0)]], uint2 gid [[thread_position_in_grid]], texture2d<float, access::read> base [[texture(1)]],
                          texture2d<float, access::write> out [[texture(7)]]) {
    uint2 t; int2 d;
    if (!pcr_coords(op, gid, t, d)) return;
    out.write(float4(base.read(t).rgb, 1.0f), t);
}
