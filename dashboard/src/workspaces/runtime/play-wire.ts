import { validRoom, roomMessageConfirmed, type RoomMember, type RoomMessage, type RoomSend } from '../../lib/play-room-receipt.mjs'
import { randomUuid } from '../../lib/uuid'
import { isRecord } from '../../lib/type-guards'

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

export type Invite = { readonly name: string; readonly expiresAt: string; readonly expired: boolean }

export function decodeInvites(value: unknown): readonly Invite[] | null {
  if (!isRecord(value)) return null
  return decodeAll(value.invites, (entry): Invite | null => {
    if (!isRecord(entry)) return null
    const { name, expires_at: expiresAt, expired } = entry
    return typeof name === 'string' && typeof expiresAt === 'string' && typeof expired === 'boolean'
      ? { name, expiresAt, expired } : null
  })
}

/** The only answer that carries an invite's link; the list never does. */
export type IssuedInvite = { readonly name: string; readonly expiresAt: string; readonly link: string }

/** `DELETE /api/v1/play/invites/<name>`: whether the guest's DOS controller was let go too. */
export type RevokedInvite = { readonly releasedController: boolean; readonly releaseError: string | null }

export function decodeRevokedInvite(value: unknown): RevokedInvite | null {
  if (!isRecord(value) || typeof value.released_controller !== 'boolean') return null
  const releaseError = value.release_error === undefined ? null : value.release_error
  return releaseError === null || typeof releaseError === 'string'
    ? { releasedController: value.released_controller, releaseError } : null
}

export function decodeIssuedInvite(value: unknown): IssuedInvite | null {
  if (!isRecord(value)) return null
  const { name, expires_at: expiresAt, link } = value
  return typeof name === 'string' && typeof expiresAt === 'string' && typeof link === 'string'
    ? { name, expiresAt, link } : null
}

// Room client and message ids: 1..128 of [A-Za-z0-9._-] (play_room.ml `identifier`).
export function roomIdentifier(prefix: string): string {
  return prefix + '-' + randomUuid()
}
