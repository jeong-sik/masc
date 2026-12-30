/**
 * Shared Observer SSE Client & Honest View Provenance Signal.
 *
 * - Connects to `GET /api/v1/auth/events` with `credentials: 'same-origin'`
 *   (zero query-string token, zero Bearer header) for signed-in workspace members
 *   (`admin` | `worker`; `player` is denied).
 * - Enforces observer handshake (`x-masc-sse-instance-id`, `X-Masc-Observer-Replay`,
 *   `X-Masc-Observer-Idle-Timeout-Ms`) and `Last-Event-ID` cursor resumption.
 * - Marks `viewProvenance` as `STREAM_GAP` when the stream is lost, and
 *   notifies resync subscribers then and on an explicit
 *   `observer_resync_required` frame.
 * - Exposes honest provenance state: `'LIVE SSE' | 'SYNCED' | 'SNAPSHOT' | 'STREAM_GAP'`.
 */

import { batch, computed, signal, type ReadonlySignal } from '@preact/signals-react'
import {
  authSession,
  canAccessMemberWorkspace,
  consumeBootstrapObserverCursor,
  currentSessionEpoch,
  isEpochCurrent,
  recheckSession,
  resolveWorkspaceUrl,
  sessionEpoch,
  type AuthSession,
} from './auth'
import { transientReadStatus } from '../lib/http-read'
import { isRecord } from '../lib/type-guards'
import { isSseResponse, readSse, scheduleSseRetry } from '../lib/sse-reader'
import {
  OBSERVER_INSTANCE_HEADER,
  OBSERVER_LAST_EVENT_ID_HEADER,
  readObserverIdleTimeout,
  readObserverHandshake,
} from '../lib/observer-protocol'
import { resourceCache } from './resource-cache'
import { confirmDocumentActivity, documentIsLeaving, watchDocumentNavigation } from './document-navigation'

export type ViewProvenance = 'LIVE SSE' | 'SYNCED' | 'SNAPSHOT' | 'STREAM_GAP'

export interface ObserverFrame {
  readonly id: string | null
  readonly event: string
  readonly data: unknown
  readonly raw: string
}

export type ObserverListener = (frame: ObserverFrame) => void
export type ResyncListener = (reason: string) => void
export type ReconnectListener = () => void


const provenanceSignal = signal<ViewProvenance>('SNAPSHOT')
const connectedSignal = signal<boolean>(false)
const lastEventIdSignal = signal<string | null>(null)
const sseInstanceIdSignal = signal<string | null>(null)

export const viewProvenance: ReadonlySignal<ViewProvenance> = provenanceSignal
export const observerConnected: ReadonlySignal<boolean> = connectedSignal
/** Initial snapshots and resync notices on a connected stream are not outages. */
export const observerStreamLost = computed(() => viewProvenance.value === 'STREAM_GAP' && !observerConnected.value)
export const observerLastEventId: ReadonlySignal<string | null> = lastEventIdSignal
export const observerSseInstanceId: ReadonlySignal<string | null> = sseInstanceIdSignal

const frameListeners = new Set<ObserverListener>()
const resyncListeners = new Set<ResyncListener>()
const reconnectListeners = new Set<ReconnectListener>()

let frameListenersSnapshot: readonly ObserverListener[] | null = null
let resyncListenersSnapshot: readonly ResyncListener[] | null = null
let reconnectListenersSnapshot: readonly ReconnectListener[] | null = null

const topicsCache = new WeakMap<ObserverFrame, readonly string[]>()

function getFrameListenersSnapshot(): readonly ObserverListener[] {
  if (frameListenersSnapshot === null) {
    frameListenersSnapshot = Array.from(frameListeners)
  }
  return frameListenersSnapshot
}

function getResyncListenersSnapshot(): readonly ResyncListener[] {
  if (resyncListenersSnapshot === null) {
    resyncListenersSnapshot = Array.from(resyncListeners)
  }
  return resyncListenersSnapshot
}

function getReconnectListenersSnapshot(): readonly ReconnectListener[] {
  if (reconnectListenersSnapshot === null) {
    reconnectListenersSnapshot = Array.from(reconnectListeners)
  }
  return reconnectListenersSnapshot
}

let activeController: AbortController | null = null
let activeEpoch = 0
let sseInstanceIdEpoch = 0
let cursorInstance: string | null = null
let trackedInstanceEpoch = sessionEpoch.peek()
let cancelRetry: (() => void) | null = null
let reconnectAttempt = 0
let retryDelayMs: number | null = null

// The two HTTP sources joined by the Keeper view. Only wire topics that can
// change a source invalidate its cache, including while the view is unmounted.
export const keeperRosterSources = { listing: 'keepers:roster', turns: 'keepers:turns' } as const

const SERVER_TOPIC_ALIASES: Readonly<Record<string, readonly string[]>> = {
  keeper: [keeperRosterSources.listing, keeperRosterSources.turns],
  keeper_lifecycle: [keeperRosterSources.listing, keeperRosterSources.turns],
  keeper_turn: [keeperRosterSources.listing, keeperRosterSources.turns],
  keeper_row_changed: ['keeper', 'keeper_lifecycle'],
  keeper_roster_changed: ['keeper', 'keeper_lifecycle', keeperRosterSources.listing, keeperRosterSources.turns],
  // Preview frames carry one Owner's observation. A lifecycle change invalidates the Fleet slots.
  keeper_turn_changed: ['keeper', 'keeper_turn', keeperRosterSources.turns],
  keeper_turn_complete: ['keeper', 'keeper_turn', 'cost', keeperRosterSources.listing, keeperRosterSources.turns],
  keeper_turn_succeeded: ['keeper', 'keeper_turn', keeperRosterSources.listing, keeperRosterSources.turns],
  keeper_turns: ['keeper', 'keeper_turn', 'cost', keeperRosterSources.turns],
  keeper_memory_health: ['keeper', 'memory'],
  keeper_waiting_inventory_changed: ['keeper', 'keeper_turn', 'tool_approval', 'approval', keeperRosterSources.turns],
  keeper_tool_approval_waits_changed: ['tool_approval', 'approval', 'keeper_turn', keeperRosterSources.turns],
  keeper_tool_approval_mode_changed: ['keeper', 'tool_approval', 'approval'],
  keeper_asks_changed: ['keeper_ask', 'ask'],
  'approval:pending': ['approval', 'tool_approval'],
  'approval:resolved': ['approval', 'tool_approval'],
  'approval:summary_updated': ['approval', 'tool_approval'],
  pending_confirms_changed: ['goal', 'goals', 'approval'],
  // A schedule change can accompany a backlog change. Only the latter
  // invalidates the shared Task reads.
  schedule_store_changed: ['schedules'],
  scheduled_automation_changed: ['schedules'],
  scheduled_automation: ['schedules'],
  goal_projection_changed: ['goal', 'goals', 'task', 'tasks'],
  provider_standing: ['provider', 'quota', 'keeper', keeperRosterSources.listing],
  provider_usage: ['provider', 'quota'],
  verification_requests: ['verification', 'goal', 'goals', 'task', 'tasks'],
  board_changed: ['board'],
  'notifications/board': ['board'],
  channel_gate: ['approval'],
  memory: ['memory', 'world_memory'],
  world_memory: ['memory', 'world_memory'],
  workspace_memory: ['memory', 'world_memory'],
  candle: ['candle'],
  candle_ledger: ['candle'],
  backlog: ['task', 'tasks', 'goal', 'goals'],
  tasks: ['task', 'tasks'],
  goals: ['goal', 'goals'],
  keepers: ['keeper', 'keeper_lifecycle', keeperRosterSources.listing, keeperRosterSources.turns],
  // The server sends this observation for a standing change as well as for a
  // usage report or a config commit, so it reaches only the runtime document.
  // A usage report also arrives as the raw `provider_usage` dataset.
  runtime_resolved: ['runtime', 'config'],
  // Every runtime config commit, from any writer. The raw `runtime_config`
  // dataset comes only from the candle config routes.
  runtime_config_changed: ['runtime_config'],
  // The dataset an observation commit announces is plural; the Add-ons cache
  // entries listen on `lane_addon`.
  lane_addons: ['lane_addon'],
  lane_addon_declarations: ['lane_addon'],
  lane_addon_asks_changed: ['lane_addon', 'lane_addon_asks'],
  lane_addon_exports_changed: ['lane_addon'],
  ide_presence: ['clients', 'ide_presence'],
  tool_metrics: ['tool_metrics', 'tools'],
  model_metrics: ['model_metrics', 'keeper_costs', 'keeper_efficiency'],
  telemetry: ['model_metrics', 'tool_metrics', 'keeper_costs', 'keeper_efficiency'],
  skill_catalog_published: ['skills'],
  skill_usage: ['skills', 'tools'],
  skill_activations: ['skills', 'tools'],
  async_requests: ['tools'],
}

sessionEpoch.subscribe((epoch) => {
  if (epoch !== trackedInstanceEpoch) {
    trackedInstanceEpoch = epoch
    clearReconnectTimer()
    reconnectAttempt = 0
    retryDelayMs = null
    cursorInstance = null
    sseInstanceIdEpoch = 0
    batch(() => {
      lastEventIdSignal.value = null
      sseInstanceIdSignal.value = null
    })
  }
})

export function getObserverSseInstanceId(): string | null {
  const id = sseInstanceIdSignal.peek()
  if (!id || sseInstanceIdEpoch !== currentSessionEpoch()) return null
  return id
}

export function setObserverSseInstanceId(id: string | null): void {
  const cleaned = typeof id === 'string' && id.trim().length > 0 ? id.trim() : null
  sseInstanceIdSignal.value = cleaned
  sseInstanceIdEpoch = cleaned ? currentSessionEpoch() : 0
}

export function resolveObserverEndpoint(session: AuthSession): {
  readonly url: string
  readonly headers: Record<string, string>
} | null {
  if (canAccessMemberWorkspace(session)) {
    return {
      url: resolveWorkspaceUrl('/api/v1/auth/events'),
      headers: { Accept: 'text/event-stream' },
    }
  }
  return null
}

export function markViewSynced(): void {
  if (connectedSignal.peek()) {
    provenanceSignal.value = 'LIVE SSE'
  } else if (provenanceSignal.peek() !== 'STREAM_GAP') {
    provenanceSignal.value = 'SYNCED'
  }
}

function notifyStreamGap(reason: string): void {
  const listeners = getResyncListenersSnapshot()
  for (let i = 0; i < listeners.length; i++) {
    try { listeners[i]!(reason) } catch { /* isolate listener */ }
  }
}

export function markStreamGap(reason: string): void {
  batch(() => {
    provenanceSignal.value = 'STREAM_GAP'
    notifyStreamGap(reason)
  })
}

export function subscribeObserverFrames(listener: ObserverListener): () => void {
  frameListeners.add(listener)
  frameListenersSnapshot = null
  return () => {
    if (frameListeners.delete(listener)) frameListenersSnapshot = null
  }
}

export function subscribeObserverResync(listener: ResyncListener): () => void {
  resyncListeners.add(listener)
  resyncListenersSnapshot = null
  return () => {
    if (resyncListeners.delete(listener)) resyncListenersSnapshot = null
  }
}

/** Reads again whatever is on screen, as a stream that may have lost frames does when it comes back. */
export function rereadMountedViews(): void {
  resourceCache.invalidateAll()
  const listeners = getReconnectListenersSnapshot()
  for (let i = 0; i < listeners.length; i++) {
    try { listeners[i]!() } catch { /* isolate listener */ }
  }
}

export function subscribeObserverReconnect(listener: ReconnectListener): () => void {
  reconnectListeners.add(listener)
  reconnectListenersSnapshot = null
  return () => {
    if (reconnectListeners.delete(listener)) reconnectListenersSnapshot = null
  }
}

export function observerFrame(event: string, raw: string, id: string | null = null): ObserverFrame {
  let data: unknown = raw
  if (raw.length > 0) {
    try { data = JSON.parse(raw) } catch { /* plain text payload */ }
  }
  return { id, event, data, raw }
}

function addTopic(out: string[], candidate: unknown): void {
  if (typeof candidate === 'string') {
    const trimmed = candidate.trim()
    if (trimmed.length > 0 && trimmed !== 'message') {
      if (!out.includes(trimmed)) out.push(trimmed)
      const aliases = SERVER_TOPIC_ALIASES[trimmed]
      if (aliases) {
        for (let i = 0; i < aliases.length; i++) {
          const alias = aliases[i]!
          if (!out.includes(alias)) out.push(alias)
        }
      }
    }
  }
}

function addTopicList(out: string[], candidate: unknown): void {
  if (!Array.isArray(candidate)) return
  for (let i = 0; i < candidate.length; i++) addTopic(out, candidate[i])
}

export function extractObserverTopics(frame: ObserverFrame): readonly string[] {
  const cached = topicsCache.get(frame)
  if (cached !== undefined) return cached
  const topics: string[] = []
  addTopic(topics, frame.event)
  if (typeof frame.data === 'object' && frame.data !== null) {
    const rec = frame.data as Record<string, unknown>
    addTopic(topics, rec.type)
    addTopic(topics, rec.event_type)
    addTopic(topics, rec.method)
    addTopic(topics, rec.kind)
    addTopic(topics, rec.topic)
    addTopic(topics, rec.dataset)
    addTopicList(topics, rec.datasets)
    if (typeof rec.payload === 'object' && rec.payload !== null) {
      const payload = rec.payload as Record<string, unknown>
      addTopic(topics, payload.topic)
      addTopic(topics, payload.type)
      addTopic(topics, payload.event_type)
      addTopic(topics, payload.event)
      addTopic(topics, payload.kind)
      addTopic(topics, payload.dataset)
      addTopicList(topics, payload.datasets)
    }
    if (typeof rec.params === 'object' && rec.params !== null) {
      const params = rec.params as Record<string, unknown>
      addTopic(topics, params.topic)
      addTopic(topics, params.type)
      addTopic(topics, params.event_type)
      addTopic(topics, params.event)
      addTopic(topics, params.kind)
      addTopic(topics, params.dataset)
      addTopicList(topics, params.datasets)
    }
  }
  topicsCache.set(frame, topics)
  return topics
}

// This is an annotation on the existing account observer frame. A
// compound, unrecognized or unannotated change must withdraw old material.
function worldOnlyGrew(frame: ObserverFrame): boolean {
  if (!extractObserverTopics(frame).includes('world_memory')) return true
  const data = frame.data
  return isRecord(data) && data.type === 'workspace_dataset_changed'
    && data.dataset === 'world_memory' && data.impact === 'added_only'
    && Object.keys(data).every(key => key === 'type' || key === 'dataset' || key === 'impact' || key === 'ts_unix')
}

function dispatchNormalSegment(
  frames: readonly ObserverFrame[],
  topics: ReadonlySet<string>,
): void {
  if (frames.length === 0) return
  if (topics.size > 0) {
    // Invalidate all topics across the chunk segment ONCE before listeners run
    // so repeated same-topic frames in one SSE burst cannot abort and supersede
    // the refresh started by an earlier frame in the same chunk.
    if (topics.has('world_memory') && frames.every(worldOnlyGrew)) {
      resourceCache.invalidateTopics(topics, 'world_memory')
    } else {
      resourceCache.invalidateTopics(topics)
    }
  }
  for (let i = 0; i < frames.length; i++) {
    const frame = frames[i]!
    if (frame.id !== null) lastEventIdSignal.value = frame.id || null
    const listeners = getFrameListenersSnapshot()
    for (let j = 0; j < listeners.length; j++) {
      try { listeners[j]!(frame) } catch { /* isolate listener */ }
    }
  }
}

function dispatchFrameBurst(frames: readonly ObserverFrame[]): void {
  if (frames.length === 0) return
  batch(() => {
    let segmentFrames: ObserverFrame[] | null = null
    let segmentTopics: Set<string> | null = null

    const flushSegment = () => {
      if (segmentFrames !== null && segmentFrames.length > 0) {
        dispatchNormalSegment(segmentFrames, segmentTopics!)
        segmentFrames.length = 0
        segmentTopics!.clear()
      }
    }

    for (let i = 0; i < frames.length; i++) {
      const frame = frames[i]!
      const topics = extractObserverTopics(frame)
      if (topics.includes('observer_resync_required')) {
        flushSegment()
        if (frame.id !== null) lastEventIdSignal.value = frame.id || null
        // The server sends this frame only first on a stream whose handshake
        // already said a gap was skipped, so the views are reading again and
        // the state that handshake set stands. A view that read before the
        // frame came is not marked behind again.
        notifyStreamGap('observer_resync_required')
        continue
      }
      if (segmentFrames === null) {
        segmentFrames = []
        segmentTopics = new Set()
      }
      segmentFrames.push(frame)
      for (let t = 0; t < topics.length; t++) {
        segmentTopics!.add(topics[t]!)
      }
    }
    flushSegment()
  })
}

function clearReconnectTimer(): void {
  cancelRetry?.()
  cancelRetry = null
}

export function stopObserverStream(): void {
  clearReconnectTimer()
  if (activeController) {
    activeController.abort('observer_stopped')
    activeController = null
  }
  connectedSignal.value = false
  setObserverSseInstanceId(null)
}

export interface StartObserverOptions {
  readonly fetchImpl?: typeof fetch
  readonly autoReconnect?: boolean
  readonly reconnectBaseDelayMs?: number
}

function scheduleObserverReconnect(startEpoch: number, opts: StartObserverOptions): void {
  if (opts.autoReconnect === false) return
  if (!isEpochCurrent(startEpoch)) return
  if (cancelRetry !== null) return
  cancelRetry = scheduleSseRetry(reconnectAttempt++, retryDelayMs, () => {
    cancelRetry = null
    if (!isEpochCurrent(startEpoch) || activeController !== null) return
    void startObserverStream(opts)
  }, opts.reconnectBaseDelayMs)
}

/**
 * Starts the mode-aware shared Observer SSE connection for the current `AuthSession`.
 * Automatically disconnects and clears `Last-Event-ID` if `sessionEpoch` changes,
 * and reconnects after transient drops with bounded exponential backoff and a
 * minimum delay from the server's most recent SSE retry hint.
 */
export async function startObserverStream(
  opts: StartObserverOptions = {},
): Promise<void> {
  const fetchImpl = opts.fetchImpl ?? globalThis.fetch
  const session = authSession.peek()
  const endpoint = resolveObserverEndpoint(session)
  if (!endpoint) {
    stopObserverStream()
    reconnectAttempt = 0
    provenanceSignal.value = 'SNAPSHOT'
    return
  }

  stopObserverStream()
  const startEpoch = currentSessionEpoch()
  activeEpoch = startEpoch
  const controller = new AbortController()
  activeController = controller

  // A session change ends this stream. Subscribers run oldest first: the
  // module's own drops the cursor, then the app's may start the stream of the
  // new session before this one runs. That stream is not this one's to stop.
  const unsubEpoch = sessionEpoch.subscribe((epoch) => {
    if (epoch === startEpoch) return
    controller.abort('observer_stopped')
    batch(() => {
      if (activeController === controller) stopObserverStream()
      provenanceSignal.value = 'SNAPSHOT'
    })
  })

  const headers: Record<string, string> = { ...endpoint.headers }
  // The first stream of an epoch continues from the position the sign-in
  // answer carried. The epoch's views read after that answer, so the replay
  // holds every change their reads could miss and they keep what they read.
  // Without it the stream starts fresh and every view reads again. A live
  // cursor is newer and wins.
  const bootCursor = consumeBootstrapObserverCursor(startEpoch)
  if (bootCursor !== null && lastEventIdSignal.peek() === null && cursorInstance === null) {
    cursorInstance = bootCursor.instance
    lastEventIdSignal.value = bootCursor.id
  }
  const resumeId = lastEventIdSignal.peek()
  const cursor = resumeId && /^\d+$/.test(resumeId) && cursorInstance
    ? { id: resumeId, instance: cursorInstance } : null
  if (cursor) {
    headers[OBSERVER_INSTANCE_HEADER] = cursor.instance
    headers[OBSERVER_LAST_EVENT_ID_HEADER] = cursor.id
  }

  const stopNavigation = watchDocumentNavigation()

  let shouldReconnect = false
  const disconnected = (reason: 'observer_eof' | 'observer_disconnected') => {
    batch(() => {
      connectedSignal.value = false
      setObserverSseInstanceId(null)
      if (documentIsLeaving()) provenanceSignal.value = 'SNAPSHOT'
      else markStreamGap(reason)
    })
    shouldReconnect = true
  }
  try {
    const response = await fetchImpl(endpoint.url, {
      method: 'GET',
      credentials: 'same-origin',
      headers,
      signal: controller.signal,
    })

    if (isEpochCurrent(startEpoch) && !controller.signal.aborted) {
      if (!isSseResponse(response)) {
        batch(() => {
          connectedSignal.value = false
          setObserverSseInstanceId(null)
          markStreamGap(`observer_http_${response.status}`)
        })
        if (response.status === 401 || response.status === 403) recheckSession(fetchImpl)
        // Retry only transient server/network failures (408/429/5xx or empty 200 body); skip permanent 4xx.
        shouldReconnect =
          transientReadStatus(response.status) || (response.status === 200 && !response.body)
      } else {
        const handshake = readObserverHandshake(response.headers, cursor)
        const idleTimeoutMs = readObserverIdleTimeout(response.headers)

        if (!handshake || idleTimeoutMs === undefined) {
          void response.body.cancel().catch(() => {})
          lastEventIdSignal.value = null
          cursorInstance = null
          setObserverSseInstanceId(null)
          markStreamGap('observer_invalid_handshake')
          if (!controller.signal.aborted) scheduleObserverReconnect(startEpoch, opts)
          return
        }
        const resetCursor = handshake.replay === 'reset-cursor-ahead' || handshake.replay === 'reset-instance-changed'
        // A view that read before this stream went live may have missed a
        // change, unless the server resumed the stream from our cursor with
        // nothing lost. A stream that started without a position starts
        // after the views that mounted with it read.
        const reconnected = reconnectAttempt > 0
        const readersMayBeBehind =
          handshake.replay !== 'resumed'
          || provenanceSignal.peek() === 'STREAM_GAP' || reconnected

        reconnectAttempt = 0
        batch(() => {
          if (handshake.replay === 'fresh' || resetCursor) lastEventIdSignal.value = null
          cursorInstance = handshake.instance
          setObserverSseInstanceId(handshake.instance)
          connectedSignal.value = true
          // Wait for mounted views to complete recovery reads before declaring
          // LIVE SSE; when no views subscribe, declare it directly.
          provenanceSignal.value =
            readersMayBeBehind && reconnectListeners.size > 0 ? 'SYNCED' : 'LIVE SSE'

          if (readersMayBeBehind) rereadMountedViews()
        })
        if (reconnected) confirmDocumentActivity()

        let frames: ObserverFrame[] = []
        let pendingCursorId: string | null | undefined = undefined
        let scheduledRafId: number | null = null
        let microtaskScheduled = false
        let flushToken = 0

        const clearScheduledFlush = () => {
          flushToken += 1
          if (scheduledRafId !== null) {
            if (typeof globalThis.cancelAnimationFrame === 'function') {
              globalThis.cancelAnimationFrame(scheduledRafId)
            }
            scheduledRafId = null
          }
          microtaskScheduled = false
        }

        const cancelPendingFlush = () => {
          clearScheduledFlush()
          frames = []
          pendingCursorId = undefined
        }

        const flushNow = () => {
          clearScheduledFlush()
          if (!isEpochCurrent(startEpoch) || controller.signal.aborted) {
            frames = []
            pendingCursorId = undefined
            return
          }
          if (frames.length === 0 && pendingCursorId === undefined) return
          const burst = frames
          const nextCursor = pendingCursorId
          frames = []
          pendingCursorId = undefined
          batch(() => {
            if (burst.length > 0) {
              dispatchFrameBurst(burst)
            }
            if (nextCursor !== undefined && isEpochCurrent(startEpoch) && !controller.signal.aborted) {
              lastEventIdSignal.value = nextCursor
            }
          })
        }

        const scheduleFlush = () => {
          if (!isEpochCurrent(startEpoch) || controller.signal.aborted) {
            cancelPendingFlush()
            return
          }
          if (frames.length === 0 && pendingCursorId === undefined) return
          const canUseRaf =
            typeof globalThis.requestAnimationFrame === 'function'
            && (typeof document === 'undefined' || document.visibilityState !== 'hidden')
          if (!canUseRaf && scheduledRafId !== null) {
            // Tab transitioned to hidden while an rAF was pending; cancel the
            // browser-paused rAF and fall back to a microtask flush.
            clearScheduledFlush()
          }
          if (scheduledRafId !== null || microtaskScheduled) return
          const token = flushToken
          if (canUseRaf) {
            scheduledRafId = globalThis.requestAnimationFrame(() => {
              if (token !== flushToken) return
              scheduledRafId = null
              flushNow()
            })
          } else {
            microtaskScheduled = true
            queueMicrotask(() => {
              if (token !== flushToken) return
              microtaskScheduled = false
              flushNow()
            })
          }
        }

        const onVisibilityChange = () => {
          if (typeof document !== 'undefined' && document.visibilityState === 'hidden' && scheduledRafId !== null) {
            scheduleFlush()
          }
        }

        controller.signal.addEventListener('abort', cancelPendingFlush, { once: true })
        if (typeof document !== 'undefined') {
          document.addEventListener('visibilitychange', onVisibilityChange)
        }
        try {
          await readSse(response.body, (event, data, id) => {
            if (id !== null) pendingCursorId = undefined
            frames.push(observerFrame(event, data, id))
          }, {
            signal: controller.signal,
            idleTimeoutMs,
            onActivity: confirmDocumentActivity,
            onChunkEnd: scheduleFlush,
            onCursor: id => {
              pendingCursorId = id || null
              scheduleFlush()
            },
            onRetry: milliseconds => { retryDelayMs = milliseconds },
          })

          if (isEpochCurrent(startEpoch) && !controller.signal.aborted) {
            flushNow()
            if (isEpochCurrent(startEpoch) && !controller.signal.aborted) {
              disconnected('observer_eof')
            }
          }
        } finally {
          cancelPendingFlush()
          controller.signal.removeEventListener('abort', cancelPendingFlush)
          if (typeof document !== 'undefined') {
            document.removeEventListener('visibilitychange', onVisibilityChange)
          }
        }
      }
    }
  } catch {
    if (isEpochCurrent(startEpoch) && !controller.signal.aborted) {
      disconnected('observer_disconnected')
    }
  } finally {
    stopNavigation()
    unsubEpoch()
    if (activeController === controller && activeEpoch === startEpoch) {
      activeController = null
    }
  }

  if (shouldReconnect && !controller.signal.aborted && isEpochCurrent(startEpoch)) {
    scheduleObserverReconnect(startEpoch, opts)
  }
}

export function resetObserverStateForTests(): void {
  batch(() => {
    stopObserverStream()
    reconnectAttempt = 0
    retryDelayMs = null
    lastEventIdSignal.value = null
    sseInstanceIdSignal.value = null
    cursorInstance = null
    sseInstanceIdEpoch = 0
    trackedInstanceEpoch = sessionEpoch.peek()
    provenanceSignal.value = 'SNAPSHOT'
  })
  frameListeners.clear()
  resyncListeners.clear()
  reconnectListeners.clear()
  frameListenersSnapshot = null
  resyncListenersSnapshot = null
  reconnectListenersSnapshot = null
}
