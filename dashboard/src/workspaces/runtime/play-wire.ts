import { validRoom, roomMessageConfirmed, type RoomMember, type RoomMessage, type RoomSend } from '../../lib/play-room-receipt.mjs'
import { randomUuid } from '../../lib/uuid'
import { isNonBlank, isRecord } from '../../lib/type-guards'

// Wire shapes of the shared game room (`/api/v1/play/*`). The server writes
// them in lib/play/play_room.ml and lib/server/server_routes_http_routes_play.ml.

export type { PlayMachine, RoomMember, RoomMessage, RoomSpeaker } from '../../lib/play-room-receipt.mjs'

/** One page of `GET /api/v1/play/room`, oldest message first. */
export type RoomPage = {
  readonly viewer: string | null
  readonly messages: readonly RoomMessage[]
  readonly members: readonly RoomMember[]
  readonly hasMore: boolean
}

function decodeAll<T>(value: unknown, decode: (entry: unknown) => T | null): readonly T[] | null {
  if (!Array.isArray(value)) return null
  const decoded: T[] = []
  for (const entry of value) {
    const item = decode(entry)
    if (item === null) return null
    decoded.push(item)
  }
  return decoded
}

export function decodeRoomPage(value: unknown, sent?: RoomSend): RoomPage | null {
  if (!validRoom(value) || (sent !== undefined && !roomMessageConfirmed(value, sent))) return null
  return { viewer: value.viewer, messages: value.messages, members: value.members, hasMore: value.has_more }
}

/** Every message of [held] and [page] once, oldest first. */
export function mergeMessages(held: readonly RoomMessage[], page: readonly RoomMessage[]): readonly RoomMessage[] {
  const byId = new Map<number, RoomMessage>()
  for (const message of [...held, ...page]) byId.set(message.id, message)
  return [...byId.values()].sort((left, right) => left.id - right.id)
}

/** The observer frame the server sends when the room's messages or members change. */
export function isPlayRoomChange(data: unknown): boolean {
  return isRecord(data) && data.type === 'workspace_dataset_changed' && data.dataset === 'play_room'
}

/** A room message's text limit in UTF-8 bytes (play_room.ml `parse_action`). */
export const ROOM_TEXT_MAX_BYTES = 4096

// The server revokes all open invitations for one name, including expired
// ones. Every row for that name carries the same revision of the set.
export type InviteTarget = { readonly name: string; readonly revision: string }
export type Invite = InviteTarget & { readonly expiresAt: string; readonly expired: boolean }

export const INVITE_NAME_MAX = 32 // lib/play/play_invite.ml
const inviteName = (s: unknown): s is string =>
  typeof s === 'string' && s.length <= INVITE_NAME_MAX && /^[a-z][a-z0-9]*$/.test(s)

// iso8601_of_ms on the server emits a UTC timestamp at second precision.
function inviteExpiry(value: unknown): value is string {
  if (typeof value !== 'string') return false
  const date = new Date(value)
  return Number.isFinite(date.getTime()) && date.toISOString().replace('.000Z', 'Z') === value
}

export function decodeInvites(value: unknown, status: number): readonly Invite[] | null {
  if (status !== 200 || !isRecord(value) || value.ok === false || 'error' in value) return null
  const groups = new Map<string, string>()
  return decodeAll(value.invites, (entry): Invite | null => {
    if (!isRecord(entry)) return null
    const { name, revision, expires_at: expiresAt, expired } = entry
    if (!inviteName(name) || typeof revision !== 'string' || !/^[0-9a-f]{64}$/.test(revision)
      || !inviteExpiry(expiresAt) || typeof expired !== 'boolean') return null
    if (groups.has(name) && groups.get(name) !== revision) return null
    groups.set(name, revision)
    return { name, revision, expiresAt, expired }
  })
}

export type IssuedInvite = { readonly name: string; readonly expiresAt: string; readonly link: string }

type RevokedInvite =
  | { readonly kind: 'revoked' | 'released' }
  | { readonly kind: 'release-failed'; readonly reason: string }

export function decodeRevokedInvite(value: unknown, status: number, target: InviteTarget): RevokedInvite | null {
  if (status !== 200 || !isRecord(value) || value.name !== target.name || value.revision !== target.revision
    || typeof value.released_controller !== 'boolean'
    || !Object.keys(value).every(key => ['name', 'revision', 'revoked', 'released_controller', 'release_error'].includes(key))) return null
  if (target.revision === 'none') {
    return value.revoked === false && value.released_controller && !('release_error' in value)
      ? { kind: 'released' } : null
  }
  if (value.revoked !== true) return null
  if (!('release_error' in value)) return { kind: 'revoked' }
  return !value.released_controller && isNonBlank(value.release_error)
    ? { kind: 'release-failed', reason: value.release_error } : null
}

function playLink(value: unknown): value is string {
  if (!isNonBlank(value) || /\s/.test(value)) return false
  try {
    const url = new URL(value)
    return (url.protocol === 'https:' || url.protocol === 'http:') && !url.username && !url.password
      && url.pathname === '/play' && !url.search && url.hash.length > 1
  } catch { return false }
}

export function decodeIssuedInvite(
  value: unknown, status: number, request: { name: string; hours: number },
): IssuedInvite | null {
  if (status !== 201 || !isRecord(value) || Object.keys(value).length !== 4) return null
  const { name, hours, expires_at: expiresAt, link } = value
  return inviteName(name) && name === request.name && hours === request.hours
    && inviteExpiry(expiresAt) && playLink(link) ? { name, expiresAt, link } : null
}

// Room client and message ids: 1..128 of [A-Za-z0-9._-] (play_room.ml `identifier`).
export function roomIdentifier(prefix: string): string {
  return prefix + '-' + randomUuid()
}
