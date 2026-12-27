/** What the cards of the Lanes screen share: a face, a time in large digits, the bars of a day. */

import type { ReadonlySignal } from '@preact/signals-react'
import { useEffect, useState } from 'react'
import { ACTIVITY_WORD } from '../../../lib/keeper-activity'
import { kSigil } from '../../../components/keeper-badge'
import { html } from '../../../lib/html'
import { lengthParts } from '../../../flow-views/duration'
import type { Faces } from '../../../flow-views/open-stage'
import { DAY_SLOTS, HALF_HOUR_SEC, turnSeconds, type DayCounts, type SceneKeeper } from '../../../flow-views/scene'

export function Face({ name, faces }: { readonly name: string; readonly faces: Faces }) {
  useEffect(() => { faces.want(name) }, [faces, name])
  const face = faces.loaded.value.get(name)
  return html`
    <span className="lk-face" aria-hidden="true">
      ${face === undefined ? kSigil(name) : html`<img src=${face.src} alt="" />`}
    </span>
  `
}

const pad = (part: number) => String(part).padStart(2, '0')

/** Counts on by itself, so the card around it is not drawn each second. */
export function TurnStatus({ keeper, clock }: { readonly keeper: SceneKeeper; readonly clock: ReadonlySignal<number> }) {
  const seconds = turnSeconds(keeper, clock.value)
  if (seconds === null) return html`<p className="lk-big lk-big--word">${ACTIVITY_WORD[keeper.activity]}</p>`
  return html`
    <p className="lk-big" role="timer" aria-label="이번 턴">
      ${lengthParts(seconds).map(({ digits, unit }) => html`
        <span key=${unit}>${digits}<small>${unit}</small></span>
      `)}
    </p>
  `
}

/** `14:30` */
export const hourOf = (unix: number) => {
  const at = new Date(unix * 1000)
  return `${pad(at.getHours())}:${pad(at.getMinutes())}`
}

const dayOf = (unix: number) => new Date(unix * 1000).setHours(0, 0, 0, 0)

/** `14:30`, `어제 14:30`, `12월 3일 14:30` */
export function momentOf(unix: number, now: number): string {
  const today = dayOf(now)
  if (dayOf(unix) === today) return hourOf(unix)
  if (dayOf(unix) === new Date(today).setDate(new Date(today).getDate() - 1)) return `어제 ${hourOf(unix)}`
  const at = new Date(unix * 1000)
  return `${at.getMonth() + 1}월 ${at.getDate()}일 ${hourOf(unix)}`
}

/** Up to when the Keepers and the flows were read, in Unix seconds. Null while they follow the server. */
export interface ReadUntil {
  readonly keepers: number | null
  readonly flows: number | null
}

/**
 * The part of the day that was counted: the whole of it, or from when and until when. Null when none was. `until` is
 * when the last answer came: the half hour it fell into was counted up to there.
 */
export function countedSpan(day: DayCounts, startsAt: number, until: number | null): string | null {
  const known = day.flatMap((count, i) => (count === null ? [] : [i]))
  const first = known[0]
  const last = known.at(-1)
  if (first === undefined || last === undefined) return null
  const now = startsAt + (DAY_SLOTS - 1) * HALF_HOUR_SEC
  const slotEnd = startsAt + (last + 1) * HALF_HOUR_SEC
  const end = until !== null ? Math.min(until, slotEnd) : last === DAY_SLOTS - 1 ? null : slotEnd
  const from = first === 0 ? null : `${momentOf(startsAt + first * HALF_HOUR_SEC, now)}부터`
  const to = end === null ? null : `${momentOf(end, now)}까지`
  return [from, to].filter((part) => part !== null).join(' ') || '지난 24시간'
}

/** `unit` counts what a bar holds: `57턴`, `128건`. A half hour nobody counted has no bar and no base. */
export function DayBars({ day, startsAt, until, unit, totalShown = false }: {
  readonly day: DayCounts
  readonly startsAt: number
  readonly until: number | null
  readonly unit: string
  /** The card already says the sum in large digits. */
  readonly totalShown?: boolean
}) {
  const [pointed, setPointed] = useState<number | null>(null)
  const known = day.filter((count) => count !== null)
  const most = Math.max(1, ...known)
  const total = known.reduce((sum, count) => sum + count, 0)
  const span = countedSpan(day, startsAt, until)
  const sum = span === null ? '모름' : `${total}${unit}`
  const count = pointed === null ? null : day[pointed] ?? null
  const at = startsAt + (pointed ?? 0) * HALF_HOUR_SEC
  return html`
    <figure className="lk-day" role="img" aria-label=${`${span ?? '지난 24시간'} ${sum}`} onPointerLeave=${() => setPointed(null)}>
      <div className="lk-bars">
        ${day.map((value, i) => html`
          <i key=${i} data-unknown=${value === null || undefined} onPointerEnter=${() => setPointed(i)}>
            ${value !== null && html`<b style=${{ height: `${(value / most) * 100}%` }}></b>`}
          </i>
        `)}
      </div>
      <figcaption>
        ${pointed === null
          ? html`<span>${span ?? '지난 24시간'}</span><span>${totalShown ? '지금' : sum}</span>`
          : html`<span>${hourOf(at)}–${hourOf(at + HALF_HOUR_SEC)}</span><span>${count === null ? '모름' : `${count}${unit}`}</span>`}
      </figcaption>
    </figure>
  `
}
