import { useCallback, useEffect, useState } from 'react'
import { observedFailed, observedLoading, observedValue, type Observed } from '../../core/resource-cache'
import type { ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'
import { useLatestRead } from '../../lib/use-request'

// Owned by the mounted view and its session only. The old post may have
// become private. Do not use it as evidence while reading the change.
export function useSnapshot<T>(fetch: (signal: AbortSignal) => Promise<Result<T, ApiError>>) {
  const { run } = useLatestRead()
  const [value, setValue] = useState<Observed<T>>(observedLoading)
  const read = useCallback(() => {
    void run(async (signal, wanted) => {
      setValue(observedLoading())
      const result = await fetch(signal)
      if (wanted()) setValue(result.ok ? observedValue(result.value) : observedFailed(result.error))
    })
  }, [fetch, run])
  useEffect(read, [read])
  return [value, read] as const
}
