// vis_blur.wgsl -- separable normalized 9-tap Gaussian blur of the visibility
// mask + final wall-block fill.
// Pass modes (set by passes_core before each dispatch):
//   reserved0 > 0.5: horizontal blur  raw slot6 (t0) -> slot8 (outImg)
//   reserved1 <= 0.5 and reserved0 <= 0.5: vertical blur slot8 (t0) -> slot7 (outImg)
//   reserved1 > 0.5: combine: t0 = occ slot1, t3 (binding 5) = blurred slot7,
//                    outImg = final mask slot6 (open = blurred vis, solid =
//                    whole-tile wall visibility from visible open neighbours).
// Channel layout: R = visibility, G = open-pixel coverage (0 on solid texels),
// so the blur never mixes solid texels into adjacent open pixels.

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
@group(0) @binding(5) var t3: texture_2d<f32>;

const MASK_MAX: f32 = 640.0;
const KW = array<f32, 9>(1.0, 8.0, 28.0, 56.0, 70.0, 56.0, 28.0, 8.0, 1.0);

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

fn mask_sample(uv: vec2f) -> f32 {
  let md = mask_dims();
  let mdf = vec2f(f32(md.x), f32(md.y));
  let f = clamp(uv, vec2f(0.0), vec2f(1.0)) * mdf - vec2f(0.5);
  let fl = floor(f);
  let lo = vec2i(i32(fl.x), i32(fl.y));
  let fr = f - fl;
  let mx = md - vec2i(1, 1);
  let c00 = clamp(lo, vec2i(0, 0), mx);
  let c10 = clamp(lo + vec2i(1, 0), vec2i(0, 0), mx);
  let c01 = clamp(lo + vec2i(0, 1), vec2i(0, 0), mx);
  let c11 = clamp(lo + vec2i(1, 1), vec2i(0, 0), mx);
  let v00 = textureLoad(t3, c00, 0).r;
  let v10 = textureLoad(t3, c10, 0).r;
  let v01 = textureLoad(t3, c01, 0).r;
  let v11 = textureLoad(t3, c11, 0).r;
  let a = mix(v00, v10, fr.x);
  let b = mix(v01, v11, fr.x);
  return clamp(mix(a, b, fr.y), 0.0, 1.0);
}

@compute @workgroup_size(8, 8)
fn cs(@builtin(global_invocation_id) id: vec3u) {
  let md = mask_dims();
  let x = i32(id.x);
  let y = i32(id.y);
  if (x >= md.x || y >= md.y) { return; }
  let here = vec2i(x, y);
  let uv = (vec2f(f32(x), f32(y)) + vec2f(0.5)) / vec2f(f32(md.x), f32(md.y));
  let sp = vec2f(u.view_x, u.view_y) + uv * vec2f(u.view_w, u.view_h);
  let tx = i32(floor(sp.x / 32.0));
  let ty = i32(floor(sp.y / 32.0));

  if (u.reserved1 > 0.5) {
    // Combine pass: open texels keep the blurred visibility; solid texels get a
    // whole-tile wall visibility = max blurred visibility at open neighbour tile
    // centres (8-neighbourhood, so outer wall corners complete the block ring).
    var val: f32 = 0.0;
    if (!tile_solid(tx, ty)) {
      val = clamp(textureLoad(t3, here, 0).r, 0.0, 1.0);
    } else {
      let maxx = max(i32(u.scene_w) / 32 - 1, 0);
      let maxy = max(i32(u.scene_h) / 32 - 1, 0);
      let vsz = vec2f(max(u.view_w, 1.0), max(u.view_h, 1.0));
      let vpos = vec2f(u.view_x, u.view_y);
      for (var j: i32 = -1; j <= 1; j += 1) {
        for (var i: i32 = -1; i <= 1; i += 1) {
          if (i == 0 && j == 0) { continue; }
          let nx = tx + i;
          let ny = ty + j;
          if (nx < 0 || ny < 0 || nx > maxx || ny > maxy) { continue; }
          if (tile_solid(nx, ny)) { continue; }
          let center = vec2f(f32(nx) * 32.0 + 16.0, f32(ny) * 32.0 + 16.0);
          val = max(val, mask_sample((center - vpos) / vsz));
        }
      }
    }
    textureStore(outImg, here, vec4f(val, 0.0, 0.0, 1.0));
    return;
  }

  let horiz = u.reserved0 > 0.5;
  let mx = md - vec2i(1, 1);
  var sum_rg: f32 = 0.0;
  var sum_g: f32 = 0.0;
  for (var k: i32 = -4; k <= 4; k += 1) {
    let q = clamp(here + vec2i(select(0, k, horiz), select(k, 0, horiz)), vec2i(0, 0), mx);
    let s = textureLoad(t0, q, 0);
    let wgt = KW[k + 4] * 0.00390625;
    sum_rg += wgt * s.r * s.g;
    sum_g += wgt * s.g;
  }
  var r: f32 = 0.0;
  if (sum_g > 1e-4) { r = sum_rg / sum_g; }
  textureStore(outImg, here, vec4f(clamp(r, 0.0, 1.0), sum_g, 0.0, 1.0));
}
