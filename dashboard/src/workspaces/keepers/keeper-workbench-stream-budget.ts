/**
 * Workbench Per-Slot Stream Budget Governor.
 *
 * Protects the HTTP/1.1 6-connection browser ceiling and the `view-stream-slot`
 * 2+1 SSE invariant across a 4-slot (`2×2`) Keepers docking workbench:
 *
 * - Reserved core streams: 1 shared Observer SSE (`/api/v1/auth/events`, carrying
 *   approvals, fleet previews, and dataset invalidations) + 1 Layer-3 `view-stream-slot`
 *   (kept strictly free by the workbench; never preempted or acquired here).
 * - Workbench cap (`WORKBENCH_LIVE_STREAM_CAP = 2`): at most 2 visible slots hold
 *   dedicated `'live'` reactive subscriptions at once — across ALL `WorkbenchPaneKind`
 *   surfaces including `'sandbox_pty'` docked SSE output streams — prioritized for the
 *   currently focused slot and most recently focused / primary slot, while remaining
 *   slots read shared `resourceCache` / roster snapshots (`'shared_snapshot'`) or pause
 *   docked SSE cleanly without firing background auto-refetches or saturating HTTP/1.1.
 * - Dynamic backoff: when an external view holds `view-stream-slot` (`activeViewStreamKey !== null`),
 *   the workbench cap reduces to `1` so docked SSE/PTY and live panes never starve
 *   Observer SSE, approvals, or mutations.
 * - Visibility & connectivity guards: `document.hidden === true` pauses all slots
 *   (`'paused_hidden'`); lost Observer SSE marks slots `'disconnected'`.
 */

import { useEffect, useMemo, useState } from 'react'
import { observerStreamLost } from '../../core/observer'
import { activeViewStreamKey } from '../../core/view-stream-slot'

/** Browser HTTP/1.1 per-origin concurrent connection limit. */
export const HTTP1_ORIGIN_CONNECTION_CEILING = 6

/** Maximum workbench slots permitted in `'live'` reactive mode simultaneously. */
export const WORKBENCH_LIVE_STREAM_CAP = 2

export type SlotStreamMode = 'live' | 'shared_snapshot' | 'paused_hidden' | 'disconnected'

export interface WorkbenchStreamPlanInput {
  /** Visible slot identifiers in layout order (on mobile, strictly the single active slot). */
  readonly slotIds: readonly string[]
  readonly focusedSlotId: string | null
  /** Most-recently-focused slot ids (newest first) used as deterministic tie-breaker. */
  readonly recencyOrder: readonly string[]
  readonly mobile: boolean
  readonly documentHidden: boolean
  readonly observerLive: boolean
  readonly activeViewStreamKey: string | null
}

export interface WorkbenchStreamPlan {
  readonly effectiveCap: number
  readonly liveCount: number
  readonly sharedSnapshotCount: number
  readonly viewStreamOccupied: boolean
  readonly documentHidden: boolean
  readonly observerLive: boolean
  readonly modes: ReadonlyMap<string, SlotStreamMode>
}

export function computeWorkbenchStreamPlan(input: WorkbenchStreamPlanInput): WorkbenchStreamPlan {
  const {
    slotIds,
    focusedSlotId,
    recencyOrder,
    mobile,
    documentHidden,
    observerLive,
    activeViewStreamKey: viewKey,
  } = input

  const viewStreamOccupied = viewKey !== null
  const baseCap = mobile ? 1 : WORKBENCH_LIVE_STREAM_CAP
  const effectiveCap = viewStreamOccupied ? Math.min(baseCap, 1) : baseCap

  const modes = new Map<string, SlotStreamMode>()

  if (documentHidden) {
    for (const id of slotIds) modes.set(id, 'paused_hidden')
    return {
      effectiveCap,
      liveCount: 0,
      sharedSnapshotCount: 0,
      viewStreamOccupied,
      documentHidden: true,
      observerLive,
      modes,
    }
  }

  if (!observerLive) {
    for (const id of slotIds) modes.set(id, 'disconnected')
    return {
      effectiveCap,
      liveCount: 0,
      sharedSnapshotCount: 0,
      viewStreamOccupied,
      documentHidden: false,
      observerLive: false,
      modes,
    }
  }

  // Deterministic priority: focused slot -> recency LRU -> display order (primary slot 0 first).
  const visibleSet = new Set(slotIds)
  const priorityOrder: string[] = []
  const seen = new Set<string>()
  const push = (id: string | null | undefined) => {
    if (!id || seen.has(id) || !visibleSet.has(id)) return
    seen.add(id)
    priorityOrder.push(id)
  }

  push(focusedSlotId)
  for (const id of recencyOrder) push(id)
  for (const id of slotIds) push(id)

  let liveCount = 0
  let sharedSnapshotCount = 0
  for (const id of priorityOrder) {
    if (liveCount < effectiveCap) {
      modes.set(id, 'live')
      liveCount += 1
    } else {
      modes.set(id, 'shared_snapshot')
      sharedSnapshotCount += 1
    }
  }

  return {
    effectiveCap,
    liveCount,
    sharedSnapshotCount,
    viewStreamOccupied,
    documentHidden: false,
    observerLive: true,
    modes,
  }
}

export function slotStreamModeLabel(mode: SlotStreamMode): string {
  switch (mode) {
    case 'live':
      return '실시간'
    case 'shared_snapshot':
      return '공유 스냅샷'
    case 'paused_hidden':
      return '일시정지'
    case 'disconnected':
      return '연결 끊김'
  }
}

function readDocumentHidden(): boolean {
  return typeof document !== 'undefined' && document.hidden === true
}

export function useDocumentHidden(): boolean {
  const [hidden, setHidden] = useState<boolean>(readDocumentHidden)
  useEffect(() => {
    if (typeof document === 'undefined') return undefined
    const sync = () => setHidden(document.hidden === true)
    document.addEventListener('visibilitychange', sync)
    return () => document.removeEventListener('visibilitychange', sync)
  }, [])
  return hidden
}

export function useWorkbenchStreamPlan(params: {
  readonly visibleSlotIds: readonly string[]
  readonly focusedSlotId: string | null
  readonly recencyOrder: readonly string[]
  readonly mobile: boolean
}): WorkbenchStreamPlan {
  const documentHidden = useDocumentHidden()
  const viewKey = activeViewStreamKey.value
  const observerLive = !observerStreamLost.value

  return useMemo(
    () =>
      computeWorkbenchStreamPlan({
        slotIds: params.visibleSlotIds,
        focusedSlotId: params.focusedSlotId,
        recencyOrder: params.recencyOrder,
        mobile: params.mobile,
        documentHidden,
        observerLive,
        activeViewStreamKey: viewKey,
      }),
    [
      params.visibleSlotIds,
      params.focusedSlotId,
      params.recencyOrder,
      params.mobile,
      documentHidden,
      observerLive,
      viewKey,
    ],
  )
}
