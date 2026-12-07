// What a verification row of the ⌘T quick peek says under its title.
//
// The row named the Task and who submitted it. How long it had waited and
// what the review had come to were in the server's answer and not on the row,
// so a request whose review had stopped looked like every other.

import { html } from '../lib/html'
import { formatDuration } from '../lib/format-time'
import { nowSecondsSignal, useNowSecondsTicker } from '../lib/now-signal'
import { reviewObservationDetail, reviewObservationLabel } from '../lib/review-observation'
import type { PendingVerificationItem } from './shell-state'

const MS_PER_SECOND = 1000

type VerificationMetaSource = Pick<PendingVerificationItem, 'worker' | 'waitingSinceMs' | 'review'>

/** The row's facts at `nowMs`, in reading order. A fact the row does not carry is left out. */
export function verificationMetaParts(item: VerificationMetaSource, nowMs: number): readonly string[] {
  const parts: string[] = []
  if (item.worker !== null) parts.push(`by=${item.worker}`)
  if (item.waitingSinceMs !== null) {
    parts.push(`${formatDuration(Math.max(0, (nowMs - item.waitingSinceMs) / MS_PER_SECOND))}째 대기`)
  }
  const review = reviewObservationLabel(item.review)
  if (review !== null) parts.push(review)
  return parts
}

/** The row's meta line, kept current by the shared 5 s clock. Only this
 *  element is drawn again on a tick, not the overlay. */
export function VerificationMeta({ item }: { readonly item: VerificationMetaSource }) {
  useNowSecondsTicker()
  const parts = verificationMetaParts(item, nowSecondsSignal.value * MS_PER_SECOND)
  if (parts.length === 0) return null
  const detail = reviewObservationDetail(item.review)
  return html`
    <div
      className="ap-qpeek-card-meta mono"
      data-testid="qpeek-verification-meta"
      data-review=${item.review.kind}
      title=${detail ?? undefined}
    >${parts.join(' · ')}</div>
  `
}
