import { GpuExecHost, SHADER_PATHS } from "./host.js?v=10";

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
  high: { key: "high", label: "High", renderWidth: 960, lightW: 512, lightH: 224, dirs: 8, maxPixels: 960 * 540 },
  ultra: { key: "ultra", label: "Ultra", renderWidth: 1280, lightW: 512, lightH: 224, dirs: 16, maxPixels: 1280 * 720 },
};
const AUTO_LADDER = ["minimal", "low", "medium", "high", "ultra"];
const QUALITY_KEYS = ["auto", "low", "medium", "high", "ultra"];
const STORAGE_KEY = "bloodrc2.web.settings";
const FLASH_NAMES = ["Off", "Full", "Half", "Strobe"];

const PROF_RING = 120;
const PROF_SPIKE_RING = 64;
const PROF_UI_MS = 250;
const PROF_SPIKE_MS = 25;
const PROF_BIG_SPIKE_MS = 33;
const PROF_WARN_MS = 2000;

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
const profilerEl = $("profiler");
const profGraphEl = $("prof-graph");
const profSummaryEl = $("prof-summary");
const profDetailEl = $("prof-detail");
const profBtnEl = $("btn-prof-toggle");
let profGraphCtx = null;
if (profGraphEl && typeof profGraphEl.getContext === "function") {
  try { profGraphCtx = profGraphEl.getContext("2d"); } catch { profGraphCtx = null; }
}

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
let rendererInfo = "WebGPU";

const profiler = {
  enabled: false,
  head: 0,
  count: 0,
  frameSeq: 0,
  dt: new Float64Array(PROF_RING),
  stepMs: new Float64Array(PROF_RING),
  frameMs: new Float64Array(PROF_RING),
  steps: new Uint32Array(PROF_RING),
  rendered: new Uint8Array(PROF_RING),
  sorted: new Float64Array(PROF_RING),
  spikeHead: 0,
  spikeCount: 0,
  spikes: Array.from({ length: PROF_SPIKE_RING }, () => ({
    frame: 0, dt: 0, steps: 0, stepMs: 0, frameMs: 0, preset: "", tick: 0,
  })),
  totalSpikes25: 0,
  totalSpikes33: 0,
  lastWarn: 0,
  lastUi: 0,
};
profiler.enabled = settings.profiler;

const timing = { sum: 0, n: 0, fastStreak: 0 };

const input = { left: false, right: false, jump: false };
let pendingPulse = 0;
const aim = { active: false, x: 0, y: 0, pointerId: null };

let acc = 0;
let lastRaf = 0;
let lastRender = 0;

function loadSettings() {
  const fallback = { quality: "auto", fpsCap: 60, profiler: false };
  try {
    const raw = JSON.parse(localStorage.getItem(STORAGE_KEY) || "{}");
    const quality = QUALITY_KEYS.includes(raw.quality) ? raw.quality : "auto";
    const fpsCap = raw.fpsCap === 30 ? 30 : 60;
    return { quality, fpsCap, profiler: raw.profiler === true };
  } catch {
    return fallback;
  }
}

function saveSettings() {
  try {
    localStorage.setItem(STORAGE_KEY, JSON.stringify({ quality: settings.quality, fpsCap: settings.fpsCap, profiler: settings.profiler }));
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

function fmtMs(ms) {
  return ms >= 100 || ms === 0 ? ms.toFixed(0) : ms < 10 ? ms.toFixed(2) : ms.toFixed(1);
}

function computeProfileStats() {
  const n = profiler.count;
  const stats = {
    samples: n,
    renderedSamples: 0,
    avgMs: 0,
    medianMs: 0,
    p95Ms: 0,
    maxMs: 0,
    stepAvgMs: 0,
    stepMaxMs: 0,
    frameAvgMs: 0,
    frameMaxMs: 0,
    stepsAvg: 0,
    avgFps: 0,
    fps: currentFps(),
    spikes25: 0,
    spikes33: 0,
    totalSpikes25: profiler.totalSpikes25,
    totalSpikes33: profiler.totalSpikes33,
  };
  if (n === 0) return stats;
  let sumDt = 0;
  let sumStep = 0;
  let sumFrame = 0;
  let sumSteps = 0;
  let stepMax = 0;
  let frameMax = 0;
  let rendered = 0;
  for (let i = 0; i < n; i++) {
    const dt = profiler.dt[i];
    const sm = profiler.stepMs[i];
    const fm = profiler.frameMs[i];
    sumDt += dt;
    sumStep += sm;
    sumSteps += profiler.steps[i];
    if (sm > stepMax) stepMax = sm;
    if (profiler.rendered[i]) {
      rendered += 1;
      sumFrame += fm;
      if (fm > frameMax) frameMax = fm;
    }
    const peak = Math.max(dt, sm, fm);
    if (peak > PROF_SPIKE_MS) stats.spikes25 += 1;
    if (peak > PROF_BIG_SPIKE_MS) stats.spikes33 += 1;
    profiler.sorted[i] = dt;
  }
  const view = profiler.sorted.subarray(0, n);
  view.sort();
  stats.renderedSamples = rendered;
  stats.avgMs = sumDt / n;
  stats.medianMs = n % 2 === 0 ? (view[n / 2 - 1] + view[n / 2]) / 2 : view[(n - 1) / 2];
  stats.p95Ms = view[Math.min(n - 1, Math.ceil(n * 0.95) - 1)];
  stats.maxMs = view[n - 1];
  stats.stepAvgMs = sumStep / n;
  stats.stepMaxMs = stepMax;
  stats.frameAvgMs = rendered > 0 ? sumFrame / rendered : 0;
  stats.frameMaxMs = frameMax;
  stats.stepsAvg = sumSteps / n;
  stats.avgFps = stats.avgMs > 0 ? 1000 / stats.avgMs : 0;
  return stats;
}

function drawProfilerGraph() {
  if (!profGraphEl || !profGraphCtx) return;
  const ctx = profGraphCtx;
  const w = profGraphEl.width || 240;
  const h = profGraphEl.height || 56;
  ctx.clearRect(0, 0, w, h);
  const n = profiler.count;
  let maxDt = 0;
  for (let i = 0; i < n; i++) {
    if (profiler.dt[i] > maxDt) maxDt = profiler.dt[i];
  }
  const scaleMax = Math.max(34, Math.ceil(maxDt / 10) * 10);
  ctx.lineWidth = 1;
  ctx.strokeStyle = "rgba(147, 161, 189, 0.28)";
  ctx.beginPath();
  for (const guide of [16.6667, 33.3333]) {
    if (guide >= scaleMax) continue;
    const y = Math.round(h - (guide / scaleMax) * h) + 0.5;
    ctx.moveTo(0, y);
    ctx.lineTo(w, y);
  }
  ctx.stroke();
  if (n === 0) return;
  const bw = w / PROF_RING;
  const start = n < PROF_RING ? 0 : profiler.head;
  for (let i = 0; i < n; i++) {
    const idx = (start + i) % PROF_RING;
    const dt = profiler.dt[idx];
    const bh = Math.max(1, Math.min(h, (dt / scaleMax) * h));
    const x = Math.floor((PROF_RING - n + i) * bw);
    ctx.fillStyle = dt > PROF_BIG_SPIKE_MS ? "#ff6b5e" : dt > PROF_SPIKE_MS ? "#ffb347" : "#67d3ff";
    ctx.fillRect(x, Math.floor(h - bh), Math.max(1, Math.ceil(bw - 0.5)), Math.ceil(bh));
  }
}

function syncProfilerButton() {
  if (!profBtnEl) return;
  profBtnEl.textContent = profiler.enabled ? "On" : "Off";
  profBtnEl.classList.toggle("on", profiler.enabled);
  if (typeof profBtnEl.setAttribute === "function") {
    profBtnEl.setAttribute("aria-pressed", profiler.enabled ? "true" : "false");
  }
  if (profilerEl && typeof profilerEl.setAttribute === "function") {
    profilerEl.setAttribute("aria-hidden", profiler.enabled ? "false" : "true");
  }
}

function syncProfilerUI() {
  if (profilerEl) profilerEl.classList.toggle("hidden", !profiler.enabled);
  syncProfilerButton();
}

function resetProfiler() {
  profiler.head = 0;
  profiler.count = 0;
  profiler.frameSeq = 0;
  profiler.spikeHead = 0;
  profiler.spikeCount = 0;
  profiler.totalSpikes25 = 0;
  profiler.totalSpikes33 = 0;
  profiler.lastWarn = 0;
  profiler.lastUi = 0;
}

function setProfiler(enabled) {
  const on = !!enabled;
  if (settings.profiler !== on) {
    settings.profiler = on;
    saveSettings();
  }
  profiler.enabled = on;
  if (on) resetProfiler();
  syncProfilerUI();
  if (on) updateProfilerUI();
  updatePanel();
}

function recordProfile(dt, steps, stepMs, frameMs, rendered, now) {
  if (!profiler.enabled) return;
  const idx = profiler.head;
  profiler.dt[idx] = dt;
  profiler.stepMs[idx] = stepMs;
  profiler.frameMs[idx] = frameMs;
  profiler.steps[idx] = steps;
  profiler.rendered[idx] = rendered ? 1 : 0;
  profiler.head = (idx + 1) % PROF_RING;
  if (profiler.count < PROF_RING) profiler.count += 1;
  profiler.frameSeq += 1;
  const peak = Math.max(dt, stepMs, frameMs);
  if (peak > PROF_SPIKE_MS) {
    if (peak > PROF_BIG_SPIKE_MS) profiler.totalSpikes33 += 1;
    profiler.totalSpikes25 += 1;
    const sp = profiler.spikes[profiler.spikeHead];
    sp.frame = profiler.frameSeq;
    sp.dt = dt;
    sp.steps = steps;
    sp.stepMs = stepMs;
    sp.frameMs = frameMs;
    sp.preset = effectiveKey();
    const info = readInfo();
    sp.tick = info ? info.tick : 0;
    profiler.spikeHead = (profiler.spikeHead + 1) % PROF_SPIKE_RING;
    if (profiler.spikeCount < PROF_SPIKE_RING) profiler.spikeCount += 1;
    if (peak > PROF_BIG_SPIKE_MS) {
      const t = performance.now();
      if (t - profiler.lastWarn >= PROF_WARN_MS) {
        profiler.lastWarn = t;
        const p = effectivePreset();
        console.warn(
          `[blood web] frame spike ${dt.toFixed(1)}ms (step ${stepMs.toFixed(1)}ms, frame ${frameMs.toFixed(1)}ms) ` +
          `preset=${effectiveKey()} ${outW}x${outH} light=${lightW || p.lightW}x${lightH || p.lightH} d${p.dirs}`
        );
      }
    }
  }
  if (profiler.lastUi === 0 || now - profiler.lastUi >= PROF_UI_MS || now < profiler.lastUi) {
    profiler.lastUi = now;
    updateProfilerUI();
  }
}

function spikeList() {
  const out = [];
  const start = profiler.spikeCount < PROF_SPIKE_RING ? 0 : profiler.spikeHead;
  for (let i = 0; i < profiler.spikeCount; i++) {
    const s = profiler.spikes[(start + i) % PROF_SPIKE_RING];
    out.push({
      frame: s.frame,
      dt: s.dt,
      steps: s.steps,
      stepMs: s.stepMs,
      frameMs: s.frameMs,
      preset: s.preset,
      tick: s.tick,
    });
  }
  return out;
}

function profileSamples() {
  const n = profiler.count;
  const dt = new Array(n);
  const stepMs = new Array(n);
  const frameMs = new Array(n);
  const steps = new Array(n);
  const rendered = new Array(n);
  const start = n < PROF_RING ? 0 : profiler.head;
  for (let i = 0; i < n; i++) {
    const idx = (start + i) % PROF_RING;
    dt[i] = profiler.dt[idx];
    stepMs[i] = profiler.stepMs[idx];
    frameMs[i] = profiler.frameMs[idx];
    steps[i] = profiler.steps[idx];
    rendered[i] = profiler.rendered[idx] !== 0;
  }
  return { dt, stepMs, frameMs, steps, rendered };
}

function updateProfilerUI() {
  const stats = computeProfileStats();
  const p = effectivePreset();
  if (profSummaryEl) {
    profSummaryEl.textContent = stats.samples === 0
      ? `${currentFps()} fps · waiting for frames…`
      : `${stats.avgFps.toFixed(0)} fps · avg ${fmtMs(stats.avgMs)} · p95 ${fmtMs(stats.p95Ms)} · max ${fmtMs(stats.maxMs)} ms`;
  }
  if (profDetailEl) {
    const hostStats = host && host.stats ? host.stats : null;
    const lines = [];
    const mode = settings.quality === "auto" ? `auto→${p.label}` : p.label;
    lines.push(
      `render ${outW}×${outH} · ${mode} (${effectiveKey()}) · light ${lightW || p.lightW}×${lightH || p.lightH} d${p.dirs}` +
      (settings.fpsCap === 30 ? " · cap 30" : "")
    );
    lines.push(
      `frame avg ${fmtMs(stats.avgMs)} · med ${fmtMs(stats.medianMs)} · p95 ${fmtMs(stats.p95Ms)} · max ${fmtMs(stats.maxMs)} ms`
    );
    lines.push(
      `js step ${fmtMs(stats.stepAvgMs)} ms (max ${fmtMs(stats.stepMaxMs)}) · web_frame ${fmtMs(stats.frameAvgMs)} ms (max ${fmtMs(stats.frameMaxMs)}) · steps ${stats.stepsAvg.toFixed(1)}`
    );
    lines.push(
      `spikes >25ms ${stats.spikes25} (${stats.totalSpikes25}) · >33ms ${stats.spikes33} (${stats.totalSpikes33}) · window ${stats.samples}/${PROF_RING}`
    );
    if (hostStats) {
      lines.push(`host frames ${hostStats.frames} · dispatches ${hostStats.dispatches} · draws ${hostStats.draws}`);
    }
    if (rendererInfo) lines.push(`gpu ${rendererInfo}`);
    profDetailEl.textContent = lines.join("\n");
  }
  drawProfilerGraph();
  syncProfilerButton();
}

function getProfile() {
  const p = effectivePreset();
  const hostStats = host && host.stats
    ? {
        frames: host.stats.frames,
        dispatches: host.stats.dispatches,
        draws: host.stats.draws,
        drawsThisFrame: host.stats.drawsThisFrame,
      }
    : null;
  return {
    enabled: profiler.enabled,
    windowSize: PROF_RING,
    samples: profiler.count,
    totalFrames: profiler.frameSeq,
    stats: computeProfileStats(),
    context: {
      quality: settings.quality,
      preset: effectiveKey(),
      presetLabel: p.label,
      outW,
      outH,
      lightW: lightW || p.lightW,
      lightH: lightH || p.lightH,
      dirs: p.dirs,
      fpsCap: settings.fpsCap,
      fps: currentFps(),
    },
    host: hostStats,
    renderer: rendererInfo,
    spikes: spikeList(),
    recent: profileSamples(),
  };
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
  if (profiler.enabled) lines.push(`Profiler: <b>On</b> · frametime overlay top-left (P)`);
  panelInfoEl.innerHTML = lines.join("\n");
  syncProfilerButton();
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
  if (profBtnEl) {
    profBtnEl.addEventListener("click", () => setProfiler(!profiler.enabled));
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
      case "KeyP":
        if (!e.repeat) setProfiler(!profiler.enabled);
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
  const profileOn = profiler.enabled;
  const observedDt = profileOn ? (rawDt >= 0 && rawDt < 10000 ? rawDt : 0) : 0;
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
  let stepMs = 0;
  while (acc >= FIXED_MS && steps < 5) {
    const bits =
      (input.left ? IN_LEFT : 0) |
      (input.right ? IN_RIGHT : 0) |
      (input.jump ? IN_JUMP : 0) |
      pendingPulse;
    pendingPulse = 0;
    let rc = 1;
    try {
      const t0 = profileOn ? performance.now() : 0;
      rc = wasm.web_step(handle, bits, FIXED_MS / 1000);
      if (profileOn) stepMs += performance.now() - t0;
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
  if (renderInterval > 0 && now - lastRender < renderInterval - 2.0) {
    if (profileOn) recordProfile(observedDt, steps, stepMs, 0, false, now);
    return;
  }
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
  let frameMs = 0;
  try {
    const t0 = profileOn ? performance.now() : 0;
    rc = wasm.web_frame(handle, ax, ay, hasAim, alpha, outW, outH);
    if (profileOn) frameMs = performance.now() - t0;
  } catch (err) {
    fail("wasm trap in web_frame: " + (err && err.message ? err.message : err));
    return;
  }
  if (rc !== 0) {
    fail("web_frame failed (code " + rc + ")");
    return;
  }

  if (profileOn) recordProfile(observedDt, steps, stepMs, frameMs, true, now);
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
  rendererInfo = adapterDesc || "WebGPU";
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
  syncProfilerUI();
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
    setProfiler,
    getProfile,
    getState() { return { quality: settings.quality, fpsCap: settings.fpsCap, profiler: settings.profiler, outW, outH, preset: effectivePreset().key, autoLevel, autoCeiling, fps: currentFps(), info: readInfo(), stats: host.stats }; },
  };
}

boot().catch((err) => {
  console.error(err);
  bootError("Failed to start:\n\n" + (err && err.stack ? err.stack : String(err)));
});
