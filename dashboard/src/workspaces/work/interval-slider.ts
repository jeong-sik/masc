/** An interval on a slider that stops at the ones people ask for, from a minute to a week. */
import type { KeyboardEvent, SyntheticEvent } from 'react'
import { SECONDS_PER_DAY, SECONDS_PER_HOUR, SECONDS_PER_MINUTE } from '../../lib/format-time'
import { html } from '../../lib/html'
import { isUnmodifiedKeyDown } from '../../lib/keyboard'
import { intervalAmount } from './schedule-words'
import { RulerNames } from './time-ruler'

export const INTERVAL_STOPS: readonly number[] = [
  ...[1, 2, 3, 5, 10, 15, 20, 30].map((n) => n * SECONDS_PER_MINUTE),
  ...[1, 2, 3, 4, 6, 8, 12].map((n) => n * SECONDS_PER_HOUR),
  ...[1, 2, 3, 7].map((n) => n * SECONDS_PER_DAY),
]
const LAST_STOP = INTERVAL_STOPS.length - 1

function words(seconds: number): string {
  const { amount, unit } = intervalAmount(seconds)
  return `${amount}${unit.word}`
}

/** Where an interval stands on the slider, in stops. One between two stops stands between them. */
export function intervalPosition(seconds: number): number {
  const above = INTERVAL_STOPS.findIndex((stop) => stop >= seconds)
  if (above === 0) return 0
  if (above === -1) return LAST_STOP
  const [low, high] = [INTERVAL_STOPS[above - 1] ?? 1, INTERVAL_STOPS[above] ?? 1]
  return above - 1 + Math.log(seconds / low) / Math.log(high / low)
}

// Every fourth stop or so is named, which is what fits a phone.
const NAMED_STOPS = [SECONDS_PER_MINUTE, 10 * SECONDS_PER_MINUTE, SECONDS_PER_HOUR, 6 * SECONDS_PER_HOUR, SECONDS_PER_DAY, 7 * SECONDS_PER_DAY]
  .map((seconds) => ({ name: words(seconds), at: intervalPosition(seconds) / LAST_STOP }))

/** The next stop an arrow key goes to, which past the last one is none. */
function stopByKey(key: string, seconds: number): number | undefined | null {
  switch (key) {
    case 'ArrowRight':
    case 'ArrowUp':
      return INTERVAL_STOPS.find((stop) => stop > seconds)
    case 'ArrowLeft':
    case 'ArrowDown':
      return INTERVAL_STOPS.filter((stop) => stop < seconds).at(-1)
    default:
      return null
  }
}

export function IntervalSlider({ seconds, disabled, onChange }: {
  /** Null while no interval is set. */
  readonly seconds: number | null
  readonly disabled: boolean
  readonly onChange: (seconds: number) => void
}) {
  const toStop = (stop: number | undefined) => {
    if (stop !== undefined && stop !== seconds) onChange(stop)
  }
  return html`
    <div className="wk-ruler">
      <div className="wk-ruler-line wk-when-interval" style=${{ '--ruler-steps': LAST_STOP }}>
        <input type="range" aria-label="반복 간격" disabled=${disabled} min="0" max=${LAST_STOP} step="any"
          value=${seconds === null ? 0 : intervalPosition(seconds)}
          aria-valuetext=${seconds === null ? '정하지 않음' : words(seconds)}
          onChange=${(event: SyntheticEvent) => toStop(INTERVAL_STOPS[Math.round(Number((event.currentTarget as HTMLInputElement).value))])}
          onKeyDown=${(event: KeyboardEvent) => {
            if (!isUnmodifiedKeyDown(event)) return
            const stop = stopByKey(event.key, seconds ?? 0)
            if (stop === null) return
            event.preventDefault()
            toStop(stop)
          }} />
      </div>
      <${RulerNames} names=${NAMED_STOPS} />
    </div>
  `
}
