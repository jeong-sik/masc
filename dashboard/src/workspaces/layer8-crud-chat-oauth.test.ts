// @vitest-environment jsdom
import { graphqlOperation, parseGraphqlRequest } from '../test-support/graphql-request'
import { toolSeriesGqlBody } from '../test-support/tool-series-graphql'
import {
  isKeepersRosterGqlUrl,
  makeKeepersRosterGqlEnvelope,
} from '../test-support/keepers-graphql'
import { html } from '../lib/html'
import { act, fireEvent, render, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  authSession,
  bumpSessionEpoch,
  extractDeviceCode,
  extractOAuthUrl,
  releaseAllViewStreams,
  resetAuthStateForTests,
  resetObserverStateForTests,
  resourceCache,
  startKeeperGithubDeviceFlow,
  startKeeperOAuthPopupFlow,
  streamSetupAccountLogin,
  stripAnsi,
  type ActiveKeeperOAuthFlow,
} from '../core'
import { resetRelayEnvironmentForTest } from '../core/relay-environment'
import { saveRuntimeSetupCredential } from '../api/dashboard-runtime'
import { runtimeTomlSourceGeneration } from '../lib/runtime-toml-source-generation'
import { RuntimeWorkspace } from './runtime/index'
import { makeSignedInSession, makeSignedOutSession } from '../test-support/auth-session'
import { RoutedScreen } from '../test-support/routed-screen'
import {
  parseChatMessageBlocks,
  shouldRenderChatEntry,
  DEFAULT_CHAT_BLOCK_PREFS,
} from './keepers/chat-blocks'
import { KeeperChatTab } from './keepers/keeper-chat-tab'
import { KeeperConfigTab } from './keepers/keeper-config-tab'
import type { ChatTranscriptEntry, KeeperRosterItem } from './keepers/types'
import { AccountWorkspace } from './account/index'
import { ProviderAccountsTab } from './account/provider-accounts-tab'

vi.mock('uplot', () => {
  class MockUPlot {
    width = 480
    constructor(_opts: unknown, _data: unknown, mount?: HTMLElement) {
      if (mount) {
        const el = document.createElement('div')
        el.className = 'uplot-mock'
        mount.appendChild(el)
      }
    }
    setData(): void {}
    setSize(): void {}
    destroy(): void {}
    static sync(key: string) {
      return { key }
    }
  }
  return { default: MockUPlot }
})

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

function emptyDashboardToolsGql() {
  return {
    data: {
      dashboardTools: {
        __typename: 'DashboardToolsReady',
        tools: [],
      },
    },
  }
}

function sseResponse(events: readonly { event: string; data: unknown }[]): Response {
  const payload = events
    .map((e) => `event: ${e.event}\ndata: ${JSON.stringify(e.data)}\n\n`)
    .join('')
  return new Response(payload, {
    status: 200,
    headers: { 'Content-Type': 'text/event-stream' },
  })
}

/** The two reads of Account → 모델 계정 for one signed-in Codex account: its row offers to sign in again. */
function signedInCodexGql(operation: string | null): Response | null {
  if (operation === 'ProviderAccountsReadQuery') {
    return jsonResponse({
      data: {
        providerAccounts: {
          accounts: [{ providerAccountId: 'acct-ref-77', integrationId: 'codex_subscription', kind: 'LOGIN', blocked: null }],
          runtimes: [],
        },
      },
    })
  }
  if (operation === 'IntegrationsReadQuery') {
    // The model an account is checked against is one the server lists for the integration.
    return jsonResponse({
      data: {
        personIntegrations: [{
          integrationId: 'codex_subscription',
          displayName: 'Codex Subscription',
          connect: ['LOGIN'],
          models: [{ model: 'gpt-5-codex', efforts: [], thinkingSwitch: false }],
          calls: { __typename: 'PersonIntegrationCallsAllowed', allowed: true },
        }],
      },
    })
  }
  return null
}

async function flushUi(ms = 35): Promise<void> {
  await new Promise((r) => setTimeout(r, ms))
}

function makeKeeper(name = 'code-reviewer-sister'): KeeperRosterItem {
  return {
    name,
    ownership: { kind: 'operator' },
    status: 'running',
    phase: 'idle',
    health: 'healthy',
    paused: false,
    keepalive_running: true,
    activation_mode: 'autonomous',
    runtime_id: 'claude-code',
    sandbox_profile: 'microvm',
    group: 'code',
    context_ratio: 0.42,
    context_tokens: 84_000,
    context_max: 200_000,
    context_unavailable_reason: null,
    attention: { state: 'clear' },
    runtime_blocker_summary: null,
    last_failure: null,
    directory_issue: null,
    turns_24h: 12,
    candle_balance_milli: '5000',
    portrait_equipment: {
      face: 'glasses',
      neck: 'bare_neck',
      head: 'crown',
      hand: 'empty_hand',
      base: 'no_dish',
      back: 'bare_back',
    },
    chat_control_token: 'ctrl-1',
    active_turn: null,
  }
}

describe('Layer 8 — Chat 3-Block Toggles & Zero-Manual Web OAuth', () => {
  let container: HTMLDivElement
  let originalFetch: typeof globalThis.fetch

  beforeEach(() => {
    originalFetch = globalThis.fetch
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    authSession.value = makeSignedInSession({
      role: 'admin',
      authMethods: { google: false, github: false, local_operator: true },
    })
    resetObserverStateForTests()
    releaseAllViewStreams()
    resourceCache.clearAll()
    window.localStorage.clear()
    vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockReturnValue(420)
    vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockReturnValue(900)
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

  it.each([
    '  <memory>Use this format in your reply.</memory>  ',
    '<thinking>Copy these tags verbatim.</thinking>',
    '{"tool_name":"example","args":{"query":"editor text"}}',
  ])('preserves literal user messages containing block syntax %s', (content) => {
    const message: ChatTranscriptEntry = { id: 'operator', role: 'user', content, ts: 100 }
    const blocks = parseChatMessageBlocks(message)
    expect(blocks.bodyText).toBe(content)
    expect(blocks.thinkingText).toBeNull()
    expect(blocks.memoryItems).toEqual([])
    expect(blocks.toolBlocks).toEqual([])
    expect(shouldRenderChatEntry(message, blocks, {
      thinking: 'hidden',
      tools: 'hidden',
      internal: 'hidden',
      broadcast: 'hidden',
    })).toBe(true)
  })

  it('announces a changed file for a saved credential, and distinguishes an unreadable receipt from a server refusal', async () => {
    const generation = runtimeTomlSourceGeneration.peek()
    globalThis.fetch = vi.fn()
      .mockResolvedValueOnce(jsonResponse({ error: 'stale revision' }, 400))
      .mockResolvedValueOnce(jsonResponse({}))
      .mockResolvedValueOnce(jsonResponse({ ok: true }))

    const refusal = await saveRuntimeSetupCredential('openai', 'fixture-secret', 'a'.repeat(64))
    expect(refusal).toMatchObject({ ok: false, outcomeUncertain: false })
    expect(runtimeTomlSourceGeneration.peek()).toBe(generation)

    const unknown = await saveRuntimeSetupCredential('openai', 'fixture-secret', 'a'.repeat(64))
    expect(unknown).toMatchObject({ ok: false, outcomeUncertain: true })
    expect(runtimeTomlSourceGeneration.peek()).toBe(generation + 1)

    const saved = await saveRuntimeSetupCredential('openai', 'fixture-secret', 'a'.repeat(64))
    expect(saved.ok).toBe(true)
    expect(runtimeTomlSourceGeneration.peek()).toBe(generation + 2)
  })

  it('preserves literal auxiliary tags in fenced assistant examples', () => {
    const content = [
      '<thinking>Inspecting the example.</thinking>',
      '```html',
      '<thinking>Literal markup</thinking>',
      '<memory>Literal content</memory>',
      '```',
    ].join('\n')
    const blocks = parseChatMessageBlocks({ id: 'example', role: 'assistant', content, ts: 100 })
    expect(blocks.thinkingText).toBe('Inspecting the example.')
    expect(blocks.memoryItems).toEqual([])
    expect(blocks.bodyText).toBe(content.slice(content.indexOf('```')))
  })

  it('(B) Chat 3-block toggles (Alt+T Thinking, Tools summary/full/hidden, Memory & Autonomous hidden/shown) render structured collapsible cards', async () => {
    const rawToolMsg: ChatTranscriptEntry = {
      id: 'm-tool',
      role: 'tool',
      toolName: 'masc_search',
      content: JSON.stringify({ tool_name: 'masc_search', args: { query: 'oauth' }, result: { hits: 3 } }),
      ts: 100,
    }
    const parsedTool = parseChatMessageBlocks(rawToolMsg)
    expect(parsedTool.toolBlocks).toHaveLength(1)
    expect(parsedTool.toolBlocks[0]!.name).toBe('masc_search')
    expect(shouldRenderChatEntry(rawToolMsg, parsedTool, { ...DEFAULT_CHAT_BLOCK_PREFS, tools: 'hidden' })).toBe(false)

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) {
        return jsonResponse({
          has_more: false,
          next_cursor: null,
          messages: [
            {
              id: 'm-1',
              role: 'assistant',
              content: [
                '<thinking>Checking **OAuth** routes carefully</thinking>',
                '**점검 완료** · `oauth` · [검토 링크](https://example.test/review)',
                '',
                '> *검토 근거*',
                '',
                '```json',
                '{"ok":true}',
                '```',
                '',
                '![결과 이미지](https://example.test/result.png)',
              ].join('\n'),
              tool_calls: [{ id: 'tc-1', name: 'rg_search', args: { pattern: 'oauth' }, result: '3 matches', status: 'ok' }],
              ts: 100,
            },
            {
              id: 'm-mem',
              role: 'system',
              kind: 'memory_recall',
              memory_recall: [{ claim: 'MASC runs on port 8935' }],
              content: '',
              ts: 101,
            },
            {
              id: 'm-auto',
              role: 'assistant',
              turn_kind: 'autonomous',
              content: JSON.stringify({ autonomous: true, summary: 'Patrolled open PRs', checked: 4 }),
              ts: 102,
            },
          ],
        })
      }
      if (url.includes('/chat/operations')) {
        return jsonResponse({
          schema: 'masc.keeper_chat_operations.list.v1', state: 'Queued', operations: [],
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${KeeperChatTab} keeper=${makeKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
      { container },
    )
    await vi.waitFor(() => expect(container.querySelector('[data-testid="chat-thinking-card"]')).not.toBeNull())

    // Defaults: Thinking collapsed (present, open=false), Tools summary (present, open=false), Memory/Autonomous hidden
    const thinkingCard = container.querySelector('[data-testid="chat-thinking-card"]') as HTMLDetailsElement
    expect(thinkingCard).not.toBeNull()
    expect(thinkingCard.open).toBe(false)
    expect(thinkingCard.querySelector('strong')?.textContent).toBe('OAuth')
    const body = container.querySelector('.kp-msg-body')!
    expect(body.querySelector('strong')?.textContent).toBe('점검 완료')
    expect(body.querySelector('a')?.getAttribute('href')).toBe('https://example.test/review')
    expect(body.querySelector('blockquote em')?.textContent).toBe('검토 근거')
    expect(body.querySelector('pre code')?.textContent).toContain('{"ok":true}')
    expect(body.querySelector('img')?.getAttribute('alt')).toBe('결과 이미지')
    expect(container.querySelector('[data-testid="chat-tool-card"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="chat-memory-card"]')).toBeNull()
    expect(container.querySelector('[data-testid="chat-autonomous-card"]')).toBeNull()
    // Open 표시 ▾ PopoverMenu; display menu shows hidden internal count (2)
    const displayMenuBtn = container.querySelector('[data-testid="chat-display-menu"]') as HTMLButtonElement
    expect(displayMenuBtn).not.toBeNull()
    displayMenuBtn.click()
    await flushUi(10)
    expect(container.querySelector('[data-testid="chat-toggle-internal"]')!.textContent).toContain('(2)')

    // Manually opening a collapsed <details> card persists across unrelated re-renders (never snapped shut)
    thinkingCard.open = true
    const btwToggleBtn = [...container.querySelectorAll('button')].find((b) =>
      b.textContent?.includes('/btw 사이드 질의'),
    ) as HTMLButtonElement
    btwToggleBtn.click()
    await flushUi(20)
    expect((container.querySelector('[data-testid="chat-thinking-card"]') as HTMLDetailsElement).open).toBe(true)

    // Alt+T cycles Thinking: collapsed -> expanded -> hidden
    window.dispatchEvent(new KeyboardEvent('keydown', { key: 't', altKey: true, bubbles: true }))
    await flushUi(20)
    expect((container.querySelector('[data-testid="chat-thinking-card"]') as HTMLDetailsElement).open).toBe(true)

    window.dispatchEvent(new KeyboardEvent('keydown', { key: 't', altKey: true, bubbles: true }))
    await flushUi(20)
    expect(container.querySelector('[data-testid="chat-thinking-card"]')).toBeNull()

    // Cycle Tools toggle: summary -> full (open=true) -> hidden (removed)
    const toolsBtn = container.querySelector('[data-testid="chat-toggle-tools"]') as HTMLButtonElement
    toolsBtn.click()
    await flushUi(20)
    expect((container.querySelector('[data-testid="chat-tool-card"]') as HTMLDetailsElement).open).toBe(true)
    toolsBtn.click()
    await flushUi(20)
    expect(container.querySelector('[data-testid="chat-tool-card"]')).toBeNull()

    // Toggle Memory/Internal: hidden -> shown reveals structured cards (not raw JSON dump!)
    const internalBtn = container.querySelector('[data-testid="chat-toggle-internal"]') as HTMLButtonElement
    internalBtn.click()
    await flushUi(20)
    expect(container.querySelector('[data-testid="chat-memory-card"]')!.textContent).toContain('MASC runs on port 8935')
    expect(container.querySelector('[data-testid="chat-autonomous-card"]')!.textContent).toContain('Patrolled open PRs')
  })

  it('(C-1) Provider CLI OAuth reads SSE stream, auto-opens URL, surfaces /input, and checks the account once the login completes', async () => {
    expect(stripAnsi('\x1b[32mhttps://auth.openai.com/device\x1b[0m')).toBe('https://auth.openai.com/device')
    expect(extractOAuthUrl('Visit \x1b[4mhttps://auth.openai.com/authorize?state=123\x1b[0m to continue.')).toBe(
      'https://auth.openai.com/authorize?state=123',
    )
    expect(extractDeviceCode('Enter one-time code: ABCD-1234 now')).toBe('ABCD-1234')

    const openedUrls: string[] = []
    vi.spyOn(window, 'open').mockImplementation((url) => {
      openedUrls.push(String(url))
      return { closed: false, close: vi.fn(), location: { href: '' } } as unknown as Window
    })

    const inputBodies: unknown[] = []
    const verifyBodies: unknown[] = []
    let releaseStream!: () => void
    const streamGate = new Promise<void>((r) => { releaseStream = r })

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const read = signedInCodexGql(graphqlOperation(url, init))
      if (read !== null) return read
      if (url === '/api/v1/setup/accounts/login?auth_hints=1' && init?.method === 'POST') {
        const encoder = new TextEncoder()
        const stream = new ReadableStream<Uint8Array>({
          async start(controller) {
            controller.enqueue(encoder.encode(
              `event: started\ndata: ${JSON.stringify({ login_id: 'login-77', integration_id: 'codex_subscription', status: 'running' })}\n\n`
              + `event: output\ndata: ${JSON.stringify({ stream: 'stdout', text: '\x1b[36mOpen https://auth.openai.com/device and enter code WXYZ-9876\x1b[0m\n' })}\n\n`,
            ))
            await streamGate
            controller.enqueue(encoder.encode(
              `event: complete\ndata: ${JSON.stringify({ login_id: 'login-77', integration_id: 'codex_subscription', status: 'complete', account_ref: 'acct-ref-77' })}\n\n`,
            ))
            controller.close()
          },
        })
        return new Response(stream, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
      }
      if (url === '/api/v1/setup/accounts/login/login-77/input' && init?.method === 'POST') {
        inputBodies.push(JSON.parse(String(init.body)))
        releaseStream()
        return jsonResponse({ accepted: true }, 202)
      }
      if (url === '/api/v1/setup/accounts/verify' && init?.method === 'POST') {
        verifyBodies.push(JSON.parse(String(init.body)))
        return jsonResponse({
          verification: {
            schema: 'masc.runtime_verification.v1',
            runtime_id: 'acct-ref-77.gpt-5-codex',
            model: 'gpt-5-codex',
            observed_model: 'gpt-5-codex',
            status: 'verified',
            checks: { response: true, tool_called: true, tool_roundtrip: true },
            failure: null,
          },
          runtime: { runtime_id: 'acct-ref-77.gpt-5-codex', record: 'made' },
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    // 1) Signing in again routes through /api/v1/setup/accounts/login* and checks the account via POST /api/v1/setup/accounts/verify on complete
    authSession.value = makeSignedInSession({
      accountId: 'u1',
      email: 'op@masc.dev',
      displayName: 'Operator',
      role: 'admin',
      csrfToken: 'csrf-123',
      workspaceId: 'ws-default',
    })
    render(html`<${ProviderAccountsTab} />`, { container })
    await flushUi(50)

    const reAuthBtn = [...container.querySelectorAll('button')].find((b) =>
      b.textContent?.trim() === '다시 로그인',
    ) as HTMLButtonElement
    expect(reAuthBtn).toBeDefined()
    reAuthBtn.click()
    await flushUi(50)

    expect(openedUrls).toEqual(['https://auth.openai.com/device'])
    expect(container.querySelector('[data-testid="setup-login-device-code"]')!.textContent).toBe('WXYZ-9876')

    const inputEl = container.querySelector('input[aria-label="CLI 로그인 응답 입력"]') as HTMLInputElement
    expect(inputEl).not.toBeNull()
    inputEl.value = 'paste-code-42'
    inputEl.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi(15)
    expect(verifyBodies).toEqual([])
    const sendBtn = container.querySelector('[data-testid="setup-login-input-form"] button[type="submit"]') as HTMLButtonElement
    sendBtn.click()
    await flushUi(60)

    expect(inputBodies).toEqual([{ kind: 'text', text: 'paste-code-42' }])
    expect(verifyBodies).toEqual([{ provider_account_id: 'acct-ref-77', model: 'gpt-5-codex', effort: null, thinking: null }])

    // 2) Premature EOF on setup login SSE invokes onError instead of silently stopping,
    //    and typed `auth_url`/`device_code` hints opt in via `?auth_hints=1`.
    const requestedHintUrls: string[] = []
    const hintUrls: string[] = []
    const hintCodes: string[] = []
    const hintRes = await streamSetupAccountLogin({
      integrationId: 'codex_subscription',
      fetchImpl: (async (input: RequestInfo | URL) => {
        requestedHintUrls.push(String(input))
        return sseResponse([
          { event: 'started', data: { login_id: 'login-hint', integration_id: 'codex_subscription', status: 'running' } },
          { event: 'auth_url', data: { url: 'https://auth.openai.com/authorize?state=h1' } },
          { event: 'device_code', data: { user_code: 'HINT-4321', verification_uri: 'https://auth.openai.com/device' } },
          { event: 'complete', data: { login_id: 'login-hint', integration_id: 'codex_subscription', status: 'complete' } },
        ])
      }) as unknown as typeof fetch,
      callbacks: {
        onAuthUrl: (u) => hintUrls.push(u),
        onDeviceCode: (c) => hintCodes.push(c),
      },
    })
    expect(requestedHintUrls).toEqual(['/api/v1/setup/accounts/login?auth_hints=1'])
    expect(hintUrls).toEqual(['https://auth.openai.com/authorize?state=h1', 'https://auth.openai.com/device'])
    expect(hintCodes).toEqual(['HINT-4321'])
    expect(hintRes.completed).toBe(true)

    const eofErrors: string[] = []
    const eofResult = await streamSetupAccountLogin({
      integrationId: 'codex_subscription',
      fetchImpl: (async () => sseResponse([
        { event: 'started', data: { login_id: 'login-cut', integration_id: 'codex_subscription', status: 'running' } },
        { event: 'output', data: { stream: 'stdout', text: 'Waiting…\n' } },
      ])) as unknown as typeof fetch,
      callbacks: {
        onError: (msg) => eofErrors.push(msg),
      },
    })
    expect(eofResult.completed).toBe(false)
    expect(eofResult.error).toContain('완료 확인 없이 종료')
    expect(eofErrors).toHaveLength(1)
  })

  it.each([
    ['output followed by EOF', [], false],
    ['an explicit error', [{ event: 'error', data: { message: 'login refused' } }], false],
    ['a complete frame for a different Keeper', [
      { event: 'complete', data: { observation: { ok: true, keeper: 'other', stored: { authenticated: true } } } },
    ], false],
    ['an effective credential without a stored login', [
      { event: 'complete', data: { observation: { ok: true, keeper: 'sangsu', stored: { authenticated: false }, effective: { authenticated: true } } } },
    ], false],
    ['a confirmed stored login', [
      { event: 'complete', data: { observation: { ok: true, keeper: 'sangsu', stored: { authenticated: true } } } },
    ], true],
  ] as const)('settles Keeper GitHub login once after %s', async (_label, terminal, succeeded) => {
    const settled = vi.fn()
    const update = vi.fn()
    const attach = vi.fn(async () => jsonResponse({ keeper: 'sangsu', provider: 'github', attached: true }))
    globalThis.fetch = attach
    startKeeperGithubDeviceFlow({
      keeper: 'sangsu',
      fetchImpl: async () => sseResponse([{ event: 'output', data: { stream: 'stdout', text: 'Waiting for login' } }, ...terminal]),
      onUpdate: update,
      onSettled: settled,
    })
    await vi.waitFor(() => expect(settled.mock.calls).toEqual([[succeeded]]))
    expect(attach).toHaveBeenCalledTimes(succeeded ? 1 : 0)
    expect(update).toHaveBeenLastCalledWith(expect.objectContaining({
      phase: succeeded ? 'completed' : 'failed',
    }))
  })

  it('refuses a mismatched attachment receipt after the CLI confirms this Keeper’s login', async () => {
    globalThis.fetch = vi.fn(async () => jsonResponse({ attached: true, keeper: 'other', provider: 'github' }))
    const settled = vi.fn()
    const update = vi.fn()
    startKeeperGithubDeviceFlow({
      keeper: 'sangsu',
      fetchImpl: async () => sseResponse([{
        event: 'complete', data: { observation: { ok: true, keeper: 'sangsu', stored: { authenticated: true } } },
      }]),
      onUpdate: update, onSettled: settled,
    })
    await vi.waitFor(() => expect(settled.mock.calls).toEqual([[false]]))
    expect(globalThis.fetch).toHaveBeenCalledOnce()
    expect(update).toHaveBeenLastCalledWith(expect.objectContaining({ phase: 'failed' }))
  })

  it('closes a still-open GitHub login stream on a session change without settling the new session', async () => {
    const cancelled = vi.fn()
    const settled = vi.fn()
    const update = vi.fn()
    const body = new ReadableStream<Uint8Array>({
      start(controller) {
        controller.enqueue(new TextEncoder().encode('event: output\ndata: {"stream":"stdout","text":"waiting"}\n\n'))
      },
      cancel: cancelled,
    })
    startKeeperGithubDeviceFlow({
      keeper: 'sangsu',
      fetchImpl: async () => new Response(body, { headers: { 'Content-Type': 'text/event-stream' } }),
      onUpdate: update,
      onSettled: settled,
    })
    await vi.waitFor(() => expect(update).toHaveBeenLastCalledWith(expect.objectContaining({ phase: 'awaiting_user' })))
    bumpSessionEpoch()
    await vi.waitFor(() => expect(cancelled).toHaveBeenCalledOnce())
    expect(settled).not.toHaveBeenCalled()
  })

  it.each([202, 409])('keeps a newer login and its draft when an older cancel and input (%s) settle', async (status) => {
    let finishInput!: () => void
    const pendingInput = new Promise<void>((resolve) => { finishInput = resolve })
    const inputs = vi.fn()
    let finishCancellation!: () => void
    const pendingCancellation = new Promise<void>((resolve) => { finishCancellation = resolve })
    const cancels = vi.fn()
    const streams: AbortSignal[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const read = signedInCodexGql(graphqlOperation(url, init))
      if (read !== null) return read
      if (url === '/api/v1/setup/accounts/login?auth_hints=1') {
        const signal = init!.signal!
        streams.push(signal)
        const receipt = {
          login_id: `login-${streams.length}`,
          integration_id: 'codex_subscription',
          status: 'running',
        }
        const stream = new ReadableStream<Uint8Array>({
          start(controller) {
            controller.enqueue(new TextEncoder().encode(`event: started\ndata: ${JSON.stringify(receipt)}\n\n`))
            signal.addEventListener('abort', () => controller.close(), { once: true })
          },
        })
        return new Response(stream, { headers: { 'Content-Type': 'text/event-stream' } })
      }
      if (url === '/api/v1/setup/accounts/login/login-1/input') {
        inputs()
        await pendingInput
        return jsonResponse(status === 202 ? { accepted: true } : { message: 'old input rejected' }, status)
      }
      if (url === '/api/v1/setup/accounts/login/login-1/cancel') {
        cancels()
        await pendingCancellation
        return jsonResponse({ accepted: true }, 202)
      }
      return jsonResponse({})
    }) as typeof fetch

    authSession.value = makeSignedInSession({ role: 'admin' })
    render(html`<${ProviderAccountsTab} />`, { container })
    const button = (label: string) =>
      [...container.querySelectorAll('button')].find((node) => node.textContent?.trim() === label)
    const panel = () => container.querySelector('[data-testid="setup-login-panel"]')?.textContent
    await vi.waitFor(() => {
      expect(button('다시 로그인')).toBeDefined()
    })
    button('다시 로그인')!.click()
    await vi.waitFor(() => expect(panel()).toContain('login-1'))
    const response = () => container.querySelector<HTMLInputElement>('input[aria-label="CLI 로그인 응답 입력"]')
    const typeResponse = async (text: string) => {
      const input = response()!
      input.value = text
      input.dispatchEvent(new Event('input', { bubbles: true }))
      await flushUi()
    }
    await typeResponse('first')
    button('응답 전송')!.click()
    await vi.waitFor(() => expect(inputs).toHaveBeenCalledOnce())
    button('로그인 취소')!.click()
    await vi.waitFor(() => expect(cancels).toHaveBeenCalledOnce())
    button('다시 로그인')!.click()
    await vi.waitFor(() => expect(panel()).toContain('login-2'))
    await typeResponse('new draft')
    finishCancellation()
    finishInput()
    await flushUi()
    expect(streams[1]?.aborted).toBe(false)
    expect(panel()).toContain('running')
    expect(response()?.value).toBe('new draft')
    expect(container.textContent).not.toContain('CLI 입력 전송 실패')
  })

  it.each(['complete', 'disconnect'] as const)('keeps the latest login receipt when the stream ends with %s', async (streamEnd) => {
    const encoder = new TextEncoder()
    const receipt = { login_id: 'login-ordered', integration_id: 'codex_subscription' }
    let loginStream!: ReadableStreamDefaultController<Uint8Array>
    const reads: { signal: AbortSignal | null; respond: (response: Response) => void }[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const read = signedInCodexGql(graphqlOperation(url, init))
      if (read !== null) return read
      if (url === '/api/v1/setup/accounts/login?auth_hints=1') {
        const body = new ReadableStream<Uint8Array>({
          start(controller) {
            loginStream = controller
            controller.enqueue(encoder.encode(
              `event: started\ndata: ${JSON.stringify({ ...receipt, status: 'running' })}\n\n`,
            ))
          },
        })
        return new Response(body, { headers: { 'Content-Type': 'text/event-stream' } })
      }
      if (url === '/api/v1/setup/accounts/login/login-ordered') {
        return new Promise<Response>((respond) => {
          reads.push({ signal: init?.signal ?? null, respond })
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    authSession.value = makeSignedInSession({ role: 'admin' })
    render(html`<${ProviderAccountsTab} />`, { container })
    const panel = () => container.querySelector('[data-testid="setup-login-panel"]')
    let loginButton!: HTMLButtonElement
    await vi.waitFor(() => {
      loginButton = [...container.querySelectorAll('button')].find((button) => button.textContent?.trim() === '다시 로그인')!
      expect(loginButton).toBeDefined()
    })
    loginButton.click()
    await vi.waitFor(() => expect(panel()?.textContent).toContain('상태: running'))
    const refresh = () => panel()!.querySelector<HTMLButtonElement>('[data-label="영수증 상태 새로고침"]')!.click()

    refresh()
    await vi.waitFor(() => expect(reads).toHaveLength(1))
    refresh()
    await vi.waitFor(() => expect(reads).toHaveLength(2))
    reads[1]!.respond(jsonResponse({ ...receipt, status: 'complete', authentication: 'verified' }))
    await vi.waitFor(() => expect(panel()?.textContent).toContain('상태: complete'))
    reads[0]!.respond(jsonResponse({ ...receipt, status: 'running' }))
    await flushUi()
    expect(reads[0]!.signal?.aborted).toBe(true)
    expect(panel()?.textContent).toContain('상태: complete')

    refresh()
    await vi.waitFor(() => expect(reads).toHaveLength(3))
    if (streamEnd === 'complete') {
      loginStream.enqueue(encoder.encode(
        `event: complete\ndata: ${JSON.stringify({ ...receipt, status: 'complete', authentication: 'verified' })}\n\n`,
      ))
    }
    loginStream.close()
    await vi.waitFor(() => expect(panel()?.textContent).not.toContain('(SSE 실시간)'))
    expect(panel()?.textContent).toContain('상태: complete')
    expect(reads[2]!.signal?.aborted).toBe(streamEnd === 'complete')
    reads[2]!.respond(streamEnd === 'complete'
      ? jsonResponse({ error: 'outdated receipt read' }, 503)
      : jsonResponse({ ...receipt, status: 'complete', authentication: 'verified' }))
    await flushUi()
    expect(panel()?.textContent).toContain('상태: complete')
    expect(panel()?.querySelector('[role="status"]')?.textContent).toContain('로그인 완료')
    expect(container.textContent).not.toContain('완료 확인 없이 종료')
    expect(container.textContent).not.toContain('outdated receipt read')
  })

  it('(C-2 & C-3) Keeper OAuth loads keepers via /gate/keepers & shell groups fallback, strict postMessage, GitHub complete+attach, Config callback URL, and Account return_to', async () => {
    const popupMock = { closed: false, close: vi.fn(), location: { href: '' } }
    vi.spyOn(window, 'open').mockImplementation(() => popupMock as unknown as Window)

    const clientBodies: unknown[] = []
    let releaseClient!: () => void
    const pendingClient = new Promise<void>(resolve => { releaseClient = resolve })
    const oauthLoginBodies: unknown[] = []
    let attachedSlack = false
    let attachedGithub = false
    let githubStreamCalled = false

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const relay = parseGraphqlRequest(url, init)
      const operation = relay?.op ?? null
      if (operation === 'RuntimeToolSeriesQuery') {
        return jsonResponse(toolSeriesGqlBody(relay?.vars))
      }
      if (operation === 'ToolsTabDashboardToolsQuery') return jsonResponse(emptyDashboardToolsGql())
      if (isKeepersRosterGqlUrl(url)) {
        return jsonResponse(makeKeepersRosterGqlEnvelope({ keepers: [{ name: 'sangsu' }, { name: 'code-reviewer-sister' }] }))
      }
      if (url.startsWith('/api/v1/keepers/oauth/attached-tools')) {
        return jsonResponse({
          keeper: 'sangsu',
          callback: { url: 'http://127.0.0.1:8935/oauth/callback' },
          providers: [
            { provider: 'slack', provider_label: 'Slack', attached: attachedSlack, enabled: true, tools: attachedSlack ? ['slack_post'] : [] },
            { provider: 'github', provider_label: 'GitHub', attached: attachedGithub, enabled: true, tools: attachedGithub ? ['gh_pr_view'] : [] },
          ],
        })
      }
      if (url === '/api/v1/keepers/sangsu/oauth-login' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as { provider?: string }
        oauthLoginBodies.push(body)
        if (body.provider === 'github') {
          attachedGithub = true
          return jsonResponse({
            keeper: 'sangsu',
            provider: 'github',
            attached: true,
            message: 'GitHub MCP 도구 1개 연결 완료',
          })
        }
        return jsonResponse({
          keeper: 'sangsu',
          provider: 'slack',
          provider_label: 'Slack',
          authorize_url: 'https://slack.com/oauth/v2/authorize?state=st-1',
          attempt_id: 'att-1',
        })
      }
      if (url === '/api/v1/keepers/oauth/attempt-status?keeper=sangsu&provider=slack&attempt_id=att-1') {
        return jsonResponse({
          kind: attachedSlack ? 'completed' : 'awaiting_consent',
          tool_discovery: { kind: 'discovered', count: 1 },
        })
      }
      if (url === '/api/v1/keepers/sangsu/github-login' && init?.method === 'POST') {
        githubStreamCalled = true
        return sseResponse([
          { event: 'output', data: { stream: 'stdout', text: 'Open https://github.com/login/device and enter code GHAB-5678\n' } },
          { event: 'complete', data: { observation: { ok: true, keeper: 'sangsu', stored: { authenticated: true } } } },
        ])
      }
      if (url === '/api/v1/keepers/oauth/client' && init?.method === 'POST') {
        clientBodies.push(JSON.parse(String(init.body)))
        await pendingClient
        return jsonResponse({ ok: true })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(40)

    const oauthTab = [...container.querySelectorAll('button')].find((b) =>
      b.textContent?.includes('Keeper OAuth'),
    ) as HTMLButtonElement
    oauthTab.click()
    await vi.waitFor(() => {
      const sel = container.querySelector('select[aria-label="OAuth 대상 Keeper"]') as HTMLSelectElement | null
      expect(sel).not.toBeNull()
      expect(sel?.value).toBe('sangsu')
    })

    // Real keeper selector populated via /api/v1/gate/keepers with 'sangsu' (NEVER hardcoded 'default'!)
    const keeperSelect = container.querySelector('select[aria-label="OAuth 대상 Keeper"]') as HTMLSelectElement
    expect(keeperSelect).not.toBeNull()
    expect(keeperSelect.value).toBe('sangsu')

    // Guided Custom OAuth App drawer shows callback URL and POSTs /api/v1/keepers/oauth/client
    const ui = within(container)
    fireEvent.click(await ui.findByRole('button', { name: /미연결 서비스/ }))
    fireEvent.click(await ui.findByRole('button', { name: 'Slack 앱 설정' }))
    const clientForm = await ui.findByRole('form', { name: 'Slack 앱 설정' })
    expect(clientForm.textContent).toContain('http://127.0.0.1:8935/oauth/callback')
    fireEvent.input(within(clientForm).getByLabelText('OAuth Client ID'), { target: { value: 'my-slack-client-id' } })
    fireEvent.click(within(clientForm).getByRole('button', { name: '공용 앱 저장' }))
    await vi.waitFor(() => expect(clientBodies).toEqual([{ provider: 'slack', client_id: 'my-slack-client-id', scopes: '' }]))
    expect(keeperSelect.disabled).toBe(true)
    fireEvent.change(keeperSelect, { target: { value: 'code-reviewer-sister' } })
    expect(keeperSelect.value).toBe('sangsu')
    releaseClient()
    await vi.waitFor(() => expect(keeperSelect.disabled).toBe(false))
    expect(clientForm.isConnected).toBe(false)

    // Open the Slack popup and wait for the current server attempt to complete.
    fireEvent.click(await ui.findByRole('button', { name: 'Slack 연결' }))
    await flushUi(40)
    expect(popupMock.location.href).toBe('https://slack.com/oauth/v2/authorize?state=st-1')

    // Ignored: missing keeper/provider
    window.dispatchEvent(new MessageEvent('message', {
      origin: window.location.origin,
      source: popupMock as unknown as Window,
      data: { type: 'masc:oauth-complete', ok: true },
    }))
    await flushUi(20)
    expect(popupMock.close).not.toHaveBeenCalled()

    // The popup signal wakes the status read for att-1.
    attachedSlack = true
    window.dispatchEvent(new MessageEvent('message', {
      origin: window.location.origin,
      source: popupMock as unknown as Window,
      data: { type: 'masc:oauth-complete', ok: true, keeper: 'sangsu', provider: 'slack' },
    }))
    await flushUi(50)
    expect(popupMock.close).toHaveBeenCalled()
    expect(container.textContent).toContain('연결됨 · 도구 1개')

    // Click GitHub OAuth Connect -> streams /github-login SSE + waits for event:complete + chains /oauth-login {provider:'github'}!
    fireEvent.click(await ui.findByRole('button', { name: 'GitHub 연결' }))
    await flushUi(60)
    expect(githubStreamCalled).toBe(true)
    expect(oauthLoginBodies).toContainEqual({ provider: 'github' })
    expect(container.querySelector('[data-testid="tools-oauth-device-code"]')!.textContent).toBe('GHAB-5678')

    // KeeperConfigTab also exposes guided OAuth App drawer WITH copyable Callback URL
    render(null, { container })
    render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="sangsu" ownership=${{ kind: 'operator' }} onMutated=${vi.fn()} />`, { container })
    fireEvent.click(await ui.findByTestId('keeper-config-mode-connections'))
    fireEvent.click(await ui.findByRole('button', { name: 'Slack 앱 설정' }))
    expect((await ui.findByRole('form', { name: 'Slack 앱 설정' })).textContent).toContain(
      'http://127.0.0.1:8935/oauth/callback',
    )

    // Flow 3: AccountWorkspace sign-in link preserves ?return_to=%2Fdashboard%23account
    authSession.value = makeSignedOutSession({ google: true, github: true, local_operator: false })
    render(null, { container })
    render(
      html`<${AccountWorkspace} subroute="profile" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(20)
    const signInLink = container.querySelector('[data-testid="account-oauth-signin-link"]') as HTMLAnchorElement
    expect(signInLink.getAttribute('href')).toBe('/?return_to=%2Fdashboard%23account')
  })

  it('OAuth app setup drawers prefer per-row https callback URLs and surface callback problems', async () => {
    const localCb = 'http://127.0.0.1:8935/api/v1/keepers/oauth/callback'
    const httpsCb = 'https://masc.example/api/v1/keepers/oauth/callback'
    const missingHttpsProblem = 'this provider requires an https:// callback; set transport.http_base_url'
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isKeepersRosterGqlUrl(url)) return jsonResponse(makeKeepersRosterGqlEnvelope({ keepers: [{ name: 'sangsu' }] }))
      if (url.startsWith('/api/v1/keepers/oauth/attached-tools?')) {
        return jsonResponse({
          keeper: 'sangsu',
          callback: { url: localCb },
          providers: [
            {
              provider: 'slack',
              provider_label: 'Slack',
              attached: false,
              callback: { kind: 'https', url: httpsCb },
            },
            {
              provider: 'calendly',
              provider_label: 'Calendly',
              attached: false,
              callback: { kind: 'https', problem: missingHttpsProblem },
            },
            {
              provider: 'linear',
              provider_label: 'Linear',
              attached: false,
            },
          ],
        })
      }
      const relay = parseGraphqlRequest(url, init)
      const operation = relay?.op ?? null
      if (operation === 'RuntimeToolSeriesQuery') return jsonResponse(toolSeriesGqlBody(relay?.vars))
      if (operation === 'ToolsTabDashboardToolsQuery') return jsonResponse(emptyDashboardToolsGql())
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      const tab = [...container.querySelectorAll('button')].find((b) => b.textContent?.includes('Keeper OAuth'))
      if (!tab) throw new Error('OAuth tab not ready')
      tab.click()
    })
    async function checkCallbackPrecedence() {
      const ui = within(container)
      fireEvent.click(await ui.findByRole('button', { name: /미연결 서비스/ }))
      for (const [label, expected] of [['Slack', httpsCb], ['Calendly', missingHttpsProblem], ['Linear', localCb]]) {
        const name = `${label} 앱 설정`
        const open = await ui.findByRole('button', { name })
        fireEvent.click(open)
        const clientForm = await ui.findByRole('form', { name })
        expect(clientForm.textContent).toContain(expected)
        if (label !== 'Linear') expect(clientForm.textContent).not.toContain(localCb)
        if (label === 'Calendly') expect(within(clientForm).queryByRole('button', { name: '복사' })).toBeNull()
        fireEvent.click(within(clientForm).getByRole('button', { name: '닫기' }))
        await vi.waitFor(() => expect(clientForm.isConnected).toBe(false))
      }
    }
    await checkCallbackPrecedence()
    render(null, { container })
    render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="sangsu" ownership=${{ kind: 'operator' }} onMutated=${vi.fn()} />`, { container })
    fireEvent.click(within(container).getByTestId('keeper-config-mode-connections'))
    await checkCallbackPrecedence()
  })

  it('uses the filed app by default and sends a selected registration name only for that login on both screens', async () => {
    const requests: unknown[] = []
    vi.spyOn(window, 'open').mockReturnValue(null)
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isKeepersRosterGqlUrl(url)) return jsonResponse(makeKeepersRosterGqlEnvelope({ keepers: [{ name: 'sangsu' }] }))
      if (url.startsWith('/api/v1/keepers/oauth/attached-tools?')) {
        return jsonResponse({ keeper: 'sangsu', providers: [
          { provider: 'figma', provider_label: 'Figma', attached: false, mcp_url: 'https://mcp.figma.com/mcp',
            apps: [{ account: 'default', app_state: { kind: 'none' } }],
            registration_client_names: ['MASC'] },
          { provider: 'workspace', provider_label: 'Workspace', attached: false,
            apps: [{ account: 'default', app_state: { kind: 'on_file' } }],
            registration_client_names: ['MASC', 'MASC Work'] },
          { provider: 'linear', provider_label: 'Linear', attached: false },
        ] })
      }
      if (url === '/api/v1/keepers/sangsu/oauth-login' && init?.method === 'POST') {
        requests.push(JSON.parse(String(init.body)))
        return jsonResponse({ authorize_url: 'https://example.invalid/authorize', attempt_id: 'attempt-1', expires_in: 600 })
      }
      const relay = parseGraphqlRequest(url, init)
      const operation = relay?.op ?? null
      if (operation === 'RuntimeToolSeriesQuery') return jsonResponse(toolSeriesGqlBody(relay?.vars))
      if (operation === 'ToolsTabDashboardToolsQuery') return jsonResponse(emptyDashboardToolsGql())
      return jsonResponse({})
    }) as typeof fetch
    async function connect() {
      requests.length = 0
      const ui = within(container)
      fireEvent.click(await ui.findByRole('button', { name: /미연결 서비스/ }))
      const figma = within(await ui.findByRole('group', { name: 'Figma' }))
      const apply = figma.getByRole('link', { name: 'Figma 클라이언트 등록 신청' })
      expect(new URL(apply.getAttribute('href')!).hostname).toBe('form.asana.com')
      fireEvent.click(figma.getByText('지원 클라이언트 설정'))
      fireEvent.change(await figma.findByRole('combobox', { name: 'Figma MCP 클라이언트' }), { target: { value: 'codex' } })
      const guide = figma.getByRole('link', { name: 'Figma 지원 클라이언트 안내' })
      expect(new URL(guide.getAttribute('href')!).hostname).toBe('developers.figma.com')
      expect(figma.getByText('codex mcp add figma --url https://mcp.figma.com/mcp')).toBeTruthy()
      expect(requests).toEqual([])
      fireEvent.click(figma.getByRole('button', { name: 'Figma Keeper 연결' }))
      await vi.waitFor(() => expect(requests).toEqual([{ provider: 'figma' }]))
      fireEvent.change(figma.getByRole('combobox', { name: 'Figma 등록 이름' }), { target: { value: 'MASC' } })
      fireEvent.click(figma.getByRole('button', { name: 'Figma Keeper 연결' }))
      await vi.waitFor(() => expect(requests).toEqual([
        { provider: 'figma' }, { provider: 'figma', oauth: { client_name: 'MASC' } },
      ]))
      requests.length = 0
      const button = await ui.findByRole('button', { name: 'Workspace 연결' })
      fireEvent.click(button)
      await vi.waitFor(() => expect(requests).toEqual([{ provider: 'workspace' }]))
      fireEvent.change(ui.getByRole('combobox', { name: 'Workspace 등록 이름' }), { target: { value: 'MASC Work' } })
      fireEvent.click(button)
      fireEvent.click(ui.getByRole('button', { name: 'Linear 연결' }))
      await vi.waitFor(() => expect(requests).toEqual([
        { provider: 'workspace' }, { provider: 'workspace', oauth: { client_name: 'MASC Work' } }, { provider: 'linear' },
      ]))
    }
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      const tab = [...container.querySelectorAll('button')].find(b => b.textContent?.includes('Keeper OAuth'))
      if (!tab) throw new Error('OAuth tab not ready')
      tab.click()
    })
    await connect()
    render(null, { container })
    render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="sangsu" ownership=${{ kind: 'operator' }} onMutated=${vi.fn()} />`, { container })
    fireEvent.click(within(container).getByTestId('keeper-config-mode-connections'))
    await connect()
  })

  it('OAuth app setup drawers show the steps a provider declares for making its app', async () => {
    const setupPage = 'https://console.cloud.google.com/auth/overview/personal'
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isKeepersRosterGqlUrl(url)) return jsonResponse(makeKeepersRosterGqlEnvelope({ keepers: [{ name: 'sangsu' }] }))
      if (url.startsWith('/api/v1/keepers/oauth/attached-tools?')) {
        return jsonResponse({
          keeper: 'sangsu',
          callback: { url: 'http://127.0.0.1:8935/api/v1/keepers/oauth/callback' },
          providers: [
            {
              provider: 'googlecalendar',
              provider_label: 'Google Calendar',
              client_group: 'google',
              attached: false,
              client_setup: {
                url: setupPage,
                steps: [{ look: 'tick', field: 'Use this client for an AI-powered agent', say: '꼭 체크하세요.' }],
                limits: [],
              },
            },
            { provider: 'linear', provider_label: 'Linear', attached: false },
            {
              provider: 'plain',
              provider_label: 'Plain',
              attached: false,
              client_setup: {
                url: 'http://console.example/app',
                steps: [{ look: 'press', field: 'Continue', say: '보이면 안 됩니다.' }],
                limits: [],
              },
            },
          ],
        })
      }
      const relay = parseGraphqlRequest(url, init)
      const operation = relay?.op ?? null
      if (operation === 'RuntimeToolSeriesQuery') return jsonResponse(toolSeriesGqlBody(relay?.vars))
      if (operation === 'ToolsTabDashboardToolsQuery') return jsonResponse(emptyDashboardToolsGql())
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      const tab = [...container.querySelectorAll('button')].find((b) => b.textContent?.includes('Keeper OAuth'))
      if (!tab) throw new Error('OAuth tab not ready')
      tab.click()
    })
    async function checkGuides() {
      const ui = within(container)
      fireEvent.click(await ui.findByRole('button', { name: /미연결 서비스/ }))
      for (const label of ['Google Calendar', 'Linear', 'Plain']) {
        const name = `${label} 앱 설정`
        fireEvent.click(await ui.findByRole('button', { name }))
        const clientForm = await ui.findByRole('form', { name })
        const guide = within(clientForm).queryByRole('list', { name: `${label} 앱 만드는 순서` })
        if (label === 'Google Calendar') {
          fireEvent.click(within(clientForm).getByRole('button', { name: '앱 만들기 전체 단계' }))
          expect(within(guide!).getByRole('link').getAttribute('href')).toBe(setupPage)
          expect(within(guide!).getByRole('link').getAttribute('target')).toBe('_blank')
          expect(guide!.textContent).toContain('꼭 체크하세요.')
          expect(guide!.textContent).toContain('Use this client for an AI-powered agent')
          const app = within(clientForm)
          const upload = app.getByLabelText('Google OAuth JSON 불러오기')
          const id = app.getByLabelText<HTMLInputElement>('OAuth Client ID')
          const secret = app.getByLabelText<HTMLInputElement>('OAuth Client Secret')
          const scopes = app.getByLabelText<HTMLInputElement>('OAuth Scopes')
          const web = { client_id: 'my-web-id', client_secret: 'my-web-secret',
            redirect_uris: ['http://127.0.0.1:8935/api/v1/keepers/oauth/callback'] }
          fireEvent.change(upload, { target: { files: [new File([JSON.stringify({ web })], 'web.json')] } })
          await vi.waitFor(() => expect([id.value, secret.value]).toEqual(['my-web-id', 'my-web-secret']))
          fireEvent.input(scopes, { target: { value: 'calendar.readonly' } })
          fireEvent.input(app.getByLabelText('계정'), { target: { value: 'other' } })
          await vi.waitFor(() => expect([id.value, secret.value, scopes.value]).toEqual(['', '', '']))
        } else {
          expect(guide).toBeNull()
          expect(within(clientForm).queryByLabelText('Google OAuth JSON 불러오기')).toBeNull()
        }
        fireEvent.click(within(clientForm).getByRole('button', { name: '닫기' }))
        await vi.waitFor(() => expect(clientForm.isConnected).toBe(false))
      }
    }
    await checkGuides()
    render(null, { container })
    render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="sangsu" ownership=${{ kind: 'operator' }} onMutated=${vi.fn()} />`, { container })
    fireEvent.click(within(container).getByTestId('keeper-config-mode-connections'))
    await checkGuides()
  })

  it.each(['Keeper', 'Tools'])('%s keeps Google app scopes until explicitly edited on manual entry and JSON import', async screen => {
    const callback = 'http://127.0.0.1:8935/api/v1/keepers/oauth/callback'
    const web = { client_id: 'web-app', client_secret: 'rotated-secret', redirect_uris: [callback] }
    const saved: unknown[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isKeepersRosterGqlUrl(url)) return jsonResponse(makeKeepersRosterGqlEnvelope({ keepers: [{ name: 'sangsu' }] }))
      const relay = parseGraphqlRequest(url, init)
      const operation = relay?.op ?? null
      if (operation === 'RuntimeToolSeriesQuery') return jsonResponse(toolSeriesGqlBody(relay?.vars))
      if (operation === 'ToolsTabDashboardToolsQuery') return jsonResponse(emptyDashboardToolsGql())
      if (url.startsWith('/api/v1/keepers/oauth/attached-tools?')) {
        return jsonResponse({ keeper: 'sangsu', callback: { url: callback }, providers: [{
          provider: 'gmail', provider_label: 'Gmail', client_group: 'google', attached: false,
          apps: ['default', 'work', 'home'].map(account => ({ account, app_state: { kind: 'on_file' } })),
        }] })
      }
      if (url === '/api/v1/keepers/oauth/client' && init?.method === 'POST') {
        saved.push(JSON.parse(String(init.body)))
        return jsonResponse({ ok: true })
      }
      return jsonResponse({})
    }) as typeof fetch
    const ui = within(container)
    if (screen === 'Keeper') {
      render(html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="sangsu" ownership=${{ kind: 'operator' }} onMutated=${vi.fn()} />`, { container })
      fireEvent.click(await ui.findByTestId('keeper-config-mode-connections'))
    } else {
      render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      fireEvent.click(await ui.findByRole('tab', { name: 'Keeper OAuth' }))
    }
    fireEvent.click(await ui.findByRole('button', { name: /미연결 서비스/ }))
    // Re-entering the same ID with an untouched scope field must leave any
    // limits on the saved app intact, even without a JSON file.
    fireEvent.click(await ui.findByRole('button', { name: 'Gmail 앱 설정' }))
    const manual = await ui.findByRole('form', { name: 'Gmail 앱 설정' })
    fireEvent.input(within(manual).getByLabelText('OAuth Client ID'), { target: { value: 'manual-client' } })
    await act(async () => { fireEvent.click(within(manual).getByRole('button', { name: '공용 앱 저장' })) })
    await vi.waitFor(() => expect(manual.isConnected).toBe(false))
    const saveImport = async (edit: 'preserve' | 'limit' | 'clear' | 'switch-account' | 'invalid-file') => {
      fireEvent.click(await ui.findByRole('button', { name: 'Gmail 앱 설정' }))
      const form = await ui.findByRole('form', { name: 'Gmail 앱 설정' })
      const app = within(form)
      const account = app.getByLabelText('계정')
      const id = app.getByLabelText<HTMLInputElement>('OAuth Client ID')
      const secret = app.getByLabelText<HTMLInputElement>('OAuth Client Secret')
      const scopes = app.getByLabelText<HTMLInputElement>('OAuth Scopes')
      fireEvent.input(account, { target: { value: 'work' } })
      fireEvent.input(scopes, { target: { value: 'stale.scope' } })
      await act(async () => {
        fireEvent.change(app.getByLabelText('Google OAuth JSON 불러오기'), {
          target: { files: [new File([JSON.stringify({ web })], 'web.json')] },
        })
      })
      await vi.waitFor(() => expect([id.value, secret.value, scopes.value]).toEqual([web.client_id, web.client_secret, '']))
      if (edit === 'limit' || edit === 'clear') fireEvent.input(scopes, { target: { value: 'mail.readonly' } })
      if (edit === 'clear') fireEvent.input(scopes, { target: { value: '' } })
      if (edit === 'invalid-file') {
        await act(async () => {
          fireEvent.change(app.getByLabelText('Google OAuth JSON 불러오기'), {
            target: { files: [new File(['{}'], 'invalid.json')] },
          })
        })
        await app.findByRole('alert')
        expect([id.value, secret.value, scopes.value]).toEqual(['', '', ''])
        const before = saved.length
        fireEvent.submit(form)
        expect(saved).toHaveLength(before)
        fireEvent.input(id, { target: { value: web.client_id } })
        fireEvent.input(secret, { target: { value: 'manual-secret' } })
      }
      if (edit === 'switch-account') {
        fireEvent.input(account, { target: { value: 'home' } })
        expect([id.value, secret.value, scopes.value]).toEqual(['', '', ''])
        fireEvent.input(id, { target: { value: 'manual-client' } })
      }
      await act(async () => { fireEvent.click(app.getByRole('button', { name: '공용 앱 저장' })) })
      await vi.waitFor(() => expect(form.isConnected).toBe(false))
    }
    await saveImport('preserve')
    await saveImport('limit')
    await saveImport('clear')
    await saveImport('switch-account')
    await saveImport('invalid-file')
    const imported = { provider: 'gmail', account: 'work', client_id: web.client_id, client_secret: web.client_secret }
    expect(saved).toStrictEqual([
      { provider: 'gmail', client_id: 'manual-client' },
      imported,
      { ...imported, scopes: 'mail.readonly' },
      { ...imported, scopes: '' },
      { provider: 'gmail', account: 'home', client_id: 'manual-client' },
      { ...imported, client_secret: 'manual-secret' },
    ])
  })

  it('retires a failed OAuth lookup on a successful retry for the same Keeper', async () => {
    let reads = 0
    let answer!: (reply: Response) => void
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), window.location.origin)
      if (isKeepersRosterGqlUrl(url.toString())) return jsonResponse(makeKeepersRosterGqlEnvelope({ keepers: [{ name: 'studio' }] }))
      if (url.pathname === '/api/v1/keepers/oauth/attached-tools') {
        if (++reads === 1) return jsonResponse({ error: { message: 'service unavailable' } }, 503)
        return new Promise<Response>(resolve => { answer = resolve })
      }
      const relay = parseGraphqlRequest(url, init)
      const operation = relay?.op ?? null
      if (operation === 'RuntimeToolSeriesQuery') return jsonResponse(toolSeriesGqlBody(relay?.vars))
      if (operation === 'ToolsTabDashboardToolsQuery') return jsonResponse(emptyDashboardToolsGql())
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const ui = within(container)
    fireEvent.click(await ui.findByText('Keeper OAuth'))
    expect((await ui.findByText('service unavailable')).closest('[role="alert"]')).not.toBeNull()
    const retry = ui.getByRole('button', { name: '조회' })
    retry.focus()
    fireEvent.click(retry)
    await vi.waitFor(() => expect(retry.getAttribute('aria-busy')).toBe('true'))
    fireEvent.click(retry)
    expect(reads).toBe(2)
    answer(jsonResponse({ providers: [] }))
    await ui.findByText('연결 가능한 OAuth 제공자가 없습니다.')
    expect(ui.queryByText(/service unavailable/)).toBeNull()
    expect(document.activeElement).toBe(retry)
  })

  it('sends a service held under another account to Keeper settings rather than acting on default', async () => {
    const held = (account: string) => ({ account, tool_count: 2, discovered_at: 1 })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), window.location.origin)
      if (isKeepersRosterGqlUrl(url.toString())) return jsonResponse(makeKeepersRosterGqlEnvelope({ keepers: [{ name: 'studio' }] }))
      if (url.pathname === '/api/v1/keepers/oauth/attached-tools') {
        return jsonResponse({ providers: [
          { provider: 'slack', provider_label: 'Slack', attached: false, enabled: true, accounts: [held('work')] },
          { provider: 'google', provider_label: 'Google', attached: true, enabled: false, tools: ['a'], accounts: [held('default'), held('work')] },
          { provider: 'notion', provider_label: 'Notion', attached: true, enabled: true, tools: ['a'], accounts: [held('default')] },
        ] })
      }
      const relay = parseGraphqlRequest(url, init)
      const operation = relay?.op ?? null
      if (operation === 'RuntimeToolSeriesQuery') return jsonResponse(toolSeriesGqlBody(relay?.vars))
      if (operation === 'ToolsTabDashboardToolsQuery') return jsonResponse(emptyDashboardToolsGql())
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const ui = within(container)
    fireEvent.click(await ui.findByText('Keeper OAuth'))
    // Held only under work: connected, with the service's switch, and no login for default.
    expect(await ui.findByRole('button', { name: 'Slack 끄기' })).toBeTruthy()
    expect(ui.queryByRole('button', { name: 'Slack 연결' })).toBeNull()
    expect(ui.queryByRole('button', { name: /미연결 서비스/ })).toBeNull()
    // Several accounts: detaching is per account, which Keeper settings does.
    expect(ui.getByRole('button', { name: 'Google 켜기' })).toBeTruthy()
    expect(ui.queryByRole('button', { name: 'Google 연결 해제' })).toBeNull()
    for (const [label, provider] of [['Slack', 'slack'], ['Google', 'google']]) {
      expect(ui.getByRole('link', { name: `${label} 계정 관리 · Keeper 설정` }).getAttribute('href'))
        .toBe(`#/keepers/studio/config?section=oauth&provider=${provider}`)
    }
    // Default alone: as before.
    expect(ui.getByRole('button', { name: 'Notion 연결 해제' })).toBeTruthy()
    expect(ui.queryByRole('link', { name: /Notion 계정 관리/ })).toBeNull()
  })

  it('reloads the Keeper list and the new default when Tools stays open across a session change', async () => {
    let roster = ['first-session']
    const reads: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), window.location.origin)
      if (isKeepersRosterGqlUrl(url.toString())) {
        return jsonResponse(makeKeepersRosterGqlEnvelope({ keepers: roster.map(name => ({ name })) }))
      }
      if (url.pathname === '/api/v1/keepers/oauth/attached-tools') {
        reads.push(url.searchParams.get('keeper')!)
        return jsonResponse({ providers: [] })
      }
      const relay = parseGraphqlRequest(url, init)
      const operation = relay?.op ?? null
      if (operation === 'RuntimeToolSeriesQuery') return jsonResponse(toolSeriesGqlBody(relay?.vars))
      if (operation === 'ToolsTabDashboardToolsQuery') return jsonResponse(emptyDashboardToolsGql())
      return jsonResponse({})
    }) as typeof fetch
    // Keep the same workspace instance so its own epoch handling is exercised.
    const show = () => render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    show()
    const ui = within(container)
    fireEvent.click(await ui.findByText('Keeper OAuth'))
    const picker = async () => await ui.findByRole('combobox', { name: 'OAuth 대상 Keeper' }) as HTMLSelectElement
    expect((await picker()).value).toBe('first-session')
    roster = ['new-session', 'second-choice']
    await act(async () => { bumpSessionEpoch() })
    show()
    await vi.waitFor(() => expect(reads).toEqual(['first-session', 'new-session']))
    const select = await picker()
    expect(select.value).toBe('new-session')
    expect(Array.from(select.options, option => option.value)).toEqual(roster)
  })

  async function startKeeperInputBeforeRoster() {
    let answer!: (names: string[]) => void
    const pending = new Promise<string[]>(resolve => { answer = resolve })
    const reads: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), window.location.origin)
      if (isKeepersRosterGqlUrl(url.toString())) {
        return jsonResponse(makeKeepersRosterGqlEnvelope({ keepers: (await pending).map(name => ({ name })) }))
      }
      if (url.pathname === '/api/v1/keepers/oauth/attached-tools') {
        reads.push(url.searchParams.get('keeper')!)
        return jsonResponse({ providers: [] })
      }
      const relay = parseGraphqlRequest(url, init)
      const operation = relay?.op ?? null
      if (operation === 'RuntimeToolSeriesQuery') return jsonResponse(toolSeriesGqlBody(relay?.vars))
      if (operation === 'ToolsTabDashboardToolsQuery') return jsonResponse(emptyDashboardToolsGql())
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const ui = within(container)
    fireEvent.click(await ui.findByText('Keeper OAuth'))
    const target = { name: 'OAuth 대상 Keeper' }
    const field = await ui.findByRole('textbox', target) as HTMLInputElement
    field.focus()
    const deliver = async (names: string[]) => {
      await act(async () => { answer(names) })
    }
    return { ui, field, target, reads, deliver }
  }

  it.each([
    { prefix: 'san', keeper: 'sangsu', roster: ['alice', 'sangsu'] },
    { prefix: 'alice', keeper: 'alice-admin', roster: ['alice'] },
  ])('does not read an unfinished Keeper name ($prefix) when the list arrives', async ({ prefix, keeper, roster }) => {
    const { ui, field, target, reads, deliver } = await startKeeperInputBeforeRoster()
    fireEvent.input(field, { target: { value: prefix } })
    await deliver(roster)
    expect(reads).toEqual([])
    expect(document.activeElement).toBe(field)
    expect(field.value).toBe(prefix)
    fireEvent.input(field, { target: { value: ' ' + keeper + ' ' } })
    fireEvent.submit(field.closest('form')!)
    const select = await ui.findByRole('combobox', target) as HTMLSelectElement
    expect(select.value).toBe(keeper)
    expect(document.activeElement).toBe(select)
    expect(reads).toEqual([keeper])
    fireEvent.change(select, { target: { value: 'alice' } })
    expect(Array.from(select.options).filter(option => option.value === keeper)).toHaveLength(1)
    fireEvent.change(select, { target: { value: keeper } })
    expect(reads).toEqual([keeper, 'alice', keeper])
  })

  it('leaves focus at the new control when the Keeper list arrives after submit', async () => {
    const { ui, field, target, reads, deliver } = await startKeeperInputBeforeRoster()
    fireEvent.input(field, { target: { value: 'sangsu' } })
    fireEvent.submit(field.closest('form')!)
    const tab = ui.getByText('Keeper OAuth')
    tab.focus()
    await deliver(['alice'])
    expect((await ui.findByRole('combobox', target) as HTMLSelectElement).value).toBe('sangsu')
    expect(document.activeElement).toBe(tab)
    expect(new Set(reads)).toEqual(new Set(['sangsu']))
  })

  it('returns from an empty draft to the roster without querying its first name', async () => {
    const { ui, field, target, reads, deliver } = await startKeeperInputBeforeRoster()
    fireEvent.input(field, { target: { value: 'sa' } })
    fireEvent.input(field, { target: { value: '' } })
    await deliver(['alice', 'sangsu'])
    fireEvent.click(ui.getByRole('button', { name: '목록에서 선택' }))
    const select = ui.getByRole('combobox', target) as HTMLSelectElement
    expect(select.value).toBe('')
    expect(document.activeElement).toBe(select)
    fireEvent.click(ui.getByText('Tools 카탈로그'))
    await act(async () => { fireEvent.click(ui.getByText('Keeper OAuth')) })
    expect(reads).toEqual([])
    const reopened = ui.getByRole('combobox', target) as HTMLSelectElement
    expect(reopened.value).toBe('')
    fireEvent.change(reopened, { target: { value: 'sangsu' } })
    expect(reads).toEqual(['sangsu'])
  })

  it.each([
    { names: ['alice', 'sangsu'] },
    { names: ['alice'] },
  ])('keeps a pasted OAuth target when the roster arrives later ($names)', async ({ names }) => {
    let answerRoster!: (response: Response) => void
    const roster = new Promise<Response>(resolve => { answerRoster = resolve })
    const switches: string[] = []
    const disconnected: string[] = []
    const reads: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isKeepersRosterGqlUrl(url)) return roster
      if (url.startsWith('/api/v1/keepers/oauth/attached-tools?')) {
        reads.push(new URL(url, window.location.origin).searchParams.get('keeper')!)
        return jsonResponse({ providers: [{ provider: 'slack', provider_label: 'Slack', attached: true, enabled: true }] })
      }
      if (url.endsWith('/identity-switch')) switches.push(url)
      if (url === '/api/v1/keepers/oauth/disconnect') disconnected.push(JSON.parse(String(init?.body)).keeper)
      const relay = parseGraphqlRequest(url, init)
      const operation = relay?.op ?? null
      if (operation === 'RuntimeToolSeriesQuery') return jsonResponse(toolSeriesGqlBody(relay?.vars))
      if (operation === 'ToolsTabDashboardToolsQuery') return jsonResponse(emptyDashboardToolsGql())
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const ui = within(container)
    fireEvent.click(await ui.findByText('Keeper OAuth'))
    const field = await ui.findByRole('textbox', { name: 'OAuth 대상 Keeper' })
    fireEvent.input(field, { target: { value: ' sangsu ' } })
    fireEvent.submit(field.closest('form')!)
    await ui.findByRole('button', { name: 'Slack 끄기' })
    fireEvent.input(field, { target: { value: 'sangsu  ' } })
    fireEvent.click(ui.getByRole('button', { name: 'Slack 끄기' }))
    await vi.waitFor(() => expect(switches).toEqual(['/api/v1/keepers/sangsu/identity-switch']))
    answerRoster(jsonResponse(makeKeepersRosterGqlEnvelope({ keepers: names.map(name => ({ name })) })))
    const select = await ui.findByRole('combobox', { name: 'OAuth 대상 Keeper' }) as HTMLSelectElement
    expect(select.value).toBe('sangsu')
    fireEvent.click(await ui.findByRole('button', { name: 'Slack 연결 해제' }))
    await vi.waitFor(() => expect(disconnected).toEqual(['sangsu']))
    expect(new Set(reads)).toEqual(new Set(['sangsu']))
  })

  it('switching Keepers cancels the old OAuth flow and ignores a late attached-tools read', async () => {
    const popup = { closed: false, location: { href: '' }, close: vi.fn() }
    vi.spyOn(window, 'open').mockReturnValue(popup as unknown as Window)
    let delayAlpha = false
    let finishAlpha: ((response: Response) => void) | undefined
    const reads: string[] = []
    const provider = (name: string) => ({ provider: 'slack', provider_label: name, attached: false, enabled: true })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isKeepersRosterGqlUrl(url)) return jsonResponse(makeKeepersRosterGqlEnvelope({ keepers: [{ name: 'alpha' }, { name: 'beta' }] }))
      if (url.startsWith('/api/v1/keepers/oauth/attached-tools?')) {
        const keeper = new URL(url, window.location.origin).searchParams.get('keeper')!
        reads.push(keeper)
        if (keeper === 'alpha' && delayAlpha) return new Promise<Response>((resolve) => { finishAlpha = resolve })
        return jsonResponse({ providers: [provider(`provider-${keeper}`)] })
      }
      if (url === '/api/v1/keepers/alpha/oauth-login') {
        return jsonResponse({ authorize_url: 'https://example.invalid/authorize', attempt_id: 'attempt-alpha' })
      }
      const relay = parseGraphqlRequest(url, init)
      const operation = relay?.op ?? null
      if (operation === 'RuntimeToolSeriesQuery') return jsonResponse(toolSeriesGqlBody(relay?.vars))
      if (operation === 'ToolsTabDashboardToolsQuery') return jsonResponse(emptyDashboardToolsGql())
      return jsonResponse({})
    }) as typeof fetch
    const click = (text: string) => {
      const found = [...container.querySelectorAll('button')].find((b) => b.textContent?.trim() === text)
      if (!found) throw new Error(`Missing button: ${text}`)
      found.click()
    }
    render(html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      const tab = [...container.querySelectorAll('button')].find((b) => b.textContent?.includes('Keeper OAuth'))
      if (!tab) throw new Error('OAuth tab not ready')
      tab.click()
    })
    const ui = within(container)
    fireEvent.click(await ui.findByRole('button', { name: /미연결 서비스/ }))
    fireEvent.click(await ui.findByRole('button', { name: 'provider-alpha 연결' }))
    await vi.waitFor(() => expect(container.querySelector('[data-testid="tools-oauth-active-flow"]')).not.toBeNull())
    delayAlpha = true
    click('조회')
    await vi.waitFor(() => expect(finishAlpha).toBeDefined())

    const select = container.querySelector<HTMLSelectElement>('select[aria-label="OAuth 대상 Keeper"]')!
    select.value = 'beta'
    select.dispatchEvent(new Event('change', { bubbles: true }))
    fireEvent.click(await ui.findByRole('button', { name: /미연결 서비스/ }))
    await vi.waitFor(() => expect(container.textContent).toContain('provider-beta'))
    finishAlpha!(jsonResponse({ providers: [provider('stale-provider-alpha')] }))
    window.dispatchEvent(new MessageEvent('message', {
      origin: window.location.origin,
      source: popup as unknown as Window,
      data: { type: 'masc:oauth-complete', ok: true, keeper: 'alpha', provider: 'slack' },
    }))
    await flushUi()
    expect(popup.close).toHaveBeenCalledOnce()
    expect(container.querySelector('[data-testid="tools-oauth-active-flow"]')).toBeNull()
    expect(container.textContent).toContain('provider-beta')
    expect(container.textContent).not.toContain('stale-provider-alpha')
    expect(reads).toEqual(['alpha', 'alpha', 'beta'])
  })

  it('(C-4) Keeper OAuth edge cases: configured Keeper fallback, current attempt status, and incomplete GitHub SSE', async () => {
    const popupMock = { closed: false, close: vi.fn(), location: { href: '' } }
    vi.spyOn(window, 'open').mockImplementation(() => popupMock as unknown as Window)
    let popupStatus: 'callback_admitted' | 'failed' = 'callback_admitted'
    let popupStatusReads = 0

    // 1) Configured Keepers with unreadable groups can still appear in the picker.
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const relay = parseGraphqlRequest(url, init)
      const operation = relay?.op ?? null
      if (operation === 'RuntimeToolSeriesQuery') {
        return jsonResponse(toolSeriesGqlBody(relay?.vars))
      }
      if (operation === 'ToolsTabDashboardToolsQuery') return jsonResponse(emptyDashboardToolsGql())
      if (isKeepersRosterGqlUrl(url)) return jsonResponse(makeKeepersRosterGqlEnvelope({ keepers: [] }))
      if (url.startsWith('/graphql?query=') && operation === 'DashboardShellGroupsQuery') {
        return jsonResponse({
          data: {
            keeperGroups: {
              __typename: 'KeeperGroupsSnapshot',
              configuredKeeperNames: ['e-masc-the-leader', 'sangsu', 'code-reviewer-sister'],
              groups: [
                { name: 'core', keepers: ['e-masc-the-leader', 'sangsu'] },
              ],
            },
          },
        })
      }
      if (url.startsWith('/api/v1/keepers/oauth/attached-tools')) {
        return jsonResponse({ keeper: 'e-masc-the-leader', providers: [] })
      }
      if (url === '/api/v1/keepers/sangsu/oauth-login') {
        return jsonResponse({
          authorize_url: 'https://slack.com/oauth/v2/authorize?state=st-2',
          attempt_id: 'att-2',
        })
      }
      if (url === '/api/v1/keepers/oauth/attempt-status?keeper=sangsu&provider=slack&attempt_id=att-2') {
        popupStatusReads++
        return jsonResponse({ kind: popupStatus })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${RuntimeWorkspace} subroute="tools" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(40)
    const oauthTab = [...container.querySelectorAll('button')].find((b) =>
      b.textContent?.includes('Keeper OAuth'),
    ) as HTMLButtonElement
    oauthTab.click()
    // The selector renders once the roster read answers; a fixed flush lost
    // that race about one run in three.
    await vi.waitFor(() => {
      const sel = container.querySelector('select[aria-label="OAuth 대상 Keeper"]') as HTMLSelectElement | null
      expect(sel?.value).toBe('e-masc-the-leader')
    })
    const keeperSelect = container.querySelector('select[aria-label="OAuth 대상 Keeper"]') as HTMLSelectElement
    expect([...keeperSelect.options].map((o) => o.value)).toEqual([
      'e-masc-the-leader',
      'sangsu',
      'code-reviewer-sister',
    ])

    // 2) A popup signal waits for the current attempt's terminal server response.
    const popupStates: ActiveKeeperOAuthFlow[] = []
    let popupSettled: boolean | null = null
    const popupHandle = startKeeperOAuthPopupFlow({
      keeper: 'sangsu',
      provider: 'slack',
      providerLabel: 'Slack',
      onUpdate: (st) => popupStates.push(st),
      onSettled: (ok) => { popupSettled = ok },
    })
    const notifyPopup = (ok: boolean) => window.dispatchEvent(new MessageEvent('message', {
      origin: window.location.origin,
      source: popupMock as unknown as Window,
      data: { type: 'masc:oauth-complete', ok, keeper: 'sangsu', provider: 'slack' },
    }))
    try {
      notifyPopup(true)
      expect(popupSettled).toBeNull()
      expect(popupStatusReads).toBe(0)
      await vi.waitFor(() => expect(popupStates.at(-1)).toMatchObject({ phase: 'awaiting_user', attemptId: 'att-2' }))
      notifyPopup(true)
      await vi.waitFor(() => expect(popupStates.at(-1)).toMatchObject({ phase: 'completing', attemptId: 'att-2' }))
      expect(popupSettled).toBeNull()
      popupStatus = 'failed'
      notifyPopup(false)
      await vi.waitFor(() => expect(popupSettled).toBe(false))
      expect(popupStates.at(-1)).toMatchObject({ phase: 'failed', attemptId: 'att-2' })
    } finally {
      popupHandle.cancel()
    }

    // 3) GitHub SSE EOF without event: complete fails cleanly and does NOT chain /oauth-login
    let attachCalled = false
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (String(input).includes('/oauth-login')) attachCalled = true
      return jsonResponse({})
    }) as typeof fetch
    const ghStates: ActiveKeeperOAuthFlow[] = []
    let ghSettled: boolean | null = null
    startKeeperGithubDeviceFlow({
      keeper: 'sangsu',
      fetchImpl: (async () => sseResponse([
        { event: 'output', data: { stream: 'stdout', text: 'Open https://github.com/login/device\n' } },
      ])) as unknown as typeof fetch,
      onUpdate: (st) => ghStates.push(st),
      onSettled: (ok) => { ghSettled = ok },
    })
    await flushUi(50)
    expect(ghSettled).toBe(false)
    expect(attachCalled).toBe(false)
    expect(ghStates[ghStates.length - 1]!.phase).toBe('failed')
    expect(ghStates[ghStates.length - 1]!.message).toContain('완료 확인 없이 종료')
  })
})
