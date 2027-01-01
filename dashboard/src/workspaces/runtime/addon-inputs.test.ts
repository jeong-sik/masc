import { act, cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { ok } from '../../lib/result'
import {
  laneAddonDeclarationRelayData,
  laneAddonDeclarationSourcePath,
} from '../../test-support/lane-addons-graphql'
import { AddonDeclarationCard } from './addon-declaration-card'
import {
  candidateKey,
  candidateLabel,
  changeBody,
  fileEntryOf,
  fileRecordEntryOf,
  inputCandidatesOf,
  inputRowsOf,
  isLaneOutputChange,
  isRecordChange,
  isValidRecordPath,
  parseNonNegativeInt,
  parseRecordPaths,
  recordRowsOf,
  suggestedRecordIdForKind,
  suggestedSourceId,
  suggestedSourceIdForKind,
  visibilityNarrowingNotice,
  type InputChange,
  type InputRow,
  type RecordRow,
} from './addon-inputs'
import { AddonInputsSection, AddonRecordsSection } from './addon-inputs-section'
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
    expect(changeBody({ kind: 'add_source', sourceId: 'scores', source: { kind: 'lane_output', to: { installationId: 'producer', outputId: 'runs' } } })).toEqual({
      kind: 'add_source', source_id: 'scores',
      fields: { kind: 'lane_output', installation_id: 'producer', output_id: 'runs', selection: 'latest_completed' },
    })
  })

  it('leaves output_id out for the whole output, and gives a removal no fields', () => {
    // The entry the admin was shown is for this dashboard to check against the file; the server is sent the id.
    expect(changeBody({ kind: 'replace_source', sourceId: 'scores', source: { kind: 'lane_output', to: { installationId: 'producer', outputId: null } }, shown: 'entry' })).toEqual({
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

describe('suggestedSourceIdForKind / parseNonNegativeInt / the fields of a source row', () => {
  it('picks unique default source ids for each non-lane_output kind', () => {
    expect(suggestedSourceIdForKind('snapshot_file', [])).toBe('snapshot')
    expect(suggestedSourceIdForKind('snapshot_file', ['snapshot', 'snapshot-2'])).toBe('snapshot-3')
    expect(suggestedSourceIdForKind('msx_capture', [])).toBe('msx')
    expect(suggestedSourceIdForKind('dos_capture', ['dos'])).toBe('dos-2')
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

  it('reads the fields the form edits from an entry, and none from one the form cannot hold', () => {
    const specOf = (entry: object) => {
      const rows = inputRowsOf({ sources: [entry] }, null)
      return rows.ok ? rows.value[0]?.spec : rows.error
    }
    expect(specOf({ source_id: 'snap', kind: 'snapshot_file', path: '/w/a.json' })).toEqual({ kind: 'snapshot_file', path: '/w/a.json' })
    expect(specOf({ source_id: 'msx', kind: 'msx_capture' })).toEqual({ kind: 'msx_capture' })
    expect(specOf({
      source_id: 'doc',
      kind: 'browser_document',
      installation_id: 'browser-ego',
      lane: 'live',
      client_id: '11111111-1111-4111-8111-111111111111',
      tab_id: 3,
      target_id: 'tgt',
      environment: 'dev',
      request_id: 'rq',
    })).toEqual({
      kind: 'browser_document',
      installationId: 'browser-ego',
      lane: 'live',
      clientId: '11111111-1111-4111-8111-111111111111',
      tabId: 3,
      targetId: 'tgt',
      environment: 'dev',
      requestId: 'rq',
    })
    expect(specOf({ source_id: 'doc', kind: 'browser_document', installation_id: 'b', lane: 'other', tab_id: 0 })).toBeNull()
    expect(specOf({ source_id: 'snap', kind: 'snapshot_file' })).toBeNull()
  })
})

describe('AddonInputsSection (non-lane_output editing & removal)', () => {
  const containers: HTMLDivElement[] = []
  afterEach(() => {
    cleanup()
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
    expect(submit().title).toBe('그 id는 다른 종류의 입력이 쓰고 있습니다.')

    fireEvent.input(idInput(), { target: { value: 'snap-1' } })
    expect(submit().textContent?.trim()).toBe('소스 추가')
    await act(async () => { submit().click() })
    expect(calls).toEqual([{
      kind: 'add_source',
      sourceId: 'snap-1',
      source: { kind: 'snapshot_file', path: '/abs/snap.json' },
    }])
  })

  it('prefills an existing snapshot_file row via 편집 and submits replace_source with shown CAS', async () => {
    const snap = { source_id: 's1', kind: 'snapshot_file', path: '/w/old.json' }
    const { container, calls } = mountSection([snap])
    const editBtn = container.querySelector<HTMLButtonElement>('[data-testid="addon-source-edit"]')!
    fireEvent.click(editBtn)
    const pathInput = container.querySelector<HTMLInputElement>('input[aria-label="스냅샷 경로"]')!
    expect(pathInput.value).toBe('/w/old.json')
    const submit = container.querySelector<HTMLButtonElement>('[data-testid="addon-source-submit"]')!
    expect(submit.textContent?.trim()).toBe('소스 바꾸기')

    fireEvent.input(pathInput, { target: { value: '/w/new.json' } })
    await act(async () => { submit.click() })
    expect(calls).toEqual([{
      kind: 'replace_source',
      sourceId: 's1',
      source: { kind: 'snapshot_file', path: '/w/new.json' },
      shown: fileEntryOf({ sources: [snap] }, 's1'),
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

const recordStandings = (rows: readonly RecordRow[]) => rows.map((row) => `${row.record.sourceId}:${row.standing}`)

describe('binding.records helpers', () => {
  it('treats omitted binding.records cleanly as empty and tracks standing across file and worker', () => {
    const empty = recordRowsOf({ sources: [] }, { sources: [] })
    expect(empty.ok && empty.value).toEqual([])

    const boardPub = { source_id: 'b', kind: 'board', visibilities: ['public'] }
    const boardReordered = { visibilities: ['public'], kind: 'board', source_id: 'b' }
    const wiki = { source_id: 'w', kind: 'wiki' }
    const oldRepo = { source_id: 'r', kind: 'repository', repository_id: 'masc', paths: ['lib/'] }
    const rows = recordRowsOf(
      { sources: [], records: [boardPub, wiki] },
      { sources: [], records: [oldRepo, boardReordered] },
    )
    expect(rows.ok && recordStandings(rows.value)).toEqual(['b:applied', 'w:file_only', 'r:worker_only'])
    expect(recordRowsOf({ sources: [], records: 'nope' }, null).ok).toBe(false)
    expect(recordRowsOf({ sources: [] }, { sources: [], records: {} }).ok).toBe(false)
    expect(recordRowsOf({ sources: [], records: [{ source_id: 'x', kind: 'unknown' }] }, null).ok).toBe(false)
  })

  it('reads canonical fileRecordEntryOf and generates unique default ids', () => {
    const binding = { sources: [], records: [{ source_id: 'b', kind: 'board', visibilities: ['public'] }] }
    const rows = recordRowsOf(binding, null)
    expect(rows.ok && rows.value[0]?.entry).toBe(fileRecordEntryOf(binding, 'b'))
    expect(fileRecordEntryOf({ sources: [] }, 'b')).toBeNull()
    expect(fileRecordEntryOf(binding, 'missing')).toBeNull()
    expect(suggestedRecordIdForKind('board', ['board'])).toBe('board-2')
    expect(suggestedRecordIdForKind('repository', [])).toBe('repo')
    expect(suggestedRecordIdForKind('wiki', [])).toBe('wiki')
    expect(suggestedRecordIdForKind('github_pulls', ['pulls', 'pulls-2'])).toBe('pulls-3')
  })

  it('validates and parses repository relative paths matching Lane_addon_records.valid_path', () => {
    expect(isValidRecordPath('lib/')).toBe(true)
    expect(isValidRecordPath('README.md')).toBe(true)
    expect(isValidRecordPath('a/b/c.ml')).toBe(true)
    expect(isValidRecordPath('')).toBe(false)
    expect(isValidRecordPath('/etc/passwd')).toBe(false)
    expect(isValidRecordPath('.')).toBe(false)
    expect(isValidRecordPath('..')).toBe(false)
    expect(isValidRecordPath('lib/../secret')).toBe(false)
    expect(isValidRecordPath('./lib')).toBe(false)

    expect(parseRecordPaths('lib/\r\n README.md \n\ndocs/a,b')).toEqual(ok(['lib/', 'README.md', 'docs/a,b']))
    expect(parseRecordPaths('  \n ')).toMatchObject({ ok: false })
    expect(parseRecordPaths('lib/\nlib/')).toMatchObject({ ok: false })
    expect(parseRecordPaths('lib/\n../outside')).toMatchObject({ ok: false })
    expect(parseRecordPaths('/abs/path')).toMatchObject({ ok: false })
  })

  it('reads the fields the form edits from each kind of grant, and none from one the form cannot hold', () => {
    const specOf = (entry: object) => {
      const rows = recordRowsOf({ sources: [], records: [entry] }, null)
      return rows.ok ? rows.value[0]?.spec : rows.error
    }
    expect(specOf({ source_id: 'b', kind: 'board', visibilities: ['public', 'internal'] })).toEqual({ kind: 'board', visibilities: ['public', 'internal'] })
    expect(specOf({ source_id: 'r', kind: 'repository', repository_id: 'masc', paths: ['lib/', 'README.md'] }))
      .toEqual({ kind: 'repository', repositoryId: 'masc', paths: ['lib/', 'README.md'] })
    for (const kind of ['wiki', 'tasks', 'goals', 'world_memory']) {
      expect(specOf({ source_id: kind, kind })).toEqual({ kind })
      expect(specOf({ source_id: kind, kind, visibilities: ['private'] })).toBeNull()
    }
    expect(specOf({ source_id: 'notes', kind: 'artifacts', visibilities: ['shared', 'private'] }))
      .toEqual({ kind: 'artifacts', visibilities: ['shared', 'private'] })
    expect(specOf({ source_id: 'notes', kind: 'artifacts', visibilities: ['internal'] })).toBeNull()
    expect(specOf({ source_id: 'p', kind: 'github_pulls', repository_id: 'masc' })).toEqual({ kind: 'github_pulls', repositoryId: 'masc' })

    expect(specOf({ source_id: 'b', kind: 'board', visibilities: [] })).toBeNull()
    expect(specOf({ source_id: 'b', kind: 'board', visibilities: ['secret'] })).toBeNull()
    expect(specOf({ source_id: 'b', kind: 'board', visibilities: ['public', 'public'] })).toBeNull()
    expect(specOf({ source_id: 'w', kind: 'wiki', extra: true })).toBeNull()
    expect(specOf({ source_id: 'r', kind: 'repository', repository_id: ' masc ', paths: ['lib/'] })).toBeNull()
    expect(specOf({ source_id: 'r', kind: 'repository', repository_id: 'masc', paths: ['../x'] })).toBeNull()
    // The server takes these two; the form would send them back changed.
    expect(specOf({ source_id: 'r', kind: 'repository', repository_id: 'masc', paths: ['docs/a '] })).toBeNull()
    expect(specOf({ source_id: 'r', kind: 'repository', repository_id: 'masc', paths: ['docs/a\nb'] })).toBeNull()
  })

  it('serializes add_record, replace_record, and remove_record wire bodies and classifies changes', () => {
    const addBoard: InputChange = { kind: 'add_record', sourceId: 'b', record: { kind: 'board', visibilities: ['public', 'direct'] } }
    const replaceRepo: InputChange = { kind: 'replace_record', sourceId: 'r', record: { kind: 'repository', repositoryId: 'masc', paths: ['lib/'] }, shown: 'e' }
    const addWiki: InputChange = { kind: 'add_record', sourceId: 'w', record: { kind: 'wiki' } }
    const addPulls: InputChange = { kind: 'add_record', sourceId: 'p', record: { kind: 'github_pulls', repositoryId: 'masc' } }
    const removeRec: InputChange = { kind: 'remove_record', sourceId: 'b', shown: 'e' }

    expect(changeBody(addBoard)).toEqual({ kind: 'add_record', source_id: 'b', fields: { kind: 'board', visibilities: ['public', 'direct'] } })
    expect(changeBody(replaceRepo)).toEqual({ kind: 'replace_record', source_id: 'r', fields: { kind: 'repository', repository_id: 'masc', paths: ['lib/'] } })
    expect(changeBody(addWiki)).toEqual({ kind: 'add_record', source_id: 'w', fields: { kind: 'wiki' } })
    expect(changeBody(addPulls)).toEqual({ kind: 'add_record', source_id: 'p', fields: { kind: 'github_pulls', repository_id: 'masc' } })
    expect(changeBody(removeRec)).toEqual({ kind: 'remove_record', source_id: 'b' })

    expect(isRecordChange(addBoard)).toBe(true)
    expect(isRecordChange(removeRec)).toBe(true)
    expect(isLaneOutputChange(addBoard)).toBe(false)
    expect(isLaneOutputChange({ kind: 'add_source', sourceId: 's', source: { kind: 'msx_capture' } })).toBe(false)
    expect(isLaneOutputChange({ kind: 'add_source', sourceId: 's', source: { kind: 'lane_output', to: { installationId: 'p', outputId: null } } })).toBe(true)
  })
})

describe('AddonRecordsSection (DOM)', () => {
  afterEach(() => {
    cleanup()
  })

  function mountRecords(fileRecords?: readonly unknown[], workerRecords?: readonly unknown[]) {
    const fileBinding = fileRecords === undefined ? { sources: [] } : { sources: [], records: fileRecords }
    const workerBinding = workerRecords === undefined ? { sources: [] } : { sources: [], records: workerRecords }
    const rows = recordRowsOf(fileBinding, workerBinding)
    expect(rows.ok).toBe(true)
    const calls: InputChange[] = []
    const rendered = render(
      html`<${AddonRecordsSection} rows=${rows} locked=${null} onChange=${async (change: InputChange) => { calls.push(change); return true }} />`,
    )
    return { container: rendered.container, calls }
  }

  it('requires explicit artifact scopes, preserves a private grant on edit and keeps world rows fieldless', async () => {
    const artifacts = { source_id: 'notes', kind: 'artifacts', visibilities: ['private'] }
    const { container, calls } = mountRecords([artifacts])
    const submit = container.querySelector<HTMLButtonElement>('[data-testid="addon-record-submit"]')!
    const kinds = container.querySelector<HTMLSelectElement>('[aria-label="기록 권한 종류"]')!
    fireEvent.change(kinds, { target: { value: 'artifacts' } })
    expect(submit.disabled).toBe(true)
    fireEvent.click(container.querySelector<HTMLButtonElement>('button[aria-label="notes 편집"]')!)
    await act(async () => submit.click())
    expect(changeBody(calls[0]!)).toEqual({ kind: 'replace_record', source_id: 'notes',
      fields: { kind: 'artifacts', visibilities: ['private'] } })
    expect(submit.disabled).toBe(true)
    for (const kind of ['tasks', 'goals', 'world_memory']) {
      fireEvent.change(kinds, { target: { value: kind } })
      await act(async () => submit.click())
      expect(changeBody(calls.at(-1)!)).toEqual({ kind: 'add_record', source_id: kind, fields: { kind } })
    }
  })

  it('offers remove with shown CAS on file-backed grants and omits controls on worker_only rows', async () => {
    const wiki = { source_id: 'w', kind: 'wiki' }
    const gone = { source_id: 'old', kind: 'github_pulls', repository_id: 'masc' }
    const { container, calls } = mountRecords([wiki], [gone])
    const removes = Array.from(container.querySelectorAll<HTMLButtonElement>('[data-testid="addon-record-remove"]'))
    expect(removes.map((b) => b.getAttribute('aria-label'))).toEqual(['w 빼기'])
    await act(async () => { removes[0]!.click() })
    expect(calls).toEqual([{
      kind: 'remove_record',
      sourceId: 'w',
      shown: fileRecordEntryOf({ sources: [], records: [wiki] }, 'w'),
    }])
    expect(container.querySelectorAll('[data-testid="addon-record-edit"]')).toHaveLength(1)
  })

  it('requires at least one board visibility and submits add_record with selected visibilities', async () => {
    const { container, calls } = mountRecords()
    const submit = () => container.querySelector<HTMLButtonElement>('[data-testid="addon-record-submit"]')!
    const pub = container.querySelector<HTMLInputElement>('input[aria-label="visibility public"]')!
    const internal = container.querySelector<HTMLInputElement>('input[aria-label="visibility internal"]')!
    expect(pub.checked).toBe(true)
    fireEvent.click(pub)
    expect(submit().disabled).toBe(true)
    fireEvent.click(pub)
    fireEvent.click(internal)
    expect(submit().disabled).toBe(false)
    await act(async () => { submit().click() })
    expect(calls).toEqual([{
      kind: 'add_record',
      sourceId: 'board',
      record: { kind: 'board', visibilities: ['public', 'internal'] },
    }])
  })

  it('validates repository paths, blocks cross-kind overwrite, and prefills 편집 for replace_record', async () => {
    const repo = { source_id: 'code', kind: 'repository', repository_id: 'masc', paths: ['lib/', 'README.md'] }
    const wiki = { source_id: 'notes', kind: 'wiki' }
    const { container, calls } = mountRecords([repo, wiki])
    const editBtn = container.querySelector<HTMLButtonElement>('button[aria-label="code 편집"]')!
    fireEvent.click(editBtn)
    const submit = () => container.querySelector<HTMLButtonElement>('[data-testid="addon-record-submit"]')!
    const idInput = container.querySelector<HTMLInputElement>('input[aria-label="기록 권한 id"]')!
    const pathsArea = container.querySelector<HTMLTextAreaElement>('textarea[aria-label="저장소 경로"]')!
    expect(pathsArea.value).toBe('lib/\nREADME.md')
    expect(submit().textContent?.trim()).toBe('권한 바꾸기')

    // Reject parent traversal
    fireEvent.input(pathsArea, { target: { value: 'lib/\n../secret' } })
    expect(submit().disabled).toBe(true)

    // Cross-kind id held by wiki stays blocked
    fireEvent.input(pathsArea, { target: { value: 'lib/\ndocs/' } })
    fireEvent.input(idInput, { target: { value: 'notes' } })
    expect(submit().disabled).toBe(true)
    expect(submit().title).toBe('그 id는 다른 종류의 기록 권한이 쓰고 있습니다.')

    fireEvent.input(idInput, { target: { value: 'code' } })
    expect(submit().disabled).toBe(false)
    await act(async () => { submit().click() })
    expect(calls).toEqual([{
      kind: 'replace_record',
      sourceId: 'code',
      record: { kind: 'repository', repositoryId: 'masc', paths: ['lib/', 'docs/'] },
      shown: fileRecordEntryOf({ sources: [], records: [repo, wiki] }, 'code'),
    }])
  })

  it('saves a grant with the paths it was opened with, also when a path holds a comma', async () => {
    const repo = { source_id: 'code', kind: 'repository', repository_id: 'masc', paths: ['docs/a,b', 'lib/'] }
    const { container, calls } = mountRecords([repo])
    fireEvent.click(container.querySelector<HTMLButtonElement>('button[aria-label="code 편집"]')!)
    fireEvent.input(container.querySelector<HTMLInputElement>('input[aria-label="저장소 id"]')!, { target: { value: 'other' } })
    await act(async () => { container.querySelector<HTMLButtonElement>('[data-testid="addon-record-submit"]')!.click() })
    expect(calls).toEqual([{
      kind: 'replace_record',
      sourceId: 'code',
      record: { kind: 'repository', repositoryId: 'other', paths: ['docs/a,b', 'lib/'] },
      shown: fileRecordEntryOf({ sources: [], records: [repo] }, 'code'),
    }])
  })

  it('shows raw-edit hint and disables replace for unreadable record entries while keeping 빼기 active', () => {
    const oddBoard = { source_id: 'odd', kind: 'board', visibilities: ['public'], unexpected: 1 }
    const oddWiki = { source_id: 'odd-wiki', kind: 'wiki', unexpected: 1 }
    const { container, calls } = mountRecords([oddBoard, oddWiki])
    const submit = () => container.querySelector<HTMLButtonElement>('[data-testid="addon-record-submit"]')!
    const hint = () => container.querySelector('[data-testid="addon-record-edit-hint"]')
    const idInput = () => container.querySelector<HTMLInputElement>('input[aria-label="기록 권한 id"]')!

    // Unreadable board: public must NOT be pre-checked, submit stays disabled even after checking public
    fireEvent.click(container.querySelector<HTMLButtonElement>('button[aria-label="odd 편집"]')!)
    expect(hint()?.textContent).toContain('열기')
    const publicBox = container.querySelector<HTMLInputElement>('input[aria-label="visibility public"]')!
    expect(publicBox.checked).toBe(false)
    expect(submit().disabled).toBe(true)
    expect(submit().title).toContain('열기')
    expect(container.querySelector<HTMLButtonElement>('button[aria-label="odd 빼기"]')?.disabled).toBe(false)

    fireEvent.click(publicBox)
    expect(publicBox.checked).toBe(true)
    expect(submit().disabled).toBe(true)
    expect(hint()?.textContent).toContain('열기')
    fireEvent.click(submit())
    expect(calls).toEqual([])

    // Switching to a fresh id lifts the unreadable block
    fireEvent.input(idInput(), { target: { value: 'fresh' } })
    expect(hint()).toBeNull()
    expect(submit().disabled).toBe(false)

    // Typing an unreadable board id directly also blocks replace_record
    fireEvent.input(idInput(), { target: { value: 'odd' } })
    expect(hint()?.textContent).toContain('열기')
    expect(submit().disabled).toBe(true)

    // Unreadable wiki (no extra fields): submit stays disabled
    fireEvent.click(container.querySelector<HTMLButtonElement>('button[aria-label="odd-wiki 편집"]')!)
    expect(hint()?.textContent).toContain('열기')
    expect(submit().disabled).toBe(true)
    expect(submit().title).toContain('열기')
    expect(container.querySelector<HTMLButtonElement>('button[aria-label="odd-wiki 빼기"]')?.disabled).toBe(false)
    fireEvent.click(submit())
    expect(calls).toEqual([])
  })
})

describe('AddonDeclarationCard (binding.records CAS & runId independence)', () => {
  const originalFetch = globalThis.fetch
  afterEach(() => {
    cleanup()
    globalThis.fetch = originalFetch
  })

  const jsonRes = (body: unknown, status = 200) =>
    new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })

  it.each(['saved', 'changed'] as const)('only saves the chosen file policy for the displayed revision (%s)', async outcome => {
    const path = '/api/v1/lane-addons/declaration'
    const records = [{ kind: 'repository', source_id: 'manual', repository_id: 'docs', paths: ['guide/'] }]
    const live = { sources: [], records, timezone: 'Asia/Seoul' }
    const changed = { ...live, repository_file_versions: 'last_read' }
    let revision = 'first'
    const original = 'id = "study"\n[binding]\nsources = []\n'
    const edited = original + 'repository_file_versions = "last_read"\n'
    const posts: unknown[] = []
    const doc = () => ({
      file_name: 'study.toml', source_path: `${dir}/study.toml`, installation_id: 'study',
      source_revision: revision, source_text: revision === 'saved' ? edited : original,
      binding: revision === 'saved' ? changed : live, enabled: true, run_id: 'study', validation: { messages: [] },
    })
    globalThis.fetch = async (input, init) => {
      if (laneAddonDeclarationSourcePath(input, init) !== null) return jsonRes(laneAddonDeclarationRelayData(doc()))
      if (init?.method === 'POST') {
        posts.push(JSON.parse(String(init.body)))
        if (String(input) === path + '/edit') return jsonRes({ source_text: edited })
        if (String(input) === path) {
          revision = 'saved'
          return jsonRes({ document: doc(), application: 'pending_reconciliation',
            write: { state: 'saved', owner_recheck_required: false, durability: 'durable', detail: null } })
        }
      }
      return jsonRes({}, 404)
    }
    const onSaved = vi.fn()
    const panel = (applied = false) => html`
      <${AddonDeclarationCard} sourcePath=${`${dir}/study.toml`} installationId="study"
        studyRecords=${true} studyFileVersions=${true} guided=${true} enabled=${true} listedRevision=${revision} lateSaves=${0}
        run=${{ applied: 'study', known: ['study'], moveOf: () => null, onRead: () => {}, subscribers: [] }}
        inputs=${{ workerBinding: applied ? changed : live, candidatesOf: () => [] }} onSaved=${onSaved} />
    `
    const view = render(panel())
    const select = await view.findByRole('combobox', { name: '노트에 담을 저장소 파일' })
    const save = view.getByRole('button', { name: '파일 버전 저장' })
    expect(select).toHaveProperty('value', 'all')
    expect(save).toHaveProperty('disabled', true)
    fireEvent.change(select, { target: { value: 'last_read' } })
    expect(view.getByText('저장 전')).toBeTruthy()
    expect(save).toHaveProperty('disabled', false)
    expect(posts).toEqual([])
    if (outcome === 'changed') revision = 'another-writer'
    await act(async () => { fireEvent.click(save) })
    expect(view.queryByText('저장 전')).toBeNull()
    if (outcome === 'changed') {
      expect(posts).toEqual([])
      expect(onSaved).not.toHaveBeenCalled()
      expect(view.getByRole('alert')).toBeTruthy()
      expect(view.getByRole('button', { name: '파일 버전 저장' })).toHaveProperty('disabled', true)
      return
    }
    expect(posts).toEqual([
      { source_text: original, change: { kind: 'set_binding_string', key: 'repository_file_versions', value: 'last_read' } },
      { mode: 'save', file_name: 'study.toml', expected_source_revision: 'first', source_text: edited },
    ])
    expect(onSaved).toHaveBeenCalledTimes(1)
    expect(view.getByText(/현재 적용 · 모든 버전/)).toBeTruthy()
    await act(async () => { view.rerender(panel(true)) })
    expect(view.queryByText(/현재 적용 ·/)).toBeNull()
    expect(view.getByRole('combobox', { name: '노트에 담을 저장소 파일' })).toHaveProperty('value', 'last_read')
    expect(view.getByRole('button', { name: '파일 버전 저장' })).toHaveProperty('disabled', true)
  })

  it('prepares a quiz grant without a write, checks the revision again and preserves a conflicting source id', async () => {
    const path = '/api/v1/lane-addons/declaration'
    const worker = [{ kind: 'tasks', source_id: 'recent' }, { kind: 'wiki', source_id: 'world_memory' }]
    const grant = { kind: 'world_memory', source_id: 'world_memory-2' }
    const posts: unknown[] = []
    let revision = 'first'
    const doc = () => ({
      file_name: 'study.toml', source_path: `${dir}/study.toml`, installation_id: 'study',
      source_revision: revision, source_text: revision === 'saved' ? 'edited file' : `id = "study"\n# ${revision}`, enabled: true, run_id: 'study',
      binding: { sources: [], records: revision === 'saved' ? [...worker, grant] : worker },
      validation: { messages: [] },
    })
    globalThis.fetch = async (input, init) => {
      if (laneAddonDeclarationSourcePath(input, init) !== null) return jsonRes(laneAddonDeclarationRelayData(doc()))
      if (init?.method === 'POST') {
        posts.push(JSON.parse(String(init.body)))
        if (String(input) === path + '/edit') return jsonRes({ source_text: 'edited file' })
        if (String(input) === path) {
          revision = 'saved'
          return jsonRes({ document: doc(), application: 'pending_reconciliation', write: { state: 'saved', owner_recheck_required: false, durability: 'durable', detail: null } })
        }
      }
      return jsonRes({}, 404)
    }
    const view = render(html`
      <${AddonDeclarationCard} sourcePath=${`${dir}/study.toml`} installationId="study"
        studyRecords=${true} guided=${true} enabled=${true} listedRevision="first" lateSaves=${0}
        run=${{ applied: 'study', known: ['study'], moveOf: () => null, onRead: () => {}, subscribers: [] }}
        inputs=${{ workerBinding: { sources: [], records: worker }, candidatesOf: () => [] }}
        onSaved=${() => {}} />
    `)
    const select = 'World Memory 공유 항목 선택'
    fireEvent.click(await view.findByRole('button', { name: select }))
    expect(view.queryByRole('button', { name: 'Task 선택' })).toBeNull()
    const kind = view.getByRole('combobox', { name: '기록 권한 종류' })
    const source = view.getByLabelText('기록 권한 id')
    if (!(kind instanceof HTMLSelectElement && source instanceof HTMLInputElement)) throw new Error('Missing grant fields')
    expect(document.activeElement).toBe(kind)
    expect(kind.value).toBe('world_memory')
    expect(source.value).toBe(grant.source_id)
    expect(posts).toEqual([])
    revision = 'changed'
    const save = view.getByRole('button', { name: '권한 추가' })
    await act(async () => { fireEvent.click(save) })
    expect(view.getByRole('alert')).toBeTruthy()
    expect(posts).toEqual([])
    await act(async () => { fireEvent.click(save) })
    expect(posts).toEqual([
      { source_text: 'id = "study"\n# changed', change: { kind: 'add_record', source_id: grant.source_id, fields: { kind: grant.kind } } },
      { mode: 'save', file_name: 'study.toml', expected_source_revision: 'changed', source_text: 'edited file' },
    ])
    expect(view.queryByRole('button', { name: select })).toBeNull()
    expect(view.container.querySelector('[data-source-id="world_memory-2"]')?.getAttribute('data-standing')).toBe('file_only')
  })

  it('does not block record edits on runId mismatch, enforces records CAS, and opens editor on uneditable_form', async () => {
    let runId = 'run-a'
    let storedText: string | undefined
    let records: unknown[] = [{ source_id: 'w', kind: 'wiki' }]
    let editMode: 'ok' | 'uneditable' = 'ok'
    const editCalls: unknown[] = []
    const saveCalls: unknown[] = []
    const doc = () => ({
      file_name: 'consumer.toml',
      source_path: `${dir}/consumer.toml`,
      source_revision: `rev-${runId}-${JSON.stringify(records)}`,
      enabled: true,
      run_id: runId,
      binding: { sources: [], records },
      source_text: storedText ?? `id = "consumer"\nrun_id = "${runId}"\nenabled = true\n[binding]\nsources = []\n`,
      validation: { messages: [] },
    })

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (laneAddonDeclarationSourcePath(input, init) !== null) return jsonRes(laneAddonDeclarationRelayData(doc()))
      if (url === '/api/v1/lane-addons/declaration/edit') {
        const parsed = JSON.parse(String(init?.body ?? '{}'))
        editCalls.push(parsed.change)
        if (editMode === 'uneditable') {
          return jsonRes({ error: { code: 'uneditable_form', message: 'records is inline' }, code: 'uneditable_form', message: 'records is inline' }, 422)
        }
        return jsonRes({ source_text: `${parsed.source_text}# edited\n` })
      }
      if (url === '/api/v1/lane-addons/declaration' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body ?? '{}'))
        saveCalls.push(body)
        storedText = body.source_text
        const last = editCalls.at(-1) as { kind?: string; source_id?: string } | undefined
        if (last?.kind === 'remove_record') {
          records = []
        } else if (last?.kind === 'add_record') {
          records = [...records, { source_id: last.source_id, kind: 'board', visibilities: ['public'] }]
        }
        return jsonRes({ document: doc(), application: 'pending_reconciliation', write: { state: 'saved', owner_recheck_required: false, durability: 'durable', detail: null } })
      }
      return jsonRes({})
    }) as typeof fetch

    const { container } = render(html`
      <${AddonDeclarationCard}
        sourcePath=${`${dir}/consumer.toml`}
        enabled=${true}
        listedRevision="rev-0"
        lateSaves=${0}
        run=${{
          applied: 'run-a',
          known: ['run-a', 'run-b'],
          moveOf: () => ({ joins: [], restarts: false, inputsLost: [], inputsGained: [], readersLost: [], readersGained: [], unknown: [] }),
          onRead: () => {},
          subscribers: [],
        }}
        inputs=${{ workerBinding: { sources: [], records: [] }, candidatesOf: () => [] }}
        onSaved=${() => {}}
      />
    `)

    await vi.waitFor(() => expect(container.querySelector('[data-testid="addon-record-remove"]')).not.toBeNull())

    // 1. Concurrent modification of the record entry is refused by fileRecordEntryOf CAS.
    records = [{ source_id: 'w', kind: 'github_pulls', repository_id: 'masc' }]
    await act(async () => { container.querySelector<HTMLButtonElement>('[data-testid="addon-record-remove"]')!.click() })
    await vi.waitFor(() => expect(container.querySelector('[role="alert"]')?.textContent).toContain('파일이 그사이 바뀌어서 기록 권한 w'))
    expect(editCalls).toEqual([])

    // 2. Server 422 uneditable_form opens the raw TOML editor.
    editMode = 'uneditable'
    await act(async () => { container.querySelector<HTMLButtonElement>('[data-testid="addon-record-remove"]')!.click() })
    await vi.waitFor(() => expect(container.querySelector('textarea[aria-label="선언 TOML"]')).not.toBeNull())
    expect(container.querySelector('[role="alert"]')?.textContent).toContain('records is inline')

    // 3. Close editor, change runId concurrently — remove_record and add_record MUST both proceed (not runId-scoped!).
    fireEvent.click(Array.from(container.querySelectorAll<HTMLButtonElement>('button')).find((b) => b.textContent?.trim() === '닫기')!)
    editMode = 'ok'
    runId = 'run-b'
    await act(async () => { container.querySelector<HTMLButtonElement>('[data-testid="addon-record-remove"]')!.click() })
    await vi.waitFor(() => expect(saveCalls).toHaveLength(1))
    expect(editCalls.at(-1)).toEqual({ kind: 'remove_record', source_id: 'w' })

    runId = 'run-c'
    await act(async () => { container.querySelector<HTMLButtonElement>('[data-testid="addon-record-submit"]')!.click() })
    await vi.waitFor(() => expect(saveCalls).toHaveLength(2))
    expect(editCalls.at(-1)).toEqual({ kind: 'add_record', source_id: 'board', fields: { kind: 'board', visibilities: ['public'] } })
  })

  it('encodes and routes set_enabled and set_run_id through POST /declaration/edit with 422 and non-422 handling', async () => {
    expect(changeBody({ kind: 'set_enabled', enabled: false })).toEqual({ kind: 'set_enabled', enabled: false })
    expect(changeBody({ kind: 'set_enabled', enabled: true })).toEqual({ kind: 'set_enabled', enabled: true })
    expect(changeBody({ kind: 'set_run_id', runId: 'study' })).toEqual({ kind: 'set_run_id', run_id: 'study' })

    let enabled = true
    let runId = 'run-a'
    let mode: 'ok' | 'uneditable' | 'bad_request' = 'ok'
    const editCalls: unknown[] = []
    const saveCalls: unknown[] = []
    const doc = () => ({
      file_name: 'consumer.toml',
      source_path: `${dir}/consumer.toml`,
      source_revision: `rev-${enabled}-${runId}`,
      enabled,
      run_id: runId,
      binding: { sources: [] },
      source_text: `id = "consumer"\nenabled = ${enabled}\nrun_id = "${runId}"\n[binding]\nsources = []\n`,
      validation: { messages: [] },
    })

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (laneAddonDeclarationSourcePath(input, init) !== null) return jsonRes(laneAddonDeclarationRelayData(doc()))
      if (url === '/api/v1/lane-addons/declaration/edit') {
        const parsed = JSON.parse(String(init?.body ?? '{}')) as { source_text: string; change: Record<string, unknown> }
        editCalls.push(parsed.change)
        if (mode === 'uneditable') {
          return jsonRes({ error: 'key written in uneditable form', code: 'uneditable_form' }, 422)
        }
        if (mode === 'bad_request') {
          return jsonRes({ error: 'run_id is blank', code: 'invalid_request' }, 400)
        }
        if (parsed.change.kind === 'set_enabled') {
          return jsonRes({ source_text: parsed.source_text.replace(/enabled = (true|false)/, `enabled = ${String(parsed.change.enabled)}`) })
        }
        return jsonRes({ source_text: parsed.source_text.replace(/run_id = "[^"]+"/, `run_id = ${JSON.stringify(parsed.change.run_id)}`) })
      }
      if (url === '/api/v1/lane-addons/declaration' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body ?? '{}')) as { source_text: string }
        saveCalls.push(body)
        enabled = !body.source_text.includes('enabled = false')
        runId = /run_id = "([^"]+)"/.exec(body.source_text)?.[1] ?? runId
        return jsonRes({ document: doc(), application: 'pending_reconciliation', write: { state: 'saved', owner_recheck_required: false, durability: 'durable', detail: null } })
      }
      return jsonRes({})
    }) as typeof fetch

    const { container } = render(html`
      <${AddonDeclarationCard}
        sourcePath=${`${dir}/consumer.toml`}
        enabled=${true}
        listedRevision="rev-0"
        lateSaves=${0}
        run=${{
          applied: 'run-a',
          known: ['run-a', 'study'],
          moveOf: () => ({ joins: [], restarts: false, inputsLost: [], inputsGained: [], readersLost: [], readersGained: [], unknown: [] }),
          onRead: () => {},
          subscribers: [],
        }}
        inputs=${{ workerBinding: { sources: [] }, candidatesOf: () => [] }}
        onSaved=${() => {}}
      />
    `)

    const powerBtn = () => container.querySelector<HTMLButtonElement>('[data-testid="addon-declaration-power"]')!
    const runInput = () => container.querySelector<HTMLInputElement>('input[aria-label="옮길 묶음"]')!
    const moveBtn = () => container.querySelector<HTMLButtonElement>('[data-testid="addon-declaration-move"]')!

    await vi.waitFor(() => expect(container.querySelector('[data-testid="addon-declaration-run"]')?.textContent).toContain('run-a'))

    // Non-422 refusal shows error notice without opening raw TOML editor.
    mode = 'bad_request'
    await act(async () => { powerBtn().click() })
    await vi.waitFor(() => expect(container.querySelector('[role="alert"]')?.textContent).toContain('enabled를 바꾸지 못했습니다'))
    expect(container.querySelector('textarea[aria-label="선언 TOML"]')).toBeNull()
    expect(editCalls.at(-1)).toEqual({ kind: 'set_enabled', enabled: false })
    expect(saveCalls).toHaveLength(0)

    // 422 uneditable_form opens raw TOML editor for set_run_id and preserves runTarget.
    mode = 'uneditable'
    fireEvent.input(runInput(), { target: { value: 'study' } })
    await act(async () => { moveBtn().click() })
    await vi.waitFor(() => expect(container.querySelector('textarea[aria-label="선언 TOML"]')).not.toBeNull())
    expect(container.querySelector('[role="alert"]')?.textContent).toContain('run_id를 대신 바꾸지 못했습니다')
    expect(runInput().value).toBe('study')
    expect(editCalls.at(-1)).toEqual({ kind: 'set_run_id', run_id: 'study' })
    expect(saveCalls).toHaveLength(0)

    // 200 edits succeed for both set_enabled and set_run_id.
    fireEvent.click(Array.from(container.querySelectorAll<HTMLButtonElement>('button')).find((b) => b.textContent?.trim() === '닫기')!)
    mode = 'ok'
    await act(async () => { powerBtn().click() })
    await vi.waitFor(() => expect(saveCalls).toHaveLength(1))
    expect(powerBtn().textContent?.trim()).toBe('켜기')

    await act(async () => { moveBtn().click() })
    await vi.waitFor(() => expect(saveCalls).toHaveLength(2))
    expect(runInput().value).toBe('')
    expect(container.querySelector('[data-testid="addon-declaration-run"]')?.textContent).toContain('study')
  })
})

describe('visibilityNarrowingNotice (#57275)', () => {
  afterEach(() => { cleanup() })

  const cand = (producerVisibility?: { readonly kind: 'shared' } | { readonly kind: 'operator' } | { readonly kind: 'keeper'; readonly keeper: string }) => ({
    installationId: 'upstream',
    outputId: 'summary',
    ...(producerVisibility === undefined ? {} : { producerVisibility }),
  })

  it('returns null when consumer/producer visibility is unknown or unchanged', () => {
    expect(visibilityNarrowingNotice(null, cand({ kind: 'operator' }))).toBeNull()
    expect(visibilityNarrowingNotice({ kind: 'shared' }, null)).toBeNull()
    expect(visibilityNarrowingNotice({ kind: 'shared' }, cand())).toBeNull()
    expect(visibilityNarrowingNotice({ kind: 'shared' }, cand({ kind: 'shared' }))).toBeNull()
    expect(visibilityNarrowingNotice({ kind: 'operator' }, cand({ kind: 'shared' }))).toBeNull()
    expect(visibilityNarrowingNotice({ kind: 'operator' }, cand({ kind: 'keeper', keeper: 'k1' }))).toBeNull()
    expect(visibilityNarrowingNotice({ kind: 'operator' }, cand({ kind: 'operator' }))).toBeNull()
    expect(visibilityNarrowingNotice({ kind: 'keeper', keeper: 'k1' }, cand({ kind: 'shared' }))).toBeNull()
    expect(visibilityNarrowingNotice({ kind: 'keeper', keeper: 'k1' }, cand({ kind: 'keeper', keeper: 'k1' }))).toBeNull()
  })

  it('warns on every narrowing merge matching Lane_addon_runtime.binding_visibility', () => {
    const sToOp = visibilityNarrowingNotice({ kind: 'shared' }, cand({ kind: 'operator' }))
    expect(sToOp).toContain('shared')
    expect(sToOp).toContain('operator')
    expect(sToOp).toContain('operator_authority = true')

    const sToK = visibilityNarrowingNotice({ kind: 'shared' }, cand({ kind: 'keeper', keeper: 'alpha' }))
    expect(sToK).toContain('alpha')
    expect(sToK).toContain('operator_authority = true')

    const kToOp = visibilityNarrowingNotice({ kind: 'keeper', keeper: 'alpha' }, cand({ kind: 'operator' }))
    expect(kToOp).toContain('alpha')
    expect(kToOp).toContain('operator')
    expect(kToOp).toContain('operator_authority = true')

    const kToOtherK = visibilityNarrowingNotice({ kind: 'keeper', keeper: 'alpha' }, cand({ kind: 'keeper', keeper: 'beta' }))
    expect(kToOtherK).toContain('alpha')
    expect(kToOtherK).toContain('beta')
    expect(kToOtherK).toContain('operator')
    expect(kToOtherK).toContain('operator_authority = true')
  })

  it('populates producerVisibility in inputCandidatesOf and renders pre-save status notice in AddonInputsSection', () => {
    const opWorker: LaneAddonInstanceRow = { ...worker('priv', 'world', ['runs']), visibility: { kind: 'operator' } }
    const sharedWorker: LaneAddonInstanceRow = { ...worker('pub', 'world', ['runs']), visibility: { kind: 'shared' } }
    const built = rack(
      [declaration('consumer', null), declaration('priv', 'i-priv'), declaration('pub', 'i-pub')],
      [opWorker, sharedWorker],
    )
    const candidates = inputCandidatesOf('consumer', 'world', built)
    expect(candidates.find((c) => c.installationId === 'priv')?.producerVisibility).toEqual({ kind: 'operator' })
    expect(candidates.find((c) => c.installationId === 'pub')?.producerVisibility).toEqual({ kind: 'shared' })

    const { container } = render(html`
      <${AddonInputsSection}
        rows=${ok<readonly InputRow[]>([])}
        candidates=${candidates}
        visibility=${{ kind: 'shared' }}
        locked=${null}
        onChange=${async () => true}
      />
    `)
    const notice = () => container.querySelector('[data-testid="addon-input-visibility-narrowing"]')
    const select = container.querySelector<HTMLSelectElement>('select[aria-label="이을 출력"]')!
    expect(notice()).toBeNull()

    const pubCand = candidates.find((c) => c.installationId === 'pub' && c.outputId === 'runs')!
    fireEvent.change(select, { target: { value: candidateKey(pubCand) } })
    expect(notice()).toBeNull()

    const privCand = candidates.find((c) => c.installationId === 'priv' && c.outputId === 'runs')!
    fireEvent.change(select, { target: { value: candidateKey(privCand) } })
    expect(notice()?.getAttribute('role')).toBe('status')
    expect(notice()?.textContent).toContain('operator_authority = true')
  })
})
