/**
 * Hand-made bodies of `GET /api/v1/auth/changes` (lib/auth/login_change_routes.mli), shared by the tests of the
 * decoder, the words and the 접근 변경 tab. There is no live server behind them, so each shape is the one the
 * route writes in `change_json`.
 */

export const BASE_AT_MS = 1_790_000_000_000
export const WEEK_MS = 604_800_000

export interface WireEntry {
  readonly seq: number
  readonly at_ms: number
  readonly author: Readonly<Record<string, unknown>>
  readonly change: Readonly<Record<string, unknown>>
}

export const HUMAN_AUTHOR = { kind: 'human', user_id: 'u-author-0001' } as const
export const SERVICE_AUTHOR = { kind: 'service', service_id: 'svc-bot-0001' } as const
export const LOCAL_OPERATOR_AUTHOR = { kind: 'local_operator' } as const
export const SYSTEM_CRON_AUTHOR = { kind: 'system_cron' } as const
export const SYSTEM_MAINTENANCE_AUTHOR = { kind: 'system_maintenance' } as const

/** One change of each kind, in the order of `Authz_change_view.change`. */
export const CHANGE_WIRE_BY_KIND: readonly Readonly<Record<string, unknown>>[] = [
  { kind: 'mode_changed', mode: 'fresh_bootstrap' },
  {
    kind: 'invite_issued',
    invite_id: 'inv-0001',
    role: 'member',
    expires_at_ms: BASE_AT_MS + WEEK_MS,
    permission_set_id: 'ps-0001',
  },
  { kind: 'invite_revoked', invite_id: 'inv-0001' },
  {
    kind: 'person_joined',
    user_id: 'u-member-0001',
    identity: { provider: 'github', user_id: 42 },
    through: { kind: 'invite', id: 'inv-0001' },
  },
  { kind: 'admin_granted', user_id: 'u-member-0001' },
  { kind: 'admin_revoked', user_id: 'u-member-0001', cause: 'operational' },
  { kind: 'person_disabled', user_id: 'u-member-0001' },
  { kind: 'person_enabled', user_id: 'u-member-0001' },
  { kind: 'person_deleted', user_id: 'u-member-0001', identity: { provider: 'google', sub: 'sub-0001' } },
  { kind: 'allowlist_registered', registration_id: 'reg-0001', identity: { provider: 'github', user_id: 7 } },
  { kind: 'allowlist_removed', registration_id: 'reg-0001' },
  { kind: 'permission_set_created', permission_set_id: 'ps-0001' },
  { kind: 'permission_set_revised', permission_set_id: 'ps-0001' },
  { kind: 'permission_set_deleted', permission_set_id: 'ps-0001' },
  { kind: 'permission_set_attached', user_id: 'u-member-0001', permission_set_id: 'ps-0001' },
  { kind: 'permission_set_detached', user_id: 'u-member-0001' },
  { kind: 'permission_revoked', subject: { kind: 'session', id: 'sess-0001' } },
  { kind: 'block_cancelled', subject: { kind: 'keeper_conversation', owner: 'u-member-0001', id: 'conv-0001' } },
  { kind: 'session_ended', session_id: 'sess-0002', user_id: 'u-member-0001' },
  { kind: 'pat_revoked', pat_id: 'pat-0001', user_id: 'u-member-0001' },
  { kind: 'recovery_recorded' },
]

export function wireEntry(
  seq: number,
  change: Readonly<Record<string, unknown>> = { kind: 'person_disabled', user_id: `u-member-${seq}` },
  author: Readonly<Record<string, unknown>> = HUMAN_AUTHOR,
): WireEntry {
  return { seq, at_ms: BASE_AT_MS - seq * 60_000, author, change }
}

export interface WirePageOptions {
  readonly more?: boolean
  readonly older?: boolean
  readonly head?: { readonly seq: number; readonly hash: string }
}

export function wirePage(entries: readonly WireEntry[], options: WirePageOptions = {}): Record<string, unknown> {
  return {
    changes: entries,
    head: options.head ?? { seq: entries[0]?.seq ?? 0, hash: 'a1b2c3d4' },
    more: options.more ?? false,
    older: options.older ?? false,
  }
}

const AUTHOR_CYCLE = [
  HUMAN_AUTHOR,
  SERVICE_AUTHOR,
  LOCAL_OPERATOR_AUTHOR,
  SYSTEM_CRON_AUTHOR,
  SYSTEM_MAINTENANCE_AUTHOR,
] as const

/** A page with one change of each kind, newest first (down to seq 1), written by the five author kinds in turn. */
export function allKindsPage(): Record<string, unknown> {
  const total = CHANGE_WIRE_BY_KIND.length
  const entries = CHANGE_WIRE_BY_KIND.map((change, index) =>
    wireEntry(total - index, change, AUTHOR_CYCLE[index % AUTHOR_CYCLE.length]),
  )
  return wirePage(entries)
}
