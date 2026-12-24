import { isDiscordSnowflake } from '../../lib/discord-wire'
import { authSession, canAccessAdmin } from '../../core/auth'
import { fetchDashboardShellPaths } from '../../api/dashboard-shell-paths'
import type { ObserverFrame } from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { apiRequest } from '../../core/transport'

export interface DiscordReplyOrigin {
  readonly guildId: string | null
  readonly channelId: string
  readonly messageId: string
}

export interface DiscordReplyTarget {
  readonly keeperName: string
  readonly chatId: string
  readonly origin: DiscordReplyOrigin
}

export interface DiscordReplyWorkspace {
  readonly base_path: string
  readonly masc_root: string
}

export interface DiscordReplyAuthority {
  readonly actor: string
  readonly workspace: DiscordReplyWorkspace
}

const refusalReasons = ['binding_changed', 'discord_unconfigured', 'local_request_refused', 'discord_rejected'] as const

export type DiscordReplyReceipt =
  | { readonly state: 'sending' | 'outcome_unknown' }
  | { readonly state: 'delivered'; readonly messageId: string }
  | { readonly state: 'refused'; readonly reason: (typeof refusalReasons)[number] }

export const DISCORD_REPLY_CONTENT_LIMIT = 2000
// Discord carries at most ten files on one message.
export const DISCORD_REPLY_FILE_LIMIT = 10

// The sound the server can turn into a voice message. MIDI is left out: it
// holds notes, not sound.
const VOICE_SOURCE_MIME_TYPES: readonly string[] = ['audio/mpeg', 'audio/wav', 'audio/ogg', 'audio/mp4', 'audio/webm']

export function discordVoiceSource(mimeType: string): boolean {
  return VOICE_SOURCE_MIME_TYPES.includes(mimeType)
}

// An attachment id names the bytes, so one id twice is one file twice. The
// server refuses that.
export function repeatsAttachment(attachmentIds: readonly string[]): boolean {
  return new Set(attachmentIds).size !== attachmentIds.length
}

// A reply is text, files with or without text, or one voice message. Discord
// allows no text on a voice message.
export type DiscordReplyBody =
  | { readonly kind: 'text'; readonly content: string }
  | { readonly kind: 'files'; readonly content: string; readonly attachmentIds: readonly [string, ...string[]] }
  | { readonly kind: 'voice'; readonly attachmentId: string }

// What the composer would send, or null when it holds nothing the server takes.
export function discordReplyBody(draft: string, attachmentIds: readonly string[], asVoice: boolean): DiscordReplyBody | null {
  const content = draft.trim() === '' ? '' : draft
  const [first, ...rest] = attachmentIds
  if (repeatsAttachment(attachmentIds)) return null
  if (asVoice) {
    return first !== undefined && rest.length === 0 && content === '' ? { kind: 'voice', attachmentId: first } : null
  }
  if (first === undefined) return content === '' ? null : { kind: 'text', content }
  return { kind: 'files', content, attachmentIds: [first, ...rest] }
}

export function discordReplyBodyFields(body: DiscordReplyBody): Record<string, unknown> {
  switch (body.kind) {
    case 'text': return { content: body.content }
    case 'files': return { content: body.content, attachment_ids: body.attachmentIds }
    case 'voice': return { content: '', attachment_ids: [body.attachmentId], as_voice_message: true }
  }
}

function record(raw: unknown): raw is Record<string, unknown> {
  return typeof raw === 'object' && raw !== null && !Array.isArray(raw)
}

export async function readDiscordOperator(): Promise<DiscordReplyAuthority | null> {
  const session = authSession.peek()
  if (!canAccessAdmin(session) || !('accountId' in session)) return null
  const actor = session.accountId
  const observation = await resourceCache.fetch('keepers:discord-operator', signal =>
    fetchDashboardShellPaths(signal),
  )
  if (observation.kind !== 'value') return null
  const live = authSession.peek()
  if (!canAccessAdmin(live) || !('accountId' in live) || live.accountId !== actor) return null
  const { effective_base_path: base, effective_masc_root: root } = observation.data
  if (!base.startsWith('/') || !root.startsWith('/')) return null
  return { actor, workspace: { base_path: base, masc_root: root } }
}

export function decodeDiscordReplyOrigin(surface: unknown, messageId: unknown): DiscordReplyOrigin | null {
  if (!record(surface) || surface.kind !== 'discord' || !isDiscordSnowflake(surface.channel_id) || !isDiscordSnowflake(messageId)) return null
  if (surface.server_name != null && typeof surface.server_name !== 'string') return null
  if (surface.channel_name != null && typeof surface.channel_name !== 'string') return null
  const { guild_id: guildId, channel_id: channelId, parent_channel_id: parent, thread_id: thread } = surface
  if (guildId != null && !isDiscordSnowflake(guildId)) return null
  if (parent == null ? thread != null : !isDiscordSnowflake(parent) || parent === channelId || thread !== channelId) return null
  return { guildId: guildId ?? null, channelId, messageId }
}

export function discordMessageUrl(origin: DiscordReplyOrigin, messageId: string): string {
  return `https://discord.com/channels/${origin.guildId ?? '@me'}/${origin.channelId}/${messageId}`
}

function decodeReceipt(raw: unknown, target: DiscordReplyTarget, operationId: string): DiscordReplyReceipt {
  if (!record(raw) || raw.operation_id !== operationId || raw.keeper_name !== target.keeperName
      || raw.chat_id !== target.chatId || raw.channel_id !== target.origin.channelId
      || raw.original_message_id !== target.origin.messageId) {
    throw new Error('Discord 전송 결과의 대상이 요청과 일치하지 않습니다.')
  }
  switch (raw.state) {
    case 'sending':
    case 'outcome_unknown':
      return { state: raw.state }
    case 'delivered':
      if (isDiscordSnowflake(raw.message_id)) return { state: raw.state, messageId: raw.message_id }
      break
    case 'refused': {
      const reason = refusalReasons.find(candidate => candidate === raw.reason)
      if (reason !== undefined) return { state: raw.state, reason }
      break
    }
  }
  throw new Error('Discord 전송 결과 형식을 읽을 수 없습니다.')
}

/**
 * The server's word that this operation's receipt settled: a
 * `discord_reply` observation scoped to `["operation", {keeper_name,
 * operation_id}]`. It carries no outcome, so the receipt is read on it.
 */
export function isDiscordReplySettled(frame: ObserverFrame, keeperName: string, operationId: string): boolean {
  const event = frame.data
  if (!record(event) || event.type !== 'workspace_dataset_changed' || event.topic !== 'discord_reply') return false
  const scope = event.scope
  if (!Array.isArray(scope) || scope.length !== 2 || scope[0] !== 'operation') return false
  const operation: unknown = scope[1]
  return record(operation) && operation.keeper_name === keeperName && operation.operation_id === operationId
}

export function requestDiscordReply(
  workspace: DiscordReplyWorkspace,
  target: DiscordReplyTarget,
  operationId: string,
  request: { readonly kind: 'send'; readonly body: DiscordReplyBody } | { readonly kind: 'status' },
  signal: AbortSignal,
) {
  const receiptAddress = { expected_workspace: workspace, operation_id: operationId }
  return apiRequest({
    method: 'POST',
    path: `/api/v1/keepers/discord/reply${request.kind === 'status' ? '/status' : ''}`,
    body: request.kind === 'status' ? receiptAddress : {
      ...receiptAddress,
      keeper_name: target.keeperName,
      chat_id: target.chatId,
      ...discordReplyBodyFields(request.body),
    },
    signal,
    decode: raw => decodeReceipt(raw, target, operationId),
  })
}
