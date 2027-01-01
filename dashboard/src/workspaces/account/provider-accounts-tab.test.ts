// @vitest-environment jsdom
import { graphqlOperation } from '../../test-support/graphql-request'
import { html } from '../../lib/html'
import { act, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  authSession,
  bumpSessionEpoch,
  releaseAllViewStreams,
  resetAuthStateForTests,
  resetObserverStateForTests,
  resourceCache,
} from '../../core'
import { startObserverStream } from '../../core/observer'
import { observerHeaders } from '../../../fixtures/observer/headers'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makeSignedInSession, makeSignedOutSession } from '../../test-support/auth-session'
import { sayYes } from '../../test-support/confirm'
import { AccountWorkspace } from './index'
import { decodeRelayProviderAccounts } from './provider-accounts-read'
import { ProviderAccountsTab } from './provider-accounts-tab'
import { decodeRelayPersonIntegrations } from '../provider-credentials/integrations-read'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

async function flushUi(ms = 25): Promise<void> {
  await act(async () => { await new Promise((resolve) => setTimeout(resolve, ms)) })
}

const CODEX_INTEGRATION_GQL = {
  integrationId: 'openai_codex',
  displayName: 'OpenAI Codex',
  connect: ['LOGIN', 'KEY'],
  models: [{ model: 'gpt-5-codex', efforts: [], thinkingSwitch: false }],
  calls: { __typename: 'PersonIntegrationCallsAllowed', allowed: true },
} as const

const codexCheck = (provider_account_id: string) => ({
  provider_account_id, model: 'gpt-5-codex', effort: null, thinking: null,
})

function verifiedBody(runtimeId: string, account: string) {
  return {
    request: codexCheck(account),
    verification: {
      schema: 'masc.runtime_verification.v1',
      runtime_id: runtimeId,
      model: 'gpt-5-codex',
      observed_model: 'gpt-5-codex',
      status: 'verified',
      checks: { response: true, tool_called: true, tool_roundtrip: true },
      failure: null,
    },
    runtime: { runtime_id: runtimeId, record: 'made' },
  }
}

const buttons = (root: ParentNode) => [...root.querySelectorAll<HTMLButtonElement>('button')]
const buttonNamed = (root: ParentNode, label: string) => buttons(root).find((b) => b.textContent?.trim() === label)

/** Opens a row's check and sends it with the model the row offers. */
async function runCheck(root: HTMLElement): Promise<void> {
  fireEvent.click(buttonNamed(root, '검증')!)
  await waitFor(() => expect(buttonNamed(root, '검증하기')?.disabled).toBe(false))
  fireEvent.click(buttonNamed(root, '검증하기')!)
}

describe('계정 → 내 모델 계정 (ProviderAccountsTab)', () => {
  let container: HTMLDivElement
  let originalFetch: typeof globalThis.fetch

  beforeEach(() => {
    originalFetch = globalThis.fetch
    resetAuthStateForTests()
    resetObserverStateForTests()
    releaseAllViewStreams()
    resourceCache.clearAll()
    resetShellStateForTests()
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    releaseAllViewStreams()
    resourceCache.clearAll()
    globalThis.fetch = originalFetch
    vi.restoreAllMocks()
  })

  it.each(['receipt received', 'receipt lost', 'accepted only', 'rollback failed', 'session expired'] as const)('verifies an account and handles the key registration result (%s)', async outcome => {
    authSession.value = makeSignedInSession({
      accountId: 'user-1',
      email: 'ops@example.com',
      displayName: 'Ops',
      role: 'worker',
      csrfToken: 'csrf-tok-1',
    })

    const postBodies: { url: string; body: Record<string, unknown> }[] = []
    const newAccount = { provider_account_id: 'pa-key-02', integration_id: 'openai_codex', kind: 'key' }
    let registered = false
    let authReads = 0
    let finishAuthRead!: () => void
    const authResponse = new Promise<void>(resolve => { finishAuthRead = resolve })

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/auth/session') {
        authReads += 1
        await authResponse
        return jsonResponse({}, 401)
      }
      if (init?.method === 'POST') {
        postBodies.push({ url, body: JSON.parse(String(init.body)) as Record<string, unknown> })
        if (url === '/api/v1/setup/accounts/key') {
          if (outcome === 'session expired') return jsonResponse({}, 401)
          registered = true
          if (outcome === 'receipt lost') throw new TypeError('connection closed')
          if (outcome === 'rollback failed') {
            return jsonResponse({
              error: 'The account could not be removed.',
              code: 'account_not_removed',
              provider_account_id: newAccount.provider_account_id,
            }, 503)
          }
          return jsonResponse({ provider_account_id: newAccount.provider_account_id, kind: newAccount.kind }, outcome === 'accepted only' ? 202 : 200)
        }
        if (url === '/api/v1/setup/accounts/verify') return jsonResponse(verifiedBody('pa-codex-01.gpt-5-codex', 'pa-codex-01'))
        return jsonResponse({ ok: true })
      }
      const operation = graphqlOperation(url, init)
      if (operation === 'ProviderAccountsReadQuery') {
        return jsonResponse({
          data: {
            providerAccounts: {
              accounts: [{
                providerAccountId: 'pa-codex-01',
                integrationId: 'openai_codex',
                kind: 'LOGIN',
                blocked: null,
              }, ...(registered ? [{
                providerAccountId: newAccount.provider_account_id,
                integrationId: newAccount.integration_id,
                kind: 'KEY_READABLE',
                blocked: null,
              }] : [])],
              runtimes: [],
            },
          },
        })
      }
      if (operation === 'IntegrationsReadQuery') {
        return jsonResponse({ data: { personIntegrations: [CODEX_INTEGRATION_GQL] } })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${ProviderAccountsTab} />`, { container })

    // The tab is the list itself: no disclosure to open first.
    await waitFor(() => {
      expect(container.querySelector('[data-testid="personal-provider-accounts-section"]')?.textContent)
        .toContain('내 모델 계정 (1)')
    }, { timeout: 3000 })
    expect(container.textContent).not.toContain('pa-codex-01')

    // The check says everything it asks, and what nobody chose is null.
    await runCheck(container)
    await waitFor(() => expect(shellToasts.peek().at(-1)?.tone).toBe('success'))

    expect(postBodies[0]).toEqual({
      url: '/api/v1/setup/accounts/verify',
      body: { provider_account_id: 'pa-codex-01', model: 'gpt-5-codex', effort: null, thinking: null },
    })

    // Register API key sends exact { integration_id, key } (NOT api_key!)
    // The service is where its key is added; the page has no second way to it.
    expect(buttons(container).some((b) => b.textContent?.includes('API 키 등록'))).toBe(false)
    const service = buttonNamed(container, 'API 키로 연결')!
    fireEvent.click(service)

    const form = container.querySelector('[data-testid="personal-key-form"]') as HTMLFormElement
    // The form opens in the row of the service, so it asks for the key alone.
    expect(form.closest('[data-testid="person-connect-row"]')?.contains(service)).toBe(true)
    expect(form.querySelectorAll('input, select')).toHaveLength(1)
    const pwInput = form.querySelector('input[type="password"]') as HTMLInputElement
    fireEvent.input(pwInput, { target: { value: 'sk-test-1234' } })
    fireEvent.submit(form)
    await waitFor(() => expect(postBodies).toHaveLength(2))

    expect(postBodies[1]).toEqual({
      url: '/api/v1/setup/accounts/key',
      body: { integration_id: 'openai_codex', key: 'sk-test-1234' },
    })

    if (outcome === 'session expired') {
      try {
        await waitFor(() => {
          expect(authReads).toBe(1)
          expect(form.isConnected).toBe(false)
        })
        expect(postBodies.filter(request => request.url === '/api/v1/setup/accounts/key')).toHaveLength(1)
      } finally {
        finishAuthRead()
      }
      await waitFor(() => expect(authSession.peek().kind).toBe('signed_out'))
      return
    }
    await waitFor(() => expect(container.querySelectorAll('[data-testid="provider-account-row"]')).toHaveLength(2))
    expect(postBodies.filter(request => request.url === '/api/v1/setup/accounts/key')).toHaveLength(1)
    if (outcome === 'receipt lost' || outcome === 'accepted only') {
      expect(form.querySelector('[role="alert"]')?.textContent).toContain('저장됐는지 확인하지 못했습니다')
      expect(form.querySelector<HTMLInputElement>('input[type="password"]')?.value).toBe('')
    } else if (outcome === 'rollback failed') {
      expect(form.querySelector('[role="alert"]')?.textContent).toContain('The account could not be removed. (계정 pa-key-02)')
    } else {
      expect(form.isConnected).toBe(false)
    }
  })

  it.each([
    ['its service leaves the list', 'offer gone'],
    ['the list then fails to load', 'list unread'],
  ] as const)('still says why a key was refused when %s', async (_, outcome) => {
    authSession.value = makeSignedInSession({ role: 'worker', csrfToken: 'csrf-worker' })
    let sent = false
    let answer = () => {}
    const held = new Promise<void>((resolve) => { answer = resolve })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const operation = graphqlOperation(url, init)
      if (url === '/api/v1/setup/accounts/key') {
        await held
        sent = true
        return outcome === 'offer gone'
          ? jsonResponse({ error: 'No service has this name.', code: 'unknown_integration' }, 404)
          : jsonResponse({ error: 'The account could not be removed.', code: 'account_not_removed', provider_account_id: 'pa-1' }, 503)
      }
      if (operation === 'ProviderAccountsReadQuery') {
        return jsonResponse({ data: { providerAccounts: { accounts: [], runtimes: [] } } })
      }
      if (operation === 'IntegrationsReadQuery') {
        if (sent && outcome === 'list unread') return jsonResponse({ error: 'away' }, 503)
        return jsonResponse({ data: { personIntegrations: sent ? [] : [{
          integrationId: 'openai',
          displayName: 'OpenAI',
          connect: ['KEY'],
          models: [],
          calls: { __typename: 'PersonIntegrationCallsAllowed', allowed: true },
        }] } })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${ProviderAccountsTab} />`, { container })
    await waitFor(() => expect(buttonNamed(container, 'API 키로 연결')).toBeDefined())
    fireEvent.click(buttonNamed(container, 'API 키로 연결')!)
    const form = container.querySelector('[data-testid="personal-key-form"]') as HTMLFormElement
    const key = form.querySelector('input') as HTMLInputElement
    fireEvent.input(key, { target: { value: 'sk-test-1234' } })
    fireEvent.submit(form)

    // Closing the form now would leave nobody to tell what came of the key.
    await waitFor(() => expect(buttonNamed(form, '닫기')?.disabled).toBe(true))
    answer()

    await waitFor(() => expect(form.isConnected).toBe(false))
    const alerts = [...container.querySelectorAll('[role="alert"]')].map((alert) => alert.textContent).join(' ')
    expect(alerts).toContain(outcome === 'offer gone' ? 'No service has this name.' : 'The account could not be removed.')
  })

  it.each([
    ['a different account', () => jsonResponse({ provider_account_id: 'pa-other' })],
    ['a registration', () => jsonResponse({ provider_account_id: 'pa-old', kind: 'key' })],
    ['a contradictory answer', () => jsonResponse({ provider_account_id: 'pa-old', error: 'failed' })],
    ['an accepted request', () => jsonResponse({ provider_account_id: 'pa-old' }, 202)],
    ['no receipt', () => new Response(null, { status: 204 })],
    ['a lost reply', () => { throw new TypeError('connection closed') }],
    ['a partial removal', () => jsonResponse({ error: 'Cleanup failed.' }, 503)],
  ] as const)('reads the accounts again without claiming removal or retrying after %s', async (_name, reply) => {
    authSession.value = makeSignedInSession({ role: 'worker', csrfToken: 'csrf-worker' })
    const removed: string[] = []
    let readAfterRemoval = false
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const operation = graphqlOperation(url, init)
      if (init?.method === 'DELETE') {
        removed.push(url)
        return reply()
      }
      if (operation === 'ProviderAccountsReadQuery') {
        readAfterRemoval = removed.length > 0
        return jsonResponse({ data: { providerAccounts: {
          accounts: readAfterRemoval ? [] : [
            { providerAccountId: 'pa-old', integrationId: 'openai_codex', kind: 'KEY_READABLE', blocked: null },
          ],
          runtimes: [],
        } } })
      }
      if (operation === 'IntegrationsReadQuery') {
        return jsonResponse({ data: { personIntegrations: [CODEX_INTEGRATION_GQL] } })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${ProviderAccountsTab} />`, { container })
    await waitFor(() => expect(buttonNamed(container, '제거')).toBeDefined())
    fireEvent.click(buttonNamed(container, '제거')!)
    await sayYes(container, '제거')
    await waitFor(() => {
      expect(container.textContent).toContain('제거가 완료됐는지 확인하지 못했습니다')
      expect(readAfterRemoval).toBe(true)
      expect(container.querySelector('[data-testid="provider-account-row"]')).toBeNull()
    })
    expect(removed).toEqual(['/api/v1/setup/accounts/key/pa-old'])
    expect(shellToasts.value.some((toast) => toast.message.includes('제거했습니다'))).toBe(false)
  })

  it('keeps the form of a key that is being saved while another account is removed', async () => {
    authSession.value = makeSignedInSession({ role: 'worker', csrfToken: 'csrf-worker' })
    const removed: string[] = []
    let answer = () => {}
    const held = new Promise<void>((resolve) => { answer = resolve })
    const takesKey = (integrationId: string, displayName: string) => ({
      integrationId,
      displayName,
      connect: ['KEY'],
      models: [],
      calls: { __typename: 'PersonIntegrationCallsAllowed', allowed: true },
    })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const operation = graphqlOperation(url, init)
      if (init?.method === 'DELETE') {
        removed.push(url)
        return jsonResponse({ provider_account_id: 'pa-old' })
      }
      if (url === '/api/v1/setup/accounts/key') {
        await held
        return jsonResponse({ error: 'The provider refused the key.', code: 'key_refused' }, 400)
      }
      if (operation === 'ProviderAccountsReadQuery') {
        return jsonResponse({ data: { providerAccounts: {
          accounts: [{ providerAccountId: 'pa-old', integrationId: 'anthropic', kind: 'KEY_READABLE', blocked: null }],
          runtimes: [],
        } } })
      }
      if (operation === 'IntegrationsReadQuery') {
        return jsonResponse({ data: { personIntegrations: [takesKey('openai', 'OpenAI'), takesKey('anthropic', 'Anthropic')] } })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${ProviderAccountsTab} />`, { container })
    await waitFor(() => expect(container.querySelectorAll('[data-testid="person-connect-row"]')).toHaveLength(2))
    await waitFor(() => expect(buttonNamed(container, '제거')).toBeDefined())
    const [openai, anthropic] = [...container.querySelectorAll('[data-testid="person-connect-row"]')]
    fireEvent.click(buttonNamed(openai!, 'API 키로 연결')!)
    const form = container.querySelector('[data-testid="personal-key-form"]') as HTMLFormElement
    const key = form.querySelector('input') as HTMLInputElement
    fireEvent.input(key, { target: { value: '[REDACTED]' } })
    fireEvent.submit(form)
    await waitFor(() => expect(buttonNamed(form, '닫기')?.disabled).toBe(true))

    const remove = buttonNamed(container, '제거')!
    fireEvent.click(remove)
    const prompt = await within(container).findByRole('dialog')
    fireEvent.click(within(prompt).getByRole('button', { name: '취소' }))
    await waitFor(() => expect(prompt.isConnected).toBe(false))
    expect(removed).toEqual([])

    fireEvent.click(remove)
    await sayYes(container, '제거')
    await waitFor(() => expect(shellToasts.value.some((toast) => toast.message.includes('제거했습니다'))).toBe(true))
    expect(removed).toEqual(['/api/v1/setup/accounts/key/pa-old'])
    expect(buttonNamed(form, '닫기')?.disabled).toBe(true)
    expect(buttonNamed(form, '저장 중…')?.disabled).toBe(true)
    expect(buttonNamed(anthropic!, 'API 키로 연결')?.disabled).toBe(true)

    answer()
    await waitFor(() => expect(form.querySelector('[role="alert"]')?.textContent).toContain('The provider refused the key.'))
    expect(buttonNamed(form, '닫기')?.disabled).toBe(false)
  })

  it('lets a worker start their own provider login (Manage_own_provider), stays off host setup routes, and ends the login on a session change', async () => {
    authSession.value = makeSignedInSession({
      accountId: 'u-worker',
      email: 'worker@example.com',
      displayName: 'Worker',
      role: 'worker',
      csrfToken: 'csrf-worker',
    })
    const seenUrls: string[] = []
    const loginSignals: AbortSignal[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      seenUrls.push(url)
      const operation = graphqlOperation(url, init)
      if (operation === 'ProviderAccountsReadQuery') {
        return jsonResponse({
          data: {
            providerAccounts: {
              accounts: [{
                providerAccountId: 'pa-worker-1',
                integrationId: 'openai_codex',
                kind: 'LOGIN',
                blocked: null,
              }],
              runtimes: [],
            },
          },
        })
      }
      if (operation === 'IntegrationsReadQuery') {
        return jsonResponse({
          data: {
            personIntegrations: [{
              integrationId: 'openai_codex',
              displayName: 'OpenAI Codex',
              connect: ['LOGIN', 'KEY'],
              models: [{ model: 'gpt-5-codex', efforts: [], thinkingSwitch: false }],
              calls: { __typename: 'PersonIntegrationCallsAllowed', allowed: true },
            }],
          },
        })
      }
      if (url === '/api/v1/setup/accounts/login' && init?.method === 'POST') {
        const signal = init.signal!
        loginSignals.push(signal)
        const stream = new ReadableStream<Uint8Array>({
          start(controller) {
            controller.enqueue(new TextEncoder().encode(
              `event: started\ndata: ${JSON.stringify({ login_id: 'worker-login-1', integration_id: 'openai_codex', status: 'running', invocation_verified: false })}\n\n`,
            ))
            signal.addEventListener('abort', () => controller.close(), { once: true })
          },
        })
        return new Response(stream, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${ProviderAccountsTab} />`, { container })
    await waitFor(() => expect(buttonNamed(container, '다시 로그인')).toBeDefined())

    // A worker never hits the admin-only runtime/config/raw
    expect(seenUrls.some((u) => u.includes('/api/v1/runtime/config/raw'))).toBe(false)

    // A worker CAN start own-provider OAuth via Manage_own_provider (server_login_http.ml:592)
    fireEvent.click(buttonNamed(container, '다시 로그인')!)
    await waitFor(() => {
      expect(container.querySelector('[data-testid="setup-login-panel"]')?.textContent).toContain('worker-login-1')
    })
    expect(loginSignals).toHaveLength(1)
    expect(loginSignals[0]!.aborted).toBe(false)

    // Sign-out / epoch change immediately aborts the active login stream and clears the receipt
    await act(async () => {
      authSession.value = makeSignedOutSession({ google: true, github: false })
      bumpSessionEpoch()
    })
    expect(loginSignals[0]!.aborted).toBe(true)
    expect(container.querySelector('[data-testid="setup-login-panel"]')).toBeNull()

    // A signed-out Account shows no key or login trigger and sends no request:
    // not /api/v1/auth/provider-accounts, not /api/v1/setup/accounts/login.
    const signedOutSeen: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      signedOutSeen.push(String(input))
      return jsonResponse({})
    }) as typeof fetch
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${AccountWorkspace} subroute="providers" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    expect(buttonNamed(container, 'API 키로 연결')).toBeUndefined()
    expect(buttonNamed(container, '다시 로그인')).toBeUndefined()
    expect(signedOutSeen).toEqual([])

    // The tab mounted on its own while signed out reads nothing either.
    render(null, { container })
    render(html`<${ProviderAccountsTab} />`, { container })
    expect(signedOutSeen).toEqual([])
  })

  it('surfaces an inline decode alert when Query.personIntegrations payload is malformed', async () => {
    authSession.value = makeSignedInSession({
      accountId: 'acct-worker-bad-integ',
      email: 'worker@example.com',
      displayName: 'Worker',
      role: 'worker',
      csrfToken: 'csrf-w',
    })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const operation = graphqlOperation(url, init)
      if (operation === 'ProviderAccountsReadQuery') {
        return jsonResponse({ data: { providerAccounts: { accounts: [], runtimes: [] } } })
      }
      if (operation === 'IntegrationsReadQuery') {
        return jsonResponse({ data: { personIntegrations: 'not-an-array' } })
      }
      return jsonResponse({})
    }) as typeof fetch

    // A person with no account sees the alert with no click: the tab has no disclosure.
    render(html`<${ProviderAccountsTab} />`, { container })
    await waitFor(() => {
      expect(container.querySelector('[role="alert"]')?.textContent).toContain('연결할 수 있는 서비스를 읽지 못했습니다')
      expect(container.textContent).toContain('personIntegrations')
    })
  })

  it('offers to sign in again only on login accounts and remove only on key accounts', async () => {
    authSession.value = makeSignedInSession({
      accountId: 'acc-r5',
      email: 'ops@example.com',
      displayName: 'Ops',
      role: 'admin',
      csrfToken: 'csrf-r5',
    })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (graphqlOperation(url, init) === 'ProviderAccountsReadQuery') {
        return jsonResponse({
          data: {
            providerAccounts: {
              accounts: [
                { providerAccountId: 'pa-login', integrationId: 'openai', kind: 'LOGIN', blocked: null },
                { providerAccountId: 'pa-key', integrationId: 'anthropic', kind: 'KEY_READABLE', blocked: null },
              ],
              runtimes: [],
            },
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${ProviderAccountsTab} />`, { container })
    await waitFor(() => {
      expect(container.querySelectorAll('[data-testid="provider-account-row"]')).toHaveLength(2)
    })
    // The integrations were not read, so a row is named by its provider id.
    const rowOf = (provider: string) => [...container.querySelectorAll('[data-testid="provider-account-row"]')]
      .find((row) => row.textContent?.includes(provider))!
    const labels = (provider: string) => buttons(rowOf(provider)).map((b) => b.textContent?.trim())
    expect(labels('openai')).toEqual(['검증', '다시 로그인'])
    expect(labels('anthropic')).toEqual(['검증', '제거'])
  })

  it('reads the list again for its own notice and not for a Shell notice', async () => {
    authSession.value = makeSignedInSession({
      accountId: 'acc-n1',
      email: 'ops@example.com',
      displayName: 'Ops',
      role: 'worker',
      csrfToken: 'csrf-n1',
    })
    const encoder = new TextEncoder()
    let sseController!: ReadableStreamDefaultController<Uint8Array>
    const sseStream = new ReadableStream<Uint8Array>({ start(controller) { sseController = controller } })
    let listReads = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') return new Response(sseStream, { status: 200, headers: observerHeaders })
      if (graphqlOperation(url, init) === 'ProviderAccountsReadQuery') {
        listReads += 1
        return jsonResponse({
          data: {
            providerAccounts: {
              accounts: [{ providerAccountId: 'pa-key', integrationId: 'anthropic', kind: 'KEY_READABLE', blocked: null }],
              runtimes: [],
            },
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${ProviderAccountsTab} />`, { container })
    await waitFor(() => {
      expect(container.querySelectorAll('[data-testid="provider-account-row"]')).toHaveLength(1)
    })
    expect(listReads).toBe(1)
    // A fresh stream may have missed a notice, so the list is read once when it connects.
    const streamPromise = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(listReads).toBe(2))
    const notice = (topic: string) => {
      sseController.enqueue(encoder.encode(
        `data: ${JSON.stringify({ type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic, scope: 'workspace' })}\n\n`,
      ))
    }

    notice('shell')
    // Past the 450 ms delay a read would have started.
    await flushUi(600)
    expect(listReads).toBe(2)

    notice('provider_accounts')
    await waitFor(() => expect(listReads).toBe(3))
    await flushUi(600)
    expect(listReads).toBe(3)

    try { sseController.close() } catch { /* stream closed */ }
    await streamPromise.catch(() => {})
  })

  it('sends no check without a model: a provider that lists none asks for one, and a finished login is not checked', async () => {
    authSession.value = makeSignedInSession({ role: 'worker', csrfToken: 'csrf-nomodel' })
    const verifyBodies: unknown[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/setup/accounts/verify') {
        verifyBodies.push(JSON.parse(String(init?.body)))
        return jsonResponse({})
      }
      if (url === '/api/v1/setup/accounts/login' && init?.method === 'POST') {
        const receipt = { login_id: 'nomodel-1', integration_id: 'codex', invocation_verified: false }
        return new Response(
          `event: started\ndata: ${JSON.stringify({ ...receipt, status: 'running' })}\n\n`
            + `event: complete\ndata: ${JSON.stringify({ ...receipt, status: 'complete', account: 'linked', authentication: 'authenticated' })}\n\n`,
          { status: 200, headers: { 'Content-Type': 'text/event-stream' } },
        )
      }
      const operation = graphqlOperation(url, init)
      if (operation === 'ProviderAccountsReadQuery') {
        return jsonResponse({
          data: {
            providerAccounts: {
              accounts: [{ providerAccountId: 'pa-old', integrationId: 'codex', kind: 'LOGIN', blocked: null }],
              runtimes: [],
            },
          },
        })
      }
      if (operation === 'IntegrationsReadQuery') {
        // The server knows no model of the provider, so it lists none.
        return jsonResponse({
          data: {
            personIntegrations: [{
              integrationId: 'codex',
              displayName: 'Codex',
              connect: ['LOGIN'],
              models: [],
              calls: { __typename: 'PersonIntegrationCallsAllowed', allowed: true },
            }],
          },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${ProviderAccountsTab} />`, { container })
    await waitFor(() => expect(container.querySelectorAll('[data-testid="provider-account-row"]')).toHaveLength(1))
    fireEvent.click(buttonNamed(container, '검증')!)
    await waitFor(() => expect(buttonNamed(container, '검증')).toBeUndefined())
    expect(buttonNamed(container, '검증하기')).toBeUndefined()

    fireEvent.click(buttons(container).find((b) => b.textContent?.trim() === '다시 로그인')!)
    await waitFor(() => expect(container.querySelector('[data-testid="setup-login-panel"]')?.textContent).toContain('complete'))
    await flushUi(50)
    expect(verifyBodies).toEqual([])
  })

  it('checks a finished login once when a receipt read and the stream both see it complete', async () => {
    authSession.value = makeSignedInSession({ role: 'worker', csrfToken: 'csrf-once' })
    const verifyBodies: unknown[] = []
    const receipt = { login_id: 'login-once', integration_id: 'openai_codex', invocation_verified: false }
    let loginStream!: ReadableStreamDefaultController<Uint8Array>
    let wrongLogin = true
    const encoder = new TextEncoder()
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/setup/accounts/verify' && init?.method === 'POST') {
        verifyBodies.push(JSON.parse(String(init.body)))
        return jsonResponse(verifiedBody('login-once.gpt-5-codex', 'login-once'))
      }
      if (url === '/api/v1/setup/accounts/login' && init?.method === 'POST') {
        const body = new ReadableStream<Uint8Array>({
          start(controller) {
            loginStream = controller
            controller.enqueue(encoder.encode(`event: started\ndata: ${JSON.stringify({ ...receipt, status: 'running' })}\n\n`))
          },
        })
        return new Response(body, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
      }
      if (url === '/api/v1/setup/accounts/login/login-once') {
        if (wrongLogin) return jsonResponse({
          ...receipt, login_id: 'other', status: 'complete', account: 'linked', authentication: 'authenticated',
        })
        return jsonResponse({ ...receipt, status: 'complete', account: 'linked', authentication: 'authenticated' })
      }
      const operation = graphqlOperation(url, init)
      if (operation === 'ProviderAccountsReadQuery') {
        return jsonResponse({
          data: {
            providerAccounts: {
              accounts: [{ providerAccountId: 'pa-codex-01', integrationId: 'openai_codex', kind: 'LOGIN', blocked: null }],
              runtimes: [],
            },
          },
        })
      }
      if (operation === 'IntegrationsReadQuery') {
        return jsonResponse({ data: { personIntegrations: [CODEX_INTEGRATION_GQL] } })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${ProviderAccountsTab} />`, { container })
    await waitFor(() => expect(container.querySelectorAll('[data-testid="provider-account-row"]')).toHaveLength(1))
    fireEvent.click(buttons(container).find((b) => b.textContent?.trim() === '다시 로그인')!)
    const panel = () => container.querySelector('[data-testid="setup-login-panel"]')
    await waitFor(() => expect(panel()?.textContent).toContain('running'))

    const refresh = () => fireEvent.click(panel()!.querySelector<HTMLButtonElement>('[data-label="영수증 상태 새로고침"]')!)
    refresh()
    await waitFor(() => expect(container.textContent).toContain('로그인 영수증 조회 실패'))
    expect(verifyBodies).toEqual([])
    expect(panel()?.textContent).toContain('running')
    wrongLogin = false
    refresh()
    await waitFor(() => expect(verifyBodies).toEqual([
      { provider_account_id: 'login-once', model: 'gpt-5-codex', effort: null, thinking: null },
    ]))
    loginStream.enqueue(encoder.encode(`event: complete\ndata: ${JSON.stringify({ ...receipt, status: 'complete', account: 'linked', authentication: 'authenticated' })}\n\n`))
    loginStream.close()
    await flushUi(50)
    expect(verifyBodies).toHaveLength(1)
  })

  it.each([
    ['automatic', 'verified'], ['automatic', 'failed'], ['manual', 'verified'], ['manual', 'failed'],
  ] as const)('keeps the next login’s warning after an earlier %s check is %s', async (start, outcome) => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    const first = { login_id: 'login-a', integration_id: 'openai_codex', invocation_verified: false }
    const checks: unknown[] = []
    let logins = 0
    let finish!: (reply: Response) => void
    const pending = new Promise<Response>(resolve => { finish = resolve })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/setup/accounts/login' && init?.method === 'POST') {
        if (++logins > 1 || start === 'manual') return jsonResponse({ error: 'second login refused' }, 409)
        return new Response(
          `event: started\ndata: ${JSON.stringify({ ...first, status: 'running' })}\n\n`
          + `event: complete\ndata: ${JSON.stringify({ ...first, account: 'linked', status: 'complete', authentication: 'authenticated' })}\n\n`,
          { headers: { 'Content-Type': 'text/event-stream' } },
        )
      }
      if (url === '/api/v1/setup/accounts/verify' && init?.method === 'POST') {
        checks.push(JSON.parse(String(init.body)))
        return pending
      }
      const operation = graphqlOperation(url, init)
      if (operation === 'ProviderAccountsReadQuery') {
        const accounts = ['login-a', 'login-b'].map(providerAccountId =>
          ({ providerAccountId, integrationId: 'openai_codex', kind: 'LOGIN', blocked: null }))
        return jsonResponse({ data: { providerAccounts: { accounts, runtimes: [] } } })
      }
      if (operation === 'IntegrationsReadQuery') {
        return jsonResponse({ data: { personIntegrations: [CODEX_INTEGRATION_GQL] } })
      }
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${ProviderAccountsTab} />`, { container })
    const row = (id: string) => container.querySelector<HTMLElement>(`[data-provider-account-ref="${id}"]`)!
    await waitFor(() => expect(row('login-b')).toBeTruthy())
    if (start === 'manual') await runCheck(row('login-a'))
    else fireEvent.click(buttonNamed(row('login-a'), '다시 로그인')!)
    await waitFor(() => expect(row('login-a').getAttribute('aria-busy')).toBe('true'))
    expect(checks).toEqual([{ provider_account_id: 'login-a', model: 'gpt-5-codex', effort: null, thinking: null }])
    fireEvent.click(buttonNamed(row('login-b'), '다시 로그인')!)
    const banner = () => container.querySelector('[data-testid="account-provider-accounts"] > [role="alert"]')?.textContent
    await waitFor(() => expect(banner()).toContain('second login refused'))
    const warning = banner()
    const previousToasts = shellToasts.peek()
    finish(outcome === 'verified' ? jsonResponse(verifiedBody('login-a.gpt-5-codex', 'login-a')) : jsonResponse({ error: 'earlier check failed' }, 503))
    await waitFor(() => expect(buttonNamed(row('login-a'), '다시 로그인')?.disabled).toBe(false))
    expect(banner()).toBe(warning)
    expect(shellToasts.peek()).toEqual(previousToasts)
    expect(checks).toHaveLength(1)
    expect(logins).toBe(start === 'manual' ? 1 : 2)
  })

  it.each(['verified', 'failed', 'removal'] as const)('keeps the newer manual warning after an earlier action (%s)', async outcome => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    const first = 'pa-first'
    const next = 'pa-next'
    const requests: unknown[] = []
    let finishFirst!: (response: Response) => void
    const firstReply = new Promise<Response>(resolve => { finishFirst = resolve })
    const failed = (account: string, message: string) => {
      const valid = verifiedBody(`${account}.gpt-5-codex`, account)
      return jsonResponse({
        ...valid,
        verification: {
          ...valid.verification,
          status: 'failed',
          observed_model: null,
          checks: { response: false, tool_called: false, tool_roundtrip: false },
          failure: { code: 'key_refused', message, detail: null },
        },
        runtime: null,
      })
    }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (init?.method === 'DELETE') {
        requests.push(url)
        return firstReply
      }
      if (url === '/api/v1/setup/accounts/verify' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body))
        requests.push(body)
        return body.provider_account_id === first ? firstReply : failed(next, 'Newer account refused the key.')
      }
      const operation = graphqlOperation(url, init)
      if (operation === 'ProviderAccountsReadQuery') {
        const accounts = [first, next].map(providerAccountId =>
          ({ providerAccountId, integrationId: 'openai_codex', kind: 'KEY_READABLE', blocked: null }))
        return jsonResponse({ data: { providerAccounts: { accounts, runtimes: [] } } })
      }
      if (operation === 'IntegrationsReadQuery') {
        return jsonResponse({ data: { personIntegrations: [CODEX_INTEGRATION_GQL] } })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${ProviderAccountsTab} />`, { container })
    const row = (id: string) => container.querySelector<HTMLElement>(`[data-provider-account-ref="${id}"]`)!
    const warning = () => container.querySelector('[role="alert"]')?.textContent
    await waitFor(() => expect(row(next)).toBeTruthy())
    const earlier = outcome === 'removal' ? `/api/v1/setup/accounts/key/${first}` : codexCheck(first)
    if (outcome === 'removal') {
      fireEvent.click(buttonNamed(row(first), '제거')!)
      await sayYes(container, '제거')
    } else await runCheck(row(first))
    await waitFor(() => expect(requests).toEqual([earlier]))
    await runCheck(row(next))
    await waitFor(() => expect(warning()).toContain('Newer account refused the key.'))
    expect(shellToasts.peek().at(-1)?.message).toContain('Newer account refused the key.')
    const before = shellToasts.peek()
    finishFirst(outcome === 'verified'
      ? jsonResponse(verifiedBody(`${first}.gpt-5-codex`, first))
      : outcome === 'removal' ? jsonResponse({ error: 'Cleanup failed' }, 503)
        : failed(first, 'Earlier account refused the key.'))
    await waitFor(() => expect(row(first).getAttribute('aria-busy')).toBeNull())
    expect(warning()).toContain('Newer account refused the key.')
    expect(shellToasts.peek()).toEqual(before)
    expect(requests).toEqual([earlier, codexCheck(next)])
  })

  it.each(['accepted', 'unavailable', 'tab closed', 'signed out'] as const)(
    'observes a possibly recorded runtime without replaying a check (%s)', async outcome => {
      authSession.value = makeSignedInSession({ role: 'worker', csrfToken: 'csrf-worker' })
      let answer!: (response: Response) => void
      const held = new Promise<Response>(resolve => { answer = resolve })
      const checks: unknown[] = []
      let reads = 0
      globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input)
        if (url === '/api/v1/setup/accounts/verify' && init?.method === 'POST') {
          checks.push(JSON.parse(String(init.body)))
          return held
        }
        const operation = graphqlOperation(url, init)
        if (operation === 'ProviderAccountsReadQuery') {
          reads++
          const accounts = [{ providerAccountId: 'pa-key', integrationId: 'openai_codex', kind: 'KEY_READABLE', blocked: null }]
          return jsonResponse({ data: { providerAccounts: { accounts, runtimes: [] } } })
        }
        if (operation === 'IntegrationsReadQuery') {
          return jsonResponse({ data: { personIntegrations: [CODEX_INTEGRATION_GQL] } })
        }
        return jsonResponse({})
      }) as typeof fetch

      render(html`<${ProviderAccountsTab} />`, { container })
      await waitFor(() => expect(buttonNamed(container, '검증')).toBeDefined())
      await runCheck(container)
      await waitFor(() => expect(checks).toEqual([codexCheck('pa-key')]))
      const before = reads
      if (outcome === 'tab closed') render(null, { container })
      if (outcome === 'signed out') {
        act(() => {
          authSession.value = makeSignedOutSession({ google: true, github: false })
          bumpSessionEpoch()
        })
      }
      await act(async () => {
        answer(outcome === 'unavailable'
          ? jsonResponse({ error: 'lost the reply' }, 503)
          : jsonResponse(verifiedBody('pa-key.gpt-5-codex', 'pa-key'), outcome === 'accepted' ? 202 : 200))
        await held
      })
      if (outcome === 'signed out') expect(reads).toBe(before)
      else await waitFor(() => expect(reads).toBe(before + 1))
      if (outcome === 'accepted' || outcome === 'unavailable') {
        await waitFor(() => expect(shellToasts.peek().at(-1)?.tone).toBe('error'))
      } else expect(shellToasts.peek()).toHaveLength(0)
      expect(shellToasts.peek().some(toast => toast.tone === 'success')).toBe(false)
      expect(checks).toHaveLength(1)
    },
  )

  it('surfaces HTTP 200 verification failure/unavailable/malformed payloads as errors instead of green success toast', async () => {
    authSession.value = makeSignedInSession({
      accountId: 'user-verify-1',
      email: 'ops@example.com',
      displayName: 'Ops',
      role: 'worker',
      csrfToken: 'csrf-verify',
    })

    const verifyPayloads: unknown[] = [
      {
        request: codexCheck('pa-codex-01'),
        verification: {
          schema: 'masc.runtime_verification.v1',
          runtime_id: 'pa-codex-01.gpt-5-codex',
          model: 'gpt-5-codex',
          observed_model: null,
          status: 'failed',
          checks: { response: false, tool_called: false, tool_roundtrip: false },
          failure: {
            code: 'key_refused',
            message: 'The provider refused the API key of this account.',
            detail: null,
          },
        },
        runtime: null,
      },
      {
        request: codexCheck('pa-codex-01'),
        verification: {
          schema: 'masc.runtime_verification.v1',
          runtime_id: 'pa-codex-01.gpt-5-codex',
          model: 'gpt-5-codex',
          observed_model: null,
          status: 'unavailable',
          checks: { response: false, tool_called: false, tool_roundtrip: false },
          failure: {
            code: 'client_not_authenticated',
            message: 'The configured client reports no sign-in.',
            detail: null,
          },
        },
        runtime: null,
      },
      verifiedBody('other.gpt-5-codex', 'other'),
      verifiedBody('pa-codex-01.gpt-5-codex', 'pa-codex-01'),
    ]

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/setup/accounts/verify' && init?.method === 'POST') {
        return jsonResponse(verifyPayloads.shift() ?? {})
      }
      const operation = graphqlOperation(url, init)
      if (operation === 'ProviderAccountsReadQuery') {
        return jsonResponse({
          data: {
            providerAccounts: {
              accounts: [{
                providerAccountId: 'pa-codex-01',
                integrationId: 'openai_codex',
                kind: 'KEY_READABLE',
                blocked: null,
              }],
              runtimes: [],
            },
          },
        })
      }
      if (operation === 'IntegrationsReadQuery') {
        return jsonResponse({ data: { personIntegrations: [CODEX_INTEGRATION_GQL] } })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${ProviderAccountsTab} />`, { container })

    await waitFor(() => {
      expect(container.querySelector('[data-testid="personal-provider-accounts-section"]')?.textContent)
        .toContain('내 모델 계정 (1)')
    })

    const clickVerify = () => runCheck(container)

    // 1. HTTP 200 with verification.status === "failed" -> error banner + error toast, NO green success
    await clickVerify()
    await waitFor(() => {
      expect(container.querySelector('[role="alert"]')?.textContent).toContain('The provider refused the API key of this account.')
    })
    expect(shellToasts.value.some((t) => t.tone === 'success')).toBe(false)
    expect(shellToasts.value.at(-1)?.tone).toBe('error')
    expect(shellToasts.value.at(-1)?.message).toContain('The provider refused the API key of this account.')

    // 2. HTTP 200 with verification.status === "unavailable" -> error banner + error toast, NO green success
    await clickVerify()
    await waitFor(() => {
      expect(container.querySelector('[role="alert"]')?.textContent).toContain('The configured client reports no sign-in.')
    })
    expect(shellToasts.value.some((t) => t.tone === 'success')).toBe(false)
    expect(shellToasts.value.at(-1)?.tone).toBe('error')

    // 3. HTTP 200 with a valid result for another account -> fail-closed error banner + error toast, NO green success
    await clickVerify()
    await waitFor(() => {
      const alert = container.querySelector('[role="alert"]')
      expect(alert).not.toBeNull()
      expect(alert?.textContent).not.toContain('The configured client reports no sign-in.')
    })
    expect(shellToasts.value.some((t) => t.tone === 'success')).toBe(false)
    expect(shellToasts.value.at(-1)?.tone).toBe('error')

    // 4. HTTP 200 with verification.status === "verified" + runtime -> clears error banner and emits green success toast
    await clickVerify()
    await waitFor(() => {
      expect(shellToasts.value.at(-1)?.tone).toBe('success')
    })
    expect(shellToasts.value.at(-1)?.message).not.toContain('pa-codex-01')
    expect(container.querySelector('[role="alert"]')).toBeNull()
  })

  it('gives an Admin their own provider accounts on Account, next to the host keys in Settings', async () => {
    authSession.value = makeSignedInSession({
      accountId: 'admin-rt',
      email: 'admin@example.com',
      displayName: 'Admin',
      role: 'admin',
      csrfToken: 'csrf-rt',
    })
    const seenUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      seenUrls.push(url)
      const operation = graphqlOperation(url, init)
      if (operation === 'ProviderAccountsReadQuery') {
        return jsonResponse({ data: { providerAccounts: { accounts: [], runtimes: [] } } })
      }
      if (operation === 'IntegrationsReadQuery') {
        return jsonResponse({ data: { personIntegrations: [] } })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${AccountWorkspace} subroute="providers" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await waitFor(() => {
      expect(seenUrls.some((u) => graphqlOperation(u) === 'ProviderAccountsReadQuery')).toBe(true)
      const section = container.querySelector('[data-testid="personal-provider-accounts-section"]')
      expect(section?.querySelector('[data-testid="person-connect-list"]')).toBeTruthy()
      expect(section?.querySelector('[data-testid="person-connect-row"]')).toBeNull()
      expect(section?.querySelector('[data-testid="person-connect-list"] button')).toBeNull()
    })
  })

  it.each([
    ['pa-1', 'another-service'], [' ', 'service'], ['pa-new ', 'service'], ['.', 'service'],
    ['..', 'service'], ['pa/new', 'service'], ['a'.repeat(256), 'service'], ['pa-new', ' '],
  ])('rejects an ambiguous or invalid removal target %s in %s', (providerAccountId, integrationId) => {
    const list = decodeRelayProviderAccounts({
      accounts: [
        { providerAccountId: 'pa-1', integrationId: 'service', kind: 'KEY_READABLE', blocked: null },
        { providerAccountId, integrationId, kind: 'KEY_READABLE', blocked: null },
      ],
      runtimes: [],
    })
    expect(list.ok).toBe(false)
  })

  it('decodes every ProviderAccountKind, ProviderAccountBlocked, PersonConnectMethod, and PersonIntegrationCalls variant and fails closed on unknown enums/unions', () => {
    const accountsRes = decodeRelayProviderAccounts({
      accounts: [
        { providerAccountId: 'pa-1', integrationId: 'openai', kind: 'LOGIN', blocked: null },
        { providerAccountId: 'pa-2', integrationId: 'anthropic', kind: 'KEY_READABLE', blocked: 'REMOVAL_START_GIVEN_UP' },
        { providerAccountId: 'pa-3', integrationId: 'google', kind: 'KEY_MISSING', blocked: 'REMOVAL_KEY_NOT_REMOVED' },
        { providerAccountId: 'pa-4', integrationId: 'xai', kind: 'KEY_UNREADABLE', blocked: 'REMOVAL_HOME_NOT_REMOVED' },
        { providerAccountId: 'pa-5', integrationId: 'openrouter', kind: 'KEY_NOT_LOOKED_AT', blocked: 'REPLACEMENT_START_GIVEN_UP' },
      ],
      runtimes: [
        { runtimeId: 'rt-1', providerAccountId: 'pa-1' },
        { runtimeId: 'rt-orphan', providerAccountId: 'pa-missing' },
      ],
    })
    expect(accountsRes).toEqual({
      ok: true,
      value: {
        provider_accounts: [
          { provider_account_id: 'pa-1', integration_id: 'openai', kind: 'login' },
          { provider_account_id: 'pa-2', integration_id: 'anthropic', kind: 'key', key: 'readable', removal: 'start_given_up' },
          { provider_account_id: 'pa-3', integration_id: 'google', kind: 'key', key: 'key_missing', removal: 'key_not_removed' },
          { provider_account_id: 'pa-4', integration_id: 'xai', kind: 'key', key: 'key_unreadable', removal: 'home_not_removed' },
          { provider_account_id: 'pa-5', integration_id: 'openrouter', kind: 'key', key: 'not_looked_at', replacement: 'start_given_up' },
        ],
        runtimes: [
          { runtime_id: 'rt-1', provider_account_id: 'pa-1', integration_id: 'openai' },
          { runtime_id: 'rt-orphan', provider_account_id: 'pa-missing' },
        ],
      },
    })

    expect(decodeRelayProviderAccounts({
      accounts: [{ providerAccountId: 'pa-bad', integrationId: 'openai', kind: '%future added value', blocked: null }],
      runtimes: [],
    }).ok).toBe(false)
    expect(decodeRelayProviderAccounts({
      accounts: [{ providerAccountId: 'pa-bad', integrationId: 'openai', kind: 'LOGIN', blocked: '%future added value' }],
      runtimes: [],
    }).ok).toBe(false)

    const integrationsRes = decodeRelayPersonIntegrations([
      {
        integrationId: 'openai',
        displayName: 'OpenAI',
        connect: ['LOGIN', 'KEY'],
        models: [{ model: 'gpt-5', efforts: [], thinkingSwitch: false }],
        calls: { __typename: 'PersonIntegrationCallsAllowed', allowed: true },
      },
      {
        integrationId: 'a1',
        displayName: 'A1',
        connect: ['KEY'],
        models: [],
        calls: { __typename: 'PersonIntegrationCallsRefused', refusal: 'NATIVE_UNPUBLISHED' },
      },
      {
        integrationId: 'a2',
        displayName: 'A2',
        connect: ['LOGIN'],
        models: [],
        calls: { __typename: 'PersonIntegrationCallsRefused', refusal: 'NATIVE_TOOLS_REACH_OTHER_HOMES' },
      },
      {
        integrationId: 'a3',
        displayName: 'A3',
        connect: [],
        models: [],
        calls: { __typename: 'PersonIntegrationCallsRefused', refusal: 'NATIVE_TOOLS_REACH_PERSON_HOMES' },
      },
      {
        integrationId: 'a4',
        displayName: 'A4',
        connect: [],
        models: [],
        calls: { __typename: 'PersonIntegrationCallsRefused', refusal: 'PERSON_HOMES_UNREAD' },
      },
    ])
    expect(integrationsRes).toEqual({
      ok: true,
      value: {
        integrations: [
          { integration_id: 'openai', display_name: 'OpenAI', connect: ['login', 'key'], models: [{ model: 'gpt-5', efforts: [], thinkingSwitch: false }], calls: 'allowed' },
          { integration_id: 'a1', display_name: 'A1', connect: ['key'], models: [], calls: 'refused', refusal: 'native_unpublished' },
          { integration_id: 'a2', display_name: 'A2', connect: ['login'], models: [], calls: 'refused', refusal: 'native_tools_reach_other_homes' },
          { integration_id: 'a3', display_name: 'A3', connect: [], models: [], calls: 'refused', refusal: 'native_tools_reach_person_homes' },
          { integration_id: 'a4', display_name: 'A4', connect: [], models: [], calls: 'refused', refusal: 'person_homes_unread' },
        ],
      },
    })

    expect(decodeRelayPersonIntegrations([
      {
        integrationId: 'bad-connect',
        displayName: 'Bad',
        connect: ['%future added value'],
        models: [],
        calls: { __typename: 'PersonIntegrationCallsAllowed', allowed: true },
      },
    ]).ok).toBe(false)
    expect(decodeRelayPersonIntegrations([
      {
        integrationId: 'bad-refusal',
        displayName: 'Bad',
        connect: ['KEY'],
        models: [],
        calls: { __typename: 'PersonIntegrationCallsRefused', refusal: '%future added value' },
      },
    ]).ok).toBe(false)
    expect(decodeRelayPersonIntegrations([
      {
        integrationId: 'bad-union',
        displayName: 'Bad',
        connect: ['KEY'],
        models: [],
        calls: { __typename: '%other' },
      },
    ]).ok).toBe(false)
  })

  it('leads only Admins to the shared accounts on the Models screen', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const operation = graphqlOperation(url, init)
      if (operation === 'ProviderAccountsReadQuery') {
        return jsonResponse({ data: { providerAccounts: { accounts: [], runtimes: [] } } })
      }
      if (operation === 'IntegrationsReadQuery') {
        return jsonResponse({ data: { personIntegrations: [] } })
      }
      return jsonResponse({})
    }) as typeof fetch

    const onNavigate = vi.fn()
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-admin' })
    render(html`<${ProviderAccountsTab} onNavigate=${onNavigate} />`, { container })
    const link = await waitFor(() => {
      const btn = container.querySelector<HTMLButtonElement>('[data-testid="goto-models"]')
      expect(btn).not.toBeNull()
      return btn!
    })
    fireEvent.click(link)
    expect(onNavigate).toHaveBeenCalledWith('/models')

    render(null, { container })
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'worker', csrfToken: 'csrf-worker' })
    render(html`<${ProviderAccountsTab} onNavigate=${onNavigate} />`, { container })
    await waitFor(() => {
      expect(container.querySelector('[data-testid="personal-provider-accounts-section"]')).not.toBeNull()
    })
    expect(container.querySelector('[data-testid="goto-models"]')).toBeNull()
  })
})
