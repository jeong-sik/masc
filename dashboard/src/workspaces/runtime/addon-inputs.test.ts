import { describe, expect, it } from 'vitest'
import { candidateLabel, changeBody, fileEntryOf, inputCandidatesOf, inputRowsOf, suggestedSourceId, type InputRow } from './addon-inputs'
import { rackOf } from './addon-rack'
import type { LaneAddonDeclaration, LaneAddonInstanceRow, LaneAddonsPayload } from './types'

const dir = '/w/.masc/config/lane-addons'

function declaration(id: string, instanceId: string | null): LaneAddonDeclaration {
  return {
    id, source_path: `${dir}/${id}.toml`, enabled: true, instance_id: instanceId, source_revision: `src-${id}`, desired_revision: `rev-${id}`,
    application: instanceId === null ? { kind: 'inactive' } : { kind: 'applied', instance_id: instanceId }, title: null, ui_category: null,
  }
}

/** A worker record of declaration `id` in `run`, with the named output ports. */
function worker(
  id: string, run: string, outputs: readonly string[], live = true,
  phase: LaneAddonInstanceRow['phase'] = { kind: live ? 'attached' : 'detached' }, instanceId = `i-${id}`,
): LaneAddonInstanceRow {
  return {
    instance_id: instanceId, addon_id: id, title: id, revision: 'pkg-rev', incarnation: instanceId, run_id: run,
    runtime_presence: live ? 'live' : 'retained', phase,
    observation_seq: 1, rows_count: 0, action_schema: null,
    configuration: { id, source_path: `${dir}/${id}.toml`, revision: `rev-${id}` },
    binding: { sources: [] }, visibility: { kind: 'shared' },
    package: {
      outputs: Object.fromEntries(outputs.map((port) => [port, { lanes: [port] }])), exported_tools: [], contributions: ['observe'],
      refresh_policy: 'every_hint', model_access: 'disabled',
    },
  }
}

function rack(declarations: readonly LaneAddonDeclaration[], instances: readonly LaneAddonInstanceRow[]) {
  const payload: LaneAddonsPayload = {
    configuration: { directory: dir, complete: true, issues: [], declarations: [...declarations] },
    instances: [...instances], rows: [], coverage: [],
  }
  return rackOf(payload, [])
}

const laneOutput = (sourceId: string, installationId: string, outputId?: string) => ({
  source_id: sourceId, kind: 'lane_output', installation_id: installationId, selection: 'latest_completed',
  ...(outputId === undefined ? {} : { output_id: outputId }),
})

const standings = (rows: readonly InputRow[]) => rows.map((row) => `${row.input.sourceId}:${row.standing}`)

describe('inputRowsOf', () => {
  it('reads an input the file and the worker hold alike as applied, whatever the order of its fields', () => {
    const file = { sources: [laneOutput('scores', 'producer', 'runs')] }
    const worker = { sources: [{ selection: 'latest_completed', output_id: 'runs', installation_id: 'producer', kind: 'lane_output', source_id: 'scores' }] }
    const rows = inputRowsOf(file, worker)
    expect(rows.ok && standings(rows.value)).toEqual(['scores:applied'])
  })

  it('reads an input the file moved to another producer as one of the file and one of the worker', () => {
    const rows = inputRowsOf(
      { sources: [laneOutput('scores', 'other', 'runs')] },
      { sources: [laneOutput('scores', 'producer', 'runs')] },
    )
    expect(rows.ok && rows.value).toMatchObject([
      { standing: 'file_only', input: { kind: 'lane_output', sourceId: 'scores', installationId: 'other', outputId: 'runs' } },
      { standing: 'worker_only', input: { kind: 'lane_output', sourceId: 'scores', installationId: 'producer', outputId: 'runs' } },
    ])
    // Each row carries the entry it was read from, and the two entries are not the same one.
    expect(rows.ok && new Set(rows.value.map((row) => row.entry)).size).toBe(2)
  })

  it('tells a whole output from one port of the same producer', () => {
    const rows = inputRowsOf({ sources: [laneOutput('scores', 'producer')] }, { sources: [laneOutput('scores', 'producer', 'runs')] })
    expect(rows.ok && standings(rows.value)).toEqual(['scores:file_only', 'scores:worker_only'])
  })

  it('keeps the order of the file and puts what only the worker holds last', () => {
    const rows = inputRowsOf(
      { sources: [laneOutput('b', 'producer'), { source_id: 'screen', kind: 'msx_capture' }, laneOutput('a', 'producer', 'runs')] },
      { sources: [laneOutput('gone', 'producer'), laneOutput('a', 'producer', 'runs')] },
    )
    expect(rows.ok && standings(rows.value)).toEqual(['b:file_only', 'screen:file_only', 'a:applied', 'gone:worker_only'])
  })

  it('reads every input as the file\'s alone when no worker record states a binding', () => {
    const rows = inputRowsOf({ sources: [laneOutput('scores', 'producer')] }, null)
    expect(rows.ok && standings(rows.value)).toEqual(['scores:file_only'])
  })

  it('says so when a binding is not one it can read, instead of showing no inputs', () => {
    expect(inputRowsOf({ sources: 'none' }, null).ok).toBe(false)
    expect(inputRowsOf({ sources: [] }, { rows: [] }).ok).toBe(false)
    expect(inputRowsOf({ sources: [{ source_id: 'x', kind: 'telepathy' }] }, null).ok).toBe(false)
    expect(inputRowsOf({ sources: [] }, { sources: [{ kind: 'lane_output', source_id: 'x' }] }).ok).toBe(false)
  })
})

describe('fileEntryOf', () => {
  const file = { sources: [laneOutput('scores', 'producer', 'runs'), { source_id: 'screen', kind: 'msx_capture' }] }

  it('is the entry a row of the same binding was read from', () => {
    const rows = inputRowsOf(file, null)
    expect(rows.ok && rows.value[0]?.entry).toBe(fileEntryOf(file, 'scores'))
  })

  it('differs once another input stands under the id, and is null when none does', () => {
    const replaced = { sources: [{ source_id: 'scores', kind: 'msx_capture' }] }
    expect(fileEntryOf(replaced, 'scores')).not.toBe(fileEntryOf(file, 'scores'))
    expect(fileEntryOf(file, 'gone')).toBeNull()
    expect(fileEntryOf(null, 'scores')).toBeNull()
  })
})

describe('inputCandidatesOf', () => {
  const declarations = [
    declaration('consumer', null), declaration('producer', 'i-producer'), declaration('portless', 'i-portless'),
    declaration('stopped', null), declaration('elsewhere', 'i-elsewhere'),
  ]
  const instances = [
    worker('producer', 'world', ['runs', 'screen']), worker('portless', 'world', []),
    worker('stopped', 'world', ['runs'], false), worker('elsewhere', 'another', ['runs']),
  ]

  it('offers the whole output and each port of every other running module of the run', () => {
    expect(inputCandidatesOf('consumer', 'world', rack(declarations, instances)).map(candidateLabel)).toEqual([
      'producer · 출력 전체', 'producer / runs', 'producer / screen', 'portless · 출력 전체',
    ])
  })

  it('offers nothing of a worker whose record says it failed, and offers a producer with two records once', () => {
    const failing = worker('producer', 'world', ['runs'], true, { kind: 'failed', message: 'crashed' })
    expect(inputCandidatesOf('consumer', 'world', rack([declaration('consumer', null), declaration('producer', 'i-producer')], [failing]))).toEqual([])
    const twice = rack(
      [declaration('consumer', null), declaration('producer', 'i-producer')],
      [worker('producer', 'world', ['runs']), worker('producer', 'world', ['runs'], true, { kind: 'attached' }, 'i-producer-2')],
    )
    const labels = inputCandidatesOf('consumer', 'world', twice).map(candidateLabel)
    expect(labels).toEqual([...new Set(labels)])
  })

  it('offers nothing of the module itself, of a stopped module or of another run', () => {
    const offered = inputCandidatesOf('producer', 'world', rack(declarations, instances)).map((candidate) => candidate.installationId)
    expect(new Set(offered)).toEqual(new Set(['portless']))
    expect(inputCandidatesOf('consumer', 'nowhere', rack(declarations, instances))).toEqual([])
  })
})

describe('suggestedSourceId', () => {
  it('names the producer and the port, and steps past an id the file already has', () => {
    expect(suggestedSourceId({ installationId: 'producer', outputId: 'runs' }, [])).toBe('producer-runs')
    expect(suggestedSourceId({ installationId: 'producer', outputId: null }, [])).toBe('producer')
    expect(suggestedSourceId({ installationId: 'producer', outputId: 'runs' }, ['producer-runs', 'producer-runs-2'])).toBe('producer-runs-3')
  })
})

describe('changeBody', () => {
  it('writes a lane_output source as the server reads one', () => {
    expect(changeBody({ kind: 'add_source', sourceId: 'scores', to: { installationId: 'producer', outputId: 'runs' } })).toEqual({
      kind: 'add_source', source_id: 'scores',
      fields: { kind: 'lane_output', installation_id: 'producer', output_id: 'runs', selection: 'latest_completed' },
    })
  })

  it('leaves output_id out for the whole output, and gives a removal no fields', () => {
    // The entry the admin was shown is for this dashboard to check against the file; the server is sent the id.
    expect(changeBody({ kind: 'replace_source', sourceId: 'scores', to: { installationId: 'producer', outputId: null }, shown: 'entry' })).toEqual({
      kind: 'replace_source', source_id: 'scores', fields: { kind: 'lane_output', installation_id: 'producer', selection: 'latest_completed' },
    })
    expect(changeBody({ kind: 'remove_source', sourceId: 'scores', shown: 'entry' })).toEqual({ kind: 'remove_source', source_id: 'scores' })
  })
})
