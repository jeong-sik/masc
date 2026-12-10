import { describe, expect, it } from 'vitest'
import type { LaneRunSummary, LaneRunsResponse } from '../../api/dashboard-exact-lane-runs'
import { runningLaneRunsView } from './running-lane-runs-view'

const exact = (runId: string, lane: 'librarian_exact' | 'candle_appraiser' | 'board_attention_exact', startedAt: number): LaneRunSummary => ({
  runId, runKind: 'exact_output', lane, subjectId: null, actor: lane === 'candle_appraiser' ? '/srv/install' : 'keeper-a', startedAt, status: 'running',
})

const page = (runs: LaneRunSummary[], over: Partial<LaneRunsResponse> = {}): LaneRunsResponse => ({
  runs, count: runs.length, total: runs.length, hasMore: false, generatedAt: '2026-12-10T00:00:00Z', ...over,
})

describe('runningLaneRunsView', () => {
  it('names the requester each run kind records', () => {
    const view = runningLaneRunsView(page([
      exact('lib', 'librarian_exact', 10),
      exact('candle', 'candle_appraiser', 20),
      { runId: 'vrf', runKind: 'task_verification', lane: 'verifier_exact', subjectId: 'task-9', actor: 'operator-1', startedAt: 30, status: 'running' },
      { runId: 'goal', runKind: 'goal_verification', lane: 'verifier_exact', subjectId: 'goal-4', actor: 'verifier', startedAt: 40, status: 'running' },
    ]))
    expect(view.rows.map((row) => [row.lane, row.requester])).toEqual([
      ['librarian_exact', 'keeper-a'],
      ['candle_appraiser', null],
      ['Task 검증', 'task task-9'],
      ['Goal 검증', 'goal goal-4'],
    ])
  })

  it('puts the oldest run first, whatever order the server pages in', () => {
    const view = runningLaneRunsView(page([
      exact('new', 'board_attention_exact', 300),
      exact('old', 'librarian_exact', 100),
      exact('mid', 'librarian_exact', 200),
    ]))
    expect(view.rows.map((row) => row.runId)).toEqual(['old', 'mid', 'new'])
  })

  it('counts the older runs a full page left out', () => {
    const view = runningLaneRunsView(page([exact('a', 'librarian_exact', 1)], { total: 5, hasMore: true }))
    expect(view.total).toBe(5)
    expect(view.older).toBe(4)
    expect(runningLaneRunsView(page([exact('a', 'librarian_exact', 1)])).older).toBe(0)
  })

  it('reads zero open runs as an empty view', () => {
    expect(runningLaneRunsView(page([]))).toEqual({ total: 0, older: 0, rows: [] })
  })
})
