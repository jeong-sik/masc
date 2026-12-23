// @vitest-environment jsdom
import { html } from '../../lib/html'
import { render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core'
import { makeSignedInSession } from '../../test-support/auth-session'
import { SettingsImportPanel } from './settings-import-panel'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
}

const row = (item: string, name: string, standing: unknown, changes: unknown[] = [], notes: unknown[] = []) => ({
  item, name, standing, seen: name === 'runtime.toml' ? 'abc' : null, changes, notes,
})

const ROWS = [
  row('groups', 'kept.toml', { kind: 'same' }),
  row('runtime', 'runtime.toml', { kind: 'change', diff: '--- a\n+++ b\n@@ -1 +1 @@\n-old\n+new\n' }, [
    { kind: 'tables_of_this_server', tables: ['transport'] },
  ], [
    { kind: 'accounts_not_ready', accounts: [
      { provider: 'one', missing: 'environment', variable: 'ONE_KEY' }, { provider: 'two', missing: 'login' },
    ] },
  ]),
  row('keepers', 'alpha.toml', { kind: 'add' }, [], [{ kind: 'needs_group', group: 'lab' }, { kind: 'allows_every_tool' }, { kind: 'already_registered' }]),
  row('keepers', 'beta.toml', { kind: 'refused', reason: 'its group gone is neither here nor in the file' }),
  row('patches', 'line.toml', { kind: 'add' }, [{ kind: 'patch_enabled', enabled: false }]),
  row('candle_policy', 'candle.toml', { kind: 'add' }, [], [{ kind: 'starts_at_once' }]),
]

describe('Settings: what a settings file would do here', () => {
  let container: HTMLDivElement
  let originalFetch: typeof globalThis.fetch
  let sent: unknown[]
  let applied: unknown[]
  let answer: () => Response

  beforeEach(() => {
    originalFetch = globalThis.fetch
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
    container = document.createElement('div')
    document.body.appendChild(container)
    sent = []
    applied = []
    answer = () => jsonResponse({ ok: true, rows: ROWS })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (String(input) === '/api/v1/settings/transfer/apply') {
        applied.push(JSON.parse(String(init?.body)))
        return jsonResponse({
          ok: true,
          rows: [
            { item: 'runtime', name: 'runtime.toml', outcome: { kind: 'conflict' } },
            { item: 'keepers', name: 'alpha.toml', outcome: { kind: 'written' } },
          ],
        })
      }
      if (String(input) !== '/api/v1/settings/transfer/preview') return jsonResponse({ error: 'unexpected' }, 404)
      sent.push(JSON.parse(String(init?.body)))
      return answer()
    }) as typeof fetch
    render(html`<${SettingsImportPanel} />`, { container })
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    globalThis.fetch = originalFetch
    vi.restoreAllMocks()
  })

  const pick = (text: string) => {
    const input = container.querySelector<HTMLInputElement>('[data-testid="settings-import-file"]')!
    const file = new File([text], 'masc-settings.json', { type: 'application/json' })
    Object.defineProperty(input, 'files', { configurable: true, value: [file] })
    input.dispatchEvent(new Event('change', { bubbles: true }))
  }

  it('says per document what would happen, what is changed on the way, and what to look at', async () => {
    pick('{"schema_version":2}')
    await vi.waitFor(() => expect(container.querySelector('[data-testid="settings-import-plan"]')).not.toBeNull())
    expect(sent).toEqual([{ bundle: { schema_version: 2 } }])
    const standing = (name: string) =>
      [...container.querySelectorAll<HTMLElement>('[data-standing]')]
        .find((li) => li.textContent?.includes(name))
    expect(standing('alpha.toml')?.dataset.standing).toBe('add')
    expect(standing('alpha.toml')?.textContent).toContain('그룹 lab 도 같이 받아야 합니다.')
    expect(standing('beta.toml')?.textContent).toContain('its group gone is neither here nor in the file')
    expect(standing('line.toml')?.textContent).toContain('끈 채로 들어옵니다.')
    expect(standing('runtime.toml')?.textContent).toContain('transport')
    expect(standing('runtime.toml')?.textContent).toContain('one (환경 변수 ONE_KEY 없음), two (로그인 필요)')
    // A document that changes nothing is only counted.
    expect(standing('kept.toml')).toBeUndefined()
    expect(container.textContent).toContain('여기와 같은 것 1개')
  })

  it('writes what is new unless it is unticked, and what replaces something only when it is ticked', async () => {
    pick('{"schema_version":2}')
    await vi.waitFor(() => expect(container.querySelector('[data-testid="settings-import-plan"]')).not.toBeNull())
    const row = (name: string) =>
      [...container.querySelectorAll<HTMLElement>('[data-standing]')].find((li) => li.textContent?.includes(name))!
    const box = (name: string) => row(name).querySelector<HTMLInputElement>('input[type="checkbox"]')
    expect(box('alpha.toml')?.checked).toBe(true)
    expect(box('line.toml')?.checked).toBe(true)
    expect(box('runtime.toml')?.checked).toBe(false)
    // New here, but it would be running the moment it is written.
    expect(box('candle.toml')?.checked).toBe(false)
    // What cannot be written cannot be ticked.
    expect(box('beta.toml')).toBeNull()

    box('runtime.toml')!.click()
    box('line.toml')!.click()
    await vi.waitFor(() => expect(box('line.toml')?.checked).toBe(false))
    container.querySelector<HTMLButtonElement>('[data-testid="settings-import-apply"]')!.click()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="settings-import-again"]')).not.toBeNull())
    expect(applied).toEqual([{
      bundle: { schema_version: 2 },
      selected: [
        { item: 'runtime', name: 'runtime.toml', seen: 'abc' },
        { item: 'keepers', name: 'alpha.toml', seen: null },
      ],
    }])
    expect(row('runtime.toml').querySelector('[data-outcome="conflict"]')).not.toBeNull()
    expect(row('alpha.toml').querySelector('[data-outcome="written"]')).not.toBeNull()

    // The same file is compared again without picking it again.
    container.querySelector<HTMLButtonElement>('[data-testid="settings-import-again"]')!.click()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="settings-import-apply"]')).not.toBeNull())
    expect(sent).toHaveLength(2)
  })

  it('does not send a file that is not JSON', async () => {
    pick('[keeper]')
    await vi.waitFor(() => expect(container.querySelector('[role="alert"]')).not.toBeNull())
    expect(sent).toEqual([])
  })

  it('shows why the server refused the file', async () => {
    answer = () => jsonResponse({ ok: false, error: 'the file is of another version' }, 400)
    pick('{}')
    await vi.waitFor(() => expect(container.querySelector('[role="alert"]')).not.toBeNull())
    expect(container.querySelector('[data-testid="settings-import-plan"]')).toBeNull()
  })
})
