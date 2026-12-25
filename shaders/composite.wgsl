// composite.wgsl -- fullscreen composite (vertex + fragment).
// Layout: t0 = albedo/scene (RGBA8), t1 = world display radiance
// (RGBA16F, world-anchored, alpha = 1), t2 = occ/emissive (RGBA8),
// u = 256-byte Params. Visibility is computed per pixel with an analytic
// finite-radius disc-emitter penumbra over 32 px tile occluders.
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

fn halfplane_frac(h: f32, r: f32) -> f32 {
  let x = clamp(h / max(r, 0.0001), 0.0, 1.0);
  return 0.5 + (asin(x) + x * sqrt(max(1.0 - x * x, 0.0))) / 3.14159265;
}

fn side_fully_blocked(l: f32, along: f32, dist2: f32, r2: f32) -> bool {
  let l2 = l * l;
  return dist2 * l2 >= r2 * (along * along + l2);
}

fn visibility_at(p: vec2f) -> f32 {
  let pp = vec2f(u.player_x, u.player_y);
  let to_player = pp - p;
  let dist = length(to_player);
  if (dist < 2.0) { return 1.0; }
  let dir = to_player / dist;
  var tx = i32(floor(p.x / 32.0));
  var ty = i32(floor(p.y / 32.0));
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
  if (tile_solid(tx, ty)) {
    var t_exit = dist;
    var s: i32 = 0;
    loop {
      if (tmaxx < tmaxy) { t_exit = tmaxx; tmaxx += tdeltax; tx += stepx; }
      else { t_exit = tmaxy; tmaxy += tdeltay; ty += stepy; }
      if (t_exit >= dist) { t_exit = dist; break; }
      if (!tile_solid(tx, ty)) { break; }
      s += 1;
      if (s > 128) { break; }
    }
    if (t_exit < dist) {
      var occluded = false;
      loop {
        var t: f32 = 0.0;
        if (tmaxx < tmaxy) { t = tmaxx; tmaxx += tdeltax; tx += stepx; }
        else { t = tmaxy; tmaxy += tdeltay; ty += stepy; }
        if (t >= dist) { break; }
        if (tile_solid(tx, ty)) { occluded = true; break; }
        s += 1;
        if (s > 128) { break; }
      }
      if (occluded) { return 0.0; }
    }
    return 1.0 - smooth01(max(t_exit - u.wall_depth, 0.0) / max(u.wall_fade, 0.0001));
  }
  var has = false;
  var lmin: f32 = 0.0;
  var amin: f32 = 1.0;
  var lmax: f32 = 0.0;
  var amax: f32 = 1.0;
  var n: i32 = 0;
  let r = max(u.vision_radius, 0.001);
  let r2 = r * r;
  let dist2 = dist * dist;
  let max_tx = max(i32(u.scene_w) / 32 - 1, 0);
  let max_ty = max(i32(u.scene_h) / 32 - 1, 0);
  loop {
    var t: f32 = 0.0;
    if (tmaxx < tmaxy) { t = tmaxx; tmaxx += tdeltax; tx += stepx; }
    else { t = tmaxy; tmaxy += tdeltay; ty += stepy; }
    if (t >= dist) { break; }
    n += 1;
    if (n > 128) { break; }
    if (!tile_solid(tx, ty)) { continue; }
    for (var ny = -1; ny <= 1; ny++) {
      for (var nx = -1; nx <= 1; nx++) {
        let cx_tile = tx + nx;
        let cy_tile = ty + ny;
        if (cx_tile < 0 || cy_tile < 0 || cx_tile > max_tx || cy_tile > max_ty) { continue; }
        if (!((nx == 0) && (ny == 0)) && !tile_solid(cx_tile, cy_tile)) { continue; }
        let bx = f32(cx_tile) * 32.0;
        let by = f32(cy_tile) * 32.0;
        for (var ci = 0; ci < 4; ci++) {
          let vx = bx + f32(ci & 1) * 32.0 - p.x;
          let vy = by + f32((ci >> 1) & 1) * 32.0 - p.y;
          let along = dir.x * vx + dir.y * vy;
          if (along > 1e-3) {
            let l = dir.x * vy - dir.y * vx;
            if (!has) {
              has = true;
              lmin = l; amin = along;
              lmax = l; amax = along;
            } else {
              if (l * amin < lmin * along) { lmin = l; amin = along; }
              if (l * amax > lmax * along) { lmax = l; amax = along; }
            }
          }
        }
      }
    }
    if (lmin < 0.0 && lmax > 0.0 &&
        side_fully_blocked(lmin, amin, dist2, r2) &&
        side_fully_blocked(lmax, amax, dist2, r2)) {
      return 0.0;
    }
  }
  if (!has) { return 1.0; }
  if (lmin > 0.0) { lmin = 0.0; amin = 1.0; }
  if (lmax < 0.0) { lmax = 0.0; amax = 1.0; }
  let h0 = dist * abs(lmin) / sqrt(amin * amin + lmin * lmin);
  let h1 = dist * abs(lmax) / sqrt(amax * amax + lmax * lmax);
  let f0 = halfplane_frac(h0, r);
  let f1 = halfplane_frac(h1, r);
  return clamp(u.vision_soft * (2.0 - f0 - f1), 0.0, 1.0);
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
  let pp = vec2f(u.player_x, u.player_y);
  if (vis <= 0.001) {
    var col = vec3f(0.0);
    if (abs(sp.x - pp.x) <= 11.0 && abs(sp.y - pp.y) <= 17.0) {
      let edge = abs(sp.x - pp.x) > 8.0 || abs(sp.y - pp.y) > 14.0;
      let base = select(vec3f(0.86, 0.96, 1.08), vec3f(0.38, 0.50, 0.66), edge);
      col = base * 0.20;
    }
    return vec4f(col, 1.0);
  }
  let alb = textureLoad(t0, pi, 0).rgb;
  let here = occ_at(sp);
  let facing = vec2f(u.facing_x, u.facing_y);
  let fc = pp + facing * u.flash_offset;
  let fscale = flash_scale(u.flash_mode, u.time);
  let beam = flashlight_beam(sp, vis);
  let emit_near = bloom_emission(sp) * vis;
  let pdist = length(sp - pp);
  let lum = dot(rad.rgb * vis * u.radiance_gain, vec3f(0.2126, 0.7152, 0.0722));
  let dark = 1.0 - smooth01(lum / 0.18);
  let pr = max(u.personal_radius, 1.0);
  let personal = smooth01((pr - pdist) / (pr * 0.8)) * vis * dark;
  let ambient = vec3f(u.ambient_r, u.ambient_g, u.ambient_b) * vis;
  var col = alb * (ambient + rad.rgb * vis * u.radiance_gain
                   + vec3f(0.26, 0.30, 0.38) * personal * u.personal_gain
                   + emit_near * u.emit_near_gain
                   + vec3f(u.beam_r, u.beam_g, u.beam_b) * beam * u.beam_gain);
  var em = select(vec3f(0.0), here.gba, here.r < 0.5);
  let dfc = length(sp - fc);
  if (dfc < u.flash_radius) {
    em += vec3f(u.beam_r, u.beam_g, u.beam_b) * (1.0 - dfc / max(u.flash_radius, 0.001)) * fscale;
  }
  col += em * vis * u.core_gain;
  if (abs(sp.x - pp.x) <= 11.0 && abs(sp.y - pp.y) <= 17.0) {
    let edge = abs(sp.x - pp.x) > 8.0 || abs(sp.y - pp.y) > 14.0;
    let recv = 0.20 + rad.rgb * vis * u.radiance_gain
             + vec3f(u.beam_r, u.beam_g, u.beam_b) * beam * u.beam_gain * 0.7;
    let base = select(vec3f(0.86, 0.96, 1.08), vec3f(0.38, 0.50, 0.66), edge);
    col = base * clamp(recv, vec3f(0.20), vec3f(1.8));
  }
  return vec4f(col, 1.0);
}
