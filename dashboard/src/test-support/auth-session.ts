import type { AuthSession } from '../core/auth'

/**
 * Narrowed authenticated account session type that resolves cleanly both before
 * and after the core `AuthSession` purge (`multi_account_signed_in` -> `signed_in`).
 */
export type SignedInSession = Extract<AuthSession, { readonly accountId: string }>

export interface SignedInSessionOverrides {
  readonly accountId?: string
  readonly email?: string | null
  readonly displayName?: string
  readonly role?: 'admin' | 'worker'
  readonly csrfToken?: string
  readonly workspaceId?: string
  readonly authMethods?: {
    readonly google?: boolean
    readonly github?: boolean
  }
}

export function makeSignedInSession(overrides: SignedInSessionOverrides = {}): SignedInSession {
  return {
    kind: 'multi_account_signed_in',
    mode: 'multi_account',
    accountId: overrides.accountId ?? 'acct-admin-1',
    email: overrides.email === undefined ? 'operator@example.com' : overrides.email,
    displayName: overrides.displayName ?? 'Operator',
    role: overrides.role ?? 'admin',
    csrfToken: overrides.csrfToken ?? 'csrf-test-token',
    authMethods: {
      google: overrides.authMethods?.google ?? true,
      github: overrides.authMethods?.github ?? false,
      dev_token: false,
    },
    workspaceId: overrides.workspaceId ?? 'default',
    readsSharedSource: false,
  }
}

export function makeSignedOutSession(authMethods?: {
  readonly google?: boolean
  readonly github?: boolean
}): AuthSession {
  return {
    kind: 'multi_account_signed_out',
    mode: 'multi_account',
    authMethods: {
      google: authMethods?.google ?? true,
      github: authMethods?.github ?? false,
      dev_token: false,
    },
  }
}

/** Guest `player` session (`CanPlayMachine` only; denied workspace & admin). */
export function makePlayerSession(): AuthSession {
  return {
    kind: 'single_user_local',
    mode: 'single_user',
    tokenPresent: true,
    role: 'player',
    canTokenAdmin: false,
    canTokenRead: false,
    authMethods: { google: false, github: false, dev_token: false },
    workspaceId: 'default',
  }
}
