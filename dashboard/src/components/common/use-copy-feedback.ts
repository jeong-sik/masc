import { useCallback, useEffect, useRef, useState } from 'react'
import { copyToClipboard } from './copyable-code'

export type CopyFeedbackState<T extends string = 'default'> =
  | { readonly key: T; readonly ok: true }
  | { readonly key: T; readonly ok: false }
  | null

export interface UseCopyFeedbackOptions {
  readonly durationMs?: number
  readonly recordFailure?: boolean
}

export interface UseCopyFeedbackResult<T extends string = 'default'> {
  readonly feedback: CopyFeedbackState<T>
  readonly copy: (key: T, value: string, container?: HTMLElement) => Promise<boolean>
  readonly reset: () => void
}

/** Manages transient copy feedback with repeat-click timer reset and unmount cleanup. */
export function useCopyFeedback<T extends string = 'default'>(
  options: UseCopyFeedbackOptions = {},
): UseCopyFeedbackResult<T> {
  const { durationMs = 1500, recordFailure = false } = options
  const [feedback, setFeedback] = useState<CopyFeedbackState<T>>(null)
  const mountedRef = useRef(true)
  const timerRef = useRef<ReturnType<typeof setTimeout> | null>(null)

  const clearTimer = useCallback(() => {
    if (timerRef.current !== null) {
      clearTimeout(timerRef.current)
      timerRef.current = null
    }
  }, [])

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      clearTimer()
    }
  }, [clearTimer])

  const reset = useCallback(() => {
    clearTimer()
    if (mountedRef.current) setFeedback(null)
  }, [clearTimer])

  const copy = useCallback(async (key: T, value: string, container?: HTMLElement): Promise<boolean> => {
    const ok = container === undefined
      ? await copyToClipboard(value)
      : await copyToClipboard(value, container)
    if (!mountedRef.current) return ok
    if (!ok && !recordFailure) return false
    setFeedback({ key, ok })
    clearTimer()
    timerRef.current = setTimeout(() => {
      timerRef.current = null
      if (mountedRef.current) setFeedback(null)
    }, durationMs)
    return ok
  }, [clearTimer, durationMs, recordFailure])

  return { feedback, copy, reset }
}
