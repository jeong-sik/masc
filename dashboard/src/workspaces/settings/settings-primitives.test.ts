// @vitest-environment happy-dom
import { html } from '../../lib/html'
import { fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { makeSignedInSession } from '../../test-support/auth-session'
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
      id: 'general',
      title: 'General & UI',
      field_count: 1,
      fields: [{
        table: 'server',
        key: 'port',
        full_key: 'server.port',
        label: 'Port',
        type: 'integer',
        current_value: 8935,
        default_value: 8935,
        provenance: 'project',
        reload_scope: 'hot_reload',
        secret: false,
        writable: true,
        description: 'HTTP 포트',
      }],
    },
    {
      id: 'providers',
      title: 'Providers & Models',
      field_count: 1,
      fields: [{
        table: 'providers.openai',
        key: 'model',
        full_key: 'providers.openai.model',
        label: 'Model',
        type: 'string',
        current_value: 'gpt-5',
        default_value: 'gpt-5',
        provenance: 'default',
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
    resetRouterForTests('/settings')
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

  it('toggles Cards <-> Table via SegmentedControl, wires aria-describedby on invalid number, and supports / slash quick-jump + OverflowTabs', async () => {
    const onNavigate = vi.fn()
    render(html`<${SettingsWorkspace} subroute="" onNavigate=${onNavigate} onInspect=${vi.fn()} />`, { container })

    const portInput = await vi.waitFor(() => {
      const el = container.querySelector<HTMLInputElement>('input[aria-label="server.port"]')
      expect(el).not.toBeNull()
      return el!
    })

    // Inline validation links aria-invalid + aria-describedby -> .ap-field-error
    portInput.value = ''
    fireEvent.input(portInput)
    await vi.waitFor(() => {
      expect(portInput.getAttribute('aria-invalid')).toBe('true')
      const errId = portInput.getAttribute('aria-describedby')
      expect(errId).toBeTruthy()
      expect(container.querySelector(`#${errId}`)?.textContent).toContain('정수')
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

    // The mobile strip reaches each schema category and the host inventory.
    onNavigate.mockClear()
    const mobileTabs = container.querySelectorAll('[data-testid="settings-mobile-nav"] [role="tab"]')
    for (const tab of mobileTabs) fireEvent.click(tab)
    for (const { id } of CANONICAL_SETTINGS_CATEGORIES) {
      expect(onNavigate).toHaveBeenCalledWith(`${ROUTE.settings}?section=${id}`)
    }
    expect(onNavigate).toHaveBeenCalledWith(ROUTE.sharedStorage)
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

    render(html`<${SettingsWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })

    const portInput = await vi.waitFor(() => {
      const el = container.querySelector<HTMLInputElement>('input[aria-label="server.port"]')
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
