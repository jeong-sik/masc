// @vitest-environment jsdom
import { html } from '../../lib/html'
import { fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core'
import { makeSignedInSession } from '../../test-support/auth-session'
import { SettingsSecretsExport, SettingsSecretsImport } from './settings-secrets-panel'

const PASSPHRASE = 'correct horse battery'
const FILE = { kind: 'masc.settings_secrets', schema_version: 1, salt: '', nonce: '', sealed: '' }

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
}

describe('Settings: the secrets of a move', () => {
  let container: HTMLDivElement
  let originalFetch: typeof globalThis.fetch
  let sent: { path: string; body: unknown }[]
  let answers: Record<string, Response>

  const find = <T extends Element>(testId: string) => container.querySelector<T>(`[data-testid="${testId}"]`)
  const type = (testId: string, value: string) => fireEvent.input(find<HTMLInputElement>(testId)!, { target: { value } })

  beforeEach(() => {
    originalFetch = globalThis.fetch
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
    container = document.createElement('div')
    document.body.appendChild(container)
    sent = []
    answers = {}
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const path = String(input).replace('/api/v1/settings/transfer/secrets/', '')
      sent.push({ path, body: JSON.parse(String(init?.body)) })
      return answers[path] ?? jsonResponse({ error: 'unexpected' }, 404)
    }) as typeof fetch
  })

  afterEach(() => {
    globalThis.fetch = originalFetch
    resetAuthStateForTests()
    container.remove()
  })

  it('seals what is ticked once the passphrase is typed the same twice', async () => {
    answers.export = jsonResponse({
      ok: true, file: FILE, names: ['alpha: TOKEN'], left_out: [{ name: 'gone', reason: 'it belongs to no Keeper' }],
    })
    render(html`<${SettingsSecretsExport} />`, { container })
    const seal = () => find<HTMLButtonElement>('settings-secrets-seal')
    type('settings-secrets-passphrase', PASSPHRASE)
    type('settings-secrets-passphrase-again', 'something else')
    await vi.waitFor(() => expect(container.textContent).toContain('두 암호가 다릅니다.'))
    expect(seal()?.disabled).toBe(true)
    type('settings-secrets-passphrase-again', PASSPHRASE)
    await vi.waitFor(() => expect(seal()?.disabled).toBe(false))
    seal()!.click()
    await vi.waitFor(() => expect(find('settings-secrets-download')).not.toBeNull())
    // Two servers with one connector token both answer, so tokens are asked for.
    expect(sent).toEqual([{ path: 'export', body: { groups: ['keeper_values', 'provider_keys'], passphrase: PASSPHRASE } }])
    expect(container.textContent).toContain('gone')
    // The file was made with the first passphrase, so typing another drops it.
    type('settings-secrets-passphrase', `${PASSPHRASE}!`)
    await vi.waitFor(() => expect(find('settings-secrets-download')).toBeNull())
  })

  it('writes what is new here and leaves a connector token for the operator to tick', async () => {
    const preview = () => jsonResponse({
      ok: true,
      rows: [
        { group: 'keeper_values', name: 'alpha: TOKEN', standing: { kind: 'add' } },
        { group: 'keeper_values', name: 'alpha: KEPT', standing: { kind: 'refused', reason: 'another value is here' } },
        { group: 'connector_tokens', name: 'discord', standing: { kind: 'add' } },
        { group: 'keeper_values', name: 'alpha: refs.toml', standing: { kind: 'add' }, restart_required: true },
      ],
    })
    answers.preview = preview()
    answers.apply = jsonResponse({ ok: true, rows: [{ name: 'alpha: TOKEN', outcome: { kind: 'written' } }] })
    render(html`<${SettingsSecretsImport} />`, { container })
    const input = find<HTMLInputElement>('settings-secrets-file')!
    Object.defineProperty(input, 'files', { value: [new File([JSON.stringify(FILE)], 'secrets.json')] })
    input.dispatchEvent(new Event('change', { bubbles: true }))
    await vi.waitFor(() => expect(find('settings-secrets-open')).not.toBeNull())
    type('settings-secrets-open-passphrase', PASSPHRASE)
    await vi.waitFor(() => expect(find<HTMLButtonElement>('settings-secrets-open')?.disabled).toBe(false))
    find<HTMLButtonElement>('settings-secrets-open')!.click()
    await vi.waitFor(() => expect(find('settings-secrets-apply')).not.toBeNull())
    const box = (name: string) =>
      [...container.querySelectorAll('[data-standing]')]
        .find((li) => li.textContent?.includes(name))
        ?.querySelector<HTMLInputElement>('input') ?? null
    expect(box('alpha: TOKEN')?.checked).toBe(true)
    expect(box('alpha: KEPT')).toBeNull()
    expect(box('discord')?.checked).toBe(false)
    expect(box('alpha: refs.toml')?.checked).toBe(false)
    expect(container.textContent).toContain('서버를 다시 시작할 때까지')
    // The save sends the passphrase that is typed, so another one drops the preview.
    type('settings-secrets-open-passphrase', `${PASSPHRASE}!`)
    await vi.waitFor(() => expect(find('settings-secrets-apply')).toBeNull())
    answers.preview = preview()
    type('settings-secrets-open-passphrase', PASSPHRASE)
    await vi.waitFor(() => expect(find<HTMLInputElement>('settings-secrets-open-passphrase')?.value).toBe(PASSPHRASE))
    find<HTMLButtonElement>('settings-secrets-open')!.click()
    await vi.waitFor(() => expect(find('settings-secrets-apply')).not.toBeNull())
    find<HTMLButtonElement>('settings-secrets-apply')!.click()
    await vi.waitFor(() => expect(container.querySelector('[data-outcome="written"]')).not.toBeNull())
    expect(sent.at(-1)).toEqual({ path: 'apply', body: { file: FILE, passphrase: PASSPHRASE, selected: ['alpha: TOKEN'] } })
  })
})
