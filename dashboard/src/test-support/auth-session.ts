import type { AuthSession, UserRole } from '../core/auth'

export type SignedInSession = Extract<AuthSession, { readonly kind: 'signed_in' }>

export interface SignedInSessionOverrides {
  readonly accountId?: string
  readonly email?: string | null
  readonly displayName?: string
  readonly role?: UserRole
  readonly csrfToken?: string
  readonly workspaceId?: string
  readonly contentAccess?: SignedInSession['contentAccess']
  readonly authMethods?: {
    readonly google?: boolean
    readonly github?: boolean
    readonly local_operator?: boolean
  }
}

export function makeSignedInSession(overrides: SignedInSessionOverrides = {}): SignedInSession {
  return {
    kind: 'signed_in',
    accountId: overrides.accountId ?? 'acct-admin-1',
    email: overrides.email === undefined ? 'operator@example.com' : overrides.email,
    displayName: overrides.displayName ?? 'Operator',
    role: overrides.role ?? 'admin',
    csrfToken: overrides.csrfToken ?? 'csrf-test-token',
    authMethods: {
      google: overrides.authMethods?.google ?? true,
      github: overrides.authMethods?.github ?? false,
      local_operator: overrides.authMethods?.local_operator ?? false,
    },
    workspaceId: overrides.workspaceId ?? 'default',
    ...(overrides.contentAccess === undefined ? {} : { contentAccess: overrides.contentAccess }),
  }
}

export function makeSignedOutSession(authMethods?: {
  readonly google?: boolean
  readonly github?: boolean
  readonly local_operator?: boolean
}): AuthSession {
  return {
    kind: 'signed_out',
    authMethods: {
      google: authMethods?.google ?? true,
      github: authMethods?.github ?? false,
      local_operator: authMethods?.local_operator ?? false,
    },
  }
}

/** Guest `player` session (`CanPlayMachine` only; denied workspace & admin). */
export function makePlayerSession(): SignedInSession {
  return makeSignedInSession({
    accountId: 'acct-player-1',
    email: null,
    displayName: 'Player',
    role: 'player',
    authMethods: { google: false, github: false, local_operator: false },
  })
}
