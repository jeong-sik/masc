/** The authenticated owner manages code-based invitations for one Keeper. */
import { apiReadOnce, apiMutate, type ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'
import { isRecord } from '../../lib/type-guards'

export type SlackOwner =
  | { readonly state: 'unregistered' | 'another' | 'suspended' }
  | { readonly state: 'active' | 'disconnected' | 'app_changed' | 'workspace_changed'; readonly teamId: string; readonly slackUserId: string }

export interface SlackGuestGrant {
  readonly grantId: string
  readonly teamId: string
  readonly slackUserId: string
  readonly displayName: string | null
  /** When a code let them in. */
  readonly letInAtMs: number
  readonly revocationPending: boolean
}

/** Who may mention the Keeper in a channel without an invitation. */
export interface SlackMentionList {
  readonly channels: readonly { readonly id: string; readonly name: string | null }[]
  /** Slack IDs of people and bots. */
  readonly members: readonly string[]
}

/** What Slack says about one account now. */
export interface SlackProfile {
  readonly teamId: string | null
  readonly displayName: string | null
  readonly realName: string | null
  readonly handle: string | null
  readonly bot: boolean
}

/** By Slack user ID. An account Slack did not describe is absent. */
export type SlackProfiles = ReadonlyMap<string, SlackProfile>

export interface SlackInvitation {
  readonly invitationId: string
  readonly issuedAtMs: number
  readonly expiresAtMs: number
}

/** Someone let in before the current owner registration. The app answers them only after a new invitation. */
export interface SlackFormerGuest {
  readonly grantId: string
  readonly teamId: string
  readonly slackUserId: string
}

export interface RefusedPatchFile {
  readonly patch: string
  readonly reason: string
}

/** Whether the patches let an invited guest's request reach the Keeper. */
export type SlackGuestPath =
  | {
    readonly state: 'open'
    /** Absent on a server predating channel mention lists. */
    readonly patchId?: string
    /** Null while channels take no mention without an invitation. */
    readonly mentionList?: SlackMentionList | null
    /** The kinds of call that wait for a person because of a guest. Null when the server could not read the rules. */
    readonly asks: readonly string[] | null
    /** Whether each answer to a guest is reviewed before it goes. */
    readonly reviewed: boolean
  }
  | { readonly state: 'not_wired' }
  | { readonly state: 'off' | 'writer_filtered' | 'not_vouched'; readonly patchId: string }
  | { readonly state: 'unreadable'; readonly files: readonly RefusedPatchFile[] }

export interface SlackGuests {
  /** An operator's navigation target when another account manages invitations. */
  readonly editorPatchId?: string
  readonly owner: SlackOwner
  /** Read by the owner alone. */
  readonly guestPath: SlackGuestPath | null
  readonly formerGuests: readonly SlackFormerGuest[]
  /** How many there are, which an unregistered owner reads too. */
  readonly formerGuestCount: number
  /** The one let in last comes first. */
  readonly grants: readonly SlackGuestGrant[]
  /** Null when the server could not read them, which is not the same as none. */
  readonly invitations: readonly SlackInvitation[] | null
}

/** A one-time guest code and the instant it ends, in milliseconds since the epoch. */
export interface SlackGuestCode {
  readonly code: string
  readonly invitation: SlackInvitation
  readonly expiresAtMs: number
  /** The name Slack shows for the Keeper's app. Null when the server has not read it. */
  readonly appName: string | null
}

export const SLACK_GUESTS_PATH = '/api/v1/auth/keepers/slack-guests'
export const SLACK_PROFILES_PATH = '/api/v1/auth/keepers/slack-profiles'
export const SLACK_GUEST_CODES_PATH = '/api/v1/auth/keepers/slack-guest-codes'

function keeperQuery(keeperName: string): string {
  return `?keeper=${encodeURIComponent(keeperName)}`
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
    throw new Error('Invalid Slack guest time')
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

function decodeAsks(raw: unknown): readonly string[] | null {
  if (raw === null) return null
  if (!Array.isArray(raw)) throw new Error('Missing approval rules of the guest path')
  return raw.map((kind: unknown) => {
    const name = nonEmptyString(kind)
    if (!name) throw new Error('Invalid approval rule of the guest path')
    return name
  })
}

function decodeMentionList(raw: unknown): SlackMentionList | null {
  if (raw === null) return null
  if (!isRecord(raw) || !Array.isArray(raw.channels) || !Array.isArray(raw.members)) {
    throw new Error('Invalid Slack mention list')
  }
  const present = (v: unknown) => {
    const id = nonEmptyString(v)
    if (!id) throw new Error('Invalid Slack ID in the mention list')
    return id
  }
  return {
    channels: raw.channels.map((channel: unknown) => {
      const row = isRecord(channel) ? channel : {}
      return { id: present(row.id), name: nonEmptyString(row.name) }
    }),
    members: raw.members.map(present),
  }
}

function decodeGuestPath(raw: unknown): SlackGuestPath {
  if (!isRecord(raw)) throw new Error('Invalid guest path')
  switch (raw.state) {
    case 'open': {
      if (typeof raw.reviewed !== 'boolean') throw new Error('Missing answer review of the guest path')
      const path = { state: 'open' as const, asks: decodeAsks(raw.asks), reviewed: raw.reviewed }
      if (raw.patch_id === undefined && raw.mention_list === undefined) return path
      const patchId = nonEmptyString(raw.patch_id)
      if (!patchId) throw new Error('Missing patch of the guest path')
      return { ...path, patchId, mentionList: decodeMentionList(raw.mention_list) }
    }
    case 'not_wired':
      return { state: raw.state }
    case 'off':
    case 'writer_filtered':
    case 'not_vouched': {
      const patchId = nonEmptyString(raw.patch_id)
      if (!patchId) throw new Error('Missing patch of the guest path')
      return { state: raw.state, patchId }
    }
    case 'unreadable':
      if (!Array.isArray(raw.files)) throw new Error('Missing refused patches')
      return {
        state: 'unreadable',
        files: raw.files.map((file: unknown) => {
          const patch = isRecord(file) ? nonEmptyString(file.patch) : null
          const reason = isRecord(file) ? nonEmptyString(file.reason) : null
          if (!patch || !reason) throw new Error('Invalid refused patch')
          return { patch, reason }
        }),
      }
    default:
      throw new Error('Unknown guest path state')
  }
}

function decodeFormerGuests(raw: unknown): readonly SlackFormerGuest[] {
  if (!Array.isArray(raw)) throw new Error('Invalid former guests')
  return raw.map((row: unknown) => {
    const grantId = isRecord(row) ? nonEmptyString(row.grant_id) : null
    if (!isRecord(row) || !grantId) throw new Error('Invalid former guest')
    return { grantId, ...account(row) }
  })
}

function decodeInvitations(raw: unknown): readonly SlackInvitation[] | null {
  if (raw === null) return null
  if (!Array.isArray(raw)) throw new Error('Invalid pending invitations')
  const references = new Set<string>()
  return raw.map((row: unknown) => {
    if (!isRecord(row) || 'code' in row) throw new Error('Expected an invitation reference')
    const invitation = decodeInvitation(row)
    if (references.has(invitation.invitationId)) throw new Error('Duplicate invitation')
    references.add(invitation.invitationId)
    return invitation
  })
}

export function decodeSlackGuests(raw: unknown): SlackGuests {
  if (!isRecord(raw) || !Array.isArray(raw.grants)) throw new Error('Invalid Slack guests payload')
  const owner = decodeOwner(raw.owner)
  const invitations = decodeInvitations(raw.invitations)
  if (!('teamId' in owner) && (raw.grants.length || invitations?.length !== 0)) throw new Error('Missing owner link')
  // Only the operator's navigation target can accompany this state.
  // Never decode the registering account's guest or approval data here.
  if (owner.state === 'another') {
    const editorPatchId = raw.editor_patch_id === undefined ? undefined : nonEmptyString(raw.editor_patch_id)
    if (editorPatchId === null) throw new Error('Invalid guest editor patch')
    return { owner, guestPath: null, formerGuests: [], formerGuestCount: 0, grants: [], invitations: [],
      ...(editorPatchId === undefined ? {} : { editorPatchId }) }
  }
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
    return { grantId, ...account(row), displayName, letInAtMs: instant(row.let_in_at_ms), revocationPending: row.revocation_pending }
  }).sort((a, b) => b.letInAtMs - a.letInAtMs)
  const formerGuests = raw.former_guests === undefined ? [] : decodeFormerGuests(raw.former_guests)
  const formerGuestCount = raw.former_guest_count ?? 0
  if (typeof formerGuestCount !== 'number' || !Number.isSafeInteger(formerGuestCount) || formerGuestCount < 0) {
    throw new Error('Invalid former guest count')
  }
  const guestPath = raw.guest_path === undefined ? null : decodeGuestPath(raw.guest_path)
  return { owner, guestPath, formerGuests, formerGuestCount, grants, invitations }
}

export function decodeSlackProfiles(raw: unknown): SlackProfiles {
  if (!isRecord(raw) || !Array.isArray(raw.profiles)) throw new Error('Invalid Slack profiles payload')
  return new Map(raw.profiles.map((row: unknown) => {
    const slackUserId = isRecord(row) ? nonEmptyString(row.slack_user_id) : null
    if (!isRecord(row) || !slackUserId || typeof row.bot !== 'boolean') throw new Error('Invalid Slack profile')
    return [slackUserId, {
      teamId: nonEmptyString(row.team_id),
      displayName: nonEmptyString(row.display_name),
      realName: nonEmptyString(row.real_name),
      handle: nonEmptyString(row.handle),
      bot: row.bot,
    }] as const
  }))
}

export function decodeSlackGuestCode(raw: unknown): SlackGuestCode {
  if (!isRecord(raw)) throw new Error('Invalid Slack guest code')
  const code = nonEmptyString(raw.code)
  if (!code || code === raw.invitation_id) throw new Error('Expected a one-time code')
  const invitation = decodeInvitation(raw)
  return { code, invitation, expiresAtMs: invitation.expiresAtMs, appName: nonEmptyString(raw.app_name) }
}

// Both removal routes confirm a completed change with 204. In particular,
// an accepted request or an intermediary's HTML page confirms no removal.
function removalReceipt(_raw: unknown, status: number): null {
  if (status !== 204) throw new Error('Missing Slack removal confirmation')
  return null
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
    { fetchImpl, decode: removalReceipt },
  )
}

export function listSlackGuests(
  keeperName: string,
  signal?: AbortSignal,
  fetchImpl?: typeof fetch,
): Promise<Result<SlackGuests, ApiError>> {
  // A lost write response does not retire shared GETs. A reconciliation
  // must never join a read begun by another view before that change.
  return apiReadOnce(
    { method: 'GET', path: `${SLACK_GUESTS_PATH}${keeperQuery(keeperName)}`, cache: 'no-store' },
    { fetchImpl, signal, decode: decodeSlackGuests },
  )
}

/** Who the accounts of the list are. Slack answers this one, so the list does not wait for it. */
export function readSlackProfiles(
  keeperName: string,
  signal?: AbortSignal,
  fetchImpl?: typeof fetch,
): Promise<Result<SlackProfiles, ApiError>> {
  return apiReadOnce(
    { method: 'GET', path: `${SLACK_PROFILES_PATH}${keeperQuery(keeperName)}`, cache: 'no-store' },
    { fetchImpl, signal, decode: decodeSlackProfiles },
  )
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
    { fetchImpl, decode: removalReceipt },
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
