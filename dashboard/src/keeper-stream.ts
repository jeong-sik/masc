import { sameKeeperResponseOwner, type KeeperResponseOwner, initialKeeperResponseState, keeperResponseEventOf, reduceKeeperResponse, acknowledgeKeeperResponseSequence, type KeeperResponseDecision, type KeeperResponseEvent } from './lib/keeper-response-state'
import { keeperStreamContract } from './keeper-stream-contract'
import {
  sameDeliveryKey,
  type KeeperChatDeliveryKey,
  toolDeliveryBelongsToProducer,
  operationDeliveryProvenance,
  isOperationDeliveryProvenance,
} from './keeper-delivery-provenance'
import {
  keeperTurnOutcomeSuppressesReply,
  normalizeKeeperConversationDetails,
  normalizeKeeperExternalEffectTarget,
} from './keeper-message'
import { projectFinalReplyBlocks, producerReplyBlocks } from './lib/keeper-reply-block-projection'
import type { KeeperChatStreamEvent } from './lib/keeper-chat-stream-contract'
import { currentStoredTokenRevision } from './api/core'
import type { KeeperConversationDetails, KeeperConversationEntry } from './types'
import {
  appendAssistantDelta,
  appendThreadEntry,
  foldToolRowsIntoCanonical,
  promoteAssistantTextToProgress,
  appendAssistantToolTraceArgsDelta,
  setAssistantToolTraceArgsSnapshot,
  appendAssistantToolTraceStep,
  setAssistantThinkingSnapshot,
  setAssistantStreamState,
  updateThreadEntry,
  insertThreadEntryBefore,
  finalizeAssistantEntry,
  markAssistantToolTraceEnded,
  markAssistantToolTraceErrored,
  clearActiveStream,
  activeStreamEntryId,
  activeStreamOperationId,
  activeStreamRequestId,
  getStreamController,
  keeperThreads,
  keeperSending,
  keeperStreamStartedAt,
  liveSendOwnsRequest,
  setRecordValue,
  upsertKeeperToolApproval,
  dropKeeperToolApproval,
} from './keeper-state'
import { isRecord, asNumber, asString } from './components/common/normalize'
import { isInFlightDelivery } from './lib/keeper-delivery'
import {
  nonBlankToolCallId,
} from './tool-call-output-store'
import { updateTrackedKeeperChatAssistantDraft } from './keeper-chat-operations-local'

export const KEEPER_THINKING_DELTA_FLUSH_INTERVAL_MS = 100

const pendingAgentCoreTextBlockIndexes = new Map<string, number>()
type ScheduledFlushHandle = ReturnType<typeof setTimeout>
interface ThinkingPublicationOwner {
  readonly authRevision: number
  readonly deliveryKey: KeeperChatDeliveryKey | null
  readonly targetSource: KeeperConversationEntry['source']
  readonly turnRef: string | null | undefined
}
interface PendingThinkingState {
  responseOwner?: KeeperResponseOwner
  chunks: string[]
  agentCoreBlockIndex?: number
  flushHandle: ScheduledFlushHandle | null
  authoritative: boolean
  publicationOwner: ThinkingPublicationOwner | null
}

const pendingThinkingDeltas = new Map<string, PendingThinkingState>()
const replayedPersistedToolOccurrences = new Map<string, Set<string>>()

function markReplayedPersistedToolOccurrence(
  keeperName: string,
  assistantEntryId: string,
  toolOccurrenceId: string,
): void {
  const key = streamEntryKey(keeperName, assistantEntryId)
  let occurrences = replayedPersistedToolOccurrences.get(key)
  if (!occurrences) {
    occurrences = new Set<string>()
    replayedPersistedToolOccurrences.set(key, occurrences)
  }
  occurrences.add(toolOccurrenceId)
}

function isReplayedPersistedToolOccurrence(
  keeperName: string,
  assistantEntryId: string,
  toolOccurrenceId: string,
): boolean {
  return replayedPersistedToolOccurrences.get(streamEntryKey(keeperName, assistantEntryId))?.has(toolOccurrenceId) ?? false
}

function hasPersistedToolOccurrenceForOperation(
  keeperName: string,
  operationId: string,
  toolCallId: string | undefined,
): boolean {
  if (!toolCallId) return false
  return (keeperThreads.value[keeperName] ?? []).some(entry => entry.role === 'tool'
    && entry.toolCallId === toolCallId
    && entry.deliveryProvenance?.delivery_key.kind === 'operation'
    && entry.deliveryProvenance.delivery_key.operation_id === operationId)
}

/** The reasons a KEEPER_TOOL_RESULT_READY frame is refused, named so callers
 * and tests compare a value instead of a fragment of a sentence. */
export const KEEPER_TOOL_RESULT_REFUSALS = {
  quarantinedOccurrence: 'KEEPER_TOOL_RESULT_READY targets a quarantined tool occurrence',
  providerCorrelationConflict: 'KEEPER_TOOL_RESULT_READY provider correlation conflicts with its server occurrence',
} as const
function sameToolParent(
  parent: KeeperConversationEntry | undefined,
  tool: KeeperConversationEntry,
): boolean {
  if (!parent) return false
  const parentKey = parent.deliveryProvenance?.delivery_key
  const toolKey = tool.toolOwnerKey ?? tool.deliveryProvenance?.delivery_key
  return parentKey ? toolKey !== undefined && (tool.toolOwnerKey !== undefined
    ? sameDeliveryKey(parentKey, tool.toolOwnerKey) : toolDeliveryBelongsToProducer(parentKey, toolKey))
    : toolKey === undefined && tool.toolParentEntryId === parent.id
}

function convergeAcknowledgedTool(keeperName: string, parent: KeeperConversationEntry,
  resource: KeeperConversationEntry, binding: NonNullable<KeeperConversationEntry['toolTranscriptBindings']>[number]): void {
  const entries = keeperThreads.value[keeperName] ?? []
  const canonical = entries.filter(entry => entry.role === 'tool' && entry.id !== resource.id
    && entry.deliveryProvenance?.transcript_slot.kind === 'tool_call'
    && entry.deliveryProvenance.transcript_slot.execution_id === binding.executionId
    && entry.deliveryProvenance.transcript_slot.ordinal === binding.ordinal
    && sameDeliveryKey(entry.deliveryProvenance.delivery_key, binding.deliveryKey))
  if (canonical.length > 1 || canonical.some(entry => entry.toolOccurrenceQuarantined)) {
    updateThreadEntry(keeperName, parent.id, entry => ({ ...entry, toolObservationAuthority: 'unavailable',
      error: 'Acknowledged tool transcript conflicts with canonical history' }))
  } else if (canonical[0]) {
    foldToolRowsIntoCanonical(keeperName, canonical[0].id)
  }
}

function occurrenceContains(
  occurrence: KeeperConversationEntry['toolOccurrence'], scope: number, index: number,
): boolean {
  if (!occurrence) return false
  return occurrence.kind === 'identified' ? occurrence.streamScope === scope && occurrence.blockIndex === index
    : occurrence.coordinates.some(value => value.streamScope === scope && value.blockIndex === index)
}

function streamedToolOccurrenceId(
  keeperName: string,
  assistantEntryId: string,
  streamScope: number,
  blockIndex: number,
): string {
  const entries = keeperThreads.value[keeperName] ?? []
  const parent = entries.find(entry => entry.id === assistantEntryId)
  const existing = entries.find(entry => entry.role === 'tool' && sameToolParent(parent, entry)
    && occurrenceContains(entry.toolOccurrence, streamScope, blockIndex))
  // This is a row key only. Occurrence admission uses typed parent identity and
  // server coordinates, so replacing the parent row does not change ownership.
  return existing?.id ?? `tool-delivery-${assistantEntryId}-stream-${streamScope}-block-${blockIndex}`
}

function isToolOccurrenceQuarantined(
  keeperName: string,
  assistantEntryId: string,
  toolOccurrenceId: string,
): boolean {
  const entries = keeperThreads.value[keeperName] ?? []
  const parent = entries.find(entry => entry.id === assistantEntryId)
  return entries.some(entry => entry.role === 'tool' && entry.id === toolOccurrenceId
    && sameToolParent(parent, entry) && entry.toolOccurrenceQuarantined === true)
}

// AG-UI text messages are delivered at-least-once: a WS/SSE reconnect can
// replay a message's START/CONTENT/END, and an overlapping observer socket can
// re-deliver the same operation event. TEXT_MESSAGE_CONTENT carries a messageId
// but no per-chunk sequence, so the reducer keys idempotency on messageId — a
// completed message is never re-applied, and a re-START of the in-flight message
// restarts its buffer instead of appending on top. The terminal reply is an
// absolute snapshot (already idempotent), which is why only streaming text
// doubled before this guard.
interface TextMessageStreamState {
  activeMessageId: string | null
  endedMessageIds: Set<string>
}

const textMessageStreamStates = new Map<string, TextMessageStreamState>()

function streamEntryKey(keeperName: string, assistantEntryId: string): string {
  return `${keeperName}\u0000${assistantEntryId}`
}

function textMessageStreamState(keeperName: string, assistantEntryId: string): TextMessageStreamState {
  const key = streamEntryKey(keeperName, assistantEntryId)
  let state = textMessageStreamStates.get(key)
  if (!state) {
    state = { activeMessageId: null, endedMessageIds: new Set() }
    textMessageStreamStates.set(key, state)
  }
  return state
}

function textStreamMessageId(value: unknown): string | null {
  return typeof value === 'string' && value ? value : null
}

function clearTextMessageStreamState(keeperName: string, assistantEntryId: string): void {
  const key = streamEntryKey(keeperName, assistantEntryId)
  textMessageStreamStates.delete(key)
  replayedPersistedToolOccurrences.delete(key)
}

function resetUnfinishedRuntimeAttempt(
  keeperName: string,
  assistantEntryId: string,
  runtimeAttempt: KeeperConversationEntry['runtimeAttempt'],
): void {
  const key = streamEntryKey(keeperName, assistantEntryId)
  const pending = pendingThinkingDeltas.get(key)
  if (pending?.flushHandle) cancelStreamFlush(pending.flushHandle)
  pendingThinkingDeltas.delete(key)
  clearPendingAgentCoreTextBlockIndex(keeperName, assistantEntryId)
  const streamState = textMessageStreamState(keeperName, assistantEntryId)
  streamState.activeMessageId = null
  streamState.endedMessageIds = new Set()
  updateThreadEntry(keeperName, assistantEntryId, entry => ({
    ...entry,
    text: '',
    rawText: '',
    runtimeAttempt,
    replyTextProjection: undefined,
    replyBlockSource: undefined,
    blocks: producerReplyBlocks(entry).filter(block => (
      block.t !== 'p' && block.t !== 'thinking'
    )),
    traceSteps: (entry.traceSteps ?? []).filter(step => step.kind === 'tool'),
    details: entry.details
      ? {
          ...entry.details,
          providerMessageId: null,
          modelUsed: null,
          stopReason: null,
          usage: null,
          costUsd: null,
        }
      : entry.details,
    streamState: 'streaming',
    delivery: 'streaming',
    streamContract: keeperStreamContract(
      'sse_event',
      'backend_stream_event',
      { eventName: 'masc.KEEPER_RUNTIME_ATTEMPT_STARTED' },
    ),
  }))
}

function scheduleThinkingFlush(callback: () => void): ScheduledFlushHandle {
  return setTimeout(callback, KEEPER_THINKING_DELTA_FLUSH_INTERVAL_MS)
}

function cancelStreamFlush(handle: ScheduledFlushHandle): void {
  clearTimeout(handle)
}

function sameAgentCoreBlockIndex(left: number | undefined, right: number | undefined): boolean {
  return left === undefined ? right === undefined : left === right
}

function fullPendingThinkingText(pending: PendingThinkingState): string {
  return pending.chunks.join('')
}

const applyingStreamFrames = new Set<string>()

function persistActiveAssistantDraft(keeperName: string, assistantEntryId: string): void {
  if (applyingStreamFrames.has(streamEntryKey(keeperName, assistantEntryId))) return
  const entry = (keeperThreads.value[keeperName] ?? [])
    .find(candidate => candidate.id === assistantEntryId) ?? null
  if (!entry) return
  const deliveryKey = entry.deliveryProvenance?.delivery_key
  if (deliveryKey?.kind !== 'operation') return
  updateTrackedKeeperChatAssistantDraft(deliveryKey.operation_id, entry, keeperThreads.value[keeperName] ?? [])
}

function captureThinkingPublicationOwner(entry: KeeperConversationEntry, authRevision: number): ThinkingPublicationOwner {
  return Object.freeze({ authRevision,
    deliveryKey: entry.deliveryProvenance ? Object.freeze({ ...entry.deliveryProvenance.delivery_key }) : null,
    targetSource: entry.source, turnRef: entry.turnRef })
}

function ownsThinkingPublication(pending: ThinkingPublicationOwner, entry: KeeperConversationEntry | undefined, authRevision: number): boolean {
  return entry !== undefined && entry.role === 'assistant' && pending.authRevision === authRevision
    && entry.source === pending.targetSource && entry.turnRef === pending.turnRef
    && (pending.deliveryKey === null || entry.deliveryProvenance != null
      && sameDeliveryKey(pending.deliveryKey, entry.deliveryProvenance.delivery_key))
}

function flushPendingThinkingDeltas(
  keeperName: string,
  assistantEntryId: string,
  mode: 'commit' | 'preview' = 'commit',
): void {
  const key = streamEntryKey(keeperName, assistantEntryId)
  const pending = pendingThinkingDeltas.get(key)
  if (!pending) return
  if (pending.flushHandle !== null) {
    cancelStreamFlush(pending.flushHandle)
    pending.flushHandle = null
  }
  const before = (keeperThreads.value[keeperName] ?? []).find(entry => entry.id === assistantEntryId)
  if (
    pending.publicationOwner !== null
    && !ownsThinkingPublication(pending.publicationOwner, before, currentStoredTokenRevision())
  ) {
    pendingThinkingDeltas.delete(key)
    return
  }
  const preserveActivity = (): void => {
    if (!pending.authoritative && before) updateThreadEntry(keeperName, assistantEntryId, entry => ({
      ...entry, streamState: before.streamState, delivery: before.delivery,
    }))
  }
  if (mode === 'preview') {
    setAssistantThinkingSnapshot(keeperName, assistantEntryId, fullPendingThinkingText(pending), {
      agentCoreBlockIndex: pending.agentCoreBlockIndex,
      responseOwner: pending.responseOwner,
    })
    preserveActivity()
    persistActiveAssistantDraft(keeperName, assistantEntryId)
    return
  }
  pendingThinkingDeltas.delete(key)
  setAssistantThinkingSnapshot(keeperName, assistantEntryId, fullPendingThinkingText(pending), {
    agentCoreBlockIndex: pending.agentCoreBlockIndex,
      responseOwner: pending.responseOwner,
  })
  preserveActivity()
  persistActiveAssistantDraft(keeperName, assistantEntryId)
}

function flushAllPendingThinkingDeltas(): void {
  for (const key of Array.from(pendingThinkingDeltas.keys())) {
    const [keeperName, assistantEntryId] = key.split('\u0000')
    if (keeperName && assistantEntryId) {
      flushPendingThinkingDeltas(keeperName, assistantEntryId)
    }
  }
}

function enqueueThinkingDelta(
  keeperName: string,
  assistantEntryId: string,
  delta: string,
  meta: { agentCoreBlockIndex?: number; responseOwner?: KeeperResponseOwner; authoritative?: boolean } = {},
): void {
  if (delta.length === 0) return
  const key = streamEntryKey(keeperName, assistantEntryId)
  let pending = pendingThinkingDeltas.get(key)
  if (pending && (!sameKeeperResponseOwner(pending.responseOwner, meta.responseOwner)
    || !sameAgentCoreBlockIndex(pending.agentCoreBlockIndex, meta.agentCoreBlockIndex)
    || pending.authoritative !== (meta.authoritative ?? true))) {
    flushPendingThinkingDeltas(keeperName, assistantEntryId)
    pending = undefined
  }
  if (!pending) {
    const entry = (keeperThreads.value[keeperName] ?? []).find(candidate => candidate.id === assistantEntryId)
    const previous = meta.responseOwner !== undefined && meta.agentCoreBlockIndex !== undefined
      ? entry?.traceSteps?.find(step => step.kind === 'think'
        && sameKeeperResponseOwner(step.responseOwner, meta.responseOwner)
        && sameAgentCoreBlockIndex(step.agentCoreBlockIndex, meta.agentCoreBlockIndex))
      : entry?.traceSteps?.at(-1)
    const prefix = previous?.kind === 'think' && sameKeeperResponseOwner(previous.responseOwner, meta.responseOwner)
      && sameAgentCoreBlockIndex(previous.agentCoreBlockIndex, meta.agentCoreBlockIndex) ? previous.text : ''
    const text = `${prefix}${delta}`
    pending = {
      responseOwner: meta.responseOwner,
      chunks: [text],
      agentCoreBlockIndex: meta.agentCoreBlockIndex,
      flushHandle: null,
      authoritative: meta.authoritative ?? true,
      publicationOwner: entry ? captureThinkingPublicationOwner(entry, currentStoredTokenRevision()) : null,
    }
    pendingThinkingDeltas.set(key, pending)
  } else {
    pending.chunks.push(delta)
  }
  if (pending.flushHandle !== null) return
  pending.flushHandle = scheduleThinkingFlush(() => {
    flushPendingThinkingDeltas(keeperName, assistantEntryId, 'preview')
  })
}

export function _flushPendingKeeperStreamDeltasForTests(): void {
  flushAllPendingThinkingDeltas()
}

export function flushPendingKeeperStreamDeltas(keeperName: string, assistantEntryId: string): void {
  flushPendingThinkingDeltas(keeperName, assistantEntryId)
}

export function _resetKeeperStreamBuffersForTests(): void {
  for (const pending of pendingThinkingDeltas.values()) {
    if (pending.flushHandle !== null) {
      cancelStreamFlush(pending.flushHandle)
    }
  }
  pendingThinkingDeltas.clear()
  pendingAgentCoreTextBlockIndexes.clear()
  textMessageStreamStates.clear()
  replayedPersistedToolOccurrences.clear()
}

export interface KeeperThreadAbortResult {
  readonly keeperName: string
  readonly entryId: string | null
  readonly requestId: string | null
  readonly controllerAborted: boolean
}

function streamProtocolMessage(value: unknown, fallback: string): string {
  if (!isRecord(value)) return fallback
  const kind = asString(value.kind, '').trim()
  const reason = asString(value.reason, '').trim()
  const eventType = asString(value.event_type, '').trim()
  const toolCallId = asString(value.tool_call_id, '').trim()
  const index = typeof value.index === 'number' ? `index=${value.index}` : ''
  return [
    kind || fallback,
    eventType ? `event=${eventType}` : '',
    index,
    toolCallId ? `tool_call_id=${toolCallId}` : '',
    reason,
  ]
    .filter(part => part.trim() !== '')
    .join(' | ')
}

function recordStreamProtocolError(
  keeperName: string,
  assistantEntryId: string,
  message: string,
  target: {
    toolOccurrenceId?: string
    authoritativeQuarantine?: boolean
  } = {},
): void {
  updateThreadEntry(keeperName, assistantEntryId, entry => {
    return { ...entry, error: message }
  })
  const occurrenceId = target.toolOccurrenceId?.trim()
  if (!occurrenceId) return
  const toolEntry = (keeperThreads.value[keeperName] ?? []).find(entry => (
    entry.role === 'tool'
    && entry.id === occurrenceId
    && sameToolParent((keeperThreads.value[keeperName] ?? []).find(parent => parent.id === assistantEntryId), entry)
    && (target.authoritativeQuarantine || entry.executionId == null)
  ))
  if (!toolEntry) return
  markAssistantToolTraceErrored(keeperName, assistantEntryId, toolEntry.id)
  updateThreadEntry(keeperName, toolEntry.id, entry => ({
    ...entry,
    toolCallEnded: target.authoritativeQuarantine ? true : entry.toolCallEnded,
    ...(target.authoritativeQuarantine ? { toolOccurrenceQuarantined: true as const } : {}),
    delivery: 'error',
    streamState: null,
    error: message,
  }))
}

function rememberAgentCoreTextBlockIndex(
  keeperName: string,
  assistantEntryId: string,
  index: number | undefined,
): void {
  if (index === undefined) return
  pendingAgentCoreTextBlockIndexes.set(streamEntryKey(keeperName, assistantEntryId), index)
}

function takeAgentCoreTextBlockIndex(keeperName: string, assistantEntryId: string): number | undefined {
  const key = streamEntryKey(keeperName, assistantEntryId)
  const index = pendingAgentCoreTextBlockIndexes.get(key)
  pendingAgentCoreTextBlockIndexes.delete(key)
  return index
}

function clearPendingAgentCoreTextBlockIndex(keeperName: string, assistantEntryId: string): void {
  pendingAgentCoreTextBlockIndexes.delete(streamEntryKey(keeperName, assistantEntryId))
}

function normalizeStreamUsage(raw: unknown): NonNullable<KeeperConversationDetails['usage']> | null {
  if (!isRecord(raw)) return null
  const usage: NonNullable<KeeperConversationDetails['usage']> = {
    inputTokens: asNumber(raw.input_tokens) ?? null,
    outputTokens: asNumber(raw.output_tokens) ?? null,
    totalTokens: asNumber(raw.total_tokens) ?? null,
  }
  const cacheCreationInputTokens = asNumber(raw.cache_creation_input_tokens)
  const cacheReadInputTokens = asNumber(raw.cache_read_input_tokens)
  const costUsd = asNumber(raw.cost_usd)
  if (cacheCreationInputTokens !== undefined) {
    usage.cacheCreationInputTokens = cacheCreationInputTokens
  }
  if (cacheReadInputTokens !== undefined) {
    usage.cacheReadInputTokens = cacheReadInputTokens
  }
  if (costUsd !== undefined) usage.costUsd = costUsd
  return usage
}

// Delta usage carries cumulative counters for only the fields the wire
// reported, and normalizeStreamUsage null-fills the base trio — so replacing
// the whole usage object would erase the start snapshot with nulls. Overlay
// the reported (non-null) counters onto what is already known, mirroring the
// producer-side replace-fold, and rederive the total from its parts.
function mergeStreamUsage(
  previous: KeeperConversationDetails['usage'],
  next: NonNullable<KeeperConversationDetails['usage']>,
): NonNullable<KeeperConversationDetails['usage']> {
  const merged: NonNullable<KeeperConversationDetails['usage']> = { ...(previous ?? {}) }
  for (const key of [
    'inputTokens',
    'outputTokens',
    'totalTokens',
    'cacheCreationInputTokens',
    'cacheReadInputTokens',
    'costUsd',
  ] as const) {
    const value = next[key]
    if (value !== null && value !== undefined) merged[key] = value
  }
  if (merged.inputTokens != null && merged.outputTokens != null) {
    merged.totalTokens = merged.inputTokens + merged.outputTokens
  }
  return merged
}

function mergeAssistantStreamDetails(
  keeperName: string,
  assistantEntryId: string,
  patch: Partial<KeeperConversationDetails>,
): void {
  updateThreadEntry(keeperName, assistantEntryId, entry => ({
    ...entry,
    details: {
      ...(entry.details ?? {}),
      ...patch,
      usage: patch.usage
        ? mergeStreamUsage(entry.details?.usage, patch.usage)
        : entry.details?.usage ?? null,
      rawPayload: entry.details?.rawPayload,
    },
  }))
}

export function abortKeeperThreadMessage(name: string): KeeperThreadAbortResult | null {
  const keeperName = name.trim()
  if (!keeperName) return null
  const controller = getStreamController(keeperName)
  const entryId = activeStreamEntryId(keeperName)
  const operationId = activeStreamOperationId(keeperName)
  const requestId = activeStreamRequestId(keeperName)
  console.debug(`[keeper-stream] aborting stream for ${keeperName}${entryId ? ` (entry=${entryId})` : ''}${requestId ? ` request=${requestId}` : ''}`)
  if (controller) controller.abort()
  if (entryId) {
    flushPendingThinkingDeltas(keeperName, entryId)
    // A send whose stream ended wrote how it ended on its row, and it can stay
    // listed after that: a failed send reads the stored history before it
    // leaves. A stop pressed then has no response connection to stop, and the
    // row keeps what the send said. The caller still names an accepted
    // operation to the server.
    const row = (keeperThreads.value[keeperName] ?? []).find(entry => entry.id === entryId)
    if (row && isInFlightDelivery(row.delivery)) {
      finalizeAssistantEntry(keeperName, entryId, {
        // Preserve partial content; only the response connection has stopped.
        delivery: 'interrupted',
        streamState: null,
        error: null,
        timestamp: new Date().toISOString(),
      })
    }
    clearPendingAgentCoreTextBlockIndex(keeperName, entryId)
    clearTextMessageStreamState(keeperName, entryId)
  }
  if (operationId) clearActiveStream(keeperName, operationId)
  if (activeStreamEntryId(keeperName) === null) {
    setRecordValue(keeperSending, keeperName, false)
    setRecordValue(keeperStreamStartedAt, keeperName, null)
  }
  return {
    keeperName,
    entryId,
    requestId,
    controllerAborted: Boolean(controller),
  }
}

export interface KeeperOperationTurnEvent {
  operationId: string
  sequence?: number
  event: KeeperChatStreamEvent
}

type KeeperStreamEventSource =
  | { kind: 'direct' }
  | { kind: 'operation'; operationId: string; sequence?: number; observationOnly?: true }

function isToolObservation(event: KeeperChatStreamEvent): boolean {
  switch (event.type) {
    case 'TOOL_CALL_START':
    case 'TOOL_CALL_ARGS':
    case 'TOOL_CALL_END': return true
    case 'CUSTOM':
      if (event.name === 'masc.KEEPER_TOOL_CALL_ADMITTED' || event.name === 'masc.KEEPER_TOOL_CALL_ARGS_REPLACED' || event.name === 'masc.KEEPER_TOOL_RESULT_READY' || event.name === 'masc.KEEPER_TOOL_TRANSCRIPT_COMMITTED') return true
      // An occurrence-scoped quarantine is authoritative evidence about one
      // tool occurrence; admitting it for a converged turn lets the
      // protocol-error handler mark that occurrence's trace and row errored
      // instead of leaving a replayed late start pending forever.
      return event.name === 'masc.KEEPER_STREAM_PROTOCOL_ERROR'
        && event.value.quarantined_occurrence !== undefined
    default: return false
  }
}

type MatchedFrameTarget =
  | { readonly kind: 'closed' }
  | { readonly kind: 'entry'; readonly entry: KeeperConversationEntry; readonly observationOnly: boolean }

type OperationFrameTarget = { readonly kind: 'absent' } | MatchedFrameTarget

/** The row that holds the reply of one operation. The operation id on the
 * row's delivery provenance is the identity; a row id is not, because server
 * history replaces a client placeholder with a row under a different id. */
function operationReplyRow(
  keeperName: string,
  operationId: string,
): KeeperConversationEntry | undefined {
  const entries = keeperThreads.value[keeperName] ?? []
  // A persisted request_failure is a system row. Both the earlier stream
  // terminal and the Owner's settled_failure close their operation; a late
  // event cannot reopen it or replace an assistant result delivered earlier.
  return [...entries].reverse().find(
    entry =>
      (entry.role === 'assistant' || entry.delivery === 'request_failure')
      && (isOperationDeliveryProvenance(
        entry.deliveryProvenance,
        operationId,
        'terminal_result',
      ) || (entry.delivery === 'request_failure'
        && entry.deliveryProvenance?.transcript_slot.kind === 'settled_failure'
        && sameDeliveryKey(entry.deliveryProvenance.delivery_key,
          { kind: 'operation', operation_id: operationId }))),
  )
}

export type KeeperLiveSendReplyRow =
  | { readonly kind: 'placeholder'; readonly entry: KeeperConversationEntry }
  | { readonly kind: 'replaced'; readonly entry: KeeperConversationEntry }
  | { readonly kind: 'absent' }

/** Which row holds the reply of a send this session issued. The send owns the
 * placeholder it created for as long as that row exists. Server history can
 * replace the placeholder with the stored row of the same operation; from then
 * on the stored row is the reply, found the way [operationReplyRow] finds it
 * for the observer. The frames of the send and the tail that settles it both
 * resolve the row here. */
export function keeperLiveSendReplyRow(
  keeperName: string,
  placeholderEntryId: string,
  operationId: string,
): KeeperLiveSendReplyRow {
  const placeholder = (keeperThreads.value[keeperName] ?? []).find(entry => entry.id === placeholderEntryId)
  if (placeholder) return { kind: 'placeholder', entry: placeholder }
  const stored = operationReplyRow(keeperName, operationId)
  return stored ? { kind: 'replaced', entry: stored } : { kind: 'absent' }
}

/** Which row a frame of one operation belongs to. Both transports resolve
 * through here: the observer broadcast for every frame, the direct response
 * stream once the placeholder it created is gone. */
function operationFrameTarget(
  keeperName: string,
  operationId: string,
  event: KeeperChatStreamEvent,
): OperationFrameTarget {
  const matched = operationReplyRow(keeperName, operationId)
  return matched ? matchedFrameTarget(matched, event) : { kind: 'absent' }
}

function matchedFrameTarget(
  matched: KeeperConversationEntry,
  event: KeeperChatStreamEvent,
): MatchedFrameTarget {
  const outsideLiveDelivery = matched.delivery !== 'queued'
    && matched.delivery !== 'sending'
    && matched.delivery !== 'streaming'
  const observationOnly = outsideLiveDelivery && isToolObservation(event)
  if (outsideLiveDelivery && matched.delivery !== 'interrupted' && !observationOnly) return { kind: 'closed' }
  if (observationOnly && matched.role !== 'assistant') return { kind: 'closed' }
  return { kind: 'entry', entry: matched, observationOnly }
}

function applyOperationFrameToEntry(
  keeperName: string,
  entryId: string,
  operationId: string,
  operation: KeeperOperationTurnEvent,
  observationOnly: boolean,
): string | null {
  const error = applyKeeperStreamEvent(
    keeperName,
    entryId,
    operation.event,
    { kind: 'operation', operationId, sequence: operation.sequence, ...(observationOnly ? { observationOnly: true as const } : {}) },
  )
  if (error && observationOnly) {
    recordStreamProtocolError(keeperName, entryId, error)
  } else if (error) {
    finalizeAssistantEntry(keeperName, entryId, {
      text: `Keeper request failed: ${error}`,
      rawText: error,
      delivery: 'error',
      streamState: null,
      error,
      timestamp: new Date().toISOString(),
    })
  }
  return error
}

/** Apply a server-pushed operation event only to the assistant bubble carrying
 * the exact operation id. Another browser can synthesize the bubble and later
 * fold it into the committed transcript using the same durable identity. */
export function applyKeeperOperationTurnEvent(
  name: string,
  operation: KeeperOperationTurnEvent,
): string | null {
  const keeperName = name.trim()
  const operationId = operation.operationId.trim()
  if (!keeperName || !operationId) return null

  // The server broadcasts every operation event to every session, including the
  // one that issued the send and is already applying the same turn off its own
  // response stream. [delivery] cannot tell the two apart: the direct stream
  // stamps the accepted operation id onto the bubble it is streaming into
  // (keeper-actions [stampPlaceholderRequestId]) and leaves it in 'streaming',
  // which is exactly the state this function treats as "still open, keep
  // writing". Both transports carry the same event: one Option.iter in
  // server_routes_http_keeper_stream hands a single AG-UI event to
  // Keeper_chat_broadcast.operation_event and publish_operation_live_event, so
  // the deltas are byte-identical and TEXT_MESSAGE_CONTENT has no per-chunk
  // sequence to dedupe on (messageId alone cannot: it is per message, not per
  // chunk). Applying both to one bubble appends twice, and the broadcast copy
  // starts after the direct stream has already written some deltas, so the two
  // runs sit out of phase and the operator reads interleaved fragments
  // ("오퍼레이터가 비" + "레이터가 비유/").
  // Live-send ownership already records which request this session is
  // streaming itself, so consult that rather than inferring it from state.
  if (liveSendOwnsRequest(operationId)) return null

  const target = operationFrameTarget(keeperName, operationId, operation.event)
  if (target.kind === 'closed') return null
  // A protocol-error diagnostic carries no stream content. When it is the
  // only or final frame for an operation this session has no bubble for —
  // e.g. a terminal event rejected as malformed during version skew — there
  // is no local operation poll to reconcile it and no later frame is
  // guaranteed, so synthesizing a sending/opening bubble would leave a
  // phantom in-progress response forever. Record diagnostics only on an
  // already matched operation.
  if (
    target.kind === 'absent'
    && operation.event.type === 'CUSTOM'
    && operation.event.name === 'masc.KEEPER_STREAM_PROTOCOL_ERROR'
  ) {
    return null
  }
  const entryId = target.kind === 'entry' ? target.entry.id : `operation-turn-${operationId}`

  if (target.kind === 'absent') {
    appendThreadEntry(keeperName, {
      id: entryId,
      role: 'assistant',
      source: 'direct_assistant',
      label: keeperName,
      text: '',
      rawText: null,
      timestamp: null,
      deliveryProvenance: operationDeliveryProvenance(operationId, 'terminal_result'),
      delivery: 'sending',
      streamState: 'opening',
      streamContract: keeperStreamContract(
        'sse_event',
        'backend_stream_event',
        { eventName: 'keeper_chat_operation_event', requestId: operationId },
      ),
      details: null,
    })
  } else if (target.entry.delivery === 'queued') {
    updateThreadEntry(keeperName, entryId, entry => ({
      ...entry,
      text: '',
      rawText: null,
      delivery: 'sending',
      streamState: 'opening',
    }))
  }

  return applyOperationFrameToEntry(
    keeperName, entryId, operationId, operation,
    target.kind === 'entry' && target.observationOnly,
  )
}

export const KEEPER_LIVE_SEND_ROW_MISSING = 'Keeper response row is missing for its operation'

/** Apply one frame of the direct response stream of a send this session
 * issued, to the row [keeperLiveSendReplyRow] names. Server history can
 * replace the placeholder with the stored row of the same operation while
 * frames are still arriving; live-send ownership discards the broadcast copy
 * of those frames, so this stream is their only carrier. A stored row accepts
 * tool observations and stays closed to response content, exactly as it does
 * for the observer. */
export function applyKeeperLiveSendEvent(
  keeperName: string,
  placeholderEntryId: string,
  operation: KeeperOperationTurnEvent,
): string | null {
  const operationId = operation.operationId
  const reply = keeperLiveSendReplyRow(keeperName, placeholderEntryId, operationId)
  switch (reply.kind) {
    case 'placeholder':
      return applyKeeperStreamEvent(
        keeperName,
        placeholderEntryId,
        operation.event,
        { kind: 'operation', operationId, sequence: operation.sequence },
      )
    case 'absent': return KEEPER_LIVE_SEND_ROW_MISSING
    case 'replaced': {
      const target = matchedFrameTarget(reply.entry, operation.event)
      switch (target.kind) {
        case 'closed': return null
        case 'entry': {
          const error = applyOperationFrameToEntry(
            keeperName, target.entry.id, operationId, operation, target.observationOnly,
          )
          // An observation the stored row refuses is recorded on that row. The
          // turn has already converged, so it does not end the send.
          return target.observationOnly ? null : error
        }
      }
    }
  }
}

/** Admit a stream frame through the reducer event it maps to. A frame that
 * names no response is not gated and leaves the state alone. */
function admitStreamEvent(
  keeperName: string,
  assistantEntryId: string,
  event: KeeperChatStreamEvent,
): KeeperResponseDecision {
  const mapped = keeperResponseEventOf(event)
  if (mapped) return admitResponseEvent(keeperName, assistantEntryId, mapped)
  const entry = (keeperThreads.value[keeperName] ?? []).find(candidate => candidate.id === assistantEntryId)
  return { state: entry?.responseState ?? initialKeeperResponseState, accepted: true, advanced: false, authoritative: false, reopens: false }
}

function admitResponseEvent(
  keeperName: string,
  assistantEntryId: string,
  event: KeeperResponseEvent,
): KeeperResponseDecision {
  const entry = (keeperThreads.value[keeperName] ?? []).find(candidate => candidate.id === assistantEntryId)
  const before = entry?.responseState ?? initialKeeperResponseState
  if (!entry) return { state: before, accepted: false, advanced: false, authoritative: false, reopens: false }
  const decision = reduceKeeperResponse(before, event)
  if (!decision.accepted) return decision
  if (decision.advanced) {
    flushPendingThinkingDeltas(keeperName, assistantEntryId)
    clearPendingAgentCoreTextBlockIndex(keeperName, assistantEntryId)
    clearTextMessageStreamState(keeperName, assistantEntryId)
  }
  // A response that reopens the entry replaces the details of the previous
  // one. Until its own header arrives they stay empty rather than label the
  // new response with the old model, provider id and usage. The reducer
  // decides when an event reopens: content-activity metadata does not.
  if (decision.state !== before) updateThreadEntry(keeperName, assistantEntryId, current => ({
    ...current,
    responseState: decision.state,
    ...(decision.reopens ? {
      replyBlockSource: undefined,
      streamState: 'opening' as const,
      details: current.details ? { ...current.details, providerMessageId: null, modelUsed: null,
        stopReason: null, usage: null, costUsd: null } : current.details,
    } : {}),
  }))
  persistActiveAssistantDraft(keeperName, assistantEntryId)
  return decision
}

/** A frame this view dropped because it could not decode it leaves a hole in
 * the response. The operation ends as failed with the reason on the bubble, so
 * a later terminal frame cannot turn the truncated text into a delivered reply.
 * A response that already finished keeps its terminal state. */
export function failKeeperStreamOperation(
  keeperName: string,
  assistantEntryId: string,
  reason: string,
): void {
  flushPendingThinkingDeltas(keeperName, assistantEntryId)
  if (!admitResponseEvent(keeperName, assistantEntryId, { kind: 'failed' }).accepted) return
  updateThreadEntry(keeperName, assistantEntryId, entry => ({
    ...entry, error: reason, delivery: 'error', streamState: null,
  }))
  persistActiveAssistantDraft(keeperName, assistantEntryId)
}

type ToolArgumentsChange = { kind: 'append'; delta: string } | { kind: 'replace'; text: string }

interface ToolArgumentsTarget {
  toolCallId?: string | null
  toolStreamScope: number
  toolCallBlockIndex: number
}

/** One change to the arguments text of the open tool row a frame names:
 *  TOOL_CALL_ARGS appends, masc.KEEPER_TOOL_CALL_ARGS_REPLACED replaces the
 *  whole text (RFC-agui-1-0-conformance Q5). A frame that names no open row
 *  is a protocol error, except a replayed observation of a persisted row. */
function applyToolArguments(
  keeperName: string,
  assistantEntryId: string,
  source: KeeperStreamEventSource,
  frameName: string,
  target: ToolArgumentsTarget,
  change: ToolArgumentsChange,
): null {
  flushPendingThinkingDeltas(keeperName, assistantEntryId)
  const toolCallId = nonBlankToolCallId(target.toolCallId) ?? undefined
  const toolOccurrenceId = streamedToolOccurrenceId(
    keeperName,
    assistantEntryId,
    target.toolStreamScope,
    target.toolCallBlockIndex,
  )
  const toolEntry = (keeperThreads.value[keeperName] ?? [])
    .find(entry => entry.id === toolOccurrenceId)
  if (!toolEntry) {
    if (
      source.kind === 'operation'
      && source.observationOnly
      && (
        isReplayedPersistedToolOccurrence(keeperName, assistantEntryId, toolOccurrenceId)
        || hasPersistedToolOccurrenceForOperation(keeperName, source.operationId, toolCallId)
      )
    ) {
      return null
    }
    recordStreamProtocolError(
      keeperName,
      assistantEntryId,
      `${frameName} names no open server occurrence`,
      { toolOccurrenceId },
    )
    return null
  }
  if (toolEntry.toolCallEnded) {
    // The occurrence already has an authoritative terminal state (normal
    // END/RESULT or quarantine). Diagnose the late event on the assistant
    // row without rewriting that terminal tool evidence.
    recordStreamProtocolError(
      keeperName,
      assistantEntryId,
      `${frameName} names no open server occurrence`,
    )
    return null
  }
  if (toolCallId && toolEntry.toolCallId && toolEntry.toolCallId !== toolCallId) {
    recordStreamProtocolError(
      keeperName,
      assistantEntryId,
      `${frameName} provider correlation conflicts with its server occurrence`,
      { toolOccurrenceId },
    )
    return null
  }
  if (change.kind === 'replace') {
    const snapshot = change.text
    setAssistantToolTraceArgsSnapshot(keeperName, assistantEntryId, toolEntry.id, snapshot)
    updateThreadEntry(keeperName, toolEntry.id, entry => ({
      ...entry,
      text: snapshot,
      rawText: snapshot,
    }))
  } else if (change.delta) {
    appendAssistantToolTraceArgsDelta(keeperName, assistantEntryId, toolEntry.id, change.delta)
    updateThreadEntry(keeperName, toolEntry.id, entry => ({
      ...entry,
      text: `${entry.text}${change.delta}`,
      rawText: `${entry.rawText ?? entry.text}${change.delta}`,
    }))
  }
  return null
}

export function applyKeeperStreamEvent(
  keeperName: string,
  assistantEntryId: string,
  event: KeeperChatStreamEvent,
  source: KeeperStreamEventSource = { kind: 'direct' },
): string | null {
  const existing = (keeperThreads.value[keeperName] ?? []).find(entry => entry.id === assistantEntryId)
  if (!existing) return null
  const frameKey = streamEntryKey(keeperName, assistantEntryId)
  if (applyingStreamFrames.has(frameKey)) return 'Reentrant Keeper stream frame'
  const beforeSequence = existing.responseState ?? initialKeeperResponseState
  const sequenced = acknowledgeKeeperResponseSequence(beforeSequence, source.kind === 'operation' ? source.sequence : undefined)
  if (!sequenced) return null
  if (sequenced !== beforeSequence) updateThreadEntry(keeperName, assistantEntryId, entry => ({
    ...entry, responseState: sequenced,
  }))
  applyingStreamFrames.add(frameKey)
  let failed = false
  const applyTextDelta = (payload: unknown, authoritative: boolean): void => {
    if (typeof payload !== 'string') return
    if (payload) {
      flushPendingThinkingDeltas(keeperName, assistantEntryId)
      const before = (keeperThreads.value[keeperName] ?? []).find(entry => entry.id === assistantEntryId)
      appendAssistantDelta(keeperName, assistantEntryId, payload)
      if (!authoritative && before) updateThreadEntry(keeperName, assistantEntryId, entry => ({
        ...entry, streamState: before.streamState, delivery: before.delivery,
      }))
      persistActiveAssistantDraft(keeperName, assistantEntryId)
    }
  }
  const markFinalizingIfLive = (eventName: string): void => {
    updateThreadEntry(keeperName, assistantEntryId, entry => {
      if (entry.streamState === null) return entry
      if (entry.delivery !== 'sending' && entry.delivery !== 'streaming') return entry
      return {
        ...entry,
        streamState: 'finalizing',
        delivery: 'streaming',
        streamContract: keeperStreamContract('sse_event', 'backend_stream_event', { eventName }),
      }
    })
  }

  try {
  switch (event.type) {
    case 'RUN_STARTED': {
      // The response head carries the acceptance (metadata.masc); the turn
      // starts with masc.KEEPER_TURN_STARTED (RFC-agui-1-0-conformance D2).
      const acceptance = event.metadata?.masc
      if (!acceptance) return 'Keeper response head is missing its acceptance.'
      const operationId = acceptance.operationId.trim()
      if (!operationId) return 'Keeper operation acceptance is missing operationId.'
      const opState = acceptance.state
      const isTerminalState = opState === 'Succeeded' || opState === 'Failed' || opState === 'Cancelled'
      if (isTerminalState) {
        flushPendingThinkingDeltas(keeperName, assistantEntryId)
        clearTextMessageStreamState(keeperName, assistantEntryId)
      }
      updateThreadEntry(keeperName, assistantEntryId, entry => {
        const deliveryProvenance = entry.deliveryProvenance ?? operationDeliveryProvenance(
          operationId,
          'terminal_result',
        )
        const streamContract = keeperStreamContract(
          'sse_event',
          isTerminalState ? 'backend_terminal_event' : 'backend_stream_event',
          { eventName: 'RUN_STARTED', requestId: operationId },
        )
        if (opState === 'Succeeded') {
          if (!isInFlightDelivery(entry.delivery)) return { ...entry, deliveryProvenance }
          return { ...entry, deliveryProvenance, delivery: 'delivered', streamState: null, streamContract }
        }
        if (opState === 'Failed') {
          if (!isInFlightDelivery(entry.delivery)) return { ...entry, deliveryProvenance }
          return { ...entry, deliveryProvenance, delivery: 'error', streamState: null, streamContract }
        }
        if (opState === 'Cancelled') {
          if (!isInFlightDelivery(entry.delivery)) return { ...entry, deliveryProvenance }
          return { ...entry, deliveryProvenance, delivery: 'cancelled', streamState: null, streamContract }
        }
        if (opState === 'Queued') {
          const canQueue = entry.delivery === 'queued'
            || (entry.delivery === 'sending' && (entry.streamState === null || entry.streamState === 'opening'))
          if (!canQueue) return { ...entry, deliveryProvenance }
          return { ...entry, deliveryProvenance, delivery: 'queued', streamState: null, streamContract }
        }
        // opState === 'Running': only advance queued/unstarted sending rows to opening;
        // never regress active streaming or already-terminal entries.
        const canOpen = entry.delivery === 'queued'
          || (entry.delivery === 'sending' && (entry.streamState === null || entry.streamState === 'opening'))
        if (!canOpen) return { ...entry, deliveryProvenance }
        return { ...entry, deliveryProvenance, delivery: 'sending', streamState: 'opening', streamContract }
      })
      return null
    }
    case 'TEXT_MESSAGE_START': {
      if (!admitStreamEvent(keeperName, assistantEntryId, event).accepted) return null
      const messageId = textStreamMessageId(event.messageId)
      const streamState = textMessageStreamState(keeperName, assistantEntryId)
      if (messageId !== null && streamState.endedMessageIds.has(messageId)) {
        // Replay of a completed message: the transcript already holds its text.
        return null
      }
      if (messageId !== null && messageId === streamState.activeMessageId) {
        // Duplicate in-flight START (reconnect/observer replay): restart this
        // message's buffer so re-sent content re-accumulates identically instead
        // of appending on top of the partial text already shown.
        updateThreadEntry(keeperName, assistantEntryId, entry => ({
          ...entry,
          text: '',
          rawText: '',
        }))
      }
      streamState.activeMessageId = messageId
      // Flush any buffered thinking deltas before entering the text phase so a
      // pending scheduled flush cannot run later and revert streamState to
      // 'thinking' after text streaming has begun. Mirrors TEXT_MESSAGE_END and
      // TOOL_CALL_START, which flush at their phase boundaries.
      flushPendingThinkingDeltas(keeperName, assistantEntryId)
      setAssistantStreamState(
        keeperName,
        assistantEntryId,
        'streaming',
        'streaming',
        keeperStreamContract('sse_event', 'backend_stream_event', { eventName: 'TEXT_MESSAGE_START' }),
      )
      return null
    }
    case 'TEXT_MESSAGE_CONTENT': {
      const response = admitStreamEvent(keeperName, assistantEntryId, event)
      if (!response.accepted) return null
      const messageId = textStreamMessageId(event.messageId)
      if (messageId !== null) {
        const streamState = textMessageStreamState(keeperName, assistantEntryId)
        if (streamState.endedMessageIds.has(messageId)) {
          // Content re-delivered after the message ended: already rendered.
          return null
        }
        if (streamState.activeMessageId !== null && streamState.activeMessageId !== messageId) {
          // Content for a different message than the one in flight: stale copy.
          return null
        }
        // Adopt the id when START was coalesced away by the guards above.
        streamState.activeMessageId = messageId
      }
      applyTextDelta(event.delta, response.authoritative)
      return null
    }
    case 'TEXT_MESSAGE_END': {
      if (!admitStreamEvent(keeperName, assistantEntryId, event).accepted) return null
      const messageId = textStreamMessageId(event.messageId)
      if (messageId !== null) {
        const streamState = textMessageStreamState(keeperName, assistantEntryId)
        streamState.endedMessageIds.add(messageId)
        if (streamState.activeMessageId === messageId) streamState.activeMessageId = null
      }
      flushPendingThinkingDeltas(keeperName, assistantEntryId)
      markFinalizingIfLive('TEXT_MESSAGE_END')
      return null
    }
    case 'REASONING_START':
    case 'REASONING_MESSAGE_START':
    case 'REASONING_MESSAGE_END':
    case 'REASONING_END':
      // They open and close one thinking block's reasoning message; its text
      // arrives in REASONING_MESSAGE_CONTENT.
      return null
    case 'REASONING_MESSAGE_CONTENT': {
      const response = admitStreamEvent(keeperName, assistantEntryId, event)
      if (!response.accepted) return null
      if (event.delta) {
        enqueueThinkingDelta(keeperName, assistantEntryId, event.delta, {
          agentCoreBlockIndex: event.thinkingBlockIndex,
          responseOwner: response.state.kind === 'known' ? response.state.current ?? undefined : undefined,
          authoritative: response.authoritative,
        })
      } else {
        setAssistantStreamState(
          keeperName,
          assistantEntryId,
          'thinking',
          'streaming',
          keeperStreamContract('sse_event', 'backend_stream_event', { eventName: 'REASONING_MESSAGE_CONTENT' }),
        )
      }
      return null
    }
    case 'TOOL_CALL_START': {
      if ((keeperThreads.value[keeperName] ?? []).find(entry => entry.id === assistantEntryId)?.toolObservationAuthority === 'unavailable') {
        updateThreadEntry(keeperName, assistantEntryId, entry => ({ ...entry, error: 'Stored tool ownership is unavailable; authoritative recovery is required' }))
        return null
      }

      flushPendingThinkingDeltas(keeperName, assistantEntryId)
      const toolCallId = nonBlankToolCallId(event.toolCallId) ?? undefined
      const toolName = event.toolCallName?.trim()
      const toolOccurrenceId = streamedToolOccurrenceId(
        keeperName,
        assistantEntryId,
        event.toolStreamScope,
        event.toolCallBlockIndex,
      )
      if (!toolName) {
        recordStreamProtocolError(
          keeperName,
          assistantEntryId,
          'TOOL_CALL_START missing toolCallName',
          { toolOccurrenceId },
        )
        return null
      }
      const assistantEntry = (keeperThreads.value[keeperName] ?? [])
        .find(entry => entry.id === assistantEntryId)
      const existingOccurrence = (keeperThreads.value[keeperName] ?? [])
        .find(entry => entry.id === toolOccurrenceId)
      if (existingOccurrence) {
        const providerIdConflict = toolCallId
          && existingOccurrence.toolCallId
          && existingOccurrence.toolCallId !== toolCallId
        if ((existingOccurrence.toolProviderName ?? existingOccurrence.label) !== toolName || providerIdConflict) {
          recordStreamProtocolError(
            keeperName,
            assistantEntryId,
            'TOOL_CALL_START conflicts with an existing server occurrence',
            { toolOccurrenceId },
          )
        }
        return null
      }
      if (source.kind === 'operation' && source.observationOnly && toolCallId) {
        // A journal replay can re-deliver the start of an occurrence the
        // server already persisted: REST history mints its own row ids, so
        // the generated occurrence id above cannot see the durable row and
        // would insert a second streaming occurrence next to it. Correlate
        // on the operation's durable tool-call provenance first.
        if (hasPersistedToolOccurrenceForOperation(keeperName, source.operationId, toolCallId)) {
          markReplayedPersistedToolOccurrence(keeperName, assistantEntryId, toolOccurrenceId)
          return null
        }
      }
      if (!(source.kind === 'operation' && source.observationOnly)) {
        promoteAssistantTextToProgress(keeperName, assistantEntryId, {
          agentCoreBlockIndex: takeAgentCoreTextBlockIndex(keeperName, assistantEntryId),
        })
      }
      const agentCoreBlockIndex = event.toolCallBlockIndex
      const toolOwnerKey = assistantEntry?.deliveryProvenance?.delivery_key
      appendAssistantToolTraceStep(keeperName, assistantEntryId, {
        toolCallId,
        toolOccurrenceId,
        name: toolName,
        agentCoreBlockIndex,
      }, source.kind === 'operation' && source.observationOnly ? 'observation' : 'active')
      // Insert above the live assistant bubble so the final reply text
      // stays the last entry in the transcript.
      insertThreadEntryBefore(keeperName, assistantEntryId, {
        id: toolOccurrenceId,
        role: 'tool',
        source: 'tool_result',
        label: toolName,
        text: '',
        rawText: '',
        timestamp: new Date().toISOString(),
        toolCallId,
        toolCallEnded: false,
        toolProviderName: toolName,
        toolProviderMessageId: event.providerMessageId,
        toolOccurrence: Object.freeze({ kind: 'identified' as const, streamScope: event.toolStreamScope, blockIndex: event.toolCallBlockIndex }),
        ...(toolOwnerKey ? { toolOwnerKey } : { toolParentEntryId: assistantEntryId }),
        deliveryProvenance: null,
        delivery: 'streaming',
        streamState: 'streaming',
        streamContract: keeperStreamContract('sse_event', 'backend_stream_event', { eventName: 'TOOL_CALL_START' }),
        details: null,
      })
      return null
    }
    case 'TOOL_CALL_ARGS':
      return applyToolArguments(keeperName, assistantEntryId, source, 'TOOL_CALL_ARGS', event,
        { kind: 'append', delta: event.delta })
    case 'TOOL_CALL_END': {
      flushPendingThinkingDeltas(keeperName, assistantEntryId)
      const toolCallId = nonBlankToolCallId(event.toolCallId) ?? undefined
      const toolOccurrenceId = streamedToolOccurrenceId(
        keeperName,
        assistantEntryId,
        event.toolStreamScope,
        event.toolCallBlockIndex,
      )
      const toolEntry = (keeperThreads.value[keeperName] ?? [])
        .find(entry => entry.id === toolOccurrenceId)
      if (!toolEntry) {
        if (
          source.kind === 'operation'
          && source.observationOnly
          && (
            isReplayedPersistedToolOccurrence(keeperName, assistantEntryId, toolOccurrenceId)
            || hasPersistedToolOccurrenceForOperation(keeperName, source.operationId, toolCallId)
          )
        ) {
          return null
        }
        recordStreamProtocolError(
          keeperName,
          assistantEntryId,
          'TOOL_CALL_END names no server occurrence',
          { toolOccurrenceId },
        )
        return null
      }
      if (isToolOccurrenceQuarantined(keeperName, assistantEntryId, toolOccurrenceId)) {
        updateThreadEntry(keeperName, toolEntry.id, entry => ({
          ...entry,
          toolCallEnded: true,
        }))
        return null
      }
      if (toolEntry.toolCallEnded) return null
      if (toolCallId && toolEntry.toolCallId && toolEntry.toolCallId !== toolCallId) {
        recordStreamProtocolError(
          keeperName,
          assistantEntryId,
          'TOOL_CALL_END provider correlation conflicts with its server occurrence',
          { toolOccurrenceId },
        )
        return null
      }
      updateThreadEntry(keeperName, toolEntry.id, entry => {
        if (entry.delivery === 'delivered') return { ...entry, toolCallEnded: true }
        return {
          ...entry,
          toolCallEnded: true,
          delivery: 'streaming',
          streamState: 'streaming',
          streamContract: keeperStreamContract('sse_event', 'backend_stream_event', { eventName: 'TOOL_CALL_END' }),
        }
      })
      return null
    }
    case 'CUSTOM': {
      const customEventName: string = event.name
      if (event.name === 'masc.KEEPER_MODEL_CONTENT_ACTIVITY') {
        admitStreamEvent(keeperName, assistantEntryId, event)
        return null
      }
      if (event.name === 'masc.KEEPER_TOOL_TRANSCRIPT_COMMITTED') {
        const { executionId, ordinal } = event.value
        const deliveryKey = Object.freeze({ ...event.value.deliveryKey })
        const entries = keeperThreads.value[keeperName] ?? []
        const parent = entries.find(entry => entry.id === assistantEntryId)
        if (!parent?.deliveryProvenance || parent.toolObservationAuthority === 'unavailable') return null
        if (!toolDeliveryBelongsToProducer(parent.deliveryProvenance.delivery_key, deliveryKey)) return null
        const previous = parent.toolTranscriptBindings ?? []
        if (previous.some(binding => binding.executionId === executionId && (binding.ordinal !== ordinal || !sameDeliveryKey(binding.deliveryKey, deliveryKey))
          || sameDeliveryKey(binding.deliveryKey, deliveryKey) && binding.ordinal === ordinal && binding.executionId !== executionId)) {
          updateThreadEntry(keeperName, assistantEntryId, entry => ({ ...entry, toolObservationAuthority: 'unavailable',
            error: 'Server transcript bindings conflict; authoritative recovery is required' }))
          return null
        }
        const matching = entries.filter(entry => entry.role === 'tool' && sameToolParent(parent, entry) && entry.executionId === executionId)
        if (matching.length > 1) {
          updateThreadEntry(keeperName, assistantEntryId, entry => ({ ...entry, toolObservationAuthority: 'unavailable' }))
          return null
        }
        const resource = matching[0]
        if (resource?.toolOccurrenceQuarantined) {
          updateThreadEntry(keeperName, assistantEntryId, entry => ({ ...entry, toolObservationAuthority: 'unavailable',
            error: 'Acknowledged tool transcript is quarantined under a disputed occurrence' }))
          return null
        }
        const resourceSlot = resource?.deliveryProvenance?.transcript_slot
        if (resource && resourceSlot?.kind === 'tool_call' && (resourceSlot.execution_id !== executionId || resourceSlot.ordinal !== ordinal
          || !sameDeliveryKey(resource!.deliveryProvenance!.delivery_key, deliveryKey))
          || resource?.toolTranscriptOrdinal !== undefined && resource.toolTranscriptOrdinal !== ordinal) {
          updateThreadEntry(keeperName, assistantEntryId, entry => ({ ...entry, toolObservationAuthority: 'unavailable',
            error: 'Server transcript binding contradicts canonical tool ownership' }))
          return null
        }
        updateThreadEntry(keeperName, assistantEntryId, entry => ({ ...entry,
          toolTranscriptBindings: Object.freeze(previous.some(binding => binding.executionId === executionId) ? [...previous]
            : [...previous, Object.freeze({ deliveryKey: deliveryKey, executionId, ordinal })]),
        }))
        if (matching[0]) updateThreadEntry(keeperName, matching[0].id, entry => ({ ...entry,
          toolTranscriptOrdinal: ordinal,
          deliveryProvenance: { delivery_key: deliveryKey, transcript_slot: { kind: 'tool_call', execution_id: executionId, ordinal } },
        }))
        if (resource) convergeAcknowledgedTool(keeperName, parent, resource, { deliveryKey, executionId, ordinal })
        return null
      }
      if (event.name === 'masc.KEEPER_TOOL_CALL_ARGS_REPLACED') {
        return applyToolArguments(keeperName, assistantEntryId, source,
          'masc.KEEPER_TOOL_CALL_ARGS_REPLACED',
          { ...event.value, toolCallId: event.value.providerToolCallId },
          { kind: 'replace', text: event.value.snapshot })
      }
      if (event.name === 'masc.KEEPER_TOOL_CALL_ADMITTED') {
        const value = event.value
        const occurrenceId = streamedToolOccurrenceId(keeperName, assistantEntryId,
          value.toolStreamScope, value.toolCallBlockIndex)
        if (isToolOccurrenceQuarantined(keeperName, assistantEntryId, occurrenceId)) {
          return 'Admission targets a quarantined tool occurrence'
        }
        const entries = keeperThreads.value[keeperName] ?? []
        const tool = entries.find(entry => entry.id === occurrenceId)
        if (!tool) {
          if (
            source.kind === 'operation'
            && source.observationOnly
            && (
              isReplayedPersistedToolOccurrence(keeperName, assistantEntryId, occurrenceId)
              || hasPersistedToolOccurrenceForOperation(
                keeperName,
                source.operationId,
                nonBlankToolCallId(value.toolCallId) ?? undefined,
              )
            )
          ) {
            return null
          }
          return 'Admission names no streamed server occurrence'
        }
        if ((tool.toolProviderName ?? tool.label) !== value.providerToolName
          || value.toolCallId && tool.toolCallId && value.toolCallId !== tool.toolCallId
          || value.providerMessageId && tool.toolProviderMessageId && value.providerMessageId !== tool.toolProviderMessageId
          || tool.toolAdmittedName !== undefined && tool.toolAdmittedName !== value.toolCallName) {
          return 'Admission conflicts with original provider identity'
        }
        updateThreadEntry(keeperName, occurrenceId, entry => ({ ...entry,
          toolProviderName: value.providerToolName, toolAdmittedName: value.toolCallName,
          label: value.toolCallName,
        }))
        updateThreadEntry(keeperName, assistantEntryId, entry => ({ ...entry,
          traceSteps: entry.traceSteps?.map(step => step.kind === 'tool' && step.toolOccurrenceId === occurrenceId
            ? { ...step, name: value.toolCallName } : step),
        }))
        return null
      }
      if (event.name === 'masc.KEEPER_TOOL_RESULT_READY') {
        if ((keeperThreads.value[keeperName] ?? []).find(entry => entry.id === assistantEntryId)?.toolObservationAuthority === 'unavailable') {
          updateThreadEntry(keeperName, assistantEntryId, entry => ({ ...entry, error: 'Stored tool ownership is unavailable; authoritative recovery is required' }))
          return null
        }
        const rawIsError = (event.value as { readonly isError?: unknown }).isError
        const resultIsError = typeof rawIsError === 'boolean' ? rawIsError : undefined
        const toolCallId = nonBlankToolCallId(event.value.toolCallId) ?? undefined
        const executionId = event.value.executionId
        if (!executionId.trim()) return 'KEEPER_TOOL_RESULT_READY missing executionId'
        const toolOccurrenceId = streamedToolOccurrenceId(
          keeperName,
          assistantEntryId,
          event.value.toolStreamScope,
          event.value.toolCallBlockIndex,
        )
        if (isToolOccurrenceQuarantined(keeperName, assistantEntryId, toolOccurrenceId)) {
          return KEEPER_TOOL_RESULT_REFUSALS.quarantinedOccurrence
        }
        const toolEntry = (keeperThreads.value[keeperName] ?? [])
          .find(entry => entry.id === toolOccurrenceId)
        if (!toolEntry) {
          if (
            source.kind === 'operation'
            && source.observationOnly
            && (
              isReplayedPersistedToolOccurrence(keeperName, assistantEntryId, toolOccurrenceId)
              || hasPersistedToolOccurrenceForOperation(keeperName, source.operationId, toolCallId)
            )
          ) {
            return null
          }
          return 'KEEPER_TOOL_RESULT_READY names no streamed server occurrence'
        }
        const executionOwner = (keeperThreads.value[keeperName] ?? []).find(entry => (
          entry.role === 'tool'
          && entry.id !== toolEntry.id
          && sameToolParent((keeperThreads.value[keeperName] ?? []).find(parent => parent.id === assistantEntryId), entry)
          && entry.executionId === executionId
        ))
        if (toolCallId && toolEntry.toolCallId && toolEntry.toolCallId !== toolCallId) {
          return KEEPER_TOOL_RESULT_REFUSALS.providerCorrelationConflict
        }
        const currentSlot = toolEntry?.deliveryProvenance?.transcript_slot
        if (
          currentSlot?.kind === 'tool_call'
          && currentSlot.execution_id !== executionId
        ) {
          return 'KEEPER_TOOL_RESULT_READY conflicts with the recorded execution_id'
        }
        if (toolEntry.executionId != null) {
          return toolEntry.executionId === executionId
            ? null
            : 'KEEPER_TOOL_RESULT_READY conflicts with the recorded execution_id'
        }
        const committedBinding = (keeperThreads.value[keeperName] ?? []).find(entry => entry.id === assistantEntryId)
          ?.toolTranscriptBindings?.find(binding => binding.executionId === executionId)
        const committedOrdinal = committedBinding?.ordinal
        if (executionOwner) {
          const canonicalSlot = executionOwner.deliveryProvenance?.transcript_slot
          const parentKey = toolEntry.toolOwnerKey ?? toolEntry.deliveryProvenance?.delivery_key
          const canonicalKey = executionOwner.deliveryProvenance?.delivery_key
          // Only the server result binds a planned ordinal to an execution.
          // History alone cannot infer this association from provider correlation.
          if (!parentKey || !canonicalKey || !toolDeliveryBelongsToProducer(parentKey, canonicalKey)
            || canonicalSlot?.kind !== 'tool_call' || canonicalSlot.execution_id !== executionId
            || committedBinding !== undefined && (!sameDeliveryKey(canonicalKey, committedBinding.deliveryKey) || canonicalSlot.ordinal !== committedBinding.ordinal)
            || executionOwner.toolOccurrence !== undefined) {
            return 'KEEPER_TOOL_RESULT_READY execution_id belongs to another tool occurrence'
          }
          if (executionOwner.toolOccurrenceQuarantined === true) {
            return KEEPER_TOOL_RESULT_REFUSALS.quarantinedOccurrence
          }
          if (toolEntry.toolCallId && executionOwner.toolCallId
            && toolEntry.toolCallId !== executionOwner.toolCallId) {
            return KEEPER_TOOL_RESULT_REFUSALS.providerCorrelationConflict
          }
          if (toolCallId && executionOwner.toolCallId && executionOwner.toolCallId !== toolCallId) {
            return KEEPER_TOOL_RESULT_REFUSALS.providerCorrelationConflict
          }
          const entries = keeperThreads.value[keeperName] ?? []
          const parent = entries.find(entry => entry.id === assistantEntryId)
          setRecordValue(keeperThreads, keeperName, entries.filter(entry => entry.id !== toolEntry.id).map(entry => {
            if (entry.id === executionOwner.id) return {
              ...entry, toolOwnerKey: parentKey, toolOccurrence: toolEntry.toolOccurrence, toolCallEnded: true,
            }
            if (entry.role !== 'assistant' || !sameToolParent(entry, executionOwner)
              || !sameToolParent(parent, executionOwner)) return entry
            return { ...entry, traceSteps: entry.traceSteps?.map(step => step.kind === 'tool'
              && (step.toolOccurrenceId === toolEntry.id || step.executionId === executionId)
              ? { ...step, toolOccurrenceId: executionOwner.id, executionId,
                status: resultIsError === true || step.status === 'err' ? 'err' as const : 'ok' as const }
              : step) }
          }))
          return null
        }
        const deliveryProvenance = committedBinding === undefined ? null
          : { delivery_key: committedBinding.deliveryKey,
            transcript_slot: { kind: 'tool_call' as const, execution_id: executionId, ordinal: committedBinding.ordinal } }
        markAssistantToolTraceEnded(
          keeperName,
          assistantEntryId,
          toolEntry.id,
          executionId,
          resultIsError,
        )
        updateThreadEntry(keeperName, toolEntry.id, entry => ({
          ...entry,
          executionId,
          ...(committedOrdinal !== undefined ? { toolTranscriptOrdinal: committedOrdinal } : {}),
          toolCallEnded: true,
          deliveryProvenance,
          delivery: 'delivered',
          streamState: null,
          streamContract: keeperStreamContract(
            'sse_event',
            'backend_stream_event',
            { eventName: 'masc.KEEPER_TOOL_RESULT_READY' },
          ),
        }))
        if (committedBinding) {
          const current = keeperThreads.value[keeperName] ?? []
          const parent = current.find(entry => entry.id === assistantEntryId)
          const resource = current.find(entry => entry.id === toolEntry.id)
          if (parent && resource) convergeAcknowledgedTool(keeperName, parent, resource, committedBinding)
        }
        return null
      }
      if (event.name === 'masc.KEEPER_TURN_STARTED') {
        if (!admitStreamEvent(keeperName, assistantEntryId, event).accepted) return null
        setAssistantStreamState(
          keeperName,
          assistantEntryId,
          'opening',
          'sending',
          keeperStreamContract('sse_event', 'backend_stream_event', { eventName: 'masc.KEEPER_TURN_STARTED' }),
        )
        return null
      }
      // A turn's end is not the run's: a continuation turn can follow, and
      // the run ends with RUN_FINISHED or RUN_ERROR from the record.
      if (event.name === 'masc.KEEPER_TURN_FINISHED' || event.name === 'masc.KEEPER_TURN_FAILED') {
        return null
      }
      if (event.name === 'masc.KEEPER_CONNECTED') {
        return null
      }
      if (event.name === 'masc.KEEPER_RUNTIME_ATTEMPT_STARTED') {
        if (!admitStreamEvent(keeperName, assistantEntryId, event).accepted) return null
        const current = (keeperThreads.value[keeperName] ?? []).find(entry => entry.id === assistantEntryId)
        const value = event.value
        const observed = value?.runtime_id !== undefined && value.attempt_index !== undefined
          ? Object.freeze({ runtimeId: value.runtime_id, index: value.attempt_index }) : undefined
        // An unbound header carries no authority: it cannot revoke an
        // established attempt floor, but it still opens a boundary on a
        // fresh entry so unfinished narrative cannot leak across attempts.
        if (!observed) {
          if (current?.runtimeAttempt) return null
          resetUnfinishedRuntimeAttempt(keeperName, assistantEntryId, undefined)
          return null
        }
        if (observed && current?.runtimeAttempt) {
          if (observed.index < current.runtimeAttempt.index) return null
          if (observed.index === current.runtimeAttempt.index) {
            if (observed.runtimeId !== current.runtimeAttempt.runtimeId) return 'Conflicting runtime attempt identity'
            return null
          }
        }
        resetUnfinishedRuntimeAttempt(keeperName, assistantEntryId, observed)
        return null
      }
      if (event.name === 'masc.KEEPER_PROVIDER_RETRY') {
        const ownsProgress = (entry: KeeperConversationEntry | undefined): boolean => {
          if (!entry) return false
          // A progress-only observation must not regress a response that
          // already carries authored text.
          if (entry.text) return false
          return (entry.delivery === 'sending' || entry.delivery === 'streaming')
            && entry.runtimeAttempt?.runtimeId === event.value.attempt.runtime_id
            && entry.runtimeAttempt.index === event.value.attempt.lane_attempt_index
        }
        const current = (keeperThreads.value[keeperName] ?? []).find(entry => entry.id === assistantEntryId)
        if (!current || !ownsProgress(current)) return null
        const publicationOwner = captureThinkingPublicationOwner(current, currentStoredTokenRevision())
        // Commit earlier reasoning before this later progress observation. Its
        // scheduled preview cannot subsequently republish an older activity.
        flushPendingThinkingDeltas(keeperName, assistantEntryId)
        updateThreadEntry(keeperName, assistantEntryId, entry => {
          if (!ownsProgress(entry) || !ownsThinkingPublication(publicationOwner, entry, currentStoredTokenRevision())) return entry
          return { ...entry, streamState: 'retrying', delivery: 'streaming',
            streamContract: keeperStreamContract('sse_event', 'backend_stream_event', { eventName: 'masc.KEEPER_PROVIDER_RETRY' }) }
        })
        persistActiveAssistantDraft(keeperName, assistantEntryId)
        return null
      }
      if (event.name === 'masc.KEEPER_TOOL_APPROVAL_REQUESTED') {
        const approvalId = event.value.approval_id
        if (typeof approvalId !== 'string' || approvalId.trim() === '') return 'KEEPER_TOOL_APPROVAL_REQUESTED missing approval_id'
        const toolCallId = nonBlankToolCallId(event.value.tool_call_id)
        if (!toolCallId) return 'KEEPER_TOOL_APPROVAL_REQUESTED missing tool_call_id'
        const toolName = event.value.tool_call_name
        const question = event.value.question
        if (!toolName) return 'KEEPER_TOOL_APPROVAL_REQUESTED missing tool_call_name'
        if (!question) return 'KEEPER_TOOL_APPROVAL_REQUESTED missing question'
        upsertKeeperToolApproval(keeperName, {
          approvalId,
          toolCallId,
          toolName,
          args: event.value.args,
          question,
          because: event.value.because ?? '',
          askedAtMs: Date.now(),
          timeoutSec: null,
          answering: false,
          answeredDecision: null,
          answeredOutcome: null,
          settled: false,
        })
        return null
      }
      if (event.name === 'masc.KEEPER_TOOL_APPROVAL_SETTLED') {
        const approvalId = event.value.approval_id
        if (typeof approvalId !== 'string' || approvalId.trim() === '') return 'KEEPER_TOOL_APPROVAL_SETTLED missing approval_id'
        const toolCallId = nonBlankToolCallId(event.value.tool_call_id)
        if (!toolCallId) return 'KEEPER_TOOL_APPROVAL_SETTLED missing tool_call_id'
        const outcome = event.value.outcome
        if (!outcome) return 'KEEPER_TOOL_APPROVAL_SETTLED missing outcome'
        // A settle for a call this view never drew (e.g. answered from another
        // window, or a re-hydrated wait whose REQUESTED predates this view)
        // still retires nothing here; dropping is the no-op it should be.
        dropKeeperToolApproval(keeperName, toolCallId, approvalId)
        return null
      }
      if (event.name === 'masc.KEEPER_STREAM_MESSAGE_START') {
        const response = admitStreamEvent(keeperName, assistantEntryId, event)
        if (!response.accepted) return null
        flushPendingThinkingDeltas(keeperName, assistantEntryId)
        const value = isRecord(event.value) ? event.value : null
        const patch: Partial<KeeperConversationDetails> = {}
        const providerMessageId = asString(value?.provider_message_id)
        const modelUsed = asString(value?.model)
        const usage = normalizeStreamUsage(value?.usage)
        if (providerMessageId) patch.providerMessageId = providerMessageId
        if (modelUsed) patch.modelUsed = modelUsed
        const current = (keeperThreads.value[keeperName] ?? []).find(entry => entry.id === assistantEntryId)?.details
        if (usage) {
          const initial = { ...usage }
          for (const key of Object.keys(initial) as Array<keyof typeof initial>) {
            if (current?.usage?.[key] != null) delete initial[key]
          }
          patch.usage = initial
        }
        if (usage?.costUsd !== undefined && current?.costUsd == null) patch.costUsd = usage.costUsd
        if (Object.keys(patch).length > 0) mergeAssistantStreamDetails(keeperName, assistantEntryId, patch)
        if (response.advanced) setAssistantStreamState(
          keeperName, assistantEntryId, 'streaming', 'streaming',
          keeperStreamContract('sse_event', 'backend_stream_event', { eventName: 'masc.KEEPER_STREAM_MESSAGE_START' }),
        )
        persistActiveAssistantDraft(keeperName, assistantEntryId)
        return null
      }
      if (event.name === 'masc.KEEPER_STREAM_MESSAGE_DELTA') {
        if (!admitStreamEvent(keeperName, assistantEntryId, event).accepted) return null
        flushPendingThinkingDeltas(keeperName, assistantEntryId)
        const value = isRecord(event.value) ? event.value : null
        const patch: Partial<KeeperConversationDetails> = {}
        const stopReason = asString(value?.stop_reason)
        const usage = normalizeStreamUsage(value?.usage)
        if (stopReason) patch.stopReason = stopReason
        if (usage) patch.usage = usage
        if (usage?.costUsd !== undefined) patch.costUsd = usage.costUsd
        if (Object.keys(patch).length > 0) mergeAssistantStreamDetails(keeperName, assistantEntryId, patch)
        if (stopReason) markFinalizingIfLive('masc.KEEPER_STREAM_MESSAGE_DELTA')
        return null
      }
      if (event.name === 'masc.KEEPER_STREAM_MESSAGE_STOP') {
        if (!admitStreamEvent(keeperName, assistantEntryId, event).accepted) return null
        flushPendingThinkingDeltas(keeperName, assistantEntryId)
        markFinalizingIfLive('masc.KEEPER_STREAM_MESSAGE_STOP')
        return null
      }
      if (event.name === 'masc.KEEPER_STREAM_PING') return null
      if (event.name === 'masc.KEEPER_CONTENT_BLOCK_START') {
        flushPendingThinkingDeltas(keeperName, assistantEntryId)
        const value = isRecord(event.value) ? event.value : null
        const agentCoreBlockIndex = asNumber(value?.index)
        const contentType = asString(value?.content_type)
        if (contentType === 'text') {
          rememberAgentCoreTextBlockIndex(keeperName, assistantEntryId, agentCoreBlockIndex)
        }
        return null
      }
      if (event.name === 'masc.KEEPER_CONTENT_BLOCK_STOP') {
        flushPendingThinkingDeltas(keeperName, assistantEntryId)
        return null
      }
      if (event.name === 'masc.KEEPER_THINKING_SNAPSHOT') {
        const response = admitStreamEvent(keeperName, assistantEntryId, event)
        if (!response.accepted) return null
        // Commit old buffered deltas before replacing their exact block.
        flushPendingThinkingDeltas(keeperName, assistantEntryId)
        setAssistantThinkingSnapshot(keeperName, assistantEntryId, event.value.snapshot, {
          agentCoreBlockIndex: event.value.index,
          responseOwner: event.value.response && response.state.kind === 'known'
            ? response.state.current ?? undefined : undefined,
        })
        persistActiveAssistantDraft(keeperName, assistantEntryId)
        return null
      }
      if (event.name === 'masc.KEEPER_STREAM_PROTOCOL_ERROR') {
        flushPendingThinkingDeltas(keeperName, assistantEntryId)
        const quarantinedOccurrence = event.value.quarantined_occurrence
        const toolOccurrenceId = quarantinedOccurrence
          ? streamedToolOccurrenceId(
              keeperName,
              assistantEntryId,
              quarantinedOccurrence.toolStreamScope,
              quarantinedOccurrence.toolCallBlockIndex,
            )
          : undefined
        const message = streamProtocolMessage(event.value, 'stream protocol error')
        recordStreamProtocolError(
          keeperName,
          assistantEntryId,
          message,
          {
            toolOccurrenceId,
            authoritativeQuarantine: quarantinedOccurrence !== undefined,
          },
        )
        return null
      }
      if (event.name === 'masc.KEEPER_THINKING_SIGNATURE_DELTA') {
        return null
      }
      if (event.name === 'masc.KEEPER_MEDIA_DELTA') {
        flushPendingThinkingDeltas(keeperName, assistantEntryId)
        return null
      }
      if (event.name === 'masc.KEEPER_CONTINUATION_CHECKPOINT') {
        flushPendingThinkingDeltas(keeperName, assistantEntryId)
        if (!admitStreamEvent(keeperName, assistantEntryId, event).accepted) return null
        clearTextMessageStreamState(keeperName, assistantEntryId)
        const rawText = isRecord(event.value)
          ? asString(event.value.message, '')
          : ''
        updateThreadEntry(keeperName, assistantEntryId, entry => ({
          ...entry,
          replyTextProjection: undefined,
          replyBlockSource: undefined,
          blocks: [
            ...producerReplyBlocks(entry).filter(block => block.t !== 'status'),
            { t: 'status', kind: 'continuation_checkpoint' },
          ],
          details: {
            ...(entry.details ?? {}),
            turnOutcome: 'continuation_checkpoint',
          },
          text: '',
          rawText: rawText || entry.rawText,
          delivery: 'delivered',
          streamState: null,
          streamContract: keeperStreamContract('sse_event', 'backend_terminal_event', {
            eventName: 'masc.KEEPER_CONTINUATION_CHECKPOINT',
          }),
        }))
        return null
      }
      if (event.name === 'masc.KEEPER_EXTERNAL_EFFECT_COMPLETED') {
        // The reply was already delivered by a terminal surface post, so
        // there is no assistant text — finalize as a terminal control status
        // instead of leaving the entry streaming. The event value names the
        // real delivery target.
        const externalEffectTarget = normalizeKeeperExternalEffectTarget(
          event.value.target,
        )
        flushPendingThinkingDeltas(keeperName, assistantEntryId)
        clearTextMessageStreamState(keeperName, assistantEntryId)
        updateThreadEntry(keeperName, assistantEntryId, entry => ({
          ...entry,
          details: {
            ...(entry.details ?? {}),
            turnOutcome: 'external_effect_completed',
            externalEffectTarget,
          },
          text: '',
          delivery: 'delivered',
          streamState: null,
          streamContract: keeperStreamContract('sse_event', 'backend_terminal_event', {
            eventName: 'masc.KEEPER_EXTERNAL_EFFECT_COMPLETED',
          }),
        }))
        return null
      }
      if (event.name === 'masc.KEEPER_REPLY_DETAILS') {
        flushPendingThinkingDeltas(keeperName, assistantEntryId)
        const details = normalizeKeeperConversationDetails(event.value)
        if (
          !details
          || typeof event.value.reply !== 'string'
          || !details.turnOutcome
          || !details.turnRef
        ) {
          return 'Keeper reply details event is malformed.'
        }
        if (details) {
          updateThreadEntry(keeperName, assistantEntryId, entry => {
            const mergedDetails: KeeperConversationDetails = {
              ...(entry.details ?? {}),
              ...details,
              providerMessageId: details.providerMessageId ?? entry.details?.providerMessageId ?? null,
              modelUsed: details.modelUsed ?? entry.details?.modelUsed ?? null,
              stopReason: details.stopReason ?? entry.details?.stopReason ?? null,
              costUsd: details.costUsd ?? entry.details?.costUsd ?? null,
              usage: details.usage ?? entry.details?.usage ?? null,
            }
            const rawText = entry.replyBlockSource === 'canonical_body'
              ? entry.rawText ?? entry.text
              : mergedDetails.replyText ?? entry.rawText ?? entry.text
            if (keeperTurnOutcomeSuppressesReply(mergedDetails.turnOutcome)) {
              return {
                ...entry,
                details: mergedDetails,
                turnRef: mergedDetails.turnRef ?? entry.turnRef,
                rawText,
                text: '',
                delivery: mergedDetails.turnOutcome === 'no_visible_reply' ? 'no_reply' : 'queued',
                streamState: null,
              }
            }
            const text = rawText
            const projection = projectFinalReplyBlocks(entry, text)
            return {
              ...entry,
              details: mergedDetails,
              turnRef: mergedDetails.turnRef ?? entry.turnRef,
              rawText,
              text,
              ...projection,
            }
          })
        }
        return null
      }
      // A name this build does not draw is not a reason to end the reply.
      // keeper-actions.ts throws on any string returned here, so a server that
      // adds an event the client has not learned yet stops the stream and the
      // answer never lands -- which is what KEEPER_TOOL_APPROVAL_REQUESTED did
      // on 2026-08-24, after #30059 added it on the server and here. The
      // events this file does draw each return null above; reaching this line
      // means the frame carried nothing this view renders, so it is dropped
      // and named once for whoever wires it next.
      console.debug('keeper stream: no view for custom event', customEventName)
      return null
    }
    case 'RUN_FINISHED': {
      flushPendingThinkingDeltas(keeperName, assistantEntryId)
      const finished = admitResponseEvent(keeperName, assistantEntryId, {
        kind: (keeperThreads.value[keeperName] ?? []).find(entry => entry.id === assistantEntryId)?.details?.turnOutcome === 'continuation_checkpoint'
          ? 'checkpoint' : 'terminal',
      })
      clearPendingAgentCoreTextBlockIndex(keeperName, assistantEntryId)
      clearTextMessageStreamState(keeperName, assistantEntryId)
      // A response with a dropped frame stays failed: finishing the stream
      // does not make the missing frame arrive.
      if (!finished.accepted && finished.state.kind === 'known' && finished.state.phase === 'failed') return null
      if (source.kind !== 'operation') return null
      updateThreadEntry(keeperName, assistantEntryId, entry => {
        if (!isOperationDeliveryProvenance(
          entry.deliveryProvenance,
          source.operationId,
          'terminal_result',
        )) {
          return entry
        }
        const delivery =
          event.outcome.type === 'cancelled'
            ? 'cancelled'
            : entry.delivery === 'no_reply'
              || (entry.delivery === 'queued'
                && keeperTurnOutcomeSuppressesReply(entry.details?.turnOutcome))
              ? entry.delivery
              : 'delivered'
        return {
          ...entry,
          delivery,
          streamState: null,
          error: null,
          streamContract: keeperStreamContract(
            'sse_event',
            'backend_terminal_event',
            { eventName: 'RUN_FINISHED', requestId: source.operationId },
          ),
        }
      })
      return null
    }
    case 'RUN_ERROR':
      flushPendingThinkingDeltas(keeperName, assistantEntryId)
      admitStreamEvent(keeperName, assistantEntryId, event)
      clearPendingAgentCoreTextBlockIndex(keeperName, assistantEntryId)
      clearTextMessageStreamState(keeperName, assistantEntryId)
      updateThreadEntry(keeperName, assistantEntryId, entry => {
        const steps = entry.traceSteps
        if (!steps || !steps.some(step => step.kind === 'tool' && step.status === 'pending')) {
          return entry
        }
        return {
          ...entry,
          traceSteps: steps.map(step =>
            step.kind === 'tool' && step.status === 'pending'
              ? { ...step, status: 'err' as const }
              : step),
        }
      })
      return asString(event.message, '').trim() || 'Keeper stream failed'
    default:
      return 'Unsupported Keeper stream event'
  }
  } catch (error) {
    failed = true
    throw error
  } finally {
    try {
      if (!failed && source.kind === 'operation' && source.sequence !== undefined) {
        flushPendingThinkingDeltas(keeperName, assistantEntryId)
        updateThreadEntry(keeperName, assistantEntryId, entry => {
          const state = acknowledgeKeeperResponseSequence(entry.responseState ?? initialKeeperResponseState, source.sequence)
          return state ? { ...entry, responseState: state } : entry
        })
      }
    } finally {
      applyingStreamFrames.delete(frameKey)
    }
    if (!failed) persistActiveAssistantDraft(keeperName, assistantEntryId)
  }
}
