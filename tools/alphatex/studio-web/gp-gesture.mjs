import { onString } from './gp-entry-edit.mjs'

export const symbolAddress = ({ beat }) => ({
  track: beat.voice.bar.staff.track.index, staff: beat.voice.bar.staff.index,
  bar: beat.voice.bar.index, voice: beat.voice.index, beat: beat.index,
})
export const sameVoice = (a, b) => a.track === b.track && a.staff === b.staff && a.voice === b.voice
export const sameBeat = (a, b) => sameVoice(a, b) && a.bar === b.bar && a.beat === b.beat
const contains = (box, x, y) => box && x >= box.x && x <= box.x + box.w && y >= box.y && y <= box.y + box.h

// In alphaTab's score + tab profile the TAB is the last rendered staff
// for this exact bar. A bar with no notes still has all its string lines.
function strings(bounds, profile) {
  const bar = bounds.beat.voice.bar
  const { staff } = bar
  if (profile === 'score' || !staff.isStringed || !staff.showTablature || staff.isPercussion) return
  const line = bounds.barBounds
  if (!line || line.masterBarBounds.bars.findLast(b => b.bar === bar && b.beats.length) !== line) return
  const count = staff.tuning.length
  const box = line.visualBounds
  if (count < 2 || box.h <= 0) return
  return { count, y: box.y, step: box.h / (count - 1) }
}

export function stringCursor(bounds, profile, string) {
  const lines = strings(bounds, profile)
  if (!lines || !string || string > lines.count) return
  const { y, step } = lines
  return { x: bounds.onNotesX - step * 0.72, y: y + (string - 1.5) * step, w: step * 1.44, h: step }
}

// A drag may cross empty space between two attacks. An ordinary click on
// that space clears the selection instead of jumping to the first beat.
export function findSymbol(beats, bars, x, y, profile, voice, dragging = false) {
  let hit, empty, fallback
  for (const b of beats) {
    const rect = b.realBounds
    const near = rect && x >= rect.x && x < rect.x + rect.w
    if (near) {
      const lines = strings(b, profile)
      if (lines) {
        const inputString = Math.round((y - lines.y) / lines.step) + 1
        if (inputString >= 1 && inputString <= lines.count && (dragging ||
            Math.abs(x - b.onNotesX) <= lines.step || contains(b.visualBounds, x, y))) {
          const pos = { ...symbolAddress(b), note: onString(b.beat, inputString), inputString }
          if (b.beat.notes[pos.note]) {
            if (!hit || pos.voice === voice) hit = pos
          } else if (!empty || pos.voice === voice) empty = pos
          continue
        }
      }
    }
    const note = b.notes?.find(n => contains(n.noteHeadBounds, x, y))
    if (note && (!hit || b.beat.voice.index === voice)) hit = { ...symbolAddress(b), note: note.note.index }
    if ((dragging ? contains(rect, x, y) : !b.notes?.length && contains(b.visualBounds ?? rect, x, y)) &&
        (!fallback || b.beat.voice.index === voice)) fallback = { ...symbolAddress(b), note: 0 }
  }
  if (hit || empty || fallback) return hit ?? empty ?? fallback
  if (dragging) for (const [bar, box] of bars) if (contains(box, x, y)) return { bar, beat: 0, note: 0 }
}

export function scoreGesture(host, { hit, position, select, mode, moveString, hover, lastBar, clear, preview, begin }) {
  let drag
  const view = host.ownerDocument.defaultView
  function cancelPreview() {
    if (drag.frame === undefined) return
    view.cancelAnimationFrame(drag.frame)
    drag.frame = undefined
  }
  function finish(restore) {
    if (!drag) return false
    const { id, move, start } = drag
    cancelPreview()
    drag = undefined
    if (host.hasPointerCapture?.(id)) host.releasePointerCapture(id)
    if (move) hover(null)
    else if (restore && start) preview?.()
    return true
  }
  const cancel = () => finish(true)
  // Reuse the down or move hit on release unless the pointer or viewport
  // moved. Turning a note click into a broad drag hit can pick a rest in
  // another voice at the same x coordinate.
  function remember(e) {
    drag.x = e.clientX
    drag.y = e.clientY
    drag.left = host.scrollLeft
    drag.top = host.scrollTop
  }
  function stationary(e) {
    return Number.isFinite(e.clientX) && e.clientX === drag.x && e.clientY === drag.y &&
      host.scrollLeft === drag.left && host.scrollTop === drag.top
  }
  function startAt(start, extend) {
    const pos = position?.()
    const beats = mode() === 'beats'
    const keep = extend && pos && pos.selected !== false && (!beats || sameVoice(pos, start))
    return { anchor: keep ? pos.anchor : start.bar,
      ...(beats && { anchorBeat: keep ? pos.anchorBeat : start.beat }) }
  }
  host.onpointerdown = e => {
    if (!e.isPrimary || e.button !== 0 || begin?.() === false) return
    cancel()
    // Give native panning the whole gesture. Only a tap gets pointerup.
    if (e.pointerType === 'touch' && mode() === 'bars') {
      drag = { id: e.pointerId, tap: true }
      return
    }
    const start = hit(e)
    if (start === null) return // outside the paper, e.g. the scrollbar
    if (!start) {
      drag = { id: e.pointerId }
      return
    }
    e.preventDefault()
    host.focus({ preventScroll: true })
    const move = (mode() === 'string' || e.altKey) && start.inputString && start.note >= 0
    const origin = startAt(start, e.shiftKey)
    const last = { ...start, ...origin }
    if (move) select(last)
    drag = { id: e.pointerId, start, origin, move, last }
    if (!move) {
      remember(e)
      // A down and up in one frame need only the final selection. Painting
      // a provisional marker now would force layout in stationary() before
      // we can tell whether the paper scrolled under the pressed pointer.
      if (preview && view.requestAnimationFrame) {
        const press = drag
        drag.frame = view.requestAnimationFrame(() => {
          if (press !== drag || press.frame === undefined) return
          press.frame = undefined
          preview(press.last)
        })
      } else preview?.(last)
    }
    try { host.setPointerCapture?.(e.pointerId) }
    catch (error) {
      if (error.name !== 'NotFoundError') { cancel(); throw error }
    }
  }
  function extend(end) {
    if (!end) return
    if (mode() === 'beats') {
      if (!sameVoice(drag.start, end) || sameBeat(drag.last, end)) return
    } else {
      if (end.bar === drag.last.bar) return
      // The range spans the entire score. Keep the track and staff the
      // user started on, even while crossing another row of the ensemble.
      if (!sameVoice(drag.start, end))
        end = { ...drag.start, bar: end.bar, beat: 0, note: 0, inputString: undefined }
    }
    drag.last = { ...end, ...drag.origin }
    return drag.last
  }
  host.onpointermove = e => {
    if (!drag || drag.id !== e.pointerId || !drag.start) return
    if (!drag.move) {
      if (stationary(e)) return
      remember(e)
    }
    const end = hit(e, !drag.move)
    if (drag.move) hover(end?.inputString && sameBeat(drag.start, end) ? end : null)
    else if (extend(end)) {
      cancelPreview()
      preview?.(drag.last)
    }
  }
  host.onpointerup = e => {
    if (!drag || drag.id !== e.pointerId) return
    const { move, start, tap } = drag
    const end = start && !move && stationary(e) ? null : hit(e, !!start && !move)
    if (start && !move) extend(end)
    const { last } = drag
    finish(false)
    if (!start) {
      if (end === undefined) clear?.()
      else if (tap && end) select({ ...end, anchor: end.bar })
    } else if (!move) select(last)
    else if (end?.inputString && start.inputString !== end.inputString &&
        sameBeat(start, end) && sameBeat(start, position()) && start.note === position().note)
      moveString(position(), end.inputString)
  }
  host.onpointercancel = host.onlostpointercapture = e => {
    if (drag && drag.id === e.pointerId) cancel()
  }
  host.onclick = e => {
    if (e.detail === 3 && e.button === 0) {
      const selected = hit(e)
      if (selected?.track !== undefined) {
        const { track, staff } = selected
        select({ track, staff, bar: lastBar(), anchor: 0, voice: 0, beat: 0, note: 0, unit: 'bars' })
      }
      return
    }
    if (e.detail || e.pointerType || e.button !== 0) return
    const selected = hit(e)
    if (selected) select({ ...selected, ...startAt(selected, e.shiftKey) })
    else if (selected === undefined) clear?.()
  }
  return {
    cancel,
    destroy() {
      cancel()
      host.onclick = host.onpointerdown = host.onpointermove = host.onpointerup = null
      host.onpointercancel = host.onlostpointercapture = null
    },
  }
}
