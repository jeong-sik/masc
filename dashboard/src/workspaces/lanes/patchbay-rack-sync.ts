/**
 * When the rack reads the patchbay, and in what order a read and a write reach it.
 *
 * One reader serves the mount, the refresh button, the server's announcements and the reads a write asks
 * for. Otherwise Relay can join a read after a receipt to a request sent before it.
 */

import { useCallback, useEffect, useMemo, useRef, useState, type RefObject } from 'react'
import { markViewSynced } from '../../core/observer'
import { usePatchbayLiveReread } from './patchbay-live'
import type { PatchbayPatch, PatchbaySnapshot } from '../../patchbay/patchbay-model'
import type { RackSnapshot } from './patchbay-rack-snapshot'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'

/** The requester decides whether this read may replace the working copy. */
type RequestedRead =
  | { readonly kind: 'refresh' }
  | { readonly kind: 'compare' }
  | { readonly kind: 'discard'; readonly draft: PatchbayPatch }
  | { readonly kind: 'freeId'; readonly takenId: string }

export interface RackSync {
  /** Reads now. A read in flight is dropped. Stable. */
  readonly readNow: () => void
  /** The user requested the same full read as the rack refresh button. */
  readonly refresh: () => void
  /** Reads the stored patches in place of `edited`, if that is still the draft on the rack. */
  readonly readToDiscard: (edited: PatchbayPatch) => void
  /** Refresh the listing after a rejected revision, without discarding the draft or changing the selection. */
  readonly readForComparison: () => void
  readonly readForFreeId: (takenId: string) => void
  /** Reads once the write in progress has ended. */
  readonly readAfterWrite: () => void
  /** Drops a read that began before the write that has just ended. True when there was one no one waits on by name. */
  readonly dropOverlapping: () => boolean
  /** Drops the read in flight and reads again after the write. */
  readonly replayOverlapping: () => void
  /** A read during a preset write must reach its guard before the next write, even before React renders. */
  readonly duringApplyRef: RefObject<((read: PatchbaySnapshot | null) => void) | null>
}

export interface RackSyncInput {
  readonly transport: PatchbayTransport
  readonly mountedRef: RefObject<boolean>
  readonly store: RackSnapshot
  readonly refreshToken: number | undefined
  /** The mount reads the first snapshot. It does not when the caller gave one. */
  readonly startsRead: boolean
  /** On a practice rack a read supplies the port catalogue and templates. It never selects a saved patch over a lesson. */
  readonly practising: boolean
  readonly saving: boolean
  readonly writeInFlightRef: RefObject<boolean>
  /** A form holds typed text. */
  readonly holdsInput: boolean
  readonly draft: PatchbayPatch | null
  /** Puts a read on the rack that the reader asked for. */
  readonly onRefreshed: (next: PatchbaySnapshot, discard: PatchbayPatch | undefined) => void
  /** Puts a read on the rack that no one is waiting for. */
  readonly onAnnounced: (next: PatchbaySnapshot) => void
  /** `listed` is null when the list could not be read. */
  readonly onTakenId: (takenId: string, listed: PatchbaySnapshot | null) => void
}

export function useRackSync(input: RackSyncInput): RackSync {
  const { transport, mountedRef, store, saving, writeInFlightRef } = input
  const { setLoading, setLoadError } = store
  const requestedRef = useRef<RequestedRead | null>(null)
  const [refreshAfterWrite, setRefreshAfterWrite] = useState(false)
  const duringApplyRef = useRef<RackSync['duringApplyRef']['current']>(null)

  const rereads = usePatchbayLiveReread(transport, (res) => {
    if (!mountedRef.current) return
    const request = requestedRef.current
    if (input.practising) {
      requestedRef.current = null
      setLoading(false)
      setLoadError(res.ok ? null : res.error.message)
      if (res.ok) {
        store.update(res.value)
        if (request === null) markViewSynced()
      }
      return
    }
    // A read between the group writes and the patch write is partial.
    // Never let it tear down the sheet and expose a different editable patch.
    if (duringApplyRef.current && (request === null || request.kind === 'refresh')) {
      duringApplyRef.current(res.ok ? res.value : null)
      requestedRef.current = null
      setLoading(false)
      setRefreshAfterWrite(true)
      return
    }
    // A read that overlaps a write can show a change newer than its
    // receipt. Resolve that ordering with one fresh read after settlement.
    if (writeInFlightRef.current && res.ok) setRefreshAfterWrite(true)
    if (request !== null) {
      requestedRef.current = null
      setLoading(false)
      if (request.kind === 'freeId') input.onTakenId(request.takenId, res.ok ? res.value : null)
      else if (!res.ok) setLoadError(res.error.message)
      else if (request.kind === 'compare' || input.holdsInput || writeInFlightRef.current
        || (request.kind === 'discard' && request.draft !== input.draft)) {
        input.onAnnounced(res.value)
      } else input.onRefreshed(res.value, request.kind === 'discard' ? request.draft : undefined)
      return
    }
    if (res.ok) {
      input.onAnnounced(res.value)
      markViewSynced()
    } else setLoadError(res.error.message)
  }, false)

  useEffect(() => {
    if (saving || !refreshAfterWrite) return
    setRefreshAfterWrite(false)
    rereads.restart(0)
  }, [refreshAfterWrite, rereads, saving])

  const refresh = useCallback(() => {
    requestedRef.current ??= { kind: 'refresh' }
    setLoading(true)
    rereads.restart(0)
  }, [rereads, setLoading])
  const skipInitialReadRef = useRef(!input.startsRead)
  useEffect(() => {
    if (skipInitialReadRef.current) {
      skipInitialReadRef.current = false
      return
    }
    refresh()
  }, [input.refreshToken, transport, refresh])

  const readNow = useCallback(() => rereads.restart(0), [rereads])
  return useMemo(() => ({
    readNow, refresh,
    readForComparison: () => {
      requestedRef.current = { kind: 'compare' }
      setLoading(true)
      readNow()
    },
    readToDiscard: (edited) => {
      requestedRef.current = { kind: 'discard', draft: edited }
      setLoading(true)
      readNow()
    },
    readForFreeId: (takenId) => {
      requestedRef.current = { kind: 'freeId', takenId }
      readNow()
    },
    readAfterWrite: () => setRefreshAfterWrite(true),
    dropOverlapping: () => {
      const request = requestedRef.current
      if ((request !== null && request.kind !== 'refresh') || !rereads.cancelPending()) return false
      requestedRef.current = null
      setLoading(false)
      return true
    },
    replayOverlapping: () => {
      if (rereads.cancelPending()) setRefreshAfterWrite(true)
    },
    duringApplyRef,
  }), [readNow, refresh, rereads, setLoading])
}
