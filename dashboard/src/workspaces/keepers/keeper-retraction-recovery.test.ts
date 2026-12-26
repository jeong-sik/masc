import { describe, expect, it } from 'vitest'
import { bumpSessionEpoch } from '../../core/auth'
import { classifyHttpError } from '../../core/transport'
import {
  pendingRecovery, readCorrectionRecovery, readRetractionRecovery, recoveryRead, requireRecovery, startRetraction,
  retractionInFlight,
} from './keeper-retraction-recovery'

const row = {
  ok: false, keeper: 'k', plan_id: 'plan', stopped_at_memory_id: 'fact', retractions: [],
  code: 'memory_unwritable', what_committed: 'no branching on prose',
  unwritable: 'snapshot_pending', effect_disposition: 'proven_post_effect',
  commit_seq: 9, revision: 5,
}

function decode(body: unknown, status = 503) {
  return readRetractionRecovery(classifyHttpError(status, body), 'k', 'plan', 'fact')
}

describe('Memory retraction recovery', () => {
  it('uses only a complete receipt for this request', () => {
    expect(decode(row)).toEqual({ kind: 'snapshot_pending', commitSeq: 9, revision: 5 })
    expect(decode(row, 500)).toBeNull()
    for (const changed of [
      { keeper: 'other' }, { plan_id: 'other' }, { stopped_at_memory_id: 'other' },
      { retractions: [{}] }, { effect_disposition: 'effect_outcome_unknown' },
      { commit_seq: 0 }, { revision: Number.MAX_SAFE_INTEGER + 1 }, { revision: 0.5 },
      { revision: null }, { unwritable: 'append_unconfirmed' }, { surprise: 'unknown' },
    ]) expect(decode({ ...row, ...changed })).toBeNull()
    const uncertain = {
      ok: false, keeper: 'k', plan_id: 'plan', stopped_at_memory_id: 'fact', retractions: [],
      code: 'memory_unwritable', what_committed: 'diagnostic',
      unwritable: 'append_unconfirmed', effect_disposition: 'effect_outcome_unknown',
    }
    expect(decode(uncertain)).toEqual({ kind: 'append_unconfirmed' })
    expect(decode({ ...uncertain, revision: 5 })).toBeNull()
    expect(decode({ ...uncertain, effect_disposition: 'proven_post_effect' })).toBeNull()
  })

  it('reads the receipt of a correction only for the memory it was sent for', () => {
    const correction = {
      ok: false, keeper: 'k', plan_id: 'plan', memory_id: 'fact',
      code: 'memory_unwritable', what_committed: 'diagnostic',
      unwritable: 'snapshot_pending', effect_disposition: 'proven_post_effect', commit_seq: 9, revision: 5,
    }
    const read = (body: unknown) => readCorrectionRecovery(classifyHttpError(503, body), 'k', 'plan', 'fact')
    expect(read(correction)).toEqual({ kind: 'snapshot_pending', commitSeq: 9, revision: 5 })
    for (const changed of [{ memory_id: 'other' }, { plan_id: 'other' }, { retractions: [] }, { revision: 0 }]) {
      expect(read({ ...correction, ...changed })).toBeNull()
    }
    // Neither write's receipt stands for the other.
    expect(read(row)).toBeNull()
    expect(decode(correction)).toBeNull()
  })

  it('keeps one writer request per Keeper across both forms and late completions', () => {
    const finish = startRetraction('w', 'personal')!
    expect(startRetraction('w', 'ordinary')).toBeNull()
    expect(retractionInFlight('w')).toBe(true)
    bumpSessionEpoch()
    const newer = startRetraction('w', 'ordinary')!
    expect(finish({ kind: 'append_unconfirmed' })).toBe(false)
    expect(startRetraction('w', 'personal')).toBeNull()
    const pending = { kind: 'snapshot_pending', revision: 5, commitSeq: 9 } as const
    expect(newer(pending)).toBe(true)
    expect(newer({ kind: 'append_unconfirmed' })).toBe(false)
    expect(startRetraction('w', 'personal')).toBeNull()
    expect(pendingRecovery('w', 'ordinary')).toBe(pending)
    bumpSessionEpoch()
  })

  it('binds each explicit refresh to the Keeper, view, session and pending receipt', () => {
    const first = { kind: 'append_unconfirmed' } as const
    const second = { kind: 'snapshot_pending', commitSeq: 9, revision: 5 } as const
    requireRecovery('k', first)
    expect(pendingRecovery('another', 'personal')).toBeUndefined()
    requireRecovery('k', second)
    expect(recoveryRead('k', 'ordinary', first, 5)).toBe(false)
    expect(recoveryRead('k', 'ordinary', second, 4)).toBe(false)
    expect(recoveryRead('k', 'ordinary', second, 5)).toBe(true)
    expect(pendingRecovery('k', 'ordinary')).toBeUndefined()
    expect(pendingRecovery('k', 'personal')).toBe(second)
    bumpSessionEpoch()
    expect(recoveryRead('k', 'personal', second, 5)).toBe(false)
    expect(pendingRecovery('k', 'personal')).toBeUndefined()
  })
})
