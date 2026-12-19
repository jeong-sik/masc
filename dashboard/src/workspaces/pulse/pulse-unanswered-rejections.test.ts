import { describe, expect, it } from 'vitest'
import { decodeShell } from './pulse-data'
import { orderAttentionRows } from './pulse-model'
import { buildUnansweredRejectionRows, unansweredRejectionCount } from './pulse-unanswered-rejections'

const OLDEST = '2026-12-01T00:00:00Z'
const OLDEST_SEC = Date.parse(OLDEST) / 1000

describe('workspaces/pulse unanswered rejections', () => {
  it('lists one row for the rejections nobody has answered, timed by the oldest', () => {
    const rows = buildUnansweredRejectionRows({ unanswered_rejections: 8, oldest_unanswered_rejection_at: OLDEST })
    expect(rows).toEqual([
      {
        id: 'unanswered_rejections',
        kind: 'unanswered_rejection',
        severity: 'info',
        keeper: null,
        title: '답 없는 반려 · Task 8개',
        detail: '반려된 뒤 다시 제출되지 않은 Task',
        sinceSec: OLDEST_SEC,
        expiresAtSec: null,
        cause: null,
        route: '/work/tasks?view=rejected',
        raw: { unanswered_rejections: 8, oldest_unanswered_rejection_at: OLDEST },
      },
    ])
  })

  it('lists nothing when there is none, when the count was not read, and when the scorecard was not read', () => {
    expect(buildUnansweredRejectionRows({ unanswered_rejections: 0, oldest_unanswered_rejection_at: null })).toEqual([])
    expect(buildUnansweredRejectionRows({ unanswered_rejections: null, oldest_unanswered_rejection_at: OLDEST })).toEqual([])
    expect(buildUnansweredRejectionRows({ unanswered_rejections: 2.5, oldest_unanswered_rejection_at: OLDEST })).toEqual([])
    expect(buildUnansweredRejectionRows({ unanswered_rejections: -1, oldest_unanswered_rejection_at: OLDEST })).toEqual([])
    expect(buildUnansweredRejectionRows(null)).toEqual([])
  })

  it('tells a count of none from a scorecard that did not say', () => {
    expect(unansweredRejectionCount({ unanswered_rejections: 0, oldest_unanswered_rejection_at: null })).toBe(0)
    expect(unansweredRejectionCount({ unanswered_rejections: 3, oldest_unanswered_rejection_at: null })).toBe(3)
    expect(unansweredRejectionCount({ unanswered_rejections: null, oldest_unanswered_rejection_at: null })).toBeNull()
    expect(unansweredRejectionCount({ unanswered_rejections: 2.5, oldest_unanswered_rejection_at: null })).toBeNull()
    expect(unansweredRejectionCount({ unanswered_rejections: -1, oldest_unanswered_rejection_at: null })).toBeNull()
  })

  it('keeps the row and leaves its time unknown when the oldest time does not read', () => {
    const rows = buildUnansweredRejectionRows({ unanswered_rejections: 3, oldest_unanswered_rejection_at: 'not a time' })
    expect(rows).toHaveLength(1)
    expect(rows[0]?.sinceSec).toBeNull()
    const untimed = buildUnansweredRejectionRows({ unanswered_rejections: 3, oldest_unanswered_rejection_at: null })
    expect(untimed[0]?.sinceSec).toBeNull()
  })

  it('reads both fields from the shell scorecard, and a scorecard that carries neither as not saying', () => {
    const shell = decodeShell({
      scorecard_24h: { unanswered_rejections: 8, oldest_unanswered_rejection_at: OLDEST },
    })
    expect(shell.scorecard.unanswered_rejections).toBe(8)
    expect(shell.scorecard.oldest_unanswered_rejection_at).toBe(OLDEST)
    expect(buildUnansweredRejectionRows(shell.scorecard)).toHaveLength(1)
    const silent = decodeShell({ scorecard_24h: {} })
    expect(unansweredRejectionCount(silent.scorecard)).toBeNull()
    expect(silent.scorecard.oldest_unanswered_rejection_at).toBeNull()
    expect(buildUnansweredRejectionRows(silent.scorecard)).toEqual([])
  })

  it('takes its place in the queue by the oldest rejection', () => {
    const [row] = buildUnansweredRejectionRows({ unanswered_rejections: 1, oldest_unanswered_rejection_at: OLDEST })
    if (row === undefined) throw new Error('row expected')
    const later = { ...row, id: 'later', sinceSec: OLDEST_SEC + 3600 }
    expect(orderAttentionRows([later, row]).map((each) => each.id)).toEqual(['unanswered_rejections', 'later'])
    // A row that waits on a person comes first, however long the rejection has sat.
    const asksSomeone = { ...later, id: 'asks-someone', severity: 'warn' as const }
    expect(orderAttentionRows([row, asksSomeone]).map((each) => each.id)).toEqual(['asks-someone', 'unanswered_rejections'])
  })
})
