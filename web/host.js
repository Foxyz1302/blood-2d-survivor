// WebGPU implementation of the frozen GpuExec C API (gpu_exec.h) for the
// browser build. Mirrors gpu_exec.c: fixed 5-entry bind group layout with a
// dynamically-offset 256-byte uniform, CPU shadow for ge_set_*/ge_upload_buf,
// snapshots into a uniform arena on every dispatch/draw, all compute batched
// into one pass, then one composite render pass to the canvas texture.

export const SHADER_PATHS = [
  "shaders/sweep.wgsl",
  "shaders/project.wgsl",
  "shaders/composite.wgsl",
  "shaders/material.wgsl",
  "shaders/vis_raw.wgsl",
  "shaders/vis_blur.wgsl",
];

const ENTRY_POINTS = ["cs", "cs", "fs", "cs", "cs", "cs"];
const IS_COMPUTE = [true, true, false, true, true, true];

const FMT = { 0: "rgba8unorm", 1: "rgba16float" };
const UNIFORM_SIZE = 256;
const ARENA_SLOTS = 2048;

function usageFlags(bits) {
  let u = 0;
  const U = GPUTextureUsage;
  if (bits & 1) u |= U.TEXTURE_BINDING;
  if (bits & 2) u |= U.STORAGE_BINDING;
  if (bits & 4) u |= U.RENDER_ATTACHMENT;
  if (bits & 8) u |= U.COPY_SRC;
  if (bits & 16) u |= U.COPY_DST;
  return u;
}

export class GpuExecHost {
  constructor({ device, context, canvasFormat }) {
    this.device = device;
    this.context = context;
    this.canvasFormat = canvasFormat;
    this.memory = null;

    this.bindGroupLayout = device.createBindGroupLayout({
      entries: [
        { binding: 0, visibility: GPUShaderStage.COMPUTE | GPUShaderStage.FRAGMENT | GPUShaderStage.VERTEX, texture: { sampleType: "float", viewDimension: "2d" } },
        { binding: 1, visibility: GPUShaderStage.COMPUTE | GPUShaderStage.FRAGMENT | GPUShaderStage.VERTEX, texture: { sampleType: "float", viewDimension: "2d" } },
        { binding: 2, visibility: GPUShaderStage.COMPUTE | GPUShaderStage.FRAGMENT | GPUShaderStage.VERTEX, texture: { sampleType: "float", viewDimension: "2d" } },
        { binding: 3, visibility: GPUShaderStage.COMPUTE | GPUShaderStage.FRAGMENT | GPUShaderStage.VERTEX, buffer: { type: "uniform", hasDynamicOffset: true, minBindingSize: UNIFORM_SIZE } },
        { binding: 4, visibility: GPUShaderStage.COMPUTE, storageTexture: { access: "write-only", format: "rgba16float", viewDimension: "2d" } },
        { binding: 5, visibility: GPUShaderStage.COMPUTE | GPUShaderStage.FRAGMENT, texture: { sampleType: "float", viewDimension: "2d" } },
      ],
    });
    this.pipelineLayout = device.createPipelineLayout({ bindGroupLayouts: [this.bindGroupLayout] });

    this.shaderTexts = new Map();
    this.shaderModules = new Map();
    this.pipelines = new Map();
    this.textures = new Map();
    this.buffers = new Map();
    this.binds = new Map();

    this.encoder = null;
    this.computePass = null;
    this.lastPipeline = null;
    this.arenaHead = 0;
    this.retiredArenas = [];
    this.lastCanvasTexture = null;
    this.lastDraw = null;

    this.stats = { frames: 0, dispatches: 0, draws: 0, drawsThisFrame: 0 };

    this._createDefaults();
    this._imports = this._buildImports();
  }

  get imports() {
    return this._imports;
  }

  attachMemory(memory) {
    this.memory = memory;
  }

  _createDefaults() {
    const { device } = this;
    const sampled = device.createTexture({
      label: "ge-default-sampled",
      size: [1, 1],
      format: "rgba8unorm",
      usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST,
    });
    device.queue.writeTexture({ texture: sampled }, new Uint8Array(256), { offset: 0, bytesPerRow: 256 }, { width: 1, height: 1 });
    const storage = device.createTexture({
      label: "ge-default-storage",
      size: [1, 1],
      format: "rgba16float",
      usage: GPUTextureUsage.STORAGE_BINDING,
    });
    const zeroBuf = device.createBuffer({
      label: "ge-default-uniform",
      size: UNIFORM_SIZE,
      usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST,
    });
    const zeroShadow = new Uint8Array(UNIFORM_SIZE);
    this.defaults = {
      sampled: { texture: sampled, view: sampled.createView() },
      storage: { texture: storage, view: storage.createView() },
      uniform: { buffer: zeroBuf, size: UNIFORM_SIZE, shadow: zeroShadow, view: new DataView(zeroShadow.buffer) },
    };
    // Extra default sampled texture for unbound slots 1/2.
    const sampled2 = device.createTexture({
      label: "ge-default-sampled2",
      size: [1, 1],
      format: "rgba8unorm",
      usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST,
    });
    this.defaults.sampled2 = { texture: sampled2, view: sampled2.createView() };
  }

  // Preload shader texts and build/validate all four pipelines before Blood
  // calls ge_shader/ge_pipeline synchronously during Passes setup.
  async preload(shaderTexts) {
    const { device } = this;
    for (const p of SHADER_PATHS) {
      const text = shaderTexts[p];
      if (typeof text !== "string") throw new Error(`missing preloaded shader text: ${p}`);
      this.shaderTexts.set(p, text);
    }
    for (let slot = 0; slot < SHADER_PATHS.length; slot++) {
      const path = SHADER_PATHS[slot];
      device.pushErrorScope("validation");
      const module = device.createShaderModule({ label: path, code: this.shaderTexts.get(path) });
      const info = await module.getCompilationInfo();
      const messages = info.messages
        .filter((m) => m.type === "error")
        .map((m) => `${path}:${m.lineNum}:${m.linePos} ${m.message}`);
      if (messages.length > 0) {
        await device.popErrorScope();
        throw new Error("WGSL compile error:\n" + messages.join("\n"));
      }
      const pipeline = this._createPipeline(module, slot);
      const valErr = await device.popErrorScope();
      if (valErr) {
        throw new Error(`pipeline ${slot} (${path}) failed: ${valErr.message}`);
      }
      this.shaderModules.set(slot, module);
      this.pipelines.set(slot, pipeline);
    }
  }

  _createPipeline(module, slot) {
    const { device } = this;
    if (IS_COMPUTE[slot]) {
      return device.createComputePipeline({
        label: `ge-pipe-${slot}`,
        layout: this.pipelineLayout,
        compute: { module, entryPoint: ENTRY_POINTS[slot] },
      });
    }
    return device.createRenderPipeline({
      label: `ge-pipe-${slot}`,
      layout: this.pipelineLayout,
      vertex: { module, entryPoint: "vs" },
      fragment: { module, entryPoint: ENTRY_POINTS[slot], targets: [{ format: this.canvasFormat }] },
      primitive: { topology: "triangle-list" },
    });
  }

  _ensureArena() {
    if (this.arena) return;
    const { device } = this;
    const bytes = ARENA_SLOTS * UNIFORM_SIZE;
    const buffer = device.createBuffer({
      label: "ge-uniform-arena",
      size: bytes,
      usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST,
    });
    this.arena = { buffer, bytes, slots: ARENA_SLOTS };
    this.arenaShadow = new Uint8Array(bytes);
    this.arenaHead = 0;
  }

  _growArena() {
    const { device } = this;
    const old = this.arena;
    if (old && this.arenaHead > 0) {
      // Earlier recorded passes reference the old arena via old bind groups;
      // upload their snapshots before swapping to the larger buffer.
      device.queue.writeBuffer(old.buffer, 0, this.arenaShadow, 0, this.arenaHead * UNIFORM_SIZE);
    }
    const slots = old ? old.slots * 2 : ARENA_SLOTS;
    const bytes = slots * UNIFORM_SIZE;
    const buffer = device.createBuffer({
      label: "ge-uniform-arena",
      size: bytes,
      usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST,
    });
    const shadow = new Uint8Array(bytes);
    if (old) {
      shadow.set(this.arenaShadow.subarray(0, this.arenaHead * UNIFORM_SIZE));
      this.retiredArenas.push(old.buffer);
    }
    this.arena = { buffer, bytes, slots };
    this.arenaShadow = shadow;
    // Existing bind groups reference the old buffer; rebuild them for the
    // new arena. Already recorded dispatches keep their old bind group refs.
    for (const [slot, entry] of this.binds) {
      entry.group = this._makeBindGroup(entry.spec);
      this.binds.set(slot, entry);
    }
  }

  _snapshotUniform(bufferSlot) {
    this._ensureArena();
    if (this.arenaHead >= this.arena.slots) this._growArena();
    const buf = this.buffers.get(bufferSlot) ?? this.defaults.uniform;
    const offset = this.arenaHead * UNIFORM_SIZE;
    this.arenaShadow.set(buf.shadow.subarray(0, UNIFORM_SIZE), offset);
    this.arenaHead++;
    return offset;
  }

  _flushArena() {
    if (!this.arena || this.arenaHead === 0) return;
    this.device.queue.writeBuffer(this.arena.buffer, 0, this.arenaShadow, 0, this.arenaHead * UNIFORM_SIZE);
  }

  _submitEncoder() {
    if (!this.encoder) return;
    if (this.computePass) {
      this.computePass.end();
      this.computePass = null;
    }
    if (this.arenaHead > 0) this._flushArena();
    this.device.queue.submit([this.encoder.finish()]);
    this.encoder = null;
    this.lastPipeline = null;
    this.arenaHead = 0;
    if (this.retiredArenas.length > 0) {
      for (const buffer of this.retiredArenas) buffer.destroy();
      this.retiredArenas.length = 0;
    }
  }

  _mem() {
    if (!this.memory) throw new Error("host.attachMemory() was not called");
    return this.memory.buffer;
  }

  _readCString(ptr) {
    const buf = this._mem();
    const u8 = new Uint8Array(buf);
    let end = ptr >>> 0;
    while (end < u8.length && u8[end] !== 0) end++;
    return new TextDecoder().decode(u8.subarray(ptr >>> 0, end));
  }

  _readU32Array(ptr, count) {
    const view = new DataView(this._mem());
    const out = new Array(count);
    for (let i = 0; i < count; i++) out[i] = view.getUint32((ptr >>> 0) + i * 4, true);
    return out;
  }

  _makeBindGroup(spec) {
    const { device } = this;
    this._ensureArena();
    const entries = [];
    for (let binding = 0; binding <= 5; binding++) {
      if (binding === 3) {
        entries.push({ binding: 3, resource: { buffer: this.arena.buffer, offset: 0, size: UNIFORM_SIZE } });
      } else if (binding === 4) {
        const tex = this.textures.get(spec[4]) ?? this.defaults.storage;
        entries.push({ binding: 4, resource: tex.view });
      } else {
        const fallback = binding === 0 ? this.defaults.sampled : this.defaults.sampled2;
        const tex = this.textures.get(spec[binding]) ?? fallback;
        entries.push({ binding, resource: tex.view });
      }
    }
    return device.createBindGroup({ layout: this.bindGroupLayout, entries });
  }

  _buildImports() {
    const host = this;
    return {
      ge_create: () => 1n,
      ge_destroy: () => {},
      ge_shader: (_ctx, slot, pathPtr) => {
        const path = host._readCString(pathPtr);
        if (!host.shaderTexts.has(path)) return -1;
        host._shaderPath = host._shaderPath || new Map();
        host._shaderPath.set(slot >>> 0, path);
        return 0;
      },
      ge_pipeline: (_ctx, slot, compute, entryPtr) => {
        const s = slot >>> 0;
        const entry = host._readCString(entryPtr);
        if (!host.pipelines.has(s)) return -1;
        if (entry !== ENTRY_POINTS[s]) return -1;
        if (!!(compute >>> 0) !== IS_COMPUTE[s]) return -1;
        return 0;
      },
      ge_texture: (_ctx, slot, w, h, fmt, usage) => {
        const s = slot >>> 0;
        const width = w >>> 0;
        const height = h >>> 0;
        if (width === 0 || height === 0) return -1;
        const format = FMT[fmt >>> 0];
        if (!format) return -1;
        const { device } = host;
        const old = host.textures.get(s);
        if (old) old.texture.destroy();
        const texture = device.createTexture({
          label: `ge-tex-${s}`,
          size: [width, height],
          format,
          usage: usageFlags(usage >>> 0),
        });
        host.textures.set(s, { texture, view: texture.createView(), w: width, h: height, fmt: fmt >>> 0, usage: usage >>> 0 });
        return 0;
      },
      ge_buffer: (_ctx, slot, bytes) => {
        const s = slot >>> 0;
        const size = Math.max(UNIFORM_SIZE, (bytes >>> 0));
        const old = host.buffers.get(s);
        if (old) old.buffer.destroy();
        const buffer = host.device.createBuffer({
          label: `ge-buf-${s}`,
          size,
          usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST,
        });
        const shadow = new Uint8Array(UNIFORM_SIZE);
        host.buffers.set(s, { buffer, size, shadow, view: new DataView(shadow.buffer) });
        return 0;
      },
      ge_upload_tex: (_ctx, slot, ptr, len) => {
        const res = host.textures.get(slot >>> 0);
        if (!res) return -1;
        if ((res.usage & 16) === 0) return -1;
        const bpp = res.fmt === 1 ? 8 : 4;
        if ((len >>> 0) !== res.w * res.h * bpp) return -1;
        const u8 = new Uint8Array(host._mem(), ptr >>> 0, len >>> 0);
        host._submitEncoder();
        host.device.queue.writeTexture(
          { texture: res.texture },
          u8,
          { offset: 0, bytesPerRow: res.w * bpp, rowsPerImage: res.h },
          { width: res.w, height: res.h, depthOrArrayLayers: 1 },
        );
        return 0;
      },
      ge_upload_tex_rect: (_ctx, slot, x, y, w, h, ptr, rowBytes) => {
        const res = host.textures.get(slot >>> 0);
        if (!res) return -1;
        const xx = x >>> 0;
        const yy = y >>> 0;
        const ww = w >>> 0;
        const hh = h >>> 0;
        const rb = rowBytes >>> 0;
        if (ww === 0 || hh === 0) return -1;
        if (xx + ww > res.w || yy + hh > res.h) return -1;
        if ((res.usage & 16) === 0) return -1;
        const fmt = res.fmt >>> 0;
        if (fmt !== 0 && fmt !== 1) return -1;
        const bpp = fmt === 1 ? 8 : 4;
        if (rb < ww * bpp) return -1;
        const ptr32 = ptr >>> 0;
        if (ptr32 === 0) return -1;
        let u8;
        try {
          u8 = new Uint8Array(host._mem(), ptr32, rb * hh);
        } catch {
          return -1;
        }
        host._submitEncoder();
        host.device.queue.writeTexture(
          { texture: res.texture, origin: { x: xx, y: yy } },
          u8,
          { offset: 0, bytesPerRow: rb, rowsPerImage: hh },
          { width: ww, height: hh, depthOrArrayLayers: 1 },
        );
        return 0;
      },
      ge_upload_buf: (_ctx, slot, ptr, len) => {
        const res = host.buffers.get(slot >>> 0);
        if (!res) return -1;
        const n = Math.min(len >>> 0, UNIFORM_SIZE);
        res.shadow.set(new Uint8Array(host._mem(), ptr >>> 0, n), 0);
        return 0;
      },
      ge_set_u32: (_ctx, slot, offset, val) => {
        const res = host.buffers.get(slot >>> 0);
        if (!res) return -1;
        res.view.setUint32(offset >>> 0, val >>> 0, true);
        return 0;
      },
      ge_set_f32: (_ctx, slot, offset, val) => {
        const res = host.buffers.get(slot >>> 0);
        if (!res) return -1;
        res.view.setFloat32(offset >>> 0, val, true);
        return 0;
      },
      ge_bind: (_ctx, slot, resPtr, count) => {
        const n = Math.min(count >>> 0, 6);
        const spec = host._readU32Array(resPtr, n);
        while (spec.length < 3) spec.push(0xffffffff);
        const entry = { spec };
        entry.group = host._makeBindGroup(spec);
        host.binds.set(slot >>> 0, entry);
        return 0;
      },
      ge_dispatch: (_ctx, pipeSlot, bindSlot, x, y, z) => {
        const pipe = host.pipelines.get(pipeSlot >>> 0);
        const bind = host.binds.get(bindSlot >>> 0);
        if (!pipe || !bind) return -1;
        if (!host.encoder) {
          host.encoder = host.device.createCommandEncoder({ label: "ge-frame" });
          host.computePass = null;
          host.lastPipeline = null;
        }
        if (!host.computePass) {
          host.computePass = host.encoder.beginComputePass({ label: "ge-compute" });
          host.lastPipeline = null;
        }
        const uniformOffset = host._snapshotUniform(bind.spec[3]);
        if (host.lastPipeline !== pipe) {
          host.computePass.setPipeline(pipe);
          host.lastPipeline = pipe;
        }
        host.computePass.setBindGroup(0, bind.group, [uniformOffset]);
        host.computePass.dispatchWorkgroups(x >>> 0, y >>> 0, z >>> 0);
        host.stats.dispatches++;
        return 0;
      },
      // Web-only convenience: run the whole sweep loop inside one JS call.
      // Equivalent to `steps` x (set_u32(step_offset, step) + ge_dispatch(pipe,
      // step & 1 ? bindOdd : bindEven, gx, gy, gz)) but crosses wasm->JS once.
      ge_sweep: (_ctx, pipeSlot, bindEven, bindOdd, steps, gx, gy, gz, stepOffset) => {
        const pslot = pipeSlot >>> 0;
        const pipe = host.pipelines.get(pslot);
        if (!pipe || !IS_COMPUTE[pslot]) return -1;
        const be = bindEven >>> 0;
        const bo = bindOdd >>> 0;
        if (!host.binds.get(be) || !host.binds.get(bo)) return -1;
        const stepOff = stepOffset >>> 0;
        if (stepOff + 4 > UNIFORM_SIZE) return -1;
        const sx = gx >>> 0;
        const sy = gy >>> 0;
        const sz = gz >>> 0;
        if (sx === 0 || sy === 0 || sz === 0) return 0;
        const n = steps >>> 0;
        if (n === 0) return 0;
        host._ensureArena();
        const need = host.arenaHead + n;
        while (host.arena.slots < need) host._growArena();
        const even = host.binds.get(be);
        const odd = host.binds.get(bo);
        if (!even || !odd) return -1;
        const evenBuf = host.buffers.get(even.spec[3]) ?? host.defaults.uniform;
        const oddBuf = host.buffers.get(odd.spec[3]) ?? host.defaults.uniform;
        if (!host.encoder) {
          host.encoder = host.device.createCommandEncoder({ label: "ge-frame" });
          host.computePass = null;
          host.lastPipeline = null;
        }
        if (!host.computePass) {
          host.computePass = host.encoder.beginComputePass({ label: "ge-compute" });
          host.lastPipeline = null;
        }
        const pass = host.computePass;
        if (host.lastPipeline !== pipe) {
          pass.setPipeline(pipe);
          host.lastPipeline = pipe;
        }
        const shadow = host.arenaShadow;
        for (let s = 0; s < n; s++) {
          const isOdd = (s & 1) === 1;
          const bind = isOdd ? odd : even;
          const buf = isOdd ? oddBuf : evenBuf;
          buf.view.setUint32(stepOff, s, true);
          const off = host.arenaHead * UNIFORM_SIZE;
          shadow.set(buf.shadow, off);
          host.arenaHead += 1;
          pass.setBindGroup(0, bind.group, [off]);
          pass.dispatchWorkgroups(sx, sy, sz);
        }
        host.stats.dispatches += n;
        return 0;
      },
      ge_draw: (_ctx, pipeSlot, bindSlot, targetTex) => {
        const pipe = host.pipelines.get(pipeSlot >>> 0);
        const bind = host.binds.get(bindSlot >>> 0);
        if (!pipe || !bind) return -1;
        if ((targetTex >>> 0) !== 0) return -1;
        if (!host.encoder) host.encoder = host.device.createCommandEncoder({ label: "ge-frame" });
        if (host.computePass) {
          host.computePass.end();
          host.computePass = null;
        }
        host.lastPipeline = null;
        const canvasTexture = host.context.getCurrentTexture();
        host.lastCanvasTexture = canvasTexture;
        const uniformOffset = host._snapshotUniform(bind.spec[3]);
        const pass = host.encoder.beginRenderPass({
          label: "ge-composite",
          colorAttachments: [
            {
              view: canvasTexture.createView(),
              clearValue: { r: 0, g: 0, b: 0, a: 1 },
              loadOp: "clear",
              storeOp: "store",
            },
          ],
        });
        pass.setPipeline(pipe);
        pass.setBindGroup(0, bind.group, [uniformOffset]);
        pass.draw(3, 1, 0, 0);
        pass.end();

        host._submitEncoder();
        host.stats.frames++;
        host.stats.draws++;
        return 0;
      },
      ge_readback: () => -1,
      ge_present: () => {
        // Composite already submitted in ge_draw. Defensive flush if a frame
        // ended without a draw.
        host._submitEncoder();
        return 0;
      },
    };
  }
}
