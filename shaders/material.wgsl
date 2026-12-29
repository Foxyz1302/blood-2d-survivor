// material.wgsl -- build the world-grid material map every frame.
// One texel per light cell: RGB = area-averaged emission density scaled by
// cell size (resolution independent transport), A = transmission (1 open,
// 0 solid, player_gain inside the rotated player capsule).
// t0 = occ/emissive, t1 = albedo, t3 = previous frame's display radiance.
// Solid cells carry albedo-weighted temporal bounce re-emission; open cells
// carry lamp emission only. The directional flashlight is analytic direct
// light in vis_raw.wgsl / composite.wgsl, never injected into the sweep.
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
@group(0) @binding(1) var t1: texture_2d<f32>;
@group(0) @binding(3) var<uniform> u: Params;
@group(0) @binding(4) var outImg: texture_storage_2d<rgba16float, write>;
@group(0) @binding(5) var t3: texture_2d<f32>;

fn smooth01(t: f32) -> f32 {
  let x = clamp(t, 0.0, 1.0);
  return x * x * (3.0 - 2.0 * x);
}

fn tile_solid(tx: i32, ty: i32) -> bool {
  let cols = i32(u.scene_w) / 32;
  let rows = i32(u.scene_h) / 32;
  if (tx < 0 || ty < 0 || tx >= cols || ty >= rows) { return true; }
  let p = vec2i(tx * 32 + 16, ty * 32 + 16);
  return textureLoad(t0, p, 0).r > 0.5;
}

@compute @workgroup_size(8, 8)
fn cs(@builtin(global_invocation_id) id: vec3u) {
  let lx = i32(id.x);
  let ly = i32(id.y);
  let lw = max(i32(u.light_w), 1);
  let lh = max(i32(u.light_h), 1);
  if (lx >= lw || ly >= lh) { return; }
  let maxc = vec2i(max(i32(u.scene_w) - 1, 0), max(i32(u.scene_h) - 1, 0));
  let maxlc = vec2i(lw - 1, lh - 1);
  let cw = f32(u.scene_w) / f32(lw);
  let ch = f32(u.scene_h) / f32(lh);
  let x0 = f32(lx) * cw;
  let y0 = f32(ly) * ch;
  let center = clamp(vec2i(i32(floor(x0 + cw * 0.5)), i32(floor(y0 + ch * 0.5))), vec2i(0), maxc);
  let solid = textureLoad(t0, center, 0).r > 0.5;
  if (solid) {
    let alb = textureLoad(t1, center, 0).rgb;
    let gain = clamp(u.bounce_gain, 0.0, 0.6);
    if (gain <= 0.0) {
      textureStore(outImg, vec2i(lx, ly), vec4f(0.0, 0.0, 0.0, 0.0));
      return;
    }
    var ext = vec3f(0.0);
    var dirs = array<vec2i, 4>(vec2i(-1, 0), vec2i(1, 0), vec2i(0, -1), vec2i(0, 1));
    for (var k = 0; k < 4; k++) {
      let np = clamp(vec2i(lx, ly) + dirs[k], vec2i(0), maxlc);
      let nc = clamp(vec2i(i32(floor((f32(np.x) + 0.5) * cw)), i32(floor((f32(np.y) + 0.5) * ch))), vec2i(0), maxc);
      let open = select(0.0, 1.0, textureLoad(t0, nc, 0).r < 0.5);
      ext += textureLoad(t3, np, 0).rgb * open;
    }
    let escale = max(u.emission_scale, 0.001);
    let bounce_em = alb * ext * (0.8 * gain / escale);
    textureStore(outImg, vec2i(lx, ly), vec4f(bounce_em, 0.0));
    return;
  }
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
  var em = density * cell_scale;
  let gain = clamp(u.player_gain, 0.0, 1.0);
  let pc = u.reserved5;
  let ps = u.reserved6;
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
  let absorb = mix(1.0, gain, frac);
  em *= absorb;
  textureStore(outImg, vec2i(lx, ly), vec4f(em, absorb));
}
