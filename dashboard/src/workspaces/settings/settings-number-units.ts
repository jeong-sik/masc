/**
 * Pictures for a configured number: its unit beside the box, how often an
 * interval fires in a window before and after an edit, and a slider for a
 * bounded number with its default marked. A number with no known value gets
 * no slider; the slider never stands in a value the field does not hold.
 */

import { type KeyboardEvent, type SyntheticEvent, useId } from 'react'
import type { ConfigFieldKind, ConfigNumberUnit } from '../../api/config-schema'
import { html } from '../../lib/html'
import {
  formatNumberInUnit, formatSeconds, readsLarger, SECONDS_PER_DAY, SECONDS_PER_HOUR, SECONDS_PER_MINUTE, unitWord,
} from './settings-number-format'
import './settings-number-units.css'

/** Beside a number box: its unit, and the value read in a larger unit when
 *  that says more (300 초 · 5분). The box names this by `id` in
 *  aria-describedby, so a screen reader reads the unit with the number. */
export function NumberUnitSuffix({ id, value, unit }: {
  readonly id: string
  readonly value: number | null
  readonly unit: ConfigNumberUnit
}) {
  const word = unitWord(unit)
  if (word === null) return null
  return html`
    <span id=${id} className="set-unit" data-testid="settings-number-unit">
      ${word}${value !== null && readsLarger(value, unit) && html`
        <span className="set-unit-read"> · ${formatNumberInUnit(value, unit)}</span>
      `}
    </span>
  `
}

// A strip shows at most this many ticks; denser runs draw as a filled band.
const MAX_TICKS = 60
const WINDOWS = [
  { seconds: SECONDS_PER_MINUTE, label: '1분' },
  { seconds: SECONDS_PER_HOUR, label: '1시간' },
  { seconds: SECONDS_PER_DAY, label: '하루' },
] as const
type IntervalWindow = (typeof WINDOWS)[number]

/** The widest window the interval still draws as separate ticks in. One
 *  that runs more often than that fills the narrowest window as a band. */
function windowFor(interval: number): IntervalWindow {
  return [...WINDOWS].reverse().find((w) => w.seconds / interval <= MAX_TICKS) ?? WINDOWS[0]
}

function runsIn(window: IntervalWindow, interval: number): number {
  return Math.floor(window.seconds / interval)
}

/** How often an interval fires in the window, or, when it waits longer than
 *  the window, how long it waits. */
function rate(window: IntervalWindow, interval: number): string {
  const runs = runsIn(window, interval)
  return runs > 0 ? `${window.label}에 ${runs.toLocaleString('ko-KR')}번` : `${formatSeconds(interval)}마다 한 번`
}

function Strip({ interval, window, label }: {
  readonly interval: number
  readonly window: IntervalWindow
  readonly label: string
}) {
  const runs = runsIn(window, interval)
  const ticks = runs <= MAX_TICKS ? Array.from({ length: runs }, (_, i) => (i + 1) * interval) : null
  return html`
    <div className="set-interval-row">
      <span className="set-interval-label">${label}</span>
      <svg className="set-interval-strip" viewBox=${`0 0 ${window.seconds} 10`} preserveAspectRatio="none" aria-hidden="true">
        <line x1="0" y1="10" x2=${window.seconds} y2="10" className="set-interval-axis" />
        ${ticks === null
          ? html`<rect x="0" y="2" width=${window.seconds} height="8" className="set-interval-band" />`
          : ticks.map((at) => html`<line key=${at} x1=${at} y1="2" x2=${at} y2="10" className="set-interval-tick" />`)}
      </svg>
      <span className="mono tnum set-interval-count">
        ${runs > 0 ? `${runs.toLocaleString('ko-KR')}번` : `${formatSeconds(interval)}마다`}
      </span>
    </div>
  `
}

/** How often an interval fires in one window, now and after the edit. Both
 *  strips share the window, so a shorter interval draws denser ticks. */
export function IntervalPicture({ current, next }: { readonly current: number | null; readonly next: number | null }) {
  const valid = (value: number | null): value is number => value !== null && Number.isFinite(value) && value > 0
  const shown = [current, next].filter(valid)
  if (shown.length === 0) return null
  const window = windowFor(Math.min(...shown))
  const changed = valid(next) && next !== current
  const description = [
    valid(current) && `지금 ${rate(window, current)}`,
    changed && `바꾼 뒤 ${rate(window, next)}`,
  ].filter(Boolean).join(', ')
  return html`
    <figure className="set-interval" role="img" aria-label=${`${description} 실행합니다`} data-testid="settings-interval-picture">
      <figcaption className="set-interval-caption">${window.label} 동안</figcaption>
      ${valid(current) && html`<${Strip} interval=${current} window=${window} label="지금" />`}
      ${changed && html`<${Strip} interval=${next} window=${window} label="바꾼 뒤" />`}
    </figure>
  `
}

type NumberKind = Extract<ConfigFieldKind, { type: 'integer' | 'float' }>

// A slider moves through about this many positions.
const SLIDER_POSITIONS = 100
// A range more than this many times the value (or than 1, for a value under
// 1) leaves the value in a corner a drag cannot reach, so it gets no slider.
const SLIDER_SPAN_PER_VALUE = 1000
// Page Up and Page Down move this many steps.
const PAGE_STEPS = 10
// A position this close to a grid point is on it; division leaves 0.3 / 0.01
// at 29.999999999999996.
const GRID_TOLERANCE = 1e-9

interface SliderScale {
  readonly step: number
  /** Rounds a dragged position to the grid, inside the field's bounds. A
   *  position at a bound (Home, End, a drag to either end) is that bound,
   *  on the grid or not. */
  readonly snap: (position: number) => number
  /** The grid point `steps` away from `value`; from a value between two
   *  points, the first step lands on the next point that way. */
  readonly stepFrom: (value: number, steps: number) => number
}

/**
 * A slider for a number with both bounds closed. Its grid is a power of ten
 * (1, 0.1, 0.01…), so round values such as a default of 60 sit on it and a
 * drag never writes 6.00099. The slider's ends are the field's own bounds and
 * its `step` is "any", so the thumb stands exactly where the value is, on
 * the grid or not; a drag and the arrow keys move to grid points. Bytes,
 * plain numbers (a port) and ranges far wider than the value get none.
 */
export function sliderScale(kind: NumberKind, reference: number): SliderScale | null {
  const { min, max, min_exclusive } = kind.range
  if (min === null || max === null || min_exclusive || max <= min) return null
  switch (kind.unit) {
    case 'bytes':
    case 'kibibytes':
    case 'plain':
      return null
    case 'count':
    case 'tokens':
    case 'pixels':
    case 'seconds':
    case 'seconds_between':
    case 'days':
    case 'per_second':
    case 'multiple':
    case 'percent':
    case null:
      break
  }
  const span = max - min
  if (span > SLIDER_SPAN_PER_VALUE * Math.max(Math.abs(reference), 1)) return null
  const power = 10 ** Math.floor(Math.log10(span / SLIDER_POSITIONS))
  const step = kind.type === 'integer' ? Math.max(1, power) : power
  const decimals = Math.max(0, -Math.floor(Math.log10(step)))
  const inside = (index: number) => Math.min(max, Math.max(min, Number((index * step).toFixed(decimals))))
  return {
    step,
    snap: (position) => position <= min ? min : position >= max ? max : inside(Math.round(position / step)),
    stepFrom: (value, steps) => {
      const position = value / step
      const nearest = Math.round(position)
      const from = Math.abs(position - nearest) < GRID_TOLERANCE
        ? nearest
        : steps > 0 ? Math.floor(position) : Math.ceil(position)
      return inside(from + steps)
    },
  }
}

/** How many grid steps a key moves the slider, or null for a key it leaves
 *  to the browser (Home, End, Tab). */
function keySteps(key: string): number | null {
  switch (key) {
    case 'ArrowUp':
    case 'ArrowRight':
      return 1
    case 'ArrowDown':
    case 'ArrowLeft':
      return -1
    case 'PageUp':
      return PAGE_STEPS
    case 'PageDown':
      return -PAGE_STEPS
    default:
      return null
  }
}

/** Below a number field: the interval picture for something that repeats,
 *  and a slider with the default marked for a bounded number. `written` is
 *  what the file holds after the save and moves the slider; `after` is what
 *  the server then uses, which an environment variable may still decide. */
export function NumberPicture({ kind, current, written, after, defaultValue, labelledBy, disabled, onChange }: {
  readonly kind: NumberKind
  readonly current: number | null
  readonly written: number | null
  readonly after: number | null
  readonly defaultValue: number | null
  readonly labelledBy: string
  readonly disabled: boolean
  readonly onChange: (value: number) => void
}) {
  const ticksId = useId()
  // A drag or key that lands on the value the file will hold stages nothing.
  // Staged, the same number would still write the key, and where the value
  // comes from would turn from the default or a variable into the file.
  const move = (next: number) => {
    if (next !== written) onChange(next)
  }
  const interval = kind.unit === 'seconds_between'
  const value = written
  const reference = defaultValue ?? value
  const { min, max } = kind.range
  // A slider can only stand inside its range. A value outside it (the file
  // holds one the server refuses) would put the thumb at a bound while it
  // reads the real number, so the box and its error speak alone.
  const outside = value !== null && ((min !== null && value < min) || (max !== null && value > max))
  const scale = value === null || reference === null || outside ? null : sliderScale(kind, reference)
  if (scale === null && !interval) return null
  return html`
    <div className="set-number-picture">
      ${interval && html`<${IntervalPicture} current=${current} next=${after} />`}
      ${scale !== null && value !== null && min !== null && max !== null && html`
        <div className="set-number-slider">
          <span className="mono tnum">${formatNumberInUnit(min, kind.unit)}</span>
          <input
            type="range"
            min=${min}
            max=${max}
            step="any"
            value=${value}
            list=${defaultValue === null ? undefined : ticksId}
            aria-labelledby=${labelledBy}
            aria-valuetext=${formatNumberInUnit(value, kind.unit)}
            disabled=${disabled}
            onInput=${(event: SyntheticEvent) => move(scale.snap(Number((event.target as HTMLInputElement).value)))}
            onKeyDown=${(event: KeyboardEvent) => {
              const steps = keySteps(event.key)
              if (steps === null) return
              event.preventDefault()
              move(scale.stepFrom(value, steps))
            }}
          />
          <span className="mono tnum">${formatNumberInUnit(max, kind.unit)}</span>
          ${defaultValue !== null && html`
            <datalist id=${ticksId}><option value=${defaultValue} label="기본값" /></datalist>
            <span className="set-number-default">기본값 ${formatNumberInUnit(defaultValue, kind.unit)}</span>
          `}
        </div>
      `}
    </div>
  `
}
