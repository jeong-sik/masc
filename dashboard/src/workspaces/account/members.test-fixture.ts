/**
 * Hand-made answers of the routes that show people, what they have and the permission sets
 * (lib/auth/login_member_routes.mli, lib/auth/login_permission_set_routes.mli), shared by the tests of the decoders and
 * of the screens that draw them. There is no live server behind them.
 */

import { RECORDED_SINCE_MS } from './credentials.test-fixture'

const DAY_MS = 86_400_000

type Fields = Readonly<Record<string, unknown>>

export function wireMember(id: string, fields: Fields = {}): Fields {
  return {
    user_id: id,
    identity: { provider: 'github', user_id: 1 },
    role: 'member',
    status: 'active',
    held: [],
    joined_at_ms: RECORDED_SINCE_MS - DAY_MS,
    joined_through: { kind: 'invitation', invite_id: `invitation of ${id}` },
    let_in_by: null,
    last_used_at_ms: null,
    ...fields,
  }
}

export function wireMembers(...members: readonly Fields[]): Fields {
  return { recorded_since_ms: RECORDED_SINCE_MS, members }
}

export function wirePermissionSet(id: string, fields: Fields = {}): Fields {
  return {
    permission_set_id: id,
    name: `name of ${id}`,
    permissions: ['CanReadState'],
    scope: { runtimes: 'all', allowed_effects: 'all' },
    holders: [],
    open_invitations: 0,
    open_registrations: 0,
    revocation_pending: false,
    created_at_ms: RECORDED_SINCE_MS,
    revised_at_ms: RECORDED_SINCE_MS,
    ...fields,
  }
}

export function wirePermissionSets(...sets: readonly Fields[]): Fields {
  return {
    permission_sets: sets,
    member_permissions: ['CanReadState', 'CanVote'],
    read_only: { permission: 'CanReadState', effect: 'read_state' },
    effects: ['invoke_model', 'read_state'],
  }
}

/** The access of a Member who has nothing. */
export function wireAccess(fields: Fields = {}): Fields {
  return {
    user_id: 'u-member',
    role: 'member',
    status: 'active',
    held: [],
    acts: true,
    permission_set: null,
    permissions: [],
    runtimes: [],
    borrowed_runtimes: [],
    provider_accounts: [],
    keepers: [],
    open_pats: 0,
    slack_accounts: 0,
    slack_guests: [],
    open_invitations: 0,
    open_registrations: 0,
    patches: [],
    ...fields,
  }
}
