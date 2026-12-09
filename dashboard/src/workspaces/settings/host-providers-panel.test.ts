// @vitest-environment jsdom
import { html } from '../../lib/html'
import { render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  authSession,
  releaseAllViewStreams,
  resetAuthStateForTests,
  resetObserverStateForTests,
  resourceCache,
} from '../../core'
import { makeSignedInSession } from '../../test-support/auth-session'
import { HostProvidersPanel } from './host-providers-panel'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

async function flushUi(ms = 25): Promise<void> {
  await new Promise((resolve) => setTimeout(resolve, ms))
}

const buttons = (root: ParentNode) => [...root.querySelectorAll<HTMLButtonElement>('button')]

describe('Settings → 제공자 (HostProvidersPanel)', () => {
  let container: HTMLDivElement
  let originalFetch: typeof globalThis.fetch

  beforeEach(() => {
    originalFetch = globalThis.fetch
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
    resetObserverStateForTests()
    releaseAllViewStreams()
    resourceCache.clearAll()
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

  it('refuses to save a host key when runtime/config/raw names no source_revision, and never makes one up', async () => {
    const adminPosts: string[] = []
    let hostInventoryRead = false
    let hostRawConfigRead = false
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (init?.method === 'POST') {
        adminPosts.push(url)
        return jsonResponse({ ok: true })
      }
      if (url.startsWith('/api/v1/runtime/config/raw')) {
        hostRawConfigRead = true
        return jsonResponse({})
      }
      if (url.startsWith('/api/v1/setup/inventory')) {
        hostInventoryRead = true
        return jsonResponse({ integrations: [{ id: 'openai', display_name: 'OpenAI', setup_support: 'full' }] })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${HostProvidersPanel} onNavigate=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(hostInventoryRead).toBe(true)
      expect(hostRawConfigRead).toBe(true)
    })
    const openBtn = await vi.waitFor(() => {
      const btn = buttons(container).find((b) => b.textContent?.includes('+ API 키 등록'))
      expect(btn).toBeDefined()
      return btn!
    })
    openBtn.click()

    const form = await vi.waitFor(() => {
      const f = container.querySelector<HTMLFormElement>('[data-testid="host-key-form"]')
      expect(f).not.toBeNull()
      return f!
    })
    const pw = form.querySelector('input[type="password"]') as HTMLInputElement
    pw.value = 'sk-admin-test'
    pw.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi(10)
    form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
    await vi.waitFor(() => {
      expect(container.textContent).toContain('source_revision')
    })

    expect(adminPosts).toEqual([])
  })

  it('routes Admin Host CLI OAuth to /api/v1/setup/host-accounts/login, never the personal login route', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-host-oauth' })
    const loginUrls: string[] = []
    let inventoryLoaded = false
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if ((url.startsWith('/api/v1/setup/host-accounts/login') || url.startsWith('/api/v1/setup/accounts/login'))
        && init?.method === 'POST') {
        loginUrls.push(url)
        const stream = new ReadableStream<Uint8Array>({
          start(controller) {
            controller.enqueue(new TextEncoder().encode(
              `event: started\ndata: ${JSON.stringify({ login_id: 'host-login-1', integration_id: 'openai', status: 'running' })}\n\n`,
            ))
            init.signal?.addEventListener('abort', () => controller.close(), { once: true })
          },
        })
        return new Response(stream, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
      }
      if (url.startsWith('/api/v1/setup/inventory')) {
        inventoryLoaded = true
        return jsonResponse({
          integrations: [{ id: 'openai', display_name: 'OpenAI', setup_support: 'full', enabled: true }],
          account_emails: [],
        })
      }
      if (url.startsWith('/api/v1/runtime/config/raw')) return jsonResponse({ source_revision: 'rev-1', content: '' })
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${HostProvidersPanel} onNavigate=${vi.fn()} />`, { container })
    await vi.waitFor(() => expect(inventoryLoaded).toBe(true))
    const hostOAuthBtn = await vi.waitFor(() => {
      const btn = container.querySelector<HTMLButtonElement>('[data-testid="host-cli-oauth-openai"]')
      expect(btn).not.toBeNull()
      return btn!
    })
    hostOAuthBtn.click()
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="setup-login-panel"]')?.textContent).toContain('host-login-1')
    })
    expect(loginUrls).toEqual(['/api/v1/setup/host-accounts/login?auth_hints=1'])
  })

  it('surfaces a malformed /api/v1/setup/inventory payload as an alert instead of an empty inventory', async () => {
    let integrations: unknown = 'oops'
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/api/v1/setup/inventory') return jsonResponse({ integrations, account_emails: [] })
      if (url === '/api/v1/runtime/config/raw') return jsonResponse({ source_revision: 'rev-1' })
      return jsonResponse({})
    }) as typeof fetch

    // integrations is not an array
    render(html`<${HostProvidersPanel} onNavigate=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.textContent).toContain('제공자 자격 증명 조회 실패')
      expect(container.textContent).toContain('integrations')
    })

    // integrations: [null] must NOT crash render; must surface role="alert"
    render(null, { container })
    resourceCache.clearAll()
    integrations = [null]
    render(html`<${HostProvidersPanel} onNavigate=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      const alert = container.querySelector('[role="alert"]')
      expect(alert?.textContent).toContain('제공자 자격 증명 조회 실패')
      expect(alert?.textContent).toContain('integrations[0]')
    })
  })

  it('gives an Admin the host inventory with a CLI login per provider, and sends no admin read for a Worker', async () => {
    const seenUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      seenUrls.push(url)
      if (url.startsWith('/api/v1/runtime/config/raw')) {
        return jsonResponse({ source_revision: 'rev-admin-1', content: '[runtime]\n' })
      }
      if (url.startsWith('/api/v1/setup/inventory')) {
        return jsonResponse({
          integrations: [{ id: 'openai', display_name: 'OpenAI', setup_support: 'full', enabled: true }],
          account_emails: [],
        })
      }
      return jsonResponse({ error: 'unexpected route' }, 404)
    }) as typeof fetch

    authSession.value = makeSignedInSession({
      accountId: 'admin-rt',
      email: 'admin@example.com',
      displayName: 'Admin',
      role: 'admin',
      csrfToken: 'csrf-rt',
    })
    render(html`<${HostProvidersPanel} onNavigate=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(seenUrls.some((u) => u.includes('/api/v1/setup/inventory'))).toBe(true)
      expect(seenUrls.some((u) => u.includes('/api/v1/runtime/config/raw'))).toBe(true)
      expect(container.querySelector('[data-testid="host-provider-inventory-section"]')).not.toBeNull()
      expect(container.querySelector('[data-testid="host-cli-oauth-openai"]')).not.toBeNull()
    })
    // The host panel holds no personal accounts: those are Account → 제공자 계정.
    expect(container.querySelector('[data-testid="personal-provider-accounts-section"]')).toBeNull()

    // A Worker skips the CanAdmin setup/inventory and raw config reads and gets no host login.
    seenUrls.length = 0
    render(null, { container })
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({
      accountId: 'worker-rt',
      email: 'worker@example.com',
      displayName: 'Worker',
      role: 'worker',
      csrfToken: 'csrf-worker',
    })
    render(html`<${HostProvidersPanel} onNavigate=${vi.fn()} />`, { container })
    await flushUi(50)
    expect(seenUrls.some((u) => u.includes('/api/v1/setup/inventory'))).toBe(false)
    expect(seenUrls.some((u) => u.includes('/api/v1/runtime/config/raw'))).toBe(false)
    expect(container.querySelector('[data-testid="host-cli-oauth-openai"]')).toBeNull()
  })
})
