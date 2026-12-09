/**
 * The rack reads the patchbay again when the server says it changed.
 *
 * The server announces `workspace_dataset_changed` with dataset `patchbay`
 * after the engine commits a pass that fired, after a patchbay mutation saves
 * or removes a patch, a Keeper group or a Keeper's group seat, and after a
 * Keeper declaration write moves its Keeper to another group seat. The frame
 * carries no rows: the reader takes them from `Query.patchbay`.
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
import { err, type Result } from '../../lib/result'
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
 * views that recover on a reconnect do. A transport that throws instead of
 * answering is shown as a failed read, and the next change reads again.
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
    const readOnce = async (controller: AbortController): Promise<void> => {
      const epoch = currentSessionEpoch()
      let result: Result<PatchbaySnapshot, ApiError>
      try {
        result = await transport.loadSnapshot(controller.signal)
      } catch (cause) {
        result = err({
          kind: 'network',
          status: null,
          code: 'read_rejected',
          message: cause instanceof Error ? cause.message : String(cause),
          retryable: true,
          cause,
        })
      }
      if (disposed || controller.signal.aborted || !isEpochCurrent(epoch)) return
      applyRef.current(result)
      if (result.ok) markViewSynced()
    }
    const read = async (): Promise<void> => {
      if (disposed) return
      if (inFlight !== null) {
        readAgain = true
        return
      }
      try {
        do {
          readAgain = false
          const controller = new AbortController()
          inFlight = controller
          await readOnce(controller)
        } while (readAgain && !disposed)
      } finally {
        inFlight = null
        readAgain = false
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
