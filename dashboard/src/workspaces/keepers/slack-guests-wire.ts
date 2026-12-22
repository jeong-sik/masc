/** The authenticated owner manages code-based invitations for one Keeper. */
import { apiGet, apiMutate, type ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'

export type SlackOwner =
  | { readonly state: 'unregistered' | 'another' | 'suspended' }
  | { readonly state: 'active' | 'disconnected' | 'app_changed' | 'workspace_changed'; readonly teamId: string; readonly slackUserId: string }

export interface SlackGuestGrant {
  readonly grantId: string
  readonly teamId: string
  readonly slackUserId: string
  readonly displayName: string | null
  readonly revocationPending: boolean
}

export interface SlackGuests {
  readonly owner: SlackOwner
  readonly grants: readonly SlackGuestGrant[]
}

/** A one-time guest code and the instant it ends, in milliseconds since the epoch. */
export interface SlackGuestCode {
  readonly code: string
  readonly expiresAtMs: number
}

export const SLACK_GUESTS_PATH = '/api/v1/auth/keepers/slack-guests'
export const SLACK_GUEST_CODES_PATH = '/api/v1/auth/keepers/slack-guest-codes'

function keeperQuery(keeperName: string): string {
  return `?keeper=${encodeURIComponent(keeperName)}`
}

function isRecord(v: unknown): v is Record<string, unknown> {
  return typeof v === 'object' && v !== null && !Array.isArray(v)
}

function nonEmptyString(v: unknown): string | null {
  return typeof v === 'string' && v.length > 0 ? v : null
}

function account(row: Record<string, unknown>) {
  const teamId = nonEmptyString(row.team_id)
  const slackUserId = nonEmptyString(row.slack_user_id)
  if (!teamId || !slackUserId) throw new Error('Missing Slack account')
  return { teamId, slackUserId }
}

function decodeOwner(raw: unknown): SlackOwner {
  if (!isRecord(raw)) throw new Error('Missing Slack owner state')
  switch (raw.state) {
    case 'unregistered':
    case 'suspended':
    case 'another':
      return { state: raw.state }
    case 'disconnected':
    case 'app_changed':
    case 'workspace_changed':
    case 'active':
      return { state: raw.state, ...account(raw) }
    default:
      throw new Error('Unknown Slack owner state')
  }
}

export function decodeSlackGuests(raw: unknown): SlackGuests {
  if (!isRecord(raw) || !Array.isArray(raw.grants)) throw new Error('Invalid Slack guests payload')
  const owner = decodeOwner(raw.owner)
  if (!('teamId' in owner) && raw.grants.length) throw new Error('Missing owner link')
  const seen = new Set<string>()
  const grants = raw.grants.map((row: unknown) => {
    if (!isRecord(row)) throw new Error('Invalid Slack invitation')
    const grantId = nonEmptyString(row.grant_id)
    if (!grantId || seen.has(grantId) || typeof row.revocation_pending !== 'boolean') {
      throw new Error('Invalid Slack invitation identity')
    }
    seen.add(grantId)
    const displayName = owner.state === 'active' && typeof row.display_name === 'string'
      ? row.display_name.trim() || null
      : null
    return { grantId, ...account(row), displayName, revocationPending: row.revocation_pending }
  })
  return { owner, grants }
}

export function decodeSlackGuestCode(raw: unknown): SlackGuestCode {
  const code = isRecord(raw) ? nonEmptyString(raw.code) : null
  const expiresAtMs = isRecord(raw) ? raw.expires_at_ms : undefined
  if (!code || typeof expiresAtMs !== 'number' || !Number.isSafeInteger(expiresAtMs)) {
    throw new Error('The guest code route answered no code and expires_at_ms')
  }
  return { code, expiresAtMs }
}

export function listSlackGuests(
  keeperName: string,
  signal?: AbortSignal,
  fetchImpl?: typeof fetch,
): Promise<Result<SlackGuests, ApiError>> {
  return apiGet(`${SLACK_GUESTS_PATH}${keeperQuery(keeperName)}`, { fetchImpl, signal, decode: decodeSlackGuests })
}

export function revokeSlackGuest(
  keeperName: string,
  grantId: string,
  fetchImpl?: typeof fetch,
): Promise<Result<null, ApiError>> {
  return apiMutate<null>(
    'DELETE',
    `${SLACK_GUESTS_PATH}/${encodeURIComponent(grantId)}${keeperQuery(keeperName)}`,
    undefined,
    { fetchImpl },
  )
}

export function takeSlackGuestCode(
  keeperName: string,
  fetchImpl?: typeof fetch,
): Promise<Result<SlackGuestCode, ApiError>> {
  return apiMutate<SlackGuestCode>(
    'POST',
    SLACK_GUEST_CODES_PATH,
    { keeper: keeperName },
    { fetchImpl, decode: decodeSlackGuestCode },
  )
}
