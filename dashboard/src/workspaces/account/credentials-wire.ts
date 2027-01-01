/**
 * Where a person is signed in, and what everybody is signed in with, for an Admin
 * (lib/auth/login_session_routes.mli, lib/auth/login_credential_routes.mli).
 *
 * - `GET /api/v1/auth/sessions`: the sessions of the person who asks, newest first.
 * - `DELETE /api/v1/auth/sessions/:id`: one of them; for an Admin, anybody's.
 * - `POST /api/v1/auth/sessions/end-others`: all of them but the one that asks.
 * - `GET /api/v1/auth/credentials`: every session, token, Service credential and player credential, and the Slack guests
 *   of the Keepers, for an Admin.
 * - `POST /api/v1/auth/members/:id/end-credentials`: every session and token of one person, for an Admin.
 *
 * The lists hold only what still stands. One's own tokens, and the end of a token, are in `wire.ts`.
 */

import { apiMutate, type ApiError } from '../../core/transport'
import { asCount } from '../../lib/json-coerce'
import type { Result } from '../../lib/result'
import { isRecord } from '../../lib/type-guards'
import { OLDER_GRANTS_LEFT_CODE } from '../keepers/slack-guests-words'
import {
  decodeNoContent,
  readAccountList,
  decodeExternalIdentity,
  decodeLastUse,
  decodeMemberRole,
  decodePat,
  decodeRecordedSince,
  decodeRows,
  nonEmptyString,
  safeTimestampMs,
  type CredentialUse,
  type ExternalIdentity,
  type MemberRole,
  type PatRecord,
} from './wire'

function requiredText(row: Record<string, unknown>, field: string): string {
  const text = nonEmptyString(row[field])
  if (text === null) throw new Error(`Invalid credential row: ${field}`)
  return text
}

function requiredTime(row: Record<string, unknown>, field: string): number {
  const ms = safeTimestampMs(row[field])
  if (ms === null) throw new Error(`Invalid credential row: ${field}`)
  return ms
}

/** The state of what still stands. `revocation_pending`: the server gave up an end of it. It does not act, and ending it
 *  again closes that. */
export type StandingStatus = 'open' | 'revocation_pending' | 'unrecognised'

function decodeStatus(row: Record<string, unknown>): StandingStatus {
  return row.status === 'open' || row.status === 'revocation_pending' ? row.status : 'unrecognised'
}

// ── Sessions ────────────────────────────────────────────────────────────

export interface SessionRecord {
  readonly id: string
  readonly issuedAtMs: number
  readonly expiresAtMs: number
  readonly status: StandingStatus
  /** The session of the request: the browser that reads the list. */
  readonly current: boolean
  readonly lastUse: CredentialUse | null
}

export interface SessionsList {
  readonly recordedSinceMs: number | null
  readonly sessions: readonly SessionRecord[]
}

function decodeSession(row: Record<string, unknown>): SessionRecord {
  if (typeof row.current !== 'boolean') throw new Error('Invalid credential row: current')
  return {
    id: requiredText(row, 'session_id'),
    issuedAtMs: requiredTime(row, 'issued_at_ms'),
    expiresAtMs: requiredTime(row, 'expires_at_ms'),
    status: decodeStatus(row),
    current: row.current,
    lastUse: decodeLastUse(row),
  }
}

export function decodeSessionsList(raw: unknown): SessionsList {
  if (!isRecord(raw)) throw new Error('Invalid session list payload')
  return { recordedSinceMs: decodeRecordedSince(raw), sessions: decodeRows(raw.sessions, 'session', decodeSession) }
}

const SESSIONS_PATH = '/api/v1/auth/sessions'

export function listSessions(signal: AbortSignal): Promise<Result<SessionsList, ApiError>> {
  return readAccountList(SESSIONS_PATH, decodeSessionsList, { signal })
}

export function endSession(id: string): Promise<Result<null, ApiError>> {
  return apiMutate<null>('DELETE', `${SESSIONS_PATH}/${encodeURIComponent(id)}`, undefined, { decode: decodeNoContent })
}

/** A missing or foreign credential has the same 404. A conflict can
 * also precede the operation. Match the recorded end and its subject. */
export function endedAlready(error: ApiError, what: 'session' | 'pat', id: string): boolean {
  const raw = error.body
  if (error.status !== 409 || !isRecord(raw) || typeof raw.error !== 'string' || Object.keys(raw).length !== 3) return false
  return what === 'session'
    ? raw.code === 'session_already_ended' && raw.session_id === id
    : raw.code === 'pat_already_revoked' && raw.pat_id === id
}

function decodeCount(raw: unknown, field: string): number {
  const count = isRecord(raw) ? asCount(raw[field]) : null
  if (count === null) throw new Error(`The answer has no ${field}`)
  return count
}

/** Answers how many sessions it ended. */
export function endOtherSessions(): Promise<Result<number, ApiError>> {
  return apiMutate<number>('POST', `${SESSIONS_PATH}/end-others`, undefined, {
    decode(raw, status) {
      if (status !== 200 || !isRecord(raw) || Object.keys(raw).length !== 1) throw new Error('로그아웃 결과를 확인하지 못했습니다.')
      return decodeCount(raw, 'ended')
    },
  })
}

/** How many sessions {@link endOtherSessions} had ended when it failed. */
export function sessionsEndedBefore(error: ApiError): number | null {
  return isRecord(error.body) && typeof error.body.error === 'string' && Object.keys(error.body).length === 2
    ? asCount(error.body.ended)
    : null
}

// ── Everybody's credentials (Admin-only) ────────────────────────────────

/** A person with a session or a token that still stands. */
export interface PersonCredentials {
  readonly userId: string
  readonly identity: ExternalIdentity
  readonly role: MemberRole
  readonly sessions: readonly SessionRecord[]
  readonly pats: readonly PatRecord[]
}

/** The credential of a service. It has no end of its own. */
export interface ServiceCredentialRecord {
  readonly id: string
  readonly serviceId: string
  readonly issuedAtMs: number
  readonly status: StandingStatus
  readonly lastUse: CredentialUse | null
}

/** The credential of a guest of the play room. */
export interface PlayerCredentialRecord {
  readonly id: string
  readonly playerName: string
  readonly issuedAtMs: number
  readonly expiresAtMs: number
  readonly status: StandingStatus
  readonly lastUse: CredentialUse | null
}

/** Who a Keeper answers in Slack without an account here. The server names no Slack account in either. */
export type SlackGuestsRow =
  | {
      /** One guest of an Operator Keeper. Any Admin ends it. */
      readonly kind: 'guest'
      readonly id: string
      readonly grantId: string
      readonly keeper: string
      readonly letInBy: string
      readonly letInAtMs: number
      readonly status: StandingStatus
    }
  | {
      /** How many guests a person's Keeper has. Its owner ends them. */
      readonly kind: 'count'
      readonly id: string
      readonly keeper: string
      readonly owner: string
      readonly guests: number
    }

export interface StandingCredentials {
  readonly recordedSinceMs: number | null
  /** Who everybody that acts is, by their id. */
  readonly identities: ReadonlyMap<string, ExternalIdentity>
  /** In the order of their ids, so a person keeps the place while things of theirs end. What each has is newest first. */
  readonly people: readonly PersonCredentials[]
  readonly services: readonly ServiceCredentialRecord[]
  readonly players: readonly PlayerCredentialRecord[]
  readonly slackGuests: readonly SlackGuestsRow[]
}

function newestFirst(left: { readonly issuedAtMs: number }, right: { readonly issuedAtMs: number }): number {
  return right.issuedAtMs - left.issuedAtMs
}

/** A person names their Keeper, so its row must not be able to pass for the grant of another one: each kind has ids of
 *  its own. */
function decodeSlackGuests(row: Record<string, unknown>): SlackGuestsRow {
  const keeper = requiredText(row, 'keeper')
  if (row.owner !== undefined) {
    return { kind: 'count', id: `count:${keeper}`, keeper, owner: requiredText(row, 'owner'), guests: decodeCount(row, 'guests') }
  }
  const grantId = requiredText(row, 'grant_id')
  return {
    kind: 'guest',
    id: `guest:${grantId}`,
    grantId,
    keeper,
    letInBy: requiredText(row, 'let_in_by'),
    letInAtMs: requiredTime(row, 'let_in_at_ms'),
    status: decodeStatus(row),
  }
}

/** The end of a guest ended the named one, and another one of the same Slack account could not end. */
export function olderGuestLeft(error: ApiError): boolean {
  return error.status === 503 && error.code === OLDER_GRANTS_LEFT_CODE
}

export function decodeStandingCredentials(raw: unknown): StandingCredentials {
  if (!isRecord(raw)) throw new Error('Invalid credentials payload')
  const acting = decodeRows(raw.people, 'person', (row) => ({
    id: requiredText(row, 'user_id'),
    identity: decodeExternalIdentity(row.identity),
    role: decodeMemberRole(row.role),
  }))
  const identities = new Map(acting.map((person) => [person.id, person.identity]))
  const owned = <T extends { readonly id: string }>(decode: (row: Record<string, unknown>) => T) =>
    (row: Record<string, unknown>) => {
      const userId = requiredText(row, 'user_id')
      if (!identities.has(userId)) throw new Error(`A credential of somebody the answer does not name: ${userId}`)
      return { ...decode(row), userId }
    }
  const sessions = decodeRows(raw.sessions, 'session', owned(decodeSession))
  const pats = decodeRows(raw.pats, 'PAT', owned(decodePat))
  return {
    recordedSinceMs: decodeRecordedSince(raw),
    identities,
    people: acting
      .map(({ id: userId, identity, role }) => ({
        userId,
        identity,
        role,
        sessions: sessions.filter((session) => session.userId === userId).sort(newestFirst),
        pats: pats.filter((pat) => pat.userId === userId).sort(newestFirst),
      }))
      .filter((person) => person.sessions.length + person.pats.length > 0),
    services: decodeRows(raw.service_credentials, 'Service credential', (row) => ({
      id: requiredText(row, 'credential_id'),
      serviceId: requiredText(row, 'service_id'),
      issuedAtMs: requiredTime(row, 'issued_at_ms'),
      status: decodeStatus(row),
      lastUse: decodeLastUse(row),
    })),
    players: decodeRows(raw.player_credentials, 'player credential', (row) => ({
      id: requiredText(row, 'credential_id'),
      playerName: requiredText(row, 'player_name'),
      issuedAtMs: requiredTime(row, 'issued_at_ms'),
      expiresAtMs: requiredTime(row, 'expires_at_ms'),
      status: decodeStatus(row),
      lastUse: decodeLastUse(row),
    })),
    slackGuests: decodeRows(raw.slack_guests, 'Slack guest', decodeSlackGuests),
  }
}

export function listStandingCredentials(signal: AbortSignal): Promise<Result<StandingCredentials, ApiError>> {
  return readAccountList('/api/v1/auth/credentials', decodeStandingCredentials, { signal })
}

/** How many sessions and tokens of a person a request ended. */
export interface EndedCredentials {
  readonly sessions: number
  readonly pats: number
}

export function endMemberCredentials(userId: string): Promise<Result<EndedCredentials, ApiError>> {
  return apiMutate<EndedCredentials>('POST', `/api/v1/auth/members/${encodeURIComponent(userId)}/end-credentials`, undefined, {
    decode(raw, status) {
      if (status !== 200 || !isRecord(raw) || raw.user_id !== userId || Object.keys(raw).length !== 3) {
        throw new Error('이 구성원의 로그인과 토큰 종료 결과를 확인할 수 없습니다.')
      }
      return { sessions: decodeCount(raw, 'ended_sessions'), pats: decodeCount(raw, 'ended_pats') }
    },
  })
}

/** What {@link endMemberCredentials} had ended when it failed. */
export function credentialsEndedBefore(error: ApiError): EndedCredentials | null {
  if (!isRecord(error.body)) return null
  const sessions = asCount(error.body.ended_sessions)
  const pats = asCount(error.body.ended_pats)
  return sessions === null || pats === null ? null : { sessions, pats }
}
