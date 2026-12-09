import { describe, expect, it } from 'vitest'
import { observedFailed, observedLoading, observedValue, type Observed } from '../../core'
import type { ApiError } from '../../core/transport'
import { formatPastClock, formatPastInstant, formatQuotaClock, formatQuotaInstant, freshnessText, tabFreshness } from './quotas-freshness'

// 2023-11-14 22:13:20 UTC; the expectations read the browser's zone.
const NOW = 1_700_000_000

const localHm = (unixSec: number): string => {
  const d = new Date(unixSec * 1000)
  return `${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`
}

const passing: ApiError = { kind: 'server', status: 503, code: null, message: 'accounts store restarting', retryable: true }
const busy: ApiError = { kind: 'server', status: 503, code: null, message: 'runtime document busy', retryable: true }

const kept = <T>(data: T, updatedAtMs: number, refreshError: ApiError = passing): Observed<T> => ({
  kind: 'value',
  data,
  stale: true,
  updatedAt: updatedAtMs,
  refreshError,
})

describe('Quotas times', () => {
  it('writes an instant in the browser zone with how far it is from now', () => {
    expect(formatQuotaInstant(NOW - 12 * 60, NOW)).toBe(`오늘 ${localHm(NOW - 12 * 60)} (12분 전)`)
    expect(formatQuotaInstant(NOW + 3 * 3600, NOW)).toMatch(new RegExp(`^(오늘|내일) ${localHm(NOW + 3 * 3600)} \\(3시간 후\\)$`))
  })

  it('writes a table cell as the browser-zone clock alone', () => {
    expect(formatQuotaClock(NOW - 12 * 60, NOW)).toBe(`오늘 ${localHm(NOW - 12 * 60)}`)
    expect(formatQuotaClock(null, NOW)).toBe('—')
  })

  it('writes a time the server did not give as a dash, not as an epoch or zero', () => {
    expect(formatQuotaInstant(null, NOW)).toBe('—')
    expect(formatQuotaInstant(0, NOW)).toBe('—')
    expect(formatQuotaInstant(Number.NaN, NOW)).toBe('—')
  })

  it('keeps a read that arrived after the last clock tick in the past', () => {
    expect(formatPastInstant(NOW + 5, NOW)).toBe(`오늘 ${localHm(NOW + 5)} (지금)`)
    expect(formatPastClock(NOW + 5, NOW)).toBe(`오늘 ${localHm(NOW + 5)}`)
  })

  it('counts whole seconds, as the page clock and read times carry fractions', () => {
    expect(formatPastInstant(NOW - 0.011, NOW)).toBe(`오늘 ${localHm(NOW)} (지금)`)
    expect(formatPastInstant(NOW - 7.6, NOW)).toBe(`오늘 ${localHm(NOW - 7.6)} (8초 전)`)
    expect(formatQuotaInstant(NOW + 12.4, NOW)).toBe(`오늘 ${localHm(NOW + 12.4)} (12초 후)`)
  })
})

describe('tabFreshness', () => {
  it('says nothing was read while every read is still on its way', () => {
    expect(tabFreshness([observedLoading(), { kind: 'absent' }])).toEqual({ kind: 'unread' })
    expect(freshnessText({ kind: 'unread' }, NOW)).toBe('읽는 중…')
  })

  it('marks a read that failed with nothing kept with a cross, not as still reading', () => {
    const freshness = tabFreshness([observedLoading(), observedFailed(passing)])
    expect(freshness).toEqual({ kind: 'failed', lastSuccessAtMs: null, reasons: ['accounts store restarting'] })
    expect(freshnessText(freshness, NOW)).toBe('읽기 실패 ✕ · accounts store restarting')
  })

  it('gives the oldest read time of the values the tab draws', () => {
    const freshness = tabFreshness([
      observedValue('a', (NOW - 30) * 1000),
      observedValue('b', (NOW - 300) * 1000),
      observedLoading(),
    ])
    expect(freshness).toEqual({ kind: 'read', oldestAtMs: (NOW - 300) * 1000 })
    expect(freshnessText(freshness, NOW)).toBe(`읽은 시각 오늘 ${localHm(NOW - 300)} (5분 전)`)
  })

  it('says a re-read failed and when the last kept value was read', () => {
    const freshness = tabFreshness([
      observedValue('fresh', (NOW - 10) * 1000),
      kept('old', (NOW - 600) * 1000),
    ])
    expect(freshness).toEqual({ kind: 'failed', lastSuccessAtMs: (NOW - 600) * 1000, reasons: ['accounts store restarting'] })
    // An alert line: no relative time, so its words hold from minute to minute.
    expect(freshnessText(freshness, NOW))
      .toBe(`읽기 실패 · 마지막 성공 오늘 ${localHm(NOW - 600)} · accounts store restarting`)
    expect(freshnessText(freshness, NOW + 120)).toBe(freshnessText(freshness, NOW))
  })

  it('gives every distinct reason when several reads failed', () => {
    const freshness = tabFreshness([
      kept('accounts', (NOW - 600) * 1000),
      kept('document', (NOW - 120) * 1000, busy),
      kept('history', (NOW - 60) * 1000),
    ])
    expect(freshness).toEqual({
      kind: 'failed',
      lastSuccessAtMs: (NOW - 600) * 1000,
      reasons: ['accounts store restarting', 'runtime document busy'],
    })
    expect(freshnessText(freshness, NOW)).toContain('accounts store restarting · runtime document busy')
  })
})
