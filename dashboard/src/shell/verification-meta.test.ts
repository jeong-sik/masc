// @vitest-environment happy-dom
import { act, cleanup, render } from '@testing-library/react'
import { h } from '../lib/html'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { PendingVerificationItem } from './shell-state'
import { VerificationMeta, verificationMetaParts } from './verification-meta'

const NOW_MS = Date.parse('2026-12-04T12:00:00Z')
const MINUTE_MS = 60_000

const waitedSince = (ms: number, review: PendingVerificationItem['review']): PendingVerificationItem => ({
  requestId: 'vr-1',
  taskId: 'task-vr-1',
  title: 'vr-1',
  worker: 'sample-keeper',
  waitingSinceMs: NOW_MS - ms,
  review,
  workspaceId: 'default',
})

describe('shell verification rows', () => {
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
    const item = waitedSince(47 * MINUTE_MS, { kind: 'stopped', cause: 'not_reviewed', detail: 'no evaluator runtime' })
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
    const item = waitedSince(MINUTE_MS, { kind: 'running', detail: null })
    const view = render(h(VerificationMeta, { item }))
    expect(meta(view.container)?.textContent).toBe('by=sample-keeper · 1분째 대기 · 검토 중')
    expect(meta(view.container)?.hasAttribute('title')).toBe(false)
  })

  it('draws nothing for a row that carries none of the three', () => {
    const view = render(h(VerificationMeta, { item: { worker: null, waitingSinceMs: null, review: { kind: 'absent' } } }))
    expect(meta(view.container)).toBeNull()
  })
})
