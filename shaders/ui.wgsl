struct Uniforms {
    vp: vec2<f32>,
    glyph: vec2<f32>,
    icon: vec2<f32>,
    flags: vec2<f32>,
}

struct Inst {
    a: vec4<f32>,
    b: vec4<f32>,
    c: vec4<f32>,
    d: vec4<f32>,
    e: vec4<f32>,
    f: vec4<f32>,
    g: vec4<f32>,
    h: vec4<f32>,
}

@group(0) @binding(0) var<storage, read> insts: array<Inst>;
@group(0) @binding(1) var glyph_atlas: texture_2d<f32>;
@group(0) @binding(2) var icon_atlas: texture_2d<f32>;
@group(0) @binding(3) var<uniform> u: Uniforms;

struct VOut {
    @builtin(position) position: vec4<f32>,
    @location(0) @interpolate(flat) index: u32,
}

fn to_lin(c: vec3<f32>) -> vec3<f32> {
    if (u.flags.x < 0.5) {
        return c;
    }
    let lo = c / vec3<f32>(12.92);
    let hi = pow((c + vec3<f32>(0.055)) / vec3<f32>(1.055), vec3<f32>(2.4));
    return select(hi, lo, c <= vec3<f32>(0.04045));
}

fn sdf_rrect(p: vec2<f32>, rect: vec4<f32>, radii: vec4<f32>) -> f32 {
    let half = rect.zw * 0.5;
    let q = p - (rect.xy + half);
    let left = q.x < 0.0;
    let top = q.y < 0.0;
    var r = radii.z;
    if (left && top) {
        r = radii.x;
    } else if (!left && top) {
        r = radii.y;
    } else if (left && !top) {
        r = radii.w;
    }
    let rr = min(r, min(half.x, half.y));
    let d = abs(q) - half + vec2<f32>(rr);
    return length(max(d, vec2<f32>(0.0))) + min(max(d.x, d.y), 0.0) - rr;
}

@vertex
fn vs(@builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> VOut {
    let inst = insts[ii];
    var corner = vec2<f32>(0.0, 0.0);
    if (vi == 1u || vi == 2u || vi == 4u) {
        corner.x = 1.0;
    }
    if (vi == 2u || vi == 4u || vi == 5u) {
        corner.y = 1.0;
    }
    let kind = i32(inst.e.y);
    var pad = 1.0;
    if (kind == 1) {
        pad = 0.0;
    } else if (kind == 3) {
        pad = max(inst.h.x, 0.0) + 2.0;
    }
    let pos = inst.a.xy - vec2<f32>(pad) + corner * (inst.a.zw + vec2<f32>(pad * 2.0));
    let ndc = vec2<f32>(pos.x / max(u.vp.x, 1.0) * 2.0 - 1.0, 1.0 - pos.y / max(u.vp.y, 1.0) * 2.0);
    var out: VOut;
    out.position = vec4<f32>(ndc, 0.0, 1.0);
    out.index = ii;
    return out;
}

@fragment
fn fs(vary: VOut) -> @location(0) vec4<f32> {
    let inst = insts[vary.index];
    let p = vary.position.xy;
    let clip = inst.f;
    if (p.x < clip.x || p.y < clip.y || p.x > clip.z || p.y > clip.w) {
        discard;
    }
    let clip_r = inst.e.w;
    if (clip_r > 0.0) {
        let cd = sdf_rrect(p, clip, vec4<f32>(clip_r));
        if (cd > 0.5) {
            discard;
        }
    }
    let kind = i32(inst.e.y);
    let rect = inst.a;
    if (kind == 1) {
        if (p.x < rect.x || p.y < rect.y || p.x >= rect.x + rect.z || p.y >= rect.y + rect.w) {
            discard;
        }
        let local = vec2<i32>(floor(p - rect.xy));
        let texel = vec2<i32>(inst.g.xy) + local;
        let a = textureLoad(glyph_atlas, texel, 0).r;
        let c = inst.c;
        let aa = c.a * a;
        return vec4<f32>(to_lin(c.rgb) * aa, aa);
    }
    if (kind == 2) {
        let local = (p - rect.xy) / max(rect.zw, vec2<f32>(1.0));
        let uv = inst.g.xy + local * inst.g.zw - vec2<f32>(0.5);
        let base = floor(uv);
        let fr = uv - base;
        let hi = inst.g.xy + inst.g.zw - vec2<f32>(1.0);
        let lo = inst.g.xy;
        let x0 = i32(clamp(base.x, lo.x, hi.x));
        let y0 = i32(clamp(base.y, lo.y, hi.y));
        let x1 = i32(clamp(base.x + 1.0, lo.x, hi.x));
        let y1 = i32(clamp(base.y + 1.0, lo.y, hi.y));
        let c00 = textureLoad(icon_atlas, vec2<i32>(x0, y0), 0);
        let c10 = textureLoad(icon_atlas, vec2<i32>(x1, y0), 0);
        let c01 = textureLoad(icon_atlas, vec2<i32>(x0, y1), 0);
        let c11 = textureLoad(icon_atlas, vec2<i32>(x1, y1), 0);
        let c0 = mix(c00, c10, fr.x);
        let c1 = mix(c01, c11, fr.x);
        let col = mix(c0, c1, fr.y);
        let tint = inst.c;
        let a = col.a * tint.a;
        return vec4<f32>(to_lin(col.rgb) * tint.rgb * a, a);
    }
    let d = sdf_rrect(p, rect, inst.b);
    if (kind == 3) {
        let blur = max(inst.h.x, 0.01);
        let t = clamp((d + blur * 0.25) / (blur * 1.25), 0.0, 1.0);
        let cov = 1.0 - (t * t * (3.0 - 2.0 * t));
        let c = inst.c;
        let a = c.a * cov;
        return vec4<f32>(to_lin(c.rgb) * a, a);
    }
    let outer = clamp(0.5 - d, 0.0, 1.0);
    if (outer <= 0.0) {
        discard;
    }
    let bw = max(inst.e.x, 0.0);
    let inner = clamp(0.5 - (d + bw), 0.0, 1.0);
    let flags = u32(inst.e.z);
    var g = 0.0;
    if ((flags & 1u) != 0u) {
        g = clamp((p.x - rect.x) / max(rect.z, 1.0), 0.0, 1.0);
    } else if ((flags & 2u) != 0u) {
        g = clamp((p.y - rect.y) / max(rect.w, 1.0), 0.0, 1.0);
    }
    let fill = mix(inst.c, inst.d, g);
    let fa = fill.a * inner;
    let ring = max(outer - inner, 0.0);
    let ba = inst.h.a * ring;
    let rgb = to_lin(fill.rgb) * fa + to_lin(inst.h.rgb) * ba;
    let alpha = fa + ba;
    return vec4<f32>(rgb, alpha);
}
