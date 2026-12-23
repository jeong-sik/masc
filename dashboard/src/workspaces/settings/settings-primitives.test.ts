// @vitest-environment happy-dom
import { html } from '../../lib/html'
import { fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { makeSignedInSession } from '../../test-support/auth-session'
import { RoutedScreen } from '../../test-support/routed-screen'
import { resetRouterForTests } from '../../routes/router'
import { ROUTE } from '../../routes/paths'
import { resetShellStateForTests } from '../../shell/shell-state'
import { CANONICAL_SETTINGS_CATEGORIES, SettingsWorkspace } from './index'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

// The server's schema JSON, read through the dashboard decoder.
const SCHEMA = {
  target: 'runtime',
  file_exists: true,
  file_sha256: 'sha256-primitives-test',
  categories: [
    {
      id: 'observability_ops',
      title: 'General & UI',
      field_count: 1,
      fields: [{
        table: 'server',
        key: 'port',
        full_key: 'server.port',
        label: 'Port',
        type: 'integer',
        range: { kind: 'integer', min_inclusive: null, max_inclusive: null },
        current_value: 9000,
        default_value: 8935,
        provenance: 'project',
        value_state: 'written_unlike_shipped',
        shipped_value: 8935,
        reload_scope: 'hot_reload',
        secret: false,
        writable: true,
        description: 'HTTP 포트',
      }],
    },
    {
      id: 'runtime_providers',
      title: 'Providers & Models',
      field_count: 1,
      fields: [{
        table: 'providers.openai',
        key: 'model',
        full_key: 'providers.openai.model',
        label: 'Model',
        type: 'string',
        current_value: 'gpt-5.5',
        default_value: 'gpt-5',
        provenance: 'project',
        value_state: 'written_unlike_shipped',
        shipped_value: 'gpt-5',
        reload_scope: 'next_turn',
        secret: false,
        writable: true,
        description: '기본 모델',
      }],
    },
  ],
}

describe('workspaces/settings Pattern Atlas primitives', () => {
  let container: HTMLDivElement
  let originalFetch: typeof globalThis.fetch

  beforeEach(() => {
    originalFetch = globalThis.fetch
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
    // Category pages are tested from General; the summary test opens /settings itself.
    resetRouterForTests('/settings?section=general')
    resetShellStateForTests()
    resourceCache.clearAll()
    localStorage.clear()
    container = document.createElement('div')
    document.body.appendChild(container)
    globalThis.fetch = vi.fn(async () => jsonResponse({
      schema_version: 1,
      instance_id: 'inst-1',
      generated_at_unix: 1_700_000_000,
      data: SCHEMA,
    })) as typeof fetch
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    resourceCache.clearAll()
    globalThis.fetch = originalFetch
    vi.restoreAllMocks()
  })

  it('toggles Cards <-> Table via SegmentedControl, wires aria-describedby on invalid number, and supports / slash quick-jump and the mobile selector', async () => {
    const onNavigate = vi.fn()
    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${onNavigate} onInspect=${vi.fn()} />`, { container })

    const portInput = await vi.waitFor(() => {
      const el = container.querySelector<HTMLInputElement>('[data-field-key="server.port"] input')
      expect(el).not.toBeNull()
      return el!
    })

    // Inline validation links aria-invalid + aria-describedby -> .ap-field-error
    portInput.value = ''
    fireEvent.input(portInput)
    await vi.waitFor(() => {
      expect(portInput.getAttribute('aria-invalid')).toBe('true')
      const ids = portInput.getAttribute('aria-describedby')!.split(' ')
      const descriptions = ids.map((id) => document.getElementById(id)?.textContent)
      expect(descriptions).toContain('정수를 입력하세요.')
      expect(descriptions.some((text) => text?.includes('HTTP 포트'))).toBe(true)
    })

    // Switch to dense Table view via SegmentedControl
    const tableBtn = container.querySelector<HTMLButtonElement>('[data-testid="settings-view-table"]')!
    fireEvent.click(tableBtn)
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="settings-field-table"]')).not.toBeNull()
    })

    // Type /providers in search box -> opens SlashCommandMenu and Enter jumps to providers category
    const searchInput = container.querySelector<HTMLInputElement>('input[aria-label="설정 키 검색"]')!
    searchInput.value = '/prov'
    fireEvent.input(searchInput)
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="settings-slash-menu"]')).not.toBeNull()
    })
    fireEvent.keyDown(searchInput, { key: 'Enter' })
    await vi.waitFor(() => {
      expect(container.querySelector('[data-field-key="providers.openai.model"]')).not.toBeNull()
    })

    // The mobile selector reaches each schema category and the host inventory.
    onNavigate.mockClear()
    const picker = container.querySelector<HTMLSelectElement>('[data-testid="settings-mobile-nav"]')!
    expect(picker.value).toBe('providers')
    for (const option of [...picker.options]) fireEvent.change(picker, { target: { value: option.value } })
    for (const { id } of CANONICAL_SETTINGS_CATEGORIES) {
      expect(onNavigate).toHaveBeenCalledWith(`${ROUTE.settings}?section=${id}`)
    }
    expect(onNavigate).toHaveBeenCalledWith(ROUTE.sharedStorage)
  })

  it('tracks the active command without triggering it on Tab, composition or modified keys', async () => {
    const onNavigate = vi.fn()
    const view = render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${onNavigate} onInspect=${vi.fn()} />`, { container })
    const search = view.getByRole('combobox', { name: '설정 키 검색' })
    search.focus()
    fireEvent.input(search, { target: { value: '/' } })
    const list = await view.findByRole('listbox')
    const options = list.querySelectorAll<HTMLElement>('[role="option"]')
    const active = () => document.getElementById(search.getAttribute('aria-activedescendant')!)
    expect(active()).toBe(options[0])
    expect([...options].every((node) => node.tabIndex === -1)).toBe(true)
    fireEvent.keyDown(search, { key: 'ArrowUp' })
    expect(active()).toBe(options[options.length - 1])
    fireEvent.keyDown(search, { key: 'ArrowDown' })
    expect(active()).toBe(options[0])
    expect(fireEvent.keyDown(search, { key: 'ArrowDown', altKey: true })).toBe(true)
    expect(fireEvent.keyDown(search, { key: 'Enter', isComposing: true })).toBe(true)
    expect(fireEvent.keyDown(search, { key: 'Enter', metaKey: true })).toBe(true)
    expect(fireEvent.keyDown(search, { key: 'Tab', shiftKey: true })).toBe(true)
    expect(fireEvent.keyDown(search, { key: 'Tab' })).toBe(true)
    expect(onNavigate).not.toHaveBeenCalled()
    fireEvent.keyDown(search, { key: 'Escape' })
    expect(search.hasAttribute('aria-controls')).toBe(false)
    expect(search.hasAttribute('aria-activedescendant')).toBe(false)
    fireEvent.keyDown(search, { key: 'ArrowDown' })
    expect(active()?.getAttribute('aria-selected')).toBe('true')
    fireEvent.blur(search)
    expect(view.queryByRole('listbox')).toBeNull()
  })

  it('reaches a hidden invalid field in table view, and returns to the control on revert', async () => {
    const onNavigate = vi.fn()
    const view = render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${onNavigate} onInspect=${vi.fn()} />`, { container })
    const port = await view.findByRole('spinbutton', { name: /Port.*server\.port/ }) as HTMLInputElement
    expect(port.labels?.[0]?.control).toBe(port)
    fireEvent.input(port, { target: { value: '' } })
    fireEvent.click(view.getByTestId('settings-view-table'))
    const category = view.getByTestId('settings-mobile-nav')
    fireEvent.change(category, { target: { value: 'providers' } })
    expect(view.queryByRole('spinbutton', { name: /server\.port/ })).toBeNull()
    fireEvent.click(view.getByRole('button', { name: /server\.port.*수정/ }))
    const restored = await view.findByRole('spinbutton', { name: /Port.*server\.port/ })
    expect(restored.getAttribute('aria-invalid')).toBe('true')
    expect(document.activeElement).toBe(restored)
    expect((category as HTMLSelectElement).value).toBe('')
    const revert = container.querySelector<HTMLButtonElement>('.set-field-btn--revert')!
    revert.focus()
    fireEvent.click(revert)
    expect(document.activeElement).toBe(restored)
    expect(restored.hasAttribute('aria-invalid')).toBe(false)
  })

  it('uses valid combobox ARIA wiring and previews the latest staged value via /diff after re-editing the same field', async () => {
    const patchBodies: Record<string, unknown>[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.startsWith('/api/v1/config/schema')) {
        return jsonResponse({
          schema_version: 1,
          instance_id: 'inst-1',
          generated_at_unix: 1_700_000_000,
          data: SCHEMA,
        })
      }
      if (url === '/api/v1/config/patch' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        patchBodies.push(body)
        return jsonResponse({
          schema_version: 1,
          instance_id: 'inst-1',
          generated_at_unix: 1_700_000_005,
          data: {
            applied: false,
            dry_run: true,
            target: 'runtime',
            changed: true,
            before_sha256: SCHEMA.file_sha256,
            new_sha256: 'sha256-after',
            snapshot_id: null,
            reload_scope: 'hot_reload',
            unified_diff: '+port = 9002\n',
            diff_hunks: [],
            validation_warnings: [],
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })

    const portInput = await vi.waitFor(() => {
      const el = container.querySelector<HTMLInputElement>('[data-field-key="server.port"] input')
      expect(el).not.toBeNull()
      return el!
    })

    // Edit once (stagedCount = 1), then edit same field again (stagedCount still 1)
    portInput.value = '9001'
    portInput.dispatchEvent(new Event('input', { bubbles: true }))
    await vi.waitFor(() => expect(portInput.value).toBe('9001'))
    portInput.value = '9002'
    portInput.dispatchEvent(new Event('input', { bubbles: true }))
    await vi.waitFor(() => expect(portInput.value).toBe('9002'))

    // Combobox ARIA contract + /diff executes with latest staged value (9002, not stale 9001)
    const searchInput = container.querySelector<HTMLInputElement>('input[aria-label="설정 키 검색"]')!
    expect(searchInput.getAttribute('role')).toBe('combobox')
    expect(searchInput.getAttribute('aria-expanded')).toBe('false')
    searchInput.value = '/diff'
    searchInput.dispatchEvent(new Event('input', { bubbles: true }))
    const menu = await vi.waitFor(() => {
      const el = container.querySelector('[data-testid="settings-slash-menu"]')
      expect(el).not.toBeNull()
      return el!
    })
    expect(searchInput.getAttribute('aria-expanded')).toBe('true')
    expect(searchInput.getAttribute('aria-controls')).toBe(menu.id)

    searchInput.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }))
    await vi.waitFor(() => expect(patchBodies).toHaveLength(1))
    expect(patchBodies[0]?.changes).toEqual([
      { op: 'set_int', table: 'server', key: 'port', full_key: 'server.port', value: 9002 },
    ])
  })
})
