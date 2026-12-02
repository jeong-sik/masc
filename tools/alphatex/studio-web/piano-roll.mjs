// Draw a beat-aligned viewport. Its playhead is a separate DOM element so moving
// the transport never repaints notes or steals a pointer drag.
const ROWS = 25
const BEATS = 16
const drumNames = new Map([
  [35, 'Kick 2'],
  [36, 'Kick'],
  [37, 'Stick'],
  [38, 'Snare'],
  [40, 'Snare 2'],
  [41, 'Tom'],
  [42, 'HH closed'],
  [44, 'HH pedal'],
  [46, 'HH open'],
  [49, 'Crash'],
  [51, 'Ride'],
])
const HEADER = 25
const pitchName = (value) =>
  ['C', 'C♯', 'D', 'D♯', 'E', 'F', 'F♯', 'G', 'G♯', 'A', 'A♯', 'B'][value % 12] + (Math.floor(value / 12) - 1)
export { pitchName }
export function pianoRoll(container, actions) {
  const canvas = document.createElement('canvas')
  canvas.tabIndex = 0
  canvas.setAttribute(
    'aria-label',
    '피아노롤. 빈 칸을 클릭하면 음표를 입력합니다. 선택한 음표는 방향키로 이동하고 Delete로 지웁니다.',
  )
  const head = document.createElement('span')
  head.className = 'ms-playhead'
  container.append(canvas, head)
  let state,
    drag,
    tick = 0
  function metrics() {
    const rect = canvas.getBoundingClientRect()
    const gutter = state?.drum ? 100 : 44
    return { rect, gutter, beat: (rect.width - gutter) / BEATS, row: (rect.height - HEADER) / ROWS }
  }
  function redraw() {
    if (!state) return
    const { rect, beat, row, gutter } = metrics()
    const ratio = devicePixelRatio || 1
    canvas.width = Math.round(rect.width * ratio)
    canvas.height = Math.round(rect.height * ratio)
    const ctx = canvas.getContext('2d')
    if (!ctx || beat <= 0) return
    ctx.scale(ratio, ratio)
    const css = getComputedStyle(container)
    const color = (token, fallback) => css.getPropertyValue(token).trim() || fallback
    const { ppq, first, high, notes, selected, step, meter } = state
    const accent = color('--accent-brass-bright', '#d7a556')
    ctx.fillStyle = color('--bg-1', '#191a1d')
    ctx.fillRect(0, 0, rect.width, rect.height)
    ctx.font = '11px monospace'
    for (let r = 0; r < ROWS; r++) {
      const key = high - r,
        y = HEADER + r * row
      ctx.fillStyle = [1, 3, 6, 8, 10].includes(key % 12)
        ? color('--bg-2', '#242528')
        : color('--bg-1', '#191a1d')
      ctx.fillRect(0, y, rect.width, row)
      ctx.fillStyle = color('--line-1', '#343539')
      ctx.fillRect(0, y, rect.width, 1)
      const label = state.drum ? drumNames.get(key) : [0, 4, 7].includes(key % 12) && pitchName(key)
      if (label) {
        ctx.fillStyle = color('--fg-2', '#bdb9ae')
        ctx.fillText(state.drum ? key + ' ' + label : label, 5, y + row * 0.78)
      }
    }
    for (let t = 0; t <= BEATS * ppq; t += step) {
      const x = gutter + (t / ppq) * beat
      ctx.fillStyle = t % ppq === 0 ? color('--line-2', '#62605c') : color('--line-1', '#35363a')
      ctx.fillRect(x, HEADER, 1, rect.height)
    }
    for (let b = 0; b < BEATS; b++) {
      const pos = meter(first + b * ppq)
      if (b === 0 || pos.beat === 1) {
        ctx.fillStyle = color('--fg-2', '#ccc')
        ctx.fillText(pos.label, gutter + b * beat + 3, 17)
      }
    }
    ctx.save()
    ctx.beginPath()
    ctx.rect(gutter, HEADER, rect.width - gutter, rect.height - HEADER)
    ctx.clip()
    notes.forEach((n, i) => {
      if (
        n.tick + n.duration <= first ||
        n.tick >= first + BEATS * ppq ||
        n.pitch > high ||
        n.pitch <= high - ROWS
      )
        return
      const x = gutter + ((n.tick - first) / ppq) * beat,
        y = HEADER + (high - n.pitch) * row
      ctx.fillStyle = i === selected ? accent : color('--fg-2', '#a4b7ac')
      ctx.fillRect(x + 1, y + 1, Math.max(3, (n.duration / ppq) * beat - 1), row - 2)
    })
    ctx.restore()
    position(tick)
  }
  function point(event) {
    const { rect, beat, row, gutter } = metrics()
    const x = event.clientX - rect.left,
      y = event.clientY - rect.top
    return {
      time: state.first + Math.max(0, (x - gutter) / beat) * state.ppq,
      pitch: state.high - Math.floor((y - HEADER) / row),
      x,
      y,
    }
  }
  canvas.onpointerdown = (event) => {
    if (!state || event.button !== 0) return
    canvas.focus()
    const pos = point(event)
    if (pos.y < HEADER) {
      actions.seek(Math.round(pos.time))
      return
    }
    if (pos.x < metrics().gutter) return
    const note = state.notes.findLastIndex(
      (n) => n.pitch === pos.pitch && n.tick <= pos.time && pos.time < n.tick + n.duration,
    )
    if (note < 0) {
      actions.add(Math.floor(pos.time / state.step) * state.step, pos.pitch)
      return
    }
    actions.select(note)
    drag = { ...pos, note, id: event.pointerId }
    canvas.setPointerCapture(event.pointerId)
  }
  canvas.onpointerup = (event) => {
    if (!drag || drag.id !== event.pointerId || !state) return
    const start = drag
    drag = undefined
    const end = point(event)
    const delta = Math.round((end.time - start.time) / state.step) * state.step
    if (delta || end.pitch !== start.pitch) actions.move(delta, end.pitch - start.pitch)
  }
  canvas.onpointercancel = () => {
    drag = undefined
  }
  canvas.onkeydown = (event) => {
    const moves = {
      ArrowLeft: [-state.step, 0],
      ArrowRight: [state.step, 0],
      ArrowUp: [0, 1],
      ArrowDown: [0, -1],
    }
    if (moves[event.key]) {
      event.preventDefault()
      actions.move(...moves[event.key])
    } else if (event.key === 'Delete' || event.key === 'Backspace') {
      event.preventDefault()
      actions.remove()
    }
  }
  function position(value) {
    tick = value
    if (!state) return
    const { beat, gutter } = metrics()
    head.hidden = tick < state.first || tick >= state.first + BEATS * state.ppq
    head.style.left = gutter + ((tick - state.first) / state.ppq) * beat + 'px'
  }
  const observer = new ResizeObserver(redraw)
  observer.observe(canvas)
  return {
    draw(next) {
      state = next
      redraw()
    },
    position,
    close() {
      observer.disconnect()
    },
  }
}
