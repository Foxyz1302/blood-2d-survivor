// vis_blur.wgsl -- mask passes: separable 17-tap Gaussian blur (sigma 4 mask px)
// for smooth edges, plus max-dilation passes (reserved1>0.5) to widen visibility
// by a radius around the baseline DDA field (finite-radius vision without exact
// emitter cone shadows). reserved0>0.5 horizontal else vertical.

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

const MASK_MAX: f32 = 1280.0;
const KW = array<f32, 17>(0.01396019, 0.02230832, 0.03348875, 0.04722671, 0.06256523, 0.07786368, 0.09103187, 0.09997895, 0.10315262, 0.09997895, 0.09103187, 0.07786368, 0.06256523, 0.04722671, 0.03348875, 0.02230832, 0.01396019);

fn mask_dims() -> vec2i {
  let od = vec2f(f32(max(u.out_w, 1u)), f32(max(u.out_h, 1u)));
  let sc = min(1.0, MASK_MAX / max(od.x, od.y));
  return vec2i(max(i32(round(od.x * sc)), 1), max(i32(round(od.y * sc)), 1));
}

@compute @workgroup_size(8, 8)
fn cs(@builtin(global_invocation_id) id: vec3u) {
  let md = mask_dims();
  let x = i32(id.x);
  let y = i32(id.y);
  if (x >= md.x || y >= md.y) { return; }
  let here = vec2i(x, y);
  let horiz = u.reserved0 > 0.5;
  let beam = textureLoad(t0, here, 0).b;
  let mx = md - vec2i(1, 1);
  if (u.reserved1 > 0.5) {
    var m: f32 = 0.0;
    for (var k: i32 = -2; k <= 2; k += 1) {
      let q = clamp(here + vec2i(select(0, k, horiz), select(k, 0, horiz)), vec2i(0, 0), mx);
      m = max(m, textureLoad(t0, q, 0).r);
    }
    textureStore(outImg, here, vec4f(m, 1.0, beam, 1.0));
    return;
  }
  var sum: f32 = 0.0;
  for (var k: i32 = -3; k <= 3; k += 1) {
    let q = clamp(here + vec2i(select(0, k, horiz), select(k, 0, horiz)), vec2i(0, 0), mx);
    sum += KW[k + 8] * textureLoad(t0, q, 0).r;
  }
  textureStore(outImg, here, vec4f(clamp(sum / 0.62560, 0.0, 1.0), 1.0, beam, 1.0));
}
