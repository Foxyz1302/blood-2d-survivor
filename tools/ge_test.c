/* ge_test.c -- headless C test for the generic GPU executor (gpu_exec.c).
 *
 * Loads the three WGSL files, creates textures/buffers, uploads synthetic
 * albedo + occ, fills the 256-byte uniform blob, runs 480 sweep dispatches
 * + project + composite, reads back via ge_readback, writes a PPM, checks
 * smooth lamp falloff, benchmarks frames, and exercises WGSL hot reload
 * (corrupt shader keeps last good pipeline/rendering; restored shader reloads;
 * successful shader change takes effect and restoring returns old output).
 *
 * Build:
 *   cc -O2 -Wall -Wextra -Wpedantic tools/ge_test.c gpu_exec.c \
 *      -I. -Iinclude $(pkg-config --cflags sdl3) \
 *      -Llib -lwgpu_native $(pkg-config --libs sdl3) -lm -lpthread -ldl \
 *      -Wl,-rpath,'$ORIGIN/../lib' -o tools/ge_test
 */
#define _GNU_SOURCE
#include "gpu_exec.h"

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>

#define W 960u
#define H 512u
#define LIGHT_W 480u
#define LIGHT_H 256u
#define BINS 8u
#define DIRS 8u
#define SWEEP_ROWS (BINS * (DIRS + 1u)) /* 72 */
#define SWEEP_H (SWEEP_ROWS + BINS * LIGHT_H) /* 2120 */
#define PI_D 3.14159265358979323846

static double now_s(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

static int write_ppm(const char *path, const uint8_t *rgba, uint32_t w, uint32_t h) {
    FILE *f = fopen(path, "wb");
    if (!f) { fprintf(stderr, "test: cannot write %s\n", path); return -1; }
    fprintf(f, "P6\n%u %u\n255\n", w, h);
    for (uint32_t i = 0; i < w * h; i++) {
        fwrite(rgba + (size_t)i * 4, 1, 3, f);
    }
    fclose(f);
    return 0;
}

static uint64_t checksum(const uint8_t *p, size_t n) {
    uint64_t h = 1469598103934665603ULL;
    for (size_t i = 0; i < n; i++) {
        h ^= p[i];
        h *= 1099511628211ULL;
    }
    return h;
}

static void fill_params(GeParams *p, uint32_t mode, float time) {
    memset(p, 0, sizeof(*p));
    p->scene_w = W;
    p->scene_h = H;
    p->light_w = LIGHT_W;
    p->light_h = LIGHT_H;
    p->bins = BINS;
    p->dirs_per_bin = DIRS;
    p->filter_strength = 0.07f;
    p->emission_scale = 1.35f;
    p->time = time;
    p->flash_mode = mode;
    p->player_x = 450.0f;
    p->player_y = 256.0f;
    p->facing_x = 1.0f;
    p->facing_y = 0.0f;
    p->flash_offset = 26.0f;
    p->flash_radius = 18.0f;
    p->los_start = 20.0f;
    p->los_step = 3.0f;
    p->los_far = 380.0f;
    p->los_fade = 200.0f;
    p->beam_range = 350.0f;
    p->beam_fade = 140.0f;
    p->cone_inner = 0.8192f;
    p->cone_outer = 0.9659f;
    p->ambient_r = 0.028f;
    p->ambient_g = 0.025f;
    p->ambient_b = 0.022f;
    p->radiance_gain = 0.9f;
    p->emit_near_gain = 0.35f;
    p->beam_gain = 4.0f;
    p->beam_r = 0.95f;
    p->beam_g = 1.00f;
    p->beam_b = 1.12f;
    p->bloom_radius = 36.0f;
    p->bloom_sigma = 20.0f;
    p->beam_atten = 0.002f;
    double wsum = 0.0;
    for (uint32_t i = 0; i < DIRS; i++) {
        double a0 = 0.5 - 0.5 * cos(PI_D * (double)i / (double)DIRS);
        double a1 = 0.5 - 0.5 * cos(PI_D * (double)(i + 1) / (double)DIRS);
        double mid = 0.5 * (a0 + a1);
        p->slope[i] = (float)tan(mid * (PI_D / 4.0));
        p->weight[i] = (float)(a1 - a0);
        wsum += (double)p->weight[i];
    }
    fprintf(stderr, "test: weight sum = %.6f\n", wsum);
}

static void set_px(uint8_t *img, uint32_t w, uint32_t x, uint32_t y, uint8_t r, uint8_t g, uint8_t b, uint8_t a) {
    size_t o = ((size_t)y * w + x) * 4;
    img[o + 0] = r; img[o + 1] = g; img[o + 2] = b; img[o + 3] = a;
}

static void fill_rect(uint8_t *img, uint32_t w, uint32_t h, int x0, int y0, int x1, int y1,
                      uint8_t r, uint8_t g, uint8_t b, uint8_t a) {
    for (int y = y0; y < y1; y++) {
        for (int x = x0; x < x1; x++) {
            if (x >= 0 && y >= 0 && (uint32_t)x < w && (uint32_t)y < h)
                set_px(img, w, (uint32_t)x, (uint32_t)y, r, g, b, a);
        }
    }
}

static void make_scene(uint8_t *alb, uint8_t *occ) {
    memset(alb, 0, (size_t)W * H * 4);
    memset(occ, 0, (size_t)W * H * 4);
    for (uint32_t y = 0; y < H; y++) {
        for (uint32_t x = 0; x < W; x++) {
            uint8_t n = (uint8_t)(((x / 32u) ^ (y / 32u)) & 1u);
            uint8_t ar = (uint8_t)(58 + n * 10);
            uint8_t ag = (uint8_t)(66 + n * 10);
            uint8_t ab = (uint8_t)(82 + n * 12);
            set_px(alb, W, x, y, ar, ag, ab, 255);
        }
    }
    /* Border walls (occluders). */
    fill_rect(alb, W, H, 0, 0, (int)W, 14, 120, 128, 140, 255);
    fill_rect(alb, W, H, 0, (int)H - 14, (int)W, (int)H, 120, 128, 140, 255);
    fill_rect(alb, W, H, 0, 0, 14, (int)H, 120, 128, 140, 255);
    fill_rect(alb, W, H, (int)W - 14, 0, (int)W, (int)H, 120, 128, 140, 255);
    fill_rect(occ, W, H, 0, 0, (int)W, 14, 255, 0, 0, 0);
    fill_rect(occ, W, H, 0, (int)H - 14, (int)W, (int)H, 255, 0, 0, 0);
    fill_rect(occ, W, H, 0, 0, 14, (int)H, 255, 0, 0, 0);
    fill_rect(occ, W, H, (int)W - 14, 0, (int)W, (int)H, 255, 0, 0, 0);

    /* Pillars (also occlude). */
    int pillars[4][4] = {
        {520, 150, 560, 210},
        {600, 300, 640, 420},
        {650, 100, 700, 140},
        {250, 320, 310, 470},
    };
    for (int i = 0; i < 4; i++) {
        fill_rect(alb, W, H, pillars[i][0], pillars[i][1], pillars[i][2], pillars[i][3], 100, 96, 110, 255);
        fill_rect(occ, W, H, pillars[i][0], pillars[i][1], pillars[i][2], pillars[i][3], 255, 0, 0, 0);
    }

    /* Emissive lamp near player corridor: occ R=0, GBA = emission. */
    fill_rect(occ, W, H, 500, 250, 512, 262, 0, 255, 196, 112);
    fill_rect(alb, W, H, 500, 250, 512, 262, 255, 255, 255, 255);
    /* Small cyan lamp far left. */
    fill_rect(occ, W, H, 120, 100, 126, 106, 0, 90, 230, 255);
    fill_rect(alb, W, H, 120, 100, 126, 106, 255, 255, 255, 255);
}

static int copy_file(const char *src, const char *dst) {
    FILE *in = fopen(src, "rb");
    if (!in) { fprintf(stderr, "test: open %s failed\n", src); return -1; }
    FILE *out = fopen(dst, "wb");
    if (!out) { fclose(in); fprintf(stderr, "test: create %s failed\n", dst); return -1; }
    char buf[8192];
    size_t n;
    while ((n = fread(buf, 1, sizeof(buf), in)) > 0) {
        if (fwrite(buf, 1, n, out) != n) { fclose(in); fclose(out); return -1; }
    }
    fclose(in);
    fclose(out);
    return 0;
}

static int replace_in_file(const char *path, const char *from, const char *to) {
    FILE *f = fopen(path, "rb");
    if (!f) return -1;
    fseek(f, 0, SEEK_END);
    long n = ftell(f);
    rewind(f);
    char *s = (char *)malloc((size_t)n + 1);
    if (!s) { fclose(f); return -1; }
    size_t got = fread(s, 1, (size_t)n, f);
    fclose(f);
    s[got] = 0;
    char *at = strstr(s, from);
    if (!at) { free(s); return -1; }
    size_t pre = (size_t)(at - s);
    size_t lf = strlen(from), lt = strlen(to);
    char *out = (char *)malloc(got - lf + lt + 1);
    if (!out) { free(s); return -1; }
    memcpy(out, s, pre);
    memcpy(out + pre, to, lt);
    memcpy(out + pre + lt, at + lf, got - pre - lf + 1);
    free(s);
    FILE *w = fopen(path, "wb");
    if (!w) { free(out); return -1; }
    size_t total = got - lf + lt;
    int ok = fwrite(out, 1, total, w) == total;
    fclose(w);
    free(out);
    return ok ? 0 : -1;
}

typedef struct {
    uint64_t ctx;
    uint32_t tex_scene, tex_occ, tex_sweep_a, tex_sweep_b, tex_radiance, tex_out;
    uint32_t buf_uniform;
    uint32_t bind_sweep_even, bind_sweep_odd, bind_project, bind_composite;
    GeParams params;
} Fixture;

int main(int argc, char **argv) {
    const char *shader_src_dir = argc > 1 ? argv[1] : "shaders";
    const char *ppm_path = argc > 2 ? argv[2] : "tools/ge_test.ppm";
    const char *work_dir = "/tmp/opencode/ge_test_shaders";

    uint64_t ctx = ge_create(0);
    if (!ctx) { fprintf(stderr, "test: ge_create failed\n"); return 1; }

    /* Copy shaders to a scratch directory so hot-reload edits never touch the
     * canonical shaders/ files. */
    mkdir(work_dir, 0755);
    char sp[512], pp[512], cp[512];
    snprintf(sp, sizeof(sp), "%s/sweep.wgsl", work_dir);
    snprintf(pp, sizeof(pp), "%s/project.wgsl", work_dir);
    snprintf(cp, sizeof(cp), "%s/composite.wgsl", work_dir);
    char srcp[512];
    snprintf(srcp, sizeof(srcp), "%s/sweep.wgsl", shader_src_dir);
    if (copy_file(srcp, sp) != 0) return 1;
    snprintf(srcp, sizeof(srcp), "%s/project.wgsl", shader_src_dir);
    if (copy_file(srcp, pp) != 0) return 1;
    snprintf(srcp, sizeof(srcp), "%s/composite.wgsl", shader_src_dir);
    if (copy_file(srcp, cp) != 0) return 1;

    Fixture f;
    memset(&f, 0, sizeof(f));
    f.ctx = ctx;
    f.tex_scene = 0;
    f.tex_occ = 1;
    f.tex_sweep_a = 2;
    f.tex_sweep_b = 3;
    f.tex_radiance = 4;
    f.tex_out = 5;
    f.buf_uniform = 0;
    f.bind_sweep_even = 0;
    f.bind_sweep_odd = 1;
    f.bind_project = 2;
    f.bind_composite = 3;
    fill_params(&f.params, 0, 1.0f);

    size_t scene_bytes = (size_t)W * H * 4;
    uint8_t *alb = (uint8_t *)malloc(scene_bytes);
    uint8_t *occ = (uint8_t *)malloc(scene_bytes);
    uint8_t *out = (uint8_t *)malloc(scene_bytes);
    uint8_t *out2 = (uint8_t *)malloc(scene_bytes);
    uint8_t *out3 = (uint8_t *)malloc(scene_bytes);
    if (!alb || !occ || !out || !out2 || !out3) return 1;
    make_scene(alb, occ);

    int rc = 0;
    if (ge_texture(ctx, f.tex_scene, W, H, GE_FMT_RGBA8_UNORM, GE_USAGE_SAMPLED | GE_USAGE_COPY_DST) != 0) rc = 1;
    if (ge_texture(ctx, f.tex_occ, W, H, GE_FMT_RGBA8_UNORM, GE_USAGE_SAMPLED | GE_USAGE_COPY_DST) != 0) rc = 1;
    if (ge_texture(ctx, f.tex_sweep_a, LIGHT_W, SWEEP_H, GE_FMT_RGBA16_FLOAT, GE_USAGE_SAMPLED | GE_USAGE_STORAGE) != 0) rc = 1;
    if (ge_texture(ctx, f.tex_sweep_b, LIGHT_W, SWEEP_H, GE_FMT_RGBA16_FLOAT, GE_USAGE_SAMPLED | GE_USAGE_STORAGE) != 0) rc = 1;
    if (ge_texture(ctx, f.tex_radiance, LIGHT_W, LIGHT_H, GE_FMT_RGBA16_FLOAT, GE_USAGE_SAMPLED | GE_USAGE_STORAGE) != 0) rc = 1;
    if (ge_texture(ctx, f.tex_out, W, H, GE_FMT_RGBA8_UNORM, GE_USAGE_RENDER | GE_USAGE_COPY_SRC) != 0) rc = 1;
    if (ge_buffer(ctx, f.buf_uniform, 256) != 0) rc = 1;
    if (ge_upload_tex(ctx, f.tex_scene, alb, (uint32_t)scene_bytes) != 0) rc = 1;
    if (ge_upload_tex(ctx, f.tex_occ, occ, (uint32_t)scene_bytes) != 0) rc = 1;

    int s0 = ge_shader(ctx, 0, sp);
    int p0 = ge_pipeline(ctx, 0, 1, "cs");
    int s1 = ge_shader(ctx, 1, pp);
    int p1 = ge_pipeline(ctx, 1, 1, "cs");
    int s2 = ge_shader(ctx, 2, cp);
    int p2 = ge_pipeline(ctx, 2, 0, "fs");
    fprintf(stderr, "test: shaders %d/%d/%d pipelines %d/%d/%d\n", s0, s1, s2, p0, p1, p2);
    if (s0 || p0 || s1 || p1 || s2 || p2) { rc = 1; goto done; }

    uint32_t r_even[5] = {f.tex_sweep_a, f.tex_occ, f.tex_occ, f.buf_uniform, f.tex_sweep_b};
    uint32_t r_odd[5] = {f.tex_sweep_b, f.tex_occ, f.tex_occ, f.buf_uniform, f.tex_sweep_a};
    uint32_t r_proj[5] = {f.tex_sweep_a, f.tex_sweep_b, f.tex_occ, f.buf_uniform, f.tex_radiance};
    uint32_t r_comp[5] = {f.tex_scene, f.tex_radiance, f.tex_occ, f.buf_uniform, f.tex_radiance};
    if (ge_bind(ctx, f.bind_sweep_even, r_even, 5) != 0) rc = 1;
    if (ge_bind(ctx, f.bind_sweep_odd, r_odd, 5) != 0) rc = 1;
    if (ge_bind(ctx, f.bind_project, r_proj, 5) != 0) rc = 1;
    if (ge_bind(ctx, f.bind_composite, r_comp, 4) != 0) rc = 1;
    if (rc) goto done;

    uint32_t sweep_gx = (LIGHT_W + 63u) / 64u;
    uint32_t sweep_gy = DIRS + 1u;
    uint32_t proj_gx = (LIGHT_W + 63u) / 64u;

    /* One full frame helper (macro-free function via nested loop). */
    #define RUN_FRAME(target, outbuf) do { \
        if (ge_upload_tex(ctx, f.tex_scene, alb, (uint32_t)scene_bytes) != 0) { rc = 1; break; } \
        if (ge_upload_tex(ctx, f.tex_occ, occ, (uint32_t)scene_bytes) != 0) { rc = 1; break; } \
        for (uint32_t step = 0; step < LIGHT_W; step++) { \
            f.params.step = step; \
            if (ge_upload_buf(ctx, f.buf_uniform, (const uint8_t *)&f.params, 256) != 0) { rc = 1; break; } \
            uint32_t b = (step & 1u) == 0u ? f.bind_sweep_even : f.bind_sweep_odd; \
            if (ge_dispatch(ctx, 0, b, sweep_gx, sweep_gy, BINS) != 0) { rc = 1; break; } \
        } \
        if (rc) break; \
        f.params.step = 0; \
        if (ge_upload_buf(ctx, f.buf_uniform, (const uint8_t *)&f.params, 256) != 0) { rc = 1; break; } \
        if (ge_dispatch(ctx, 1, f.bind_project, proj_gx, LIGHT_H, 1) != 0) { rc = 1; break; } \
        if (ge_draw(ctx, 2, f.bind_composite, target) != 0) { rc = 1; break; } \
        if (ge_readback(ctx, outbuf) != 0) { rc = 1; break; } \
    } while (0)

    /* 1. Lamp-only frame (flashlight off), target 0 (internal headless). */
    f.params.flash_mode = 0;
    RUN_FRAME(0, out);
    if (rc) { fprintf(stderr, "test: lamp frame failed\n"); goto done; }

    /* Smooth falloff check along the row through the warm lamp (y=256,
     * lamp spans x=500..511). Sample x=520..700 in the lit corridor. */
    {
        int x0 = 520, x1 = 700;
        double lum[256];
        int n = 0;
        for (int x = x0; x <= x1; x++) {
            size_t o = ((size_t)256 * W + (size_t)x) * 4;
            lum[n++] = 0.2126 * out[o] + 0.7152 * out[o + 1] + 0.0722 * out[o + 2];
        }
        int distinct = 0;
        double max_step = 0.0;
        double near_sum = 0.0, far_sum = 0.0;
        for (int i = 0; i < n; i++) {
            if (i > 0 && fabs(lum[i] - lum[i - 1]) > 0.5) distinct++;
            if (i > 0) {
                double d = fabs(lum[i] - lum[i - 1]);
                if (d > max_step) max_step = d;
            }
            if (i < 20) near_sum += lum[i];
            if (i >= n - 20) far_sum += lum[i];
        }
        double near_avg = near_sum / 20.0, far_avg = far_sum / 20.0;
        fprintf(stderr, "test: falloff row: lum[0]=%.2f mid=%.2f end=%.2f near_avg=%.2f far_avg=%.2f max_step=%.2f distinct_steps=%d/%d\n",
                lum[0], lum[n / 2], lum[n - 1], near_avg, far_avg, max_step, distinct, n - 1);
        if (!(near_avg > far_avg * 1.2) || !(lum[0] > 0.5) || max_step > 18.0 || distinct < 5) {
            fprintf(stderr, "test: smooth falloff check FAILED\n");
            rc = 1;
        }
    }

    /* 2. Flashlight-on frame to texture-slot target 5 and PPM. */
    f.params.flash_mode = 1;
    RUN_FRAME(f.tex_out, out);
    if (rc) { fprintf(stderr, "test: flashlit frame failed\n"); goto done; }
    uint64_t sum_a = checksum(out, scene_bytes);
    if (write_ppm(ppm_path, out, W, H) != 0) rc = 1;

    /* Target 0 (internal) and target 5 must produce identical pixels. */
    RUN_FRAME(0, out2);
    if (rc) goto done;
    uint64_t sum_b = checksum(out2, scene_bytes);
    if (sum_a != sum_b) {
        fprintf(stderr, "test: internal target vs slot target mismatch (%llx vs %llx)\n",
                (unsigned long long)sum_a, (unsigned long long)sum_b);
        rc = 1;
    }

    /* 3. Benchmark (uploads + 480 dispatches + project + composite + readback). */
    {
        const int warm = 2, iters = 8;
        double total_sum = 0.0, enc_sum = 0.0, draw_sum = 0.0, rb_sum = 0.0;
        for (int it = 0; it < warm + iters; it++) {
            double t0 = now_s();
            if (ge_upload_tex(ctx, f.tex_scene, alb, (uint32_t)scene_bytes) != 0) { rc = 1; break; }
            if (ge_upload_tex(ctx, f.tex_occ, occ, (uint32_t)scene_bytes) != 0) { rc = 1; break; }
            for (uint32_t step = 0; step < LIGHT_W; step++) {
                f.params.step = step;
                if (ge_upload_buf(ctx, f.buf_uniform, (const uint8_t *)&f.params, 256) != 0) { rc = 1; break; }
                uint32_t b = (step & 1u) == 0u ? f.bind_sweep_even : f.bind_sweep_odd;
                if (ge_dispatch(ctx, 0, b, sweep_gx, sweep_gy, BINS) != 0) { rc = 1; break; }
            }
            if (rc) break;
            f.params.step = 0;
            if (ge_upload_buf(ctx, f.buf_uniform, (const uint8_t *)&f.params, 256) != 0) { rc = 1; break; }
            if (ge_dispatch(ctx, 1, f.bind_project, proj_gx, LIGHT_H, 1) != 0) { rc = 1; break; }
            double t1 = now_s();
            if (ge_draw(ctx, 2, f.bind_composite, f.tex_out) != 0) { rc = 1; break; }
            double t2 = now_s();
            if (ge_readback(ctx, out3) != 0) { rc = 1; break; }
            double t3 = now_s();
            if (it >= warm) {
                enc_sum += (t1 - t0) * 1000.0;
                draw_sum += (t2 - t1) * 1000.0;
                rb_sum += (t3 - t2) * 1000.0;
                total_sum += (t3 - t0) * 1000.0;
            }
        }
        if (!rc) {
            fprintf(stderr, "test: benchmark %d frames: avg total %.2f ms (encode %.2f ms, draw-submit %.2f ms, readback-wait %.2f ms)\n",
                    iters, total_sum / iters, enc_sum / iters, draw_sum / iters, rb_sum / iters);
            if (checksum(out3, scene_bytes) != sum_a) {
                fprintf(stderr, "test: benchmark frame checksum drifted\n");
                rc = 1;
            }
        }
    }

    /* 4. Hot reload: corrupt WGSL file -> ge_shader nonzero, last good renders. */
    {
        char corrupt[256];
        snprintf(corrupt, sizeof(corrupt), "not valid wgsl {{{ @@@\n");
        FILE *w = fopen(sp, "wb");
        if (!w) { rc = 1; goto done; }
        fwrite(corrupt, 1, strlen(corrupt), w);
        fclose(w);
        int bad = ge_shader(ctx, 0, sp);
        fprintf(stderr, "test: corrupt sweep reload returned %d (expect nonzero)\n", bad);
        if (bad == 0) rc = 1;
        RUN_FRAME(0, out2);
        if (rc) goto done;
        if (checksum(out2, scene_bytes) != sum_a) {
            fprintf(stderr, "test: last-good render changed after failed shader reload\n");
            rc = 1;
        }
        /* Restore sweep.wgsl from canonical source and reload it. */
        snprintf(srcp, sizeof(srcp), "%s/sweep.wgsl", shader_src_dir);
        if (copy_file(srcp, sp) != 0) { rc = 1; goto done; }
        if (ge_shader(ctx, 0, sp) != 0 || ge_pipeline(ctx, 0, 1, "cs") != 0) {
            fprintf(stderr, "test: sweep reload after restore failed\n");
            rc = 1;
        }
        /* Missing fragment entry point: pipeline creation must fail and keep
         * the previous composite pipeline. */
        if (ge_shader(ctx, 2, cp) != 0) { rc = 1; }
        int badpipe = ge_pipeline(ctx, 2, 0, "definitely_not_an_entry");
        fprintf(stderr, "test: bogus entry pipeline returned %d (expect nonzero)\n", badpipe);
        if (badpipe == 0) rc = 1;
        RUN_FRAME(0, out2);
        if (rc) goto done;
        if (checksum(out2, scene_bytes) != sum_a) {
            fprintf(stderr, "test: last-good pipeline did not survive failed pipeline creation\n");
            rc = 1;
        }
        /* Successful reload with modified composite shader -> output changes. */
        if (replace_in_file(cp, "return vec4f(col, 1.0);", "return vec4f(col * 0.5, 1.0);") != 0) {
            fprintf(stderr, "test: failed to edit composite copy\n");
            rc = 1; goto done;
        }
        if (ge_shader(ctx, 2, cp) != 0 || ge_pipeline(ctx, 2, 0, "fs") != 0) {
            fprintf(stderr, "test: modified composite reload failed\n");
            rc = 1;
        }
        RUN_FRAME(0, out2);
        if (rc) goto done;
        uint64_t sum_mod = checksum(out2, scene_bytes);
        fprintf(stderr, "test: modified composite reload changed output: %s\n",
                sum_mod != sum_a ? "yes" : "no (unexpected)");
        if (sum_mod == sum_a) rc = 1;
        /* Restore original composite and verify exact original output returns. */
        snprintf(srcp, sizeof(srcp), "%s/composite.wgsl", shader_src_dir);
        if (copy_file(srcp, cp) != 0) { rc = 1; goto done; }
        if (ge_shader(ctx, 2, cp) != 0 || ge_pipeline(ctx, 2, 0, "fs") != 0) {
            fprintf(stderr, "test: composite restore reload failed\n");
            rc = 1;
        }
        RUN_FRAME(0, out2);
        if (rc) goto done;
        uint64_t sum_restored = checksum(out2, scene_bytes);
        fprintf(stderr, "test: restored composite matches original: %s\n",
                sum_restored == sum_a ? "yes" : "no");
        if (sum_restored != sum_a) rc = 1;
    }

    fprintf(stderr, "test: %s\n", rc == 0 ? "PASS" : "FAIL");
done:
    ge_destroy(ctx);
    free(alb); free(occ); free(out); free(out2); free(out3);
    return rc == 0 ? 0 : 1;
}
