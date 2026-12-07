import { act, fireEvent, render } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { ok } from '../../lib/result'
import {
  candidateLabel,
  changeBody,
  fileEntryOf,
  inputCandidatesOf,
  inputRowsOf,
  parseNonNegativeInt,
  sourceSpecFromEntry,
  suggestedSourceId,
  suggestedSourceIdForKind,
  type InputChange,
  type InputRow,
} from './addon-inputs'
import { AddonInputsSection } from './addon-inputs-section'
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

  it('serializes flat scalar non-lane_output source kinds to match Lane_addon_sources.parse_source', () => {
    expect(changeBody({ kind: 'add_source', sourceId: 'snap', source: { kind: 'snapshot_file', path: '/tmp/snap.json' } })).toEqual({
      kind: 'add_source', source_id: 'snap', fields: { kind: 'snapshot_file', path: '/tmp/snap.json' },
    })
    expect(changeBody({ kind: 'add_source', sourceId: 'msx', source: { kind: 'msx_capture' } })).toEqual({
      kind: 'add_source', source_id: 'msx', fields: { kind: 'msx_capture' },
    })
    expect(changeBody({ kind: 'replace_source', sourceId: 'dos', source: { kind: 'dos_capture' }, shown: 'e' })).toEqual({
      kind: 'replace_source', source_id: 'dos', fields: { kind: 'dos_capture' },
    })
    expect(changeBody({ kind: 'replace_source', sourceId: 'fus', source: { kind: 'fusion_run', runId: 'run-42' }, shown: 'e' })).toEqual({
      kind: 'replace_source', source_id: 'fus', fields: { kind: 'fusion_run', run_id: 'run-42' },
    })
    expect(changeBody({
      kind: 'add_source',
      sourceId: 'doc',
      source: {
        kind: 'browser_document',
        installationId: 'browser-ego',
        lane: 'live',
        clientId: '11111111-1111-4111-8111-111111111111',
        tabId: 7,
        targetId: 't-1',
        environment: 'prod',
        requestId: 'req-9',
      },
    })).toEqual({
      kind: 'add_source',
      source_id: 'doc',
      fields: {
        kind: 'browser_document',
        installation_id: 'browser-ego',
        lane: 'live',
        client_id: '11111111-1111-4111-8111-111111111111',
        tab_id: 7,
        target_id: 't-1',
        environment: 'prod',
        request_id: 'req-9',
      },
    })
  })
})

describe('suggestedSourceIdForKind / parseNonNegativeInt / sourceSpecFromEntry', () => {
  it('picks unique default source ids for each non-lane_output kind', () => {
    expect(suggestedSourceIdForKind('snapshot_file', [])).toBe('snapshot')
    expect(suggestedSourceIdForKind('snapshot_file', ['snapshot', 'snapshot-2'])).toBe('snapshot-3')
    expect(suggestedSourceIdForKind('msx_capture', [])).toBe('msx')
    expect(suggestedSourceIdForKind('dos_capture', ['dos'])).toBe('dos-2')
    expect(suggestedSourceIdForKind('fusion_run', [])).toBe('fusion')
    expect(suggestedSourceIdForKind('browser_document', [])).toBe('browser')
  })

  it('parses only nonnegative decimal safe integers', () => {
    expect(parseNonNegativeInt('0')).toBe(0)
    expect(parseNonNegativeInt(' 42 ')).toBe(42)
    expect(parseNonNegativeInt('')).toBeNull()
    expect(parseNonNegativeInt('-1')).toBeNull()
    expect(parseNonNegativeInt('1.5')).toBeNull()
    expect(parseNonNegativeInt('1e2')).toBeNull()
  })

  it('round-trips canonical entry JSON into editable SourceSpec values and rejects malformed entries', () => {
    const file = {
      sources: [
        { source_id: 'snap', kind: 'snapshot_file', path: '/w/a.json' },
        { source_id: 'fus', kind: 'fusion_run', run_id: 'r-1' },
        { source_id: 'msx', kind: 'msx_capture' },
        {
          source_id: 'doc',
          kind: 'browser_document',
          installation_id: 'browser-ego',
          lane: 'live',
          client_id: '11111111-1111-4111-8111-111111111111',
          tab_id: 3,
          target_id: 'tgt',
          environment: 'dev',
          request_id: 'rq',
        },
      ],
    }
    expect(sourceSpecFromEntry(fileEntryOf(file, 'snap')!)).toEqual({ kind: 'snapshot_file', path: '/w/a.json' })
    expect(sourceSpecFromEntry(fileEntryOf(file, 'fus')!)).toEqual({ kind: 'fusion_run', runId: 'r-1' })
    expect(sourceSpecFromEntry(fileEntryOf(file, 'msx')!)).toEqual({ kind: 'msx_capture' })
    expect(sourceSpecFromEntry(fileEntryOf(file, 'doc')!)).toEqual({
      kind: 'browser_document',
      installationId: 'browser-ego',
      lane: 'live',
      clientId: '11111111-1111-4111-8111-111111111111',
      tabId: 3,
      targetId: 'tgt',
      environment: 'dev',
      requestId: 'rq',
    })
    expect(sourceSpecFromEntry('{bad')).toBeNull()
    expect(sourceSpecFromEntry(JSON.stringify({ kind: 'browser_document', installation_id: 'b', lane: 'other', tab_id: 0 }))).toBeNull()
    expect(sourceSpecFromEntry(JSON.stringify({ kind: 'snapshot_file' }))).toBeNull()
  })
})

describe('AddonInputsSection (non-lane_output editing & removal)', () => {
  const containers: HTMLDivElement[] = []
  afterEach(() => {
    while (containers.length > 0) containers.pop()?.remove()
  })

  function mountSection(fileSources: readonly unknown[], workerSources: readonly unknown[] = [], onChange?: (c: InputChange) => Promise<boolean>) {
    const rows = inputRowsOf({ sources: fileSources }, { sources: workerSources })
    expect(rows.ok).toBe(true)
    const calls: InputChange[] = []
    const handler = onChange ?? vi.fn(async (change: InputChange) => {
      calls.push(change)
      return true
    })
    const container = document.createElement('div')
    document.body.appendChild(container)
    containers.push(container)
    render(
      html`<${AddonInputsSection} rows=${rows.ok ? ok(rows.value) : rows} candidates=${[]} locked=${null} onChange=${handler} />`,
      { container },
    )
    return { container, calls }
  }

  it('offers remove with shown CAS on every file-backed row and never on worker_only rows', async () => {
    const snap = { source_id: 'snap', kind: 'snapshot_file', path: '/w/snap.json' }
    const gone = { source_id: 'old', kind: 'dos_capture' }
    const { container, calls } = mountSection([snap], [gone])
    const removes = Array.from(container.querySelectorAll<HTMLButtonElement>('[data-testid="addon-input-remove"]'))
    expect(removes.map((b) => b.getAttribute('aria-label'))).toEqual(['snap 빼기'])
    await act(async () => { removes[0]!.click() })
    expect(calls).toEqual([{
      kind: 'remove_source',
      sourceId: 'snap',
      shown: fileEntryOf({ sources: [snap] }, 'snap'),
    }])
    expect(container.querySelectorAll('[data-testid="addon-source-edit"]')).toHaveLength(1)
  })

  it('adds a snapshot_file source only when path is absolute and guards cross-kind ids', async () => {
    const existing = { source_id: 'screen', kind: 'msx_capture' }
    const { container, calls } = mountSection([existing])
    const submit = () => container.querySelector<HTMLButtonElement>('[data-testid="addon-source-submit"]')!
    const idInput = () => container.querySelector<HTMLInputElement>('input[aria-label="소스 id"]')!
    const pathInput = () => container.querySelector<HTMLInputElement>('input[aria-label="스냅샷 경로"]')!

    expect(idInput().value).toBe('snapshot')
    expect(submit().disabled).toBe(true)

    fireEvent.input(pathInput(), { target: { value: 'relative/snap.json' } })
    expect(submit().disabled).toBe(true)
    expect(submit().title).toContain('절대 경로')

    fireEvent.input(pathInput(), { target: { value: '/abs/snap.json' } })
    expect(submit().disabled).toBe(false)

    // Cross-kind id held by msx_capture stays blocked
    fireEvent.input(idInput(), { target: { value: 'screen' } })
    expect(submit().disabled).toBe(true)
    expect(submit().title).toBe('그 id 는 다른 종류의 입력이 쓰고 있어요.')

    fireEvent.input(idInput(), { target: { value: 'snap-1' } })
    expect(submit().textContent?.trim()).toBe('소스 추가')
    await act(async () => { submit().click() })
    expect(calls).toEqual([{
      kind: 'add_source',
      sourceId: 'snap-1',
      source: { kind: 'snapshot_file', path: '/abs/snap.json' },
    }])
  })

  it('prefills an existing fusion_run row via 편집 and submits replace_source with shown CAS', async () => {
    const fus = { source_id: 'f1', kind: 'fusion_run', run_id: 'run-old' }
    const { container, calls } = mountSection([fus])
    const editBtn = container.querySelector<HTMLButtonElement>('[data-testid="addon-source-edit"]')!
    fireEvent.click(editBtn)
    const runInput = container.querySelector<HTMLInputElement>('input[aria-label="Fusion run_id"]')!
    expect(runInput.value).toBe('run-old')
    const submit = container.querySelector<HTMLButtonElement>('[data-testid="addon-source-submit"]')!
    expect(submit.textContent?.trim()).toBe('소스 바꾸기')

    fireEvent.input(runInput, { target: { value: 'run-new' } })
    await act(async () => { submit.click() })
    expect(calls).toEqual([{
      kind: 'replace_source',
      sourceId: 'f1',
      source: { kind: 'fusion_run', runId: 'run-new' },
      shown: fileEntryOf({ sources: [fus] }, 'f1'),
    }])
  })

  it('validates and submits browser_document flat scalar fields including nonnegative tab_id', async () => {
    const { container, calls } = mountSection([])
    const kindSelect = container.querySelector<HTMLSelectElement>('select[aria-label="소스 종류"]')!
    fireEvent.change(kindSelect, { target: { value: 'browser_document' } })
    const set = (label: string, value: string) => {
      const el = container.querySelector<HTMLInputElement>(`input[aria-label="${label}"]`)!
      fireEvent.input(el, { target: { value } })
    }
    set('브라우저 설치 id', 'browser-ego')
    set('브라우저 client_id', '11111111-1111-4111-8111-111111111111')
    set('브라우저 tab_id', '-2')
    set('브라우저 target_id', 'tgt-1')
    set('브라우저 environment', 'prod')
    set('브라우저 request_id', 'req-1')
    const submit = container.querySelector<HTMLButtonElement>('[data-testid="addon-source-submit"]')!
    expect(submit.disabled).toBe(true)
    expect(submit.title).toContain('tab_id')

    set('브라우저 tab_id', '5')
    expect(submit.disabled).toBe(false)
    await act(async () => { submit.click() })
    expect(calls).toEqual([{
      kind: 'add_source',
      sourceId: 'browser',
      source: {
        kind: 'browser_document',
        installationId: 'browser-ego',
        lane: 'live',
        clientId: '11111111-1111-4111-8111-111111111111',
        tabId: 5,
        targetId: 'tgt-1',
        environment: 'prod',
        requestId: 'req-1',
      },
    }])
  })
})
