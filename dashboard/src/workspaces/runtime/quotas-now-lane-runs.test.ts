// @vitest-environment happy-dom
import { html } from '../../lib/html'
import { act, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it } from 'vitest'
import type { Observed } from '../../core'
import type { LaneRunSummary, LaneRunsResponse } from '../../api/dashboard-exact-lane-runs'
import { NowLaneRuns } from './quotas-now-lane-runs'
import { LANE_RUNS_UNCOUNTED_NOTE } from './running-lane-runs-view'

const NOW = Math.floor(Date.now() / 1000)
const ERROR = { kind: 'network', status: null, code: 'offline', message: 'run list read failed', retryable: true } as const

const librarian = (runId: string, startedAt: number): LaneRunSummary => ({
  runId, runKind: 'exact_output', lane: 'librarian_exact', subjectId: null, actor: 'keeper-a', startedAt, status: 'running',
})
const candle = (runId: string, startedAt: number): LaneRunSummary => ({
  runId, runKind: 'exact_output', lane: 'candle_appraiser', subjectId: null, actor: '/srv/install', startedAt, status: 'running',
})
const page = (runs: LaneRunSummary[], over: Partial<LaneRunsResponse> = {}): LaneRunsResponse => ({
  runs, count: runs.length, total: runs.length, hasMore: false, generatedAt: '2026-12-10T00:00:00Z', ...over,
})
const valueOf = (data: LaneRunsResponse, over: Partial<{ refreshError: typeof ERROR }> = {}): Observed<LaneRunsResponse> =>
  ({ kind: 'value', data, stale: false, updatedAt: (NOW - 120) * 1000, ...over })

describe('the Exact lane runs open now on the now tab (RFC quotas D13)', () => {
  let host: HTMLElement

  beforeEach(() => {
    host = document.createElement('div')
    document.body.appendChild(host)
  })

  afterEach(() => {
    render(null, { container: host })
    host.remove()
  })

  const draw = (runs: Observed<LaneRunsResponse>) => {
    act(() => {
      render(html`<${NowLaneRuns} runs=${runs} />`, { container: host })
    })
  }
  const text = (testId: string) => host.querySelector(`[data-testid="${testId}"]`)?.textContent?.trim()
  const alert = () => host.querySelector('[role="alert"]')?.textContent?.trim()

  it('draws nothing for a session that does not read the run list', () => {
    draw({ kind: 'absent', reason: 'lane_runs_need_admin' })
    expect(host.innerHTML).toBe('')
  })

  it('says it is reading before the first answer', () => {
    draw({ kind: 'loading' })
    expect(host.textContent).toContain('읽는 중')
    expect(text('qo-now-lane-runs-head')).toBeUndefined()
  })

  it('says zero, and what it does not count, when no run is open', () => {
    draw(valueOf(page([])))
    expect(text('qo-now-lane-runs-head')).toBe('도는 것 0')
    expect(host.querySelector('[data-testid="qo-now-lane-runs-list"]')).toBeNull()
    expect(text('qo-now-lane-runs-uncounted')).toBe(LANE_RUNS_UNCOUNTED_NOTE)
    expect(alert()).toBeUndefined()
  })

  it('lists the open runs oldest first and counts the older ones the page left out', () => {
    draw(valueOf(page([librarian('lib-new', NOW - 10), candle('candle-old', NOW - 300)], { total: 5, hasMore: true })))
    expect(text('qo-now-lane-runs-head')).toBe('도는 것 5')
    expect(text('qo-now-lane-runs-older')).toBe('더 오래된 run 3')
    const rows = [...host.querySelectorAll('[data-testid^="qo-now-lane-run-"]')]
      .filter((row) => row.tagName === 'LI')
      .map((row) => [...row.children].slice(0, 2).map((cell) => cell.textContent))
    expect(rows).toEqual([['candle_appraiser', '—'], ['librarian_exact', 'keeper-a']])
  })

  it('keeps the last rows through a failed re-read and says when it last read, once', () => {
    draw(valueOf(page([librarian('lib-1', NOW - 10)]), { refreshError: ERROR }))
    expect(host.querySelector('[data-testid="qo-now-lane-run-lib-1"]')).not.toBeNull()
    expect(text('qo-now-lane-runs-kept-failure')).toMatch(/^읽기 실패 · 마지막 성공 .+ · run list read failed$/)
    // The tab head alerts it; the block says it without a second alert.
    expect(alert()).toBeUndefined()
  })

  it('says the read failed with nothing kept, and never zero', () => {
    draw({ kind: 'failed', error: ERROR, retryable: true })
    expect(alert()).toBe('읽기 실패 ✕ · run list read failed')
    expect(text('qo-now-lane-runs-head')).toBeUndefined()
  })
})
