/**
 * Times on Quotas and when each tab read what it draws (RFC
 * quotas-says-who-works-what-is-usable-and-when-limits-free, D11).
 *
 * - Every time is in the browser's zone with how far it is from now.
 * - A tab's head says when the oldest of its reads arrived. When a read
 *   failed, the head says so and why, and when the last one succeeded if
 *   the tab still draws its value.
 */

import type { Observed } from '../../core'
import { formatRelativeSec, formatRelativeUntilSec } from '../../lib/format-time'
import { formatLocalReleaseTime } from './quota-rest-groups'

/** The value slot for a time the server did not give (TUI rule, 11-21). */
export const UNKNOWN_TIME = '—'

/** The value slot for a read that failed with nothing kept (TUI rule, 11-21). */
export const FAILED_READ = '✕'

/** An instant with how far it is from now: 「오늘 10:50 (12분 전)」, 「내일 09:00 (17시간 후)」. */
export function formatQuotaInstant(unixSec: number | null, nowUnix: number): string {
  if (unixSec === null) return UNKNOWN_TIME
  const local = formatLocalReleaseTime(unixSec, nowUnix)
  if (local === null) return UNKNOWN_TIME
  // The page clock and read times carry fractions of a second; whole
  // seconds are what a person reads.
  const delta = Math.round(unixSec - nowUnix)
  const relative = delta >= 0 ? formatRelativeUntilSec(delta) : formatRelativeSec(-delta)
  return `${local} (${relative})`
}

/**
 * An instant in a table cell: the browser-zone clock alone, 「오늘 10:50」 or
 * 「12/08 10:50」. A column of relative times wraps every row, so the cell
 * carries formatQuotaInstant in its title instead.
 */
export function formatQuotaClock(unixSec: number | null, nowUnix: number): string {
  if (unixSec === null) return UNKNOWN_TIME
  return formatLocalReleaseTime(unixSec, nowUnix) ?? UNKNOWN_TIME
}

/**
 * The clock of an instant that has passed. A page clock behind the server's,
 * or a read that arrived after the page's last tick, still gives a past
 * instant: never 「내일」 or 「후」.
 */
export function formatPastClock(unixSec: number, nowUnix: number): string {
  return formatLocalReleaseTime(unixSec, Math.max(nowUnix, unixSec)) ?? UNKNOWN_TIME
}

/** An instant that has passed, with how long ago: 「오늘 10:50 (12분 전)」. */
export function formatPastInstant(unixSec: number, nowUnix: number): string {
  const clock = formatPastClock(unixSec, nowUnix)
  if (clock === UNKNOWN_TIME) return UNKNOWN_TIME
  return `${clock} (${formatRelativeSec(Math.max(0, Math.round(nowUnix - unixSec)))})`
}

const OBSERVED = '관측'

/** When a window's value was read, beside the value: 「관측 오늘 10:50」. */
export function formatObservedClock(unixSec: number, nowUnix: number): string {
  return `${OBSERVED} ${formatPastClock(unixSec, nowUnix)}`
}

/** The same with how long ago, for a title: 「관측 오늘 10:50 (12분 전)」. */
export function formatObservedInstant(unixSec: number, nowUnix: number): string {
  return `${OBSERVED} ${formatPastInstant(unixSec, nowUnix)}`
}

export type TabFreshness =
  | { readonly kind: 'unread' }
  | { readonly kind: 'read'; readonly oldestAtMs: number }
  /** `lastSuccessAtMs` is null when a read failed with no value kept. */
  | { readonly kind: 'failed'; readonly lastSuccessAtMs: number | null; readonly reasons: readonly string[] }

/**
 * What a tab's head says of the reads it draws from. A read with a value
 * gives its time; a re-read in flight keeps its last value and time. Every
 * failure gives its reason, once per distinct reason.
 */
export function tabFreshness(reads: readonly Observed<unknown>[]): TabFreshness {
  let oldestAtMs: number | null = null
  let oldestFailedAtMs: number | null = null
  let nothingKept = false
  const reasons: string[] = []
  const addReason = (reason: string) => {
    if (!reasons.includes(reason)) reasons.push(reason)
  }
  for (const read of reads) {
    switch (read.kind) {
      case 'value':
        if (oldestAtMs === null || read.updatedAt < oldestAtMs) oldestAtMs = read.updatedAt
        if (read.refreshError !== undefined) {
          if (oldestFailedAtMs === null || read.updatedAt < oldestFailedAtMs) oldestFailedAtMs = read.updatedAt
          addReason(read.refreshError.message)
        }
        break
      case 'failed':
        nothingKept = true
        addReason(read.error.message)
        break
      case 'loading':
      case 'absent':
      case 'unreported':
        break
    }
  }
  if (reasons.length > 0) {
    return { kind: 'failed', lastSuccessAtMs: nothingKept ? null : oldestFailedAtMs, reasons }
  }
  if (oldestAtMs === null) return { kind: 'unread' }
  return { kind: 'read', oldestAtMs }
}

/**
 * The words of a tab's head line. A failure line carries no relative time:
 * it is an alert, and words that change every minute are announced again
 * every minute.
 */
export function freshnessText(freshness: TabFreshness, nowUnix: number): string {
  switch (freshness.kind) {
    case 'unread':
      return '읽는 중…'
    case 'read':
      return `읽은 시각 ${formatPastInstant(freshness.oldestAtMs / 1000, nowUnix)}`
    case 'failed': {
      const reasons = freshness.reasons.join(' · ')
      return freshness.lastSuccessAtMs === null
        ? `읽기 실패 ${FAILED_READ} · ${reasons}`
        : `읽기 실패 · 마지막 성공 ${formatPastClock(freshness.lastSuccessAtMs / 1000, nowUnix)} · ${reasons}`
    }
  }
}
