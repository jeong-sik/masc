// When a screen should call a list "an earlier read".
//
// The read cache marks a value stale for as long as a re-read of it is out,
// and from the moment its topic changes until that re-read lands. On a live
// workspace that is about half a second every few seconds. A screen that
// shows a warning on `stale` alone flashes it with every re-read. These hooks
// hold the warning back until the value has stayed stale for a while.

import { useEffect, useState } from 'react'
import type { Observed } from './resource-cache'

/** How long a value may stay stale before a screen says so. */
export const READ_LATE_AFTER_MS = 3_000

/** Only time spent on this source counts, even when the next source is also pending. */
export function useStayedTrue(on: boolean, afterMs: number, source = ''): boolean {
  const [stayed, setStayed] = useState<string | null>(null)
  useEffect(() => {
    setStayed(null)
    if (!on) return
    const timer = window.setTimeout(() => setStayed(source), afterMs)
    return () => window.clearTimeout(timer)
  }, [on, afterMs, source])
  return on && stayed === source
}

/** True once `observation` has been a stale value for `READ_LATE_AFTER_MS`. */
export function useLateRead(observation: Observed<unknown>, source?: string): boolean {
  return useStayedTrue(observation.kind === 'value' && observation.stale, READ_LATE_AFTER_MS, source)
}
