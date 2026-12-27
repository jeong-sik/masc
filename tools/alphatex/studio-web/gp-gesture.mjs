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

export function findSymbol(beats, bars, x, y, profile, voice) {
  let hit, empty, fallback
  for (const b of beats) {
    const rect = b.realBounds
    const near = rect && x >= rect.x && x < rect.x + rect.w
    if (near) {
      const lines = strings(b, profile)
      if (lines) {
        const inputString = Math.round((y - lines.y) / lines.step) + 1
        if (inputString >= 1 && inputString <= lines.count) {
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
    if (contains(rect, x, y) && (!fallback || b.beat.voice.index === voice)) fallback = { ...symbolAddress(b), note: 0 }
  }
  if (hit || empty || fallback) return hit ?? empty ?? fallback
  for (const [bar, box] of bars) if (contains(box, x, y)) return { bar, beat: 0, note: 0 }
}

export function scoreGesture(host, { hit, position, select, mode, moveString, hover, lastBar }) {
  let drag
  function cancel() {
    if (!drag) return
    drag = undefined
    hover(null)
  }
  function startAt(start, extend) {
    const pos = position()
    const beats = mode() === 'beats'
    const keep = extend && (!beats || sameVoice(pos, start))
    return { anchor: keep ? pos.anchor : start.bar,
      ...(beats && { anchorBeat: keep ? pos.anchorBeat : start.beat }) }
  }
  host.onpointerdown = e => {
    if (!e.isPrimary || e.button !== 0 || e.pointerType === 'touch' && mode() === 'bars') return
    const start = hit(e)
    if (!start) return
    e.preventDefault()
    host.focus({ preventScroll: true })
    const move = (mode() === 'string' || e.altKey) && start.inputString && start.note >= 0
    const origin = startAt(start, e.shiftKey)
    select({ ...start, ...origin })
    host.setPointerCapture(e.pointerId)
    drag = { id: e.pointerId, start, origin, move, last: start }
  }
  host.onpointermove = e => {
    if (drag?.id !== e.pointerId) return
    const end = hit(e)
    if (drag.move) {
      hover(end?.inputString && sameBeat(drag.start, end) ? end : null)
      return
    }
    if (!end) return
    if (mode() === 'beats') {
      if (!sameVoice(drag.start, end) || sameBeat(drag.last, end)) return
    } else if (end.bar === drag.last.bar) return
    drag.last = end
    select({ ...end, ...drag.origin })
  }
  host.onpointerup = e => {
    const end = hit(e)
    if (drag?.id === e.pointerId) {
      const { move, start } = drag
      cancel()
      if (move && end?.inputString && start.inputString !== end.inputString
          && sameBeat(start, end) && sameBeat(start, position()) && start.note === position().note)
        moveString(position(), end.inputString)
    } else if (end && e.isPrimary && e.pointerType === 'touch' && mode() === 'bars')
      select({ ...end, anchor: end.bar })
  }
  host.onpointercancel = host.onlostpointercapture = cancel
  host.onclick = e => {
    if (e.detail === 3 && e.button === 0) {
      const selected = hit(e)
      if (selected?.track !== undefined) {
        const { track, staff } = selected
        select({ track, staff, bar: lastBar(), anchor: 0, voice: 0, beat: 0, note: 0, unit: 'bars' })
      }
      return
    }
    if (e.detail || e.pointerType) return
    const selected = hit(e)
    if (selected) select({ ...selected, ...startAt(selected, e.shiftKey) })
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
