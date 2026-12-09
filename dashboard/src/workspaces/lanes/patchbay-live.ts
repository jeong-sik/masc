/**
 * The rack reads the patchbay again when the server says it changed.
 *
 * The server announces `workspace_dataset_changed` with dataset `patchbay`
 * after the engine commits a pass that fired, and after a save or removal of a
 * patch, a Keeper group or a Keeper's group seat. The frame carries no rows:
 * the reader takes them from `Query.patchbay`.
 */

import { useEffect, useRef } from 'react'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import {
  markViewSynced,
  subscribeObserverFrames,
  subscribeObserverReconnect,
  subscribeObserverResync,
  type ObserverFrame,
} from '../../core/observer'
import type { ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'
import type { PatchbaySnapshot } from './patchbay-model'
import type { PatchbayTransport } from './patchbay-relay'

/** The `dataset` the server writes for `Workspace_dataset_event.Patchbay`. */
export const PATCHBAY_DATASET = 'patchbay'

/** The server's word that what `Query.patchbay` reads changed. */
export function isPatchbayChange(frame: ObserverFrame): boolean {
  const event = frame.data
  if (typeof event !== 'object' || event === null) return false
  const record = event as Record<string, unknown>
  return record.type === 'workspace_dataset_changed' && record.dataset === PATCHBAY_DATASET
}

/**
 * Reads the snapshot again on each patchbay change, and after the observer
 * stream reconnects or reports a gap, since a change may have been missed.
 * One read runs at a time. Changes heard while it runs start one more read
 * when it ends, so a burst costs two reads and the last one sees the last
 * change. A read the session outlived, or one the unmount aborted, is dropped.
 * A read that lands tells the observer this view caught up, as the other
 * views that recover on a reconnect do.
 */
export function usePatchbayLiveReread(
  transport: PatchbayTransport,
  apply: (result: Result<PatchbaySnapshot, ApiError>) => void,
): void {
  const applyRef = useRef(apply)
  applyRef.current = apply
  useEffect(() => {
    let disposed = false
    let inFlight: AbortController | null = null
    let readAgain = false
    const read = async (): Promise<void> => {
      if (disposed) return
      if (inFlight !== null) {
        readAgain = true
        return
      }
      const controller = new AbortController()
      inFlight = controller
      const epoch = currentSessionEpoch()
      try {
        const result = await transport.loadSnapshot(controller.signal)
        if (!disposed && !controller.signal.aborted && isEpochCurrent(epoch)) {
          applyRef.current(result)
          if (result.ok) markViewSynced()
        }
      } finally {
        if (inFlight === controller) inFlight = null
      }
      if (readAgain && !disposed) {
        readAgain = false
        await read()
      }
    }
    const readSoon = () => {
      void read()
    }
    const unsubscribeFrames = subscribeObserverFrames((frame) => {
      if (isPatchbayChange(frame)) readSoon()
    })
    const unsubscribeReconnect = subscribeObserverReconnect(readSoon)
    const unsubscribeResync = subscribeObserverResync(readSoon)
    return () => {
      disposed = true
      inFlight?.abort()
      unsubscribeFrames()
      unsubscribeReconnect()
      unsubscribeResync()
    }
  }, [transport])
}
