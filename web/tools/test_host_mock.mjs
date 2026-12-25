// Node test of host.js + game.wasm using a mock WebGPU device.
// Verifies the GpuExec -> WebGPU bridge (bind layout, uniform arena snapshots,
// dispatch/draw ordering, texture sizes, one submit per frame) without a GPU.
import fs from "node:fs";
import { fileURLToPath } from "node:url";
import path from "node:path";
import { GpuExecHost, SHADER_PATHS } from "../host.js";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");

globalThis.GPUShaderStage = { VERTEX: 1, FRAGMENT: 2, COMPUTE: 4 };
globalThis.GPUTextureUsage = { COPY_SRC: 1, COPY_DST: 2, TEXTURE_BINDING: 4, STORAGE_BINDING: 8, RENDER_ATTACHMENT: 16 };
globalThis.GPUBufferUsage = { MAP_READ: 1, MAP_WRITE: 2, COPY_SRC: 4, COPY_DST: 8, INDEX: 16, VERTEX: 32, UNIFORM: 64, STORAGE: 128, INDIRECT: 256, QUERY_RESOLVE: 512 };

class FakeTexture {
  constructor(desc) { this.desc = desc; this.format = desc.format; this.size = desc.size; this.usage = desc.usage; this.destroyed = false; this.label = desc.label; }
  createView() { if (this.destroyed) throw new Error("view of destroyed texture " + this.label); return { texture: this }; }
  destroy() { this.destroyed = true; }
}
class FakeBuffer {
  constructor(desc) { this.desc = desc; this.size = desc.size; this.usage = desc.usage; this.destroyed = false; this.label = desc.label; }
  destroy() { this.destroyed = true; }
}
class FakeEncoder {
  constructor(dev) { this.dev = dev; this.ops = []; this.ended = false; }
  beginComputePass() {
    const ops = this.ops;
    return {
      setPipeline(p) { ops.push({ op: "setPipeline", kind: "compute", pipe: p }); },
      setBindGroup(i, g, offsets) { ops.push({ op: "setBindGroup", kind: "compute", index: i, group: g, offsets: [...(offsets || [])] }); },
      dispatchWorkgroups(x, y, z) { ops.push({ op: "dispatch", x, y, z }); },
      end() { ops.push({ op: "endComputePass" }); },
    };
  }
  beginRenderPass(desc) {
    const ops = this.ops;
    const att = desc.colorAttachments[0];
    ops.push({ op: "beginRenderPass", target: att.view.texture, loadOp: att.loadOp, storeOp: att.storeOp });
    return {
      setPipeline(p) { ops.push({ op: "setPipeline", kind: "render", pipe: p }); },
      setBindGroup(i, g, offsets) { ops.push({ op: "setBindGroup", kind: "render", index: i, group: g, offsets: [...(offsets || [])] }); },
      draw(v, i) { ops.push({ op: "draw", vertices: v, instances: i }); },
      end() { ops.push({ op: "endRenderPass" }); },
    };
  }
  finish() { this.ended = true; return { ops: this.ops, encoder: this }; }
}

class FakeDevice {
  constructor() {
    this.created = { textures: [], buffers: [], bindGroups: [], pipelines: [], modules: [], shaderModules: [] };
    this.submits = [];
    this.writeBuffers = [];
    this.writeTextures = [];
    this.errorScopes = [];
    this.currentEncoder = null;
    this.queue = {
      writeTexture: (dst, data, layout, size) => { this.writeTextures.push({ dst, data, layout, size }); },
      writeBuffer: (buffer, offset, data, dataOffset, size) => {
        const copy = new Uint8Array(size);
        copy.set(new Uint8Array(data.buffer || data, data.byteOffset + (dataOffset || 0), size));
        this.writeBuffers.push({ buffer, offset, data: copy });
      },
      submit: (encoders) => { this.submits.push(encoders.map((e) => e.ops)); },
    };
  }
  pushErrorScope() { this.errorScopes.push(1); }
  async popErrorScope() { this.errorScopes.pop(); return null; }
  addEventListener() {}
  createBindGroupLayout(desc) { return { desc }; }
  createPipelineLayout(desc) { return { desc }; }
  createShaderModule(desc) { const m = { desc, async getCompilationInfo() { return { messages: [] }; } }; this.created.modules.push(m); return m; }
  createComputePipeline(desc) { const p = { desc, kind: "compute" }; this.created.pipelines.push(p); return p; }
  createRenderPipeline(desc) { const p = { desc, kind: "render" }; this.created.pipelines.push(p); return p; }
  createTexture(desc) { const t = new FakeTexture(desc); this.created.textures.push(t); return t; }
  createBuffer(desc) { const b = new FakeBuffer(desc); this.created.buffers.push(b); return b; }
  createBindGroup(desc) { const g = { desc, id: this.created.bindGroups.length }; this.created.bindGroups.push(g); return g; }
  createCommandEncoder() {
    if (this.currentEncoder) throw new Error("previous encoder was never submitted");
    this.currentEncoder = new FakeEncoder(this);
    return this.currentEncoder;
  }
  _finished(encoder) { if (this.currentEncoder === encoder) this.currentEncoder = null; }
}

class FakeContext {
  constructor() { this.textureCount = 0; this.configures = []; }
  configure(cfg) { this.configures.push(cfg); }
  getCurrentTexture() {
    const t = new FakeTexture({ label: "canvas-" + this.textureCount, format: "bgra8unorm", size: [0, 0], usage: 16 });
    this.textureCount++;
    return t;
  }
}

const device = new FakeDevice();
// Override queue.submit to release the encoder lock.
const origSubmit = device.queue.submit;
device.queue.submit = (encoders) => { origSubmit(encoders); for (const e of encoders) device._finished(e.encoder); };
const context = new FakeContext();
const host = new GpuExecHost({ device, context, canvasFormat: "bgra8unorm" });
const shaderTexts = Object.fromEntries(SHADER_PATHS.map((p) => [p, "// mock " + p]));
await host.preload(shaderTexts);

const { instance } = await WebAssembly.instantiate(fs.readFileSync(path.join(root, "game.wasm")), { env: host.imports });
const wasm = instance.exports;
host.attachMemory(wasm.memory);
if (wasm.__wasm_call_ctors) wasm.__wasm_call_ctors();

function expect(cond, msg) { if (!cond) throw new Error("EXPECT FAILED: " + msg); }

expect(device.created.pipelines.length === 6, "6 prebuilt pipelines");
expect(device.created.pipelines.filter((p) => p.kind === "compute").length === 5, "5 compute + 1 render pipelines");
expect(device.created.pipelines.find((p) => p.kind === "render").desc.fragment.targets[0].format === "bgra8unorm", "render target format");

function checkFrame(label, frames) {
  for (let i = 0; i < frames; i++) {
    const rc = wasm.web_frame(handle, 100, 100, 1, 0.5, outW, outH);
    expect(rc === 0, label + " web_frame rc");
  }
}

function analyzeLastFrame(label, p) {
  const sub = device.submits[device.submits.length - 1];
  expect(sub.length === 1, label + ": one submit");
  const ops = sub[0];
  const dispatches = ops.filter((o) => o.op === "dispatch");
  const expectedDispatches = 1 + p.lightW + p.lightH + 1 + 4;
  expect(dispatches.length === expectedDispatches, `${label}: dispatch count ${dispatches.length} != ${expectedDispatches}`);
  const mat = dispatches[0];
  expect(mat.x === Math.ceil(p.lightW / 8) && mat.y === Math.ceil(p.lightH / 8) && mat.z === 1, `${label}: material grid ${mat.x},${mat.y},${mat.z}`);
  const hx = Math.ceil(p.lightH / 64);
  for (let s = 0; s < p.lightW; s++) {
    const d = dispatches[1 + s];
    expect(d.x === hx && d.y === p.dirs + 1 && d.z === 4, `${label}: horizontal sweep grid at ${s} = ${d.x},${d.y},${d.z}`);
  }
  const vx = Math.ceil(p.lightW / 64);
  for (let s = 0; s < p.lightH; s++) {
    const d = dispatches[1 + p.lightW + s];
    expect(d.x === vx && d.y === p.dirs + 1 && d.z === 4, `${label}: vertical sweep grid at ${s} = ${d.x},${d.y},${d.z}`);
  }
  const displayIdx = 1 + p.lightW + p.lightH;
  const maskMaxDim = Math.max(outW, outH);
  const maskScale = Math.min(1, 640 / maskMaxDim);
  const maskW = maskMaxDim <= 640 ? outW : Math.ceil(outW * 640 / maskMaxDim);
  const maskH = maskMaxDim <= 640 ? outH : Math.ceil(outH * 640 / maskMaxDim);
  const mgx = Math.ceil(maskW / 8), mgy = Math.ceil(maskH / 8);
  for (let k = 1; k <= 4; k++) {
    const vd = dispatches[displayIdx + k];
    expect(vd.x === mgx && vd.y === mgy && vd.z === 1, `${label}: vis mask grid ${k} = ${vd.x},${vd.y},${vd.z} expected ${mgx},${mgy},1 (mask ${maskW}x${maskH})`);
  }
  const draws = ops.filter((o) => o.op === "draw");
  expect(draws.length === 1 && draws[0].vertices === 3, label + ": one fullscreen triangle draw");
  const rp = ops.find((o) => o.op === "beginRenderPass");
  expect(rp && rp.target.label.startsWith("canvas-"), label + ": draws to canvas texture");
  expect(ops.indexOf(rp) > ops.map((o) => o.op).lastIndexOf("dispatch"), label + ": render after compute");
  const sbg = ops.filter((o) => o.op === "setBindGroup");
  expect(sbg.length === expectedDispatches + 1, `${label}: setBindGroup count ${sbg.length}`);
  let prev = -1;
  for (const o of sbg) {
    expect(o.offsets.length === 1 && o.offsets[0] % 256 === 0, label + ": dynamic offset alignment");
    expect(prev < 0 ? o.offsets[0] === 0 : o.offsets[0] === prev + 256, `${label}: consecutive arena offsets ${prev} -> ${o.offsets[0]}`);
    prev = o.offsets[0];
    expect(o.group.desc.entries[3].resource.buffer.label === "ge-uniform-arena", label + ": binding 3 is arena");
    expect(o.group.desc.entries[3].resource.size === 256, label + ": uniform binding size 256");
  }
  const wb = device.writeBuffers[device.writeBuffers.length - 1];
  expect(wb.buffer.label === "ge-uniform-arena", label + ": arena write");
  const dv = new DataView(wb.data.buffer, wb.data.byteOffset, wb.data.byteLength);
  expect(dv.getUint32(8, true) === p.lightW, label + ": light_w snapshot 0");
  expect(dv.getUint32(12, true) === p.lightH, label + ": light_h snapshot 0");
  expect(dv.getUint32(20, true) === p.dirs, label + ": dirs snapshot 0");
  expect(dv.getFloat32(40, true) > 0, label + ": material snapshot player_x");
  for (let s = 0; s < p.lightW; s++) {
    const base = (1 + s) * 256;
    expect(dv.getUint32(base + 208, true) === s, `${label}: horizontal snapshot ${s} step`);
    expect(dv.getUint32(base + 76, true) === 0, `${label}: horizontal bin_set 0`);
  }
  for (let s = 0; s < p.lightH; s++) {
    const base = (1 + p.lightW + s) * 256;
    expect(dv.getUint32(base + 208, true) === s, `${label}: vertical snapshot ${s} step`);
    expect(dv.getUint32(base + 76, true) === 1, `${label}: vertical bin_set 1`);
  }
  const disp = dispatches[displayIdx];
  const dispSnap = displayIdx * 256;
  const cx0 = dv.getUint32(dispSnap + 68, true);
  const cy0 = dv.getUint32(dispSnap + 72, true);
  const vx0 = dv.getFloat32(dispSnap + 216, true);
  const vy0 = dv.getFloat32(dispSnap + 220, true);
  const vw = dv.getFloat32(dispSnap + 224, true);
  const vh = dv.getFloat32(dispSnap + 228, true);
  const cw = 4096 / p.lightW, ch = 1792 / p.lightH;
  const ix0 = Math.max(0, Math.floor(vx0 / cw) - 1);
  const iy0 = Math.max(0, Math.floor(vy0 / ch) - 1);
  const ix1 = Math.min(Math.floor((vx0 + vw) / cw) + 1, p.lightW - 1);
  const iy1 = Math.min(Math.floor((vy0 + vh) / ch) + 1, p.lightH - 1);
  const winW = ix1 - ix0 + 1, winH = iy1 - iy0 + 1;
  expect(cx0 === ix0 && cy0 === iy0, `${label}: display cell offsets ${cx0},${cy0} vs ${ix0},${iy0}`);
  expect(disp.x === Math.ceil(winW / 8) && disp.y === Math.ceil(winH / 8) && disp.z === 1, `${label}: display grid ${disp.x},${disp.y},${disp.z}`);
  const dispGroup = sbg[sbg.length - 6].group;
  const dtex = (b) => dispGroup.desc.entries[b].resource.texture;
  expect(dtex(0).label === "ge-tex-2" && dtex(0).format === "rgba16float", label + ": display t0 stateA");
  expect(dtex(1).label === "ge-tex-3" && dtex(1).format === "rgba16float", label + ": display t1 stateB");
  expect(dtex(2).label === "ge-tex-1" && dtex(2).format === "rgba8unorm", label + ": display t2 occ");
  expect(dispGroup.desc.entries[4].resource.texture.label === "ge-tex-4", label + ": display output slot4");
  const lastSnap = expectedDispatches * 256;
  expect(dv.getUint32(lastSnap + 232, true) === outW && dv.getUint32(lastSnap + 236, true) === outH, label + ": draw snapshot out_w/out_h");
  expect(dv.getFloat32(lastSnap + 40, true) > 0, label + ": draw snapshot player_x");
  const lastGroup = sbg[sbg.length - 1].group;
  const bindingTex = (b) => lastGroup.desc.entries[b].resource.texture;
  expect(bindingTex(0).format === "rgba8unorm" && bindingTex(0).label === "ge-tex-0", label + ": composite t0 albedo rgba8");
  expect(bindingTex(1).format === "rgba16float" && bindingTex(1).label === "ge-tex-4", label + ": composite t1 display rgba16f");
  expect(bindingTex(2).format === "rgba8unorm" && bindingTex(2).label === "ge-tex-1", label + ": composite t2 occ rgba8");
  const stored = lastGroup.desc.entries[4].resource.texture;
  expect(stored.format === "rgba16float" && stored.label === "ge-tex-8" && (stored.usage & GPUTextureUsage.STORAGE_BINDING) !== 0, label + ": composite binding4 dummy storage");
  const maskTex = lastGroup.desc.entries[5].resource.texture;
  expect(maskTex.label === "ge-tex-6" && maskTex.format === "rgba16float", label + ": composite binding5 final mask");

  // Visibility pipeline bind groups: raw -> blurH -> blurV -> combine.
  const gtex = (idx, b) => sbg[idx].group.desc.entries[b].resource.texture;
  expect(gtex(displayIdx + 1, 0).label === "ge-tex-1" && gtex(displayIdx + 1, 4).label === "ge-tex-6", label + ": vis_raw occ -> raw");
  expect(gtex(displayIdx + 2, 0).label === "ge-tex-6" && gtex(displayIdx + 2, 4).label === "ge-tex-8" && gtex(displayIdx + 2, 5).label === "ge-tex-7", label + ": blurH raw -> ping");
  expect(gtex(displayIdx + 3, 0).label === "ge-tex-8" && gtex(displayIdx + 3, 4).label === "ge-tex-7" && gtex(displayIdx + 3, 5).label === "ge-tex-6", label + ": blurV ping -> pong");
  expect(gtex(displayIdx + 4, 0).label === "ge-tex-1" && gtex(displayIdx + 4, 4).label === "ge-tex-6" && gtex(displayIdx + 4, 5).label === "ge-tex-7", label + ": combine occ + pong -> final");
  expect(dv.getFloat32((displayIdx + 2) * 256 + 164, true) === 1 && dv.getFloat32((displayIdx + 2) * 256 + 168, true) === 0, label + ": blurH mode uniform");
  expect(dv.getFloat32((displayIdx + 3) * 256 + 164, true) === 0 && dv.getFloat32((displayIdx + 3) * 256 + 168, true) === 0, label + ": blurV mode uniform");
  expect(dv.getFloat32((displayIdx + 4) * 256 + 164, true) === 0 && dv.getFloat32((displayIdx + 4) * 256 + 168, true) === 1, label + ": combine mode uniform");
  expect(dv.getFloat32((displayIdx + 4) * 256 + 168, true) === 1 && dv.getFloat32(lastSnap + 168, true) === 0, label + ": combine mode reset before draw");
  return { dispatches, ops };
}

expect(typeof host.imports.ge_upload_tex_rect === "function", "host exposes ge_upload_tex_rect");

// Low preset (256x112 world grid, dirs 8).
let outW = 480, outH = 270;
const handle = wasm.web_init(42n, 256, 112, 8, 0);
expect(typeof handle === "bigint" && handle !== 0n, "web_init returns nonzero u64 handle");
const infoPtr = wasm.blood_alloc(32, 4) >>> 0;
const baseWrites = device.writeTextures.length;
for (let i = 0; i < 20; i++) expect(wasm.web_step(handle, 0, 1 / 60) === 0, "step ok");
checkFrame("low", 1);
expect(device.writeTextures.length === baseWrites + 2, "first frame uploads albedo+occ (2 writeTexture), got " + (device.writeTextures.length - baseWrites));
expect(device.writeTextures[baseWrites].dst.texture.label === "ge-tex-0" && device.writeTextures[baseWrites].size.width === 4096 && device.writeTextures[baseWrites].size.height === 1792, "albedo upload 4096x1792");
expect(device.writeTextures[baseWrites].layout.bytesPerRow === 16384, "albedo bytesPerRow 16384");
expect(device.writeTextures[baseWrites + 1].dst.texture.label === "ge-tex-1", "occ upload to ge-tex-1");
const texByLabel = () => Object.fromEntries(device.created.textures.filter((t) => t.label && t.label.startsWith("ge-tex-") && !t.destroyed).map((t) => [t.label, t]));
let cur = texByLabel();
expect(cur["ge-tex-2"].size[0] === 256 && cur["ge-tex-2"].size[1] === 8 * 9 + 8 * 112, "low sweep tex dims " + cur["ge-tex-2"].size);
expect(cur["ge-tex-4"].size[0] === 256 && cur["ge-tex-4"].size[1] === 112, "low display dims");
expect(cur["ge-tex-5"].size[0] === 256 && cur["ge-tex-5"].size[1] === 112, "low material dims");
expect(cur["ge-tex-6"].size[0] === 640 && cur["ge-tex-6"].size[1] === 640, "raw/final mask dims");
expect(cur["ge-tex-7"].size[0] === 640 && cur["ge-tex-7"].size[1] === 640, "blur pong mask dims");
expect(cur["ge-tex-8"].size[0] === 640 && cur["ge-tex-8"].size[1] === 640, "blur ping mask dims");
expect(cur["ge-tex-6"].format === "rgba16float" && cur["ge-tex-6"].usage === (GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.STORAGE_BINDING), "mask tex fmt/usage");
expect(cur["ge-tex-4"].format === "rgba16float" && cur["ge-tex-4"].usage === (GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.STORAGE_BINDING), "light tex fmt/usage");
analyzeLastFrame("low", { lightW: 256, lightH: 112, dirs: 8 });
const fullWrites = () => device.writeTextures.filter((w) => w.size.width === 4096 && w.size.height === 1792).length;
expect(fullWrites() === 2, "no full albedo/occ upload on clean frame");

for (let i = 0; i < 10; i++) wasm.web_step(handle, 2, 1 / 60);
checkFrame("low2", 1);
analyzeLastFrame("low2", { lightW: 256, lightH: 112, dirs: 8 });
expect(fullWrites() === 2, "no full albedo/occ re-upload on movement (rect uploads only)");
expect(device.writeTextures.length > baseWrites + 2, "fruit lamp sway emits region uploads");

expect(wasm.web_configure(handle, 256, 112, 16, 1) === 0, "configure medium");
outW = 640; outH = 360;
checkFrame("medium", 1);
cur = texByLabel();
expect(Object.keys(cur).length === 9, "9 live game textures after configure, got " + Object.keys(cur).length);
expect(cur["ge-tex-2"].size[0] === 256 && cur["ge-tex-2"].size[1] === 8 * 17 + 8 * 112, "medium sweep tex dims " + cur["ge-tex-2"].size);
analyzeLastFrame("medium", { lightW: 256, lightH: 112, dirs: 16 });

expect(wasm.web_configure(handle, 512, 224, 16, 1) === 0, "configure high");
outW = 1280; outH = 720;
for (let i = 0; i < 5; i++) wasm.web_step(handle, 0, 1 / 60);
checkFrame("high", 1);
cur = texByLabel();
expect(cur["ge-tex-2"].size[0] === 512 && cur["ge-tex-2"].size[1] === 8 * 17 + 8 * 224, "high sweep tex dims " + cur["ge-tex-2"].size);
expect(cur["ge-tex-4"].size[0] === 512 && cur["ge-tex-4"].size[1] === 224, "high display dims");
analyzeLastFrame("high", { lightW: 512, lightH: 224, dirs: 16 });

expect(wasm.web_configure(handle, 128, 56, 8, 0) === 0, "configure minimal");
outW = 360; outH = 202;
checkFrame("minimal", 1);
cur = texByLabel();
expect(cur["ge-tex-2"].size[0] === 128 && cur["ge-tex-2"].size[1] === 8 * 9 + 8 * 56, "minimal sweep tex dims");
analyzeLastFrame("minimal", { lightW: 128, lightH: 56, dirs: 8 });

const beforeUploads = device.writeTextures.length;
const fullBeforeReseed = fullWrites();
wasm.web_step(handle, 64, 1 / 60);
wasm.web_step(handle, 0, 1 / 60);
checkFrame("reseed", 1);
expect(device.writeTextures.length >= beforeUploads + 2, "reseed marks world dirty → uploads");
analyzeLastFrame("reseed", { lightW: 128, lightH: 56, dirs: 8 });
expect(fullWrites() === fullBeforeReseed + 2, "reseed adds exactly 2 full-size uploads");
expect(device.submits.length === 6, "submits: " + device.submits.length);

const arena = device.created.buffers.find((b) => b.label === "ge-uniform-arena");
expect(arena && arena.size === 2048 * 256, "arena size");
expect(arena.usage & GPUBufferUsage.UNIFORM && arena.usage & GPUBufferUsage.COPY_DST, "arena usage");

console.log("mock WebGPU host test: ok");
console.log(`  frames submitted: ${device.submits.length}, textures created: ${device.created.textures.length}, bind groups: ${device.created.bindGroups.length}, writeTexture calls: ${device.writeTextures.length}`);
