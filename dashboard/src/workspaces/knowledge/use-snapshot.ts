import { useCallback, useEffect, useState } from 'react'
import { observedFailed, observedLoading, observedValue, type Observed } from '../../core/resource-cache'
import type { ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'
import { useLatestRead } from '../../lib/use-request'

// Owned by the mounted view and its session only. A normal read clears
// immediately. Only a background recheck of the same mounted resource
// keeps the last successful value until the new result (including errors).
export function useSnapshot<T>(fetch: (signal: AbortSignal) => Promise<Result<T, ApiError>>) {
  const { run } = useLatestRead()
  const [value, setValue] = useState<Observed<T>>(observedLoading)
  const load = useCallback((mode: 'read' | 'revalidate') => {
    void run(async (signal, wanted) => {
      setValue(last => mode === 'revalidate' && last.kind === 'value'
        ? { ...last, stale: true } : observedLoading())
      const result = await fetch(signal)
      if (wanted()) setValue(result.ok ? observedValue(result.value) : observedFailed(result.error))
    })
  }, [fetch, run])
  const read = useCallback(() => load('read'), [load])
  const revalidate = useCallback(() => load('revalidate'), [load])
  useEffect(read, [read])
  return [value, read, revalidate] as const
}
