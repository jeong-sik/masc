import { batch } from '@preact/signals-react'
import { createSseParser, type EventHandler, type SseParserOptions } from './sse-wire.mjs'

export { createSseParser, isSseResponse } from './sse-wire.mjs'

interface SseOptions extends SseParserOptions {
  idleTimeoutMs?: number
  onActivity?: () => void
  signal?: AbortSignal
  onChunkEnd?: () => void
}

/** Schedule a reconnect after both local backoff and the server's retry floor. */
export function scheduleSseRetry(attempt: number, serverFloorMs: number | null, retry: () => void, baseMs = 1_000): () => void {
  const localDelayMs = Math.min(30_000, Math.max(10, baseMs) * 2 ** attempt)
  let remainingMs = Math.max(serverFloorMs ?? 0, localDelayMs)
  let timer: ReturnType<typeof setTimeout>
  const schedule = () => {
    // A browser timer takes a signed 32-bit delay. Keep longer server floors
    // in successive timers, each cancellable by the stream owner.
    const delay = Math.min(remainingMs, 2_147_483_647)
    remainingMs -= delay
    timer = setTimeout(remainingMs > 0 ? schedule : retry, delay)
  }
  schedule()
  return () => clearTimeout(timer)
}

export async function readSse(
  body: ReadableStream<Uint8Array>,
  onEvent: EventHandler,
  options: SseOptions = {},
): Promise<void> {
  const reader = body.getReader()
  const decoder = new TextDecoder()
  const parse = createSseParser(onEvent, options)
  const abort = () => { void reader.cancel().catch(() => {}) }
  options.signal?.addEventListener('abort', abort, { once: true })
  if (options.signal?.aborted) abort()
  const read = async (): Promise<ReadableStreamReadResult<Uint8Array>> => {
    if (options.idleTimeoutMs === undefined) return reader.read()
    let timer: ReturnType<typeof setTimeout> | undefined
    try {
      return await Promise.race([
        reader.read(),
        new Promise<never>((_resolve, reject) => {
          timer = setTimeout(() => reject(new Error('observer stream idle timeout')), options.idleTimeoutMs)
        }),
      ])
    } finally {
      if (timer !== undefined) clearTimeout(timer)
    }
  }
  try {
    while (true) {
      if (options.signal?.aborted) throw new DOMException('Stream stopped', 'AbortError')
      const chunk = await read()
      if (options.signal?.aborted) throw new DOMException('Stream stopped', 'AbortError')
      if (chunk.value?.length) options.onActivity?.()
      const text = decoder.decode(chunk.value, { stream: !chunk.done })
      batch(() => {
        parse(text)
        options.onChunkEnd?.()
      })
      if (chunk.done || options.until?.()) return
    }
  } finally {
    options.signal?.removeEventListener('abort', abort)
    // A stalled source must not keep the caller from reporting an idle or
    // invalid stream while the underlying transport is being cancelled.
    void reader.cancel().catch(() => {})
    reader.releaseLock()
  }
}
