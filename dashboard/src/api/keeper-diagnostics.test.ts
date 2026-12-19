import { describe, expect, it } from 'vitest'
import {
  contextSeverityTone,
  decodeKeeperLaneFailures,
  decodeKeeperPathRest,
  formatMilliCandleObserved,
  decodeKeeperAttention,
} from './keeper-diagnostics'
import { patchOpForField } from './config-schema'

describe('keeper-diagnostics SSOT', () => {
  it('formats arbitrary-precision milli-Candle integers without IEEE-754 precision loss', () => {
    expect(formatMilliCandleObserved('9007199254740993123')).toMatchObject({
      kind: 'value',
      data: '9,007,199,254,740,993.123',
    })
    expect(formatMilliCandleObserved('42500.6')).toMatchObject({ kind: 'value', data: '42.501' })
    expect(formatMilliCandleObserved(0)).toMatchObject({ kind: 'value', data: '0.000' })
    expect(formatMilliCandleObserved(-45)).toMatchObject({ kind: 'value', data: '-0.045' })
    expect(formatMilliCandleObserved(null).kind).toBe('absent')
  })

  it('applies unified context severity thresholds', () => {
    expect(contextSeverityTone(null)).toBe('absent')
    expect(contextSeverityTone(64)).toBe('ok')
    expect(contextSeverityTone(65)).toBe('warn')
    expect(contextSeverityTone(84)).toBe('warn')
    expect(contextSeverityTone(85)).toBe('bad')
  })

  it('reads the server attention verdict and shows an unreadable one as blocked', () => {
    expect(decodeKeeperAttention({ state: 'clear' })).toEqual({ state: 'clear' })
    expect(decodeKeeperAttention({ state: 'retrying' })).toEqual({ state: 'retrying' })
    expect(decodeKeeperAttention({ state: 'blocked', summary: 'config invalid' }))
      .toEqual({ state: 'blocked', summary: 'config invalid' })
    for (const raw of [undefined, null, { state: 'blocked' }, { state: 'later' }]) {
      expect(decodeKeeperAttention(raw).state).toBe('blocked')
    }
  })

  it('decodes path rest and lane failures once across Pulse and Keepers', () => {
    expect(decodeKeeperPathRest({ status: 'resting', runtime_id: 'glm', release_basis: 'rate_limit' })).toEqual({
      status: 'resting',
      runtime_id: 'glm',
      release_at: null,
      release_basis: 'rate_limit',
    })
    expect(decodeKeeperPathRest({ status: 'unknown' })).toBeNull()

    const failures = decodeKeeperLaneFailures({
      evidence: {
        failures: [{ runtime_id: 'codex', summary: '429', attempt: 1 }],
        terminal: { kind: 'candidate', runtime_id: 'glm', summary: '503', attempt: 2 },
      },
    })
    expect(failures.map((f) => `${f.runtime_id}:${f.attempt}:${f.summary}`)).toEqual([
      'codex:1:429',
      'glm:2:503',
    ])
  })

  it('builds typed ConfigPatchChange ops and rejects invalid numeric inputs', () => {
    const intField = { table: 'keeper', key: 'max_turns', full_key: 'keeper.max_turns', kind: { type: 'integer', unit: null, range: { min: null, min_exclusive: false, max: null, max_exclusive: false } } } as const
    expect(patchOpForField(intField, '42')).toEqual({
      op: 'set_int',
      table: 'keeper',
      key: 'max_turns',
      full_key: 'keeper.max_turns',
      value: 42,
    })
    expect(patchOpForField(intField, 'not-a-number')).toBeNull()

    const listField = { table: 'keeper', key: 'tools', full_key: 'keeper.tools', kind: { type: 'string_list' } } as const
    expect(patchOpForField(listField, 'a, b, ', false, ',')).toEqual({
      op: 'set_string_array',
      table: 'keeper',
      key: 'tools',
      full_key: 'keeper.tools',
      value: ['a', 'b'],
    })
  })
})
