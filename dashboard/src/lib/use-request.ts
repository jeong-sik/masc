/**
 * The two ways a component asks the server for something, with the answers it must not use dropped.
 *
 * An answer is wanted while the component that asked is on screen, in the
 * session it asked in, and nothing has taken its place. The work passed to
 * `run` asks `wanted()` after each await, before it changes anything.
 */

import { useCallback, useEffect, useRef, useState } from 'react'
import { currentSessionEpoch, isEpochCurrent } from '../core/auth'

/** Writes that must not overlap. `K` names them, so each button can say which one is running. */
export interface OneWrite<K extends string> {
  readonly running: K | null
  /** Whether a write is running now. Two submits can arrive before React disables the button. */
  readonly inFlight: () => boolean
  /** Does nothing while another write is running. */
  readonly run: (kind: K, work: (wanted: () => boolean) => Promise<void>) => Promise<void>
  /** Forgets the running write: its answer is no longer wanted. */
  readonly drop: () => void
}

export function useOneWrite<K extends string>(): OneWrite<K> {
  const [running, setRunning] = useState<K | null>(null)
  const turn = useRef({ id: 0, busy: false })

  const drop = useCallback(() => {
    turn.current = { id: turn.current.id + 1, busy: false }
    setRunning(null)
  }, [])
  useEffect(() => drop, [drop])

  const inFlight = useCallback(() => turn.current.busy, [])

  const run = useCallback(async (kind: K, work: (wanted: () => boolean) => Promise<void>) => {
    if (turn.current.busy) return
    const id = turn.current.id + 1
    turn.current = { id, busy: true }
    const epoch = currentSessionEpoch()
    const mine = () => turn.current.id === id
    setRunning(kind)
    try {
      await work(() => mine() && isEpochCurrent(epoch))
    } finally {
      if (mine()) {
        turn.current = { id, busy: false }
        setRunning(null)
      }
    }
  }, [])

  return { running, inFlight, run, drop }
}

/** A read whose newest request wins. */
export interface LatestRead {
  readonly loading: boolean
  /** Aborts the read before it. */
  readonly run: (work: (signal: AbortSignal, wanted: () => boolean) => Promise<void>) => Promise<void>
  readonly drop: () => void
}

export function useLatestRead(): LatestRead {
  const [loading, setLoading] = useState(false)
  const active = useRef<AbortController | null>(null)

  const drop = useCallback(() => {
    active.current?.abort()
    active.current = null
    setLoading(false)
  }, [])
  useEffect(() => drop, [drop])

  const run = useCallback(async (work: (signal: AbortSignal, wanted: () => boolean) => Promise<void>) => {
    active.current?.abort()
    const controller = new AbortController()
    active.current = controller
    const epoch = currentSessionEpoch()
    const mine = () => active.current === controller
    setLoading(true)
    try {
      await work(controller.signal, () => mine() && isEpochCurrent(epoch))
    } finally {
      if (mine()) {
        active.current = null
        setLoading(false)
      }
    }
  }, [])

  return { loading, run, drop }
}
