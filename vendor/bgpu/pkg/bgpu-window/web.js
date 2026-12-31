// The other half of `web.blood`: canvases for `bgpu_window`. Give `windows(host)` to `run` of `bgpu.js`, with the functions of your own.

const KEYS = ['Escape', 'Enter', ' ', 'Tab', 'Backspace', 'ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown', 'Shift', 'Control', 'Alt']

/** `parent` is where the canvases go. The number of a canvas is what `bgpu.js` finds it by. */
export function windows(host, parent = document.body) {
  const open = new Map()
  let last = 0
  const key = e => {
    const i = KEYS.indexOf(e.key)
    if (i >= 0) return i
    return /^[a-z0-9]$/i.test(e.key) ? 256 + e.key.toUpperCase().charCodeAt(0) : 1024 + e.keyCode
  }
  return {
    bgpu_window_open: (title, length, width, height) => {
      const id = ++last, canvas = document.createElement('canvas'), events = [], stop = new AbortController()
      canvas.dataset.rawHandle = id
      canvas.width = width
      canvas.height = height
      canvas.tabIndex = 0
      canvas.setAttribute('aria-label', host.text(title, length))
      const on = (name, f) => canvas.addEventListener(name, f, { signal: stop.signal, passive: false })
      // Where in the picture it is, whatever size the page shows it at.
      const at = e => [e.offsetX * canvas.width / canvas.clientWidth, e.offsetY * canvas.height / canvas.clientHeight]
      on('keydown', e => { if (!e.repeat) events.push([3, key(e), 1]); if (key(e) < 1024 && !e.ctrlKey && !e.metaKey && e.key !== 'Tab') e.preventDefault() })
      on('keyup', e => events.push([3, key(e), 0]))
      on('pointermove', e => events.push([4, ...at(e)]))
      on('pointerdown', e => { canvas.setPointerCapture(e.pointerId); events.push([4, ...at(e)], [5, e.button, 1]) })
      on('pointerup', e => events.push([5, e.button, 0]))
      on('wheel', e => { events.push([6, -e.deltaY / (e.deltaMode ? 1 : 40), 0]); e.preventDefault() })
      on('contextmenu', e => e.preventDefault())
      parent.append(canvas)
      canvas.focus()
      open.set(id, { canvas, events, stop })
      return id
    },
    bgpu_window_close: id => { const w = open.get(id); w.stop.abort(); w.canvas.remove(); open.delete(id) },
    bgpu_window_resize: (id, width, height) => { open.get(id).events.push([2, width, height]) },
    bgpu_window_next: (id, at) => {
      const e = open.get(id).events.shift()
      if (!e) return 0
      new Float64Array(host.program.memory.buffer, at >>> 0, 3).set(e)
      return 1
    },
  }
}
