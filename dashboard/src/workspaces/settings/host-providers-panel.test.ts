// @vitest-environment jsdom
import { graphqlOperation } from '../../test-support/graphql-request'
import { html } from '../../lib/html'
import { fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  authSession,
  releaseAllViewStreams,
  resetAuthStateForTests,
  resetObserverStateForTests,
  resourceCache,
} from '../../core'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import * as observer from '../../core/observer'
import { makeSignedInSession } from '../../test-support/auth-session'
import { HostProvidersPanel } from './host-providers-panel'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

function gqlIntegration(
  id: string,
  displayName: string,
  opts: {
    readonly enabled?: boolean
    readonly setupSupport?: string
    readonly apiKeyWritable?: boolean
    readonly httpCatalogModelsAvailable?: boolean
  } = {},
) {
  const enabled = opts.enabled ?? true
  const apiKeyWritable = opts.apiKeyWritable ?? true
  return {
    integrationId: id,
    displayName,
    protocol: null,
    origin: 'RUNTIME_CONFIG',
    setupSupport: opts.setupSupport ?? 'EXISTING_BINDING',
    enabled,
    credentialKind: null,
    hostLogin: 'UNAVAILABLE',
    configuredRuntimeIds: [],
    apiKeyWritable,
    httpCatalogModelsAvailable: opts.httpCatalogModelsAvailable ?? (enabled && apiKeyWritable),
  }
}

function gqlSetupInventory(
  integrations: unknown = [gqlIntegration('openai', 'OpenAI')],
  accountEmails: readonly unknown[] = [],
) {
  return { data: { setupInventory: { defaultRuntimeId: null, integrations, accountEmails } } }
}

function gqlConfigRaw(sourceRevision: string | null) {
  return { data: { runtimeConfigRaw: { sourceRevision } } }
}

async function flushUi(ms = 25): Promise<void> {
  await new Promise((resolve) => setTimeout(resolve, ms))
}

const buttons = (root: ParentNode) => [...root.querySelectorAll<HTMLButtonElement>('button')]

describe('Settings → Providers & Models (HostProvidersPanel)', () => {
  let container: HTMLDivElement
  let originalFetch: typeof globalThis.fetch

  beforeEach(() => {
    originalFetch = globalThis.fetch
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
    resetObserverStateForTests()
    releaseAllViewStreams()
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    releaseAllViewStreams()
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    globalThis.fetch = originalFetch
    vi.restoreAllMocks()
  })

  const drawWithInventory = async (integrations: readonly unknown[]) => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const op = graphqlOperation(input, init)
      if (op === 'SetupInventoryReadQuery') return jsonResponse(gqlSetupInventory(integrations))
      if (op === 'HostProvidersPanelRuntimeConfigRawQuery') return jsonResponse(gqlConfigRaw('rev-1'))
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${HostProvidersPanel} onNavigate=${vi.fn()} onSaved=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelectorAll('[data-testid="host-provider-row"]').length).toBe(integrations.length)
    })
    return buttons(container).find((b) => b.textContent?.trim() === '+ API 키 등록')!
  }
  const cliRow = { ...gqlIntegration('codex_cli', 'Codex'), protocol: 'codex-app-server', hostLogin: 'SIGN_IN', apiKeyWritable: false }

  it('starts the header key form on a provider the server writes a key into, past a CLI one', async () => {
    const open = await drawWithInventory([cliRow, gqlIntegration('zai', 'ZAI')])
    expect(open.disabled).toBe(false)
    open.click()
    const form = await vi.waitFor(() => {
      const f = container.querySelector<HTMLFormElement>('[data-testid="host-key-form"]')
      expect(f).not.toBeNull()
      return f!
    })
    const select = form.querySelector<HTMLSelectElement>('select')!
    expect(select.value).toBe('zai')
    expect(form.textContent).not.toContain('CLI OAuth 로그인 시작')
  })

  it('keeps the header key button off when no provider takes a key', async () => {
    const open = await drawWithInventory([cliRow])
    expect(open.disabled).toBe(true)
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
      const op = graphqlOperation(url, init)
      if (op === 'HostProvidersPanelRuntimeConfigRawQuery') {
        hostRawConfigRead = true
        return jsonResponse(gqlConfigRaw(''))
      }
      if (op === 'SetupInventoryReadQuery') {
        hostInventoryRead = true
        return jsonResponse(gqlSetupInventory())
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${HostProvidersPanel} onNavigate=${vi.fn()} onSaved=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(hostInventoryRead).toBe(true)
      expect(hostRawConfigRead).toBe(true)
    })
    const openBtn = await vi.waitFor(() => {
      const btn = buttons(container).find((b) => b.textContent?.includes('+ API 키 등록'))
      expect(btn?.disabled).toBe(false)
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
              `event: started\ndata: ${JSON.stringify({ login_id: 'host-login-1', integration_id: 'codex_cli', status: 'running' })}\n\n`,
            ))
            init.signal?.addEventListener('abort', () => controller.close(), { once: true })
          },
        })
        return new Response(stream, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
      }
      const op = graphqlOperation(url, init)
      if (op === 'SetupInventoryReadQuery') {
        inventoryLoaded = true
        return jsonResponse(gqlSetupInventory([cliRow]))
      }
      if (op === 'HostProvidersPanelRuntimeConfigRawQuery') return jsonResponse(gqlConfigRaw('rev-1'))
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${HostProvidersPanel} onNavigate=${vi.fn()} onSaved=${vi.fn()} />`, { container })
    await vi.waitFor(() => expect(inventoryLoaded).toBe(true))
    const hostOAuthBtn = await vi.waitFor(() => {
      const btn = container.querySelector<HTMLButtonElement>('[data-testid="host-cli-oauth-codex_cli"]')
      expect(btn).not.toBeNull()
      return btn!
    })
    hostOAuthBtn.click()
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="setup-login-panel"]')?.textContent).toContain('host-login-1')
    })
    expect(loginUrls).toEqual(['/api/v1/setup/host-accounts/login?auth_hints=1'])
  })

  it('adds a new Claude Code account: one button signs in, then the chosen models are declared', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-add-account' })
    const loginBodies: unknown[] = []
    const addBodies: unknown[] = []
    let modelReads = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.startsWith('/api/v1/setup/host-accounts/login') && init?.method === 'POST') {
        loginBodies.push(JSON.parse(String(init.body)))
        const events = [
          `event: started\ndata: ${JSON.stringify({ login_id: 'add-login-1', integration_id: 'claude-code', status: 'running' })}\n\n`,
          `event: complete\ndata: ${JSON.stringify({ login_id: 'add-login-1', integration_id: 'claude-code', status: 'complete', authentication: 'authenticated', account_ref: 'ref-1' })}\n\n`,
        ]
        const stream = new ReadableStream<Uint8Array>({
          start(controller) {
            for (const event of events) controller.enqueue(new TextEncoder().encode(event))
            controller.close()
          },
        })
        return new Response(stream, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
      }
      if (url === '/api/v1/setup/host-accounts/models/claude-code') {
        modelReads += 1
        if (modelReads === 1) return jsonResponse({ error: 'model catalog unavailable' }, 503)
        return jsonResponse({
          integration_id: 'claude-code',
          account_availability_verified: false,
          models: [
            { id: 'claude-opus-5-5', max_context: 1_000_000, supports_image_input: true },
            { id: 'claude-sonnet-5-5', max_context: 1_000_000, supports_image_input: null },
          ],
        })
      }
      if (url === '/api/v1/setup/host-accounts/add' && init?.method === 'POST') {
        addBodies.push(JSON.parse(String(init.body)))
        return jsonResponse({ ok: true, provider_id: 'claude_code_1a2b3c4d', runtime_ids: ['claude_code_1a2b3c4d.claude-sonnet-5-5_aa'], commit: {} })
      }
      const op = graphqlOperation(url, init)
      if (op === 'SetupInventoryReadQuery') {
        return jsonResponse(gqlSetupInventory([
          gqlIntegration('openai', 'OpenAI'),
          { ...gqlIntegration('claude-code', 'Claude Code', { setupSupport: 'NEW_CONNECTION' }), protocol: 'claude-code', origin: 'MASC_INTEGRATION', hostLogin: 'ADD_ACCOUNT', enabled: null, apiKeyWritable: false },
        ]))
      }
      if (op === 'HostProvidersPanelRuntimeConfigRawQuery') return jsonResponse(gqlConfigRaw('rev-1'))
      return jsonResponse({})
    }) as typeof fetch

    const onSaved = vi.fn()
    render(html`<${HostProvidersPanel} onNavigate=${vi.fn()} onSaved=${onSaved} />`, { container })
    const addButton = await vi.waitFor(() => {
      const btn = container.querySelector<HTMLButtonElement>('[data-testid="host-account-new-claude-code"]')
      expect(btn).not.toBeNull()
      return btn!
    })
    expect(container.querySelector('[data-testid="host-account-new-openai"]')).toBeNull()
    addButton.click()

    // A failed catalog read keeps the signed-in login: reading again offers
    // the same login's models, and no second login can replace it meanwhile.
    const retry = await vi.waitFor(() => {
      const btn = container.querySelector<HTMLButtonElement>('[data-testid="host-account-models-retry"]')
      expect(btn).not.toBeNull()
      return btn!
    })
    expect(addButton.disabled).toBe(true)
    expect(container.querySelector<HTMLButtonElement>('[data-testid="host-cli-oauth-claude-code"]')?.disabled).toBe(true)
    retry.click()

    const picker = await vi.waitFor(() => {
      const group = container.querySelector<HTMLElement>('[data-testid="host-account-models"]')
      expect(group?.querySelectorAll('input[type="checkbox"]').length).toBe(2)
      return group!
    })
    expect(loginBodies).toEqual([{ integration_id: 'claude-code' }])
    const add = picker.querySelector<HTMLButtonElement>('[data-testid="host-account-add"]')!
    expect(add.disabled).toBe(true)
    fireEvent.click(picker.querySelectorAll<HTMLInputElement>('input[type="checkbox"]')[1]!)
    await vi.waitFor(() => expect(add.disabled).toBe(false))
    add.click()

    await vi.waitFor(() => expect(container.querySelector('[data-testid="host-account-models"]')).toBeNull())
    expect(addBodies).toEqual([{ login_id: 'add-login-1', models: ['claude-sonnet-5-5'] }])
    expect(onSaved).toHaveBeenCalled()
    expect(modelReads).toBe(2)
    expect(loginBodies).toHaveLength(1)
  })

  it('offers the models of a login the receipt read finds complete after the stream dropped', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-add-account' })
    let modelReads = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.startsWith('/api/v1/setup/host-accounts/login') && init?.method === 'POST') {
        const started = `event: started\ndata: ${JSON.stringify({ login_id: 'add-login-2', integration_id: 'codex', status: 'running' })}\n\n`
        const stream = new ReadableStream<Uint8Array>({
          start(controller) {
            controller.enqueue(new TextEncoder().encode(started))
            controller.close()
          },
        })
        return new Response(stream, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
      }
      if (url === '/api/v1/setup/host-accounts/login/add-login-2') {
        return jsonResponse({ login_id: 'add-login-2', integration_id: 'codex', status: 'complete', authentication: 'authenticated', account_ref: 'ref-2' })
      }
      if (url === '/api/v1/setup/host-accounts/models/codex') {
        modelReads += 1
        return jsonResponse({
          integration_id: 'codex',
          account_availability_verified: false,
          models: [{ id: 'gpt-6.1-sol', max_context: 500_000, supports_image_input: true }],
        })
      }
      const op = graphqlOperation(url, init)
      if (op === 'SetupInventoryReadQuery') {
        return jsonResponse(gqlSetupInventory([
          { ...gqlIntegration('codex', 'Codex', { setupSupport: 'NEW_CONNECTION' }), protocol: 'codex-app-server', origin: 'MASC_INTEGRATION', hostLogin: 'ADD_ACCOUNT', enabled: null, apiKeyWritable: false },
        ]))
      }
      if (op === 'HostProvidersPanelRuntimeConfigRawQuery') return jsonResponse(gqlConfigRaw('rev-1'))
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${HostProvidersPanel} onNavigate=${vi.fn()} onSaved=${vi.fn()} />`, { container })
    const addButton = await vi.waitFor(() => {
      const btn = container.querySelector<HTMLButtonElement>('[data-testid="host-account-new-codex"]')
      expect(btn).not.toBeNull()
      return btn!
    })
    addButton.click()
    const refresh = await vi.waitFor(() => {
      const btn = container.querySelector<HTMLButtonElement>('[data-testid="setup-login-panel"] [data-label="영수증 상태 새로고침"]')
      expect(btn).not.toBeNull()
      return btn!
    })
    expect(container.querySelector('[data-testid="host-account-models"]')).toBeNull()
    refresh.click()
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="host-account-models"]')?.querySelectorAll('input[type="checkbox"]').length).toBe(1)
    })
    refresh.click()
    await flushUi()
    expect(modelReads).toBe(1)
  })

  it('surfaces a malformed Query.setupInventory payload as an alert instead of an empty inventory', async () => {
    let integrations: unknown = 'oops'
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const op = graphqlOperation(url, init)
      if (op === 'SetupInventoryReadQuery') return jsonResponse(gqlSetupInventory(integrations, []))
      if (op === 'HostProvidersPanelRuntimeConfigRawQuery') return jsonResponse(gqlConfigRaw('rev-1'))
      return jsonResponse({})
    }) as typeof fetch

    // integrations is not an array
    render(html`<${HostProvidersPanel} onNavigate=${vi.fn()} onSaved=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.textContent).toContain('제공자 자격 증명 조회 실패')
      expect(container.textContent).toContain('integrations')
    })

    // integrations: [null] must NOT crash render; must surface role="alert"
    render(null, { container })
    resourceCache.clearAll()
    integrations = [null]
    render(html`<${HostProvidersPanel} onNavigate=${vi.fn()} onSaved=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      const alert = container.querySelector('[role="alert"]')
      expect(alert?.textContent).toContain('제공자 자격 증명 조회 실패')
      expect(alert?.textContent).toContain('integrations[0]')
    })
  })

  it('gives an Admin the host inventory with a CLI login per provider, and sends no admin read for a Worker', async () => {
    const seenOps: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const op = graphqlOperation(url, init)
      if (op) seenOps.push(op)
      if (op === 'HostProvidersPanelRuntimeConfigRawQuery') {
        return jsonResponse(gqlConfigRaw('rev-admin-1'))
      }
      if (op === 'SetupInventoryReadQuery') {
        return jsonResponse(gqlSetupInventory([gqlIntegration('openai', 'OpenAI'), cliRow]))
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
    render(html`<${HostProvidersPanel} onNavigate=${vi.fn()} onSaved=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(seenOps).toContain('SetupInventoryReadQuery')
      expect(seenOps).toContain('HostProvidersPanelRuntimeConfigRawQuery')
      expect(container.querySelector('[data-testid="host-provider-inventory-section"]')).not.toBeNull()
      expect(container.querySelector('[data-testid="host-cli-oauth-codex_cli"]')).not.toBeNull()
      expect(container.querySelector('[data-testid="host-add-models-openai"]')).not.toBeNull()
    })
    // The host panel holds no personal accounts: those are Account → 제공자 계정.
    expect(container.querySelector('[data-testid="personal-provider-accounts-section"]')).toBeNull()

    // A Worker skips the CanAdmin setupInventory and runtimeConfigRaw reads and gets no host login.
    seenOps.length = 0
    render(null, { container })
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({
      accountId: 'worker-rt',
      email: 'worker@example.com',
      displayName: 'Worker',
      role: 'worker',
      csrfToken: 'csrf-worker',
    })
    render(html`<${HostProvidersPanel} onNavigate=${vi.fn()} onSaved=${vi.fn()} />`, { container })
    await flushUi(50)
    expect(seenOps).not.toContain('SetupInventoryReadQuery')
    expect(seenOps).not.toContain('HostProvidersPanelRuntimeConfigRawQuery')
    expect(container.querySelector('[data-testid="host-cli-oauth-openai"]')).toBeNull()
    // Nothing of the host panel shows, not even its key button.
    expect(container.querySelector('[data-testid="host-provider-inventory-section"]')).toBeNull()
    expect(buttons(container).some((b) => b.textContent?.includes('API 키 등록'))).toBe(false)
  })

  it('tells the surface around it after a host key save, so Settings reads runtime.toml again', async () => {
    const credentialBodies: unknown[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/setup/credential' && init?.method === 'POST') {
        credentialBodies.push(JSON.parse(String(init.body)))
        return jsonResponse({ ok: true })
      }
      const op = graphqlOperation(url, init)
      if (op === 'HostProvidersPanelRuntimeConfigRawQuery') return jsonResponse(gqlConfigRaw('rev-save-1'))
      if (op === 'SetupInventoryReadQuery') {
        return jsonResponse(gqlSetupInventory())
      }
      return jsonResponse({})
    }) as typeof fetch
    const onSaved = vi.fn()

    render(html`<${HostProvidersPanel} onNavigate=${vi.fn()} onSaved=${onSaved} />`, { container })
    await vi.waitFor(() => expect(container.querySelector('[data-testid="host-add-models-openai"]')).not.toBeNull())
    await flushUi()
    buttons(container).find((b) => b.textContent?.trim() === 'API 키')!.click()
    await flushUi()
    const form = container.querySelector<HTMLFormElement>('[data-testid="host-key-form"]')!
    const secret = form.querySelector<HTMLInputElement>('input[type="password"]')!
    secret.value = 'sk-host-new'
    secret.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi()
    form.requestSubmit()

    await vi.waitFor(() => expect(onSaved).toHaveBeenCalledOnce())
    expect(credentialBodies).toEqual([{ provider_id: 'openai', secret: 'sk-host-new', source_revision: 'rev-save-1' }])
    expect(container.querySelector('[data-testid="host-key-form"]')).toBeNull()
  })

  it.each([false, true])('protects the submitted form through the write and restores only its own focus (moved=%s)', async (moved) => {
    let finish!: () => void
    const pending = new Promise<void>((done) => { finish = done })
    let writes = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/setup/credential' && init?.method === 'POST') {
        writes += 1
        await pending
        return jsonResponse({ ok: true })
      }
      const op = graphqlOperation(url, init)
      if (op === 'HostProvidersPanelRuntimeConfigRawQuery') return jsonResponse(gqlConfigRaw('rev-a'))
      if (op === 'SetupInventoryReadQuery') {
        return jsonResponse(gqlSetupInventory(['alpha', 'beta'].map((id) => gqlIntegration(id, id))))
      }
      return jsonResponse({})
    }) as typeof fetch
    const onSaved = vi.fn()
    const view = render(html`<${HostProvidersPanel} onNavigate=${vi.fn()} onSaved=${onSaved} />`, { container })
    const opener = await view.findByRole('button', { name: /API 키 · alpha/ })
    const other = view.getByRole('button', { name: /API 키 · beta/ })
    // A user opens the provider's line before its buttons are on screen.
    opener.closest('details')!.open = true
    fireEvent.click(opener)
    const form = view.getByTestId('host-key-form') as HTMLFormElement
    expect(form.contains(document.activeElement)).toBe(true)
    fireEvent.input(form.querySelector('input[type="password"]')!, { target: { value: 'demo' } })
    fireEvent.submit(form)
    await vi.waitFor(() => expect(writes).toBe(1))
    expect(document.activeElement).toBe(form)
    expect(form.querySelector('input:enabled,button:enabled')).toBeNull()
    expect(other.matches(':disabled')).toBe(true)
    fireEvent.submit(form)
    fireEvent.click(other)
    const outside = view.getAllByRole('button', { name: /Open Config Key/ })[0]!
    if (moved) outside.focus()
    finish()
    await vi.waitFor(() => expect(onSaved).toHaveBeenCalledOnce())
    expect(writes).toBe(1)
    expect(document.activeElement).toBe(moved ? outside : opener)
    expect(other.matches(':disabled')).toBe(false)
  })

  it('gives focus to the register button when the line holding the opener was closed', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const op = graphqlOperation(input, init)
      if (op === 'HostProvidersPanelRuntimeConfigRawQuery') return jsonResponse(gqlConfigRaw('rev-a'))
      if (op === 'SetupInventoryReadQuery') return jsonResponse(gqlSetupInventory([gqlIntegration('alpha', 'alpha')]))
      return jsonResponse({})
    }) as typeof fetch
    const view = render(html`<${HostProvidersPanel} onNavigate=${vi.fn()} onSaved=${vi.fn()} />`, { container })
    const opener = await view.findByRole('button', { name: /API 키 · alpha/ })
    const line = opener.closest('details')!
    line.open = true
    fireEvent.click(opener)
    line.open = false
    fireEvent.click(buttons(view.getByTestId('host-key-form')).find((b) => b.textContent?.trim() === '닫기')!)
    await vi.waitFor(() => expect(view.queryByTestId('host-key-form')).toBeNull())
    expect(document.activeElement?.textContent?.trim()).toBe('+ API 키 등록')
  })

  it('reads the inventory again when the observer stream names it, and not for other topics', async () => {
    const listeners: Array<(frame: observer.ObserverFrame) => void> = []
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      listeners.push(listener)
      return () => {
        const at = listeners.indexOf(listener)
        if (at >= 0) listeners.splice(at, 1)
      }
    })
    let inventoryReads = 0
    let revisionReads = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const op = graphqlOperation(url, init)
      if (op === 'SetupInventoryReadQuery') {
        inventoryReads += 1
        return jsonResponse(gqlSetupInventory([gqlIntegration('openai', 'OpenAI', { enabled: inventoryReads === 1 })]))
      }
      if (op === 'HostProvidersPanelRuntimeConfigRawQuery') {
        revisionReads += 1
        return jsonResponse(gqlConfigRaw(`rev-sse-${revisionReads}`))
      }
      return jsonResponse({})
    }) as typeof fetch
    const emit = (event: string) => {
      resourceCache.invalidateTopics([event])
      for (const listener of [...listeners]) listener({ id: null, event, data: {}, raw: '' })
    }

    render(html`<${HostProvidersPanel} onNavigate=${vi.fn()} onSaved=${vi.fn()} />`, { container })
    const section = () => container.querySelector('[data-testid="host-provider-inventory-section"]')?.textContent ?? ''
    // The first read has the provider on; a line says 「비활성」 only when it is off.
    await vi.waitFor(() => expect(section()).toContain('OpenAI'))
    expect(section()).not.toContain('비활성')
    expect(listeners.length).toBeGreaterThan(0)

    expect(revisionReads).toBe(1)

    emit('keeper_turn')
    await flushUi(600)
    expect(inventoryReads).toBe(1)
    expect(revisionReads).toBe(1)

    emit('setup_inventory')
    await vi.waitFor(() => expect(section()).toContain('비활성'), { timeout: 2000 })
    expect(inventoryReads).toBe(2)
    // A runtime.toml commit elsewhere comes as such a frame: the revision is read again too.
    expect(revisionReads).toBe(2)
  })

  it('reads the revision again after the server refuses a save, so the retry goes with the current one', async () => {
    const sentRevisions: unknown[] = []
    let revisionReads = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/setup/credential' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as { source_revision: string }
        sentRevisions.push(body.source_revision)
        return body.source_revision === 'rev-old'
          ? jsonResponse({ error: 'Connection settings changed. Refresh before applying an API key.' }, 400)
          : jsonResponse({ ok: true })
      }
      const op = graphqlOperation(url, init)
      if (op === 'HostProvidersPanelRuntimeConfigRawQuery') {
        revisionReads += 1
        return jsonResponse(gqlConfigRaw(revisionReads === 1 ? 'rev-old' : 'rev-new'))
      }
      if (op === 'SetupInventoryReadQuery') {
        return jsonResponse(gqlSetupInventory())
      }
      return jsonResponse({})
    }) as typeof fetch
    const onSaved = vi.fn()

    render(html`<${HostProvidersPanel} onNavigate=${vi.fn()} onSaved=${onSaved} />`, { container })
    await vi.waitFor(() => expect(container.querySelector('[data-testid="host-add-models-openai"]')).not.toBeNull())
    await vi.waitFor(() => expect(revisionReads).toBe(1))
    buttons(container).find((b) => b.textContent?.trim() === 'API 키')!.click()
    await flushUi()
    const form = () => container.querySelector<HTMLFormElement>('[data-testid="host-key-form"]')!
    const secret = form().querySelector<HTMLInputElement>('input[type="password"]')!
    secret.value = 'sk-host-retry'
    secret.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi()

    form().requestSubmit()
    await vi.waitFor(() => expect(container.querySelector('[role="alert"]')?.textContent).toContain('키 저장 실패'))
    await vi.waitFor(() => expect(revisionReads).toBe(2))
    await flushUi()
    form().requestSubmit()

    await vi.waitFor(() => expect(onSaved).toHaveBeenCalledOnce())
    expect(sentRevisions).toEqual(['rev-old', 'rev-new'])
  })

  async function mountLogin() {
    let loginStream!: ReadableStreamDefaultController<Uint8Array>
    const pending: ((response: Response) => void)[] = []
    const send = (event: string, status?: string) => {
      const payload = status ? { login_id: 'host-cancel-1', integration_id: 'codex', status } : {}
      loginStream.enqueue(new TextEncoder().encode(`event: ${event}\ndata: ${JSON.stringify(payload)}\n\n`))
    }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/setup/host-accounts/login?auth_hints=1' && init?.method === 'POST') {
        const stream = new ReadableStream<Uint8Array>({
          start(controller) {
            loginStream = controller
            send('started', 'running')
            init.signal?.addEventListener('abort', () => controller.close(), { once: true })
          },
        })
        return new Response(stream, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
      }
      if (url.startsWith('/api/v1/setup/host-accounts/login/host-cancel-1/')) {
        return new Promise<Response>((resolve) => { pending.push(resolve) })
      }
      if (url === '/api/v1/setup/host-accounts/unused') return jsonResponse({ accounts: [] })
      const op = graphqlOperation(url, init)
      if (op === 'SetupInventoryReadQuery') {
        return jsonResponse(gqlSetupInventory([
          { ...gqlIntegration('codex', 'Codex', { setupSupport: 'NEW_CONNECTION' }), protocol: 'codex-app-server', origin: 'MASC_INTEGRATION', hostLogin: 'ADD_ACCOUNT', enabled: null, apiKeyWritable: false },
        ]))
      }
      if (op === 'HostProvidersPanelRuntimeConfigRawQuery') return jsonResponse(gqlConfigRaw('rev-cancel-1'))
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${HostProvidersPanel} onNavigate=${vi.fn()} onSaved=${vi.fn()} />`, { container })
    const opener = await vi.waitFor(() => {
      const btn = container.querySelector<HTMLButtonElement>('[data-testid="host-cli-oauth-codex"]')
      expect(btn).not.toBeNull()
      return btn!
    })
    const formLogin = () => container.querySelector<HTMLButtonElement>('[data-testid="host-account-new-codex"]')!
    expect(formLogin().disabled).toBe(false)

    opener.closest('details')!.open = true
    opener.focus()
    opener.click()
    await vi.waitFor(() => expect(container.querySelector('[data-testid="setup-login-panel"]')?.textContent).toContain('host-cancel-1'))
    expect(formLogin().disabled).toBe(true)
    const panel = container.querySelector<HTMLElement>('[data-testid="setup-login-panel"]')!
    const cancel = () => buttons(panel).find((b) => b.textContent?.trim() === '로그인 취소')!.click()
    const reply = async (status: number) => {
      const respond = await vi.waitFor(() => {
        expect(pending).toHaveLength(1)
        return pending[0]!
      })
      pending.shift()
      respond(jsonResponse(status === 202 ? { accepted: true } : { error: 'control refused' }, status))
      await flushUi()
    }
    return { formLogin, panel, cancel, send, reply, opener }
  }

  it('frees the key form login button only when the stream confirms cancellation', async () => {
    const { formLogin, panel, cancel, send, reply, opener } = await mountLogin()
    expect(document.activeElement).toBe(panel.querySelector('h3'))
    buttons(panel).find((b) => b.textContent?.trim() === '로그인 취소')!.focus()
    cancel()
    await reply(202)
    expect(formLogin().disabled).toBe(true)
    expect(panel.textContent).not.toContain('cancelled')
    expect(panel.querySelector('[role="status"]')?.textContent).toContain('기다리고')
    send('error', 'cancelled')
    await vi.waitFor(() => expect(formLogin().disabled).toBe(false))
    expect(panel.textContent).toContain('cancelled')
    expect(document.activeElement).toBe(panel.querySelector('[role="status"]'))
    expect(panel.querySelector('form')).toBeNull()
    expect(container.querySelector('[role="alert"]')).toBeNull()
    buttons(panel).find((b) => b.textContent?.trim() === '닫기')!.click()
    await vi.waitFor(() => expect(document.activeElement).toBe(opener))
  })

  it.each([404, 409])('keeps the stream and draft when cancellation is refused with %s', async (status) => {
    const { formLogin, panel, cancel, reply } = await mountLogin()
    const input = panel.querySelector<HTMLInputElement>('input')!
    fireEvent.input(input, { target: { value: 'unsent draft' } })
    cancel()
    await reply(status)
    expect(formLogin().disabled).toBe(true)
    expect(panel.textContent).toContain('running')
    expect(panel.querySelector('input')?.value).toBe('unsent draft')
    expect(container.querySelector('[role="alert"]')?.textContent).toContain('control refused')
  })

  it.each([202, 409])('keeps a completed login when a late cancel responds with %s', async (status) => {
    const { formLogin, panel, cancel, send, reply } = await mountLogin()
    cancel()
    send('complete', 'complete')
    await vi.waitFor(() => expect(panel.textContent).toContain('complete'))
    await reply(status)
    expect(panel.textContent).toContain('complete')
    const picker = container.querySelector('[data-testid="host-account-models"]')
    if (picker) buttons(picker).find((b) => b.textContent?.trim() === '닫기')?.click()
    await vi.waitFor(() => expect(formLogin().disabled).toBe(false))
    expect(container.textContent).not.toContain('control refused')
  })

  it.each(['input_ready', 'http'])('allows the first response and keeps focus when %s arrives first', async (first) => {
    const { panel, send, reply } = await mountLogin()
    const input = panel.querySelector<HTMLInputElement>('input')!
    const submit = panel.querySelector<HTMLButtonElement>('button[type="submit"]')!
    const enter = buttons(panel).find((b) => b.textContent?.trim() === 'Enter 전송')!
    input.focus()
    fireEvent.input(input, { target: { value: 'first draft' } })
    fireEvent.click(submit)
    expect(enter.disabled).toBe(true)
    if (first === 'input_ready') {
      send('input_ready')
      await flushUi()
      expect(enter.disabled).toBe(true)
      await reply(202)
    } else {
      await reply(202)
      expect(enter.disabled).toBe(true)
      send('input_ready')
    }
    await vi.waitFor(() => expect(enter.disabled).toBe(false))
    expect(input.value).toBe('')
    expect(document.activeElement).toBe(input)
    fireEvent.input(input, { target: { value: 'second draft' } })
    submit.focus()
    fireEvent.click(submit)
    await reply(409)
    expect(input.value).toBe('second draft')
    expect(submit.disabled).toBe(false)
    expect(document.activeElement).toBe(input)
  })

  it('onboards an undeclared catalog HTTP provider (OpenAI) with key and selected catalog models', async () => {
    const addBodies: unknown[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/setup/host-providers/models/openai') {
        return jsonResponse({
          provider_id: 'openai',
          display_name: 'OpenAI',
          declared: false,
          declared_models: [],
          account_availability_verified: false,
          models: [
            { id: 'gpt-5.5', label: 'gpt-5.5', max_context: 1_050_000, default_reasoning_effort: 'high', supports_image_input: true },
            { id: 'gpt-4o', label: 'gpt-4o', max_context: 128_000, default_reasoning_effort: null, supports_image_input: true },
          ],
        })
      }
      if (url === '/api/v1/setup/host-providers/add' && init?.method === 'POST') {
        addBodies.push(JSON.parse(String(init.body)))
        return jsonResponse({
          ok: true,
          provider_id: 'openai',
          runtime_ids: ['openai.openai-gpt-5-5', 'openai.openai-gpt-4o'],
          commit: {},
        })
      }
      const op = graphqlOperation(url, init)
      if (op === 'SetupInventoryReadQuery') {
        return jsonResponse(gqlSetupInventory([
          {
            integrationId: 'openai',
            displayName: 'openai',
            protocol: 'openai-compatible-http',
            origin: 'AGENT_CORE_CATALOG',
            setupSupport: 'NEW_CONNECTION',
            enabled: null,
            credentialKind: null,
            hostLogin: 'UNAVAILABLE',
            configuredRuntimeIds: [],
            apiKeyWritable: false,
            httpCatalogModelsAvailable: true,
          },
        ]))
      }
      if (op === 'HostProvidersPanelRuntimeConfigRawQuery') return jsonResponse(gqlConfigRaw('rev-1'))
      return jsonResponse({})
    }) as typeof fetch

    const onSaved = vi.fn()
    render(html`<${HostProvidersPanel} onNavigate=${vi.fn()} onSaved=${onSaved} />`, { container })
    const openBtn = await vi.waitFor(() => {
      const btn = buttons(container).find((b) => b.textContent?.trim() === '+ API 키 등록')
      expect(btn?.disabled).toBe(false)
      return btn!
    })
    openBtn.click()

    const form = await vi.waitFor(() => {
      const f = container.querySelector<HTMLFormElement>('[data-testid="host-key-form"]')
      expect(f).not.toBeNull()
      return f!
    })
    const select = form.querySelector<HTMLSelectElement>('select')!
    expect(select.value).toBe('openai')
    const checkboxes = await vi.waitFor(() => {
      const boxes = [...form.querySelectorAll<HTMLInputElement>('input[type="checkbox"]')]
      expect(boxes).toHaveLength(2)
      return boxes
    })
    fireEvent.click(checkboxes[0]!)
    fireEvent.click(checkboxes[1]!)
    const pw = form.querySelector<HTMLInputElement>('input[type="password"]')!
    fireEvent.input(pw, { target: { value: 'sk-proj-test' } })
    fireEvent.submit(form)

    await vi.waitFor(() => expect(onSaved).toHaveBeenCalledOnce())
    expect(addBodies).toEqual([{
      provider_id: 'openai',
      secret: 'sk-proj-test',
      models: ['gpt-5.5', 'gpt-4o'],
    }])
    expect(container.querySelector('[data-testid="host-key-form"]')).toBeNull()
  })

  it('adds additional catalog models to a declared HTTP provider without re-entering a key', async () => {
    const modelBodies: unknown[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/setup/host-providers/models/openai') {
        return jsonResponse({
          provider_id: 'openai',
          display_name: 'OpenAI',
          declared: true,
          declared_models: ['gpt-5.5'],
          account_availability_verified: false,
          models: [
            { id: 'gpt-5.5', label: 'gpt-5.5', max_context: 1_050_000, default_reasoning_effort: 'high', supports_image_input: true },
            { id: 'gpt-4o-mini', label: 'gpt-4o-mini', max_context: 128_000, default_reasoning_effort: null, supports_image_input: true },
          ],
        })
      }
      if (url === '/api/v1/setup/host-providers/models' && init?.method === 'POST') {
        modelBodies.push(JSON.parse(String(init.body)))
        return jsonResponse({
          ok: true,
          provider_id: 'openai',
          runtime_ids: ['openai.openai-gpt-4o-mini'],
          commit: {},
        })
      }
      const op = graphqlOperation(url, init)
      if (op === 'SetupInventoryReadQuery') return jsonResponse(gqlSetupInventory([gqlIntegration('openai', 'OpenAI')]))
      if (op === 'HostProvidersPanelRuntimeConfigRawQuery') return jsonResponse(gqlConfigRaw('rev-1'))
      return jsonResponse({})
    }) as typeof fetch

    const onSaved = vi.fn()
    render(html`<${HostProvidersPanel} onNavigate=${vi.fn()} onSaved=${onSaved} />`, { container })
    const addModelBtn = await vi.waitFor(() => {
      const btn = container.querySelector<HTMLButtonElement>('[data-testid="host-add-models-openai"]')
      expect(btn).not.toBeNull()
      return btn!
    })
    addModelBtn.closest('details')!.open = true
    fireEvent.click(addModelBtn)

    const form = await vi.waitFor(() => container.querySelector<HTMLFormElement>('[data-testid="host-key-form"]')!)
    expect(form.querySelector('input[type="password"]')).toBeNull()
    const checkboxes = await vi.waitFor(() => {
      const boxes = [...form.querySelectorAll<HTMLInputElement>('input[type="checkbox"]')]
      expect(boxes).toHaveLength(2)
      return boxes
    })
    expect(checkboxes[0]!.disabled).toBe(true)
    expect(checkboxes[0]!.checked).toBe(true)
    fireEvent.click(checkboxes[1]!)
    fireEvent.submit(form)

    await vi.waitFor(() => expect(onSaved).toHaveBeenCalledOnce())
    expect(modelBodies).toEqual([{ provider_id: 'openai', models: ['gpt-4o-mini'] }])
  })

  it('exposes runtime quick-navigation links to lanes, quotas, efficiency, and personal BYOK accounts', async () => {
    const onNavigate = vi.fn()
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const op = graphqlOperation(input, init)
      if (op === 'SetupInventoryReadQuery') return jsonResponse(gqlSetupInventory([gqlIntegration('openai', 'OpenAI')]))
      if (op === 'HostProvidersPanelRuntimeConfigRawQuery') return jsonResponse(gqlConfigRaw('rev-1'))
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${HostProvidersPanel} onNavigate=${onNavigate} onSaved=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="host-provider-scope-badge"]')?.textContent).toContain('runtime.toml')
    })
    const nav = container.querySelector('nav[aria-label="런타임 관련 화면"]')!
    buttons(nav).forEach((btn) => btn.click())
    expect(onNavigate.mock.calls.map((call) => call[0])).toEqual([
      '/observability/model-lanes',
      '/observability/quotas',
      '/observability/efficiency',
      '/account/providers',
    ])
  })

  it('clears the entered secret when switching providers, keeps add_models for catalog providers, and gates nous vs ollama_cloud', async () => {
    const modelFetches: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.startsWith('/api/v1/setup/host-providers/models/')) {
        modelFetches.push(url)
        const id = url.split('/').pop()!
        return jsonResponse({
          provider_id: id,
          display_name: id,
          declared: true,
          declared_models: [],
          account_availability_verified: false,
          models: [{ id: `${id}-model`, label: `${id}-model`, max_context: 128_000, default_reasoning_effort: null, supports_image_input: null }],
        })
      }
      const op = graphqlOperation(url, init)
      if (op === 'SetupInventoryReadQuery') {
        return jsonResponse(gqlSetupInventory([
          gqlIntegration('openai', 'OpenAI'),
          gqlIntegration('zai', 'Z.AI'),
          gqlIntegration('custom_proxy', 'Custom Proxy', { httpCatalogModelsAvailable: false }),
          {
            integrationId: 'nous',
            displayName: 'nous',
            protocol: 'openai-compatible-http',
            origin: 'AGENT_CORE_CATALOG',
            setupSupport: 'NEW_CONNECTION',
            enabled: null,
            credentialKind: null,
            hostLogin: 'UNAVAILABLE',
            configuredRuntimeIds: [],
            apiKeyWritable: false,
            httpCatalogModelsAvailable: false,
          },
          {
            integrationId: 'ollama_cloud',
            displayName: 'ollama_cloud',
            protocol: 'ollama-http',
            origin: 'AGENT_CORE_CATALOG',
            setupSupport: 'NEW_CONNECTION',
            enabled: null,
            credentialKind: null,
            hostLogin: 'UNAVAILABLE',
            configuredRuntimeIds: [],
            apiKeyWritable: false,
            httpCatalogModelsAvailable: true,
          },
        ]))
      }
      if (op === 'HostProvidersPanelRuntimeConfigRawQuery') return jsonResponse(gqlConfigRaw('rev-1'))
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${HostProvidersPanel} onNavigate=${vi.fn()} onSaved=${vi.fn()} />`, { container })
    const openBtn = await vi.waitFor(() => {
      const btn = buttons(container).find((b) => b.textContent?.trim() === '+ API 키 등록')
      expect(btn?.disabled).toBe(false)
      return btn!
    })
    openBtn.click()

    const form = await vi.waitFor(() => {
      const f = container.querySelector<HTMLFormElement>('[data-testid="host-key-form"]')
      expect(f).not.toBeNull()
      return f!
    })
    const select = form.querySelector<HTMLSelectElement>('select')!
    const optionValues = [...select.querySelectorAll('option')].map((opt) => opt.value)
    expect(optionValues).not.toContain('nous')
    expect(optionValues).toContain('ollama_cloud')

    // Entering a secret for openai and switching to zai must clear the secret.
    const pw = form.querySelector<HTMLInputElement>('input[type="password"]')!
    fireEvent.input(pw, { target: { value: 'sk-openai-only' } })
    expect(pw.value).toBe('sk-openai-only')
    fireEvent.change(select, { target: { value: 'zai' } })
    await vi.waitFor(() => expect(select.value).toBe('zai'))
    expect(form.querySelector<HTMLInputElement>('input[type="password"]')!.value).toBe('')

    // Entering add_models on zai and switching to openai preserves add_models and reloads openai's models.
    buttons(form).find((b) => b.textContent?.trim() === '+ 카탈로그 모델 추가')!.click()
    await vi.waitFor(() => expect(modelFetches).toContain('/api/v1/setup/host-providers/models/zai'))
    fireEvent.change(select, { target: { value: 'openai' } })
    await vi.waitFor(() => expect(modelFetches).toContain('/api/v1/setup/host-providers/models/openai'))
    expect(form.querySelector('input[type="password"]')).toBeNull()

    // Switching to a non-catalog custom HTTP provider drops back to rotate_key and hides the catalog button.
    fireEvent.change(select, { target: { value: 'custom_proxy' } })
    await vi.waitFor(() => expect(form.querySelector('input[type="password"]')).not.toBeNull())
    expect(buttons(form).some((b) => b.textContent?.includes('카탈로그 모델 추가'))).toBe(false)
  })
})
