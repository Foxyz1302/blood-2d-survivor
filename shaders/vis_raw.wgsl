// vis_raw.wgsl -- viewer visibility mask (tile-exact finite-radius circle emitter).
// For every open mask texel: analytic fraction of the radius-22 emitter circle
// visible through 32 px solid tiles. No sampling / no ray bands: the cone from
// the pixel to the emitter is intersected with the solid tiles in front of it
// (candidate tiles come from the centre tile-DDA and its 1-ring), blocked slope
// intervals are merged, and the exact disc area CDF gives the visible fraction.
// Solid texels use the clean baseline wall-block DDA (no per-pixel wall teeth).
// t0 = occ (slot 1, R = occluder), u = Params, outImg = raw mask (slot 6).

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
@group(0) @binding(3) var<uniform> u: Params;
@group(0) @binding(4) var outImg: texture_storage_2d<rgba16float, write>;

const MASK_MAX: f32 = 640.0;
// Emitter ellipse semi-axes (scene px), inscribed in the 22x34 player box
// (half extents 11x17) so it never overlaps a solid tile.
const EMIT_A: f32 = 22.0;
const EMIT_B: f32 = 22.0;
const INV_A: f32 = 1.0 / 22.0;
const INV_B: f32 = 1.0 / 22.0;
const PI_F: f32 = 3.14159265358979;
const MAX_IV: i32 = 8;

fn mask_dims() -> vec2i {
  let od = vec2f(f32(max(u.out_w, 1u)), f32(max(u.out_h, 1u)));
  let sc = min(1.0, MASK_MAX / max(od.x, od.y));
  return vec2i(max(i32(round(od.x * sc)), 1), max(i32(round(od.y * sc)), 1));
}

fn tile_solid(tx: i32, ty: i32) -> bool {
  let maxx = max(i32(u.scene_w) / 32 - 1, 0);
  let maxy = max(i32(u.scene_h) / 32 - 1, 0);
  let cx = clamp(tx, 0, maxx);
  let cy = clamp(ty, 0, maxy);
  return textureLoad(t0, vec2i(cx * 32 + 16, cy * 32 + 16), 0).r > 0.5;
}

// Area fraction of the unit disc on the "below" side of the line through the
// external point (-d,0) with slope t: F(t) = H(t*d / sqrt(1+t*t)).
fn frac_cdf(t: f32, d: f32) -> f32 {
  let x = clamp(t * d * inverseSqrt(1.0 + t * t), -1.0, 1.0);
  return 0.5 + (asin(x) + x * sqrt(max(1.0 - x * x, 0.0))) / PI_F;
}

// Returns (lo, hi, ok): blocked emitter-space slope interval for one solid tile,
// or ok=0 when the tile does not block any part of the emitter cone.
fn candidate_interval(px: vec2f, c: vec2f, q: vec2f, e: vec2f, f: vec2f, tc: f32,
                      txi: i32, tyi: i32) -> vec3f {
  let maxx = max(i32(u.scene_w) / 32 - 1, 0);
  let maxy = max(i32(u.scene_h) / 32 - 1, 0);
  if (txi < 0 || tyi < 0 || txi > maxx || tyi > maxy) { return vec3f(0.0, 0.0, 0.0); }
  if (!tile_solid(txi, tyi)) { return vec3f(0.0, 0.0, 0.0); }
  let x0 = f32(txi) * 32.0;
  let y0 = f32(tyi) * 32.0;
  let x1 = x0 + 32.0;
  let y1 = y0 + 32.0;
  // Tile corners relative to Q in emitter-normalized space (unit circle).
  let c0 = vec2f((x0 - c.x) * INV_A - q.x, (y0 - c.y) * INV_B - q.y);
  let c1 = vec2f((x1 - c.x) * INV_A - q.x, (y0 - c.y) * INV_B - q.y);
  let c2 = vec2f((x1 - c.x) * INV_A - q.x, (y1 - c.y) * INV_B - q.y);
  let c3 = vec2f((x0 - c.x) * INV_A - q.x, (y1 - c.y) * INV_B - q.y);
  let u0 = dot(c0, e); let w0 = dot(c0, f);
  let u1 = dot(c1, e); let w1 = dot(c1, f);
  let u2 = dot(c2, e); let w2 = dot(c2, f);
  let u3 = dot(c3, e); let w3 = dot(c3, f);
  var ilo: f32 = 1e30;
  var ihi: f32 = -1e30;
  if (u0 > 1e-6) { let t = w0 / u0; ilo = min(ilo, t); ihi = max(ihi, t); }
  if (u1 > 1e-6) { let t = w1 / u1; ilo = min(ilo, t); ihi = max(ihi, t); }
  if (u2 > 1e-6) { let t = w2 / u2; ilo = min(ilo, t); ihi = max(ihi, t); }
  if (u3 > 1e-6) { let t = w3 / u3; ilo = min(ilo, t); ihi = max(ihi, t); }
  if ((u0 <= 0.0 && u1 > 0.0) || (u0 > 0.0 && u1 <= 0.0)) {
    let s = (0.0 - u0) / (u1 - u0);
    let wc = w0 + (w1 - w0) * s;
    if (wc > 0.0) { ihi = 1e30; } else { ilo = -1e30; }
  }
  if ((u1 <= 0.0 && u2 > 0.0) || (u1 > 0.0 && u2 <= 0.0)) {
    let s = (0.0 - u1) / (u2 - u1);
    let wc = w1 + (w2 - w1) * s;
    if (wc > 0.0) { ihi = 1e30; } else { ilo = -1e30; }
  }
  if ((u2 <= 0.0 && u3 > 0.0) || (u2 > 0.0 && u3 <= 0.0)) {
    let s = (0.0 - u2) / (u3 - u2);
    let wc = w2 + (w3 - w2) * s;
    if (wc > 0.0) { ihi = 1e30; } else { ilo = -1e30; }
  }
  if ((u3 <= 0.0 && u0 > 0.0) || (u3 > 0.0 && u0 <= 0.0)) {
    let s = (0.0 - u3) / (u0 - u3);
    let wc = w3 + (w0 - w3) * s;
    if (wc > 0.0) { ihi = 1e30; } else { ilo = -1e30; }
  }
  let lo = max(ilo, -tc);
  let hi = min(ihi, tc);
  if (!(lo < hi - 1e-7)) { return vec3f(0.0, 0.0, 0.0); }
  // Representative ray in the overlap: is the tile closer than the emitter?
  let tm = 0.5 * (lo + hi);
  let dn = e + f * tm;
  let dw = vec2f(dn.x * EMIT_A, dn.y * EMIT_B);
  var tmin: f32 = -1e30;
  var tmax: f32 = 1e30;
  var hit = true;
  if (abs(dw.x) > 1e-9) {
    let ta = (x0 - px.x) / dw.x;
    let tb = (x1 - px.x) / dw.x;
    tmin = max(tmin, min(ta, tb));
    tmax = min(tmax, max(ta, tb));
  } else if (px.x < x0 || px.x > x1) {
    hit = false;
  }
  if (abs(dw.y) > 1e-9) {
    let ta = (y0 - px.y) / dw.y;
    let tb = (y1 - px.y) / dw.y;
    tmin = max(tmin, min(ta, tb));
    tmax = min(tmax, max(ta, tb));
  } else if (px.y < y0 || px.y > y1) {
    hit = false;
  }
  if (!hit || tmin > tmax) { return vec3f(0.0, 0.0, 0.0); }
  // Near intersection with the emitter ellipse (unit circle in normalized space).
  let qa = dot(dn, dn);
  let qb = 2.0 * dot(q, dn);
  let qc = dot(q, q) - 1.0;
  let qd = max(qb * qb - 4.0 * qa * qc, 0.0);
  let te = (-qb - sqrt(qd)) / (2.0 * qa);
  if (tmin < te - 1e-4) { return vec3f(lo, hi, 1.0); }
  return vec3f(0.0, 0.0, 0.0);
}

fn visibility_at(px: vec2f) -> f32 {
  let c = vec2f(u.player_x, u.player_y);
  let rel = px - c;
  // Inside the player's own open box every emitter point is visible.
  if (abs(rel.x) <= 11.0 && abs(rel.y) <= 17.0) { return 1.0; }
  let q = vec2f(rel.x * INV_A, rel.y * INV_B);
  let d = length(q);
  if (d <= 1.0) { return 1.0; }
  let e = -q / d;
  let f = vec2f(-e.y, e.x);
  let tc = inverseSqrt(max(d * d - 1.0, 1e-9));
  let pw = px;
  let dirw = c - pw;
  let distw = length(dirw);
  if (distw < 1e-4) { return 1.0; }
  let uw = dirw / distw;
  var tx = i32(floor(pw.x / 32.0));
  var ty = i32(floor(pw.y / 32.0));
  let stepx = select(-1, 1, uw.x > 0.0);
  let stepy = select(-1, 1, uw.y > 0.0);
  var tmaxx: f32 = 1e30;
  var tmaxy: f32 = 1e30;
  if (uw.x > 1e-7) { tmaxx = (f32(tx + 1) * 32.0 - pw.x) / uw.x; }
  else if (uw.x < -1e-7) { tmaxx = (f32(tx) * 32.0 - pw.x) / uw.x; }
  if (uw.y > 1e-7) { tmaxy = (f32(ty + 1) * 32.0 - pw.y) / uw.y; }
  else if (uw.y < -1e-7) { tmaxy = (f32(ty) * 32.0 - pw.y) / uw.y; }
  let tdeltax = select(1e30, 32.0 / abs(uw.x), abs(uw.x) > 1e-7);
  let tdeltay = select(1e30, 32.0 / abs(uw.y), abs(uw.y) > 1e-7);

  var iv_lo: array<f32, MAX_IV>;
  var iv_hi: array<f32, MAX_IV>;
  var iv_n: i32 = 0;

  var pass_first = true;
  var last_x = true;
  var steps: i32 = 0;
  loop {
    var cand_n: i32 = 3;
    if (pass_first) { cand_n = 9; }
    for (var ci: i32 = 0; ci < cand_n; ci += 1) {
      var ctxi: i32;
      var ctyi: i32;
      if (pass_first) {
        ctxi = tx + (ci % 3) - 1;
        ctyi = ty + (ci / 3) - 1;
      } else if (last_x) {
        ctxi = tx + stepx;
        ctyi = ty + ci - 1;
      } else {
        ctxi = tx + ci - 1;
        ctyi = ty + stepy;
      }
      let res = candidate_interval(pw, c, q, e, f, tc, ctxi, ctyi);
      if (res.z > 0.5) {
        var nl = res.x;
        var nh = res.y;
        var pos: i32 = 0;
        while (pos < iv_n && iv_hi[pos] < nl) { pos += 1; }
        while (pos < iv_n && iv_lo[pos] <= nh) {
          nl = min(nl, iv_lo[pos]);
          nh = max(nh, iv_hi[pos]);
          var k: i32 = pos;
          loop {
            if (k + 1 >= iv_n) { break; }
            iv_lo[k] = iv_lo[k + 1];
            iv_hi[k] = iv_hi[k + 1];
            k += 1;
          }
          iv_n -= 1;
        }
        if (iv_n < MAX_IV) {
          var k2: i32 = iv_n;
          loop {
            if (k2 <= pos) { break; }
            iv_lo[k2] = iv_lo[k2 - 1];
            iv_hi[k2] = iv_hi[k2 - 1];
            k2 -= 1;
          }
          iv_lo[pos] = nl;
          iv_hi[pos] = nh;
          iv_n += 1;
        } else {
          var mn = nl;
          var mx = nh;
          for (var q2: i32 = 0; q2 < iv_n; q2 += 1) {
            mn = min(mn, iv_lo[q2]);
            mx = max(mx, iv_hi[q2]);
          }
          iv_n = 1;
          iv_lo[0] = mn;
          iv_hi[0] = mx;
        }
      }
    }
    pass_first = false;
    var t_adv: f32 = 0.0;
    if (tmaxx < tmaxy) {
      t_adv = tmaxx;
      tmaxx += tdeltax;
      tx += stepx;
      last_x = true;
    } else {
      t_adv = tmaxy;
      tmaxy += tdeltay;
      ty += stepy;
      last_x = false;
    }
    if (t_adv >= distw) { break; }
    steps += 1;
    if (steps > 128) { break; }
  }

  var blocked: f32 = 0.0;
  for (var i: i32 = 0; i < iv_n; i += 1) {
    blocked += frac_cdf(iv_hi[i], d) - frac_cdf(iv_lo[i], d);
  }
  return clamp(1.0 - blocked, 0.0, 1.0);
}

fn smooth01(t: f32) -> f32 {
  let x = clamp(t, 0.0, 1.0);
  return x * x * (3.0 - 2.0 * x);
}

// Solid wall texels: clean baseline tile-DDA (whole wall block where the ray
// first enters the wall), avoiding per-pixel shadow teeth inside wall rows.
fn solid_visibility(px: vec2f) -> f32 {
  let pp = vec2f(u.player_x, u.player_y);
  let d = px - pp;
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
      if (n > 256) { break; }
    }
  }
  if (first_entry < 0.0) { return 1.0; }
  let behind = dist - first_entry - max(u.wall_depth, 0.0);
  return 1.0 - smooth01(behind / max(u.wall_fade, 1.0));
}

@compute @workgroup_size(8, 8)
fn cs(@builtin(global_invocation_id) id: vec3u) {
  let md = mask_dims();
  if (i32(id.x) >= md.x || i32(id.y) >= md.y) { return; }
  let uv = (vec2f(id.xy) + vec2f(0.5)) / vec2f(f32(md.x), f32(md.y));
  let sp = vec2f(u.view_x, u.view_y) + uv * vec2f(u.view_w, u.view_h);
  let tx = i32(floor(sp.x / 32.0));
  let ty = i32(floor(sp.y / 32.0));
  let vis = select(visibility_at(sp), solid_visibility(sp), tile_solid(tx, ty));
  textureStore(outImg, vec2i(i32(id.x), i32(id.y)), vec4f(vis, 1.0, 0.0, 1.0));
}
