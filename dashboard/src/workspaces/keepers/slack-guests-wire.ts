/**
 * Keeper Config → Slack 손님: the Slack people and channels with no masc account that a Keeper's owner lets
 * talk to the Keeper through its Slack app, and the guest codes that let a Slack person in by themselves
 * (lib/auth/slack_guest_routes.mli).
 *
 * - `GET /api/v1/auth/keepers/slack-guests?keeper=<engine_name>` answers
 *   `{ grants: [{ grant_id, kind, team_id, slack_user_id | channel_id, revocation_pending }] }`.
 * - `POST /api/v1/auth/keepers/slack-guests` with `{ keeper, kind, team_id, slack_user_id | channel_id }`, the
 *   members in this order, answers `{ grant_id }`.
 * - `DELETE /api/v1/auth/keepers/slack-guests/<grant_id>?keeper=<engine_name>` answers 204.
 * - `POST /api/v1/auth/keepers/slack-guest-codes` with `{ keeper }` answers `{ code, expires_at_ms }`: a one-time
 *   code that makes the Slack account sending it to the Keeper's app by direct message a guest of the Keeper.
 *
 * Only the person who may change the Keeper reaches them: the owner of a Person Keeper, an Admin for an
 * Operator Keeper. The transport adds the session's CSRF header to the POSTs and the DELETE.
 */

import { apiGet, apiMutate, type ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'

/** A Slack person is their own workspace and user id; a channel is the channel's workspace and its id. */
export type SlackGuestSubject =
  | { readonly kind: 'person'; readonly teamId: string; readonly slackUserId: string }
  | { readonly kind: 'channel'; readonly teamId: string; readonly channelId: string }

export interface SlackGuestGrant {
  readonly grantId: string
  readonly subject: SlackGuestSubject
  /** The revocation was given up before it reached the log: the grant still stands until it is revoked again. */
  readonly revocationPending: boolean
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

function decodeSubject(row: Record<string, unknown>, teamId: string): SlackGuestSubject {
  switch (row.kind) {
    case 'person': {
      const slackUserId = nonEmptyString(row.slack_user_id)
      if (!slackUserId) throw new Error('A Slack guest person has no slack_user_id')
      return { kind: 'person', teamId, slackUserId }
    }
    case 'channel': {
      const channelId = nonEmptyString(row.channel_id)
      if (!channelId) throw new Error('A Slack guest channel has no channel_id')
      return { kind: 'channel', teamId, channelId }
    }
    default:
      throw new Error(`Unknown Slack guest kind: ${String(row.kind)}`)
  }
}

export function decodeSlackGuests(raw: unknown): readonly SlackGuestGrant[] {
  if (!isRecord(raw) || !Array.isArray(raw.grants)) throw new Error('Invalid Slack guests payload')
  const seen = new Set<string>()
  return raw.grants.map((row: unknown) => {
    if (!isRecord(row)) throw new Error('Invalid Slack guest row')
    const grantId = nonEmptyString(row.grant_id)
    const teamId = nonEmptyString(row.team_id)
    if (!grantId || !teamId || typeof row.revocation_pending !== 'boolean') {
      throw new Error('Slack guest row is missing grant_id, team_id or revocation_pending')
    }
    if (seen.has(grantId)) throw new Error(`Duplicate Slack guest grant id: ${grantId}`)
    seen.add(grantId)
    return { grantId, subject: decodeSubject(row, teamId), revocationPending: row.revocation_pending }
  })
}

function decodeGrantId(raw: unknown): string {
  const grantId = isRecord(raw) ? nonEmptyString(raw.grant_id) : null
  if (!grantId) throw new Error('The grant answered no grant_id')
  return grantId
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
): Promise<Result<readonly SlackGuestGrant[], ApiError>> {
  return apiGet(`${SLACK_GUESTS_PATH}${keeperQuery(keeperName)}`, { fetchImpl, signal, decode: decodeSlackGuests })
}

export function grantSlackGuest(
  keeperName: string,
  subject: SlackGuestSubject,
  fetchImpl?: typeof fetch,
): Promise<Result<string, ApiError>> {
  // The server reads the members in this order.
  const body = subject.kind === 'person'
    ? { keeper: keeperName, kind: 'person', team_id: subject.teamId, slack_user_id: subject.slackUserId }
    : { keeper: keeperName, kind: 'channel', team_id: subject.teamId, channel_id: subject.channelId }
  return apiMutate<string>('POST', SLACK_GUESTS_PATH, body, { fetchImpl, decode: decodeGrantId })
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
