// material.wgsl -- build the world-grid material map every frame.
// One texel per light cell: RGB = area-averaged emission density scaled by
// cell size (resolution independent transport), A = transmission (1 open,
// 0 solid, player_gain inside the rotated player capsule).
// t0 = occ/emissive, t1 = albedo, t3 = previous frame's display radiance.
// Solid cells carry albedo-weighted temporal bounce re-emission plus a bounded
// fraction of the analytic flashlight irradiance on the lit wall face; open
// cells carry lamp emission only. The crisp direct cone stays analytic in
// vis_raw.wgsl / composite.wgsl.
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
@group(0) @binding(3) var<uniform> u: Params;
@group(0) @binding(4) var outImg: texture_storage_2d<rgba16float, write>;
@group(0) @binding(5) var t3: texture_2d<f32>;

fn smooth01(t: f32) -> f32 {
  let x = clamp(t, 0.0, 1.0);
  return x * x * (3.0 - 2.0 * x);
}

fn scene_max() -> vec2i {
  return vec2i(max(i32(u.scene_w) - 1, 0), max(i32(u.scene_h) - 1, 0));
}

fn solid_tex(x: i32, y: i32) -> bool {
  let c = clamp(vec2i(x, y), vec2i(0, 0), scene_max());
  return textureLoad(t0, c, 0).r > 0.5;
}

fn solid_at(p: vec2f) -> bool {
  return solid_tex(i32(floor(p.x)), i32(floor(p.y)));
}

fn wall_tex(x: i32, y: i32) -> bool {
  let c = clamp(vec2i(x, y), vec2i(0, 0), scene_max());
  return textureLoad(t0, c, 0).r > 0.95;
}

fn wall_tile(tx: i32, ty: i32) -> bool {
  let cols = i32(u.scene_w) / 32;
  let rows = i32(u.scene_h) / 32;
  if (tx < 0 || ty < 0 || tx >= cols || ty >= rows) { return true; }
  let x0 = tx * 32;
  let y0 = ty * 32;
  if !wall_tex(x0 + 16, y0 + 16) { return false; }
  if !wall_tex(x0 + 2, y0 + 2) { return false; }
  if !wall_tex(x0 + 29, y0 + 2) { return false; }
  if !wall_tex(x0 + 2, y0 + 29) { return false; }
  if !wall_tex(x0 + 29, y0 + 29) { return false; }
  return true;
}

fn march_solid(origin: vec2f, dir: vec2f, t0: f32, t1: f32) -> f32 {
  if (t1 < t0) { return -1.0; }
  let span = t1 - t0;
  let n = max(i32(ceil(span / 5.0)), 1);
  var prev = t0;
  var first = true;
  for (var k = 0; k <= n; k++) {
    let s = min(t0 + f32(k) * span / f32(n), t1);
    if (solid_at(origin + dir * s)) {
      if first { return s; }
      var lo = prev;
      var hi = s;
      for (var r = 0; r < 3; r++) {
        let mid = 0.5 * (lo + hi);
        if (solid_at(origin + dir * mid)) { hi = mid; } else { lo = mid; }
      }
      return hi;
    }
    prev = s;
    first = false;
  }
  return -1.0;
}

fn flash_scale(mode: u32, time: f32) -> f32 {
  if (mode == 0u) { return 0.0; }
  if (mode == 2u) { return 0.5; }
  if (mode == 3u) { return select(0.12, 1.0, fract(time * 9.0) < 0.5); }
  return 1.0;
}

fn first_solid_dist(origin: vec2f, dir: vec2f, remain: f32, radius: f32) -> f32 {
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
    let seg_end = min(t_exit, remain);
    if (wall_tile(tx, ty)) { return t + radius; }
    let hit = march_solid(origin, dir, t, seg_end);
    if (hit >= 0.0) { return hit + radius; }
    if (t_exit >= remain) { break; }
    if (tmaxx < tmaxy) { t = tmaxx; tmaxx += tdeltax; tx += stepx; }
    else { t = tmaxy; tmaxy += tdeltay; ty += stepy; }
    n += 1;
    if (n > 128) { break; }
  }
  return -1.0;
}

fn cell_open(lx: i32, ly: i32) -> f32 {
  let lw = max(i32(u.light_w), 1);
  let lh = max(i32(u.light_h), 1);
  let cw = f32(u.scene_w) / f32(lw);
  let ch = f32(u.scene_h) / f32(lh);
  let x0 = f32(lx) * cw;
  let y0 = f32(ly) * ch;
  var solid_n = 0.0;
  for (var j = 0; j < 3; j++) {
    for (var i = 0; i < 3; i++) {
      let qx = x0 + (f32(i) + 0.5) * cw / 3.0;
      let qy = y0 + (f32(j) + 0.5) * ch / 3.0;
      let c = clamp(vec2i(i32(floor(qx)), i32(floor(qy))), vec2i(0), scene_max());
      if (textureLoad(t0, c, 0).r > 0.5) { solid_n += 1.0; }
    }
  }
  return 1.0 - solid_n / 9.0;
}

fn flash_at(p: vec2f) -> f32 {
  if (u.flash_mode == 0u) { return 0.0; }
  let pp = vec2f(u.player_x, u.player_y);
  let d = p - pp;
  let dist = length(d);
  if (dist >= u.beam_range) { return 0.0; }
  let fscale = flash_scale(u.flash_mode, u.time);
  if (fscale <= 0.0) { return 0.0; }
  let dir = d / max(dist, 0.0001);
  let dotv = select(dot(dir, vec2f(u.facing_x, u.facing_y)), 1.0, dist < 1.0);
  let cone = smooth01((dotv - u.cone_inner) / max(u.cone_outer - u.cone_inner, 0.0001));
  if (cone <= 0.0) { return 0.0; }
  let range = smooth01((u.beam_range - dist) / max(u.beam_fade, 0.0001));
  if (range <= 0.0) { return 0.0; }
  var shadow = 1.0;
  if (dist >= 14.0) {
    let first_entry = first_solid_dist(pp + dir * 14.0, dir, dist - 14.0, 14.0);
    if (first_entry >= 0.0) {
      shadow = 1.0 - smooth01((dist - first_entry - 12.0) / max(u.beam_penumbra, 1.0));
    }
  }
  return fscale * cone * range * shadow / (1.0 + dist * u.beam_atten);
}

@compute @workgroup_size(8, 8)
fn cs(@builtin(global_invocation_id) id: vec3u) {
  let lx = i32(id.x);
  let ly = i32(id.y);
  let lw = max(i32(u.light_w), 1);
  let lh = max(i32(u.light_h), 1);
  if (lx >= lw || ly >= lh) { return; }
  let maxc = scene_max();
  let maxlc = vec2i(lw - 1, lh - 1);
  let cw = f32(u.scene_w) / f32(lw);
  let ch = f32(u.scene_h) / f32(lh);
  let x0 = f32(lx) * cw;
  let y0 = f32(ly) * ch;
  var solid_n: f32 = 0.0;
  var alb_sum = vec3f(0.0);
  for (var j = 0; j < 3; j++) {
    for (var i = 0; i < 3; i++) {
      let qx = x0 + (f32(i) + 0.5) * cw / 3.0;
      let qy = y0 + (f32(j) + 0.5) * ch / 3.0;
      let c = clamp(vec2i(i32(floor(qx)), i32(floor(qy))), vec2i(0), maxc);
      if (textureLoad(t0, c, 0).r > 0.5) {
        solid_n += 1.0;
        alb_sum += textureLoad(t1, c, 0).rgb;
      }
    }
  }
  let cov = solid_n / 9.0;
  let openf = 1.0 - cov;
  let gain = clamp(u.player_gain, 0.0, 1.0);
  let pc = u.player_cos;
  let ps = u.player_sin;
  var hits: f32 = 0.0;
  for (var sj = 0; sj < 2; sj++) {
    for (var si = 0; si < 2; si++) {
      let q = vec2f(x0 + (f32(si) + 0.5) * cw * 0.5, y0 + (f32(sj) + 0.5) * ch * 0.5) - vec2f(u.player_x, u.player_y);
      let lx = q.x * pc - q.y * ps;
      let ly = -q.x * ps - q.y * pc;
      let qy = max(abs(ly) - 5.0, 0.0);
      if (length(vec2f(lx, qy)) <= 12.0) { hits += 1.0; }
    }
  }
  let frac = hits * 0.25;
  let absorb_open = mix(1.0, gain, clamp(frac / max(openf, 0.0001), 0.0, 1.0));
  var em = vec3f(0.0);
  if (openf > 0.001) {
    var coarse = vec3f(0.0);
    for (var j = 0; j < 4; j++) {
      for (var i = 0; i < 4; i++) {
        let qx = x0 + (f32(i) + 0.5) * cw * 0.25;
        let qy = y0 + (f32(j) + 0.5) * ch * 0.25;
        let c = clamp(vec2i(i32(floor(qx)), i32(floor(qy))), vec2i(0), maxc);
        let o = textureLoad(t0, c, 0);
        if (o.r < 0.5) { coarse += o.gba; }
      }
    }
    var density = vec3f(0.0);
    if (coarse.r + coarse.g + coarse.b > 0.0) {
      var sum = vec3f(0.0);
      for (var j = 0; j < 8; j++) {
        for (var i = 0; i < 8; i++) {
          let qx = x0 + (f32(i) + 0.5) * cw * 0.125;
          let qy = y0 + (f32(j) + 0.5) * ch * 0.125;
          let c = clamp(vec2i(i32(floor(qx)), i32(floor(qy))), vec2i(0), maxc);
          let o = textureLoad(t0, c, 0);
          if (o.r < 0.5) { sum += o.gba; }
        }
      }
      density = sum * (1.0 / 64.0);
    }
    let cell_scale = 0.5 * (cw + ch) / 8.0 * 1.5;
    em += density * cell_scale * absorb_open;
  }
  if (cov > 0.001) {
    let alb = alb_sum / max(solid_n, 1.0);
    let boun = clamp(u.bounce_gain, 0.0, 0.6);
    let fb = clamp(u.flash_bounce_gain, 0.0, 2.5);
    if (boun > 0.0 || fb > 0.0) {
      var ext = vec3f(0.0);
      if (boun > 0.0) {
        var dirs = array<vec2i, 4>(vec2i(-1, 0), vec2i(1, 0), vec2i(0, -1), vec2i(0, 1));
        for (var k = 0; k < 4; k++) {
          let np = clamp(vec2i(lx, ly) + dirs[k], vec2i(0), maxlc);
          let nopen = cell_open(np.x, np.y);
          ext += textureLoad(t3, np, 0).rgb * nopen;
        }
      }
      var seed = ext * (0.8 * boun);
      if (fb > 0.0) {
        let beam = flash_at(vec2f(x0 + cw * 0.5, y0 + ch * 0.5));
        seed += vec3f(u.beam_r, u.beam_g, u.beam_b) * (beam * fb);
      }
      // Hard cap on incident irradiance bounds the temporal loop Le/(1-rho),
      // so flashlight-lit walls cannot accumulate into a white blowout.
      seed = min(seed, vec3f(1.2));
      let escale = max(u.emission_scale, 0.001);
      em += alb * seed / escale * cov;
    }
  }
  let absorb = openf * absorb_open;
  textureStore(outImg, vec2i(lx, ly), vec4f(em, absorb));
}
