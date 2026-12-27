import { beforeBeat, beatSpan, isBeatRange } from './gp-beat-selection.mjs'
import { findSymbol, sameBeat, sameVoice, scoreGesture, stringCursor, symbolAddress as at } from './gp-gesture.mjs'
import { ticksPerQuarter } from '../score-performance.mjs'
import { beatPositions } from './gp-playhead.mjs'

// Bounds are in page coordinates. Each SVG paints at its own origin, and
// stacking integer-sized fragments drops the page inset and fractional rows.
export function drawWrittenScore(host, render, score, track, profile, visit, view) {
  const origins = []
  const bars = render(host, score, track, profile, visit, (x, y) => origins.push({ x, y }), view)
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

export function previewSurface(host, render, select, { mode, moveString, string, plan }) {
  let bars, beats, selectBar, selectSymbol, sounding, playing, position, current, profile, width
  let markers = [], showString, targetString, activeStaff, view
  let playhead, beatPosition, time, timeline
  function tabBox(pos, line) {
    if (!line) return
    for (const item of beats) {
      if (!sameBeat(at(item), pos)) continue
      const box = stringCursor(item, profile, line)
      if (box) return box
    }
  }
  function highlight(pos, follow = false) {
    position = pos
    const measure = bars.get(pos.bar)
    // A slash can precede the standard staff at the same address. Prefer
    // a staff displaying the chord, including the actual selected head.
    let beat, head
    for (const item of beats) {
      if (!sameBeat(at(item), pos)) continue
      beat ??= item
      if (pos.note === -1 || !item.beat.notes.length) break
      const candidate = item.notes?.find(n => n.note.index === pos.note)
      if (!candidate) continue
      if (!head || item.notes.length > beat.notes.length) {
        beat = item
        head = candidate
      }
      if (item.notes.length === item.beat.notes.length) break
    }
    const line = tabBox(pos, string())
    const symbol = head?.noteHeadBounds ?? beat?.visualBounds
    selectSymbol(line && (pos.note === -1 || !head || profile === 'tab') ? line : symbol)
    showString(head && profile !== 'tab' ? line : null)
    const range = isBeatRange(pos)
    selectBar(range ? null : measure)
    activeStaff(view.tracks.length > 1 && beat?.barBounds?.visualBounds)
    let slot = 0
    function mark(box) {
      const paint = markers[slot++] ??= marker(host, 'ms-gp-range-bar')
      paint(box)
    }
    if (range) {
      const { start, end } = beatSpan(pos)
      for (const item of beats) {
        const here = at(item)
        if (sameVoice(here, pos) && !beforeBeat(here, start) && !beforeBeat(end, here))
          mark(item.realBounds)
      }
    } else {
      const first = Math.min(pos.anchor, pos.bar), last = Math.max(pos.anchor, pos.bar)
      for (let bar = first; bar <= last; bar++) if (bar !== pos.bar) mark(bars.get(bar))
    }
    while (slot < markers.length) markers[slot++]()
    if (follow) reveal(range || view.guided || view.tracks.length > 1 ? symbol ?? measure : measure)
  }
  function reveal(box) {
    if (!box) return
    if (box.y < host.scrollTop || box.y + box.h > host.scrollTop + host.clientHeight)
      host.scrollTop = Math.max(0, box.y - 20)
    if (box.x < host.scrollLeft || box.x + box.w > host.scrollLeft + host.clientWidth)
      host.scrollLeft = Math.max(0, box.x - 20)
  }
  function paint(score, pos, choice) {
    gesture.cancel()
    width = host.clientWidth
    current = score
    profile = choice
    const points = []
    view = plan(pos, profile)
    bars = drawWrittenScore(host, render, view.score, pos.track, profile, bounds => points.push(bounds), view)
    beats = points
    beatPosition = beatPositions(beats)
    markers = []
    selectBar = marker(host, 'ms-gp-selected-bar')
    activeStaff = marker(host, 'ms-gp-active-staff')
    showString = marker(host, 'ms-gp-string')
    targetString = marker(host, 'ms-gp-string is-target')
    targetString(null)
    selectSymbol = marker(host, 'ms-gp-selected-note')
    sounding = marker(host, 'ms-gp-playing')
    playhead = marker(host, 'ms-gp-playhead')
    highlight(pos)
    play(playing, time, timeline, true)
  }
  function play(index, tick, lookup, repaint = false) {
    if (!bars) return
    const moved = index !== playing
    playing = index
    time = tick
    timeline = lookup
    const box = bars.get(index)
    const line = beatPosition(view.cursor, box, index, position.track, tick, lookup)
    playhead(line)
    if (!moved && !repaint) return
    sounding(view.cursor === 'none' ? null : box)
    if (view.follow && box) {
      const active = beats.find(item => {
        const here = at(item)
        return here.bar === index && here.track === position.track && here.staff === position.staff
      })
      reveal(active?.barBounds?.visualBounds ?? box)
    }
  }
  function hit(e) {
    if (!bars) return
    const rect = host.getBoundingClientRect()
    return findSymbol(beats, bars,
      e.clientX - rect.left - host.clientLeft + host.scrollLeft,
      e.clientY - rect.top - host.clientTop + host.scrollTop, profile, position.voice)
  }
  const gesture = scoreGesture(host, {
    hit, position: () => position, select, mode, moveString, lastBar: () => current.masterBars.length - 1,
    hover: p => targetString(p ? tabBox(p, p.inputString) : null),
  })
  const repaint = () => { if (current && position && host.isConnected) paint(current, position, profile) }
  // Moving the horizontal divider changes the viewport height. The line
  // breaks and hit boxes depend on width only.
  const observer = new ResizeObserver(() => {
    if (host.clientWidth !== width) repaint()
  })
  observer.observe(host)
  function destroy() {
    observer.disconnect()
    gesture.destroy()
  }
  return { highlight, paint, play, repaint, destroy }
}
