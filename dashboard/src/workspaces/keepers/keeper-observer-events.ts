/** Observer events that name a Keeper: its row, its turn preview and its chat. */

import { type ChatFramePosition, observerFramePosition } from '../../lib/keeper-chat-frame-position'
import { decodeOpenActivities } from './turn-open-work'
import { decodeTurnPreparation, decodeTurnWorkContext } from './turn-context'
import type { KeeperActiveTurnPreview, TurnActivity } from './types'
import { isRecord } from '../../lib/type-guards'
import { asFiniteNumber, asNonEmptyString } from '../../lib/json-coerce'
import { decodeOptionalLocationName } from './chat-surface'

// The stream spelling of [Keeper_turn_preview.activity_to_json]. A value this
// dashboard does not know leaves the preview unread.
function streamTurnActivity(raw: unknown): TurnActivity | null {
  switch (raw) {
    case 'preparing':
    case 'waiting':
    case 'streaming':
    case 'tool':
    case 'failed':
      return raw
    default:
      return null
  }
}

function decodeTurnPreview(raw: unknown): KeeperActiveTurnPreview | null {
  if (!isRecord(raw)) return null
  if (typeof raw.status_text !== 'string') return null
  const activity = streamTurnActivity(raw.activity)
  const updatedAt = asFiniteNumber(raw.updated_at_unix)
  if (activity === null || updatedAt === null) return null
  const statusText = raw.status_text
  const textTail = typeof raw.text_tail === 'string' ? raw.text_tail : ''
  const lastTool = asNonEmptyString(raw.last_tool)
  const revision = asFiniteNumber(raw.revision)
  return {
    status_text: statusText,
    activity,
    open_activities: decodeOpenActivities(raw.open_activities),
    preparation: decodeTurnPreparation(raw.preparation),
    work_context: decodeTurnWorkContext(raw.work_context),
    text_tail: textTail,
    last_tool: lastTool,
    last_failure: asNonEmptyString(raw.last_failure),
    runtime_id: asNonEmptyString(raw.runtime_id),
    updated_at_unix: updatedAt,
    revision: revision !== null && Number.isInteger(revision) && revision >= 1 ? revision : null,
  }
}

export function keeperRowName(data: unknown): string | null {
  const payload = observerEventPayload(data)
  return payload ? asNonEmptyString(payload.name) : null
}

export function keeperMemoryEvidenceChanged(event: string, data: unknown, keeper: string): boolean {
  const payload = observerEventPayload(data)
  if (!payload) return false
  switch (payload.type ?? event) {
    case 'keeper_turn_succeeded': return payload.name === keeper
    case 'workspace_dataset_changed': return payload.dataset === 'memory_health' && payload.keeper === keeper
    default: return false
  }
}

export type KeeperObserverChatSignal =
  | {
      readonly kind: 'turn_preview'
      readonly ownerKey: string | null
      readonly preview: KeeperActiveTurnPreview
    }
  | { readonly kind: 'turn_changed' }
  | { readonly kind: 'turn_succeeded'; readonly elapsedMs: number; readonly atUnix: number }
  | { readonly kind: 'chat_appended' }
  | { readonly kind: 'waiting_changed'; readonly queueChanged: boolean }
  | {
      readonly kind: 'chat_operation_event'
      readonly operationId: string
      readonly position: ChatFramePosition | null
      readonly agUiEvent: Record<string, unknown>
    }

/**
 * Pure extractor for shared Observer SSE frames scoped to a single Keeper's
 * Chat view. Handles both flat event records and JSON-RPC `params` envelopes,
 * matching the live OCaml broadcast shapes (`server_turn_preview_broadcast.ml`).
 */
// A shared Observer frame carries its event flat or in a JSON-RPC `params` envelope.
function observerEventPayload(data: unknown): Record<string, unknown> | null {
  return isRecord(data) ? (isRecord(data.params) ? data.params : data) : null
}

function observerEventKeeper(payload: Record<string, unknown>): string | null {
  return asNonEmptyString(payload.keeper_name) ?? asNonEmptyString(payload.keeper) ?? asNonEmptyString(payload.name) ?? asNonEmptyString(payload.agent_name)
}

interface KeeperTurnPreviewEvent {
  readonly keeperName: string
  readonly ownerKey: string
  readonly preview: KeeperActiveTurnPreview
}

/**
 * A turn preview from a shared Observer frame, with the Keeper and the turn
 * it belongs to. For a caller that follows every Keeper;
 * `parseKeeperLiveObserverEvent` is the one for a single Keeper's Chat view.
 */
export function parseKeeperTurnPreviewEvent(eventName: string, data: unknown): KeeperTurnPreviewEvent | null {
  const payload = observerEventPayload(data)
  const keeperName = payload ? observerEventKeeper(payload) : null
  if (keeperName === null) return null
  const signal = parseKeeperLiveObserverEvent(eventName, data, keeperName)
  // A preview that names no turn cannot be laid over one.
  return signal?.kind === 'turn_preview' && signal.ownerKey !== null
    ? { keeperName, ownerKey: signal.ownerKey, preview: signal.preview }
    : null
}

export function parseKeeperLiveObserverEvent(
  eventName: string,
  data: unknown,
  keeperName: string,
): KeeperObserverChatSignal | null {
  const payload = observerEventPayload(data)
  const eventType =
    (payload ? (asNonEmptyString(payload.type) ?? asNonEmptyString(payload.event_type) ?? asNonEmptyString(payload.event)) : null)
    ?? (eventName !== 'message' ? eventName : null)
  if (!eventType) return null

  const rowKeeper = payload ? observerEventKeeper(payload) : null

  // A refresh can only be caused by an event addressed to this Keeper.
  if (rowKeeper !== keeperName) return null

  if (eventType === 'keeper_waiting_inventory_changed') {
    return { kind: 'waiting_changed', queueChanged: payload?.queue_kind === 'chat_operation' }
  }
  if (eventType === 'keeper_chat_appended') {
    if (payload) {
      if (!decodeOptionalLocationName(payload.server_name).ok) return null
      if (!decodeOptionalLocationName(payload.channel_name).ok) return null
    }
    return { kind: 'chat_appended' }
  }
  if (eventType === 'keeper_chat_operation_event' && payload) {
    const operationId = asNonEmptyString(payload.operation_id)
    const agUiEvent = isRecord(payload.ag_ui_event) ? payload.ag_ui_event : null
    if (!operationId || !agUiEvent || !asNonEmptyString(agUiEvent.type)) return null
    const position = observerFramePosition(payload.seq, payload.frame_index)
    if (!position.ok) return null
    return { kind: 'chat_operation_event', operationId, position: position.position, agUiEvent }
  }
  if (eventType === 'keeper_turn_succeeded' && payload) {
    const elapsedMs = asFiniteNumber(payload.elapsed_ms)
    const atUnix = asFiniteNumber(payload.ts_unix)
    if (elapsedMs === null || !Number.isInteger(elapsedMs) || elapsedMs < 0
      || atUnix === null || atUnix <= 0 || !Number.isFinite(new Date(atUnix * 1000).getTime())) return null
    return { kind: 'turn_succeeded', elapsedMs, atUnix }
  }
  if (eventType === 'keeper_turn_changed') return { kind: 'turn_changed' }
  if (eventType === 'keeper_turn_preview_changed' && payload) {
    const obs = isRecord(payload.observation) ? payload.observation : null
    const previewRaw =
      (obs && isRecord(obs.preview) ? obs.preview : null)
      ?? (isRecord(payload.preview) ? payload.preview : null)
    const preview = decodeTurnPreview(previewRaw)
    if (preview) {
      const ownerKey = (obs ? asNonEmptyString(obs.owner_key) : null) ?? asNonEmptyString(payload.owner_key)
      return { kind: 'turn_preview', ownerKey, preview }
    }
    return null
  }
  return null
}
