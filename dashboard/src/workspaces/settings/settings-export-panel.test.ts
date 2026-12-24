// @vitest-environment jsdom
import { html } from '../../lib/html'
import { fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core'
import { makeSignedInSession } from '../../test-support/auth-session'
import { SETTINGS_ITEMS } from '../../api/settings-transfer'
import { SettingsExportPanel } from './settings-export-panel'
import { readMoveFile } from './settings-move-file'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
}

const PASSPHRASE = 'correct horse battery'
const SEALED = { kind: 'masc.settings_secrets', sealed: 'fixture' }

const itemRow = (item: string) => ({
  item,
  documents: item === 'patches' ? null : 3,
  error: item === 'patches' ? 'patches broken.toml does not read' : null,
})

const bundle = {
  schema_version: 2,
  origin: { masc_version: '1.0.0', base_path: '/a', config_root: '/a/.masc/config' },
  items: [],
  left_out: [{ path: 'keepers/someone.toml', reason: 'persons_own' }],
}

describe('Settings: the one file that moves to another server', () => {
  let container: HTMLDivElement
  let originalFetch: typeof globalThis.fetch
  let sent: { path: string; body: unknown }[]
  let answer: () => Response
  let downloaded: Blob[]

  beforeEach(() => {
    originalFetch = globalThis.fetch
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
    container = document.createElement('div')
    document.body.appendChild(container)
    sent = []
    downloaded = []
    vi.stubGlobal('URL', Object.assign(URL, {
      createObjectURL: (blob: Blob) => { downloaded.push(blob); return 'blob:fixture' },
      revokeObjectURL: () => {},
    }))
    vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(() => {})
    answer = () => jsonResponse({
      ok: true,
      bundle,
      secret_places: [{ kind: 'provider_inline_key', provider: 'fixture' }],
      lock_warnings: ['the lock was not released'],
    })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const path = String(input).replace('/api/v1/settings/transfer/', '')
      if (path === 'items') return jsonResponse({ ok: true, items: SETTINGS_ITEMS.map(itemRow) })
      sent.push({ path, body: JSON.parse(String(init?.body)) })
      if (path === 'export') return answer()
      if (path === 'secrets/export') {
        return jsonResponse({
          ok: true, file: SEALED, names: ['alpha: TOKEN'], left_out: [{ name: 'gone', reason: 'it belongs to no Keeper' }],
        })
      }
      return jsonResponse({ error: 'unexpected' }, 404)
    }) as typeof fetch
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    globalThis.fetch = originalFetch
    vi.unstubAllGlobals()
    vi.restoreAllMocks()
  })

  const box = (item: string) => container.querySelector<HTMLInputElement>(`input[data-item="${item}"]`)!
  const make = () => container.querySelector<HTMLButtonElement>('[data-testid="settings-export-make"]')!

  const type = (testId: string, value: string) =>
    fireEvent.input(container.querySelector<HTMLInputElement>(`[data-testid="${testId}"]`)!, { target: { value } })

  const open = async () => {
    render(html`<${SettingsExportPanel} />`, { container })
    await vi.waitFor(() => expect(box('groups')).not.toBeNull())
  }

  const seal = async () => {
    type('settings-export-passphrase', PASSPHRASE)
    type('settings-export-passphrase-again', PASSPHRASE)
    await vi.waitFor(() => expect(make().disabled).toBe(false))
  }

  it('starts with everything ticked and downloads settings and secrets as one file', async () => {
    await open()
    const boxes = [...container.querySelectorAll<HTMLInputElement>('input[data-item]')]
    expect(boxes.filter((input) => !input.checked).map((input) => input.dataset.item)).toEqual(['patches'])
    // An item that does not read cannot go, and says why.
    expect(box('patches').disabled).toBe(true)
    expect(container.textContent).toContain('patches broken.toml does not read')

    // Before the file is made: the passphrase does not cover the settings.
    expect(container.querySelector('[data-testid="settings-export-open-part"]')?.textContent)
      .toContain('암호는 비밀값 부분만 묶습니다. 설정 부분은')

    type('settings-export-passphrase', PASSPHRASE)
    type('settings-export-passphrase-again', 'something else')
    await vi.waitFor(() => expect(container.textContent).toContain('두 암호가 다릅니다.'))
    expect(make().disabled).toBe(true)
    await seal()
    make().click()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="settings-export-made"]')).not.toBeNull())
    expect(sent).toEqual([
      { path: 'export', body: { items: SETTINGS_ITEMS.filter((item) => item !== 'patches') } },
      {
        path: 'secrets/export',
        body: { groups: ['keeper_values', 'provider_keys', 'connector_tokens'], passphrase: PASSPHRASE },
      },
    ])
    expect(downloaded).toHaveLength(1)
    expect(readMoveFile(await downloaded[0]!.text())).toEqual({ settings: bundle, secrets: SEALED })
    const openSecrets = [...container.querySelectorAll('details')].find((one) => one.textContent?.includes('runtime.toml 의 fixture 키'))
    expect(openSecrets?.open).toBe(true)
    expect(container.textContent).toContain('the lock was not released')
    expect(container.textContent).toContain('keepers/someone.toml')
    expect(container.textContent).toContain('gone')
  })

  it('asks for no passphrase when no secret goes', async () => {
    await open()
    box('keeper_values').click()
    box('provider_keys').click()
    box('connector_tokens').click()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="settings-export-passphrase"]')).toBeNull())
    make().click()
    await vi.waitFor(() => expect(downloaded).toHaveLength(1))
    expect(sent.map(({ path }) => path)).toEqual(['export'])
    expect(readMoveFile(await downloaded[0]!.text())).toEqual({ settings: bundle, secrets: undefined })
  })

  it('shows why the server refused the file', async () => {
    answer = () => jsonResponse({ ok: false, error: 'keepers broken.toml does not read' }, 422)
    await open()
    await seal()
    make().click()
    await vi.waitFor(() => expect(container.querySelector('[role="alert"]')).not.toBeNull())
    expect(downloaded).toEqual([])
    expect(make().disabled).toBe(false)
  })
})
