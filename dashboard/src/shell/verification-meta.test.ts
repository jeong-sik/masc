// @vitest-environment happy-dom
import { act, cleanup, render } from '@testing-library/react'
import { h } from '../lib/html'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { parsePendingVerificationsPayload } from './hitl-parsers'
import type { PendingVerificationItem } from './shell-state'
import { VerificationMeta, verificationMetaParts } from './verification-meta'

const NOW_MS = Date.parse('2026-12-04T12:00:00Z')
const MINUTE_MS = 60_000

const isoBefore = (ms: number): string => new Date(NOW_MS - ms).toISOString()

const row = (id: string, extra: Record<string, unknown> = {}): Record<string, unknown> => ({
  request_id: id,
  task_id: `task-${id}`,
  task_title: id,
  submitted_by: 'sample-keeper',
  ...extra,
})

const parsedRow = (extra: Record<string, unknown>): PendingVerificationItem => {
  const [item] = parsePendingVerificationsPayload({ requests: [row('vr-1', extra)] }, 'default')
  if (item === undefined) throw new Error('the fixture row was not read')
  return item
}

describe('shell verification rows', () => {
  it('keeps when the request was made and what the review came to', () => {
    const item = parsedRow({
      created_at: isoBefore(47 * MINUTE_MS),
      review_observation: { state: 'not_reviewed', detail: 'no evaluator runtime', actor: 'verifier' },
    })
    expect(item.waitingSinceMs).toBe(NOW_MS - 47 * MINUTE_MS)
    expect(item.review).toEqual({ kind: 'stopped', cause: 'not_reviewed', detail: 'no evaluator runtime' })
  })

  it('reads a row with neither as an unknown wait and an absent observation', () => {
    const [item] = parsePendingVerificationsPayload({ requests: [row('vr-1')] }, 'default')
    expect(item?.waitingSinceMs).toBeNull()
    expect(item?.review).toEqual({ kind: 'absent' })
  })

  it('has no wait for a request time that is not an RFC 3339 instant', () => {
    for (const createdAt of [0, NOW_MS / 1000, '0', '2026-12-04', 'yesterday']) {
      expect(parsedRow({ created_at: createdAt }).waitingSinceMs).toBeNull()
    }
  })

  it('lists the longest wait first and rows with no time after, in place', () => {
    const items = parsePendingVerificationsPayload(
      {
        requests: [
          row('untimed-a'),
          row('five-minutes', { created_at: isoBefore(5 * MINUTE_MS) }),
          row('zero', { created_at: 0 }),
          row('two-hours', { created_at: isoBefore(120 * MINUTE_MS) }),
        ],
      },
      'default',
    )
    expect(items.map((item) => item.requestId)).toEqual(['two-hours', 'five-minutes', 'untimed-a', 'zero'])
  })

  it('says who submitted, how long it has waited and the review, in that order', () => {
    expect(
      verificationMetaParts(
        { worker: 'sample-keeper', waitingSinceMs: NOW_MS - 47 * MINUTE_MS, review: { kind: 'running', detail: null } },
        NOW_MS,
      ),
    ).toEqual(['by=sample-keeper', '47분째 대기', '검토 중'])
  })

  it('leaves out what the row does not carry', () => {
    expect(verificationMetaParts({ worker: null, waitingSinceMs: null, review: { kind: 'absent' } }, NOW_MS)).toEqual([])
    expect(
      verificationMetaParts(
        { worker: null, waitingSinceMs: null, review: { kind: 'stopped', cause: 'commit_failed', detail: null } },
        NOW_MS,
      ),
    ).toEqual(['판정을 저장하지 못함'])
  })
})

describe('VerificationMeta', () => {
  const meta = (host: Element): HTMLElement | null => host.querySelector('[data-testid="qpeek-verification-meta"]')

  beforeEach(() => {
    vi.useFakeTimers()
    // The shared clock reads fractional seconds; the row must not print them.
    vi.setSystemTime(NOW_MS + 470)
  })

  afterEach(() => {
    cleanup()
    vi.useRealTimers()
  })

  it('draws the row at the current clock and keeps it current', () => {
    const item = parsedRow({
      created_at: isoBefore(47 * MINUTE_MS),
      review_observation: { state: 'not_reviewed', detail: 'no evaluator runtime', actor: 'verifier' },
    })
    const view = render(h(VerificationMeta, { item }))
    expect(meta(view.container)?.textContent).toBe('by=sample-keeper · 47분째 대기 · 판정을 받지 못함')
    expect(meta(view.container)?.dataset.review).toBe('stopped')
    expect(meta(view.container)?.title).toBe('no evaluator runtime')

    act(() => {
      vi.advanceTimersByTime(5 * MINUTE_MS)
    })
    expect(meta(view.container)?.textContent).toBe('by=sample-keeper · 52분째 대기 · 판정을 받지 못함')
  })

  it('carries no tooltip for a review that names no cause', () => {
    const item = parsedRow({ created_at: isoBefore(MINUTE_MS), review_observation: { state: 'running', detail: '', actor: '' } })
    const view = render(h(VerificationMeta, { item }))
    expect(meta(view.container)?.textContent).toBe('by=sample-keeper · 1분째 대기 · 검토 중')
    expect(meta(view.container)?.hasAttribute('title')).toBe(false)
  })

  it('draws nothing for a row that carries none of the three', () => {
    const view = render(h(VerificationMeta, { item: { worker: null, waitingSinceMs: null, review: { kind: 'absent' } } }))
    expect(meta(view.container)).toBeNull()
  })
})
