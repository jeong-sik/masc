/** A POST that the server answers with a stream of events. It is let go when whoever asked stops, or the session ends. */

import { currentSessionEpoch, isEpochCurrent, resolveWorkspaceUrl, sessionEpoch } from '../../../core/auth'
import { ssePostHeaders } from '../../../core/transport'
import { isSseResponse, readSse } from '../../../lib/sse-reader'
import { isRecord } from '../../../lib/type-guards'

export type StreamEnd =
  | { readonly kind: 'ended' }
  /** `signal` was aborted, or the session is another one now. */
  | { readonly kind: 'stopped' }
  /** `message` is empty when the server gave no reason. */
  | { readonly kind: 'failed'; readonly message: string }

export interface StreamOptions {
  readonly signal: AbortSignal
  readonly fetchImpl?: typeof fetch
}

async function reasonOf(response: Response): Promise<string> {
  try {
    const body: unknown = await response.json()
    if (isRecord(body) && typeof body.error === 'string') return body.error
  } catch {
    // The status is all there is to say.
  }
  return `HTTP ${response.status}`
}

/** `until` ends the read early: the server has said the last thing, but keeps the stream open. */
export async function postStream(path: string, body: unknown, { signal, fetchImpl = fetch, onEvent, until }: StreamOptions & {
  readonly onEvent: (name: string, data: string) => void
  readonly until?: () => boolean
}): Promise<StreamEnd> {
  const epoch = currentSessionEpoch()
  const stop = new AbortController()
  const abort = () => stop.abort()
  const unfollow = sessionEpoch.subscribe((now) => { if (now !== epoch) abort() })
  signal.addEventListener('abort', abort, { once: true })
  if (signal.aborted) abort()
  try {
    const response = await fetchImpl(resolveWorkspaceUrl(path), {
      method: 'POST',
      credentials: 'same-origin',
      headers: ssePostHeaders(true),
      body: JSON.stringify(body),
      signal: stop.signal,
    })
    if (!response.ok) return { kind: 'failed', message: await reasonOf(response) }
    if (!isSseResponse(response)) return { kind: 'failed', message: '' }
    await readSse(response.body, (name, data) => {
      if (isEpochCurrent(epoch)) onEvent(name, data)
    }, { signal: stop.signal, ...(until && { until }) })
    return { kind: 'ended' }
  } catch (error) {
    if (stop.signal.aborted) return { kind: 'stopped' }
    return { kind: 'failed', message: error instanceof Error ? error.message : String(error) }
  } finally {
    unfollow()
    signal.removeEventListener('abort', abort)
  }
}
