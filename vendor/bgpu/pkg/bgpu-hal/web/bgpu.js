// The other half of `bgpu_hal.web`: WebGPU for programs in Blood.
//
//     import { run } from './bgpu.js'
//     await run('game.wasm', 'game_main')
//
// A program calls what is in `imports` below. What has to wait for a promise is wrapped in `WebAssembly.Suspending`, which stops the
// program until it is there, so the export that starts it has to be called through `WebAssembly.promising`. `run` does both.

const NONE = 0xffffffff

/** Starts a program. `more` are functions of your own for it to call. Gives what the export gives, when it ends. */
export async function run(url, start, more = {}) {
  if (!('Suspending' in WebAssembly)) throw Error('This browser cannot stop WebAssembly to wait for WebGPU (JSPI). Chrome and Edge can from 137 on.')
  const host = new Host()
  const { instance } = await WebAssembly.instantiateStreaming(fetch(url), { env: { ...host.imports(), ...more } })
  host.program = instance.exports
  instance.exports.__wasm_call_ctors?.()
  return WebAssembly.promising(instance.exports[start])()
}

export class Host {
  program
  /** What the program knows by a number. 0 is nothing. */
  things = [null]
  free = []

  keep(x) {
    const id = this.free.pop() ?? this.things.length
    this.things[id] = x
    return id
  }
  // Views of the memory are made each time, because growing it makes the old ones useless.
  bytes(at, n) { return new Uint8Array(this.program.memory.buffer, at >>> 0, n >>> 0) }
  text(at, n) { return new TextDecoder().decode(this.bytes(at, n)) }
  json(at, n) { return JSON.parse(this.text(at, n), (_, v) => (v !== null && typeof v === 'object' && '$' in v ? this.things[v.$] : v)) }

  imports(waits = f => new WebAssembly.Suspending(f)) {
    const t = this.things
    return {
      bgpu_web_alloc: n => {
        const at = this.program.blood_alloc(n, 16) >>> 0
        if (at) this.bytes(at, n).fill(0)
        return at
      },
      bgpu_web_free: at => { this.program.blood_free(at) },
      bgpu_web_copy: (to, from, n) => { new Uint8Array(this.program.memory.buffer).copyWithin(to >>> 0, from >>> 0, (from >>> 0) + (n >>> 0)) },
      bgpu_web_fill: (at, value, n) => { this.bytes(at, n).fill(value) },

      bgpu_web_adapter: waits(async (fast, limitNames, limitLength, limits, _limitCount, featureNames, featureLength, has, _hasCount, about, room) => {
        const options = { powerPreference: fast ? 'high-performance' : undefined }
        const adapter = await navigator.gpu?.requestAdapter(options)
        if (!adapter) return 0
        const numbers = new Float64Array(this.program.memory.buffer, limits >>> 0)
        this.text(limitNames, limitLength).split(',').forEach((name, i) => {
          const missing = name === 'maxImmediateSize' && (!GPUComputePassEncoder.prototype.setImmediates || !GPURenderPassEncoder.prototype.setImmediates)
          numbers[i] = missing ? 0 : adapter.limits[name] ?? 0
        })
        this.text(featureNames, featureLength).split(',').forEach((name, i) => { this.bytes(has, i + 1)[i] = adapter.features.has(name) ? 1 : 0 })
        const i = adapter.info
        const says = new TextEncoder().encode(i.description || [i.vendor, i.architecture, i.device].filter(Boolean).join(' ') || 'WebGPU').slice(0, room - 1)
        this.bytes(about, says.length).set(says)
        return this.keep({ adapter, options })
      }),
      bgpu_web_device: waits(async (adapter, at, n) => {
        // A GPUAdapter can only create one device. Get another with the same preference for subsequent requests.
        const entry = t[adapter], limits = {}
        const a = entry.adapter ?? await navigator.gpu.requestAdapter(entry.options)
        entry.adapter = null
        if (!a) return 0
        for (const name in a.limits) if (typeof a.limits[name] === 'number') limits[name] = a.limits[name]
        const device = await a.requestDevice({ ...this.json(at, n), requiredLimits: limits }).catch(e => { console.error('bgpu:', e.message) })
        if (!device) return 0
        device.addEventListener('uncapturederror', e => console.error('bgpu:', e.error.message))
        return this.keep(device)
      }),

      bgpu_web_make: (device, kind, at, n) => this.keep(MAKE[kind](t[device], this.json(at, n))),
      bgpu_web_shader: (device, label, labelLength, code, codeLength) =>
        this.keep(t[device].createShaderModule({ label: this.text(label, labelLength), code: this.text(code, codeLength) })),
      bgpu_web_drop: id => {
        const x = t[id]
        // Views and the like have nothing to destroy, and a texture of a canvas is the browser's.
        if ((x instanceof GPUBuffer || x instanceof GPUTexture || x instanceof GPUQuerySet) && !x.isFrame) x.destroy()
        t[id] = null
        this.free.push(id)
      },

      bgpu_web_write_buffer: (device, buffer, offset, from, size) => { t[device].queue.writeBuffer(t[buffer], offset, this.program.memory.buffer, from >>> 0, size) },
      bgpu_web_prepare_read: (buffer, offset, size) => {
        const b = t[buffer]
        if (!size) {
          if (b.pendingRead) b.unmap()
          b.pendingRead = undefined
          return
        }
        // Handle rejection now, even when a pending read is cancelled before the next poll.
        b.pendingRead = b.mapAsync(GPUMapMode.READ, offset, size >>> 0).then(() => null, e => e)
      },
      bgpu_web_read_buffer: waits(async (buffer, offset, to, size) => {
        const b = t[buffer]
        // A mapping starts at a multiple of 8.
        const start = offset - (offset % 8)
        const pending = b.pendingRead
        b.pendingRead = undefined
        try {
          if (pending) {
            const error = await pending
            if (error) throw error
          } else await b.mapAsync(GPUMapMode.READ, start, offset - start + size)
          this.bytes(to, size).set(new Uint8Array(b.getMappedRange(start, offset - start + size), offset - start))
          return 1
        } catch (e) { console.error('bgpu:', e.message); return 0 }
        finally { if (b.mapState === 'mapped') b.unmap() }
      }),
      bgpu_web_record: (device, at, n) => this.keep(record(t[device], t, new Uint32Array(this.program.memory.buffer, at >>> 0, n >>> 0))),
      bgpu_web_submit: (device, at, n, fence, value) => {
        const ids = new Uint32Array(this.program.memory.buffer, at >>> 0, n >>> 0), queue = t[device].queue
        queue.submit(Array.from(ids, id => t[id]))
        for (const id of ids) { t[id] = null; this.free.push(id) }
        const f = t[fence]
        const done = queue.onSubmittedWorkDone().then(() => {
          f.value = Math.max(f.value, value)
          f.pending.delete(value)
        })
        f.pending.set(value, done)
      },
      bgpu_web_fence: () => this.keep({ value: 0, pending: new Map() }),
      bgpu_web_fence_value: fence => t[fence].value,
      bgpu_web_wait: waits(async (fence, value, limit) => {
        const f = t[fence]
        if (f.value >= value) return 1
        // A failed submission can leave a gap. Wait for the first successful one covering it,
        // even if more work has been submitted in the meantime.
        let done
        for (const [index, promise] of f.pending) if (index >= value) { done = promise; break }
        if (!done || limit === 0) return 0
        // The largest Blood duration exceeds the signed 32-bit delay of setTimeout.
        if (limit < 0 || limit > 0x7fffffff) await done
        else {
          let timer
          try { await Promise.race([done, new Promise(r => { timer = setTimeout(r, limit) })]) }
          finally { clearTimeout(timer) }
        }
        return f.value >= value ? 1 : 0
      }),
      bgpu_web_wait_for_idle: waits(device => t[device].queue.onSubmittedWorkDone()),

      bgpu_web_canvas: id => {
        const canvas = document.querySelector(`canvas[data-raw-handle="${id}"]`), context = canvas?.getContext('webgpu')
        return context ? this.keep({ canvas, context }) : 0
      },
      bgpu_web_likes_bgra: () => (navigator.gpu.getPreferredCanvasFormat() === 'bgra8unorm' ? 1 : 0),
      bgpu_web_configure: (surface, at, n) => {
        const { width, height, ...how } = this.json(at, n), { canvas, context } = t[surface]
        canvas.width = width
        canvas.height = height
        context.configure(how)
      },
      bgpu_web_unconfigure: surface => { t[surface].context.unconfigure() },
      bgpu_web_frame: surface => {
        try {
          const texture = t[surface].context.getCurrentTexture()
          texture.isFrame = true
          return this.keep(texture)
        } catch (e) { console.error('bgpu:', e.message); return 0 }
      },
      bgpu_web_next_frame: waits(() => new Promise(r => requestAnimationFrame(() => r()))),
    }
  }
}

/** By the numbers of `Kind` in `js.blood`. */
const MAKE = [
  (d, x) => d.createBuffer(x),
  (d, x) => d.createTexture(x),
  (_, { texture, ...x }) => texture.createView(x),
  (d, x) => d.createSampler(x),
  (d, x) => {
    const layout = d.createBindGroupLayout(x)
    // For bind groups: which of their lists each binding is in.
    layout.lists = new Map(x.entries.map(e => [e.binding, e.buffer ? 'buffers' : e.sampler ? 'samplers' : 'textures']))
    return layout
  },
  (d, x) => d.createPipelineLayout(x),
  (d, x) => d.createBindGroup({ label: x.label, layout: x.layout, entries: x.entries.map(([binding, i]) => ({ binding, resource: x[x.layout.lists.get(binding)][i] })) }),
  (d, x) => d.createRenderPipeline(x),
  (d, x) => d.createComputePipeline(x),
  (d, x) => d.createQuerySet(x),
]

// The bits of `AttachmentOps`.
const LOAD = 1, STORE = 8
const loads = ops => (ops & LOAD ? 'load' : 'clear')
const stores = ops => (ops & STORE ? 'store' : 'discard')

/** Reads the words of a `CommandEncoder`, whose numbers are in `command.blood`. */
function record(device, t, words) {
  const encoder = device.createCommandEncoder(), floats = new Float32Array(words.buffer, words.byteOffset, words.length), end = words.length
  const double = new DataView(new ArrayBuffer(8))
  let i = 0, pass
  // Groups can go from one command buffer to the next in bgpu, and not in WebGPU, so each has its own ends here.
  const groups = [0, 0], open = () => (pass ? 1 : 0)
  const long = () => words[i++] + words[i++] * 4294967296
  const number = () => { double.setUint32(0, words[i++], true); double.setUint32(4, words[i++], true); return double.getFloat64(0, true) }
  const place = () => ({ texture: t[words[i++]], mipLevel: words[i++], origin: [words[i++], words[i++], words[i++]], aspect: ['all', 'depth-only', 'stencil-only'][words[i++]] })
  const rows = () => ({ buffer: t[words[i++]], offset: long(), bytesPerRow: words[i++] || undefined, rowsPerImage: words[i++] || undefined })
  const extent = () => [words[i++], words[i++], words[i++]]
  const text = () => {
    const n = words[i++], at = words.byteOffset + i * 4
    i += (n + 3) >> 2
    return new TextDecoder().decode(new Uint8Array(words.buffer, at, n))
  }
  const timestamps = () => {
    const querySet = t[words[i++]], first = words[i++], last = words[i++]
    return querySet ? { querySet, beginningOfPassWriteIndex: first === NONE ? undefined : first, endOfPassWriteIndex: last === NONE ? undefined : last } : undefined
  }

  while (i < end) {
    switch (words[i++]) {
      case 1: encoder.clearBuffer(t[words[i++]], long(), long()); break
      case 2: encoder.copyBufferToBuffer(t[words[i++]], long(), t[words[i++]], long(), long()); break
      case 3: encoder.copyTextureToTexture(place(), place(), extent()); break
      case 4: encoder.copyBufferToTexture(rows(), place(), extent()); break
      case 5: encoder.copyTextureToBuffer(place(), rows(), extent()); break
      case 6: encoder.resolveQuerySet(t[words[i++]], words[i++], words[i++], t[words[i++]], long()); break
      case 7: (pass ?? encoder).insertDebugMarker(text()); break
      case 8: (pass ?? encoder).pushDebugGroup(text()); groups[open()]++; break
      case 9: if (groups[open()]) { (pass ?? encoder).popDebugGroup(); groups[open()]-- } break
      case 10: {
        const how = { timestampWrites: timestamps(), occlusionQuerySet: t[words[i++]] ?? undefined, colorAttachments: [] }
        for (let n = words[i++]; n > 0; n--) {
          const view = t[words[i++]]
          if (!view) { how.colorAttachments.push(null); continue }
          const resolveTarget = t[words[i++]] ?? undefined, slice = words[i++], ops = words[i++]
          // In Chrome, discarding one depth slice can discard the whole mip. Preserve its other slices.
          // bgpu-core clears the discarded slice before its next use or at the end of the submission.
          const storeOp = slice === NONE ? stores(ops) : 'store'
          how.colorAttachments.push({ view, resolveTarget, depthSlice: slice === NONE ? undefined : slice, loadOp: loads(ops), storeOp, clearValue: [number(), number(), number(), number()] })
        }
        const view = t[words[i++]]
        if (view) {
          const has = words[i++], depth = words[i++], stencil = words[i++], a = { view, depthReadOnly: (has & 4) !== 0, stencilReadOnly: (has & 8) !== 0, depthClearValue: floats[i++], stencilClearValue: words[i++] }
          if (has & 1 && !(has & 4)) { a.depthLoadOp = loads(depth); a.depthStoreOp = stores(depth) }
          if (has & 2 && !(has & 8)) { a.stencilLoadOp = loads(stencil); a.stencilStoreOp = stores(stencil) }
          how.depthStencilAttachment = a
        }
        pass = encoder.beginRenderPass(how)
        break
      }
      case 11:
        for (; groups[1]; groups[1]--) pass.popDebugGroup()
        pass.end()
        pass = undefined
        break
      case 12: pass = encoder.beginComputePass({ timestampWrites: timestamps() }); break
      case 13: {
        const index = words[i++], group = t[words[i++]], n = words[i++]
        if (n) pass.setBindGroup(index, group, words, i, n)
        else pass.setBindGroup(index, group)
        i += n
        break
      }
      case 14: pass.setPipeline(t[words[i++]]); break
      case 15: pass.setIndexBuffer(t[words[i++]], words[i++] ? 'uint32' : 'uint16', long(), long()); break
      case 16: pass.setVertexBuffer(words[i++], t[words[i++]], long(), long()); break
      case 17: pass.setViewport(floats[i], floats[i + 1], floats[i + 2], floats[i + 3], floats[i + 4], floats[i + 5]); i += 6; break
      case 18: pass.setScissorRect(words[i++], words[i++], words[i++], words[i++]); break
      case 19: pass.setStencilReference(words[i++]); break
      case 20: pass.setBlendConstant([floats[i], floats[i + 1], floats[i + 2], floats[i + 3]]); i += 4; break
      case 21: pass.draw(words[i++], words[i++], words[i++], words[i++]); break
      case 22: pass.drawIndexed(words[i++], words[i++], words[i++], words[i++] | 0, words[i++]); break
      case 23: pass.drawIndirect(t[words[i++]], long()); break
      case 24: pass.drawIndexedIndirect(t[words[i++]], long()); break
      case 25: pass.dispatchWorkgroups(words[i++], words[i++], words[i++]); break
      case 26: pass.dispatchWorkgroupsIndirect(t[words[i++]], long()); break
      case 27: pass.beginOcclusionQuery(words[i++]); break
      case 28: pass.endOcclusionQuery(); break
      case 29: {
        const offset = words[i++], n = words[i++]
        pass.setImmediates(offset, words.subarray(i, i + n))
        i += n
        break
      }
      default: throw Error(`bgpu: no command ${words[i - 1]}`)
    }
  }
  for (; groups[0]; groups[0]--) encoder.popDebugGroup()
  return encoder.finish()
}
