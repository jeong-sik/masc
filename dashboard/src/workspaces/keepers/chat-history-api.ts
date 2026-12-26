/** Pages of a Keeper's chat history. */

import { decodeDiscordReplyOrigin } from './discord-reply'
import type { Result } from '../../lib/result'
import { currentSessionEpoch } from '../../core/auth'
import { type ApiError, apiGet } from '../../core/transport'
import { type AttachmentRef, decodeAttachmentRef, dedupeAttachments } from '../../api/attachments'
import { isWorkspaceMediaPath } from '../../lib/keeper-media'
import { decodeKeeperChatDeliveryProvenance } from '../../keeper-delivery-provenance'
import { dedupeHistoryToolRows, type InternalViewMode } from './chat-blocks'
import type { ChatEntryKind, ChatHistoryPage, ChatSpeakerAuthority, ChatToolBlock, ChatTranscriptEntry } from './types'
import { isRecord } from '../../lib/type-guards'
import { asFiniteNumber, asNonEmptyString } from '../../lib/json-coerce'
import { decodeChatSurface } from './chat-surface'

function stringifyPayloadField(val: unknown): string | undefined {
  if (val === undefined || val === null) return undefined
  if (typeof val === 'string') return val
  return JSON.stringify(val, null, 2)
}

function mapTraceToolStatus(raw: string | null): string | undefined {
  if (!raw) return undefined
  if (raw === 'ok') return 'completed'
  if (raw === 'err') return 'error'
  if (raw === 'pending') return 'running'
  return raw
}

function decodeAttachmentArray(raw: unknown): readonly AttachmentRef[] {
  if (!Array.isArray(raw)) return []
  const out: AttachmentRef[] = []
  for (const item of raw) {
    const decoded = decodeAttachmentRef(item)
    if (decoded) out.push(decoded)
  }
  return out
}

// Thinking the provider withheld (a redacted block, a trace step without its
// text) has nothing to show, so it adds no thinking: a fold that opens on
// nothing would only say that the model thought.
function decodeHistoryBlocks(rawBlocks: unknown): {
  readonly thinking: readonly string[]
  readonly toolCalls: readonly ChatToolBlock[]
  readonly attachments: readonly AttachmentRef[]
} {
  if (!Array.isArray(rawBlocks)) {
    return { thinking: [], toolCalls: [], attachments: [] }
  }
  const thinking: string[] = []
  const toolCalls: ChatToolBlock[] = []
  const attachments: AttachmentRef[] = []

  for (const block of rawBlocks) {
    if (!isRecord(block)) continue
    const t = asNonEmptyString(block.t)
    if (t === 'thinking') {
      if (block.redacted !== true && typeof block.content === 'string' && block.content.trim()) {
        thinking.push(block.content.trim())
      }
    } else if (t === 'attachment' || t === 'image') {
      const att = decodeAttachmentRef(block)
      if (att) attachments.push(att)
    } else if (t === 'trace' && Array.isArray(block.trace)) {
      for (const step of block.trace) {
        if (!isRecord(step)) continue
        const kind = asNonEmptyString(step.kind)
        if (kind === 'think') {
          if (step.content_withheld !== true && typeof step.text === 'string' && step.text.trim()) {
            thinking.push(step.text.trim())
          }
        } else if (kind === 'reason') {
          const text = typeof step.text === 'string' ? step.text.trim() : ''
          const detail = typeof step.detail === 'string' ? step.detail.trim() : ''
          const combined = [text, detail].filter(Boolean).join('\n')
          if (combined) thinking.push(combined)
        } else if (kind === 'tool') {
          const name = asNonEmptyString(step.name) ?? 'tool'
          const stepAtts = decodeAttachmentArray(step.attachments)
          if (stepAtts.length > 0) attachments.push(...stepAtts)
          toolCalls.push({
            id: asNonEmptyString(step.tool_call_id) ?? undefined,
            executionId: asNonEmptyString(step.execution_id) ?? undefined,
            name,
            args: stringifyPayloadField(step.args),
            result: stringifyPayloadField(step.result),
            ...(asNonEmptyString(step.execution_id) && step.result != null ? { tracePreview: true as const } : {}),
            status: mapTraceToolStatus(asNonEmptyString(step.status)),
            duration: asNonEmptyString(step.dur) ?? undefined,
            ...(stepAtts.length > 0 ? { attachments: stepAtts } : {}),
          })
        }
      }
    }
  }
  return { thinking, toolCalls, attachments }
}

function decodeToolBlocks(raw: Record<string, unknown>): readonly ChatToolBlock[] | undefined {
  const out: ChatToolBlock[] = []
  if (Array.isArray(raw.tool_calls)) {
    for (const tc of raw.tool_calls) {
      if (!isRecord(tc)) continue
      const name = asNonEmptyString(tc.name) ?? asNonEmptyString(tc.tool_name) ?? asNonEmptyString(tc.tool) ?? 'tool'
      const argsVal = tc.args ?? tc.input ?? tc.arguments
      const resVal = tc.result ?? tc.output
      out.push({
        id: asNonEmptyString(tc.id) ?? asNonEmptyString(tc.tool_call_id) ?? undefined,
        executionId: asNonEmptyString(tc.execution_id) ?? undefined,
        name,
        args: stringifyPayloadField(argsVal),
        result: stringifyPayloadField(resVal),
        status: mapTraceToolStatus(asNonEmptyString(tc.status) ?? asNonEmptyString(tc.outcome)),
        duration: asNonEmptyString(tc.dur) ?? undefined,
      })
    }
  } else {
    const toolName = asNonEmptyString(raw.tool_call_name) ?? asNonEmptyString(raw.tool_name)
    if (toolName && (raw.tool_input !== undefined || raw.tool_output !== undefined || raw.tool_result !== undefined)) {
      const argsVal = raw.tool_input ?? raw.args
      const resVal = raw.tool_output ?? raw.tool_result ?? raw.output
      out.push({
        id: asNonEmptyString(raw.tool_call_id) ?? undefined,
        executionId: asNonEmptyString(raw.execution_id) ?? undefined,
        name: toolName,
        args: stringifyPayloadField(argsVal),
        result: stringifyPayloadField(resVal),
        status: mapTraceToolStatus(asNonEmptyString(raw.status)),
      })
    }
  }
  return out.length > 0 ? out : undefined
}

/** The server omits `mentions` when the row names no Keeper, so an absent
 *  key reads as []. Any other value that is not a list of strings is left
 *  unknown (undefined) like a malformed surface, never read as []. */
function decodeHistoryMentions(raw: unknown): readonly string[] | undefined {
  if (raw === undefined) return []
  if (!Array.isArray(raw)) return undefined
  const ids: string[] = []
  for (const item of raw) {
    if (typeof item !== 'string') return undefined
    ids.push(item)
  }
  return ids
}

export function decodeHistoryRow(raw: unknown): ChatTranscriptEntry | null {
  if (!isRecord(raw)) return null
  const id = asNonEmptyString(raw.id)
  if (!id) return null
  const roleRaw = asNonEmptyString(raw.role)
  const stoppedTurn = roleRaw === 'request_failure' && raw.failure_kind === 'cancelled'
  const role: ChatTranscriptEntry['role'] = stoppedTurn ? 'assistant'
    : roleRaw === 'user' || roleRaw === 'assistant' || roleRaw === 'system' || roleRaw === 'tool' || roleRaw === 'request_failure'
      ? roleRaw
      : 'assistant'
  // The row of a stopped turn holds a sentence about the stop, not words of the Keeper.
  const content = typeof raw.content === 'string' && !stoppedTurn ? raw.content : ''
  const retainedImages = Array.isArray(raw.blocks) ? raw.blocks.flatMap((block) =>
    isRecord(block) && block.t === 'image' && isWorkspaceMediaPath(block.src)
      ? [{ path: block.src, caption: asNonEmptyString(block.cap) ?? undefined, workspaceEpoch: currentSessionEpoch() }] : [],
  ) : []
  const ts = asFiniteNumber(raw.ts) ?? Date.now() / 1000
  const decodedBlocks = decodeHistoryBlocks(raw.blocks)
  const directAttachments = decodeAttachmentArray(raw.attachments)
  const mergedAttachments = dedupeAttachments([...directAttachments, ...decodedBlocks.attachments])
  const rawThinking = asNonEmptyString(raw.thinking) ?? asNonEmptyString(raw.reasoning) ?? asNonEmptyString(raw.reasoning_content) ?? undefined
  const thinkingParts: string[] = []
  if (rawThinking) thinkingParts.push(rawThinking)
  for (const part of decodedBlocks.thinking) {
    if (!thinkingParts.includes(part)) thinkingParts.push(part)
  }
  const thinking = thinkingParts.length > 0 ? thinkingParts.join('\n\n') : undefined
  const directToolCalls = decodeToolBlocks(raw) ?? []
  const mergedToolCalls: ChatToolBlock[] = [...directToolCalls]
  if (decodedBlocks.toolCalls.length > 0) {
    const seenExecIds = new Set<string>()
    const seenIdNames = new Set<string>()
    for (let i = 0; i < mergedToolCalls.length; i++) {
      const existing = mergedToolCalls[i]!
      if (existing.executionId) seenExecIds.add(existing.executionId)
      if (existing.id) seenIdNames.add(`${existing.id}\0${existing.name}`)
    }
    for (let i = 0; i < decodedBlocks.toolCalls.length; i++) {
      const bt = decodedBlocks.toolCalls[i]!
      const idNameKey = bt.id ? `${bt.id}\0${bt.name}` : null
      if ((bt.executionId && seenExecIds.has(bt.executionId)) || (idNameKey !== null && seenIdNames.has(idNameKey))) {
        continue
      }
      mergedToolCalls.push(bt)
      if (bt.executionId) seenExecIds.add(bt.executionId)
      if (idNameKey !== null) seenIdNames.add(idNameKey)
    }
  }
  const toolCalls = mergedToolCalls.length > 0 ? mergedToolCalls : undefined
  const autonomousTurn =
    raw.autonomous === true
    || isRecord(raw.autonomous_turn)
    || asNonEmptyString(raw.source) === 'autonomous'
    || asNonEmptyString(raw.turn_kind) === 'autonomous'
    || (isRecord(raw.metadata) && (raw.metadata.autonomous === true || asNonEmptyString(raw.metadata.turn_kind) === 'autonomous'))
  const rawMemory = Array.isArray(raw.memory_recall)
    ? raw.memory_recall
    : Array.isArray(raw.recalled_facts)
      ? raw.recalled_facts
      : null
  const memoryItems = rawMemory
    ? rawMemory
        .map((item) => {
          if (typeof item === 'string') return item.trim()
          if (isRecord(item) && typeof item.claim === 'string') return item.claim.trim()
          return JSON.stringify(item)
        })
        .filter(Boolean)
    : undefined
  const kindRaw = asNonEmptyString(raw.kind)
  const kind: ChatEntryKind | undefined =
    kindRaw === 'tool_call' || kindRaw === 'tool_result' || kindRaw === 'memory_recall' || kindRaw === 'autonomous' || kindRaw === 'system_internal' || kindRaw === 'chat'
      ? kindRaw
      : autonomousTurn
        ? 'autonomous'
        : memoryItems && memoryItems.length > 0 && !content.trim()
          ? 'memory_recall'
          : role === 'tool'
            ? 'tool_result'
            : undefined
  const speakerAuthorityRaw = asNonEmptyString(raw.speaker_authority)?.toLowerCase()
  const speakerAuthority: ChatSpeakerAuthority | null =
    speakerAuthorityRaw === 'owner'
      || speakerAuthorityRaw === 'keeper'
      || speakerAuthorityRaw === 'external'
      || speakerAuthorityRaw === 'agent_session'
      ? speakerAuthorityRaw
      : null
  const speakerName = asNonEmptyString(raw.speaker_name)
  const speakerId = asNonEmptyString(raw.speaker_id)
  const speakerLabel = role === 'user'
    ? speakerName ?? speakerId ?? (speakerAuthority === 'owner' ? 'Operator' : undefined)
    : undefined
  const surface = decodeChatSurface(raw.surface)
  return {
    id,
    role,
    speakerLabel,
    content,
    attachments: mergedAttachments.length > 0 ? mergedAttachments : undefined,
    retainedImages: retainedImages.length > 0 ? retainedImages : undefined,
    thinking,
    ts,
    deliveryProvenance: decodeKeeperChatDeliveryProvenance(raw.delivery_key, raw.transcript_slot).value ?? undefined,
    turnRef: asNonEmptyString(raw.turn_ref) ?? undefined,
    executionId: asNonEmptyString(raw.execution_id) ?? undefined,
    toolName: asNonEmptyString(raw.tool_call_name) ?? asNonEmptyString(raw.tool_name) ?? undefined,
    kind,
    toolCalls,
    memoryItems: memoryItems && memoryItems.length > 0 ? memoryItems : undefined,
    autonomousTurn: autonomousTurn || undefined,
    deliveryState: 'Delivered',
    stoppedTurn: stoppedTurn || undefined,
    speakerAuthority,
    speakerName,
    speakerId,
    surface,
    mentions: decodeHistoryMentions(raw.mentions),
    discordReplyOrigin: role === 'user' && speakerAuthority === 'external' && surface?.kind === 'discord'
      ? decodeDiscordReplyOrigin(raw.surface, raw.external_message_id)
      : null,
  }
}

/** `broadcasts: 'hidden'` asks the server to leave out fleet broadcasts that
 *  name no Keeper and fill the page with other rows. The page then says how
 *  many it left out. Without it the server sends every row. */
export function fetchKeeperChatHistoryPageApi(
  keeper: string,
  cursor?: string,
  limit = 40,
  signal?: AbortSignal,
  broadcasts: InternalViewMode = 'shown',
): Promise<Result<ChatHistoryPage, ApiError>> {
  const params = new URLSearchParams({ limit: String(limit) })
  if (cursor) params.set('cursor', cursor)
  if (broadcasts === 'hidden') params.set('broadcasts', 'hidden')
  return apiGet<ChatHistoryPage>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/chat/history/page?${params.toString()}`,
    {
      signal,
      decode: (raw) => {
        if (!isRecord(raw) || !Array.isArray(raw.messages)) {
          throw new Error('Invalid chat history page')
        }
        const decoded = raw.messages
          .map(decodeHistoryRow)
          .filter((m): m is ChatTranscriptEntry => m !== null)
        const messages = dedupeHistoryToolRows(decoded)
        const omitted = raw.omitted_broadcasts
        if (omitted !== undefined && !(typeof omitted === 'number' && Number.isInteger(omitted) && omitted >= 0)) {
          throw new Error('Invalid chat history page')
        }
        return {
          messages,
          hasMore: raw.has_more === true,
          nextCursor: typeof raw.next_cursor === 'string' && raw.next_cursor.trim() ? raw.next_cursor : null,
          omittedBroadcasts: omitted ?? 0,
        }
      },
    },
  )
}
