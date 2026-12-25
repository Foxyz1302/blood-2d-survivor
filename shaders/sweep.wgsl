// sweep.wgsl -- Radiance Sweeping compute pass (one dispatch per sweep step).
// Layout: t0 = previous sweep state, t1 = per-frame material grid (RGB =
// cell emission density, A = transmission with player absorption), u =
// 256-byte Params, outImg = current sweep state. Cells are world-anchored
// (light_w x light_h covers the scene).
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
@group(0) @binding(3) var<uniform> u: Params;
@group(0) @binding(4) var outImg: texture_storage_2d<rgba16float, write>;

var<private> shift = array<i32, 8>(1, -1, -1, 1, -1, 1, 1, -1);

const PI: f32 = 3.14159265;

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

fn read_diag(row: i32, bin: i32, dir: i32, stride: i32, extent: i32) -> vec3f {
  let dr = row + shift[bin];
  let ok = dr >= 0 && dr < extent;
  let rr = clamp(dr, 0, max(extent - 1, 0));
  let v = textureLoad(t0, vec2i(rr, bin * stride + dir), 0).rgb;
  return select(vec3f(0.0), v, ok);
}

fn incoming(row: i32, bin: i32, dir: i32, slope: f32, stride: i32, extent: i32) -> vec3f {
  let straight = textureLoad(t0, vec2i(row, bin * stride + dir), 0).rgb;
  let diagonal = read_diag(row, bin, dir, stride, extent);
  let cell_px = f32(u.scene_w) / f32(max(u.light_w, 1u));
  let decay = max(0.0, 1.0 - u.light_atten * cell_px);
  return mix(straight, diagonal, slope) * decay;
}

fn sample_direction(row: i32, bin: i32, dir: i32, stride: i32, extent: i32) -> vec3f {
  return incoming(row, bin, dir, slope_at(dir), stride, extent);
}

fn filter_direction(row: i32, bin: i32, dir: i32, stride: i32, extent: i32) -> vec3f {
  let dpb = i32(u.dirs_per_bin);
  let prev_dir = max(0, dir - 1);
  let next_dir = min(dpb - 1, dir + 1);
  let center = sample_direction(row, bin, dir, stride, extent);
  let left = 0.25 * 0.5 * (weight_at(dir) + weight_at(prev_dir)) * f32(dpb);
  let right = 0.25 * 0.5 * (weight_at(dir) + weight_at(next_dir)) * f32(dpb);
  let before = sample_direction(row, bin, prev_dir, stride, extent);
  let after = sample_direction(row, bin, next_dir, stride, extent);
  let blurred = center + left * (before - center) + right * (after - center);
  return mix(center, blurred, u.filter_strength);
}

fn bin_average(row: i32, bin: i32, step: i32, stride: i32, extent: i32) -> vec3f {
  var sum = vec3f(0.0);
  let dpb = i32(u.dirs_per_bin);
  for (var i = 0; i < dpb; i++) {
    sum += incoming(row, bin, i, 0.5, stride, extent) * weight_at(i);
  }
  return sum;
}

@compute @workgroup_size(64)
fn cs(@builtin(global_invocation_id) id: vec3u) {
  let row = i32(id.x);
  let dir = i32(id.y);
  let rz = i32(id.z);
  let bin = (rz / 2) * 4 + i32(u.bin_set) * 2 + (rz % 2);
  let step = i32(u.step);
  let dpb = i32(u.dirs_per_bin);
  let bins = i32(u.bins);
  if (bin >= bins || dir > dpb) { return; }
  let extent = row_extent(bin);
  if (row >= extent || step >= sweep_extent(bin)) { return; }
  let stride = dpb + 1;
  let addr = vec2i(row, bin * stride + dir);
  let pixel = sweep_pixel(row, bin, step);
  let state_rows = bins * stride;
  if (step == 0) {
    if (dir == dpb) {
      let z = vec4f(0.0, 0.0, 0.0, 1.0);
      textureStore(outImg, addr, z);
      let saved_y = state_rows + bin * i32(u.light_h) + pixel.y;
      textureStore(outImg, vec2i(pixel.x, saved_y), z);
    } else {
      let here = material_at(pixel);
      textureStore(outImg, addr, vec4f(here.rgb, 1.0));
    }
    return;
  }
  if (dir == dpb) {
    let avg = bin_average(row, bin, step, stride, extent);
    textureStore(outImg, addr, vec4f(avg, 1.0));
    let saved_y = state_rows + bin * i32(u.light_h) + pixel.y;
    textureStore(outImg, vec2i(pixel.x, saved_y), vec4f(avg, 1.0));
  } else {
    let here = material_at(pixel);
    let outgoing = here.rgb + here.a * filter_direction(row, bin, dir, stride, extent);
    textureStore(outImg, addr, vec4f(outgoing, 1.0));
  }
}
