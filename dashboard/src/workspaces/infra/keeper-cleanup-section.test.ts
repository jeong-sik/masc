import { describe, expect, it } from 'vitest'
import { cleanupToCheck, cleanupWord, passedOverText } from './keeper-cleanup-section'
import type { KeeperCleanup } from './sandboxes-model'

const pass: NonNullable<KeeperCleanup['pass']> = {
  startedAt: 1_700_000_000, owners: 4, scheduled: 2, stillRunning: [], unreadable: [],
  notTheOperators: 0, noStep: 0, switchedOff: 0, withoutMeta: 0,
  steps: [{ step: 'GUEST_BUILDS', enabled: true, selected: 2 }],
}

const deferred = (keeper: string): KeeperCleanup['results'][number] => ({
  keeper, step: 'GUEST_BUILDS', outcome: 'DEFERRED', reason: 'a turn is running', needsLook: false,
  removed: null, notRemoved: null, kept: null, freedBytes: null, availableBytes: null,
  finishedAt: 1_700_000_010, reclaimedAt: null,
})

describe('cleanupWord', () => {
  it('treats an empty pass and an all-deferred pass identically, distinct from never cleaned', () => {
    const empty = cleanupWord({ pass, results: [] })
    const allDeferred = cleanupWord({ pass, results: [deferred('a'), deferred('b')] })
    const neverCleaned = cleanupWord({ pass: null, results: [] })
    expect(empty.text).toBe(allDeferred.text)
    expect(empty.text).not.toBe(neverCleaned.text)
    expect(cleanupWord({ pass: { ...pass, scheduled: 3 }, results: [] }).text).not.toBe(empty.text)
    expect(empty.tone).toBe('muted')
    expect(neverCleaned.tone).toBe('muted')
  })

  it('flags stillRunning Keepers for attention with bad tone', () => {
    const running: KeeperCleanup = { pass: { ...pass, stillRunning: ['slow'] }, results: [] }
    const word = cleanupWord(running)
    expect(cleanupToCheck(running)).toEqual(['slow'])
    expect(word.tone).toBe('bad')
    expect(word.text).not.toBe(cleanupWord({ pass, results: [] }).text)
    expect(word.text).not.toBe(cleanupWord({ pass: null, results: [] }).text)
  })
})

describe('passedOverText', () => {
  it('counts only the reasons the pass met', () => {
    expect(passedOverText(pass)).toBeNull()
    expect(passedOverText({ ...pass, notTheOperators: 7, noStep: 3 })!.match(/\d+/g)).toEqual(['7', '3'])
  })
})
