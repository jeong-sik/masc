import { describe, expect, it } from 'vitest'
import { cleanupWord } from './keeper-cleanup-section'
import type { KeeperCleanup } from './sandboxes-model'

const pass: NonNullable<KeeperCleanup['pass']> = {
  startedAt: 1_700_000_000, owners: 4, scheduled: 2, stillRunning: [], unreadable: [],
  steps: [{ step: 'GUEST_BUILDS', enabled: true, selected: 2 }],
}

const deferred = (keeper: string): KeeperCleanup['results'][number] => ({
  keeper, step: 'GUEST_BUILDS', outcome: 'DEFERRED', reason: 'a turn is running', needsLook: false,
  removed: null, notRemoved: null, kept: null, freedBytes: null, availableBytes: null,
  finishedAt: 1_700_000_010, reclaimedAt: null,
})

describe('cleanupWord', () => {
  it('counts the Keepers a pass chose, not Keepers that were cleaned', () => {
    // No result yet, and then every chosen Keeper put off: nothing was removed.
    expect(cleanupWord({ pass, results: [] }).text).toBe('Keeper 4 중 대상 2')
    expect(cleanupWord({ pass, results: [deferred('a'), deferred('b')] }).text).toBe('Keeper 4 중 대상 2')
  })

  it('tells a server that has not cleaned yet from one with Keepers to look at', () => {
    expect(cleanupWord({ pass: null, results: [] }).text).toBe('서버가 켜진 뒤 정리한 적 없음')
    expect(cleanupWord({ pass: { ...pass, stillRunning: ['slow'] }, results: [] }))
      .toMatchObject({ text: '확인할 Keeper 1', tone: 'bad' })
  })
})
