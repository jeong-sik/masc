import { atTick, paintScore } from './score-engraving.mjs'
import { degreeOf, fretAt, pitchAt, scoreLayout, staffSpace, staffY, stringSpace, stringY, tickAt, xAt } from './score-layout.mjs'
import { keyName } from './piano-roll.mjs'
import { drumChannel } from './harmony.mjs'
import { shifted } from './note-edits.mjs'

const constrain = (value, low, high) => Math.max(low, Math.min(value, high))
const dragDistance = 5
const openString = (instrument, string) => instrument.tuning[string - 1] + instrument.capo
const pitchOn = (instrument, string, fret) => openString(instrument, string) + fret
const firstString = (instrument, pitch) => instrument.tuning.findIndex((_, i) => fretAt(instrument, i + 1, pitch) !== null) + 1
const rangeOf = (start, end) => ({ startTick: Math.min(start, end), endTick: Math.max(start, end) + 1 })

export function scorePoint(page, step, x, y) {
  const row = page.rows.find(item => y <= item.bottom) ?? page.rows.at(-1)
  if (!row) return null
  const bar = row.bars.find(item => x < item.right) ?? row.bars.at(-1)
  const time = tickAt(bar, x), { startTick, endTick } = bar
  const snap = constrain(Math.round((time - startTick) / step), 0, Math.ceil((endTick - startTick) / step) - 1)
  const tick = startTick + snap * step
  if (y < row.top + 20 || x < bar.left + bar.signature) return { bar, row, tick: startTick, time, part: 'ruler' }
  if (page.tab && (!page.staff || y >= row.tabTop - stringSpace)) {
    const index = Math.round((constrain(y, row.tabTop, row.tabBottom) - row.tabTop) / stringSpace)
    return { bar, row, tick, time, part: 'tab', string: index + 1 }
  }
  const degree = Math.round((row.bottomLine - y) * 2 / staffSpace)
  return { bar, row, tick, time, part: 'staff', pitch: pitchAt(page.clef, degree) }
}

// An unsnapped performance stays unsnapped during a relative move. Changing
// TAB string keeps the fret, while dragging a staff head follows staff steps.
export function scoreMove(page, state, start, to) {
  const { instrument, step } = state, { note } = start
  let string, pitch = note.pitch
  if (start.part === 'tab' && to.string) {
    const finger = page.fingers.get(note.id)
    if (finger && to.string !== finger.string) {
      string = to.string
      pitch = pitchOn(instrument, string, finger.fret)
    }
  } else if (start.part === 'staff' && to.part === 'staff' && start.pitch !== undefined) {
    const change = degreeOf(page.clef, to.pitch) - degreeOf(page.clef, start.pitch)
    if (change) pitch = pitchAt(page.clef, page.written(note).degree + change)
  }
  const tickDelta = Math.round((to.time - start.time) / step) * step
  const moved = shifted(start.notes, { tick: tickDelta, pitch: pitch - note.pitch }, step)(note)
  return { tick: moved.tick - note.tick, pitch: moved.pitch - note.pitch, ...(string ? { string } : {}) }
}

export function scoreSurface(host, actions) {
  host.classList.add('ms-score-surface')
  host.tabIndex = 0
  host.setAttribute('role', 'application')
  host.setAttribute('aria-label', '악보 편집')
  host.setAttribute('aria-description', '빈 칸을 누르고 화살표로 이동하세요. TAB에서 프렛 번호를 누르고 Enter로 입력합니다. 마디는 드래그로 고릅니다.')
  const lifetime = new AbortController()
  const on = (name, handler) => host.addEventListener(name, handler, { signal: lifetime.signal })
  let page, state, drawing, drag, typed, click, width, anchor, activePart, playhead
  function lead() {
    if (!state.picked.size) return null
    const id = [...state.picked].at(-1)
    return state.track.notes.find(n => n.id === id)
  }
  const fingerOf = note => note.string ?? page.fingers.get(note.id)?.string ?? firstString(state.instrument, note.pitch)
  function cursor() {
    const note = lead() ?? state.entry
    if (note) return note
    const pitch = page.clef.drum ? 38 : page.tab ? openString(state.instrument, 1) : 60
    return { tick: playhead, pitch }
  }
  function point(event) {
    const rect = host.getBoundingClientRect()
    return scorePoint(page, state.step, (event.clientX - rect.left + host.scrollLeft - host.clientLeft) / state.scale,
      (event.clientY - rect.top + host.scrollTop - host.clientTop) / state.scale)
  }
  function reveal(left, row, note) {
    const { scale } = state
    const padding = 20, x = left * scale, top = row.top * scale, bottom = row.bottom * scale
    if (x < host.scrollLeft + padding) host.scrollLeft = x - padding
    else if (x > host.scrollLeft + host.clientWidth - padding) host.scrollLeft = x + padding - host.clientWidth
    if (bottom - top <= host.clientHeight) {
      if (top < host.scrollTop || bottom > host.scrollTop + host.clientHeight) host.scrollTop = top
    } else {
      // On a short screen the complete system may not fit. Stay on the
      // chosen staff when the player or the insertion point changes rows.
      const tab = activePart === 'tab' && page.tab
      const y = scale * (tab ? stringY(row, note && fingerOf(note) || 1)
        : staffY(row, note ? page.written(note).degree : 4))
      if (y < host.scrollTop + padding || y > host.scrollTop + host.clientHeight - padding) host.scrollTop = y - host.clientHeight / 2
    }
  }
  function position(tick, follow = false) {
    if (!drawing) return
    playhead = tick
    const place = atTick(page, tick)
    drawing.head.style.display = place ? '' : 'none'
    if (!place) return
    const { bar, row } = place, x = xAt(bar, tick)
    drawing.head.setAttribute('transform', 'translate(' + x + ' ' + row.top + ')')
    drawing.head.setAttribute('y2', row.bottom - row.top)
    if (follow && !drag) reveal(x, row)
  }
  function showEntry(note) {
    const current = note ?? lead(), finger = current && page.tab && fingerOf(current)
    const name = current && page.written(current).name
    const fret = finger ? fretAt(state.instrument, finger, current.pitch) : null
    const tab = fret === null ? '' : ' · ' + finger + '번 줄 ' + fret + '프렛'
    host.setAttribute('aria-label', current ? '악보 편집 · ' + name + tab : '악보 편집')
    drawing.showEntry(note, finger)
  }
  function draw(next) {
    const resized = state && state.scale !== next.scale
    if (!state || state.song.id !== next.song.id || state.track.id !== next.track.id || state.profile !== next.profile) {
      anchor = undefined
      activePart = next.profile === 'score' || next.track.channel === drumChannel ? 'staff' : 'tab'
      host.scrollTop = host.scrollLeft = 0
    }
    if (drag) cancel()
    typed = undefined
    state = next
    width = host.clientWidth
    page = scoreLayout(state, width / state.scale)
    const paper = document.createDocumentFragment()
    drawing = paintScore(paper, page, state)
    host.replaceChildren(paper)
    showEntry(state.entry)
    position(state.tick)
    const selected = lead() ?? state.entry
    if (resized || (selected && document.activeElement === host)) {
      const tick = selected?.tick ?? state.range?.startTick ?? state.tick
      const place = atTick(page, tick)
      if (place) reveal(xAt(place.bar, tick), place.row, selected)
    }
  }
  function cancel() {
    const before = drag
    drag = undefined
    typed = undefined
    if (before && host.hasPointerCapture?.(before.id)) host.releasePointerCapture(before.id)
    drawing.highlight(state.range)
    showEntry(state.entry)
  }
  const moved = e => Math.hypot(e.clientX - drag.x, e.clientY - drag.y) >= dragDistance * Math.min(state.scale, 1)
  function placeAt(target) {
    if (!target.string) return { tick: target.tick, pitch: target.pitch }
    const { instrument } = state, current = cursor()
    const fret = fretAt(instrument, fingerOf(current), current.pitch) ?? 0
    const pitch = pitchOn(instrument, target.string, fret)
    return { tick: target.tick, pitch: pitch > 127 ? openString(instrument, target.string) : pitch, string: target.string }
  }
  function selectBars(from, to) {
    actions.seek(Math.min(from, to))
    actions.selectRange(from, to)
  }

  on('pointerdown', e => {
    if (e.button !== 0 || !state || state.busy || drag) return
    const p = point(e)
    if (!p) return
    host.focus({ preventScroll: true })
    e.preventDefault()
    typed = click = undefined
    const hit = e.target.closest('[data-note-id]')
    const note = hit && state.track.notes.find(n => n.id === hit.dataset.noteId)
    const ids = note && state.picked.has(note.id) ? [...state.picked].filter(id => id !== note.id) : []
    if (note) ids.push(note.id)
    const notes = note && state.picked.has(note.id) ? state.track.notes.filter(n => state.picked.has(n.id)) : [note]
    drag = { ...p, part: hit?.dataset.part ?? p.part, note, notes, ids,
      id: e.pointerId, x: e.clientX, y: e.clientY, shift: e.shiftKey, multi: e.metaKey || e.ctrlKey || e.shiftKey }
    host.setPointerCapture(e.pointerId)
  })
  on('pointermove', e => {
    if (!drag || drag.id !== e.pointerId) return
    drag.moved ||= moved(e)
    if (!drag.moved) return
    const at = point(e)
    if (!drag.note) {
      drawing.highlight(rangeOf(drag.bar.startTick, at.bar.startTick))
      return
    }
    if (!state.writable) return
    const change = scoreMove(page, state, drag, at)
    showEntry({ tick: drag.note.tick + change.tick, pitch: drag.note.pitch + change.pitch, string: change.string })
  })
  on('pointerup', e => {
    if (!drag || drag.id !== e.pointerId) return
    const start = drag, at = point(e), movedAway = start.moved || moved(e)
    cancel()
    if (start.part !== 'ruler') activePart = start.part
    if (movedAway && start.note) {
      if (state.writable) actions.move(start.ids, scoreMove(page, state, start, at))
      return
    }
    const from = start.shift && anchor !== undefined ? anchor : start.bar.startTick
    if (!start.shift || anchor === undefined) anchor = start.bar.startTick
    if (movedAway || !start.note && (start.shift || start.part === 'ruler')) {
      selectBars(from, at.bar.startTick)
      return
    }
    if (start.note) {
      const id = start.note.id, picked = new Set(state.picked)
      if (start.multi) {
        if (picked.has(id)) picked.delete(id)
        else picked.add(id)
      }
      if (!start.multi) {
        actions.selectRange(start.bar.startTick, start.bar.startTick)
        actions.seek(start.note.tick)
      }
      actions.select(start.multi ? [...picked] : [id])
      return
    }
    click = placeAt(start)
    actions.selectRange(start.bar.startTick, start.bar.startTick)
    actions.seek(click.tick)
    actions.place(click)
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
    if (!actions.openRange || !state || state.busy) return
    const at = point(e)
    if (at && actions.openRange(at.tick)) e.preventDefault()
  })
  on('blur', () => { if (drawing) cancel() })

  function enterDigit(digit) {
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
  function enter() {
    if (!state.writable || typed?.invalid) return
    const selected = lead()
    if (typed) {
      const { tick, pitch, string } = typed
      typed = undefined
      showEntry(state.entry)
      if (selected) actions.move([selected.id], { tick: 0, pitch: pitch - selected.pitch, string })
      else actions.insert({ tick, pitch, string })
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
  function arrow(horizontal, vertical, expand) {
    const source = cursor(), { instrument, step, picked } = state
    if (expand && horizontal && state.range) {
      const { startTick, endTick } = state.range
      if (anchor === undefined || anchor < startTick || anchor >= endTick) anchor = startTick
      const edge = anchor === startTick ? endTick - 1 : startTick
      const at = atTick(page, edge)?.bar
      if (at) actions.selectRange(anchor, Math.max(0, horizontal < 0 ? at.startTick - 1 : at.endTick))
      return
    }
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
      if (!typed && !drag) actions.select([])
      cancel()
      return
    }
    if (drag) return
    if (e.ctrlKey || e.metaKey) {
      const name = { c: 'copyNotes', v: 'pasteNotes', d: 'repeatNotes' }[key]
      if (e.shiftKey || !name && key !== 'a' && key !== 'x') return
      e.preventDefault()
      if (key === 'a') actions.select(state.track.notes.map(n => n.id))
      else if (key === 'x') { actions.command('copyNotes'); actions.command('delete') }
      else actions.command(name)
      return
    }
    const command = { r: 'rest', t: 'tie', q: 'quantize', Delete: 'delete', Backspace: 'delete' }[key]
    const direction = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, 1], ArrowDown: [0, -1] }[key]
    if (page.tab && state.writable && key.length === 1 && key >= '0' && key <= '9') {
      e.preventDefault()
      if (!e.repeat) enterDigit(Number(key))
    } else if (key === 'Enter') {
      e.preventDefault()
      enter()
    } else if (direction || command) {
      e.preventDefault()
      cancel()
      if (direction) arrow(...direction, e.shiftKey)
      else actions.command(command)
    }
  })
  const resize = new ResizeObserver(() => {
    if (state && host.clientWidth && width !== host.clientWidth) draw({ ...state, tick: playhead })
  })
  resize.observe(host)
  // Step entry needs the displayed string before a removed note disappears
  // from the layout. Its MIDI pitch alone can belong to several strings.
  function stringOf(id) {
    return host.hidden ? undefined : page?.fingers.get(id)?.string
  }
  return {
    draw, position, stringOf, dragging: () => !!drag,
    destroy() {
      if (drawing) cancel()
      resize.disconnect()
      lifetime.abort()
    },
  }
}
