import { GpuExecHost, SHADER_PATHS } from "./host.js?v=5";

const FIXED_MS = 1000 / 60;
const IN_LEFT = 1;
const IN_RIGHT = 2;
const IN_JUMP = 16;
const IN_VISION = 32;
const IN_RESTART = 64;

const PRESETS = {
  minimal: { key: "minimal", label: "Minimal", renderWidth: 360, lightW: 128, lightH: 56, dirs: 8, maxPixels: 360 * 202 },
  low: { key: "low", label: "Low", renderWidth: 480, lightW: 256, lightH: 112, dirs: 8, maxPixels: 480 * 270 },
  medium: { key: "medium", label: "Medium", renderWidth: 640, lightW: 256, lightH: 112, dirs: 16, maxPixels: 640 * 360 },
  high: { key: "high", label: "High", renderWidth: 960, lightW: 256, lightH: 112, dirs: 16, maxPixels: 960 * 540 },
  ultra: { key: "ultra", label: "Ultra", renderWidth: 1280, lightW: 512, lightH: 224, dirs: 16, maxPixels: 1280 * 720 },
};
const AUTO_LADDER = ["minimal", "low", "medium", "high", "ultra"];
const QUALITY_KEYS = ["auto", "low", "medium", "high", "ultra"];
const STORAGE_KEY = "bloodrc2.web.settings";
const FLASH_NAMES = ["Off", "Full", "Half", "Strobe"];

// Auto tuning thresholds (milliseconds between rAF callbacks, averaged over 60 frames).
const AUTO_SLOW_MS = 21.5;
const AUTO_FAST_MS = 12.5;
const AUTO_WINDOW = 60;
const WARMUP_FRAMES = 60;

const isTouchDevice = (navigator.maxTouchPoints || 0) > 0 || window.matchMedia("(pointer: coarse)").matches;

const $ = (id) => document.getElementById(id);
const canvas = $("view");
const bootEl = $("boot");
const bootMsg = $("boot-msg");
const statusEl = $("status");
const panelEl = $("panel");
const panelInfoEl = $("panel-info");
const flashLabelEl = $("flash-label");

let device = null;
let context = null;
let host = null;
let wasm = null;
let handle = 0n;
let infoPtr = 0;
let running = false;
let rafStarted = false;

let outW = 0;
let outH = 0;
let lightW = 0;
let lightH = 0;
let lightDirs = 0;
let resizePending = true;

let settings = loadSettings();
let autoLevel = isTouchDevice ? 1 : 2;
let autoCeiling = AUTO_LADDER.length - 1;
let warmup = WARMUP_FRAMES;
let fpsEma = 0;
let renderEma = 0;
let frameCounter = 0;
let lastFlash = -1;
let lastInfo = null;
let profileOverride = null;

const timing = { sum: 0, n: 0, fastStreak: 0 };

const input = { left: false, right: false, jump: false };
let pendingPulse = 0;
const aim = { active: false, x: 0, y: 0, pointerId: null };

let acc = 0;
let lastRaf = 0;
let lastRender = 0;

function loadSettings() {
  const fallback = { quality: "auto", fpsCap: 60 };
  try {
    const raw = JSON.parse(localStorage.getItem(STORAGE_KEY) || "{}");
    const quality = QUALITY_KEYS.includes(raw.quality) ? raw.quality : "auto";
    const fpsCap = raw.fpsCap === 30 ? 30 : 60;
    return { quality, fpsCap };
  } catch {
    return fallback;
  }
}

function saveSettings() {
  try {
    localStorage.setItem(STORAGE_KEY, JSON.stringify({ quality: settings.quality, fpsCap: settings.fpsCap }));
  } catch {
    // localStorage can be unavailable in private mode; settings stay session-only.
  }
}

function getSeed() {
  try {
    const s = new URLSearchParams(location.search).get("seed");
    if (s && /^[0-9]+$/.test(s)) return BigInt(s);
  } catch {
    // ignore malformed seed
  }
  return 42n;
}

function effectiveKey() {
  if (profileOverride && PRESETS[profileOverride]) return profileOverride;
  return settings.quality === "auto" ? AUTO_LADDER[autoLevel] : settings.quality;
}

function effectivePreset() {
  return PRESETS[effectiveKey()];
}

function bootError(message) {
  bootEl.classList.remove("hidden");
  bootMsg.classList.add("error");
  bootMsg.textContent = message;
}

function showBootMessage(text) {
  bootEl.classList.remove("hidden");
  bootMsg.classList.remove("error");
  bootMsg.textContent = text;
}

function hideBoot() {
  bootEl.classList.add("hidden");
}

function computeOutSize(preset) {
  const rect = canvas.getBoundingClientRect();
  const cssW = Math.max(1, rect.width || window.innerWidth || 1);
  const cssH = Math.max(1, rect.height || window.innerHeight || 1);
  const dprCap = Math.min(window.devicePixelRatio || 1, 2);
  let w = Math.max(160, Math.min(preset.renderWidth, Math.round(cssW * dprCap)));
  let h = Math.max(1, Math.round(w * cssH / cssW));
  const area = w * h;
  if (area > preset.maxPixels) {
    const s = Math.sqrt(preset.maxPixels / area);
    w = Math.max(2, Math.round(w * s));
    h = Math.max(1, Math.round(h * s));
  }
  return { outW: w, outH: h };
}

function syncCanvasSize(preset) {
  const { outW: w, outH: h } = computeOutSize(preset);
  if (canvas.width !== w || canvas.height !== h) {
    canvas.width = w;
    canvas.height = h;
  }
  outW = w;
  outH = h;
}

function syncLightDims(preset, forceConfigure) {
  const changed = preset.lightW !== lightW || preset.lightH !== lightH || preset.dirs !== lightDirs;
  lightW = preset.lightW;
  lightH = preset.lightH;
  lightDirs = preset.dirs;
  if ((changed || forceConfigure) && wasm && handle) {
    const rc = wasm.web_configure(handle, lightW, lightH, preset.dirs, 0);
    if (rc !== 0) console.warn("web_configure returned", rc);
  }
}

function applyEffectivePreset() {
  const preset = effectivePreset();
  syncCanvasSize(preset);
  syncLightDims(preset, true);
  resetTimingWindow(WARMUP_FRAMES);
  updatePanel();
  updateStatus();
}

function resetTimingWindow(frames) {
  timing.sum = 0;
  timing.n = 0;
  timing.fastStreak = 0;
  warmup = frames;
}

function setQuality(quality) {
  if (!QUALITY_KEYS.includes(quality)) return;
  settings.quality = quality;
  saveSettings();
  if (quality === "auto") {
    autoLevel = isTouchDevice ? 1 : 2;
    autoCeiling = AUTO_LADDER.length - 1;
  }
  applyEffectivePreset();
}

function setFpsCap(cap) {
  settings.fpsCap = cap === 30 ? 30 : 60;
  saveSettings();
  updatePanel();
  updateStatus();
}

function autoTune(avgMs) {
  if (profileOverride) return;
  if (avgMs > AUTO_SLOW_MS) {
    timing.fastStreak = 0;
    if (autoLevel > 0) {
      autoLevel -= 1;
      autoCeiling = Math.min(autoCeiling, autoLevel);
      applyEffectivePreset();
    }
  } else if (avgMs < AUTO_FAST_MS) {
    timing.fastStreak += 1;
    if (timing.fastStreak >= 2 && autoLevel < autoCeiling) {
      autoLevel += 1;
      applyEffectivePreset();
    }
  } else {
    timing.fastStreak = 0;
  }
}

function sampleTiming(dtMs) {
  if (dtMs > 0 && dtMs < 500) {
    fpsEma = fpsEma === 0 ? dtMs : fpsEma * 0.9 + dtMs * 0.1;
  }
  if (warmup > 0) {
    warmup -= 1;
    timing.sum = 0;
    timing.n = 0;
    return;
  }
  timing.sum += dtMs;
  timing.n += 1;
  if (timing.n >= AUTO_WINDOW) {
    const avg = timing.sum / timing.n;
    timing.sum = 0;
    timing.n = 0;
    if (settings.quality === "auto") autoTune(avg);
  }
}

function currentFps() {
  if (renderEma <= 0) return 0;
  return Math.round(1000 / renderEma);
}

function readInfo() {
  if (!wasm || !handle) return null;
  const n = wasm.web_info(handle, infoPtr, 8);
  if (n < 8) return null;
  const a = new Uint32Array(wasm.memory.buffer, infoPtr, 8);
  return {
    seedLo: a[0] >>> 0,
    seedHi: a[1] >>> 0,
    tick: a[2] >>> 0,
    flash: a[3] >>> 0,
    grounded: a[4] !== 0,
    px: a[5] >>> 0,
    py: a[6] >>> 0,
    lamps: a[7] >>> 0,
  };
}

function seedText(info) {
  if (!info) return "—";
  return ((BigInt(info.seedHi) << 32n) | BigInt(info.seedLo)).toString();
}

function modeText() {
  if (settings.quality === "auto") {
    const p = effectivePreset();
    return `Auto→${p.label}`;
  }
  return effectivePreset().label;
}

function updateStatus() {
  const p = effectivePreset();
  const parts = [];
  parts.push(`<b>${profileOverride ? `Profile:${p.label}` : modeText()}</b>`);
  parts.push(`${outW}×${outH}`);
  parts.push(`${currentFps()} fps${settings.fpsCap === 30 ? " (cap 30)" : ""}`);
  parts.push(`light ${lightW || p.lightW}×${lightH || p.lightH}·d${p.dirs}`);
  statusEl.innerHTML = parts.join(' <span class="dim">·</span> ');
  if (lastFlash >= 0) flashLabelEl.textContent = FLASH_NAMES[lastFlash] || "Full";
}

function updatePanel() {
  for (const b of document.querySelectorAll("#quality-seg button")) {
    b.classList.toggle("on", b.dataset.q === settings.quality);
  }
  for (const b of document.querySelectorAll("#fps-seg button")) {
    b.classList.toggle("on", Number(b.dataset.fps) === settings.fpsCap);
  }
  const p = effectivePreset();
  const lines = [];
  if (settings.quality === "auto") {
    lines.push(`Auto level: <b>${p.label}</b> (ceiling ${PRESETS[AUTO_LADDER[autoCeiling]].label})`);
  }
  lines.push(`Render: <b>${outW}×${outH}</b> → CSS upscale`);
  lines.push(`Light grid: <b>${lightW || p.lightW}×${lightH || p.lightH}</b> world cells, dirs <b>${p.dirs}</b> (square cells)`);
  lines.push(`Lighting: runtime dynamic sweep (material + sweep + display + composite)`);
  lines.push(`Flashlight: <b>${FLASH_NAMES[lastFlash >= 0 ? lastFlash : 1]}</b> · seed <b>${seedText(lastInfo)}</b>`);
  if (isTouchDevice) lines.push(`Touch device detected (Auto starts at Low)`);
  if (wasm && (typeof wasm.web_move_emissive === "function" || typeof wasm.web_break_tile === "function")) {
    lines.push(`Debug hooks: <b>__bloodWeb.moveEmissive / breakTile</b>`);
  }
  panelInfoEl.innerHTML = lines.join("\n");
}

function fail(message) {
  running = false;
  console.error(message);
  bootError(message);
}

function attachInput() {
  const holdButtons = [
    [$("btn-left"), "left"],
    [$("btn-right"), "right"],
    [$("btn-jump"), "jump"],
  ];
  for (const [btn, name] of holdButtons) {
    const down = (e) => {
      e.preventDefault();
      e.stopPropagation();
      input[name] = true;
      btn.classList.add("on");
      try { btn.setPointerCapture(e.pointerId); } catch { /* ignore */ }
    };
    const up = (e) => {
      e.preventDefault();
      input[name] = false;
      btn.classList.remove("on");
    };
    btn.addEventListener("pointerdown", down);
    btn.addEventListener("pointerup", up);
    btn.addEventListener("pointercancel", up);
    btn.addEventListener("lostpointercapture", () => { input[name] = false; btn.classList.remove("on"); });
    btn.addEventListener("contextmenu", (e) => e.preventDefault());
  }

  const flashBtn = $("btn-flash");
  flashBtn.addEventListener("pointerdown", (e) => {
    e.preventDefault();
    e.stopPropagation();
    pendingPulse |= IN_VISION;
    flashBtn.classList.add("on");
    setTimeout(() => flashBtn.classList.remove("on"), 90);
  });
  flashBtn.addEventListener("contextmenu", (e) => e.preventDefault());

  const reseedBtn = $("btn-reseed");
  reseedBtn.addEventListener("pointerdown", (e) => {
    e.preventDefault();
    e.stopPropagation();
    pendingPulse |= IN_RESTART;
    reseedBtn.classList.add("on");
    setTimeout(() => reseedBtn.classList.remove("on"), 90);
  });
  reseedBtn.addEventListener("contextmenu", (e) => e.preventDefault());
  $("btn-panel-reseed").addEventListener("click", () => { pendingPulse |= IN_RESTART; });

  $("btn-settings").addEventListener("click", () => {
    panelEl.classList.toggle("hidden");
    updatePanel();
  });
  $("btn-close-panel").addEventListener("click", () => panelEl.classList.add("hidden"));
  for (const b of document.querySelectorAll("#quality-seg button")) {
    b.addEventListener("click", () => setQuality(b.dataset.q));
  }
  for (const b of document.querySelectorAll("#fps-seg button")) {
    b.addEventListener("click", () => setFpsCap(Number(b.dataset.fps)));
  }

  const updateAim = (clientX, clientY) => {
    const rect = canvas.getBoundingClientRect();
    if (rect.width <= 0 || rect.height <= 0) return;
    aim.x = Math.min(1, Math.max(0, (clientX - rect.left) / rect.width));
    aim.y = Math.min(1, Math.max(0, (clientY - rect.top) / rect.height));
    aim.active = true;
  };

  canvas.addEventListener("pointerdown", (e) => {
    if (e.pointerType === "mouse" && e.button !== 0 && e.buttons === 0) return;
    if (e.pointerType !== "mouse") {
      aim.pointerId = e.pointerId;
      try { canvas.setPointerCapture(e.pointerId); } catch { /* ignore */ }
    }
    updateAim(e.clientX, e.clientY);
    e.preventDefault();
  });
  canvas.addEventListener("pointermove", (e) => {
    if (e.pointerType === "mouse" || e.pointerId === aim.pointerId) {
      updateAim(e.clientX, e.clientY);
    }
  });
  const endAim = (e) => {
    if (e.pointerType !== "mouse") aim.active = false;
    if (e.pointerId === aim.pointerId) aim.pointerId = null;
  };
  canvas.addEventListener("pointerup", endAim);
  canvas.addEventListener("pointercancel", endAim);
  canvas.addEventListener("pointerleave", (e) => {
    if (e.pointerType === "mouse") aim.active = false;
  });
  canvas.addEventListener("contextmenu", (e) => e.preventDefault());

  window.addEventListener("keydown", (e) => {
    const tag = (e.target && e.target.tagName) || "";
    if (tag === "INPUT" || tag === "TEXTAREA") return;
    let handled = true;
    switch (e.code) {
      case "ArrowLeft":
      case "KeyA":
        input.left = true;
        break;
      case "ArrowRight":
      case "KeyD":
        input.right = true;
        break;
      case "Space":
      case "KeyW":
      case "ArrowUp":
        input.jump = true;
        break;
      case "KeyV":
        if (!e.repeat) pendingPulse |= IN_VISION;
        break;
      case "KeyR":
        if (!e.repeat) pendingPulse |= IN_RESTART;
        break;
      case "Escape":
        panelEl.classList.add("hidden");
        break;
      default:
        handled = false;
    }
    if (handled) e.preventDefault();
  });
  window.addEventListener("keyup", (e) => {
    switch (e.code) {
      case "ArrowLeft":
      case "KeyA":
        input.left = false;
        break;
      case "ArrowRight":
      case "KeyD":
        input.right = false;
        break;
      case "Space":
      case "KeyW":
      case "ArrowUp":
        input.jump = false;
        break;
      default:
        break;
    }
  });
  window.addEventListener("blur", () => {
    input.left = false;
    input.right = false;
    input.jump = false;
    for (const el of document.querySelectorAll(".hold-btn.on")) el.classList.remove("on");
  });

  window.addEventListener("resize", () => { resizePending = true; });
  window.addEventListener("orientationchange", () => { resizePending = true; });
  if (window.visualViewport) window.visualViewport.addEventListener("resize", () => { resizePending = true; });

  document.addEventListener("visibilitychange", () => {
    if (document.hidden) {
      input.left = input.right = input.jump = false;
    } else {
      lastRaf = performance.now();
      acc = 0;
      resetTimingWindow(WARMUP_FRAMES);
    }
  });
}

function frame(now) {
  requestAnimationFrame(frame);
  if (!running) {
    lastRaf = now;
    return;
  }
  let rawDt = now - lastRaf;
  lastRaf = now;
  if (!(rawDt >= 0) || rawDt > 250) rawDt = FIXED_MS;
  sampleTiming(rawDt);

  if (resizePending) {
    resizePending = false;
    const before = `${outW}x${outH}`;
    const rp = effectivePreset();
    syncCanvasSize(rp);
    syncLightDims(rp, false);
    if (`${outW}x${outH}` !== before) {
      updatePanel();
      updateStatus();
    }
  }

  acc += rawDt;
  let steps = 0;
  while (acc >= FIXED_MS && steps < 5) {
    const bits =
      (input.left ? IN_LEFT : 0) |
      (input.right ? IN_RIGHT : 0) |
      (input.jump ? IN_JUMP : 0) |
      pendingPulse;
    pendingPulse = 0;
    let rc = 1;
    try {
      rc = wasm.web_step(handle, bits, FIXED_MS / 1000);
    } catch (err) {
      fail("wasm trap in web_step: " + (err && err.message ? err.message : err));
      return;
    }
    if (rc !== 0) {
      fail("web_step failed (code " + rc + ")");
      return;
    }
    acc -= FIXED_MS;
    steps += 1;
  }
  if (steps === 5) acc = 0;

  const renderInterval = settings.fpsCap === 30 ? 32.5 : 0;
  if (renderInterval > 0 && now - lastRender < renderInterval - 2.0) return;
  if (lastRender > 0) {
    const rd = now - lastRender;
    if (rd > 0 && rd < 1000) renderEma = renderEma === 0 ? rd : renderEma * 0.85 + rd * 0.15;
  }
  lastRender = now;

  const alpha = Math.min(1, Math.max(0, acc / FIXED_MS));
  let ax = 0;
  let ay = 0;
  let hasAim = 0;
  if (aim.active) {
    hasAim = 1;
    ax = aim.x * outW;
    ay = aim.y * outH;
  }
  let rc = 1;
  try {
    rc = wasm.web_frame(handle, ax, ay, hasAim, alpha, outW, outH);
  } catch (err) {
    fail("wasm trap in web_frame: " + (err && err.message ? err.message : err));
    return;
  }
  if (rc !== 0) {
    fail("web_frame failed (code " + rc + ")");
    return;
  }

  frameCounter += 1;
  if (frameCounter % 10 === 0 || frameCounter === 2) {
    lastInfo = readInfo();
    if (lastInfo && lastInfo.flash !== lastFlash) {
      lastFlash = lastInfo.flash;
      flashLabelEl.textContent = FLASH_NAMES[lastFlash] || "Full";
    }
    updateStatus();
    if (!panelEl.classList.contains("hidden")) updatePanel();
  }
}

async function boot() {
  attachInput();
  updatePanel();
  showBootMessage("Requesting WebGPU device…");

  if (!navigator.gpu) {
    throw new Error(
      "WebGPU is not available in this browser.\n\n" +
      "Use a WebGPU-capable browser (Chrome/Edge 113+, Chrome on Android with WebGPU enabled) and open this page via http://localhost:8080 (SSH-forwarded localhost counts as a secure context) or https."
    );
  }
  const adapter = await navigator.gpu.requestAdapter({ powerPreference: "high-performance" });
  if (!adapter) throw new Error("No WebGPU adapter found on this device/browser.");
  device = await adapter.requestDevice();
  device.lost.then((info) => {
    if (running) fail("WebGPU device lost: " + (info.message || info.reason || "unknown"));
  });
  device.addEventListener("uncapturederror", (ev) => {
    console.error("WebGPU uncaptured error:", ev.error && ev.error.message ? ev.error.message : ev.error);
  });
  const info = adapter.info || {};
  const adapterDesc = [info.vendor, info.architecture, info.device, info.description].filter(Boolean).join(" ");
  showBootMessage("Loading shaders + game.wasm…" + (adapterDesc ? `\n(${adapterDesc})` : ""));

  const [shaderEntries, wasmBytes] = await Promise.all([
    Promise.all(
      SHADER_PATHS.map(async (p) => {
        const res = await fetch(p, { cache: "no-store" });
        if (!res.ok) throw new Error(`fetch ${p} failed: HTTP ${res.status}`);
        return [p, await res.text()];
      }),
    ),
    fetch("game.wasm", { cache: "no-store" }).then(async (res) => {
      if (!res.ok) throw new Error(`fetch game.wasm failed: HTTP ${res.status}`);
      return res.arrayBuffer();
    }),
  ]);
  const shaderTexts = Object.fromEntries(shaderEntries);

  const preferred = navigator.gpu.getPreferredCanvasFormat();
  const canvasFormat = preferred === "rgba8unorm" || preferred === "bgra8unorm" ? preferred : "bgra8unorm";
  context = canvas.getContext("webgpu");
  if (!context) throw new Error("canvas.getContext('webgpu') returned null.");
  context.configure({
    device,
    format: canvasFormat,
    alphaMode: "opaque",
    usage: GPUTextureUsage.RENDER_ATTACHMENT,
  });

  showBootMessage("Compiling + validating WGSL pipelines…");
  host = new GpuExecHost({ device, context, canvasFormat });
  await host.preload(shaderTexts);
  let instance = null;
  try {
    const result = await WebAssembly.instantiate(wasmBytes, { env: host.imports });
    instance = result.instance;
  } catch (err) {
    throw new Error("WASM instantiate failed: " + (err && err.message ? err.message : err));
  }
  wasm = instance.exports;
  host.attachMemory(wasm.memory);
  if (typeof wasm.web_init !== "function") throw new Error("game.wasm is missing web_init");
  if (typeof wasm.__wasm_call_ctors === "function") wasm.__wasm_call_ctors();
  infoPtr = wasm.blood_alloc(32, 4) >>> 0;
  if (!infoPtr) throw new Error("blood_alloc failed");

  const preset = effectivePreset();
  syncCanvasSize(preset);
  syncLightDims(preset, false);
  handle = wasm.web_init(getSeed(), lightW, lightH, preset.dirs, 0);
  if (!handle) throw new Error("web_init failed (handle 0)");
  resetTimingWindow(WARMUP_FRAMES);

  lastInfo = readInfo();
  if (lastInfo) lastFlash = lastInfo.flash;
  hideBoot();
  updatePanel();
  updateStatus();
  running = true;
  lastRaf = performance.now();
  lastRender = 0;
  if (!rafStarted) {
    rafStarted = true;
    requestAnimationFrame(frame);
  }
  window.__bloodWeb = {
    get host() { return host; },
    get wasm() { return wasm; },
    get raw() { return wasm; },
    get handle() { return handle; },
    get debugExports() {
      return {
        moveEmissive: !!(wasm && typeof wasm.web_move_emissive === "function"),
        breakTile: !!(wasm && typeof wasm.web_break_tile === "function"),
      };
    },
    moveEmissive(idx, x, y, cr, cg, cb) {
      if (!wasm || typeof wasm.web_move_emissive !== "function") return null;
      return wasm.web_move_emissive(handle, idx, x, y, cr, cg, cb);
    },
    breakTile(tx, ty) {
      if (!wasm || typeof wasm.web_break_tile !== "function") return null;
      return wasm.web_break_tile(handle, tx, ty);
    },
    setProfile(name) { profileOverride = name && PRESETS[name] ? name : null; applyEffectivePreset(); },
    setQuality,
    setFpsCap,
    getState() { return { quality: settings.quality, fpsCap: settings.fpsCap, outW, outH, preset: effectivePreset().key, autoLevel, autoCeiling, fps: currentFps(), info: readInfo(), stats: host.stats }; },
  };
}

boot().catch((err) => {
  console.error(err);
  bootError("Failed to start:\n\n" + (err && err.stack ? err.stack : String(err)));
});
