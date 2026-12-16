/**
 * The rack, and the 흐름 rows of the list, read the patchbay again when the
 * server says it changed.
 *
 * The server announces `workspace_dataset_changed` with dataset `patchbay`
 * after a routing pass that rang a cable, after a patchbay mutation saves
 * or removes a patch or a Keeper group, and after every server write that
 * invalidates the Keeper declaration snapshots: a Keeper's settings, group
 * seat, creation or removal, or a group file. It also announces it when a
 * group check run starts, is asked to stop, or has its end written, since a
 * group's `checkRuns` are part of the patchbay. The frame carries no rows:
 * the reader takes them from `Query.patchbay`.
 */

import { useEffect, useMemo, useRef } from 'react'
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
 * What a caller with its own reasons to read asks of the reader. Each ask
 * carries the caller's number for it; a read hands `apply` the highest number
 * asked before it started, so the caller knows which of its asks it answers.
 * Both do nothing while the hook is not mounted.
 */
export interface PatchbayRereads {
  /** Asks for a read that starts after this call. While one runs, the next starts when it ends. */
  readonly ask: (askNumber: number) => void
  /** Drops the read in flight, if any, and starts one now: a person must not wait on a read that never answers. */
  readonly restart: (askNumber: number) => void
  /** Invalidate an overlapping read and any queued follow-up. The caller can replay the ask after committing. */
  readonly cancelPending: () => boolean
}

/**
 * Reads the snapshot again on each patchbay change, and after the observer
 * stream reconnects or reports a gap, since a change may have been missed.
 * One read runs at a time. Changes and asks heard while it runs start one
 * more read when it ends, so a burst costs two reads and the last one sees
 * the last change. A restart does not wait: it drops the read in flight and
 * starts another. A read the session outlived, one the unmount aborted, or
 * one a restart replaced, is dropped.
 * With `marksSynced`, a read that lands tells the observer this view caught
 * up, as the other views that recover on a reconnect do; a view that draws
 * more than the patchbay says so itself once all of it is read. A transport
 * answers with a Result and never throws; if one does, the marks are still
 * released, so the next change reads again.
 */
export function usePatchbayLiveReread(
  transport: PatchbayTransport,
  apply: (result: Result<PatchbaySnapshot, ApiError>, answered: number) => void,
  marksSynced = true,
): PatchbayRereads {
  const applyRef = useRef(apply)
  applyRef.current = apply
  const rereadsRef = useRef<PatchbayRereads | null>(null)
  useEffect(() => {
    let disposed = false
    let inFlight: AbortController | null = null
    let readAgain = false
    // The highest ask number heard. A read answers every ask heard before it starts.
    let asked = 0
    const read = async (): Promise<void> => {
      const controller = new AbortController()
      inFlight = controller
      readAgain = false
      const answers = asked
      const epoch = currentSessionEpoch()
      try {
        const result = await transport.loadSnapshot(controller.signal)
        if (inFlight !== controller || disposed || controller.signal.aborted || !isEpochCurrent(epoch)) return
        applyRef.current(result, answers)
        if (result.ok && marksSynced) markViewSynced()
      } finally {
        // A read a restart replaced leaves the marks to the read that replaced it.
        if (inFlight === controller) {
          inFlight = null
          if (readAgain && !disposed) void read()
        }
      }
    }
    const ask = (askNumber: number) => {
      if (disposed) return
      asked = Math.max(asked, askNumber)
      if (inFlight !== null) {
        readAgain = true
        return
      }
      void read()
    }
    const restart = (askNumber: number) => {
      if (disposed) return
      asked = Math.max(asked, askNumber)
      inFlight?.abort()
      void read()
    }
    const cancelPending = () => {
      if (!inFlight) return false
      const pending = inFlight
      inFlight = null
      readAgain = false
      pending.abort()
      return true
    }
    const rereads: PatchbayRereads = { ask, restart, cancelPending }
    rereadsRef.current = rereads
    const readSoon = () => ask(asked)
    const unsubscribeFrames = subscribeObserverFrames((frame) => {
      if (isPatchbayChange(frame)) readSoon()
    })
    const unsubscribeReconnect = subscribeObserverReconnect(readSoon)
    const unsubscribeResync = subscribeObserverResync(readSoon)
    return () => {
      disposed = true
      if (rereadsRef.current === rereads) rereadsRef.current = null
      inFlight?.abort()
      unsubscribeFrames()
      unsubscribeReconnect()
      unsubscribeResync()
    }
  }, [transport, marksSynced])
  return useMemo(
    () => ({
      ask: (askNumber: number) => rereadsRef.current?.ask(askNumber),
      restart: (askNumber: number) => rereadsRef.current?.restart(askNumber),
      cancelPending: () => rereadsRef.current?.cancelPending() ?? false,
    }),
    [],
  )
}
