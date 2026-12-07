// An attention row's age and time to expiry at the moment it is looked at,
// and how many rows the queue shows before it is opened.
//
// The queue is built when Pulse reads its sources, and a row kept the times
// it had then until the next read: a held tool call still said "3분 후 만료"
// after it had expired. The list also stopped at ten rows without saying so,
// so an eleventh failing Keeper was on no screen.
//
// A row carries the instants (`sinceSec`, `expiresAtSec`) and the times are
// computed here from the shared clock. An age computed when the queue was
// built is true only against that moment's clock, and Pulse has no single
// such moment: one source's answer redraws the queue before the rest arrive.

import { html } from '../../lib/html'
import { nowSecondsSignal, useNowSecondsTicker } from '../../lib/now-signal'
import { formatApprovalExpiry, formatRelativeAge } from './pulse-model'
import type { PulseAttentionItem } from './types'

type AttentionInstants = Pick<PulseAttentionItem, 'sinceSec' | 'expiresAtSec'>

export interface AttentionTimes {
  /** Whole seconds since the row began; `null` when the row names no start. */
  readonly ageSec: number | null
  /** Whole seconds until the wait times out, negative once past; `null` when it names no timeout. */
  readonly expiresInSec: number | null
}

/** The row's times at `nowSec`, in whole seconds: the shared clock reads
 *  fractions and the labels print the number they are given. A row stamped
 *  later than this clock reads as just begun, not as a negative age. */
export function attentionTimesAt(item: AttentionInstants, nowSec: number): AttentionTimes {
  return {
    ageSec: item.sinceSec === null ? null : Math.max(0, Math.round(nowSec - item.sinceSec)),
    expiresInSec: item.expiresAtSec === null ? null : Math.round(item.expiresAtSec - nowSec),
  }
}

/** Rows the queue shows before it is opened. */
export const ATTENTION_PREVIEW_ROWS = 10

export function attentionRowsShown<T>(items: readonly T[], expanded: boolean): readonly T[] {
  return expanded ? items : items.slice(0, ATTENTION_PREVIEW_ROWS)
}

/** How many rows the closed queue leaves out. */
export function attentionRowsHidden(total: number): number {
  return Math.max(0, total - ATTENTION_PREVIEW_ROWS)
}

/** A row's age and expiry, kept current by the shared 5 s clock. Only these
 *  pills are drawn again on a tick, not Pulse. */
export function AttentionClock({
  item,
  ageTitle,
}: {
  readonly item: AttentionInstants
  readonly ageTitle?: string
}) {
  useNowSecondsTicker()
  const { ageSec, expiresInSec } = attentionTimesAt(item, nowSecondsSignal.value)
  return html`
    <span
      className="pulse-pill"
      data-testid="pulse-attn-age"
      title=${ageTitle}
      aria-label=${ageTitle ? `${formatRelativeAge(ageSec)} (${ageTitle})` : undefined}
    >${formatRelativeAge(ageSec)}</span>
    ${expiresInSec !== null && html`
      <span className="pulse-pill" data-testid="pulse-attn-expiry" data-tone=${expiresInSec > 0 ? 'warn' : 'bad'}>
        ${formatApprovalExpiry(expiresInSec)}
      </span>
    `}
  `
}
