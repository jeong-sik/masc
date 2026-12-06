/**
 * Strict closed-shape wire parsers & epoch-fenced API clients for `/account`.
 *
 * Covers:
 * - `GET /api/v1/auth/whoami`, `POST /auth/logout`
 * - `GET/POST/DELETE /api/v1/auth/pats`
 * - `GET /api/v1/auth/members` + lifecycle (`disable`, `enable`, `grant-admin`, `revoke-admin`, `DELETE`);
 *   one person's access is in `member-access.ts`
 * - `GET/POST/DELETE /api/v1/auth/invites`
 * - `GET/POST/DELETE /api/v1/auth/allowlist`
 */

import { apiGet, apiMutate, type ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'

function isRecord(v: unknown): v is Record<string, unknown> {
  return typeof v === 'object' && v !== null && !Array.isArray(v)
}

function nonEmptyString(v: unknown): string | null {
  return typeof v === 'string' && v.length > 0 ? v : null
}

const MAX_DATE_MS = 8_640_000_000_000_000
function safeTimestampMs(v: unknown): number | null {
  return typeof v === 'number' && Number.isSafeInteger(v) && v >= 0 && v <= MAX_DATE_MS ? v : null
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

export function postLogout(fetchImpl?: typeof fetch): Promise<Result<null, ApiError>> {
  return apiMutate<null>('POST', '/auth/logout', undefined, { fetchImpl })
}

// ── Personal Access Tokens (PATs) ───────────────────────────────────────

export type PatReach = 'all' | readonly string[]

export interface PatScope {
  readonly runtimes: PatReach
  readonly channels: PatReach
  readonly effects: PatReach
}

export type PatUsePreset = 'read_only' | 'mcp'

export type PatStatus = 'open' | 'expired' | 'revoked' | 'unknown' | 'unrecognised'

export interface PatRecord {
  readonly id: string
  readonly scope: PatScope
  readonly issuedAtMs: number
  readonly expiresAtMs: number | null
  readonly status: PatStatus
}

export interface IssuedPat {
  readonly id: string
  readonly token: string
}

const KNOWN_PAT_STATUSES: ReadonlySet<string> = new Set(['open', 'expired', 'revoked', 'unknown'])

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

export function decodePatsList(raw: unknown): readonly PatRecord[] {
  if (!isRecord(raw) || !Array.isArray(raw.pats)) {
    throw new Error('Invalid PAT list payload')
  }
  const seen = new Set<string>()
  const out: PatRecord[] = []
  for (const row of raw.pats) {
    if (!isRecord(row) || !isRecord(row.scope)) throw new Error('Invalid PAT row')
    const id = nonEmptyString(row.pat_id)
    const issuedAtMs = safeTimestampMs(row.issued_at_ms)
    const expiresAtMs = row.expires_at_ms === null ? null : safeTimestampMs(row.expires_at_ms)
    if (!id || issuedAtMs === null || (row.expires_at_ms !== null && expiresAtMs === null)) {
      throw new Error('Invalid PAT metadata')
    }
    if (seen.has(id)) throw new Error(`Duplicate PAT id: ${id}`)
    seen.add(id)
    const statusRaw = typeof row.status === 'string' ? row.status : ''
    const status: PatStatus = KNOWN_PAT_STATUSES.has(statusRaw)
      ? (statusRaw as PatStatus)
      : 'unrecognised'
    out.push({
      id,
      scope: {
        runtimes: decodeReach(row.scope.runtimes),
        channels: decodeReach(row.scope.channels),
        effects: decodeReach(row.scope.allowed_effects),
      },
      issuedAtMs,
      expiresAtMs,
      status,
    })
  }
  return out
}

export function decodeIssuedPat(raw: unknown): IssuedPat {
  if (!isRecord(raw)) throw new Error('Invalid issued PAT payload')
  const id = nonEmptyString(raw.pat_id)
  const token = nonEmptyString(raw.token)
  if (!id || !token) throw new Error('Issued PAT missing pat_id or token')
  return { id, token }
}

export function listPats(fetchImpl?: typeof fetch, signal?: AbortSignal): Promise<Result<readonly PatRecord[], ApiError>> {
  return apiGet<readonly PatRecord[]>('/api/v1/auth/pats', { fetchImpl, signal, decode: decodePatsList })
}

export function issuePat(
  use: PatUsePreset,
  expiresAtMs: number | null,
  fetchImpl?: typeof fetch,
): Promise<Result<IssuedPat, ApiError>> {
  const scope = scopeForPatPreset(use)
  return apiMutate<IssuedPat>(
    'POST',
    '/api/v1/auth/pats',
    {
      scope: {
        runtimes: scope.runtimes,
        channels: scope.channels,
        allowed_effects: scope.effects,
      },
      expires_at_ms: expiresAtMs,
    },
    { fetchImpl, decode: decodeIssuedPat },
  )
}

export function revokePat(id: string, fetchImpl?: typeof fetch): Promise<Result<null, ApiError>> {
  return apiMutate<null>('DELETE', `/api/v1/auth/pats/${encodeURIComponent(id)}`, undefined, { fetchImpl })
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
export type HeldChange = 'revoke' | 'disable' | 'delete' | 'unrecognised'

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
}

const KNOWN_HELD: ReadonlySet<string> = new Set(['revoke', 'disable', 'delete'])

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

export function decodeMembersList(raw: unknown): readonly MemberRecord[] {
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
    out.push({
      userId,
      identity: decodeExternalIdentity(row.identity),
      role,
      status,
      held,
    })
  }
  return out
}

export function listMembers(fetchImpl?: typeof fetch, signal?: AbortSignal): Promise<Result<readonly MemberRecord[], ApiError>> {
  return apiGet<readonly MemberRecord[]>('/api/v1/auth/members', { fetchImpl, signal, decode: decodeMembersList })
}

export function disableMember(
  userId: string,
  fetchImpl?: typeof fetch,
): Promise<Result<{ readonly user_id: string; readonly status: string }, ApiError>> {
  return apiMutate('POST', `/api/v1/auth/members/${encodeURIComponent(userId)}/disable`, undefined, { fetchImpl })
}

export function enableMember(
  userId: string,
  fetchImpl?: typeof fetch,
): Promise<Result<{ readonly user_id: string; readonly status: string }, ApiError>> {
  return apiMutate('POST', `/api/v1/auth/members/${encodeURIComponent(userId)}/enable`, undefined, { fetchImpl })
}

/** `POST /api/v1/auth/members/:id/grant-admin`: an Admin gives a Member the
    Admin assignment. The route reads no body (lib/auth/login_member_routes.mli). */
export function grantAdminMember(
  userId: string,
  fetchImpl?: typeof fetch,
): Promise<Result<{ readonly user_id: string; readonly role: string }, ApiError>> {
  return apiMutate('POST', `/api/v1/auth/members/${encodeURIComponent(userId)}/grant-admin`, undefined, { fetchImpl })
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
    { fetchImpl },
  )
}

export function deleteMember(userId: string, fetchImpl?: typeof fetch): Promise<Result<null, ApiError>> {
  return apiMutate<null>('DELETE', `/api/v1/auth/members/${encodeURIComponent(userId)}`, undefined, { fetchImpl })
}

// ── Invites (Admin-only) ────────────────────────────────────────────────

export type InviteRole = 'member' | 'admin'
export type InviteIssuer =
  | { readonly kind: 'local_operator' }
  | { readonly kind: 'admin'; readonly userId: string }

export type InviteStatus =
  | { readonly kind: 'open' }
  | { readonly kind: 'expired' }
  | { readonly kind: 'revocation_pending' }
  | { readonly kind: 'revoked' }
  | { readonly kind: 'consumed'; readonly joined: string }
  | { readonly kind: 'unrecognised' }

export interface InviteRecord {
  readonly id: string
  readonly role: InviteRole
  readonly issuer: InviteIssuer
  readonly expiresAtMs: number
  readonly status: InviteStatus
}

export interface IssuedInvite {
  readonly id: string
  readonly role: InviteRole
  readonly expiresAtMs: number
  readonly link: string
}

export function decodeInvitesList(raw: unknown): readonly InviteRecord[] {
  if (!isRecord(raw) || !Array.isArray(raw.invites)) throw new Error('Invalid invites payload')
  const out: InviteRecord[] = []
  for (const row of raw.invites) {
    if (!isRecord(row) || !isRecord(row.issuer)) throw new Error('Invalid invite row')
    const id = nonEmptyString(row.invite_id)
    const role: InviteRole | null = row.role === 'member' || row.role === 'admin' ? row.role : null
    const expiresAtMs = safeTimestampMs(row.expires_at_ms)
    if (!id || !role || expiresAtMs === null) throw new Error('Invalid invite metadata')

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
      case 'revoked':
        status = { kind: row.status }
        break
      default:
        status = { kind: 'unrecognised' }
    }

    out.push({ id, role, issuer, expiresAtMs, status })
  }
  return out
}

export function decodeIssuedInvite(raw: unknown): IssuedInvite {
  if (!isRecord(raw)) throw new Error('Invalid issued invite')
  const id = nonEmptyString(raw.invite_id)
  const role: InviteRole | null = raw.role === 'member' || raw.role === 'admin' ? raw.role : null
  const expiresAtMs = safeTimestampMs(raw.expires_at_ms)
  const link = nonEmptyString(raw.link)
  if (!id || !role || expiresAtMs === null || !link) throw new Error('Issued invite incomplete')
  return { id, role, expiresAtMs, link }
}

export function listInvites(fetchImpl?: typeof fetch, signal?: AbortSignal): Promise<Result<readonly InviteRecord[], ApiError>> {
  return apiGet<readonly InviteRecord[]>('/api/v1/auth/invites', { fetchImpl, signal, decode: decodeInvitesList })
}

export function issueInvite(role: InviteRole, fetchImpl?: typeof fetch): Promise<Result<IssuedInvite, ApiError>> {
  return apiMutate<IssuedInvite>('POST', '/api/v1/auth/invites', { role }, { fetchImpl, decode: decodeIssuedInvite })
}

export function revokeInvite(id: string, fetchImpl?: typeof fetch): Promise<Result<null, ApiError>> {
  return apiMutate<null>('DELETE', `/api/v1/auth/invites/${encodeURIComponent(id)}`, undefined, { fetchImpl })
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
  const out: AllowlistEntry[] = []
  for (const row of raw.registrations) {
    if (!isRecord(row)) throw new Error('Invalid allowlist row')
    const id = nonEmptyString(row.registration_id)
    const registrar = nonEmptyString(row.registrar)
    if (!id || !registrar) throw new Error('Allowlist row missing fields')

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

    out.push({
      id,
      identity: decodeExternalIdentity(row.identity),
      registrar,
      status,
    })
  }
  return out
}

export function decodeRegisteredAllowlist(raw: unknown): RegisteredAllowlist {
  if (!isRecord(raw)) throw new Error('Invalid allowlist registration response')
  const id = nonEmptyString(raw.registration_id)
  if (!id || typeof raw.previously_deleted !== 'boolean') {
    throw new Error('Allowlist registration missing fields')
  }
  return { id, previouslyDeleted: raw.previously_deleted }
}

export function listAllowlist(fetchImpl?: typeof fetch, signal?: AbortSignal): Promise<Result<readonly AllowlistEntry[], ApiError>> {
  return apiGet<readonly AllowlistEntry[]>('/api/v1/auth/allowlist', { fetchImpl, signal, decode: decodeAllowlist })
}

export function registerAllowlist(
  identity: RegistrableIdentity,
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
  return apiMutate<RegisteredAllowlist>('POST', '/api/v1/auth/allowlist', body, {
    fetchImpl,
    decode: decodeRegisteredAllowlist,
  })
}

export function removeAllowlist(id: string, fetchImpl?: typeof fetch): Promise<Result<null, ApiError>> {
  return apiMutate<null>('DELETE', `/api/v1/auth/allowlist/${encodeURIComponent(id)}`, undefined, { fetchImpl })
}

// ── Permission Sets & Member Attachments (Admin-only, RFC #57350 L2/L6) ─

/** Canonical `Masc_domain.permission_to_string` labels in `all_of_permission` order. */
export const ALL_PERMISSION_NAMES = [
  'CanInit',
  'CanReset',
  'CanReadState',
  'CanAddTask',
  'CanClaimTask',
  'CanCompleteTask',
  'CanBroadcast',
  'CanVote',
  'CanAdmin',
  'CanPlayMachine',
] as const

export type PermissionName = (typeof ALL_PERMISSION_NAMES)[number]

/** Permissions held by the Member (`Worker`) role (`Types_auth.permissions_for_role`). */
export const MEMBER_PERMISSION_NAMES: readonly PermissionName[] = [
  'CanReadState',
  'CanAddTask',
  'CanClaimTask',
  'CanCompleteTask',
  'CanBroadcast',
  'CanVote',
  'CanPlayMachine',
]

/** Canonical `Authz_types.Effect.to_string` labels in strictly ascending byte order. */
export const ALL_EFFECT_NAMES = [
  'admin_disable_block',
  'invoke_model',
  'manage_machine_shared',
  'manage_operator_keeper',
  'manage_own_grant',
  'manage_own_keeper',
  'manage_own_provider',
  'manage_own_runtime',
  'read_audit_metadata',
  'read_state',
  'use_tool',
] as const

export type EffectName = (typeof ALL_EFFECT_NAMES)[number]

const PERMISSION_ORDER: ReadonlyMap<string, number> = new Map(
  ALL_PERMISSION_NAMES.map((name, index) => [name, index]),
)

const KNOWN_EFFECTS: ReadonlySet<string> = new Set(ALL_EFFECT_NAMES)

export const SAFE_AUTHZ_ID_RE = /^[A-Za-z0-9._:-]{1,255}$/

export interface PermissionSetScope {
  readonly runtimes: PatReach
  readonly allowedEffects: PatReach
}

export interface PermissionSetRecord {
  readonly id: string
  readonly name: string
  readonly permissions: readonly string[]
  readonly scope: PermissionSetScope
  readonly holders: readonly string[]
  readonly createdAtMs: number
  readonly revisedAtMs: number
}

export interface PermissionSetDraft {
  readonly name: string
  readonly permissions: readonly string[]
  readonly runtimes: PatReach
  readonly allowedEffects: PatReach
}

export interface PermissionSetWirePayload {
  readonly name: string
  readonly permissions: readonly PermissionName[]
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
 * Per RFC §8 Q4, `channels` is never emitted.
 */
export function serializePermissionSetDraft(draft: PermissionSetDraft): PermissionSetWirePayload {
  const name = draft.name.trim()
  if (name.length === 0) throw new Error('권한 묶음 이름을 입력해 주세요.')
  if (hasAsciiControlChar(name)) throw new Error('권한 묶음 이름에는 제어 문자를 넣을 수 없어요.')

  const seenPerms = new Set<PermissionName>()
  for (const raw of draft.permissions) {
    if (!PERMISSION_ORDER.has(raw)) throw new Error(`알 수 없는 권한 이름이에요: ${raw}`)
    seenPerms.add(raw as PermissionName)
  }
  const permissions = [...seenPerms].sort(
    (a, b) => (PERMISSION_ORDER.get(a) ?? 0) - (PERMISSION_ORDER.get(b) ?? 0),
  )

  let runtimes: PatReach
  if (draft.runtimes === 'all') {
    runtimes = 'all'
  } else {
    const cleaned = draft.runtimes.map((item) => item.trim()).filter((item) => item.length > 0)
    for (const id of cleaned) {
      if (id === '.' || id === '..' || !SAFE_AUTHZ_ID_RE.test(id)) {
        throw new Error(`유효하지 않은 Runtime ID예요: ${id}`)
      }
    }
    runtimes = sortUniqueAscii(cleaned)
  }

  let allowedEffects: PatReach
  if (draft.allowedEffects === 'all') {
    allowedEffects = 'all'
  } else {
    for (const effect of draft.allowedEffects) {
      if (!KNOWN_EFFECTS.has(effect)) {
        throw new Error(`알 수 없는 Effect예요: ${effect}`)
      }
    }
    allowedEffects = sortUniqueAscii(draft.allowedEffects)
  }

  return {
    name,
    permissions,
    scope: {
      runtimes,
      allowed_effects: allowedEffects,
    },
  }
}

function decodeStringList(raw: unknown, what: string): readonly string[] {
  if (!Array.isArray(raw)) throw new Error(`Invalid permission set ${what}`)
  const out: string[] = []
  for (const item of raw) {
    const text = nonEmptyString(item)
    if (!text) throw new Error(`Invalid permission set ${what} entry`)
    out.push(text)
  }
  return out
}

export function decodePermissionSetsList(raw: unknown): readonly PermissionSetRecord[] {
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
    const createdAtMs = safeTimestampMs(row.created_at_ms)
    const revisedAtMs = safeTimestampMs(row.revised_at_ms)
    if (!id || !name || createdAtMs === null || revisedAtMs === null) {
      throw new Error('Invalid permission set metadata')
    }
    if (seen.has(id)) throw new Error(`Duplicate permission_set_id: ${id}`)
    seen.add(id)
    out.push({
      id,
      name,
      permissions: decodeStringList(row.permissions, 'permissions'),
      scope: {
        runtimes: decodeReach(row.scope.runtimes),
        allowedEffects: decodeReach(row.scope.allowed_effects),
      },
      holders: decodeStringList(row.holders, 'holders'),
      createdAtMs,
      revisedAtMs,
    })
  }
  return out
}

export function decodeCreatedPermissionSet(raw: unknown): string {
  if (!isRecord(raw)) throw new Error('Invalid created permission set payload')
  const id = nonEmptyString(raw.permission_set_id)
  if (!id) throw new Error('Created permission set missing permission_set_id')
  return id
}

export function listPermissionSets(
  fetchImpl?: typeof fetch,
  signal?: AbortSignal,
): Promise<Result<readonly PermissionSetRecord[], ApiError>> {
  return apiGet<readonly PermissionSetRecord[]>('/api/v1/auth/permission-sets', {
    fetchImpl,
    signal,
    decode: decodePermissionSetsList,
  })
}

export function createPermissionSet(
  draft: PermissionSetDraft,
  fetchImpl?: typeof fetch,
): Promise<Result<string, ApiError>> {
  return apiMutate<string>(
    'POST',
    '/api/v1/auth/permission-sets',
    serializePermissionSetDraft(draft),
    { fetchImpl, decode: decodeCreatedPermissionSet },
  )
}

export function revisePermissionSet(
  id: string,
  draft: PermissionSetDraft,
  fetchImpl?: typeof fetch,
): Promise<Result<null, ApiError>> {
  return apiMutate<null>(
    'PUT',
    `/api/v1/auth/permission-sets/${encodeURIComponent(id)}`,
    serializePermissionSetDraft(draft),
    { fetchImpl },
  )
}

export function deletePermissionSet(
  id: string,
  fetchImpl?: typeof fetch,
): Promise<Result<null, ApiError>> {
  return apiMutate<null>(
    'DELETE',
    `/api/v1/auth/permission-sets/${encodeURIComponent(id)}`,
    undefined,
    { fetchImpl },
  )
}

export function attachMemberPermissionSet(
  userId: string,
  permissionSetId: string,
  fetchImpl?: typeof fetch,
): Promise<Result<null, ApiError>> {
  return apiMutate<null>(
    'POST',
    `/api/v1/auth/members/${encodeURIComponent(userId)}/permission-set`,
    { permission_set_id: permissionSetId },
    { fetchImpl },
  )
}

export function detachMemberPermissionSet(
  userId: string,
  fetchImpl?: typeof fetch,
): Promise<Result<null, ApiError>> {
  return apiMutate<null>(
    'DELETE',
    `/api/v1/auth/members/${encodeURIComponent(userId)}/permission-set`,
    undefined,
    { fetchImpl },
  )
}
