import { describe, expect, it } from 'vitest'
import { rackOf } from './addon-rack'
import { decodeSubscriptionConfig, subscribedKeepers, subscriptionPatches, subscriptionState } from './addon-subscriptions'
import type { LaneAddonDeclaration, LaneAddonInstanceRow } from './types'

const subscription = (keeper: string, run: string, installation: string, output = 'changes') =>
  ({ keeper_name: keeper, run_id: run, installation_id: installation, output_id: output })

const reading = (over: Record<string, unknown> = {}) =>
  ({ instance_id: 'w-1', after_sequence: 2, latest_sequence: 5, new_observations: true, replaced: false, ...over })

function inspectAnswer(over: Record<string, unknown> = {}) {
  const read = subscription('sensei', 'study', 'documents')
  const lost = subscription('deshi', 'study', 'gone')
  return {
    source_path: '/cfg/lane-subscriptions.toml', source_revision: 'a'.repeat(64),
    subscriptions: [read, lost, subscription('sensei', 'study', 'documents', 'summary')],
    // The server lists reader states in its own order; they are matched by what they name.
    reader_states: [{ subscription: lost, unavailable: 'subscribed installation unavailable' }, { subscription: read, ...reading() }],
    ...over,
  }
}

describe('decodeSubscriptionConfig', () => {
  it('reads each subscription with what the server says of its reader', () => {
    const config = decodeSubscriptionConfig(inspectAnswer())
    expect(config.sourceRevision).toBe('a'.repeat(64))
    expect(config.entries).toEqual([
      {
        subscription: { keeperName: 'sensei', runId: 'study', installationId: 'documents', outputId: 'changes' },
        reading: { kind: 'reading', instanceId: 'w-1', afterSequence: 2, latestSequence: 5, newObservations: true, replaced: false },
      },
      {
        subscription: { keeperName: 'deshi', runId: 'study', installationId: 'gone', outputId: 'changes' },
        reading: { kind: 'unavailable', reason: 'subscribed installation unavailable' },
      },
      // No reader state came for this one: unknown, which is neither read nor unavailable.
      { subscription: { keeperName: 'sensei', runId: 'study', installationId: 'documents', outputId: 'summary' }, reading: null },
    ])
  })

  it('reads a configuration that has no file yet, and refuses an answer it cannot read', () => {
    expect(decodeSubscriptionConfig({ source_path: '/cfg/x.toml', source_revision: null, subscriptions: [], reader_states: [] }))
      .toEqual({ sourceRevision: null, entries: [] })
    expect(() => decodeSubscriptionConfig({})).toThrow()
    expect(() => decodeSubscriptionConfig(inspectAnswer({ source_revision: 7 }))).toThrow()
    expect(() => decodeSubscriptionConfig(inspectAnswer({ subscriptions: [{ keeper_name: 'sensei' }] }))).toThrow()
    expect(() => decodeSubscriptionConfig(inspectAnswer({
      reader_states: [{ subscription: subscription('sensei', 'study', 'documents'), ...reading({ new_observations: 'yes' }) }],
    }))).toThrow()
  })
})

describe('subscriptionPatches', () => {
  const declaration = (id: string, instanceId: string | null): LaneAddonDeclaration => ({
    id, source_path: `/cfg/${id}.toml`, enabled: true, instance_id: instanceId, source_revision: `src-${id}`, desired_revision: `rev-${id}`,
    application: instanceId === null ? { kind: 'inactive' } : { kind: 'applied', instance_id: instanceId }, title: null, ui_category: null,
  })
  const worker = (id: string, run: string): LaneAddonInstanceRow => ({
    instance_id: `w-${id}`, addon_id: id, title: id, revision: 'r1', incarnation: 'i1', run_id: run, runtime_presence: 'live',
    phase: { kind: 'attached' }, observation_seq: 1, rows_count: 0, action_schema: null,
    configuration: { id, source_path: `/cfg/${id}.toml`, revision: `rev-${id}` },
    binding: { sources: [] }, visibility: { kind: 'shared' },
    package: { outputs: { changes: {} }, exported_tools: [], contributions: ['observe'], refresh_policy: 'every_hint', model_access: 'disabled' },
  })

  it('puts a subscription beside the module of the installation and run it names, and beside none otherwise', () => {
    const rack = rackOf({
      configuration: { directory: '/cfg', complete: true, issues: [], declarations: [declaration('documents', 'w-documents'), declaration('idle', null)] },
      instances: [worker('documents', 'study')], rows: [], coverage: [],
    }, [])
    const config = decodeSubscriptionConfig({
      source_path: '/cfg/lane-subscriptions.toml', source_revision: 'b'.repeat(64),
      subscriptions: [subscription('sensei', 'study', 'documents'), subscription('deshi', 'study', 'documents'), subscription('sensei', 'other-run', 'documents'), subscription('sensei', 'study', 'nowhere')],
      reader_states: [
        { subscription: subscription('sensei', 'study', 'documents'), ...reading() },
        { subscription: subscription('deshi', 'study', 'documents'), ...reading({ after_sequence: 5, new_observations: false }) },
        { subscription: subscription('sensei', 'other-run', 'documents'), unavailable: 'subscribed installation unavailable' },
      ],
    })
    const patches = subscriptionPatches(rack, config)
    expect(patches.map((patch) => [patch.subscription.keeperName, patch.subscription.runId, patch.moduleId, subscriptionState(patch)])).toEqual([
      ['sensei', 'study', 'documents', 'unread'],
      ['deshi', 'study', 'documents', 'read'],
      // The run is part of the name: the same installation in another run is not this module.
      ['sensei', 'other-run', null, 'unavailable'],
      ['sensei', 'study', null, 'unknown'],
    ])
    expect(subscribedKeepers(patches)).toEqual(['sensei', 'deshi'])
  })
})
