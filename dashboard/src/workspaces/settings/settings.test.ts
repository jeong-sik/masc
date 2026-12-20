import { SETTINGS_CATEGORY_COPY } from '../../lib/copy'
import { html } from '../../lib/html'
import { fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  authSession,
  bumpSessionEpoch,
  resetAuthStateForTests,
  resourceCache,
} from '../../core'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
import { RoutedScreen } from '../../test-support/routed-screen'
import { currentRoute, navigate, resetRouterForTests } from '../../routes/router'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { COPY_CONFIG_KEY_FAILURE_MESSAGE } from './use-copy-config-key'
import { activeContrast, activeTheme, initUserPrefs, resetUserPrefs } from '../../lib/user-prefs'
import {
  CANONICAL_SETTINGS_CATEGORIES,
  SettingsWorkspace,
  type WorkspaceInspectPayload,
} from './index'
import { sectionOfServerCategory } from './types'
import { updateSettingsDrafts } from './settings-drafts'
import { runtimeTomlSourceGeneration } from '../../lib/runtime-toml-source-generation'
import { isRuntimeResolvedGqlUrl, runtimeResolvedGqlBody } from '../../test-support/runtime-resolved-graphql'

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
      id: 'runtime_providers',
      title: 'Providers & Models',
      field_count: 1,
      fields: [{
        table: 'providers.openai',
        key: 'api_key',
        full_key: 'providers.openai.api_key',
        type: 'string',
        current_value: 'sk-redacted',
        default_value: null,
        provenance: 'env_override',
        value_state: 'inherited',
        reload_scope: 'restart_required',
        secret: true,
        writable: true,
        description: 'OpenAI API 시크릿 키',
      }],
    },
  ],
}

describe('workspaces/settings', () => {
  let container: HTMLDivElement
  let disposePrefs: () => void
  let originalFetch: typeof globalThis.fetch

  beforeEach(() => {
    originalFetch = globalThis.fetch
    resetAuthStateForTests()
    // Unsaved edits wait for the session; a new one starts each test clean.
    bumpSessionEpoch()
    authSession.value = makeSignedInSession({ role: 'admin' })
    // Category pages are tested from General; the summary test opens /settings itself.
    resetRouterForTests('/settings?section=general')
    resetShellStateForTests()
    resourceCache.clearAll()
    delete document.documentElement.dataset.theme
    delete document.documentElement.dataset.contrast
    localStorage.clear()
    resetUserPrefs()
    disposePrefs = initUserPrefs()
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    disposePrefs()
    render(null, { container })
    container.remove()
    resourceCache.clearAll()
    globalThis.fetch = originalFetch
    vi.restoreAllMocks()
  })

  it('renders all 7 TUI categories, Appearance dark/light + static High-Contrast toggles, and saves through the CAS dry_run preview', async () => {
    const patchBodies: Record<string, unknown>[] = []
    let finishApply!: () => void
    const applying = new Promise<void>((done) => { finishApply = done })
    let exports = 0

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.startsWith('/api/v1/config/schema')) {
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
      if (url === '/api/v1/world/configuration/export') {
        exports += 1
        return jsonResponse({
          ok: true,
          scope: 'authored_configuration_documents',
          bundle: { runtime: 'log_level = "debug"' },
          lock_warnings: [],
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

    // Verify root uses .set-shell without inline padding: 0 hack and AppearancePanel has no double marginBottom
    const rootEl = container.querySelector('[data-testid="settings-workspace"]') as HTMLElement
    expect(rootEl.classList.contains('set-shell')).toBe(true)
    expect(rootEl.style.padding).toBe('')
    const appearanceEl = container.querySelector('[data-testid="settings-appearance-panel"]') as HTMLElement
    expect(appearanceEl.style.marginBottom).toBe('')

    // Verify all 7 TUI categories exist in left category rail
    const navButtons = Array.from(container.querySelectorAll('nav button'))
    for (const cat of CANONICAL_SETTINGS_CATEGORIES) {
      expect(navButtons.some((b) => b.getAttribute('title') === cat.title && b.textContent?.trim())).toBe(true)
    }

    // Verify Appearance Panel Dark/Light + Static High-Contrast toggles update user preferences
    const lightBtn = Array.from(container.querySelectorAll('button')).find((b) =>
      b.textContent?.includes('Light · Warm Paper'),
    ) as HTMLButtonElement
    lightBtn.click()
    expect(document.documentElement.dataset.theme).toBe('light')
    expect(activeTheme.value).toBe('light')

    const hcBtn = Array.from(container.querySelectorAll('button')).find((b) =>
      b.textContent?.trim() === 'High Contrast',
    ) as HTMLButtonElement
    hcBtn.click()
    expect(document.documentElement.dataset.contrast).toBe('high')
    expect(activeContrast.value).toBe('high')

    // Nothing is unsaved yet, so the save bar is not drawn.
    expect(container.querySelector('[data-testid="settings-save-bar"]')).toBeNull()

    // Stage local edit on server.log_level -> preview (dry_run: true)
    selectEl.value = 'debug'
    selectEl.dispatchEvent(new Event('change', { bubbles: true }))
    await flushUi(20)

    const saveBar = container.querySelector('[data-testid="settings-save-bar"]')!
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
    expect(card.textContent).toContain('바로 반영')
    expect(container.querySelector('.set-diff-details')!.hasAttribute('open')).toBe(false)
    expect(container.querySelector('[data-testid="settings-unified-diff"]')!.textContent).toContain('+log_level = "debug"')
    expect(container.querySelector('[data-testid="settings-reload-scope-notice"]')!.className).toContain('set-reload-notice--warn')

    expect(document.activeElement).toBe(container.querySelector('[data-testid="settings-dry-run-panel"] h2'))

    // Save (dry_run: false) -> renders snapshot_id receipt
    const applyBtn = Array.from(container.querySelectorAll('[data-testid="settings-dry-run-panel"] button')).find((b) =>
      b.textContent?.trim() === '저장',
    ) as HTMLButtonElement
    const generationBeforeApply = runtimeTomlSourceGeneration.peek()
    applyBtn.focus()
    applyBtn.click()
    await vi.waitFor(() => expect(selectEl.disabled).toBe(true))
    const during = container.querySelector<HTMLButtonElement>('.set-head-actions .btn-ghost')!
    expect(during.disabled).toBe(true)
    during.click()
    const search = container.querySelector<HTMLInputElement>('.set-search')!
    fireEvent.input(search, { target: { value: '/export' } })
    const option = container.querySelector<HTMLButtonElement>('[role="option"][aria-selected="true"]')!
    expect(option.disabled).toBe(true)
    option.click()
    fireEvent.keyDown(search, { key: 'Enter' })
    expect(exports).toBe(0)
    expect(selectEl.disabled).toBe(true)
    expect(container.querySelector<HTMLButtonElement>('[data-testid="settings-save-bar"] .btn-ghost')!.disabled).toBe(true)
    fireEvent.input(search, { target: { value: '' } })
    finishApply()
    await vi.waitFor(() => expect(during.disabled).toBe(false))

    expect(patchBodies).toHaveLength(2)
    expect(patchBodies[1]!.dry_run).toBe(false)
    // The commit makes other reads of runtime.toml old, such as the host key revision.
    expect(runtimeTomlSourceGeneration.peek()).toBe(generationBeforeApply + 1)
    expect(container.querySelector('[data-testid="settings-apply-receipt"]')!.textContent).toContain('snap-20261124-001')

    expect(document.activeElement).toBe(container.querySelector('[data-testid="settings-apply-receipt"]'))

    // Export World Config
    const exportBtn = Array.from(container.querySelectorAll('button')).find((b) =>
      b.textContent?.includes('Export World Config'),
    ) as HTMLButtonElement
    exportBtn.click()
    await flushUi(30)
    expect(inspected).toHaveLength(1)
    expect(inspected[0]!.kind).toBe('world_config_export')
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
    expect(container.querySelector('.set-save-bar-missing')).toBeNull()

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
      const button = container.querySelector<HTMLButtonElement>('.set-save-bar-missing button')
      expect(button).not.toBeNull()
      return button!
    }, { timeout: 3000 })
    expect(container.querySelector('.set-save-bar-missing code')!.textContent).toBe('server.log_level')
    expect(drop.getAttribute('aria-label')).toBe('server.log_level 변경 빼기')

    drop.click()
    await flushUi(20)
    expect(container.querySelector('[data-testid="settings-save-bar"]')).toBeNull()
    // The page draws no field now, so focus goes to search as after 「모두 취소」.
    expect(document.activeElement).toBe(container.querySelector('.set-search'))
  })

  it('moves focus to the next gone setting, then to the fields once the bar leaves', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (String(input).startsWith('/api/v1/config/schema')) {
        return jsonResponse({ schema_version: 1, instance_id: 'inst-1', generated_at_unix: 1_700_000_000, data: SAMPLE_SCHEMA })
      }
      return jsonResponse({})
    }) as typeof fetch
    for (const key of ['gone_a', 'gone_b']) {
      updateSettingsDrafts('runtime', (prev) => ({
        ...prev,
        [`server.${key}`]: { op: 'set_int', table: 'server', key, full_key: `server.${key}`, value: 1 },
      }))
    }
    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const drops = () => Array.from(container.querySelectorAll<HTMLButtonElement>('.set-save-bar-missing button'))
    await vi.waitFor(() => expect(drops()).toHaveLength(2), { timeout: 3000 })

    drops()[0]!.click()
    await flushUi(20)
    expect(drops()).toHaveLength(1)
    expect(document.activeElement).toBe(drops()[0])

    drops()[0]!.click()
    await flushUi(20)
    expect(container.querySelector('[data-testid="settings-save-bar"]')).toBeNull()
    expect(document.activeElement).toBe(container.querySelector('.set-field-groups'))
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
      .find((b) => b.textContent?.includes('바뀌는 것 보기'))!.click()
    const save = await vi.waitFor(() => {
      const button = Array.from(container.querySelectorAll<HTMLButtonElement>('[data-testid="settings-dry-run-panel"] button'))
        .find((b) => b.textContent?.trim() === '저장')
      expect(button).toBeDefined()
      return button!
    })
    save.click()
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
              { id: 'general', title: 'General', fields: [numberField, { ...numberField, full_key: 'server.broken', type: null }] },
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
      expect(container.querySelector('[role="alert"]')?.textContent).toContain('Invalid configuration patch receipt')
    })

    expect(patchBodies[0]?.changes).toEqual([
      { op: 'set_int', table: 'server', key: 'port', full_key: 'server.port', value: 0 },
    ])
    expect(container.querySelector('[data-testid="settings-dry-run-panel"]')).toBeNull()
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
          data: { ...SAMPLE_SCHEMA, categories: [{ id: 'general', title: 'General', fields: [bytesField] }] },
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
    const restore = [...row().querySelectorAll<HTMLButtonElement>('.set-field-btn')]
      .find((button) => button.textContent?.includes('기본값 복원'))!
    restore.click()
    await vi.waitFor(() => expect(row().querySelector('.set-field-removed')).not.toBeNull())
    expect(row().querySelector('input')).toBeNull()
    expect(row().querySelector('[data-testid="settings-number-scale"]')).toBeNull()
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
    expect(conflictBox!.textContent).toContain('409 CAS 충돌')

    const reloadBtn = conflictBox!.querySelector('button') as HTMLButtonElement
    reloadBtn.click()
    await flushUi(40)

    expect(schemaFetches).toBe(2)
    expect(container.querySelector('[data-testid="settings-cas-conflict"]')).toBeNull()
  })

  it('honors hash-route ?section= and ?key= query params from Command Palette and Quotas deep links', async () => {
    globalThis.fetch = vi.fn(async () => jsonResponse({
      schema_version: 1,
      instance_id: 'inst-1',
      generated_at_unix: 1_700_000_000,
      data: SAMPLE_SCHEMA,
    })) as typeof fetch

    navigate('/settings?section=candle')
    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      const activeCategory = container.querySelector('nav button[aria-current="page"]')
      expect(activeCategory?.getAttribute('title')).toBe(SETTINGS_CATEGORY_COPY.board_memory_candle.en)
    })

    navigate('/settings?key=providers.openai')
    await vi.waitFor(() => {
      const searchInput = container.querySelector<HTMLInputElement>('input[aria-label="설정 키 검색"]')
      expect(searchInput?.value).toBe('providers.openai')
      expect(container.querySelector('[data-field-key="providers.openai.api_key"]')).not.toBeNull()
    })
  })

  it('opens the section the server category names, and keeps any other category as its own', () => {
    const category = (id: string) => ({ id, title: id, field_count: 0, fields: [] })
    expect(sectionOfServerCategory(category('observability_ops'))).toBe('general')
    expect(sectionOfServerCategory(category('runtime_providers'))).toBe('providers')
    expect(sectionOfServerCategory(category('routing_failover'))).toBe('routing')
    expect(sectionOfServerCategory(category('keepers_autonomy'))).toBe('keepers')
    expect(sectionOfServerCategory(category('sandbox_infra'))).toBe('sandbox')
    expect(sectionOfServerCategory(category('economy_connectors'))).toBe('voice')
    expect(sectionOfServerCategory(category('memory_knowledge'))).toBe('board_memory_candle')
    // A title is never read: an id the server does not send keeps its own section.
    expect(sectionOfServerCategory({ id: 'appearance', title: 'UI Preferences', field_count: 0, fields: [] })).toBe('appearance')
  })

  // The sidebar counts only values that differ from this build's defaults,
  // and a category page opens those first. Untouched and empty optional
  // fields stay folded and are not drawn until their group opens.
  it('counts the fields that differ from the defaults and folds the rest', async () => {
    const field = (fullKey: string, provenance: string, valueState: string) => ({
      ...SAMPLE_SCHEMA.categories[0]!.fields[0]!,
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
                field_count: 5,
                fields: [
                  field('server.log_level', 'project', 'written_unlike_shipped'),
                  field('server.token', 'env_override', 'inherited'),
                  field('server.port', 'default', 'inherited'),
                  field('server.host', 'project', 'written_as_shipped'),
                  field('server.extra', 'default', 'optional_unset'),
                ],
              },
              {
                id: 'runtime_providers',
                title: 'Providers & Models',
                field_count: 1,
                fields: [field('providers.mode', 'default', 'inherited')],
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
      expect(container.querySelector('[data-field-key="server.log_level"]')).not.toBeNull()
    }, { timeout: 3000 })

    const navCount = (label: string) => {
      const button = Array.from(container.querySelectorAll('nav button'))
        .find((b) => b.getAttribute('title') === label)
      return button?.querySelector('.set-nav-count .sr-only')?.textContent ?? null
    }
    expect(navCount(SETTINGS_CATEGORY_COPY.general.en)).toBe('기본값과 다른 값 2개')
    expect(navCount(SETTINGS_CATEGORY_COPY.providers.en)).toBeNull()

    expect(container.querySelector('[data-field-key="server.token"]')).not.toBeNull()
    for (const folded of ['server.port', 'server.host', 'server.extra']) {
      expect(container.querySelector(`[data-field-key="${folded}"]`)).toBeNull()
    }
    const asDefault = container.querySelector('[data-testid="settings-group-as_default"] button')!
    expect(asDefault.getAttribute('aria-expanded')).toBe('false')
    expect(asDefault.querySelector('.set-field-group-count')!.textContent).toBe('2')

    fireEvent.click(asDefault)
    expect(container.querySelector('[data-field-key="server.port"]')).not.toBeNull()
    expect(container.querySelector('[data-field-key="server.host"]')).not.toBeNull()
    expect(container.querySelector('[data-field-key="server.extra"]')).toBeNull()

    // A group opened on one category stays folded on another.
    const providersNav = Array.from(container.querySelectorAll<HTMLButtonElement>('nav button'))
      .find((b) => b.getAttribute('title') === SETTINGS_CATEGORY_COPY.providers.en)!
    fireEvent.click(providersNav)
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="settings-group-as_default"] button')!.getAttribute('aria-expanded')).toBe('false')
    })
    expect(container.querySelector('[data-field-key="providers.mode"]')).toBeNull()
  })

  // The runtime settings open on a summary: what differs from the defaults,
  // each lane's candidates, and when a save applies. A changed value opens
  // on its own page with focus on its control, or on the field list when
  // the control is read-only.
  it('opens on a summary of changed values, lanes and reload timing', async () => {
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
      if (isRuntimeResolvedGqlUrl(url)) {
        return jsonResponse(runtimeResolvedGqlBody({
          default_route: 'coding',
          spare_lane: 'backup',
          lanes: [
            { id: 'coding', declared: true, runtime_ids: ['zai.glm', 'openai.gpt'] },
            { id: 'review', declared: true, runtime_ids: ['anthropic.claude', 'zai.glm'], order: 'spread_by_keeper' },
            { id: 'nightly', declared: true, runtime_ids: ['openai.gpt'] },
            { id: 'backup', declared: true, runtime_ids: ['zai.glm'] },
          ],
          assignments: [
            { keeper: 'a', assignment_source: 'explicit', resolved: { kind: 'lane', id: 'coding' } },
            { keeper: 'b', assignment_source: 'default', resolved: { kind: 'lane', id: 'coding' } },
            { keeper: 'c', assignment_source: 'explicit', resolved: { kind: 'lane', id: 'nightly' } },
          ],
        }))
      }
      return jsonResponse({})
    }) as typeof fetch

    function RoutedSettings() {
      return html`<${RoutedScreen} screen=${SettingsWorkspace} subroute=${currentRoute.value.subroute} onNavigate=${navigate} onInspect=${vi.fn()} />`
    }
    render(html`<${RoutedSettings} />`, { container })
    const changed = await vi.waitFor(() => {
      const list = container.querySelector('[data-testid="settings-summary-changed"]')
      expect(list).not.toBeNull()
      return list!
    }, { timeout: 3000 })
    expect(container.querySelector('nav [aria-current="page"]')?.textContent).toContain('요약')
    const card = changed.querySelector('[data-change-key="server.log_level"]')!
    // The value is set against what this build ships, which the file wrote
    // over; a screen reader hears which side that is.
    expect(card.querySelector('.set-change-before')?.textContent).toBe('기본값 warn')
    expect(card.querySelector('.set-change-after')?.textContent).toBe('debug')
    expect(changed.querySelector('[data-change-key="server.port"]')).toBeNull()
    expect(changed.querySelector('[data-change-key="server.token"] .set-pill--env')).not.toBeNull()
    // The summary draws no field editor.
    expect(container.querySelector('[data-field-key]')).toBeNull()

    const lanes = await vi.waitFor(() => {
      const list = container.querySelector('[data-testid="settings-summary-lanes"]')
      expect(list).not.toBeNull()
      return list!
    }, { timeout: 3000 })
    // Every lane has a line; only the default route starts open.
    const fold = (id: string) => lanes.querySelector<HTMLDetailsElement>(`[data-lane="${id}"] details`)!
    expect([...lanes.querySelectorAll('[data-lane]')].map((node) => node.getAttribute('data-lane')))
      .toEqual(['coding', 'review', 'nightly', 'backup'])
    expect(['coding', 'review', 'nightly', 'backup'].map((id) => fold(id).open)).toEqual([true, false, false, false])
    const coding = lanes.querySelector('[data-lane="coding"]')!
    expect(coding.textContent).toContain('기본')
    expect(coding.textContent).toContain('Keeper 2')
    expect([...coding.querySelectorAll('ol .set-route-runtime')].map((node) => node.textContent))
      .toEqual(['zai.glm', 'openai.gpt'])
    expect(fold('nightly').querySelector('summary')?.textContent).toContain('Keeper 1')
    expect(fold('backup').querySelector('summary')?.textContent).toContain('예비')
    expect(fold('backup').querySelector('summary')?.textContent).not.toContain('Keeper')
    // A spread lane starts each Keeper elsewhere, so it is a set, not a chain.
    const review = lanes.querySelector('[data-lane="review"]')!
    expect(review.querySelector('ol')).toBeNull()
    expect(review.textContent).toContain('Keeper 마다 다른 후보부터 시작합니다')
    expect(container.querySelectorAll('.set-reload-legend-item')).toHaveLength(3)

    fireEvent.click(card.querySelector('button')!)
    expect(currentRoute.value.query).toEqual({ section: 'general' })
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
      expect(document.activeElement).toBe(container.querySelector('.set-field-groups'))
    }, { timeout: 3000 })
  })

  it('renders Export World Config for admin sessions and skips all schema reads for non-admin sessions', async () => {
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

    // 1. Admin reads config/schema and sees Export World Config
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
    const exportBtns = [...container.querySelectorAll('button')].filter((b) =>
      b.textContent?.includes('Export World Config'),
    )
    expect(exportBtns).toHaveLength(1)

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

  it('hides optional_unset behind the searchable picker and reveals full_key only when toggled or dot-searched', async () => {
    const mk = (fullKey: string, label: string, valueState: string) => ({
      ...SAMPLE_SCHEMA.categories[0]!.fields[0]!,
      table: fullKey.split('.')[0]!,
      key: fullKey.split('.')[1]!,
      full_key: fullKey,
      label,
      provenance: 'default',
      value_state: valueState,
      shipped_value: 'warn',
    })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (String(input).startsWith('/api/v1/config/schema')) {
        return jsonResponse({
          schema_version: 1,
          instance_id: 'inst-1',
          generated_at_unix: 1,
          data: {
            ...SAMPLE_SCHEMA,
            categories: [{
              id: 'observability_ops',
              title: 'General & UI',
              field_count: 3,
              fields: [
                mk('server.log_level', '로그 레벨', 'written_unlike_shipped'),
                mk('server.opt_alpha', '선택 알파', 'optional_unset'),
                mk('server.opt_beta', '선택 베타', 'optional_unset'),
              ],
            }],
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    resetRouterForTests('/settings?section=general')
    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${navigate} onInspect=${vi.fn()} />`, { container })
    const logCard = await vi.waitFor(() => {
      const el = container.querySelector('[data-field-key="server.log_level"]')
      expect(el).not.toBeNull()
      return el!
    })

    // Default cards hide dot-path mono key behind title tooltip & copy button.
    expect(logCard.querySelector('.set-field-key')).toBeNull()
    expect(logCard.querySelector('.set-field-title')?.getAttribute('title')).toBe('server.log_level')
    expect(logCard.querySelector('.set-copy-key-btn')?.getAttribute('aria-label')).toBe('server.log_level 키 경로 복사')

    // Optional fields do NOT appear as a default group card.
    expect(container.querySelector('[data-testid="settings-group-optional"]')).toBeNull()
    const optToggle = container.querySelector<HTMLButtonElement>('[data-testid="settings-optional-toggle"]')!
    expect(optToggle.textContent).toContain('선택 항목 추가 (2개)')
    expect(container.querySelector('[data-field-key="server.opt_alpha"]')).toBeNull()

    // Expanding opens inline searchable picker.
    fireEvent.click(optToggle)
    const optSearch = container.querySelector<HTMLInputElement>('input[aria-label="선택 항목 검색"]')!
    expect(container.querySelector('[data-field-key="server.opt_alpha"]')).not.toBeNull()
    expect(container.querySelector('[data-field-key="server.opt_beta"]')).not.toBeNull()
    fireEvent.input(optSearch, { target: { value: 'beta' } })
    expect(container.querySelector('[data-field-key="server.opt_alpha"]')).toBeNull()
    expect(container.querySelector('[data-field-key="server.opt_beta"]')).not.toBeNull()

    // Toggling "키 경로 표시" reveals mono dot-paths inline.
    const keyToggle = container.querySelector<HTMLButtonElement>('[data-testid="settings-toggle-key-paths"]')!
    expect(keyToggle.getAttribute('aria-pressed')).toBe('false')
    fireEvent.click(keyToggle)
    expect(keyToggle.getAttribute('aria-pressed')).toBe('true')
    expect(container.querySelector('[data-field-key="server.log_level"] .set-field-key')?.textContent).toBe('server.log_level')

    // Turning off the toggle hides keys again, but typing a dot-key query reveals them.
    fireEvent.click(keyToggle)
    expect(container.querySelector('[data-field-key="server.log_level"] .set-field-key')).toBeNull()
    const mainSearch = container.querySelector<HTMLInputElement>('input[aria-label="설정 키 검색"]')!
    fireEvent.input(mainSearch, { target: { value: 'server.log' } })
    expect(container.querySelector('[data-field-key="server.log_level"] .set-field-key')?.textContent).toBe('server.log_level')
  })

  it('embeds RuntimeConfigTab under the advanced category and links voice params inside /settings', async () => {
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
              id: 'economy_connectors',
              title: 'Voice & Integrations',
              field_count: 1,
              fields: [SAMPLE_SCHEMA.categories[0]!.fields[0]!],
            }],
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    resetRouterForTests('/settings?section=voice')
    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${navigate} onInspect=${vi.fn()} />`, { container })
    const paramsLink = await vi.waitFor(() => {
      const el = [...container.querySelectorAll<HTMLAnchorElement>('a')].find((a) => a.textContent?.includes('실시간 파라미터'))
      expect(el).toBeDefined()
      return el!
    })
    expect(paramsLink.getAttribute('href')).toBe('#/settings?section=params')

    // Navigating to /settings?section=toml embeds RuntimeConfigTab.
    navigate('/settings?section=toml')
    const advPanel = await vi.waitFor(() => {
      const el = container.querySelector('[data-testid="settings-advanced-panel"]')
      expect(el).not.toBeNull()
      return el!
    })
    expect(advPanel.querySelector('h2')?.textContent).toContain('고급 · TOML / 실시간 파라미터')
    expect(container.querySelector('nav button[aria-current="page"]')?.textContent).toContain('고급 · TOML / 실시간 파라미터')
    const separator = container.querySelector('.set-nav-divider')
    expect(separator?.getAttribute('role')).toBe('separator')
    expect(separator?.hasAttribute('aria-hidden')).toBe(false)
    expect(advPanel.querySelector('[role="radiogroup"][aria-label="런타임 설정"]')).not.toBeNull()

    // Navigating to /settings?section=params selects the params pill inside RuntimeConfigTab.
    navigate('/settings?section=params')
    await vi.waitFor(() => {
      const radios = [...advPanel.querySelectorAll<HTMLButtonElement>('[role="radio"]')]
      const paramsBtn = radios.find((b) => b.textContent?.includes('실시간 파라미터'))
      expect(paramsBtn?.getAttribute('aria-checked')).toBe('true')
    })

    // Toggling inside RuntimeConfigTab stays within /settings?section=toml|params.
    const tomlBtn = [...advPanel.querySelectorAll<HTMLButtonElement>('[role="radio"]')].find((b) =>
      b.textContent?.includes('runtime.toml'),
    )!
    fireEvent.click(tomlBtn)
    await vi.waitFor(() => {
      expect(currentRoute.peek().workspace).toBe('settings')
      expect(currentRoute.peek().query.section).toBe('toml')
    })
  })

  it('mounts RuntimeConfigTab with 실시간 파라미터 active when opening /settings?section=params directly', async () => {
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

    resetRouterForTests('/settings?section=params')
    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${navigate} onInspect=${vi.fn()} />`, { container })
    const advPanel = await vi.waitFor(() => {
      const el = container.querySelector('[data-testid="settings-advanced-panel"]')
      expect(el).not.toBeNull()
      return el!
    })
    const radios = [...advPanel.querySelectorAll<HTMLButtonElement>('[role="radio"]')]
    const paramsBtn = radios.find((b) => b.textContent?.includes('실시간 파라미터'))!
    const tomlBtn = radios.find((b) => b.textContent?.includes('runtime.toml'))!
    expect(paramsBtn.getAttribute('aria-checked')).toBe('true')
    expect(tomlBtn.getAttribute('aria-checked')).toBe('false')

    fireEvent.click(tomlBtn)
    await vi.waitFor(() => {
      expect(currentRoute.peek().workspace).toBe('settings')
      expect(currentRoute.peek().query.section).toBe('toml')
      expect(tomlBtn.getAttribute('aria-checked')).toBe('true')
    })

    fireEvent.click(paramsBtn)
    await vi.waitFor(() => {
      expect(currentRoute.peek().workspace).toBe('settings')
      expect(currentRoute.peek().query.section).toBe('params')
      expect(paramsBtn.getAttribute('aria-checked')).toBe('true')
    })
  })

  it('keeps staged optional fields visible outside the open picker without duplication even when picker search misses', async () => {
    const mk = (fullKey: string, label: string, valueState: string) => ({
      ...SAMPLE_SCHEMA.categories[0]!.fields[0]!,
      table: fullKey.split('.')[0]!,
      key: fullKey.split('.')[1]!,
      full_key: fullKey,
      label,
      provenance: 'default',
      value_state: valueState,
      shipped_value: 'warn',
    })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (String(input).startsWith('/api/v1/config/schema')) {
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
                mk('server.opt_alpha', '선택 알파', 'optional_unset'),
                mk('server.opt_beta', '선택 베타', 'optional_unset'),
              ],
            }],
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    updateSettingsDrafts('runtime', (prev) => ({
      ...prev,
      'server.opt_alpha': {
        op: 'set_string',
        table: 'server',
        key: 'opt_alpha',
        full_key: 'server.opt_alpha',
        value: 'debug',
      },
    }))
    resetRouterForTests('/settings?section=general')
    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${navigate} onInspect=${vi.fn()} />`, { container })
    const optToggle = await vi.waitFor(() => {
      const el = container.querySelector<HTMLButtonElement>('[data-testid="settings-optional-toggle"]')
      expect(el).not.toBeNull()
      return el!
    })
    expect(optToggle.textContent).toContain('선택 항목 추가 (1개)')
    expect(container.querySelector('[data-testid="settings-group-optional-staged"] [data-field-key="server.opt_alpha"]')).not.toBeNull()

    fireEvent.click(optToggle)
    const optSearch = container.querySelector<HTMLInputElement>('input[aria-label="선택 항목 검색"]')!
    fireEvent.input(optSearch, { target: { value: 'beta' } })
    expect(container.querySelector('[data-testid="settings-group-optional-staged"] [data-field-key="server.opt_alpha"]')).not.toBeNull()
    expect(container.querySelectorAll('[data-field-key="server.opt_alpha"]')).toHaveLength(1)
    expect(container.querySelector('[data-testid="settings-optional-picker"] [data-field-key="server.opt_beta"]')).not.toBeNull()

    fireEvent.input(optSearch, { target: { value: '' } })
    expect(container.querySelectorAll('[data-field-key="server.opt_alpha"]')).toHaveLength(1)
    expect(container.querySelector('[data-testid="settings-optional-picker"] [data-field-key="server.opt_alpha"]')).toBeNull()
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

      resetRouterForTests('/settings?section=general')
      render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${navigate} onInspect=${vi.fn()} />`, { container })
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
})
