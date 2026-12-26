/** The fields a time is set in: a clock, a date and the seven days of a week. */
import { useRef, useState, type MouseEvent, type PointerEvent, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { dayName, LAST_DAY, WEEK_DAYS, type WeekDay } from './schedule-calendar'
import { clockWords } from './schedule-words'

export const textOf = (event: SyntheticEvent) => (event.currentTarget as HTMLInputElement | HTMLSelectElement).value

export interface Marked {
  readonly disabled: boolean
  /** The id of what is wrong with the time, on the control that can put it right. */
  readonly problemId: string | undefined
}

export const marking = (problemId: string | undefined) => ({
  name: 'when',
  'aria-invalid': problemId !== undefined || undefined,
  'aria-describedby': problemId,
})

/** The time in figures: it reads out what the ruler sets, and takes a time that is typed. */
export function ClockInput({ label, dayMinute, second = 0, disabled, onChange, ...rest }: {
  readonly label: string
  readonly dayMinute: number
  readonly second?: number
  readonly disabled: boolean
  readonly onChange: (dayMinute: number, second: number) => void
}) {
  // A field that began with seconds keeps them to set: they pass zero while 05 is typed.
  const [toSecond] = useState(second !== 0)
  return html`
    <input ...${rest} type="time" className="wk-input tnum wk-when-clock" aria-label=${label} disabled=${disabled}
      step=${toSecond || second !== 0 ? 1 : 60} value=${clockWords(Math.floor(dayMinute / 60), dayMinute % 60, second)}
      onChange=${(event: SyntheticEvent) => {
        const [hour, minute, seconds] = textOf(event).split(':')
        if (hour && minute) onChange(Number(hour) * 60 + Number(minute), Number(seconds ?? 0))
      }} />
  `
}

/**
 * A date in figures, as `2027-01-04`. A day before `today` is only shown, for 2027 is typed by way of the year 202, and
 * the browser sends no form with it.
 */
export function DateInput({ label, day, today, disabled, onPick, onClear }: {
  readonly label: string
  readonly day: string
  /** Null when only the server can read the region's calendar. */
  readonly today: string | null
  readonly disabled: boolean
  readonly onPick: (day: string) => void
  readonly onClear?: () => void
}) {
  const [typed, setTyped] = useState<string | null>(null)
  return html`
    <input type="date" className="wk-input tnum wk-when-date" aria-label=${label} disabled=${disabled}
      min=${today === null || (day !== '' && day < today) ? undefined : today} max=${LAST_DAY}
      value=${typed ?? day} onBlur=${() => setTyped(null)}
      onChange=${(event: SyntheticEvent) => {
        const text = textOf(event)
        setTyped(text)
        if (text === '') onClear?.()
        else if ((today === null || text >= today) && text.length === LAST_DAY.length) onPick(text)
      }} />
  `
}

/** Seven days in a row. A press turns one on or off, and sweeping on from it does the same to every day it passes. */
export function WeekDayPicker({ days, disabled, problemId, onChange }: Marked & {
  readonly days: readonly WeekDay[]
  readonly onChange: (days: readonly WeekDay[]) => void
}) {
  const sweep = useRef<{ readonly before: readonly WeekDay[]; readonly from: number; readonly on: boolean; at: number } | null>(null)
  const swept = useRef(false)
  const indexUnder = (event: PointerEvent<HTMLElement>) => {
    const box = event.currentTarget.getBoundingClientRect()
    const index = Math.floor(((event.clientX - box.left) / box.width) * WEEK_DAYS.length)
    return Math.min(WEEK_DAYS.length - 1, Math.max(0, index))
  }
  const press = (event: PointerEvent<HTMLElement>) => {
    const from = indexUnder(event)
    const day = WEEK_DAYS[from]
    swept.current = false
    sweep.current = disabled || event.button !== 0 || day === undefined
      ? null : { before: days, from, on: !days.includes(day), at: from }
  }
  const move = (event: PointerEvent<HTMLElement>) => {
    // The press may have ended outside the row.
    if (event.buttons === 0) sweep.current = null
    const to = indexUnder(event)
    if (sweep.current === null || sweep.current.at === to) return
    const { before, from, on } = sweep.current
    sweep.current.at = to
    swept.current = true
    event.currentTarget.setPointerCapture(event.pointerId)
    onChange(WEEK_DAYS.filter((day, i) => (i >= Math.min(from, to) && i <= Math.max(from, to) ? on : before.includes(day))))
  }
  const end = () => { sweep.current = null }
  return html`
    <div className="wk-when-week" role="group" aria-label="요일"
      onPointerDown=${press} onPointerMove=${move} onPointerUp=${end} onPointerCancel=${end}
      onClick=${(event: MouseEvent<HTMLElement>) => {
        // The click that ends a sweep changes nothing more. A key's click has no such press behind it.
        if (swept.current && event.detail !== 0) return
        const button = event.target instanceof Element ? event.target.closest<HTMLElement>('[data-day]') : null
        const day = WEEK_DAYS.find((known) => String(known) === button?.dataset.day)
        if (day !== undefined) onChange(days.includes(day) ? days.filter((known) => known !== day) : [...days, day])
      }}>
      ${WEEK_DAYS.map((day, i) => html`
        <button key=${day} type="button" data-day=${day} ...${i === 0 ? marking(problemId) : {}} disabled=${disabled}
          aria-pressed=${days.includes(day)}
        ><span aria-hidden="true">${dayName(day)}</span><span className="sr-only">${dayName(day)}요일</span></button>
      `)}
    </div>
  `
}
