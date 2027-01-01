/**
 * Strict closed-shape wire parsers & epoch-fenced API clients for `/account`.
 *
 * Covers:
 * - `GET /api/v1/auth/whoami`
 * - `GET/POST/DELETE /api/v1/auth/pats`; the sessions of a person, and everybody's sessions and tokens for an
 *   Admin, are in `credentials-wire.ts`
 * - `GET /api/v1/auth/members` + lifecycle (`disable`, `enable`, `grant-admin`, `revoke-admin`, `DELETE`);
 *   one person's access is in `member-access.ts`
 * - `GET/POST/DELETE /api/v1/auth/invites`
 * - `GET/POST/DELETE /api/v1/auth/allowlist`
 * - `GET /api/v1/auth/changes` (the access changes of the authorization log, for an Admin)
 */

import { apiGet, apiMutate, apiReadOnce, bumpPermissionRevision, type ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'
import { isRecord } from '../../lib/type-guards'
import { asCount } from '../../lib/json-coerce'
import { isAuthzId } from './authz-id'
import { DEFAULT_GET_TIMEOUT_MS, DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'

export function nonEmptyString(v: unknown): string | null {
  return typeof v === 'string' && v.length > 0 ? v : null
}

const MAX_DATE_MS = 8_640_000_000_000_000
export function safeTimestampMs(v: unknown): number | null {
  return typeof v === 'number' && Number.isSafeInteger(v) && v >= 0 && v <= MAX_DATE_MS ? v : null
}

/** The rows of a list, each decoded. Two rows with one id are a wrong list. */
export function decodeRows<T extends { readonly id: string }>(
  raw: unknown,
  what: string,
  decode: (row: Record<string, unknown>) => T,
): readonly T[] {
  if (!Array.isArray(raw)) throw new Error(`Invalid ${what} list payload`)
  const seen = new Set<string>()
  return raw.map((row: unknown) => {
    if (!isRecord(row)) throw new Error(`Invalid ${what} row`)
    const decoded = decode(row)
    if (seen.has(decoded.id)) throw new Error(`Duplicate ${what} id: ${decoded.id}`)
    seen.add(decoded.id)
    return decoded
  })
}

// ── The last use of a credential ────────────────────────────────────────

/** The last request that a credential worked for. */
export interface CredentialUse {
  readonly atMs: number
  /** What the program called itself: text that the other side sent, of any length. */
  readonly client: string | null
}

/** `null` for a credential that was not used since `recorded_since_ms`, which is not the same as never. */
export function decodeLastUse(row: Record<string, unknown>): CredentialUse | null {
  const { last_used_at_ms: usedAt, client } = row
  // Whoever sends the requests writes `client`. Refusing an empty one would let them hide the whole list.
  if (client !== null && typeof client !== 'string') throw new Error('Invalid last use: client')
  if (usedAt === null) return null
  const atMs = safeTimestampMs(usedAt)
  if (atMs === null) throw new Error('Invalid last use: last_used_at_ms')
  return { atMs, client }
}

/** Since when the server records uses; `null` when nobody records yet. */
export function decodeRecordedSince(raw: Record<string, unknown>): number | null {
  if (raw.recorded_since_ms === null) return null
  const sinceMs = safeTimestampMs(raw.recorded_since_ms)
  if (sinceMs === null) throw new Error('Invalid recorded_since_ms')
  return sinceMs
}

// ── Whoami & Logout ─────────────────────────────────────────────────────

export type AccountWhoRole = 'admin' | 'worker' | 'player' | 'unrecognised'

/**
 * The provider a person signs in with, as `ExternalIdentity` names it. `WhoamiInfo` holds `null`
 * when the server names none (a server of an older revision).
 */
export type IdentityProviderName = ExternalIdentity['provider']

export interface WhoamiInfo {
  readonly id: string
  readonly role: AccountWhoRole
  readonly identityProvider: IdentityProviderName | null
}

function decodeIdentityProviderName(raw: unknown): IdentityProviderName | null {
  if (raw === undefined || raw === null) return null
  const name = nonEmptyString(raw)
  if (!name) throw new Error('Invalid whoami payload: identity_provider is not a non-empty string')
  return name === 'github' || name === 'google' || name === 'local_operator' ? name : 'unrecognised'
}

export function formatIdentityProviderName(provider: IdentityProviderName | null): string {
  switch (provider) {
    case 'github': return 'GitHub'
    case 'google': return 'Google'
    case 'local_operator': return 'Local Operator'
    case 'unrecognised': return 'Unknown provider'
    case null: return '—'
  }
}

export function decodeWhoami(raw: unknown): WhoamiInfo {
  if (!isRecord(raw) || !isRecord(raw.principal)) {
    throw new Error('Invalid whoami payload: missing principal')
  }
  const id = nonEmptyString(raw.principal.id)
  const roleRaw = nonEmptyString(raw.role)
  if (!id || !roleRaw || raw.principal.kind !== 'human') {
    throw new Error('Invalid whoami payload: expected human principal')
  }
  const normalized = roleRaw.trim().toLowerCase()
  const role: AccountWhoRole = normalized === 'admin'
    ? 'admin'
    : normalized === 'worker'
      ? 'worker'
      : normalized === 'player'
        ? 'player'
        : 'unrecognised'
  return { id, role, identityProvider: decodeIdentityProviderName(raw.identity_provider) }
}

export function fetchWhoami(fetchImpl?: typeof fetch, signal?: AbortSignal): Promise<Result<WhoamiInfo, ApiError>> {
  return apiGet<WhoamiInfo>('/api/v1/auth/whoami', { fetchImpl, signal, decode: decodeWhoami })
}

// ── Personal Access Tokens (PATs) ───────────────────────────────────────

export type PatReach = 'all' | readonly string[]

export interface PatScope {
  readonly runtimes: PatReach
  readonly channels: PatReach
  readonly effects: PatReach
}

export type PatUsePreset = 'read_only' | 'mcp'

export type PatStatus = 'open' | 'expired' | 'revoked' | 'unknown' | 'revocation_pending' | 'unrecognised'

export interface PatRecord {
  readonly id: string
  /** `null` for a token from before tokens had names. */
  readonly name: string | null
  readonly scope: PatScope
  readonly issuedAtMs: number
  readonly expiresAtMs: number | null
  readonly status: PatStatus
  readonly lastUse: CredentialUse | null
}

export interface PatsList {
  readonly recordedSinceMs: number | null
  readonly pats: readonly PatRecord[]
}

export interface IssuedPat {
  readonly id: string
  readonly token: string
}

const KNOWN_PAT_STATUSES: ReadonlySet<string> = new Set(['open', 'expired', 'revoked', 'unknown', 'revocation_pending'])

export function scopeForPatPreset(use: PatUsePreset): PatScope {
  if (use === 'read_only') {
    return { runtimes: 'all', channels: ['direct'], effects: ['read_state'] }
  }
  return {
    runtimes: 'all',
    channels: ['direct'],
    effects: ['invoke_model', 'manage_own_keeper', 'manage_own_provider', 'read_state', 'use_tool'],
  }
}

function decodeReach(raw: unknown): PatReach {
  if (raw === 'all') return 'all'
  if (!Array.isArray(raw)) throw new Error('Invalid scope reach')
  const items: string[] = []
  for (const entry of raw) {
    const label = nonEmptyString(entry)
    if (!label) throw new Error('Invalid scope label')
    items.push(label)
  }
  return items
}

export function decodePat(row: Record<string, unknown>): PatRecord {
  if (!isRecord(row.scope)) throw new Error('Invalid PAT row')
  const id = nonEmptyString(row.pat_id)
  const name = row.name === null ? null : nonEmptyString(row.name)
  const issuedAtMs = safeTimestampMs(row.issued_at_ms)
  // Whoever makes a token picks its end, and the server takes one later than any Date. It reads as the last Date there
  // is: refusing it would let one token hide everybody's from the Admin.
  const expiresAtMs = typeof row.expires_at_ms === 'number'
    ? safeTimestampMs(Math.min(row.expires_at_ms, MAX_DATE_MS))
    : null
  if (
    !id
    || (row.name !== null && name === null)
    || issuedAtMs === null
    || (row.expires_at_ms !== null && expiresAtMs === null)
  ) {
    throw new Error('Invalid PAT metadata')
  }
  const statusRaw = typeof row.status === 'string' ? row.status : ''
  const status: PatStatus = KNOWN_PAT_STATUSES.has(statusRaw)
    ? (statusRaw as PatStatus)
    : 'unrecognised'
  return {
    id,
    name,
    scope: {
      runtimes: decodeReach(row.scope.runtimes),
      channels: decodeReach(row.scope.channels),
      effects: decodeReach(row.scope.allowed_effects),
    },
    issuedAtMs,
    expiresAtMs,
    status,
    lastUse: decodeLastUse(row),
  }
}

export function decodePatsList(raw: unknown): PatsList {
  if (!isRecord(raw)) throw new Error('Invalid PAT list payload')
  return { recordedSinceMs: decodeRecordedSince(raw), pats: decodeRows(raw.pats, 'PAT', decodePat) }
}

export function decodeIssuedPat(raw: unknown): IssuedPat {
  if (!isRecord(raw)) throw new Error('Invalid issued PAT payload')
  const id = nonEmptyString(raw.pat_id)
  const token = nonEmptyString(raw.token)
  if (!isAuthzId(id) || !token || /\s/.test(token) || Object.keys(raw).length !== 2) throw new Error('Invalid issued PAT payload')
  return { id, token }
}

/** A follow-up after a lost write must not share a GET that started
 * before it. Disabling the browser cache alone still shares that read. */
export function readAccountList<T>(
  path: string,
  read: (raw: unknown) => T,
  options: { fetchImpl?: typeof fetch; signal?: AbortSignal },
): Promise<Result<T, ApiError>> {
  return apiReadOnce<T>({ method: 'GET', path, cache: 'no-store' }, {
    ...options,
    timeoutMs: DEFAULT_GET_TIMEOUT_MS,
    decode(raw, status) {
      if (status !== 200 || !isRecord(raw) || 'error' in raw) throw new Error('계정 목록을 확인하지 못했습니다.')
      return read(raw)
    },
  })
}

export function listPats(fetchImpl?: typeof fetch, signal?: AbortSignal): Promise<Result<PatsList, ApiError>> {
  return readAccountList('/api/v1/auth/pats', decodePatsList, { fetchImpl, signal })
}

/** The server reads exactly these members in this order. A name has no white space at either end. */
export function issuePat(
  name: string,
  use: PatUsePreset,
  expiresAtMs: number | null,
  fetchImpl?: typeof fetch,
): Promise<Result<IssuedPat, ApiError>> {
  const scope = scopeForPatPreset(use)
  return apiMutate<IssuedPat>(
    'POST',
    '/api/v1/auth/pats',
    {
      name,
      scope: {
        runtimes: scope.runtimes,
        channels: scope.channels,
        allowed_effects: scope.effects,
      },
      expires_at_ms: expiresAtMs,
    },
    {
      fetchImpl,
      decode(raw, status) {
        if (status !== 200) throw new Error('개인 액세스 토큰 발급 결과를 확인하지 못했습니다.')
        return decodeIssuedPat(raw)
      },
    },
  )
}

export function decodeNoContent(raw: unknown, status: number): null {
  if (status !== 204 || raw !== null) throw new Error('계정 변경 결과를 확인하지 못했습니다.')
  return null
}

export function revokePat(id: string, fetchImpl?: typeof fetch): Promise<Result<null, ApiError>> {
  return apiMutate<null>('DELETE', `/api/v1/auth/pats/${encodeURIComponent(id)}`, undefined, {
    fetchImpl, decode: decodeNoContent,
  })
}

// ── External Identity (Shared by Members & Allowlist) ───────────────────

export type ExternalIdentity =
  | { readonly provider: 'github'; readonly userId: number }
  | { readonly provider: 'google'; readonly sub: string }
  | { readonly provider: 'local_operator' }
  | { readonly provider: 'unrecognised' }

export type RegistrableIdentity = Exclude<
  ExternalIdentity,
  { readonly provider: 'unrecognised' | 'local_operator' }
>

export const GOOGLE_SUB_RE = /^[!-~]{1,255}$/

export function decodeExternalIdentity(raw: unknown): ExternalIdentity {
  if (!isRecord(raw)) throw new Error('Invalid identity object')
  const provider = nonEmptyString(raw.provider)
  if (!provider) throw new Error('Identity missing provider')
  if (provider === 'github') {
    if (typeof raw.user_id !== 'number' || !Number.isSafeInteger(raw.user_id) || raw.user_id <= 0) {
      throw new Error('Invalid GitHub user_id')
    }
    return { provider: 'github', userId: raw.user_id }
  }
  if (provider === 'google') {
    const sub = nonEmptyString(raw.sub)
    if (!sub || !GOOGLE_SUB_RE.test(sub)) throw new Error('Invalid Google sub')
    return { provider: 'google', sub }
  }
  if (provider === 'local_operator') {
    if (Object.keys(raw).length !== 1) throw new Error('Invalid local_operator identity')
    return { provider: 'local_operator' }
  }
  return { provider: 'unrecognised' }
}

export function formatIdentity(identity: ExternalIdentity): string {
  switch (identity.provider) {
    case 'github': return `GitHub #${identity.userId}`
    case 'google': return `Google (${identity.sub})`
    case 'local_operator':
    case 'unrecognised': return formatIdentityProviderName(identity.provider)
  }
}

// ── Members & Stack A Lifecycle Mutations (Admin-only) ──────────────────

export type MemberRole = 'admin' | 'member' | 'player' | 'unrecognised'
export type MemberStatus = 'active' | 'disabled' | 'unrecognised'

/** A change that takes something away and did not reach the record. While one is held, the person does not act.
 *  `policy_revoke` is the attachment of a permission set. */
export type HeldChange = 'revoke' | 'disable' | 'delete' | 'policy_revoke' | 'unrecognised'

/**
 * Strict closed-sum cause for `POST /api/v1/auth/members/:id/revoke-admin`
 * matching `lib/auth/login_member_routes.mli` (`Authz_admin_event.Revoked`).
 */
export type RevokeAdminCause = 'security_incident' | 'operational'

export const REVOKE_ADMIN_CAUSES: readonly RevokeAdminCause[] = [
  'security_incident',
  'operational',
]

export interface MemberRecord {
  readonly userId: string
  readonly identity: ExternalIdentity
  readonly role: MemberRole
  readonly status: MemberStatus
  readonly held: readonly HeldChange[]
  readonly joinedAtMs: number
  readonly joinedThrough: ChangeThrough
  /** Who made the invitation or the allowlist entry the person came in with; `null` is the local operator. */
  readonly letInBy: string | null
  /** The newest use the server knows of a session or a token of the person. `null` when it knows none, which is not
   *  the same as never: it forgets the use of a session that ended. */
  readonly lastUsedAtMs: number | null
}

export interface MembersList {
  readonly recordedSinceMs: number | null
  readonly members: readonly MemberRecord[]
}

const KNOWN_HELD: ReadonlySet<string> = new Set(['revoke', 'disable', 'delete', 'policy_revoke'])

/** The role label of `Authz_invite_event.role_label`: admin, member or player. */
export function decodeMemberRole(raw: unknown): MemberRole {
  return raw === 'admin' || raw === 'member' || raw === 'player' ? raw : 'unrecognised'
}

export function decodeMemberStatus(raw: unknown): MemberStatus {
  return raw === 'active' || raw === 'disabled' ? raw : 'unrecognised'
}

export function decodeHeld(raw: readonly unknown[]): HeldChange[] {
  return raw.map((h) => (typeof h === 'string' && KNOWN_HELD.has(h) ? (h as HeldChange) : 'unrecognised'))
}

function decodeJoinedThrough(raw: unknown): ChangeThrough {
  if (!isRecord(raw)) throw new Error('Invalid member joined_through')
  switch (raw.kind) {
    case 'invitation': return { kind: 'invite', id: changeString(raw, 'invite_id', 'joined_through') }
    case 'allowlist': return { kind: 'registration', id: changeString(raw, 'registration_id', 'joined_through') }
    default: return { kind: 'unrecognised' }
  }
}

export function decodeMembersList(raw: unknown): MembersList {
  if (!isRecord(raw) || !Array.isArray(raw.members)) {
    throw new Error('Invalid members payload')
  }
  const seen = new Set<string>()
  const out: MemberRecord[] = []
  for (const row of raw.members) {
    if (!isRecord(row) || !Array.isArray(row.held)) throw new Error('Invalid member row')
    const userId = nonEmptyString(row.user_id)
    if (!userId) throw new Error('Member missing user_id')
    if (seen.has(userId)) throw new Error(`Duplicate member user_id: ${userId}`)
    seen.add(userId)
    const role = decodeMemberRole(row.role)
    const status = decodeMemberStatus(row.status)
    const held = decodeHeld(row.held)
    const joinedAtMs = safeTimestampMs(row.joined_at_ms)
    const letInBy = row.let_in_by === null ? null : nonEmptyString(row.let_in_by)
    const lastUsedAtMs = row.last_used_at_ms === null ? null : safeTimestampMs(row.last_used_at_ms)
    if (
      joinedAtMs === null
      || (row.let_in_by !== null && letInBy === null)
      || (row.last_used_at_ms !== null && lastUsedAtMs === null)
    ) {
      throw new Error('Invalid member metadata')
    }
    out.push({
      userId,
      identity: decodeExternalIdentity(row.identity),
      role,
      status,
      held,
      joinedAtMs,
      joinedThrough: decodeJoinedThrough(row.joined_through),
      letInBy,
      lastUsedAtMs,
    })
  }
  return { recordedSinceMs: decodeRecordedSince(raw), members: out }
}

export function listMembers(fetchImpl?: typeof fetch, signal?: AbortSignal): Promise<Result<MembersList, ApiError>> {
  return readAccountList('/api/v1/auth/members', decodeMembersList, { fetchImpl, signal })
}

// These routes return only the affected user and the committed change.
function memberReceipt<const T extends Readonly<Record<string, string>>>(expected: T) {
  const fields = Object.entries(expected)
  const matches = (raw: unknown): raw is T => isRecord(raw)
    && Object.keys(raw).length === fields.length && fields.every(([name, value]) => raw[name] === value)
  return (raw: unknown, status: number): T => {
    if (status !== 200 || !matches(raw)) throw new Error('구성원 변경 결과를 확인할 수 없습니다.')
    return raw
  }
}

export function disableMember(
  userId: string,
  fetchImpl?: typeof fetch,
): Promise<Result<{ readonly user_id: string; readonly status: string }, ApiError>> {
  return apiMutate('POST', `/api/v1/auth/members/${encodeURIComponent(userId)}/disable`, undefined, {
    fetchImpl, decode: memberReceipt({ user_id: userId, status: 'disabled' }),
  })
}

export function enableMember(
  userId: string,
  fetchImpl?: typeof fetch,
): Promise<Result<{ readonly user_id: string; readonly status: string }, ApiError>> {
  return apiMutate('POST', `/api/v1/auth/members/${encodeURIComponent(userId)}/enable`, undefined, {
    fetchImpl, decode: memberReceipt({ user_id: userId, status: 'active' }),
  })
}

/** `POST /api/v1/auth/members/:id/grant-admin`: an Admin gives a Member the
    Admin assignment. The route reads no body (lib/auth/login_member_routes.mli). */
export function grantAdminMember(
  userId: string,
  fetchImpl?: typeof fetch,
): Promise<Result<{ readonly user_id: string; readonly role: string }, ApiError>> {
  return apiMutate('POST', `/api/v1/auth/members/${encodeURIComponent(userId)}/grant-admin`, undefined, {
    fetchImpl, decode: memberReceipt({ user_id: userId, role: 'admin' }),
  })
}

export function revokeAdminMember(
  userId: string,
  cause: RevokeAdminCause,
  fetchImpl?: typeof fetch,
): Promise<Result<{ readonly user_id: string; readonly role: string; readonly cause: RevokeAdminCause }, ApiError>> {
  if (cause !== 'security_incident' && cause !== 'operational') {
    throw new Error(`Invalid revoke-admin cause: ${String(cause)}`)
  }
  return apiMutate(
    'POST',
    `/api/v1/auth/members/${encodeURIComponent(userId)}/revoke-admin`,
    { cause },
    { fetchImpl, decode: memberReceipt({ user_id: userId, role: 'member', cause }) },
  )
}

export function deleteMember(userId: string, fetchImpl?: typeof fetch): Promise<Result<null, ApiError>> {
  return apiMutate<null>('DELETE', `/api/v1/auth/members/${encodeURIComponent(userId)}`, undefined, {
    fetchImpl, decode: decodeNoContent,
  })
}

// ── The set somebody comes in with (Invites & Allowlist) ────────────────

/** The permission set an invitation or an allowlist entry puts on the person it lets in. */
export interface EntryPermissionSet {
  readonly id: string
  /** `null` when the set was deleted since. */
  readonly name: string | null
}

function decodeEntryPermissionSet(raw: unknown): EntryPermissionSet | null {
  if (raw === null) return null
  if (!isRecord(raw)) throw new Error('Invalid entry permission_set')
  const id = nonEmptyString(raw.permission_set_id)
  const name = raw.name === null ? null : nonEmptyString(raw.name)
  if (!isAuthzId(id) || (raw.name !== null && name === null)) throw new Error('Invalid entry permission_set')
  return { id, name }
}

// ── Invites (Admin-only) ────────────────────────────────────────────────

/** What the form can give. The server also takes `player`, for a guest of the play room. */
export type InviteRole = 'member' | 'admin'

/** What an invitation gives. Only a Member can come in narrowed by a permission set. */
export type InviteGift =
  | { readonly role: 'admin' }
  | { readonly role: 'member'; readonly permissionSetId: string | null }

export type InviteIssuer =
  | { readonly kind: 'local_operator' }
  | { readonly kind: 'admin'; readonly userId: string }

export type InviteStatus =
  | { readonly kind: 'open' }
  | { readonly kind: 'expired' }
  | { readonly kind: 'revocation_pending' }
  | { readonly kind: 'issuer_ended' }
  | { readonly kind: 'revoked' }
  | { readonly kind: 'consumed'; readonly joined: string }
  | { readonly kind: 'unrecognised' }

export interface InviteRecord {
  readonly id: string
  readonly role: MemberRole
  readonly permissionSet: EntryPermissionSet | null
  readonly issuer: InviteIssuer
  readonly expiresAtMs: number
  readonly status: InviteStatus
}

export interface IssuedInvite {
  readonly id: string
  readonly role: MemberRole
  readonly expiresAtMs: number
  readonly link: string
}

export function decodeInvitesList(raw: unknown): readonly InviteRecord[] {
  if (!isRecord(raw) || !Array.isArray(raw.invites)) throw new Error('Invalid invites payload')
  return decodeRows(raw.invites, 'invite', (row): InviteRecord => {
    if (!isRecord(row.issuer)) throw new Error('Invalid invite row')
    const id = nonEmptyString(row.invite_id)
    const role = decodeMemberRole(row.role)
    const expiresAtMs = safeTimestampMs(row.expires_at_ms)
    if (!isAuthzId(id) || expiresAtMs === null) throw new Error('Invalid invite metadata')

    let issuer: InviteIssuer
    if (row.issuer.kind === 'local_operator') {
      issuer = { kind: 'local_operator' }
    } else if (row.issuer.kind === 'admin' && nonEmptyString(row.issuer.user_id)) {
      issuer = { kind: 'admin', userId: String(row.issuer.user_id) }
    } else {
      throw new Error('Invalid invite issuer')
    }

    let status: InviteStatus
    switch (row.status) {
      case 'consumed': {
        const joined = nonEmptyString(row.user_id)
        if (!joined) throw new Error('Consumed invite missing user_id')
        status = { kind: 'consumed', joined }
        break
      }
      case 'open':
      case 'expired':
      case 'revocation_pending':
      case 'issuer_ended':
      case 'revoked':
        status = { kind: row.status }
        break
      default:
        status = { kind: 'unrecognised' }
    }

    return { id, role, permissionSet: decodeEntryPermissionSet(row.permission_set), issuer, expiresAtMs, status }
  })
}

export function decodeIssuedInvite(raw: unknown): IssuedInvite {
  if (!isRecord(raw)) throw new Error('Invalid issued invite')
  const id = nonEmptyString(raw.invite_id)
  const expiresAtMs = safeTimestampMs(raw.expires_at_ms)
  const link = nonEmptyString(raw.link)
  // Login_invite_routes gives us a local path and an opaque token in
  // the fragment. Do not resolve an arbitrary URL against this origin.
  if (Object.keys(raw).length !== 4 || !isAuthzId(id) || expiresAtMs === null || !link
    || !/^\/accounts\/invite#[A-Za-z0-9_-]+$/.test(link)) throw new Error('Issued invite incomplete')
  return { id, role: decodeMemberRole(raw.role), expiresAtMs, link }
}

export function listInvites(fetchImpl?: typeof fetch, signal?: AbortSignal): Promise<Result<readonly InviteRecord[], ApiError>> {
  return readAccountList('/api/v1/auth/invites', decodeInvitesList, { fetchImpl, signal })
}

export function issueInvite(gift: InviteGift, requestId: string, fetchImpl?: typeof fetch): Promise<Result<IssuedInvite, ApiError>> {
  const body = gift.role === 'member' && gift.permissionSetId !== null
    ? { role: gift.role, permission_set_id: gift.permissionSetId }
    : { role: gift.role }
  return apiMutate<IssuedInvite>('POST', '/api/v1/auth/invites', { ...body, request_id: requestId }, {
    fetchImpl, timeoutMs: DEFAULT_POST_TIMEOUT_MS,
    decode(raw, status) {
      const issued = decodeIssuedInvite(raw)
      if (status !== 200 || issued.role !== gift.role || issued.id !== requestId) throw new Error('요청한 역할의 초대를 확인하지 못했습니다.')
      return issued
    },
  })
}

export function revokeInvite(id: string, fetchImpl?: typeof fetch): Promise<Result<null, ApiError>> {
  return apiMutate<null>('DELETE', `/api/v1/auth/invites/${encodeURIComponent(id)}`, undefined, {
    fetchImpl, timeoutMs: DEFAULT_POST_TIMEOUT_MS, decode: decodeNoContent,
  })
}

// ── Allowlist (Admin-only) ──────────────────────────────────────────────

export type AllowlistStatus =
  | { readonly kind: 'open' }
  | { readonly kind: 'removal_pending' }
  | { readonly kind: 'removed' }
  | { readonly kind: 'consumed'; readonly joined: string }
  | { readonly kind: 'unrecognised' }

export interface AllowlistEntry {
  readonly id: string
  readonly identity: ExternalIdentity
  readonly permissionSet: EntryPermissionSet | null
  readonly registrar: string
  readonly status: AllowlistStatus
}

export interface RegisteredAllowlist {
  readonly id: string
  readonly previouslyDeleted: boolean
}

export function decodeAllowlist(raw: unknown): readonly AllowlistEntry[] {
  if (!isRecord(raw) || !Array.isArray(raw.registrations)) {
    throw new Error('Invalid allowlist payload')
  }
  return decodeRows(raw.registrations, 'allowlist', (row): AllowlistEntry => {
    const id = nonEmptyString(row.registration_id)
    const registrar = nonEmptyString(row.registrar)
    if (!isAuthzId(id) || !isAuthzId(registrar)) throw new Error('Allowlist row missing fields')

    let status: AllowlistStatus
    switch (row.status) {
      case 'consumed': {
        const joined = nonEmptyString(row.user_id)
        if (!joined) throw new Error('Consumed allowlist entry missing user_id')
        status = { kind: 'consumed', joined }
        break
      }
      case 'open':
      case 'removal_pending':
      case 'removed':
        status = { kind: row.status }
        break
      default:
        status = { kind: 'unrecognised' }
    }

    return {
      id,
      identity: decodeExternalIdentity(row.identity),
      permissionSet: decodeEntryPermissionSet(row.permission_set),
      registrar,
      status,
    }
  })
}

export function decodeRegisteredAllowlist(raw: unknown): RegisteredAllowlist {
  if (!isRecord(raw)) throw new Error('Invalid allowlist registration response')
  const id = nonEmptyString(raw.registration_id)
  if (!isAuthzId(id) || Object.keys(raw).length !== 2 || typeof raw.previously_deleted !== 'boolean') {
    throw new Error('Allowlist registration missing fields')
  }
  return { id, previouslyDeleted: raw.previously_deleted }
}

export function listAllowlist(fetchImpl?: typeof fetch, signal?: AbortSignal): Promise<Result<readonly AllowlistEntry[], ApiError>> {
  return readAccountList('/api/v1/auth/allowlist', decodeAllowlist, { fetchImpl, signal })
}

/** The server reads the members of the identity and then, when the person comes in narrowed, `permission_set_id`. */
export function registerAllowlist(
  identity: RegistrableIdentity,
  permissionSetId: string | null,
  fetchImpl?: typeof fetch,
): Promise<Result<RegisteredAllowlist, ApiError>> {
  let body: { provider: 'github'; user_id: number } | { provider: 'google'; sub: string }
  if (identity.provider === 'github') {
    body = { provider: 'github', user_id: identity.userId }
  } else if (identity.provider === 'google') {
    body = { provider: 'google', sub: identity.sub }
  } else {
    throw new Error(`Unsupported allowlist provider: ${String((identity as { provider?: unknown }).provider)}`)
  }
  return apiMutate<RegisteredAllowlist>(
    'POST',
    '/api/v1/auth/allowlist',
    permissionSetId === null ? body : { ...body, permission_set_id: permissionSetId },
    {
      fetchImpl, timeoutMs: DEFAULT_POST_TIMEOUT_MS,
      decode(raw, status) {
        if (status !== 200) throw new Error('허용 목록 등록 결과를 확인하지 못했습니다.')
        return decodeRegisteredAllowlist(raw)
      },
    },
  )
}

export function removeAllowlist(id: string, fetchImpl?: typeof fetch): Promise<Result<null, ApiError>> {
  return apiMutate<null>('DELETE', `/api/v1/auth/allowlist/${encodeURIComponent(id)}`, undefined, {
    fetchImpl, timeoutMs: DEFAULT_POST_TIMEOUT_MS, decode: decodeNoContent,
  })
}

// ── Permission Sets & Member Attachments (Admin-only, RFC #57350 L2/L6) ─

export { SAFE_AUTHZ_ID_RE } from './authz-id'

/** The server checks the same permissions as the World query and model
 * request. A set name, its raw permission list or a Slack guest code
 * cannot stand in for that decision. */
export type WorldDecision = 'allowed' | 'outside_role' | 'outside_permission_set' | 'not_acting' | 'unrecognised'
export interface WorldAccess {
  readonly readMemory: WorldDecision
  readonly askObserver: WorldDecision
}

function worldDecision(value: unknown): WorldDecision {
  switch (value) {
    case 'allowed': case 'outside_role': case 'outside_permission_set': case 'not_acting': return value
    default: return 'unrecognised'
  }
}

export function decodeWorldAccess(value: unknown): WorldAccess | null {
  return isRecord(value)
    ? { readMemory: worldDecision(value.read_memory), askObserver: worldDecision(value.ask_observer) }
    : null
}

export interface PermissionSetScope {
  readonly runtimes: PatReach
  readonly allowedEffects: PatReach
}

export interface PermissionSetRecord {
  readonly id: string
  readonly name: string
  readonly worldAccess: WorldAccess | null
  readonly permissions: readonly string[]
  readonly scope: PermissionSetScope
  readonly holders: readonly string[]
  /** How many invitations and allowlist entries can still let somebody in with the set. They keep it from being
   *  deleted, as its holders do. */
  readonly openInvitations: number
  readonly openRegistrations: number
  readonly createdAtMs: number
  readonly revisedAtMs: number
  /** The last change of the set did not reach the record. The set keeps no permission until it is saved again. */
  readonly revocationPending: boolean
}

/** `GET /api/v1/auth/permission-sets`: the sets, and the names a set can be made of. */
export interface PermissionSetList {
  readonly sets: readonly PermissionSetRecord[]
  readonly worldAccess: Readonly<Record<InviteRole, WorldAccess | null>>
  /** Every permission the Member role holds. */
  readonly memberPermissions: readonly string[]
  readonly readOnly: { readonly permission: string; readonly effect: string } | null
  /** Every effect a scope can name. */
  readonly effects: readonly string[]
}

export interface PermissionSetDraft {
  readonly name: string
  readonly permissions: readonly string[]
  readonly runtimes: PatReach
  readonly allowedEffects: PatReach
}

export interface PermissionSetWirePayload {
  readonly name: string
  readonly permissions: readonly string[]
  readonly scope: {
    readonly runtimes: PatReach
    readonly allowed_effects: PatReach
  }
}

function hasAsciiControlChar(text: string): boolean {
  for (let i = 0; i < text.length; i += 1) {
    const code = text.charCodeAt(i)
    if (code < 0x20 || code === 0x7f) return true
  }
  return false
}

function sortUniqueAscii(items: readonly string[]): readonly string[] {
  return [...new Set(items)].sort((a, b) => (a < b ? -1 : a > b ? 1 : 0))
}

/**
 * Validates and canonicalizes a draft into the exact key order expected by
 * `lib/auth/login_permission_set_routes.mli`:
 * `{"name": ..., "permissions": [...], "scope": {"runtimes": ..., "allowed_effects": ...}}`.
 * Per RFC §8 Q4, `channels` is never emitted. The server orders the permissions
 * and refuses a permission or effect it does not know.
 */
export function serializePermissionSetDraft(draft: PermissionSetDraft): PermissionSetWirePayload {
  const name = draft.name.trim()
  if (name.length === 0) throw new Error('권한 묶음 이름을 입력해 주세요.')
  if (hasAsciiControlChar(name)) throw new Error('권한 묶음 이름에는 제어 문자를 넣을 수 없습니다.')

  let runtimes: PatReach
  if (draft.runtimes === 'all') {
    runtimes = 'all'
  } else {
    const cleaned = draft.runtimes.map((item) => item.trim()).filter((item) => item.length > 0)
    for (const id of cleaned) {
      if (!isAuthzId(id)) {
        throw new Error(`유효하지 않은 모델 ID입니다: ${id}`)
      }
    }
    runtimes = sortUniqueAscii(cleaned)
  }

  return {
    name,
    permissions: [...new Set(draft.permissions)],
    scope: {
      runtimes,
      allowed_effects: draft.allowedEffects === 'all' ? 'all' : sortUniqueAscii(draft.allowedEffects),
    },
  }
}

function decodeStringList(raw: unknown, what: string): readonly string[] {
  if (!Array.isArray(raw)) throw new Error(`Invalid permission set ${what}`)
  const unique = new Set<string>()
  for (const item of raw) {
    const text = nonEmptyString(item)
    if (!text || unique.has(text)) throw new Error(`Invalid permission set ${what} entry`)
    unique.add(text)
  }
  return [...unique]
}

export function decodePermissionSetsList(raw: unknown): PermissionSetList {
  if (!isRecord(raw) || !Array.isArray(raw.permission_sets)) {
    throw new Error('Invalid permission sets payload')
  }
  const seen = new Set<string>()
  const out: PermissionSetRecord[] = []
  for (const row of raw.permission_sets) {
    if (!isRecord(row) || !isRecord(row.scope)) {
      throw new Error('Invalid permission set row')
    }
    if ('channels' in row.scope) {
      throw new Error('Unexpected channels field in permission set scope')
    }
    const id = nonEmptyString(row.permission_set_id)
    const name = nonEmptyString(row.name)
    const openInvitations = asCount(row.open_invitations)
    const openRegistrations = asCount(row.open_registrations)
    const createdAtMs = safeTimestampMs(row.created_at_ms)
    const revisedAtMs = safeTimestampMs(row.revised_at_ms)
    if (
      !isAuthzId(id)
      || !name
      || openInvitations === null
      || openRegistrations === null
      || createdAtMs === null
      || revisedAtMs === null
      || typeof row.revocation_pending !== 'boolean'
    ) {
      throw new Error('Invalid permission set metadata')
    }
    if (seen.has(id)) throw new Error(`Duplicate permission_set_id: ${id}`)
    seen.add(id)
    out.push({
      id,
      name,
      worldAccess: decodeWorldAccess(row.world_access),
      permissions: decodeStringList(row.permissions, 'permissions'),
      scope: {
        runtimes: row.scope.runtimes === 'all' ? 'all' : decodeStringList(row.scope.runtimes, 'runtimes'),
        allowedEffects: row.scope.allowed_effects === 'all' ? 'all' : decodeStringList(row.scope.allowed_effects, 'effects'),
      },
      holders: decodeStringList(row.holders, 'holders'),
      openInvitations,
      openRegistrations,
      createdAtMs,
      revisedAtMs,
      revocationPending: row.revocation_pending,
    })
  }
  const memberPermissions = decodeStringList(raw.member_permissions, 'member_permissions')
  const effects = decodeStringList(raw.effects, 'effects')
  const preset = isRecord(raw.read_only) ? raw.read_only : null
  const permission = nonEmptyString(preset?.permission)
  const effect = nonEmptyString(preset?.effect)
  const previews = isRecord(raw.world_access) ? raw.world_access : null
  return {
    sets: out,
    worldAccess: { member: decodeWorldAccess(previews?.member), admin: decodeWorldAccess(previews?.admin) },
    memberPermissions,
    effects,
    readOnly: preset && Object.keys(preset).length === 2 && permission && effect
      && memberPermissions.includes(permission) && effects.includes(effect) ? { permission, effect } : null,
  }
}

export function decodeCreatedPermissionSet(raw: unknown): string {
  if (!isRecord(raw)) throw new Error('Invalid created permission set payload')
  const id = nonEmptyString(raw.permission_set_id)
  if (!isAuthzId(id) || Object.keys(raw).length !== 1) throw new Error('Created permission set missing permission_set_id')
  return id
}

export function listPermissionSets(
  fetchImpl?: typeof fetch,
  signal?: AbortSignal,
): Promise<Result<PermissionSetList, ApiError>> {
  return readAccountList('/api/v1/auth/permission-sets', decodePermissionSetsList, { fetchImpl, signal })
}

export function createPermissionSet(
  draft: PermissionSetDraft,
  fetchImpl?: typeof fetch,
): Promise<Result<string, ApiError>> {
  return apiMutate<string>(
    'POST',
    '/api/v1/auth/permission-sets',
    serializePermissionSetDraft(draft),
    {
      fetchImpl,
      decode(raw, status) {
        if (status !== 200) throw new Error('권한 묶음 생성 결과를 확인하지 못했습니다.')
        return decodeCreatedPermissionSet(raw)
      },
    },
  )
}

export async function revisePermissionSet(
  id: string,
  draft: PermissionSetDraft,
  fetchImpl?: typeof fetch,
): Promise<Result<null, ApiError>> {
  const res = await apiMutate<null>(
    'PUT',
    `/api/v1/auth/permission-sets/${encodeURIComponent(id)}`,
    serializePermissionSetDraft(draft),
    { fetchImpl, decode: decodeNoContent },
  )
  if (res.ok) bumpPermissionRevision()
  return res
}

export async function deletePermissionSet(
  id: string,
  fetchImpl?: typeof fetch,
): Promise<Result<null, ApiError>> {
  const res = await apiMutate<null>(
    'DELETE',
    `/api/v1/auth/permission-sets/${encodeURIComponent(id)}`,
    undefined,
    { fetchImpl, decode: decodeNoContent },
  )
  if (res.ok) bumpPermissionRevision()
  return res
}

export async function attachMemberPermissionSet(
  userId: string,
  permissionSetId: string,
  fetchImpl?: typeof fetch,
): Promise<Result<null, ApiError>> {
  const res = await apiMutate<null>(
    'POST',
    `/api/v1/auth/members/${encodeURIComponent(userId)}/permission-set`,
    { permission_set_id: permissionSetId },
    { fetchImpl, decode: decodeNoContent },
  )
  if (res.ok) bumpPermissionRevision()
  return res
}

export async function detachMemberPermissionSet(
  userId: string,
  fetchImpl?: typeof fetch,
): Promise<Result<null, ApiError>> {
  const res = await apiMutate<null>(
    'DELETE',
    `/api/v1/auth/members/${encodeURIComponent(userId)}/permission-set`,
    undefined,
    { fetchImpl, decode: decodeNoContent },
  )
  if (res.ok) bumpPermissionRevision()
  return res
}

// ── Access changes (Admin-only, lib/auth/login_change_routes.mli) ───────

/** Who made a change. A person who just joined is the author of their own admission, so a human author is not an Admin. */
export type ChangeAuthor =
  | { readonly kind: 'human'; readonly userId: string }
  | { readonly kind: 'service'; readonly serviceId: string }
  | { readonly kind: 'local_operator' }
  | { readonly kind: 'system_cron' }
  | { readonly kind: 'system_maintenance' }
  | { readonly kind: 'unrecognised' }

/** The subjects that are named by one id (`Authz_records.Subject.t`). */
const PLAIN_SUBJECT_KINDS = [
  'grant',
  'credential',
  'human',
  'service',
  'runtime',
  'session',
  'pat',
  'service_credential',
  'player_credential',
  'invite',
  'registration',
  'policy',
] as const

export type PlainSubjectKind = (typeof PLAIN_SUBJECT_KINDS)[number]

export type ChangeSubject =
  | { readonly kind: PlainSubjectKind; readonly id: string }
  | { readonly kind: 'keeper_conversation'; readonly owner: string; readonly id: string }
  | { readonly kind: 'unrecognised' }

export type ChangeMode = 'fresh_bootstrap' | 'off' | 'reactivate' | 'unrecognised'

/** The cause of taking an Admin down, as `revoke-admin` sends it, or a cause this dashboard does not know. */
export type ChangeCause = RevokeAdminCause | 'unrecognised'

/** How a person joined: through an invite, through an allowlist registration, or a way this dashboard does not know. */
export type ChangeThrough =
  | { readonly kind: 'invite'; readonly id: string }
  | { readonly kind: 'registration'; readonly id: string }
  | { readonly kind: 'unrecognised' }

export type AccessChange =
  | { readonly kind: 'mode_changed'; readonly mode: ChangeMode }
  | {
      readonly kind: 'invite_issued'
      readonly inviteId: string
      readonly role: MemberRole
      readonly expiresAtMs: number
      /** The set the invitation puts on the person it lets in. */
      readonly permissionSetId: string | null
    }
  | { readonly kind: 'invite_revoked'; readonly inviteId: string }
  | { readonly kind: 'person_joined'; readonly userId: string; readonly identity: ExternalIdentity; readonly through: ChangeThrough }
  | { readonly kind: 'admin_granted'; readonly userId: string }
  | { readonly kind: 'admin_revoked'; readonly userId: string; readonly cause: ChangeCause }
  | { readonly kind: 'person_disabled'; readonly userId: string }
  | { readonly kind: 'person_enabled'; readonly userId: string }
  | { readonly kind: 'person_deleted'; readonly userId: string; readonly identity: ExternalIdentity }
  | {
      readonly kind: 'allowlist_registered'
      readonly registrationId: string
      readonly identity: ExternalIdentity
      /** The set the entry puts on the person it lets in. */
      readonly permissionSetId: string | null
    }
  | { readonly kind: 'allowlist_removed'; readonly registrationId: string }
  | { readonly kind: 'permission_set_created'; readonly permissionSetId: string }
  | { readonly kind: 'permission_set_revised'; readonly permissionSetId: string }
  | { readonly kind: 'permission_set_deleted'; readonly permissionSetId: string }
  | { readonly kind: 'permission_set_attached'; readonly userId: string; readonly permissionSetId: string }
  | { readonly kind: 'permission_set_detached'; readonly userId: string }
  | { readonly kind: 'permission_revoked'; readonly subject: ChangeSubject }
  | { readonly kind: 'block_cancelled'; readonly subject: ChangeSubject }
  | { readonly kind: 'session_ended'; readonly sessionId: string; readonly userId: string }
  | { readonly kind: 'pat_revoked'; readonly patId: string; readonly userId: string }
  | { readonly kind: 'recovery_recorded' }
  | { readonly kind: 'unrecognised' }

export interface ChangeEntry {
  readonly seq: number
  readonly atMs: number
  readonly author: ChangeAuthor
  readonly change: AccessChange
}

/** The head of the chain the page was read at: its last `seq` and the first characters of its hash. */
export interface ChangesHead {
  readonly seq: number
  readonly hash: string
}

export interface ChangesPage {
  /** Newest first. */
  readonly changes: readonly ChangeEntry[]
  readonly head: ChangesHead
  /** The server's ring holds changes older than the last one of this page. */
  readonly more: boolean
  /** The ring let older changes go: they exist only in the server's authz.jsonl file. */
  readonly older: boolean
}

function changeString(row: Record<string, unknown>, field: string, kind: string): string {
  const value = nonEmptyString(row[field])
  if (value === null) throw new Error(`Invalid change ${kind}: missing ${field}`)
  return value
}

function decodeChangeAuthor(raw: unknown): ChangeAuthor {
  if (!isRecord(raw)) throw new Error('Invalid change author')
  const kind = nonEmptyString(raw.kind)
  if (kind === null) throw new Error('Change author missing kind')
  switch (kind) {
    case 'human': return { kind: 'human', userId: changeString(raw, 'user_id', 'author human') }
    case 'service': return { kind: 'service', serviceId: changeString(raw, 'service_id', 'author service') }
    case 'local_operator': return { kind: 'local_operator' }
    case 'system_cron': return { kind: 'system_cron' }
    case 'system_maintenance': return { kind: 'system_maintenance' }
    default: return { kind: 'unrecognised' }
  }
}

const PLAIN_SUBJECT_KIND_SET: ReadonlySet<string> = new Set(PLAIN_SUBJECT_KINDS)

function isPlainSubjectKind(kind: string): kind is PlainSubjectKind {
  return PLAIN_SUBJECT_KIND_SET.has(kind)
}

function decodeChangeSubject(raw: unknown): ChangeSubject {
  if (!isRecord(raw)) throw new Error('Invalid change subject')
  const kind = nonEmptyString(raw.kind)
  if (kind === null) throw new Error('Change subject missing kind')
  if (kind === 'keeper_conversation') {
    return {
      kind: 'keeper_conversation',
      owner: changeString(raw, 'owner', 'subject keeper_conversation'),
      id: changeString(raw, 'id', 'subject keeper_conversation'),
    }
  }
  if (isPlainSubjectKind(kind)) return { kind, id: changeString(raw, 'id', `subject ${kind}`) }
  return { kind: 'unrecognised' }
}

function decodeChangeMode(raw: unknown): ChangeMode {
  return raw === 'fresh_bootstrap' || raw === 'off' || raw === 'reactivate' ? raw : 'unrecognised'
}

function decodeChangeCause(raw: unknown): ChangeCause {
  return raw === 'security_incident' || raw === 'operational' ? raw : 'unrecognised'
}

function decodeChangeThrough(raw: unknown): ChangeThrough {
  if (!isRecord(raw)) throw new Error('Invalid change through')
  const kind = nonEmptyString(raw.kind)
  if (kind === null) throw new Error('Change through missing kind')
  switch (kind) {
    case 'invite': return { kind: 'invite', id: changeString(raw, 'id', 'through invite') }
    case 'registration': return { kind: 'registration', id: changeString(raw, 'id', 'through registration') }
    default: return { kind: 'unrecognised' }
  }
}

/** The set of an invitation or an allowlist entry. The server names it only when there is one. */
function decodeChangePermissionSet(raw: Record<string, unknown>, kind: string): string | null {
  return raw.permission_set_id === undefined ? null : changeString(raw, 'permission_set_id', kind)
}

function decodeAccessChange(raw: unknown): AccessChange {
  if (!isRecord(raw)) throw new Error('Invalid change object')
  const kind = nonEmptyString(raw.kind)
  if (kind === null) throw new Error('Change missing kind')
  switch (kind) {
    case 'mode_changed':
      return { kind: 'mode_changed', mode: decodeChangeMode(raw.mode) }
    case 'invite_issued': {
      const expiresAtMs = safeTimestampMs(raw.expires_at_ms)
      if (expiresAtMs === null) throw new Error('Invalid change invite_issued: expires_at_ms')
      return {
        kind: 'invite_issued',
        inviteId: changeString(raw, 'invite_id', kind),
        role: decodeMemberRole(raw.role),
        expiresAtMs,
        permissionSetId: decodeChangePermissionSet(raw, kind),
      }
    }
    case 'invite_revoked':
      return { kind: 'invite_revoked', inviteId: changeString(raw, 'invite_id', kind) }
    case 'person_joined':
      return {
        kind: 'person_joined',
        userId: changeString(raw, 'user_id', kind),
        identity: decodeExternalIdentity(raw.identity),
        through: decodeChangeThrough(raw.through),
      }
    case 'admin_granted':
      return { kind: 'admin_granted', userId: changeString(raw, 'user_id', kind) }
    case 'admin_revoked':
      return { kind: 'admin_revoked', userId: changeString(raw, 'user_id', kind), cause: decodeChangeCause(raw.cause) }
    case 'person_disabled':
      return { kind: 'person_disabled', userId: changeString(raw, 'user_id', kind) }
    case 'person_enabled':
      return { kind: 'person_enabled', userId: changeString(raw, 'user_id', kind) }
    case 'person_deleted':
      return {
        kind: 'person_deleted',
        userId: changeString(raw, 'user_id', kind),
        identity: decodeExternalIdentity(raw.identity),
      }
    case 'allowlist_registered':
      return {
        kind: 'allowlist_registered',
        registrationId: changeString(raw, 'registration_id', kind),
        identity: decodeExternalIdentity(raw.identity),
        permissionSetId: decodeChangePermissionSet(raw, kind),
      }
    case 'allowlist_removed':
      return { kind: 'allowlist_removed', registrationId: changeString(raw, 'registration_id', kind) }
    case 'permission_set_created':
      return { kind: 'permission_set_created', permissionSetId: changeString(raw, 'permission_set_id', kind) }
    case 'permission_set_revised':
      return { kind: 'permission_set_revised', permissionSetId: changeString(raw, 'permission_set_id', kind) }
    case 'permission_set_deleted':
      return { kind: 'permission_set_deleted', permissionSetId: changeString(raw, 'permission_set_id', kind) }
    case 'permission_set_attached':
      return {
        kind: 'permission_set_attached',
        userId: changeString(raw, 'user_id', kind),
        permissionSetId: changeString(raw, 'permission_set_id', kind),
      }
    case 'permission_set_detached':
      return { kind: 'permission_set_detached', userId: changeString(raw, 'user_id', kind) }
    case 'permission_revoked':
      return { kind: 'permission_revoked', subject: decodeChangeSubject(raw.subject) }
    case 'block_cancelled':
      return { kind: 'block_cancelled', subject: decodeChangeSubject(raw.subject) }
    case 'session_ended':
      return {
        kind: 'session_ended',
        sessionId: changeString(raw, 'session_id', kind),
        userId: changeString(raw, 'user_id', kind),
      }
    case 'pat_revoked':
      return {
        kind: 'pat_revoked',
        patId: changeString(raw, 'pat_id', kind),
        userId: changeString(raw, 'user_id', kind),
      }
    case 'recovery_recorded':
      return { kind: 'recovery_recorded' }
    default:
      return { kind: 'unrecognised' }
  }
}

export function decodeChangesPage(raw: unknown): ChangesPage {
  if (!isRecord(raw) || !Array.isArray(raw.changes) || !isRecord(raw.head)) {
    throw new Error('Invalid changes payload')
  }
  if (typeof raw.more !== 'boolean' || typeof raw.older !== 'boolean') {
    throw new Error('Invalid changes payload: more and older must be booleans')
  }
  const headSeq = asCount(raw.head.seq)
  const headHash = nonEmptyString(raw.head.hash)
  if (headSeq === null || headHash === null) throw new Error('Invalid changes head')
  const seen = new Set<number>()
  const changes: ChangeEntry[] = []
  for (const row of raw.changes) {
    if (!isRecord(row)) throw new Error('Invalid change row')
    const seq = asCount(row.seq)
    const atMs = safeTimestampMs(row.at_ms)
    if (seq === null || atMs === null) throw new Error('Invalid change metadata')
    if (seen.has(seq)) throw new Error(`Duplicate change seq: ${seq}`)
    seen.add(seq)
    changes.push({ seq, atMs, author: decodeChangeAuthor(row.author), change: decodeAccessChange(row.change) })
  }
  return { changes, head: { seq: headSeq, hash: headHash }, more: raw.more, older: raw.older }
}

const CHANGES_PATH = '/api/v1/auth/changes'

/** The address of one page: the newest changes, or those below the `seq` in `before`. The limit is the server's default. */
export function changesPath(before?: number): string {
  if (before === undefined) return CHANGES_PATH
  return `${CHANGES_PATH}?${new URLSearchParams({ before: String(before) }).toString()}`
}

export function listChanges(
  before?: number,
  fetchImpl?: typeof fetch,
  signal?: AbortSignal,
): Promise<Result<ChangesPage, ApiError>> {
  return apiGet<ChangesPage>(changesPath(before), { fetchImpl, signal, decode: decodeChangesPage })
}
