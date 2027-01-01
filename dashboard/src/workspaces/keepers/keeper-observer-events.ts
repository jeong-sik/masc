/** Observer events that name a Keeper: its row, its turn preview and its chat. */

import { type ChatFramePosition, observerFramePosition } from '../../lib/keeper-chat-frame-position'
import { decodeOpenActivities } from './turn-open-work'
import { decodeTurnPreparation, decodeTurnWorkContext } from './turn-context'
import type { KeeperActiveTurnPreview, TurnActivity } from './types'
import { isNonBlank, isRecord } from '../../lib/type-guards'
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

function streamPreparation(raw: Record<string, unknown>) {
  if (raw.startup_preparation == null) return decodeTurnPreparation(raw.preparation)
  if (raw.preparation != null) return null
  const wait = decodeTurnPreparation(raw.startup_preparation)
  return wait?.phase === 'addon_start_wait' ? wait : null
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
    preparation: streamPreparation(raw),
    work_context: decodeTurnWorkContext(raw.work_context),
    text_tail: textTail,
    last_tool: lastTool,
    last_failure: asNonEmptyString(raw.last_failure),
    runtime_id: asNonEmptyString(raw.runtime_id),
    updated_at_unix: updatedAt,
    revision: revision !== null && Number.isInteger(revision) && revision >= 1 ? revision : null,
  }
}

/** An observer event about one Keeper. */
interface KeeperEvent {
  readonly type: string
  readonly keeper: string
  readonly payload: Record<string, unknown>
}

/** Whose event a frame is. The server writes one flat record, its kind in
 *  `type` and the Keeper in `name`; the waiting inventory alone says
 *  `keeper_name` (`server_observation_input.ml`). */
export function keeperEvent(data: unknown): KeeperEvent | null {
  if (!isRecord(data) || !isNonBlank(data.type)) return null
  const keeper = data.type === 'keeper_waiting_inventory_changed' ? data.keeper_name : data.name
  return isNonBlank(keeper) ? { type: data.type, keeper, payload: data } : null
}

export function keeperMemoryEvidenceChanged(data: unknown, keeper: string): boolean {
  if (!isRecord(data)) return false
  switch (data.type) {
    case 'keeper_turn_succeeded': return data.name === keeper
    case 'workspace_dataset_changed': return data.dataset === 'memory_health' && data.keeper === keeper
    default: return false
  }
}

export type KeeperObserverChatSignal =
  | {
      readonly kind: 'turn_preview'
      readonly ownerKey: string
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
export function parseKeeperTurnPreviewEvent(data: unknown): KeeperTurnPreviewEvent | null {
  const event = keeperEvent(data)
  if (!event) return null
  const signal = chatSignal(event)
  return signal?.kind === 'turn_preview'
    ? { keeperName: event.keeper, ownerKey: signal.ownerKey, preview: signal.preview }
    : null
}

/** What a shared Observer frame says to one Keeper's Chat view. */
export function parseKeeperLiveObserverEvent(data: unknown, keeperName: string): KeeperObserverChatSignal | null {
  const event = keeperEvent(data)
  // A refresh can only be caused by an event addressed to this Keeper.
  return event?.keeper === keeperName ? chatSignal(event) : null
}

function chatSignal({ type, payload }: KeeperEvent): KeeperObserverChatSignal | null {
  if (type === 'keeper_waiting_inventory_changed') {
    return { kind: 'waiting_changed', queueChanged: payload.queue_kind === 'chat_operation' }
  }
  if (type === 'keeper_chat_appended') {
    if (!decodeOptionalLocationName(payload.server_name).ok) return null
    if (!decodeOptionalLocationName(payload.channel_name).ok) return null
    return { kind: 'chat_appended' }
  }
  if (type === 'keeper_chat_operation_event') {
    const operationId = asNonEmptyString(payload.operation_id)
    const agUiEvent = isRecord(payload.ag_ui_event) ? payload.ag_ui_event : null
    if (!operationId || !agUiEvent || !asNonEmptyString(agUiEvent.type)) return null
    const position = observerFramePosition(payload.seq, payload.frame_index)
    if (!position.ok) return null
    return { kind: 'chat_operation_event', operationId, position: position.position, agUiEvent }
  }
  if (type === 'keeper_turn_succeeded') {
    const elapsedMs = asFiniteNumber(payload.elapsed_ms)
    const atUnix = asFiniteNumber(payload.ts_unix)
    if (elapsedMs === null || !Number.isInteger(elapsedMs) || elapsedMs < 0
      || atUnix === null || atUnix <= 0 || !Number.isFinite(new Date(atUnix * 1000).getTime())) return null
    return { kind: 'turn_succeeded', elapsedMs, atUnix }
  }
  if (type === 'keeper_turn_changed') return { kind: 'turn_changed' }
  if (type === 'keeper_turn_preview_changed' && isRecord(payload.observation)) {
    const preview = decodeTurnPreview(payload.observation.preview)
    // A preview that names no turn cannot be laid over one.
    const ownerKey = asNonEmptyString(payload.observation.owner_key)
    return preview && ownerKey ? { kind: 'turn_preview', ownerKey, preview } : null
  }
  return null
}
