/**
 * Pure Chat 3-Block View State & Structured Collapsible Card Parser (`4 Keepers > Chat`).
 *
 * Implements the 3-block visibility controls:
 * - Thinking: `hidden | collapsed | expanded` (cycled via toolbar or `Alt+T`)
 * - Tools: `hidden | summary | full`
 * - Memory & Internal (Memory Recall + Autonomous Turns): `hidden | shown`
 *
 * Parses raw `<thinking>`/`<thought>` tags, tool call/result payloads, memory recall
 * payloads, and autonomous turn JSON blobs into clean structured blocks instead of raw JSON.
 */

import { Marked } from 'marked'
import { dedupeAttachments, type AttachmentRef } from '../../api/attachments'
import { formatDisplayJson, parseDisplayJson } from '../../lib/display-json'
import type { KeeperNativeToolCompletion, KeeperNativeToolProgress } from '../../lib/keeper-chat-stream-contract'
import { parseToolBlobMarker } from '../../lib/tool-blob-marker'
import { endedOperationId, operationReceiptId, waitingWordsTurn } from './chat-receipts'
import { keepWordsSoFar } from './chat-unanswered'
import { ROUTE_LIMIT_LABEL } from './turn-context'
import { TURN_ACTIVITY_COPY } from '../../lib/copy'
import type { ChatToolBlock, ChatTranscriptEntry, TurnActivity } from './types'
import { asNonEmptyString } from '../../lib/json-coerce'

export type ThinkingViewMode = 'hidden' | 'collapsed' | 'expanded'
export type ToolsViewMode = 'hidden' | 'summary' | 'full'
export type InternalViewMode = 'hidden' | 'shown'

export interface ChatBlockPrefs {
  readonly thinking: ThinkingViewMode
  readonly tools: ToolsViewMode
  readonly internal: InternalViewMode
  readonly cacheHit: InternalViewMode
  /** Fleet broadcasts that name no Keeper, which the server copies into
   *  every Keeper's history. A broadcast that names this Keeper stays shown. */
  readonly broadcast: InternalViewMode
}

export const DEFAULT_CHAT_BLOCK_PREFS: ChatBlockPrefs = Object.freeze({
  thinking: 'collapsed',
  tools: 'summary',
  internal: 'hidden',
  cacheHit: 'hidden',
  broadcast: 'hidden',
})

const STORAGE_KEY = 'masc:keeper-chat-block-prefs:v1'

export function nextThinkingMode(cur: ThinkingViewMode): ThinkingViewMode {
  if (cur === 'hidden') return 'collapsed'
  if (cur === 'collapsed') return 'expanded'
  return 'hidden'
}

export function nextToolsMode(cur: ToolsViewMode): ToolsViewMode {
  if (cur === 'hidden') return 'summary'
  if (cur === 'summary') return 'full'
  return 'hidden'
}

export function nextInternalMode(cur: InternalViewMode): InternalViewMode {
  return cur === 'hidden' ? 'shown' : 'hidden'
}

export function thinkingModeLabel(mode: ThinkingViewMode): string {
  if (mode === 'hidden') return '숨김'
  if (mode === 'collapsed') return '접힘'
  return '펼침'
}

export function toolsModeLabel(mode: ToolsViewMode): string {
  if (mode === 'hidden') return '숨김'
  if (mode === 'summary') return '요약'
  return '전체'
}

export function internalModeLabel(mode: InternalViewMode): string {
  return mode === 'hidden' ? '숨김' : '표시'
}

export function loadChatBlockPrefs(): ChatBlockPrefs {
  if (typeof window === 'undefined') return DEFAULT_CHAT_BLOCK_PREFS
  try {
    const raw = window.localStorage.getItem(STORAGE_KEY)
    if (!raw) return DEFAULT_CHAT_BLOCK_PREFS
    const parsed: unknown = JSON.parse(raw)
    if (typeof parsed !== 'object' || parsed === null) return DEFAULT_CHAT_BLOCK_PREFS
    const rec = parsed as Record<string, unknown>
    const thinking: ThinkingViewMode =
      rec.thinking === 'hidden' || rec.thinking === 'collapsed' || rec.thinking === 'expanded'
        ? rec.thinking
        : DEFAULT_CHAT_BLOCK_PREFS.thinking
    const tools: ToolsViewMode =
      rec.tools === 'hidden' || rec.tools === 'summary' || rec.tools === 'full'
        ? rec.tools
        : DEFAULT_CHAT_BLOCK_PREFS.tools
    const internal: InternalViewMode =
      rec.internal === 'hidden' || rec.internal === 'shown'
        ? rec.internal
        : DEFAULT_CHAT_BLOCK_PREFS.internal
    const cacheHit: InternalViewMode =
      rec.cacheHit === 'hidden' || rec.cacheHit === 'shown'
        ? rec.cacheHit
        : DEFAULT_CHAT_BLOCK_PREFS.cacheHit
    const broadcast: InternalViewMode =
      rec.broadcast === 'hidden' || rec.broadcast === 'shown'
        ? rec.broadcast
        : DEFAULT_CHAT_BLOCK_PREFS.broadcast
    return { thinking, tools, internal, cacheHit, broadcast }
  } catch {
    return DEFAULT_CHAT_BLOCK_PREFS
  }
}

export function saveChatBlockPrefs(prefs: ChatBlockPrefs): void {
  if (typeof window === 'undefined') return
  try {
    window.localStorage.setItem(STORAGE_KEY, JSON.stringify(prefs))
  } catch {
    // ignore storage quota / private mode
  }
}

export interface ParsedChatBlocks {
  readonly thinkingText: string | null
  readonly bodyText: string
  readonly toolBlocks: readonly ChatToolBlock[]
  readonly memoryItems: readonly string[]
  readonly autonomousSummary: string | null
  readonly autonomousDetails: string | null
  readonly isInternalOnly: boolean
  readonly isToolOnly: boolean
}

function tryParseJsonObject(text: string): Record<string, unknown> | null {
  const trimmed = text.trim()
  if (!trimmed.startsWith('{') || !trimmed.endsWith('}')) return null
  try {
    const parsed: unknown = JSON.parse(trimmed)
    return typeof parsed === 'object' && parsed !== null && !Array.isArray(parsed)
      ? (parsed as Record<string, unknown>)
      : null
  } catch {
    return null
  }
}

export function summarizeCompact(value: unknown, maxLen = 110): string {
  if (value === null || value === undefined) return ''
  const raw = typeof value === 'string'
    ? value.replace(/\s+/g, ' ').trim()
    : JSON.stringify(value)
  if (raw.length <= maxLen) return raw
  return `${raw.slice(0, maxLen - 1)}…`
}

// A payload longer than this is read as text: its start is enough for one line.
const PAYLOAD_LINE_PARSE_MAX_CHARS = 8_192
const PAYLOAD_LINE_SCAN_CHARS = 512

function payloadFields(value: unknown, separator: string): string {
  if (Array.isArray(value)) return value.map((item) => payloadFields(item, ', ')).join(' ')
  if (typeof value === 'object' && value !== null) {
    return Object.entries(value).map(([key, item]) => `${key} ${payloadFields(item, ', ')}`).join(separator)
  }
  return String(value)
}

// One line of a tool payload reads its fields as "name value", not its JSON:
// the quotes, braces and colons took a third of the characters a phone row shows.
export function summarizePayloadLine(value: string, maxLen = 110): string {
  const trimmed = value.trim()
  if (trimmed.length <= PAYLOAD_LINE_PARSE_MAX_CHARS && /^[[{]/.test(trimmed)) {
    try {
      const fields = payloadFields(parseDisplayJson(trimmed), ' · ')
      if (fields.trim()) return summarizeCompact(fields, maxLen)
    } catch {
      // Not JSON after all: read it as text below.
    }
  }
  return summarizeCompact(value.slice(0, PAYLOAD_LINE_SCAN_CHARS), maxLen)
}

export function prettyFormatPayload(value: unknown): string {
  if (value === null || value === undefined) return ''
  if (typeof value === 'string') {
    const trimmed = value.trim()
    if ((trimmed.startsWith('{') && trimmed.endsWith('}')) || (trimmed.startsWith('[') && trimmed.endsWith(']'))) {
      try {
        return formatDisplayJson(parseDisplayJson(trimmed))
      } catch {
        return value
      }
    }
    return value
  }
  return JSON.stringify(value, null, 2)
}

export function toolResultMarkdownPreview(content: string): string | null {
  const marker = parseToolBlobMarker(content)
  return marker?.mime.toLowerCase().split(';', 1)[0] === 'text/markdown' && marker.preview.trim()
    ? marker.preview : null
}

const auxiliaryTags = 'think|thinking|thought|reasoning|memory_recall|memory|recalled_memory'
const auxiliaryStart = new RegExp(`\n {0,3}<(?:${auxiliaryTags})>`, 'i')
const auxiliaryBlock = new RegExp(`^ {0,3}<(${auxiliaryTags})>([\\s\\S]*?)</\\1\\s*>`, 'i')

const chatLexer = new Marked().use({
  extensions: [{
    name: 'chatAuxiliary',
    level: 'block',
    start(source) {
      const index = source.search(auxiliaryStart)
      return index >= 0 ? index + 1 : undefined
    },
    tokenizer(source) {
      const match = auxiliaryBlock.exec(source)
      if (!match) return undefined
      const tag = match[1]?.toLowerCase()
      const kind =
        tag === 'think' || tag === 'thinking' || tag === 'thought' || tag === 'reasoning'
          ? 'thinking'
          : 'memory'
      return { type: 'chatAuxiliary', raw: match[0], kind, text: (match[2] ?? '').trim() }
    },
  }],
})

function extractAuxiliaryBlocks(content: string) {
  const thinking: string[] = []
  const memory: string[] = []
  if (!auxiliaryBlock.test(content) && !auxiliaryStart.test(content)) {
    return { thinking, memory, body: content.trim() }
  }
  const body: string[] = []
  for (const token of chatLexer.lexer(content)) {
    if (token.type === 'chatAuxiliary') {
      if (!token.text) continue
      if (token.kind === 'thinking') thinking.push(token.text)
      else memory.push(token.text)
    } else {
      body.push(token.raw)
    }
  }
  return { thinking, memory, body: body.join('').trim() }
}

interface ParsedChatBlocksCacheEntry {
  readonly role: ChatTranscriptEntry['role']
  readonly kind: ChatTranscriptEntry['kind']
  readonly content: string
  readonly thinking: string | undefined
  readonly toolName: string | undefined
  readonly executionId: string | undefined
  readonly toolCalls: readonly ChatToolBlock[] | undefined
  readonly memoryItems: readonly string[] | undefined
  readonly autonomousTurn: boolean | undefined
  readonly parsed: ParsedChatBlocks
}

const parsedChatBlocksCache = new WeakMap<ChatTranscriptEntry, ParsedChatBlocksCacheEntry>()

/**
 * Classifies a `ChatTranscriptEntry` into structured collapsible blocks so raw
 * JSON blobs from Tool Calls/Results, Memory Recall, and Autonomous Turns render
 * as clean cards governed by the 3 toolbar toggles.
 */
export function parseChatMessageBlocks(msg: ChatTranscriptEntry): ParsedChatBlocks {
  const cached = parsedChatBlocksCache.get(msg)
  if (
    cached !== undefined
    && cached.role === msg.role
    && cached.kind === msg.kind
    && cached.content === msg.content
    && cached.thinking === msg.thinking
    && cached.toolName === msg.toolName
    && cached.executionId === msg.executionId
    && cached.toolCalls === msg.toolCalls
    && cached.memoryItems === msg.memoryItems
    && cached.autonomousTurn === msg.autonomousTurn
  ) {
    return cached.parsed
  }
  const parsed = parseChatMessageBlocksUncached(msg)
  parsedChatBlocksCache.set(msg, {
    role: msg.role,
    kind: msg.kind,
    content: msg.content,
    thinking: msg.thinking,
    toolName: msg.toolName,
    executionId: msg.executionId,
    toolCalls: msg.toolCalls,
    memoryItems: msg.memoryItems,
    autonomousTurn: msg.autonomousTurn,
    parsed,
  })
  return parsed
}

function parseChatMessageBlocksUncached(msg: ChatTranscriptEntry): ParsedChatBlocks {
  if (msg.role === 'user') {
    return {
      thinkingText: null,
      bodyText: msg.content,
      toolBlocks: [],
      memoryItems: [],
      autonomousSummary: null,
      autonomousDetails: null,
      isInternalOnly: false,
      isToolOnly: false,
    }
  }

  const auxiliary = extractAuxiliaryBlocks(msg.content)
  const cleanedBody = auxiliary.body

  const thinkingParts = [msg.thinking?.trim(), ...auxiliary.thinking].filter(
    (s): s is string => Boolean(s && s.length > 0),
  )
  const thinkingText = thinkingParts.length > 0 ? thinkingParts.join('\n\n') : null

  const toolBlocks: ChatToolBlock[] = [...(msg.toolCalls ?? [])]
  const memoryItems: string[] = [...(msg.memoryItems ?? []), ...auxiliary.memory]
  let bodyText = cleanedBody
  let autonomousSummary: string | null = null
  let autonomousDetails: string | null = null

  const jsonObj = tryParseJsonObject(cleanedBody)

  // 1. Tool message (`role === 'tool'` or explicit `toolName` or JSON tool payload)
  const isToolEntry =
    msg.role === 'tool'
    || msg.kind === 'tool_call'
    || msg.kind === 'tool_result'
    || (jsonObj !== null && (typeof jsonObj.tool_name === 'string' || typeof jsonObj.tool === 'string') && ('args' in jsonObj || 'input' in jsonObj || 'result' in jsonObj || 'output' in jsonObj))

  if (isToolEntry && toolBlocks.length === 0) {
    const inferredName =
      msg.toolName
      ?? (typeof jsonObj?.tool_name === 'string' ? jsonObj.tool_name : undefined)
      ?? (typeof jsonObj?.tool === 'string' ? jsonObj.tool : undefined)
      ?? 'tool'
    // Persisted `role: "tool"` rows from `keeper_chat_store` store the raw tool
    // input object directly in `content` (e.g. `{"command":"ls","output":"x"}`)
    // without wrapping it in `{ tool_name, args, result }`. Never steal ordinary
    // tool parameter names like `input`/`output`/`result`/`status` from those
    // rows — doing so drops sibling params and blocks lazy `/tool-result` fetch.
    const isExplicitWrapper =
      jsonObj !== null
      && (typeof jsonObj.tool_name === 'string' || typeof jsonObj.tool === 'string')
      && ('args' in jsonObj || 'input' in jsonObj || 'arguments' in jsonObj || 'result' in jsonObj || 'output' in jsonObj)

    let argsVal: unknown
    let resVal: unknown
    let statusStr: string | undefined

    if (msg.role === 'tool' && (msg.toolName || !isExplicitWrapper)) {
      if (jsonObj !== null) {
        argsVal = jsonObj
      } else if (cleanedBody) {
        argsVal = cleanedBody
      }
    } else {
      const explicitArgs = jsonObj ? (jsonObj.args ?? jsonObj.input ?? jsonObj.arguments) : undefined
      const explicitRes = jsonObj ? (jsonObj.result ?? jsonObj.output) : undefined
      argsVal = explicitArgs
      resVal = explicitRes
      if (argsVal === undefined && resVal === undefined) {
        if (jsonObj !== null) {
          if (msg.kind === 'tool_call') {
            argsVal = jsonObj
          } else {
            resVal = jsonObj
          }
        } else if (msg.content) {
          resVal = msg.content
        }
      }
      statusStr = typeof jsonObj?.status === 'string'
        ? jsonObj.status
        : typeof jsonObj?.outcome === 'string'
          ? jsonObj.outcome
          : undefined
    }

    toolBlocks.push({
      executionId: msg.executionId,
      name: inferredName,
      ...(!msg.toolName && inferredName !== 'tool' ? { inferredName: true as const } : {}),
      args: argsVal !== undefined ? prettyFormatPayload(argsVal) : undefined,
      result: typeof resVal === 'string' ? resVal
        : resVal !== undefined ? prettyFormatPayload(resVal) : undefined,
      status: statusStr,
    })
    bodyText = ''
  }

  // 2. Memory recall JSON payload or explicit kind
  if (
    msg.kind === 'memory_recall'
    || (jsonObj !== null && (Array.isArray(jsonObj.memory_recall) || Array.isArray(jsonObj.recalled_facts) || jsonObj.kind === 'memory_recall'))
  ) {
    if (jsonObj) {
      const arr = Array.isArray(jsonObj.memory_recall)
        ? jsonObj.memory_recall
        : Array.isArray(jsonObj.recalled_facts)
          ? jsonObj.recalled_facts
          : Array.isArray(jsonObj.facts)
            ? jsonObj.facts
            : []
      for (const item of arr) {
        if (typeof item === 'string' && item.trim()) memoryItems.push(item.trim())
        else if (typeof item === 'object' && item !== null) {
          const rec = item as Record<string, unknown>
          const claim = typeof rec.claim === 'string' ? rec.claim : summarizeCompact(rec, 160)
          if (claim) memoryItems.push(claim)
        }
      }
      if (memoryItems.length === 0) {
        memoryItems.push(prettyFormatPayload(jsonObj))
      }
    } else if (cleanedBody && memoryItems.length === 0) {
      memoryItems.push(cleanedBody)
    }
    bodyText = ''
  }

  // 3. Autonomous turn payload (`autonomousTurn`, `kind === 'autonomous'`, or JSON `{ turn_kind: 'autonomous' | ... }`)
  const isAutonomous =
    msg.autonomousTurn === true
    || msg.kind === 'autonomous'
    || (jsonObj !== null && (jsonObj.autonomous === true || jsonObj.turn_kind === 'autonomous' || jsonObj.source === 'autonomous'))

  if (isAutonomous) {
    if (jsonObj) {
      const headline =
        (typeof jsonObj.summary === 'string' && jsonObj.summary.trim())
        || (typeof jsonObj.reply === 'string' && jsonObj.reply.trim())
        || (typeof jsonObj.action === 'string' && jsonObj.action.trim())
        || summarizeCompact(jsonObj, 120)
      autonomousSummary = headline
      autonomousDetails = prettyFormatPayload(jsonObj)
      bodyText = ''
    } else {
      autonomousSummary = summarizeCompact(cleanedBody || '자율 턴 기록', 120)
      autonomousDetails = cleanedBody || null
      // Preserve readable assistant prose when the autonomous turn also carries
      // trace tool blocks so default `internal: hidden` never drops the reply.
      if (toolBlocks.length === 0) {
        bodyText = ''
      }
    }
  }

  const isInternalMessage =
    msg.kind === 'memory_recall'
    || msg.kind === 'autonomous'
    || msg.kind === 'system_internal'
    || msg.autonomousTurn === true
    || (msg.role === 'system' && bodyText.length === 0 && (memoryItems.length > 0 || autonomousSummary !== null))

  const isToolOnly =
    bodyText.length === 0
    && thinkingText === null
    && toolBlocks.length > 0
    && memoryItems.length === 0
    && autonomousSummary === null

  const isInternalOnly =
    bodyText.length === 0
    && toolBlocks.length === 0
    && (isInternalMessage || memoryItems.length > 0 || autonomousSummary !== null)

  return {
    thinkingText,
    bodyText,
    toolBlocks,
    memoryItems,
    autonomousSummary,
    autonomousDetails,
    isInternalOnly,
    isToolOnly,
  }
}

/** A fleet broadcast that names no Keeper. The server copies it into every
 *  Keeper as passive context. A broadcast that names this Keeper (stored
 *  with its id in mentions) is the prompt its next turn answers, so it is
 *  not one. Unknown mentions (undefined) are not read as none. */
export function isUnaddressedBroadcast(msg: ChatTranscriptEntry): boolean {
  return msg.surface?.kind === 'broadcast' && msg.mentions !== undefined && msg.mentions.length === 0
}

export function shouldRenderChatEntry(
  msg: ChatTranscriptEntry,
  blocks: ParsedChatBlocks,
  prefs: Pick<ChatBlockPrefs, 'thinking' | 'tools' | 'internal' | 'broadcast'>,
): boolean {
  if (isUnaddressedBroadcast(msg) && prefs.broadcast === 'hidden') return false
  if (msg.errorDetail || msg.stoppedTurn || msg.attachments?.length || msg.retainedImages?.length || msg.deliveryState === 'Streaming') return true
  if (blocks.isInternalOnly && prefs.internal === 'hidden') return false
  if (blocks.isToolOnly && prefs.tools === 'hidden') return false
  const hasVisibleBody = blocks.bodyText.length > 0
  const hasVisibleThinking = blocks.thinkingText !== null && prefs.thinking !== 'hidden'
  const hasVisibleTools = blocks.toolBlocks.length > 0 && prefs.tools !== 'hidden'
  const hasVisibleInternal =
    prefs.internal === 'shown'
    && (blocks.memoryItems.length > 0 || blocks.autonomousSummary !== null)
  return hasVisibleBody || hasVisibleThinking || hasVisibleTools || hasVisibleInternal
}

/**
 * Deduplicates persisted `role: 'tool'` rows against tool calls already decoded
 * from assistant `blocks[].trace[kind=tool]` (or direct `toolCalls`) sharing the
 * same `executionId`.
 *
 * When both rows exist in the history transcript (which happens because
 * `Keeper_chat_store.to_json_array` keeps `Role.Tool` rows alongside assistant
 * trace blocks), we enrich the assistant trace card with any missing `args` or
 * `name` from the `role: 'tool'` row and suppress the redundant `role: 'tool'`
 * row so each tool execution renders as a single card. Standalone `role: 'tool'`
 * rows whose `executionId` does not appear on any assistant row are preserved.
 */
export function dedupeHistoryToolRows(
  entries: readonly ChatTranscriptEntry[],
): readonly ChatTranscriptEntry[] {
  const toolRowByExecId = new Map<string, ChatToolBlock>()
  const toolAttachmentsByExecId = new Map<string, readonly AttachmentRef[]>()
  for (const entry of entries) {
    if (entry.role !== 'tool') continue
    const parsed = parseChatMessageBlocks(entry)
    for (const tb of parsed.toolBlocks) {
      const eid = tb.executionId?.trim() || entry.executionId?.trim()
      if (!eid) continue
      const rowAtts = dedupeAttachments([...(tb.attachments ?? []), ...(entry.attachments ?? [])])
      if (rowAtts.length > 0) {
        toolAttachmentsByExecId.set(eid, dedupeAttachments([...(toolAttachmentsByExecId.get(eid) ?? []), ...rowAtts]))
      }
      const existing = toolRowByExecId.get(eid)
      if (!existing) {
        toolRowByExecId.set(eid, {
          ...tb,
          executionId: eid,
          ...(rowAtts.length > 0 ? { attachments: rowAtts } : {}),
        })
      } else {
        const mergedAtts = dedupeAttachments([...(existing.attachments ?? []), ...rowAtts])
        toolRowByExecId.set(eid, {
          ...existing,
          name: existing.name !== 'tool' ? existing.name : tb.name,
          ...(tb.inferredName ? { inferredName: true as const } : {}),
          ...(tb.tracePreview ? { tracePreview: true as const } : {}),
          args: existing.args ?? tb.args,
          result: existing.result ?? tb.result,
          status: existing.status ?? tb.status,
          duration: existing.duration ?? tb.duration,
          ...(mergedAtts.length > 0 ? { attachments: mergedAtts } : {}),
        })
      }
    }
  }

  const coveredExecIds = new Set<string>()
  const enriched: ChatTranscriptEntry[] = entries.map((entry) => {
    if (entry.role === 'tool' || !entry.toolCalls || entry.toolCalls.length === 0) {
      return entry
    }
    let changed = false
    const liftedAttachments: AttachmentRef[] = []
    const nextToolCalls = entry.toolCalls.map((tc) => {
      const eid = tc.executionId?.trim()
      if (!eid) return tc
      coveredExecIds.add(eid)
      const sibling = toolRowByExecId.get(eid)
      const siblingAtts = toolAttachmentsByExecId.get(eid) ?? []
      if (siblingAtts.length > 0) liftedAttachments.push(...siblingAtts)
      if (!sibling && siblingAtts.length === 0) return tc
      const nextName = tc.name !== 'tool' ? tc.name : (sibling?.name ?? tc.name)
      const nextArgs = tc.args ?? sibling?.args
      const nextResult = tc.result ?? sibling?.result
      const nextStatus = tc.status ?? sibling?.status
      const mergedTcAtts = dedupeAttachments([...(tc.attachments ?? []), ...siblingAtts])
      const nextAttachments = mergedTcAtts.length > 0 ? mergedTcAtts : undefined
      if (
        nextName !== tc.name
        || nextArgs !== tc.args
        || nextResult !== tc.result
        || nextStatus !== tc.status
        || (nextAttachments?.length ?? 0) !== (tc.attachments?.length ?? 0)
      ) {
        changed = true
        return {
          ...tc,
          name: nextName,
          ...(sibling?.inferredName ? { inferredName: true as const } : {}),
          ...(sibling?.tracePreview ? { tracePreview: true as const } : {}),
          args: nextArgs,
          result: nextResult,
          status: nextStatus,
          ...(nextAttachments ? { attachments: nextAttachments } : {}),
        }
      }
      return tc
    })
    if (!changed && liftedAttachments.length === 0) return entry
    const mergedEntryAtts = liftedAttachments.length > 0
      ? dedupeAttachments([...(entry.attachments ?? []), ...liftedAttachments])
      : entry.attachments
    return {
      ...entry,
      toolCalls: nextToolCalls,
      ...(mergedEntryAtts && mergedEntryAtts.length > 0 ? { attachments: mergedEntryAtts } : {}),
    }
  })

  const seenStandaloneToolExecIds = new Set<string>()
  return enriched.filter((entry) => {
    if (entry.role !== 'tool') return true
    const eid =
      entry.executionId?.trim()
      || entry.toolCalls?.find((tc) => tc.executionId?.trim())?.executionId?.trim()
    if (!eid) return true
    if (coveredExecIds.has(eid)) return false
    if (seenStandaloneToolExecIds.has(eid)) return false
    seenStandaloneToolExecIds.add(eid)
    return true
  })
}

// ── Live Stream Tool Matching, Status Labels & Native Tool Formatters ─────

export interface ToolCallMatchRef {
  readonly toolCallId?: string
  readonly streamKey?: string
}

/**
 * Matches a streaming tool call in a turn's `toolCalls` list without cross-
 * contaminating parallel tool calls. Prefers `(toolStreamScope, toolCallBlockIndex)`
 * (`streamKey`), then `toolCallId`.
 */
export function findToolCallIndex(
  list: readonly ChatToolBlock[],
  ref: ToolCallMatchRef,
): number {
  const { streamKey: sk, toolCallId: id } = ref
  if (sk) {
    const byKey = list.findIndex((t) => t.streamKey === sk)
    if (byKey >= 0) return byKey
  }
  if (id) {
    if (sk) {
      // Only one unscoped, non-approval row can adopt a stream key.
      // Reused provider ids cannot order parallel results.
      let candidate = -1
      for (let i = 0; i < list.length; i += 1) {
        const cur = list[i]!
        if (cur.id !== id || cur.streamKey || cur.approval) continue
        if (candidate >= 0) return -1
        candidate = i
      }
      return candidate
    } else {
      // Without a streamKey (e.g. attachment events), scan backwards preferring
      // an in-flight card over an earlier already-settled round with the same
      // sequential provider ID (`call_0`).
      let latestMatch = -1
      for (let i = list.length - 1; i >= 0; i -= 1) {
        const cur = list[i]!
        if (cur.id !== id) continue
        if (
          cur.status === 'running'
          || cur.status === 'awaiting_result'
          || cur.status === 'awaiting_approval'
          || cur.status === 'result_ready'
        ) {
          return i
        }
        if (latestMatch < 0) latestMatch = i
      }
      return latestMatch
    }
  }
  return -1
}

export function upsertStreamToolCall(
  existing: readonly ChatToolBlock[] | undefined,
  ref: ToolCallMatchRef,
  updater: (cur: ChatToolBlock) => ChatToolBlock,
  createIfMissing?: () => ChatToolBlock,
): readonly ChatToolBlock[] {
  const list = [...(existing ?? [])]
  const idx = findToolCallIndex(list, ref)
  if (idx >= 0) {
    list[idx] = updater(list[idx]!)
    return list
  }
  if (createIfMissing) {
    list.push(createIfMissing())
  }
  return list
}

export function toolStatusMeta(
  status: string | undefined,
): { readonly label: string; readonly tone: 'info' | 'warn' | 'ok' | 'bad' } {
  switch (status) {
    case 'running':
    case 'pending':
      return { label: '실행 중', tone: 'info' }
    case 'awaiting_result':
      return { label: '결과 대기', tone: 'info' }
    case 'result_ready':
      return { label: '결과 준비', tone: 'info' }
    case 'awaiting_approval':
      return { label: '승인 대기', tone: 'warn' }
    case 'interrupted':
      return { label: '중단됨', tone: 'bad' }
    case 'error':
    case 'failed':
    case 'err':
    case 'denied':
    case 'rejected':
      return { label: '오류', tone: 'bad' }
    case 'completed':
    case 'ok':
    case 'settled':
      return { label: '완료', tone: 'ok' }
    default:
      return { label: status ? status : '실행됨', tone: 'info' }
  }
}

export function formatNativeProgressLabel(progress: KeeperNativeToolProgress): string | null {
  switch (progress.kind) {
    case 'message_reported':
      return progress.message.trim() ? summarizeCompact(progress.message, 80) : null
    case 'heartbeat_reported':
      return `실행 중 (${progress.elapsed_seconds}s)`
    case 'output_observed':
      return `출력 ${progress.byte_count.toLocaleString('en-US')}B`
    case 'retry_reported': {
      const category = progress.error_category
      return `재시도 ${progress.attempt}/${progress.max_retries}${category ? ` · ${category}` : ''}`
    }
    case 'retry_cleared':
      return '재시도 복구됨'
  }
}

export function formatNativeCompletionSummary(
  completion: KeeperNativeToolCompletion,
): { readonly status: 'completed' | 'error'; readonly summary?: string } {
  const { kind, exit_code: exitCode } = completion
  const isError =
    kind === 'error_reported'
    || kind === 'decline_reported'
    || (completion.kind === 'result_received' && completion.is_error === true)
    || (exitCode !== null && exitCode !== 0)
  const parts: string[] = []
  if (kind === 'error_reported') parts.push('오류 보고됨')
  else if (kind === 'decline_reported') parts.push('거절됨')
  else if (completion.kind === 'unrecognized_status') parts.push(completion.status)
  if (exitCode !== null) parts.push(`exit ${exitCode}`)
  return {
    status: isError ? 'error' : 'completed',
    summary: parts.length > 0 ? parts.join(' · ') : undefined,
  }
}

// ── Delegate Extraction & Hierarchical Transcript Grouping ────────────────

export interface DelegateCardInfo {
  readonly kind: 'delegate' | 'delegate_status' | 'delegate_cancel'
  readonly targetKeeper: string | null
  readonly targetKeepers: readonly string[]
  readonly operationCount: number
  readonly prompt: string | null
  readonly operationId: string | null
  readonly artifactCount: number
  readonly delegateState: string | null
  readonly targetTurnAgeSec: number | null
}

/**
 * Extracts structured Keeper Delegate fields from `masc_keeper_delegate*` tool
 * calls (including `masc_keeper_delegate_status_many` `operations` batches) so
 * the UI renders a clear hierarchical delegation card with target Keeper jumps
 * instead of raw JSON noise.
 */
export function extractDelegateCardInfo(tb: ChatToolBlock): DelegateCardInfo | null {
  const n = tb.name.trim()
  let kind: DelegateCardInfo['kind'] | null = null
  if (n === 'masc_keeper_delegate') kind = 'delegate'
  else if (n === 'masc_keeper_delegate_status' || n === 'masc_keeper_delegate_status_many') kind = 'delegate_status'
  else if (n === 'masc_keeper_delegate_cancel') kind = 'delegate_cancel'
  if (!kind) return null

  const argsObj = tb.args ? tryParseJsonObject(tb.args) : null
  const resObj = tb.result ? tryParseJsonObject(tb.result) : null

  const extractTarget = (obj: Record<string, unknown> | null): string | null => {
    if (!obj) return null
    if (typeof obj.target === 'object' && obj.target !== null && !Array.isArray(obj.target)) {
      const t = obj.target as Record<string, unknown>
      const name = asNonEmptyString(t.name)
      if (name) return name
    }
    return asNonEmptyString(obj.target) ?? asNonEmptyString(obj.keeper_name) ?? asNonEmptyString(obj.delegate)
  }

  const targetSet = new Set<string>()
  const directTarget = extractTarget(argsObj) ?? extractTarget(resObj)
  if (directTarget) targetSet.add(directTarget)

  let operationCount = 0
  let firstBatchOpId: string | null = null
  const opsArrays: unknown[][] = []
  if (argsObj && Array.isArray(argsObj.operations)) opsArrays.push(argsObj.operations)
  if (resObj && Array.isArray(resObj.operations)) opsArrays.push(resObj.operations)
  if (resObj && Array.isArray(resObj.results)) opsArrays.push(resObj.results)

  for (const arr of opsArrays) {
    if (arr.length > operationCount) operationCount = arr.length
    for (const item of arr) {
      if (typeof item !== 'object' || item === null || Array.isArray(item)) continue
      const rec = item as Record<string, unknown>
      const t = extractTarget(rec)
      if (t) targetSet.add(t)
      if (!firstBatchOpId) {
        firstBatchOpId = asNonEmptyString(rec.operation_id) ?? asNonEmptyString(rec.request_id)
      }
    }
  }

  const targetKeepers = Array.from(targetSet)
  const targetKeeper = targetKeepers[0] ?? null
  const prompt =
    (argsObj ? (asNonEmptyString(argsObj.prompt) ?? asNonEmptyString(argsObj.message)) : null)
    ?? (resObj ? asNonEmptyString(resObj.prompt) : null)
  const operationId =
    (argsObj ? (asNonEmptyString(argsObj.operation_id) ?? asNonEmptyString(argsObj.request_id)) : null)
    ?? (resObj ? (asNonEmptyString(resObj.operation_id) ?? asNonEmptyString(resObj.request_id)) : null)
    ?? firstBatchOpId
  if (operationCount === 0 && operationId) operationCount = 1
  const artifactCount =
    argsObj && Array.isArray(argsObj.artifacts) ? argsObj.artifacts.length : 0
  const delegateState =
    (resObj ? (asNonEmptyString(resObj.state) ?? asNonEmptyString(resObj.status)) : null)
    ?? (argsObj ? asNonEmptyString(argsObj.state) : null)
  const targetTurnAgeSec =
    resObj && typeof resObj.target_turn_age_s === 'number' && Number.isFinite(resObj.target_turn_age_s)
      ? Math.max(0, Math.round(resObj.target_turn_age_s))
      : null

  return {
    kind,
    targetKeeper,
    targetKeepers,
    operationCount,
    prompt,
    operationId,
    artifactCount,
    delegateState,
    targetTurnAgeSec,
  }
}

export function formatShortToolLabel(tb: ChatToolBlock): string {
  const del = extractDelegateCardInfo(tb)
  if (del) {
    if (del.kind === 'delegate') return del.targetKeeper ? `위임(@${del.targetKeeper})` : '위임'
    if (del.kind === 'delegate_status') {
      if (del.targetKeepers.length > 1) {
        const shown = del.targetKeepers.slice(0, 2).map((t) => `@${t}`).join(',')
        const rest = del.targetKeepers.length - 2
        return rest > 0 ? `위임조회(${shown} 외 ${rest})` : `위임조회(${shown})`
      }
      if (del.targetKeeper) return `위임조회(@${del.targetKeeper})`
      return del.operationCount > 1 ? `위임조회(${del.operationCount}건)` : '위임조회'
    }
    return del.targetKeeper ? `위임취소(@${del.targetKeeper})` : '위임취소'
  }
  return tb.name
}

/**
 * Summarizes a list of tool blocks into a compact histogram like
 * `"Read ×2 · Grep · 위임(@worker-a)"` (capped cleanly to 4 unique entries).
 */
export function summarizeToolHistogram(blocks: readonly ChatToolBlock[], maxUnique = 4): string {
  const counts = new Map<string, number>()
  for (const tb of blocks) {
    const label = formatShortToolLabel(tb)
    counts.set(label, (counts.get(label) ?? 0) + 1)
  }
  const entries = Array.from(counts.entries())
  const shown = entries.slice(0, maxUnique).map(([label, n]) => (n > 1 ? `${label} ×${n}` : label))
  const rest = entries.length - shown.length
  if (rest > 0) shown.push(`외 ${rest}종`)
  return shown.join(' · ')
}

export interface ParsedTranscriptEntry {
  readonly msg: ChatTranscriptEntry
  readonly blocks: ParsedChatBlocks
}

export type TranscriptDisplayItem =
  | {
      readonly kind: 'message'
      readonly id: string
      readonly entry: ParsedTranscriptEntry
    }
  | {
      readonly kind: 'tool_group'
      readonly id: string
      readonly entries: readonly ParsedTranscriptEntry[]
      readonly toolBlocks: readonly ChatToolBlock[]
      readonly toolSummary: string
      readonly delegateTargets: readonly string[]
    }

/**
 * Collapses runs of consecutive tool-only rows (`isToolOnly`) into structured
 * hierarchical activity groups so multi-tool turns remain calm and scannable.
 * Preserves chronological order and never absorbs user/assistant messages.
 */
export function groupTranscriptEntries(
  entries: readonly ParsedTranscriptEntry[],
): readonly TranscriptDisplayItem[] {
  const out: TranscriptDisplayItem[] = []
  let run: ParsedTranscriptEntry[] = []

  const flushRun = () => {
    if (run.length === 0) return
    const toolBlocks: ChatToolBlock[] = []
    const delegateTargets = new Set<string>()
    for (const item of run) {
      for (const tb of item.blocks.toolBlocks) {
        toolBlocks.push(tb)
        const del = extractDelegateCardInfo(tb)
        if (del) {
          for (const target of del.targetKeepers) {
            delegateTargets.add(target)
          }
        }
      }
    }
    out.push({
      kind: 'tool_group',
      id: `tool-group:${run[0]!.msg.id}`,
      entries: run,
      toolBlocks,
      toolSummary: summarizeToolHistogram(toolBlocks),
      delegateTargets: Array.from(delegateTargets),
    })
    run = []
  }

  for (const entry of entries) {
    if (entry.blocks.isToolOnly && !entry.msg.errorDetail && !entry.msg.stoppedTurn && !entry.msg.retainedImages?.length && !entry.msg.attachments?.length) {
      run.push(entry)
    } else {
      flushRun()
      out.push({
        kind: 'message',
        id: entry.msg.id,
        entry,
      })
    }
  }
  flushRun()
  return out
}

function isUnconfirmedEntry(entry: ChatTranscriptEntry): boolean {
  return (entry.operationId !== undefined && entry.deliveryProvenance === undefined) || (
    entry.deliveryState !== undefined
    && entry.deliveryState !== 'Delivered'
    && entry.deliveryState !== 'Cut_recovered'
  )
}

export function findRecordedOperationReply(
  entries: readonly ChatTranscriptEntry[],
  operationId: string,
  turnRef: string,
): ChatTranscriptEntry | null {
  let match: ChatTranscriptEntry | null = null
  for (const entry of entries) {
    if (entry.role !== 'assistant' || entry.turnRef !== turnRef
      || (operationReceiptId(entry, 'terminal_result') !== operationId
        && waitingWordsTurn(entry) !== turnRef)) continue
    if (match !== null) return null
    match = entry
  }
  return match
}

/**
 * Where the rows on screen begin among the rows just read, or -1 when rows are missing between the two. A chat with no
 * recorded row on screen goes on from the first question there that the Keeper can have read.
 */
export function firstShownIndex(
  read: readonly ChatTranscriptEntry[],
  shown: readonly ChatTranscriptEntry[],
): number {
  const recorded = new Set(shown.filter((entry) => !isUnconfirmedEntry(entry)).map(({ id }) => id))
  if (recorded.size > 0) return read.findIndex(({ id }) => recorded.has(id))
  const asked = shown.find(({ role, deliveryState }) => role === 'user'
    && (deliveryState === 'Delivered' || deliveryState === 'Confirming_delivery'))
  return asked === undefined
    ? 0
    : read.findIndex((entry) => operationReceiptId(entry, 'accepted_user') === asked.operationId)
}

/** If a page with the question could not be read, put its local copy before
 * the first tool or answer from that request. Only stored rows fix the order. */
function joinHistoryRows(rows: readonly ChatTranscriptEntry[]): readonly ChatTranscriptEntry[] {
  const pending = new Map<string, ChatTranscriptEntry>()
  for (const row of rows) {
    if (row.role === 'user' && row.deliveryProvenance === undefined && row.operationId !== undefined) {
      pending.set(row.operationId, row)
    }
  }
  if (pending.size === 0) return dedupeHistoryToolRows(rows)
  const ordered: ChatTranscriptEntry[] = []
  for (const row of rows) {
    const id = row.deliveryProvenance === undefined
      ? row.operationId
      : operationReceiptId(row, 'tool_call', 'tool_delivery', 'terminal_result', 'settled_failure')
    if (id !== undefined) {
      const question = pending.get(id)
      if (question) {
        ordered.push(question)
        pending.delete(id)
      }
      if (row.role === 'user' && row.deliveryProvenance === undefined) continue
    }
    ordered.push(row)
  }
  return dedupeHistoryToolRows(ordered)
}

interface HistoryRead {
  readonly side?: 'earlier' | 'latest'
  readonly streaming?: { readonly operationId: string; readonly executionId: string } | null
  readonly reconciledObserverOpIds?: ReadonlySet<string>
  /** Rows with a turn's last words that are off the screen until their page is read again. */
  readonly putAside?: readonly ChatTranscriptEntry[]
}

/** Either page can bring the receipt for a local question or reply.
 * Keep the file order even when every row of a turn has the same timestamp. */
export function mergeHistoryPage(
  prev: readonly ChatTranscriptEntry[],
  page: readonly ChatTranscriptEntry[],
  { side = 'latest', streaming = null, reconciledObserverOpIds, putAside = [] }: HistoryRead = {},
): readonly ChatTranscriptEntry[] {
  let incoming = page
  if (side === 'earlier') {
    const known = new Set(prev.map((row) => row.id))
    incoming = page.filter((row) => !known.has(row.id))
    if (incoming.length === 0) return prev
  }
  const isRetiredObserverReply = (entry: ChatTranscriptEntry): boolean =>
    entry.role === 'assistant'
    && entry.deliveryProvenance === undefined
    && entry.deliveryState === 'Delivered'
    && entry.operationId !== undefined
    && reconciledObserverOpIds?.has(entry.operationId) === true
  // An authoritative empty latest page (e.g. after `/clear` or `/reset`) drops
  // old persisted entries while retaining local requests awaiting a transcript receipt.
  if (incoming.length === 0) {
    return prev.filter((entry) => isUnconfirmedEntry(entry) && !isRetiredObserverReply(entry))
  }
  // The open stream still writes in its reply, so the reply stays as it is
  // drawn and stands where the history has it. The question is whole once it
  // is stored: its row takes the place of the one drawn when it was sent.
  let stored = incoming
  if (streaming !== null) {
    const localReply = prev.find((entry) => entry.role === 'assistant'
      && entry.operationId === streaming.operationId && entry.deliveryProvenance === undefined)
    const settledFor = (id: string) => incoming.find((entry) => endedOperationId(entry) === id)
    const replyReceipt = settledFor(streaming.operationId) ?? settledFor(streaming.executionId)
    if (localReply) stored = incoming.map((entry) => entry === replyReceipt ? localReply : entry)
  }
  const loadedIds = new Set(incoming.map((row) => row.id))
  const accepted = new Set<string>()
  const settled = new Set<string>()
  const waitingTurns = new Set<string>()
  for (const entry of stored) {
    loadedIds.add(entry.id)
    const waitingTurn = waitingWordsTurn(entry)
    if (waitingTurn !== undefined) waitingTurns.add(waitingTurn)
    const provenance = entry.deliveryProvenance
    if (provenance?.delivery_key.kind !== 'operation') continue
    const operationId = provenance.delivery_key.operation_id
    switch (provenance.transcript_slot.kind) {
      case 'accepted_user': accepted.add(operationId); break
      case 'terminal_result':
      case 'settled_failure': settled.add(operationId); break
    }
  }
  const wordsAreStored = (entry: ChatTranscriptEntry) =>
    entry.operationId !== undefined && entry.deliveryProvenance === undefined && entry.role === 'assistant'
    && entry.turnRef !== undefined && waitingTurns.has(entry.turnRef)
  const keep = (entry: ChatTranscriptEntry) => {
    if (loadedIds.has(entry.id)) return false
    if (entry.operationId === undefined || entry.deliveryProvenance !== undefined) return true
    if (entry.role === 'user') return !accepted.has(entry.operationId)
    if (isRetiredObserverReply(entry)) return false
    if (wordsAreStored(entry) && entry.deliveryState === 'Delivered') return false
    return !settled.has(entry.operationId)
      && (entry.replyOperationId === undefined || !settled.has(entry.replyOperationId))
  }
  // The run that goes on after the approval writes in the same bubble. Until
  // the operation ends the bubble stays, without what the stored row has: the
  // words and the images the model made. The images of a tool are on its card.
  const withoutStoredWords = (entry: ChatTranscriptEntry): ChatTranscriptEntry =>
    wordsAreStored(entry) ? { ...entry, content: '', retainedImages: undefined } : entry
  stored = keepWordsSoFar(stored, [...prev.map(withoutStoredWords), ...putAside])
  if (side === 'earlier') {
    return joinHistoryRows([...stored, ...prev.filter(keep).map(withoutStoredWords)])
  }
  const firstOverlapIdx = prev.findIndex((m) => loadedIds.has(m.id))

  if (firstOverlapIdx >= 0) {
    const earlier = prev.slice(0, firstOverlapIdx).filter(keep).map(withoutStoredWords)
    const trailing = prev
      .slice(firstOverlapIdx)
      .filter((m) => keep(m) && isUnconfirmedEntry(m))
      .map(withoutStoredWords)
    return joinHistoryRows([...earlier, ...stored, ...trailing])
  }

  // No ID overlap (the first page, or a conversation that began anew): keep persisted rows ahead
  // of the new head page and keep in-flight/failed optimistic entries trailing.
  const earlier = prev.filter((m) => keep(m) && !isUnconfirmedEntry(m))
  const trailing = prev.filter((m) => keep(m) && isUnconfirmedEntry(m)).map(withoutStoredWords)
  return joinHistoryRows([...earlier, ...stored, ...trailing])
}

export function formatTurnLaneLabel(lane: string): string {
  switch (lane) {
    case 'autonomous':
    case 'proactive':
      return '자율 턴'
    case 'delegated':
    case 'delegate':
      return '위임 턴'
    case 'schedule':
    case 'scheduled':
      return '예약 턴'
    case 'board':
    case 'board_attention':
      return 'Board 턴'
    case 'chat':
    case 'chat_operation':
    case 'direct':
      return '대화 턴'
    case 'maintenance':
      return '유지보수 턴'
    case 'keepalive':
      return '유지 턴'
    case 'task':
      return '작업 턴'
    case 'verification':
      return '검증 턴'
    case 'internal':
      return '내부 턴'
    default:
      return lane ? `${lane} 턴` : '활성 턴'
  }
}

export function formatTurnActivityLabel(activity: TurnActivity | undefined): {
  readonly label: string
  readonly tone: 'info' | 'warn' | 'bad' | 'brass'
} {
  switch (activity) {
    case undefined:
      return { label: '진행 중', tone: 'info' }
    case 'preparing':
      return { label: TURN_ACTIVITY_COPY.preparing.ko, tone: 'info' }
    case 'waiting':
      return { label: TURN_ACTIVITY_COPY.waiting.ko, tone: 'warn' }
    case 'streaming':
      return { label: TURN_ACTIVITY_COPY.streaming.ko, tone: 'brass' }
    case 'tool':
      return { label: TURN_ACTIVITY_COPY.tool.ko, tone: 'info' }
    case 'failed':
      return { label: TURN_ACTIVITY_COPY.failed.ko, tone: 'bad' }
  }
}

export function formatWaitingSourceLabel(source: string): string {
  switch (source) {
    case 'event_queue_pending':
    case 'event_queue':
      return '이벤트 대기열'
    case 'chat_operation_queued':
      return '대화 대기'
    case 'chat_operation_running':
    case 'chat_operation':
      return '대화 실행'
    case 'hitl_pending':
    case 'approval':
    case 'approval_count':
    case 'approval_detail':
      return '승인 대기'
    case 'schedule_waiting':
      return '예약 대기'
    case 'owner_shutdown':
      return '종료 중'
    case 'operator_pending_confirm':
      return '운영자 확인'
    case 'runtime_quota_spent':
      return ROUTE_LIMIT_LABEL
    case 'read_error':
      return '조회 오류'
    case 'observation_unavailable':
      return '관측 불가'
    case 'delegate':
    case 'keeper_delegate':
      return '위임'
    default:
      return source
  }
}

export function formatElapsedCompact(seconds: number): string {
  const s = Math.max(0, Math.floor(seconds))
  if (s < 60) return `${s}s`
  if (s < 3600) return `${Math.floor(s / 60)}m ${String(s % 60).padStart(2, '0')}s`
  return `${Math.floor(s / 3600)}h ${String(Math.floor((s % 3600) / 60)).padStart(2, '0')}m`
}
