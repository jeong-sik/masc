import type { AuthSession, UserRole } from '../core/auth'

export type SignedInSession = Extract<AuthSession, { readonly kind: 'signed_in' }>

/** Refusing one resource leaves this reader signed in. Keep whoami
 * separate from the fixture for the resource that rejected the request. */
export function withWorkspaceRead(session: AuthSession, serve: typeof fetch): typeof fetch {
  if (session.kind !== 'signed_in' || session.role === 'player') throw new Error('expected a workspace reader')
  return async (input, init) => {
    if (String(input) === '/api/v1/auth/whoami') {
      return Response.json({ principal: { kind: 'human', id: session.accountId }, role: session.role })
    }
    return serve(input, init)
  }
}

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
