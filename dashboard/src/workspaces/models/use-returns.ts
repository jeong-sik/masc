/** Reads the settings again when something that rests is due back. No notice says that. */

import { useEffect } from 'react'
import { everyStep, type ModelSettings } from './model-types'
import { modelsRead } from './models-read'

/** A computer that slept does not run its timers on time, so the clock is looked at this often. A read that failed is tried again then too. */
const LOOK_AGAIN_MS = 30_000
/** The server leaves out what is over from the first answer after it. A read this much later is not a moment early. */
const MARGIN_MS = 1_000

/**
 * The first moment after the answer at which the server says that something comes back, or an allowance fills again, in
 * Unix seconds. One that had passed by then is not waited for: to ask again would bring the same answer.
 */
function firstReturn(settings: ModelSettings, readAt: number): number | null {
  const accounts = settings.services.flatMap((service) => service.accounts)
  const standings = [
    ...accounts.map((account) => account.standing),
    ...everyStep(settings).flatMap((step) => step.calls.map((call) => call.standing)),
  ]
  const moments = [
    ...standings.flatMap((standing) => standing?.until?.at ?? []),
    ...accounts.flatMap(({ usage }) => usage.flatMap(({ resetsAt }) => resetsAt ?? [])),
    ...[...settings.orders, ...settings.jobs, ...settings.keepers].flatMap((waiting) => waiting.resumesAt ?? []),
  ].filter((at) => at > readAt)
  return moments.length > 0 ? Math.min(...moments) : null
}

/** `readAt` is when the server answered, in Unix seconds on its own clock. */
export function useReturns(settings: ModelSettings, readAt: number): void {
  const returnsAt = firstReturn(settings, readAt)
  useEffect(() => {
    if (returnsAt === null) return
    // The clock of this computer can be wrong, so only the time that passes from here on is read from it.
    const due = Date.now() + (returnsAt - readAt) * 1000 + MARGIN_MS
    let timer: ReturnType<typeof setTimeout>
    const wait = () => {
      const left = due - Date.now()
      timer = setTimeout(() => {
        if (Date.now() >= due) {
          // As a notice does it, so that a read that is out is not cut off.
          modelsRead.invalidate()
          void modelsRead.refresh('sse')
        }
        wait()
      }, left > 0 ? Math.min(left, LOOK_AGAIN_MS) : LOOK_AGAIN_MS)
    }
    wait()
    return () => clearTimeout(timer)
  }, [returnsAt, readAt])
}
