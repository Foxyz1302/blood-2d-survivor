// composite.wgsl -- fullscreen composite (vertex + fragment).
// Layout: t0 = albedo/scene (RGBA8), t1 = world display radiance
// (RGBA16F, world-anchored, alpha = 1), t2 = occ/emissive (RGBA8),
// u = 256-byte Params, binding 5 = blurred visibility mask (slot 7),
// binding 6 = world normal map (slot 9, RG = normal xy, A = spec mask),
// binding 7 = light direction field (slot 10, RG = dominant light dir xy,
// |v| = directional confidence), binding 9 = CPU-rasterized debug UI overlay
// (slot 11, premultiplied RGBA at native output resolution, nearest 1:1; frame bit 31 enables).
// Composite = warm ambient + bilinear swept radiance (normal-mapped diffuse +
// Blinn-Phong specular) with mask visibility base + inline smooth emission
// bloom + direct emissive discs gated by visibility + analytic direct
// flashlight (mask B channel, one bounded scalar, normal-mapped diffuse +
// specular).

struct Params {
  scene_w: u32,
  scene_h: u32,
  light_w: u32,
  light_h: u32,
  bins: u32,
  dirs_per_bin: u32,
  filter_strength: f32,
  emission_scale: f32,
  time: f32,
  flash_mode: u32,
  player_x: f32,
  player_y: f32,
  facing_x: f32,
  facing_y: f32,
  flash_offset: f32,
  flash_radius: f32,
  player_gain: f32,
  cell_x0: u32,
  cell_y0: u32,
  bin_set: u32,
  beam_range: f32,
  beam_fade: f32,
  cone_inner: f32,
  cone_outer: f32,
  ambient_r: f32,
  ambient_g: f32,
  ambient_b: f32,
  radiance_gain: f32,
  emit_near_gain: f32,
  beam_gain: f32,
  beam_r: f32,
  beam_g: f32,
  beam_b: f32,
  bloom_radius: f32,
  bloom_sigma: f32,
  beam_atten: f32,
  light_atten: f32,
  vision_radius: f32,
  vision_soft: f32,
  personal_gain: f32,
  personal_radius: f32,
  reserved0: f32,
  reserved1: f32,
  bounce_gain: f32,
  beam_penumbra: f32,
  direct_beam_gain: f32,
  mask_aa_strength: f32,
  flash_bounce_gain: f32,
  player_cos: f32,
  player_sin: f32,
  prop_vision_mode: f32,
  normal_strength: f32,
  step: u32,
  frame: u32,
  view_x: f32,
  view_y: f32,
  view_w: f32,
  view_h: f32,
  out_w: u32,
  out_h: u32,
  spec_gain: f32,
  core_gain: f32,
  wall_depth: f32,
  wall_fade: f32,

};

@group(0) @binding(0) var t0: texture_2d<f32>;
@group(0) @binding(1) var t1: texture_2d<f32>;
@group(0) @binding(2) var t2: texture_2d<f32>;
@group(0) @binding(3) var<uniform> u: Params;
@group(0) @binding(5) var t3: texture_2d<f32>;
@group(0) @binding(6) var t4: texture_2d<f32>;
@group(0) @binding(7) var t5: texture_2d<f32>;
@group(0) @binding(9) var t6: texture_2d<f32>;

@vertex fn vs(@builtin(vertex_index) vi: u32) -> @builtin(position) vec4f {
  var p = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
  return vec4f(p[vi], 0.0, 1.0);
}

fn flash_scale(mode: u32, time: f32) -> f32 {
  if (mode == 0u) { return 0.0; }
  if (mode == 2u) { return 0.5; }
  if (mode == 3u) { return select(0.12, 1.0, fract(time * 9.0) < 0.5); }
  return 1.0;
}

fn smooth01(t: f32) -> f32 {
  let x = clamp(t, 0.0, 1.0);
  return x * x * (3.0 - 2.0 * x);
}

struct CapHit {
  inside: bool,
  edge: bool
}

fn capsule_at(sp: vec2f, pp: vec2f, pc: f32, ps: f32) -> CapHit {
  let d = sp - pp;
  let lx = d.x * pc - d.y * ps;
  let ly = -d.x * ps - d.y * pc;
  let qy = max(abs(ly) - 5.0, 0.0);
  let sdf = length(vec2f(lx, qy)) - 12.0;
  return CapHit(sdf <= 0.0, sdf > -2.5);
}

fn occ_at(p: vec2f) -> vec4f {
  let maxc = vec2i(i32(u.scene_w) - 1, i32(u.scene_h) - 1);
  let c = clamp(vec2i(i32(floor(p.x)), i32(floor(p.y))), vec2i(0, 0), maxc);
  return textureLoad(t2, c, 0);
}

const MASK_MAX: f32 = 1280.0;

fn mask_dims() -> vec2i {
  let od = vec2f(f32(max(u.out_w, 1u)), f32(max(u.out_h, 1u)));
  let sc = min(1.0, MASK_MAX / max(od.x, od.y));
  return vec2i(max(i32(round(od.x * sc)), 1), max(i32(round(od.y * sc)), 1));
}

fn bspline_w(t: f32) -> vec4f {
  let t2 = t * t;
  let t3 = t2 * t;
  return vec4f(
    (1.0 - 3.0 * t + 3.0 * t2 - t3) / 6.0,
    (4.0 - 6.0 * t2 + 3.0 * t3) / 6.0,
    (1.0 + 3.0 * t + 3.0 * t2 - 3.0 * t3) / 6.0,
    t3 / 6.0
  );
}

fn mask_sample(uv: vec2f) -> vec3f {
  let md = mask_dims();
  let mdf = vec2f(f32(md.x), f32(md.y));
  let f = clamp(uv, vec2f(0.0), vec2f(1.0)) * mdf - vec2f(0.5);
  let fl = floor(f);
  let lo = vec2i(i32(fl.x), i32(fl.y));
  let fr = f - fl;
  let mx = md - vec2i(1, 1);
  let c00 = clamp(lo, vec2i(0, 0), mx);
  let c10 = clamp(lo + vec2i(1, 0), vec2i(0, 0), mx);
  let c01 = clamp(lo + vec2i(0, 1), vec2i(0, 0), mx);
  let c11 = clamp(lo + vec2i(1, 1), vec2i(0, 0), mx);
  let v00 = textureLoad(t3, c00, 0);
  let v10 = textureLoad(t3, c10, 0);
  let v01 = textureLoad(t3, c01, 0);
  let v11 = textureLoad(t3, c11, 0);
  let a = mix(v00, v10, fr.x);
  let b = mix(v01, v11, fr.x);
  let bl_r = clamp(mix(a.r, b.r, fr.y), 0.0, 1.0);
  let bl = max(mix(a.b, b.b, fr.y), 0.0);
  let strength = clamp(u.mask_aa_strength, 0.0, 1.0);
  let grad = max(abs(v00.r - v10.r), abs(v01.r - v11.r))
           + max(abs(v00.r - v01.r), abs(v10.r - v11.r))
           + max(abs(v00.b - v10.b), abs(v01.b - v11.b));
  if (strength <= 0.001 || grad < 0.002) {
    return vec3f(bl_r, 0.0, bl);
  }
  let wx = bspline_w(fr.x);
  let wy = bspline_w(fr.y);
  var rows: array<vec4f, 4>;
  for (var j = -1; j <= 2; j++) {
    var row = vec4f(0.0);
    for (var i = -1; i <= 2; i++) {
      let q = clamp(lo + vec2i(i, j), vec2i(0, 0), mx);
      row += textureLoad(t3, q, 0) * wx[i + 1];
    }
    rows[j + 1] = row;
  }
  let sm = rows[0] * wy.x + rows[1] * wy.y + rows[2] * wy.z + rows[3] * wy.w;
  let r = mix(bl_r, clamp(sm.r, 0.0, 1.0), strength);
  let bl_out = mix(bl, max(sm.b, 0.0), strength);
  return vec3f(r, 0.0, bl_out);
}

fn sample_radiance(uv: vec2f) -> vec4f {
  let dims = vec2f(f32(u.light_w), f32(u.light_h));
  let f = clamp(uv, vec2f(0.0), vec2f(1.0)) * dims - vec2f(0.5);
  let fl = floor(f);
  let lo = vec2i(i32(fl.x), i32(fl.y));
  let fr = f - fl;
  let mx = vec2i(i32(u.light_w) - 1, i32(u.light_h) - 1);
  let c00 = clamp(lo, vec2i(0, 0), mx);
  let c10 = clamp(lo + vec2i(1, 0), vec2i(0, 0), mx);
  let c01 = clamp(lo + vec2i(0, 1), vec2i(0, 0), mx);
  let c11 = clamp(lo + vec2i(1, 1), vec2i(0, 0), mx);
  let v00 = textureLoad(t1, c00, 0);
  let v10 = textureLoad(t1, c10, 0);
  let v01 = textureLoad(t1, c01, 0);
  let v11 = textureLoad(t1, c11, 0);
  let a = mix(v00, v10, fr.x);
  let b = mix(v01, v11, fr.x);
  return mix(a, b, fr.y);
}

fn sample_light(uv: vec2f) -> vec2f {
  let dims = vec2f(f32(u.light_w), f32(u.light_h));
  let f = clamp(uv, vec2f(0.0), vec2f(1.0)) * dims - vec2f(0.5);
  let fl = floor(f);
  let lo = vec2i(i32(fl.x), i32(fl.y));
  let fr = f - fl;
  let mx = vec2i(i32(u.light_w) - 1, i32(u.light_h) - 1);
  let c00 = clamp(lo, vec2i(0, 0), mx);
  let c10 = clamp(lo + vec2i(1, 0), vec2i(0, 0), mx);
  let c01 = clamp(lo + vec2i(0, 1), vec2i(0, 0), mx);
  let c11 = clamp(lo + vec2i(1, 1), vec2i(0, 0), mx);
  let v00 = textureLoad(t5, c00, 0).xy;
  let v10 = textureLoad(t5, c10, 0).xy;
  let v01 = textureLoad(t5, c01, 0).xy;
  let v11 = textureLoad(t5, c11, 0).xy;
  let a = mix(v00, v10, fr.x);
  let b = mix(v01, v11, fr.x);
  return mix(a, b, fr.y);
}

fn spec_term(ns: vec3f, dir: vec2f, spec_mask: f32) -> f32 {
  let l3 = normalize(vec3f(dir * 0.78, 1.0));
  let h3 = normalize(l3 + vec3f(0.0, 0.0, 1.0));
  let ndh = clamp(dot(ns, h3), 0.0, 1.0);
  let gloss = mix(10.0, 52.0, spec_mask);
  return pow(ndh, gloss) * spec_mask;
}

fn sample_indirect(uv: vec2f) -> vec3f {
  let dims = vec2i(max(i32(u.light_w), 1), max(i32(u.light_h), 1));
  let fu = clamp(uv, vec2f(0.0), vec2f(1.0)) * vec2f(dims);
  let c = clamp(vec2i(i32(floor(fu.x)), i32(floor(fu.y))), vec2i(0), dims - vec2i(1));
  let cw = f32(u.scene_w) / f32(dims.x);
  let ch = f32(u.scene_h) / f32(dims.y);
  let maxc = vec2i(i32(u.scene_w) - 1, i32(u.scene_h) - 1);
  var sum = vec3f(0.0);
  var wsum = 0.0;
  var dirs = array<vec2i, 4>(vec2i(-1, 0), vec2i(1, 0), vec2i(0, -1), vec2i(0, 1));
  for (var k = 0; k < 4; k++) {
    let np = clamp(c + dirs[k], vec2i(0), dims - vec2i(1));
    let nc = clamp(vec2i(i32(floor((f32(np.x) + 0.5) * cw)), i32(floor((f32(np.y) + 0.5) * ch))), vec2i(0), maxc);
    let open = select(0.0, 1.0, textureLoad(t2, nc, 0).r < 0.5);
    sum += textureLoad(t1, np, 0).rgb * open;
    wsum += open;
  }
  return sum / max(wsum, 1.0);
}

fn bloom_emission(p: vec2f) -> vec3f {
  let sigma = max(u.bloom_sigma, 1.0);
  let spacing = max(u.bloom_radius, 1.0);
  let offw = exp(-(spacing * spacing) / (2.0 * sigma * sigma));
  let maxc = vec2i(i32(u.scene_w) - 1, i32(u.scene_h) - 1);
  var sum = vec3f(0.0);
  var wsum: f32 = 0.0;
  for (var j = -1; j <= 1; j++) {
    for (var i = -1; i <= 1; i++) {
      let wgt = select(offw, 1.0, i == 0 && j == 0)
              * select(offw, 1.0, i == 0) * select(offw, 1.0, j == 0);
      let q = p + vec2f(f32(i), f32(j)) * spacing;
      let c = clamp(vec2i(i32(floor(q.x)), i32(floor(q.y))), vec2i(0, 0), maxc);
      let o = textureLoad(t2, c, 0);
      let em = select(vec3f(0.0), o.gba, o.r < 0.5);
      sum += em * wgt;
      wsum += wgt;
    }
  }
  return (sum / max(wsum, 0.000001)) * u.emission_scale;
}

fn overlay_sample(pos: vec2f) -> vec4f {
  let dims = vec2u(textureDimensions(t6));
  let outdims = vec2f(f32(max(u.out_w, 1u)), f32(max(u.out_h, 1u)));
  let f = (pos / outdims) * vec2f(f32(dims.x), f32(dims.y));
  let mx = vec2i(max(i32(dims.x) - 1, 0), max(i32(dims.y) - 1, 0));
  let c = clamp(vec2i(i32(floor(f.x)), i32(floor(f.y))), vec2i(0, 0), mx);
  return textureLoad(t6, c, 0);
}

fn apply_overlay(col: vec3f, pos: vec2f) -> vec3f {
  if ((u.frame & 0x80000000u) == 0u) { return col; }
  let ov = overlay_sample(pos);
  let a = clamp(ov.a, 0.0, 1.0);
  return col * (1.0 - a) + ov.rgb;
}

@fragment fn fs(@builtin(position) pos: vec4f) -> @location(0) vec4f {
  let outdims = vec2f(f32(max(u.out_w, 1u)), f32(max(u.out_h, 1u)));
  let sp = vec2f(u.view_x, u.view_y) + pos.xy * vec2f(u.view_w, u.view_h) / outdims;
  let scene_dims = vec2f(f32(u.scene_w), f32(u.scene_h));
  let pi = clamp(vec2i(i32(floor(sp.x)), i32(floor(sp.y))),
                 vec2i(0, 0), vec2i(i32(u.scene_w) - 1, i32(u.scene_h) - 1));
  let uv = sp / scene_dims;
  let here = occ_at(sp);
  let rad4 = sample_radiance(uv);
  // Bilinear swept radiance for all cells (smooth wall corners). Solid faces
  // keep their own bounce emission here; direct cone adds on top.
  let rad = rad4.rgb;
  let mv = mask_sample(pos.xy / outdims);
  let vis = mv.x;
  let beam = mv.z;
  let pp = vec2f(u.player_x, u.player_y);
  let cap = capsule_at(sp, pp, u.player_cos, u.player_sin);
  if (vis <= 0.001) {
    var col = vec3f(0.0);
    if (cap.inside) {
      let base = select(vec3f(0.86, 0.96, 1.08), vec3f(0.38, 0.50, 0.66), cap.edge);
      col = base * 0.20;
    }
    return vec4f(apply_overlay(col, pos.xy), 1.0);
  }
  let alb = textureLoad(t0, pi, 0).rgb;
  let ntex = textureLoad(t4, pi, 0);
  let nxy_raw = ntex.rg * 2.0 - 1.0;
  let nz_raw = sqrt(max(1.0 - dot(nxy_raw, nxy_raw), 0.04));
  let ns = normalize(vec3f(nxy_raw * max(u.normal_strength, 0.0), max(nz_raw, 0.05)));
  let spec_mask = clamp(ntex.a, 0.0, 1.0);
  let lightv = sample_light(uv);
  let llen = length(lightv);
  let lconf = clamp(llen, 0.0, 1.0);
  let ldir = select(vec2f(1.0, 0.0), lightv / max(llen, 0.0001), llen > 0.0001);
  let facing = vec2f(u.facing_x, u.facing_y);
  let fc = pp + facing * u.flash_offset;
  let fscale = flash_scale(u.flash_mode, u.time);
  let emit_near = bloom_emission(sp) * vis;
  let pdist = length(sp - pp);
  let to_pp = pp - sp;
  let fdir = to_pp / max(pdist, 0.0001);
  let shade_lamp = clamp(ns.z + 0.85 * lconf * dot(ns.xy, ldir), 0.05, 2.0);
  let shade_beam = clamp(ns.z + 0.85 * dot(ns.xy, fdir), 0.05, 2.0);
  let shade_personal = clamp(ns.z + 0.55 * dot(ns.xy, fdir), 0.05, 2.0);
  let lum = dot(rad * vis * u.radiance_gain, vec3f(0.2126, 0.7152, 0.0722));
  let dark = 1.0 - smooth01(lum / 0.18);
  let pr = max(u.personal_radius, 1.0);
  let personal = smooth01((pr - pdist) / (pr * 0.8)) * vis * dark;
  let ambient = vec3f(u.ambient_r, u.ambient_g, u.ambient_b) * vis;
  let beam_col = vec3f(u.beam_r, u.beam_g, u.beam_b) * beam * vis * u.direct_beam_gain;
  var col = alb * (ambient + rad * vis * u.radiance_gain * shade_lamp
                   + vec3f(0.26, 0.30, 0.38) * personal * u.personal_gain * shade_personal
                   + emit_near * u.emit_near_gain
                   + beam_col * shade_beam);
  let spec_lamp = spec_term(ns, ldir, spec_mask) * u.spec_gain * lconf;
  let spec_beam = spec_term(ns, fdir, spec_mask) * u.spec_gain * 1.35;
  let spec_add = min(rad, vec3f(4.0)) * vis * u.radiance_gain * spec_lamp
               + vec3f(u.beam_r, u.beam_g, u.beam_b) * beam * vis * u.direct_beam_gain * spec_beam;
  col += spec_add;
  var em = select(vec3f(0.0), here.gba, here.r < 0.5);
  let dfc = length(sp - fc);
  if (dfc < u.flash_radius) {
    em += vec3f(u.beam_r, u.beam_g, u.beam_b) * (1.0 - dfc / max(u.flash_radius, 0.001)) * fscale;
  }
  col += em * vis * u.core_gain;
  if (cap.inside) {
    let recv = 0.20 + rad4.rgb * vis * u.radiance_gain
             + vec3f(u.beam_r, u.beam_g, u.beam_b) * fscale * u.beam_gain * 0.7;
    let base = select(vec3f(0.86, 0.96, 1.08), vec3f(0.38, 0.50, 0.66), cap.edge);
    col = base * clamp(recv, vec3f(0.20), vec3f(1.8));
  }
  return vec4f(apply_overlay(col, pos.xy), 1.0);
}
