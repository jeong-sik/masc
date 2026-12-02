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
import { KeeperDebugCompanion } from './keeper-debug-companion'
import { KeeperMemoryTab } from './keeper-memory-tab'
import { KeeperPromptTab } from './keeper-prompt-tab'
import { PersonalKeepersWorkspace } from './personal-keepers-workspace'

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
    expectPromptFetches: false,
    expectMemoryFetches: false,
    expectDebugFetches: true,
    expectDebugTokenFetches: false,
    expectDebugAdminFetches: false,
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
    expectPromptFetches: false,
    expectMemoryFetches: false,
    expectDebugFetches: false,
    expectDebugTokenFetches: false,
    expectDebugAdminFetches: false,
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
    expectDebugFetches: false,
    expectDebugTokenFetches: false,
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
    expectPromptFetches: false,
    expectMemoryFetches: false,
    expectDebugFetches: false,
    expectDebugTokenFetches: false,
    expectDebugAdminFetches: false,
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
        render(html`<${KeeperPromptTab} keeperName="k-alpha" />`, container)
      })
      await flushUi()
      expect(container.textContent ?? '').not.toMatch(JARGON_RE)
      if (session.kind === 'probing') {
        const probingCard = container.querySelector('[data-testid="keeper-prompt-session-probing"]')
        expect(probingCard).not.toBeNull()
        expect(probingCard?.getAttribute('role')).toBe('status')
        expect(probingCard?.textContent ?? '').toContain('세션 권한을 확인하는 중입니다')
        expect(container.querySelector('[data-testid="keeper-prompt-mode-notice"]')).toBeNull()
      } else if (session.kind !== 'single_user_local') {
        expect(container.querySelector('[data-testid="keeper-prompt-mode-notice"]')).not.toBeNull()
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
        render(html`<${KeeperMemoryTab} keeperName="k-alpha" />`, container)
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
          expect(container.querySelector('[data-testid="ma-keeper-su-only-tab"]')).not.toBeNull()
        })
        // Mobile tab strip shows ONLY live Multi-Account tabs (Chat, Config)
        const mobileTabs = [...container.querySelectorAll('.kp-tabs [role="tab"]')].map((el) => el.textContent?.trim())
        expect(mobileTabs).toEqual(['Chat', 'Config'])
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
