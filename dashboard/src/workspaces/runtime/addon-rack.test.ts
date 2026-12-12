import { describe, expect, it } from 'vitest'
import { decodeLaneAddonConfiguration } from './addon-configuration'
import { decodeDeclarationWiring, decodeWiring, effectsOf, modulesOf, rackOf, runMoveOf, type Rack, type RackModule } from './addon-rack'
import type { LaneAddonApplication, LaneAddonDeclaration, LaneAddonInstanceRow, LaneAddonsPayload } from './types'

const dir = '/w/.masc/config/lane-addons'

function declaration(id: string, over: Partial<LaneAddonDeclaration> = {}): LaneAddonDeclaration {
  const application: LaneAddonApplication = over.instance_id
    ? { kind: 'applied', instance_id: over.instance_id }
    : { kind: 'inactive' }
  return {
    id, source_path: `${dir}/${id}.toml`, enabled: true, instance_id: null, source_revision: `src-${id}`, desired_revision: `rev-${id}`,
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
  readonly refreshPolicy?: string
  readonly exactOutputs?: Record<string, unknown>
  readonly exportedTools?: readonly string[]
  readonly modelAccess?: string
  readonly webSearch?: boolean
  readonly service?: string
  readonly visibility?: Record<string, unknown>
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
    visibility: shape.visibility ?? { kind: 'shared' },
    package: {
      outputs: { screen: { lanes: ['dos/screen'] } }, exported_tools: shape.exportedTools ?? ['tool_a'], contributions: ['observe'],
      refresh_policy: shape.refreshPolicy ?? 'every_hint', model_access: shape.modelAccess ?? 'disabled',
      ...(shape.exactOutputs === undefined ? {} : { exact_outputs: shape.exactOutputs }),
      ...(shape.webSearch === true ? { web_search: true } : {}),
      ...(shape.service === undefined ? {} : { service: shape.service }),
    },
  }
}

function payload(declarations: readonly LaneAddonDeclaration[], instances: readonly LaneAddonInstanceRow[]): LaneAddonsPayload {
  return { configuration: { directory: dir, complete: true, issues: [], declarations }, instances, rows: [], coverage: [] }
}

function find(rack: Rack, id: string): RackModule {
  const found = modulesOf(rack).find((module) => module.id === id)
  if (found === undefined) throw new Error(`no module ${id}`)
  return found
}

const laneOutput = (installationId: string, outputId: string) =>
  ({ source_id: `${installationId}-${outputId}`, kind: 'lane_output', installation_id: installationId, output_id: outputId, selection: 'latest_completed' })

describe('rackOf', () => {
  it('offers a folder connection only for an opted-in declaration with a current revision', () => {
    const rack = rackOf(payload([
      declaration('studio', { package: { shared_storage: true } }),
      declaration('old', { package: { shared_storage: true }, desired_revision: null }),
      declaration('string', { package: { shared_storage: 'true' } }),
      declaration('ordinary'),
    ], []), [])
    expect(find(rack, 'studio').storageRevision).toBe('rev-studio')
    for (const id of ['old', 'string', 'ordinary']) expect(find(rack, id).storageRevision).toBeUndefined()
  })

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
    const states = rack.cables.flatMap((cable) => cable.kind === 'lane_output' ? [[cable.installationId, cable.state, cable.fromModuleId]] : [])
    expect(states).toEqual([
      ['producer', 'connected', 'producer'], ['far', 'other_run', 'far'], ['stopped', 'producer_stopped', 'stopped'], ['gone', 'producer_missing', null],
    ])
  })

  it('calls an output joined only while one worker of its producer runs', () => {
    const consumer = worker({ instanceId: 'i-c', declarationId: 'consumer', run: 'r1', sources: [laneOutput('producer', 'screen')] })
    const stateWith = (declarations: readonly LaneAddonDeclaration[], producers: readonly LaneAddonInstanceRow[]) =>
      rackOf(payload([...declarations, declaration('consumer', { instance_id: 'i-c' })], [...producers, consumer]), [])
        .cables.flatMap((cable) => cable.kind === 'lane_output' ? [[cable.state, cable.fromModuleId]] : [])
    // Its last record names the same run, and no worker runs.
    expect(stateWith([declaration('producer')], [worker({ instanceId: 'i-p', declarationId: 'producer', run: 'r1', live: false })]))
      .toEqual([['producer_stopped', 'producer']])
    // The declaration is no longer listed while the worker started from it still runs: the cable starts at that worker's module.
    expect(stateWith([], [worker({ instanceId: 'i-p', declarationId: 'producer', run: 'r1' })])).toEqual([['connected', 'i-p']])
    expect(stateWith([], [
      worker({ instanceId: 'i-p1', declarationId: 'producer', run: 'r1' }),
      worker({ instanceId: 'i-p2', declarationId: 'producer', run: 'r1' }),
    ])).toEqual([['producer_ambiguous', null]])
  })

  it('does not call an output joined when the consumer may not read what the producer shows', () => {
    const shared = { kind: 'shared' }
    const operator = { kind: 'operator' }
    const keeper = (name: string) => ({ kind: 'keeper', keeper: name })
    const stateWith = (consumer: Record<string, unknown>, producer: Record<string, unknown>, producerRun = 'r1') => rackOf(payload(
      [declaration('producer', { instance_id: 'i-p' }), declaration('consumer', { instance_id: 'i-c' })],
      [
        worker({ instanceId: 'i-p', declarationId: 'producer', run: producerRun, visibility: producer }),
        worker({ instanceId: 'i-c', declarationId: 'consumer', run: 'r1', visibility: consumer, sources: [laneOutput('producer', 'screen')] }),
      ],
    ), []).cables.flatMap((cable) => cable.kind === 'lane_output' ? [cable.state] : [])
    // An operator-only consumer reads everything, and everyone reads a shared producer.
    expect(stateWith(operator, keeper('a'))).toEqual(['connected'])
    expect(stateWith(keeper('a'), shared)).toEqual(['connected'])
    expect(stateWith(keeper('a'), keeper('a'))).toEqual(['connected'])
    expect(stateWith(keeper('a'), keeper('b'))).toEqual(['visibility_refused'])
    expect(stateWith(shared, operator)).toEqual(['visibility_refused'])
    expect(stateWith(shared, keeper('a'))).toEqual(['visibility_refused'])
    expect(stateWith(keeper('a'), operator)).toEqual(['visibility_refused'])
    // The server checks the read visibility before the run.
    expect(stateWith(shared, operator, 'r2')).toEqual(['visibility_refused'])
    expect(stateWith(shared, shared, 'r2')).toEqual(['other_run'])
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
    expect(lit({ kind: 'failed', message: 'worker exited' }).lamp).toBe('trouble')
    expect(lit({ kind: 'failed', message: 'worker exited' }).reasons).toEqual(['worker exited'])
  })

  // `Detached` is where a cleanup ends: the worker is gone. A lamp that blinks for it says something is still changing.
  // The module then reads as its declaration does, so a restart that attaches the declaration again still blinks.
  it('does not blink for a worker whose detach has settled', () => {
    const detached = (over: Partial<LaneAddonDeclaration>) => find(rackOf(payload(
      [declaration('m', { instance_id: 'i-m', ...over })],
      [worker({ instanceId: 'i-m', declarationId: 'm', run: 'm', phase: { kind: 'detached' } })],
    ), []), 'm')
    expect(detached({}).lamp).toBe('off')
    expect(detached({ application: { kind: 'starting' } }).lamp).toBe('busy')
    expect(detached({ application: { kind: 'cleaning' } }).lamp).toBe('busy')
    expect(detached({ application: { kind: 'failed', messages: ['refused'] } }).lamp).toBe('trouble')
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
        exact_outputs: { author: {}, grade: {} }, refresh_policy: 'source_changes', model_access: 'host_sampling', web_search: true,
      },
      visibility: { kind: 'keeper', keeper: 'sensei' },
    })
    expect(wiring).toEqual({ ok: true, value: {
      inputs: [], records: [], outputs: ['quiz'], exportedTools: [], contributions: ['derive', 'act'],
      exactOutputs: ['author', 'grade'], refreshPolicy: 'source_changes', visibility: { kind: 'keeper', keeper: 'sensei' },
      hostSampling: true, webSearch: true, browserService: false,
    } })
  })

  it('refuses a source kind it does not know instead of reading no sources', () => {
    const wiring = decodeWiring(worker({
      instanceId: 'i', declarationId: 'x', run: 'x', sources: [{ source_id: 's', kind: 'telepathy' }],
    }))
    expect(wiring.ok).toBe(false)
  })

  it('refuses a model access or a service it does not know, and a browser source that names no installation', () => {
    const readable = (shape: Partial<WorkerShape>) => decodeWiring(worker({ instanceId: 'i', declarationId: 'x', run: 'x', ...shape })).ok
    expect(readable({})).toBe(true)
    expect(readable({ modelAccess: 'telepathy' })).toBe(false)
    expect(readable({ service: 'carrier-pigeon' })).toBe(false)
    expect(readable({ sources: [{ source_id: 'page', kind: 'browser_document', lane: 'ego' }] })).toBe(false)
    // A Keeper-only worker names its Keeper.
    expect(readable({ visibility: { kind: 'keeper' } })).toBe(false)
  })
})

describe('effectsOf', () => {
  const file = { source_id: 'snap', kind: 'snapshot_file', path: '/tmp/s.json' }
  /** The effects of module `m` (run `r1`, no tools unless the shape says so) beside the other workers, each under its own declaration. */
  const effectsFor = (shape: Partial<WorkerShape>, others: readonly LaneAddonInstanceRow[] = []) => {
    const rack = rackOf(payload(
      [
        declaration('m', { instance_id: 'i-m' }),
        ...others.map((other) => declaration(other.addon_id, other.runtime_presence === 'live' ? { instance_id: other.instance_id } : {})),
      ],
      [worker({ instanceId: 'i-m', declarationId: 'm', run: 'r1', exportedTools: [], ...shape }), ...others],
    ), [])
    return effectsOf(find(rack, 'm'), rack)
  }
  const other = (id: string, shape: Partial<WorkerShape> = {}) =>
    worker({ instanceId: `i-${id}`, declarationId: id, run: `run-${id}`, exportedTools: [], ...shape })

  it('runs a worker again on every hint unless the package compares inputs that can be compared', () => {
    expect(effectsFor({ sources: [file] })).toEqual([
      { kind: 'runs_on', trigger: 'keeper_tool', sourceId: 'snap' },
      { kind: 'equal_input', runs: true },
    ])
    const equalInput = (shape: Partial<WorkerShape>) =>
      effectsFor(shape).flatMap((effect) => effect.kind === 'equal_input' ? [effect.runs] : [])
    expect(equalInput({ sources: [file, laneOutput('up', 'screen')], refreshPolicy: 'source_changes' })).toEqual([false])
    // A machine capture has no stable fingerprint, so the policy cannot skip it.
    expect(equalInput({ sources: [file, { source_id: 'dos', kind: 'dos_capture' }], refreshPolicy: 'source_changes' })).toEqual([true])
    // Nothing is captured again without a source.
    expect(equalInput({ sources: [], refreshPolicy: 'source_changes' })).toEqual([])
  })

  it('says a lane output is followed only as far as the server joins it', () => {
    const follows = effectsFor(
      { sources: [laneOutput('near', 'screen'), laneOutput('far', 'screen'), laneOutput('stopped', 'screen'), laneOutput('gone', 'screen')] },
      [other('near', { run: 'r1' }), other('far', { run: 'r2' }), other('stopped', { run: 'r1', live: false })],
    ).flatMap((effect) => effect.kind === 'follows' ? [[effect.installationId, effect.join]] : [])
    expect(follows).toEqual([['near', 'connected'], ['far', 'other_run'], ['stopped', 'producer_stopped'], ['gone', 'producer_missing']])
  })

  it('says what records can leave through: a model the package asks, a model the worker may ask, a web search', () => {
    const records = [{ source_id: 'board', kind: 'board', visibilities: ['internal'] }]
    expect(effectsFor({ records })).toEqual([{ kind: 'records_read', mayReachModel: false, mayReachSearch: false }])
    expect(effectsFor({ records, exactOutputs: { grade: {} } })).toEqual([
      { kind: 'records_read', mayReachModel: true, mayReachSearch: false },
      { kind: 'model_asked', outputs: ['grade'] },
    ])
    expect(effectsFor({ records, modelAccess: 'host_sampling', webSearch: true })).toEqual([
      { kind: 'records_read', mayReachModel: true, mayReachSearch: true },
      { kind: 'host_sampling' },
      { kind: 'web_search' },
    ])
  })

  it('wakes the workers the server wakes: running lane readers of its run, machine readers and browser readers of any run', () => {
    const wakes = (shape: Partial<WorkerShape>, others: readonly LaneAddonInstanceRow[]) =>
      effectsFor(shape, others).flatMap((effect) => effect.kind === 'wakes' ? effect.moduleIds : [])
    const fromM = [laneOutput('m', 'screen')]
    expect(effectsFor({}, [
      other('near', { run: 'r1', sources: fromM }),
      other('far', { run: 'r2', sources: fromM }),
      // A record of the same run with no worker is not told. A worker that failed is told only while its loop
      // runs, which its record does not say: it is listed apart.
      other('stopped', { run: 'r1', sources: fromM, live: false }),
      other('failed', { run: 'r1', sources: fromM, phase: { kind: 'failed', message: 'worker exited' } }),
    ]).filter((effect) => effect.kind === 'wakes')).toEqual([{ kind: 'wakes', moduleIds: ['near'], failedModuleIds: ['failed'] }])
    const machineReaders = [
      other('dos', { sources: [{ source_id: 'd', kind: 'dos_capture' }] }),
      other('msx', { sources: [{ source_id: 'x', kind: 'msx_capture' }] }),
      other('snap', { sources: [file] }),
    ]
    expect(wakes({ exportedTools: ['masc_dos_screen'] }, machineReaders)).toEqual(['dos', 'snap'])
    // Only a shared worker stands for the machine.
    expect(wakes({ exportedTools: ['masc_dos_screen'], visibility: { kind: 'operator' } }, machineReaders)).toEqual([])
    const page = (installationId: string) => ({ source_id: `page-${installationId}`, kind: 'browser_document', installation_id: installationId, lane: 'ego' })
    const pageReaders = [other('mine', { sources: [page('m')] }), other('theirs', { sources: [page('elsewhere')] })]
    expect(wakes({ service: 'browser' }, pageReaders)).toEqual(['mine'])
    expect(wakes({}, pageReaders)).toEqual([])
  })

  it('says whose tool list the exported names are offered to, and which names a twin takes away', () => {
    const tools = (shape: Partial<WorkerShape>, others: readonly LaneAddonInstanceRow[] = []) =>
      effectsFor(shape, others).flatMap((effect) => effect.kind === 'tools_offered' ? [[effect.count, effect.readers, effect.clashing]] : [])
    expect(tools({ exportedTools: ['t1', 't2'] })).toEqual([[2, 'every_keeper', []]])
    expect(tools({ exportedTools: ['t1'], visibility: { kind: 'keeper', keeper: 'sensei' } })).toEqual([[1, 'one_keeper', []]])
    expect(tools({ exportedTools: ['t1'], visibility: { kind: 'operator' } })).toEqual([[1, 'operator_only', []]])
    expect(tools({ exportedTools: ['t1'], service: 'browser' })).toEqual([[1, 'browser_host', []]])
    // Only a running module that every Keeper reads takes a name away from every reader.
    expect(tools({ exportedTools: ['t1', 't2', 't3', 't4'] }, [
      other('twin', { exportedTools: ['t1'] }),
      other('private', { exportedTools: ['t2'], visibility: { kind: 'operator' } }),
      other('off', { exportedTools: ['t3'], live: false }),
      // One Keeper loses the name; the others still get it, so it is not said of the shared module.
      other('of-one-keeper', { exportedTools: ['t4'], visibility: { kind: 'keeper', keeper: 'sensei' } }),
    ])).toEqual([[4, 'every_keeper', ['t1']]])
    // The one Keeper who reads a Keeper-only module also reads every shared module and that Keeper's other modules.
    const sensei = { kind: 'keeper', keeper: 'sensei' }
    expect(tools({ exportedTools: ['t1', 't2', 't3'], visibility: sensei }, [
      other('shared-twin', { exportedTools: ['t1'] }),
      other('own-twin', { exportedTools: ['t2'], visibility: sensei }),
      other('of-another-keeper', { exportedTools: ['t3'], visibility: { kind: 'keeper', keeper: 'deshi' } }),
    ])).toEqual([[3, 'one_keeper', ['t1', 't2']]])
  })
})

describe('runMoveOf', () => {
  const live = (id: string, run: string, sources: readonly Record<string, unknown>[] = []) =>
    worker({ instanceId: `i-${id}`, declarationId: id, run, sources })

  it('says which joins a move to another run breaks and which it makes', () => {
    // `m` is in r1. It reads `up` (r1) and `far` (r2); `near` (r1) and `yonder` (r2) read it.
    const ids = ['m', 'up', 'near', 'far', 'yonder', 'bystander']
    const rack = rackOf(payload(
      ids.map((id) => declaration(id, { instance_id: `i-${id}` })),
      [
        live('m', 'r1', [laneOutput('up', 'screen'), laneOutput('far', 'screen')]),
        live('up', 'r1'), live('near', 'r1', [laneOutput('m', 'screen')]),
        live('far', 'r2'), live('yonder', 'r2', [laneOutput('m', 'screen')]), live('bystander', 'r2'),
      ],
    ), [])
    // The worker record states the run; what the file names is not asked.
    expect(runMoveOf(find(rack, 'm'), 'r2', rack, 'r9')).toEqual({
      joins: ['far', 'yonder', 'bystander'], restarts: true,
      inputsLost: ['up'], inputsGained: ['far'], readersLost: ['near'], readersGained: ['yonder'], unknown: [],
    })
    // A run of its own: what it had in r1 goes, and nothing comes.
    expect(runMoveOf(find(rack, 'm'), 'alone', rack, null)).toEqual({
      joins: [], restarts: true, inputsLost: ['up'], inputsGained: [], readersLost: ['near'], readersGained: [], unknown: [],
    })
    // Back to the run its worker is in (the file named another and the server has not applied it): it is not one
    // of those it joins, and the worker stays.
    expect(runMoveOf(find(rack, 'm'), 'r1', rack, 'r2')).toEqual({
      joins: ['up', 'near'], restarts: false, inputsLost: [], inputsGained: [], readersLost: [], readersGained: [], unknown: [],
    })
    // A module nothing joins loses nothing; one that is not running has no worker to replace.
    expect(runMoveOf(find(rack, 'bystander'), 'r1', rack, null)).toMatchObject({ joins: ['m', 'up', 'near'], inputsLost: [], readersLost: [] })
    const stopped = rackOf(payload([declaration('idle')], [worker({ instanceId: 'i-idle', declarationId: 'idle', run: 'r1', live: false })]), [])
    expect(runMoveOf(find(stopped, 'idle'), 'r2', stopped, null).restarts).toBe(false)
  })

  it('goes by the run the file names for a module no worker record states the run of, and says what it cannot tell', () => {
    // `x` has no worker record: the rack draws its reader as joined, whatever run its file names.
    const rack = rackOf(payload(
      [declaration('x'), declaration('reader', { instance_id: 'i-reader' }), declaration('twin', { instance_id: 'i-twin' })],
      [live('reader', 'rB', [laneOutput('x', 'screen')]), live('twin', 'rA', [laneOutput('x', 'screen')])],
    ), [])
    const x = find(rack, 'x')
    expect(x.runId).toBeNull()
    // The file names rA: `twin` reads it there and `reader`, in rB, never did.
    expect(runMoveOf(x, 'rC', rack, 'rA')).toMatchObject({ readersLost: ['twin'], readersGained: [], unknown: [] })
    expect(runMoveOf(x, 'rB', rack, 'rA')).toMatchObject({ readersLost: ['twin'], readersGained: ['reader'], unknown: [] })
    // No file read: neither end can be told.
    expect(runMoveOf(x, 'rB', rack, null)).toMatchObject({ readersLost: [], readersGained: [], unknown: ['reader', 'twin'] })
    // The other way round: `reader` moves, and the run of what it reads is not known here.
    expect(runMoveOf(find(rack, 'reader'), 'rA', rack, null)).toMatchObject({ inputsLost: [], inputsGained: [], unknown: ['x'] })
  })

  it('leaves out a join the run does not decide, and a module that reads its own output', () => {
    const rack = rackOf(payload(
      [declaration('own', { instance_id: 'i-own' }), declaration('shut', { instance_id: 'i-shut' })],
      [
        live('own', 'r1', [laneOutput('own', 'screen'), laneOutput('nowhere', 'screen'), laneOutput('shut', 'screen')]),
        worker({ instanceId: 'i-shut', declarationId: 'shut', run: 'r1', visibility: { kind: 'operator' } }),
      ],
    ), [])
    expect(rack.cables.flatMap((cable) => (cable.kind === 'lane_output' ? [cable.state] : []))).toEqual(['connected', 'producer_missing', 'visibility_refused'])
    expect(runMoveOf(find(rack, 'own'), 'r2', rack, null)).toMatchObject({ inputsLost: [], inputsGained: [], readersLost: [], readersGained: [], unknown: [] })
  })
})

describe('worker-less declared module placement and wiring (#57822)', () => {
  const pkgSummary = (over: Partial<NonNullable<LaneAddonInstanceRow['package']>> = {}): NonNullable<LaneAddonInstanceRow['package']> => ({
    outputs: { report: { kind: 'json' } },
    exported_tools: ['summarize'],
    contributions: ['derive'],
    refresh_policy: 'source_changes',
    model_access: 'disabled',
    ...over,
  })

  it('places worker-less admin declarations into shared/solo runs and draws lane_output, source, and record cables', () => {
    const config = decodeLaneAddonConfiguration({
      directory: dir,
      complete: true,
      issues: [],
      declarations: [
        {
          id: 'producer',
          source_path: `${dir}/producer.toml`,
          enabled: false,
          instance_id: null,
          source_revision: 's-prod',
          desired_revision: 'r-prod',
          title: 'Producer Title',
          run_id: 'bundle-a',
          package: pkgSummary({ outputs: { feed: {} }, exported_tools: [], contributions: ['observe'] }),
          visibility: { kind: 'shared' },
          binding: { sources: [{ source_id: 'snap', kind: 'snapshot_file', path: '/secret/snap.json' }] },
          application: { kind: 'inactive' },
        },
        {
          id: 'consumer',
          source_path: `${dir}/consumer.toml`,
          enabled: false,
          instance_id: null,
          source_revision: 's-cons',
          desired_revision: 'r-cons',
          title: 'Consumer Title',
          run_id: 'bundle-a',
          package: pkgSummary(),
          visibility: { kind: 'operator' },
          binding: {
            sources: [
              { source_id: 'from-prod', kind: 'lane_output', installation_id: 'producer', output_id: 'feed', selection: 'latest_completed' },
              { source_id: 'doc', kind: 'browser_document', installation_id: 'br', lane: 'live', client_id: 'c1', tab_id: 1 },
            ],
            records: [
              { source_id: 'board-read', kind: 'board', visibilities: ['public'] },
              { source_id: 'repo-read', kind: 'repository', repository_id: 'masc', paths: ['lib/'] },
            ],
          },
          application: { kind: 'inactive' },
        },
        {
          id: 'solo-decl',
          source_path: `${dir}/solo-decl.toml`,
          enabled: false,
          instance_id: null,
          source_revision: 's-solo',
          desired_revision: 'r-solo',
          title: 'Solo',
          run_id: 'bundle-solo',
          package: pkgSummary(),
          visibility: { kind: 'shared' },
          binding: { sources: [] },
          application: { kind: 'inactive' },
        },
      ],
    }, 'GET /api/v1/lane-addons')!

    const built = rackOf({ configuration: config, instances: [], rows: [], coverage: [] }, [])
    expect(built.shared).toHaveLength(1)
    expect(built.shared[0]?.runId).toBe('bundle-a')
    expect(built.shared[0]?.modules.map((m) => m.id)).toEqual(['producer', 'consumer'])
    expect(built.solo.map((m) => m.id)).toEqual(['solo-decl'])
    expect(built.unplaced).toEqual([])
    expect(find(built, 'producer').title).toBe('Producer Title')
    expect(built.cables).toEqual([
      { kind: 'source', toModuleId: 'producer', sourceId: 'snap', source: 'snapshot_file' },
      { kind: 'lane_output', toModuleId: 'consumer', sourceId: 'from-prod', installationId: 'producer', outputId: 'feed', fromModuleId: 'producer', state: 'producer_stopped' },
      { kind: 'source', toModuleId: 'consumer', sourceId: 'doc', source: 'browser_document' },
      { kind: 'record', toModuleId: 'consumer', sourceId: 'board-read', record: 'board' },
      { kind: 'record', toModuleId: 'consumer', sourceId: 'repo-read', record: 'repository' },
    ])
  })

  it('places and wires non-admin sanitized connection-only binding projections identically', () => {
    const built = rackOf(payload([
      declaration('up', {
        run_id: 'r1',
        package: pkgSummary({ outputs: { out: {} }, exported_tools: [] }),
        visibility: { kind: 'keeper', keeper: 'k1' },
        binding: { sources: [{ source_id: 'f', kind: 'fusion_run' }] },
      }),
      declaration('down', {
        run_id: 'r1',
        package: pkgSummary(),
        visibility: { kind: 'keeper', keeper: 'k1' },
        binding: {
          sources: [
            { source_id: 'all', kind: 'lane_output', installation_id: 'up' },
            { source_id: 'port', kind: 'lane_output', installation_id: 'up', output_id: 'out' },
            { source_id: 'msx', kind: 'msx_capture' },
            { source_id: 'dos', kind: 'dos_capture' },
            { source_id: 'br', kind: 'browser_document', installation_id: 'ego' },
          ],
          records: [{ source_id: 'w', kind: 'wiki' }, { source_id: 'p', kind: 'github_pulls' }],
        },
      }),
    ], []), [])

    expect(built.shared[0]?.modules.map((m) => m.id)).toEqual(['up', 'down'])
    expect(built.cables).toEqual([
      { kind: 'source', toModuleId: 'up', sourceId: 'f', source: 'fusion_run' },
      { kind: 'lane_output', toModuleId: 'down', sourceId: 'all', installationId: 'up', outputId: null, fromModuleId: 'up', state: 'producer_stopped' },
      { kind: 'lane_output', toModuleId: 'down', sourceId: 'port', installationId: 'up', outputId: 'out', fromModuleId: 'up', state: 'producer_stopped' },
      { kind: 'source', toModuleId: 'down', sourceId: 'msx', source: 'msx_capture' },
      { kind: 'source', toModuleId: 'down', sourceId: 'dos', source: 'dos_capture' },
      { kind: 'source', toModuleId: 'down', sourceId: 'br', source: 'browser_document' },
      { kind: 'record', toModuleId: 'down', sourceId: 'w', record: 'wiki' },
      { kind: 'record', toModuleId: 'down', sourceId: 'p', record: 'github_pulls' },
    ])
  })

  it('handles visibility: null honestly without throwing or falsely claiming visibility_refused', () => {
    const built = rackOf(payload([
      declaration('priv-up', { instance_id: 'i-up' }),
      declaration('pending', {
        run_id: 'r1',
        package: pkgSummary({ exported_tools: ['t1'] }),
        visibility: null,
        binding: { sources: [{ source_id: 'w', kind: 'lane_output', installation_id: 'priv-up', output_id: 'screen' }] },
      }),
    ], [worker({ instanceId: 'i-up', declarationId: 'priv-up', run: 'r1', visibility: { kind: 'operator' } })]), [])

    const pending = find(built, 'pending')
    expect(pending.runId).toBe('r1')
    expect(pending.wiring?.ok).toBe(true)
    if (pending.wiring?.ok) expect(pending.wiring.value.visibility).toBeNull()
    expect(built.cables).toEqual([
      { kind: 'lane_output', toModuleId: 'pending', sourceId: 'w', installationId: 'priv-up', outputId: 'screen', fromModuleId: 'priv-up', state: 'connected' },
    ])
    expect(effectsOf(pending, built)).toContainEqual({ kind: 'tools_offered', count: 1, readers: 'unknown', clashing: [] })
  })

  it('fails closed on binding: null or unknown non-null visibility, keeps omitted fields unplaced, and prefers live worker record', () => {
    const broken = declaration('broken', {
      run_id: 'r1',
      package: pkgSummary(),
      visibility: { kind: 'shared' },
      binding: null,
    })
    const brokenWiring = decodeDeclarationWiring(broken)
    expect(brokenWiring).toEqual({ ok: false, error: 'binding is null' })

    const unknownVis = declaration('bad-vis', {
      run_id: 'r1',
      package: pkgSummary(),
      visibility: { kind: 'future_scope' },
      binding: { sources: [] },
    })
    expect(decodeDeclarationWiring(unknownVis)?.ok).toBe(false)

    const legacy = declaration('legacy')
    expect(decodeDeclarationWiring(legacy)).toBeNull()

    const liveOverDecl = declaration('live-mod', {
      instance_id: 'i-live',
      run_id: 'decl-run',
      package: pkgSummary({ outputs: { decl_port: {} } }),
      visibility: { kind: 'operator' },
      binding: { sources: [] },
    })
    const built = rackOf(payload(
      [broken, legacy, liveOverDecl],
      [worker({ instanceId: 'i-live', declarationId: 'live-mod', run: 'worker-run', visibility: { kind: 'shared' } })],
    ), [])

    expect(find(built, 'broken').runId).toBe('r1')
    expect(find(built, 'broken').wiring?.ok).toBe(false)
    expect(built.unplaced.map((m) => m.id)).toEqual(['legacy'])
    expect(find(built, 'live-mod').runId).toBe('worker-run')
    const liveWiring = find(built, 'live-mod').wiring
    expect(liveWiring?.ok && liveWiring.value.outputs).toEqual(['screen'])
    expect(liveWiring?.ok && liveWiring.value.visibility).toEqual({ kind: 'shared' })
  })

  it('rejects non-object declaration package in decodeLaneAddonConfiguration', () => {
    expect(() => decodeLaneAddonConfiguration({
      directory: dir,
      complete: true,
      issues: [],
      declarations: [{
        id: 'bad', source_path: `${dir}/bad.toml`, enabled: true, instance_id: null,
        application: { kind: 'inactive' }, package: 'not-an-object',
      }],
    }, 'GET /api/v1/lane-addons')).toThrow(/package/)
  })
})
