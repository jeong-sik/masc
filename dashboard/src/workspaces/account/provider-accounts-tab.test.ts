// @vitest-environment jsdom
import { html } from '../../lib/html'
import { render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  authSession,
  bumpSessionEpoch,
  releaseAllViewStreams,
  resetAuthStateForTests,
  resetObserverStateForTests,
  resourceCache,
} from '../../core'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makeSignedInSession, makeSignedOutSession } from '../../test-support/auth-session'
import { AccountWorkspace } from './index'
import { ProviderAccountsTab } from './provider-accounts-tab'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

async function flushUi(ms = 25): Promise<void> {
  await new Promise((resolve) => setTimeout(resolve, ms))
}

const CODEX_INTEGRATION = {
  integration_id: 'openai_codex',
  display_name: 'OpenAI Codex',
  connect: ['login', 'key'],
  models: ['gpt-5-codex'],
  calls: 'allowed',
} as const

function verifiedBody(runtimeId: string) {
  return {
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
  buttonNamed(root, '검증')!.click()
  await vi.waitFor(() => expect(buttonNamed(root, '검증하기')?.disabled).toBe(false))
  buttonNamed(root, '검증하기')!.click()
}

describe('Account → 제공자 계정 (ProviderAccountsTab)', () => {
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

  it.each(['receipt received', 'receipt lost', 'rollback failed', 'session expired'] as const)('verifies an account and handles the key registration result (%s)', async outcome => {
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
          return jsonResponse(newAccount)
        }
        if (url === '/api/v1/setup/accounts/verify') return jsonResponse(verifiedBody('pa-codex-01.gpt-5-codex'))
        return jsonResponse({ ok: true })
      }
      if (url.startsWith('/api/v1/auth/provider-accounts')) {
        return jsonResponse({
          provider_accounts: [{
            provider_account_id: 'pa-codex-01',
            integration_id: 'openai_codex',
            kind: 'login',
          }, ...(registered ? [newAccount] : [])],
          runtimes: [],
        })
      }
      if (url.startsWith('/api/v1/auth/integrations')) {
        return jsonResponse({ integrations: [CODEX_INTEGRATION] })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${ProviderAccountsTab} />`, { container })

    // The tab is the list itself: no disclosure to open first.
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="personal-provider-accounts-section"]')?.textContent)
        .toContain('내 제공자 계정 (1)')
    }, { timeout: 3000 })
    expect(container.textContent).not.toContain('pa-codex-01')

    // Verify account sends exact 2-member { provider_account_id, model }
    await runCheck(container)
    await flushUi(30)

    expect(postBodies[0]).toEqual({
      url: '/api/v1/setup/accounts/verify',
      body: { provider_account_id: 'pa-codex-01', model: 'gpt-5-codex' },
    })

    // Register API key sends exact { integration_id, key } (NOT api_key!)
    buttons(container).find((b) => b.textContent?.includes('+ API 키 등록'))!.click()
    await flushUi(15)

    const form = container.querySelector('[data-testid="personal-key-form"]') as HTMLFormElement
    // A signed-in person picks the provider from the key-capable integrations;
    // there is no free-text provider id.
    expect(form.querySelector('input[type="text"]')).toBeNull()
    const providerSelect = form.querySelector('select') as HTMLSelectElement
    expect(providerSelect.value).toBe('openai_codex')
    const pwInput = form.querySelector('input[type="password"]') as HTMLInputElement
    pwInput.value = 'sk-test-1234'
    pwInput.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi(10)

    form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
    await flushUi(30)

    expect(postBodies[1]).toEqual({
      url: '/api/v1/setup/accounts/key',
      body: { integration_id: 'openai_codex', key: 'sk-test-1234' },
    })

    if (outcome === 'session expired') {
      try {
        await vi.waitFor(() => {
          expect(authReads).toBe(1)
          expect(form.isConnected).toBe(false)
        })
        expect(postBodies.filter(request => request.url === '/api/v1/setup/accounts/key')).toHaveLength(1)
      } finally {
        finishAuthRead()
      }
      await vi.waitFor(() => expect(authSession.peek().kind).toBe('account_changed'))
      return
    }
    await vi.waitFor(() => expect(container.querySelectorAll('[data-testid="provider-account-row"]')).toHaveLength(2))
    expect(postBodies.filter(request => request.url === '/api/v1/setup/accounts/key')).toHaveLength(1)
    if (outcome === 'receipt lost') {
      expect(container.textContent).toContain('개인 API 키가 등록됐는지 확인하지 못했어요.')
      expect(form.querySelector<HTMLInputElement>('input[type="password"]')?.value).toBe('')
    } else if (outcome === 'rollback failed') {
      expect(container.textContent).toContain('The account could not be removed. (계정 pa-key-02)')
    } else {
      expect(form.isConnected).toBe(false)
    }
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
      if (url.startsWith('/api/v1/auth/provider-accounts')) {
        return jsonResponse({
          provider_accounts: [{
            provider_account_id: 'pa-worker-1',
            integration_id: 'openai_codex',
            kind: 'login',
          }],
          runtimes: [],
        })
      }
      if (url.startsWith('/api/v1/auth/integrations')) {
        return jsonResponse({
          integrations: [{
            integration_id: 'openai_codex',
            display_name: 'OpenAI Codex',
            connect: ['login', 'key'],
            models: ['gpt-5-codex'],
          }],
        })
      }
      if (url === '/api/v1/setup/accounts/login?auth_hints=1' && init?.method === 'POST') {
        const signal = init.signal!
        loginSignals.push(signal)
        const stream = new ReadableStream<Uint8Array>({
          start(controller) {
            controller.enqueue(new TextEncoder().encode(
              `event: started\ndata: ${JSON.stringify({ login_id: 'worker-login-1', integration_id: 'openai_codex', status: 'running' })}\n\n`,
            ))
            signal.addEventListener('abort', () => controller.close(), { once: true })
          },
        })
        return new Response(stream, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${ProviderAccountsTab} />`, { container })
    await vi.waitFor(() => expect(buttonNamed(container, 'Re-auth')).toBeDefined())

    // A worker never hits admin-only setup/inventory or runtime/config/raw
    expect(seenUrls.some((u) => u.includes('/api/v1/setup/inventory'))).toBe(false)
    expect(seenUrls.some((u) => u.includes('/api/v1/runtime/config/raw'))).toBe(false)

    // A worker CAN start own-provider OAuth via Manage_own_provider (server_login_http.ml:592)
    buttonNamed(container, 'Re-auth')!.click()
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="setup-login-panel"]')?.textContent).toContain('worker-login-1')
    })
    expect(loginSignals).toHaveLength(1)
    expect(loginSignals[0]!.aborted).toBe(false)

    // Sign-out / epoch change immediately aborts the active login stream and clears the receipt
    authSession.value = makeSignedOutSession({ google: true, github: false })
    bumpSessionEpoch()
    await flushUi(30)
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
    await flushUi(30)
    expect(buttons(container).some((b) => b.textContent?.includes('+ API 키 등록'))).toBe(false)
    expect(buttonNamed(container, 'Re-auth')).toBeUndefined()
    expect(signedOutSeen).toEqual([])

    // The tab mounted on its own while signed out reads nothing either.
    render(null, { container })
    render(html`<${ProviderAccountsTab} />`, { container })
    await flushUi(30)
    expect(signedOutSeen).toEqual([])
  })

  it('surfaces an inline decode alert when /api/v1/auth/integrations payload is malformed', async () => {
    authSession.value = makeSignedInSession({
      accountId: 'acct-worker-bad-integ',
      email: 'worker@example.com',
      displayName: 'Worker',
      role: 'worker',
      csrfToken: 'csrf-w',
    })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/api/v1/auth/provider-accounts') {
        return jsonResponse({ accounts: [] })
      }
      if (url === '/api/v1/auth/integrations') {
        return jsonResponse({ integrations: 'not-an-array' })
      }
      return jsonResponse({})
    }) as typeof fetch

    // A person with no account sees the alert with no click: the tab has no disclosure.
    render(html`<${ProviderAccountsTab} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelector('[role="alert"]')?.textContent).toContain('제공자 연동 목록 조회 실패')
      expect(container.textContent).toContain('integrations')
    })
  })

  it('offers Re-auth only on login accounts and remove only on key accounts', async () => {
    authSession.value = makeSignedInSession({
      accountId: 'acc-r5',
      email: 'ops@example.com',
      displayName: 'Ops',
      role: 'admin',
      csrfToken: 'csrf-r5',
    })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/api/v1/auth/provider-accounts')) {
        return jsonResponse({
          provider_accounts: [
            { provider_account_id: 'pa-login', integration_id: 'openai', kind: 'login', status: 'active' },
            { provider_account_id: 'pa-key', integration_id: 'anthropic', kind: 'key', key: 'sk-***', status: 'active' },
          ],
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${ProviderAccountsTab} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelectorAll('[data-testid="provider-account-row"]')).toHaveLength(2)
    })
    // The integrations were not read, so a row is named by its provider id.
    const rowOf = (provider: string) => [...container.querySelectorAll('[data-testid="provider-account-row"]')]
      .find((row) => row.textContent?.includes(provider))!
    const labels = (provider: string) => buttons(rowOf(provider)).map((b) => b.textContent?.trim())
    expect(labels('openai')).toEqual(['검증', 'Re-auth'])
    expect(labels('anthropic')).toEqual(['검증', '제거'])
    // The list sends no state of a login account: nothing claims it works.
    expect(rowOf('openai').textContent).not.toContain('active')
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
      if (url === '/api/v1/setup/accounts/login?auth_hints=1' && init?.method === 'POST') {
        const receipt = { login_id: 'nomodel-1', integration_id: 'codex', account_ref: 'pa-new' }
        return new Response(
          `event: started\ndata: ${JSON.stringify({ ...receipt, status: 'running' })}\n\n`
            + `event: complete\ndata: ${JSON.stringify({ ...receipt, status: 'complete', authentication: 'verified' })}\n\n`,
          { status: 200, headers: { 'Content-Type': 'text/event-stream' } },
        )
      }
      if (url.includes('/api/v1/auth/provider-accounts')) {
        return jsonResponse({ provider_accounts: [{ provider_account_id: 'pa-old', integration_id: 'codex', kind: 'login' }] })
      }
      if (url.includes('/api/v1/auth/integrations')) {
        // Every binding of the provider is withheld: the server lists no model.
        return jsonResponse({ integrations: [{ integration_id: 'codex', display_name: 'Codex', connect: ['login'], models: [] }] })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${ProviderAccountsTab} />`, { container })
    await vi.waitFor(() => expect(container.querySelectorAll('[data-testid="provider-account-row"]')).toHaveLength(1))
    buttonNamed(container, '검증')!.click()
    await vi.waitFor(() => expect(container.querySelector<HTMLInputElement>('input[aria-label="검증할 모델"]')?.value).toBe(''))
    expect(buttonNamed(container, '검증하기')?.disabled).toBe(true)

    buttons(container).find((b) => b.textContent?.trim() === 'Re-auth')!.click()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="setup-login-panel"]')?.textContent).toContain('complete'))
    await flushUi(50)
    expect(verifyBodies).toEqual([])
  })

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
      { ok: true },
      verifiedBody('pa-codex-01.gpt-5-codex'),
    ]

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/setup/accounts/verify' && init?.method === 'POST') {
        return jsonResponse(verifyPayloads.shift() ?? {})
      }
      if (url.startsWith('/api/v1/auth/provider-accounts')) {
        return jsonResponse({
          provider_accounts: [{
            provider_account_id: 'pa-codex-01',
            integration_id: 'openai_codex',
            kind: 'key',
          }],
          runtimes: [],
        })
      }
      if (url.startsWith('/api/v1/auth/integrations')) {
        return jsonResponse({ integrations: [CODEX_INTEGRATION] })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${ProviderAccountsTab} />`, { container })

    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="personal-provider-accounts-section"]')?.textContent)
        .toContain('내 제공자 계정 (1)')
    })

    const clickVerify = () => runCheck(container)

    // 1. HTTP 200 with verification.status === "failed" -> error banner + error toast, NO green success
    await clickVerify()
    await vi.waitFor(() => {
      expect(container.querySelector('[role="alert"]')?.textContent).toContain('The provider refused the API key of this account.')
    })
    expect(shellToasts.value.some((t) => t.tone === 'success')).toBe(false)
    expect(shellToasts.value.at(-1)?.tone).toBe('error')
    expect(shellToasts.value.at(-1)?.message).toContain('The provider refused the API key of this account.')

    // 2. HTTP 200 with verification.status === "unavailable" -> error banner + error toast, NO green success
    await clickVerify()
    await vi.waitFor(() => {
      expect(container.querySelector('[role="alert"]')?.textContent).toContain('The configured client reports no sign-in.')
    })
    expect(shellToasts.value.some((t) => t.tone === 'success')).toBe(false)
    expect(shellToasts.value.at(-1)?.tone).toBe('error')

    // 3. HTTP 200 with malformed payload -> fail-closed error banner + error toast, NO green success
    await clickVerify()
    await vi.waitFor(() => {
      expect(container.querySelector('[role="alert"]')?.textContent).toContain('서버 검증 응답 형식을 읽지 못했습니다.')
    })
    expect(shellToasts.value.some((t) => t.tone === 'success')).toBe(false)
    expect(shellToasts.value.at(-1)?.tone).toBe('error')

    // 4. HTTP 200 with verification.status === "verified" + runtime -> clears error banner and emits green success toast
    await clickVerify()
    await vi.waitFor(() => {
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
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      seenUrls.push(url)
      if (url.startsWith('/api/v1/auth/provider-accounts')) return jsonResponse({ provider_accounts: [], runtimes: [] })
      if (url.startsWith('/api/v1/auth/integrations')) return jsonResponse({ integrations: [] })
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${AccountWorkspace} subroute="providers" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(seenUrls.some((u) => u.includes('/api/v1/auth/provider-accounts'))).toBe(true)
      expect(container.querySelector('[data-testid="personal-provider-accounts-section"]')).not.toBeNull()
    })
    // The personal tab holds no host inventory: that is Settings → Providers & Models.
    expect(container.querySelector('[data-testid="host-provider-inventory-section"]')).toBeNull()
    expect(seenUrls.some((u) => u.includes('/api/v1/setup/inventory'))).toBe(false)
  })
})
