import { resetAuthStateForTests } from '../core/auth'
import { resetObserverStateForTests } from '../core/observer'
import { resourceCache } from '../core/resource-cache'
import { resetPortraitCacheForTests } from '../lib/portrait-cache'
import { ROUTE } from '../routes/paths'
import { resetRouterForTests } from '../routes/router'
import { resetShellStateForTests } from '../shell/shell-state'
import { makeSignedInSession, type SignedInSession } from './auth-session'

export function resetPersonalKeeperPage(path = `${ROUTE.keepers}?scope=personal`) {
  resetAuthStateForTests()
  resetObserverStateForTests()
  resetPortraitCacheForTests()
  resetRouterForTests(path)
  resetShellStateForTests()
  resourceCache.clearAll()
}

export function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

export function makeMaSession(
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

export const SAMPLE_PROVIDER_ACCOUNTS = {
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
