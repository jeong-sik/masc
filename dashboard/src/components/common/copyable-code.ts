// Clipboard helper — falls back to execCommand('copy') when navigator.clipboard
// is unavailable (e.g. http:// + non-localhost host where Clipboard API is gated).

import { useCallback, useEffect, useRef, useState } from 'react'

export async function copyToClipboard(text: string, container?: HTMLElement): Promise<boolean> {
  if (typeof navigator !== 'undefined' && navigator.clipboard?.writeText) {
    try {
      await navigator.clipboard.writeText(text)
      return true
    } catch {
      // fall through to execCommand fallback
    }
  }
  if (typeof document === 'undefined') return false
  const ta = document.createElement('textarea')
  ta.value = text
  ta.setAttribute('readonly', '')
  ta.style.position = 'absolute'
  ta.style.left = '-9999px'
  const previousFocus = document.activeElement instanceof HTMLElement ? document.activeElement : null
  // Native modal dialogs make the rest of the document inert. A caller in
  // a dialog keeps the fallback selection inside that active dialog.
  const parent = container ?? document.body
  parent.appendChild(ta)
  ta.select()
  let ok = false
  try {
    ok = document.execCommand('copy')
  } catch {
    ok = false
  }
  parent.removeChild(ta)
  if (previousFocus?.isConnected) previousFocus.focus({ preventScroll: true })
  return ok
}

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
    const ok = await copyToClipboard(value, container)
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
