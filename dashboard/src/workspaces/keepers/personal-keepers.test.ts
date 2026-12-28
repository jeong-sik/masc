// @vitest-environment jsdom

import { graphqlOperation } from '../../test-support/graphql-request'
import { describe, expect, it, vi, beforeEach, afterEach } from 'vitest'
import {
  isKeeperSandboxGqlUrl,
  isSandboxesFleetGqlUrl,
} from '../../test-support/sandboxes-graphql'
import { html } from '../../lib/html'
import { chooseChatPicture, openChatPictures } from '../../test-support/chat-pictures'
import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { observerHeaders } from '../../../fixtures/observer/headers'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import {
  makePlayerSession,
  makeSignedInSession,
  makeSignedOutSession,
  type SignedInSession,
} from '../../test-support/auth-session'
import { RoutedScreen } from '../../test-support/routed-screen'
import { resetObserverStateForTests, startObserverStream } from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { resetPortraitCacheForTests } from '../../lib/portrait-cache'
import { currentRoute, navigate, resetRouterForTests } from '../../routes/router'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { KeepersWorkspace } from './index'
import {
  assignPersonalKeeperRuntimeApi,
  createPersonalKeeperApi,
  decodeAssignedPersonalKeeper,
  decodeDeletedPersonalConversation,
  decodeMadePersonalKeeper,
  decodePersonalConversation,
  decodePersonalKeeperObserverFrame,
  decodePersonalKeeperReadersSet,
  decodePersonalKeepersList,
  decodePersonalProviderAccounts,
  decodePersonalTurnAnswer,
  decodeStartedPersonalConversation,
  deletePersonalConversationApi,
  fetchPersonalConversationApi,
  fetchPersonalKeepersApi,
  fetchPersonalProviderAccountsApi,
  PERSONAL_KEEPER_INSTRUCTIONS_MAX_BYTES,
  PERSONAL_KEEPER_MESSAGE_MAX_BYTES,
  sendPersonalKeeperTurnApi,
  setPersonalKeeperReadersApi,
  startPersonalConversationApi,
  validatePersonalKeeperName,
  validatePersonalTurnMessage,
} from './personal-keepers-wire'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

function makeMaSession(
  role: 'admin' | 'worker',
  accountId = role === 'admin' ? 'acct-admin' : 'acct-worker',
  csrfToken = role === 'admin' ? 'csrf-admin-tok' : 'csrf-worker-tok',
): SignedInSession {
  return makeSignedInSession({
    accountId,
    email: `${accountId}@example.com`,
    displayName: accountId,
    role,
    csrfToken,
    workspaceId: 'default',
    authMethods: { google: true, github: true },
  })
}

const SAMPLE_PROVIDER_ACCOUNTS = {
  accounts: [
    {
      providerAccountId: 'pa-claude-1',
      kind: 'LOGIN' as const,
      integrationId: 'claude',
      blocked: null,
    },
    {
      providerAccountId: 'pa-key-2',
      kind: 'KEY_READABLE' as const,
      integrationId: 'claude',
      blocked: null,
    },
  ],
  runtimes: [
    {
      runtimeId: 'rt-claude-sonnet',
      providerAccountId: 'pa-claude-1',
      model: 'claude-sonnet-4-6',
      effort: null,
      thinking: null,
      unread: null,
    },
    {
      runtimeId: 'rt-claude-opus',
      providerAccountId: 'pa-key-2',
      model: 'claude-opus-4-6',
      effort: null,
      thinking: null,
      unread: null,
    },
  ],
}

function toGqlPersonalKeepers(
  rows: readonly {
    readonly keeper_id: string
    readonly engine_name: string
    readonly runtime_id: string | null
    readonly readers: 'owner_only' | 'shared_pool'
  }[],
) {
  return rows.map((row) => ({
    keeperId: row.keeper_id,
    engineName: row.engine_name,
    runtimeId: row.runtime_id,
    readers: row.readers === 'shared_pool' ? 'SHARED_POOL' : 'OWNER_ONLY',
  }))
}

describe('Multi-Account Personal Keepers wire decoders and validators', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetPortraitCacheForTests()
    resetRouterForTests('/keepers')
    resetShellStateForTests()
    resourceCache.clearAll()
  })

  afterEach(() => {
    cleanup()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
  })

  it('rejects malformed payloads fail-closed across all personal keeper decoders', () => {
    // 1. Query.personalKeepers
    expect(() => decodePersonalKeepersList([
      { keeperId: 'dup', engineName: 'kp-dup-1', runtimeId: null, readers: 'OWNER_ONLY' },
      { keeperId: 'dup', engineName: 'kp-dup-2', runtimeId: 'rt-1', readers: 'OWNER_ONLY' },
    ])).toThrow()
    expect(() => decodePersonalKeepersList([
      { keeperId: 'alpha', engineName: 'kp-same', runtimeId: null, readers: 'OWNER_ONLY' },
      { keeperId: 'beta', engineName: 'kp-same', runtimeId: null, readers: 'OWNER_ONLY' },
    ])).toThrow()
    expect(decodePersonalKeepersList([
      { keeperId: 'alpha', engineName: 'kp-alpha', runtimeId: null, readers: 'OWNER_ONLY' },
      { keeperId: 'beta', engineName: 'kp-beta', runtimeId: 'rt-1', readers: 'SHARED_POOL' },
    ])).toEqual([
      { keeper_id: 'alpha', engine_name: 'kp-alpha', runtime_id: null, readers: 'owner_only' },
      { keeper_id: 'beta', engine_name: 'kp-beta', runtime_id: 'rt-1', readers: 'shared_pool' },
    ])

    expect(() => decodePersonalKeepersList([
      { keeperId: 'alpha', engineName: 'kp-alpha', runtimeId: null, readers: 'EVERYONE' as never },
    ])).toThrow()

    // 2. Query.providerAccounts
    expect(() => decodePersonalProviderAccounts({
      accounts: [{ providerAccountId: 'pa-1', kind: 'OAUTH' as never, integrationId: 'claude', blocked: null }],
      runtimes: [],
    })).toThrow()
    expect(decodePersonalProviderAccounts(SAMPLE_PROVIDER_ACCOUNTS).runtimes).toHaveLength(2)

    // 3. POST /api/v1/auth/keepers & /assign
    const made = { keeper_id: 'alpha', record: 'made', definition: 'written' }
    expect(() => decodeMadePersonalKeeper(made, 'other')).toThrow()
    expect(() => decodeMadePersonalKeeper({ ...made, record: 'created' }, 'alpha')).toThrow()
    expect(() => decodeMadePersonalKeeper({ keeper_id: 'alpha', record: 'made' }, 'alpha')).toThrow()
    expect(() => decodeMadePersonalKeeper({ ...made, definition: 'unknown' }, 'alpha')).toThrow()
    for (const [record, definition, outcome] of [
      ['made', 'written', 'created'],
      ['existing', 'written', 'completed'],
      ['existing', 'existing', 'existing'],
      ['made', 'existing', 'existing'],
    ]) {
      expect(decodeMadePersonalKeeper({ keeper_id: 'alpha', record, definition }, 'alpha'))
        .toEqual({ keeper_id: 'alpha', outcome })
    }

    expect(() => decodeAssignedPersonalKeeper({ keeper_id: 'alpha', runtime_id: 'rt-2', record: 'assigned' }, 'alpha', 'rt-1')).toThrow()
    expect(() => decodeAssignedPersonalKeeper({ keeper_id: 'alpha', runtime_id: 'rt-1', record: 'ok' }, 'alpha', 'rt-1')).toThrow()
    expect(decodeAssignedPersonalKeeper({ keeper_id: 'alpha', runtime_id: 'rt-1', record: 'assigned' }, 'alpha', 'rt-1')).toEqual({
      keeper_id: 'alpha',
      runtime_id: 'rt-1',
      record: 'assigned',
    })

    expect(() => decodePersonalKeeperReadersSet({ keeper_id: 'other', readers: 'shared_pool', record: 'set' }, 'alpha', 'shared_pool')).toThrow()
    expect(() => decodePersonalKeeperReadersSet({ keeper_id: 'alpha', readers: 'owner_only', record: 'set' }, 'alpha', 'shared_pool')).toThrow()
    expect(() => decodePersonalKeeperReadersSet({ keeper_id: 'alpha', readers: 'shared_pool', record: 'assigned' }, 'alpha', 'shared_pool')).toThrow()
    expect(decodePersonalKeeperReadersSet({ keeper_id: 'alpha', readers: 'shared_pool', record: 'existing' }, 'alpha', 'shared_pool')).toEqual({
      keeper_id: 'alpha',
      readers: 'shared_pool',
      record: 'existing',
    })

    // 4. GET /api/v1/auth/keepers/conversation
    expect(() => decodePersonalConversation({}, 'alpha')).toThrow()
    expect(() => decodePersonalConversation({
      keeper_id: 'alpha',
      current_conversation_id: null,
      conversations: 'bad',
      conversation_id: null,
      turns: [],
    }, 'alpha')).toThrow()
    expect(() => decodePersonalConversation({
      keeper_id: 'alpha',
      current_conversation_id: null,
      conversations: [],
      conversation_id: null,
      turns: [{ message: 'hi', asked_at_ms: 1000, outcome: 'unrecorded', model_may_have_read: true }],
    }, 'alpha')).toThrow()
    expect(() => decodePersonalConversation({
      keeper_id: 'alpha',
      current_conversation_id: 'c-1',
      conversations: [{ conversation_id: 'c-1', provider_account_id: 'pa-1', started_at_ms: 1000, deletion: 'pending' }],
      conversation_id: 'c-1',
      turns: [],
    }, 'alpha')).toThrow()
    expect(() => decodePersonalConversation({
      keeper_id: 'alpha',
      current_conversation_id: 'c-1',
      conversations: [{ conversation_id: 'c-1', provider_account_id: 'pa-1', started_at_ms: 1000 }],
      conversation_id: 'c-1',
      turns: [{ message: 'hi', asked_at_ms: 1000, outcome: 'unknown_outcome' }],
    }, 'alpha')).toThrow()
    // Valid historical read + deletion: failed entry when current_conversation_id is null
    const decodedConv = decodePersonalConversation({
      keeper_id: 'alpha',
      current_conversation_id: null,
      conversations: [
        { conversation_id: 'c-old', provider_account_id: 'pa-1', started_at_ms: 1_700_000_000_000 },
        { conversation_id: 'c-stuck', provider_account_id: 'pa-1', started_at_ms: 1_700_000_005_000, deletion: 'failed' },
      ],
      conversation_id: 'c-old',
      turns: [
        {
          message: 'hello',
          asked_at_ms: 1_700_000_001_000,
          outcome: 'answered',
          text: 'world',
          model: 'claude-sonnet-4-6',
          answered_at_ms: 1_700_000_002_000,
        },
        {
          message: 'retry',
          asked_at_ms: 1_700_000_003_000,
          outcome: 'failed',
          failure: 'no_quota',
          failed_at_ms: 1_700_000_004_000,
          model_may_have_read: true,
        },
        {
          message: 'interrupted',
          asked_at_ms: 1_700_000_005_000,
          outcome: 'unrecorded',
          model_may_have_read: true,
        },
      ],
    }, 'alpha', 'c-old')
    expect(decodedConv.conversations).toHaveLength(2)
    expect(decodedConv.conversations[1]?.deletion).toBe('failed')
    expect(decodedConv.turns).toHaveLength(3)

    // 5. POST /api/v1/auth/keepers/turn
    expect(() => decodePersonalTurnAnswer({
      keeper_id: 'alpha',
      runtime_id: 'rt-1',
      model: 'claude-sonnet-4-6',
      text: 'ok',
      conversation_id: 'c-1',
    }, 'alpha')).toThrow()
    expect(decodePersonalTurnAnswer({
      keeper_id: 'alpha',
      runtime_id: 'rt-1',
      model: 'codex-1',
      text: 'ephemeral answer',
    }, 'alpha')).toEqual({
      keeper_id: 'alpha',
      runtime_id: 'rt-1',
      model: 'codex-1',
      text: 'ephemeral answer',
      recorded: false,
      conversation_id: null,
      continued: null,
    })

    // 6. POST /conversation & DELETE /conversation/<id>
    expect(() => decodeStartedPersonalConversation({ keeper_id: 'alpha', conversation_id: '' }, 'alpha')).toThrow()
    expect(() => decodeDeletedPersonalConversation({ conversation_id: 'c-1', vendor_copy: 'deleted' }, 'c-1')).toThrow()
    expect(decodeDeletedPersonalConversation({ conversation_id: 'c-1', vendor_copy: 'may_remain' }, 'c-1')).toEqual({
      conversation_id: 'c-1',
      vendor_copy: 'may_remain',
    })

    // 7. Validators
    expect(validatePersonalKeeperName('').ok).toBe(false)
    expect(validatePersonalKeeperName('   ').ok).toBe(false)
    expect(validatePersonalKeeperName('bad/name').ok).toBe(false)
    expect(validatePersonalKeeperName('has space').ok).toBe(false)
    expect(validatePersonalKeeperName('한글').ok).toBe(false)
    expect(validatePersonalKeeperName('  good_keeper-1.0  ')).toEqual({ ok: true, value: 'good_keeper-1.0' })

    // An existing owner id is looked up as issued. New names are lowercase.
    expect(validatePersonalKeeperName(' MyKeeper ', ['MyKeeper'])).toEqual({ ok: true, value: 'MyKeeper' })
    expect(validatePersonalKeeperName('MyKeeper', ['mykeeper']).ok).toBe(false)
    for (const upper of ['Alpha', 'my-Keeper', 'BOT_1', 'aB']) {
      const res = validatePersonalKeeperName(upper)
      expect(res.ok).toBe(false)
      if (!res.ok) {
        expect(res.error).toContain('대문자')
      }
    }

    expect(validatePersonalTurnMessage('   \n\t ').ok).toBe(false)
    expect(validatePersonalTurnMessage('a'.repeat(PERSONAL_KEEPER_MESSAGE_MAX_BYTES + 1)).ok).toBe(false)
    expect(validatePersonalTurnMessage('안녕').ok).toBe(true)
  })

  it('fails closed before calling fetch when session is player or signed out and enforces strict assign key order + CSRF header', async () => {
    const fetchSpy = vi.fn()
    vi.stubGlobal('fetch', fetchSpy)

    // Player and signed-out sessions must never hit /api/v1/auth/keepers*
    for (const denied of [makePlayerSession(), makeSignedOutSession()]) {
      authSession.value = denied
      expect((await fetchPersonalKeepersApi()).ok).toBe(false)
      expect((await fetchPersonalProviderAccountsApi()).ok).toBe(false)
      expect((await createPersonalKeeperApi('alpha', 'Private role', 'autonomous')).ok).toBe(false)
      expect((await assignPersonalKeeperRuntimeApi('alpha', 'rt-1', 'change')).ok).toBe(false)
      expect((await assignPersonalKeeperRuntimeApi('alpha', 'rt-1', 'initial')).ok).toBe(false)
      expect((await setPersonalKeeperReadersApi('alpha', 'shared_pool')).ok).toBe(false)
      expect((await fetchPersonalConversationApi('alpha')).ok).toBe(false)
      expect((await startPersonalConversationApi('alpha')).ok).toBe(false)
      expect((await sendPersonalKeeperTurnApi('alpha', 'hello')).ok).toBe(false)
      expect((await deletePersonalConversationApi('c-1')).ok).toBe(false)
    }
    expect(fetchSpy).not.toHaveBeenCalled()

    // Multi-account worker: verify strict JSON key order on POST /assign + CSRF header + zero Authorization header
    authSession.value = makeMaSession('worker')
    const captured: { url: string; method: string; body: string | null; csrf: string | null; auth: string | null }[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const headers = new Headers(init?.headers)
      captured.push({
        url: String(input),
        method: init?.method ?? 'GET',
        body: typeof init?.body === 'string' ? init.body : null,
        csrf: headers.get('x-masc-csrf-token'),
        auth: headers.get('authorization'),
      })
      return jsonResponse({ keeper_id: 'alpha', runtime_id: 'rt-claude-sonnet', record: 'assigned' })
    }))

    const assignRes = await assignPersonalKeeperRuntimeApi('alpha', 'rt-claude-sonnet', 'change')
    expect(assignRes.ok).toBe(true)
    expect(captured).toEqual([
      {
        url: '/api/v1/auth/keepers/assign',
        method: 'POST',
        body: '{"keeper_id":"alpha","runtime_id":"rt-claude-sonnet"}',
        csrf: 'csrf-worker-tok',
        auth: null,
      },
    ])

    // POST /readers: keeper_id first, readers second, as `auth_preview_keeper.ml` reads it.
    captured.length = 0
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const headers = new Headers(init?.headers)
      captured.push({
        url: String(input),
        method: init?.method ?? 'GET',
        body: typeof init?.body === 'string' ? init.body : null,
        csrf: headers.get('x-masc-csrf-token'),
        auth: headers.get('authorization'),
      })
      return jsonResponse({ keeper_id: 'alpha', readers: 'shared_pool', record: 'set' })
    }))
    const readersRes = await setPersonalKeeperReadersApi('alpha', 'shared_pool')
    expect(readersRes.ok).toBe(true)
    expect(captured).toEqual([
      {
        url: '/api/v1/auth/keepers/readers',
        method: 'POST',
        body: '{"keeper_id":"alpha","readers":"shared_pool"}',
        csrf: 'csrf-worker-tok',
        auth: null,
      },
    ])
  })
})

describe('Multi-Account Personal Keepers UI flows (Worker & Admin)', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetPortraitCacheForTests()
    resetRouterForTests('/keepers?scope=personal')
    resetShellStateForTests()
    resourceCache.clearAll()
  })

  afterEach(() => {
    cleanup()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
  })

  it('supports full MA Worker personal keeper lifecycle: list, create, assign, read/switch/start/turn/delete conversations with zero SU /api/v1/keepers/* 404 calls', async () => {
    authSession.value = makeMaSession('worker')
    const seenRequests: { method: string; url: string; body: string | null }[] = []
    let keepersState: {
      keeper_id: string
      engine_name: string
      runtime_id: string | null
      readers: 'owner_only' | 'shared_pool'
    }[] = [
      { keeper_id: 'alpha', engine_name: 'kp-alpha', runtime_id: 'rt-claude-sonnet', readers: 'owner_only' },
    ]
    let conversationsState: {
      conversation_id: string
      provider_account_id: string
      started_at_ms: number
      deletion?: 'failed'
    }[] = [
      { conversation_id: 'conv-old-1', provider_account_id: 'pa-claude-1', started_at_ms: 1_700_000_000_000 },
      { conversation_id: 'conv-cur-2', provider_account_id: 'pa-claude-1', started_at_ms: 1_700_000_100_000 },
      { conversation_id: 'conv-bad-3', provider_account_id: 'pa-claude-1', started_at_ms: 1_700_000_150_000, deletion: 'failed' },
    ]
    let currentConvId: string | null = 'conv-cur-2'
    const turnsByConv: Record<string, Record<string, unknown>[]> = {
      'conv-old-1': [
        {
          message: 'Earlier question',
          asked_at_ms: 1_700_000_010_000,
          outcome: 'answered',
          text: 'Earlier answer',
          model: 'claude-sonnet-4-6',
          answered_at_ms: 1_700_000_020_000,
        },
      ],
      'conv-cur-2': [
        {
          message: 'Failed prompt',
          asked_at_ms: 1_700_000_110_000,
          outcome: 'failed',
          failure: 'no_quota',
          failed_at_ms: 1_700_000_115_000,
          model_may_have_read: true,
        },
      ],
    }

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const method = (init?.method ?? 'GET').toUpperCase()
      const body = typeof init?.body === 'string' ? init.body : null
      seenRequests.push({ method, url, body })

      const operation = graphqlOperation(url, init)
      if (method === 'GET' && operation === 'PersonalKeepersWireListQuery') {
        return jsonResponse({ data: { personalKeepers: toGqlPersonalKeepers(keepersState) } })
      }
      if (method === 'GET' && operation === 'PersonalKeepersWireProviderAccountsQuery') {
        const { accounts, runtimes } = SAMPLE_PROVIDER_ACCOUNTS
        return jsonResponse({ data: { providerAccounts: {
          accounts: [...accounts, { providerAccountId: 'pa-codex', kind: 'LOGIN', integrationId: 'codex', blocked: null }],
          runtimes: [...runtimes, { runtimeId: 'rt-codex', providerAccountId: 'pa-codex', model: 'gpt-5.4', effort: null, thinking: null, unread: null }],
        } } })
      }
      if (operation === 'IntegrationsReadQuery') {
        return jsonResponse({ data: { personIntegrations: [{
          integrationId: 'codex',
          displayName: 'Codex',
          connect: ['LOGIN'],
          models: [{ model: 'gpt-5.4', efforts: [], thinkingSwitch: false }],
          calls: { __typename: 'PersonIntegrationCallsRefused', refusal: 'NATIVE_TOOLS_REACH_OTHER_HOMES' },
        }] } })
      }
      if (method === 'POST' && url === '/api/v1/auth/keepers') {
        const parsed = JSON.parse(body ?? '{}') as { keeper_id: string }
        keepersState = [
          ...keepersState,
          { keeper_id: parsed.keeper_id, engine_name: `kp-${parsed.keeper_id}`, runtime_id: null, readers: 'owner_only' },
        ]
        return jsonResponse({ keeper_id: parsed.keeper_id, record: 'made', definition: 'written' })
      }
      if (method === 'POST' && url === '/api/v1/auth/keepers/assign') {
        const parsed = JSON.parse(body ?? '{}') as { keeper_id: string; runtime_id: string }
        keepersState = keepersState.map((k) =>
          k.keeper_id === parsed.keeper_id ? { ...k, runtime_id: parsed.runtime_id } : k,
        )
        return jsonResponse({ keeper_id: parsed.keeper_id, runtime_id: parsed.runtime_id, record: 'assigned' })
      }
      if (method === 'GET' && url.startsWith('/api/v1/auth/keepers/conversation?')) {
        const params = new URLSearchParams(url.split('?')[1] ?? '')
        const keeperId = params.get('keeper_id') ?? ''
        const reqConvId = params.get('conversation_id')
        const shownId = reqConvId ?? currentConvId
        return jsonResponse({
          keeper_id: keeperId,
          current_conversation_id: currentConvId,
          conversations: conversationsState,
          conversation_id: shownId,
          turns: shownId ? (turnsByConv[shownId] ?? []) : [],
        })
      }
      if (method === 'POST' && url === '/api/v1/auth/keepers/turn') {
        const parsed = JSON.parse(body ?? '{}') as { keeper_id: string; message: string }
        const convId = currentConvId ?? 'conv-cur-2'
        turnsByConv[convId] = [
          ...(turnsByConv[convId] ?? []),
          {
            message: parsed.message,
            asked_at_ms: 1_700_000_200_000,
            outcome: 'answered',
            text: `Reply to: ${parsed.message}`,
            model: 'claude-sonnet-4-6',
            answered_at_ms: 1_700_000_201_000,
          },
        ]
        return jsonResponse({
          keeper_id: parsed.keeper_id,
          runtime_id: 'rt-claude-sonnet',
          model: 'claude-sonnet-4-6',
          text: `Reply to: ${parsed.message}`,
          conversation_id: convId,
          continued: true,
        })
      }
      if (method === 'POST' && url === '/api/v1/auth/keepers/conversation') {
        const parsed = JSON.parse(body ?? '{}') as { keeper_id: string }
        const newId = 'conv-new-4'
        currentConvId = newId
        conversationsState = [
          ...conversationsState,
          { conversation_id: newId, provider_account_id: 'pa-claude-1', started_at_ms: 1_700_000_300_000 },
        ]
        turnsByConv[newId] = []
        return jsonResponse({ keeper_id: parsed.keeper_id, conversation_id: newId })
      }
      if (method === 'DELETE' && url.startsWith('/api/v1/auth/keepers/conversation/')) {
        const convId = decodeURIComponent(url.slice('/api/v1/auth/keepers/conversation/'.length))
        conversationsState = conversationsState.filter((c) => c.conversation_id !== convId)
        if (currentConvId === convId) currentConvId = null
        return jsonResponse({ conversation_id: convId, vendor_copy: 'may_remain' })
      }
      throw new Error(`Unexpected request: ${method} ${url}`)
    }))

    const onNavigate = vi.fn()
    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" onNavigate=${onNavigate} onInspect=${vi.fn()} />`)

    // 1. Renders personal keeper list + current conversation failed turn with model_may_have_read notice
    await waitFor(() => {
      expect(view.getByTestId('ma-turn-failed')).toBeTruthy()
      expect(view.container.textContent).toContain('모델이 이 메시지를 읽었을 수 있습니다')
    })

    // 2. Switch to historical conversation -> read-only banner + earlier turn shown
    fireEvent.click(view.container.querySelector('[data-conversation-id="conv-old-1"] .kp-ma-conv-select')!)
    await waitFor(() => {
      expect(view.getByTestId('ma-historical-banner')).toBeTruthy()
      expect(view.container.textContent).toContain('Earlier answer')
    })

    // Return to current conversation
    fireEvent.click(view.getByRole('button', { name: '현재 대화로 이동' }))
    await waitFor(() => {
      expect(view.queryByTestId('ma-historical-banner')).toBeNull()
      expect((view.getByTestId('ma-send-turn-btn') as HTMLButtonElement).disabled).toBe(false)
    })

    // 3. Send a synchronous turn and confirm transcript updates from authoritative re-read
    const textarea = view.getByLabelText('개인 Keeper 메시지 입력')
    fireEvent.input(textarea, { target: { value: 'Hello personal keeper' } })
    fireEvent.click(view.getByTestId('ma-send-turn-btn'))
    await waitFor(() => {
      expect(view.container.textContent).toContain('Reply to: Hello personal keeper')
    })

    // 4. Reassign runtime via header dropdown -> strict key order body
    const rtSelect = view.getByTestId('ma-header-runtime-select') as HTMLSelectElement
    rtSelect.value = 'rt-claude-opus'
    fireEvent(rtSelect, new Event('change', { bubbles: true }))
    await waitFor(() => {
      expect((view.getByTestId('ma-header-assign-btn') as HTMLButtonElement).disabled).toBe(false)
    })
    fireEvent.click(view.getByTestId('ma-header-assign-btn'))
    await waitFor(() => {
      expect(view.getByTestId('ma-keeper-runtime-pill').textContent).toContain('claude-opus-4-6')
    })
    const assignReq = seenRequests.find((r) => r.url === '/api/v1/auth/keepers/assign')
    expect(assignReq?.body).toBe('{"keeper_id":"alpha","runtime_id":"rt-claude-opus"}')

    // 5. Start new conversation
    fireEvent.click(view.getByTestId('ma-new-conversation-btn'))
    await waitFor(() => {
      expect(view.container.querySelector('[data-conversation-id="conv-new-4"]')).not.toBeNull()
    })

    // 6. Retry deleting the failed-deletion conversation (conv-bad-3)
    fireEvent.click(view.getByTestId('ma-delete-conv-conv-bad-3'))
    fireEvent.click(view.getByTestId('ma-confirm-delete-conv-bad-3'))
    await waitFor(() => {
      expect(view.container.querySelector('[data-conversation-id="conv-bad-3"]')).toBeNull()
    })
    expect(shellToasts.value.some((t) => t.message.includes('서비스에는 사본'))).toBe(true)

    // 7. Create a new personal keeper with initial runtime
    fireEvent.click(view.getByTestId('ma-create-keeper-btn'))
    fireEvent.input(view.getByLabelText('개인 Keeper 이름'), { target: { value: 'worker-bot' } })
    const role = view.getByLabelText('개별 지시문')
    const prefix = '제안서를 검토합니다.\n  금액은 원으로 적습니다.'
    const room = PERSONAL_KEEPER_INSTRUCTIONS_MAX_BYTES - new TextEncoder().encode(prefix).length
    const instructions = prefix + 'x'.repeat(room)
    fireEvent.input(role, { target: { value: instructions + 'x' } })
    fireEvent.click(view.getByTestId('ma-create-keeper-submit'))
    expect(seenRequests.some((r) => r.method === 'POST' && r.url === '/api/v1/auth/keepers')).toBe(false)
    fireEvent.input(role, { target: { value: instructions } })
    fireEvent.click(view.getByRole('radio', { name: '스스로 시작' }))
    const modalRtSelect = view.getByLabelText('처음에 쓸 모델') as HTMLSelectElement
    const offered = Array.from(modalRtSelect.options, (option) => option.value)
    expect(offered).not.toContain('rt-codex')
    expect(offered).toContain('rt-claude-sonnet')
    fireEvent.change(modalRtSelect, { target: { value: 'rt-claude-sonnet' } })
    fireEvent.click(view.getByTestId('ma-create-keeper-submit'))
    await waitFor(() => {
      expect(onNavigate).toHaveBeenCalledWith('/keepers/worker-bot/chat?scope=personal')
    })
    const made = seenRequests.find((r) => r.method === 'POST' && r.url === '/api/v1/auth/keepers')
    expect(JSON.parse(made?.body ?? 'null')).toEqual({
      keeper_id: 'worker-bot', activation_mode: 'autonomous', instructions,
    })
    expect(seenRequests.some((r) => r.method === 'POST' && r.url === '/api/v1/auth/keepers/assign' && r.body === '{"keeper_id":"worker-bot","runtime_id":"rt-claude-sonnet","if_unassigned":true}')).toBe(true)

    // 8. ZERO single-user 404 endpoints were ever called
    expect(seenRequests.some((r) =>
      r.url.startsWith('/api/v1/keepers')
      || r.url.startsWith('/api/v1/gate/keepers')
      || r.url.includes('portrait.png')
      || r.url.startsWith('/api/v1/config/schema')
      || isSandboxesFleetGqlUrl(r.url)
      || isKeeperSandboxGqlUrl(r.url)
      || r.url.startsWith('/api/v1/infra/sandboxes'),
    )).toBe(false)
  })

  it('puts a Personal Keeper in the shared pool from the config tab and takes it out again', async () => {
    authSession.value = makeMaSession('worker')
    const posted: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const method = init?.method ?? 'GET'
      const operation = graphqlOperation(url, init)
      if (method === 'GET' && operation === 'PersonalKeepersWireListQuery') {
        return jsonResponse({
          data: {
            personalKeepers: [{ keeperId: 'alpha', engineName: 'kp-alpha', runtimeId: 'rt-claude-sonnet', readers: 'OWNER_ONLY' }],
          },
        })
      }
      if (method === 'GET' && operation === 'PersonalKeepersWireProviderAccountsQuery') {
        return jsonResponse({ data: { providerAccounts: SAMPLE_PROVIDER_ACCOUNTS } })
      }
      if (method === 'POST' && url === '/api/v1/auth/keepers/readers') {
        const body = String(init?.body)
        posted.push(body)
        const { keeper_id, readers } = JSON.parse(body) as { keeper_id: string; readers: string }
        return jsonResponse({ keeper_id, readers, record: 'set' })
      }
      throw new Error(`Unexpected fetch: ${method} ${url}`)
    }))

    const view = render(
      html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="detail" entityId="alpha" entityTab="config" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    await waitFor(() => {
      expect(view.getByTestId('ma-readers-card').getAttribute('data-readers')).toBe('owner_only')
    })
    expect(view.queryByTestId('ma-keeper-readers-pill')).toBeNull()

    fireEvent.click(view.getByTestId('ma-readers-btn'))
    await waitFor(() => {
      expect(view.getByTestId('ma-readers-card').getAttribute('data-readers')).toBe('shared_pool')
    })
    expect(view.getByTestId('ma-keeper-readers-pill')).toBeTruthy()

    fireEvent.click(view.getByTestId('ma-readers-btn'))
    await waitFor(() => {
      expect(view.getByTestId('ma-readers-card').getAttribute('data-readers')).toBe('owner_only')
    })
    expect(view.queryByTestId('ma-keeper-readers-pill')).toBeNull()
    expect(posted).toEqual([
      '{"keeper_id":"alpha","readers":"shared_pool"}',
      '{"keeper_id":"alpha","readers":"owner_only"}',
    ])
  })

  it('shows a refused readers change on the card and rereads the list after a server error', async () => {
    authSession.value = makeMaSession('worker')
    let listReads = 0
    const answers = [
      jsonResponse({ error: 'No Keeper of yours has this name.' }, 404),
      jsonResponse({ error: 'The Keeper could not be recorded.' }, 503),
    ]
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const method = init?.method ?? 'GET'
      const operation = graphqlOperation(url, init)
      if (method === 'GET' && operation === 'PersonalKeepersWireListQuery') {
        listReads += 1
        return jsonResponse({
          data: {
            personalKeepers: [{ keeperId: 'alpha', engineName: 'kp-alpha', runtimeId: 'rt-claude-sonnet', readers: 'OWNER_ONLY' }],
          },
        })
      }
      if (method === 'GET' && operation === 'PersonalKeepersWireProviderAccountsQuery') {
        return jsonResponse({ data: { providerAccounts: SAMPLE_PROVIDER_ACCOUNTS } })
      }
      if (method === 'POST' && url === '/api/v1/auth/keepers/readers') {
        const answer = answers.shift()
        if (!answer) throw new Error('an unexpected third readers change')
        return answer
      }
      throw new Error(`Unexpected fetch: ${method} ${url}`)
    }))

    const view = render(
      html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="detail" entityId="alpha" entityTab="config" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    await waitFor(() => {
      expect(view.getByTestId('ma-readers-card').getAttribute('data-readers')).toBe('owner_only')
    })
    const readsBefore = listReads

    fireEvent.click(view.getByTestId('ma-readers-btn'))
    await waitFor(() => {
      expect(view.getByTestId('ma-readers-error')).toBeTruthy()
    })
    expect(view.getByTestId('ma-readers-card').getAttribute('data-readers')).toBe('owner_only')
    expect(listReads).toBe(readsBefore)

    fireEvent.click(view.getByTestId('ma-readers-btn'))
    await waitFor(() => {
      expect(listReads).toBe(readsBefore + 1)
    })
    expect(view.getByTestId('ma-readers-error')).toBeTruthy()
    expect(view.getByTestId('ma-readers-card').getAttribute('data-readers')).toBe('owner_only')
  })

  it('retries the personal list from a named detail and opens the creation dialog there if the keeper is absent', async () => {
    authSession.value = makeMaSession('worker')
    let unavailable = true
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const operation = graphqlOperation(url, init)
      if (operation === 'PersonalKeepersWireListQuery') {
        return unavailable ? jsonResponse({ error: { message: 'offline' } }, 503) : jsonResponse({ data: { personalKeepers: [] } })
      }
      if (operation === 'PersonalKeepersWireProviderAccountsQuery') {
        return jsonResponse({ data: { providerAccounts: SAMPLE_PROVIDER_ACCOUNTS } })
      }
      return jsonResponse({ data: { personIntegrations: [] } })
    }))
    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="detail" entityId="missing" entityTab="chat" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const stage = view.container.querySelector<HTMLElement>('.kp-stage')!
    await waitFor(() => expect(stage.querySelector('[role="alert"]')).not.toBeNull())
    expect(view.queryByTestId('ma-keeper-not-found')).toBeNull()

    unavailable = false
    const retry = view.getByRole('button', { name: '목록 다시 불러오기' })
    retry.focus()
    fireEvent.click(retry)
    const missing = await view.findByTestId('ma-keeper-not-found')
    expect(document.activeElement).toBe(stage)
    fireEvent.click(missing.querySelector<HTMLButtonElement>('.btn-primary')!)
    const dialog = view.getByRole('dialog', { name: '새 개인 Keeper 생성' })
    expect(dialog.closest('.kp-roster')).toBeNull()
    expect(dialog.contains(view.getByLabelText('개인 Keeper 이름'))).toBe(true)
  })

  it('keeps SU-only tabs (memory, portrait-candle, work-sandbox, config) honest in MA Admin and rejects malformed payloads without silent fallback', async () => {
    authSession.value = makeMaSession('admin')
    const seenUrls: string[] = []

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      seenUrls.push(url)
      const operation = graphqlOperation(url, init)
      if (operation === 'PersonalKeepersWireListQuery') {
        return jsonResponse({ data: { personalKeepers: [{ keeperId: 'admin-keeper', engineName: 'kp-admin-keeper', runtimeId: 'rt-claude-sonnet', readers: 'OWNER_ONLY' }] } })
      }
      if (operation === 'PersonalKeepersWireProviderAccountsQuery') {
        return jsonResponse({ data: { providerAccounts: SAMPLE_PROVIDER_ACCOUNTS } })
      }
      if (operation === 'IntegrationsReadQuery') {
        return jsonResponse({ data: { personIntegrations: [] } })
      }
      throw new Error(`Unexpected SU fetch in MA SU-only tab: ${url}`)
    }))

    for (const tab of ['memory', 'portrait-candle', 'work-sandbox', 'files', 'config', 'prompt'] as const) {
      seenUrls.length = 0
      const view = render(
        html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="detail" entityId="admin-keeper" entityTab=${tab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      )
      await waitFor(() => {
        const notice = view.getByTestId('ma-keeper-operator-only-tab')
        expect(notice.getAttribute('data-tab')).toBe(tab)
      })
      expect(seenUrls.some((u) =>
        u.startsWith('/api/v1/keepers')
        || u.startsWith('/api/v1/config/schema')
        || isSandboxesFleetGqlUrl(u)
        || isKeeperSandboxGqlUrl(u)
        || u.startsWith('/api/v1/infra/sandboxes')
        || graphqlOperation(u) === 'KeeperCandleLedgerQuery'
        || u.startsWith('/api/v1/workspace')
        || u.startsWith('/api/v1/lsp'),
      )).toBe(false)
      view.unmount()
    }

    // Malformed Query.personalKeepers payload surfaces explicit decode error instead of empty list
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const operation = graphqlOperation(url, init)
      if (operation === 'PersonalKeepersWireListQuery') {
        return jsonResponse({ data: { personalKeepers: [null] } })
      }
      if (operation === 'PersonalKeepersWireProviderAccountsQuery') {
        return jsonResponse({ data: { providerAccounts: SAMPLE_PROVIDER_ACCOUNTS } })
      }
      return jsonResponse({ data: { personIntegrations: [] } })
    }))
    const badView = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await waitFor(() => {
      expect(badView.getByTestId('ma-keepers-list-error').textContent).toContain('서버 응답 형식이 계약과 다릅니다')
    })
    badView.unmount()
  })

  it('subscribes to GET /api/v1/auth/events keeper preview/chat events without roster storms and aborts/purges cleanly on sign-out and epoch change', async () => {
    authSession.value = makeMaSession('worker', 'acct-alice', 'csrf-alice')
    let keeperListCalls = 0
    let convReadCalls = 0
    let abortedTurnSignal: AbortSignal | null = null
    let releaseSlowTurn!: () => void

    const encoder = new TextEncoder()
    let sseController!: ReadableStreamDefaultController<Uint8Array>
    const sseStream = new ReadableStream<Uint8Array>({
      start(controller) {
        sseController = controller
      },
    })

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const method = (init?.method ?? 'GET').toUpperCase()
      if (url === '/api/v1/auth/events') {
        return new Response(sseStream, { status: 200, headers: observerHeaders })
      }
      const operation = graphqlOperation(url, init)
      if (method === 'GET' && operation === 'PersonalKeepersWireListQuery') {
        keeperListCalls += 1
        return jsonResponse({ data: { personalKeepers: [{ keeperId: 'alice-keeper', engineName: 'kp-alice-keeper', runtimeId: 'rt-claude-sonnet', readers: 'OWNER_ONLY' }] } })
      }
      if (method === 'GET' && operation === 'PersonalKeepersWireProviderAccountsQuery') {
        return jsonResponse({ data: { providerAccounts: SAMPLE_PROVIDER_ACCOUNTS } })
      }
      if (method === 'GET' && url.startsWith('/api/v1/auth/keepers/conversation?')) {
        convReadCalls += 1
        return jsonResponse({
          keeper_id: 'alice-keeper',
          current_conversation_id: 'c-alice',
          conversations: [{ conversation_id: 'c-alice', provider_account_id: 'pa-claude-1', started_at_ms: 1_700_000_000_000 }],
          conversation_id: 'c-alice',
          turns: [{
            message: 'Secret Alice prompt',
            asked_at_ms: 1_700_000_001_000,
            outcome: 'answered',
            text: 'Secret Alice reply',
            model: 'claude-sonnet-4-6',
            answered_at_ms: 1_700_000_002_000,
          }],
        })
      }
      if (method === 'POST' && url === '/api/v1/auth/keepers/turn') {
        abortedTurnSignal = init?.signal ?? null
        return await new Promise<Response>((_resolve, reject) => {
          releaseSlowTurn = () => reject(new DOMException('Aborted', 'AbortError'))
          init?.signal?.addEventListener('abort', () => reject(new DOMException('Aborted', 'AbortError')), { once: true })
        })
      }
      throw new Error(`Unexpected request: ${method} ${url}`)
    }))

    // Start shared MA observer stream (`GET /api/v1/auth/events`)
    const streamPromise = startObserverStream({ autoReconnect: false })
    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)

    await waitFor(() => {
      expect(view.container.textContent).toContain('Secret Alice reply')
    })
    // The stream's first connection reads the list again once.
    await waitFor(() => {
      expect(keeperListCalls).toBe(2)
    }, { timeout: 2000 })
    const listCallsBeforePreview = keeperListCalls

    // Push keeper_turn_preview_changed over /api/v1/auth/events -> updates live preview banner WITHOUT reloading roster
    act(() => {
      sseController.enqueue(encoder.encode(
        `data: ${JSON.stringify({
          type: 'keeper_turn_preview_changed',
          name: 'kp-alice-keeper',
          observation: { preview: { status_text: 'Thinking on patch', activity: 'streaming', text_tail: 'Checking diff…' } },
        })}\n\n`,
      ))
    })

    await waitFor(() => {
      const strip = view.getByTestId('ma-keeper-observer-signal')
      expect(strip.textContent).toContain('Thinking on patch')
      expect(strip.textContent).toContain('Checking diff…')
    })
    expect(keeperListCalls).toBe(listCallsBeforePreview)

    // Verify observer frame decoder ignores unrelated non-keeper frames cleanly
    const own = new Map([['kp-alice-keeper', 'alice-keeper']])
    expect(decodePersonalKeeperObserverFrame({ id: '1', event: 'message', data: { type: 'heartbeat' }, raw: '' }, own)).toBeNull()
    // A Keeper event names its Keeper by engine name; only the person's own Keepers decode.
    const frameOf = (data: Record<string, unknown>) => ({ id: '2', event: 'message', data, raw: '' })
    expect(decodePersonalKeeperObserverFrame(
      frameOf({ type: 'keeper_chat_appended', name: 'code-reviewer-father' }), own,
    )).toBeNull()
    expect(decodePersonalKeeperObserverFrame(frameOf({ type: 'keeper_chat_appended' }), own)).toBeNull()
    expect(decodePersonalKeeperObserverFrame(
      frameOf({ type: 'keeper_chat_appended', name: 'kp-alice-keeper' }), own,
    )?.keeperId).toBe('alice-keeper')
    // A personal turn's progress carries its activity and rereads nothing.
    expect(decodePersonalKeeperObserverFrame(
      frameOf({ type: 'person_keeper_turn_changed', name: 'kp-alice-keeper', activity: 'waiting', text_tail: '' }), own,
    )).toMatchObject({
      eventType: 'person_keeper_turn_changed',
      keeperId: 'alice-keeper',
      activity: 'waiting',
      textTail: null,
      refreshConversation: false,
    })

    // Start a slow turn, then simulate sign-out + sessionEpoch bump -> aborts in-flight turn & purges Alice's state
    fireEvent.input(view.getByLabelText('개인 Keeper 메시지 입력'), { target: { value: 'In-flight turn before logout' } })
    fireEvent.click(view.getByTestId('ma-send-turn-btn'))
    await waitFor(() => {
      expect(abortedTurnSignal).not.toBeNull()
      expect(view.getByTestId('ma-turn-pending')).toBeTruthy()
    })

    act(() => {
      authSession.value = makeSignedOutSession({ google: true, github: true })
      bumpSessionEpoch()
    })

    await waitFor(() => {
      expect(view.getByTestId('keepers-mode-notice')).toBeTruthy()
    })
    expect(abortedTurnSignal!.aborted).toBe(true)
    expect(view.container.textContent).not.toContain('Secret Alice reply')
    expect(view.container.textContent).not.toContain('alice-keeper')
    expect(convReadCalls).toBeGreaterThanOrEqual(1)

    try { sseController.close() } catch { /* stream already cancelled by epoch bump */ }
    releaseSlowTurn()
    await streamPromise.catch(() => {})
  })

  it('rereads the shown Keeper only for its own events on an Admin stream, without hiding the empty chat', async () => {
    // An Admin's GET /api/v1/auth/events also carries the operator Keepers they
    // may read. Before the fix every Keeper frame reread the shown chat: 30
    // frames of another Keeper made 7 rereads and hid the empty chat 7 times.
    authSession.value = makeMaSession('admin')
    resetRouterForTests('/keepers/test1/chat?scope=personal')
    const reads: string[] = []
    let keeperListCalls = 0
    const encoder = new TextEncoder()
    let sseController!: ReadableStreamDefaultController<Uint8Array>
    const sseStream = new ReadableStream<Uint8Array>({ start(controller) { sseController = controller } })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') return new Response(sseStream, { status: 200, headers: observerHeaders })
      const operation = graphqlOperation(url, init)
      if (operation === 'PersonalKeepersWireListQuery') {
        keeperListCalls += 1
        return jsonResponse({
          data: {
            personalKeepers: [
              { keeperId: 'test1', engineName: 'kp-test1', runtimeId: null, readers: 'OWNER_ONLY' },
              { keeperId: 'test2', engineName: 'kp-test2', runtimeId: null, readers: 'OWNER_ONLY' },
            ],
          },
        })
      }
      if (operation === 'PersonalKeepersWireProviderAccountsQuery') return jsonResponse({ data: { providerAccounts: { accounts: [], runtimes: [] } } })
      if (url.startsWith('/api/v1/auth/keepers/conversation?')) {
        reads.push(url)
        // Hold the read so a loading state would stay on screen across tasks.
        await new Promise((resolve) => setTimeout(resolve, 80))
        const keeperId = new URLSearchParams(url.split('?')[1] ?? '').get('keeper_id')
        return jsonResponse({ keeper_id: keeperId, current_conversation_id: null, conversations: [], conversation_id: null, turns: [] })
      }
      throw new Error(`Unexpected request: ${url}`)
    }))

    const streamPromise = startObserverStream({ autoReconnect: false })
    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" entityId="test1" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await waitFor(() => {
      expect(view.getByTestId('ma-conversation-empty')).toBeTruthy()
    })
    // The stream's first connection reads the list again at once, and the chat 450 ms later.
    await waitFor(() => {
      expect(keeperListCalls).toBe(2)
      expect(reads.length).toBe(2)
    }, { timeout: 2000 })
    const readsBefore = reads.length
    const listCallsBefore = keeperListCalls
    let emptyChatHidden = 0
    const watcher = new MutationObserver(() => {
      if (view.queryByTestId('ma-conversation-empty') === null) emptyChatHidden += 1
    })
    watcher.observe(view.container, { childList: true, subtree: true })
    const push = (payload: Record<string, unknown>) => {
      act(() => {
        sseController.enqueue(encoder.encode(`data: ${JSON.stringify(payload)}\n\n`))
      })
    }

    for (let seq = 0; seq < 30; seq += 1) {
      push({ type: 'keeper_chat_operation_event', name: 'code-reviewer-father', operation_id: 'op-1', seq, frame_index: 0 })
    }
    push({ type: 'keeper_chat_appended', name: 'kp-test2' })
    push({
      type: 'keeper_turn_preview_changed',
      name: 'kp-test1',
      observation: { preview: { status_text: 'Own preview', text_tail: 'own tail' } },
    })
    await waitFor(() => {
      expect(view.getByTestId('ma-keeper-observer-signal').textContent).toContain('Own preview')
    })
    // A personal turn's progress shows its text and rereads nothing; another Keeper's is not shown.
    push({ type: 'person_keeper_turn_changed', name: 'kp-test1', activity: 'streaming', text_tail: 'Own partial answer' })
    push({ type: 'person_keeper_turn_changed', name: 'kp-test2', activity: 'streaming', text_tail: 'Other Keeper answer' })
    await waitFor(() => {
      expect(view.getByTestId('ma-keeper-observer-signal').textContent).toContain('Own partial answer')
    })
    // Past the 450 ms debounce a reread would have started.
    await new Promise((resolve) => setTimeout(resolve, 600))
    expect(reads.length).toBe(readsBefore)
    expect(keeperListCalls).toBe(listCallsBefore)
    const strip = view.getByTestId('ma-keeper-observer-signal').textContent
    expect(strip).not.toContain('code-reviewer-father')
    expect(strip).not.toContain('Other Keeper answer')

    // The shown Keeper's own row rereads its chat once, and the chat stays on screen.
    push({ type: 'keeper_chat_appended', name: 'kp-test1' })
    await waitFor(() => {
      expect(reads.length).toBe(readsBefore + 1)
    }, { timeout: 2000 })
    await new Promise((resolve) => setTimeout(resolve, 150))
    expect(reads.slice(readsBefore)).toEqual(['/api/v1/auth/keepers/conversation?keeper_id=test1'])
    expect(view.getByTestId('ma-conversation-empty')).toBeTruthy()
    watcher.disconnect()
    expect(emptyChatHidden).toBe(0)

    try { sseController.close() } catch { /* stream closed */ }
    await streamPromise.catch(() => {})
  })

  it('lists a Keeper made in another window when the server says the list changed', async () => {
    authSession.value = makeMaSession('worker')
    resetRouterForTests('/keepers/test1/chat?scope=personal')
    const listedKeeper = (id: string) => ({ keeperId: id, engineName: `kp-${id}`, runtimeId: null, readers: 'OWNER_ONLY' })
    let listed = [listedKeeper('test1')]
    let listReads = 0
    let sseController!: ReadableStreamDefaultController<Uint8Array>
    const sseStream = new ReadableStream<Uint8Array>({ start(controller) { sseController = controller } })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') return new Response(sseStream, { status: 200, headers: observerHeaders })
      const operation = graphqlOperation(url, init)
      if (operation === 'PersonalKeepersWireListQuery') {
        listReads += 1
        return jsonResponse({ data: { personalKeepers: listed } })
      }
      if (operation === 'PersonalKeepersWireProviderAccountsQuery') return jsonResponse({ data: { providerAccounts: { accounts: [], runtimes: [] } } })
      if (url.startsWith('/api/v1/auth/keepers/conversation?')) {
        return jsonResponse({ keeper_id: 'test1', current_conversation_id: null, conversations: [], conversation_id: null, turns: [] })
      }
      throw new Error(`Unexpected request: ${url}`)
    }))

    const streamPromise = startObserverStream({ autoReconnect: false })
    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" entityId="test1" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const row = (id: string) => view.container.querySelector(`[data-keeper="${id}"]`)
    // One read as the screen opens, and one as the stream connects.
    await waitFor(() => {
      expect(listReads).toBe(2)
      expect(row('test1')).not.toBeNull()
    })

    listed = [listedKeeper('test1'), listedKeeper('made-elsewhere')]
    act(() => {
      sseController.enqueue(new TextEncoder().encode(`data: ${JSON.stringify({
        type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic: 'personal_keepers', scope: 'workspace',
      })}\n\n`))
    })
    await waitFor(() => expect(row('made-elsewhere')).not.toBeNull(), { timeout: 2000 })
    expect(row('test1')).not.toBeNull()
    expect(listReads).toBe(3)

    try { sseController.close() } catch { /* stream closed */ }
    await streamPromise.catch(() => {})
  })

  it('keeps the turns on screen when a reread after an event fails', async () => {
    authSession.value = makeMaSession('worker')
    resetRouterForTests('/keepers/test1/chat?scope=personal')
    let conversationReads = 0
    let sseController!: ReadableStreamDefaultController<Uint8Array>
    const sseStream = new ReadableStream<Uint8Array>({ start(controller) { sseController = controller } })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') return new Response(sseStream, { status: 200, headers: observerHeaders })
      const operation = graphqlOperation(url, init)
      if (operation === 'PersonalKeepersWireListQuery') {
        return jsonResponse({ data: { personalKeepers: [{ keeperId: 'test1', engineName: 'kp-test1', runtimeId: null, readers: 'OWNER_ONLY' }] } })
      }
      if (operation === 'PersonalKeepersWireProviderAccountsQuery') return jsonResponse({ data: { providerAccounts: { accounts: [], runtimes: [] } } })
      if (url.startsWith('/api/v1/auth/keepers/conversation?')) {
        conversationReads += 1
        if (conversationReads > 1) return jsonResponse({ error: 'Conversation temporarily unavailable.' }, 503)
        return jsonResponse({
          keeper_id: 'test1',
          current_conversation_id: 'c-1',
          conversations: [{ conversation_id: 'c-1', provider_account_id: 'pa-1', started_at_ms: 1_700_000_000_000 }],
          conversation_id: 'c-1',
          turns: [{
            message: 'hello',
            asked_at_ms: 1_700_000_001_000,
            outcome: 'answered',
            text: 'Shown answer',
            model: 'claude-sonnet-4-6',
            answered_at_ms: 1_700_000_002_000,
          }],
        })
      }
      throw new Error(`Unexpected request: ${url}`)
    }))

    const streamPromise = startObserverStream({ autoReconnect: false })
    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" entityId="test1" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await waitFor(() => {
      expect(view.container.textContent).toContain('Shown answer')
    })
    // The stream's first connection rereads the chat, and that read fails.
    await waitFor(() => {
      expect(view.getByTestId('ma-conversation-error')).toBeTruthy()
    }, { timeout: 2000 })
    expect(conversationReads).toBe(2)
    expect(view.container.textContent).toContain('Shown answer')

    try { sseController.close() } catch { /* stream closed */ }
    await streamPromise.catch(() => {})
  })

  it('keeps the open chat and the typed message when the list cannot be read again, until access is lost', async () => {
    authSession.value = makeMaSession('worker')
    resetRouterForTests('/keepers/test1/chat?scope=personal')
    let listAnswer = () => jsonResponse({ data: { personalKeepers: [{ keeperId: 'test1', engineName: 'kp-test1', runtimeId: null, readers: 'OWNER_ONLY' }] } })
    let sseController!: ReadableStreamDefaultController<Uint8Array>
    const sseStream = new ReadableStream<Uint8Array>({ start(controller) { sseController = controller } })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') return new Response(sseStream, { status: 200, headers: observerHeaders })
      const operation = graphqlOperation(url, init)
      if (operation === 'PersonalKeepersWireListQuery') return listAnswer()
      if (operation === 'PersonalKeepersWireProviderAccountsQuery') return jsonResponse({ data: { providerAccounts: { accounts: [], runtimes: [] } } })
      if (url.startsWith('/api/v1/auth/keepers/conversation?')) {
        return jsonResponse({ keeper_id: 'test1', current_conversation_id: null, conversations: [], conversation_id: null, turns: [] })
      }
      throw new Error(`Unexpected request: ${url}`)
    }))

    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" entityId="test1" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const composer = await view.findByLabelText('개인 Keeper 메시지 입력') as HTMLTextAreaElement
    fireEvent.input(composer, { target: { value: 'Half a message' } })

    // The stream's first connection reads the list again while the server is still starting.
    listAnswer = () => jsonResponse({ error: 'starting' }, 503)
    const streamPromise = startObserverStream({ autoReconnect: false })
    await view.findByTestId('ma-keepers-list-error')
    expect(composer.isConnected).toBe(true)
    expect(composer.value).toBe('Half a message')
    expect(view.container.querySelector('[data-keeper="test1"]')).not.toBeNull()

    listAnswer = () => jsonResponse({ error: 'not allowed' }, 403)
    fireEvent.click(view.getByRole('button', { name: '목록 다시 불러오기' }))
    await waitFor(() => expect(view.container.querySelector('[data-keeper="test1"]')).toBeNull())
    expect(composer.isConnected).toBe(false)

    try { sseController.close() } catch { /* stream closed */ }
    await streamPromise.catch(() => {})
  })

  it('keeps a personal draft and targets only the outcomes of this account on picture changes', async () => {
    authSession.value = makeMaSession('worker')
    const reads: string[] = []
    let releaseHistory!: () => void
    const historyGate = new Promise<void>(resolve => { releaseHistory = resolve })
    const conversations = ['earlier', 'first'].map((id, index) => ({
      conversation_id: id, provider_account_id: 'pa-claude-1', started_at_ms: 1_700_000_000_000 + index,
    }))
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const operation = graphqlOperation(url, init)
      if (operation === 'PersonalKeepersWireListQuery') {
        return jsonResponse({ data: { personalKeepers: [
          { keeperId: 'alpha', engineName: 'kp-alpha', runtimeId: 'rt-claude-sonnet', readers: 'OWNER_ONLY' },
          { keeperId: 'beta', engineName: 'kp-beta', runtimeId: 'rt-claude-sonnet', readers: 'OWNER_ONLY' },
        ] } })
      }
      if (operation === 'PersonalKeepersWireProviderAccountsQuery') {
        return jsonResponse({ data: { providerAccounts: SAMPLE_PROVIDER_ACCOUNTS } })
      }
      if (operation === 'IntegrationsReadQuery') return jsonResponse({ data: { personIntegrations: [] } })
      reads.push(url)
      if (url === '/api/v1/auth/keepers/conversation?keeper_id=beta') {
        return jsonResponse({ keeper_id: 'beta', conversation_id: null, current_conversation_id: null, conversations: [], turns: [] })
      }
      if (url === '/api/v1/auth/keepers/conversation?keeper_id=alpha&conversation_id=earlier') {
        await historyGate
        return jsonResponse({
          keeper_id: 'alpha', conversation_id: 'earlier', current_conversation_id: 'first', conversations,
          turns: [
            { message: '실패', asked_at_ms: 1_700_000_000_001, outcome: 'answered', text: '이전 답변', model: 'example', answered_at_ms: 1_700_000_000_002 },
          ],
        })
      }
      if (url === '/api/v1/auth/keepers/conversation?keeper_id=alpha') {
        return jsonResponse({
          keeper_id: 'alpha', conversation_id: 'first', current_conversation_id: 'first', conversations,
          turns: [
            { message: '실패', asked_at_ms: 1_700_000_000_001, outcome: 'answered', text: '실패', model: 'example', answered_at_ms: 1_700_000_000_002 },
            { message: '실패', asked_at_ms: 1_700_000_000_003, outcome: 'unrecorded', model_may_have_read: true },
          ],
        })
      }
      throw new Error(`Unexpected request: ${url}`)
    }))
    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" onNavigate=${navigate} onInspect=${vi.fn()} />`)
    const missing = await view.findByTestId('ma-turn-unrecorded')
    const composer = view.getByLabelText('개인 Keeper 메시지 입력') as HTMLTextAreaElement
    fireEvent.input(composer, { target: { value: '전송 전' } })
    const marked = () => view.container.querySelector('[data-chat-landmark]')
    chooseChatPicture('lodge')
    expect(currentRoute.value.path).toBe('/keepers/alpha/chat')
    expect(currentRoute.value.query).toEqual({ scope: 'personal', chatPicture: 'lodge' })
    expect(marked()).toBe(missing)
    chooseChatPicture('ink')
    expect(marked()).toBe(view.container.querySelector('article[data-role=assistant]'))
    chooseChatPicture('quiet')
    expect(marked()).toBe(missing.previousElementSibling)
    chooseChatPicture('btop')
    expect(marked()).toBeNull()
    expect(view.container.querySelector('.kp-chat-jump')).toBeNull()
    chooseChatPicture(null)
    expect(currentRoute.value.query).toEqual({ scope: 'personal' })
    expect(view.getByLabelText('개인 Keeper 메시지 입력')).toBe(composer)
    expect(composer.value).toBe('전송 전')
    expect(reads).toEqual(['/api/v1/auth/keepers/conversation?keeper_id=alpha'])

    chooseChatPicture('ink')
    fireEvent.click(view.container.querySelector('[data-conversation-id="earlier"] .kp-ma-conv-select')!)
    expect(marked()).toBeNull()
    expect(view.container.querySelector('.kp-chat-jump')).toBeNull()
    const gallery = openChatPictures()
    const reply = gallery.tile('ink')
    const art = within(gallery.dialog).getByRole('group', { name: '그림만 적용' })
    expect(art.contains(reply)).toBe(false)
    expect(art.contains(gallery.tile('btop'))).toBe(true)
    expect(reply.querySelector('[data-available=true]')).toBeNull()
    expect(gallery.tile('lodge').querySelector('[data-available=true]')).toBeNull()
    expect(gallery.tile('btop').querySelector('[data-available]')).toBeNull()
    releaseHistory()
    const answer = await view.findByText('이전 답변')
    expect(marked()).toBe(answer.closest('article'))
    expect(document.activeElement).toBe(reply)
    expect(reply.querySelector('[data-available=true]')).not.toBeNull()
    expect(gallery.tile('lodge').querySelector('[data-available=true]')).toBeNull()
    // End can reach a picture without a shortcut. Browsing there keeps the reply selected.
    fireEvent.keyDown(reply, { key: 'End' })
    expect(art.contains(document.activeElement)).toBe(true)
    expect(marked()).toBe(answer.closest('article'))
    fireEvent.keyDown(document.activeElement!, { key: 'Escape' })
    const target = answer.closest('article')!
    target.scrollIntoView = vi.fn()
    fireEvent.click(view.container.querySelector('.kp-chat-jump')!)
    expect(document.activeElement).toBe(target)
    expect(target.scrollIntoView).toHaveBeenCalledOnce()
    fireEvent.click(view.container.querySelector('.kp-roster-row[data-keeper="beta"]')!)
    await view.findByTestId('ma-conversation-empty')
    expect(currentRoute.value.path).toBe('/keepers/beta/chat')
    expect(currentRoute.value.query).toEqual({ scope: 'personal' })
    expect(marked()).toBeNull()
    expect(reads).toEqual([
      '/api/v1/auth/keepers/conversation?keeper_id=alpha',
      '/api/v1/auth/keepers/conversation?keeper_id=alpha&conversation_id=earlier',
      '/api/v1/auth/keepers/conversation?keeper_id=beta',
    ])
  })

  it('sends the displayed conversation and keeps the draft when another tab starts one', async () => {
    authSession.value = makeMaSession('worker')
    let current = 'conv-first'
    let conversationReadUnavailable = false
    const posted: unknown[] = []
    const turns: { message: string; outcome: 'answered'; text: string; model: string;
      asked_at_ms: number; answered_at_ms: number }[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const operation = graphqlOperation(url, init)
      if (operation === 'PersonalKeepersWireListQuery') {
        return jsonResponse({ data: { personalKeepers: [{ keeperId: 'alpha', engineName: 'kp-alpha', runtimeId: 'rt-claude-sonnet', readers: 'OWNER_ONLY' }] } })
      }
      if (operation === 'PersonalKeepersWireProviderAccountsQuery') return jsonResponse({ data: { providerAccounts: SAMPLE_PROVIDER_ACCOUNTS } })
      if (url === '/api/v1/auth/keepers/conversation?keeper_id=alpha') {
        if (conversationReadUnavailable) {
          return jsonResponse({ error: 'Conversation temporarily unavailable.' }, 503)
        }
        return jsonResponse({
          keeper_id: 'alpha', conversation_id: current, current_conversation_id: current, turns,
          conversations: [{ conversation_id: current, provider_account_id: 'pa-claude-1', started_at_ms: 1_700_000_000_000 }],
        })
      }
      if (url === '/api/v1/auth/keepers/turn' && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as { message: string; expected_conversation_id?: string | null }
        posted.push(body)
        if (body.expected_conversation_id !== undefined && body.expected_conversation_id !== current) {
          return jsonResponse({ error: 'Current conversation changed.', code: 'conversation_changed' }, 409)
        }
        const text = 'Reply after confirming the new conversation'
        const model = 'claude-sonnet-4-6'
        turns.push({ message: body.message, outcome: 'answered', text, model,
          asked_at_ms: 1_700_000_000_001, answered_at_ms: 1_700_000_000_002 })
        return jsonResponse({ keeper_id: 'alpha', runtime_id: 'rt-claude-sonnet', model, text,
          conversation_id: current, continued: true })
      }
      throw new Error(`Unexpected request: ${init?.method ?? 'GET'} ${url}`)
    }))

    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await waitFor(() => expect(view.container.querySelector('[data-conversation-id="conv-first"]')).not.toBeNull())
    current = 'conv-second'
    conversationReadUnavailable = true
    const draft = 'Keep this draft'
    const textarea = view.getByLabelText('개인 Keeper 메시지 입력') as HTMLTextAreaElement
    fireEvent.input(textarea, { target: { value: draft } })
    fireEvent.click(view.getByTestId('ma-send-turn-btn'))
    await waitFor(() => {
      expect(view.getByTestId('ma-turn-action-error').textContent).toContain('대화가 바뀌었습니다')
      expect(view.getByTestId('ma-conversation-error')).toBeTruthy()
    })
    const send = view.getByTestId('ma-send-turn-btn') as HTMLButtonElement
    expect(send.disabled).toBe(true)
    fireEvent.click(send)
    fireEvent.keyDown(textarea, { key: 'Enter', ctrlKey: true })
    expect(posted).toEqual([{ keeper_id: 'alpha', message: draft, expected_conversation_id: 'conv-first' }])
    expect(turns).toHaveLength(0)
    expect(textarea.value).toBe(draft)

    conversationReadUnavailable = false
    fireEvent.click(view.getByRole('button', { name: '대화 다시 불러오기' }))
    await waitFor(() => {
      expect(view.container.querySelector('[data-conversation-id="conv-second"]')).not.toBeNull()
      expect(send.disabled).toBe(false)
    })
    fireEvent.click(send)
    await waitFor(() => expect(view.container.textContent).toContain('Reply after confirming the new conversation'))
    expect(posted[1]).toEqual({ keeper_id: 'alpha', message: draft, expected_conversation_id: 'conv-second' })
    expect(textarea.value).toBe('')
  })

  it('handles ephemeral turn replies, preserves draft on turn error with conversation re-read, and purges state across account switches', async () => {
    authSession.value = makeMaSession('worker', 'acct-alice', 'csrf-alice')
    let turnAttempt = 0
    let convReads = 0
    let finishRetry!: () => void
    const retry = new Promise<void>(resolve => { finishRetry = resolve })

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const method = (init?.method ?? 'GET').toUpperCase()
      const curSession = authSession.peek()
      const currentAccount = 'accountId' in curSession ? curSession.accountId : ''

      const operation = graphqlOperation(url, init)
      if (method === 'GET' && operation === 'PersonalKeepersWireListQuery') {
        return jsonResponse({
          data: {
            personalKeepers: currentAccount === 'acct-bob'
              ? [{ keeperId: 'bob-keeper', engineName: 'kp-bob-keeper', runtimeId: null, readers: 'OWNER_ONLY' }]
              : [{ keeperId: 'alice-ephemeral', engineName: 'kp-alice-ephemeral', runtimeId: 'rt-claude-sonnet', readers: 'OWNER_ONLY' }],
          },
        })
      }
      if (method === 'GET' && operation === 'PersonalKeepersWireProviderAccountsQuery') {
        return jsonResponse({ data: { providerAccounts: SAMPLE_PROVIDER_ACCOUNTS } })
      }
      if (method === 'GET' && url.startsWith('/api/v1/auth/keepers/conversation?')) {
        convReads += 1
        const params = new URLSearchParams(url.split('?')[1] ?? '')
        return jsonResponse({
          keeper_id: params.get('keeper_id'),
          current_conversation_id: null,
          conversations: [],
          conversation_id: null,
          turns: [],
        })
      }
      if (method === 'POST' && url === '/api/v1/auth/keepers/turn') {
        expect(JSON.parse(String(init?.body))).toHaveProperty('expected_conversation_id', null)
        turnAttempt += 1
        if (turnAttempt === 1) {
          return jsonResponse({ error: 'No quota left.', code: 'no_quota' }, 429)
        }
        await retry
        return jsonResponse({
          keeper_id: 'alice-ephemeral',
          runtime_id: 'rt-claude-sonnet',
          model: 'codex-ephemeral',
          text: 'One-shot ephemeral reply',
        })
      }
      throw new Error(`Unexpected request: ${method} ${url}`)
    }))

    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" onNavigate=${navigate} onInspect=${vi.fn()} />`)
    await waitFor(() => {
      expect(view.getByTestId('ma-conversation-empty')).toBeTruthy()
    })
    const readsBeforeError = convReads

    // 1. 429 no_quota -> surfaces code-mapped Korean error, preserves draft, and re-reads conversation
    const textarea = view.getByLabelText('개인 Keeper 메시지 입력') as HTMLTextAreaElement
    fireEvent.input(textarea, { target: { value: 'Keep this draft on error' } })
    fireEvent.click(view.getByTestId('ma-send-turn-btn'))
    await waitFor(() => {
      expect(view.getByTestId('ma-turn-action-error')).toBeTruthy()
    })
    expect((view.getByLabelText('개인 Keeper 메시지 입력') as HTMLTextAreaElement).value).toBe('Keep this draft on error')
    expect(convReads).toBeGreaterThan(readsBeforeError)

    // 2. Retry succeeds with ephemeral (unrecorded) answer -> clears draft and displays honest ephemeral card
    const send = view.getByTestId('ma-send-turn-btn') as HTMLButtonElement
    await waitFor(() => expect(send.disabled).toBe(false))
    const marked = () => view.container.querySelector('[data-chat-landmark]')
    chooseChatPicture('dusk')
    expect(marked()).toBeNull()
    fireEvent.click(send)
    const pending = await view.findByTestId('ma-turn-pending')
    expect(marked()).toBe(pending.querySelector('[role=status]'))
    chooseChatPicture('glass')
    expect(marked()).toBe(pending.querySelector('[data-role=user]'))
    chooseChatPicture('ink')
    expect(marked()).toBeNull()
    finishRetry()
    await waitFor(() => {
      expect(view.getByTestId('ma-ephemeral-reply').textContent).toContain('One-shot ephemeral reply')
      expect(view.getByTestId('ma-ephemeral-reply').textContent).toContain('일회성 응답 (미저장)')
    })
    await waitFor(() => expect(view.queryByTestId('ma-turn-pending')).toBeNull())
    const ephemeral = view.getByTestId('ma-ephemeral-reply')
    expect(marked()).toBe(ephemeral.querySelector('[data-role=assistant]'))
    chooseChatPicture('glass')
    expect(marked()).toBe(ephemeral.querySelector('[data-role=user]'))
    chooseChatPicture('dusk')
    expect(marked()).toBeNull()
    expect((view.getByLabelText('개인 Keeper 메시지 입력') as HTMLTextAreaElement).value).toBe('')

    // 3. Account switch (acct-alice -> acct-bob) remounts workspace, purges Alice's ephemeral reply & loads Bob's keeper
    act(() => {
      authSession.value = makeMaSession('admin', 'acct-bob', 'csrf-bob')
      bumpSessionEpoch()
    })
    await waitFor(() => {
      expect(view.container.textContent).toContain('bob-keeper')
    })
    expect(view.container.textContent).not.toContain('alice-ephemeral')
    expect(view.container.textContent).not.toContain('One-shot ephemeral reply')
  })

  it('keeps retry UI visible when DELETE on viewed historical conversation returns 503 conversation_not_deleted and skips follow-up GET on 401', async () => {
    authSession.value = makeMaSession('worker')
    let deletionFailed = false
    const seenConvGets: string[] = []
    let turnShouldReturn401 = false

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const method = (init?.method ?? 'GET').toUpperCase()

      const operation = graphqlOperation(url, init)
      if (method === 'GET' && operation === 'PersonalKeepersWireListQuery') {
        return jsonResponse({ data: { personalKeepers: [{ keeperId: 'alpha', engineName: 'kp-alpha', runtimeId: 'rt-claude-sonnet', readers: 'OWNER_ONLY' }] } })
      }
      if (method === 'GET' && operation === 'PersonalKeepersWireProviderAccountsQuery') {
        return jsonResponse({ data: { providerAccounts: SAMPLE_PROVIDER_ACCOUNTS } })
      }
      if (method === 'GET' && url.startsWith('/api/v1/auth/keepers/conversation?')) {
        seenConvGets.push(url)
        const params = new URLSearchParams(url.split('?')[1] ?? '')
        const reqConvId = params.get('conversation_id')
        // Mirrors server_preview_keeper_conversation.ml:120-124: Deletion_failed returns 404 when queried by id
        if (reqConvId === 'conv-hist-1' && deletionFailed) {
          return jsonResponse({ error: 'No conversation of this Keeper has this id.', code: 'unknown_conversation' }, 404)
        }
        return jsonResponse({
          keeper_id: 'alpha',
          current_conversation_id: 'conv-cur-2',
          conversations: [
            {
              conversation_id: 'conv-hist-1',
              provider_account_id: 'pa-claude-1',
              started_at_ms: 1_700_000_000_000,
              ...(deletionFailed ? { deletion: 'failed' } : {}),
            },
            {
              conversation_id: 'conv-cur-2',
              provider_account_id: 'pa-claude-1',
              started_at_ms: 1_700_000_100_000,
            },
          ],
          conversation_id: reqConvId ?? 'conv-cur-2',
          turns: reqConvId === 'conv-hist-1'
            ? [{
                message: 'Old question',
                asked_at_ms: 1_700_000_001_000,
                outcome: 'answered',
                text: 'Old answer',
                model: 'claude-sonnet-4-6',
                answered_at_ms: 1_700_000_002_000,
              }]
            : [{
                message: 'Current question',
                asked_at_ms: 1_700_000_101_000,
                outcome: 'answered',
                text: 'Current answer kept on 401',
                model: 'claude-sonnet-4-6',
                answered_at_ms: 1_700_000_102_000,
              }],
        })
      }
      if (method === 'DELETE' && url === '/api/v1/auth/keepers/conversation/conv-hist-1') {
        deletionFailed = true
        return jsonResponse({ error: 'Files could not all be removed.', code: 'conversation_not_deleted' }, 503)
      }
      if (method === 'POST' && url === '/api/v1/auth/keepers/turn' && turnShouldReturn401) {
        return jsonResponse({ error: 'Session expired.' }, 401)
      }
      throw new Error(`Unexpected request: ${method} ${url}`)
    }))

    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await waitFor(() => {
      expect(view.container.textContent).toContain('Current answer kept on 401')
    })

    // 1. Open historical conv-hist-1, then delete it and receive 503 conversation_not_deleted
    fireEvent.click(view.container.querySelector('[data-conversation-id="conv-hist-1"] .kp-ma-conv-select')!)
    await waitFor(() => {
      expect(view.container.textContent).toContain('Old answer')
    })
    seenConvGets.length = 0

    fireEvent.click(view.getByTestId('ma-delete-conv-conv-hist-1'))
    fireEvent.click(view.getByTestId('ma-confirm-delete-conv-hist-1'))

    await waitFor(() => {
      expect(view.getByTestId('ma-turn-action-error').textContent).toContain('삭제 실패 상태')
      expect(view.getByTestId('ma-delete-conv-conv-hist-1').textContent).toContain('삭제 재시도')
    })
    // Must re-read keeper's current view without conversation_id=conv-hist-1 (zero 404s)
    expect(seenConvGets).toEqual(['/api/v1/auth/keepers/conversation?keeper_id=alpha'])
    expect(view.queryByTestId('ma-conversation-error')).toBeNull()
    expect(view.container.textContent).toContain('Current answer kept on 401')

    // 2. When a mutation returns 401 unauthorized, skip follow-up GET so transcript is not wiped
    turnShouldReturn401 = true
    seenConvGets.length = 0
    fireEvent.input(view.getByLabelText('개인 Keeper 메시지 입력'), { target: { value: 'Expired session msg' } })
    fireEvent.click(view.getByTestId('ma-send-turn-btn'))
    await waitFor(() => {
      expect(view.getByTestId('ma-turn-action-error').textContent).toContain('세션이 만료')
    })
    expect(seenConvGets).toEqual([])
    expect(view.container.textContent).toContain('Current answer kept on 401')
  })

  it('fires zero duplicate or aborted conversation GETs after an SSE refresh tick across historical, keeper, and tab switches', async () => {
    authSession.value = makeMaSession('worker')
    const convRequests: { url: string; aborted: boolean }[] = []

    const encoder = new TextEncoder()
    let sseController!: ReadableStreamDefaultController<Uint8Array>
    const sseStream = new ReadableStream<Uint8Array>({
      start(controller) {
        sseController = controller
      },
    })

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') {
        return new Response(sseStream, { status: 200, headers: observerHeaders })
      }
      const operation = graphqlOperation(url, init)
      if (operation === 'PersonalKeepersWireListQuery') {
        return jsonResponse({
          data: {
            personalKeepers: [
              { keeperId: 'alpha', engineName: 'kp-alpha', runtimeId: 'rt-claude-sonnet', readers: 'OWNER_ONLY' },
              { keeperId: 'beta', engineName: 'kp-beta', runtimeId: 'rt-claude-sonnet', readers: 'OWNER_ONLY' },
            ],
          },
        })
      }
      if (operation === 'PersonalKeepersWireProviderAccountsQuery') {
        return jsonResponse({ data: { providerAccounts: SAMPLE_PROVIDER_ACCOUNTS } })
      }
      if (url.startsWith('/api/v1/auth/keepers/conversation?')) {
        const entry = { url, aborted: false }
        convRequests.push(entry)
        init?.signal?.addEventListener('abort', () => { entry.aborted = true }, { once: true })
        const params = new URLSearchParams(url.split('?')[1] ?? '')
        const keeperId = params.get('keeper_id') ?? 'alpha'
        const reqConvId = params.get('conversation_id')
        return jsonResponse({
          keeper_id: keeperId,
          current_conversation_id: `cur-${keeperId}`,
          conversations: [
            { conversation_id: `old-${keeperId}`, provider_account_id: 'pa-claude-1', started_at_ms: 1_700_000_000_000 },
            { conversation_id: `cur-${keeperId}`, provider_account_id: 'pa-claude-1', started_at_ms: 1_700_000_100_000 },
          ],
          conversation_id: reqConvId ?? `cur-${keeperId}`,
          turns: [],
        })
      }
      throw new Error(`Unexpected request: ${url}`)
    }))

    const streamPromise = startObserverStream({ autoReconnect: false })
    const view = render(
      html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="detail" entityId="alpha" entityTab="chat" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    await waitFor(() => {
      expect(convRequests).toHaveLength(1)
    })

    // Trigger an SSE keeper_chat_appended tick (450ms debounce -> externalRefreshTick becomes 1)
    act(() => {
      sseController.enqueue(encoder.encode(
        `data: ${JSON.stringify({ type: 'keeper_chat_appended', name: 'kp-alpha' })}\n\n`,
      ))
    })
    await waitFor(() => {
      expect(convRequests).toHaveLength(2)
    }, { timeout: 2000 })

    // 1. Click historical conversation after externalRefreshTick > 0 -> exactly 1 GET, 0 aborts
    convRequests.length = 0
    fireEvent.click(view.container.querySelector('[data-conversation-id="old-alpha"] .kp-ma-conv-select')!)
    await waitFor(() => {
      expect(view.getByTestId('ma-historical-banner')).toBeTruthy()
    })
    expect(convRequests).toEqual([{ url: '/api/v1/auth/keepers/conversation?keeper_id=alpha&conversation_id=old-alpha', aborted: false }])

    // 2. Return to current conversation -> exactly 1 GET, 0 aborts
    convRequests.length = 0
    fireEvent.click(view.getByRole('button', { name: '현재 대화로 이동' }))
    await waitFor(() => {
      expect(view.queryByTestId('ma-historical-banner')).toBeNull()
    })
    expect(convRequests).toEqual([{ url: '/api/v1/auth/keepers/conversation?keeper_id=alpha', aborted: false }])

    // 3. Switch to memory tab and back to chat -> fresh PersonalKeeperChatPanel fires exactly 1 GET, 0 aborts
    convRequests.length = 0
    view.rerender(
      html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="detail" entityId="alpha" entityTab="memory" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    expect(view.getByTestId('ma-keeper-operator-only-tab')).toBeTruthy()
    expect(convRequests).toEqual([])

    view.rerender(
      html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="detail" entityId="alpha" entityTab="chat" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    await waitFor(() => {
      expect(convRequests).toHaveLength(1)
    })
    await new Promise((r) => setTimeout(r, 20))
    expect(convRequests).toEqual([{ url: '/api/v1/auth/keepers/conversation?keeper_id=alpha', aborted: false }])

    // 4. Switch to keeper beta -> exactly 1 GET, 0 aborts
    convRequests.length = 0
    view.rerender(
      html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="detail" entityId="beta" entityTab="chat" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    await waitFor(() => {
      expect(convRequests).toHaveLength(1)
    })
    await new Promise((r) => setTimeout(r, 20))
    expect(convRequests).toEqual([{ url: '/api/v1/auth/keepers/conversation?keeper_id=beta', aborted: false }])

    try { sseController.close() } catch { /* stream closed */ }
    await streamPromise.catch(() => {})
  })

  it('flags hidden/blocked assigned runtimes as warn (재연결 필요) and emits a single toast when create succeeds but initial assign fails', async () => {
    authSession.value = makeMaSession('worker')
    const creations: unknown[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const method = (init?.method ?? 'GET').toUpperCase()
      const operation = graphqlOperation(url, init)
      if (method === 'GET' && operation === 'PersonalKeepersWireListQuery') {
        return jsonResponse({ data: { personalKeepers: [{ keeperId: 'stale-rt-keeper', engineName: 'kp-stale-rt-keeper', runtimeId: 'rt-removed-99', readers: 'OWNER_ONLY' }] } })
      }
      if (method === 'GET' && operation === 'PersonalKeepersWireProviderAccountsQuery') {
        return jsonResponse({ data: { providerAccounts: SAMPLE_PROVIDER_ACCOUNTS } })
      }
      if (method === 'GET' && url.startsWith('/api/v1/auth/keepers/conversation?')) {
        return jsonResponse({
          keeper_id: 'stale-rt-keeper',
          current_conversation_id: null,
          conversations: [],
          conversation_id: null,
          turns: [],
        })
      }
      if (method === 'POST' && url === '/api/v1/auth/keepers') {
        creations.push(JSON.parse(String(init?.body)))
        return jsonResponse({ keeper_id: 'fresh-bot', record: 'made', definition: 'written' })
      }
      if (method === 'POST' && url === '/api/v1/auth/keepers/assign') {
        return jsonResponse({ error: 'No model of yours has this id.' }, 404)
      }
      throw new Error(`Unexpected request: ${method} ${url}`)
    }))

    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await waitFor(() => {
      const pill = view.getByTestId('ma-keeper-runtime-pill')
      expect(pill.getAttribute('data-tone')).toBe('warn')
      expect(pill.textContent).toContain('재연결 필요')
      const rosterRow = view.container.querySelector('[data-keeper="stale-rt-keeper"]')
      expect(rosterRow).not.toBeNull()
      expect(rosterRow?.textContent).toContain('재연결 필요')
      expect(rosterRow?.querySelector('.kp-status-dot')?.getAttribute('data-tone')).toBe('warn')
      expect(rosterRow?.querySelector('.kp-pill')?.getAttribute('data-tone')).toBe('warn')
    })

    // Create keeper succeeds, optional initial assign fails -> exactly 1 non-contradictory toast
    fireEvent.click(view.getByTestId('ma-create-keeper-btn'))
    fireEvent.input(view.getByLabelText('개인 Keeper 이름'), { target: { value: 'fresh-bot' } })
    fireEvent.input(view.getByLabelText('개별 지시문'), { target: { value: ' \n\t' } })
    const modalRtSelect = view.getByLabelText('처음에 쓸 모델') as HTMLSelectElement
    modalRtSelect.value = 'rt-claude-sonnet'
    fireEvent(modalRtSelect, new Event('change', { bubbles: true }))
    fireEvent.click(view.getByTestId('ma-create-keeper-submit'))

    await waitFor(() => {
      expect(shellToasts.value).toHaveLength(1)
    })
    expect(creations).toEqual([{ keeper_id: 'fresh-bot', activation_mode: 'on_demand' }])
    expect(shellToasts.value[0]?.tone).toBe('info')
    expect(shellToasts.value[0]?.message).toContain('모델을 연결하지 못했습니다')
  })

  it.each([
    { status: 409, record: 'existing', definition: 'existing' },
    { status: 503, record: 'existing', definition: 'written' },
    { status: 200, record: 'made', definition: 'existing' },
  ])('avoids model changes when another request saved the name or settings (first response $status)', async ({ status, record, definition }) => {
    authSession.value = makeMaSession('worker')
    const writes: { url: string; body: unknown }[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (init?.method === 'POST') {
        writes.push({ url, body: JSON.parse(String(init.body)) })
        if (writes.length === 1 && status !== 200) {
          const error = status === 409 ? 'A different definition exists' : 'Settings could not be saved'
          return jsonResponse({ error }, status)
        }
        return jsonResponse({ keeper_id: 'heron', record, definition })
      }
      const operation = graphqlOperation(url, init)
      if (operation === 'PersonalKeepersWireListQuery') {
        const personalKeepers = writes.length === 0 ? [] : [
          { keeperId: 'heron', engineName: 'kp-heron', runtimeId: null, readers: 'OWNER_ONLY' },
        ]
        return jsonResponse({ data: { personalKeepers } })
      }
      if (operation === 'PersonalKeepersWireProviderAccountsQuery') {
        return jsonResponse({ data: { providerAccounts: SAMPLE_PROVIDER_ACCOUNTS } })
      }
      if (operation === 'IntegrationsReadQuery') return jsonResponse({ data: { personIntegrations: [] } })
      if (url === '/api/v1/auth/keepers/conversation?keeper_id=heron') {
        return jsonResponse({ keeper_id: 'heron', current_conversation_id: null, conversations: [], conversation_id: null, turns: [] })
      }
      throw new Error(`Unexpected request ${url}`)
    }))
    const go = vi.fn()
    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" onNavigate=${go} onInspect=${vi.fn()} />`)
    await view.findByTestId('ma-keepers-empty')
    const open = () => fireEvent.click(view.getByTestId('ma-create-keeper-btn'))
    const submit = () => fireEvent.click(view.getByTestId('ma-create-keeper-submit'))
    const choice = (name: string) => {
      const radio = view.getByRole('radio', { name })
      if (!(radio instanceof HTMLInputElement)) throw new Error('Expected a radio input')
      return radio
    }
    open()
    expect(choice('부를 때만').checked).toBe(true)
    fireEvent.input(view.getByLabelText('개인 Keeper 이름'), { target: { value: ' heron ' } })
    const instructions = '  일지를 정리합니다.\n  날짜부터 씁니다.'
    fireEvent.input(view.getByLabelText('개별 지시문'), { target: { value: instructions } })
    const model = view.getByLabelText('처음에 쓸 모델')
    if (!(model instanceof HTMLSelectElement)) throw new Error('Expected a model list')
    await waitFor(() => expect(Array.from(model.options, option => option.value)).toContain('rt-claude-sonnet'))
    fireEvent.change(model, { target: { value: 'rt-claude-sonnet' } })
    fireEvent.click(choice('스스로 시작'))
    const request = {
      url: '/api/v1/auth/keepers', body: { keeper_id: 'heron', activation_mode: 'autonomous', instructions },
    }
    submit()
    if (status === 200) {
      await waitFor(() => expect(go).toHaveBeenCalledWith('/keepers/heron/chat?scope=personal'))
      expect(writes).toEqual([request])
      return
    }
    await view.findByTestId('ma-create-keeper-error')
    expect(go).not.toHaveBeenCalled()
    expect(choice('스스로 시작').checked).toBe(true)
    expect(writes).toEqual([request])
    if (status === 503) {
      await waitFor(() => expect(view.container.querySelector('[data-keeper="heron"]')).not.toBeNull())
      expect(model.disabled).toBe(true)
      expect(model.value).toBe('')
    } else {
      expect(model.value).toBe('rt-claude-sonnet')
      fireEvent.click(choice('부를 때만'))
    }
    submit()
    await waitFor(() => expect(go).toHaveBeenCalledWith('/keepers/heron/chat?scope=personal'))
    expect(go).toHaveBeenCalledTimes(1)
    expect(writes.slice(1)).toEqual([status === 503 ? request : {
      ...request, body: { ...request.body, activation_mode: 'on_demand' },
    }])
  })

  it.each(['before', 'during'])('does not assign a model withdrawn %s creation', async (when) => {
    authSession.value = makeMaSession('worker')
    let providerReads = 0
    let withdrawn = false
    let events!: ReadableStreamDefaultController<Uint8Array>
    const stream = new ReadableStream<Uint8Array>({ start(controller) { events = controller } })
    let finish!: () => void
    const pending = new Promise<void>(resolve => { finish = resolve })
    const writes: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') return new Response(stream, { headers: observerHeaders })
      if (init?.method === 'POST') {
        writes.push(url)
        await pending
        return jsonResponse({ keeper_id: 'tern', record: 'made', definition: 'written' })
      }
      const operation = graphqlOperation(url, init)
      if (operation === 'PersonalKeepersWireListQuery') {
        return jsonResponse({ data: { personalKeepers: [
          { keeperId: 'heron', engineName: 'kp-heron', runtimeId: null, readers: 'OWNER_ONLY' },
        ] } })
      }
      if (operation === 'PersonalKeepersWireProviderAccountsQuery') {
        providerReads += 1
        if (withdrawn && when === 'before') return jsonResponse({ error: 'Account list unavailable' }, 503)
        const options = withdrawn ? { ...SAMPLE_PROVIDER_ACCOUNTS, runtimes: [] } : SAMPLE_PROVIDER_ACCOUNTS
        return jsonResponse({ data: { providerAccounts: options } })
      }
      if (operation === 'IntegrationsReadQuery') return jsonResponse({ data: { personIntegrations: [] } })
      if (url === '/api/v1/auth/keepers/conversation?keeper_id=heron') {
        return jsonResponse({ keeper_id: 'heron', current_conversation_id: null, conversations: [], conversation_id: null, turns: [] })
      }
      throw new Error(`Unexpected request ${url}`)
    }))
    const watching = startObserverStream({ autoReconnect: false })
    const go = vi.fn()
    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" onNavigate=${go} onInspect=${vi.fn()} />`)
    try {
      await waitFor(() => expect(providerReads).toBeGreaterThanOrEqual(2))
      const header = await view.findByTestId('ma-header-runtime-select')
      const connect = view.getByTestId('ma-header-assign-btn')
      if (!(connect instanceof HTMLButtonElement)) throw new Error('Expected the assignment button')
      const select = (control: HTMLElement) => fireEvent.change(control, { target: { value: 'rt-claude-sonnet' } })
      await waitFor(() => expect(header.querySelector('option[value="rt-claude-sonnet"]')).not.toBeNull())
      select(header)
      expect(connect.disabled).toBe(false)
      fireEvent.click(view.getByTestId('ma-create-keeper-btn'))
      fireEvent.input(view.getByLabelText('개인 Keeper 이름'), { target: { value: 'tern' } })
      const model = view.getByLabelText('처음에 쓸 모델')
      if (!(model instanceof HTMLSelectElement)) throw new Error('Expected a model list')
      select(model)
      expect(model.value).toBe('rt-claude-sonnet')
      const submit = () => fireEvent.click(view.getByTestId('ma-create-keeper-submit'))
      if (when === 'during') {
        submit()
        await waitFor(() => expect(writes).toEqual(['/api/v1/auth/keepers']))
      }
      withdrawn = true
      act(() => {
        events.enqueue(new TextEncoder().encode(`data: ${JSON.stringify({
          type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic: 'provider_accounts', scope: 'workspace',
        })}\n\n`))
      })
      await waitFor(() => expect(model.value).toBe(''), { timeout: 2000 })
      expect(connect.disabled).toBe(true)
      if (when === 'before') submit()
      finish()
      await waitFor(() => expect(go).toHaveBeenCalledWith('/keepers/tern/chat?scope=personal'))
      expect(writes).toEqual(['/api/v1/auth/keepers'])
      expect(shellToasts.value.at(-1)?.tone).toBe(when === 'during' ? 'info' : 'success')
    } finally {
      finish()
      events.close()
      await watching
    }
  })

  it('names a wrong character at the field and leaves a taken name to the server', async () => {
    authSession.value = makeMaSession('worker')
    const postCalls: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const method = (init?.method ?? 'GET').toUpperCase()
      if (method === 'POST') {
        postCalls.push(url)
        return jsonResponse({ error: 'keeper_name "docker" is taken' }, 400)
      }
      const operation = graphqlOperation(url, init)
      if (method === 'GET' && operation === 'PersonalKeepersWireListQuery') {
        return jsonResponse({ data: { personalKeepers: [] } })
      }
      if (method === 'GET' && operation === 'PersonalKeepersWireProviderAccountsQuery') {
        return jsonResponse({ data: { providerAccounts: SAMPLE_PROVIDER_ACCOUNTS } })
      }
      throw new Error(`Unexpected request: ${method} ${url}`)
    }))

    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await waitFor(() => {
      expect(view.getByTestId('ma-keepers-empty')).toBeTruthy()
    })

    fireEvent.click(view.getByTestId('ma-create-keeper-btn'))
    const nameInput = view.getByLabelText('개인 Keeper 이름')

    // Uppercase name blocked client-side with explicit uppercase error
    fireEvent.input(nameInput, { target: { value: 'MyKeeper' } })
    fireEvent.click(view.getByTestId('ma-create-keeper-submit'))
    await waitFor(() => {
      expect(view.getByTestId('ma-create-keeper-error').textContent).toContain('대문자')
    })

    expect(document.activeElement).toBe(nameInput)
    expect(nameInput.getAttribute('aria-invalid')).toBe('true')
    expect(nameInput.getAttribute('aria-describedby')?.split(' ')).toContain(view.getByTestId('ma-create-keeper-error').id)

    expect(postCalls).toEqual([])

    // The server alone knows which names are taken; its reason is shown.
    fireEvent.input(nameInput, { target: { value: 'docker' } })
    fireEvent.click(view.getByTestId('ma-create-keeper-submit'))
    await waitFor(() => {
      expect(view.getByTestId('ma-create-keeper-error').textContent).toContain('is taken')
    })
    expect(postCalls).toHaveLength(1)
  })
})
