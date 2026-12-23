// @vitest-environment jsdom
import { html } from '../../lib/html'
import { render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core'
import { makeSignedInSession } from '../../test-support/auth-session'
import { SETTINGS_ITEMS } from '../../api/settings-transfer'
import { SettingsExportPanel } from './settings-export-panel'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
}

const TICKED = ['groups', 'keepers', 'patches']

const itemRow = (item: string) => ({
  item,
  selected_by_default: TICKED.includes(item),
  round: item === 'schedules' ? 'after_keepers_start' : 'first',
  documents: item === 'patches' ? null : 3,
  error: item === 'patches' ? 'patches broken.toml does not read' : null,
})

const bundle = {
  schema_version: 2,
  origin: { masc_version: '1.0.0', base_path: '/a', config_root: '/a/.masc/config' },
  items: [],
  left_out: [{ path: 'keepers/someone.toml', reason: 'persons_own' }],
}

describe('Settings: the file that moves settings to another server', () => {
  let container: HTMLDivElement
  let originalFetch: typeof globalThis.fetch
  let exported: unknown[]
  let answer: () => Response

  beforeEach(() => {
    originalFetch = globalThis.fetch
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
    container = document.createElement('div')
    document.body.appendChild(container)
    exported = []
    answer = () => jsonResponse({
      ok: true,
      bundle,
      secret_places: [{ kind: 'provider_inline_key', provider: 'fixture' }],
      lock_warnings: [],
    })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (String(input) === '/api/v1/settings/transfer/items') {
        return jsonResponse({ ok: true, items: SETTINGS_ITEMS.map(itemRow) })
      }
      if (String(input) === '/api/v1/settings/transfer/export') {
        exported.push(JSON.parse(String(init?.body)))
        return answer()
      }
      return jsonResponse({ error: 'unexpected' }, 404)
    }) as typeof fetch
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    globalThis.fetch = originalFetch
    vi.restoreAllMocks()
  })

  const box = (item: string) => container.querySelector<HTMLInputElement>(`input[data-item="${item}"]`)!
  const make = () => container.querySelector<HTMLButtonElement>('[data-testid="settings-export-make"]')!

  const open = async () => {
    render(html`<${SettingsExportPanel} />`, { container })
    await vi.waitFor(() => expect(box('groups')).not.toBeNull())
  }

  it('starts from the ticked items, sends the choice, and names secrets before the download', async () => {
    await open()
    expect(box('groups').checked).toBe(true)
    expect(box('schedules').checked).toBe(false)
    // An item that does not read cannot go, and says why.
    expect(box('patches').checked).toBe(false)
    expect(box('patches').disabled).toBe(true)
    expect(container.textContent).toContain('patches broken.toml does not read')

    box('groups').click()
    box('schedules').click()
    await vi.waitFor(() => expect(box('schedules').checked).toBe(true))
    make().click()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="settings-export-made"]')).not.toBeNull())
    expect(exported).toEqual([{ items: ['keepers', 'schedules'] }])
    expect(container.textContent).toContain('runtime.toml 의 fixture 키')
    expect(container.textContent).toContain('keepers/someone.toml')

    // Another choice makes the finished file old.
    box('groups').click()
    await vi.waitFor(() => expect(make()).not.toBeNull())
    expect(container.querySelector('[data-testid="settings-export-made"]')).toBeNull()
  })

  it('shows why the server refused the file', async () => {
    answer = () => jsonResponse({ ok: false, error: 'keepers broken.toml does not read' }, 422)
    await open()
    make().click()
    await vi.waitFor(() => expect(container.querySelector('[role="alert"]')).not.toBeNull())
    expect(container.querySelector('[data-testid="settings-export-download"]')).toBeNull()
    expect(make().disabled).toBe(false)
  })
})
