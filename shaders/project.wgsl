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
  bounce_gain: f32,
  beam_penumbra: f32,
  direct_beam_gain: f32,
  mask_aa_strength: f32,
  flash_bounce_gain: f32,
  player_cos: f32,
  player_sin: f32,
  prop_vision_mode: f32,
  reserved9: f32,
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
  wall_fade: f32,

};

@group(0) @binding(0) var t0: texture_2d<f32>;
@group(0) @binding(1) var t1: texture_2d<f32>;
@group(0) @binding(3) var<uniform> u: Params;
@group(0) @binding(4) var outImg: texture_storage_2d<rgba16float, write>;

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
    if (((step / 4) & 1) == 0) {
      c = textureLoad(t1, saved, 0);
    } else {
      c = textureLoad(t0, saved, 0);
    }
    sum += c.rgb;
  }
  let rad = sum / f32(max(bins, 1));
  textureStore(outImg, vec2i(lx, ly), vec4f(rad, 1.0));
}
