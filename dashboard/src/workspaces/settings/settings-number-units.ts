/**
 * A configured number read in the unit the server names: 300 seconds reads
 * 「5분」, 1073741824 bytes reads 「1 GiB」. An interval also draws how often
 * it fires in a window, before and after an edit. Nothing here reads a key
 * name; a number without a unit stays a bare number.
 */

import { type SyntheticEvent, useId } from 'react'
import type { ConfigFieldKind, ConfigNumberUnit } from '../../api/config-schema'
import { html } from '../../lib/html'
import './settings-number-units.css'

const SECONDS_PER_MINUTE = 60
const SECONDS_PER_HOUR = 3600
const SECONDS_PER_DAY = 86_400
const BYTES_PER_KIBIBYTE = 1024
const BINARY_PREFIXES = ['B', 'KiB', 'MiB', 'GiB', 'TiB'] as const

function trimmed(value: number, digits: number): string {
  return Number.isInteger(value) ? value.toLocaleString('ko-KR') : String(Number(value.toFixed(digits)))
}

/** The two largest non-zero parts of a duration: 「1시간 30분」. A smaller
 *  part left out makes it 「약」. */
export function formatSeconds(seconds: number): string {
  if (seconds < SECONDS_PER_MINUTE) return `${trimmed(seconds, 2)}초`
  const parts: [number, string][] = [
    [Math.floor(seconds / SECONDS_PER_DAY), '일'],
    [Math.floor((seconds % SECONDS_PER_DAY) / SECONDS_PER_HOUR), '시간'],
    [Math.floor((seconds % SECONDS_PER_HOUR) / SECONDS_PER_MINUTE), '분'],
    [seconds % SECONDS_PER_MINUTE, '초'],
  ]
  const first = parts.findIndex(([amount]) => amount > 0)
  const shown = parts.slice(first, first + 2).filter(([amount]) => amount > 0)
  const dropped = parts.slice(first + 2).some(([amount]) => amount > 0)
  const text = shown.map(([amount, label]) => `${trimmed(amount, 2)}${label}`).join(' ')
  return dropped ? `약 ${text}` : text
}

export function formatBytes(bytes: number): string {
  let value = bytes
  let prefix = 0
  while (value >= BYTES_PER_KIBIBYTE && prefix < BINARY_PREFIXES.length - 1) {
    value /= BYTES_PER_KIBIBYTE
    prefix += 1
  }
  return `${trimmed(value, 1)} ${BINARY_PREFIXES[prefix]}`
}

/** The number as a person reads it in its unit. */
export function formatNumberInUnit(value: number, unit: ConfigNumberUnit | null): string {
  switch (unit) {
    case 'seconds':
    case 'seconds_between':
      return formatSeconds(value)
    case 'days': return `${trimmed(value, 2)}일`
    case 'bytes': return formatBytes(value)
    case 'kibibytes': return formatBytes(value * BYTES_PER_KIBIBYTE)
    case 'tokens': return `${trimmed(value, 0)} 토큰`
    case 'pixels': return `${trimmed(value, 0)}px`
    case 'per_second': return `초당 ${trimmed(value, 2)}`
    case 'multiple': return `${trimmed(value, 2)}배`
    case 'percent': return `${trimmed(value, 2)}%`
    case 'count':
    case 'plain':
    case null:
      return trimmed(value, 4)
  }
}

/** The word an input box's number is counted in. Count and plain numbers
 *  need none. */
function unitWord(unit: ConfigNumberUnit): string | null {
  switch (unit) {
    case 'seconds':
    case 'seconds_between':
      return '초'
    case 'days': return '일'
    case 'bytes': return '바이트'
    case 'kibibytes': return 'KiB'
    case 'tokens': return '토큰'
    case 'pixels': return 'px'
    case 'per_second': return '/초'
    case 'multiple': return '배'
    case 'percent': return '%'
    case 'count':
    case 'plain':
      return null
  }
}

/** Whether the value reads in a larger unit than the box counts in. */
function readsLarger(value: number, unit: ConfigNumberUnit): boolean {
  switch (unit) {
    case 'seconds':
    case 'seconds_between':
      return value >= SECONDS_PER_MINUTE
    case 'bytes':
    case 'kibibytes':
      return value >= BYTES_PER_KIBIBYTE
    case 'days':
    case 'tokens':
    case 'pixels':
    case 'per_second':
    case 'multiple':
    case 'percent':
    case 'count':
    case 'plain':
      return false
  }
}

/** Beside a number box: its unit, and the value read in a larger unit when
 *  that says more (300 초 · 5분). */
export function NumberUnitSuffix({ value, unit }: { readonly value: number | null; readonly unit: ConfigNumberUnit }) {
  const word = unitWord(unit)
  if (word === null) return null
  return html`
    <span className="set-unit" data-testid="settings-number-unit">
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

/** The widest window the interval still draws as separate ticks in. One
 *  that runs more often than that fills the narrowest window as a band. */
function windowFor(interval: number) {
  return [...WINDOWS].reverse().find((w) => w.seconds / interval <= MAX_TICKS) ?? WINDOWS[0]
}

function runsIn(windowSeconds: number, interval: number): number {
  return Math.floor(windowSeconds / interval)
}

function Strip({ interval, windowSeconds, label }: {
  readonly interval: number
  readonly windowSeconds: number
  readonly label: string
}) {
  const runs = runsIn(windowSeconds, interval)
  const ticks = runs <= MAX_TICKS ? Array.from({ length: runs }, (_, i) => (i + 1) * interval) : null
  return html`
    <div className="set-interval-row">
      <span className="set-interval-label">${label}</span>
      <svg className="set-interval-strip" viewBox=${`0 0 ${windowSeconds} 10`} preserveAspectRatio="none" aria-hidden="true">
        <line x1="0" y1="10" x2=${windowSeconds} y2="10" className="set-interval-axis" />
        ${ticks === null
          ? html`<rect x="0" y="2" width=${windowSeconds} height="8" className="set-interval-band" />`
          : ticks.map((at) => html`<line key=${at} x1=${at} y1="2" x2=${at} y2="10" className="set-interval-tick" />`)}
      </svg>
      <span className="mono tnum set-interval-count">${runs.toLocaleString('ko-KR')}번</span>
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
    valid(current) && `지금 ${window.label}에 ${runsIn(window.seconds, current)}번`,
    changed && `바꾼 뒤 ${window.label}에 ${runsIn(window.seconds, next)}번`,
  ].filter(Boolean).join(', ')
  return html`
    <figure className="set-interval" role="img" aria-label=${`${description} 실행합니다`} data-testid="settings-interval-picture">
      <figcaption className="set-interval-caption">${window.label} 동안</figcaption>
      ${valid(current) && html`<${Strip} interval=${current} windowSeconds=${window.seconds} label="지금" />`}
      ${changed && html`<${Strip} interval=${next} windowSeconds=${window.seconds} label="바꾼 뒤" />`}
    </figure>
  `
}

/** A slider fits a number with both bounds closed, counted in steps a hand
 *  can move through. Bytes span too many orders of magnitude for one. */
function sliderFits(kind: Extract<ConfigFieldKind, { type: 'integer' | 'float' }>): boolean {
  const { min, max, min_exclusive } = kind.range
  if (min === null || max === null || min_exclusive || max <= min) return false
  switch (kind.unit) {
    case 'bytes':
    case 'kibibytes':
      return false
    case 'count':
    case 'tokens':
    case 'pixels':
    case 'seconds':
    case 'seconds_between':
    case 'days':
    case 'per_second':
    case 'multiple':
    case 'percent':
    case 'plain':
    case null:
      return true
  }
}

const FLOAT_SLIDER_STEPS = 100

/** Below a number field: the interval picture for something that repeats,
 *  and a slider with the default marked for a bounded number. */
export function NumberPicture({ kind, current, next, defaultValue, labelledBy, disabled, onChange }: {
  readonly kind: Extract<ConfigFieldKind, { type: 'integer' | 'float' }>
  readonly current: number | null
  readonly next: number | null
  readonly defaultValue: number | null
  readonly labelledBy: string
  readonly disabled: boolean
  readonly onChange: (value: number) => void
}) {
  const ticksId = useId()
  const slider = sliderFits(kind)
  const interval = kind.unit === 'seconds_between'
  if (!slider && !interval) return null
  const { min, max } = kind.range
  const step = kind.type === 'integer' ? 1 : ((max ?? 1) - (min ?? 0)) / FLOAT_SLIDER_STEPS
  const value = next ?? current ?? defaultValue ?? min ?? 0
  return html`
    <div className="set-number-picture">
      ${interval && html`<${IntervalPicture} current=${current} next=${next} />`}
      ${slider && html`
        <div className="set-number-slider">
          <span className="mono tnum">${formatNumberInUnit(min ?? 0, kind.unit)}</span>
          <input
            type="range"
            min=${min ?? undefined}
            max=${max ?? undefined}
            step=${step}
            value=${value}
            list=${defaultValue === null ? undefined : ticksId}
            aria-labelledby=${labelledBy}
            aria-valuetext=${formatNumberInUnit(value, kind.unit)}
            disabled=${disabled}
            onInput=${(event: SyntheticEvent) => onChange(Number((event.target as HTMLInputElement).value))}
          />
          <span className="mono tnum">${formatNumberInUnit(max ?? 0, kind.unit)}</span>
          ${defaultValue !== null && html`
            <datalist id=${ticksId}><option value=${defaultValue} label="기본값" /></datalist>
            <span className="set-number-default">기본값 ${formatNumberInUnit(defaultValue, kind.unit)}</span>
          `}
        </div>
      `}
    </div>
  `
}
