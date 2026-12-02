// @vitest-environment happy-dom
import { html } from 'htm/preact'
import { render } from 'preact'
import { act } from '@testing-library/preact'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  authSession,
  bumpSessionEpoch,
  resetAuthStateForTests,
  resourceCache,
  type AuthSession,
} from '../../core'
import { resetRouterForTests } from '../../routes/router'
import { buildPaletteCommands } from '../../shell/command-palette'
import { resetShellStateForTests } from '../../shell/shell-state'
import { TopBar } from '../../shell/top-bar'
import { makePlayerSession, makeSignedInSession, makeSignedOutSession } from '../../test-support/auth-session'
import {
  canAccessKeeperChat,
  canAccessKeeperPrivateContent,
  canAccessKeeperSandbox,
  canAdminOperatorKeeper,
  canShutdownKeeper,
  keeperOwnershipKey,
} from './keeper-access'
import { KeeperChatTab } from './keeper-chat-tab'
import { KeeperConfigTab } from './keeper-config-tab'
import { KeeperDebugCompanion } from './keeper-debug-companion'
import { KeeperMemoryTab } from './keeper-memory-tab'
import { KeeperPromptTab } from './keeper-prompt-tab'
import { KeeperWorkSandboxTab } from './keeper-work-sandbox-tab'
import {
  decodeKeeperOwnership,
  decodeKeeperRoster,
  loadKeeperRosterSource,
  readKeeperRosterSources,
  recoverCutReplyFromJournal,
} from './keepers-api'
import { PersonalKeepersWorkspace } from './personal-keepers-workspace'
import type { KeeperOwnership, KeeperRosterItem } from './types'

const AUTH_METHODS = { google: true, github: true, dev_token: false } as const
const JARGON_RE = /SINGLE-USER ONLY|싱글유저|단일 사용자/i

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

const MATRIX_SESSIONS: readonly {
  readonly label: string
  readonly session: AuthSession
  readonly expectPromptFetches: boolean
  readonly expectMemoryFetches: boolean
  readonly expectDebugFetches: boolean
  readonly expectDebugTokenFetches: boolean
  readonly expectDebugAdminFetches: boolean
}[] = [
  {
    label: 'probing',
    session: { kind: 'probing' },
    expectPromptFetches: false,
    expectMemoryFetches: false,
    expectDebugFetches: false,
    expectDebugTokenFetches: false,
    expectDebugAdminFetches: false,
  },
  {
    label: 'multi_account_signed_out',
    session: { kind: 'multi_account_signed_out', mode: 'multi_account', authMethods: AUTH_METHODS },
    expectPromptFetches: false,
    expectMemoryFetches: false,
    expectDebugFetches: false,
    expectDebugTokenFetches: false,
    expectDebugAdminFetches: false,
  },
  {
    label: 'single_user_auth_required',
    session: { kind: 'single_user_auth_required', mode: 'single_user', authMethods: AUTH_METHODS, reason: 'Token required' },
    expectPromptFetches: false,
    expectMemoryFetches: false,
    expectDebugFetches: false,
    expectDebugTokenFetches: false,
    expectDebugAdminFetches: false,
  },
  {
    label: 'single_user_local admin (token)',
    session: {
      kind: 'single_user_local',
      mode: 'single_user',
      tokenPresent: true,
      role: 'admin',
      canTokenRead: true,
      canTokenAdmin: true,
      authMethods: AUTH_METHODS,
      workspaceId: 'default',
    },
    expectPromptFetches: true,
    expectMemoryFetches: true,
    expectDebugFetches: true,
    expectDebugTokenFetches: true,
    expectDebugAdminFetches: true,
  },
  {
    label: 'single_user_local admin (loopback auth_enabled=false)',
    session: {
      kind: 'single_user_local',
      mode: 'single_user',
      tokenPresent: false,
      role: 'admin',
      canTokenRead: false,
      canTokenAdmin: false,
      authMethods: AUTH_METHODS,
      workspaceId: 'default',
    },
    expectPromptFetches: true,
    expectMemoryFetches: true,
    expectDebugFetches: true,
    expectDebugTokenFetches: true,
    expectDebugAdminFetches: true,
  },
  {
    label: 'single_user_local worker',
    session: {
      kind: 'single_user_local',
      mode: 'single_user',
      tokenPresent: true,
      role: 'worker',
      canTokenRead: true,
      canTokenAdmin: false,
      authMethods: AUTH_METHODS,
      workspaceId: 'default',
    },
    expectPromptFetches: false,
    expectMemoryFetches: false,
    expectDebugFetches: true,
    expectDebugTokenFetches: true,
    expectDebugAdminFetches: false,
  },
  {
    label: 'single_user_local player',
    session: {
      kind: 'single_user_local',
      mode: 'single_user',
      tokenPresent: true,
      role: 'player',
      canTokenRead: false,
      canTokenAdmin: false,
      authMethods: AUTH_METHODS,
      workspaceId: 'default',
    },
    expectPromptFetches: false,
    expectMemoryFetches: false,
    expectDebugFetches: false,
    expectDebugTokenFetches: false,
    expectDebugAdminFetches: false,
  },
  {
    label: 'multi_account_signed_in admin',
    session: {
      kind: 'multi_account_signed_in',
      mode: 'multi_account',
      accountId: 'acc-admin',
      email: 'admin@example.com',
      displayName: 'Admin',
      role: 'admin',
      csrfToken: 'csrf-a',
      authMethods: AUTH_METHODS,
      workspaceId: 'default',
      readsSharedSource: false,
    },
    expectPromptFetches: true,
    expectMemoryFetches: true,
    expectDebugFetches: true,
    expectDebugTokenFetches: true,
    expectDebugAdminFetches: true,
  },
  {
    label: 'multi_account_signed_in worker',
    session: {
      kind: 'multi_account_signed_in',
      mode: 'multi_account',
      accountId: 'acc-worker',
      email: 'worker@example.com',
      displayName: 'Worker',
      role: 'worker',
      csrfToken: 'csrf-w',
      authMethods: AUTH_METHODS,
      workspaceId: 'default',
      readsSharedSource: false,
    },
    expectPromptFetches: false,
    expectMemoryFetches: false,
    expectDebugFetches: true,
    expectDebugTokenFetches: true,
    expectDebugAdminFetches: false,
  },
  {
    label: 'multi_account_signed_in admin (readsSharedSource=true)',
    session: {
      kind: 'multi_account_signed_in',
      mode: 'multi_account',
      accountId: 'acc-shared',
      email: 'shared@example.com',
      displayName: 'Shared',
      role: 'admin',
      csrfToken: 'csrf-s',
      authMethods: AUTH_METHODS,
      workspaceId: 'default',
      readsSharedSource: true,
    },
    expectPromptFetches: true,
    expectMemoryFetches: true,
    expectDebugFetches: true,
    expectDebugTokenFetches: true,
    expectDebugAdminFetches: true,
  },
]

async function flushUi(ms = 30): Promise<void> {
  await act(async () => {
    await new Promise((r) => setTimeout(r, ms))
  })
}

describe('Wave 4 Keepers RBAC matrix & zero single-user jargon', () => {
  let container: HTMLDivElement
  let originalFetch: typeof globalThis.fetch

  beforeEach(() => {
    originalFetch = globalThis.fetch
    resetAuthStateForTests()
    resetRouterForTests('/keepers/k-alpha/chat')
    resetShellStateForTests()
    resourceCache.clearAll()
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, container)
    container.remove()
    resourceCache.clearAll()
    globalThis.fetch = originalFetch
    vi.restoreAllMocks()
    resetAuthStateForTests()
  })

  it.each(MATRIX_SESSIONS)(
    'enforces 0x speculative 401/403/404 fetches and 0 jargon across KeeperPromptTab, KeeperMemoryTab, and KeeperDebugCompanion for $label',
    async ({
      session,
      expectPromptFetches,
      expectMemoryFetches,
      expectDebugFetches,
      expectDebugTokenFetches,
      expectDebugAdminFetches,
    }) => {
      authSession.value = session
      bumpSessionEpoch()

      const calledUrls: string[] = []
      globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input)
        calledUrls.push(url)
        if (url.includes('/prompt-captures')) {
          return jsonResponse({ keeper: 'k-alpha', entries: [], next_before: null })
        }
        if (url.includes('/turn-records')) {
          return jsonResponse({ keeper: 'k-alpha', records: [] })
        }
        if (url.includes('/memory-facts')) {
          return jsonResponse({ schema_version: 1, instance_id: 'i1', generated_at_unix: 1, data: { ordinary: [], source_bound: [] } })
        }
        if (url.includes('/memory-journal')) {
          return jsonResponse({ schema_version: 1, instance_id: 'i1', generated_at_unix: 1, data: { entries: [] } })
        }
        if (url.includes('/memory-os-internals')) {
          return jsonResponse({ schema_version: 1, instance_id: 'i1', generated_at_unix: 1, data: {} })
        }
        if (url.includes('/tool-calls')) {
          return jsonResponse({ keeper: 'k-alpha', calls: [], has_more: false })
        }
        if (url.includes('/raw-traces')) {
          return jsonResponse({ keeper: 'k-alpha', files: [] })
        }
        return jsonResponse({ error: 'unexpected route' }, 404)
      }) as typeof fetch

      // 1. KeeperPromptTab
      calledUrls.length = 0
      await act(async () => {
        render(html`<${KeeperPromptTab} keeperName="k-alpha" ownership=${{ kind: 'operator' }} />`, container)
      })
      await flushUi()
      expect(container.textContent ?? '').not.toMatch(JARGON_RE)
      if (session.kind === 'probing') {
        const probingCard = container.querySelector('[data-testid="keeper-prompt-session-probing"]')
        expect(probingCard).not.toBeNull()
        expect(probingCard?.getAttribute('role')).toBe('status')
        expect(probingCard?.textContent ?? '').toContain('세션 권한을 확인하는 중입니다')
        expect(container.querySelector('[data-testid="keeper-prompt-admin-locked"]')).toBeNull()
      } else if (!expectPromptFetches) {
        expect(container.querySelector('[data-testid="keeper-prompt-admin-locked"]')).not.toBeNull()
        expect(container.querySelector('[data-testid="keeper-prompt-session-probing"]')).toBeNull()
      }
      if (expectPromptFetches) {
        expect(calledUrls.some((u) => u.includes('/prompt-captures'))).toBe(true)
      } else {
        expect(calledUrls).toEqual([])
      }

      // 2. KeeperMemoryTab
      calledUrls.length = 0
      await act(async () => {
        render(html`<${KeeperMemoryTab} keeperName="k-alpha" ownership=${{ kind: 'operator' }} />`, container)
      })
      await flushUi()
      expect(container.textContent ?? '').not.toMatch(JARGON_RE)
      if (expectMemoryFetches) {
        expect(calledUrls.some((u) => u.includes('/memory-facts'))).toBe(true)
      } else {
        expect(calledUrls).toEqual([])
      }

      // 3. KeeperDebugCompanion (trace tab)
      calledUrls.length = 0
      await act(async () => {
        render(
          html`<${KeeperDebugCompanion}
            keeperName="k-alpha"
            ownership=${{ kind: 'operator' }}
            open=${true}
            tab="trace"
            onTabChange=${vi.fn()}
            onClose=${vi.fn()}
            onInspect=${vi.fn()}
          />`,
          container,
        )
      })
      await flushUi()
      expect(container.textContent ?? '').not.toMatch(JARGON_RE)
      if (!expectDebugFetches) {
        expect(calledUrls).toEqual([])
      } else {
        expect(calledUrls.some((u) => u.includes('/turn-records'))).toBe(expectDebugTokenFetches)
        expect(calledUrls.some((u) => u.includes('/raw-traces'))).toBe(expectDebugAdminFetches)
        expect(calledUrls.some((u) => u.includes('/tool-calls'))).toBe(expectDebugAdminFetches)
      }
    },
  )

  it.each([
    { role: 'admin' as const, readsSharedSource: false },
    { role: 'worker' as const, readsSharedSource: false },
    { role: 'admin' as const, readsSharedSource: true },
  ])(
    'PersonalKeepersWorkspace ($role, shared=$readsSharedSource) emits 0x /api/v1/keepers/* 404s, hides dead-end tabs, and renders 0 jargon',
    async ({ role, readsSharedSource }) => {
      const maSession: Extract<AuthSession, { readonly kind: 'multi_account_signed_in' }> = {
        kind: 'multi_account_signed_in',
        mode: 'multi_account',
        accountId: `acc-${role}`,
        email: `${role}@example.com`,
        displayName: role,
        role,
        csrfToken: 'csrf-ma',
        authMethods: AUTH_METHODS,
        workspaceId: 'default',
        readsSharedSource,
      }
      authSession.value = maSession
      bumpSessionEpoch()

      const calledUrls: string[] = []
      globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input)
        calledUrls.push(url)
        if (url === '/api/v1/auth/keepers') {
          return jsonResponse({ keepers: [{ keeper_id: 'k-alpha', runtime_id: null }] })
        }
        if (url === '/api/v1/auth/provider-accounts') {
          return jsonResponse({ provider_accounts: [], runtimes: [] })
        }
        return jsonResponse({ error: 'unexpected single-user route' }, 404)
      }) as typeof fetch

      for (const entityTab of ['memory', 'portrait-candle', 'work-sandbox', 'config', 'prompt'] as const) {
        calledUrls.length = 0
        await act(async () => {
          render(
            html`<${PersonalKeepersWorkspace}
              session=${maSession}
              subroute="detail"
              entityId="k-alpha"
              entityTab=${entityTab}
              onNavigate=${vi.fn()}
              onInspect=${vi.fn()}
            />`,
            container,
          )
        })
        await vi.waitFor(() => {
          expect(container.querySelector('[data-testid="ma-keeper-operator-only-tab"]')).not.toBeNull()
        })
        // Unified Keepers entity tab strip renders all tabs without single-user jargon
        const mobileTabs = [...container.querySelectorAll('.kp-tabs [role="tab"]')].map((el) => el.textContent?.trim())
        expect(mobileTabs).toEqual(['Chat', 'Memory', 'Portrait & Candle', 'Work & Sandbox', 'Config', 'Prompt'])
        expect(container.textContent ?? '').not.toMatch(JARGON_RE)
        expect(calledUrls.some((u) => u.startsWith('/api/v1/keepers/'))).toBe(false)
      }

      // TopBar on /keepers/k-alpha/chat shows ONLY Chat & Config in Multi-Account mode
      resetRouterForTests('/keepers/k-alpha/chat')
      await act(async () => {
        render(html`<${TopBar} />`, container)
      })
      const keeperSubtabs = [...container.querySelectorAll('.ap-subtab')].map((el) => el.getAttribute('data-subtab'))
      expect(keeperSubtabs).toEqual(['chat', 'config'])

      // TopBar on /runtime/tools and CommandPalette omit host-only /runtime/prompts in Multi-Account mode
      resetRouterForTests('/runtime/tools')
      await act(async () => {
        render(html`<${TopBar} />`, container)
      })
      const runtimeSubtabs = [...container.querySelectorAll('.ap-subtab')].map((el) => el.getAttribute('data-subtab'))
      expect(runtimeSubtabs).not.toContain('prompts')
      expect(buildPaletteCommands(maSession).some((c) => c.id === 'route:runtime-prompts')).toBe(false)
    },
  )
})

function makeFailClosedRosterItem(ownership: KeeperOwnership | undefined): KeeperRosterItem {
  return {
    name: 'unknown-owner-keeper',
    ...(ownership !== undefined ? { ownership } : {}),
    status: 'running',
    phase: 'idle',
    health: 'healthy',
    paused: false,
    keepalive_running: true,
    activation_mode: 'autonomous',
    runtime_id: 'claude-code',
    sandbox_profile: 'microvm',
    group: 'code',
    context_ratio: 0.25,
    context_tokens: 50_000,
    context_max: 200_000,
    context_unavailable_reason: null,
    runtime_blocker_summary: null,
    last_failure: null,
    directory_issue: null,
    turns_24h: 1,
    candle_balance_milli: null,
    portrait_equipment: null,
    chat_control_token: null,
    active_turn: null,
  }
}

describe('Fail-closed Keeper ownership (strict_parse_no_default)', () => {
  const adminSession = makeSignedInSession({ accountId: 'acc-admin', role: 'admin' })
  const workerSession = makeSignedInSession({ accountId: 'acc-worker', role: 'worker' })
  const ownerWorkerSession = makeSignedInSession({ accountId: 'acc-owner', role: 'worker' })
  const playerSession = makePlayerSession()
  const signedOutSession = makeSignedOutSession()

  const allPredicates = [
    canAccessKeeperPrivateContent,
    canAccessKeeperChat,
    canAccessKeeperSandbox,
    canShutdownKeeper,
    canAdminOperatorKeeper,
  ] as const

  it('returns false across all 5 capability predicates for undefined and unknown ownership (Admin, Worker, Player, Signed-out)', () => {
    const unknownOwnerships: readonly (KeeperOwnership | undefined)[] = [
      undefined,
      { kind: 'unknown' },
    ]
    const sessions: readonly AuthSession[] = [
      adminSession,
      workerSession,
      playerSession,
      signedOutSession,
      { kind: 'probing' },
    ]
    for (const ownership of unknownOwnerships) {
      for (const session of sessions) {
        for (const predicate of allPredicates) {
          expect(predicate(ownership, session)).toBe(false)
        }
      }
    }
  })

  it('enforces exact D4 matrix for explicit operator and person ownership', () => {
    const operator: KeeperOwnership = { kind: 'operator' }
    const person: KeeperOwnership = { kind: 'person', ownerAccountId: 'acc-owner' }

    // Operator Keeper: Admin has full access; Worker has Chat & Sandbox only
    expect(canAccessKeeperPrivateContent(operator, adminSession)).toBe(true)
    expect(canAccessKeeperChat(operator, adminSession)).toBe(true)
    expect(canAccessKeeperSandbox(operator, adminSession)).toBe(true)
    expect(canShutdownKeeper(operator, adminSession)).toBe(true)
    expect(canAdminOperatorKeeper(operator, adminSession)).toBe(true)

    expect(canAccessKeeperPrivateContent(operator, workerSession)).toBe(false)
    expect(canAccessKeeperChat(operator, workerSession)).toBe(true)
    expect(canAccessKeeperSandbox(operator, workerSession)).toBe(true)
    expect(canShutdownKeeper(operator, workerSession)).toBe(false)
    expect(canAdminOperatorKeeper(operator, workerSession)).toBe(false)

    // Person Keeper: Owner has PrivateContent, Chat, Sandbox, Shutdown (not AdminOperatorKeeper)
    expect(canAccessKeeperPrivateContent(person, ownerWorkerSession)).toBe(true)
    expect(canAccessKeeperChat(person, ownerWorkerSession)).toBe(true)
    expect(canAccessKeeperSandbox(person, ownerWorkerSession)).toBe(true)
    expect(canShutdownKeeper(person, ownerWorkerSession)).toBe(true)
    expect(canAdminOperatorKeeper(person, ownerWorkerSession)).toBe(false)

    // Non-owner Admin on Person Keeper: Sandbox & Shutdown only; PrivateContent, Chat, AdminOperatorKeeper DENIED
    expect(canAccessKeeperPrivateContent(person, adminSession)).toBe(false)
    expect(canAccessKeeperChat(person, adminSession)).toBe(false)
    expect(canAccessKeeperSandbox(person, adminSession)).toBe(true)
    expect(canShutdownKeeper(person, adminSession)).toBe(true)
    expect(canAdminOperatorKeeper(person, adminSession)).toBe(false)

    // Non-owner Worker on Person Keeper: everything DENIED
    for (const predicate of allPredicates) {
      expect(predicate(person, workerSession)).toBe(false)
    }
  })

  it('decodeKeeperRoster decodes missing, unknown, malformed, and blank-owner person rows to unknown and fails closed', () => {
    const items = decodeKeeperRoster({
      keepers: [
        { name: 'missing-ownership' },
        { name: 'unknown-kind', ownership: { kind: 'shared' } },
        { name: 'explicit-unknown', ownership: { kind: 'unknown' } },
        { name: 'malformed-null', ownership: null },
        { name: 'malformed-number', ownership: 42 },
        { name: 'malformed-array', ownership: ['operator'] },
        { name: 'malformed-empty-obj', ownership: {} },
        { name: 'malformed-str', ownership: 'shared' },
        { name: 'malformed-with-owner-kind', ownership: { kind: 'shared' }, owner_kind: 'operator' },
        { name: 'person-empty-owner', ownership: { kind: 'person', owner_account_id: '' } },
        { name: 'person-blank-owner', ownership: { kind: 'person', owner_account_id: '   ' } },
        { name: 'person-missing-owner', ownership: { kind: 'person' } },
        { name: 'person-empty-overrides-raw', ownership: { kind: 'person', owner_account_id: '' }, owner_account_id: 'acc-owner' },
        { name: 'valid-operator', ownership: { kind: 'operator' } },
        { name: 'valid-person', ownership: { kind: 'person', owner_account_id: '  acc-owner  ' } },
      ],
    })

    const byName = new Map(items.map((item) => [item.name, item]))

    const failClosedNames = [
      'missing-ownership',
      'unknown-kind',
      'explicit-unknown',
      'malformed-null',
      'malformed-number',
      'malformed-array',
      'malformed-empty-obj',
      'malformed-str',
      'malformed-with-owner-kind',
      'person-empty-owner',
      'person-blank-owner',
      'person-missing-owner',
      'person-empty-overrides-raw',
    ]

    for (const name of failClosedNames) {
      const row = byName.get(name)
      expect(row?.ownership).toEqual({ kind: 'unknown' })
      for (const session of [adminSession, workerSession]) {
        for (const predicate of allPredicates) {
          expect(predicate(row?.ownership, session)).toBe(false)
        }
      }
    }

    expect(byName.get('valid-operator')?.ownership).toEqual({ kind: 'operator' })
    expect(byName.get('valid-person')?.ownership).toEqual({ kind: 'person', ownerAccountId: 'acc-owner' })
  })

  it('blocks keeper-scoped HTTP fetches across tabs and journal recovery when ownership is undefined or unknown even for Admin', async () => {
    const originalFetch = globalThis.fetch
    const container = document.createElement('div')
    document.body.appendChild(container)
    try {
      resetAuthStateForTests()
      resourceCache.clearAll()
      authSession.value = adminSession
      bumpSessionEpoch()

      const calledUrls: string[] = []
      globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
        calledUrls.push(String(input))
        return jsonResponse({ tasks: [] })
      }) as typeof fetch

      for (const ownership of [undefined, { kind: 'unknown' } as const]) {
        calledUrls.length = 0

        const journalRes = await recoverCutReplyFromJournal('unknown-owner-keeper', 'op-1', { ownership })
        expect(journalRes.ok).toBe(false)
        if (!journalRes.ok) expect(journalRes.error.code).toBe('ownership_unknown')

        await act(async () => {
          render(html`<${KeeperPromptTab} keeperName="unknown-owner-keeper" ownership=${ownership} />`, container)
        })
        await flushUi()
        expect(container.querySelector('[data-testid="keeper-prompt-ownership-unknown"]')).not.toBeNull()

        await act(async () => {
          render(html`<${KeeperMemoryTab} keeperName="unknown-owner-keeper" ownership=${ownership} />`, container)
        })
        await flushUi()
        expect(container.querySelector('[data-testid="keeper-memory-ownership-unknown"]')).not.toBeNull()

        await act(async () => {
          render(html`<${KeeperConfigTab} keeperName="unknown-owner-keeper" ownership=${ownership} onMutated=${vi.fn()} />`, container)
        })
        await flushUi()
        expect(container.querySelector('[data-testid="keeper-config-ownership-unknown"]')).not.toBeNull()

        await act(async () => {
          render(
            html`<${KeeperDebugCompanion}
              keeperName="unknown-owner-keeper"
              ownership=${ownership}
              onClose=${vi.fn()}
              onInspect=${vi.fn()}
            />`,
            container,
          )
        })
        await flushUi()
        expect(container.querySelector('[data-testid="keeper-debug-ownership-unknown"]')).not.toBeNull()

        await act(async () => {
          render(
            html`<${KeeperChatTab}
              keeper=${makeFailClosedRosterItem(ownership)}
              onInspect=${vi.fn()}
              onMutated=${vi.fn()}
            />`,
            container,
          )
        })
        await flushUi()
        expect(container.querySelector('[data-testid="keeper-chat-access-denied"]')).not.toBeNull()

        await act(async () => {
          render(
            html`<${KeeperWorkSandboxTab}
              keeperName="unknown-owner-keeper"
              ownership=${ownership}
              onNavigate=${vi.fn()}
              onInspect=${vi.fn()}
            />`,
            container,
          )
        })
        await flushUi()
        expect(container.querySelector('[data-testid="keeper-sandbox-access-denied"]')).not.toBeNull()
        expect(container.querySelector('[data-testid="keeper-work-ownership-unknown"]')).not.toBeNull()

        expect(
          calledUrls.filter((u) =>
            u.includes('/api/v1/keepers/')
            || u.includes('/api/v1/config/')
            || u.includes('/api/v1/infra/sandboxes/')
            || u.includes('/execute-output/'),
          ),
        ).toEqual([])
      }
    } finally {
      render(null, container)
      container.remove()
      resourceCache.clearAll()
      globalThis.fetch = originalFetch
      resetAuthStateForTests()
    }
  })
})

describe('Ownership reference stability & Personal scope failure recovery (P2 regressions)', () => {
  let container: HTMLDivElement
  let originalFetch: typeof globalThis.fetch

  beforeEach(() => {
    originalFetch = globalThis.fetch
    resetAuthStateForTests()
    resetRouterForTests('/keepers/k-alpha/config')
    resetShellStateForTests()
    resourceCache.clearAll()
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, container)
    container.remove()
    resourceCache.clearAll()
    globalThis.fetch = originalFetch
    vi.restoreAllMocks()
    resetAuthStateForTests()
  })

  it('produces stable primitive keeperOwnershipKey values and frozen singleton references in decodeKeeperOwnership', () => {
    expect(keeperOwnershipKey(undefined)).toBe('undefined')
    expect(keeperOwnershipKey({ kind: 'operator' })).toBe('operator')
    expect(keeperOwnershipKey({ kind: 'unknown' })).toBe('unknown')
    expect(keeperOwnershipKey({ kind: 'person', ownerAccountId: 'acc-42' })).toBe('person:acc-42')

    const opA = decodeKeeperOwnership({ ownership: { kind: 'operator' } })
    const opB = decodeKeeperOwnership({ owner_kind: 'operator' })
    const opC = decodeKeeperOwnership({ ownership: 'operator' })
    expect(opA).toBe(opB)
    expect(opB).toBe(opC)
    expect(Object.isFrozen(opA)).toBe(true)

    const unkA = decodeKeeperOwnership({})
    const unkB = decodeKeeperOwnership({ ownership: { kind: 'unknown' } })
    const unkC = decodeKeeperOwnership({ ownership: { kind: 'person', owner_account_id: '' } })
    expect(unkA).toBe(unkB)
    expect(unkB).toBe(unkC)
    expect(Object.isFrozen(unkA)).toBe(true)
  })

  it('preserves prevRow.ownership reference across single-row merges when keeperOwnershipKey matches and updates when ownership changes', async () => {
    authSession.value = makeSignedInSession({ accountId: 'acc-admin', role: 'admin' })
    bumpSessionEpoch()

    let singleRowOwner = 'acc-owner'
    let singleRowPhase = 'running'
    const calledUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      calledUrls.push(url)
      if (url.includes('name=person-keeper')) {
        return jsonResponse({
          observer_instance_id: 'obs-1',
          keepers: [
            {
              name: 'person-keeper',
              ownership: { kind: 'person', owner_account_id: singleRowOwner },
              phase: singleRowPhase,
            },
          ],
        })
      }
      if (url.includes('/api/v1/gate/keepers')) {
        return jsonResponse({
          observer_instance_id: 'obs-1',
          keepers: [
            { name: 'op-keeper', ownership: { kind: 'operator' }, phase: 'idle' },
            { name: 'person-keeper', ownership: { kind: 'person', owner_account_id: 'acc-owner' }, phase: 'idle' },
          ],
        })
      }
      return jsonResponse({ error: 'unexpected' }, 404)
    }) as typeof fetch

    await loadKeeperRosterSource('listing', 'mount')
    const initial = readKeeperRosterSources().roster
    expect(initial.kind).toBe('value')
    if (initial.kind !== 'value') return
    const initialPerson = initial.data.rows.find((r) => r.name === 'person-keeper')
    expect(initialPerson?.ownership).toEqual({ kind: 'person', ownerAccountId: 'acc-owner' })

    // Single-row merge with identical ownership value preserves prevRow.ownership object identity
    resourceCache.invalidateTopic('keeper_row_changed')
    await loadKeeperRosterSource('listing', 'sse', 'person-keeper')
    expect(calledUrls.some((u) => u.includes('name=person-keeper'))).toBe(true)
    const merged = readKeeperRosterSources().roster
    expect(merged.kind).toBe('value')
    if (merged.kind !== 'value') return
    const mergedPerson = merged.data.rows.find((r) => r.name === 'person-keeper')
    expect(mergedPerson?.phase).toBe('running')
    expect(mergedPerson?.ownership).toBe(initialPerson?.ownership)

    // Single-row merge with changed ownerAccountId replaces ownership with the new owner
    singleRowOwner = 'acc-new-owner'
    singleRowPhase = 'idle'
    resourceCache.invalidateTopic('keeper_row_changed')
    await loadKeeperRosterSource('listing', 'sse', 'person-keeper')
    const changed = readKeeperRosterSources().roster
    expect(changed.kind).toBe('value')
    if (changed.kind !== 'value') return
    const changedPerson = changed.data.rows.find((r) => r.name === 'person-keeper')
    expect(changedPerson?.ownership).toEqual({ kind: 'person', ownerAccountId: 'acc-new-owner' })
    expect(changedPerson?.ownership).not.toBe(initialPerson?.ownership)
  })

  it('preserves KeeperConfigTab unsaved draft and secret inputs without re-fetching when re-rendered with a fresh operator ownership object', async () => {
    authSession.value = makeSignedInSession({ accountId: 'acc-admin', role: 'admin' })
    bumpSessionEpoch()

    let schemaFetchCount = 0
    let providersFetchCount = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/api/v1/config/schema')) {
        schemaFetchCount += 1
        return jsonResponse({
          schema_version: 1,
          instance_id: 'i1',
          generated_at_unix: 1,
          data: {
            target: 'keeper:k-alpha',
            keeper: 'k-alpha',
            file_exists: true,
            file_sha256: 'deadbeef1234',
            categories: [
              {
                id: 'general',
                title: 'General',
                field_count: 1,
                fields: [
                  {
                    table: 'keeper',
                    key: 'note',
                    full_key: 'keeper.note',
                    type: 'string',
                    current_value: 'initial-note',
                    default_value: '',
                    provenance: 'toml',
                    reload_scope: 'next_turn',
                    secret: false,
                    writable: true,
                    description: 'Operator note',
                  },
                ],
              },
            ],
          },
        })
      }
      if (url.includes('/api/v1/keepers/oauth/attached-tools')) {
        providersFetchCount += 1
        return jsonResponse({ providers: [], callback_url: null })
      }
      return jsonResponse({ error: 'unexpected route' }, 404)
    }) as typeof fetch

    const onMutated = vi.fn()
    const firstOwnership: KeeperOwnership = { kind: 'operator' }
    await act(async () => {
      render(
        html`<${KeeperConfigTab} keeperName="k-alpha" ownership=${firstOwnership} onMutated=${onMutated} />`,
        container,
      )
    })
    await vi.waitFor(() => {
      expect(container.querySelector('input[aria-label="keeper.note"]')).not.toBeNull()
    })
    expect(schemaFetchCount).toBe(1)
    expect(providersFetchCount).toBe(1)

    const draftInput = container.querySelector<HTMLInputElement>('input[aria-label="keeper.note"]')!
    const secretNameInput = container.querySelector<HTMLInputElement>('input[aria-label="시크릿 이름"]')!
    const secretValueInput = container.querySelector<HTMLInputElement>('input[aria-label="시크릿 값"]')!
    expect(secretNameInput).not.toBeNull()
    expect(secretValueInput).not.toBeNull()

    await act(async () => {
      draftInput.value = 'unsaved-config-draft'
      draftInput.dispatchEvent(new Event('input', { bubbles: true }))
      secretNameInput.value = 'MY_SECRET_TOKEN'
      secretNameInput.dispatchEvent(new Event('input', { bubbles: true }))
      secretValueInput.value = 'top-secret-unsaved'
      secretValueInput.dispatchEvent(new Event('input', { bubbles: true }))
    })
    await flushUi()

    const dryRunBtn = [...container.querySelectorAll<HTMLButtonElement>('button')].find((b) =>
      b.textContent?.includes('Dry-Run'),
    )
    expect(dryRunBtn?.disabled).toBe(false)

    // Re-render with a fresh { kind: 'operator' } object literal (simulating roster refresh churn)
    const secondOwnership: KeeperOwnership = { kind: 'operator' }
    expect(secondOwnership).not.toBe(firstOwnership)
    await act(async () => {
      render(
        html`<${KeeperConfigTab} keeperName="k-alpha" ownership=${secondOwnership} onMutated=${onMutated} />`,
        container,
      )
    })
    await flushUi()

    expect(container.querySelector<HTMLInputElement>('input[aria-label="keeper.note"]')?.value).toBe('unsaved-config-draft')
    expect(container.querySelector<HTMLInputElement>('input[aria-label="시크릿 이름"]')?.value).toBe('MY_SECRET_TOKEN')
    expect(container.querySelector<HTMLInputElement>('input[aria-label="시크릿 값"]')?.value).toBe('top-secret-unsaved')
    expect(dryRunBtn?.disabled).toBe(false)
    expect(schemaFetchCount).toBe(1)
    expect(providersFetchCount).toBe(1)
  })

  it('does not re-fetch KeeperDebugCompanion trace data when re-rendered with a fresh operator ownership object', async () => {
    authSession.value = makeSignedInSession({ accountId: 'acc-admin', role: 'admin' })
    bumpSessionEpoch()

    let turnRecordsFetches = 0
    let toolCallsFetches = 0
    let rawTracesFetches = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/turn-records')) {
        turnRecordsFetches += 1
        return jsonResponse({ keeper: 'k-alpha', records: [] })
      }
      if (url.includes('/tool-calls')) {
        toolCallsFetches += 1
        return jsonResponse({ keeper: 'k-alpha', calls: [], has_more: false })
      }
      if (url.includes('/raw-traces')) {
        rawTracesFetches += 1
        return jsonResponse({ keeper: 'k-alpha', files: [] })
      }
      return jsonResponse({ error: 'unexpected route' }, 404)
    }) as typeof fetch

    const onTabChange = vi.fn()
    const onClose = vi.fn()
    const onInspect = vi.fn()
    const firstOwnership: KeeperOwnership = { kind: 'operator' }
    await act(async () => {
      render(
        html`<${KeeperDebugCompanion}
          keeperName="k-alpha"
          ownership=${firstOwnership}
          open=${true}
          tab="trace"
          onTabChange=${onTabChange}
          onClose=${onClose}
          onInspect=${onInspect}
        />`,
        container,
      )
    })
    await flushUi()
    expect(turnRecordsFetches).toBe(1)
    expect(toolCallsFetches).toBe(1)
    expect(rawTracesFetches).toBe(1)

    const secondOwnership: KeeperOwnership = { kind: 'operator' }
    expect(secondOwnership).not.toBe(firstOwnership)
    await act(async () => {
      render(
        html`<${KeeperDebugCompanion}
          keeperName="k-alpha"
          ownership=${secondOwnership}
          open=${true}
          tab="trace"
          onTabChange=${onTabChange}
          onClose=${onClose}
          onInspect=${onInspect}
        />`,
        container,
      )
    })
    await flushUi()
    expect(turnRecordsFetches).toBe(1)
    expect(toolCallsFetches).toBe(1)
    expect(rawTracesFetches).toBe(1)
  })

  it('preserves scope=personal on PersonalKeepersWorkspace listFailure recovery link when entityId is set', async () => {
    const ownerSession = makeSignedInSession({ accountId: 'acc-owner', role: 'worker' })
    authSession.value = ownerSession
    bumpSessionEpoch()

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/api/v1/auth/keepers') {
        return jsonResponse({ error: 'backend unavailable' }, 500)
      }
      if (url === '/api/v1/auth/provider-accounts') {
        return jsonResponse({ provider_accounts: [], runtimes: [] })
      }
      return jsonResponse({ error: 'unexpected route' }, 404)
    }) as typeof fetch

    const onNavigate = vi.fn()
    await act(async () => {
      render(
        html`<${PersonalKeepersWorkspace}
          session=${ownerSession}
          subroute="detail"
          entityId="my-personal-keeper"
          entityTab="chat"
          onNavigate=${onNavigate}
          onInspect=${vi.fn()}
        />`,
        container,
      )
    })
    await vi.waitFor(() => {
      expect(container.querySelector('[data-testid="ma-keepers-list-error"]')).not.toBeNull()
    })

    const backLink = [...container.querySelectorAll<HTMLAnchorElement>('a')].find((a) =>
      a.textContent?.includes('목록으로 돌아가기'),
    )
    expect(backLink).not.toBeUndefined()
    expect(backLink?.getAttribute('href')).toBe('#/keepers?scope=personal')

    await act(async () => {
      backLink!.click()
    })
    expect(onNavigate).toHaveBeenCalledTimes(1)
    expect(onNavigate).toHaveBeenCalledWith('/keepers?scope=personal')
  })
})
