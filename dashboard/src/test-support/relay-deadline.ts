import { act } from '@testing-library/react'
import type { OperationType } from 'relay-runtime'
import { expect, vi } from 'vitest'
import { DEFAULT_GET_TIMEOUT_MS } from '../config/constants'
import type { StoreRead } from '../core/relay-store-read'

/** Let the real read subscribe, then withhold the network answer. The
 * deadline is observable even when Relay shares the underlying GET. */
export async function expectStoreReadDeadline<Q extends OperationType>(read: StoreRead<Q>) {
  const original = globalThis.fetch
  const unanswered = vi.fn<typeof fetch>(() => new Promise<Response>(() => {}))
  globalThis.fetch = unanswered
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  try {
    const completed = vi.fn()
    await act(async () => {
      void read.refresh('manual').then(completed)
      await vi.advanceTimersByTimeAsync(DEFAULT_GET_TIMEOUT_MS - 1)
    })
    expect(unanswered).toHaveBeenCalledTimes(1)
    const signal = unanswered.mock.calls[0]?.[1]?.signal
    expect(signal?.aborted).toBe(false)
    expect(completed).not.toHaveBeenCalled()
    await act(async () => { await vi.advanceTimersByTimeAsync(1) })
    expect(completed).toHaveBeenCalledWith(expect.objectContaining({
      kind: 'failed', retryable: true, error: expect.objectContaining({ kind: 'timeout' }),
    }))
    expect(signal?.aborted).toBe(true)
  } finally {
    vi.useRealTimers()
    globalThis.fetch = original
  }
}
