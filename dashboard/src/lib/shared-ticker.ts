// Refcounted, visibility-aware shared interval factory.
//
// `now-signal.ts` (1 s & 5 s wall-clock for elapsed-duration displays) and
// `components/common/time-ago.ts` (30 s relative-clock for `<TimeAgo />`)
// share one visibility listener: intervals pause at 0 Hz while `document.hidden`
// is true and snap all active tickers back to the current clock inside a single
// Preact `batch()` when the tab becomes visible again.
//
// Returns a `signal` (callers `.value` it from render) and a `use()`
// hook (callers call it from a component to participate in refcounting).
// SSR no-op, lazy start, refcount can never go negative. The value is read
// again when the interval starts, and the interval starts in a layout effect:
// a consumer that mounts after an idle stretch is drawn again with the current
// clock before the browser paints, so the moment the last consumer left is
// never on screen.

import { batch, signal, type Signal } from '@preact/signals'
import { useLayoutEffect } from 'preact/hooks'

export interface SharedTicker {
  signal: Signal<number>
  use: (active?: boolean) => void
}

interface ManagedTicker {
  pause(): void
  resume(): void
}

const activeTickers = new Set<ManagedTicker>()
let visibilityGuardInstalled = false

function isDocumentHidden(): boolean {
  return typeof document !== 'undefined' && document.hidden === true
}

function ensureVisibilityGuard(): void {
  if (visibilityGuardInstalled || typeof document === 'undefined') return
  visibilityGuardInstalled = true
  document.addEventListener('visibilitychange', () => {
    if (activeTickers.size === 0) return
    if (isDocumentHidden()) {
      for (const ticker of activeTickers) ticker.pause()
    } else {
      batch(() => {
        for (const ticker of activeTickers) ticker.resume()
      })
    }
  })
}

export function createSharedTicker(
  intervalMs: number,
  initialValue: () => number = () => Date.now(),
): SharedTicker {
  const sig = signal(initialValue())
  let timerId: number | null = null
  let consumerCount = 0

  function clearTimer(): void {
    if (timerId == null) return
    if (typeof window === 'undefined') return
    window.clearInterval(timerId)
    timerId = null
  }

  function armTimer(): void {
    if (timerId != null) return
    if (typeof window === 'undefined') return
    if (isDocumentHidden()) return
    // Refresh the clock immediately on start/resume so consumers never render
    // a stale timestamp captured before an idle or hidden-tab stretch.
    sig.value = initialValue()
    timerId = window.setInterval(() => {
      if (isDocumentHidden()) {
        clearTimer()
        return
      }
      sig.value = initialValue()
    }, intervalMs)
  }

  const managed: ManagedTicker = {
    pause: clearTimer,
    resume: armTimer,
  }

  function start(): void {
    ensureVisibilityGuard()
    activeTickers.add(managed)
    armTimer()
  }

  function stop(): void {
    activeTickers.delete(managed)
    clearTimer()
  }

  function use(active = true): void {
    useLayoutEffect(() => {
      if (!active) return
      consumerCount += 1
      start()
      return () => {
        consumerCount = Math.max(0, consumerCount - 1)
        if (consumerCount === 0) stop()
      }
    }, [active])
  }

  return { signal: sig, use }
}
