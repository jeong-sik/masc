/**
 * A day drawn as a line, with handles on it for the times something runs.
 *
 * Pressing or dragging anywhere on the line moves the nearest handle by five minutes, or by one with Shift. A handle
 * with the focus moves with the arrow keys the same way, and by an hour with Page Up and Page Down.
 */
import { useRef, useState, type KeyboardEvent, type PointerEvent } from 'react'
import { html } from '../../lib/html'
import { isImeComposing } from '../../lib/keyboard'
import { SECONDS_PER_DAY, SECONDS_PER_MINUTE } from '../../lib/format-time'
import { clockWords } from './schedule-words'
import { MINUTE_MS } from './schedule-zone'
import './schedule-when.css'

const DAY_MINUTES = SECONDS_PER_DAY / SECONDS_PER_MINUTE
const RULER_STEP = 5
const HOUR = 60
const NAMED_HOURS = [0, 6, 12, 18, 24].map((hour) => ({ name: `${hour}시`, at: hour / 24 }))
// A press that moves less than this many pixels only takes hold of the handle.
const HOLD_SLACK = 3

/** Where something stands on a line, as a part of its length. */
const place = (at: number) => ({ insetInlineStart: `${at * 100}%` })

/** The names under a line. The handles say the same to a screen reader, so it is not read these. */
export function RulerNames({ names }: { readonly names: readonly { readonly name: string; readonly at: number }[] }) {
  return html`
    <div className="wk-ruler-names" aria-hidden="true">
      ${names.map(({ name, at }) => html`<span key=${name} style=${place(at)}>${name}</span>`)}
    </div>
  `
}

/** The first step of the ruler that is still to come. Late at night it is tomorrow's. */
export function soonestStep(now: number): number {
  const step = RULER_STEP * MINUTE_MS
  return (Math.floor(now / step) + 1) * step
}

/** The time a key moves to, or null for a key that moves nothing. An arrow goes to the next step, on from a time between two. */
function timeByKey(event: KeyboardEvent, time: number): number | null {
  switch (event.key) {
    case 'ArrowRight':
    case 'ArrowUp':
      return event.shiftKey ? time + 1 : (Math.floor(time / RULER_STEP) + 1) * RULER_STEP
    case 'ArrowLeft':
    case 'ArrowDown':
      return event.shiftKey ? time - 1 : (Math.ceil(time / RULER_STEP) - 1) * RULER_STEP
    case 'PageUp':
      return time + HOUR
    case 'PageDown':
      return time - HOUR
    case 'Home':
      return 0
    case 'End':
      return DAY_MINUTES - RULER_STEP
    default:
      return null
  }
}

export function TimeRuler({ times, marks = [], from = 0, label, disabled, onMove }: {
  /** Minutes of the day that can be moved. */
  readonly times: readonly number[]
  /** Minutes of the day it also runs at, which follow from the times. */
  readonly marks?: readonly number[]
  /** No time can stand before this minute, which is one of the ruler's steps. */
  readonly from?: number
  readonly label: string
  readonly disabled: boolean
  readonly onMove: (index: number, dayMinute: number) => void
}) {
  const line = useRef<HTMLDivElement>(null)
  const handles = useRef<(HTMLDivElement | null)[]>([])
  const press = useRef<{ readonly index: number; readonly x: number; moving: boolean } | null>(null)
  const [held, setHeld] = useState<number | null>(null)

  const minuteUnder = (event: PointerEvent) => {
    const box = line.current?.getBoundingClientRect()
    if (!box?.width) return null
    const step = event.shiftKey ? 1 : RULER_STEP
    const minute = Math.round(((event.clientX - box.left) / box.width) * (DAY_MINUTES / step)) * step
    return Math.min(DAY_MINUTES - step, Math.max(from, minute))
  }

  const hold = (event: PointerEvent<HTMLDivElement>) => {
    const minute = minuteUnder(event)
    // Ctrl with a click opens the menu of a Mac, which keeps the release.
    if (disabled || event.button !== 0 || event.ctrlKey || minute === null) return
    const onHandle = handles.current.findIndex((handle) => handle?.contains(event.target as Node))
    const index = onHandle >= 0 ? onHandle : times.reduce(
      (best, time, i) => (Math.abs(time - minute) < Math.abs((times[best] ?? 0) - minute) ? i : best), 0,
    )
    event.preventDefault()
    event.currentTarget.setPointerCapture(event.pointerId)
    handles.current[index]?.focus({ preventScroll: true })
    press.current = { index, x: event.clientX, moving: onHandle < 0 }
    setHeld(index)
    if (onHandle < 0) onMove(index, minute)
  }

  const drag = (event: PointerEvent) => {
    const now = press.current
    if (now === null) return
    if (!now.moving && Math.abs(event.clientX - now.x) < HOLD_SLACK) return
    now.moving = true
    const minute = minuteUnder(event)
    if (minute !== null && minute !== times[now.index]) onMove(now.index, minute)
  }

  const letGo = () => {
    press.current = null
    setHeld(null)
  }

  const byKey = (event: KeyboardEvent, index: number, time: number) => {
    const to = timeByKey(event, time)
    if (disabled || to === null || event.altKey || event.ctrlKey || event.metaKey || isImeComposing(event)) return
    event.preventDefault()
    const next = Math.min(DAY_MINUTES - 1, Math.max(from, to))
    if (next !== time) onMove(index, next)
  }

  return html`
    <div className="wk-ruler" data-disabled=${disabled || undefined}
      onPointerDown=${hold} onPointerMove=${drag} onPointerUp=${letGo} onPointerCancel=${letGo} onLostPointerCapture=${letGo}>
      <div ref=${line} className="wk-ruler-line wk-ruler-day">
        ${from > 0 && html`<span className="wk-ruler-past" style=${{ inlineSize: `${(from / DAY_MINUTES) * 100}%` }} />`}
        ${marks.map((mark) => html`<span key=${mark} className="wk-ruler-mark" style=${place(mark / DAY_MINUTES)} />`)}
        ${times.map((time, index) => html`
          <div key=${index} ref=${(node: HTMLDivElement | null) => { handles.current[index] = node }}
            className="wk-ruler-handle" style=${place(time / DAY_MINUTES)} data-held=${held === index || undefined}
            role="slider" tabIndex=${disabled ? -1 : 0} aria-disabled=${disabled || undefined}
            aria-label=${times.length > 1 ? `${label} ${index + 1}` : label}
            aria-valuemin=${from} aria-valuemax=${DAY_MINUTES - 1} aria-valuenow=${time}
            aria-valuetext=${clockWords(Math.floor(time / HOUR), time % HOUR)}
            onKeyDown=${(event: KeyboardEvent) => byKey(event, index, time)}>
            <output aria-hidden="true">${clockWords(Math.floor(time / HOUR), time % HOUR)}</output>
          </div>
        `)}
      </div>
      <${RulerNames} names=${NAMED_HOURS} />
    </div>
  `
}
