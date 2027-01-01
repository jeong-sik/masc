import { html } from '../../lib/html'
import { act, fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  authSession,
  bumpSessionEpoch,
  resetAuthStateForTests,
  resourceCache,
} from '../../core'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
import { renderInShell } from '../../test-support/relay-shell'
import { RoutedScreen } from '../../test-support/routed-screen'
import { currentRoute, navigate, resetRouterForTests } from '../../routes/router'
import { ROUTE, settingsSearchPath } from '../../routes/paths'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { COPY_CONFIG_KEY_FAILURE_MESSAGE } from './use-copy-config-key'
import type { WorkspaceInspectPayload } from '../types'
import { SettingsWorkspace } from './index'
import { observerHeaders } from '../../../fixtures/observer/headers'
import { WORK_READ_COALESCE_MS } from '../../config/constants'
import { observerConnected, startObserverStream, stopObserverStream, subscribeObserverFrames } from '../../core/observer'
import { SCREENS_OF_OTHER_MENUS, SETTINGS_PAGES, settingsPagePath } from './settings-catalog'
import { updateStagedEdits } from './settings-drafts'
import { runtimeTomlSourceGeneration } from '../../lib/runtime-toml-source-generation'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

async function flushUi(ms = 30): Promise<void> {
  await new Promise((resolve) => setTimeout(resolve, ms))
}

// The server's schema JSON, read through the dashboard decoder.
const SAMPLE_SCHEMA = {
  target: 'runtime',
  file_exists: true,
  file_sha256: 'sha256-initial-11111111',
  categories: [
    {
      id: 'observability_ops',
      title: 'General & UI',
      field_count: 1,
      fields: [{
        table: 'server',
        key: 'log_level',
        full_key: 'server.log_level',
        type: 'enum',
        current_value: 'info',
        default_value: 'warn',
        provenance: 'project',
        value_state: 'written_unlike_shipped',
        shipped_value: 'warn',
        reload_scope: 'hot_reload',
        secret: false,
        writable: true,
        description: '서버 로그 레벨',
        enum_values: ['debug', 'info', 'warn', 'error'],
      }],
    },
    {
      id: 'economy_connectors',
      title: 'Voice & Connectors',
      field_count: 1,
      fields: [{
        table: 'system_one',
        key: 'api_key',
        full_key: 'system_one.api_key',
        type: 'string',
        current_value: 'sk-redacted',
        default_value: null,
        provenance: 'env_override',
        value_state: 'inherited',
        reload_scope: 'restart_required',
        secret: true,
        writable: true,
        description: 'System One API 시크릿 키',
      }],
    },
  ],
}

describe('workspaces/settings', () => {
  let container: HTMLDivElement
  let originalFetch: typeof globalThis.fetch

  beforeEach(() => {
    originalFetch = globalThis.fetch
    resetAuthStateForTests()
    // Unsaved edits wait for the session; a new one starts each test clean.
    bumpSessionEpoch()
    authSession.value = makeSignedInSession({ role: 'admin' })
    resetRouterForTests('/settings?section=records')
    resetShellStateForTests()
    resourceCache.clearAll()
    localStorage.clear()
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    resourceCache.clearAll()
    globalThis.fetch = originalFetch
    vi.useRealTimers()
    vi.restoreAllMocks()
  })

  it('lists every page and saves an edit after showing what it changes', async () => {
    const patchBodies: Record<string, unknown>[] = []
    let finishApply!: () => void
    const applying = new Promise<void>((done) => { finishApply = done })
    let finishReread!: () => void
    const rereading = new Promise<void>((done) => { finishReread = done })

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.startsWith('/api/v1/config/schema')) {
        if (patchBodies.some((body) => body.dry_run === false)) await rereading
        return jsonResponse({
          schema_version: 1,
          instance_id: 'inst-1',
          generated_at_unix: 1_700_000_000,
          data: SAMPLE_SCHEMA,
        })
      }
      if (url === '/api/v1/config/patch' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        patchBodies.push(body)
        const isDryRun = body.dry_run === true
        if (!isDryRun) await applying
        return jsonResponse({
          schema_version: 1,
          instance_id: 'inst-1',
          generated_at_unix: 1_700_000_005,
          data: {
            applied: !isDryRun,
            dry_run: isDryRun,
            target: 'runtime',
            changed: true,
            before_sha256: 'sha256-initial-11111111',
            new_sha256: 'sha256-updated-22222222',
            snapshot_id: isDryRun ? null : 'snap-20261124-001',
            reload_scope: 'restart_required',
            unified_diff: '--- runtime.toml\n+++ runtime.toml\n@@ -1 +1 @@\n-log_level = "info"\n+log_level = "debug"\n',
            diff_hunks: [],
            validation_warnings: [],
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    const inspected: WorkspaceInspectPayload[] = []
    render(
      html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${(p: WorkspaceInspectPayload) => inspected.push(p)} />`,
      { container },
    )
    const selectEl = await vi.waitFor(() => {
      const el = container.querySelector<HTMLSelectElement>('[data-field-key="server.log_level"] select')
      expect(el).not.toBeNull()
      return el!
    }, { timeout: 3000 })

    expect(Array.from(container.querySelectorAll('.set-nav-btn > span:first-child')).map((name) => name.textContent))
      .toEqual(['한눈에 보기', ...SETTINGS_PAGES.map(({ title }) => title.ko)])
    expect(container.querySelector('h1')?.textContent).toBe('설정')
    expect(container.querySelector('.set-page-head h2')?.textContent?.trim()).toBe(SETTINGS_PAGES.find(({ id }) => id === 'records')!.title.ko)

    // Before the first edit the bar already says how a change is saved.
    const saveBar = container.querySelector('[data-testid="settings-save-bar"]')!
    expect(saveBar.hasAttribute('data-edited')).toBe(false)
    expect(saveBar.textContent).toContain('저장하면 적용됩니다.')
    expect([...saveBar.querySelectorAll('button')].map((button) => [button.textContent?.trim(), button.disabled])).toEqual([['저장', true]])

    // Stage local edit on server.log_level -> preview (dry_run: true)
    selectEl.value = 'debug'
    selectEl.dispatchEvent(new Event('change', { bubbles: true }))
    await flushUi(20)

    expect(saveBar.textContent).toContain('저장하지 않은 변경 1개')
    const previewBtn = Array.from(saveBar.querySelectorAll('button')).find((b) =>
      b.textContent?.includes('바뀌는 것 보기'),
    ) as HTMLButtonElement
    expect(previewBtn.disabled).toBe(false)
    previewBtn.focus()
    previewBtn.click()
    await flushUi(40)

    expect(patchBodies).toHaveLength(1)
    expect(patchBodies[0]!.dry_run).toBe(true)
    expect(patchBodies[0]!.expected_sha256).toBe('sha256-initial-11111111')

    // The preview leads with the value before and after, and keeps the file
    // diff folded underneath.
    const card = container.querySelector('[data-testid="settings-change-cards"] [data-change-key="server.log_level"]')!
    expect(card.querySelector('.set-change-before')!.textContent).toBe('info')
    expect(card.querySelector('.set-change-after')!.textContent?.trim()).toBe('debug')
    expect(card.textContent).toContain('저장하면 바로 적용')
    expect(container.querySelector('.set-diff-details')!.hasAttribute('open')).toBe(false)
    expect(container.querySelector('[data-testid="settings-unified-diff"]')!.textContent).toContain('+log_level = "debug"')
    const panel = container.querySelector('[data-testid="settings-dry-run-panel"]')!
    expect(document.activeElement).toBe(panel.querySelector('h3'))
    // The list opens with the bar it belongs to, and the same button closes it.
    expect(panel.parentElement).toBe(saveBar.parentElement)
    expect(previewBtn.getAttribute('aria-controls')).toBe(panel.id)
    expect(previewBtn.getAttribute('aria-expanded')).toBe('true')
    fireEvent.click(previewBtn)
    expect(container.querySelector('[data-testid="settings-dry-run-panel"]')).toBeNull()
    expect(previewBtn.getAttribute('aria-expanded')).toBe('false')

    // Save needs no preview (dry_run: false) -> renders snapshot_id receipt
    const applyBtn = Array.from(saveBar.querySelectorAll('button')).find((b) =>
      b.textContent?.trim() === '저장',
    ) as HTMLButtonElement
    const generationBeforeApply = runtimeTomlSourceGeneration.peek()
    applyBtn.focus()
    applyBtn.click()
    await vi.waitFor(() => expect(selectEl.disabled).toBe(true))
    const search = container.querySelector<HTMLInputElement>('.set-search')!
    fireEvent.input(search, { target: { value: '/export' } })
    const option = container.querySelector<HTMLButtonElement>('[role="option"][aria-selected="true"]')!
    expect(option.disabled).toBe(true)
    option.click()
    fireEvent.keyDown(search, { key: 'Enter' })
    expect(inspected).toHaveLength(0)
    expect(selectEl.disabled).toBe(true)
    expect(container.querySelector<HTMLButtonElement>('[data-testid="settings-save-bar"] .btn-ghost')!.disabled).toBe(true)
    fireEvent.input(search, { target: { value: '' } })
    finishApply()
    // Saved, while the file is still being read again: the bar rests and does not say a save is going on.
    await vi.waitFor(() => expect(container.querySelector('[data-testid="settings-apply-receipt"]')).not.toBeNull())
    const rested = container.querySelector('[data-testid="settings-save-bar"]')!
    expect(rested.hasAttribute('data-edited')).toBe(false)
    expect([...rested.querySelectorAll('button')].map((button) => [button.textContent?.trim(), button.disabled])).toEqual([['저장', true]])
    finishReread()
    await vi.waitFor(() => {
      expect(container.querySelector<HTMLSelectElement>('[data-field-key="server.log_level"] select')!.disabled).toBe(false)
    })

    expect(patchBodies).toHaveLength(2)
    expect(patchBodies[1]!.dry_run).toBe(false)
    expect(patchBodies[1]!.expected_sha256).toBe('sha256-initial-11111111')
    // The commit makes other reads of runtime.toml old, such as the host key revision.
    expect(runtimeTomlSourceGeneration.peek()).toBe(generationBeforeApply + 1)
    expect(container.querySelector('[data-testid="settings-apply-receipt"]')!.textContent).toContain('snap-20261124-001')

    expect(document.activeElement).toBe(container.querySelector('[data-testid="settings-apply-receipt"]'))

    // Export opens from any page by its command.
    fireEvent.input(search, { target: { value: '/export' } })
    fireEvent.keyDown(search, { key: 'Enter' })
    await flushUi(30)
    expect(inspected).toHaveLength(1)
    expect(inspected[0]!.kind).toBe('settings_export')
  })

  // The screen is unmounted when another takes its place. Its edits wait for
  // the session, and coming back finds them in the save bar.
  it('keeps unsaved edits when the screen goes and comes back', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (String(input).startsWith('/api/v1/config/schema')) {
        return jsonResponse({ schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1_700_000_000, data: SAMPLE_SCHEMA })
      }
      return jsonResponse({})
    }) as typeof fetch
    const screen = html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`
    render(screen, { container })
    const select = await vi.waitFor(() => {
      const el = container.querySelector<HTMLSelectElement>('[data-field-key="server.log_level"] select')
      expect(el).not.toBeNull()
      return el!
    }, { timeout: 3000 })
    select.value = 'debug'
    select.dispatchEvent(new Event('change', { bubbles: true }))
    await flushUi(20)
    expect(container.querySelector('[data-testid="settings-save-bar"]')?.textContent).toContain('저장하지 않은 변경 1개')

    render(null, { container })
    render(screen, { container })
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="settings-save-bar"]')?.textContent).toContain('저장하지 않은 변경 1개')
    }, { timeout: 3000 })
    const leave = new Event('beforeunload', { cancelable: true })
    window.dispatchEvent(leave)
    expect(leave.defaultPrevented).toBe(true)
  })

  // An edit waits across visits; when the file loses its key meanwhile, the
  // save bar names it and drops it, since no field is left to undo it on.
  it('lists a waiting edit whose setting is gone and drops it from the save bar', async () => {
    // Only sent as JSON, so each read may have a different shape.
    let schema: unknown = SAMPLE_SCHEMA
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (String(input).startsWith('/api/v1/config/schema')) {
        return jsonResponse({ schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1_700_000_000, data: schema })
      }
      return jsonResponse({})
    }) as typeof fetch
    const screen = html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`
    render(screen, { container })
    const select = await vi.waitFor(() => {
      const el = container.querySelector<HTMLSelectElement>('[data-field-key="server.log_level"] select')
      expect(el).not.toBeNull()
      return el!
    }, { timeout: 3000 })
    select.value = 'debug'
    select.dispatchEvent(new Event('change', { bubbles: true }))
    await flushUi(20)
    expect(container.querySelector('.set-save-bar-notices')).toBeNull()

    render(null, { container })
    schema = {
      ...SAMPLE_SCHEMA,
      categories: SAMPLE_SCHEMA.categories.map((category) => {
        const fields = category.fields.filter((field) => field.full_key !== 'server.log_level')
        return { ...category, fields, field_count: fields.length }
      }),
    }
    resourceCache.clearAll()
    render(screen, { container })
    const drop = await vi.waitFor(() => {
      const button = container.querySelector<HTMLButtonElement>('.set-save-bar-notices button')
      expect(button).not.toBeNull()
      return button!
    }, { timeout: 3000 })
    expect(container.querySelector('.set-save-bar-notices strong')!.textContent).toBe('server.log_level')
    expect(drop.getAttribute('aria-label')).toBe('server.log_level 변경 빼기')

    drop.click()
    await flushUi(20)
    expect(container.querySelector('.set-save-bar-notices')).toBeNull()
    // One press puts it back, on the button that has the focus now.
    const putBack = container.querySelector<HTMLButtonElement>('.set-save-bar-actions button')!
    expect(document.activeElement).toBe(putBack)
    putBack.click()
    await flushUi(20)
    expect(container.querySelector('.set-save-bar-notices strong')!.textContent).toBe('server.log_level')
  })

  it('moves focus to the next gone setting, then to the button that puts the last one back', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (String(input).startsWith('/api/v1/config/schema')) {
        return jsonResponse({ schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1_700_000_000, data: SAMPLE_SCHEMA })
      }
      return jsonResponse({})
    }) as typeof fetch
    for (const key of ['gone_a', 'gone_b']) {
      updateStagedEdits((prev) => ({
        ...prev,
        [`server.${key}`]: { draft: { op: 'set_int', table: 'server', key, full_key: `server.${key}`, value: 1 }, from: 1 },
      }))
    }
    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const drops = () => Array.from(container.querySelectorAll<HTMLButtonElement>('.set-save-bar-notices button'))
    await vi.waitFor(() => expect(drops()).toHaveLength(2), { timeout: 3000 })

    drops()[0]!.click()
    await flushUi(20)
    expect(drops()).toHaveLength(1)
    expect(document.activeElement).toBe(drops()[0])

    drops()[0]!.click()
    await flushUi(20)
    expect(container.querySelector('[data-testid="settings-save-bar"]')!.hasAttribute('data-edited')).toBe(false)
    expect(document.activeElement).toBe(container.querySelector('.set-save-bar-actions button'))
  })

  // A save that is still running when the screen goes and comes back forgets
  // only what it wrote: an edit made meanwhile keeps waiting.
  it('keeps an edit made while a save runs after the screen comes back', async () => {
    let finishApply!: () => void
    const applying = new Promise<void>((done) => { finishApply = done })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.startsWith('/api/v1/config/schema')) {
        return jsonResponse({ schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1_700_000_000, data: SAMPLE_SCHEMA })
      }
      if (url === '/api/v1/config/patch' && init?.method === 'POST') {
        const dryRun = (JSON.parse(String(init.body)) as { dry_run: boolean }).dry_run
        if (!dryRun) await applying
        return jsonResponse({
          schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1_700_000_005,
          data: {
            applied: !dryRun, dry_run: dryRun, target: 'runtime', changed: true,
            before_sha256: 'sha256-initial-11111111', new_sha256: 'sha256-updated-22222222',
            snapshot_id: dryRun ? null : 'snap-1', reload_scope: 'hot_reload',
            unified_diff: '', diff_hunks: [], validation_warnings: [],
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch
    const screen = html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`
    const logLevel = () => vi.waitFor(() => {
      const el = container.querySelector<HTMLSelectElement>('[data-field-key="server.log_level"] select')
      expect(el).not.toBeNull()
      return el!
    }, { timeout: 3000 })
    render(screen, { container })
    const first = await logLevel()
    first.value = 'debug'
    first.dispatchEvent(new Event('change', { bubbles: true }))
    await flushUi(20)
    Array.from(container.querySelectorAll<HTMLButtonElement>('[data-testid="settings-save-bar"] button'))
      .find((b) => b.textContent?.trim() === '저장')!.click()
    await vi.waitFor(() => expect(first.disabled).toBe(true))

    render(null, { container })
    render(screen, { container })
    const again = await logLevel()
    again.value = 'error'
    again.dispatchEvent(new Event('change', { bubbles: true }))
    finishApply()
    await flushUi(40)

    expect(container.querySelector('[data-testid="settings-save-bar"]')?.textContent).toContain('저장하지 않은 변경 1개')
  })

  it('rejects incomplete receipts and keeps cleared numeric fields out of the patch', async () => {
    const patchBodies: Record<string, unknown>[] = []
    const numberField = {
      ...SAMPLE_SCHEMA.categories[0]!.fields[0]!,
      key: 'port',
      full_key: 'server.port',
      label: 'Port',
      type: 'integer',
      range: { kind: 'integer', min_inclusive: null, max_inclusive: null },
      current_value: 8935,
      default_value: 8935,
      enum_values: undefined,
    }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const envelope = { schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1 }
      if (url.startsWith('/api/v1/config/schema')) {
        return jsonResponse({
          ...envelope,
          data: {
            ...SAMPLE_SCHEMA,
            categories: [
              { id: 'incomplete', title: 'Incomplete' },
              { id: 'observability_ops', title: 'General', fields: [numberField, { ...numberField, full_key: 'server.broken', type: null }] },
            ],
          },
        })
      }
      if (url === '/api/v1/config/patch') {
        patchBodies.push(JSON.parse(String(init?.body)) as Record<string, unknown>)
        return jsonResponse({
          ...envelope,
          data: {
            applied: false, dry_run: true, target: 'runtime', changed: true,
            before_sha256: SAMPLE_SCHEMA.file_sha256, snapshot_id: null,
            reload_scope: 'hot_reload', unified_diff: '+port = 0',
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="runtime" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const input = await vi.waitFor(() => {
      const field = container.querySelector<HTMLInputElement>('[data-field-key="server.port"] input')
      expect(field).not.toBeNull()
      return field!
    })
    expect(input.value).toBe('8935')
    expect(container.querySelector('[data-field-key="server.broken"] input')).toBeNull()
    input.value = ''
    input.dispatchEvent(new Event('input', { bubbles: true }))
    await vi.waitFor(() => expect(input.getAttribute('aria-invalid')).toBe('true'))
    expect(input.value).toBe('')
    const preview = [...container.querySelectorAll<HTMLButtonElement>('[data-testid="settings-save-bar"] button')]
      .find((b) => b.textContent?.includes('바뀌는 것 보기'))!
    expect(preview.disabled).toBe(true)
    expect(patchBodies).toHaveLength(0)

    input.value = '0'
    input.dispatchEvent(new Event('input', { bubbles: true }))
    await vi.waitFor(() => expect(preview.disabled).toBe(false))
    preview.click()
    await vi.waitFor(() => {
      expect([...container.querySelectorAll('[role="alert"]')].some((el) => el.textContent?.includes('Invalid configuration patch receipt'))).toBe(true)
    })

    expect(patchBodies[0]?.changes).toEqual([
      { op: 'set_int', table: 'server', key: 'port', full_key: 'server.port', value: 0 },
    ])
    expect(container.querySelector('[data-testid="settings-dry-run-panel"]')).toBeNull()
  })

  it('opens a changed value of the model answers under the Models menu, and saves it there', async () => {
    const requests: unknown[] = []
    const envelope = { schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1 }
    const thinking = {
      ...SAMPLE_SCHEMA.categories[0]!.fields[0]!,
      table: 'turn', key: 'enable_thinking', full_key: 'turn.enable_thinking',
      type: 'boolean', current_value: false, default_value: true, shipped_value: true, enum_values: undefined,
      value_state: 'written_unlike_shipped',
    }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/config/patch') {
        requests.push(JSON.parse(String(init?.body)))
        return jsonResponse({ ...envelope, data: {
          applied: false, dry_run: true, target: 'runtime', changed: true,
          before_sha256: SAMPLE_SCHEMA.file_sha256, new_sha256: 'new', snapshot_id: null,
          reload_scope: 'hot_reload', unified_diff: '+enable_thinking = true', diff_hunks: [], validation_warnings: [],
        } })
      }
      return jsonResponse(url.startsWith('/api/v1/config/schema')
        ? { ...envelope, data: { ...SAMPLE_SCHEMA, categories: [
          { id: 'keepers_autonomy', title: 'Keeper', field_count: 1, fields: [thinking] },
        ] } }
        : {})
    }) as typeof fetch
    resetRouterForTests(ROUTE.settings)
    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${navigate} onInspect=${vi.fn()} />`, { container })
    const toggle = () => container.querySelector('[data-field-key="turn.enable_thinking"] input[type="checkbox"]')
    const listed = await vi.waitFor(() => {
      const card = container.querySelector('[data-change-key="turn.enable_thinking"] button')
      expect(card).not.toBeNull()
      return card!
    })
    fireEvent.click(listed)
    await vi.waitFor(() => expect(document.activeElement).toBe(toggle()))
    expect(currentRoute.value).toMatchObject({ workspace: 'models', path: ROUTE.modelAnswers })
    expect(container.querySelectorAll('h1')).toHaveLength(1)
    expect(container.querySelector('.set-nav, input[aria-label="설정 찾기"]')).toBeNull()
    fireEvent.click(toggle()!)
    const bar = container.querySelector('[data-testid="settings-save-bar"]')!
    fireEvent.click([...bar.querySelectorAll('button')].find((button) => button.textContent?.includes('바뀌는 것 보기'))!)
    await vi.waitFor(() => expect(container.querySelector('[data-change-key="turn.enable_thinking"]')).not.toBeNull())
    expect(requests).toEqual([expect.objectContaining({
      dry_run: true,
      changes: [{ op: 'set_bool', table: 'turn', key: 'enable_thinking', full_key: thinking.full_key, value: true }],
    })])
  })

  it('leaves out what a switch that is off governs, until it is turned on, searched for or being edited', async () => {
    const field = (key: string, type: string, current: unknown) => ({
      ...SAMPLE_SCHEMA.categories[0]!.fields[0]!,
      table: 'wire_capture', key, full_key: `wire_capture.${key}`, label: key, type,
      unit: type === 'integer' ? 'days' : undefined,
      range: type === 'integer' ? { kind: 'integer', min_inclusive: 1, max_inclusive: null } : undefined,
      enum_values: undefined, current_value: current, default_value: current,
    })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => jsonResponse(String(input).startsWith('/api/v1/config/schema')
      ? { schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1, data: { ...SAMPLE_SCHEMA, categories: [{
        id: 'observability_ops', title: 'General', fields: [field('enabled', 'boolean', false), field('retention_days', 'integer', 3)],
      }] } }
      : {})) as typeof fetch
    resetRouterForTests('/settings/records')
    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="records" onNavigate=${navigate} onInspect=${vi.fn()} />`, { container })
    const row = (key: string) => container.querySelector(`[data-field-key="wire_capture.${key}"]`)
    const flip = () => fireEvent.click(row('enabled')!.querySelector('input[type="checkbox"]')!)
    await vi.waitFor(() => expect(row('enabled')).not.toBeNull())
    expect(row('retention_days')).toBeNull()

    const search = container.querySelector('input[aria-label="설정 찾기"]')!
    fireEvent.input(search, { target: { value: 'retention' } })
    expect(row('retention_days')).not.toBeNull()
    fireEvent.input(search, { target: { value: '' } })
    expect(row('retention_days')).toBeNull()

    flip()
    fireEvent.input(row('retention_days')!.querySelector('input')!, { target: { value: '9' } })
    flip()
    expect(row('retention_days')!.querySelector('input')!.value).toBe('9')
  })

  it('stores a byte count typed in MiB in bytes and keeps an oversized count out of the patch', async () => {
    const patchBodies: Record<string, unknown>[] = []
    const mib = 1_048_576
    const bytesField = {
      ...SAMPLE_SCHEMA.categories[0]!.fields[0]!,
      table: 'wire_capture',
      key: 'max_bytes',
      full_key: 'wire_capture.max_bytes',
      label: 'Max Bytes',
      type: 'integer',
      unit: 'bytes',
      range: { kind: 'integer', min_inclusive: 1, max_inclusive: null },
      current_value: 256 * mib,
      default_value: 256 * mib,
      enum_values: undefined,
    }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const envelope = { schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1 }
      if (url.startsWith('/api/v1/config/schema')) {
        return jsonResponse({
          ...envelope,
          data: { ...SAMPLE_SCHEMA, categories: [{ id: 'observability_ops', title: 'General', fields: [bytesField] }] },
        })
      }
      if (url === '/api/v1/config/patch') {
        patchBodies.push(JSON.parse(String(init?.body)) as Record<string, unknown>)
        return jsonResponse({ ...envelope, data: {} })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="runtime" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const row = () => container.querySelector('[data-field-key="wire_capture.max_bytes"]')!
    const input = await vi.waitFor(() => {
      const field = row()?.querySelector<HTMLInputElement>('input')
      expect(field).toBeTruthy()
      return field!
    })
    const select = row().querySelector<HTMLSelectElement>('[data-testid="settings-number-scale"]')!
    expect([input.value, select.value]).toEqual(['256', 'MiB'])
    const described = (input.getAttribute('aria-describedby') ?? '').split(' ').map((id) => container.querySelector(`[id="${id}"]`)?.textContent)
    expect(described).toContain('MiB')

    select.value = 'TiB'
    select.dispatchEvent(new Event('change', { bubbles: true }))
    input.value = '10000'
    input.dispatchEvent(new Event('input', { bubbles: true }))
    await vi.waitFor(() => expect(input.getAttribute('aria-invalid')).toBe('true'))
    expect(input.value).toBe('10000')
    const preview = [...container.querySelectorAll<HTMLButtonElement>('[data-testid="settings-save-bar"] button')]
      .find((b) => b.textContent?.includes('바뀌는 것 보기'))!
    expect(preview.disabled).toBe(true)

    select.value = 'MiB'
    select.dispatchEvent(new Event('change', { bubbles: true }))
    input.value = '128'
    input.dispatchEvent(new Event('input', { bubbles: true }))
    await vi.waitFor(() => expect(preview.disabled).toBe(false))
    preview.click()
    await vi.waitFor(() => expect(patchBodies).toHaveLength(1))
    expect(patchBodies[0]?.changes).toEqual([
      { op: 'set_int', table: 'wire_capture', key: 'max_bytes', full_key: 'wire_capture.max_bytes', value: 128 * mib },
    ])

    // A removal draws no number box, so no default reads as the value the
    // server will use after the save.
    const rowButton = (name: string) => [...row().querySelectorAll<HTMLButtonElement>('.set-field-btn')]
      .find((button) => button.textContent?.includes(name))
    expect(rowButton('기본값 복원')).toBeUndefined()
    fireEvent.click(rowButton('변경 취소')!)
    fireEvent.click(rowButton('기본값 복원')!)
    await vi.waitFor(() => expect(row().querySelector('.set-field-removed')).not.toBeNull())
    expect(row().querySelector('input')).toBeNull()
    expect(row().querySelector('[data-testid="settings-number-scale"]')).toBeNull()
  })

  it('saves a decimal and a list as they were typed, one key at a time', async () => {
    const patchBodies: Record<string, unknown>[] = []
    const field = (key: string, type: string, current: unknown) => ({
      ...SAMPLE_SCHEMA.categories[0]!.fields[0]!,
      table: 'system_one', key, full_key: `system_one.${key}`, type, current_value: current, default_value: current,
      enum_values: undefined,
      range: type === 'float'
        ? { kind: 'float', min_inclusive: null, max_inclusive: null, min_exclusive: null, max_exclusive: null }
        : undefined,
    })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/config/patch') patchBodies.push(JSON.parse(String(init?.body)) as Record<string, unknown>)
      return jsonResponse(url.startsWith('/api/v1/config/schema')
        ? { schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1, data: { ...SAMPLE_SCHEMA, categories: [{
          id: 'observability_ops', title: 'General',
          fields: [field('board_attention_confidence_floor', 'float', 0.3), field('excluded_keepers', 'string_list', ['alice'])],
        }] } }
        : {})
    }) as typeof fetch
    resetRouterForTests('/settings/system_one')
    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="system_one" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const row = (key: string) => container.querySelector(`[data-field-key="system_one.${key}"]`)!
    const floor = await vi.waitFor(() => {
      const box = row('board_attention_confidence_floor')?.querySelector('input')
      expect(box).toBeTruthy()
      return box!
    })
    const names = row('excluded_keepers').querySelector('textarea')!
    // Each key goes after what the box holds by then, so text the screen writes over is typed on from there.
    const type = (box: HTMLInputElement | HTMLTextAreaElement, keys: string) => {
      for (const key of keys) fireEvent.input(box, { target: { value: box.value + key } })
    }

    fireEvent.input(floor, { target: { value: '' } })
    type(floor, '0.05')
    type(names, '\nbob smith\n')
    fireEvent.click([...container.querySelectorAll<HTMLButtonElement>('[data-testid="settings-save-bar"] button')]
      .find((button) => button.textContent === '저장')!)
    await vi.waitFor(() => expect(patchBodies).toHaveLength(1))
    expect(patchBodies[0]?.changes).toEqual([
      { op: 'set_float', table: 'system_one', key: 'board_attention_confidence_floor', full_key: 'system_one.board_attention_confidence_floor', value: 0.05 },
      { op: 'set_string_array', table: 'system_one', key: 'excluded_keepers', full_key: 'system_one.excluded_keepers', value: ['alice', 'bob smith'] },
    ])

    const revert = await vi.waitFor(() => {
      const button = [...row('excluded_keepers').querySelectorAll<HTMLButtonElement>('.set-field-btn')]
        .find((candidate) => candidate.textContent?.includes('변경 취소'))
      expect(button?.disabled).toBe(false)
      return button!
    })
    fireEvent.click(revert)
    expect(names.value).toBe('alice')
  })

  it('handles HTTP 409 conflict_cas with explicit reload recovery', async () => {
    let schemaFetches = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.startsWith('/api/v1/config/schema')) {
        schemaFetches += 1
        return jsonResponse({
          schema_version: 1,
          instance_id: 'inst-1',
          generated_at_unix: 1_700_000_000,
          data: { ...SAMPLE_SCHEMA, file_sha256: `sha256-v${schemaFetches}` },
        })
      }
      if (url === '/api/v1/config/patch' && init?.method === 'POST') {
        return jsonResponse({
          error: { code: 'conflict_cas', message: 'runtime.toml modified by another operator' },
        }, 409)
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    const selectEl = await vi.waitFor(() => {
      const el = container.querySelector<HTMLSelectElement>('[data-field-key="server.log_level"] select')
      expect(el).not.toBeNull()
      return el!
    }, { timeout: 3000 })
    selectEl.value = 'warn'
    selectEl.dispatchEvent(new Event('change', { bubbles: true }))
    await flushUi(15)

    const previewBtn = Array.from(container.querySelectorAll('[data-testid="settings-save-bar"] button')).find((b) =>
      b.textContent?.includes('바뀌는 것 보기'),
    ) as HTMLButtonElement
    previewBtn.click()
    await flushUi(40)

    const conflictBox = container.querySelector('[data-testid="settings-cas-conflict"]')
    expect(conflictBox).not.toBeNull()
    expect(conflictBox!.textContent).toContain('그 사이 설정 파일이 바뀌었습니다')

    const reloadBtn = conflictBox!.querySelector('button') as HTMLButtonElement
    reloadBtn.click()
    await flushUi(40)

    expect(schemaFetches).toBe(2)
    expect(container.querySelector('[data-testid="settings-cas-conflict"]')).toBeNull()
  })

  it('shows a value somebody else saved while the screen is open', async () => {
    let logLevel = 'info'
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (!String(input).startsWith('/api/v1/config/schema')) return jsonResponse({})
      const [records, connectors] = SAMPLE_SCHEMA.categories
      return jsonResponse({
        schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1_700_000_000,
        data: {
          ...SAMPLE_SCHEMA,
          file_sha256: `sha256-${logLevel}`,
          categories: [{ ...records!, fields: [{ ...records!.fields[0]!, current_value: logLevel }] }, connectors],
        },
      })
    }) as typeof fetch
    let events!: ReadableStreamDefaultController<Uint8Array>
    const stream = startObserverStream({ autoReconnect: false, fetchImpl: async () =>
      new Response(new ReadableStream<Uint8Array>({ start: (c) => { events = c } }), { headers: observerHeaders }) })
    try {
      await vi.waitFor(() => expect(observerConnected.value).toBe(true))
      render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      const shown = () => container.querySelector<HTMLSelectElement>('[data-field-key="server.log_level"] select')?.value
      await vi.waitFor(() => expect(shown()).toBe('info'), { timeout: 3000 })

      logLevel = 'error'
      events.enqueue(new TextEncoder().encode(`data: ${JSON.stringify({ type: 'runtime_config_changed', ts_unix: 1_700_000_100 })}\n\n`))
      await vi.waitFor(() => expect(shown()).toBe('error'), { timeout: 3000 })
    } finally {
      stopObserverStream()
      await stream
    }
  })

  it('reads what somebody else saved while a save of its own ran and failed', async () => {
    let logLevel = 'info'
    let events!: ReadableStreamDefaultController<Uint8Array>
    let markNoticeHeard!: () => void
    const noticeHeard = new Promise<void>((resolve) => { markNoticeHeard = resolve })
    let releaseSave!: () => void
    const savePending = new Promise<void>((resolve) => { releaseSave = resolve })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (String(input) === '/api/v1/config/patch' && init?.method === 'POST') {
        const heard = new Promise<void>((resolve) => { const off = subscribeObserverFrames(() => { off(); resolve() }) })
        logLevel = 'error'
        events.enqueue(new TextEncoder().encode(`data: ${JSON.stringify({ type: 'runtime_config_changed', ts_unix: 1_700_000_100 })}\n\n`))
        await heard
        // The notice is taken up, and passed over, while the save still runs.
        markNoticeHeard()
        await savePending
        return jsonResponse({ error: { code: 'internal', message: 'disk full' } }, 500)
      }
      if (!String(input).startsWith('/api/v1/config/schema')) return jsonResponse({})
      const [records, connectors] = SAMPLE_SCHEMA.categories
      return jsonResponse({
        schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1_700_000_000,
        data: {
          ...SAMPLE_SCHEMA,
          file_sha256: `sha256-${logLevel}`,
          categories: [{ ...records!, fields: [{ ...records!.fields[0]!, current_value: logLevel }] }, connectors],
        },
      })
    }) as typeof fetch
    const stream = startObserverStream({ autoReconnect: false, fetchImpl: async () =>
      new Response(new ReadableStream<Uint8Array>({ start: (c) => { events = c } }), { headers: observerHeaders }) })
    try {
      vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
      await vi.waitFor(() => expect(observerConnected.value).toBe(true))
      render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      const select = await vi.waitFor(() => {
        const el = container.querySelector<HTMLSelectElement>('[data-field-key="server.log_level"] select')
        expect(el).not.toBeNull()
        return el!
      }, { timeout: 3000 })
      fireEvent.change(select, { target: { value: 'debug' } })
      fireEvent.click(Array.from(container.querySelectorAll<HTMLButtonElement>('[data-testid="settings-save-bar"] button'))
        .find((button) => button.textContent?.trim() === '저장')!)
      await noticeHeard
      await act(async () => {
        await vi.advanceTimersByTimeAsync(WORK_READ_COALESCE_MS + 50)
      })
      await act(async () => {
        releaseSave()
        await Promise.resolve()
      })
      // The bar names the edit whose value has changed in the file.
      await vi.waitFor(() => expect(container.querySelector('.set-save-bar-notices li')).not.toBeNull(), { timeout: 3000 })
    } finally {
      releaseSave()
      stopObserverStream()
      await stream
      vi.useRealTimers()
    }
  })

  // Another admin can change the same value while an edit waits. The hash of the file read last would let the save
  // pass, so the bar says what the save writes over.
  it('stops a save on a changed file and then names the value somebody else changed', async () => {
    let logLevel = 'info'
    const saves: unknown[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.startsWith('/api/v1/config/schema')) {
        const [records, connectors] = SAMPLE_SCHEMA.categories
        return jsonResponse({
          schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1_700_000_000,
          data: {
            ...SAMPLE_SCHEMA,
            file_sha256: `sha256-${logLevel}`,
            categories: [{ ...records!, fields: [{ ...records!.fields[0]!, current_value: logLevel }] }, connectors],
          },
        })
      }
      if (url === '/api/v1/config/patch' && init?.method === 'POST') {
        saves.push((JSON.parse(String(init.body)) as { expected_sha256: string }).expected_sha256)
        return jsonResponse({ error: { code: 'conflict_cas', message: 'runtime.toml changed' } }, 409)
      }
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const select = await vi.waitFor(() => {
      const el = container.querySelector<HTMLSelectElement>('[data-field-key="server.log_level"] select')
      expect(el).not.toBeNull()
      return el!
    }, { timeout: 3000 })
    fireEvent.change(select, { target: { value: 'debug' } })
    expect(container.querySelector('.set-save-bar-notices')).toBeNull()

    logLevel = 'error'
    const save = Array.from(container.querySelectorAll<HTMLButtonElement>('[data-testid="settings-save-bar"] button'))
      .find((button) => button.textContent?.trim() === '저장')!
    fireEvent.click(save)
    const conflict = await vi.waitFor(() => {
      const box = container.querySelector('[data-testid="settings-cas-conflict"]')
      expect(box).not.toBeNull()
      return box!
    })
    expect(saves).toEqual(['sha256-info'])
    expect(save.disabled).toBe(false)

    fireEvent.click(conflict.querySelector('button')!)
    const notice = await vi.waitFor(() => {
      const item = container.querySelector('.set-save-bar-notices li')
      expect(item).not.toBeNull()
      return item!
    })
    expect(notice.textContent).toContain('info → error')
    expect(notice.textContent).toContain('저장하면: debug')
    // Picking the value the file has now leaves nothing to save.
    fireEvent.change(container.querySelector('[data-field-key="server.log_level"] select')!, { target: { value: 'error' } })
    expect(container.querySelector('[data-testid="settings-save-bar"]')!.hasAttribute('data-edited')).toBe(false)
  })

  it('moves focus to the way back when a value returns to its default', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (String(input).startsWith('/api/v1/config/schema')) {
        return jsonResponse({ schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1_700_000_000, data: SAMPLE_SCHEMA })
      }
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const button = (label: string) => Array.from(container.querySelectorAll<HTMLButtonElement>('[data-field-key="server.log_level"] button'))
      .find((entry) => entry.textContent?.trim().startsWith(label))
    await vi.waitFor(() => expect(button('기본값 복원')).toBeDefined(), { timeout: 3000 })
    fireEvent.click(button('기본값 복원')!)
    const back = container.querySelector<HTMLButtonElement>('[data-field-key="server.log_level"] .set-field-btn--revert')!
    expect(document.activeElement).toBe(back)
    fireEvent.click(back)
    expect(document.activeElement).toBe(container.querySelector('[data-field-key="server.log_level"] select'))
  })

  it('reorders the search services, and an order left empty takes the setting out of the file', async () => {
    const patchBodies: Record<string, unknown>[] = []
    const base = { ...SAMPLE_SCHEMA.categories[0]!.fields[0]!, table: 'web_search', type: 'string', enum_values: undefined, default_value: null }
    const fields = [
      { ...base, key: 'provider_order', full_key: 'web_search.provider_order', current_value: 'Searx,own-service', provenance: 'project', value_state: 'written_unshipped' },
      { ...base, key: 'searxng_url', full_key: 'web_search.searxng_url', current_value: 'http://127.0.0.1:8888' },
      { ...base, table: '', key: 'EXA_API_KEY', full_key: 'EXA_API_KEY', type: 'secret', secret: true, writable: false, current_value: { kind: 'secret_state', configured: true } },
      { ...base, key: 'exa_url', full_key: 'web_search.exa_url', current_value: '' },
    ]
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const envelope = { schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1 }
      if (String(input).startsWith('/api/v1/config/schema')) {
        return jsonResponse({ ...envelope, data: { ...SAMPLE_SCHEMA, categories: [{ id: 'web_search', title: 'Web search', fields }] } })
      }
      if (String(input) === '/api/v1/config/patch') patchBodies.push(JSON.parse(String(init?.body)) as Record<string, unknown>)
      return jsonResponse({ ...envelope, data: {} })
    }) as typeof fetch
    resetRouterForTests('/settings?section=web-search')
    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const row = () => container.querySelector('[data-field-key="web_search.provider_order"]')!
    await vi.waitFor(() => expect(row()).not.toBeNull())
    const services = () => [...row().querySelectorAll<HTMLElement>('[data-service]')].map((item) => item.dataset.service)
    const buttons = (name: string) => [...row().querySelectorAll<HTMLButtonElement>(`[data-service="${name}"] .set-order-buttons button`)]
    const add = (name: string) => row().querySelector<HTMLButtonElement>(`[data-off="${name}"] .set-order-buttons button`)!
    const lacks = (name: string) => row().querySelector(`[data-service="${name}"] .set-order-lack`) !== null
    const preview = async () => {
      const button = () => container.querySelector<HTMLButtonElement>('[data-testid="settings-save-bar"] button[aria-expanded]')!
      await vi.waitFor(() => expect(button().disabled).toBe(false))
      fireEvent.click(button())
    }
    // `searx` is the server's other spelling of SearXNG. A name this screen does not know stays in its place.
    expect(services()).toEqual(['searxng', 'own-service'])
    // A service's row names its key, so the key has no row of its own on the page.
    expect(row().querySelector('[data-off="exa"] code')?.textContent).toBe('EXA_API_KEY')
    expect(container.querySelector('[data-field-key="EXA_API_KEY"]')).toBeNull()

    fireEvent.click(add('exa'))
    expect(document.activeElement).toBe(buttons('exa')[0])
    // Its key is set, but no address is.
    expect([lacks('searxng'), lacks('exa')]).toEqual([false, true])
    // SearXNG goes by its address, so the box for it stands on its row and nowhere else.
    const addresses = container.querySelectorAll<HTMLInputElement>('[data-field-key="web_search.searxng_url"] input')
    expect(addresses).toHaveLength(1)
    expect(row().querySelector('[data-service="searxng"]')!.contains(addresses[0]!)).toBe(true)
    fireEvent.click(buttons('exa')[0]!)
    expect(services()).toEqual(['searxng', 'exa', 'own-service'])
    expect(document.activeElement).toBe(buttons('exa')[0])
    // At the top the up button cannot be pressed any more, so focus goes to the one beside it.
    fireEvent.click(buttons('exa')[0]!)
    expect(document.activeElement).toBe(buttons('exa')[1])
    await preview()
    await vi.waitFor(() => expect(patchBodies).toHaveLength(1))
    expect(patchBodies[0]?.changes).toEqual([expect.objectContaining({ full_key: 'web_search.provider_order', value: 'exa,searxng,own-service' })])

    fireEvent.click(buttons('exa')[2]!)
    expect(document.activeElement).toBe(add('exa'))
    // Nothing offers a service this screen does not know, so the list keeps the focus when it leaves.
    fireEvent.click(buttons('own-service')[2]!)
    expect(row().contains(document.activeElement)).toBe(true)
    fireEvent.click(buttons('searxng')[2]!)
    await preview()
    await vi.waitFor(() => expect(patchBodies).toHaveLength(2))
    expect(patchBodies[1]?.changes).toEqual([expect.objectContaining({ op: 'remove', full_key: 'web_search.provider_order' })])
    // An empty list searches with what has a key or an address, here SearXNG.
    const cannotSearch = () => row().querySelector('[data-testid="search-order-none"]') !== null
    expect(cannotSearch()).toBe(false)
    // Exa lacks its address.
    fireEvent.click(add('exa'))
    expect(services()).toEqual(['exa'])
    expect(cannotSearch()).toBe(true)
  })

  it('leads from the overview to the search order that shows a key, and keeps focus with a service added and taken out again', async () => {
    const base = { ...SAMPLE_SCHEMA.categories[0]!.fields[0]!, table: 'web_search', type: 'string', enum_values: undefined, default_value: '' }
    const fields = [
      { ...base, key: 'provider_order', full_key: 'web_search.provider_order', current_value: '', provenance: 'default', value_state: 'optional_unset' },
      { ...base, table: '', key: 'EXA_API_KEY', full_key: 'EXA_API_KEY', type: 'secret', secret: true, writable: false, provenance: 'env_override', current_value: { kind: 'secret_state', configured: true } },
    ]
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const envelope = { schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1 }
      return jsonResponse({ ...envelope, data: String(input).startsWith('/api/v1/config/schema')
        ? { ...SAMPLE_SCHEMA, categories: [{ id: 'web_search', title: 'Web search', fields }] } : {} })
    }) as typeof fetch
    resetRouterForTests('/settings')
    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${navigate} onInspect=${vi.fn()} />`, { container })
    const card = () => container.querySelector<HTMLButtonElement>('[data-change-key="EXA_API_KEY"] button')
    await vi.waitFor(() => expect(card()).not.toBeNull())
    fireEvent.click(card()!)
    const row = () => container.querySelector('[data-field-key="web_search.provider_order"]')
    await vi.waitFor(() => expect(row()?.contains(document.activeElement)).toBe(true))
    const add = () => row()!.querySelector<HTMLButtonElement>('[data-off="exa"] button')
    fireEvent.click(add()!)
    fireEvent.click([...row()!.querySelectorAll<HTMLButtonElement>('[data-service="exa"] button')].at(-1)!)
    expect(document.activeElement).toBe(add())
  })

  it('reads a size the file holds as text in the unit picked, and keeps no size out of the patch', async () => {
    const patchBodies: Record<string, unknown>[] = []
    const base = { ...SAMPLE_SCHEMA.categories[0]!.fields[0]!, table: 'sandbox', type: 'string', enum_values: undefined }
    const fields = [
      { ...base, key: 'memory', full_key: 'sandbox.memory', current_value: '512m', default_value: '2g' },
      // Written in a form the unit list does not have, so it is shown as it is.
      { ...base, key: 'tmpfs_size', full_key: 'sandbox.tmpfs_size', current_value: '1.5g', default_value: '256m' },
    ]
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const envelope = { schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1 }
      if (String(input).startsWith('/api/v1/config/schema')) {
        return jsonResponse({ ...envelope, data: { ...SAMPLE_SCHEMA, categories: [{ id: 'sandbox_infra', title: 'Sandbox', fields }] } })
      }
      if (String(input) === '/api/v1/config/patch') patchBodies.push(JSON.parse(String(init?.body)) as Record<string, unknown>)
      return jsonResponse({ ...envelope, data: {} })
    }) as typeof fetch
    resetRouterForTests('/settings?section=sandbox')
    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const row = (key: string) => container.querySelector(`[data-field-key="${key}"]`)!
    await vi.waitFor(() => expect(row('sandbox.memory')).not.toBeNull())
    expect(row('sandbox.tmpfs_size').querySelector('select')).toBeNull()
    expect(row('sandbox.tmpfs_size').querySelector('input')!.value).toBe('1.5g')

    const amount = () => row('sandbox.memory').querySelector('input')!
    const unit = () => row('sandbox.memory').querySelector('select')!
    const preview = () => container.querySelector<HTMLButtonElement>('[data-testid="settings-save-bar"] button[aria-expanded]')!
    // Another unit reads the same size another way.
    fireEvent.change(unit(), { target: { value: 'GiB' } })
    expect([amount().value, unit().value]).toEqual(['0.5', 'GiB'])
    expect(row('sandbox.memory').classList.contains('is-modified')).toBe(false)
    fireEvent.input(amount(), { target: { value: '' } })
    expect(amount().getAttribute('aria-invalid')).toBe('true')
    expect(preview().disabled).toBe(true)
    fireEvent.input(amount(), { target: { value: '0' } })
    expect(amount().getAttribute('aria-invalid')).toBe('true')
    fireEvent.input(amount(), { target: { value: '1.5' } })
    expect([amount().value, unit().value]).toEqual(['1.5', 'GiB'])
    fireEvent.click(preview())
    await vi.waitFor(() => expect(patchBodies).toHaveLength(1))
    expect(patchBodies[0]?.changes).toEqual([expect.objectContaining({ full_key: 'sandbox.memory', value: '1536m' })])

    // Text that comes to look like a size keeps the box it is typed in.
    const plain = row('sandbox.tmpfs_size').querySelector('input')!
    fireEvent.input(plain, { target: { value: '2g' } })
    expect(row('sandbox.tmpfs_size').querySelector('input')).toBe(plain)
  })

  it('says where a value this page cannot write is set', async () => {
    const base = { ...SAMPLE_SCHEMA.categories[0]!.fields[0]!, table: 'otel', enum_values: undefined, writable: false, value_state: 'inherited', shipped_value: null, provenance: 'default' }
    const fields = [
      { ...base, key: 'token', full_key: 'otel.token', type: 'secret', secret: true, env: 'OTEL_TOKEN', env_precedence: 'env_over_file', current_value: { kind: 'secret_state', configured: false } },
      { ...base, key: 'parts', full_key: 'otel.parts', type: 'structured', current_value: '<structured>' },
    ]
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (String(input).startsWith('/api/v1/config/schema')) {
        return jsonResponse({
          schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1_700_000_000,
          data: { ...SAMPLE_SCHEMA, categories: [{ id: 'observability_ops', title: 'Ops', field_count: 2, fields }] },
        })
      }
      return jsonResponse({})
    }) as typeof fetch
    resetRouterForTests('/settings?section=records')
    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => expect(container.querySelector('[data-field-key="otel.token"]')).not.toBeNull(), { timeout: 3000 })
    const row = (key: string) => container.querySelector(`[data-field-key="${key}"]`)!
    expect(row('otel.token').querySelector('.set-field-readonly')?.querySelector('code')?.textContent).toBe('OTEL_TOKEN')
    expect(row('otel.parts').querySelector<HTMLAnchorElement>('.set-field-readonly a')?.textContent).toBe('「설정 파일」에서 고치기')
    expect(container.querySelectorAll('.set-row input, .set-row textarea')).toHaveLength(0)
    expect(container.querySelector('[data-testid="settings-save-bar"]')).toBeNull()
  })

  it('leaves saving to the messengers on their page until one of its fields is edited', async () => {
    const field = {
      ...SAMPLE_SCHEMA.categories[0]!.fields[0]!, table: 'slack', key: 'note', full_key: 'slack.note',
      type: 'string', enum_values: undefined, current_value: 'team', reload_scope: 'restart_required',
    }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => String(input).startsWith('/api/v1/config/schema')
      ? jsonResponse({
        schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1_700_000_000,
        data: { ...SAMPLE_SCHEMA, categories: [{ id: 'economy_connectors', title: 'Connectors', field_count: 1, fields: [field] }] },
      })
      : jsonResponse({})) as typeof fetch
    resetRouterForTests('/settings/connectors')
    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="connectors" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    // The group is open because its value differs from the shipped one.
    const input = await vi.waitFor(() => {
      const found = container.querySelector<HTMLInputElement>('[data-field-key="slack.note"] input')
      expect(found).not.toBeNull()
      return found!
    }, { timeout: 3000 })
    expect(container.querySelector('[data-testid="settings-save-bar"]')).toBeNull()
    fireEvent.input(input, { target: { value: 'other' } })
    await vi.waitFor(() => expect(container.querySelector('[data-testid="settings-save-bar"]')?.textContent)
      .toContain('masc restart'))
  })

  it('reaches a number that does not read, in a closed section and past a search', async () => {
    const field = {
      ...SAMPLE_SCHEMA.categories[0]!.fields[0]!,
      table: 'metrics', key: 'max_bytes', full_key: 'metrics.max_bytes', label: 'Max bytes', type: 'integer',
      range: { kind: 'integer', min_inclusive: null, max_inclusive: null },
      enum_values: undefined, current_value: 10, default_value: 10, provenance: 'default', value_state: 'inherited', shipped_value: null,
    }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (String(input).startsWith('/api/v1/config/schema')) {
        return jsonResponse({
          schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1_700_000_000,
          data: { ...SAMPLE_SCHEMA, categories: [{ id: 'observability_ops', title: 'Ops', field_count: 1, fields: [field] }] },
        })
      }
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${navigate} onInspect=${vi.fn()} />`, { container })
    const heading = await vi.waitFor(() => {
      const el = container.querySelector<HTMLButtonElement>('[data-section="records/size"] button')
      expect(el).not.toBeNull()
      return el!
    }, { timeout: 3000 })
    fireEvent.click(heading)
    const input = () => container.querySelector<HTMLInputElement>('[data-field-key="metrics.max_bytes"] input')
    fireEvent.input(input()!, { target: { value: '' } })
    const goBack = () => Array.from(container.querySelectorAll<HTMLButtonElement>('.set-invalid-fields button'))[0]!

    fireEvent.click(container.querySelector('[data-section="records/size"] button')!)
    expect(input()).toBeNull()
    fireEvent.click(goBack())
    await vi.waitFor(() => expect(document.activeElement).toBe(input()))

    fireEvent.input(container.querySelector('.set-search')!, { target: { value: 'nothing here' } })
    expect(input()).toBeNull()
    fireEvent.click(goBack())
    await vi.waitFor(() => expect(document.activeElement).toBe(input()))
  })

  it('opens the page the address names, and the home for a name no page has', async () => {
    globalThis.fetch = vi.fn(async () => jsonResponse({
      schema_version: 1,
      instance_id: 'inst-1',
      generated_at_unix: 1_700_000_000,
      data: SAMPLE_SCHEMA,
    })) as typeof fetch

    navigate('/settings?section=memory')
    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const current = () => container.querySelector('nav a[aria-current="page"] span')?.textContent
    await vi.waitFor(() => { expect(current()).toBe(SETTINGS_PAGES.find(({ id }) => id === 'memory')!.title.ko) })
    navigate('/settings?section=nowhere')
    await vi.waitFor(() => { expect(container.querySelector('[data-testid="settings-home"]')).not.toBeNull() })
  })

  it('offers to read again on the page whose own read failed', async () => {
    let schemaFails = true
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) =>
      String(input).startsWith('/api/v1/config/schema') && !schemaFails
        ? jsonResponse({ schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1, data: SAMPLE_SCHEMA })
        : jsonResponse({}, 500)) as typeof fetch
    const again = () => container.querySelector('[data-testid="read-again"] button')

    navigate('/settings?section=server')
    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${navigate} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => { expect(again()).not.toBeNull() })
    schemaFails = false
    fireEvent.click(again()!)
    await vi.waitFor(() => { expect(again()).toBeNull() })

    // The settings of this page are read; what it says of Hive is not.
    act(() => { navigate('/settings?section=records') })
    await vi.waitFor(() => {
      expect(container.querySelector('[data-field-key="server.log_level"]')).not.toBeNull()
      expect(again()).not.toBeNull()
    })
  })

  it('leads by keyboard between the front page and a page, and shows on it where an edit waits', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) =>
      String(input).startsWith('/api/v1/config/schema')
        ? jsonResponse({ schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1, data: SAMPLE_SCHEMA })
        : jsonResponse({})) as typeof fetch
    navigate('/settings')
    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${navigate} onInspect=${vi.fn()} />`, { container })
    const records = () => container.querySelector('.set-home-page[data-page="records"]')
    await vi.waitFor(() => { expect(records()?.querySelector('.set-change-card')).not.toBeNull() })
    expect(records()!.querySelector('.set-nav-count')).toBeNull()
    // Its changed values have key names, so the switch for them is here too.
    expect(container.querySelector('[data-testid="settings-toggle-key-paths"]')).not.toBeNull()

    fireEvent.click(records()!.querySelector('.set-home-open')!)
    const level = await vi.waitFor(() => {
      const select = container.querySelector('[data-field-key="server.log_level"] select')
      expect(select).not.toBeNull()
      return select!
    })
    const heading = () => container.querySelector('.set-page-head h2')
    expect(document.activeElement).toBe(heading())
    fireEvent.change(level, { target: { value: 'error' } })

    fireEvent.click(container.querySelector('.set-nav-btn')!)
    await vi.waitFor(() => { expect(records()).not.toBeNull() })
    expect(document.activeElement).toBe(heading())
    expect(records()!.querySelector('.set-nav-count')).not.toBeNull()
  })

  // The menu counts only values that differ from this build's defaults. A
  // section of rarely changed values starts closed and says how many it holds;
  // one with a changed value is open.
  it('counts the values that differ from the defaults and opens the sections that hold them', async () => {
    const field = (fullKey: string, provenance: string, valueState: string) => ({
      ...SAMPLE_SCHEMA.categories[0]!.fields[0]!,
      table: fullKey.split('.')[0]!,
      key: fullKey.split('.')[1]!,
      full_key: fullKey,
      label: fullKey,
      provenance,
      value_state: valueState,
      shipped_value: valueState === 'written_unlike_shipped' ? 'warn' : null,
    })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (String(input).startsWith('/api/v1/config/schema')) {
        return jsonResponse({
          schema_version: 1,
          instance_id: 'inst-1',
          generated_at_unix: 1,
          data: {
            ...SAMPLE_SCHEMA,
            categories: [
              {
                id: 'observability_ops',
                title: 'General & UI',
                field_count: 6,
                fields: [
                  field('wire_capture.retention_days', 'project', 'written_as_shipped'),
                  { ...field('debug.trace', 'default', 'inherited'), reload_scope: 'restart_required' },
                  field('otel.endpoint', 'project', 'written_unlike_shipped'),
                  field('otel.token', 'env_override', 'inherited'),
                  field('otel.timeout', 'default', 'inherited'),
                  field('metrics.max_bytes', 'default', 'inherited'),
                ],
              },
              {
                id: 'sandbox_infra',
                title: 'Sandbox',
                field_count: 1,
                fields: [field('sandbox.mode', 'default', 'inherited')],
              },
            ],
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await vi.waitFor(() => {
      expect(container.querySelector('[data-field-key="otel.endpoint"]')).not.toBeNull()
    }, { timeout: 3000 })

    // What differs from the defaults is listed on 「한눈에 보기」. A bare number in the menu says nothing.
    expect(container.querySelector('.set-nav-count')).toBeNull()

    for (const shown of ['wire_capture.retention_days', 'otel.endpoint', 'otel.token', 'otel.timeout']) {
      expect(container.querySelector(`[data-field-key="${shown}"]`)).not.toBeNull()
    }
    expect(container.querySelector('[data-section="records/wire"] h3 button')).toBeNull()
    expect(container.querySelector('[data-field-key="metrics.max_bytes"]')).toBeNull()
    // Beside one that waits for a restart, values that apply at once say so: once on the heading they share, or alone.
    const pills = (selector: string) => [...container.querySelectorAll(`${selector} .set-pill--reload`)].map((pill) => pill.textContent)
    const together = [...container.querySelectorAll('.set-section')].find((section) => section.querySelectorAll('.set-row').length > 1)!
    expect(pills(`[data-section="${together.getAttribute('data-section')}"]`)).toEqual(['저장하면 바로 적용'])
    expect(together.querySelector('.set-section-head .set-pill--reload')).not.toBeNull()
    expect(pills('[data-field-key="wire_capture.retention_days"]')).toEqual(['저장하면 바로 적용'])
    const size = () => container.querySelector<HTMLButtonElement>('[data-section="records/size"] button')!
    expect(size().getAttribute('aria-expanded')).toBe('false')
    expect(size().querySelector('.set-section-count')!.textContent).toMatch(/\b1\D/)
    fireEvent.click(size())
    expect(size().getAttribute('aria-expanded')).toBe('true')
    expect(container.querySelector('[data-field-key="metrics.max_bytes"]')).not.toBeNull()

    // A search reaches every page and names the page and section of each value.
    fireEvent.input(container.querySelector('input[aria-label="설정 찾기"]')!, { target: { value: 'sandbox.mode' } })
    const found = [...container.querySelectorAll('.set-section')]
    expect(found.map((section) => section.querySelector('h3')!.textContent!.trim())).toEqual(['샌드박스 · 도구와 프로그램'])
    expect(found[0]!.querySelector('[data-field-key="sandbox.mode"]')).not.toBeNull()

    // A word that no row has takes nothing away from the words that one has.
    const type = (value: string) => fireEvent.input(container.querySelector('input[aria-label="설정 찾기"]')!, { target: { value } })
    type('mode qqqq sandbox')
    expect([...container.querySelectorAll('[data-field-key]')].map((row) => row.getAttribute('data-field-key'))).toEqual(['sandbox.mode'])

    // A page that holds more than settings is found by its name.
    type(SETTINGS_PAGES.find((page) => page.id === 'prompts')!.title.ko)
    expect(container.querySelector('.set-home-page[data-page="prompts"] a')).not.toBeNull()

    // A link that names a rarely changed section opens it and puts focus on it.
    type('')
    act(() => { navigate(settingsPagePath('records', 'size')) })
    await vi.waitFor(() => expect(document.activeElement).toBe(size()))
    expect(container.querySelector('[data-field-key="metrics.max_bytes"]')).not.toBeNull()

    // A search that hides the section and brings it back leaves the person in the box.
    const box = container.querySelector<HTMLInputElement>('input[aria-label="설정 찾기"]')!
    act(() => box.focus())
    type('level server')
    expect(size()).toBeNull()
    type('')
    expect(size()).not.toBeNull()
    expect(document.activeElement).toBe(box)
  })

  it.each(SCREENS_OF_OTHER_MENUS)('finds a screen of another menu by its name and opens it there ($id)', async ({ id, title, path }) => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => jsonResponse(String(input).startsWith('/api/v1/config/schema')
      ? { schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1_700_000_000, data: SAMPLE_SCHEMA } : {})) as typeof fetch
    resetRouterForTests(settingsSearchPath(title.ko))
    render(html`<${RoutedScreen} screen=${SettingsWorkspace} onNavigate=${navigate} onInspect=${vi.fn()} />`, { container })
    const row = await vi.waitFor(() => {
      const link = container.querySelector<HTMLAnchorElement>(`.set-home-page[data-page="${id}"] a`)
      expect(link).not.toBeNull()
      return link!
    })
    act(() => { fireEvent.click(row) })
    expect(currentRoute.value.path).toBe(path)
  })

  it('opens on the words an address asks for, until a person types', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => jsonResponse(String(input).startsWith('/api/v1/config/schema')
      ? { schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1_700_000_000, data: SAMPLE_SCHEMA } : {})) as typeof fetch
    resetRouterForTests(settingsSearchPath('level server'))
    render(html`<${RoutedScreen} screen=${SettingsWorkspace} onNavigate=${navigate} onInspect=${vi.fn()} />`, { container })
    const box = () => container.querySelector<HTMLInputElement>('input[aria-label="설정 찾기"]')!
    const rows = () => [...container.querySelectorAll('[data-field-key]')].map((row) => row.getAttribute('data-field-key'))
    await vi.waitFor(() => expect(rows()).toEqual(['server.log_level']))
    expect(box().value).toBe('level server')

    fireEvent.input(box(), { target: { value: 'api_key' } })
    expect(rows()).toEqual(['system_one.api_key'])
    expect(currentRoute.value.query.q).toBeUndefined()

    // The same words asked for again from the command box are searched again.
    act(() => { navigate(settingsSearchPath('level server')) })
    expect(rows()).toEqual(['server.log_level'])

    // The way back leaves the search with its address.
    act(() => { navigate('/settings') })
    expect(box().value).toBe('')
    expect(rows()).not.toEqual(['server.log_level'])
  })

  it('shows its front page at a search address to a person who may not change settings', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    resetRouterForTests('/settings')
    render(html`<${RoutedScreen} screen=${SettingsWorkspace} onNavigate=${navigate} onInspect=${vi.fn()} />`, { container })
    const page = () => container.querySelector('.set-page')!.textContent
    const front = page()
    act(() => { navigate(settingsSearchPath('level server')) })
    expect(page()).toBe(front)
  })

  // The settings open on a list of pages with the changed values under each. A changed value opens on its own page with focus
  // on its control, or on the field list when the control is read-only.
  it('opens on every page and its changed values', async () => {
    resetRouterForTests('/settings')
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/config/schema')) {
        return jsonResponse({
          schema_version: 1,
          instance_id: 'inst-1',
          generated_at_unix: 1,
          data: {
            ...SAMPLE_SCHEMA,
            categories: [{
              id: 'observability_ops',
              title: 'General & UI',
              field_count: 2,
              fields: [
                {
                  ...SAMPLE_SCHEMA.categories[0]!.fields[0]!,
                  current_value: 'debug',
                  default_value: 'info',
                  provenance: 'project',
                  value_state: 'written_unlike_shipped',
                  shipped_value: 'warn',
                },
                { ...SAMPLE_SCHEMA.categories[0]!.fields[0]!, key: 'port', full_key: 'server.port', value_state: 'inherited' },
                {
                  ...SAMPLE_SCHEMA.categories[0]!.fields[0]!,
                  key: 'token',
                  full_key: 'server.token',
                  provenance: 'env_override',
                  value_state: 'inherited',
                  writable: false,
                },
              ],
            }],
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    function RoutedSettings() {
      return html`<${RoutedScreen} screen=${SettingsWorkspace} subroute=${currentRoute.value.subroute} onNavigate=${navigate} onInspect=${vi.fn()} />`
    }
    render(html`<${RoutedSettings} />`, { container })
    const changed = await vi.waitFor(() => {
      const list = container.querySelector('[data-page="records"] .set-change-cards')
      expect(list).not.toBeNull()
      return list!
    }, { timeout: 3000 })
    const card = changed.querySelector('[data-change-key="server.log_level"]')!
    // The value is set against what this build ships, which the file wrote
    // over; each says which one it is.
    expect(card.querySelector('.set-change-before')?.textContent).toBe('기본값 warn')
    expect(card.querySelector('.set-change-after')?.textContent).toBe('지금 debug')
    expect(changed.querySelector('[data-change-key="server.port"]')).toBeNull()
    expect(changed.querySelector('[data-change-key="server.token"] .set-pill--env')).not.toBeNull()
    // The home draws no field editor.
    expect(container.querySelector('[data-field-key]')).toBeNull()
    expect([...container.querySelectorAll('.set-home-open strong')].map((name) => name.textContent))
      .toEqual([...SETTINGS_PAGES, ...SCREENS_OF_OTHER_MENUS].map(({ title }) => title.ko))

    fireEvent.click(card.querySelector('button')!)
    expect(currentRoute.value.query).toEqual({ section: 'records' })
    await vi.waitFor(() => {
      expect(document.activeElement).toBe(container.querySelector('[data-field-key="server.log_level"] select'))
    }, { timeout: 3000 })

    navigate('/settings')
    const tokenCard = await vi.waitFor(() => {
      const button = container.querySelector<HTMLButtonElement>('[data-change-key="server.token"] button')
      expect(button).not.toBeNull()
      return button!
    }, { timeout: 3000 })
    fireEvent.click(tokenCard)
    await vi.waitFor(() => {
      expect(document.activeElement).toBe(container.querySelector('.set-sections'))
    }, { timeout: 3000 })
  })

  it('offers the settings export to admin sessions and skips all schema reads for non-admin sessions', async () => {
    const seenUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      seenUrls.push(url)
      if (url.startsWith('/api/v1/config/schema')) {
        return jsonResponse({
          schema_version: 1,
          instance_id: 'inst-ma',
          generated_at_unix: 1_700_000_000,
          data: SAMPLE_SCHEMA,
        })
      }
      return jsonResponse({ error: 'unexpected' }, 404)
    }) as typeof fetch

    // 1. Admin reads config/schema and sees the settings export
    authSession.value = makeSignedInSession({
      accountId: 'admin-ma',
      email: 'admin@example.com',
      displayName: 'Admin',
      role: 'admin',
      csrfToken: 'csrf-ma',
    })
    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelector('[data-field-key="server.log_level"] select')).not.toBeNull()
    })
    const exportButtons = () => [...container.querySelectorAll('button')].filter((b) => b.textContent?.includes('설정 내보내기'))
    // The file holds every page's settings, so one page of values does not offer it and the first screen does.
    expect(exportButtons()).toHaveLength(0)
    resetRouterForTests('/settings')
    await vi.waitFor(() => expect(exportButtons()).toHaveLength(1))
    resetRouterForTests('/settings?section=records')

    // 2. Worker makes zero config/schema or export fetches
    seenUrls.length = 0
    render(null, { container })
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'worker' })
    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(25)
    expect(seenUrls).toEqual([])

    // 3. Player makes zero config/schema or export fetches
    render(null, { container })
    resourceCache.clearAll()
    authSession.value = makePlayerSession()
    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(25)
    expect(seenUrls).toEqual([])
  })

  it('shows keys only when asked or when a key is searched', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => jsonResponse(String(input).startsWith('/api/v1/config/schema')
      ? { schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1, data: SAMPLE_SCHEMA }
      : {})) as typeof fetch

    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${navigate} onInspect=${vi.fn()} />`, { container })
    const row = await vi.waitFor(() => {
      const el = container.querySelector('[data-field-key="server.log_level"]')
      expect(el).not.toBeNull()
      return el!
    })
    expect(row.querySelector('.set-field-key')).toBeNull()
    expect(row.querySelector('.set-copy-key-btn')).toBeNull()
    expect(row.querySelector('.set-field-title')?.getAttribute('title')).toBe('server.log_level')

    const keyToggle = container.querySelector<HTMLButtonElement>('[data-testid="settings-toggle-key-paths"]')!
    expect(keyToggle.getAttribute('aria-pressed')).toBe('false')
    fireEvent.click(keyToggle)
    expect(keyToggle.getAttribute('aria-pressed')).toBe('true')
    expect(row.querySelector('.set-field-key')?.textContent).toBe('server.log_level')
    expect(row.querySelector('.set-copy-key-btn')?.getAttribute('aria-label')).toBe('server.log_level 키 경로 복사')

    fireEvent.click(keyToggle)
    expect(row.querySelector('.set-field-key')).toBeNull()
    fireEvent.input(container.querySelector('input[aria-label="설정 찾기"]')!, { target: { value: 'server.log' } })
    expect(container.querySelector('[data-field-key="server.log_level"] .set-field-key')?.textContent).toBe('server.log_level')
  })

  it('opens workflow TOML for an admin without reading any workflow until asked', async () => {
    const paths: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      paths.push(String(input))
      return jsonResponse({ schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1, data: SAMPLE_SCHEMA })
    }) as typeof fetch
    const open = () => {
      resetRouterForTests('/settings?section=workflow')
      render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${navigate} onInspect=${vi.fn()} />`, { container })
    }
    open()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="workflow-panel"]')).not.toBeNull())
    expect(container.querySelector('nav a[aria-current="page"]')?.textContent?.trim()).toBe('워크플로 TOML')
    render(null, { container })
    authSession.value = makeSignedInSession({ role: 'worker' })
    open()
    expect(container.querySelector('[data-testid="workflow-panel"]')).toBeNull()
    expect(container.querySelector('a[href*="section=workflow"]')).toBeNull()
    expect(paths.filter(path => path.startsWith('/api/v1/settings/workflow/'))).toEqual([])
  })

  it('edits the file itself on its page', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (String(input).startsWith('/api/v1/config/schema')) {
        return jsonResponse({
          schema_version: 1,
          instance_id: 'inst-1',
          generated_at_unix: 1,
          data: SAMPLE_SCHEMA,
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    resetRouterForTests('/settings?section=toml')
    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${navigate} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => expect(container.querySelector('[data-testid="settings-file-panel"]')).not.toBeNull())
    expect(container.querySelector('nav a[aria-current="page"]')?.textContent?.trim()).toBe('설정 파일')
    expect(container.querySelector('.set-nav-divider')?.getAttribute('role')).toBe('separator')

    // Found by its name while it is open, it takes the focus from the result that goes away.
    const file = SETTINGS_PAGES.find((page) => page.id === 'file')!
    fireEvent.input(container.querySelector('input[aria-label="설정 찾기"]')!, { target: { value: file.title.ko } })
    const result = await vi.waitFor(() => {
      const link = container.querySelector<HTMLAnchorElement>('.set-home-page[data-page="file"] a')
      expect(link).not.toBeNull()
      return link!
    })
    fireEvent.click(result)
    expect(container.querySelector('.set-home-page')).toBeNull()
    expect(document.activeElement).toBe(container.querySelector('.set-page-head h2'))
  })

  it('reports clipboard copy failure without showing a check mark and confirms copy on success', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (String(input).startsWith('/api/v1/config/schema')) {
        return jsonResponse({
          schema_version: 1,
          instance_id: 'inst-1',
          generated_at_unix: 1,
          data: SAMPLE_SCHEMA,
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    const prevClipboard = Object.getOwnPropertyDescriptor(navigator, 'clipboard')
    const prevExecCommand = Object.getOwnPropertyDescriptor(document, 'execCommand')
    try {
      Object.defineProperty(navigator, 'clipboard', { value: undefined, configurable: true })
      Object.defineProperty(document, 'execCommand', { value: vi.fn(() => false), configurable: true })

      render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${navigate} onInspect=${vi.fn()} />`, { container })
      await vi.waitFor(() => { expect(container.querySelector('[data-field-key="server.log_level"]')).not.toBeNull() })
      fireEvent.click(container.querySelector('[data-testid="settings-toggle-key-paths"]')!)
      const copyBtn = await vi.waitFor(() => {
        const el = container.querySelector<HTMLButtonElement>('[data-field-key="server.log_level"] .set-copy-key-btn')
        expect(el).not.toBeNull()
        return el!
      })

      fireEvent.click(copyBtn)
      await vi.waitFor(() => {
        expect(shellToasts.value.some((toast) => toast.message === COPY_CONFIG_KEY_FAILURE_MESSAGE)).toBe(true)
      })
      expect(copyBtn.querySelector('.lucide-check')).toBeNull()
      expect(copyBtn.querySelector('.lucide-copy')).not.toBeNull()

      resetShellStateForTests()
      const writeText = vi.fn(async () => {})
      Object.defineProperty(navigator, 'clipboard', { value: { writeText }, configurable: true })
      fireEvent.click(copyBtn)
      await vi.waitFor(() => {
        expect(copyBtn.querySelector('.lucide-check')).not.toBeNull()
      })
      expect(writeText).toHaveBeenCalledWith('server.log_level')
      expect(shellToasts.value).toHaveLength(0)
    } finally {
      if (prevClipboard) Object.defineProperty(navigator, 'clipboard', prevClipboard)
      else Reflect.deleteProperty(navigator, 'clipboard')
      if (prevExecCommand) Object.defineProperty(document, 'execCommand', prevExecCommand)
      else Reflect.deleteProperty(document, 'execCommand')
    }
  })

  it('gives the slash key to the list on the page, and keeps the page while its own search is used', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => String(input).startsWith('/api/v1/config/schema')
      ? jsonResponse({ schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1_700_000_000, data: SAMPLE_SCHEMA })
      : jsonResponse({ data: null }))
    resetRouterForTests('/settings/presets')
    renderInShell(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="presets" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const marked = () => Array.from(container.querySelectorAll('[data-shortcut-search]')).map((box) => box.getAttribute('aria-label'))
    const filter = await vi.waitFor(() => {
      const box = container.querySelector<HTMLInputElement>('[data-testid="preset-filter-input"]')
      expect(box).not.toBeNull()
      return box!
    })
    expect(marked()).not.toContain('설정 찾기')
    fireEvent.input(filter, { target: { value: 'night' } })

    const search = container.querySelector<HTMLInputElement>('[aria-label="설정 찾기"]')!
    fireEvent.input(search, { target: { value: 'log' } })
    await vi.waitFor(() => expect(container.querySelector('.set-page-head h2')?.textContent).toContain('log'))
    expect(filter.closest('[hidden]')).not.toBeNull()

    fireEvent.input(search, { target: { value: '' } })
    await vi.waitFor(() => expect(filter.closest('[hidden]')).toBeNull())
    expect(container.contains(filter)).toBe(true)
    expect(filter.value).toBe('night')
  })
})
