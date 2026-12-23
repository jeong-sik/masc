/** Reads the settings again when something that rests is due back. No notice says that. */

import { useEffect, useMemo, useState } from 'react'
import { restClockDelayMs, someRestIsOver } from '../runtime/quota-rest-groups'
import { everyStep, type ModelSettings } from './model-types'
import { modelsRead } from './models-read'

/** Every moment the server gave for something to come back, or for an allowance to fill again, in Unix seconds. */
function returnsIn(settings: ModelSettings): readonly number[] {
  const accounts = settings.services.flatMap((service) => service.accounts)
  const standings = [
    ...accounts.map((account) => account.standing),
    ...everyStep(settings).flatMap((step) => step.calls.map((call) => call.standing)),
  ]
  return [...new Set([
    ...standings.flatMap((standing) => standing?.until?.at ?? []),
    ...accounts.flatMap(({ usage }) => usage.flatMap(({ resetsAt }) => resetsAt ?? [])),
    ...[...settings.orders, ...settings.jobs, ...settings.keepers].flatMap((waiting) => waiting.resumesAt ?? []),
  ])]
}

export function useReturns(settings: ModelSettings): void {
  const returns = useMemo(() => returnsIn(settings), [settings])
  const [lookedAt, setLookedAt] = useState(0)
  useEffect(() => {
    const delay = restClockDelayMs(returns, Date.now())
    if (delay === null) return
    const timer = setTimeout(() => {
      const now = Date.now()
      setLookedAt(now)
      if (someRestIsOver(returns, now)) void modelsRead.refresh('manual')
    }, delay)
    return () => clearTimeout(timer)
  }, [returns, lookedAt])
}
