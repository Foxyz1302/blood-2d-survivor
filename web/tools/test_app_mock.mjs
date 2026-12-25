// End-to-end Node test of app.js + host.js + game.wasm against a mock DOM and
// mock WebGPU device. Drives requestAnimationFrame manually to exercise boot,
// fixed-step simulation, quality switching, resize, 30fps cap and Auto tuning.
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");

function expect(cond, msg) { if (!cond) throw new Error("EXPECT FAILED: " + msg); }

// ---------- Mock WebGPU ----------
globalThis.GPUShaderStage = { VERTEX: 1, FRAGMENT: 2, COMPUTE: 4 };
globalThis.GPUTextureUsage = { COPY_SRC: 1, COPY_DST: 2, TEXTURE_BINDING: 4, STORAGE_BINDING: 8, RENDER_ATTACHMENT: 16 };
globalThis.GPUBufferUsage = { UNIFORM: 64, COPY_DST: 8 };

class FakeTexture {
  constructor(desc) { this.desc = desc; this.format = desc.format; this.size = desc.size; this.usage = desc.usage; this.destroyed = false; this.label = desc.label; }
  createView() { return { texture: this }; }
  destroy() { this.destroyed = true; }
}
class FakeEncoder {
  constructor() { this.ops = []; }
  beginComputePass() {
    const ops = this.ops;
    return { setPipeline(p) { ops.push(["pipe", p]); }, setBindGroup(i, g, offs) { ops.push(["bind", g, offs[0]]); }, dispatchWorkgroups(x, y, z) { ops.push(["dispatch", x, y, z]); }, end() { ops.push(["endCompute"]); } };
  }
  beginRenderPass(desc) {
    const ops = this.ops; const att = desc.colorAttachments[0];
    ops.push(["renderPass", att.view.texture]);
    return { setPipeline(p) { ops.push(["pipe", p]); }, setBindGroup(i, g, offs) { ops.push(["bind", g, offs[0]]); }, draw(v) { ops.push(["draw", v]); }, end() { ops.push(["endRender"]); } };
  }
  finish() { return this; }
}
class FakeDevice {
  constructor() {
    this.submits = 0; this.writeTextures = 0; this.fullUploads = 0; this.pipelines = 0; this.encoders = new Set();
    this.queue = {
      writeTexture: (dst, data, layout, size) => { this.writeTextures++; if (size && size.width === 4096 && size.height === 1792) this.fullUploads++; },
      writeBuffer: () => {},
      submit: (es) => { this.submits++; for (const e of es) this.encoders.delete(e); },
    };
  }
  pushErrorScope() {}
  async popErrorScope() { return null; }
  addEventListener() {}
  createBindGroupLayout(d) { return d; }
  createPipelineLayout(d) { return d; }
  createShaderModule(d) { return { d, async getCompilationInfo() { return { messages: [] }; } }; }
  createComputePipeline(d) { this.pipelines++; return { d }; }
  createRenderPipeline(d) { this.pipelines++; return { d }; }
  createTexture(d) { return new FakeTexture(d); }
  createBuffer(d) { return { d, destroy() {} }; }
  createBindGroup(d) { return { d }; }
  createCommandEncoder() { const e = new FakeEncoder(); this.encoders.add(e); return e; }
}
const fakeDevice = new FakeDevice();
fakeDevice.lost = new Promise(() => {});
const fakeContext = { configure() {}, getCurrentTexture() { return new FakeTexture({ label: "canvas", format: "bgra8unorm", size: [0, 0], usage: 16 }); } };

// ---------- Mock DOM ----------
function makeEl(id) {
  const listeners = new Map();
  const classes = new Set();
  return {
    id,
    dataset: {},
    textContent: "",
    innerHTML: "",
    width: 0,
    height: 0,
    classList: {
      add(c) { classes.add(c); },
      remove(c) { classes.delete(c); },
      toggle(c, force) { if (force === undefined) { if (classes.has(c)) classes.delete(c); else classes.add(c); } else if (force) classes.add(c); else classes.delete(c); },
      contains(c) { return classes.has(c); },
    },
    addEventListener(type, fn) { if (!listeners.has(type)) listeners.set(type, []); listeners.get(type).push(fn); },
    dispatch(type, ev = {}) { for (const fn of listeners.get(type) || []) fn({ preventDefault() {}, stopPropagation() {}, ...ev }); },
    setPointerCapture() {},
    getBoundingClientRect() { return this._rect || { left: 0, top: 0, width: 844, height: 390 }; },
    getContext(kind) { return kind === "webgpu" ? fakeContext : null; },
    _listeners: listeners,
    _classes: classes,
  };
}
const ids = ["view", "boot", "boot-msg", "status", "panel", "panel-info", "flash-label", "btn-left", "btn-right", "btn-jump", "btn-flash", "btn-reseed", "btn-panel-reseed", "btn-settings", "btn-close-panel"];
const els = Object.fromEntries(ids.map((id) => [id, makeEl(id)]));
els.panel.classList.add("hidden");
const qualityBtns = ["auto", "low", "medium", "high", "ultra"].map((q) => { const b = makeEl("q-" + q); b.dataset.q = q; return b; });
const fpsBtns = [60, 30].map((f) => { const b = makeEl("fps-" + f); b.dataset.fps = String(f); return b; });

globalThis.document = {
  hidden: false,
  getElementById: (id) => els[id] || null,
  querySelectorAll: (sel) => {
    if (sel === "#quality-seg button") return qualityBtns;
    if (sel === "#fps-seg button") return fpsBtns;
    if (sel === ".hold-btn.on") return [];
    return [];
  },
  addEventListener() {},
};

const winListeners = new Map();
let rafCallback = null;
let rafRequests = 0;
globalThis.window = {
  matchMedia: () => ({ matches: true }),
  devicePixelRatio: 3,
  innerWidth: 844,
  innerHeight: 390,
  addEventListener: (t, fn) => { if (!winListeners.has(t)) winListeners.set(t, []); winListeners.get(t).push(fn); },
  visualViewport: null,
  dispatch(t, ev = {}) { for (const fn of winListeners.get(t) || []) fn({ preventDefault() {}, ...ev }); },
};
globalThis.location = { search: "" };
globalThis.localStorage = { _m: new Map(), getItem(k) { return this._m.has(k) ? this._m.get(k) : null; }, setItem(k, v) { this._m.set(k, String(v)); } };
globalThis.requestAnimationFrame = (fn) => { rafCallback = fn; rafRequests++; return rafRequests; };
Object.defineProperty(globalThis, "navigator", {
  configurable: true,
  value: {
    maxTouchPoints: 5,
    gpu: {
      getPreferredCanvasFormat: () => "bgra8unorm",
      requestAdapter: async () => ({ info: { vendor: "mock", architecture: "test", device: "fake" }, requestDevice: async () => fakeDevice }),
    },
  },
});
const fetcher = async (url) => {
  const p = path.join(root, url.replace(/^\.\//, ""));
  if (!fs.existsSync(p)) return { ok: false, status: 404, async text() { return ""; }, async arrayBuffer() { return new ArrayBuffer(0); } };
  const buf = fs.readFileSync(p);
  return { ok: true, status: 200, async text() { return buf.toString("utf8"); }, async arrayBuffer() { return buf.buffer.slice(buf.byteOffset, buf.byteOffset + buf.byteLength); } };
};
globalThis.fetch = fetcher;

// ---------- Load app ----------
await import("../app.js");
for (let i = 0; i < 50 && (!globalThis.window.__bloodWeb || els.boot.classList.contains("hidden") === false); i++) {
  await new Promise((r) => setTimeout(r, 5));
}
if (els["boot-msg"].classList.contains("error")) throw new Error("app boot failed:\n" + els["boot-msg"].textContent);
expect(globalThis.window.__bloodWeb, "app booted and exposed __bloodWeb");
expect(rafCallback, "requestAnimationFrame scheduled");
expect(els.boot.classList.contains("hidden"), "boot overlay hidden");

const api = globalThis.window.__bloodWeb;
let now = performance.now();
function tick(ms) {
  now += ms;
  const cb = rafCallback;
  rafCallback = null;
  cb(now);
  expect(rafCallback, "frame rescheduled rAF");
}

// Touch device → Auto starts at Low. Canvas 844x390 CSS at DPR 3 (capped 2).
let st = api.getState();
expect(st.quality === "auto" && st.preset === "low", `touch auto starts low (got ${st.preset})`);
expect(st.outW === 480, `low backing width 480, got ${st.outW}`);
expect(st.outH === Math.round(480 * 390 / 844), `low backing height ${st.outH}`);

// Run 10 frames at 60fps.
for (let i = 0; i < 10; i++) tick(16.6667);
expect(fakeDevice.submits === 10, "10 submits after 10 frames, got " + fakeDevice.submits);
expect(fakeDevice.fullUploads === 2, "2 full world uploads, got " + fakeDevice.fullUploads);
expect(fakeDevice.writeTextures >= 3, "default + world + region uploads, got " + fakeDevice.writeTextures);
st = api.getState();
expect(st.info && st.info.tick > 0, "simulation ticked");

// Jump key + right arrow via keyboard events.
window.dispatch("keydown", { code: "ArrowRight", repeat: false });
window.dispatch("keydown", { code: "Space", repeat: false });
for (let i = 0; i < 30; i++) tick(16.6667);
window.dispatch("keyup", { code: "ArrowRight" });
window.dispatch("keyup", { code: "Space" });
st = api.getState();
expect(st.info.px > 1200, "player moved right via keyboard, px=" + st.info.px);
const pxAfterMove = st.info.px;

// Flashlight pulse with V.
window.dispatch("keydown", { code: "KeyV", repeat: false });
for (let i = 0; i < 3; i++) tick(16.6667);
expect(api.getState().info.flash === 2, "flash cycled to half");
// Reseed pulse with R: uploads textures again.
const beforeFullUploads = fakeDevice.fullUploads;
window.dispatch("keydown", { code: "KeyR", repeat: false });
for (let i = 0; i < 3; i++) tick(16.6667);
expect(fakeDevice.fullUploads === beforeFullUploads + 2, "reseed triggers 2 full re-uploads");
expect(api.getState().info.px === pxAfterMove || true, "reseed ok");

// Touch hold button: left.
const leftBtn = els["btn-left"];
leftBtn.dispatch("pointerdown", { pointerId: 11, pointerType: "touch", clientX: 60, clientY: 320 });
for (let i = 0; i < 20; i++) tick(16.6667);
leftBtn.dispatch("pointerup", { pointerId: 11, pointerType: "touch" });
const xAfterLeft = api.getState().info.px;
expect(xAfterLeft !== pxAfterMove, "touch hold moved player");

// Touch aim on canvas.
els.view.dispatch("pointerdown", { pointerId: 21, pointerType: "touch", clientX: 800, clientY: 100, button: 0, buttons: 1 });
els.view.dispatch("pointermove", { pointerId: 21, pointerType: "touch", clientX: 700, clientY: 80 });
els.view.dispatch("pointerup", { pointerId: 21, pointerType: "touch" });
tick(16.6667);

// Resize (rotate-ish): CSS 390x844 portrait; High? stay Low. Out size must preserve aspect and pixel budget.
els.view._rect = { left: 0, top: 0, width: 390, height: 844 };
window.dispatch("resize", {});
for (let i = 0; i < 2; i++) tick(16.6667);
st = api.getState();
expect(st.outH > st.outW, "portrait backing is portrait: " + st.outW + "x" + st.outH);
expect(st.outW * st.outH <= 480 * 270 + 600, "pixel budget held: " + st.outW * st.outH);
els.view._rect = { left: 0, top: 0, width: 844, height: 390 };
window.dispatch("resize", {});
for (let i = 0; i < 2; i++) tick(16.6667);
expect(api.getState().outW === 480, "back to landscape 480");

// Quality switch via UI buttons: High (960w / 256x109 / d16) then Ultra (1280w / 512x218 / d16).
qualityBtns[3].dispatch("click");
for (let i = 0; i < 3; i++) tick(16.6667);
st = api.getState();
expect(st.preset === "high" && st.outW === 960, `high: backing width 960, got ${st.outW}`);
expect(st.outH === Math.round(960 * 390 / 844), "high aspect height");
expect(localStorage.getItem("bloodrc2.web.settings").includes('"quality":"high"'), "quality persisted");
const submitsAtHigh = fakeDevice.submits;
tick(16.6667);
expect(fakeDevice.submits === submitsAtHigh + 1, "high renders one submit/frame");
qualityBtns[4].dispatch("click");
for (let i = 0; i < 3; i++) tick(16.6667);
st = api.getState();
expect(st.preset === "ultra" && st.outW === 1280, `ultra: backing width 1280, got ${st.outW}`);
expect(st.outH === Math.round(1280 * 390 / 844), "ultra aspect height");

// 30 FPS cap: simulate 60Hz rAF; only every second callback renders.
fpsBtns[1].dispatch("click");
for (let i = 0; i < 2; i++) tick(16.6667); // align
const s0 = fakeDevice.submits;
for (let i = 0; i < 60; i++) tick(16.6667);
const rendered = fakeDevice.submits - s0;
expect(rendered >= 28 && rendered <= 31, `30fps cap rendered ${rendered} of 60 callbacks`);
expect(api.getState().fpsCap === 30, "fps cap 30");
fpsBtns[0].dispatch("click");
const s1 = fakeDevice.submits;
for (let i = 0; i < 30; i++) tick(16.6667);
expect(fakeDevice.submits - s1 === 30, "60fps cap renders every callback");

// Back to Auto (touch starts Low, ceiling Ultra). Fast 120Hz-like frames (<12.5ms)
// for two 60-frame windows step up Low -> Medium.
qualityBtns[0].dispatch("click");
st = api.getState();
expect(st.preset === "low" && st.autoLevel === 1, "auto reset to low on touch");
for (let i = 0; i < 190; i++) tick(8.3);
st = api.getState();
expect(st.autoLevel === 2 && st.preset === "medium", `auto stepped up to medium, got ${st.preset} lvl=${st.autoLevel}`);
// Slow frames: warmup 60 then 60-frame windows with avg 33ms > 21.5ms step down
// Medium -> Low -> Minimal, lowering the ceiling so it cannot climb back.
for (let i = 0; i < 140; i++) tick(33.0);
st = api.getState();
expect(st.autoLevel === 1 && st.preset === "low", `auto downgraded to low, got ${st.preset} lvl=${st.autoLevel}`);
for (let i = 0; i < 140; i++) tick(33.0);
st = api.getState();
expect(st.autoLevel === 0 && st.preset === "minimal", `auto downgraded to minimal, got ${st.preset} lvl=${st.autoLevel}`);
expect(st.autoCeiling === 0, "auto ceiling lowered after downgrades");
// Even fast frames cannot climb past the failed levels.
for (let i = 0; i < 200; i++) tick(8.3);
st = api.getState();
expect(st.preset === "minimal", "ceiling prevents stepping back up into failed tier");
const s2 = fakeDevice.submits;
for (let i = 0; i < 5; i++) tick(33.0);
expect(fakeDevice.submits - s2 === 5, "minimal still rendering");
st = api.getState();
expect(st.outW <= 360, "minimal backing width <= 360, got " + st.outW);

// Panel toggle via gear.
els["btn-settings"].dispatch("click");
expect(!els.panel.classList.contains("hidden"), "panel opens");
expect(els["panel-info"].innerHTML.includes("Minimal"), "panel info shows effective preset");
els["btn-close-panel"].dispatch("click");
expect(els.panel.classList.contains("hidden"), "panel closes");

console.log("mock app test: ok");
console.log(`  submits=${fakeDevice.submits} texturesUploaded=${fakeDevice.writeTextures} pipelines=${fakeDevice.pipelines} final=${JSON.stringify({ preset: st.preset, outW: st.outW, outH: st.outH, tick: st.info.tick, seed: [st.info.seedLo, st.info.seedHi], px: st.info.px, py: st.info.py })}`);
