// project.wgsl -- per-frame display grid over the visible world-grid window.
// Reads saved directional bins from the current frame's world sweep (t0 =
// odd-step slot 2, t1 = even-step slot 3), reconstructs average radiance per
// cell, and writes it to the world-anchored display texture (slot 4).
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
@group(0) @binding(4) var outImg: texture_storage_2d<rgba16float, write>;

const SDF_MAX: f32 = 40.0;

fn smooth01(t: f32) -> f32 {
  let x = clamp(t, 0.0, 1.0);
  return x * x * (3.0 - 2.0 * x);
}

fn tile_solid(tx: i32, ty: i32) -> bool {
  let maxx = max(i32(u.scene_w) / 32 - 1, 0);
  let maxy = max(i32(u.scene_h) / 32 - 1, 0);
  let cx = clamp(tx, 0, maxx);
  let cy = clamp(ty, 0, maxy);
  return textureLoad(t2, vec2i(cx * 32 + 16, cy * 32 + 16), 0).r > 0.5;
}

fn sdf_at(p: vec2f) -> f32 {
  let tx0 = i32(floor(p.x / 32.0));
  let ty0 = i32(floor(p.y / 32.0));
  var best: f32 = SDF_MAX;
  for (var j = -2; j <= 2; j++) {
    for (var i = -2; i <= 2; i++) {
      let tx = tx0 + i;
      let ty = ty0 + j;
      if (!tile_solid(tx, ty)) { continue; }
      let bx = f32(tx) * 32.0;
      let by = f32(ty) * 32.0;
      let dx = max(max(bx - p.x, p.x - (bx + 32.0)), 0.0);
      let dy = max(max(by - p.y, p.y - (by + 32.0)), 0.0);
      best = min(best, sqrt(dx * dx + dy * dy));
    }
  }
  return best;
}

fn vis_open(p: vec2f, pp: vec2f) -> f32 {
  let d = pp - p;
  let dist = length(d);
  if (dist < 1.0) { return 1.0; }
  let dir = d / dist;
  let r = max(u.vision_radius, 1.0);
  var t: f32 = 0.0;
  var min_ratio: f32 = 1.0;
  var hit = false;
  var i: i32 = 0;
  loop {
    if (i >= 48) { break; }
    let q = p + dir * t;
    let h = sdf_at(q);
    if (h <= 0.35) { hit = true; break; }
    let cone = max(r * t / dist, 0.75);
    min_ratio = min(min_ratio, h / cone);
    t += max(h * 0.65, 1.25);
    if (t >= dist - 0.5) { break; }
    i += 1;
  }
  if (hit) { return 0.0; }
  return smooth01(clamp(min_ratio, 0.0, 1.0));
}

fn vis_wall(p: vec2f, pp: vec2f) -> f32 {
  let d = pp - p;
  let dist = length(d);
  if (dist < 1.0) { return 1.0; }
  let dir = d / dist;
  var tx = i32(floor(p.x / 32.0));
  var ty = i32(floor(p.y / 32.0));
  let ptx = i32(floor(pp.x / 32.0));
  let pty = i32(floor(pp.y / 32.0));
  if (tx == ptx && ty == pty) { return 1.0; }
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
    if (tx == ptx && ty == pty) { return 1.0; }
    if (tile_solid(tx, ty)) { return 0.0; }
    n += 1;
    if (n > 256) { break; }
  }
  return 1.0;
}

fn vis_cell(p: vec2f, pp: vec2f) -> f32 {
  let tx = i32(floor(p.x / 32.0));
  let ty = i32(floor(p.y / 32.0));
  if (tile_solid(tx, ty)) { return vis_wall(p, pp); }
  return vis_open(p, pp);
}

fn is_vertical(bin: i32) -> bool {
  let half = i32(u.bins) / 2;
  if (half <= 0) { return false; }
  return (bin % half) >= (half / 2);
}

fn is_reverse(bin: i32) -> bool {
  return bin >= i32(u.bins) / 2;
}

@compute @workgroup_size(8, 8)
fn cs(@builtin(global_invocation_id) id: vec3u) {
  let lx = i32(id.x) + i32(u.cell_x0);
  let ly = i32(id.y) + i32(u.cell_y0);
  let lw = i32(u.light_w);
  let lh = i32(u.light_h);
  if (lx >= lw || ly >= lh) { return; }
  let bins = i32(u.bins);
  let stride = i32(u.dirs_per_bin) + 1;
  let state_rows = bins * stride;
  var sum = vec3f(0.0);
  for (var bin = 0; bin < bins; bin++) {
    let reverse = is_reverse(bin);
    let vertical = is_vertical(bin);
    var step: i32 = 0;
    if (vertical) {
      step = select(ly, lh - 1 - ly, reverse);
    } else {
      step = select(lx, lw - 1 - lx, reverse);
    }
    let saved = vec2i(lx, state_rows + bin * lh + ly);
    var c = vec4f(0.0);
    if ((step & 1) == 0) {
      c = textureLoad(t1, saved, 0);
    } else {
      c = textureLoad(t0, saved, 0);
    }
    sum += c.rgb;
  }
  let rad = sum / f32(max(bins, 1));
  let sx = (f32(lx) + 0.5) * f32(u.scene_w) / f32(max(u.light_w, 1u));
  let sy = (f32(ly) + 0.5) * f32(u.scene_h) / f32(max(u.light_h, 1u));
  let vis = vis_cell(vec2f(sx, sy), vec2f(u.player_x, u.player_y));
  textureStore(outImg, vec2i(lx, ly), vec4f(rad, vis));
}
