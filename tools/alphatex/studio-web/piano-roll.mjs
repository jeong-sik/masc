// Both timelines use source ticks. Playheads are DOM overlays so transport
// updates leave the note canvases, keyboard focus and pointer captures alone.
import { shifted } from './note-edits.mjs'
import { noteCandidates, notesFor } from './note-index.mjs'
import { updateControl, writeLabel } from './studio-labels.mjs'
import { rollReadout } from './roll-readout.mjs'
import { isMenuKey, isMenuPress } from './context-menu.mjs'

const RULER = 25
// On a phone a finger presses the ruler to seek and draws a loop on it, so there it
// is as high as a button. The button for larger keys stands at its start.
const TOUCH_RULER = 44
const PHONE_WIDTH = 480
// How high a name beside the keys is, with the 2 px that the letters leave empty.
const LETTERS = 10
// The velocity lane, and the room its bars leave below and above them.
const VELOCITY = 58
const BAR_FOOT = 5
const BAR_HEAD = 9
const HANDLE_WIDTH = 6
const HANDLE_HEIGHT = 4
// How near its end a note is taken to change its length, and how near its bar
// in the velocity lane to change its velocity, in pixels.
const NOTE_END = 6
const BAR_REACH = 8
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
    accent: token('--brass-1'),
    naturalKey: token(light ? '--bg-1' : '--fg-2'), accidentalKey: token(light ? '--fg-2' : '--bg-2'),
    keyLabel: token(light ? '--fg-1' : '--bg-0'), tracks: trackTokens.map(token),
  }
}
export const drumNames = new Map([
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
  [52, 'China'],
  [53, 'Ride bell'],
  [54, 'Tambourine'],
  [55, 'Splash'],
  [56, 'Cowbell'],
  [57, 'Crash 2'],
  [58, 'Vibraslap'],
  [59, 'Ride 2'],
  [60, 'High bongo'],
  [61, 'Low bongo'],
  [62, 'Mute conga'],
  [63, 'Open conga'],
  [64, 'Low conga'],
  [65, 'High timbale'],
  [66, 'Low timbale'],
  [67, 'High agogo'],
  [68, 'Low agogo'],
  [69, 'Cabasa'],
  [70, 'Maracas'],
  [71, 'Short whistle'],
  [72, 'Long whistle'],
  [73, 'Short guiro'],
  [74, 'Long guiro'],
  [75, 'Claves'],
  [76, 'High block'],
  [77, 'Low block'],
  [78, 'Mute cuica'],
  [79, 'Open cuica'],
  [80, 'Mute triangle'],
  [81, 'Open triangle'],
])
export const pitchName = (value) =>
  ['C', 'C♯', 'D', 'D♯', 'E', 'F', 'F♯', 'G', 'G♯', 'A', 'A♯', 'B'][value % 12] + (Math.floor(value / 12) - 1)
export const blackKey = (n) => [1, 3, 6, 8, 10].includes(n % 12)
const limit = (x, lo, hi) => Math.max(lo, Math.min(hi, x))
// To take a font the browser first styles all that has changed. The lanes have no text.
const canvasFont = '10px "SFMono-Regular", Consolas, monospace'
function paint(canvas, { width, height } = canvas.getBoundingClientRect()) {
  const ratio = devicePixelRatio || 1
  if (!width || !height) return
  const w = Math.round(width * ratio),
    h = Math.round(height * ratio)
  const resized = canvas.width !== w || canvas.height !== h
  if (canvas.width !== w) canvas.width = w
  if (canvas.height !== h) canvas.height = h
  const ctx = canvas.getContext('2d')
  if (!ctx) return
  ctx.setTransform(ratio, 0, 0, ratio, 0, 0)
  ctx.clearRect(0, 0, width, height)
  return { ctx, width, height, resized }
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
export function movedPointer(x, y, endX, endY) {
  return Math.hypot(endX - x, endY - y) >= 5
}

export function observeStudioGestures(host, unsupported) {
  const trackRows = '.ms-track-row, .ms-cpr-heads li'
  let start
  function down(event) {
    if (event.button !== 0 || isMenuPress(event) || !event.target?.closest?.(trackRows) || event.target.closest('button[aria-pressed], canvas[data-range]')) return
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

// One buffer per painted row, shared by the extent and drawing passes.
// Keep source coordinates (pitch, tick, duration) so a resize needs no
// rebuild. Neither the notes nor the undo history own this buffer.
const valuesPerNote = 3
function updatePoints(points, notes, previous) {
  let changed = false
  for (let i = 0, j = 0; i < notes.length; i++, j += valuesPerNote) {
    const n = notes[i]
    if (n === previous?.[i]) continue
    if (points[j] === n.pitch && points[j + 1] === n.tick && points[j + 2] === n.duration) continue
    points[j] = n.pitch
    points[j + 1] = n.tick
    points[j + 2] = n.duration
    changed = true
  }
  return changed
}

function updateLaneNotes(row, notes) {
  const previous = row.track?.notes
  if (previous === notes) return false
  if (previous?.length !== notes.length) row.points = undefined
  return !row.points || updatePoints(row.points, notes, previous)
}

function laneExtent(points) {
  let low = 127,
    high = 0,
    start = Infinity,
    end = 0
  for (let j = 0; j < points.length; j += valuesPerNote) {
    const pitch = points[j], tick = points[j + 1], release = tick + points[j + 2]
    if (pitch < low) low = pitch
    if (pitch > high) high = pitch
    if (tick < start) start = tick
    if (release > end) end = release
  }
  return { low, high, start, end }
}

function paintLaneNotes({ ctx, width, height }, points, scale, low, high) {
  // When even the shortest marks cannot fit side by side, keep one
  // overlapping span per pixel row. An edit can move a note backwards
  // in time, so check both ends before joining. Never fill a gap.
  const minWidth = 1.5
  const spans = points.length / valuesPerNote * minWidth > width ? new Map() : null
  for (let j = 0; j < points.length; j += valuesPerNote) {
    const y = Math.round(height - 7 - (high === low ? 0.5 : (points[j] - low) / (high - low)) * (height - 15))
    const x = points[j + 1] * scale
    const size = Math.max(minWidth, points[j + 2] * scale - 0.6)
    if (!spans) {
      ctx.fillRect(x, y, size, 2)
      continue
    }
    const right = x + size, span = spans.get(y)
    if (!span) {
      spans.set(y, { left: x, right })
    } else if (x <= span.right && right >= span.left) {
      span.left = Math.min(span.left, x)
      span.right = Math.max(span.right, right)
    } else {
      ctx.fillRect(span.left, y, span.right - span.left, 2)
      span.left = x
      span.right = right
    }
  }
  if (spans) for (const [y, span] of spans) ctx.fillRect(span.left, y, span.right - span.left, 2)
}

// One row per actual track. The strip shows its sounding interval and pitches;
// it does not synthesize clips or claim clip boundaries absent from the file.
export function arrangementView(root, ruler, palette, actions) {
  const rows = new Map(),
    head = overlay('ms-arr-head'),
    range = overlay('ms-arr-loop')
  const rulerCanvas = document.createElement('canvas')
  const rulerInk = document.createElement('canvas')
  let rulerSize, rulerContext
  ruler.append(rulerCanvas, range, head)
  // One line crosses all lanes. Its containing block uses the width inside
  // the vertical scrollbar and grows with the rows, even while scrolled.
  const list = document.createElement('div')
  list.className = 'ms-track-list'
  const guide = overlay('ms-lane-guide'), cursor = overlay('ms-lane-head')
  guide.append(cursor)
  list.append(guide)
  root.append(list)
  let state,
    tick = 0
  function locate(ev, element) {
    const r = element.getBoundingClientRect()
    return Math.round(limit((ev.clientX - r.left) / r.width, 0, 1) * state.length)
  }
  rulerCanvas.onpointerdown = (e) => {
    if (state && e.button === 0) actions.seek(locate(e, rulerCanvas))
  }
  function paintRuler(marks) {
    if (!state) return
    // The grid can change on every bar paste while the ruler keeps its
    // width. The same resize observer that sizes lanes owns this metric.
    if (!rulerSize?.width || !rulerSize.height) rulerSize = rulerCanvas.getBoundingClientRect()
    const target = paint(rulerCanvas, rulerSize)
    if (!target) return
    // Even fillText with an unchanged font can flush style for the whole
    // editor. Draw the marks off the page and copy the pixels at 1:1.
    const layer = paint(rulerInk, rulerSize)
    const { ctx, width, height, resized } = layer ?? target
    if (rulerContext !== ctx || resized) {
      ctx.font = canvasFont
      rulerContext = ctx
    }
    const colors = palette()
    for (const mark of marks(width)) {
      const x = Math.round((mark.tick / state.length) * width) + 0.5
      ctx.fillStyle = colors.bar
      ctx.fillRect(x, height - 7, 1, 7)
      ctx.fillStyle = colors.secondary
      ctx.fillText(String(mark.bar), x + 4, height - 9)
    }
    if (layer) {
      target.ctx.setTransform(1, 0, 0, 1, 0, 0)
      target.ctx.drawImage(rulerInk, 0, 0)
    }
  }
  function paintLane(row, rect, marks) {
    const result = paint(row.canvas, rect)
    if (!result) return
    const { ctx, width, height } = result,
      { track, index } = row
    const colors = palette()
    const color = colors.tracks[index % colors.tracks.length]
    const scale = width / state.length
    ctx.fillStyle = colors.grid
    for (const mark of marks(width)) ctx.fillRect(Math.round(mark.tick * scale), 0, 1, height)
    if (!track.notes.length) return
    if (!row.points) {
      row.points = new Float64Array(track.notes.length * valuesPerNote)
      updatePoints(row.points, track.notes)
    }
    const points = row.points
    const { low, high, start, end } = laneExtent(points)
    const x = start * scale,
      w = Math.max(1, (end - start) * scale)
    ctx.globalAlpha = 0.17
    ctx.fillStyle = color
    ctx.fillRect(x, 3, w, height - 6)
    ctx.globalAlpha = 0.85
    ctx.fillRect(x, 3, Math.max(w, 1), 2)
    paintLaneNotes(result, points, scale, low, high)
    ctx.globalAlpha = 1
  }
  const laneLabel = name => name + ' 구간 선택. 위아래로 트랙 이동, 좌우로 마디 이동, Shift+좌우로 선택.' +
    (actions.rangeMenu ? ' Enter로 편곡 요청.' : '')
  function create(track) {
    const row = document.createElement('div')
    row.className = 'ms-track-row'
    const info = document.createElement('div')
    info.className = 'ms-track-info'
    const select = button(track.name, track.name, () => actions.choose(track.id))
    const mute = button('M', track.name + ' 음소거', () => actions.mix(track.id, 'mute'))
    const solo = button('S', track.name + ' 솔로', () => actions.mix(track.id, 'solo'))
    mute.dataset.mix = 'mute'
    solo.dataset.mix = 'solo'
    const lane = document.createElement('div')
    lane.className = 'ms-track-lane'
    const canvas = document.createElement('canvas')
    canvas.setAttribute('aria-hidden', 'true')
    const selection = overlay('ms-lane-selection')
    selection.hidden = true
    let drag
    if (actions.range) {
      canvas.dataset.range = ''
      canvas.tabIndex = 0
      canvas.removeAttribute('aria-hidden')
      canvas.setAttribute('aria-label', laneLabel(track.name))
      canvas.onpointermove = event => {
        if (drag?.id !== event.pointerId || !movedPointer(drag.x, drag.y, event.clientX, event.clientY)) return
        if (drag.pending) {
          if (Math.abs(event.clientY - drag.y) >= Math.abs(event.clientX - drag.x)) return
          drag.pending = false
          actions.beginRange(track.id, drag.tick)
        }
        actions.range(track.id, drag.tick, locate(event, canvas))
      }
      canvas.onpointerup = event => {
        if (drag?.id !== event.pointerId) return
        const start = drag
        drag = null
        if (start.pending) {
          if (!movedPointer(start.x, start.y, event.clientX, event.clientY)) actions.beginRange(track.id, start.tick)
        } else actions.range(track.id, start.tick, locate(event, canvas))
      }
      canvas.onpointercancel = canvas.onlostpointercapture = () => { drag = null }
      canvas.onkeydown = event => {
        if (event.key === 'ArrowLeft' || event.key === 'ArrowRight') {
          event.preventDefault()
          actions.rangeKey(track.id, event.key === 'ArrowLeft' ? -1 : 1, event.shiftKey)
        } else if (event.key === 'Enter' && actions.rangeMenu?.(track.id)) {
          event.preventDefault()
        }
      }
      row.oncontextmenu = event => {
        drag = undefined
        actions.menu(event, track.id, row, event.target === canvas ? locate(event, canvas) : undefined)
      }
    }
    canvas.onpointerdown = (e) => {
      if (e.button !== 0 || isMenuPress(e) || drag) return
      const t = locate(e, canvas)
      // Let a vertical touch scroll the track list without moving the song.
      drag = { id: e.pointerId, x: e.clientX, y: e.clientY, tick: t, pending: e.pointerType === 'touch' }
      if (!drag.pending) actions.beginRange(track.id, t)
      canvas.setPointerCapture?.(e.pointerId)
    }
    const number = document.createElement('span')
    number.className = 'ms-track-number'
    row.onkeydown = event => {
      if (event.defaultPrevented || event.isComposing || event.shiftKey || event.altKey || event.metaKey || event.ctrlKey ||
          (event.target !== canvas && event.target !== select) || drag) return
      const index = rows.get(track.id)?.index
      if (index === undefined) return
      let to
      switch (event.key) {
        case 'ArrowUp': to = index - 1; break
        case 'ArrowDown': to = index + 1; break
        case 'Home': to = 0; break
        case 'End': to = state.tracks.length - 1; break
        default: return
      }
      event.preventDefault()
      const id = state.tracks[to]?.id
      if (!id) return
      if (id !== state.selected) actions.choose(id)
      if (id === state.selected) rows.get(id)[event.target === canvas ? 'canvas' : 'select'].focus()
    }
    info.append(number, select, mute, solo)
    lane.append(canvas, selection)
    row.append(info, lane)
    return { row, number, select, mute, solo, canvas, selection }
  }
  function selectRange(selected) {
    if (!state) return
    const item = rows.get(state.selected)
    if (!item) return
    updateControl(item.selection, { hidden: !selected })
    if (!selected) return
    item.selection.style.left = (100 * selected.startTick / state.length) + '%'
    item.selection.style.width = (100 * (selected.endTick - selected.startTick) / state.length) + '%'
  }
  function draw(next) {
    const gridChanged = !state || state.length !== next.length || state.bars !== next.bars ||
      state.meters !== next.meters || state.ppq !== next.ppq
    const changed = []
    state = next
    const live = new Set()
    next.tracks.forEach((t, index) => {
      let item = rows.get(t.id)
      if (!item) {
        item = create(t)
        rows.set(t.id, item)
      }
      live.add(t.id)
      const notesChanged = updateLaneNotes(item, t.notes)
      if (gridChanged || item.index !== index || notesChanged) changed.push(item)
      if (item.index !== index) {
        writeLabel(item.number, String(index + 1).padStart(2, '0'))
        item.row.style.setProperty('--track', trackColor(index))
      }
      if (item.track && item.track.name !== t.name) {
        writeLabel(item.select, t.name)
        item.select.setAttribute('aria-label', t.name)
        item.mute.title = t.name + ' 음소거'
        item.mute.setAttribute('aria-label', item.mute.title)
        item.solo.title = t.name + ' 솔로'
        item.solo.setAttribute('aria-label', item.solo.title)
        if (actions.range) item.canvas.setAttribute('aria-label', laneLabel(t.name))
      }
      if (!item.track || item.track.name !== t.name || item.track.channel !== t.channel)
        item.select.title = t.name + ' · MIDI Ch ' + (t.channel + 1) + ' · ↑↓ 트랙 이동 · Home / End 처음과 끝'
      const selected = next.selected === t.id, muted = next.mute.has(t.id), solo = next.solo.has(t.id)
      if (item.selected !== selected) {
        item.select.setAttribute('aria-current', String(selected))
        item.row.classList.toggle('is-selected', selected)
        if (!selected) updateControl(item.selection, { hidden: true })
      }
      updateControl(item.mute, { pressed: muted })
      updateControl(item.solo, { pressed: solo })
      const dimmed = muted || (next.solo.size > 0 && !solo)
      if (item.dimmed !== dimmed) item.row.classList.toggle('is-muted', dimmed)
      Object.assign(item, { track: t, index, selected, dimmed })
      if (list.children[index] !== item.row) list.insertBefore(item.row, list.children[index] ?? guide)
    })
    for (const [id, item] of rows)
      if (!live.has(id)) {
        item.row.remove()
        rows.delete(id)
      }
    selectRange(next.range)
    // The selection and playhead are overlays. Only the notes, their grid
    // and the track colour contribute to a lane's pixels.
    paintRows(changed, gridChanged)
    updateControl(range, { hidden: !next.loop })
    if (next.loop) {
      range.style.left = (100 * next.loop.startTick) / next.length + '%'
      range.style.width = (100 * (next.loop.endTick - next.loop.startTick)) / next.length + '%'
    }
    if (gridChanged) position(tick)
  }
  function position(value) {
    tick = value
    if (!state) return
    const transform = 'translateX(' + 100 * limit(tick / state.length, 0, 1) + '%)'
    head.style.transform = cursor.style.transform = transform
  }
  function paintRows(changed, gridChanged) {
    if (!changed.length && !gridChanged) return
    // Read the layout once before touching any canvas backing dimensions, and only for
    // a lane without a size. The observer takes the sizes away when the lanes change.
    const sizes = changed.map(row => {
      if (!row.size?.width) row.size = row.canvas.getBoundingClientRect()
      return row.size
    })
    // The ruler and lanes share a grid except for the scrollbar width.
    const grids = new Map()
    const marks = width => {
      if (!grids.has(width)) grids.set(width, state.marks(width))
      return grids.get(width)
    }
    if (gridChanged) paintRuler(marks)
    changed.forEach((row, i) => paintLane(row, sizes[i], marks))
  }
  function repaint() {
    rulerSize = undefined
    for (const row of rows.values()) row.size = undefined
    paintRows([...rows.values()], true)
  }
  // The scrollbar of a longer track list narrows the lanes, but not the ruler.
  const resize = new ResizeObserver(repaint)
  resize.observe(ruler)
  resize.observe(list)
  return {
    list,
    draw,
    selectRange,
    repaint,
    position,
    close() {
      resize.disconnect()
    },
  }
}

// The letter of a key also while the keyboard writes another alphabet.
export function keyName({ key, code }) {
  if (/^[a-z]$/i.test(key)) return key.toLowerCase()
  return /^Key[A-Z]$/.test(code) ? code.at(-1).toLowerCase() : key
}

// Include the last key of the visible range.
export const rollRows = octaves => 12 * octaves + 1

export function pianoRoll(container, palette, actions) {
  const canvas = document.createElement('canvas')
  canvas.tabIndex = 0
  canvas.setAttribute(
    'aria-label',
    '피아노롤. 클릭으로 입력, 빈 곳을 끌거나 Shift+클릭으로 여러 음 선택, 방향키로 이동, Shift와 좌우로 길이, 상하로 옥타브 조절. Page Up과 Page Down으로 구간 이동, 더하기와 빼기로 확대·축소, F로 선택 위치 보기. Enter로 음표 입력 후 진행, R로 쉼표, T로 붙임줄, Q로 격자 맞춤. 아래 Velocity 레인에서 세기를 바꿀 수 있습니다.',
  )
  const head = overlay('ms-roll-head')
  const band = overlay('ms-roll-loop')
  const cursor = overlay('ms-entry-cursor')
  const frame = overlay('ms-roll-frame')
  const zoomKeys = button('건반 +', '건반 확대 (Z)', () => actions.zoomKeys())
  zoomKeys.className = 'ms-key-zoom'
  cursor.hidden = frame.hidden = band.hidden = true
  container.append(canvas, cursor, frame, head, band, zoomKeys)
  const readout = rollReadout(container, pitchName, drumNames, actions.inspect)
  let state,
    drag,
    windowNotes,
    // Where the notes are painted, for the playhead that moves over them.
    painted,
    tick = 0
  function metrics(rect = canvas.getBoundingClientRect()) {
    const gutter = state?.drum ? 100 : 62
    const ruler = rect.width <= PHONE_WIDTH ? TOUCH_RULER : RULER
    const bottom = rect.height - VELOCITY
    return {
      rect,
      gutter,
      ruler,
      bottom,
      beat: (rect.width - gutter) / (state?.beats ?? 16),
      row: (bottom - ruler) / rollRows(state.octaves),
    }
  }
  // Include sustained notes that began before the visible beats. The
  // velocity rail also needs attacks of zero length at the left edge.
  function inWindow(note) {
    return note.tick < state.first + state.beats * state.ppq &&
      (note.tick >= state.first || note.tick + note.duration > state.first)
  }
  function visibleNotes() {
    return windowNotes ??= noteCandidates(state.notes, state.first, state.first + state.beats * state.ppq).filter(inWindow)
  }
  // Rows can be lower than the letters. A name that has no room is left out, and
  // the drums that play on this page are named first.
  function nameDrums(ctx, colors, ruler, row) {
    const played = new Set(visibleNotes().map(n => n.pitch)), written = []
    const order = pitch => played.has(pitch) ? 0 : drumNames.has(pitch) ? 1 : 2
    const pitches = Array.from({ length: rollRows(state.octaves) }, (_, r) => state.high - r)
    for (const pitch of pitches.sort((a, b) => order(a) - order(b))) {
      const y = ruler + (state.high - pitch + 0.72) * row, name = drumNames.get(pitch)
      if (y - LETTERS < ruler - 2 || written.some(other => Math.abs(other - y) < LETTERS)) continue
      written.push(y)
      ctx.fillStyle = name ? colors.ink : colors.muted
      ctx.fillText(pitch + (name ? '  ' + name : ''), 6, y)
    }
  }
  function redraw() {
    if (!state || container.hidden) return
    // An edit just wrote the surrounding controls. Reuse the painted size
    // until resize, but always measure the pointer against its live box.
    const result = paint(canvas, painted)
    if (!result) return
    const { ctx, width, height } = result,
      { gutter, ruler, bottom, beat, row } = metrics({ width, height })
    if (row <= 0 || beat <= 0) return
    // Resizing the backing store resets the drawing context. Otherwise
    // setting the same font again can force style calculation in a drag.
    if (!painted || result.resized) ctx.font = canvasFont
    // The overlays and the button follow the painted ruler.
    if (painted?.ruler !== ruler) container.style.setProperty('--ms-ruler', ruler + 'px')
    painted = { gutter, beat, ruler, width, height }
    const { ppq, first, high, picked, step, trackIndex } = state
    // A group can move onto the page from either side. Keep the original
    // stacking order even when its members started outside the window.
    const notes = drag?.change
      ? drag.window.map(n => picked.has(n.id) ? drag.change(n) : n)
      : visibleNotes()
    const colors = palette()
    const color = colors.tracks[trackIndex % colors.tracks.length]
    ctx.fillStyle = colors.page
    ctx.fillRect(0, 0, width, height)
    ctx.fillStyle = colors.panel
    ctx.fillRect(0, 0, width, ruler)
    const rows = rollRows(state.octaves)
    for (let r = 0; r < rows; r++) {
      const pitch = high - r,
        y = ruler + r * row,
        isBlack = blackKey(pitch)
      ctx.fillStyle = isBlack ? colors.panel : colors.surface
      ctx.fillRect(gutter, y, width - gutter, row)
      ctx.fillStyle = pitch % 12 === 0 ? colors.beat : colors.grid
      ctx.fillRect(gutter, y, width - gutter, 1)
      if (state.drum) {
        ctx.fillStyle = colors.raised
        ctx.fillRect(0, y, gutter, row - 1)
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
    if (state.drum) nameDrums(ctx, colors, ruler, row)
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
      ctx.fillRect(Math.round(gutter + ((t - first) / ppq) * beat), ruler, 1, height - ruler)
    }
    // Dotted grids can cross beat and bar lines. Keep the meter ruler independent.
    for (let t = first; t <= last;) {
      const pos = state.meter(t), boundary = t === pos.barStart
      const x = Math.round(gutter + ((t - first) / ppq) * beat)
      // Panning and zooming can put the left edge between two beats.
      if ((t - pos.meterStart) % pos.beatTicks === 0) {
        ctx.fillStyle = boundary ? colors.bar : colors.beat
        ctx.fillRect(x, ruler, 1, height - ruler)
        if (boundary || beat >= 65) {
          ctx.fillStyle = boundary ? colors.ink : colors.muted
          ctx.fillText(boundary ? String(pos.bar) : pos.label, x + 4, Math.floor(ruler / 2) + 4)
        }
      }
      const minTicks = (4 / beat) * ppq
      const spacing = pos.beatTicks >= minTicks ? pos.beatTicks
        : pos.barTicks * Math.max(1, Math.ceil(minTicks / pos.barTicks))
      const next = Math.min(pos.nextMeter, pos.meterStart + (Math.floor((t - pos.meterStart) / spacing) + 1) * spacing)
      if (!(next > t)) break
      t = next
    }
    const at = state.entry
    updateControl(cursor, { hidden: !at || at.tick < first || at.tick >= last || at.pitch > high || at.pitch <= high - rows })
    if (!cursor.hidden) {
      Object.assign(cursor.style, {
        left: gutter + ((at.tick - first) / ppq) * beat + 'px',
        top: ruler + (high - at.pitch) * row + 'px',
        width: Math.max(3, (step / ppq) * beat) + 'px',
        height: row + 'px',
      })
    }
    ctx.fillStyle = colors.bar
    ctx.fillRect(0, bottom, width, 1)
    ctx.save()
    ctx.beginPath()
    ctx.rect(gutter, ruler, width - gutter, bottom - ruler)
    ctx.clip()
    for (const n of notes) {
      if (
        n.tick + n.duration <= first ||
        n.tick >= first + state.beats * ppq ||
        n.pitch > high ||
        n.pitch <= high - rows
      )
        continue
      const x = gutter + ((n.tick - first) / ppq) * beat,
        y = ruler + (high - n.pitch) * row,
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
    // The bars of picked notes lie on top, where the pointer finds them first.
    for (const onTop of [false, true]) {
      ctx.fillStyle = onTop ? colors.ink : color
      for (const n of notes) {
        if (picked.has(n.id) !== onTop || !hasBar(n)) continue
        const x = barMiddle(n.tick, { gutter, beat }), y = barTop(n.velocity, height, bottom)
        ctx.fillRect(x - 1, y, 2, height - BAR_FOOT - y)
        ctx.fillRect(x - HANDLE_WIDTH / 2, y - HANDLE_HEIGHT / 2, HANDLE_WIDTH, HANDLE_HEIGHT)
      }
    }
    position(tick)
    drawLoop()
  }
  // A ruler click seeks. A drag chooses two grid boundaries without
  // seeking or changing the active loop until the pointer is released.
  function rulerRange(from, to) {
    const snap = time => limit(Math.round(time / state.step) * state.step, 0, state.maxTick)
    const startTick = snap(Math.min(from, to)), endTick = snap(Math.max(from, to))
    return startTick < endTick ? { startTick, endTick } : null
  }
  function drawLoop() {
    const loop = drag?.kind === 'loop' && drag.moved ? drag.preview : state.loop
    const end = state.first + state.beats * state.ppq
    updateControl(band, { hidden: !painted || !loop || loop.endTick <= state.first || loop.startTick >= end })
    if (band.hidden) return
    const startTick = Math.max(loop.startTick, state.first)
    const width = Math.min(end, loop.endTick) - startTick
    band.style.left = painted.gutter + (startTick - state.first) / state.ppq * painted.beat + 'px'
    band.style.width = width / state.ppq * painted.beat + 'px'
  }
  function point(event, grid) {
    return pointAt(event.clientX - grid.rect.left, event.clientY - grid.rect.top, grid)
  }
  function pointAt(x, y, { rect, gutter, ruler, beat, row, bottom }) {
    return {
      time: state.first + Math.max(0, (x - gutter) / beat) * state.ppq,
      pitch: state.high - Math.floor((y - ruler) / row),
      x,
      y,
      velocity: limit(Math.round(((rect.height - BAR_FOOT - y) / (rect.height - bottom - BAR_FOOT - BAR_HEAD)) * 127), 1, 127),
    }
  }
  // A bar stands a little to the right of the line its note starts on, on the page that has that line.
  const hasBar = ({ tick }) => tick >= state.first && tick < state.first + state.beats * state.ppq
  const barMiddle = (at, { gutter, beat }) => gutter + ((at - state.first) / state.ppq) * beat + HANDLE_WIDTH / 2
  const barTop = (velocity, height, bottom) => height - BAR_FOOT - (velocity / 127) * (height - bottom - BAR_FOOT - BAR_HEAD)
  const noteAt = p => visibleNotes().findLast(n => n.pitch === p.pitch && n.tick <= p.time && p.time < n.tick + n.duration)
  const inputAt = p => ({
    tick: Math.floor(p.time / state.step) * state.step, pitch: p.pitch, duration: state.step, velocity: 96,
  })
  const showSelection = () => readout.selection(state)
  canvas.onpointerleave = () => {
    if (state && !drag) showSelection()
  }
  // A short note is all middle: it is moved, not stretched.
  function atEnd(note, p, grid) {
    const pixels = ticks => (ticks / state.ppq) * grid.beat
    return pixels(note.duration) >= 3 * NOTE_END && pixels(note.tick + note.duration - p.time) <= NOTE_END
  }
  // Notes struck together have their bars in one place. The pointer takes a handle
  // it is on, or else any bar near it, and in both cases a picked note first. To
  // pick more notes or let go of one, it takes the nearest, or a picked note where
  // several are as near.
  function velocityAt(p, more, grid) {
    const { rect, bottom } = grid
    const choose = bars => !more && bars.find(({ note }) => state.picked.has(note.id)) || bars[0]
    const near = visibleNotes().filter(hasBar).map(note => ({ note, x: barMiddle(note.tick, grid) - p.x, y: barTop(note.velocity, rect.height, bottom) - p.y }))
      .filter(({ x }) => Math.abs(x) <= BAR_REACH)
      .sort((a, b) => Math.hypot(a.x, a.y) - Math.hypot(b.x, b.y) || state.picked.has(b.note.id) - state.picked.has(a.note.id))
    const under = near.filter(({ x, y }) => Math.abs(x) <= HANDLE_WIDTH / 2 + 1 && Math.abs(y) <= HANDLE_HEIGHT / 2 + 1)
    return (choose(under) ?? choose(near))?.note
  }
  // What a drag does to every picked note, in grid steps, keys and velocity.
  function effect({ kind, time, y, note }, p, grid) {
    const ticks = Math.round((p.time - time) / state.step) * state.step
    if (kind === 'velocity') return { velocity: p.velocity - note.velocity }
    return kind === 'length' ? { duration: ticks } : { tick: ticks, pitch: Math.round((y - p.y) / grid.row) }
  }
  // A frame ends at the edges of the notes on view, so it picks only what it shows.
  function onView({ x, y }, grid) {
    const { rect, gutter, ruler, bottom } = grid
    return pointAt(limit(x, gutter, rect.width), limit(y, ruler, bottom - 1), grid)
  }
  function framed(from, to) {
    const [start, end] = [from.time, to.time].sort((a, b) => a - b), [low, high] = [from.pitch, to.pitch].sort((a, b) => a - b)
    return visibleNotes().filter(n => n.tick < end && n.tick + n.duration > start && n.pitch >= low && n.pitch <= high).map(n => n.id)
  }
  canvas.onpointerdown = (e) => {
    // Another finger leaves the drag alone.
    if (!state || e.button !== 0 || isMenuPress(e) || drag && drag.id !== e.pointerId) return
    const grid = metrics(), p = point(e, grid), { gutter, ruler, bottom } = grid
    canvas.focus({ preventScroll: true })
    if (p.x < gutter) {
      if (p.y >= ruler && p.y < bottom) actions.key(p.pitch)
      return
    }
    if (p.y < ruler) {
      drag = { ...p, kind: 'loop', rect: grid.rect, id: e.pointerId }
      canvas.setPointerCapture(e.pointerId)
      return
    }
    const more = e.shiftKey || e.ctrlKey || e.metaKey, picked = [...state.picked]
    const strength = p.y >= bottom, note = strength ? velocityAt(p, more, grid) : noteAt(p)
    if (strength && !note) return
    if (note && more) {
      const others = picked.filter(id => id !== note.id)
      actions.pick(others.length < picked.length ? others : [...others, note.id], others.length === picked.length)
      return
    }
    // A picked note takes the others along, and any other note is picked alone.
    if (note) actions.pick(state.picked.has(note.id) ? [...picked.filter(id => id !== note.id), note.id] : [note.id], !strength)
    const kind = !note ? 'frame' : strength ? 'velocity' : atEnd(note, p, grid) ? 'length' : 'note'
    drag = { ...p, rect: grid.rect, note, more, kind, id: e.pointerId }
    showSelection()
    canvas.setPointerCapture(e.pointerId)
  }
  canvas.onpointermove = (e) => {
    if (!state || drag && drag.id !== e.pointerId) return
    const grid = metrics(), p = point(e, grid)
    if (drag && changedBox(grid.rect)) {
      if (recordMotion(e)) interrupt(true, 'layout')
      return
    }
    if (!drag) {
      if (p.x >= grid.gutter && p.y < grid.ruler) {
        if (canvas.style.cursor !== 'crosshair') canvas.style.cursor = 'crosshair'
        readout.loop(state, state.loop, false)
        return
      }
      const inside = p.y >= grid.ruler && p.y < grid.bottom && p.x >= grid.gutter
      const note = inside && noteAt(p)
      const cursor = !state.writable || !note ? '' : atEnd(note, p, grid) ? 'ew-resize' : 'grab'
      if (canvas.style.cursor !== cursor) canvas.style.cursor = cursor
      if (inside && !state.lead) readout.point(state, note, note ? null : inputAt(p))
      else showSelection()
      return
    }
    if (!recordMotion(e)) return
    if (drag.kind === 'loop') {
      const next = rulerRange(drag.time, onView(p, grid).time)
      if (drag.preview !== undefined && next?.startTick === drag.preview?.startTick && next?.endTick === drag.preview?.endTick) return
      drag.preview = next
      drawLoop()
      readout.loop(state, next, true)
    } else if (drag.kind === 'frame') {
      const { x, y } = onView(p, grid)
      Object.assign(frame.style, { left: Math.min(drag.x, x) + 'px', top: Math.min(drag.y, y) + 'px',
        width: Math.abs(drag.x - x) + 'px', height: Math.abs(drag.y - y) + 'px' })
      frame.hidden = false
    } else if (state.writable) {
      const current = drag, next = effect(drag, p, grid), last = drag.delta
      // Movement within a grid cell leaves the same pixels on the roll.
      if (last && last.tick === next.tick && last.pitch === next.pitch &&
          last.velocity === next.velocity && last.duration === next.duration) return
      current.delta = next
      if (current.frame !== undefined) return
      current.frame = requestAnimationFrame(() => {
        current.frame = undefined
        if (drag !== current || !state.writable) return
        current.window ??= state.picked.size === 1 ? visibleNotes()
          : state.notes.filter(n => inWindow(n) || state.picked.has(n.id))
        current.chosen ??= notesFor(state.notes, state.picked)
        current.change = shifted(current.chosen, current.delta, state.step)
        redraw()
        readout.preview(state, current.kind, current.change(current.note))
      })
    }
  }
  function endDrag(restore = true) {
    const ended = drag
    drag = undefined
    if (ended?.frame !== undefined) cancelAnimationFrame(ended.frame)
    if (!frame.hidden) frame.hidden = true
    if (ended?.kind === 'loop') {
      drawLoop()
      showSelection()
    }
    // A drop paints the new selection synchronously. Writing the old
    // coordinates first can force layout at the next canvas text draw.
    if (ended?.change && restore) {
      redraw()
      showSelection()
    }
    return ended
  }
  function changedBox(rect) {
    return drag.rect.width !== rect.width || drag.rect.height !== rect.height ||
      drag.rect.left !== rect.left || drag.rect.top !== rect.top
  }
  function recordMotion(event) {
    drag.moved ||= movedPointer(drag.x, drag.y, event.clientX - drag.rect.left, event.clientY - drag.rect.top)
    return drag.moved
  }
  function interrupt(restore = true, reason) {
    const interrupted = endDrag(restore)
    if (canvas.hasPointerCapture?.(interrupted.id)) canvas.releasePointerCapture(interrupted.id)
    if (interrupted.moved) actions.interrupted(reason)
  }
  canvas.onpointerup = (e) => {
    if (!drag || drag.id !== e.pointerId || !state) return
    const grid = metrics()
    // A message can change the available space between press and release.
    // A stationary click still belongs to the key where the press landed.
    const moved = recordMotion(e), changed = changedBox(grid.rect)
    if (container.hidden || !grid.rect.width || !grid.rect.height || changed && moved) return interrupt(true, 'layout')
    const p = changed ? drag : point(e, grid), start = endDrag(false)
    if (start.kind === 'loop') {
      if (!moved) actions.seek(Math.round(start.time))
      else actions.loop(rulerRange(start.time, onView(p, grid).time))
      return
    }
    if (start.kind === 'frame') {
      const picked = [...state.picked]
      if (moved) actions.pick([...new Set([...(start.more ? picked : []), ...framed(start, onView(p, grid))])], false)
      // Release the selection before a second click can write a new note.
      else if (picked.length && !start.more) actions.pick([], false)
      else if (!start.more) actions.add(inputAt(start))
      return
    }
    // A click is for the one note under it, and in the velocity lane sets it.
    if (!moved && state.picked.size > 1) actions.pick([start.note.id], false)
    if (moved || start.kind === 'velocity') {
      const before = state
      actions.change(effect(start, p, grid), moved || p.velocity !== start.velocity)
      // An accepted edit already painted the new state. Restore a preview
      // when the edit was refused or the pointer returned to its origin.
      if (start.change && state === before) {
        redraw()
        showSelection()
      }
    }
  }
  canvas.onpointercancel = canvas.onlostpointercapture = (e) => {
    if (drag?.id === e.pointerId) endDrag()
  }
  // A finger that rests on the roll asks for the menu while it is still down.
  canvas.oncontextmenu = e => {
    if (!state) return
    endDrag()
    if (isMenuKey(e)) return actions.menu(e)
    const grid = metrics(), p = point(e, grid)
    if (p.x < grid.gutter) return
    const strength = p.y >= grid.bottom, note = p.y < grid.ruler ? undefined : strength ? velocityAt(p, false, grid) : noteAt(p)
    actions.menu(e, note ? { ids: [note.id] } : p.y < grid.ruler || strength ? { tick: p.time } : inputAt(p))
  }
  // Ordinary scroll and browser zoom belong to the surrounding page.
  // A trackpad can deliver many small deltas for a single zoom step.
  const zoomStepPixels = 60
  let zoomPixels = 0, panTicks = 0
  canvas.onwheel = e => {
    if (!state || drag || e.defaultPrevented || e.ctrlKey || e.metaKey || e.altKey === e.shiftKey) return
    const delta = e.deltaY || e.deltaX
    const grid = metrics()
    if (!delta || grid.beat <= 0) return
    e.preventDefault()
    if (e.shiftKey) {
      zoomPixels = 0
      const beats = e.deltaMode === 2 ? delta * state.beats : e.deltaMode === 1 ? delta : delta / grid.beat
      // At low PPQ a trackpad event can be a fraction of one tick.
      const next = panTicks + beats * state.ppq
      const whole = Math.trunc(next)
      panTicks = state.first + next <= 0 ? 0 : next - whole
      if (whole) actions.pan(whole / state.ppq)
    } else {
      if (Math.sign(zoomPixels) !== Math.sign(delta)) zoomPixels = 0
      zoomPixels += delta
      if (e.deltaMode === 0 && Math.abs(zoomPixels) < zoomStepPixels) return
      zoomPixels = 0
      const x = e.clientX - grid.rect.left - grid.gutter
      actions.zoom(Math.sign(delta), limit(x / (grid.beat * state.beats), 0, 1))
    }
  }
  canvas.onkeydown = (e) => {
    if (!state || e.altKey || e.isComposing || e.defaultPrevented) return
    const name = keyName(e)
    if (e.ctrlKey || e.metaKey) {
      const action = !e.shiftKey && { a: actions.pickAll, c: actions.copy, x: actions.cut, v: actions.paste, d: actions.repeat }[name]
      if (action) {
        e.preventDefault()
        // Holding the key down must not go on from the notes that were cut to the next ones.
        if (name !== 'x' || !e.repeat) action()
      }
      return
    }
    const axis = e.shiftKey && state.picked.size ? 'duration' : 'tick'
    const moves = {
      ArrowLeft: { [axis]: -state.step },
      ArrowRight: { [axis]: state.step },
      ArrowUp: { pitch: e.shiftKey ? 12 : 1 },
      ArrowDown: { pitch: e.shiftKey ? -12 : -1 },
    }
    const action = moves[name] ? () => actions.move(moves[name])
      : { Enter: actions.enter, r: actions.rest, t: actions.tie, q: actions.quantize, Delete: actions.remove, Backspace: actions.remove,
        PageUp: () => actions.page(-1), PageDown: () => actions.page(1), f: actions.reveal,
        z: () => { if (!e.repeat) actions.zoomKeys() },
        '+': () => actions.zoom(-1), '=': () => actions.zoom(-1), '-': () => actions.zoom(1),
        Escape: () => {
          const pending = endDrag()
          if (!pending?.moved && pending?.kind !== 'loop') actions.pick([], false)
        } }[name]
    if (action) {
      e.preventDefault()
      action()
    }
  }
  function position(value) {
    tick = value
    if (!painted || container.hidden) return
    const { beat, gutter } = painted
    const hidden = tick < state.first || tick >= state.first + state.beats * state.ppq
    if (head.hidden !== hidden) head.hidden = hidden
    if (!hidden) head.style.transform = 'translateX(' + (gutter + ((tick - state.first) / state.ppq) * beat) + 'px)'
  }
  const observer = new ResizeObserver(() => {
    painted = undefined
    redraw()
  })
  observer.observe(canvas)
  return {
    repaint: redraw,
    focus: () => canvas.focus({ preventScroll: true }),
    beats: () => state?.beats,
    repeat(loop) {
      if (!state) return
      if (drag?.kind === 'loop') interrupt(false)
      state = { ...state, loop }
      drawLoop()
      if (!drag && !container.hidden) showSelection()
    },
    reveal: readout.reveal,
    viewport(first, high, beats, octaves = state?.octaves) {
      if (state) this.draw({ ...state, first, high, beats, octaves })
    },
    draw(next) {
      const newWindow = !state || next.notes !== state.notes || next.first !== state.first ||
        next.beats !== state.beats || next.ppq !== state.ppq
      if (newWindow) windowNotes = undefined
      if (next.notes !== state?.notes || next.ppq !== state?.ppq || next.beats !== state?.beats) panTicks = 0
      if (drag && (newWindow || next.step !== state.step || next.high !== state.high || next.octaves !== state.octaves ||
          drag.kind === 'loop' && (next.maxTick !== state.maxTick || next.loop !== state.loop) ||
          next.drum !== state.drum || next.writable !== state.writable || next.picked.size !== state.picked.size ||
          [...state.picked].some(id => !next.picked.has(id)))) interrupt(false)
      if (next.octaves !== state?.octaves) {
        const enlarged = next.octaves === 1
        container.classList.toggle('is-enlarged', enlarged)
        updateControl(zoomKeys, { pressed: enlarged })
        writeLabel(zoomKeys, enlarged ? '건반 −' : '건반 +')
      }
      state = next
      redraw()
      if (!container.hidden) {
        if (drag?.kind === 'loop' && drag.moved) readout.loop(state, drag.preview, true)
        else if (drag?.change) readout.preview(state, drag.kind, drag.change(drag.note))
        else showSelection()
      }
    },
    position,
    dragging: () => drag !== undefined,
    close() {
      if (drag?.frame !== undefined) cancelAnimationFrame(drag.frame)
      drag = undefined
      readout.close()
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
