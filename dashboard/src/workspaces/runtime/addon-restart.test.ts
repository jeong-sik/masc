import { describe, expect, it } from 'vitest'
import { canRestart, restartRequestOf, restartWaitingText } from './addon-restart'
import type { LaneAddonInstanceRow } from './types'

const declared: LaneAddonInstanceRow = {
  instance_id: 'inst-1', incarnation: 'inst-1', addon_id: 'radio', run_id: 'radio', title: 'Radio',
  revision: 'r1', observation_seq: 1, rows_count: 0, action_schema: null,
  runtime_presence: 'live', stopping: false, phase: { kind: 'attached' },
  configuration: { id: 'radio', source_path: '/decl/radio.toml', revision: 'r1' },
}

describe('addon restart', () => {
  it('offers a restart where the server takes one', () => {
    expect(canRestart(declared)).toBe(true)
    // A failed worker that still runs is kept as it is by the pass.
    expect(canRestart({ ...declared, phase: { kind: 'failed' } })).toBe(true)
  })

  it('offers none where the server refuses one', () => {
    expect(canRestart({ ...declared, configuration: null })).toBe(false)
    expect(canRestart({ ...declared, runtime_presence: 'retained' })).toBe(false)
    expect(canRestart({ ...declared, phase: { kind: 'detaching' } })).toBe(false)
    expect(canRestart({ ...declared, phase: { kind: 'detached' } })).toBe(false)
    // A failed worker being retired keeps the failed phase; the server refuses it.
    expect(canRestart({ ...declared, phase: { kind: 'failed' }, stopping: true })).toBe(false)
  })

  it('offers none where the row does not say the server would take one', () => {
    expect(canRestart({ ...declared, stopping: undefined })).toBe(false)
    expect(canRestart({ ...declared, phase: { kind: 'starting' } })).toBe(false)
  })

  it('reads the request a live row carries', () => {
    expect(restartRequestOf(declared)).toBeNull()
    expect(restartRequestOf({ ...declared, restart_request: { requested_at: 1_765_000_000.5, held_by: null } }))
      .toEqual({ requestedAt: 1_765_000_000.5, heldBy: null })
    expect(restartRequestOf({ ...declared, restart_request: { requested_at: 1_765_000_000, held_by: 'image is not on the host' } }))
      .toEqual({ requestedAt: 1_765_000_000, heldBy: 'image is not on the host' })
  })

  it('reads no request from a shape the server does not send', () => {
    expect(restartRequestOf({ ...declared, restart_request: { held_by: null } })).toBeNull()
    expect(restartRequestOf({ ...declared, restart_request: { requested_at: '1', held_by: null } })).toBeNull()
    expect(restartRequestOf({ ...declared, restart_request: { requested_at: 1, held_by: 3 } })).toBeNull()
  })

  it('names the refusal the last pass left', () => {
    expect(restartWaitingText({ requestedAt: 1, heldBy: 'image is not on the host' })).toContain('image is not on the host')
  })
})
