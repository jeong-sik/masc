/** A POST that the server answers with a stream of events. It is let go when whoever asked stops, or the session ends. */

import { currentSessionEpoch, getActiveCsrfToken, isEpochCurrent, refreshSessionCsrf, resolveWorkspaceUrl, sessionEpoch } from '../../../core/auth'
import { ssePostHeaders, streamRefusal, type ApiError } from '../../../core/transport'
import { isSseResponse, readSse } from '../../../lib/sse-reader'

export type StreamEnd =
  | { readonly kind: 'ended' }
  /** `signal` was aborted, or the session is another one now. */
  | { readonly kind: 'stopped' }
  /** The server did not begin. */
  | { readonly kind: 'turned_down'; readonly message: string; readonly code: string | null }
  /** The connection broke, before the first event or after it. */
  | { readonly kind: 'cut' }

export interface StreamOptions {
  readonly signal: AbortSignal
  readonly fetchImpl?: typeof fetch
}

/** The server writes something every 30 seconds while a stream is open. Once three of those stay away, nobody is there. */
const IDLE_MS = 90_000

// A bad gateway, an idle timeout or an unreadable success cannot prove the
// upstream skipped the login or the paid question.
const turnedDown = ({ status, message, code }: ApiError): StreamEnd =>
  status !== null && status >= 400 && status < 500 && status !== 408
    ? { kind: 'turned_down', message, code }
    : { kind: 'cut' }

/** `until` ends the read early: the server has said the last thing, but keeps the stream open. */
export async function postStream(path: string, body: unknown, { signal, fetchImpl = fetch, onEvent, until }: StreamOptions & {
  readonly onEvent: (name: string, data: string) => void
  readonly until?: () => boolean
}): Promise<StreamEnd> {
  if (signal.aborted) return { kind: 'stopped' }
  const epoch = currentSessionEpoch()
  const stop = new AbortController()
  const abort = () => stop.abort()
  const unfollow = sessionEpoch.subscribe((now) => { if (now !== epoch) abort() })
  signal.addEventListener('abort', abort, { once: true })
  if (signal.aborted) abort()
  const send = () => fetchImpl(resolveWorkspaceUrl(path), {
    method: 'POST',
    credentials: 'same-origin',
    headers: ssePostHeaders(true),
    body: JSON.stringify(body),
    signal: stop.signal,
  })
  try {
    const token = getActiveCsrfToken()
    let response = await send()
    if (!response.ok) {
      const error = await streamRefusal(response)
      // Another tab has signed in since, and this one still has the token from before. Nothing was begun with it.
      const fresh = error.kind === 'csrf_rejected' ? await refreshSessionCsrf(fetchImpl) : null
      if (stop.signal.aborted) return { kind: 'stopped' }
      if (fresh === null || fresh === token) return turnedDown(error)
      response = await send()
      if (!response.ok) return turnedDown(await streamRefusal(response))
    }
    if (stop.signal.aborted) return { kind: 'stopped' }
    if (response.status !== 200 || !isSseResponse(response)) return { kind: 'cut' }
    await readSse(response.body, (name, data) => {
      if (!stop.signal.aborted && isEpochCurrent(epoch)) onEvent(name, data)
    }, { signal: stop.signal, idleTimeoutMs: IDLE_MS, ...(until && { until }) })
    return { kind: stop.signal.aborted ? 'stopped' : 'ended' }
  } catch {
    return { kind: stop.signal.aborted ? 'stopped' : 'cut' }
  } finally {
    unfollow()
    signal.removeEventListener('abort', abort)
  }
}
