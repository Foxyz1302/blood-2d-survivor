/* gpu_exec.c -- generic frozen GPU executor for Blood Game V2 (wgpu-native 29).
 *
 * Zero scene knowledge: no fixed resolutions, sweep constants or shader text
 * live here. Shaders are read from caller-supplied WGSL paths; every tunable
 * comes from the caller-filled 256-byte uniform blob (layout in gpu_exec.h).
 */
#define _GNU_SOURCE
#include "gpu_exec.h"

#include <webgpu/webgpu.h>
#include <webgpu/wgpu.h>
#include <SDL3/SDL.h>

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define GE_MAGIC 0x47454D4147494331ULL /* "GEMAGIC1" */
#define GE_MAX_SHADERS 32u
#define GE_MAX_PIPES 32u
#define GE_MAX_TEXTURES 64u
#define GE_MAX_BUFFERS 64u
#define GE_MAX_BINDS 64u
#define GE_UNIFORM_SIZE 256u
#define GE_UNIFORM_SLOTS 4096u
#define GE_UNIFORM_NONE 0xFFFFFFFFu
#define GE_SKIP_FRAME 1

/* ------------------------------------------------------------------ util */

static WGPUStringView sv(const char *s) {
    WGPUStringView v;
    v.data = s;
    v.length = s ? strlen(s) : 0;
    return v;
}

static void copy_msg(char *dst, size_t cap, WGPUStringView v) {
    if (!cap) return;
    if (!v.data || v.length == 0) { dst[0] = 0; return; }
    size_t n = (size_t)v.length < cap - 1 ? (size_t)v.length : cap - 1;
    memcpy(dst, v.data, n);
    dst[n] = 0;
}

static void diag(const char *what, const char *detail) {
    fprintf(stderr, "ge: %s%s%s\n", what, detail ? ": " : "", detail ? detail : "");
}

/* -------------------------------------------------------- async plumbing */

typedef struct {
    volatile int done;
    int status;
    char message[512];
    WGPUAdapter adapter;
    WGPUDevice device;
} AsyncResult;

static void on_request_adapter(WGPURequestAdapterStatus status, WGPUAdapter adapter,
                               WGPUStringView message, void *u1, void *u2) {
    (void)u2;
    AsyncResult *r = (AsyncResult *)u1;
    r->status = (int)status;
    r->adapter = adapter;
    copy_msg(r->message, sizeof(r->message), message);
    r->done = 1;
}

static void on_request_device(WGPURequestDeviceStatus status, WGPUDevice device,
                              WGPUStringView message, void *u1, void *u2) {
    (void)u2;
    AsyncResult *r = (AsyncResult *)u1;
    r->status = (int)status;
    r->device = device;
    copy_msg(r->message, sizeof(r->message), message);
    r->done = 1;
}

static void on_buffer_map(WGPUMapAsyncStatus status, WGPUStringView message,
                          void *u1, void *u2) {
    (void)u2;
    AsyncResult *r = (AsyncResult *)u1;
    r->status = (int)status;
    copy_msg(r->message, sizeof(r->message), message);
    r->done = 1;
}

/* wgpu-native 29 aborts if wgpuShaderModuleGetCompilationInfo is called.
 * Validation error scopes are the diagnostics path; create calls can return
 * non-NULL handles even on validation failure, so inspect the popped error. */
static void on_pop_error_scope(WGPUPopErrorScopeStatus status, WGPUErrorType type,
                               WGPUStringView message, void *u1, void *u2) {
    (void)u2;
    AsyncResult *r = (AsyncResult *)u1;
    r->status = (int)type;
    copy_msg(r->message, sizeof(r->message), message);
    if (status != WGPUPopErrorScopeStatus_Success) {
        fprintf(stderr, "ge: pop error scope failed (status=%d)\n", (int)status);
    }
    r->done = 1;
}

typedef struct {
    volatile int done;
    int have;
    uint64_t compute_ns;
    uint64_t draw_ns;
} GeTsResult;

static void on_ts_map(WGPUMapAsyncStatus status, WGPUStringView message,
                      void *u1, void *u2) {
    GeTsResult *r = (GeTsResult *)u1;
    WGPUBuffer rb = (WGPUBuffer)u2;
    if (status == WGPUMapAsyncStatus_Success && rb) {
        const uint64_t *q = (const uint64_t *)wgpuBufferGetMappedRange(rb, 0, 32);
        if (q) {
            r->compute_ns = q[1] > q[0] ? q[1] - q[0] : 0;
            r->draw_ns = q[3] > q[2] ? q[3] - q[2] : 0;
            r->have = 1;
            wgpuBufferUnmap(rb);
        }
    } else {
        char buf[256];
        copy_msg(buf, sizeof(buf), message);
        diag("timestamp readback failed", buf);
    }
    if (rb) wgpuBufferRelease(rb);
    r->done = 1;
}

static void on_device_lost(WGPUDevice const *device, WGPUDeviceLostReason reason,
                           WGPUStringView message, void *u1, void *u2) {
    (void)device; (void)u1; (void)u2;
    char buf[512];
    copy_msg(buf, sizeof(buf), message);
    fprintf(stderr, "ge: device lost (reason=%d): %s\n", (int)reason, buf);
}

static void on_uncaptured_error(WGPUDevice const *device, WGPUErrorType type,
                                WGPUStringView message, void *u1, void *u2) {
    (void)device; (void)u1; (void)u2;
    char buf[1024];
    copy_msg(buf, sizeof(buf), message);
    fprintf(stderr, "ge: wgpu uncaptured error (type=%d): %s\n", (int)type, buf);
}

static int wait_done(WGPUInstance instance, WGPUFuture future, volatile int *done) {
    for (int i = 0; i < 200; i++) {
        if (*done) return 1;
        if (future.id != 0) {
            WGPUFutureWaitInfo wi = WGPU_FUTURE_WAIT_INFO_INIT;
            wi.future = future;
            WGPUWaitStatus ws = wgpuInstanceWaitAny(instance, 1, &wi, 100000000ULL);
            if (*done) return 1;
            if (ws == WGPUWaitStatus_Error) {
                wgpuInstanceProcessEvents(instance);
                SDL_Delay(10);
                if (*done) return 1;
            }
        } else {
            wgpuInstanceProcessEvents(instance);
            if (*done) return 1;
            SDL_Delay(10);
            if (*done) return 1;
        }
    }
    return *done != 0;
}

/* ----------------------------------------------------------- ge context */

typedef struct {
    int valid;
    uint32_t w, h, fmt, usage;
    uint32_t gen;
    WGPUTexture tex;
    WGPUTextureView view;
} GeTexture;

typedef struct {
    int valid;
    uint32_t size;      /* CPU shadow size, >= GE_UNIFORM_SIZE */
    uint8_t *shadow;
    WGPUBuffer buf;
} GeBuffer;

typedef struct {
    int valid;
    WGPUBindGroup bg;
    uint32_t uniform_slot; /* buffer slot snapshotted for binding 3 */
} GeBind;

typedef struct {
    int valid;
    int is_compute;
    WGPUTextureFormat target_format;
    WGPUComputePipeline compute;
    WGPURenderPipeline render;
} GePipe;

typedef struct {
    WGPUComputePipeline pipe;
    WGPUBindGroup bg;
    uint32_t x, y, z;
    uint32_t dyn_offset;
} GePendingDispatch;

typedef struct GeCtx {
    uint64_t magic;
    int timed_wait_any;
    WGPUInstance instance;
    WGPUAdapter adapter;
    WGPUDevice device;
    WGPUQueue queue;

    WGPUSurface surface;
    SDL_Window *window;
    WGPUTextureFormat surface_format;
    WGPUCompositeAlphaMode alpha_mode;
    WGPUSurfaceCapabilities caps;
    WGPUPresentMode present_mode;
    uint32_t surface_w, surface_h;
    int surface_needs_reconfig;
    WGPUTexture pending_surface_tex;

    WGPUBindGroupLayout bgl;
    WGPUPipelineLayout pl;

    WGPUShaderModule shaders[GE_MAX_SHADERS];
    GePipe pipes[GE_MAX_PIPES];
    GeTexture textures[GE_MAX_TEXTURES];
    GeBuffer buffers[GE_MAX_BUFFERS];
    GeBind binds[GE_MAX_BINDS];
    uint32_t tex_gen;

    WGPUTexture default_sample_tex;
    WGPUTextureView default_sample_view;
    WGPUTexture default_storage_tex;
    WGPUTextureView default_storage_view;

    WGPUBuffer arena;
    uint8_t *uniform_cpu;
    uint8_t default_uniform_shadow[GE_UNIFORM_SIZE];
    uint32_t uniform_stride;
    uint32_t uniform_slots;
    uint32_t uniform_count;

    GePendingDispatch *pending;
    uint32_t pending_count;

    WGPUTexture off_tex;
    WGPUTextureView off_view;
    uint32_t off_w, off_h;

    int last_valid;
    int last_is_slot;
    uint32_t last_slot;
    uint32_t last_slot_gen;
    uint32_t last_w, last_h, last_fmt;

    WGPUBuffer readback_buf;
    uint64_t readback_cap;

    WGPUQuerySet ts_query_set;
    WGPUBuffer ts_resolve;
    int ts_map_pending;
    GeTsResult ts_res;
} GeCtx;

static GeCtx *get_ctx(uint64_t handle) {
    if (!handle) return NULL;
    GeCtx *c = (GeCtx *)(uintptr_t)handle;
    if (c->magic != GE_MAGIC) return NULL;
    return c;
}

static WGPUTexture make_texture(GeCtx *c, uint32_t w, uint32_t h,
                                WGPUTextureFormat fmt, WGPUTextureUsage usage,
                                const char *label) {
    WGPUTextureDescriptor d = WGPU_TEXTURE_DESCRIPTOR_INIT;
    d.label = sv(label);
    d.usage = usage;
    d.dimension = WGPUTextureDimension_2D;
    d.size = (WGPUExtent3D){w, h, 1};
    d.format = fmt;
    d.mipLevelCount = 1;
    d.sampleCount = 1;
    WGPUTexture t = wgpuDeviceCreateTexture(c->device, &d);
    if (!t) diag("wgpuDeviceCreateTexture failed", label);
    return t;
}

static WGPUBuffer make_buffer(GeCtx *c, uint64_t size, WGPUBufferUsage usage,
                              const char *label) {
    WGPUBufferDescriptor d = WGPU_BUFFER_DESCRIPTOR_INIT;
    d.label = sv(label);
    d.usage = usage;
    d.size = size;
    d.mappedAtCreation = WGPU_FALSE;
    WGPUBuffer b = wgpuDeviceCreateBuffer(c->device, &d);
    if (!b) diag("wgpuDeviceCreateBuffer failed", label);
    return b;
}

static int pop_scope(GeCtx *c, const char *label) {
    AsyncResult r;
    memset(&r, 0, sizeof(r));
    WGPUPopErrorScopeCallbackInfo cb = WGPU_POP_ERROR_SCOPE_CALLBACK_INFO_INIT;
    cb.mode = c->timed_wait_any ? WGPUCallbackMode_WaitAnyOnly : WGPUCallbackMode_AllowProcessEvents;
    cb.callback = on_pop_error_scope;
    cb.userdata1 = &r;
    WGPUFuture f = wgpuDevicePopErrorScope(c->device, cb);
    if (!wait_done(c->instance, f, &r.done)) {
        diag("validation scope pop timed out", label);
        return -1;
    }
    if (r.status != (int)WGPUErrorType_NoError) {
        diag(label, r.message);
        return -1;
    }
    return 0;
}

static char *read_file_text(const char *path) {
    FILE *f = fopen(path, "rb");
    if (!f) { diag("cannot open shader file", path); return NULL; }
    if (fseek(f, 0, SEEK_END) != 0) {
        fclose(f);
        diag("cannot seek shader file", path);
        return NULL;
    }
    long n = ftell(f);
    if (n < 0 || n > 16L * 1024L * 1024L) {
        fclose(f);
        diag("bad shader file size", path);
        return NULL;
    }
    rewind(f);
    char *buf = (char *)malloc((size_t)n + 1);
    if (!buf) { fclose(f); diag("out of memory reading shader", path); return NULL; }
    size_t got = fread(buf, 1, (size_t)n, f);
    fclose(f);
    if (got != (size_t)n) {
        free(buf);
        diag("short read on shader file", path);
        return NULL;
    }
    buf[got] = 0;
    return buf;
}

static WGPUShaderModule create_shader_module(GeCtx *c, const char *code, const char *label) {
    WGPUShaderSourceWGSL wgsl = WGPU_SHADER_SOURCE_WGSL_INIT;
    wgsl.code = sv(code);
    WGPUShaderModuleDescriptor desc = WGPU_SHADER_MODULE_DESCRIPTOR_INIT;
    desc.label = sv(label);
    desc.nextInChain = &wgsl.chain;
    return wgpuDeviceCreateShaderModule(c->device, &desc);
}

/* ------------------------------------------------------- pending compute */

static int encode_pending_compute(GeCtx *c, WGPUCommandEncoder enc) {
    if (c->pending_count == 0) return 0;
    WGPUComputePassDescriptor pd = WGPU_COMPUTE_PASS_DESCRIPTOR_INIT;
    pd.label = sv("ge compute pass");
    WGPUPassTimestampWrites ctw = WGPU_PASS_TIMESTAMP_WRITES_INIT;
    if (c->ts_query_set) {
        ctw.querySet = c->ts_query_set;
        ctw.beginningOfPassWriteIndex = 0u;
        ctw.endOfPassWriteIndex = 1u;
        pd.timestampWrites = &ctw;
    }
    WGPUComputePassEncoder pass = wgpuCommandEncoderBeginComputePass(enc, &pd);
    if (!pass) { diag("begin compute pass failed", NULL); return -1; }
    WGPUComputePipeline last_pipe = NULL;
    for (uint32_t i = 0; i < c->pending_count; i++) {
        const GePendingDispatch *op = &c->pending[i];
        if (op->pipe != last_pipe) {
            wgpuComputePassEncoderSetPipeline(pass, op->pipe);
            last_pipe = op->pipe;
        }
        wgpuComputePassEncoderSetBindGroup(pass, 0, op->bg, 1, &op->dyn_offset);
        wgpuComputePassEncoderDispatchWorkgroups(pass, op->x, op->y, op->z);
    }
    wgpuComputePassEncoderEnd(pass);
    wgpuComputePassEncoderRelease(pass);
    return 0;
}

static void upload_uniform_arena(GeCtx *c) {
    if (c->uniform_count > 0) {
        wgpuQueueWriteBuffer(c->queue, c->arena, 0, c->uniform_cpu,
                             (size_t)c->uniform_count * (size_t)c->uniform_stride);
    }
}

static int flush_pending(GeCtx *c) {
    if (c->pending_count == 0) return 0;
    WGPUCommandEncoder enc = wgpuDeviceCreateCommandEncoder(c->device, NULL);
    if (!enc) { diag("create command encoder failed", NULL); return -1; }
    if (encode_pending_compute(c, enc) != 0) {
        wgpuCommandEncoderRelease(enc);
        return -1;
    }
    WGPUCommandBuffer cmd = wgpuCommandEncoderFinish(enc, NULL);
    wgpuCommandEncoderRelease(enc);
    if (!cmd) { diag("finish command encoder failed", NULL); return -1; }
    upload_uniform_arena(c);
    wgpuQueueSubmit(c->queue, 1, &cmd);
    wgpuCommandBufferRelease(cmd);
    c->pending_count = 0;
    c->uniform_count = 0;
    return 0;
}

static void store_u32_le(uint8_t *dst, uint32_t v) {
    dst[0] = (uint8_t)(v & 0xFFu);
    dst[1] = (uint8_t)((v >> 8) & 0xFFu);
    dst[2] = (uint8_t)((v >> 16) & 0xFFu);
    dst[3] = (uint8_t)((v >> 24) & 0xFFu);
}

static int snapshot_uniform(GeCtx *c, uint32_t buf_slot, uint32_t *out_offset) {
    if (c->uniform_count >= c->uniform_slots) {
        if (flush_pending(c) != 0) return -1;
        if (c->uniform_count >= c->uniform_slots) return -1;
    }
    uint32_t idx = c->uniform_count++;
    uint8_t *dst = c->uniform_cpu + (size_t)idx * (size_t)c->uniform_stride;
    memset(dst, 0, c->uniform_stride);
    if (buf_slot == GE_UNIFORM_NONE) {
        memcpy(dst, c->default_uniform_shadow, GE_UNIFORM_SIZE);
    } else if (buf_slot < GE_MAX_BUFFERS) {
        GeBuffer *b = &c->buffers[buf_slot];
        if (b->valid && b->shadow) {
            uint32_t n = b->size < GE_UNIFORM_SIZE ? b->size : GE_UNIFORM_SIZE;
            memcpy(dst, b->shadow, n);
        }
    }
    *out_offset = idx * c->uniform_stride;
    return 0;
}

/* ------------------------------------------------------------- surface */

static WGPUSurface create_surface_from_sdl(GeCtx *c, uint64_t sdl_window) {
    c->window = (SDL_Window *)(uintptr_t)sdl_window;
    SDL_PropertiesID props = SDL_GetWindowProperties(c->window);
    if (props == 0) {
        diag("SDL_GetWindowProperties failed", SDL_GetError());
        return NULL;
    }
    WGPUSurfaceDescriptor sd = WGPU_SURFACE_DESCRIPTOR_INIT;
    sd.label = sv("ge SDL surface");
    WGPUSurfaceSourceWaylandSurface wl = WGPU_SURFACE_SOURCE_WAYLAND_SURFACE_INIT;
    WGPUSurfaceSourceXlibWindow x11 = WGPU_SURFACE_SOURCE_XLIB_WINDOW_INIT;
    WGPUSurfaceSourceWindowsHWND win = WGPU_SURFACE_SOURCE_WINDOWS_HWND_INIT;

    void *wl_display = SDL_GetPointerProperty(props, SDL_PROP_WINDOW_WAYLAND_DISPLAY_POINTER, NULL);
    void *wl_surface = SDL_GetPointerProperty(props, SDL_PROP_WINDOW_WAYLAND_SURFACE_POINTER, NULL);
    void *x_display = SDL_GetPointerProperty(props, SDL_PROP_WINDOW_X11_DISPLAY_POINTER, NULL);
    Sint64 x_window = SDL_GetNumberProperty(props, SDL_PROP_WINDOW_X11_WINDOW_NUMBER, 0);
    void *hwnd = SDL_GetPointerProperty(props, SDL_PROP_WINDOW_WIN32_HWND_POINTER, NULL);

    if (wl_display && wl_surface) {
        wl.display = wl_display;
        wl.surface = wl_surface;
        sd.nextInChain = &wl.chain;
        fprintf(stderr, "ge: surface from Wayland display=%p surface=%p\n", wl_display, wl_surface);
    } else if (x_display && x_window != 0) {
        x11.display = x_display;
        x11.window = (uint64_t)x_window;
        sd.nextInChain = &x11.chain;
        fprintf(stderr, "ge: surface from X11 display=%p window=%llu\n",
                x_display, (unsigned long long)x_window);
    } else if (hwnd) {
        win.hwnd = hwnd;
        sd.nextInChain = &win.chain;
        fprintf(stderr, "ge: surface from Win32 hwnd=%p\n", hwnd);
    } else {
        diag("no Wayland/X11/Win32 native window handles", NULL);
        return NULL;
    }
    WGPUSurface s = wgpuInstanceCreateSurface(c->instance, &sd);
    if (!s) diag("wgpuInstanceCreateSurface failed", NULL);
    return s;
}

static int configure_surface(GeCtx *c) {
    if (!c->surface) return 0;
    int w = 0, h = 0;
    if (c->window) SDL_GetWindowSize(c->window, &w, &h);
    if (w < 1) w = 1;
    if (h < 1) h = 1;
    WGPUSurfaceConfiguration cfg = WGPU_SURFACE_CONFIGURATION_INIT;
    cfg.device = c->device;
    cfg.format = c->surface_format;
    cfg.usage = WGPUTextureUsage_RenderAttachment;
    cfg.width = (uint32_t)w;
    cfg.height = (uint32_t)h;
    cfg.alphaMode = c->alpha_mode;
    cfg.presentMode = c->present_mode;
    wgpuSurfaceConfigure(c->surface, &cfg);
    c->surface_w = (uint32_t)w;
    c->surface_h = (uint32_t)h;
    c->surface_needs_reconfig = 0;
    return 0;
}

static int acquire_surface_texture(GeCtx *c, WGPUTexture *out_tex, WGPUTextureView *out_view) {
    if (c->pending_surface_tex) {
        (void)wgpuSurfacePresent(c->surface);
        wgpuTextureRelease(c->pending_surface_tex);
        c->pending_surface_tex = NULL;
    }
    for (int attempt = 0; attempt < 2; attempt++) {
        if (c->surface_needs_reconfig) (void)configure_surface(c);
        WGPUSurfaceTexture st = WGPU_SURFACE_TEXTURE_INIT;
        wgpuSurfaceGetCurrentTexture(c->surface, &st);
        if ((st.status == WGPUSurfaceGetCurrentTextureStatus_SuccessOptimal ||
             st.status == WGPUSurfaceGetCurrentTextureStatus_SuccessSuboptimal) && st.texture) {
            WGPUTextureView v = wgpuTextureCreateView(st.texture, NULL);
            if (!v) {
                wgpuTextureRelease(st.texture);
                diag("surface texture view creation failed", NULL);
                return -1;
            }
            *out_tex = st.texture;
            *out_view = v;
            return 0;
        }
        if (st.texture) wgpuTextureRelease(st.texture);
        if (st.status == WGPUSurfaceGetCurrentTextureStatus_Timeout ||
            (uint32_t)st.status == 0x00030001u /* wgpu-native Occluded */) {
            return GE_SKIP_FRAME;
        }
        c->surface_needs_reconfig = 1;
        (void)configure_surface(c);
    }
    diag("cannot acquire surface texture", NULL);
    return -1;
}

static int pick_headless_dims(GeCtx *c, uint32_t *w, uint32_t *h) {
    uint64_t best = 0;
    for (uint32_t i = 0; i < GE_MAX_TEXTURES; i++) {
        GeTexture *t = &c->textures[i];
        if (!t->valid || t->fmt != GE_FMT_RGBA8_UNORM) continue;
        uint64_t area = (uint64_t)t->w * (uint64_t)t->h;
        if (area > best) {
            best = area;
            *w = t->w;
            *h = t->h;
        }
    }
    return best > 0 ? 0 : -1;
}

static int ensure_offscreen(GeCtx *c, uint32_t w, uint32_t h) {
    if (c->off_tex && c->off_view && c->off_w == w && c->off_h == h) return 0;
    if (c->off_view) { wgpuTextureViewRelease(c->off_view); c->off_view = NULL; }
    if (c->off_tex) { wgpuTextureRelease(c->off_tex); c->off_tex = NULL; }
    c->off_tex = make_texture(c, w, h, WGPUTextureFormat_RGBA8Unorm,
                              WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_CopySrc,
                              "ge headless target");
    if (!c->off_tex) return -1;
    c->off_view = wgpuTextureCreateView(c->off_tex, NULL);
    if (!c->off_view) {
        wgpuTextureRelease(c->off_tex);
        c->off_tex = NULL;
        return -1;
    }
    c->off_w = w;
    c->off_h = h;
    return 0;
}

/* ------------------------------------------------------------- teardown */

static void destroy_ctx(GeCtx *c) {
    if (!c) return;
    c->magic = 0;
    if (c->pending_surface_tex) {
        wgpuTextureRelease(c->pending_surface_tex);
        c->pending_surface_tex = NULL;
    }
    if (c->surface) {
        wgpuSurfaceUnconfigure(c->surface);
        wgpuSurfaceCapabilitiesFreeMembers(c->caps);
        wgpuSurfaceRelease(c->surface);
        c->surface = NULL;
    }
    for (uint32_t i = 0; i < GE_MAX_PIPES; i++) {
        GePipe *p = &c->pipes[i];
        if (!p->valid) continue;
        if (p->is_compute) {
            if (p->compute) wgpuComputePipelineRelease(p->compute);
        } else {
            if (p->render) wgpuRenderPipelineRelease(p->render);
        }
        p->valid = 0;
    }
    for (uint32_t i = 0; i < GE_MAX_SHADERS; i++) {
        if (c->shaders[i]) { wgpuShaderModuleRelease(c->shaders[i]); c->shaders[i] = NULL; }
    }
    for (uint32_t i = 0; i < GE_MAX_BINDS; i++) {
        if (c->binds[i].valid && c->binds[i].bg) wgpuBindGroupRelease(c->binds[i].bg);
        c->binds[i].valid = 0;
        c->binds[i].bg = NULL;
    }
    for (uint32_t i = 0; i < GE_MAX_TEXTURES; i++) {
        GeTexture *t = &c->textures[i];
        if (!t->valid) continue;
        if (t->view) wgpuTextureViewRelease(t->view);
        if (t->tex) wgpuTextureRelease(t->tex);
        t->valid = 0;
    }
    for (uint32_t i = 0; i < GE_MAX_BUFFERS; i++) {
        GeBuffer *b = &c->buffers[i];
        if (!b->valid) continue;
        if (b->buf) wgpuBufferRelease(b->buf);
        free(b->shadow);
        b->shadow = NULL;
        b->valid = 0;
    }
    if (c->default_sample_view) wgpuTextureViewRelease(c->default_sample_view);
    if (c->default_sample_tex) wgpuTextureRelease(c->default_sample_tex);
    if (c->default_storage_view) wgpuTextureViewRelease(c->default_storage_view);
    if (c->default_storage_tex) wgpuTextureRelease(c->default_storage_tex);
    if (c->off_view) wgpuTextureViewRelease(c->off_view);
    if (c->off_tex) wgpuTextureRelease(c->off_tex);
    if (c->ts_resolve) wgpuBufferRelease(c->ts_resolve);
    if (c->ts_query_set) wgpuQuerySetDestroy(c->ts_query_set);
    if (c->readback_buf) wgpuBufferRelease(c->readback_buf);
    if (c->arena) wgpuBufferRelease(c->arena);
    free(c->uniform_cpu);
    free(c->pending);
    if (c->pl) wgpuPipelineLayoutRelease(c->pl);
    if (c->bgl) wgpuBindGroupLayoutRelease(c->bgl);
    if (c->queue) wgpuQueueRelease(c->queue);
    if (c->device) wgpuDeviceRelease(c->device);
    if (c->adapter) wgpuAdapterRelease(c->adapter);
    if (c->instance) wgpuInstanceRelease(c->instance);
    free(c);
}

/* --------------------------------------------------------------- create */

static int build_layout(GeCtx *c) {
    WGPUBindGroupLayoutEntry e[9];
    for (int i = 0; i < 9; i++) e[i] = WGPU_BIND_GROUP_LAYOUT_ENTRY_INIT;

    WGPUTextureBindingLayout texLayout = WGPU_TEXTURE_BINDING_LAYOUT_INIT;
    texLayout.sampleType = WGPUTextureSampleType_Float;
    texLayout.viewDimension = WGPUTextureViewDimension_2D;
    for (int i = 0; i < 3; i++) {
        e[i].binding = (uint32_t)i;
        e[i].visibility = WGPUShaderStage_Compute | WGPUShaderStage_Fragment;
        e[i].texture = texLayout;
    }
    WGPUBufferBindingLayout bufLayout = WGPU_BUFFER_BINDING_LAYOUT_INIT;
    bufLayout.type = WGPUBufferBindingType_Uniform;
    bufLayout.hasDynamicOffset = WGPU_TRUE;
    bufLayout.minBindingSize = GE_UNIFORM_SIZE;
    e[3].binding = 3;
    e[3].visibility = WGPUShaderStage_Compute | WGPUShaderStage_Fragment;
    e[3].buffer = bufLayout;

    WGPUStorageTextureBindingLayout storLayout = WGPU_STORAGE_TEXTURE_BINDING_LAYOUT_INIT;
    storLayout.access = WGPUStorageTextureAccess_WriteOnly;
    storLayout.format = WGPUTextureFormat_RGBA16Float;
    storLayout.viewDimension = WGPUTextureViewDimension_2D;
    e[4].binding = 4;
    e[4].visibility = WGPUShaderStage_Compute;
    e[4].storageTexture = storLayout;
    for (int i = 5; i <= 7; i++) {
        e[i].binding = (uint32_t)i;
        e[i].visibility = WGPUShaderStage_Compute | WGPUShaderStage_Fragment;
        e[i].texture = texLayout;
    }
    e[8].binding = 8;
    e[8].visibility = WGPUShaderStage_Compute;
    e[8].storageTexture = storLayout;

    wgpuDevicePushErrorScope(c->device, WGPUErrorFilter_Validation);
    WGPUBindGroupLayoutDescriptor bglDesc = WGPU_BIND_GROUP_LAYOUT_DESCRIPTOR_INIT;
    bglDesc.label = sv("ge fixed bgl");
    bglDesc.entryCount = 9;
    bglDesc.entries = e;
    c->bgl = wgpuDeviceCreateBindGroupLayout(c->device, &bglDesc);
    int bad = pop_scope(c, "bind group layout validation failed");
    if (bad != 0 || !c->bgl) return -1;

    WGPUPipelineLayoutDescriptor plDesc = WGPU_PIPELINE_LAYOUT_DESCRIPTOR_INIT;
    plDesc.label = sv("ge fixed pipeline layout");
    plDesc.bindGroupLayoutCount = 1;
    plDesc.bindGroupLayouts = &c->bgl;
    c->pl = wgpuDeviceCreatePipelineLayout(c->device, &plDesc);
    if (!c->pl) { diag("pipeline layout creation failed", NULL); return -1; }
    return 0;
}

uint64_t ge_create(uint64_t sdl_window) {
    GeCtx *c = (GeCtx *)calloc(1, sizeof(*c));
    if (!c) { diag("out of memory", NULL); return 0; }

    WGPUInstanceFeatureName instFeatures[1] = {WGPUInstanceFeatureName_TimedWaitAny};
    WGPUInstanceDescriptor instDesc = WGPU_INSTANCE_DESCRIPTOR_INIT;
    instDesc.requiredFeatureCount = 1;
    instDesc.requiredFeatures = instFeatures;
    c->instance = wgpuCreateInstance(&instDesc);
    if (c->instance) {
        c->timed_wait_any = 1;
    } else {
        WGPUInstanceDescriptor d2 = WGPU_INSTANCE_DESCRIPTOR_INIT;
        c->instance = wgpuCreateInstance(&d2);
        if (!c->instance) { diag("wgpuCreateInstance failed", NULL); goto fail; }
    }

    if (sdl_window != 0) {
        c->surface = create_surface_from_sdl(c, sdl_window);
        if (!c->surface) goto fail;
    }

    WGPURequestAdapterOptions adapterOpts = WGPU_REQUEST_ADAPTER_OPTIONS_INIT;
    adapterOpts.compatibleSurface = c->surface;
    adapterOpts.forceFallbackAdapter = WGPU_FALSE;
    adapterOpts.powerPreference = WGPUPowerPreference_Undefined;
    adapterOpts.backendType = WGPUBackendType_Undefined;
    adapterOpts.featureLevel = WGPUFeatureLevel_Undefined;

    AsyncResult adRes;
    memset(&adRes, 0, sizeof(adRes));
    WGPURequestAdapterCallbackInfo adCb = WGPU_REQUEST_ADAPTER_CALLBACK_INFO_INIT;
    adCb.mode = c->timed_wait_any ? WGPUCallbackMode_WaitAnyOnly : WGPUCallbackMode_AllowProcessEvents;
    adCb.callback = on_request_adapter;
    adCb.userdata1 = &adRes;
    WGPUFuture adFuture = wgpuInstanceRequestAdapter(c->instance, &adapterOpts, adCb);
    if (!wait_done(c->instance, adFuture, &adRes.done)) {
        diag("requestAdapter timed out", NULL);
        goto fail;
    }
    if (adRes.status != (int)WGPURequestAdapterStatus_Success || !adRes.adapter) {
        diag("no compatible wgpu adapter", adRes.message);
        goto fail;
    }
    c->adapter = adRes.adapter;

    WGPUAdapterInfo info = WGPU_ADAPTER_INFO_INIT;
    if (wgpuAdapterGetInfo(c->adapter, &info) == WGPUStatus_Success) {
        char dev[256], desc[256];
        copy_msg(dev, sizeof(dev), info.device);
        copy_msg(desc, sizeof(desc), info.description);
        fprintf(stderr, "ge: adapter device=%s description=%s backend=%d\n",
                dev, desc, (int)info.backendType);
        wgpuAdapterInfoFreeMembers(info);
    }

    AsyncResult devRes;
    memset(&devRes, 0, sizeof(devRes));
    WGPUFeatureName ts_features[1] = { WGPUFeatureName_TimestampQuery };
    WGPUDeviceDescriptor devDesc = WGPU_DEVICE_DESCRIPTOR_INIT;
    devDesc.label = sv("ge device");
    if (wgpuAdapterHasFeature(c->adapter, WGPUFeatureName_TimestampQuery)) {
        devDesc.requiredFeatures = ts_features;
        devDesc.requiredFeatureCount = 1u;
    }
    devDesc.deviceLostCallbackInfo.mode = WGPUCallbackMode_AllowSpontaneous;
    devDesc.deviceLostCallbackInfo.callback = on_device_lost;
    devDesc.uncapturedErrorCallbackInfo.callback = on_uncaptured_error;
    WGPURequestDeviceCallbackInfo devCb = WGPU_REQUEST_DEVICE_CALLBACK_INFO_INIT;
    devCb.mode = c->timed_wait_any ? WGPUCallbackMode_WaitAnyOnly : WGPUCallbackMode_AllowProcessEvents;
    devCb.callback = on_request_device;
    devCb.userdata1 = &devRes;
    WGPUFuture devFuture = wgpuAdapterRequestDevice(c->adapter, &devDesc, devCb);
    if (!wait_done(c->instance, devFuture, &devRes.done)) {
        diag("requestDevice timed out", NULL);
        goto fail;
    }
    if (devRes.status != (int)WGPURequestDeviceStatus_Success || !devRes.device) {
        diag("wgpu device creation failed", devRes.message);
        goto fail;
    }
    c->device = devRes.device;
    c->queue = wgpuDeviceGetQueue(c->device);
    if (!c->queue) { diag("wgpuDeviceGetQueue failed", NULL); goto fail; }

    if (c->surface) {
        WGPUSurfaceCapabilities caps = WGPU_SURFACE_CAPABILITIES_INIT;
        c->caps = caps;
        if (wgpuSurfaceGetCapabilities(c->surface, c->adapter, &c->caps) != WGPUStatus_Success ||
            c->caps.formatCount == 0) {
            diag("wgpuSurfaceGetCapabilities failed", NULL);
            goto fail;
        }
        c->surface_format = c->caps.formats[0];
        c->present_mode = WGPUPresentMode_Fifo;
        for (size_t i = 0; i < c->caps.presentModeCount; i++) {
            if (c->caps.presentModes[i] == WGPUPresentMode_Mailbox) {
                c->present_mode = WGPUPresentMode_Mailbox;
                break;
            }
        }
        c->alpha_mode = WGPUCompositeAlphaMode_Auto;
        if (configure_surface(c) != 0) goto fail;
    }

    if (build_layout(c) != 0) goto fail;

    /* Uniform arena with per-dispatch snapshots (binding 3 dynamic offset). */
    uint32_t align = 256;
    WGPULimits limits = WGPU_LIMITS_INIT;
    if (wgpuDeviceGetLimits(c->device, &limits) == WGPUStatus_Success &&
        limits.minUniformBufferOffsetAlignment > 0) {
        align = limits.minUniformBufferOffsetAlignment;
    }
    if (align > GE_UNIFORM_SIZE * 8u) align = GE_UNIFORM_SIZE;
    c->uniform_stride = ((GE_UNIFORM_SIZE + align - 1u) / align) * align;
    if (c->uniform_stride < GE_UNIFORM_SIZE) c->uniform_stride = GE_UNIFORM_SIZE;
    c->uniform_slots = GE_UNIFORM_SLOTS;
    c->arena = make_buffer(c, (uint64_t)c->uniform_slots * (uint64_t)c->uniform_stride,
                           WGPUBufferUsage_Uniform | WGPUBufferUsage_CopyDst, "ge uniform arena");
    c->uniform_cpu = (uint8_t *)calloc((size_t)c->uniform_slots, (size_t)c->uniform_stride);
    c->pending = (GePendingDispatch *)calloc((size_t)c->uniform_slots, sizeof(GePendingDispatch));
    if (!c->arena || !c->uniform_cpu || !c->pending) {
        diag("uniform arena allocation failed", NULL);
        goto fail;
    }

    /* Defaults used for omitted bind group entries. */
    c->default_sample_tex = make_texture(c, 1, 1, WGPUTextureFormat_RGBA8Unorm,
                                         WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst,
                                         "ge default sample");
    c->default_storage_tex = make_texture(c, 1, 1, WGPUTextureFormat_RGBA16Float,
                                          WGPUTextureUsage_StorageBinding | WGPUTextureUsage_CopyDst,
                                          "ge default storage");
    if (!c->default_sample_tex || !c->default_storage_tex) goto fail;
    c->default_sample_view = wgpuTextureCreateView(c->default_sample_tex, NULL);
    c->default_storage_view = wgpuTextureCreateView(c->default_storage_tex, NULL);
    if (!c->default_sample_view || !c->default_storage_view) goto fail;

    if (wgpuDeviceHasFeature(c->device, WGPUFeatureName_TimestampQuery)) {
        WGPUQuerySetDescriptor qsd = WGPU_QUERY_SET_DESCRIPTOR_INIT;
        qsd.label = sv("ge timestamps");
        qsd.type = WGPUQueryType_Timestamp;
        qsd.count = 4u;
        c->ts_query_set = wgpuDeviceCreateQuerySet(c->device, &qsd);
        if (c->ts_query_set) {
            c->ts_resolve = make_buffer(c, 4u * sizeof(uint64_t),
                                        WGPUBufferUsage_QueryResolve |
                                        WGPUBufferUsage_CopySrc | WGPUBufferUsage_CopyDst,
                                        "ge timestamp resolve");
        }
    }

    c->magic = GE_MAGIC;
    fprintf(stderr, "ge: created (%s, present=%s, uniform stride=%u, timestamps=%s)\n",
            c->surface ? "surface" : "headless",
            c->surface ? (c->present_mode == WGPUPresentMode_Mailbox ? "Mailbox" : "Fifo") : "none",
            c->uniform_stride,
            c->ts_query_set && c->ts_resolve ? "on" : "off");
    return (uint64_t)(uintptr_t)c;

fail:
    diag("init failed", NULL);
    destroy_ctx(c);
    return 0;
}

void ge_destroy(uint64_t ctx) {
    GeCtx *c = get_ctx(ctx);
    if (!c) return;
    destroy_ctx(c);
}

/* -------------------------------------------------------------- shaders */

int ge_shader(uint64_t ctx, uint32_t slot, const char *wgsl_path) {
    GeCtx *c = get_ctx(ctx);
    if (!c) { diag("invalid context", NULL); return -1; }
    if (slot >= GE_MAX_SHADERS) { diag("shader slot out of range", NULL); return -1; }
    if (!wgsl_path || !wgsl_path[0]) { diag("invalid shader path", NULL); return -1; }
    if (flush_pending(c) != 0) return -1;

    char *code = read_file_text(wgsl_path);
    if (!code) return -1;

    wgpuDevicePushErrorScope(c->device, WGPUErrorFilter_Validation);
    WGPUShaderModule m = create_shader_module(c, code, wgsl_path);
    int bad = pop_scope(c, "shader validation failed");
    free(code);
    if (bad != 0 || !m) {
        if (m) wgpuShaderModuleRelease(m);
        return -1;
    }
    if (c->shaders[slot]) wgpuShaderModuleRelease(c->shaders[slot]);
    c->shaders[slot] = m;
    return 0;
}

int ge_pipeline(uint64_t ctx, uint32_t slot, uint32_t compute, const char *entry_point) {
    GeCtx *c = get_ctx(ctx);
    if (!c) { diag("invalid context", NULL); return -1; }
    if (slot >= GE_MAX_PIPES) { diag("pipeline slot out of range", NULL); return -1; }
    if (!c->shaders[slot]) { diag("pipeline: shader slot is empty", NULL); return -1; }
    if (flush_pending(c) != 0) return -1;

    const char *ep = (entry_point && entry_point[0]) ? entry_point : (compute ? "cs" : "fs");

    wgpuDevicePushErrorScope(c->device, WGPUErrorFilter_Validation);
    WGPUComputePipeline cp = NULL;
    WGPURenderPipeline rp = NULL;
    WGPUTextureFormat target_fmt = WGPUTextureFormat_RGBA8Unorm;
    int ok = 0;

    if (compute) {
        WGPUComputePipelineDescriptor pd = WGPU_COMPUTE_PIPELINE_DESCRIPTOR_INIT;
        pd.label = sv("ge compute pipeline");
        pd.layout = c->pl;
        pd.compute.module = c->shaders[slot];
        pd.compute.entryPoint = sv(ep);
        cp = wgpuDeviceCreateComputePipeline(c->device, &pd);
        ok = cp != NULL;
    } else {
        target_fmt = c->surface ? c->surface_format : WGPUTextureFormat_RGBA8Unorm;
        WGPUColorTargetState ct = WGPU_COLOR_TARGET_STATE_INIT;
        ct.format = target_fmt;
        ct.blend = NULL;
        ct.writeMask = WGPUColorWriteMask_All;
        WGPUFragmentState frag = WGPU_FRAGMENT_STATE_INIT;
        frag.module = c->shaders[slot];
        frag.entryPoint = sv(ep);
        frag.targetCount = 1;
        frag.targets = &ct;
        WGPURenderPipelineDescriptor pd = WGPU_RENDER_PIPELINE_DESCRIPTOR_INIT;
        pd.label = sv("ge render pipeline");
        pd.layout = c->pl;
        pd.vertex.module = c->shaders[slot];
        pd.vertex.entryPoint = sv("vs");
        pd.vertex.bufferCount = 0;
        pd.vertex.buffers = NULL;
        pd.primitive.topology = WGPUPrimitiveTopology_TriangleList;
        pd.primitive.cullMode = WGPUCullMode_None;
        pd.primitive.frontFace = WGPUFrontFace_CCW;
        pd.multisample.count = 1;
        pd.multisample.mask = 0xFFFFFFFFu;
        pd.fragment = &frag;
        pd.depthStencil = NULL;
        rp = wgpuDeviceCreateRenderPipeline(c->device, &pd);
        ok = rp != NULL;
    }
    int bad = pop_scope(c, "pipeline validation failed");
    if (bad != 0 || !ok) {
        if (cp) wgpuComputePipelineRelease(cp);
        if (rp) wgpuRenderPipelineRelease(rp);
        diag("pipeline rejected; keeping previous pipeline", NULL);
        return -1;
    }

    GePipe *p = &c->pipes[slot];
    if (p->valid) {
        if (p->is_compute) {
            if (p->compute) wgpuComputePipelineRelease(p->compute);
        } else {
            if (p->render) wgpuRenderPipelineRelease(p->render);
        }
    }
    memset(p, 0, sizeof(*p));
    p->valid = 1;
    p->is_compute = compute ? 1 : 0;
    p->target_format = target_fmt;
    if (compute) p->compute = cp;
    else p->render = rp;
    return 0;
}

/* ------------------------------------------------------------- textures */

int ge_texture(uint64_t ctx, uint32_t slot, uint32_t w, uint32_t h,
               uint32_t fmt, uint32_t usage) {
    GeCtx *c = get_ctx(ctx);
    if (!c) { diag("invalid context", NULL); return -1; }
    if (slot >= GE_MAX_TEXTURES) { diag("texture slot out of range", NULL); return -1; }
    if (w == 0 || h == 0) { diag("texture dimensions must be nonzero", NULL); return -1; }
    if (fmt > GE_FMT_RGBA16_FLOAT) { diag("unknown texture format", NULL); return -1; }
    if ((usage & ~(GE_USAGE_SAMPLED | GE_USAGE_STORAGE | GE_USAGE_RENDER |
                   GE_USAGE_COPY_SRC | GE_USAGE_COPY_DST)) != 0) {
        diag("unknown texture usage bits", NULL);
        return -1;
    }
    WGPUTextureUsage wusage = (WGPUTextureUsage)0;
    if (usage & GE_USAGE_SAMPLED) wusage |= WGPUTextureUsage_TextureBinding;
    if (usage & GE_USAGE_STORAGE) wusage |= WGPUTextureUsage_StorageBinding;
    if (usage & GE_USAGE_RENDER) wusage |= WGPUTextureUsage_RenderAttachment;
    if (usage & GE_USAGE_COPY_SRC) wusage |= WGPUTextureUsage_CopySrc;
    if (usage & GE_USAGE_COPY_DST) wusage |= WGPUTextureUsage_CopyDst;
    if (wusage == 0) { diag("texture usage is empty", NULL); return -1; }
    WGPUTextureFormat wfmt = fmt == GE_FMT_RGBA8_UNORM ?
        WGPUTextureFormat_RGBA8Unorm : WGPUTextureFormat_RGBA16Float;

    if (flush_pending(c) != 0) return -1;

    wgpuDevicePushErrorScope(c->device, WGPUErrorFilter_Validation);
    WGPUTexture tex = make_texture(c, w, h, wfmt, wusage, "ge texture");
    WGPUTextureView view = tex ? wgpuTextureCreateView(tex, NULL) : NULL;
    int bad = pop_scope(c, "texture validation failed");
    if (bad != 0 || !tex || !view) {
        if (view) wgpuTextureViewRelease(view);
        if (tex) wgpuTextureRelease(tex);
        return -1;
    }

    GeTexture *t = &c->textures[slot];
    if (t->valid) {
        if (t->view) wgpuTextureViewRelease(t->view);
        if (t->tex) wgpuTextureRelease(t->tex);
    }
    c->tex_gen++;
    if (c->tex_gen == 0) c->tex_gen = 1;
    t->valid = 1;
    t->w = w;
    t->h = h;
    t->fmt = fmt;
    t->usage = usage;
    t->gen = c->tex_gen;
    t->tex = tex;
    t->view = view;
    return 0;
}

int ge_buffer(uint64_t ctx, uint32_t slot, uint32_t bytes) {
    GeCtx *c = get_ctx(ctx);
    if (!c) { diag("invalid context", NULL); return -1; }
    if (slot >= GE_MAX_BUFFERS) { diag("buffer slot out of range", NULL); return -1; }
    uint32_t size = bytes < GE_UNIFORM_SIZE ? GE_UNIFORM_SIZE : bytes;
    if (flush_pending(c) != 0) return -1;

    wgpuDevicePushErrorScope(c->device, WGPUErrorFilter_Validation);
    WGPUBuffer buf = make_buffer(c, size,
                                 WGPUBufferUsage_Uniform | WGPUBufferUsage_Storage |
                                 WGPUBufferUsage_CopyDst | WGPUBufferUsage_CopySrc,
                                 "ge buffer");
    int bad = pop_scope(c, "buffer validation failed");
    if (bad != 0 || !buf) {
        if (buf) wgpuBufferRelease(buf);
        return -1;
    }
    uint8_t *shadow = (uint8_t *)calloc(1, size);
    if (!shadow) {
        wgpuBufferRelease(buf);
        diag("out of memory for buffer shadow", NULL);
        return -1;
    }
    GeBuffer *b = &c->buffers[slot];
    if (b->valid) {
        if (b->buf) wgpuBufferRelease(b->buf);
        free(b->shadow);
    }
    b->valid = 1;
    b->size = size;
    b->shadow = shadow;
    b->buf = buf;
    return 0;
}

int ge_upload_tex(uint64_t ctx, uint32_t slot, const uint8_t *rgba, uint32_t len) {
    GeCtx *c = get_ctx(ctx);
    if (!c) { diag("invalid context", NULL); return -1; }
    if (slot >= GE_MAX_TEXTURES || !c->textures[slot].valid) {
        diag("upload_tex: invalid texture slot", NULL);
        return -1;
    }
    GeTexture *t = &c->textures[slot];
    if (!rgba) { diag("upload_tex: null data", NULL); return -1; }
    if (!(t->usage & GE_USAGE_COPY_DST)) {
        diag("upload_tex: texture lacks COPY_DST usage", NULL);
        return -1;
    }
    uint32_t bpp = t->fmt == GE_FMT_RGBA16_FLOAT ? 8u : 4u;
    uint64_t need = (uint64_t)t->w * (uint64_t)t->h * (uint64_t)bpp;
    if ((uint64_t)len != need) {
        diag("upload_tex: length does not match texture size", NULL);
        return -1;
    }
    if (flush_pending(c) != 0) return -1;

    WGPUTexelCopyTextureInfo dest = WGPU_TEXEL_COPY_TEXTURE_INFO_INIT;
    dest.texture = t->tex;
    dest.mipLevel = 0;
    dest.origin = (WGPUOrigin3D){0, 0, 0};
    dest.aspect = WGPUTextureAspect_All;
    WGPUTexelCopyBufferLayout layout = WGPU_TEXEL_COPY_BUFFER_LAYOUT_INIT;
    layout.offset = 0;
    layout.bytesPerRow = t->w * bpp;
    layout.rowsPerImage = t->h;
    WGPUExtent3D ext = {t->w, t->h, 1};
    wgpuQueueWriteTexture(c->queue, &dest, rgba, (size_t)len, &layout, &ext);
    return 0;
}

int ge_upload_tex_rect(uint64_t ctx, uint32_t slot, uint32_t x, uint32_t y,
                       uint32_t w, uint32_t h, const uint8_t *rgba,
                       uint32_t row_bytes) {
    GeCtx *c = get_ctx(ctx);
    if (!c) { diag("invalid context", NULL); return -1; }
    if (slot >= GE_MAX_TEXTURES || !c->textures[slot].valid) {
        diag("upload_tex_rect: invalid texture slot", NULL);
        return -1;
    }
    GeTexture *t = &c->textures[slot];
    if (!rgba) { diag("upload_tex_rect: null data", NULL); return -1; }
    if (w == 0 || h == 0) { diag("upload_tex_rect: zero extent", NULL); return -1; }
    if ((uint64_t)x + (uint64_t)w > (uint64_t)t->w ||
        (uint64_t)y + (uint64_t)h > (uint64_t)t->h) {
        diag("upload_tex_rect: rect out of bounds", NULL);
        return -1;
    }
    if (!(t->usage & GE_USAGE_COPY_DST)) {
        diag("upload_tex_rect: texture lacks COPY_DST usage", NULL);
        return -1;
    }
    if (t->fmt != GE_FMT_RGBA8_UNORM && t->fmt != GE_FMT_RGBA16_FLOAT) {
        diag("upload_tex_rect: unsupported texture format", NULL);
        return -1;
    }
    uint32_t bpp = t->fmt == GE_FMT_RGBA16_FLOAT ? 8u : 4u;
    if ((uint64_t)row_bytes < (uint64_t)w * (uint64_t)bpp) {
        diag("upload_tex_rect: row_bytes too small", NULL);
        return -1;
    }
    if (flush_pending(c) != 0) return -1;

    WGPUTexelCopyTextureInfo dest = WGPU_TEXEL_COPY_TEXTURE_INFO_INIT;
    dest.texture = t->tex;
    dest.mipLevel = 0;
    dest.origin = (WGPUOrigin3D){x, y, 0};
    dest.aspect = WGPUTextureAspect_All;
    WGPUTexelCopyBufferLayout layout = WGPU_TEXEL_COPY_BUFFER_LAYOUT_INIT;
    layout.offset = 0;
    layout.bytesPerRow = row_bytes;
    layout.rowsPerImage = h;
    WGPUExtent3D ext = {w, h, 1};
    wgpuQueueWriteTexture(c->queue, &dest, rgba,
                          (size_t)row_bytes * (size_t)h, &layout, &ext);
    return 0;
}

int ge_upload_buf(uint64_t ctx, uint32_t slot, const uint8_t *data, uint32_t len) {
    GeCtx *c = get_ctx(ctx);
    if (!c) { diag("invalid context", NULL); return -1; }
    if (slot >= GE_MAX_BUFFERS || !c->buffers[slot].valid) {
        diag("upload_buf: invalid buffer slot", NULL);
        return -1;
    }
    GeBuffer *b = &c->buffers[slot];
    if (len > 0 && !data) { diag("upload_buf: null data", NULL); return -1; }
    if (len > b->size) { diag("upload_buf: length exceeds buffer size", NULL); return -1; }
    if (len > 0) memcpy(b->shadow, data, len);
    return 0;
}

int ge_set_u32(uint64_t ctx, uint32_t slot, uint32_t offset, uint32_t val) {
    GeCtx *c = get_ctx(ctx);
    if (!c) { diag("invalid context", NULL); return -1; }
    if (slot >= GE_MAX_BUFFERS || !c->buffers[slot].valid) {
        diag("set_u32: invalid buffer slot", NULL);
        return -1;
    }
    GeBuffer *b = &c->buffers[slot];
    if (offset + 4u > b->size) { diag("set_u32: out of range", NULL); return -1; }
    memcpy(b->shadow + offset, &val, 4u);
    return 0;
}

int ge_set_f32(uint64_t ctx, uint32_t slot, uint32_t offset, float val) {
    uint32_t bits = 0;
    memcpy(&bits, &val, sizeof(bits));
    return ge_set_u32(ctx, slot, offset, bits);
}

/* --------------------------------------------------------- bind groups */

int ge_bind(uint64_t ctx, uint32_t slot, const uint32_t *res, uint32_t count) {
    GeCtx *c = get_ctx(ctx);
    if (!c) { diag("invalid context", NULL); return -1; }
    if (slot >= GE_MAX_BINDS) { diag("bind slot out of range", NULL); return -1; }
    if (count > 9u) { diag("bind: count must be <= 9", NULL); return -1; }
    if (count > 0 && !res) { diag("bind: null resource list", NULL); return -1; }
    if (flush_pending(c) != 0) return -1;

    WGPUBindGroupEntry e[9];
    for (int i = 0; i < 9; i++) e[i] = WGPU_BIND_GROUP_ENTRY_INIT;
    uint32_t uniform_slot = GE_UNIFORM_NONE;

    for (uint32_t i = 0; i < 9; i++) {
        e[i].binding = i;
        if (i < count) {
            uint32_t s = res[i];
            if (i == 3) {
                if (s >= GE_MAX_BUFFERS || !c->buffers[s].valid) {
                    diag("bind: invalid uniform buffer slot at binding 3", NULL);
                    return -1;
                }
                uniform_slot = s;
            } else {
                if (s >= GE_MAX_TEXTURES || !c->textures[s].valid) {
                    diag("bind: invalid texture slot", NULL);
                    return -1;
                }
                GeTexture *t = &c->textures[s];
                if (i == 4 || i == 8) {
                    if (t->fmt != GE_FMT_RGBA16_FLOAT || !(t->usage & GE_USAGE_STORAGE)) {
                        diag("bind: binding 4/8 needs rgba16float storage texture", NULL);
                        return -1;
                    }
                } else if (!(t->usage & GE_USAGE_SAMPLED)) {
                    diag("bind: sampled texture lacks SAMPLED usage", NULL);
                    return -1;
                }
            }
        }
    }

    for (uint32_t i = 0; i < 3; i++) {
        if (i < count) e[i].textureView = c->textures[res[i]].view;
        else e[i].textureView = c->default_sample_view;
    }
    e[3].buffer = c->arena;
    e[3].offset = 0;
    e[3].size = GE_UNIFORM_SIZE;
    if (count > 4) e[4].textureView = c->textures[res[4]].view;
    else e[4].textureView = c->default_storage_view;
    if (count > 5) e[5].textureView = c->textures[res[5]].view;
    else e[5].textureView = c->default_sample_view;
    if (count > 6) e[6].textureView = c->textures[res[6]].view;
    else e[6].textureView = c->default_sample_view;
    if (count > 7) e[7].textureView = c->textures[res[7]].view;
    else e[7].textureView = c->default_sample_view;
    if (count > 8) e[8].textureView = c->textures[res[8]].view;
    else e[8].textureView = c->default_storage_view;

    wgpuDevicePushErrorScope(c->device, WGPUErrorFilter_Validation);
    WGPUBindGroupDescriptor bgd = WGPU_BIND_GROUP_DESCRIPTOR_INIT;
    bgd.label = sv("ge bind group");
    bgd.layout = c->bgl;
    bgd.entryCount = 9;
    bgd.entries = e;
    WGPUBindGroup bg = wgpuDeviceCreateBindGroup(c->device, &bgd);
    int bad = pop_scope(c, "bind group validation failed");
    if (bad != 0 || !bg) {
        if (bg) wgpuBindGroupRelease(bg);
        return -1;
    }

    if (c->binds[slot].valid && c->binds[slot].bg) wgpuBindGroupRelease(c->binds[slot].bg);
    c->binds[slot].valid = 1;
    c->binds[slot].bg = bg;
    c->binds[slot].uniform_slot = uniform_slot;
    return 0;
}

/* ------------------------------------------------------------ dispatch */

static int enqueue_compute_dispatch(GeCtx *c, uint32_t pipe, uint32_t bind,
                                    uint32_t x, uint32_t y, uint32_t z) {
    if (pipe >= GE_MAX_PIPES || !c->pipes[pipe].valid || !c->pipes[pipe].is_compute) {
        diag("dispatch: invalid compute pipeline slot", NULL);
        return -1;
    }
    if (bind >= GE_MAX_BINDS || !c->binds[bind].valid) {
        diag("dispatch: invalid bind slot", NULL);
        return -1;
    }
    if (x == 0 || y == 0 || z == 0) return 0;
    if (c->pending_count >= c->uniform_slots) {
        if (flush_pending(c) != 0) return -1;
    }
    uint32_t dyn = 0;
    if (snapshot_uniform(c, c->binds[bind].uniform_slot, &dyn) != 0) return -1;
    if (c->pending_count >= c->uniform_slots) {
        diag("dispatch: pending batch full", NULL);
        return -1;
    }
    GePendingDispatch *op = &c->pending[c->pending_count++];
    op->pipe = c->pipes[pipe].compute;
    op->bg = c->binds[bind].bg;
    op->x = x;
    op->y = y;
    op->z = z;
    op->dyn_offset = dyn;
    return 0;
}

int ge_dispatch(uint64_t ctx, uint32_t pipe, uint32_t bind,
                uint32_t x, uint32_t y, uint32_t z) {
    GeCtx *c = get_ctx(ctx);
    if (!c) { diag("invalid context", NULL); return -1; }
    return enqueue_compute_dispatch(c, pipe, bind, x, y, z);
}

int ge_sweep(uint64_t ctx, uint32_t pipe, uint32_t bind_even, uint32_t bind_odd,
             uint32_t steps, uint32_t gx, uint32_t gy, uint32_t gz,
             uint32_t step_offset) {
    GeCtx *c = get_ctx(ctx);
    if (!c) { diag("invalid context", NULL); return -1; }
    if (pipe >= GE_MAX_PIPES || !c->pipes[pipe].valid || !c->pipes[pipe].is_compute) {
        diag("sweep: invalid compute pipeline slot", NULL);
        return -1;
    }
    if (bind_even >= GE_MAX_BINDS || !c->binds[bind_even].valid ||
        bind_odd >= GE_MAX_BINDS || !c->binds[bind_odd].valid) {
        diag("sweep: invalid bind slot", NULL);
        return -1;
    }
    if ((uint64_t)step_offset + 4u > (uint64_t)GE_UNIFORM_SIZE) {
        diag("sweep: step offset out of range", NULL);
        return -1;
    }
    if (gx == 0 || gy == 0 || gz == 0) return 0;
    for (uint32_t s = 0; s < steps; s++) {
        uint32_t bslot = (s & 1u) ? bind_odd : bind_even;
        uint32_t uslot = c->binds[bslot].uniform_slot;
        if (uslot == GE_UNIFORM_NONE) {
            store_u32_le(c->default_uniform_shadow + step_offset, s);
        } else {
            if (uslot >= GE_MAX_BUFFERS || !c->buffers[uslot].valid ||
                !c->buffers[uslot].shadow) {
                diag("sweep: uniform buffer slot is not valid", NULL);
                return -1;
            }
            store_u32_le(c->buffers[uslot].shadow + step_offset, s);
        }
        if (enqueue_compute_dispatch(c, pipe, bslot, gx, gy, gz) != 0) return -1;
    }
    return 0;
}

/* ---------------------------------------------------------------- draw */

int ge_draw(uint64_t ctx, uint32_t pipe, uint32_t bind, uint32_t target_tex) {
    GeCtx *c = get_ctx(ctx);
    if (!c) { diag("invalid context", NULL); return -1; }
    if (pipe >= GE_MAX_PIPES || !c->pipes[pipe].valid || c->pipes[pipe].is_compute) {
        diag("draw: invalid render pipeline slot", NULL);
        return -1;
    }
    if (bind >= GE_MAX_BINDS || !c->binds[bind].valid) {
        diag("draw: invalid bind slot", NULL);
        return -1;
    }
    GePipe *p = &c->pipes[pipe];
    GeBind *bg = &c->binds[bind];

    WGPUTexture target_handle = NULL;
    WGPUTextureView target_view = NULL;
    WGPUTextureView temp_view = NULL;
    uint32_t tw = 0, th = 0, tfmt = GE_FMT_RGBA8_UNORM;
    int is_surface = 0, is_internal = 0;
    uint32_t slot_idx = 0, slot_gen = 0;

    if (target_tex == 0) {
        if (c->surface) {
            WGPUTexture stex = NULL;
            WGPUTextureView sview = NULL;
            int r = acquire_surface_texture(c, &stex, &sview);
            if (r == GE_SKIP_FRAME) return 0;
            if (r != 0) return -1;
            target_handle = stex;
            temp_view = sview;
            target_view = sview;
            tw = c->surface_w;
            th = c->surface_h;
            tfmt = (c->surface_format == WGPUTextureFormat_RGBA16Float) ?
                   GE_FMT_RGBA16_FLOAT : GE_FMT_RGBA8_UNORM;
            is_surface = 1;
        } else {
            uint32_t w = 0, h = 0;
            if (pick_headless_dims(c, &w, &h) != 0) {
                diag("draw: no RGBA8 texture available to size headless target", NULL);
                return -1;
            }
            if (ensure_offscreen(c, w, h) != 0) return -1;
            target_handle = c->off_tex;
            target_view = c->off_view;
            tw = c->off_w;
            th = c->off_h;
            tfmt = GE_FMT_RGBA8_UNORM;
            is_internal = 1;
        }
    } else {
        if (target_tex >= GE_MAX_TEXTURES || !c->textures[target_tex].valid) {
            diag("draw: invalid target texture slot", NULL);
            return -1;
        }
        GeTexture *t = &c->textures[target_tex];
        if (!(t->usage & GE_USAGE_RENDER)) {
            diag("draw: target texture lacks RENDER usage", NULL);
            return -1;
        }
        target_handle = t->tex;
        target_view = t->view;
        tw = t->w;
        th = t->h;
        tfmt = t->fmt;
        slot_idx = target_tex;
        slot_gen = t->gen;
    }

    WGPUTextureFormat want_fmt = c->surface ? c->surface_format : WGPUTextureFormat_RGBA8Unorm;
    WGPUTextureFormat actual_fmt = WGPUTextureFormat_RGBA8Unorm;
    if (is_surface) actual_fmt = c->surface_format;
    else if (!is_internal) {
        actual_fmt = (tfmt == GE_FMT_RGBA16_FLOAT) ?
                     WGPUTextureFormat_RGBA16Float : WGPUTextureFormat_RGBA8Unorm;
    }
    if (p->target_format != actual_fmt || p->target_format != want_fmt) {
        diag("draw: pipeline target format does not match current target", NULL);
        if (temp_view) wgpuTextureViewRelease(temp_view);
        if (is_surface && target_handle) wgpuTextureRelease(target_handle);
        return -1;
    }

    uint32_t dyn = 0;
    if (snapshot_uniform(c, bg->uniform_slot, &dyn) != 0) {
        if (temp_view) wgpuTextureViewRelease(temp_view);
        if (is_surface && target_handle) wgpuTextureRelease(target_handle);
        return -1;
    }

    WGPUCommandEncoder enc = wgpuDeviceCreateCommandEncoder(c->device, NULL);
    if (!enc) {
        diag("draw: create command encoder failed", NULL);
        if (temp_view) wgpuTextureViewRelease(temp_view);
        if (is_surface && target_handle) wgpuTextureRelease(target_handle);
        return -1;
    }
    if (encode_pending_compute(c, enc) != 0) {
        wgpuCommandEncoderRelease(enc);
        if (temp_view) wgpuTextureViewRelease(temp_view);
        if (is_surface && target_handle) wgpuTextureRelease(target_handle);
        return -1;
    }
    c->pending_count = 0;

    WGPURenderPassColorAttachment attach = WGPU_RENDER_PASS_COLOR_ATTACHMENT_INIT;
    attach.view = target_view;
    attach.loadOp = WGPULoadOp_Clear;
    attach.storeOp = WGPUStoreOp_Store;
    attach.clearValue = (WGPUColor){0.0, 0.0, 0.0, 0.0};
    WGPURenderPassDescriptor rpd = WGPU_RENDER_PASS_DESCRIPTOR_INIT;
    rpd.label = sv("ge draw pass");
    WGPUPassTimestampWrites rtw = WGPU_PASS_TIMESTAMP_WRITES_INIT;
    if (c->ts_query_set) {
        rtw.querySet = c->ts_query_set;
        rtw.beginningOfPassWriteIndex = 2u;
        rtw.endOfPassWriteIndex = 3u;
        rpd.timestampWrites = &rtw;
    }
    rpd.colorAttachmentCount = 1;
    rpd.colorAttachments = &attach;
    WGPURenderPassEncoder pass = wgpuCommandEncoderBeginRenderPass(enc, &rpd);
    if (!pass) {
        wgpuCommandEncoderRelease(enc);
        diag("draw: begin render pass failed", NULL);
        if (temp_view) wgpuTextureViewRelease(temp_view);
        if (is_surface && target_handle) wgpuTextureRelease(target_handle);
        return -1;
    }
    wgpuRenderPassEncoderSetPipeline(pass, p->render);
    wgpuRenderPassEncoderSetBindGroup(pass, 0, bg->bg, 1, &dyn);
    wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    wgpuRenderPassEncoderEnd(pass);
    wgpuRenderPassEncoderRelease(pass);

    WGPUBuffer ts_rb = NULL;
    if (c->ts_query_set && c->ts_resolve && !c->ts_map_pending) {
        ts_rb = make_buffer(c, 4u * sizeof(uint64_t),
                            WGPUBufferUsage_MapRead | WGPUBufferUsage_CopyDst,
                            "ge timestamp readback");
        if (ts_rb) {
            wgpuCommandEncoderResolveQuerySet(enc, c->ts_query_set, 0u, 4u, c->ts_resolve, 0u);
            wgpuCommandEncoderCopyBufferToBuffer(enc, c->ts_resolve, 0u, ts_rb, 0u, 4u * sizeof(uint64_t));
        }
    }

    WGPUCommandBuffer cmd = wgpuCommandEncoderFinish(enc, NULL);
    wgpuCommandEncoderRelease(enc);
    if (!cmd) {
        diag("draw: finish command encoder failed", NULL);
        if (ts_rb) wgpuBufferRelease(ts_rb);
        if (temp_view) wgpuTextureViewRelease(temp_view);
        if (is_surface && target_handle) wgpuTextureRelease(target_handle);
        return -1;
    }
    upload_uniform_arena(c);
    wgpuQueueSubmit(c->queue, 1, &cmd);
    wgpuCommandBufferRelease(cmd);
    c->uniform_count = 0;
    if (ts_rb) {
        c->ts_map_pending = 1;
        c->ts_res.done = 0;
        c->ts_res.have = 0;
        WGPUBufferMapCallbackInfo cb = WGPU_BUFFER_MAP_CALLBACK_INFO_INIT;
        cb.mode = WGPUCallbackMode_AllowProcessEvents;
        cb.callback = on_ts_map;
        cb.userdata1 = &c->ts_res;
        cb.userdata2 = ts_rb;
        wgpuBufferMapAsync(ts_rb, WGPUMapMode_Read, 0u, 4u * sizeof(uint64_t), cb);
    }

    if (temp_view) wgpuTextureViewRelease(temp_view);
    if (is_surface) {
        c->pending_surface_tex = target_handle;
    }

    c->last_valid = 1;
    c->last_is_slot = (is_internal || is_surface) ? 0 : 1;
    c->last_slot = slot_idx;
    c->last_slot_gen = slot_gen;
    c->last_w = tw;
    c->last_h = th;
    c->last_fmt = tfmt;
    return 0;
}

/* -------------------------------------------------------------- readback */

int ge_readback(uint64_t ctx, uint8_t *out_rgba) {
    GeCtx *c = get_ctx(ctx);
    if (!c) { diag("invalid context", NULL); return -1; }
    if (c->surface) { diag("readback: headless mode only", NULL); return -1; }
    if (!out_rgba) { diag("readback: null output buffer", NULL); return -1; }
    if (flush_pending(c) != 0) return -1;
    if (!c->last_valid) { diag("readback: nothing has been drawn", NULL); return -1; }

    WGPUTexture src_tex = NULL;
    if (c->last_is_slot) {
        if (c->last_slot >= GE_MAX_TEXTURES) return -1;
        GeTexture *t = &c->textures[c->last_slot];
        if (!t->valid || t->gen != c->last_slot_gen) {
            diag("readback: last target texture was replaced", NULL);
            return -1;
        }
        if (!(t->usage & GE_USAGE_COPY_SRC)) {
            diag("readback: last target lacks COPY_SRC usage", NULL);
            return -1;
        }
        src_tex = t->tex;
    } else {
        if (!c->off_tex) { diag("readback: no internal headless target", NULL); return -1; }
        src_tex = c->off_tex;
    }
    if (c->last_fmt != GE_FMT_RGBA8_UNORM) {
        diag("readback: target format is not rgba8unorm", NULL);
        return -1;
    }
    uint32_t w = c->last_w, h = c->last_h;
    uint64_t row_bytes = (uint64_t)w * 4u;
    uint64_t aligned_row = (row_bytes + 255u) & ~(uint64_t)255u;
    uint64_t need = aligned_row * (uint64_t)h;
    if (need > c->readback_cap) {
        if (c->readback_buf) {
            wgpuBufferRelease(c->readback_buf);
            c->readback_buf = NULL;
            c->readback_cap = 0;
        }
        c->readback_buf = make_buffer(c, need, WGPUBufferUsage_MapRead | WGPUBufferUsage_CopyDst,
                                      "ge readback");
        if (!c->readback_buf) return -1;
        c->readback_cap = need;
    }

    WGPUCommandEncoder enc = wgpuDeviceCreateCommandEncoder(c->device, NULL);
    if (!enc) { diag("readback: encoder creation failed", NULL); return -1; }
    WGPUTexelCopyTextureInfo src = WGPU_TEXEL_COPY_TEXTURE_INFO_INIT;
    src.texture = src_tex;
    src.mipLevel = 0;
    src.origin = (WGPUOrigin3D){0, 0, 0};
    src.aspect = WGPUTextureAspect_All;
    WGPUTexelCopyBufferInfo dst = WGPU_TEXEL_COPY_BUFFER_INFO_INIT;
    dst.buffer = c->readback_buf;
    dst.layout.offset = 0;
    dst.layout.bytesPerRow = (uint32_t)aligned_row;
    dst.layout.rowsPerImage = h;
    WGPUExtent3D ext = {w, h, 1};
    wgpuCommandEncoderCopyTextureToBuffer(enc, &src, &dst, &ext);
    WGPUCommandBuffer cmd = wgpuCommandEncoderFinish(enc, NULL);
    wgpuCommandEncoderRelease(enc);
    if (!cmd) { diag("readback: encoder finish failed", NULL); return -1; }
    wgpuQueueSubmit(c->queue, 1, &cmd);
    wgpuCommandBufferRelease(cmd);

    /* Low byte of WGPUBool is the only valid part from wgpuDevicePoll. */
    for (int i = 0; i < 20000; i++) {
        WGPUBool r = wgpuDevicePoll(c->device, WGPU_TRUE, NULL);
        if ((r & 0xFFu) != 0) break;
        wgpuInstanceProcessEvents(c->instance);
    }

    AsyncResult mapRes;
    memset(&mapRes, 0, sizeof(mapRes));
    WGPUBufferMapCallbackInfo mapCb = WGPU_BUFFER_MAP_CALLBACK_INFO_INIT;
    mapCb.mode = c->timed_wait_any ? WGPUCallbackMode_WaitAnyOnly : WGPUCallbackMode_AllowProcessEvents;
    mapCb.callback = on_buffer_map;
    mapCb.userdata1 = &mapRes;
    WGPUFuture mf = wgpuBufferMapAsync(c->readback_buf, WGPUMapMode_Read, 0, (size_t)need, mapCb);
    /* wgpu-native 29 returns future id 0 for buffer maps in this mode, so
     * wgpuInstanceWaitAny cannot be used on it (it aborts). Pump events/poll
     * and let the AllowProcessEvents callback fire. */
    if (mf.id != 0) {
        if (!wait_done(c->instance, mf, &mapRes.done) && !mapRes.done) {
            diag("readback: map timed out", NULL);
            return -1;
        }
    }
    for (int i = 0; i < 100000 && !mapRes.done; i++) {
        wgpuInstanceProcessEvents(c->instance);
        if (mapRes.done) break;
        (void)(wgpuDevicePoll(c->device, WGPU_TRUE, NULL) & 0xFFu);
        if (mapRes.done) break;
        SDL_Delay(1);
    }
    if (!mapRes.done) { diag("readback: map timed out", NULL); return -1; }
    if (mapRes.status != (int)WGPUMapAsyncStatus_Success) {
        diag("readback: map failed", mapRes.message);
        return -1;
    }
    const uint8_t *p = (const uint8_t *)wgpuBufferGetMappedRange(c->readback_buf, 0, (size_t)need);
    if (!p) { diag("readback: mapped range failed", NULL); return -1; }
    for (uint32_t y = 0; y < h; y++) {
        memcpy(out_rgba + (size_t)y * (size_t)row_bytes,
               p + (size_t)y * (size_t)aligned_row, (size_t)row_bytes);
    }
    wgpuBufferUnmap(c->readback_buf);
    return 0;
}

/* --------------------------------------------------------------- present */

int ge_present(uint64_t ctx) {
    GeCtx *c = get_ctx(ctx);
    if (!c) { diag("invalid context", NULL); return -1; }
    if (!c->surface) { diag("present: surface mode only", NULL); return -1; }
    if (flush_pending(c) != 0) return -1;
    if (!c->pending_surface_tex) return 0;
    WGPUStatus ps = wgpuSurfacePresent(c->surface);
    wgpuTextureRelease(c->pending_surface_tex);
    c->pending_surface_tex = NULL;
    if (ps != WGPUStatus_Success) {
        c->surface_needs_reconfig = 1;
        return -1;
    }
    return 0;
}

/* -------------------------------------------------------------- gpu timing */

int ge_gpu_time_ns(uint64_t ctx, uint64_t *out_times) {
    GeCtx *c = get_ctx(ctx);
    if (!c) { diag("invalid context", NULL); return -1; }
    wgpuInstanceProcessEvents(c->instance);
    if (c->ts_map_pending) (void)(wgpuDevicePoll(c->device, WGPU_FALSE, NULL) & 0xFFu);
    if (c->ts_map_pending && c->ts_res.done) {
        c->ts_map_pending = 0;
        if (out_times && c->ts_res.have) {
            out_times[0] = c->ts_res.compute_ns;
            out_times[1] = c->ts_res.draw_ns;
            c->ts_res.have = 0;
            return 1;
        }
        c->ts_res.have = 0;
    }
    return 0;
}
