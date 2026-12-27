import { ticksPerQuarter } from '../score-performance.mjs'

// Bounds are in page coordinates. Each SVG paints at its own origin, and
// stacking integer-sized fragments drops the page inset and fractional rows.
export function drawWrittenScore(host, render, score, track, profile, visit) {
  const origins = []
  const bars = render(host, score, track, profile, visit, (x, y) => origins.push({ x, y }))
  const fragments = host.querySelectorAll(':scope > svg')
  if (origins.length && origins.length !== fragments.length)
    throw new Error('화면에 그린 악보와 선택할 수 있는 단의 수가 다릅니다.')
  for (const [index, origin] of origins.entries()) {
    Object.assign(fragments[index].style, {
      position: 'absolute', top: origin.y + 'px', left: origin.x + 'px',
    })
  }
  return bars
}

// The renderer reports coordinates in score space, independent of scrolling.
// Use its actual note heads first. Chords in two voices can share a beat box.
const sameBeat = (a, b) => a.bar === b.bar && a.staff === b.staff && a.voice === b.voice && a.beat === b.beat
const contains = (box, x, y) => box && x >= box.x && x <= box.x + box.w && y >= box.y && y <= box.y + box.h
const at = bounds => {
  const beat = bounds.beat
  return { staff: beat.voice.bar.staff.index, bar: beat.voice.bar.index, voice: beat.voice.index, beat: beat.index }
}

// A repeated measure has several performance starts but only one written
// location. Use the offset within the occurrence that the player selected.
export function writtenPosition(score, { track = 0, bar = 0, quarters = 0, pitch }) {
  const part = score.tracks[track]
  const where = { track, bar }
  if (!part) return where
  const offset = Math.round(quarters * ticksPerQuarter)
  let closest, start = -Infinity
  for (const staff of part.staves) {
    for (const line of staff.bars[bar]?.voices ?? []) {
      for (const beat of line.beats) {
        if (beat.playbackStart > offset) continue
        const note = beat.notes.find(n => n.realValue === pitch)
        const position = { ...where, staff: staff.index, voice: line.index, beat: beat.index, note: note?.index ?? 0 }
        if (beat.playbackStart === offset && note) return position
        if (beat.playbackStart > start) {
          closest = position
          start = beat.playbackStart
        }
      }
    }
  }
  return closest ?? where
}

export function findSymbol(beats, bars, x, y) {
  for (const item of beats) {
    const note = item.notes?.find(n => contains(n.noteHeadBounds, x, y))
    if (note) return { ...at(item), note: note.note.index }
  }
  const item = beats.find(b => contains(b.realBounds, x, y))
  if (item) return { ...at(item), note: 0 }
  for (const [bar, box] of bars) if (contains(box, x, y)) return { bar, beat: 0, note: 0 }
}

function marker(host, name) {
  const node = document.createElement('span')
  node.className = name
  node.setAttribute('aria-hidden', 'true')
  host.append(node)
  return box => {
    node.hidden = !box
    if (box) Object.assign(node.style, { left: box.x + 'px', top: box.y + 'px',
      width: box.w + 'px', height: box.h + 'px' })
  }
}

export function previewSurface(host, render, select) {
  let bars, beats, selectBar, selectSymbol, sounding, playing, position, current, profile, width
  let markers = [], drag
  function highlight(pos, follow = false) {
    position = pos
    const measure = bars.get(pos.bar)
    const beat = beats.find(item => sameBeat(at(item), pos))
    const head = beat?.notes?.find(n => n.note.index === pos.note)
    selectBar(measure)
    selectSymbol(head?.noteHeadBounds ?? beat?.visualBounds)
    const first = Math.min(pos.anchor ?? pos.bar, pos.bar), last = Math.max(pos.anchor ?? pos.bar, pos.bar)
    let slot = 0
    for (let bar = first; bar <= last; bar++) if (bar !== pos.bar) {
      const mark = markers[slot++] ??= marker(host, 'ms-gp-range-bar')
      mark(bars.get(bar))
    }
    while (slot < markers.length) markers[slot++]()
    if (follow) reveal(measure)
  }
  function reveal(box) {
    if (!box) return
    if (box.y < host.scrollTop || box.y + box.h > host.scrollTop + host.clientHeight)
      host.scrollTop = Math.max(0, box.y - 20)
    if (box.x < host.scrollLeft || box.x + box.w > host.scrollLeft + host.clientWidth)
      host.scrollLeft = Math.max(0, box.x - 20)
  }
  function paint(score, pos, choice) {
    width = host.clientWidth
    current = score
    profile = choice
    const points = []
    bars = drawWrittenScore(host, render, score, pos.track, profile, bounds => points.push(bounds))
    beats = points
    markers = []
    selectBar = marker(host, 'ms-gp-selected-bar')
    selectSymbol = marker(host, 'ms-gp-selected-note')
    sounding = marker(host, 'ms-gp-playing')
    highlight(pos)
    sounding(bars.get(playing))
  }
  function play(index) {
    if (!bars || index === playing) return
    playing = index
    const box = bars.get(index)
    sounding(box)
    reveal(box)
  }
  function hit(e) {
    const rect = host.getBoundingClientRect()
    return findSymbol(beats, bars,
      e.clientX - rect.left - host.clientLeft + host.scrollLeft,
      e.clientY - rect.top - host.clientTop + host.scrollTop)
  }
  host.onpointerdown = e => {
    if (!bars || !e.isPrimary || e.button !== 0 || e.pointerType === 'touch') return
    const start = hit(e)
    if (!start) return
    e.preventDefault()
    host.focus({ preventScroll: true })
    host.setPointerCapture(e.pointerId)
    const anchor = e.shiftKey ? position.anchor ?? position.bar : start.bar
    drag = { id: e.pointerId, anchor, last: start.bar }
    select({ ...start, anchor })
  }
  host.onpointermove = e => {
    if (drag?.id !== e.pointerId) return
    const end = hit(e)
    if (!end || end.bar === drag.last) return
    drag.last = end.bar
    select({ ...end, anchor: drag.anchor })
  }
  host.onpointerup = e => {
    if (drag?.id === e.pointerId) drag = null
    if (bars && e.isPrimary && e.pointerType === 'touch') {
      const selected = hit(e)
      if (selected) select({ ...selected, anchor: selected.bar })
    }
  }
  host.onpointercancel = host.onlostpointercapture = e => {
    if (drag?.id === e.pointerId) drag = null
  }
  // Some browsers dispatch a MouseEvent (without pointerType) even at
  // the end of a drag. Only handle non-pointer activation here.
  host.onclick = e => {
    if (!bars || e.detail || e.pointerType) return
    const selected = hit(e)
    if (selected) select({ ...selected, anchor: e.shiftKey ? position.anchor : selected.bar })
  }
  const repaint = () => { if (current && position && host.isConnected) paint(current, position, profile) }
  // Moving the horizontal divider changes the viewport height. The line
  // breaks and hit boxes depend on width only.
  const observer = new ResizeObserver(() => {
    if (host.clientWidth !== width) repaint()
  })
  observer.observe(host)
  function destroy() {
    observer.disconnect()
    host.onclick = host.onpointerdown = host.onpointermove = host.onpointerup = null
    host.onpointercancel = host.onlostpointercapture = null
  }
  return { highlight, paint, play, repaint, destroy }
}
