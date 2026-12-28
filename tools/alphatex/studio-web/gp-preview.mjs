import { beforeBeat, beatSpan, isBeatRange } from './gp-beat-selection.mjs'
import { findSymbol, sameBeat, sameVoice, scoreGesture, stringCursor, symbolAddress as at } from './gp-gesture.mjs'
import { ticksPerQuarter } from '../score-performance.mjs'
import { beatPositions } from './gp-playhead.mjs'
import { watchScoreWidth } from './score-width.mjs'
import { expandRestGroups, groupsEnabled, hasRestCues, restGeometry, restHit } from './gp-rest-groups.mjs'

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

// The main source viewer also seeks by written measure. A saved rest group
// supplies just one box, even when the selection spans several occurrences.
export function drawOriginalPart(host, bridge, score, track, profile) {
  const draw = part => drawWrittenScore(host, bridge.drawScore, part, track, profile)
  if (!groupsEnabled(score, [track])) return draw(score)
  if (hasRestCues([score.tracks[track]], 0, score.masterBars.length)) {
    const engine = bridge.notationEngine, converter = engine.model.JsonConverter
    const copy = converter.jsObjectToScore(converter.scoreToJsObject(score), new engine.Settings())
    expandRestGroups(copy)
    return draw(copy)
  }
  const bars = draw(score)
  restGeometry(bars, score, [track])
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
    if (node.hidden !== !box) node.hidden = !box
    if (box) Object.assign(node.style, { left: box.x + 'px', top: box.y + 'px',
      width: box.w + 'px', height: box.h + 'px' })
  }
}

// A system can include both hands, several tracks, and two renderings of
// one chord. Keep all of those candidates together at their written bar.
// Include ledger-line note heads outside the staff in the hit area.
function indexBounds(points) {
  const groups = new Map()
  for (const item of points) {
    const bar = item.beat.voice.bar.index
    if (!groups.has(bar)) groups.set(bar, { items: [], left: Infinity, top: Infinity, right: -Infinity, bottom: -Infinity })
    const group = groups.get(bar)
    group.items.push(item)
    include(group, item.realBounds)
    include(group, item.visualBounds)
    for (const head of item.notes ?? []) include(group, head.noteHeadBounds)
  }
  function include(group, box) {
    if (!box) return
    group.left = Math.min(group.left, box.x)
    group.top = Math.min(group.top, box.y)
    group.right = Math.max(group.right, box.x + box.w)
    group.bottom = Math.max(group.bottom, box.y + box.h)
  }
  return {
    at: bar => groups.get(bar)?.items ?? [],
    near(x, y) {
      const result = []
      for (const group of groups.values())
        if (x >= group.left && x <= group.right && y >= group.top && y <= group.bottom)
          result.push(...group.items)
      return result
    },
  }
}

function nearest(offset, viewport, start, size) {
  const end = start + size
  if (!viewport || start <= offset && end >= offset + viewport) return offset
  if (start < offset) return Math.max(0, start)
  return Math.min(start, Math.max(offset, end - viewport))
}

export function previewSurface(host, render, select, { mode, moveString, string, plan, clear, begin }) {
  let bars, beats, selectBar, selectSymbol, sounding, playing, position, current, profile, width
  let markers = [], visible = 0, showString, targetString, activeStaff, view, restGroups
  let playhead, beatPosition, time, timeline
  let browsing = false, left = host.scrollLeft, top = host.scrollTop
  // A manual scroll (including a scrollbar drag) suspends automatic
  // following for this playback. The cursor still advances on the page.
  function scrolled() {
    if (playing !== undefined && (host.scrollLeft !== left || host.scrollTop !== top)) browsing = true
  }
  host.addEventListener('scroll', scrolled)
  function rememberScroll() {
    left = host.scrollLeft
    top = host.scrollTop
  }
  function tabBox(pos, line) {
    if (!line) return
    for (const item of beats.at(pos.bar)) {
      if (!sameBeat(at(item), pos)) continue
      const box = stringCursor(item, profile, line)
      if (box) return box
    }
  }
  function viewport() {
    return { x: host.scrollLeft, y: host.scrollTop, width: host.clientWidth, height: host.clientHeight }
  }
  function highlight(pos, follow = false, area) {
    position = pos
    draw(pos, follow, string(), area)
  }
  function draw(pos, follow, inputString, area) {
    if (pos.selected === false) {
      for (const hide of [selectBar, selectSymbol, activeStaff, showString, targetString]) hide(null)
      while (visible) markers[--visible]()
      return
    }
    const measure = bars.get(pos.bar)
    // A slash can precede the standard staff at the same address. Prefer
    // a staff displaying the chord, including the actual selected head.
    let beat, head
    for (const item of beats.at(pos.bar)) {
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
    const line = tabBox(pos, inputString)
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
      for (let bar = start.bar; bar <= end.bar; bar++) {
        if (bars.get(bar)?.grouped) mark(bars.get(bar))
        else for (const item of beats.at(bar)) {
          const here = at(item)
          if (sameVoice(here, pos) && !beforeBeat(here, start) && !beforeBeat(end, here))
            mark(item.realBounds)
        }
      }
    } else {
      const first = Math.min(pos.anchor, pos.bar), last = Math.max(pos.anchor, pos.bar)
      for (let bar = first; bar <= last; bar++) if (bar !== pos.bar) mark(bars.get(bar))
    }
    while (visible > slot) markers[--visible]()
    visible = slot
    if (follow) reveal(line && (pos.note === -1 || profile === 'tab') ? line : symbol ?? measure, area)
  }
  function reveal(box, area) {
    if (!box) return
    area ??= viewport()
    const y = nearest(area.y, area.height, box.y, box.h)
    const x = nearest(area.x, area.width, box.x, box.w)
    if (x === area.x && y === area.y) {
      left = x
      top = y
      return
    }
    if (y !== area.y) host.scrollTop = y
    if (x !== area.x) host.scrollLeft = x
    rememberScroll()
  }
  function paint(score, pos, choice, follow = false) {
    gesture.cancel()
    const { scrollLeft, scrollTop } = host
    width = host.clientWidth
    current = score
    profile = choice
    const points = []
    view = plan(pos, profile)
    bars = drawWrittenScore(host, render, view.score, pos.track, profile, bounds => points.push(bounds), view)
    restGroups = view.groupedRests ? restGeometry(bars, view.score, view.tracks) : []
    beats = indexBounds(points)
    view.decorate?.(host, bars, points)
    beatPosition = beatPositions(points)
    markers = []
    visible = 0
    selectBar = marker(host, 'ms-gp-selected-bar')
    activeStaff = marker(host, 'ms-gp-active-staff')
    showString = marker(host, 'ms-gp-string')
    targetString = marker(host, 'ms-gp-string is-target')
    targetString(null)
    selectSymbol = marker(host, 'ms-gp-selected-note')
    sounding = marker(host, 'ms-gp-playing')
    playhead = marker(host, 'ms-gp-playhead')
    host.scrollLeft = scrollLeft
    host.scrollTop = scrollTop
    rememberScroll()
    highlight(pos, follow)
    play(playing, time, timeline, true)
  }
  function show(score, pos, choice, { redraw = false, reveal = true, area } = {}) {
    if (redraw || current !== score || choice !== profile || !view.tracks.includes(pos.track))
      paint(score, pos, choice, reveal)
    else highlight(pos, reveal, area)
  }
  function play(index, tick, lookup, repaint = false) {
    if (!bars) return
    if (index === undefined || playing === undefined) {
      browsing = false
      rememberScroll()
    }
    const moved = index !== playing
    playing = index
    time = tick
    timeline = lookup
    const box = bars.get(index)
    const line = beatPosition(view.cursor, box, index, position.track, tick, lookup)
    playhead(line)
    if (!moved && !repaint) return
    sounding(view.cursor === 'none' ? null : box)
    if (view.follow && !browsing && box && !repaint) {
      const active = beats.at(index).find(item => {
        const here = at(item)
        return here.bar === index && here.track === position.track && here.staff === position.staff
      })
      reveal(active?.barBounds?.visualBounds ?? box)
    }
  }
  function playbackView({ follow, cursor }) {
    if (!view) return
    if (view.follow !== follow) browsing = false
    view = { ...view, follow, cursor }
    play(playing, time, timeline, true)
  }
  function hit(e, dragging) {
    if (!bars) return null
    const rect = host.getBoundingClientRect()
    const left = e.clientX - rect.left - host.clientLeft, top = e.clientY - rect.top - host.clientTop
    if (!dragging && (left < 0 || top < 0 || host.clientWidth && left >= host.clientWidth ||
        host.clientHeight && top >= host.clientHeight)) return null
    const x = left + host.scrollLeft, y = top + host.scrollTop
    return restHit(restGroups, x, y, position) ??
      findSymbol(beats.near(x, y), bars, x, y, profile, position.voice, dragging)
  }
  const gesture = scoreGesture(host, {
    hit, position: () => position, select, mode, moveString, clear, begin, lastBar: () => current.masterBars.length - 1,
    preview: pos => pos ? draw(pos, false, pos.inputString) : highlight(position),
    hover: p => targetString(p ? tabBox(p, p.inputString) : null),
  })
  const repaint = () => { if (current && position && host.isConnected) paint(current, position, profile) }
  const stopWatchingWidth = watchScoreWidth(host, () => width, repaint)
  function destroy() {
    stopWatchingWidth()
    host.removeEventListener('scroll', scrolled)
    gesture.destroy()
  }
  return { viewport, highlight, paint, show, play, playbackView, repaint, cancel: gesture.cancel, destroy }
}
