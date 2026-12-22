// Both timelines use source ticks. Playheads are DOM overlays so transport
// updates leave the note canvases, keyboard focus and pointer captures alone.
import { shifted } from './note-edits.mjs'

const ROWS = 25
const RULER = 25
const VELOCITY = 58
// How near its end a note is taken to change its length, in pixels.
const NOTE_END = 6
// Stable track hues are shared by the track list, clips, notes and velocity lane.
const trackTokens = ['--k-8', '--k-11', '--k-3', '--k-6', '--k-1', '--k-5']
export const trackColor = (index) => 'var(' + trackTokens[index % trackTokens.length] + ')'

// Canvas stores painted pixels. Resolve the Dashboard palette once per theme change.
export function studioPalette(host) {
  const style = getComputedStyle(host)
  const token = (name) => style.getPropertyValue(name).trim()
  const light = style.colorScheme === 'light'
  return {
    page: token('--bg-0'), surface: token('--bg-1'), panel: token('--bg-2'), raised: token('--bg-3'),
    grid: token('--line-1'), beat: token('--line-2'), bar: token('--line-3'),
    ink: token('--fg-1'), secondary: token('--fg-2'), muted: token('--fg-3'),
    accent: token('--brass-1'), selection: token('--brass-soft'),
    naturalKey: token(light ? '--bg-1' : '--fg-2'), accidentalKey: token(light ? '--fg-2' : '--bg-2'),
    keyLabel: token(light ? '--fg-1' : '--bg-0'), tracks: trackTokens.map(token),
  }
}
const drumNames = new Map([
  [35, 'Kick 2'],
  [36, 'Kick'],
  [37, 'Stick'],
  [38, 'Snare'],
  [39, 'Clap'],
  [40, 'Snare 2'],
  [41, 'Low tom'],
  [42, 'HH closed'],
  [43, 'Floor tom'],
  [44, 'HH pedal'],
  [45, 'Mid tom'],
  [46, 'HH open'],
  [47, 'Tom'],
  [48, 'High tom'],
  [49, 'Crash'],
  [50, 'High tom'],
  [51, 'Ride'],
])
export const pitchName = (value) =>
  ['C', 'C♯', 'D', 'D♯', 'E', 'F', 'F♯', 'G', 'G♯', 'A', 'A♯', 'B'][value % 12] + (Math.floor(value / 12) - 1)
const blackKey = (n) => [1, 3, 6, 8, 10].includes(n % 12)
const limit = (x, lo, hi) => Math.max(lo, Math.min(hi, x))
function paint(canvas) {
  const { width, height } = canvas.getBoundingClientRect(),
    ratio = devicePixelRatio || 1
  if (!width || !height) return
  const w = Math.round(width * ratio),
    h = Math.round(height * ratio)
  if (canvas.width !== w) canvas.width = w
  if (canvas.height !== h) canvas.height = h
  const ctx = canvas.getContext('2d')
  if (!ctx) return
  ctx.setTransform(ratio, 0, 0, ratio, 0, 0)
  ctx.clearRect(0, 0, width, height)
  ctx.font = '10px "SFMono-Regular", Consolas, monospace'
  return { ctx, width, height }
}
// Sets an element's text in the text node it has. With a new node Chrome lays out
// the whole page again, and beside a band's score that takes 30 ms: the song that
// plays then runs out of sound.
export function write(element, text) {
  const node = element.firstChild
  if (!node) element.append(text)
  else if (node.data !== text) node.data = text
}
function button(text, label, fn) {
  const b = document.createElement('button')
  b.type = 'button'
  b.textContent = text
  b.setAttribute('aria-label', label)
  b.title = label
  b.onclick = fn
  return b
}
function overlay(className) {
  const el = document.createElement('i')
  el.className = className
  el.setAttribute('aria-hidden', 'true')
  return el
}

// Ignore the small hand movement of a normal click when inferring a drag
// on a surface that has no drag handler of its own.
function movedPointer(x, y, endX, endY) {
  return Math.hypot(endX - x, endY - y) >= 5
}

export function observeStudioGestures(host, unsupported) {
  const trackRows = '.ms-track-row, .ms-cpr-heads li'
  let start
  function down(event) {
    if (event.button !== 0 || !event.target?.closest?.(trackRows) || event.target.closest('button[aria-pressed], canvas[data-range]')) return
    start = { id: event.pointerId, x: event.clientX, y: event.clientY }
  }
  function up(event) {
    if (!start || start.id !== event.pointerId) return
    const from = start
    start = null
    if (movedPointer(from.x, from.y, event.clientX, event.clientY)) unsupported('track_drag')
  }
  function cancel(event) {
    if (start?.id === event.pointerId) start = null
  }
  function menu(event) {
    if (!event.defaultPrevented && event.target?.closest?.(trackRows + ', [data-el=roll], [data-el=score], .ms-cpr-lanes')) unsupported('context_menu')
  }
  // Listen at the window on release so a drag may end outside the row.
  // Changing pointer capture would redirect existing select/seek clicks.
  host.addEventListener('pointerdown', down)
  host.addEventListener('contextmenu', menu)
  window.addEventListener('pointerup', up, true)
  window.addEventListener('pointercancel', cancel, true)
  return () => {
    host.removeEventListener('pointerdown', down)
    host.removeEventListener('contextmenu', menu)
    window.removeEventListener('pointerup', up, true)
    window.removeEventListener('pointercancel', cancel, true)
  }
}

// One row per actual track. The strip shows its sounding interval and pitches;
// it does not synthesize clips or claim clip boundaries absent from the file.
export function arrangementView(root, ruler, palette, actions) {
  const rows = new Map(),
    head = overlay('ms-arr-head'),
    range = overlay('ms-arr-loop')
  const rulerCanvas = document.createElement('canvas')
  ruler.append(rulerCanvas, range, head)
  let state,
    tick = 0
  function locate(ev, element) {
    const r = element.getBoundingClientRect()
    return Math.round(limit((ev.clientX - r.left) / r.width, 0, 1) * state.length)
  }
  rulerCanvas.onpointerdown = (e) => {
    if (state && e.button === 0) actions.seek(locate(e, rulerCanvas))
  }
  function paintRuler() {
    if (!state) return
    const result = paint(rulerCanvas)
    if (!result) return
    const { ctx, width, height } = result
    const colors = palette()
    for (const mark of state.marks(width)) {
      const x = Math.round((mark.tick / state.length) * width) + 0.5
      ctx.fillStyle = colors.bar
      ctx.fillRect(x, height - 7, 1, 7)
      ctx.fillStyle = colors.secondary
      ctx.fillText(String(mark.bar), x + 4, height - 9)
    }
  }
  function paintLane(row) {
    const result = paint(row.canvas)
    if (!result) return
    const { ctx, width, height } = result,
      { track, index } = row
    const colors = palette()
    const color = colors.tracks[index % colors.tracks.length]
    const scale = width / state.length
    ctx.fillStyle = colors.grid
    for (const mark of state.marks(width)) ctx.fillRect(Math.round(mark.tick * scale), 0, 1, height)
    if (!track.notes.length) return
    let low = 127,
      high = 0,
      start = Infinity,
      end = 0
    for (const n of track.notes) {
      low = Math.min(low, n.pitch)
      high = Math.max(high, n.pitch)
      start = Math.min(start, n.tick)
      end = Math.max(end, n.tick + n.duration)
    }
    const x = start * scale,
      w = Math.max(1, (end - start) * scale)
    ctx.globalAlpha = 0.17
    ctx.fillStyle = color
    ctx.fillRect(x, 3, w, height - 6)
    ctx.globalAlpha = 0.85
    ctx.fillRect(x, 3, Math.max(w, 1), 2)
    for (const n of track.notes) {
      const y = height - 7 - (high === low ? 0.5 : (n.pitch - low) / (high - low)) * (height - 15)
      ctx.fillRect(n.tick * scale, Math.round(y), Math.max(1.5, n.duration * scale - 0.6), 2)
    }
    ctx.globalAlpha = 1
  }
  function create(track) {
    const row = document.createElement('div')
    row.className = 'ms-track-row'
    const info = document.createElement('div')
    info.className = 'ms-track-info'
    const select = button(track.name, track.name, () => actions.choose(track.id))
    const mute = button('M', track.name + ' 음소거', () => actions.mix(track.id, 'mute'))
    const solo = button('S', track.name + ' 솔로', () => actions.mix(track.id, 'solo'))
    const lane = document.createElement('div')
    lane.className = 'ms-track-lane'
    const canvas = document.createElement('canvas')
    canvas.setAttribute('aria-hidden', 'true')
    const cursor = overlay('ms-lane-head')
    const selection = overlay('ms-lane-selection')
    selection.hidden = true
    let drag
    if (actions.range) {
      canvas.dataset.range = ''
      canvas.tabIndex = 0
      canvas.removeAttribute('aria-hidden')
      canvas.setAttribute('aria-label', track.name + ' 구간 선택. 방향키로 마디 이동, Shift+방향키로 선택, Enter로 편곡 요청.')
      canvas.onpointermove = event => {
        if (drag?.id === event.pointerId && movedPointer(drag.x, drag.y, event.clientX, event.clientY))
          actions.range(track.id, drag.tick, locate(event, canvas))
      }
      canvas.onpointerup = event => {
        if (drag?.id !== event.pointerId) return
        actions.range(track.id, drag.tick, locate(event, canvas))
        drag = null
      }
      canvas.onpointercancel = canvas.onlostpointercapture = () => { drag = null }
      canvas.onkeydown = event => {
        if (!['ArrowLeft', 'ArrowRight', 'Enter', 'ContextMenu'].includes(event.key)) return
        event.preventDefault()
        if (event.key === 'Enter' || event.key === 'ContextMenu') actions.rangeMenu(track.id)
        else actions.rangeKey(track.id, event.key === 'ArrowLeft' ? -1 : 1, event.shiftKey)
      }
      row.oncontextmenu = event => {
        event.preventDefault()
        actions.rangeMenu(track.id, event.target === canvas ? locate(event, canvas) : undefined)
      }
    }
    canvas.onpointerdown = (e) => {
      if (e.button !== 0) return
      const t = locate(e, canvas)
      actions.choose(track.id)
      actions.seek(t)
      if (actions.range) {
        drag = { id: e.pointerId, x: e.clientX, y: e.clientY, tick: t }
        actions.range(track.id, t, t)
        canvas.setPointerCapture?.(e.pointerId)
      }
    }
    const number = document.createElement('span')
    number.className = 'ms-track-number'
    info.append(number, select, mute, solo)
    lane.append(canvas, selection, cursor)
    row.append(info, lane)
    return { row, number, select, mute, solo, canvas, cursor, selection }
  }
  function draw(next) {
    state = next
    const live = new Set()
    next.tracks.forEach((t, index) => {
      let item = rows.get(t.id)
      if (!item) {
        item = create(t)
        rows.set(t.id, item)
      }
      live.add(t.id)
      Object.assign(item, { track: t, index })
      write(item.number, String(index + 1).padStart(2, '0'))
      write(item.select, t.name)
      item.select.setAttribute('aria-label', t.name)
      item.mute.title = t.name + ' 음소거'
      item.mute.setAttribute('aria-label', item.mute.title)
      item.solo.title = t.name + ' 솔로'
      item.solo.setAttribute('aria-label', item.solo.title)
      item.select.title = t.name + ' · MIDI Ch ' + (t.channel + 1)
      item.row.style.setProperty('--track', trackColor(index))
      item.select.setAttribute('aria-current', String(next.selected === t.id))
      item.mute.setAttribute('aria-pressed', String(next.mute.has(t.id)))
      item.solo.setAttribute('aria-pressed', String(next.solo.has(t.id)))
      item.selection.hidden = next.selected !== t.id || !next.range
      if (!item.selection.hidden) {
        item.selection.style.left = (100 * next.range.startTick / next.length) + '%'
        item.selection.style.width = (100 * (next.range.endTick - next.range.startTick) / next.length) + '%'
      }
      item.row.classList.toggle('is-selected', next.selected === t.id)
      item.row.classList.toggle('is-muted', next.mute.has(t.id) || (!!next.solo.size && !next.solo.has(t.id)))
      if (root.children[index] !== item.row) root.insertBefore(item.row, root.children[index] ?? null)
    })
    for (const [id, item] of rows)
      if (!live.has(id)) {
        item.row.remove()
        rows.delete(id)
      }
    // Painting asks for sizes, so it waits until every row is as it will be.
    repaint()
    range.hidden = !next.loop
    if (next.loop) {
      range.style.left = (100 * next.loop.startTick) / next.length + '%'
      range.style.width = (100 * (next.loop.endTick - next.loop.startTick)) / next.length + '%'
    }
    position(tick)
  }
  function position(value) {
    tick = value
    if (!state) return
    const x = 100 * limit(tick / state.length, 0, 1) + '%'
    ruler.style.setProperty('--song-position', x)
    root.style.setProperty('--song-position', x)
  }
  function repaint() {
    paintRuler()
    for (const row of rows.values()) paintLane(row)
  }
  const resize = new ResizeObserver(repaint)
  resize.observe(ruler)
  return {
    draw,
    repaint,
    position,
    close() {
      resize.disconnect()
    },
  }
}

// The letter of a key also while the keyboard writes another alphabet.
function keyName({ key, code }) {
  if (/^[a-z]$/i.test(key)) return key.toLowerCase()
  return /^Key[A-Z]$/.test(code) ? code.at(-1).toLowerCase() : key
}

export function pianoRoll(container, palette, actions) {
  const canvas = document.createElement('canvas')
  canvas.tabIndex = 0
  canvas.setAttribute(
    'aria-label',
    '피아노롤. 클릭으로 입력, 빈 곳을 끌거나 Shift+클릭으로 여러 음 선택, 방향키로 이동, Enter로 음표 입력 후 진행, R로 쉼표, T로 붙임줄, Q로 격자 맞춤. 아래 Velocity 레인에서 세기를 바꿀 수 있습니다.',
  )
  const head = overlay('ms-roll-head')
  const cursor = overlay('ms-entry-cursor')
  const frame = overlay('ms-roll-frame')
  cursor.hidden = frame.hidden = true
  container.append(canvas, cursor, frame, head)
  let state,
    drag,
    // Where the notes are painted, for the playhead that moves over them.
    painted,
    tick = 0
  function metrics(rect = canvas.getBoundingClientRect()) {
    const gutter = state?.drum ? 100 : 62
    const bottom = rect.height - VELOCITY
    return {
      rect,
      gutter,
      bottom,
      beat: (rect.width - gutter) / (state?.beats ?? 16),
      row: (bottom - RULER) / ROWS,
    }
  }
  function redraw() {
    if (!state) return
    const result = paint(canvas)
    if (!result) return
    const { ctx, width, height } = result,
      { gutter, bottom, beat, row } = metrics({ width, height })
    if (row <= 0 || beat <= 0) return
    painted = { gutter, beat }
    const { ppq, first, high, picked, step, trackIndex } = state
    // Dragged notes are drawn where they would land.
    const notes = drag?.change ? state.notes.map(n => picked.has(n.id) ? drag.change(n) : n) : state.notes
    const colors = palette()
    const color = colors.tracks[trackIndex % colors.tracks.length]
    ctx.fillStyle = colors.page
    ctx.fillRect(0, 0, width, height)
    ctx.fillStyle = colors.panel
    ctx.fillRect(0, 0, width, RULER)
    for (let r = 0; r < ROWS; r++) {
      const pitch = high - r,
        y = RULER + r * row,
        isBlack = blackKey(pitch)
      ctx.fillStyle = isBlack ? colors.panel : colors.surface
      ctx.fillRect(gutter, y, width - gutter, row)
      ctx.fillStyle = pitch % 12 === 0 ? colors.beat : colors.grid
      ctx.fillRect(gutter, y, width - gutter, 1)
      if (state.drum) {
        ctx.fillStyle = colors.raised
        ctx.fillRect(0, y, gutter, row - 1)
        const name = drumNames.get(pitch)
        ctx.fillStyle = name ? colors.ink : colors.muted
        ctx.fillText(pitch + (name ? '  ' + name : ''), 6, y + row * 0.72)
      } else {
        ctx.fillStyle = colors.naturalKey
        ctx.fillRect(0, y, gutter, row - 1)
        if (isBlack) {
          ctx.fillStyle = colors.accidentalKey
          ctx.fillRect(0, y, gutter * 0.63, row - 1)
        }
        if (pitch % 12 === 0) {
          ctx.fillStyle = colors.keyLabel
          ctx.fillText(pitchName(pitch), gutter - 23, y + row * 0.73)
        }
      }
    }
    const velocityTop = bottom + 9
    ctx.fillStyle = colors.panel
    ctx.fillRect(0, bottom, width, VELOCITY)
    ctx.fillStyle = colors.secondary
    ctx.fillText('Velocity', 5, bottom + 20)
    ctx.fillStyle = colors.muted
    ctx.fillText('127', 5, bottom + 36)
    const lineStep = Math.max(step, Math.ceil(((4 / beat) * ppq) / step) * step)
    const last = first + state.beats * ppq
    ctx.fillStyle = colors.grid
    for (let t = Math.ceil(first / lineStep) * lineStep; t <= last; t += lineStep) {
      ctx.fillRect(Math.round(gutter + ((t - first) / ppq) * beat), RULER, 1, height - RULER)
    }
    // Dotted grids can cross beat and bar lines. Keep the meter ruler independent.
    for (let t = first; t <= last;) {
      const pos = state.meter(t), boundary = t === pos.barStart
      const x = Math.round(gutter + ((t - first) / ppq) * beat)
      ctx.fillStyle = boundary ? colors.bar : colors.beat
      ctx.fillRect(x, RULER, 1, height - RULER)
      if (boundary || beat >= 65) {
        ctx.fillStyle = boundary ? colors.ink : colors.muted
        ctx.fillText(boundary ? String(pos.bar) : pos.label, x + 4, 16)
      }
      const minTicks = (4 / beat) * ppq
      const spacing = pos.beatTicks >= minTicks ? pos.beatTicks
        : pos.barTicks * Math.max(1, Math.ceil(minTicks / pos.barTicks))
      const next = Math.min(pos.nextMeter, pos.meterStart + (Math.floor((t - pos.meterStart) / spacing) + 1) * spacing)
      if (!(next > t)) break
      t = next
    }
    const at = state.entry
    cursor.hidden = !at || at.tick < first || at.tick >= last || at.pitch > high || at.pitch <= high - ROWS
    if (!cursor.hidden) {
      Object.assign(cursor.style, {
        left: gutter + ((at.tick - first) / ppq) * beat + 'px',
        top: RULER + (high - at.pitch) * row + 'px',
        width: Math.max(3, (step / ppq) * beat) + 'px',
        height: row + 'px',
      })
    }
    ctx.fillStyle = colors.bar
    ctx.fillRect(0, bottom, width, 1)
    ctx.save()
    ctx.beginPath()
    ctx.rect(gutter, RULER, width - gutter, bottom - RULER)
    ctx.clip()
    for (const n of notes) {
      if (
        n.tick + n.duration <= first ||
        n.tick >= first + state.beats * ppq ||
        n.pitch > high ||
        n.pitch <= high - ROWS
      )
        continue
      const x = gutter + ((n.tick - first) / ppq) * beat,
        y = RULER + (high - n.pitch) * row,
        w = Math.max(3, (n.duration / ppq) * beat - 1)
      ctx.fillStyle = color
      ctx.fillRect(x + 1, y + 1, w, Math.max(2, row - 2))
      if (picked.has(n.id)) {
        ctx.fillStyle = colors.ink
        ctx.globalAlpha = 0.4
        ctx.fillRect(x + 1, y + 1, w, Math.max(2, row - 2))
        ctx.globalAlpha = 1
        // The outside edge reads against the grid; the inside edge reads against the note.
        ctx.strokeStyle = colors.ink
        ctx.strokeRect(x + 0.5, y + 0.5, w + 1, Math.max(2, row - 1))
        ctx.strokeStyle = colors.surface
        ctx.strokeRect(x + 1.5, y + 1.5, w - 1, Math.max(1, row - 3))
      }
      if (w > 38 && row > 12) {
        ctx.fillStyle = colors.surface
        ctx.fillText(pitchName(n.pitch), x + 4, y + row * 0.74)
      }
    }
    ctx.restore()
    for (const n of notes) {
      if (n.tick < first || n.tick >= first + state.beats * ppq) continue
      const x = gutter + ((n.tick - first) / ppq) * beat + 2,
        y = height - 5 - (n.velocity / 127) * (height - velocityTop - 5)
      ctx.fillStyle = picked.has(n.id) ? colors.ink : color
      ctx.fillRect(x, y, 2, height - 5 - y)
      ctx.fillRect(x - 2, y - 2, 6, 4)
    }
    position(tick)
  }
  function point(event) {
    const { rect } = metrics()
    return pointAt(event.clientX - rect.left, event.clientY - rect.top)
  }
  function pointAt(x, y) {
    const { rect, gutter, beat, row, bottom } = metrics()
    return {
      time: state.first + Math.max(0, (x - gutter) / beat) * state.ppq,
      pitch: state.high - Math.floor((y - RULER) / row),
      x,
      y,
      velocity: limit(Math.round(((rect.height - 5 - y) / (rect.height - bottom - 14)) * 127), 1, 127),
    }
  }
  const noteAt = p => state.notes.findLast(n => n.pitch === p.pitch && n.tick <= p.time && p.time < n.tick + n.duration)
  // A short note is all middle: it is moved, not stretched.
  function atEnd(note, p) {
    const pixels = ticks => (ticks / state.ppq) * metrics().beat
    return pixels(note.duration) >= 3 * NOTE_END && pixels(note.tick + note.duration - p.time) <= NOTE_END
  }
  function velocityAt(p) {
    const { beat } = metrics()
    const near = state.notes.map(note => ({ note, away: Math.abs((note.tick - p.time) / state.ppq) * beat })).filter(n => n.away <= 8)
    return (near.find(n => state.picked.has(n.note.id)) ?? near.sort((a, b) => a.away - b.away)[0])?.note
  }
  // What a drag does to every picked note, in grid steps, keys and velocity.
  function effect({ kind, time, pitch, note }, p) {
    const ticks = Math.round((p.time - time) / state.step) * state.step
    if (kind === 'velocity') return { velocity: p.velocity - note.velocity }
    return kind === 'length' ? { duration: ticks } : { tick: ticks, pitch: p.pitch - pitch }
  }
  // A frame ends at the edges of the notes on view, so it picks only what it shows.
  function onView({ x, y }) {
    const { rect, gutter, bottom } = metrics()
    return pointAt(limit(x, gutter, rect.width), limit(y, RULER, bottom - 1))
  }
  function framed(from, to) {
    const [start, end] = [from.time, to.time].sort((a, b) => a - b), [low, high] = [from.pitch, to.pitch].sort((a, b) => a - b)
    return state.notes.filter(n => n.tick < end && n.tick + n.duration > start && n.pitch >= low && n.pitch <= high).map(n => n.id)
  }
  canvas.onpointerdown = (e) => {
    if (!state || e.button !== 0) return
    const p = point(e),
      { gutter, bottom } = metrics()
    canvas.focus()
    if (p.x < gutter) {
      if (p.y >= RULER && p.y < bottom) actions.key(p.pitch)
      return
    }
    if (p.y < RULER) {
      actions.seek(Math.round(p.time))
      return
    }
    const strength = p.y >= bottom, note = strength ? velocityAt(p) : noteAt(p)
    if (strength && !note) return
    const more = e.shiftKey || e.ctrlKey || e.metaKey, picked = [...state.picked]
    if (note && more) {
      const others = picked.filter(id => id !== note.id)
      actions.pick(others.length < picked.length ? others : [...others, note.id], others.length === picked.length)
      return
    }
    // A picked note takes the others along, and any other note is picked alone.
    if (note) actions.pick(state.picked.has(note.id) ? [...picked.filter(id => id !== note.id), note.id] : [note.id], !strength)
    drag = { ...p, note, more, kind: !note ? 'frame' : strength ? 'velocity' : atEnd(note, p) ? 'length' : 'note', id: e.pointerId }
    canvas.setPointerCapture(e.pointerId)
  }
  canvas.onpointermove = (e) => {
    if (!state) return
    const p = point(e)
    if (!drag) {
      const note = state.writable && p.x >= metrics().gutter && noteAt(p)
      canvas.style.cursor = note && atEnd(note, p) ? 'ew-resize' : ''
      return
    }
    if (drag.id !== e.pointerId) return
    drag.moved ||= movedPointer(drag.x, drag.y, p.x, p.y)
    if (!drag.moved) return
    if (drag.kind === 'frame') {
      const { x, y } = onView(p)
      Object.assign(frame.style, { left: Math.min(drag.x, x) + 'px', top: Math.min(drag.y, y) + 'px',
        width: Math.abs(drag.x - x) + 'px', height: Math.abs(drag.y - y) + 'px' })
      frame.hidden = false
    } else if (state.writable) {
      drag.change = shifted(state.notes.filter(n => state.picked.has(n.id)), effect(drag, p), state.step)
      redraw()
    }
  }
  function endDrag() {
    const ended = drag
    drag = undefined
    frame.hidden = true
    if (ended?.change) redraw()
    return ended
  }
  canvas.onpointerup = (e) => {
    if (!drag || drag.id !== e.pointerId || !state) return
    const start = endDrag(),
      p = point(e),
      moved = start.moved || movedPointer(start.x, start.y, p.x, p.y)
    if (start.kind === 'frame') {
      const picked = [...state.picked]
      if (moved) actions.pick([...new Set([...(start.more ? picked : []), ...framed(start, onView(p))])], false)
      // With several notes picked, a click beside them lets go of them.
      else if (picked.length > 1 && !start.more) actions.pick([], false)
      else if (!start.more) actions.add(Math.floor(start.time / state.step) * state.step, start.pitch)
      return
    }
    const change = effect(start, p)
    if (start.kind === 'velocity') actions.change(change, moved || p.velocity !== start.velocity)
    else if (moved || Object.values(change).some(by => by !== 0)) actions.change(change, true)
    else if (state.picked.size > 1) actions.pick([start.note.id], false)
  }
  canvas.onpointercancel = (e) => {
    if (drag?.id === e.pointerId) endDrag()
  }
  canvas.onkeydown = (e) => {
    if (!state || e.altKey) return
    const name = keyName(e)
    if (e.ctrlKey || e.metaKey) {
      const action = !e.shiftKey && { a: actions.pickAll, c: actions.copy, x: actions.cut, v: actions.paste, d: actions.repeat }[name]
      if (action) {
        e.preventDefault()
        action()
      }
      return
    }
    const moves = {
      ArrowLeft: { tick: -state.step },
      ArrowRight: { tick: state.step },
      ArrowUp: { pitch: 1 },
      ArrowDown: { pitch: -1 },
    }
    const action = moves[name] ? () => actions.move(moves[name])
      : { Enter: actions.enter, r: actions.rest, t: actions.tie, q: actions.quantize, Delete: actions.remove, Backspace: actions.remove,
        Escape: () => { if (!endDrag()) actions.pick([], false) } }[name]
    if (action) {
      e.preventDefault()
      action()
    }
  }
  function position(value) {
    tick = value
    if (!painted) return
    const { beat, gutter } = painted
    head.hidden = tick < state.first || tick >= state.first + state.beats * state.ppq
    head.style.left = gutter + ((tick - state.first) / state.ppq) * beat + 'px'
  }
  const observer = new ResizeObserver(redraw)
  observer.observe(canvas)
  return {
    repaint: redraw,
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

// Both Studio editors use the source PPQ. An unavailable duration must not
// accumulate rounding error when the musician repeats the same step.
const rhythmRatios = new Map([
  ['straight', [1, 1]], ['dotted', [3, 2]], ['double-dotted', [7, 4]], ['triplet', [2, 3]],
])

export function rhythmTicks(ppq, denominator, feel) {
  const ratio = rhythmRatios.get(feel)
  if (!ratio || !Number.isSafeInteger(ppq) || ppq <= 0 || ![1, 2, 4, 8, 16, 32, 64].includes(denominator)) return null
  const ticks = (4 * ppq * ratio[0]) / (denominator * ratio[1])
  return Number.isSafeInteger(ticks) && ticks > 0 ? ticks : null
}

// Step entry shares MIDI destinations across tracks. An occupied cursor can pass
// over the sounding note; a later attack inside a proposed step must stay intact.
export function stepOccupancy(tracks, note, channel, port) {
  let occupiedUntil = note.tick
  let laterAttack = false
  for (const track of tracks) {
    for (const other of track.notes) {
      if (other.duration <= 0 || other.pitch !== note.pitch || (other.channel ?? track.channel) !== channel
        || (other.port ?? 0) !== port) continue
      const end = other.tick + other.duration
      if (other.tick <= note.tick && note.tick < end) occupiedUntil = Math.max(occupiedUntil, end)
      else if (note.tick < other.tick && other.tick < note.tick + note.duration) laterAttack = true
    }
  }
  if (occupiedUntil > note.tick) return { kind: 'occupied', end: occupiedUntil }
  return { kind: laterAttack ? 'overlap' : 'free' }
}

export function tieTarget(notes, first, defaultChannel, tracks = []) {
  if (!first || first.duration <= 0) return null
  const end = first.tick + first.duration
  const channel = first.channel ?? defaultChannel
  const sameKey = (n, trackChannel) => n.pitch === first.pitch && (n.channel ?? trackChannel) === channel && (n.port ?? 0) === (first.port ?? 0)
  const second = notes.find(n => n.tick === end && n.duration > 0 && sameKey(n, defaultChannel))
  if (!second || !Number.isSafeInteger(end + second.duration)) return null
  // An overlapping attack on this key would leave the intended release ambiguous.
  const overlaps = (n, trackChannel) => n !== first && n !== second && sameKey(n, trackChannel)
    && n.tick < end + second.duration && (n.tick + n.duration > first.tick || n.tick === first.tick)
  if (notes.some(n => overlaps(n, defaultChannel))) return null
  if (tracks.some(t => t.notes !== notes && t.notes.some(n => overlaps(n, t.channel)))) return null
  return second
}
