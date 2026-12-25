// composite.wgsl -- fullscreen composite (vertex + fragment).
// Layout: t0 = albedo/scene (RGBA8), t1 = world display radiance
// (RGBA16F, world-anchored, alpha = 1), t2 = occ/emissive (RGBA8),
// u = 256-byte Params. Visibility is computed per pixel via 32 px tile DDA.
// Composite = warm ambient + bilinear swept radiance with LOS base +
// inline smooth emission bloom + additive cursor flashlight beam + direct
// emissive discs gated by LOS.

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
  reserved2: f32,
  reserved3: f32,
  reserved4: f32,
  reserved5: f32,
  reserved6: f32,
  reserved7: f32,
  reserved8: f32,
  reserved9: f32,
  reserved10: f32,
  step: u32,
  frame: u32,
  view_x: f32,
  view_y: f32,
  view_w: f32,
  view_h: f32,
  out_w: u32,
  out_h: u32,
  los_soft: f32,
  core_gain: f32,
  wall_depth: f32,
  wall_fade: f32
};

@group(0) @binding(0) var t0: texture_2d<f32>;
@group(0) @binding(1) var t1: texture_2d<f32>;
@group(0) @binding(2) var t2: texture_2d<f32>;
@group(0) @binding(3) var<uniform> u: Params;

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

fn occ_at(p: vec2f) -> vec4f {
  let maxc = vec2i(i32(u.scene_w) - 1, i32(u.scene_h) - 1);
  let c = clamp(vec2i(i32(floor(p.x)), i32(floor(p.y))), vec2i(0, 0), maxc);
  return textureLoad(t2, c, 0);
}

fn tile_solid(tx: i32, ty: i32) -> bool {
  let maxx = max(i32(u.scene_w) / 32 - 1, 0);
  let maxy = max(i32(u.scene_h) / 32 - 1, 0);
  let cx = clamp(tx, 0, maxx);
  let cy = clamp(ty, 0, maxy);
  let c = vec2i(cx * 32 + 16, cy * 32 + 16);
  return textureLoad(t2, c, 0).r > 0.5;
}

fn memory_at(p: vec2f) -> f32 {
  let maxx = max(i32(u.scene_w) / 32 - 1, 0);
  let maxy = max(i32(u.scene_h) / 32 - 1, 0);
  let g = p / 32.0 - vec2f(0.5, 0.5);
  let fl = floor(g);
  let fr = g - fl;
  let x0 = clamp(i32(fl.x), 0, maxx);
  let y0 = clamp(i32(fl.y), 0, maxy);
  let x1 = clamp(x0 + 1, 0, maxx);
  let y1 = clamp(y0 + 1, 0, maxy);
  let m00 = textureLoad(t2, vec2i(x0, y0), 0).g;
  let m10 = textureLoad(t2, vec2i(x1, y0), 0).g;
  let m01 = textureLoad(t2, vec2i(x0, y1), 0).g;
  let m11 = textureLoad(t2, vec2i(x1, y1), 0).g;
  return mix(mix(m00, m10, fr.x), mix(m01, m11, fr.x), fr.y);
}

const POLAR_RAYS: i32 = 256;
const POLAR_MAX_DIST: f32 = 4600.0;
const PI_F: f32 = 3.14159265;

fn polar_at(i: i32) -> f32 {
  var x = i % POLAR_RAYS;
  if (x < 0) { x += POLAR_RAYS; }
  let lo = textureLoad(t0, vec2i(x * 2, 0), 0).a;
  let hi = textureLoad(t0, vec2i(x * 2 + 1, 0), 0).a;
  let code = floor(lo * 255.0 + 0.5) + floor(hi * 255.0 + 0.5) * 256.0;
  return code * (POLAR_MAX_DIST / 65535.0);
}

fn open_vis_at(q: vec2f, pp: vec2f) -> f32 {
  let d = q - pp;
  let dist = length(d);
  if (dist < 1.0) { return 1.0; }
  let ang = atan2(d.y, d.x);
  let t = ang / (2.0 * PI_F) + 0.5;
  let f = t * f32(POLAR_RAYS);
  let i0 = i32(floor(f));
  let fr = f - f32(i0);
  let d0 = polar_at(i0);
  let d1 = polar_at(i0 + 1);
  let lim = mix(d0, d1, fr);
  let fade = max(u.wall_fade, 1.0);
  return 1.0 - smooth01((dist - lim) / fade);
}

fn visibility_at(p: vec2f) -> f32 {
  let pp = vec2f(u.player_x, u.player_y);
  let tx = i32(floor(p.x / 32.0));
  let ty = i32(floor(p.y / 32.0));
  if (tile_solid(tx, ty)) {
    for (var j = 0; j < 4; j++) {
      let nx = tx + select(select(0, -1, (j & 1) == 0), 1, j == 1);
      let ny = ty + select(select(0, -1, (j & 1) == 0), 1, j == 2);
      if (!tile_solid(nx, ny)) {
        let q = vec2f(f32(nx) * 32.0 + 16.0, f32(ny) * 32.0 + 16.0);
        if (open_vis_at(q, pp) > 0.25) { return 1.0; }
      }
    }
    return 0.0;
  }
  return open_vis_at(p, pp);
}

fn flashlight_beam(p: vec2f, vis: f32) -> f32 {
  if (u.flash_mode == 0u) { return 0.0; }
  let d = p - vec2f(u.player_x, u.player_y);
  let dist = length(d);
  let range = smooth01((u.beam_range - dist) / max(u.beam_fade, 0.0001));
  if (range <= 0.0) { return 0.0; }
  let dotv = select(dot(d / dist, vec2f(u.facing_x, u.facing_y)), 1.0, dist < 1.0);
  let cone = smooth01((dotv - u.cone_inner) / max(u.cone_outer - u.cone_inner, 0.0001));
  if (cone <= 0.0) { return 0.0; }
  return flash_scale(u.flash_mode, u.time) * cone * range * vis
         / (1.0 + dist * u.beam_atten);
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

@fragment fn fs(@builtin(position) pos: vec4f) -> @location(0) vec4f {
  let outdims = vec2f(f32(max(u.out_w, 1u)), f32(max(u.out_h, 1u)));
  let sp = vec2f(u.view_x, u.view_y) + pos.xy * vec2f(u.view_w, u.view_h) / outdims;
  let scene_dims = vec2f(f32(u.scene_w), f32(u.scene_h));
  let pi = clamp(vec2i(i32(floor(sp.x)), i32(floor(sp.y))),
                 vec2i(0, 0), vec2i(i32(u.scene_w) - 1, i32(u.scene_h) - 1));
  let uv = sp / scene_dims;
  let rad = sample_radiance(uv);
  let vis = visibility_at(sp);
  let alb = textureLoad(t0, pi, 0).rgb;
  let mem = memory_at(sp);
  let lum_alb = dot(alb, vec3f(0.299, 0.587, 0.114));
  let mem_tint = mix(vec3f(lum_alb), alb, 0.30) * vec3f(0.48, 0.55, 0.68) * 0.16;
  let mem_col = mem_tint * mem;
  let pp = vec2f(u.player_x, u.player_y);
  let pdist = length(sp - pp);
  let facing = vec2f(u.facing_x, u.facing_y);
  let fc = pp + facing * u.flash_offset;
  let fscale = flash_scale(u.flash_mode, u.time);
  var col = mem_col;
  if (vis > 0.001) {
    let here = occ_at(sp);
    let beam = flashlight_beam(sp, vis);
    let emit_near = bloom_emission(sp) * vis;
    let lum = dot(rad.rgb * vis * u.radiance_gain, vec3f(0.2126, 0.7152, 0.0722));
    let dark = 1.0 - smooth01(lum / 0.18);
    let pr = max(u.personal_radius, 1.0);
    let personal = smooth01((pr - pdist) / (pr * 0.8)) * vis * dark;
    let ambient = vec3f(u.ambient_r, u.ambient_g, u.ambient_b) * vis;
    var current = alb * (ambient + rad.rgb * vis * u.radiance_gain
                         + vec3f(0.26, 0.30, 0.38) * personal * u.personal_gain
                         + emit_near * u.emit_near_gain
                         + vec3f(u.beam_r, u.beam_g, u.beam_b) * beam * u.beam_gain);
    var em = select(vec3f(0.0), here.gba, here.r < 0.5);
    let dfc = length(sp - fc);
    if (dfc < u.flash_radius) {
      em += vec3f(u.beam_r, u.beam_g, u.beam_b) * (1.0 - dfc / max(u.flash_radius, 0.001)) * fscale;
    }
    current += em * vis * u.core_gain;
    col = mix(mem_col, current, vis);
  }
  if (abs(sp.x - pp.x) <= 11.0 && abs(sp.y - pp.y) <= 17.0) {
    let edge = abs(sp.x - pp.x) > 8.0 || abs(sp.y - pp.y) > 14.0;
    let beam = flashlight_beam(sp, vis);
    let recv = 0.20 + rad.rgb * vis * u.radiance_gain
             + vec3f(u.beam_r, u.beam_g, u.beam_b) * beam * u.beam_gain * 0.7;
    let base = select(vec3f(0.86, 0.96, 1.08), vec3f(0.38, 0.50, 0.66), edge);
    col = base * clamp(recv, vec3f(0.20), vec3f(1.8));
  }
  return vec4f(col, 1.0);
}
