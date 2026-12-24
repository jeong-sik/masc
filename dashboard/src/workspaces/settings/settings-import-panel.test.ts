// @vitest-environment jsdom
import { html } from '../../lib/html'
import { fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core'
import { makeSignedInSession } from '../../test-support/auth-session'
import { SettingsImportPanel } from './settings-import-panel'

const PASSPHRASE = 'correct horse battery'
const SETTINGS = { schema_version: 2 }
const SECRETS = { kind: 'masc.settings_secrets', schema_version: 1, sealed: 'fixture' }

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
    { kind: 'settings_left_out', settings: ['bootstrap.gone_sec', 'dashboard.gone_too'] },
  ], [
    { kind: 'accounts_not_ready', accounts: [
      { provider: 'one', missing: 'environment', variable: 'ONE_KEY' }, { provider: 'two', missing: 'login' },
      { provider: 'three', missing: 'key_file' }, { provider: 'four', missing: 'key_file' },
    ] },
  ]),
  row('keepers', 'alpha.toml', { kind: 'add' }),
  row('keepers', 'beta.toml', { kind: 'refused', reason: 'its group gone is neither here nor in the file' }),
  row('patches', 'line.toml', { kind: 'add' }),
]

const SECRET_ROWS = [
  { group: 'keeper_values', name: 'alpha: TOKEN', standing: { kind: 'add' }, restart_required: false },
  { group: 'keeper_values', name: 'alpha: KEPT', standing: { kind: 'refused', reason: 'another value is here, and it stays' }, restart_required: false },
  { group: 'keeper_values', name: 'alpha: refs.toml', standing: { kind: 'add' }, restart_required: true },
  { group: 'provider_keys', name: 'provider three', standing: { kind: 'add' }, restart_required: false },
  { group: 'connector_tokens', name: 'discord', standing: { kind: 'add' }, restart_required: true },
]

describe('Settings: opening the file of another server', () => {
  let container: HTMLDivElement
  let originalFetch: typeof globalThis.fetch
  let sent: { path: string; body: unknown }[]
  let answers: Record<string, () => Response>

  const find = <T extends Element>(testId: string) => container.querySelector<T>(`[data-testid="${testId}"]`)
  const press = (testId: string) => find<HTMLButtonElement>(testId)!.click()
  const paths = () => sent.map(({ path }) => path)
  const line = (name: string) =>
    [...container.querySelectorAll<HTMLElement>('[data-standing]')].find((li) => li.textContent?.includes(name))!
  const box = (name: string) => line(name).querySelector<HTMLInputElement>('input[type="checkbox"]')

  beforeEach(() => {
    originalFetch = globalThis.fetch
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
    container = document.createElement('div')
    document.body.appendChild(container)
    sent = []
    answers = {
      preview: () => jsonResponse({ ok: true, rows: ROWS }),
      apply: () => jsonResponse({
        ok: true,
        rows: [
          { item: 'runtime', name: 'runtime.toml', outcome: { kind: 'conflict' } },
          { item: 'keepers', name: 'alpha.toml', outcome: { kind: 'written' } },
        ],
      }),
      'secrets/preview': () => jsonResponse({ ok: true, rows: SECRET_ROWS }),
      'secrets/apply': () => jsonResponse({ ok: true, rows: ['alpha: TOKEN', 'discord'].map((name) => ({ name, outcome: { kind: 'written' } })) }),
    }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const path = String(input).replace('/api/v1/settings/transfer/', '')
      sent.push({ path, body: JSON.parse(String(init?.body)) })
      return answers[path]?.() ?? jsonResponse({ error: 'unexpected' }, 404)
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
    const input = find<HTMLInputElement>('settings-import-file')!
    Object.defineProperty(input, 'files', { configurable: true, value: [new File([text], 'masc-settings.json')] })
    input.dispatchEvent(new Event('change', { bubbles: true }))
  }

  const compared = () => vi.waitFor(() => expect(find('settings-import-plan')).not.toBeNull())

  it('ticks everything that can go in, and saves the secrets and then the settings with one press', async () => {
    pick(JSON.stringify({ settings: SETTINGS, secrets: SECRETS }))
    await vi.waitFor(() => expect(find('settings-import-open')).not.toBeNull())
    fireEvent.input(find('settings-import-passphrase')!, { target: { value: PASSPHRASE } })
    await vi.waitFor(() => expect(find('settings-import-open')?.textContent).toContain('열기'))
    press('settings-import-open')
    await compared()
    expect(sent).toEqual([
      { path: 'preview', body: { bundle: SETTINGS } },
      { path: 'secrets/preview', body: { file: SECRETS, passphrase: PASSPHRASE } },
    ])
    for (const name of ['runtime.toml', 'alpha.toml', 'line.toml', 'alpha: TOKEN', 'provider three', 'discord']) {
      expect(box(name)?.checked, name).toBe(true)
    }
    // What cannot be saved has no box and says why.
    expect(box('beta.toml')).toBeNull()
    expect(line('beta.toml').textContent).toContain('its group gone is neither here nor in the file')
    expect(box('alpha: KEPT')).toBeNull()
    expect(line('runtime.toml').textContent).toContain('transport')
    expect(line('runtime.toml').textContent).toContain('이 서버에 없는 설정은 빠집니다: bootstrap.gone_sec, dashboard.gone_too')
    // The key of the third account is in the same file. The fourth has none there.
    expect(line('runtime.toml').textContent).toContain('one (환경 변수 ONE_KEY 없음), two (로그인 필요), four (키 파일 없음)')
    expect(line('runtime.toml').textContent).not.toContain('three')
    box('provider three')!.click()
    await vi.waitFor(() => expect(line('runtime.toml').textContent).toContain('three (키 파일 없음), four'))
    box('provider three')!.click()
    await vi.waitFor(() => expect(line('runtime.toml').textContent).not.toContain('three'))
    expect(line('discord').textContent).toContain('서버를 다시 켜면 쓰입니다.')
    expect(line('alpha: refs.toml').textContent).toContain('이 범위의 Keeper 명령이 실패할 수 있습니다.')
    expect(find('settings-import-both-run')?.textContent).toContain('옛 서버를 끄거나')

    box('alpha: refs.toml')!.click()
    box('line.toml')!.click()
    await vi.waitFor(() => expect(box('line.toml')?.checked).toBe(false))
    press('settings-import-apply')
    await vi.waitFor(() => expect(find('settings-import-saved')).not.toBeNull())
    expect(sent.slice(2)).toEqual([
      {
        path: 'secrets/apply',
        body: { file: SECRETS, passphrase: PASSPHRASE, selected: ['alpha: TOKEN', 'provider three', 'discord'] },
      },
      {
        path: 'apply',
        body: {
          bundle: SETTINGS,
          selected: [
            { item: 'runtime', name: 'runtime.toml', seen: 'abc' },
            { item: 'keepers', name: 'alpha.toml', seen: null },
          ],
        },
      },
    ])
    expect(find('settings-import-saved')?.textContent).toContain('3개를 저장했습니다.')
    expect(find('settings-import-saved')?.textContent).toContain('1개는 저장하지 못했거나')
    expect(find('settings-import-saved')?.textContent).toContain('새로 가져온 Keeper 는 켜야 움직입니다.')
    expect(find('settings-import-saved')?.textContent).toContain('서버를 다시 켜면 쓰이는 것: discord')
    expect(line('runtime.toml').querySelector('[data-outcome="conflict"]')).not.toBeNull()
    expect(line('alpha.toml').querySelector('[data-outcome="written"]')).not.toBeNull()
    expect(line('alpha: TOKEN').querySelector('[data-outcome="written"]')).not.toBeNull()

    // The same file is compared again without picking it again.
    press('settings-import-again')
    await vi.waitFor(() => expect(find('settings-import-apply')).not.toBeNull())
    expect(paths().slice(4)).toEqual(['preview', 'secrets/preview'])
    // What was left out stays out.
    expect(box('line.toml')?.checked).toBe(false)
    expect(box('alpha.toml')?.checked).toBe(true)
  })

  it('opens the settings without the secrets when no passphrase is typed', async () => {
    pick(JSON.stringify({ settings: SETTINGS, secrets: SECRETS }))
    await vi.waitFor(() => expect(find('settings-import-open')?.textContent).toContain('비밀값 없이 열기'))
    press('settings-import-open')
    await compared()
    expect(paths()).toEqual(['preview'])
    expect(line('runtime.toml').textContent).toContain('three (키 파일 없음)')
  })

  it('opens a file that holds no secret at once', async () => {
    pick(JSON.stringify({ settings: SETTINGS }))
    await compared()
    expect(paths()).toEqual(['preview'])
  })

  it('does not save the settings when no answer came for the secrets', async () => {
    answers['secrets/apply'] = () => jsonResponse({ ok: false, error: 'the disk is full' }, 500)
    pick(JSON.stringify({ settings: SETTINGS, secrets: SECRETS }))
    await vi.waitFor(() => expect(find('settings-import-open')).not.toBeNull())
    fireEvent.input(find('settings-import-passphrase')!, { target: { value: PASSPHRASE } })
    await vi.waitFor(() => expect(find('settings-import-open')?.textContent).not.toContain('없이'))
    press('settings-import-open')
    await compared()
    press('settings-import-apply')
    await vi.waitFor(() => expect(container.querySelector('[role="alert"]')).not.toBeNull())
    expect(paths()).not.toContain('apply')
    expect(container.querySelector('[role="alert"]')?.textContent).toContain('설정은 저장하지 않았습니다.')
  })

  it.each([
    ['settings', JSON.stringify({ schema_version: 1, items: [] })],
    ['secrets', JSON.stringify(SECRETS)],
  ])('says that a file of only %s is from an earlier version', async (_part, text) => {
    pick(text)
    await vi.waitFor(() => expect(container.querySelector('[role="alert"]')?.textContent).toContain('이전 버전에서 만든 파일입니다.'))
    expect(sent).toEqual([])
  })

  it.each([['[keeper]'], ['{}'], ['[]']])('does not send %s', async (text) => {
    pick(text)
    await vi.waitFor(() => expect(container.querySelector('[role="alert"]')).not.toBeNull())
    expect(sent).toEqual([])
  })

  it('lets a wrong passphrase be typed again', async () => {
    answers['secrets/preview'] = () => jsonResponse({ ok: false, error: 'the passphrase is wrong' }, 400)
    pick(JSON.stringify({ settings: SETTINGS, secrets: SECRETS }))
    await vi.waitFor(() => expect(find('settings-import-open')).not.toBeNull())
    fireEvent.input(find('settings-import-passphrase')!, { target: { value: PASSPHRASE } })
    await vi.waitFor(() => expect(find('settings-import-open')?.textContent).not.toContain('없이'))
    press('settings-import-open')
    await vi.waitFor(() => expect(container.querySelector('[role="alert"]')).not.toBeNull())
    expect(find('settings-import-plan')).toBeNull()
    expect(find('settings-import-open')).not.toBeNull()
  })
})
