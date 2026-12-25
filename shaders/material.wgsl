// material.wgsl -- build the world-grid material map every frame.
// One texel per light cell: RGB = area-averaged emission density scaled by
// cell size (resolution independent transport), A = transmission (1 open,
// 0 solid, player_gain inside the player AABB).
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
@group(0) @binding(3) var<uniform> u: Params;
@group(0) @binding(4) var outImg: texture_storage_2d<rgba16float, write>;

@compute @workgroup_size(8, 8)
fn cs(@builtin(global_invocation_id) id: vec3u) {
  let lx = i32(id.x);
  let ly = i32(id.y);
  let lw = max(i32(u.light_w), 1);
  let lh = max(i32(u.light_h), 1);
  if (lx >= lw || ly >= lh) { return; }
  let maxc = vec2i(max(i32(u.scene_w) - 1, 0), max(i32(u.scene_h) - 1, 0));
  let cw = f32(u.scene_w) / f32(lw);
  let ch = f32(u.scene_h) / f32(lh);
  let x0 = f32(lx) * cw;
  let y0 = f32(ly) * ch;
  let center = clamp(vec2i(i32(floor(x0 + cw * 0.5)), i32(floor(y0 + ch * 0.5))), vec2i(0), maxc);
  let solid = textureLoad(t0, center, 0).r > 0.5;
  if (solid) {
    textureStore(outImg, vec2i(lx, ly), vec4f(0.0, 0.0, 0.0, 0.0));
    return;
  }
  var sum = vec3f(0.0);
  for (var j = 0; j < 4; j++) {
    for (var i = 0; i < 4; i++) {
      let qx = x0 + (f32(i) + 0.5) * cw * 0.25;
      let qy = y0 + (f32(j) + 0.5) * ch * 0.25;
      let c = clamp(vec2i(i32(floor(qx)), i32(floor(qy))), vec2i(0), maxc);
      let o = textureLoad(t0, c, 0);
      if (o.r < 0.5) { sum += o.gba; }
    }
  }
  let density = sum * (1.0 / 16.0);
  let cell_scale = 0.5 * (cw + ch) / 8.0 * 1.5;
  var em = density * cell_scale;
  var trans: f32 = 1.0;
  let sx = (f32(lx) + 0.5) * f32(u.scene_w) / f32(max(u.light_w, 1u));
  let sy = (f32(ly) + 0.5) * f32(u.scene_h) / f32(max(u.light_h, 1u));
  let gain = clamp(u.player_gain, 0.0, 1.0);
  if (abs(sx - u.player_x) <= 11.0 && abs(sy - u.player_y) <= 17.0) {
    em *= gain;
    trans = gain;
  }
  textureStore(outImg, vec2i(lx, ly), vec4f(em, trans));
}
