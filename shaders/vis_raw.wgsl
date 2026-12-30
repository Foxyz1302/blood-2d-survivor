// vis_raw.wgsl -- tile-DDA visibility mask (slot 6) plus analytic direct
// flashlight irradiance in B. R = viewer visibility, G = 1, B = one-scalar
// bounded spotlight (cone x range x DDA shadow x attenuation), no sweep emission.
// R is the union (max) over a radius-14 px viewer disk: center-cast visibility
// plus two lateral origins offset +/-14 px perpendicular to the view ray.
// The center cast also supplies the flashlight light entry / beam shadow.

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
@group(0) @binding(3) var<uniform> u: Params;
@group(0) @binding(4) var outImg: texture_storage_2d<rgba16float, write>;

const MASK_MAX: f32 = 1280.0;

fn mask_dims() -> vec2i {
  let od = vec2f(f32(max(u.out_w, 1u)), f32(max(u.out_h, 1u)));
  let sc = min(1.0, MASK_MAX / max(od.x, od.y));
  return vec2i(max(i32(round(od.x * sc)), 1), max(i32(round(od.y * sc)), 1));
}

fn scene_max() -> vec2i {
  return vec2i(max(i32(u.scene_w) - 1, 0), max(i32(u.scene_h) - 1, 0));
}

fn occ_at(p: vec2f) -> f32 {
  let c = clamp(vec2i(i32(floor(p.x)), i32(floor(p.y))), vec2i(0, 0), scene_max());
  return textureLoad(t0, c, 0).r;
}

/// occ.r encoding: 0 open, 128 light-only prop (0.502), 192 vision-blocking
/// prop (0.753), 255 wall (1.0). Light occlusion threshold is 0.5 everywhere
/// (material/walls/props); vision uses vision_thresh() plus wall tiles.
fn vision_thresh() -> f32 {
  let m = u.prop_vision_mode;
  if (m < 0.5) { return 2.0; }
  if (m < 1.5) { return 0.75; }
  return 0.4;
}

fn wall_tile(tx: i32, ty: i32) -> bool {
  let maxx = max(i32(u.scene_w) / 32 - 1, 0);
  let maxy = max(i32(u.scene_h) / 32 - 1, 0);
  let cx = clamp(tx, 0, maxx);
  let cy = clamp(ty, 0, maxy);
  let x0 = cx * 32;
  let y0 = cy * 32;
  if (occ_at(vec2f(f32(x0 + 16), f32(y0 + 16))) <= 0.95) { return false; }
  if (occ_at(vec2f(f32(x0 + 2), f32(y0 + 2))) <= 0.95) { return false; }
  if (occ_at(vec2f(f32(x0 + 29), f32(y0 + 2))) <= 0.95) { return false; }
  if (occ_at(vec2f(f32(x0 + 2), f32(y0 + 29))) <= 0.95) { return false; }
  if (occ_at(vec2f(f32(x0 + 29), f32(y0 + 29))) <= 0.95) { return false; }
  return true;
}

struct MarchHit {
  light: f32,
  vis: f32
}

fn bisect_thresh(origin: vec2f, dir: vec2f, lo: f32, hi: f32, thresh: f32) -> f32 {
  var a = lo;
  var b = hi;
  for (var r = 0; r < 3; r++) {
    let mid = 0.5 * (a + b);
    if (occ_at(origin + dir * mid) > thresh) { b = mid; } else { a = mid; }
  }
  return b;
}

fn march_entries(origin: vec2f, dir: vec2f, t0: f32, t1: f32, vthresh: f32) -> MarchHit {
  if (t1 < t0) { return MarchHit(-1.0, -1.0); }
  let span = t1 - t0;
  let n = max(i32(ceil(span / 5.0)), 1);
  var prev = t0;
  var light: f32 = -1.0;
  var vis: f32 = -1.0;
  for (var k = 0; k <= n; k++) {
    let s = min(t0 + f32(k) * span / f32(n), t1);
    let o = occ_at(origin + dir * s);
    if (light < 0.0 && o > 0.5) {
      light = select(bisect_thresh(origin, dir, prev, s, 0.5), s, k == 0);
    }
    if (vis < 0.0 && o > vthresh) {
      vis = select(bisect_thresh(origin, dir, prev, s, vthresh), s, k == 0);
    }
    if (light >= 0.0 && vis >= 0.0) { break; }
    prev = s;
  }
  return MarchHit(light, vis);
}

fn smooth01(t: f32) -> f32 {
  let x = clamp(t, 0.0, 1.0);
  return x * x * (3.0 - 2.0 * x);
}

struct VisHit {
  vis: f32,
  first_entry: f32,
  light_entry: f32
}

fn flash_scale(mode: u32, time: f32) -> f32 {
  if (mode == 0u) { return 0.0; }
  if (mode == 2u) { return 0.5; }
  if (mode == 3u) { return select(0.12, 1.0, fract(time * 9.0) < 0.5); }
  return 1.0;
}

const SRC_RADIUS: f32 = 14.0;

fn trace_entries(origin: vec2f, p: vec2f, vthresh: f32) -> MarchHit {
  let d = p - origin;
  let dist = length(d);
  if (dist < 0.0001) { return MarchHit(-1.0, -1.0); }
  let dir = d / dist;
  var tx = i32(floor(origin.x / 32.0));
  var ty = i32(floor(origin.y / 32.0));
  var first_entry: f32 = -1.0;
  var light_entry: f32 = -1.0;
  let stepx = select(-1, 1, dir.x > 0.0);
  let stepy = select(-1, 1, dir.y > 0.0);
  var tmaxx: f32 = 1e30;
  var tmaxy: f32 = 1e30;
  if (dir.x > 0.0) { tmaxx = (f32(tx + 1) * 32.0 - origin.x) / dir.x; }
  else if (dir.x < 0.0) { tmaxx = (f32(tx) * 32.0 - origin.x) / dir.x; }
  if (dir.y > 0.0) { tmaxy = (f32(ty + 1) * 32.0 - origin.y) / dir.y; }
  else if (dir.y < 0.0) { tmaxy = (f32(ty) * 32.0 - origin.y) / dir.y; }
  let tdeltax = select(1e30, 32.0 / abs(dir.x), abs(dir.x) > 1e-6);
  let tdeltay = select(1e30, 32.0 / abs(dir.y), abs(dir.y) > 1e-6);
  var t: f32 = 0.0;
  var n: i32 = 0;
  loop {
    let t_exit = min(tmaxx, tmaxy);
    let seg_end = min(t_exit, dist);
    if (wall_tile(tx, ty)) {
      if (first_entry < 0.0) { first_entry = t; }
      if (light_entry < 0.0) { light_entry = t; }
      break;
    }
    let hit = march_entries(origin, dir, t, seg_end, vthresh);
    if (hit.vis >= 0.0 && first_entry < 0.0) { first_entry = hit.vis; }
    if (hit.light >= 0.0 && light_entry < 0.0) { light_entry = hit.light; }
    if (first_entry >= 0.0 && light_entry >= 0.0) { break; }
    if (t_exit >= dist) { break; }
    if (tmaxx < tmaxy) { t = tmaxx; tmaxx += tdeltax; tx += stepx; }
    else { t = tmaxy; tmaxy += tdeltay; ty += stepy; }
    n += 1;
    if (n > 128) { break; }
  }
  return MarchHit(light_entry, first_entry);
}

fn march_vis_entry(origin: vec2f, dir: vec2f, t0: f32, t1: f32, vthresh: f32) -> f32 {
  if (t1 < t0) { return -1.0; }
  let span = t1 - t0;
  let n = max(i32(ceil(span / 5.0)), 1);
  var prev = t0;
  for (var k = 0; k <= n; k++) {
    let s = min(t0 + f32(k) * span / f32(n), t1);
    if (occ_at(origin + dir * s) > vthresh) {
      return select(bisect_thresh(origin, dir, prev, s, vthresh), s, k == 0);
    }
    prev = s;
  }
  return -1.0;
}

fn trace_vis(origin: vec2f, p: vec2f, vthresh: f32) -> f32 {
  let d = p - origin;
  let dist = length(d);
  if (dist < 0.0001) { return -1.0; }
  let dir = d / dist;
  var tx = i32(floor(origin.x / 32.0));
  var ty = i32(floor(origin.y / 32.0));
  let stepx = select(-1, 1, dir.x > 0.0);
  let stepy = select(-1, 1, dir.y > 0.0);
  var tmaxx: f32 = 1e30;
  var tmaxy: f32 = 1e30;
  if (dir.x > 0.0) { tmaxx = (f32(tx + 1) * 32.0 - origin.x) / dir.x; }
  else if (dir.x < 0.0) { tmaxx = (f32(tx) * 32.0 - origin.x) / dir.x; }
  if (dir.y > 0.0) { tmaxy = (f32(ty + 1) * 32.0 - origin.y) / dir.y; }
  else if (dir.y < 0.0) { tmaxy = (f32(ty) * 32.0 - origin.y) / dir.y; }
  let tdeltax = select(1e30, 32.0 / abs(dir.x), abs(dir.x) > 1e-6);
  let tdeltay = select(1e30, 32.0 / abs(dir.y), abs(dir.y) > 1e-6);
  var t: f32 = 0.0;
  var n: i32 = 0;
  loop {
    let t_exit = min(tmaxx, tmaxy);
    let seg_end = min(t_exit, dist);
    if (wall_tile(tx, ty)) { return t; }
    let entry = march_vis_entry(origin, dir, t, seg_end, vthresh);
    if (entry >= 0.0) { return entry; }
    if (t_exit >= dist) { break; }
    if (tmaxx < tmaxy) { t = tmaxx; tmaxx += tdeltax; tx += stepx; }
    else { t = tmaxy; tmaxy += tdeltay; ty += stepy; }
    n += 1;
    if (n > 128) { break; }
  }
  return -1.0;
}

fn vis_from_entry(ray_len: f32, entry: f32) -> f32 {
  if (entry < 0.0) { return 1.0; }
  let wall_end = entry + max(u.wall_depth, 0.0);
  if (ray_len <= wall_end) { return 1.0; }
  return 1.0 - smooth01((ray_len - wall_end) / max(u.wall_fade, 1.0));
}

fn visibility_at(p: vec2f) -> VisHit {
  let pp = vec2f(u.player_x, u.player_y);
  let d = p - pp;
  let dist = length(d);
  if (dist < SRC_RADIUS) { return VisHit(1.0, -1.0, -1.0); }
  let dir = d / dist;
  let vthresh = vision_thresh();
  let center = trace_entries(pp, p, vthresh);
  let light_entry = center.light;
  var best = vis_from_entry(dist, center.vis);
  if (best >= 1.0) { return VisHit(1.0, center.vis, light_entry); }
  let perp = vec2f(-dir.y, dir.x);
  let q1 = pp + perp * SRC_RADIUS;
  let v1 = vis_from_entry(length(p - q1), trace_vis(q1, p, vthresh));
  if (v1 > best) { best = v1; }
  if (best < 1.0) {
    let q2 = pp - perp * SRC_RADIUS;
    let v2 = vis_from_entry(length(p - q2), trace_vis(q2, p, vthresh));
    if (v2 > best) { best = v2; }
  }
  return VisHit(best, center.vis, light_entry);
}

fn beam_irradiance(p: vec2f, dist: f32, first_entry: f32) -> f32 {
  if (u.flash_mode == 0u || dist >= u.beam_range) { return 0.0; }
  let fscale = flash_scale(u.flash_mode, u.time);
  if (fscale <= 0.0) { return 0.0; }
  let pp = vec2f(u.player_x, u.player_y);
  let d = p - pp;
  let dotv = select(dot(d / max(dist, 0.0001), vec2f(u.facing_x, u.facing_y)), 1.0, dist < 1.0);
  let cone = smooth01((dotv - u.cone_inner) / max(u.cone_outer - u.cone_inner, 0.0001));
  if (cone <= 0.0) { return 0.0; }
  let range = smooth01((u.beam_range - dist) / max(u.beam_fade, 0.0001));
  if (range <= 0.0) { return 0.0; }
  var shadow = 1.0;
  if (first_entry >= 0.0) {
    shadow = 1.0 - smooth01((dist - first_entry - 12.0) / max(u.beam_penumbra, 1.0));
  }
  return fscale * cone * range * shadow / (1.0 + dist * u.beam_atten);
}

@compute @workgroup_size(8, 8)
fn cs(@builtin(global_invocation_id) id: vec3u) {
  let md = mask_dims();
  if (i32(id.x) >= md.x || i32(id.y) >= md.y) { return; }
  let uv = (vec2f(id.xy) + vec2f(0.5)) / vec2f(f32(md.x), f32(md.y));
  let sp = vec2f(u.view_x, u.view_y) + uv * vec2f(u.view_w, u.view_h);
  let hit = visibility_at(sp);
  let dist = length(sp - vec2f(u.player_x, u.player_y));
  let beam = beam_irradiance(sp, dist, hit.light_entry);
  textureStore(outImg, vec2i(i32(id.x), i32(id.y)), vec4f(hit.vis, 1.0, beam, 1.0));
}
