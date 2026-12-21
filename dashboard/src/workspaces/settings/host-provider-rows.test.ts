// @vitest-environment jsdom
import { cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { accountUnreadCauseLabel } from '../runtime/quota-rest-groups'
import { ACCOUNT_UNREAD_CAUSES, type SetupAccountEmail, type SetupIntegration, type SetupIntegrationOrigin } from '../runtime/types'
import { addsAccount, takesCliLogin } from './host-account-addition'
import { accountLine, HostProviderRows } from './host-provider-rows'

describe('accountLine', () => {
  it('joins the email and the plan labels the client reported', () => {
    expect(accountLine({ integration_id: 'codex_a', state: 'read', email: 'a@example.com', plan: ['promax'] }))
      .toBe('a@example.com · promax')
  })
  it('shows only the email when the client reports no plan', () => {
    expect(accountLine({ integration_id: 'agy', state: 'read', email: 'g@example.com', plan: [] }))
      .toBe('g@example.com')
  })
  it('shows the email when the inventory omits the plan field', () => {
    expect(accountLine({ integration_id: 'codex_a', state: 'read', email: 'a@example.com' }))
      .toBe('a@example.com')
  })
  it('names the cause in words when the login file was not read', () => {
    expect(accountLine({ integration_id: 'claude', state: 'not_read', cause: 'environment_credential' }))
      .toBe('계정 미확인 (다른 자격 증명으로 실행)')
  })
  it('gives every unread cause its own words, never the wire spelling', () => {
    const labels = ACCOUNT_UNREAD_CAUSES.map(accountUnreadCauseLabel)
    expect(new Set(labels).size).toBe(ACCOUNT_UNREAD_CAUSES.length)
    for (const label of labels) expect(label).not.toMatch(/[a-z_]/)
  })
  it('draws nothing for a provider with no account row', () => {
    expect(accountLine(undefined)).toBeNull()
  })
})

const provider = (
  id: string,
  origin: SetupIntegrationOrigin,
  extra: Partial<SetupIntegration> = {},
): SetupIntegration => ({
  id,
  display_name: id.toUpperCase(),
  protocol: 'openai-compatible-http',
  origin,
  host_login: 'UNAVAILABLE',
  setup_support: origin === 'runtime_config' ? 'existing_binding' : 'new_connection',
  credential_kind: origin === 'runtime_config' ? 'env' : null,
  configured_runtime_ids: origin === 'runtime_config' ? ['a.one', 'a.two'] : [],
  api_key_writable: origin === 'runtime_config',
  http_catalog_models_available:
    (extra.enabled ?? true)
    && id !== 'ollama'
    && (origin === 'agent_core_catalog' || (extra.api_key_writable ?? origin === 'runtime_config')),
  ...extra,
})

it('uses the host action when the same protocol has different account stores', () => {
  const row = provider('private', 'runtime_config', { protocol: 'acp', api_key_writable: false })
  expect(takesCliLogin(row)).toBe(false)
  expect(takesCliLogin({ ...row, host_login: 'SIGN_IN' })).toBe(true)
  expect(addsAccount({ ...row, host_login: 'SIGN_IN' })).toBe(false)
  expect(takesCliLogin({ ...row, host_login: '%future added value' })).toBe(false)
  const launcher = provider('client.codex', 'masc_integration', { host_login: 'ADD_ACCOUNT', protocol: null })
  expect(addsAccount(launcher)).toBe(true)
  expect(takesCliLogin(launcher)).toBe(true)
})

const ROWS: readonly SetupIntegration[] = [
  provider('zai', 'runtime_config'),
  provider('ollama', 'runtime_config', { enabled: false }),
  provider('idle', 'runtime_config', { configured_runtime_ids: [], protocol: 'claude-code', host_login: 'SIGN_IN', api_key_writable: false }),
  provider('mistral', 'agent_core_catalog'),
  provider('codex', 'masc_integration', { protocol: 'codex-app-server', host_login: 'ADD_ACCOUNT', api_key_writable: false }),
]

const ACCOUNTS: ReadonlyMap<string, SetupAccountEmail> = new Map([
  ['zai', { integration_id: 'zai', state: 'read', email: 'z@example.com', plan: ['pro'] }],
])

const draw = (accounts: ReadonlyMap<string, SetupAccountEmail> = new Map()) => render(html`
  <${HostProviderRows} integrations=${ROWS} accountEmails=${accounts} saving=${false} addingAccount=${false}
    onKey=${vi.fn()} onLogin=${vi.fn()} onNavigate=${vi.fn()} />
`)

const summaryOf = (row: HTMLElement) => row.querySelector('summary')!.textContent ?? ''
const search = (view: ReturnType<typeof draw>, text: string) =>
  fireEvent.input(view.getByRole('searchbox', { name: '제공자 찾기' }), { target: { value: text } })

describe('HostProviderRows', () => {
  afterEach(cleanup)

  it('lists the providers runtime.toml declares, one line each, and folds the ones it could add', () => {
    const view = draw()
    const declared = view.getByTestId('host-provider-declared')
    expect(declared.getAttribute('aria-labelledby')).toBe(declared.querySelector('h4')!.id)
    expect(declared.querySelector('h4')!.textContent?.trim()).toBe('runtime.toml 에 선언된 제공자 3개 · 비활성 1개')
    expect(declared.querySelectorAll('[data-testid="host-provider-row"]')).toHaveLength(3)
    const fold = view.getByTestId('host-provider-available') as HTMLDetailsElement
    expect(fold.open).toBe(false)
    expect(fold.querySelector('summary')!.textContent).toContain('더 연결할 수 있는 제공자 2개')
    expect(fold.querySelectorAll('[data-testid="host-provider-row"]')).toHaveLength(2)
  })

  it('says how many runtimes use a provider, says nothing for none, and marks only the one that is off', () => {
    const view = draw()
    const [zai, ollama, idle] = view.getAllByTestId('host-provider-row')
    expect(summaryOf(zai!)).toContain('런타임 2개')
    expect(summaryOf(zai!)).not.toContain('비활성')
    expect(summaryOf(ollama!)).toContain('비활성')
    expect(summaryOf(idle!)).not.toContain('런타임')
  })

  it('puts the account on the line and in full inside it', () => {
    const view = draw(ACCOUNTS)
    const zai = view.getAllByTestId('host-provider-row')[0]!
    expect(zai.querySelector('summary .set-provider-account')?.textContent).toBe('z@example.com · pro')
    expect(zai.querySelector('[data-testid="provider-account-line"]')?.textContent).toBe('z@example.com · pro')
    expect(view.getAllByTestId('provider-account-line')).toHaveLength(1)
  })

  it('keeps the actions and the id in the opened part, and shows API key vs CLI actions by capability', () => {
    const view = draw()
    const rows = view.getAllByTestId('host-provider-row')
    for (const row of rows) {
      expect(row.querySelector('summary button')).toBeNull()
      const body = row.querySelector('[data-testid="host-provider-body"]')!
      expect(body.querySelector('.set-provider-identity')?.textContent).toContain(' · ')
      expect(body.querySelectorAll('button').length).toBeGreaterThanOrEqual(2)
    }
    const keyButtons = view.getAllByRole('button', { name: /^API 키 · / }).map((b) => b.getAttribute('aria-label'))
    expect(keyButtons).toEqual(['API 키 · ZAI (zai)', 'API 키 · OLLAMA (ollama)'])
    const addModelButtons = view.getAllByRole('button', { name: /^모델 추가 · / }).map((b) => b.getAttribute('aria-label'))
    expect(addModelButtons).toEqual(['모델 추가 · ZAI (zai)'])
    expect(view.getByTestId('host-api-key-connect-mistral').textContent?.trim()).toBe('API 키로 연결')
    expect(view.queryByTestId('host-cli-oauth-mistral')).toBeNull()
    expect(view.getByTestId('host-cli-oauth-idle').textContent?.trim()).toBe('CLI OAuth')
    expect(view.getByTestId('host-cli-oauth-codex').textContent?.trim()).toBe('계정 추가')
  })

  it('narrows both lists by name or id and shows the undeclared matches outside the fold', () => {
    const view = draw()
    search(view, 'MIS')
    expect(view.getByTestId('host-provider-declared').querySelector('h4')!.textContent?.trim()).toBe('runtime.toml 에 선언된 제공자 0/3개')
    expect(view.getByTestId('host-provider-declared').textContent).toContain('찾는 제공자가 없습니다.')
    expect(view.queryByTestId('host-provider-available')).toBeNull()
    const found = view.getByTestId('host-provider-available-found')
    expect(found.textContent).toContain('더 연결할 수 있는 제공자 1/2개')
    expect(found.querySelectorAll('[data-testid="host-provider-row"]')).toHaveLength(1)
    search(view, 'olla')
    expect(view.getByTestId('host-provider-declared').querySelector('h4')!.textContent?.trim()).toBe('runtime.toml 에 선언된 제공자 1/3개 · 비활성 1개')
    search(view, '')
    expect((view.getByTestId('host-provider-available') as HTMLDetailsElement).open).toBe(false)
  })

  it('keeps the fold the way the user left it across a search', () => {
    const view = draw()
    const fold = view.getByTestId('host-provider-available') as HTMLDetailsElement
    fold.open = true
    fireEvent(fold, new Event('toggle'))
    search(view, 'codex')
    search(view, '')
    expect((view.getByTestId('host-provider-available') as HTMLDetailsElement).open).toBe(true)
  })
})
