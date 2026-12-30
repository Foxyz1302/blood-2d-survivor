/* gpu_exec.h -- generic frozen GPU executor (wgpu-native 29) for Blood Game V2.
 *
 * No scene knowledge lives in gpu_exec.c: dimensions, sweep parameters, light
 * parameters and LOS radii are caller-supplied bytes in the uniform blob.
 * WGSL lives in external WGSL files under shaders/, compiled by ge_shader().
 *
 * ---------------- Fixed bind group layout (group 0, all pipelines) ----------
 *   @binding(0) var t0: texture_2d<f32>            (sampled)
 *   @binding(1) var t1: texture_2d<f32>            (sampled)
 *   @binding(2) var t2: texture_2d<f32>            (sampled)
 *   @binding(3) var<uniform> u: Params             (256-byte uniform blob,
 *                                                   hasDynamicOffset = true)
 *   @binding(4) var outImg: texture_storage_2d<rgba16float, write>
 *                                                  (compute output; not visible
 *                                                   to fragment stage)
 *   @binding(5) var t3: texture_2d<f32>            (extra sampled texture;
 *                                                   compute + fragment)
 *   @binding(6) var t4: texture_2d<f32>            (extra sampled texture, e.g.
 *                                                   world normal map; compute +
 *                                                   fragment)
 *   @binding(7) var t5: texture_2d<f32>            (extra sampled texture, e.g.
 *                                                   light-direction field; compute
 *                                                   + fragment)
 *   @binding(8) var outAux: texture_storage_2d<rgba16float, write>
 *                                                  (second compute output; not
 *                                                   visible to fragment stage)
 *
 * ge_bind(ctx, slot, res, count): res is a flat array of slot indices,
 * res[i] is the resource bound at binding i (0..count-1; count <= 9):
 *   binding 0,1,2,4,5,6,7,8 -> texture slot (4 and 8 must be rgba16float
 *   storage textures); binding 3 -> buffer slot (uniform).
 * Missing entries are filled with safe defaults (1x1 textures / zero uniform).
 * The buffer bound at binding 3 is snapshotted (256 bytes) into an internal
 * uniform arena at every ge_dispatch()/ge_draw(), so callers may update the
 * uniform buffer with ge_upload_buf() between dispatches without flushing.
 *
 * ---------------- Uniform blob layout (256 bytes, little-endian) -----------
 * All fields are 4-byte scalars (u32/f32) laid out sequentially; no padding
 * gaps. Offsets:
 *   0   u32 scene_w            960   scene/albedo/occ width
 *   4   u32 scene_h            512   scene/albedo/occ height
 *   8   u32 light_w            480   sweep/radiance width
 *   12  u32 light_h            256   sweep/radiance height
 *   16  u32 bins               8     angular bins (<= 8)
 *   20  u32 dirs_per_bin       8     dirs per bin (<= 8; binStride = dirs+1)
 *   24  f32 filter_strength    0.07  directional neighbor filter blend
 *   28  f32 emission_scale     1.35  emissive multiplier (sweep + bloom)
 *   32  f32 time                    seconds, drives flashlight strobe
 *   36  u32 flash_mode             0 off, 1 full, 2 half (0.5), 3 strobe,
 *                                   other/1 full
 *   40  f32 player_x                player position (scene pixels)
 *   44  f32 player_y
 *   48  f32 facing_x                unit facing / cursor direction
 *   52  f32 facing_y
 *   56  f32 flash_offset       26   emitter offset along facing (scene px)
 *   60  f32 flash_radius       18   emitter radius around focal point
 *   64  f32 los_start          20   LOS raymarch skips first px from player
 *   68  f32 los_step           3    LOS raymarch sample spacing
 *   72  f32 los_far            380  ambient LOS outer radius
 *   76  f32 los_fade           200  ambient LOS fade width
 *   80  f32 beam_range         350  flashlight range
 *   84  f32 beam_fade          140  flashlight range fade width
 *   88  f32 cone_inner         0.8192 cos(35 deg), flashlight cone edge
 *   92  f32 cone_outer         0.9659 cos(15 deg), flashlight cone core
 *   96  f32 ambient_r          0.028 warm ambient
 *   100 f32 ambient_g          0.025
 *   104 f32 ambient_b          0.022
 *   108 f32 radiance_gain      0.9   swept radiance weight
 *   112 f32 emit_near_gain     0.35  bloom/near emission weight
 *   116 f32 beam_gain          4.0   flashlight beam weight
 *   120 f32 beam_r             0.95  flashlight tint
 *   124 f32 beam_g             1.00
 *   128 f32 beam_b             1.12
 *   132 f32 bloom_radius       36    emission bloom radius (scene px)
 *   136 f32 bloom_sigma        20    emission bloom Gaussian sigma (scene px)
 *   140 f32 beam_atten         0.002 flashlight distance attenuation
 *   144 f32 slope0 .. slope7   cosine-refined directional slopes
 *                               slope[i] = tan(mid_i * pi/4),
 *                               pos(i) = 0.5 - 0.5*cos(pi*i/dirs_per_bin),
 *                               mid_i = 0.5*(pos(i)+pos(i+1))
 *   176 f32 weight0 .. weight7 weight[i] = pos(i+1) - pos(i)
 *   208 u32 step               sweep column step (caller updates per dispatch)
 *   212 u32 frame              free caller frame counter (unused by shaders)
 *   216 u32 reserved[10]       zero
 * Total: 64 * 4 = 256 bytes. See UNIFORM.md for the pass/ping-pong layout.
 *
 * Slot conventions used by the reference shader set (sweep/project/composite):
 *   shader + pipeline slots: 0 = sweep, 1 = project, 2 = composite
 *   texture slots: 0 = albedo (RGBA8), 1 = occ/emissive (RGBA8),
 *                  2 = sweepA, 3 = sweepB (RGBA16F, light_w x
 *                  [bins*(dirs_per_bin+1) + bins*light_h]),
 *                  4 = radiance (RGBA16F, light_w x light_h)
 *   buffer slot: 0 = uniform Params (256 bytes)
 *   bind slots: 0 = sweep even (t0=A, t1=occ, t3=uniform, out=B),
 *               1 = sweep odd  (t0=B, t1=occ, t3=uniform, out=A),
 *               2 = project    (t0=A, t1=B, t3=uniform, out=radiance),
 *               3 = composite  (t0=albedo, t1=radiance, t2=occ, t3=uniform,
 *                               binding 5 = visibility mask; binding 4 must
 *                               be a dummy storage texture distinct from every
 *                               sampled texture, because a bind group may not
 *                               alias sampled + storage)
 *   dispatch grids: sweep  x=ceil(light_w/64), y=dirs_per_bin+1, z=bins
 *                   project x=ceil(light_w/64), y=light_h, z=1
 *   render pipeline: vertex entry "vs", fragment entry supplied to ge_pipeline
 *   headless target: ge_draw(target_tex=0) uses an internal RGBA8 target sized
 *                   to the largest RGBA8 texture slot; nonzero target_tex >
 *                   selects that texture slot (must have RENDER usage and the
 *                   pipeline target format). ge_readback() reads the last
 *                   drawn target.
 */
#ifndef GE_GPU_EXEC_H
#define GE_GPU_EXEC_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Texture formats for ge_texture(). */
#define GE_FMT_RGBA8_UNORM  0u
#define GE_FMT_RGBA16_FLOAT 1u

/* Usage bits for ge_texture(). */
#define GE_USAGE_SAMPLED  1u
#define GE_USAGE_STORAGE  2u
#define GE_USAGE_RENDER   4u
#define GE_USAGE_COPY_SRC 8u
#define GE_USAGE_COPY_DST 16u

typedef struct GeParams {
    uint32_t scene_w;          /* offset 0 */
    uint32_t scene_h;          /* offset 4 */
    uint32_t light_w;          /* offset 8 */
    uint32_t light_h;          /* offset 12 */
    uint32_t bins;             /* offset 16 */
    uint32_t dirs_per_bin;     /* offset 20 */
    float filter_strength;     /* offset 24 */
    float emission_scale;      /* offset 28 */
    float time;                /* offset 32 */
    uint32_t flash_mode;       /* offset 36 */
    float player_x;            /* offset 40 */
    float player_y;            /* offset 44 */
    float facing_x;            /* offset 48 */
    float facing_y;            /* offset 52 */
    float flash_offset;        /* offset 56 */
    float flash_radius;        /* offset 60 */
    float los_start;           /* offset 64 */
    float los_step;            /* offset 68 */
    float los_far;             /* offset 72 */
    float los_fade;            /* offset 76 */
    float beam_range;          /* offset 80 */
    float beam_fade;           /* offset 84 */
    float cone_inner;          /* offset 88 */
    float cone_outer;          /* offset 92 */
    float ambient_r;           /* offset 96 */
    float ambient_g;           /* offset 100 */
    float ambient_b;           /* offset 104 */
    float radiance_gain;       /* offset 108 */
    float emit_near_gain;      /* offset 112 */
    float beam_gain;           /* offset 116 */
    float beam_r;              /* offset 120 */
    float beam_g;              /* offset 124 */
    float beam_b;              /* offset 128 */
    float bloom_radius;        /* offset 132 */
    float bloom_sigma;         /* offset 136 */
    float beam_atten;          /* offset 140 */
    float slope[8];            /* offset 144..175 */
    float weight[8];           /* offset 176..207 */
    uint32_t step;             /* offset 208 */
    uint32_t frame;            /* offset 212 */
    uint32_t reserved[10];     /* offset 216..255 */
} GeParams;

#if defined(__STDC_VERSION__) && __STDC_VERSION__ >= 201112L
_Static_assert(sizeof(GeParams) == 256, "GeParams must be 256 bytes");
_Static_assert(offsetof(GeParams, filter_strength) == 24, "offset");
_Static_assert(offsetof(GeParams, flash_mode) == 36, "offset");
_Static_assert(offsetof(GeParams, los_start) == 64, "offset");
_Static_assert(offsetof(GeParams, cone_inner) == 88, "offset");
_Static_assert(offsetof(GeParams, ambient_r) == 96, "offset");
_Static_assert(offsetof(GeParams, beam_atten) == 140, "offset");
_Static_assert(offsetof(GeParams, slope) == 144, "offset");
_Static_assert(offsetof(GeParams, weight) == 176, "offset");
_Static_assert(offsetof(GeParams, step) == 208, "offset");
_Static_assert(offsetof(GeParams, frame) == 212, "offset");
_Static_assert(offsetof(GeParams, reserved) == 216, "offset");
#endif

uint64_t ge_create(uint64_t sdl_window);
void     ge_destroy(uint64_t ctx);
int      ge_shader(uint64_t ctx, uint32_t slot, const char *wgsl_path);
int      ge_pipeline(uint64_t ctx, uint32_t slot, uint32_t compute, const char *entry_point);
int      ge_texture(uint64_t ctx, uint32_t slot, uint32_t w, uint32_t h, uint32_t fmt, uint32_t usage);
int      ge_buffer(uint64_t ctx, uint32_t slot, uint32_t bytes);
int      ge_upload_tex(uint64_t ctx, uint32_t slot, const uint8_t *rgba, uint32_t len);
int      ge_upload_tex_rect(uint64_t ctx, uint32_t slot, uint32_t x, uint32_t y,
                            uint32_t w, uint32_t h, const uint8_t *rgba, uint32_t row_bytes);
int      ge_upload_buf(uint64_t ctx, uint32_t slot, const uint8_t *data, uint32_t len);
int      ge_set_u32(uint64_t ctx, uint32_t slot, uint32_t offset, uint32_t val);
int      ge_set_f32(uint64_t ctx, uint32_t slot, uint32_t offset, float val);
int      ge_bind(uint64_t ctx, uint32_t slot, const uint32_t *res, uint32_t count);
int      ge_dispatch(uint64_t ctx, uint32_t pipe, uint32_t bind, uint32_t x, uint32_t y, uint32_t z);
int      ge_sweep(uint64_t ctx, uint32_t pipe, uint32_t bind_even, uint32_t bind_odd,
                  uint32_t steps, uint32_t gx, uint32_t gy, uint32_t gz, uint32_t step_offset);
int      ge_draw(uint64_t ctx, uint32_t pipe, uint32_t bind, uint32_t target_tex);
int      ge_readback(uint64_t ctx, uint8_t *out_rgba);
int      ge_present(uint64_t ctx);
/* Optional GPU timestamp query (requires WGPUFeatureName_TimestampQuery).
 * Returns 1 when a fresh non-stalling readback is available, 0 otherwise. */
int      ge_gpu_time_ns(uint64_t ctx, uint64_t *out_times); /* [compute_ns, draw_ns] */

#ifdef __cplusplus
}
#endif

#endif
