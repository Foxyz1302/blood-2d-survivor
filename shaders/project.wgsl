// project.wgsl -- per-frame display grid over the visible world-grid window.
// Reads the saved directional bins from the static world sweep (slot 2/3),
// reconstructs radiance, applies the player's partial absorption per angular
// sector, computes player visibility, and writes final radiance+visibility to
// the world-anchored display texture (slot 4).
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
  slope0: f32,
  slope1: f32,
  slope2: f32,
  slope3: f32,
  slope4: f32,
  slope5: f32,
  slope6: f32,
  slope7: f32,
  weight0: f32,
  weight1: f32,
  weight2: f32,
  weight3: f32,
  weight4: f32,
  weight5: f32,
  weight6: f32,
  weight7: f32,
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
@group(0) @binding(4) var outImg: texture_storage_2d<rgba16float, write>;

const PI: f32 = 3.14159265;
const SECTOR_HALF: f32 = 0.39269908;

fn smooth01(t: f32) -> f32 {
  let x = clamp(t, 0.0, 1.0);
  return x * x * (3.0 - 2.0 * x);
}

fn tile_solid(tx: i32, ty: i32) -> bool {
  let maxx = max(i32(u.scene_w) / 32 - 1, 0);
  let maxy = max(i32(u.scene_h) / 32 - 1, 0);
  let cx = clamp(tx, 0, maxx);
  let cy = clamp(ty, 0, maxy);
  let c = vec2i(cx * 32 + 16, cy * 32 + 16);
  return textureLoad(t2, c, 0).r > 0.5;
}

fn visibility_at(p: vec2f) -> f32 {
  let pp = vec2f(u.player_x, u.player_y);
  let d = p - pp;
  let dist = length(d);
  if (dist < 2.0) { return 1.0; }
  let dir = d / dist;
  var tx = i32(floor(pp.x / 32.0));
  var ty = i32(floor(pp.y / 32.0));
  var first_entry: f32 = -1.0;
  if (tile_solid(tx, ty)) {
    first_entry = 0.0;
  } else {
    let stepx = select(-1, 1, dir.x > 0.0);
    let stepy = select(-1, 1, dir.y > 0.0);
    var tmaxx: f32 = 1e30;
    var tmaxy: f32 = 1e30;
    if (dir.x > 0.0) { tmaxx = (f32(tx + 1) * 32.0 - pp.x) / dir.x; }
    else if (dir.x < 0.0) { tmaxx = (f32(tx) * 32.0 - pp.x) / dir.x; }
    if (dir.y > 0.0) { tmaxy = (f32(ty + 1) * 32.0 - pp.y) / dir.y; }
    else if (dir.y < 0.0) { tmaxy = (f32(ty) * 32.0 - pp.y) / dir.y; }
    let tdeltax = select(1e30, 32.0 / abs(dir.x), abs(dir.x) > 1e-6);
    let tdeltay = select(1e30, 32.0 / abs(dir.y), abs(dir.y) > 1e-6);
    var t: f32 = 0.0;
    var n: i32 = 0;
    loop {
      if (tmaxx < tmaxy) { t = tmaxx; tmaxx += tdeltax; tx += stepx; }
      else { t = tmaxy; tmaxy += tdeltay; ty += stepy; }
      if (t >= dist) { break; }
      if (tile_solid(tx, ty)) { first_entry = t; break; }
      n += 1;
      if (n > 128) { break; }
    }
  }
  if (first_entry < 0.0) { return 1.0; }
  let wall_end = first_entry + max(u.wall_depth, 0.0);
  if (dist <= wall_end) { return 1.0; }
  let behind = dist - wall_end;
  return 1.0 - smooth01(behind / max(u.wall_fade, 1.0));
}

fn is_vertical(bin: i32) -> bool {
  let half = i32(u.bins) / 2;
  if (half <= 0) { return false; }
  return (bin % half) >= (half / 2);
}

fn is_reverse(bin: i32) -> bool {
  return bin >= i32(u.bins) / 2;
}

fn los_clear(p: vec2f, q: vec2f) -> bool {
  let d = q - p;
  let dist = length(d);
  if (dist < 2.0) { return true; }
  let dir = d / dist;
  var tx = i32(floor(p.x / 32.0));
  var ty = i32(floor(p.y / 32.0));
  if (tile_solid(tx, ty)) { return false; }
  let stepx = select(-1, 1, dir.x > 0.0);
  let stepy = select(-1, 1, dir.y > 0.0);
  var tmaxx: f32 = 1e30;
  var tmaxy: f32 = 1e30;
  if (dir.x > 0.0) { tmaxx = (f32(tx + 1) * 32.0 - p.x) / dir.x; }
  else if (dir.x < 0.0) { tmaxx = (f32(tx) * 32.0 - p.x) / dir.x; }
  if (dir.y > 0.0) { tmaxy = (f32(ty + 1) * 32.0 - p.y) / dir.y; }
  else if (dir.y < 0.0) { tmaxy = (f32(ty) * 32.0 - p.y) / dir.y; }
  let tdeltax = select(1e30, 32.0 / abs(dir.x), abs(dir.x) > 1e-6);
  let tdeltay = select(1e30, 32.0 / abs(dir.y), abs(dir.y) > 1e-6);
  var t: f32 = 0.0;
  var n: i32 = 0;
  loop {
    if (tmaxx < tmaxy) { t = tmaxx; tmaxx += tdeltax; tx += stepx; }
    else { t = tmaxy; tmaxy += tdeltay; ty += stepy; }
    if (t >= dist) { break; }
    if (tile_solid(tx, ty)) { return false; }
    n += 1;
    if (n > 128) { break; }
  }
  return true;
}

fn seg_hits_player(a: vec2f, b: vec2f, pp: vec2f) -> bool {
  let minp = pp - vec2f(11.0, 17.0);
  let maxp = pp + vec2f(11.0, 17.0);
  let d = b - a;
  var tmin: f32 = 0.0;
  var tmax: f32 = 1.0;
  if (abs(d.x) < 1e-6) {
    if (a.x < minp.x || a.x > maxp.x) { return false; }
  } else {
    let t1 = (minp.x - a.x) / d.x;
    let t2 = (maxp.x - a.x) / d.x;
    tmin = max(tmin, min(t1, t2));
    tmax = min(tmax, max(t1, t2));
    if (tmin > tmax) { return false; }
  }
  if (abs(d.y) < 1e-6) {
    if (a.y < minp.y || a.y > maxp.y) { return false; }
  } else {
    let t1 = (minp.y - a.y) / d.y;
    let t2 = (maxp.y - a.y) / d.y;
    tmin = max(tmin, min(t1, t2));
    tmax = min(tmax, max(t1, t2));
    if (tmin > tmax) { return false; }
  }
  return tmax >= 0.0 && tmin <= 1.0;
}

fn lamp_pos(i: i32) -> vec2f {
  let p0 = textureLoad(t2, vec2i(1 + i * 2, 0), 0);
  let u0 = u32(round(p0.g * 255.0));
  let u1 = u32(round(p0.b * 255.0));
  let u2 = u32(round(p0.a * 255.0));
  let x = f32(u0 | ((u1 & 15u) << 8u));
  let y = f32((u1 >> 4u) | (u2 << 4u));
  return vec2f(x, y);
}

fn lamp_color(i: i32) -> vec3f {
  let p1 = textureLoad(t2, vec2i(2 + i * 2, 0), 0);
  return vec3f(p1.g, p1.b, p1.a);
}

@compute @workgroup_size(8, 8)
fn cs(@builtin(global_invocation_id) id: vec3u) {
  let lx = i32(id.x) + i32(u.cell_x0);
  let ly = i32(id.y) + i32(u.cell_y0);
  if (lx >= i32(u.light_w) || ly >= i32(u.light_h)) { return; }
  let bins = i32(u.bins);
  let stride = i32(u.dirs_per_bin) + 1;
  let state_rows = bins * stride;
  let sx = (f32(lx) + 0.5) * f32(u.scene_w) / f32(max(u.light_w, 1u));
  let sy = (f32(ly) + 0.5) * f32(u.scene_h) / f32(max(u.light_h, 1u));
  var sum = vec3f(0.0);
  for (var bin = 0; bin < bins; bin++) {
    let reverse = is_reverse(bin);
    let vertical = is_vertical(bin);
    var step: i32 = 0;
    if (vertical) {
      step = select(ly, i32(u.light_h) - 1 - ly, reverse);
    } else {
      step = select(lx, i32(u.light_w) - 1 - lx, reverse);
    }
    let saved = vec2i(lx, state_rows + bin * i32(u.light_h) + ly);
    var c = vec4f(0.0);
    if ((step & 1) == 0) {
      c = textureLoad(t1, saved, 0);
    } else {
      c = textureLoad(t0, saved, 0);
    }
    sum += c.rgb;
  }
  let rad = sum / f32(max(bins, 1));
  let vis = visibility_at(vec2f(sx, sy));
  let pp = vec2f(u.player_x, u.player_y);
  let cell = vec2f(sx, sy);
  let inside = abs(sx - pp.x) <= 11.0 && abs(sy - pp.y) <= 17.0;
  let gain = clamp(u.player_gain, 0.0, 1.0);
  var factor: f32 = 1.0;
  if (inside) {
    factor = gain;
  } else if (vis > 0.001) {
    let lcount = i32(round(textureLoad(t2, vec2i(0, 0), 0).g * 255.0));
    var any_blocked = false;
    var li: i32 = 0;
    loop {
      if (li >= lcount) { break; }
      let lp = lamp_pos(li);
      if (seg_hits_player(cell, lp, pp)) { any_blocked = true; break; }
      li += 1;
    }
    if (any_blocked) {
      var total_w: f32 = 0.0;
      var blocked_w: f32 = 0.0;
      var j: i32 = 0;
      loop {
        if (j >= lcount) { break; }
        let lp = lamp_pos(j);
        let d = lp - cell;
        let dist = max(length(d), 24.0);
        let col = lamp_color(j);
        let lum = dot(col, vec3f(0.2126, 0.7152, 0.0722));
        let w = max(lum, 0.05) / dist;
        if (los_clear(cell, lp)) {
          total_w += w;
          if (seg_hits_player(cell, lp, pp)) { blocked_w += w; }
        }
        j += 1;
      }
      if (total_w > 1e-5) {
        let frac = clamp(blocked_w / total_w, 0.0, 1.0);
        factor = 1.0 - (1.0 - gain) * frac;
      }
    }
  }
  textureStore(outImg, vec2i(lx, ly), vec4f(rad * factor, vis));
}
