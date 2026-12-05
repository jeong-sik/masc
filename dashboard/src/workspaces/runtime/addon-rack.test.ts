import { describe, expect, it } from 'vitest'
import { decodeWiring, rackOf, type Rack, type RackModule } from './addon-rack'
import type { LaneAddonApplication, LaneAddonDeclaration, LaneAddonInstanceRow, LaneAddonsPayload } from './types'

const dir = '/w/.masc/config/lane-addons'

function declaration(id: string, over: Partial<LaneAddonDeclaration> = {}): LaneAddonDeclaration {
  const application: LaneAddonApplication = over.instance_id
    ? { kind: 'applied', instance_id: over.instance_id }
    : { kind: 'inactive' }
  return {
    id, source_path: `${dir}/${id}.toml`, enabled: true, instance_id: null, desired_revision: `rev-${id}`,
    application, title: null, ui_category: null, ...over,
  }
}

interface WorkerShape {
  readonly instanceId: string
  readonly declarationId: string | null
  readonly run: string
  readonly live?: boolean
  readonly revision?: string
  readonly sources?: readonly Record<string, unknown>[]
  readonly records?: readonly Record<string, unknown>[]
  readonly packageId?: string
  readonly phase?: LaneAddonInstanceRow['phase']
}

/** A worker record with the fields a 0.83 server sends for every instance. */
function worker(shape: WorkerShape): LaneAddonInstanceRow {
  const live = shape.live ?? true
  return {
    instance_id: shape.instanceId,
    addon_id: shape.packageId ?? shape.declarationId ?? 'manual-package',
    title: shape.packageId ?? shape.declarationId ?? 'Manual',
    revision: 'pkg-rev', incarnation: shape.instanceId, run_id: shape.run,
    runtime_presence: live ? 'live' : 'retained',
    phase: shape.phase ?? { kind: live ? 'attached' : 'detached' },
    observation_seq: 1, rows_count: 0, action_schema: null,
    configuration: shape.declarationId === null
      ? null
      : { id: shape.declarationId, source_path: `${dir}/${shape.declarationId}.toml`, revision: shape.revision ?? `rev-${shape.declarationId}` },
    binding: { sources: shape.sources ?? [], ...(shape.records === undefined ? {} : { records: shape.records }) },
    visibility: { kind: 'shared' },
    package: {
      outputs: { screen: { lanes: ['dos/screen'] } }, exported_tools: ['tool_a'], contributions: ['observe'],
      refresh_policy: 'every_hint',
    },
  }
}

function payload(declarations: readonly LaneAddonDeclaration[], instances: readonly LaneAddonInstanceRow[]): LaneAddonsPayload {
  return { configuration: { directory: dir, complete: true, issues: [], declarations }, instances, rows: [], coverage: [] }
}

function modulesOf(rack: Rack): readonly RackModule[] {
  return [...rack.shared.flatMap((group) => group.modules), ...rack.solo, ...rack.unplaced]
}

function find(rack: Rack, id: string): RackModule {
  const found = modulesOf(rack).find((module) => module.id === id)
  if (found === undefined) throw new Error(`no module ${id}`)
  return found
}

const laneOutput = (installationId: string, outputId: string) =>
  ({ source_id: `${installationId}-${outputId}`, kind: 'lane_output', installation_id: installationId, output_id: outputId, selection: 'latest_completed' })

describe('rackOf', () => {
  it('joins a live worker to its declaration by instance id when the package id differs', () => {
    const rack = rackOf(payload(
      [declaration('candle-appraiser-apple', { instance_id: 'i-candle' })],
      [worker({ instanceId: 'i-candle', declarationId: 'candle-appraiser-apple', packageId: 'candle-appraiser', run: 'candle' })],
    ), [])
    const module = find(rack, 'candle-appraiser-apple')
    expect(module.live).toBe(true)
    expect(module.lamp).toBe('on')
    expect(module.runId).toBe('candle')
    expect(modulesOf(rack)).toHaveLength(1)
  })

  it('places a stopped declaration only by a record of the revision it asks for', () => {
    const rack = rackOf(payload(
      [declaration('pbp'), declaration('edited')],
      [
        worker({ instanceId: 'i-old', declarationId: 'pbp', run: 'old-run', live: false, revision: 'rev-before-edit' }),
        worker({ instanceId: 'i-first', declarationId: 'pbp', run: 'game-1', live: false }),
        worker({ instanceId: 'i-now', declarationId: 'pbp', run: 'game-1', live: false }),
        worker({ instanceId: 'i-stale', declarationId: 'edited', run: 'old-run', live: false, revision: 'rev-before-edit' }),
      ],
    ), [])
    expect(find(rack, 'pbp').runId).toBe('game-1')
    expect(find(rack, 'pbp').instance?.instance_id).toBe('i-now')
    expect(find(rack, 'pbp').live).toBe(false)
    expect(find(rack, 'pbp').pastRecords).toBe(3)
    expect(rack.unplaced.map((module) => module.id)).toEqual(['edited'])
    expect(find(rack, 'edited').wiring).toBeNull()
  })

  it('groups modules that name the same run and leaves the others alone', () => {
    const rack = rackOf(payload(
      [declaration('a', { instance_id: 'i-a' }), declaration('b', { instance_id: 'i-b' }), declaration('c', { instance_id: 'i-c' })],
      [
        worker({ instanceId: 'i-a', declarationId: 'a', run: 'together' }),
        worker({ instanceId: 'i-b', declarationId: 'b', run: 'together' }),
        worker({ instanceId: 'i-c', declarationId: 'c', run: 'alone' }),
      ],
    ), [])
    expect(rack.shared.map((group) => [group.runId, group.modules.map((module) => module.id)])).toEqual([['together', ['a', 'b']]])
    expect(rack.solo.map((module) => module.id)).toEqual(['c'])
  })

  it('tells a joined output from the ones the server refuses', () => {
    const rack = rackOf(payload(
      [
        declaration('producer', { instance_id: 'i-p' }),
        declaration('far', { instance_id: 'i-far' }),
        declaration('stopped'),
        declaration('consumer', { instance_id: 'i-c' }),
      ],
      [
        worker({ instanceId: 'i-p', declarationId: 'producer', run: 'r1' }),
        worker({ instanceId: 'i-far', declarationId: 'far', run: 'r2' }),
        worker({
          instanceId: 'i-c', declarationId: 'consumer', run: 'r1',
          sources: [laneOutput('producer', 'screen'), laneOutput('far', 'screen'), laneOutput('stopped', 'screen'), laneOutput('gone', 'screen')],
        }),
      ],
    ), [])
    const states = rack.cables.flatMap((cable) => cable.kind === 'lane_output' ? [[cable.installationId, cable.state]] : [])
    expect(states).toEqual([
      ['producer', 'connected'], ['far', 'other_run'], ['stopped', 'producer_stopped'], ['gone', 'producer_missing'],
    ])
  })

  it('calls an output joined only while one worker of its producer runs', () => {
    const consumer = worker({ instanceId: 'i-c', declarationId: 'consumer', run: 'r1', sources: [laneOutput('producer', 'screen')] })
    const stateWith = (declarations: readonly LaneAddonDeclaration[], producers: readonly LaneAddonInstanceRow[]) =>
      rackOf(payload([...declarations, declaration('consumer', { instance_id: 'i-c' })], [...producers, consumer]), [])
        .cables.flatMap((cable) => cable.kind === 'lane_output' ? [cable.state] : [])
    // Its last record names the same run, and no worker runs.
    expect(stateWith([declaration('producer')], [worker({ instanceId: 'i-p', declarationId: 'producer', run: 'r1', live: false })]))
      .toEqual(['producer_stopped'])
    // The declaration is no longer listed while the worker started from it still runs.
    expect(stateWith([], [worker({ instanceId: 'i-p', declarationId: 'producer', run: 'r1' })])).toEqual(['connected'])
    expect(stateWith([], [
      worker({ instanceId: 'i-p1', declarationId: 'producer', run: 'r1' }),
      worker({ instanceId: 'i-p2', declarationId: 'producer', run: 'r1' }),
    ])).toEqual(['producer_ambiguous'])
  })

  it('lists file sources and records as cables into the module that reads them', () => {
    const rack = rackOf(payload(
      [declaration('quiz', { instance_id: 'i-q' })],
      [worker({
        instanceId: 'i-q', declarationId: 'quiz', run: 'quiz',
        sources: [{ source_id: 'snap', kind: 'snapshot_file', path: '/tmp/s.json' }],
        records: [{ source_id: 'board', kind: 'board', visibilities: ['public'] }, { source_id: 'wiki', kind: 'wiki' }],
      })],
    ), [])
    expect(rack.cables).toEqual([
      { kind: 'source', toModuleId: 'quiz', sourceId: 'snap', source: 'snapshot_file' },
      { kind: 'record', toModuleId: 'quiz', sourceId: 'board', record: 'board' },
      { kind: 'record', toModuleId: 'quiz', sourceId: 'wiki', record: 'wiki' },
    ])
  })

  it('lists a live worker that no declaration names', () => {
    const rack = rackOf(payload([], [worker({ instanceId: 'i-manual', declarationId: null, run: 'default' })]), [])
    const module = find(rack, 'i-manual')
    expect(module.declared).toBe(false)
    expect(module.installationId).toBeNull()
    expect(module.enabled).toBeNull()
    expect(module.live).toBe(true)
  })

  it('keeps the installation name and asks of a running worker whose declaration is no longer listed', () => {
    const rack = rackOf(payload([], [worker({ instanceId: 'i-quiz', declarationId: 'quiz', run: 'quiz' })]), [
      { declaration_id: 'quiz', title: 'Q', ask_id: 'ask-1', asked_at: 0, context: null, questions: [], resolution: {} },
    ])
    const module = find(rack, 'i-quiz')
    expect(module.declared).toBe(false)
    expect(module.installationId).toBe('quiz')
    expect(module.openAsks).toBe(1)
  })

  it('lights a module whose running worker this session is not given the record of', () => {
    const rack = rackOf(payload([declaration('private', { instance_id: 'i-unlisted' }), declaration('idle')], []), [])
    expect(find(rack, 'private').lamp).toBe('on')
    expect(find(rack, 'private').workerHidden).toBe(true)
    expect(find(rack, 'private').live).toBe(false)
    expect(find(rack, 'idle').lamp).toBe('off')
    expect(find(rack, 'idle').workerHidden).toBe(false)
  })

  it('lights a worker by its phase and keeps the message of a failed one', () => {
    const lit = (phase: LaneAddonInstanceRow['phase']) => find(rackOf(payload(
      [declaration('m', { instance_id: 'i-m' })], [worker({ instanceId: 'i-m', declarationId: 'm', run: 'm', phase })],
    ), []), 'm')
    expect(lit({ kind: 'observing' }).lamp).toBe('on')
    expect(lit({ kind: 'detaching' }).lamp).toBe('busy')
    expect(lit({ kind: 'detached' }).lamp).toBe('busy')
    expect(lit({ kind: 'failed', message: 'worker exited' }).lamp).toBe('trouble')
    expect(lit({ kind: 'failed', message: 'worker exited' }).reasons).toEqual(['worker exited'])
  })

  it('keeps the reason of a declaration that did not attach and counts its open questions', () => {
    const refused = declaration('wkbl', { application: { kind: 'failed', messages: ['host_process execution requires operator configuration'] } })
    const rack = rackOf(payload([refused], []), [
      { declaration_id: 'wkbl', title: 'W', ask_id: 'ask-1', asked_at: 0, context: null, questions: [], resolution: {} },
    ])
    const module = find(rack, 'wkbl')
    expect(module.lamp).toBe('trouble')
    expect(module.reasons).toEqual(['host_process execution requires operator configuration'])
    expect(module.openAsks).toBe(1)
  })
})

describe('decodeWiring', () => {
  it('reads outputs, tools and what the package asks the host for', () => {
    const wiring = decodeWiring({
      ...worker({ instanceId: 'i', declarationId: 'quiz', run: 'quiz' }),
      package: {
        outputs: { quiz: { lanes: ['quiz/items'] } }, exported_tools: [], contributions: ['derive', 'act'],
        exact_outputs: { author: {}, grade: {} }, refresh_policy: 'source_changes',
      },
      visibility: { kind: 'keeper', keeper: 'sensei' },
    })
    expect(wiring).toEqual({ ok: true, value: {
      inputs: [], records: [], outputs: ['quiz'], exportedTools: [], contributions: ['derive', 'act'],
      exactOutputs: ['author', 'grade'], refreshPolicy: 'source_changes', visibility: 'keeper',
    } })
  })

  it('refuses a source kind it does not know instead of reading no sources', () => {
    const wiring = decodeWiring(worker({
      instanceId: 'i', declarationId: 'x', run: 'x', sources: [{ source_id: 's', kind: 'telepathy' }],
    }))
    expect(wiring.ok).toBe(false)
  })
})
