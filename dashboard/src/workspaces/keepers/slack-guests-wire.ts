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

export interface SlackInvitation {
  readonly invitationId: string
  readonly issuedAtMs: number
  readonly expiresAtMs: number
}

export interface SlackGuests {
  readonly owner: SlackOwner
  readonly grants: readonly SlackGuestGrant[]
  readonly invitations: readonly SlackInvitation[]
}

/** A one-time guest code and the instant it ends, in milliseconds since the epoch. */
export interface SlackGuestCode {
  readonly code: string
  readonly invitation?: SlackInvitation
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

function instant(raw: unknown): number {
  if (typeof raw !== 'number' || !Number.isSafeInteger(raw) || !Number.isFinite(new Date(raw).getTime())) {
    throw new Error('Invalid invitation time')
  }
  return raw
}

function decodeInvitation(row: Record<string, unknown>): SlackInvitation {
  const invitationId = nonEmptyString(row.invitation_id)
  const issuedAtMs = instant(row.issued_at_ms)
  const expiresAtMs = instant(row.expires_at_ms)
  if (!invitationId || invitationId === '.' || invitationId === '..' || issuedAtMs >= expiresAtMs) {
    throw new Error('Invalid Slack invitation')
  }
  return { invitationId, issuedAtMs, expiresAtMs }
}

export function decodeSlackGuests(raw: unknown): SlackGuests {
  if (!isRecord(raw) || !Array.isArray(raw.grants)) throw new Error('Invalid Slack guests payload')
  const owner = decodeOwner(raw.owner)
  // A server predating withdrawal has no invitation list.
  const pending = raw.invitations === undefined ? [] : raw.invitations
  if (!Array.isArray(pending)) throw new Error('Invalid pending invitations')
  if (!('teamId' in owner) && (raw.grants.length || pending.length)) throw new Error('Missing owner link')
  const references = new Set<string>()
  const invitations = pending.map((row: unknown) => {
    if (!isRecord(row) || 'code' in row) throw new Error('Expected an invitation reference')
    const invitation = decodeInvitation(row)
    if (references.has(invitation.invitationId)) throw new Error('Duplicate invitation')
    references.add(invitation.invitationId)
    return invitation
  })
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
  return { owner, grants, invitations }
}

export function decodeSlackGuestCode(raw: unknown): SlackGuestCode {
  if (!isRecord(raw)) throw new Error('Invalid Slack guest code')
  const code = nonEmptyString(raw.code)
  const expiresAtMs = instant(raw.expires_at_ms)
  if (!code || code === raw.invitation_id) throw new Error('Expected a one-time code')
  if (!('invitation_id' in raw) && !('issued_at_ms' in raw)) return { code, expiresAtMs }
  return { code, expiresAtMs, invitation: decodeInvitation(raw) }
}

export function withdrawSlackInvitation(
  keeperName: string,
  invitationId: string,
  fetchImpl?: typeof fetch,
): Promise<Result<null, ApiError>> {
  return apiMutate<null>(
    'DELETE',
    `${SLACK_GUEST_CODES_PATH}/${encodeURIComponent(invitationId)}${keeperQuery(keeperName)}`,
    undefined,
    { fetchImpl },
  )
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
