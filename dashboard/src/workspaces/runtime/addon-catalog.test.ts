// @vitest-environment jsdom

import { act, cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { html } from '../../lib/html'
import { ok, err } from '../../lib/result'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import {
  buildInitialDeclarationToml,
  CARRIED_PACKAGES,
  declarationFileNameOf,
  groupCatalogPackages,
  isBrowserAddonSelection,
  isValidDeclarationFileName,
  scopeAsksForModule,
  suggestedInstallationId,
  visibleMachineStreamSources,
} from './addon-catalog'
import { AddonsTab } from './addons-tab'
import { machineStreamSources } from './machine-spectator'
import type { RackWiring } from './addon-rack'
import type { LaneAddonAskRow, LaneAddonDeclaration, LaneAddonInstanceRow } from './types'

function makeWiring(browserService: boolean): RackWiring {
  return {
    inputs: [],
    records: [],
    outputs: [],
    exportedTools: [],
    contributions: ['observe'],
    exactOutputs: [],
    refreshPolicy: 'every_hint',
    visibility: { kind: 'shared' },
    hostSampling: false,
    webSearch: false,
    browserService,
  }
}

function makeAsk(declarationId: string, askId: string): LaneAddonAskRow {
  return {
    declaration_id: declarationId,
    ask_id: askId,
    title: `Ask ${askId}`,
    asked_at: 1_700_000_000,
    context: null,
    questions: [{ id: 'q1', prompt: 'Continue?' }],
    resolution: { state: 'open' },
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

describe('isBrowserAddonSelection', () => {
  it('recognizes uiCategory browser, wiring browserService, package.service browser, and browser addon_id', () => {
    expect(isBrowserAddonSelection({ uiCategory: 'browser', wiring: null }, null)).toBe(true)
    expect(isBrowserAddonSelection({ uiCategory: 'analysis', wiring: ok(makeWiring(true)) }, null)).toBe(true)
    expect(isBrowserAddonSelection(null, { addon_id: 'custom', package: { service: 'browser' } })).toBe(true)
    expect(isBrowserAddonSelection(null, { addon_id: 'browser-ego' })).toBe(true)
    expect(isBrowserAddonSelection(null, { addon_id: 'browser' })).toBe(true)
  })

  it('returns false for non-browser modules and empty selections', () => {
    expect(isBrowserAddonSelection(null, null)).toBe(false)
    expect(isBrowserAddonSelection({ uiCategory: 'execution_environment', wiring: ok(makeWiring(false)) }, { addon_id: 'msx-machine' })).toBe(false)
    expect(isBrowserAddonSelection({ uiCategory: 'analysis', wiring: err('bad wiring') }, { addon_id: 'fusion-report' })).toBe(false)
  })
})

describe('scopeAsksForModule', () => {
  const asks = [makeAsk('decl-a', 'ask-1'), makeAsk('decl-b', 'ask-2'), makeAsk('decl-a', 'ask-3')]

  it('returns all asks when installationId is null (whole-rack or undeclared)', () => {
    expect(scopeAsksForModule(asks, null)).toEqual({ visible: asks, otherCount: 0 })
  })

  it('filters asks to the selected declaration_id and counts other modules asks', () => {
    const scoped = scopeAsksForModule(asks, 'decl-a')
    expect(scoped.visible.map((a) => a.ask_id)).toEqual(['ask-1', 'ask-3'])
    expect(scoped.otherCount).toBe(1)

    const none = scopeAsksForModule(asks, 'decl-c')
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

  it('builds initial declaration TOML for manifest_path and carried packages without operator_authority', () => {
    expect(CARRIED_PACKAGES).toEqual(['candle-appraiser', 'hitl-auto-judge'])
    expect(buildInitialDeclarationToml({
      id: 'alpha-2',
      runId: 'bundle-1',
      source: { kind: 'manifest_path', manifestPath: '/ws/packages/alpha/lane.toml' },
    })).toBe([
      'id = "alpha-2"',
      'run_id = "bundle-1"',
      'manifest_path = "/ws/packages/alpha/lane.toml"',
      '',
      '[binding]',
      'sources = []',
      '',
    ].join('\n'))

    const carriedToml = buildInitialDeclarationToml({
      id: 'judge',
      runId: '   ',
      source: { kind: 'package', packageName: 'hitl-auto-judge' },
    })
    expect(carriedToml).toContain('run_id = "default"')
    expect(carriedToml).toContain('package = "hitl-auto-judge"')
    expect(carriedToml).not.toContain('manifest_path')
    expect(carriedToml).not.toContain('operator_authority')
    expect(carriedToml).not.toContain('records')

    const escaped = buildInitialDeclarationToml({
      id: 'a"b\\c\x7f\uD800😀',
      runId: 'r-1',
      source: { kind: 'manifest_path', manifestPath: '/ws/lane.toml' },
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
      if (url.startsWith('/api/v1/lane-addons/declaration?')) {
        const sourcePath = new URL(url, 'http://masc.test').searchParams.get('source_path') ?? ''
        readDeclPaths.push(sourcePath)
        return jsonRes({
          file_name: sourcePath.split('/').at(-1) ?? 'decl.toml',
          source_path: sourcePath,
          source_text: `id = "alpha"\nrun_id = "bundle-1"\nmanifest_path = "${manifestPath}"\n\n[binding]\nsources = []\n`,
          source_revision: 'c'.repeat(64),
          desired_revision: 'd'.repeat(64),
          enabled: true,
          run_id: sourcePath === createdPath ? 'bundle-2' : 'bundle-1',
          binding: { sources: [] },
          validation: { valid: true, messages: [] },
        })
      }
      if (url.startsWith('/api/v1/lane-addons/package-catalog')) {
        return jsonRes({
          root: '/ws/.masc/packages',
          entries: [
            { kind: 'package', manifest_path: manifestPath, id: 'alpha', title: 'Alpha', revision: '1.0.0', description: null },
          ],
        })
      }
      if (url === '/api/v1/lane-addons') {
        addonsReads += 1
        return jsonRes({
          configuration: { directory: '/ws/.masc/lane-addons', complete: true, issues: [], declarations },
          instances,
          rows: [],
          coverage: [],
        })
      }
      if (url.startsWith('/api/v1/lane-addons/asks')) return jsonRes({ asks: [] })
      if (url.startsWith('/api/v1/lane-addons/subscriptions')) return jsonRes({ revision: 'e'.repeat(64), subscriptions: [] })
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) return jsonRes({ ok: false, error: 'not attached' }, 503)
      return jsonRes({})
    }) as typeof fetch

    const { container } = render(html`<${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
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

  it('creates carried package declaration via + 새 선언 even with no catalog open and exits 지난 기록', async () => {
    const createdPath = '/ws/.masc/lane-addons/hitl-auto-judge.toml'
    let declarations: LaneAddonDeclaration[] = []
    const instances: LaneAddonInstanceRow[] = [
      makeInstance({ instance_id: 'inst-past', run_id: 'old-run', runtime_presence: 'retained', title: 'Old worker' }),
    ]
    const createBodies: Record<string, unknown>[] = []
    let addonsReads = 0

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (init?.method === 'POST' && url === '/api/v1/lane-addons/declaration') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        createBodies.push(body)
        declarations = [makeDeclaration('hitl-auto-judge', createdPath, null)]
        return jsonRes({
          document: {
            file_name: 'hitl-auto-judge.toml',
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
      if (url.startsWith('/api/v1/lane-addons/declaration?')) {
        return jsonRes({
          file_name: 'hitl-auto-judge.toml',
          source_path: createdPath,
          source_text: 'id = "hitl-auto-judge"\nrun_id = "default"\npackage = "hitl-auto-judge"\n\n[binding]\nsources = []\n',
          source_revision: 'c'.repeat(64),
          desired_revision: 'd'.repeat(64),
          enabled: true,
          run_id: 'default',
          binding: { sources: [] },
          validation: { valid: true, messages: [] },
        })
      }
      if (url === '/api/v1/lane-addons') {
        addonsReads += 1
        return jsonRes({
          configuration: { directory: '/ws/.masc/lane-addons', complete: true, issues: [], declarations },
          instances,
          rows: [],
          coverage: [],
        })
      }
      if (url.startsWith('/api/v1/lane-addons/asks')) return jsonRes({ asks: [] })
      if (url.startsWith('/api/v1/lane-addons/subscriptions')) return jsonRes({ revision: 'e'.repeat(64), subscriptions: [] })
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) return jsonRes({ ok: false, error: 'not attached' }, 503)
      return jsonRes({})
    }) as typeof fetch

    const { container } = render(html`<${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await vi.waitFor(() => expect(addonsReads).toBeGreaterThan(0))

    // Switch to 지난 기록 first
    const pastBtn = Array.from(container.querySelectorAll('button')).find((b) => b.textContent?.startsWith('지난 기록'))!
    fireEvent.click(pastBtn)
    expect(pastBtn.getAttribute('aria-pressed')).toBe('true')

    fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="addon-new-declaration-btn"]')!)
    const pkgSelect = container.querySelector<HTMLSelectElement>('select[aria-label="내장 패키지"]')!
    expect(pkgSelect.value).toBe('candle-appraiser')
    fireEvent.change(pkgSelect, { target: { value: 'hitl-auto-judge' } })

    const tomlArea = container.querySelector<HTMLTextAreaElement>('[data-testid="addon-create-declaration-toml"]')!
    expect(tomlArea.value).toContain('id = "hitl-auto-judge"')
    expect(tomlArea.value).toContain('package = "hitl-auto-judge"')
    expect(tomlArea.value).not.toContain('manifest_path')

    await act(async () => {
      fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="addon-create-declaration-submit"]')!)
    })
    expect(createBodies).toHaveLength(1)
    expect(createBodies[0]?.file_name).toBe('hitl-auto-judge.toml')

    await vi.waitFor(() => {
      const rackBtn = Array.from(container.querySelectorAll('button')).find((b) => b.textContent?.trim() === '랙')!
      expect(rackBtn.getAttribute('aria-pressed')).toBe('true')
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
      if (url === '/api/v1/lane-addons') {
        addonsReads += 1
        return jsonRes({ configuration: null, instances: [], rows: [], coverage: [] })
      }
      if (url.startsWith('/api/v1/lane-addons/asks')) return jsonRes({ asks: [] })
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) return jsonRes({ ok: false, error: 'not attached' }, 503)
      return jsonRes({})
    }) as typeof fetch

    const { container } = render(html`<${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await vi.waitFor(() => expect(addonsReads).toBeGreaterThan(0))
    expect(container.querySelector('[data-testid="addon-new-declaration-btn"]')).toBeNull()

    const catalogBtn = Array.from(container.querySelectorAll('button')).find((b) => b.textContent?.trim() === '패키지 탐색')!
    await act(async () => { fireEvent.click(catalogBtn) })
    await vi.waitFor(() => expect(container.textContent).toContain('설치된 패키지 (1)'))
    expect(container.querySelector('[data-testid="addon-catalog-create-declaration"]')).toBeNull()
  })
})
