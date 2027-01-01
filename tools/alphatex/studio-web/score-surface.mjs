import { noteById, notesFor } from './note-index.mjs'
import { selectBeats, struckBefore } from './note-beats.mjs'
import { atTick, paintScore } from './score-engraving.mjs'
import { watchScoreWidth } from './score-width.mjs'
import { fretAt, scoreLayout, staffSpace, staffY, stringSpace, stringY, tickAt, xAt } from './score-layout.mjs'
import { takeKeys } from './bar-takes.mjs'
import { keyName } from './piano-roll.mjs'
import { drumChannel } from './harmony.mjs'
import { shifted } from './note-edits.mjs'
import { isInsertKey, isMenuKey, isMenuPress } from './context-menu.mjs'

const constrain = (value, low, high) => Math.max(low, Math.min(value, high))
const dragDistance = 5
// Guitar Pro has + for a shorter note and - for a longer one.
const lengthKeys = { '[': 'shorter', ']': 'longer', '.': 'dot', '+': 'shorter', '=': 'shorter', '-': 'longer', _: 'longer' }
const numberShifts = { '+': 1, '-': -1, '[': -12, ']': 12 }
const openString = (instrument, string) => instrument.tuning[string - 1] + instrument.capo
const pitchOn = (instrument, string, fret) => openString(instrument, string) + fret
const firstString = (instrument, pitch) => instrument.tuning.findIndex((_, i) => fretAt(instrument, i + 1, pitch) !== null) + 1
const endOf = note => note.tick + note.duration
const rangeOf = (start, end) => ({ startTick: Math.min(start, end), endTick: Math.max(start, end) + 1 })

export function scorePoint(page, step, x, y) {
  const row = page.rows.find(item => y <= item.bottom) ?? page.rows.at(-1)
  if (!row) return null
  const bar = row.bars.find(item => x < item.right) ?? row.bars.at(-1)
  const time = tickAt(bar, x), { startTick, endTick } = bar
  const snap = constrain(Math.round((time - startTick) / step), 0, Math.ceil((endTick - startTick) / step) - 1)
  const tick = startTick + snap * step
  if (y < row.top + 20 || x < bar.left + bar.signature) return { bar, row, tick: startTick, time, part: 'ruler' }
  if (page.compact) return { bar, row, tick, time, part: page.compact.part }
  if (page.tab && (!page.staff || y >= row.tabTop - stringSpace)) {
    const index = Math.round((constrain(y, row.tabTop, row.tabBottom) - row.tabTop) / stringSpace)
    return { bar, row, tick, time, part: 'tab', string: index + 1 }
  }
  const degree = Math.round((row.bottomLine - y) * 2 / staffSpace)
  return { bar, row, tick, time, part: 'staff', degree, pitch: page.pitchOn(degree, tick) }
}

// An unsnapped performance stays unsnapped during a relative move. Changing
// TAB string keeps the fret, while dragging a staff head follows staff steps.
export function scoreMove(page, state, start, to) {
  const { instrument, step } = state, { note } = start
  const tickDelta = Math.round((to.time - start.time) / step) * step
  let string, pitch = note.pitch
  if (start.part === 'tab' && to.string) {
    const finger = page.fingers.get(note.id)
    if (finger && to.string !== finger.string) {
      string = to.string
      pitch = pitchOn(instrument, string, finger.fret)
    }
  } else if (start.part === 'staff' && to.part === 'staff' && start.degree !== undefined) {
    const change = to.degree - start.degree
    if (change) pitch = page.pitchOn(page.written(note).degree + change, Math.max(0, note.tick + tickDelta))
  }
  const moved = shifted(start.notes, { tick: tickDelta, pitch: pitch - note.pitch }, step)(note)
  return { tick: moved.tick - note.tick, pitch: moved.pitch - note.pitch, ...(string ? { string } : {}) }
}

export function scoreSurface(host, actions, inspector) {
  host.classList.add('ms-score-surface')
  host.tabIndex = 0
  host.setAttribute('role', 'application')
  host.setAttribute('aria-label', '악보 편집')
  const lifetime = new AbortController()
  const on = (name, handler) => host.addEventListener(name, handler, { signal: lifetime.signal })
  let score, page, state, drawing, drag, typed, click, width, activePart, playhead, pointing
  function lead() {
    if (!state.picked.size) return null
    const id = [...state.picked].at(-1)
    return noteById(state.track.notes, id)
  }
  const fingerOf = note => note.string ?? page.fingers.get(note.id)?.string ?? firstString(state.instrument, note.pitch)
  function cursor() {
    const note = lead() ?? state.entry
    if (note) return note
    const pitch = page.clef.drum ? 38 : page.tab ? openString(state.instrument, 1) : page.compact?.keyAt?.(playhead)?.center ?? 60
    return { tick: playhead, pitch }
  }
  function point(event, offset = 0) {
    const rect = host.getBoundingClientRect()
    const x = (event.clientX - rect.left + host.scrollLeft - host.clientLeft) / state.scale + offset
    const y = (event.clientY - rect.top + host.scrollTop - host.clientTop) / state.scale
    const target = scorePoint(page, state.step, x, y)
    if (!target) return null
    const { row } = target
    return { ...target, paperX: x, margin: x < row.left || x > row.bars.at(-1).right || y < row.top || y > row.bottom }
  }
  // To tell a size the browser first lays out all that has changed, and that takes far
  // longer than drawing. One reading serves until the page is scrolled, resized or hidden.
  const documentPane = inspector?.closest('[data-el=document]')
  let view
  const look = () => view?.width ? view : view = {
    left: host.scrollLeft, top: host.scrollTop, width: host.clientWidth, height: host.clientHeight,
    paneHeight: documentPane?.clientHeight,
  }
  // On a phone the controls can stick over the bottom of the paper. A
  // playback tick must not measure the DOM again until the view changes.
  function readableHeight(seen) {
    if (!inspector || inspector.hidden) return seen.height
    if (seen.readable !== undefined) return seen.readable
    const room = inspector.getBoundingClientRect().top - host.getBoundingClientRect().top
    seen.readable = room > 0 ? Math.min(room, seen.height) : seen.height
    return seen.readable
  }
  // A later resize should keep a visible fret in reach, but must not
  // bring back a fret the musician has already scrolled out of sight.
  function trackingNote() {
    return view && inspector && state && !drag && (state.picked.size || state.entry)
  }
  function edgeChanged() {
    if (view) view.readable = undefined
    if (view && !host.hidden && !drag) readableHeight(view)
  }
  function onScroll(event) {
    // A native scroll can arrive after layout but before ResizeObserver.
    // Let the observer read both the new scroll position and the new size
    // together, while it can still compare them with the previous frame.
    if (trackingNote() &&
        (view.height !== host.clientHeight || view.paneHeight !== documentPane?.clientHeight)) return
    if (event.currentTarget === host) syncPaper()
    else {
      edgeChanged()
      if (drag?.pointer) showPages()
    }
  }
  function scrollTo(top) {
    look()
    host.scrollTop = top
    view.top = host.scrollTop
  }
  // Where a note stands on the staff that is worked on.
  const heightOf = (row, note) => state.scale * (page.compact ? row.bottomLine
    : activePart === 'tab' && page.tab ? stringY(row, note && fingerOf(note) || 1)
      : staffY(row, note ? page.written(note).degree : 4))
  function reveal(left, row, note) {
    const { scale } = state, seen = look()
    const height = readableHeight(seen)
    const padding = 20, x = left * scale, top = row.top * scale, bottom = row.bottom * scale
    const aside = x < seen.left + padding ? x - padding
      : x > seen.left + seen.width - padding ? x + padding - seen.width : seen.left
    if (aside !== seen.left) {
      host.scrollLeft = aside
      seen.left = host.scrollLeft
    }
    if (bottom - top <= height) {
      if (top < seen.top || bottom > seen.top + height) scrollTo(top)
    } else {
      // On a short screen the complete system may not fit. Stay on the
      // chosen staff when the player or the insertion point changes rows.
      const y = heightOf(row, note)
      if (y < seen.top + padding || y > seen.top + height - padding) scrollTo(y - height / 2)
    }
  }
  function showHead() {
    const place = atTick(page, playhead)
    drawing.head.style.display = place ? '' : 'none'
    if (!place) return
    const { bar, row } = place, height = String(row.bottom - row.top)
    // The line has a layer of its own, so the score under it is not painted again.
    drawing.head.style.transform = 'translate(' + xAt(bar, playhead) + 'px,' + row.top + 'px)'
    if (drawing.head.getAttribute('y2') !== height) drawing.head.setAttribute('y2', height)
  }
  // The staff or the string that the picked note is on, in any system.
  function lineOf(note) {
    const finger = page.fingers.get(note.id)
    return row => page.compact ? row.bottomLine
      : page.tab && finger && (activePart === 'tab' || !page.staff) ? stringY(row, finger.string)
        : page.staff ? staffY(row, page.written(note).degree) : row.tabTop
  }
  function showLength(until) {
    const note = state.writable && !state.busy && !typed ? lead() : null
    drawing.showLength(note && note.duration > 0 ? { from: note.tick, until: until ?? endOf(note), lineOf: lineOf(note),
      text: until === undefined ? '' : Math.round((until - note.tick) / state.song.ppq * 100) / 100 + '박' } : null)
  }
  // The end follows the grid of its bar and never passes the start of the note.
  function lengthTo(at) {
    const { note } = drag, { bar, time } = at
    // An unsnapped release should survive a purely vertical gesture too.
    if (Math.round(time) === endOf(note)) return endOf(note)
    const end = bar.startTick + Math.round((time - bar.startTick) / state.step) * state.step
    return Math.max(note.tick + Math.min(state.step, note.duration), end)
  }
  // The notes that begin between two places of one bar.
  function swept(from, to) {
    if (from.part === 'ruler' || from.margin || from.shift || from.bar.startTick !== to.bar.startTick) return []
    const start = Math.min(from.time, to.time), end = Math.max(from.time, to.time)
    return state.track.notes.filter(note => note.tick >= from.bar.startTick && note.tick < from.bar.endTick &&
      note.tick >= start && note.tick <= end).sort((a, b) => a.tick - b.tick)
  }
  function visible() {
    const { top, height } = look()
    return score.visible(top / state.scale, (top + height) / state.scale)
  }
  function syncPaper() {
    const before = view
    view = undefined
    showPages()
    // Only the notes moved. The edge belongs to the pane around the paper.
    if (!view || !inspector) return
    if (before && view.height === before.height && view.width === before.width &&
        view.paneHeight === before.paneHeight) view.readable = before.readable
    if (trackingNote()) readableHeight(view)
  }
  function showPages() {
    if (!score || host.hidden) return
    const previous = page
    page = visible()
    // The paper can move under a stationary pointer, even within a
    // system. Read its new coordinates before mounting any new lines.
    const at = drag?.pointer && point(drag.pointer, drag.endOffset)
    if (page !== previous) {
      drawing.viewport(page, state)
      showEntry(typed && !typed.invalid ? typed : state.entry)
      showLength()
      showHead()
    }
    if (at) previewDrag(at, page !== previous)
  }
  function locate(tick) {
    const here = atTick(page, tick)
    if (here) return here
    const elsewhere = score.at(tick)
    return elsewhere && atTick(elsewhere, tick)
  }
  function followTick(tick, note) {
    const place = locate(tick)
    if (place) {
      reveal(xAt(place.bar, tick), place.row, note)
      showPages()
    }
  }
  // The bars on view. A line that is cut off counts only if no line is whole.
  function seen() {
    if (!drawing || host.hidden) return null
    const { top, height } = look(), from = top / state.scale, until = (top + height) / state.scale
    const whole = page.rows.filter(row => row.top >= from && row.bottom <= until)
    const rows = whole.length ? whole : page.rows.filter(row => row.bottom > from && row.top < until)
    return rows.length ? { startTick: rows[0].bars[0].startTick, endTick: rows.at(-1).bars.at(-1).endTick } : null
  }
  function show(tick) {
    if (!drawing || host.hidden) return
    const note = lead()
    followTick(tick, note?.tick === tick ? note : undefined)
  }
  function position(tick, follow = false) {
    if (!drawing) return
    playhead = tick
    if (follow && !drag && !pointing) followTick(tick)
    showHead()
  }
  function showEntry(note) {
    // Whole-bar navigation remembers a string, but its last fret is
    // not the note at the beginning of the destination measure.
    if (note?.bar && note.tick < state.songEnd) note = null
    const current = note ?? lead(), finger = current && page.tab && fingerOf(current)
    const name = current && page.written(current).name
    const fret = finger ? fretAt(state.instrument, finger, current.pitch) : null
    const tab = fret === null ? '' : ' · ' + finger + '번 줄 ' + fret + '프렛'
    host.setAttribute('aria-label', current ? '악보 편집 · ' + name + tab : '악보 편집')
    drawing.showEntry(note, finger)
  }
  function needsSpace(entry) {
    if (!entry || entry.bar || !page.staff) return false
    const place = locate(entry.tick)
    if (!place) return false
    const y = staffY(place.row, page.written(entry).degree)
    return y < place.row.top + 30 || y > place.row.tabTop - 20
  }
  function draw(next) {
    const changed = !state || state.song.id !== next.song.id || state.track.id !== next.track.id
    // An edit or a selection updates the toolbar and the editor in the same
    // event. ResizeObserver supplies the new size after their layout is final.
    const resized = state && (state.scale !== next.scale || state.profile !== next.profile ||
      !pointing && width !== look().width)
    const rebuild = changed || resized || state.pages !== next.pages || state.bars !== next.bars ||
      state.track !== next.track || state.fretboard !== next.fretboard || state.instrument !== next.instrument ||
      state.sections !== next.sections || state.song.midi !== next.song.midi || state.song.ppq !== next.song.ppq ||
      state.song.meters !== next.song.meters || state.song.sheet?.clock !== next.song.sheet?.clock || needsSpace(next.entry)
    const anchor = resized && page.rows.find(row => row.bottom * state.scale >= look().top)?.bars[0].startTick
    const previous = state && (lead() ?? state.entry)
    const seek = playhead !== next.tick
    if (changed || state.profile !== next.profile) {
      activePart = next.track.channel === drumChannel || next.profile === 'score' ? 'staff'
        : next.profile === 'tab' || next.profile === 'score-tab' ? 'tab' : next.profile
      click = undefined
      host.setAttribute('aria-description', activePart === 'numbered'
        ? '1~7로 음을 고르세요. +와 -는 반음, 대괄호는 옥타브 이동입니다. Enter로 입력하고 0으로 쉽니다.'
        : activePart === 'slash' ? '슬래시를 끌면 음높이를 유지한 채 박이 바뀝니다. Enter로 입력합니다.'
          : 'TAB에서 프렛 번호와 Enter로 입력합니다. Shift와 좌우 화살표로 음을 고르고 M으로 마디를 고릅니다. 마디 이동은 Ctrl 또는 Command와 좌우 화살표입니다.')
    }
    if (drag && (rebuild || next.busy)) cancel()
    const seen = look(), away = changed && (seen.top || seen.left)
    if (away) seen.top = seen.left = 0
    state = next
    playhead = state.tick
    const selected = lead() ?? state.entry
    if (rebuild || selected !== previous || next.busy) typed = undefined
    if (rebuild) {
      width = look().width
      score = scoreLayout(state, width / state.scale, score)
      // The place in a longer page can be past the end of this one.
      const end = Math.max(0, score.height * state.scale - view.height)
      if (view.top > end) view.top = end
      page = visible()
      if (drawing && !changed && !resized) drawing.update(page, state)
      else {
        const paper = document.createDocumentFragment()
        drawing = paintScore(paper, page, state)
        host.replaceChildren(paper)
        if (away) host.scrollTop = host.scrollLeft = 0
      }
    }
    // Playback and the controls can update without changing the sheet.
    // Keep the preview until the drag ends or a rebuild cancels it.
    if (!drag?.pointer) {
      if (!rebuild) {
        drawing.pick(state.picked)
        drawing.highlight(state.range)
      }
      showEntry(typed && !typed.invalid ? typed : state.entry)
      showLength()
    }
    if (!pointing && !drag) {
      if (changed || seek) followTick(selected?.tick ?? state.tick, selected)
      else if (resized && anchor !== undefined) followTick(anchor)
      else if (selected && selected !== previous) followTick(selected.tick, selected)
    }
    showHead()
  }
  on('scroll', onScroll)
  documentPane?.addEventListener('scroll', onScroll, { signal: lifetime.signal, passive: true })
  // A taller pane reveals more rows without changing the line breaks.
  // Use the same window of rows as a wheel gesture at this position.
  const viewport = new ResizeObserver(changes => {
    if (inspector && changes.every(change => change.target === inspector)) {
      edgeChanged()
      return
    }
    const before = view
    view = undefined
    if (width !== look().width) return
    // The next arrow can open a blank bar from a whole-bar selection.
    // Measure the available height here, with layout already up to date.
    if (inspector && !host.hidden && !drag) readableHeight(view)
    showPages()
    // A pane that gets lower must not close over the note that is worked on.
    const note = before && state && !drag ? lead() ?? state.entry : null
    if (!note) return
    const height = readableHeight(view), previous = before.readable ?? before.height
    if (height >= previous) return
    const row = locate(note.tick)?.row
    if (!row) return
    const y = heightOf(row, note)
    if (y >= view.top + height && y < before.top + previous) followTick(note.tick, note)
  })
  viewport.observe(host)
  if (inspector) viewport.observe(inspector, { box: 'border-box' })
  if (documentPane) viewport.observe(documentPane)
  lifetime.signal.addEventListener('abort', () => viewport.disconnect())
  function cancel() {
    const before = drag
    drag = undefined
    typed = undefined
    if (before && host.hasPointerCapture?.(before.id)) host.releasePointerCapture(before.id)
    drawing.pick(state.picked)
    drawing.highlight(state.range)
    showEntry(state.entry)
    showLength()
  }
  const moved = e => Math.hypot(e.clientX - drag.x, e.clientY - drag.y) >= dragDistance * Math.min(state.scale, 1)
  function placeAt(target) {
    if (page.compact) return { tick: target.tick, pitch: cursor().pitch }
    if (!target.string) return { tick: target.tick, pitch: target.pitch }
    const { instrument } = state, current = cursor()
    const fret = fretAt(instrument, fingerOf(current), current.pitch) ?? 0
    const pitch = pitchOn(instrument, target.string, fret)
    return { tick: target.tick, pitch: pitch > 127 ? openString(instrument, target.string) : pitch, string: target.string }
  }
  // The handle at the end of a picked note can lie over the head of the next one.
  const headBelow = ({ clientX, clientY }) =>
    document.elementsFromPoint(clientX, clientY).map(el => el.closest('[data-note-id]')).find(Boolean)
  const notesOf = head => head.dataset.part === 'slash'
    ? page.compact.groups.get(Number(head.dataset.onset)) : [noteById(state.track.notes, head.dataset.noteId)]
  function isTypedAt(head, grip, at) {
    const note = lead()
    if (head) return !!note && notesOf(head).some(({ id }) => id === note.id)
    if (note) return !!grip
    if (!at || at.margin || at.part === 'ruler' || at.tick !== typed.tick) return false
    // A fret can be typed at a place that was picked in the staff, by its pitch.
    return !!page.compact || (at.string ? at.string === typed.string : [cursor().pitch, typed.pitch].includes(at.pitch))
  }
  // What was clicked is in view already.
  function pickHead(notes, bar) {
    const before = pointing
    pointing = true
    try { actions.pickAt({ ids: notes.map(note => note.id), startTick: bar.startTick, tick: notes[0].tick }) } finally { pointing = before }
  }
  function selectBars(from, to) {
    actions.seek(Math.min(from, to))
    actions.selectRange(from, to)
  }
  function barAnchor(start) {
    return start.shift ? state.rangeAnchor ?? start.bar.startTick : start.bar.startTick
  }

  on('pointerdown', e => {
    if (e.button !== 0 || isMenuPress(e) || !state || state.busy || drag) return
    if (e.target === host) {
      // Let a native scrollbar own its pointer all the way through a drag.
      const rect = host.getBoundingClientRect()
      if (host.clientWidth && e.clientX - rect.left - host.clientLeft >= host.clientWidth ||
          host.clientHeight && e.clientY - rect.top - host.clientTop >= host.clientHeight) return
    }
    keepTyped()
    syncPaper()
    const p = point(e)
    if (!p) return
    host.focus({ preventScroll: true })
    e.preventDefault()
    typed = click = undefined
    if (e.target.closest('[data-grip]')) {
      const note = lead()
      // The grip sits inside the note, and can be grabbed at either
      // edge. Move the true end by the distance the pointer travelled.
      const end = endOf(note), bar = atTick(page, end - 1)?.bar ?? p.bar
      const endOffset = xAt(bar, end) - p.paperX
      drag = { ...p, note, ids: [...state.picked], length: true, endOffset,
        id: e.pointerId, x: e.clientX, y: e.clientY }
      host.setPointerCapture(e.pointerId)
      return
    }
    const hit = e.target.closest('[data-note-id]')
    const note = hit && noteById(state.track.notes, hit.dataset.noteId)
    const members = note ? notesOf(hit) : []
    const selected = note && members.every(n => state.picked.has(n.id))
    const notes = selected ? notesFor(state.track.notes, state.picked) : members
    const ids = selected ? [...state.picked].filter(id => id !== note.id).concat(note.id) : members.map(n => n.id)
    drag = { ...p, part: hit?.dataset.part ?? p.part, note, notes, ids, members, selected,
      id: e.pointerId, x: e.clientX, y: e.clientY, shift: e.shiftKey, multi: e.metaKey || e.ctrlKey || e.shiftKey }
    host.setPointerCapture(e.pointerId)
  })
  function previewDrag(at, remounted = false) {
    // Between grid lines the pointer moves, but the grip and fret stay
    // put. Repaint them only on a new step or a new set of lines.
    if (drag.length) {
      const until = lengthTo(at)
      if (remounted || drag.until !== until) showLength(until)
      drag.until = until
      return
    }
    if (!drag.note) {
      const notes = swept(drag, at)
      drawing.pick(notes.length ? new Set(notes.map(note => note.id)) : state.picked)
      drawing.highlight(notes.length ? state.range : rangeOf(barAnchor(drag), at.bar.startTick))
      return
    }
    if (!state.writable) return
    const change = scoreMove(page, state, drag, at), previous = drag.change
    if (!remounted && previous && previous.tick === change.tick &&
        previous.pitch === change.pitch && previous.string === change.string) return
    drag.change = change
    showEntry({ tick: drag.note.tick + change.tick, pitch: drag.note.pitch + change.pitch, string: change.string })
  }
  on('pointermove', e => {
    if (!drag || drag.id !== e.pointerId || (!drag.pointer && !moved(e))) return
    drag.pointer = { clientX: e.clientX, clientY: e.clientY }
    previewDrag(point(e, drag.endOffset))
  })
  on('pointerup', e => {
    if (!drag || drag.id !== e.pointerId) return
    const start = drag, movedAway = !!start.pointer || moved(e)
    // A release can reach us before the native scroll event.
    if (movedAway && host.scrollTop !== look().top) syncPaper()
    const at = movedAway ? point(e, start.endOffset) : start
    if (start.length) {
      const by = lengthTo(at) - endOf(start.note)
      cancel()
      if (movedAway) return by && actions.resize(start.ids, by)
      const head = headBelow(e)
      if (head) pickHead(notesOf(head), start.bar)
      return
    }
    cancel()
    if (start.part !== 'ruler' && !start.margin) activePart = start.part
    if (movedAway && start.note) {
      if (state.writable) actions.move(start.ids, scoreMove(page, state, start, at))
      return
    }
    // The clicked head is already in view. Seeking its attack could jump
    // several pages back when the user clicked a tied continuation.
    pointing = true
    try {
      if (!start.note && !movedAway && start.margin) return actions.clearSelection()
      const notes = movedAway ? swept(start, at) : []
      if (notes.length) {
        actions.pickAt({ ids: notes.map(note => note.id), startTick: start.bar.startTick, tick: notes[0].tick })
        return
      }
      if (movedAway || !start.note && (start.shift || start.part === 'ruler')) {
        selectBars(barAnchor(start), at.bar.startTick)
        return
      }
      if (start.note) {
        if (!start.multi) return pickHead(start.members, start.bar)
        const picked = new Set(state.picked)
        for (const note of start.members) {
          if (start.selected) picked.delete(note.id)
          else picked.add(note.id)
        }
        if (picked.size) actions.select([...picked])
        else actions.clearSelection()
        return
      }
      click = placeAt(start)
      actions.selectRange(start.bar.startTick, start.bar.startTick)
      actions.seek(click.tick)
      actions.place(click)
    } finally {
      pointing = false
    }
  })
  on('dblclick', e => {
    if (!click || !state.writable || state.busy) return
    e.preventDefault()
    actions.insert(click)
    click = undefined
  })
  for (const name of ['pointercancel', 'lostpointercapture']) on(name, e => {
    if (drag && drag.id === e.pointerId) cancel()
  })
  on('contextmenu', e => {
    if (!state || state.busy) return
    const grip = e.target.closest('[data-grip]'), head = grip ? headBelow(e) : e.target.closest('[data-note-id]'), at = point(e)
    // What is being typed waits while the menu is about its own place.
    if (typed && !typed.invalid && (isMenuKey(e) || isTypedAt(head, grip, at))) return actions.menu(e)
    // A menu targeting another place must not commit an edit here.
    cancel()
    if (isMenuKey(e)) return actions.menu(e)
    if (!head && !at) return
    // What the pointer is on is in view already.
    pointing = true
    try {
      actions.menu(e, head ? { ids: notesOf(head).map(note => note.id) }
        : grip ? { ids: [...state.picked] }
        : at.margin || at.part === 'ruler' ? { tick: at.bar.startTick } : placeAt(at))
    } finally { pointing = false }
  })
  on('blur', e => {
    if (!drawing || e.relatedTarget?.closest('[role=menu]')) return
    // Only the window lost the focus. The second digit of a fret can still come.
    if (typed && document.activeElement === host) return
    keepTyped()
    cancel()
  })

  function enterDigit(digit) {
    activePart = 'tab'
    const source = cursor(), string = fingerOf(source) || 1
    const fret = (typed?.fret ?? 0) * 10 + digit
    const pitch = pitchOn(state.instrument, string, fret)
    if (pitch > 127 || fret > state.instrument.frets - state.instrument.capo) {
      cancel()
      typed = { invalid: true }
      actions.message('카포를 기준으로 지판에 있는 프렛을 입력하세요.')
      return
    }
    typed = { tick: source.tick, pitch, string, fret }
    showEntry(typed)
    actions.preview({ tick: typed.tick, pitch })
  }
  function enterNumber(key, delta) {
    if (key === '0') {
      keepTyped()
      cancel()
      actions.command('rest')
      return
    }
    const source = typed && !typed.invalid ? typed : cursor()
    const signature = page.compact.keyAt(source.tick)
    const pitch = delta !== undefined ? source.pitch + delta : signature?.pitch(Number(key), source.pitch)
    if (!signature || !Number.isInteger(pitch) || pitch < 0 || pitch > 127) {
      cancel()
      typed = { invalid: true }
      actions.message(!signature ? '구간의 으뜸음과 음계를 정하세요.' : '숫자 1~7과 MIDI 음역을 확인하세요.')
      return
    }
    typed = { tick: source.tick, pitch }
    showEntry(typed)
    actions.preview(typed)
  }
  // What was typed goes in as the musician moves on, however that is. Says whether there was any. Escape and Backspace drop it.
  // The page stays where it is, because the pointer can be on its way to another place.
  function keepTyped() {
    if (!typed || typed.invalid || drag || state.busy || !state.writable) return false
    const before = pointing
    pointing = true
    try { enter() } finally { pointing = before }
    return true
  }
  function enter() {
    if (!state.writable || typed?.invalid) return
    const selected = lead()
    if (typed) {
      const { tick, pitch, string } = typed
      typed = undefined
      showEntry(state.entry)
      if (selected) return actions.move([selected.id], { tick: 0, pitch: pitch - selected.pitch, string })
      return actions.insert({ tick, pitch, string })
    } else if (selected) actions.command('insert')
    else {
      const { tick, pitch, string } = cursor()
      actions.insert({ tick, pitch, ...(string ? { string } : {}) })
    }
  }
  function changeString(vertical) {
    const note = lead(), { instrument } = state
    if (!state.writable || !page.tab || !note || state.picked.size !== 1) return
    const current = fingerOf(note)
    if (!current) return
    for (let string = current - vertical; string > 0 && string <= instrument.tuning.length; string -= vertical) {
      if (fretAt(instrument, string, note.pitch) !== null) {
        actions.move([note.id], { tick: 0, pitch: 0, string })
        return
      }
    }
    actions.message('이 방향에 같은 음을 낼 수 있는 줄이 없습니다.')
  }
  // A rejected fret must not fall through to a move, cut or paste.
  function finishNumber() {
    if (!typed) return true
    if (typed.invalid) { cancel(); return false }
    return enter() !== false
  }
  function extendNotes(horizontal) {
    const { picked, entry, track: { notes } } = state
    const focus = lead()?.tick ?? entry?.writtenTick ??
      (entry?.isBehind ? struckBefore(notes, entry.tick)[0]?.tick : undefined) ?? entry?.tick
    if (focus === undefined) return
    const anchor = horizontal && picked.size ? noteById(notes, picked.values().next().value).tick : focus
    const ids = selectBeats(notes, anchor, focus, horizontal)
    if (!ids.length) return
    // Scroll to the moving end while the current layout is still clean.
    const end = noteById(notes, ids.at(-1))
    followTick(end.tick, end)
    actions.selectBeats(ids)
  }
  function arrow(horizontal, vertical, expand, source = cursor()) {
    const { instrument, step, picked } = state
    const onNotes = picked.size || state.entry && !state.entry.bar
    if (activePart === 'tab' && expand && onNotes) return extendNotes(horizontal)
    if (expand && horizontal && state.range) return actions.extend(horizontal)
    if (activePart === 'tab' && !onNotes && horizontal && state.range) return actions.go(horizontal)
    if (page.compact?.part === 'slash' && vertical) return
    if (picked.size) {
      if (state.writable) actions.move([...picked], { tick: horizontal * step, pitch: vertical })
      return
    }
    const tick = Math.max(0, source.tick + horizontal * step)
    if (activePart === 'tab') {
      const current = fingerOf(source) || 1
      const string = constrain(current - vertical, 1, instrument.tuning.length)
      const pitch = pitchOn(instrument, string, fretAt(instrument, current, source.pitch) ?? 0)
      if (pitch <= 127) actions.place({ tick, pitch, string })
    } else actions.place({ tick, pitch: constrain(source.pitch + vertical, 0, 127) })
  }
  on('keydown', e => {
    if (!state || state.busy || !page.rows.length || e.isComposing || e.defaultPrevented) return
    if (e.altKey) {
      if (page.tab && !drag && (e.key === 'ArrowUp' || e.key === 'ArrowDown')) {
        e.preventDefault()
        cancel()
        changeString(e.key === 'ArrowUp' ? 1 : -1)
      }
      return
    }
    const key = keyName(e)
    if (key === 'Escape') {
      e.preventDefault()
      if (e.repeat) return
      const pending = typed || drag
      cancel()
      click = undefined
      if (!pending) actions.clearSelection()
      return
    }
    if (drag) return
    if ((e.ctrlKey || e.metaKey) && !isInsertKey(e)) {
      if (key === 'ArrowLeft' || key === 'ArrowRight') {
        e.preventDefault()
        if (!finishNumber()) return
        const direction = key === 'ArrowRight' ? 1 : -1
        if (e.shiftKey) actions.extend(direction)
        else actions.go(direction)
        return
      }
      const edit = { a: () => actions.select(state.track.notes.map(n => n.id)),
        c: actions.copy, x: actions.cut, v: actions.paste, d: actions.repeat }[key]
      if (e.shiftKey) return
      // The Studio saves. What is being typed belongs to it.
      if (key === 's') keepTyped()
      if (!edit) return
      e.preventDefault()
      // Holding the key down must not go on from the notes that were cut to the next ones.
      if ((key !== 'x' || !e.repeat) && finishNumber()) edit()
      return
    }
    if (key === 'm' && !e.shiftKey) {
      e.preventDefault()
      if (!e.repeat && finishNumber()) actions.editBar()
      return
    }
    if (key === 'Home' || key === 'End' || key === 'PageUp' || key === 'PageDown') {
      const { top: from, height } = look()
      const end = Math.max(0, score.height * state.scale - height)
      const by = key === 'PageUp' ? -height : height
      const top = key === 'Home' ? 0 : key === 'End' ? end : constrain(from + by, 0, end)
      if (top === from) return
      e.preventDefault()
      host.scrollTop = top
      syncPaper()
      return
    }
    // While bars are compared, C is the name of a version. Shift and L repeat what is picked.
    const inserting = isInsertKey(e)
    const command = inserting ? 'room' : key === 'c' && state.comparing || key === 'l' && e.shiftKey ? undefined
      : { r: 'rest', t: 'tie', l: 'tie', s: 'slide', h: 'hammer', q: 'quantize', c: 'again', Delete: e.shiftKey ? 'close' : 'delete',
        Backspace: e.shiftKey ? 'closeBefore' : 'deleteBefore' }[key]
    const erasing = key === 'Delete' || key === 'Backspace'
    const direction = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, 1], ArrowDown: [0, -1] }[key]
    const digit = key.length === 1 && key >= '0' && key <= '9'
    const delta = inserting ? undefined : numberShifts[key]
    if (page.compact?.part === 'numbered' && state.writable && (digit || delta !== undefined)) {
      e.preventDefault()
      if (!e.repeat) enterNumber(key, delta)
    } else if (page.tab && state.writable && digit) {
      e.preventDefault()
      if (!e.repeat) enterDigit(Number(key))
    } else if (lengthKeys[key] && state.writable && !inserting) {
      e.preventDefault()
      // What is being typed changes the picked note first, or goes in with the new length.
      if (state.picked.size) {
        if (typed && !typed.invalid) enter()
        cancel()
      }
      actions.lengthen(lengthKeys[key])
    } else if (key === 'Enter') {
      e.preventDefault()
      enter()
    } else if (erasing && (typed || e.repeat)) {
      // A number that is not on the neck is dropped too. Holding the key down
      // must not go on from the number to the note.
      e.preventDefault()
      cancel()
    } else if (direction || command) {
      e.preventDefault()
      const cell = typed && !typed.invalid ? typed : null, note = lead()
      if (!finishNumber()) return
      if (cell) cancel()
      if (command) actions.command(command)
      else if (!cell || e.shiftKey) arrow(...direction, e.shiftKey)
      // Putting a note in goes one step to the right. The other ways start from the note.
      else if (!note && key !== 'ArrowRight') arrow(...direction, false, cell)
    } else if (key === ' ' || key === 'v' || state.comparing && takeKeys.includes(key)) keepTyped()
  })
  const stopWatchingWidth = watchScoreWidth(host, () => width, () => {
    if (state) draw({ ...state, tick: playhead })
  })
  // Step entry needs the displayed string before a removed note disappears
  // from the layout. Its MIDI pitch alone can belong to several strings.
  function stringOf(id) {
    return host.hidden ? undefined : page?.fingers.get(id)?.string
  }
  return {
    draw, position, seen, show, stringOf, keepTyped, finishNumber, dragging: () => !!drag,
    destroy() {
      if (drawing) cancel()
      stopWatchingWidth()
      lifetime.abort()
    },
  }
}
