/** What the rack last read of the patchbay, and the clock it judges the reading by. */

import { useCallback, useEffect, useRef, useState, type RefObject, type SetStateAction } from 'react'
import { currentSessionEpoch } from '../../core/auth'
import type { PatchbayPatch, PatchbaySnapshot } from '../../patchbay/patchbay-model'
import { epochSecNow } from './patchbay-rack-helpers'

const CLOCK_TICK_MS = 10_000

export interface RackSnapshot {
  readonly snapshot: PatchbaySnapshot | null
  /** The snapshot changes only with what the server answered: a load, a change it announced, a save. An
   *  answer can carry a cable that rang after the clock's last tick, so the clock is read again with each
   *  one, and the rack never judges fresh data by an older now. */
  readonly update: (next: SetStateAction<PatchbaySnapshot | null>) => void
  /** The patches of the last whole read, and the session it was made in. A save's answer updates the
   *  snapshot while a read is in flight; it neither seeds a route nor moves the line a pulse is told by. */
  readonly lastRead: { readonly epoch: number; readonly patches: readonly PatchbayPatch[] | undefined }
  readonly nowSec: number
  readonly loading: boolean
  readonly setLoading: (loading: boolean) => void
  readonly loadError: string | null
  readonly setLoadError: (error: string | null) => void
}

export function useRackSnapshot(input: {
  readonly initial: PatchbaySnapshot | undefined
  /** A fixed clock in Unix seconds. */
  readonly nowSec: number | undefined
  readonly onChange: ((snapshot: PatchbaySnapshot) => void) | undefined
  readonly mountedRef: RefObject<boolean>
}): RackSnapshot {
  const { initial, nowSec: fixedSec, mountedRef } = input
  const [clockSec, setClockSec] = useState(epochSecNow)
  useEffect(() => {
    if (fixedSec !== undefined) return undefined
    const id = setInterval(() => {
      if (mountedRef.current) setClockSec(epochSecNow())
    }, CLOCK_TICK_MS)
    return () => clearInterval(id)
  }, [fixedSec, mountedRef])

  const [lastRead, setLastRead] = useState<RackSnapshot['lastRead']>(() => ({
    epoch: currentSessionEpoch(), patches: initial?.patches,
  }))
  const [snapshot, setSnapshot] = useState<PatchbaySnapshot | null>(initial ?? null)
  const update = useCallback((next: SetStateAction<PatchbaySnapshot | null>) => {
    setClockSec(epochSecNow())
    if (typeof next !== 'function') setLastRead({ epoch: currentSessionEpoch(), patches: next?.patches })
    setSnapshot(next)
  }, [])
  const onChangeRef = useRef(input.onChange)
  onChangeRef.current = input.onChange
  useEffect(() => {
    if (snapshot !== null) onChangeRef.current?.(snapshot)
  }, [snapshot])
  const [loading, setLoading] = useState(initial === undefined)
  const [loadError, setLoadError] = useState<string | null>(null)

  return { snapshot, update, lastRead, nowSec: fixedSec ?? clockSec, loading, setLoading, loadError, setLoadError }
}
