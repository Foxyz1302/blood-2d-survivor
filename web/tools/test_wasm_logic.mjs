// Headless smoke test of web/game.wasm game logic with a no-op GpuExec stub.
// Verifies Box2D physics, worldgen, step/frame/configure/info exports in Node.
import fs from "node:fs";
import { fileURLToPath } from "node:url";
import path from "node:path";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const wasmPath = path.join(root, "game.wasm");
const calls = { dispatch: 0, draw: 0, texture: 0, bind: 0, pipeline: 0, shader: 0 };
const imports = {
  env: {
    ge_create: () => 1n,
    ge_destroy: () => {},
    ge_shader: () => { calls.shader++; return 0; },
    ge_pipeline: () => { calls.pipeline++; return 0; },
    ge_texture: () => { calls.texture++; return 0; },
    ge_buffer: () => 0,
    ge_upload_tex: () => 0,
    ge_upload_tex_rect: () => { calls.uploads = (calls.uploads || 0) + 1; return 0; },
    ge_upload_buf: () => 0,
    ge_set_u32: () => 0,
    ge_set_f32: () => 0,
    ge_bind: () => { calls.bind++; return 0; },
    ge_dispatch: () => { calls.dispatch++; return 0; },
    ge_sweep: (_ctx, _pipe, _be, _bo, steps) => { calls.dispatch += steps >>> 0; calls.sweeps = (calls.sweeps || 0) + 1; return 0; },
    ge_draw: () => { calls.draw++; return 0; },
    ge_readback: () => -1,
    ge_present: () => 0,
  },
};
const { instance } = await WebAssembly.instantiate(fs.readFileSync(wasmPath), imports);
const e = instance.exports;
if (e.__wasm_call_ctors) e.__wasm_call_ctors();
const h = e.web_init(42n, 256, 112, 8, 0);
if (!h) throw new Error("web_init failed");
const infoPtr = e.blood_alloc(32, 4) >>> 0;
function info() {
  e.web_info(h, infoPtr, 8);
  return Array.from(new Uint32Array(e.memory.buffer, infoPtr, 8));
}
const DT = 1 / 60;
function run(n, input) { for (let i = 0; i < n; i++) { if (e.web_step(h, input, DT) !== 0) throw new Error("web_step failed"); } }
function frame(outW, outH) {
  const r = e.web_frame(h, 0, 0, 0, 0.5, outW, outH);
  if (r !== 0) throw new Error("web_frame failed: " + r);
}
run(60, 0);
frame(480, 270);
let a = info();
console.log("after 60 idle steps:", { seed: a[0], tick: a[2], flash: a[3], grounded: a[4], px: a[5], py: a[6], lamps: a[7], calls: { ...calls } });
if (calls.draw !== 1) throw new Error("expected 1 draw");
if (calls.dispatch !== 1 + 64 + 28 + 1 + 1 + 1 + 1 + 1 + 1) throw new Error("expected 99 dispatches on low frame (material + 4-step sweep chunks + display + vis raw/blur), got " + calls.dispatch);
if (calls.sweeps !== 2) throw new Error("expected 2 batched sweeps per frame, got " + calls.sweeps);
const y0 = a[6];
const x0 = a[5];
run(30, 2); // IN_RIGHT
a = info();
calls.dispatch = 0; calls.sweeps = 0;
frame(480, 270);
console.log("after 30 right steps:", { px: a[5], py: a[6], grounded: a[4], frameDispatches: calls.dispatch });
if (a[5] <= x0) throw new Error("player did not move right: " + a[5] + " vs " + x0);
if (calls.dispatch !== 99) throw new Error("runtime frame expected 99 dispatches, got " + calls.dispatch);
if (calls.sweeps !== 2) throw new Error("runtime frame should sweep every frame");
// Jump: press and hold jump for 12 steps.
run(1, 16);
let apex = 1e9;
for (let i = 0; i < 30; i++) { run(1, 16); const q = info(); if (q[6] < apex) apex = q[6]; }
console.log("jump apex py:", apex, "ground py:", y0);
if (!(apex < y0 - 20)) throw new Error("jump did not raise player");
// Flashlight cycle with IN_VISION edge.
run(1, 32); run(1, 0); let f = info()[3];
console.log("flash mode after vision pulse:", f);
if (f !== 2) throw new Error("flash mode did not cycle");
// Reseed with IN_RESTART edge.
run(1, 64); run(1, 0); const s = info();
console.log("seed after restart:", s[0], "(was 42)");
if (s[0] === 42) throw new Error("seed did not change on restart");
// Reconfigure to high (dirs 16); runtime pipeline stays the same every frame.
calls.dispatch = 0; calls.sweeps = 0;
if (e.web_configure(h, 256, 112, 16, 0) !== 0) throw new Error("web_configure high failed");
frame(960, 540);
console.log("high frame dispatches:", calls.dispatch, "(expect 1 + 64 + 28 + 1 + 1 + 1 + 1 + 1 + 1 = 99)");
if (calls.dispatch !== 99) throw new Error("unexpected high dispatch count");
if (calls.sweeps !== 2) throw new Error("expected 2 sweeps on high frame");
// Ultra grid.
calls.dispatch = 0; calls.sweeps = 0;
if (e.web_configure(h, 512, 224, 16, 0) !== 0) throw new Error("web_configure ultra failed");
frame(1280, 720);
console.log("ultra frame dispatches:", calls.dispatch, "(expect 1 + 128 + 56 + 1 + 1 + 1 + 1 + 1 + 1 = 191)");
if (calls.dispatch !== 191) throw new Error("unexpected ultra dispatch count");
// Dynamic update hooks if present.
if (typeof e.web_move_emissive === "function") {
  if (e.web_move_emissive(h, 0, 128, 128, 1, 0.5, 0.2) !== 0) throw new Error("web_move_emissive failed");
  if (e.web_break_tile(h, 2, 2) !== 0) throw new Error("web_break_tile failed");
  frame(1280, 720);
  console.log("dynamic update hooks ok; rect uploads:", calls.uploads || 0);
}
console.log("wasm logic smoke test: ok (ge_sweep batch calls: " + calls.sweeps + ")");
