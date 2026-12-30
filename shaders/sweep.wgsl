// sweep.wgsl -- Radiance Sweeping compute pass (K sequential steps per dispatch).
// Layout: t0 = previous sweep state, t1 = per-frame material grid (RGB =
// cell emission density, A = transmission with player absorption), u =
// 256-byte Params, outImg = current sweep state. Cells are world-anchored
// (light_w x light_h covers the scene).
// Each workgroup owns a strip of R rows plus K halo rows in the diagonal-shift
// direction and advances K steps in workgroup shared memory, keeping exact
// f16 state rounding at every step. Only the final step's state is written to
// outImg; every step's saved bin average is written to outImg as well, so
// project.wgsl selects saved averages by chunk parity (step / K).
// State texture: width = max(light_w, light_h), height = state_rows +
// bins*light_h where state_rows = bins*(dirs_per_bin+1). Saved bin averages
// live at (pixel.x, state_rows + bin*light_h + pixel.y).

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

var<private> shift = array<i32, 8>(1, -1, -1, 1, -1, 1, 1, -1);

const PI: f32 = 3.14159265;
const CHUNK_STEPS: u32 = 4u;
const OWNED_ROWS: u32 = 11u;
const STRIP_ROWS: u32 = 15u;
const LANES: u32 = 17u;

var<workgroup> state_a: array<vec4f, 255>;
var<workgroup> state_b: array<vec4f, 255>;

fn rd_state(buf: u32, sy: i32, lane: i32) -> vec3f {
  let idx = sy * i32(LANES) + lane;
  if (buf == 0u) { return state_a[idx].rgb; }
  return state_b[idx].rgb;
}

fn wr_state(buf: u32, sy: i32, lane: i32, v: vec3f) {
  let idx = sy * i32(LANES) + lane;
  if (buf == 0u) { state_a[idx] = vec4f(v, 1.0); }
  else { state_b[idx] = vec4f(v, 1.0); }
}

fn round_f16(v: f32) -> f32 {
  let x = bitcast<u32>(v);
  let sign = x & 0x80000000u;
  let e = (x >> 23u) & 0xffu;
  let m = x & 0x7fffffu;
  if (e == 0xffu) { return v; }
  var ei = i32(e) - 127;
  if (ei > 15) { return bitcast<f32>(sign | 0x7f800000u); }
  if (ei >= -14) {
    var nm = m >> 13u;
    let rem = m & 0x1fffu;
    if (rem > 0x1000u || (rem == 0x1000u && (nm & 1u) == 1u)) {
      nm += 1u;
      if (nm == 0x400u) { nm = 0u; ei += 1; }
    }
    if (ei > 15) { return bitcast<f32>(sign | 0x7f800000u); }
    return bitcast<f32>(sign | (u32(ei + 127) << 23u) | (nm << 13u));
  }

  return select(0.0, -0.0, sign != 0u);
}

fn round_f16_3(v: vec3f) -> vec3f {
  return vec3f(round_f16(v.x), round_f16(v.y), round_f16(v.z));
}

fn bin_position(i: f32) -> f32 {
  let n = max(f32(u.dirs_per_bin), 1.0);
  return 0.5 - 0.5 * cos(PI * clamp(i / n, 0.0, 1.0));
}

fn slope_at(i: i32) -> f32 {
  let mid = bin_position(f32(i) + 0.5);
  return tan(mid * PI * 0.25);
}

fn weight_at(i: i32) -> f32 {
  return bin_position(f32(i) + 1.0) - bin_position(f32(i));
}

fn material_at(p: vec2i) -> vec4f {
  let maxc = vec2i(i32(max(u.light_w, 1u)), i32(max(u.light_h, 1u))) - vec2i(1);
  let m = textureLoad(t1, clamp(p, vec2i(0), maxc), 0);
  return vec4f(m.rgb * u.emission_scale, m.a);
}

fn is_vertical(bin: i32) -> bool {
  let half = i32(u.bins) / 2;
  if (half <= 0) { return false; }
  return (bin % half) >= (half / 2);
}

fn is_reverse(bin: i32) -> bool {
  return bin >= i32(u.bins) / 2;
}

fn row_extent(bin: i32) -> i32 {
  return select(i32(u.light_h), i32(u.light_w), is_vertical(bin));
}

fn sweep_extent(bin: i32) -> i32 {
  return select(i32(u.light_w), i32(u.light_h), is_vertical(bin));
}

fn sweep_pixel(row: i32, bin: i32, step: i32) -> vec2i {
  let reverse = is_reverse(bin);
  let vertical = is_vertical(bin);
  let coord = select(step, sweep_extent(bin) - 1 - step, reverse);
  let p = vec2i(coord, row);
  return select(p, p.yx, vertical);
}

fn incoming_shared(buf: u32, sy: i32, row: i32, bin: i32, dir: i32, slope: f32, shift_dir: i32, decay: f32, extent: i32) -> vec3f {
  let straight = rd_state(buf, sy, dir);
  let dr = row + shift_dir;
  var diagonal = vec3f(0.0);
  if (dr >= 0 && dr < extent) {
    diagonal = rd_state(buf, sy + shift_dir, dir);
  }
  return mix(straight, diagonal, slope) * decay;
}

fn filter_shared(buf: u32, sy: i32, row: i32, bin: i32, dir: i32, shift_dir: i32, decay: f32, extent: i32) -> vec3f {
  let dpb = i32(u.dirs_per_bin);
  let prev_dir = max(0, dir - 1);
  let next_dir = min(dpb - 1, dir + 1);
  let center = incoming_shared(buf, sy, row, bin, dir, slope_at(dir), shift_dir, decay, extent);
  let left = 0.25 * 0.5 * (weight_at(dir) + weight_at(prev_dir)) * f32(dpb);
  let right = 0.25 * 0.5 * (weight_at(dir) + weight_at(next_dir)) * f32(dpb);
  let before = incoming_shared(buf, sy, row, bin, prev_dir, slope_at(prev_dir), shift_dir, decay, extent);
  let after = incoming_shared(buf, sy, row, bin, next_dir, slope_at(next_dir), shift_dir, decay, extent);
  let blurred = center + left * (before - center) + right * (after - center);
  return mix(center, blurred, u.filter_strength);
}

fn bin_average_shared(buf: u32, sy: i32, row: i32, bin: i32, shift_dir: i32, decay: f32, extent: i32) -> vec3f {
  var sum = vec3f(0.0);
  let dpb = i32(u.dirs_per_bin);
  for (var i = 0; i < dpb; i++) {
    sum += incoming_shared(buf, sy, row, bin, i, 0.5, shift_dir, decay, extent) * weight_at(i);
  }
  return sum;
}

@compute @workgroup_size(15, 17, 1)
fn cs(@builtin(local_invocation_id) lid: vec3u,
      @builtin(workgroup_id) wid: vec3u) {
  let sy = i32(lid.x);
  let lane = i32(lid.y);
  let rz = i32(wid.z);
  let bin = (rz / 2) * 4 + i32(u.bin_set) * 2 + (rz % 2);
  let dpb = i32(u.dirs_per_bin);
  let bins = i32(u.bins);
  let chunk = i32(u.step);
  let g0 = chunk * i32(CHUNK_STEPS);
  let sw_ext = sweep_extent(bin);
  if (bin >= bins || g0 >= sw_ext) { return; }
  let extent = row_extent(bin);
  let stride = dpb + 1;
  let state_rows = bins * stride;
  let shift_dir = shift[bin];
  let owned_start = i32(wid.x) * i32(OWNED_ROWS);
  let base_row = select(owned_start - i32(CHUNK_STEPS), owned_start, (shift_dir > 0));
  let row = base_row + sy;
  let in_row = row >= 0 && row < extent;
  let owned = select(sy >= i32(CHUNK_STEPS), sy < i32(OWNED_ROWS), (shift_dir > 0));
  let cell_px = f32(u.scene_w) / f32(max(u.light_w, 1u));
  let decay = max(0.0, 1.0 - u.light_atten * cell_px);
  let in_lane = lane <= dpb;

  if (in_lane && lane < dpb) {
    var init = vec3f(0.0);
    if (in_row) {
      if (g0 == 0) {
        init = round_f16_3(material_at(sweep_pixel(row, bin, 0)).rgb);
      } else {
        init = textureLoad(t0, vec2i(row, bin * stride + lane), 0).rgb;
      }
    }
    wr_state(0u, sy, lane, init);
  }
  workgroupBarrier();

  for (var j = 0; j < i32(CHUNK_STEPS); j++) {
    let s = g0 + j;
    if (s >= sw_ext) { break; }
    let src = u32(j & 1);
    let dst = 1u - src;
    let sy_min = select(0, j + 1, (shift_dir < 0));
    let sy_max = select(i32(OWNED_ROWS) + i32(CHUNK_STEPS) - 2 - j, i32(STRIP_ROWS) - 1, (shift_dir < 0));
    let compute = sy >= sy_min && sy <= sy_max;
    let pixel = sweep_pixel(row, bin, s);
    let saved_addr = vec2i(pixel.x, state_rows + bin * i32(u.light_h) + pixel.y);
    let final_step = (j == i32(CHUNK_STEPS) - 1) || (s + 1 >= sw_ext);

    if (in_lane) {
      if (lane == dpb) {
        var avg = vec3f(0.0);
        if (s > 0 && owned && in_row) {
          avg = round_f16_3(bin_average_shared(src, sy, row, bin, shift_dir, decay, extent));
        }
        if (owned && in_row) {
          textureStore(outImg, saved_addr, vec4f(avg, 1.0));
          if (final_step) {
            textureStore(outImg, vec2i(row, bin * stride + dpb), vec4f(avg, 1.0));
          }
        }
      } else {
        var out_val = vec3f(0.0);
        if (compute && in_row) {
          if (s == 0) {
            out_val = round_f16_3(material_at(pixel).rgb);
          } else {
            let here = material_at(pixel);
            let filt = filter_shared(src, sy, row, bin, lane, shift_dir, decay, extent);
            out_val = round_f16_3(here.rgb + here.a * filt);
          }
        }
        wr_state(dst, sy, lane, out_val);
        if (final_step && owned && in_row) {
          textureStore(outImg, vec2i(row, bin * stride + lane), vec4f(out_val, 1.0));
        }
      }
    }
    workgroupBarrier();
  }
}
