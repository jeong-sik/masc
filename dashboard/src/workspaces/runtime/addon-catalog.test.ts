// @vitest-environment jsdom

import { readFileSync } from 'node:fs'
import { dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { parse as parseToml } from 'smol-toml'
import { act, cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { html } from '../../lib/html'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import {
  isLaneAddonsRelayUrl,
  laneAddonDeclarationRelayData,
  laneAddonDeclarationSourcePath,
  laneAddonsRelayData,
} from '../../test-support/lane-addons-graphql'
import { makeSignedInSession } from '../../test-support/auth-session'
import { RoutedScreen } from '../../test-support/routed-screen'
import {
  buildInitialDeclarationToml,
  declarationFileNameOf,
  groupCatalogPackages,
  isValidDeclarationFileName,
  scopeAsksForModule,
  suggestedInstallationId,
  type CatalogPackage,
  visibleMachineStreamSources,
} from './addon-catalog'
import { AddonsTab } from './addons-tab'
import { SUBSCRIPTIONS_PATH } from './addon-subscriptions'
import { address } from './study.test-fixture'
import { machineStreamSources } from './machine-spectator'
import type { LaneAddonAskRow, LaneAddonDeclaration, LaneAddonInstanceRow } from './types'

function makeAsk(declarationId: string, askId: string): LaneAddonAskRow {
  return {
    declaration_id: declarationId,
    ask_id: askId,
    asked_at: 1_798_000_000,
    title: `Ask ${askId}`,
    context: null,
    keeper: null,
    questions: [{ questionId: 'q1', header: 'Continue', prompt: 'Continue?', mode: 'single', freeTextHint: null, choices: [] }],
  }
}

describe('groupCatalogPackages', () => {
  it('keeps single-revision packages flat with empty older lists in server order', () => {
    const entries = [
      { id: 'alpha', revision: '1.0.0', manifest_path: '/p/alpha/lane.toml' },
      { id: 'beta', revision: '0.2.0', manifest_path: '/p/beta/lane.toml' },
    ]
    expect(groupCatalogPackages(entries)).toEqual([
      { id: 'alpha', primary: entries[0], older: [] },
      { id: 'beta', primary: entries[1], older: [] },
    ])
  })

  it('folds additional revisions under the first-seen entry for each package id', () => {
    const a1 = { id: 'alpha', revision: '2.0.0', manifest_path: '/p/alpha-2/lane.toml' }
    const b1 = { id: 'beta', revision: '1.0.0', manifest_path: '/p/beta/lane.toml' }
    const a2 = { id: 'alpha', revision: '1.5.0', manifest_path: '/p/alpha-15/lane.toml' }
    const a3 = { id: 'alpha', revision: '1.0.0', manifest_path: '/p/alpha-1/lane.toml' }
    expect(groupCatalogPackages([a1, b1, a2, a3])).toEqual([
      { id: 'alpha', primary: a1, older: [a2, a3] },
      { id: 'beta', primary: b1, older: [] },
    ])
  })

  it('returns empty array for empty catalog', () => {
    expect(groupCatalogPackages([])).toEqual([])
  })
})

describe('scopeAsksForModule', () => {
  const asks = [makeAsk('decl-a', 'ask-1'), makeAsk('decl-b', 'ask-2'), makeAsk('decl-a', 'ask-3')]

  it('exposes the whole rack only when no individual module is being inspected', () => {
    expect(scopeAsksForModule(asks, { kind: 'rack' })).toEqual({ visible: asks, otherCount: 0 })
    expect(scopeAsksForModule(asks, { kind: 'module', installationId: null })).toEqual({ visible: [], otherCount: 3 })
  })

  it('filters asks to the selected declaration_id and counts other modules asks', () => {
    const scoped = scopeAsksForModule(asks, { kind: 'module', installationId: 'decl-a' })
    expect(scoped.visible.map((a) => a.ask_id)).toEqual(['ask-1', 'ask-3'])
    expect(scoped.otherCount).toBe(1)

    const none = scopeAsksForModule(asks, { kind: 'module', installationId: 'decl-c' })
    expect(none.visible).toEqual([])
    expect(none.otherCount).toBe(3)
  })
})

describe('visibleMachineStreamSources', () => {
  const [dos, msx] = machineStreamSources

  it('shows all sources in whole-rack mode', () => {
    expect(visibleMachineStreamSources(false, machineStreamSources, undefined, null)).toEqual(machineStreamSources)
  })

  it('scopes to the selected machine source, keeping an open spectator labeled when different', () => {
    expect(visibleMachineStreamSources(true, machineStreamSources, msx, null)).toEqual([msx])
    expect(visibleMachineStreamSources(true, machineStreamSources, msx, msx)).toEqual([msx])
    expect(visibleMachineStreamSources(true, machineStreamSources, msx, dos)).toEqual([msx, dos])
    expect(visibleMachineStreamSources(true, machineStreamSources, undefined, dos)).toEqual([dos])
    expect(visibleMachineStreamSources(true, machineStreamSources, undefined, null)).toEqual([])
  })
})

describe('declaration creation helpers', () => {
  it('suggests unique installation ids appending -2, -3 when taken', () => {
    expect(suggestedInstallationId('alpha', [])).toBe('alpha')
    expect(suggestedInstallationId('  alpha  ', ['beta'])).toBe('alpha')
    expect(suggestedInstallationId('alpha', ['alpha'])).toBe('alpha-2')
    expect(suggestedInstallationId('alpha', ['alpha', 'alpha-2'])).toBe('alpha-3')
    expect(suggestedInstallationId('alpha', ['alpha', 'alpha-3'])).toBe('alpha-2')
    expect(suggestedInstallationId('   ', [])).toBe('addon')
    expect(suggestedInstallationId('', ['addon'])).toBe('addon-2')
  })

  it('validates direct-child .toml declaration filenames matching Lane_addon_declaration.file_name', () => {
    expect(isValidDeclarationFileName('alpha.toml')).toBe(true)
    expect(isValidDeclarationFileName('alpha-2.toml')).toBe(true)
    expect(isValidDeclarationFileName('my_lane.v1.toml')).toBe(true)
    expect(isValidDeclarationFileName('..toml')).toBe(true)

    expect(isValidDeclarationFileName('')).toBe(false)
    expect(isValidDeclarationFileName('.toml')).toBe(false)
    expect(isValidDeclarationFileName('   .toml')).toBe(false)
    expect(isValidDeclarationFileName(' alpha.toml')).toBe(false)
    expect(isValidDeclarationFileName('alpha.toml ')).toBe(false)
    expect(isValidDeclarationFileName('dir/alpha.toml')).toBe(false)
    expect(isValidDeclarationFileName('../alpha.toml')).toBe(false)
    expect(isValidDeclarationFileName('dir\\alpha.toml')).toBe(false)
    expect(isValidDeclarationFileName('alpha\0.toml')).toBe(false)
    expect(isValidDeclarationFileName('alpha\n.toml')).toBe(false)
    expect(isValidDeclarationFileName('alpha\x7f.toml')).toBe(false)
    expect(isValidDeclarationFileName('alpha.json')).toBe(false)
  })

  it('derives valid filenames or empty string for blank/separator-only ids', () => {
    expect(declarationFileNameOf('alpha')).toBe('alpha.toml')
    expect(declarationFileNameOf('  alpha-2  ')).toBe('alpha-2.toml')
    expect(declarationFileNameOf('alpha.toml')).toBe('alpha.toml')
    expect(declarationFileNameOf('org/alpha')).toBe('org-alpha.toml')
    expect(declarationFileNameOf('a\\b\0c')).toBe('a-b-c.toml')
    for (const bad of ['', '   ', '/', '\\', '.', '..', '.toml', ' / .toml', '---']) {
      expect(declarationFileNameOf(bad)).toBe('')
    }
    for (const sample of ['alpha', 'org/alpha', 'a / b', 'x.toml', 'a .toml']) {
      const derived = declarationFileNameOf(sample)
      expect(derived).not.toBe('')
      expect(isValidDeclarationFileName(derived)).toBe(true)
    }
  })

  it('builds initial declaration TOML, with operator_authority only for a package that may run on this computer', () => {
    expect(buildInitialDeclarationToml({
      id: 'alpha-2',
      runId: 'bundle-1',
      source: { kind: 'manifest_path', manifestPath: '/ws/packages/alpha/lane.toml', runsOnHost: false },
    })).toBe([
      'id = "alpha-2"',
      'run_id = "bundle-1"',
      'manifest_path = "/ws/packages/alpha/lane.toml"',
      '',
      '[binding]',
      'sources = []',
      '',
    ].join('\n'))

    // Below `[binding]` the line would be a key of that table, and the server would not see it.
    expect(buildInitialDeclarationToml({
      id: 'alpha-2',
      runId: 'bundle-1',
      source: { kind: 'manifest_path', manifestPath: '/ws/packages/alpha/lane.toml', runsOnHost: true },
    }).split('[binding]')[0]).toContain('operator_authority = true\n')

    const carriedToml = buildInitialDeclarationToml({
      id: 'appraiser',
      runId: '   ',
      source: { kind: 'package', packageName: 'candle-appraiser' },
    })
    expect(carriedToml).toContain('run_id = "default"')
    expect(carriedToml).toContain('package = "candle-appraiser"')
    expect(carriedToml).not.toContain('manifest_path')
    expect(carriedToml).toContain('operator_authority = true')
    expect(carriedToml).not.toContain('records')

    const escaped = buildInitialDeclarationToml({
      id: 'a"b\\c\x7f\uD800😀',
      runId: 'r-1',
      source: { kind: 'manifest_path', manifestPath: '/ws/lane.toml', runsOnHost: false },
    })
    expect(escaped).toContain('id = "a\\"b\\\\c\\u007f\uFFFD😀"')
  })
})

function jsonRes(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

function makeInstance(input: {
  readonly instance_id: string
  readonly run_id: string
  readonly runtime_presence?: 'live' | 'retained'
  readonly title?: string
  readonly configuration?: unknown
}): LaneAddonInstanceRow {
  return {
    instance_id: input.instance_id,
    run_id: input.run_id,
    addon_id: 'alpha',
    title: input.title ?? 'Alpha',
    revision: 'rev-1',
    runtime_presence: input.runtime_presence ?? 'live',
    phase: { kind: 'observing' },
    incarnation: 'inc-1',
    observation_seq: 1,
    rows_count: 0,
    action_schema: null,
    binding: { sources: [] },
    visibility: { kind: 'shared' },
    ...(input.configuration === undefined ? {} : { configuration: input.configuration }),
    package: {
      outputs: { summary: { kind: 'json' } },
      exported_tools: [],
      contributions: ['observe'],
      refresh_policy: 'source_changes',
      model_access: 'disabled',
    },
  }
}

function makeDeclaration(id: string, sourcePath: string, instanceId: string | null = null): LaneAddonDeclaration {
  return {
    id,
    source_path: sourcePath,
    enabled: true,
    instance_id: instanceId,
    source_revision: 'a'.repeat(64),
    desired_revision: 'b'.repeat(64),
    application: instanceId === null ? { kind: 'starting' } : { kind: 'applied', instance_id: instanceId },
    title: id,
    ui_category: 'analysis',
  }
}

describe('AddonsTab 새 선언 만들기 (Layer 4)', () => {
  const originalFetch = globalThis.fetch

  beforeEach(() => {
    resetAuthStateForTests()
    resetShellStateForTests()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    cleanup()
    globalThis.fetch = originalFetch
    resourceCache.clearAll()
    resetShellStateForTests()
    resetAuthStateForTests()
  })

  const carried = {
    manifest_path: '/ws/.masc/packages/reporter/lane.toml', id: 'report', title: 'Reporter',
    revision: '1', carried: 'report-host',
  }
  type PackageReply = Pick<CatalogPackage, 'manifest_path' | 'id' | 'title' | 'revision' | 'carried'> & {
    readonly kind?: string
    readonly image?: { readonly state: string; readonly detail?: string }
    readonly registration?: { readonly run_id: string; readonly arguments: readonly unknown[] }
  }
  function serveCatalogPackages(...entries: PackageReply[]) {
    const previews: string[] = []
    const writes: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/lane-addons/declaration' && init?.method === 'POST') {
        const submitted: { source_text: string } = JSON.parse(String(init.body))
        writes.push(submitted.source_text)
        return jsonRes({ error: 'Already registered' }, 409)
      }
      if (url.startsWith('/api/v1/lane-addons/package-catalog')) {
        return jsonRes({
          root: '/ws/.masc/packages',
          entries: entries.map(entry => ({ kind: 'package', description: null, ...entry })),
        })
      }
      if (url.startsWith('/api/v1/lane-addons/package-preview')) {
        const path = new URL(url, 'http://localhost').searchParams.get('manifest_path')!
        previews.push(path)
        const entry = entries.find(item => item.manifest_path === path)
        const id = entry?.id ?? 'custom'
        return jsonRes({
          manifest_path: path, execution_revision: 'build',
          package: { id, title: entry?.title ?? id, revision: entry?.revision ?? '1', binding_schema: null },
          execution: { kind: 'host_process' },
          impact: { complete: true, items: [{ kind: 'output', effect: 'provided', name: id + '-output', detail: null }] },
        })
      }
      if (isLaneAddonsRelayUrl(url)) {
        return jsonRes(laneAddonsRelayData({
          configuration: { directory: '/ws/.masc/lane-addons', complete: true, issues: [], declarations: [] },
          instances: [],
          rows: [],
          coverage: [],
        }))
      }
      if (url.startsWith('/api/v1/lane-addons/asks')) return jsonRes({ asks: [] })
      if (url.startsWith('/api/v1/lane-addons/subscriptions')) return jsonRes({ revision: 'e'.repeat(64), subscriptions: [] })
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) return jsonRes({ ok: false, error: 'not attached' }, 503)
      return jsonRes({})
    }) as typeof fetch
    return { writes, previews }
  }

  it.each([false, true])('posts a table addressed by the actual campaign preset (preview=%s)', async preview => {
    const { writes } = serveCatalogPackages({
      id: 'trpg-table', title: 'TRPG table', revision: '1', carried: 'trpg-table',
      manifest_path: '/ws/.masc/packages/table/lane.toml',
      registration: { run_id: 'trpg-table', arguments: [] },
    })
    const view = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    fireEvent.click(await view.findByRole('button', { name: '패키지 탐색' }))
    if (preview) fireEvent.click(await view.findByRole('button', { name: '미리보기' }))
    fireEvent.click(await view.findByTestId(preview ? 'addon-preview-create-declaration' : 'addon-catalog-create-declaration'))
    expect(writes).toEqual([])
    fireEvent.click(view.getByTestId('addon-create-declaration-submit'))
    await view.findByTestId('addon-create-declaration-error')
    expect(writes).toHaveLength(1)
    const submitted = parseToml(writes[0]!)
    expect(submitted.package).toBe('trpg-table')
    expect(submitted.arguments).toBeUndefined()
    const path = resolve(dirname(fileURLToPath(import.meta.url)), '../../../../config/patch-templates/preset-trpg-table/patch.toml')
    const preset = parseToml(readFileSync(path, 'utf8'))
    const address = `addon:${submitted.run_id}/${submitted.id}`
    expect(preset.cables).toEqual(expect.arrayContaining([
      expect.objectContaining({ from: `${address}.out.exact:narrate` }),
      expect.objectContaining({ from: `${address}.out.exact:seat_1` }),
    ]))
  })

  it('keeps the Studio workspace path with Studio and respects a group chosen in preview', async () => {
    const args = ['--project-root', '/data/"my songs"/.masc/music/projects']
    const { writes } = serveCatalogPackages({
      id: 'music-studio', title: 'Studio', revision: '1', carried: 'music-studio',
      manifest_path: '/ws/.masc/packages/music/lane.toml',
      registration: { run_id: 'music-studio', arguments: args },
    }, { id: 'candle-appraiser', carried: 'candle-appraiser', title: 'Appraiser', revision: '1', manifest_path: '/appraiser/lane.toml' })
    const view = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    fireEvent.click(await view.findByRole('button', { name: '패키지 탐색' }))
    const studio = (await view.findByText('Studio')).closest<HTMLElement>('.la-package')!
    fireEvent.click(within(studio).getByRole('button', { name: '미리보기' }))
    const group = await view.findByLabelText('바로 실행할 그룹') as HTMLInputElement
    expect(group.value).toBe('music-studio')
    fireEvent.input(group, { target: { value: 'other-run' } })
    fireEvent.click(view.getByTestId('addon-preview-create-declaration'))
    const packages = view.getByLabelText('내장 패키지')
    const draft = () => parseToml((view.getByTestId('addon-create-declaration-toml') as HTMLTextAreaElement).value)
    expect(draft()).toMatchObject({ package: 'music-studio', run_id: 'other-run' })
    expect(draft().arguments).toBeUndefined()
    fireEvent.change(packages, { target: { value: 'candle-appraiser' } })
    expect(draft().package).toBe('candle-appraiser')
    expect(draft().arguments).toBeUndefined()
    expect(draft().run_id).toBe('other-run')
    fireEvent.change(packages, { target: { value: 'music-studio' } })
    fireEvent.input(view.getByLabelText('묶음 run_id'), { target: { value: 'music-studio' } })
    expect(draft().arguments).toEqual(args)
    fireEvent.input(view.getByLabelText('설치 id'), { target: { value: 'side-studio' } })
    expect(draft().arguments).toBeUndefined()
    fireEvent.input(view.getByLabelText('설치 id'), { target: { value: 'music-studio' } })
    fireEvent.click(view.getByTestId('addon-create-declaration-submit'))
    await view.findByTestId('addon-create-declaration-error')
    expect(parseToml(writes[0]!)).toMatchObject({
      package: 'music-studio', id: 'music-studio', run_id: 'music-studio', arguments: args,
    })
  })

  it('registers an operator-only palette worker from preview without attaching it manually', async () => {
    const { writes } = serveCatalogPackages({
      id: 'theme-studio', title: 'Theme Studio', revision: '1', carried: 'theme-studio',
      manifest_path: '/pkg/theme-studio/lane.toml',
    })
    const view = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    fireEvent.click(await view.findByRole('button', { name: '패키지 탐색' }))
    fireEvent.click(await view.findByRole('button', { name: '미리보기' }))
    const register = await view.findByTestId('addon-preview-create-declaration')
    expect(view.queryByTestId('addon-attach-binding')).toBeNull()
    expect(view.queryByRole('button', { name: '등록 없이 실행' })).toBeNull()
    fireEvent.click(register)
    expect(writes).toEqual([])
    fireEvent.click(view.getByTestId('addon-create-declaration-submit'))
    await view.findByTestId('addon-create-declaration-error')
    expect(writes).toHaveLength(1)
    expect(parseToml(writes[0]!)).toMatchObject({
      package: 'theme-studio', operator_authority: true, binding: { sources: [], records: [] },
    })
  })

  it('requires a host path for VST Phrase and submits one literal snapshot source', async () => {
    const { writes } = serveCatalogPackages({
      id: 'vst-phrase', title: 'VST Phrase', revision: '1', carried: 'vst-phrase',
      manifest_path: '/pkg/vst-phrase/lane.toml',
    }, { id: 'camera', carried: 'camera', title: 'Camera', revision: '1', manifest_path: '/camera/lane.toml' })
    const view = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    fireEvent.click(await view.findByRole('button', { name: '패키지 탐색' }))
    const vst = (await view.findByText('VST Phrase')).closest<HTMLElement>('.la-package')!
    fireEvent.click(within(vst).getByRole('button', { name: '미리보기' }))
    fireEvent.click(await view.findByTestId('addon-preview-create-declaration'))
    const path = view.getByRole('textbox', {
      name: 'VST 스냅샷 파일 경로',
      description: (text) => text.trim() !== '',
    })
    const submit = view.getByTestId('addon-create-declaration-submit') as HTMLButtonElement
    expect(submit.disabled).toBe(true)
    fireEvent.input(path, { target: { value: '  ' } })
    expect(submit.disabled).toBe(true)
    expect(writes).toEqual([])
    fireEvent.input(path, { target: { value: 'local/snapshot.json' } })
    expect(submit.disabled).toBe(false)
    const file = '/data/my "vst"/snapshot.json'
    fireEvent.input(path, { target: { value: file } })
    const packages = view.getByLabelText('내장 패키지')
    fireEvent.change(packages, { target: { value: 'camera' } })
    expect(view.queryByLabelText('VST 스냅샷 파일 경로')).toBeNull()
    expect(parseToml((view.getByTestId('addon-create-declaration-toml') as HTMLTextAreaElement).value))
      .toMatchObject({ package: 'camera', binding: { sources: [] } })
    fireEvent.change(packages, { target: { value: 'vst-phrase' } })
    expect((view.getByLabelText('VST 스냅샷 파일 경로') as HTMLInputElement).value).toBe(file)
    expect(submit.disabled).toBe(false)
    fireEvent.click(submit)
    await view.findByTestId('addon-create-declaration-error')
    expect(parseToml(writes[0]!)).toMatchObject({
      package: 'vst-phrase', operator_authority: true,
      binding: { sources: [{ source_id: 'vst-phrase', kind: 'snapshot_file', path: file }] },
    })
  })

  const quizPackage = {
    manifest_path: '/pkg/quiz/lane.toml', id: 'operator-quiz',
    title: 'Operator quiz', revision: '0.8.0', carried: 'operator-quiz',
  }
  it.each([
    { name: 'music-studio', args: ['--project-root', '/data/music'] },
    { name: 'trpg-table', args: [] },
    { name: 'theme-studio', args: [] },
  ])('isolates the Quiz grants from the $name starter settings in both directions', async ({ name, args }) => {
    const { writes } = serveCatalogPackages({
      id: name, title: name, revision: '1', carried: name, manifest_path: `/pkg/${name}/lane.toml`,
      registration: { run_id: name, arguments: args },
    }, quizPackage)
    const view = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    fireEvent.click(await view.findByRole('button', { name: '패키지 탐색' }))
    const entry = (await view.findByText(name, { selector: '.la-package strong' })).closest<HTMLElement>('.la-package')!
    await act(async () => { fireEvent.click(within(entry).getByRole('button', { name: '등록 설정' })) })
    const select = (value: string) => act(async () => {
      fireEvent.change(view.getByLabelText('내장 패키지'), { target: { value } })
    })
    const draft = () => parseToml((view.getByTestId('addon-create-declaration-toml') as HTMLTextAreaElement).value)
    const starter = draft()
    expect(starter).toMatchObject({ package: name, run_id: name, binding: { sources: [] } })
    if (name === 'theme-studio') {
      expect(starter.operator_authority).toBe(true)
      expect(starter.binding).toEqual({ sources: [], records: [] })
    } else expect(starter.binding).not.toHaveProperty('records')
    expect(starter.arguments).toEqual(args.length ? args : undefined)
    await select('operator-quiz')
    fireEvent.click(view.getByLabelText('Wiki'))
    const quiz = draft()
    expect(quiz.package).toBe('operator-quiz')
    expect(quiz.run_id).not.toBe(name)
    expect(quiz.arguments).toBeUndefined()
    expect(quiz.binding).toMatchObject({ records: [{ kind: 'wiki' }] })
    await select(name)
    expect(view.queryByLabelText('Wiki')).toBeNull()
    expect(draft()).toEqual(starter)
    await select('operator-quiz')
    expect(draft()).toEqual(quiz)
    expect(writes).toEqual([])
  })

  it('refuses malformed catalog suggestions before a registration can run', async () => {
    const { writes } = serveCatalogPackages({
      id: 'music-studio', title: 'Studio', revision: '1', carried: 'music-studio',
      manifest_path: '/ws/.masc/packages/music/lane.toml',
      registration: { run_id: 'music-studio', arguments: ['--project-root', null] },
    })
    const view = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    fireEvent.click(await view.findByRole('button', { name: '패키지 탐색' }))
    await view.findByText(/패키지 카탈로그 조회 실패/)
    expect(view.queryByTestId('addon-catalog-create-declaration')).toBeNull()
    expect(writes).toEqual([])
  })

  it('keeps a pending registration through the first rack read, using the newly taken ID', async () => {
    serveCatalogPackages(carried)
    const serve = globalThis.fetch
    let finishList!: (response: Response) => void
    let finishCatalog!: () => void
    const listing = new Promise<Response>(resolve => { finishList = resolve })
    const catalog = new Promise<void>(resolve => { finishCatalog = resolve })
    globalThis.fetch = async (input, init) => {
      const url = String(input)
      if (isLaneAddonsRelayUrl(url)) return listing
      if (url.startsWith('/api/v1/lane-addons/package-catalog')) await catalog
      return serve(input, init)
    }
    const { container } = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const tab = within(container)
    fireEvent.click(await tab.findByTestId('addon-new-declaration-btn'))
    await act(async () => finishList(jsonRes(laneAddonsRelayData({
      configuration: { directory: '/config', complete: true, issues: [], declarations: [{
        id: 'report-host', source_path: '/config/report-host.toml', enabled: false, instance_id: null,
        run_id: 'hall', application: { kind: 'inactive' },
      }] },
      instances: [],
    }))))
    await vi.waitFor(() => expect(container.querySelector('[data-module-id="report-host"]')).not.toBeNull())
    await act(async () => finishCatalog())
    const id = await tab.findByLabelText('설치 id') as HTMLInputElement
    expect(id.value).toBe('report-host-2')
  })

  it('offers the saved quiz sources before enabling it without treating a retained worker as connected', async () => {
    const id = 'reading'
    const source = makeDeclaration(id, '/cfg/reading.toml')
    const binding = { sources: [], records: [{ kind: 'tasks', source_id: 'recent' }] }
    const previous = makeInstance({
      instance_id: 'finished', run_id: 'study', runtime_presence: 'retained',
      configuration: { id, revision: source.desired_revision },
    })
    const saved = {
      ...source, binding, enabled: false, application: { kind: 'inactive' }, run_id: 'study',
      package: { ...previous.package, presentation: { description: null, readings: [], study: address } },
      visibility: { kind: 'operator' },
    }
    serveCatalogPackages(quizPackage)
    const serve = globalThis.fetch
    const posts: { url: string; body: unknown }[] = []
    globalThis.fetch = async (input, init) => {
      const url = String(input)
      if (isLaneAddonsRelayUrl(url)) return jsonRes(laneAddonsRelayData({
        configuration: { directory: '/cfg', complete: true, issues: [], declarations: [saved] },
        instances: [{ ...previous, binding, phase: { kind: 'retained' } }], rows: [], coverage: [],
      }))
      if (laneAddonDeclarationSourcePath(input, init) !== null) return jsonRes(laneAddonDeclarationRelayData({
        file_name: 'reading.toml', source_path: source.source_path, installation_id: id,
        source_revision: source.source_revision, source_text: 'id = "reading"\nenabled = false',
        enabled: false, run_id: saved.run_id, binding, validation: { messages: [] },
      }))
      if (url.startsWith('/api/v1/lane-addons/') && init?.method === 'POST') {
        posts.push({ url, body: JSON.parse(String(init.body)) })
      }
      return serve(input, init)
    }
    const view = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const records = await view.findByTestId('addon-records')
    expect(records.querySelector('[data-source-id="recent"]')?.getAttribute('data-standing')).toBe('file_only')
    const select = within(records).getByRole('button', { name: 'World Memory 공유 항목 선택' })
    await act(async () => { fireEvent.click(select) })
    expect(document.activeElement).toBe(within(records).getByLabelText('기록 권한 종류'))
    // Opening the installation reads subscriptions with a POST. No edit,
    // grant, subscription change or worker command should accompany it.
    expect(posts).toEqual([{ url: SUBSCRIPTIONS_PATH, body: { operation: 'inspect' } }])
  })

  it('offers records only for the built-in quiz and never gives another package its grants', async () => {
    const { writes } = serveCatalogPackages(quizPackage, {
      id: 'candle-appraiser', carried: 'candle-appraiser', title: 'Appraiser', revision: '1', manifest_path: '/appraiser/lane.toml',
    })
    const { container } = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const view = within(container)
    fireEvent.click(await view.findByTestId('addon-new-declaration-btn'))
    const packages = await view.findByLabelText('내장 패키지')
    fireEvent.change(packages, { target: { value: 'operator-quiz' } })
    const submit = view.getByTestId<HTMLButtonElement>('addon-create-declaration-submit')
    const file = view.getByTestId<HTMLTextAreaElement>('addon-create-declaration-toml')
    expect(submit.disabled).toBe(true)
    fireEvent.click(view.getByLabelText('게시된 공유 Artifact'))
    fireEvent.click(view.getByLabelText('Wiki'))
    const pick = view.getByRole<HTMLButtonElement>('button', { name: '공유 기억과 Task 함께 선택' })
    fireEvent.click(pick)
    expect(pick.disabled).toBe(true)
    expect(view.getByLabelText<HTMLInputElement>('World Memory 공유 항목').checked).toBe(true)
    expect(view.getByLabelText<HTMLInputElement>('Task').checked).toBe(true)
    expect(view.getByLabelText<HTMLInputElement>('Goal').checked).toBe(false)
    expect(writes).toEqual([])
    expect(submit.disabled).toBe(false)
    const wiki = { source_id: 'wiki', kind: 'wiki' }
    const shared = { source_id: 'artifacts', kind: 'artifacts', visibilities: ['shared'] }
    const memory = { source_id: 'world_memory', kind: 'world_memory' }
    const tasks = { source_id: 'tasks', kind: 'tasks' }
    expect(parseToml(file.value)).toMatchObject({ binding: { records: [wiki, shared, memory, tasks] } })
    fireEvent.click(view.getByLabelText('Task'))
    expect(parseToml(file.value)).toMatchObject({ binding: { records: [wiki, shared, memory] } })
    const timezone = view.getByLabelText('학습 기록 시간대')
    fireEvent.input(timezone, { target: { value: ' asia/seoul ' } })
    expect(submit.disabled).toBe(false)
    expect(file.value).toContain('timezone = "Asia/Seoul"')
    fireEvent.input(timezone, { target: { value: '+09:00' } })
    expect(submit.disabled).toBe(true)
    fireEvent.input(timezone, { target: { value: 'unknown/place' } })
    expect(submit.disabled).toBe(true)
    fireEvent.change(packages, { target: { value: 'candle-appraiser' } })
    expect(submit.disabled).toBe(false)
    expect(file.value).not.toContain('binding.records')
  })

  it('names the carried package instead of the folder that holds it', async () => {
    serveCatalogPackages({
      manifest_path: '/ws/.masc/packages/camera-0.2.0-0123456789ab/lane.toml',
      id: 'camera', title: 'Camera', revision: '0.2.0', carried: 'camera',
    }, carried)

    const { container } = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const browse = await vi.waitFor(() => {
      const button = Array.from(container.querySelectorAll('button')).find((b) => b.textContent?.trim() === '패키지 탐색')
      expect(button).toBeDefined()
      return button!
    })
    await act(async () => { fireEvent.click(browse) })
    const create = await vi.waitFor(() => {
      const button = container.querySelector<HTMLButtonElement>('[data-testid="addon-catalog-create-declaration"]')
      expect(button).not.toBeNull()
      return button!
    })
    fireEvent.click(create)

    const toml = container.querySelector<HTMLTextAreaElement>('[data-testid="addon-create-declaration-toml"]')!.value
    expect(toml).toContain('package = "camera"')
    expect(toml).toContain('operator_authority = true')
    expect(toml).not.toContain('manifest_path')
    const packages = container.querySelector<HTMLSelectElement>('select[aria-label="내장 패키지"]')!
    expect(packages.value).toBe('camera')
    fireEvent.change(packages, { target: { value: carried.carried } })
    const draft = container.querySelector<HTMLTextAreaElement>('[data-testid="addon-create-declaration-toml"]')!
    expect(draft.value).toContain('package = "report-host"')
    fireEvent.change(packages, { target: { value: 'camera' } })
    expect(draft.value).toBe(toml)
  })

  it.each([
    ['an entry of a kind', { kind: 'bundle' }, 'bundle'],
    ['an image state', { image: { state: 'pulling' } }, 'pulling'],
  ])('opens no package list on %s it does not know, and names it', async (_what, field, named) => {
    serveCatalogPackages({
      manifest_path: '/ws/.masc/packages/alpha/lane.toml', id: 'alpha', title: 'Alpha', revision: '1.0.0', ...field,
    })

    const { container } = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    fireEvent.click(await within(container).findByRole('button', { name: '패키지 탐색' }))

    await vi.waitFor(() => {
      const alerts = within(container).queryAllByRole('alert').map((alert) => alert.textContent)
      expect(alerts.join('\n')).toContain(named)
    })
    expect(container.textContent).not.toContain('설치된 패키지 (')
  })

  it('submits a disabled register binding, keeps a refused draft and clears its input when the manifest changes', async () => {
    const manifest = '/packages/review-join/lane.toml'
    const register = '/exports/계약 "검토"/register.json'
    const { writes } = serveCatalogPackages({ id: 'review-join', title: '합의 대조', revision: '0.1.0', manifest_path: manifest })
    const view = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    fireEvent.click(await view.findByRole('button', { name: '패키지 탐색' }))
    fireEvent.click(await view.findByTestId('addon-catalog-create-declaration'))
    const form = within(await view.findByTestId('addon-create-declaration-panel'))
    const submit = form.getByTestId<HTMLButtonElement>('addon-create-declaration-submit')
    const host = form.getByTestId<HTMLInputElement>('addon-create-runs-on-host')
    const file = form.getByTestId<HTMLTextAreaElement>('addon-create-declaration-toml')
    fireEvent.click(form.getByLabelText('스냅샷 파일 연결'))
    const path = form.getByLabelText<HTMLInputElement>('서버의 스냅샷 경로')
    fireEvent.change(path, { target: { value: 'register.json' } })
    expect(submit.disabled).toBe(true)
    fireEvent.change(form.getByLabelText('스냅샷 소스 ID'), { target: { value: 'contracts' } })
    expect(submit.disabled).toBe(true)
    fireEvent.change(path, { target: { value: register } })
    expect(parseToml(file.value).operator_authority).toBeUndefined()
    fireEvent.click(host)
    expect(writes).toEqual([])
    fireEvent.click(submit)
    await form.findByTestId('addon-create-declaration-error')
    expect(writes).toHaveLength(1)
    expect(parseToml(writes[0]!)).toMatchObject({
      manifest_path: manifest, operator_authority: true, enabled: false,
      binding: { sources: [{ source_id: 'contracts', kind: 'snapshot_file', path: register }] },
    })
    expect(submit.disabled).toBe(false)
    expect(path.value).toBe(register)
    fireEvent.input(form.getByLabelText('매니페스트 경로'), { target: { value: '/packages/another/lane.toml' } })
    expect(parseToml(file.value).binding).toEqual({ sources: [] })
    expect(parseToml(file.value).operator_authority).toBeUndefined()
    expect(form.queryByLabelText('서버의 스냅샷 경로')).toBeNull()
  })

  it('allows only the file it names to run on this computer', async () => {
    serveCatalogPackages({ manifest_path: '/ws/.masc/packages/alpha/lane.toml', id: 'alpha', title: 'Alpha', revision: '1.0.0' }, carried)

    const { container } = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    fireEvent.click(await within(container).findByRole('button', { name: '패키지 탐색' }))
    fireEvent.click((await within(container).findAllByTestId('addon-catalog-create-declaration'))[0]!)

    const box = () => container.querySelector<HTMLInputElement>('[data-testid="addon-create-runs-on-host"]')
    const allowed = () => container.querySelector<HTMLTextAreaElement>('[data-testid="addon-create-declaration-toml"]')!
      .value.includes('operator_authority = true')
    const kind = container.querySelector<HTMLSelectElement>('select[aria-label="패키지 지정 방식"]')!
    expect([box()?.checked, allowed()]).toEqual([false, false])

    fireEvent.click(box()!)
    expect([box()?.checked, allowed()]).toEqual([true, true])
    fireEvent.click(box()!)
    expect([box()?.checked, allowed()]).toEqual([false, false])

    fireEvent.click(box()!)
    fireEvent.input(container.querySelector('input[aria-label="매니페스트 경로"]')!, { target: { value: '/ws/.masc/packages/beta/lane.toml' } })
    expect([box()?.checked, allowed()]).toEqual([false, false])

    fireEvent.click(box()!)
    fireEvent.change(kind, { target: { value: 'package' } })
    expect([box(), allowed()]).toEqual([null, true])
    fireEvent.change(kind, { target: { value: 'manifest_path' } })
    expect([box()?.checked, allowed()]).toEqual([false, false])
  })

  it('loads capabilities for the selected built-in package without reusing a preview across drafts', async () => {
    const camera = { id: 'camera', carried: 'camera', title: 'Camera', revision: '2', manifest_path: '/camera/lane.toml' }
    const unavailable = {
      id: 'missing', carried: 'missing', title: 'Missing', revision: '1', manifest_path: '/missing/lane.toml',
      image: { state: 'unverified', detail: 'not installed' },
    }
    const { previews } = serveCatalogPackages(unavailable, carried, camera)
    const { container } = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const tab = within(container)
    fireEvent.click(await tab.findByTestId('addon-new-declaration-btn'))
    const form = within(await tab.findByTestId('addon-create-declaration-panel'))
    await form.findByText('report-output')
    expect(form.queryByText('masc carried-addon-setup --declared')).toBeNull()
    const choices = form.getByLabelText<HTMLSelectElement>('내장 패키지')
    expect(Array.from(choices.options, option => option.value)).not.toContain(unavailable.carried)
    fireEvent.change(choices, { target: { value: camera.carried } })
    expect(form.queryByText('report-output')).toBeNull()
    await form.findByText('camera-output')
    expect(previews).toEqual([carried.manifest_path, camera.manifest_path])
    const toml = form.getByTestId('addon-create-declaration-toml') as HTMLTextAreaElement
    fireEvent.input(toml, { target: { value: toml.value + '# edited' } })
    expect(form.queryByText('camera-output')).toBeNull()
  })

  it('leaves a manual path available when the catalog has no verified built-in package', async () => {
    const { previews } = serveCatalogPackages({ ...carried, image: { state: 'unverified', detail: 'not installed' } })
    const { container } = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    fireEvent.click(await within(container).findByTestId('addon-new-declaration-btn'))
    const input = await within(container).findByLabelText('매니페스트 경로')
    const submit = within(container).getByTestId('addon-create-declaration-submit') as HTMLButtonElement
    expect(submit.disabled).toBe(true)
    fireEvent.input(input, { target: { value: 'addons/reader/lane.toml' } })
    expect(submit.disabled).toBe(false)
    expect(within(container).queryByLabelText('내장 패키지')).toBeNull()
    // Nothing else on the page says how a built-in package gets into the workspace.
    within(container).getByText('masc carried-addon-setup --declared')
    expect(previews).toEqual([])
    fireEvent.click(within(container).getByRole('button', { name: '이 파일의 기능 확인' }))
    await within(container).findByText('custom-output')
    expect(previews).toEqual(['addons/reader/lane.toml'])
    fireEvent.input(input, { target: { value: 'addons/writer/lane.toml' } })
    expect(within(container).queryByText('custom-output')).toBeNull()
    expect(previews).toEqual(['addons/reader/lane.toml'])
  })

  it('prefills from catalog, preserves draft on 409/422 refusal, posts mode=create, toasts, closes, and selects new module', async () => {
    const manifestPath = '/ws/.masc/packages/alpha/lane.toml'
    const alphaPath = '/ws/.masc/lane-addons/alpha.toml'
    const createdPath = '/ws/.masc/lane-addons/alpha-scorer.toml'
    let declarations: LaneAddonDeclaration[] = [makeDeclaration('alpha', alphaPath, 'inst-alpha')]
    const instances: LaneAddonInstanceRow[] = [
      makeInstance({
        instance_id: 'inst-alpha',
        run_id: 'bundle-1',
        configuration: { id: 'alpha', revision: 'b'.repeat(64) },
      }),
    ]
    const createBodies: Record<string, unknown>[] = []
    const readDeclPaths: string[] = []
    let mode: 'conflict' | 'invalid' | 'ok' = 'conflict'
    let addonsReads = 0

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (init?.method === 'POST' && url === '/api/v1/lane-addons/declaration') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        createBodies.push(body)
        if (mode === 'conflict') {
          return jsonRes({ error: 'declaration source changed; already exists', code: 'revision_conflict', current: null }, 409)
        }
        if (mode === 'invalid') {
          return jsonRes({ error: 'binding.sources requires a list', code: 'invalid_declaration', current: null }, 422)
        }
        declarations = [...declarations, makeDeclaration('alpha-scorer', createdPath, null)]
        return jsonRes({
          document: {
            file_name: body.file_name,
            source_path: createdPath,
            source_text: body.source_text,
            source_revision: 'c'.repeat(64),
            desired_revision: 'd'.repeat(64),
            enabled: true,
            run_id: 'bundle-2',
            binding: { sources: [] },
            validation: { valid: true, messages: [] },
          },
          write: { state: 'created', durability: 'durable', detail: null },
          application: 'pending_reconciliation',
        })
      }
      const declSourcePath = laneAddonDeclarationSourcePath(input, init)
      if (declSourcePath !== null) {
        readDeclPaths.push(declSourcePath)
        return jsonRes(laneAddonDeclarationRelayData({
          file_name: declSourcePath.split('/').at(-1) ?? 'decl.toml',
          source_path: declSourcePath,
          source_text: `id = "alpha"\nrun_id = "bundle-1"\nmanifest_path = "${manifestPath}"\n\n[binding]\nsources = []\n`,
          source_revision: 'c'.repeat(64),
          desired_revision: 'd'.repeat(64),
          installation_id: 'alpha',
          enabled: true,
          run_id: declSourcePath === createdPath ? 'bundle-2' : 'bundle-1',
          binding: { sources: [] },
          validation: { valid: true, messages: [] },
        }))
      }
      if (url.startsWith('/api/v1/lane-addons/package-catalog')) {
        return jsonRes({
          root: '/ws/.masc/packages',
          entries: [
            { kind: 'package', manifest_path: manifestPath, id: 'alpha', title: 'Alpha', revision: '1.0.0', description: null },
          ],
        })
      }
      if (isLaneAddonsRelayUrl(url)) {
        addonsReads += 1
        return jsonRes(laneAddonsRelayData({
          configuration: { directory: '/ws/.masc/lane-addons', complete: true, issues: [], declarations },
          instances,
          rows: [],
          coverage: [],
        }))
      }
      if (url.startsWith('/api/v1/lane-addons/asks')) return jsonRes({ asks: [] })
      if (url.startsWith('/api/v1/lane-addons/subscriptions')) return jsonRes({ revision: 'e'.repeat(64), subscriptions: [] })
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) return jsonRes({ ok: false, error: 'not attached' }, 503)
      return jsonRes({})
    }) as typeof fetch

    const { container } = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await vi.waitFor(() => expect(addonsReads).toBeGreaterThan(0))

    const catalogBtn = Array.from(container.querySelectorAll('button')).find((b) => b.textContent?.trim() === '패키지 탐색')!
    await act(async () => { fireEvent.click(catalogBtn) })

    const createFromRow = await vi.waitFor(() => {
      const btn = container.querySelector<HTMLButtonElement>('[data-testid="addon-catalog-create-declaration"]')
      expect(btn).not.toBeNull()
      return btn!
    })
    fireEvent.click(createFromRow)

    const idInput = container.querySelector<HTMLInputElement>('input[aria-label="설치 id"]')!
    const fileInput = container.querySelector<HTMLInputElement>('input[aria-label="선언 파일 이름"]')!
    const runInput = container.querySelector<HTMLInputElement>('input[aria-label="묶음 run_id"]')!
    const tomlArea = container.querySelector<HTMLTextAreaElement>('[data-testid="addon-create-declaration-toml"]')!
    const submitBtn = () => container.querySelector<HTMLButtonElement>('[data-testid="addon-create-declaration-submit"]')!

    expect(idInput.value).toBe('alpha-2')
    expect(fileInput.value).toBe('alpha-2.toml')
    expect(runInput.value).toBe('bundle-1')
    const listEl = document.getElementById(runInput.getAttribute('list') ?? '')
    const datalistValues = Array.from(listEl?.querySelectorAll('option') ?? []).map((o) => o.getAttribute('value'))
    expect(datalistValues).toContain('bundle-1')
    expect(tomlArea.value).toContain('id = "alpha-2"')
    expect(tomlArea.value).toContain(`manifest_path = "${manifestPath}"`)

    // Syncing id and run_id updates file_name and TOML until hand-edited
    fireEvent.input(idInput, { target: { value: 'alpha-scorer' } })
    fireEvent.input(runInput, { target: { value: 'bundle-2' } })
    expect(fileInput.value).toBe('alpha-scorer.toml')
    expect(tomlArea.value).toContain('id = "alpha-scorer"')
    expect(tomlArea.value).toContain('run_id = "bundle-2"')

    // Invalid direct-child filename disables submit
    fireEvent.input(fileInput, { target: { value: '../escape.toml' } })
    expect(submitBtn().disabled).toBe(true)
    fireEvent.input(fileInput, { target: { value: 'alpha-scorer.toml' } })
    expect(submitBtn().disabled).toBe(false)

    // Hand-editing TOML stops subsequent id/run_id edits from overwriting the textarea
    const customToml = `${tomlArea.value}# operator note\n`
    fireEvent.input(tomlArea, { target: { value: customToml } })
    fireEvent.input(runInput, { target: { value: 'bundle-3' } })
    expect(tomlArea.value).toBe(customToml)

    const replace = vi.spyOn(window, 'confirm').mockReturnValue(false)
    try {
      fireEvent.click(createFromRow)
      fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="addon-new-declaration-btn"]')!)
      expect(replace).toHaveBeenCalledTimes(2)
      expect(container.querySelector<HTMLTextAreaElement>('[data-testid="addon-create-declaration-toml"]')?.value).toBe(customToml)
      expect(createBodies).toHaveLength(0)
    } finally {
      replace.mockRestore()
    }

    // 409 conflict preserves draft and shows server's exact error message
    await act(async () => { fireEvent.click(submitBtn()) })
    expect(createBodies[0]).toEqual({ mode: 'create', file_name: 'alpha-scorer.toml', source_text: customToml })
    expect('expected_source_revision' in createBodies[0]!).toBe(false)
    expect(container.querySelector('[data-testid="addon-create-declaration-error"]')?.textContent?.trim())
      .toBe('declaration source changed; already exists')
    expect(container.querySelector<HTMLTextAreaElement>('[data-testid="addon-create-declaration-toml"]')?.value).toBe(customToml)

    // 422 refusal preserves draft and shows server's exact error message
    mode = 'invalid'
    await act(async () => { fireEvent.click(submitBtn()) })
    expect(container.querySelector('[data-testid="addon-create-declaration-error"]')?.textContent?.trim())
      .toBe('binding.sources requires a list')
    expect(container.querySelector<HTMLTextAreaElement>('[data-testid="addon-create-declaration-toml"]')?.value).toBe(customToml)

    // 200 created pushes toast, closes create + catalog panels, reloads rack, and selects the new module
    mode = 'ok'
    await act(async () => { fireEvent.click(submitBtn()) })
    expect(shellToasts.value.some((toast) => toast.message === 'alpha-scorer.toml 선언 생성됨')).toBe(true)
    expect(container.querySelector('[data-testid="addon-create-declaration-panel"]')).toBeNull()
    expect(container.textContent).not.toContain('설치된 패키지 (')

    await vi.waitFor(() => {
      expect(readDeclPaths).toContain(createdPath)
      const selectedRackBtn = container.querySelector('button[aria-pressed="true"][data-module-id="alpha-scorer"]')
        ?? Array.from(container.querySelectorAll('button[aria-pressed="true"]')).find((b) => b.textContent?.includes('alpha-scorer'))
      expect(selectedRackBtn).toBeTruthy()
    })
  })

  it.each([false, true])('follows a new declaration unless the operator moved during the save (moved=%s)', async moved => {
    const createdPath = '/ws/.masc/lane-addons/candle-appraiser.toml'
    let finish!: () => void
    const saving = new Promise<void>(resolve => { finish = resolve })
    let declarations: LaneAddonDeclaration[] = []
    const instances: LaneAddonInstanceRow[] = [
      makeInstance({ instance_id: 'inst-past', run_id: 'old-run', runtime_presence: 'retained', title: 'Old worker' }),
    ]
    const createBodies: Record<string, unknown>[] = []
    let addonsReads = 0

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.startsWith('/api/v1/lane-addons/package-catalog')) return jsonRes({ entries: [{
        kind: 'package', id: 'candle-appraiser', title: 'Appraiser', revision: '1', description: null,
        manifest_path: '/ws/.masc/packages/appraiser/lane.toml', carried: 'candle-appraiser',
      }] })
      if (init?.method === 'POST' && url === '/api/v1/lane-addons/declaration') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        createBodies.push(body)
        await saving
        declarations = [makeDeclaration('candle-appraiser', createdPath, null)]
        return jsonRes({
          document: {
            file_name: 'candle-appraiser.toml',
            source_path: createdPath,
            source_text: body.source_text,
            source_revision: 'c'.repeat(64),
            desired_revision: 'd'.repeat(64),
            enabled: true,
            run_id: 'default',
            binding: { sources: [] },
            validation: { valid: true, messages: [] },
          },
          write: { state: 'created', durability: 'durable', detail: null },
          application: 'pending_reconciliation',
        })
      }
      if (laneAddonDeclarationSourcePath(input, init) !== null) {
        return jsonRes(laneAddonDeclarationRelayData({
          file_name: 'candle-appraiser.toml',
          source_path: createdPath,
          source_text: 'id = "candle-appraiser"\nrun_id = "default"\npackage = "candle-appraiser"\n\n[binding]\nsources = []\n',
          source_revision: 'c'.repeat(64),
          desired_revision: 'd'.repeat(64),
          installation_id: 'candle-appraiser',
          enabled: true,
          run_id: 'default',
          binding: { sources: [] },
          validation: { valid: true, messages: [] },
        }))
      }
      if (isLaneAddonsRelayUrl(url)) {
        addonsReads += 1
        return jsonRes(laneAddonsRelayData({
          configuration: { directory: '/ws/.masc/lane-addons', complete: true, issues: [], declarations },
          instances,
          rows: [],
          coverage: [],
        }))
      }
      if (url.startsWith('/api/v1/lane-addons/asks')) return jsonRes({ asks: [] })
      if (url.startsWith('/api/v1/lane-addons/subscriptions')) return jsonRes({ revision: 'e'.repeat(64), subscriptions: [] })
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) return jsonRes({ ok: false, error: 'not attached' }, 503)
      return jsonRes({})
    }) as typeof fetch

    const { container } = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await vi.waitFor(() => expect(addonsReads).toBeGreaterThan(0))

    // Switch to 과거 분리·실패 이력 first
    const pastBtn = await within(container).findByRole('button', { name: /과거 분리·실패 이력/ })
    fireEvent.click(pastBtn)
    expect(pastBtn.getAttribute('aria-pressed')).toBe('true')

    fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="addon-new-declaration-btn"]')!)
    const pkgSelect = await within(container).findByLabelText('내장 패키지') as HTMLSelectElement
    expect(pkgSelect.value).toBe('candle-appraiser')

    const tomlArea = container.querySelector<HTMLTextAreaElement>('[data-testid="addon-create-declaration-toml"]')!
    expect(tomlArea.value).toContain('id = "candle-appraiser"')
    expect(tomlArea.value).toContain('package = "candle-appraiser"')
    expect(tomlArea.value).not.toContain('manifest_path')

    await act(async () => {
      fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="addon-create-declaration-submit"]')!)
    })
    expect(createBodies).toHaveLength(1)
    expect(createBodies[0]?.file_name).toBe('candle-appraiser.toml')
    if (moved) {
      fireEvent.click(within(container).getByRole('button', { name: '연결도' }))
      fireEvent.click(pastBtn)
    }
    await act(async () => { finish() })
    await vi.waitFor(() => expect(container.querySelector('[data-testid="addon-create-declaration-panel"]')).toBeNull())

    await vi.waitFor(() => {
      const rackBtn = within(container).getByRole('button', { name: '현재' })
      expect(rackBtn.getAttribute('aria-pressed')).toBe(moved ? 'false' : 'true')
    })
  })

  it('hides + 새 선언 and catalog 선언 만들기 for non-admin worker sessions', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    let addonsReads = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/lane-addons/package-catalog')) {
        return jsonRes({
          root: '/ws/.masc/packages',
          entries: [
            { kind: 'package', manifest_path: '/ws/packages/alpha/lane.toml', id: 'alpha', title: 'Alpha', revision: '1.0.0', description: null },
          ],
        })
      }
      if (isLaneAddonsRelayUrl(url)) {
        addonsReads += 1
        return jsonRes(laneAddonsRelayData({ configuration: null, instances: [], rows: [], coverage: [] }))
      }
      if (url.startsWith('/api/v1/lane-addons/asks')) return jsonRes({ asks: [] })
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) return jsonRes({ ok: false, error: 'not attached' }, 503)
      return jsonRes({})
    }) as typeof fetch

    const { container } = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await vi.waitFor(() => expect(addonsReads).toBeGreaterThan(0))
    expect(container.querySelector('[data-testid="addon-new-declaration-btn"]')).toBeNull()

    const catalogBtn = Array.from(container.querySelectorAll('button')).find((b) => b.textContent?.trim() === '패키지 탐색')!
    await act(async () => { fireEvent.click(catalogBtn) })
    await vi.waitFor(() => expect(container.textContent).toContain('설치된 패키지 (1)'))
    expect(container.querySelector('[data-testid="addon-catalog-create-declaration"]')).toBeNull()
  })
})
