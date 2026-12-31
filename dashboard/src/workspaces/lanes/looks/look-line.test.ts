import { describe, expect, it } from 'vitest'
import { observedFailed, observedValue, type Observed } from '../../../core/resource-cache'
import type { ApiError } from '../../../core/transport'
import type { PatchbaySnapshot } from '../../../patchbay/patchbay-model'
import { answerTroubles, flowTrouble, lineOf, sourceTrouble } from './look-line'

const error: ApiError = { kind: 'server', status: 503, code: null, message: 'HTTP 503', retryable: true }
const kept: Observed<number> = { kind: 'value', data: 1, stale: true, updatedAt: 0, refreshError: error }
const snapshot = (over: Partial<PatchbaySnapshot>): PatchbaySnapshot => ({
  groups: [], refusedGroups: [], unresolvedKeepers: [], patches: [], refusedPatches: [], shutGuestPaths: [], templates: [],
  refusedTemplates: [], availableTools: [], availableAddons: [], outJacks: [], goalThroughput: { linkedGoalIds: [] },
  passageReadError: null, passageUnreadQueues: [], passageOldestAt: null, passageUnreadableLines: 0, ...over,
})

describe('the line above a look', () => {
  it('is not there while all is read', () => {
    expect(lineOf(null, [...sourceTrouble('Keeper', observedValue(1), null), ...answerTroubles(snapshot({}), null)], 0)).toBeNull()
  })

  it('leaves single unread lines of the record to the rack', () => {
    expect(lineOf(null, answerTroubles(snapshot({ passageUnreadableLines: 16 }), null), 0)).toBeNull()
  })

  it('names every unread source once, and keeps the codes for its title', () => {
    const line = lineOf(null, [
      ...sourceTrouble('Keeper', observedFailed(error), null),
      ...sourceTrouble('턴', observedFailed(error), null),
      ...answerTroubles(snapshot({ passageReadError: 'no such file', passageUnreadQueues: ['ada'] }), null),
    ], 0)
    expect(line?.text).toMatch(/^Keeper, 턴, 전달 기록, ada의 큐를 /)
    expect(line?.text).not.toMatch(/503|no such file/)
    expect(line?.title).toContain('no such file')
  })

  it('says since when only if that is known of all it names', () => {
    const at = 1_800_000_000
    const old = [...sourceTrouble('Keeper', kept, at), ...flowTrouble({ kind: 'value', snapshot: snapshot({}), refreshError: 'x' }, at + 60)]
    expect(lineOf(null, old, at + 120)?.text).toMatch(/^\d\d:\d\d부터 /)
    expect(lineOf(null, [...old, ...sourceTrouble('작업', observedFailed(error), null)], at + 120)?.text).not.toMatch(/부터/)
  })

  it('names the day of a connection that ended before today', () => {
    const at = new Date(2026, 11, 25, 9, 10).getTime() / 1000
    expect(lineOf(at, [], at + 3600)?.text).toContain(' 09:10에')
    expect(lineOf(at, [], at + 26 * 3600)?.text).toContain('어제 09:10에')
    expect(lineOf(at, [], at + 72 * 3600)?.text).toContain('12월 25일 09:10에')
  })

  it('says of unread queues whose they are, and not one by one when none was read', () => {
    expect(answerTroubles(snapshot({ passageUnreadQueues: ['ada', 'bo'] }), null)).toMatchObject([{ why: 'ada, bo' }])
    expect(answerTroubles(snapshot({ passageUnreadQueues: ['ada', 'bo'] }), 'locked')).toMatchObject([{ why: 'locked' }])
  })
})
