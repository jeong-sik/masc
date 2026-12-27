import { describe, expect, it } from 'vitest'
import { normalizeKeeperApprovalOrigin as origin } from './keeper-approval-origin'

const direct = { source: { kind: 'direct_operation', operation_id: 'operation-1' }, turn_ref: 'trace#12' }
const source = { snapshot_ref: 'a'.repeat(64), admitted_revision: '9223372036854775807', board_post_id: 'board-1' }
const admitted = { source: { kind: 'admitted_sources', sources: [source] }, turn_ref: 'trace#-1' }

describe('approval origin wire contract', () => {
  it('retains the three explicit origin states and their actual witnesses', () => {
    expect(origin(direct)).toEqual(direct)
    expect(origin(admitted)).toEqual(admitted)
    const unavailable = { source: { kind: 'no_admitted_source' }, turn_ref: null }
    expect(origin(unavailable)).toEqual(unavailable)
  })

  it.each([
    null,
    { source: direct.source },
    { ...direct, invented: true },
    { ...direct, source: { ...direct.source, guessed_post_id: 'post' } },
    { ...direct, turn_ref: null },
    { ...direct, turn_ref: 'trace#01' },
    { ...direct, source: { kind: 'direct_operation', operation_id: '../operation' } },
    { source: { kind: 'no_admitted_source' }, turn_ref: 'invented#1' },
    { source: { kind: 'unknown' }, turn_ref: null },
  ])('refuses malformed or invented origin fields: %j', raw => {
    expect(origin(raw)).toBeNull()
  })

  it.each([
    [],
    [{ ...source, admitted_revision: '9223372036854775808' }],
    [{ ...source, admitted_revision: '-1' }],
    [{ ...source, admitted_revision: 7 }],
    [{ ...source, admitted_revision: '07' }],
    [{ ...source, snapshot_ref: 'A'.repeat(64) }],
    [{ ...source, board_post_id: ' board-1' }],
    [{ snapshot_ref: source.snapshot_ref, admitted_revision: '1' }],
    [source, source],
  ].map(sources => ({ sources })))('refuses malformed admitted coordinates: %j', ({ sources }) => {
    expect(origin({ ...admitted, source: { kind: 'admitted_sources', sources } })).toBeNull()
  })

  it('preserves admitted input without a Board source', () => {
    const value = origin({ ...admitted, source: { kind: 'admitted_sources', sources: [{ ...source, board_post_id: null }] } })
    expect(value?.source.kind).toBe('admitted_sources')
  })
})
