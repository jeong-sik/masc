/**
 * Authenticated Keeper Portrait Cache (`URL.createObjectURL` + `sessionEpoch` fence).
 *
 * Loads portraits via session-cookie `fetch` (`credentials: 'same-origin'`):
 * - authenticated member (`canAccessMemberWorkspace(session)`): fetches with `same-origin` cookies
 * - guest `player` / unauthenticated / probing / unavailable sessions: returns `null` immediately (0× HTTP)
 * - caches `401`/`403`/`404`/`410`/non-image misses per `(sessionEpoch, sessionKey, url)` to prevent retry storms
 * - aborts stale requests and revokes their epoch's cached `blob:` URLs when the session changes.
 */

import { useEffect, useState } from 'preact/hooks'
import {
  authSession,
  canAccessMemberWorkspace,
  currentSessionEpoch,
  isEpochCurrent,
  resolveWorkspaceUrl,
  sessionEpoch,
  type AuthSession,
} from '../core/auth'

type PortraitCacheEntry =
  | { readonly kind: 'ok'; readonly epoch: number; readonly blobUrl: string }
  | { readonly kind: 'miss'; readonly epoch: number }

const portraitEntries = new Map<string, PortraitCacheEntry>()
interface PendingPortrait {
  readonly epoch: number
  readonly controller: AbortController
  readonly result: Promise<string | null>
  readers: number
}
const inFlightPortraits = new Map<string, PendingPortrait>()

export function canFetchPortraitForSession(session: AuthSession): boolean {
  return canAccessMemberWorkspace(session)
}

function sessionCacheTag(session: AuthSession): string {
  if ('accountId' in session) return `acct:${session.accountId}`
  return session.kind
}

function isDirectImageSrc(url: string): boolean {
  return url.startsWith('blob:') || url.startsWith('data:')
}

// Cache only terminal auth/missing statuses so transient 5xx/429/network
// outages recover on the next render instead of pinning misses for the session.
function isTerminalPortraitMissStatus(status: number): boolean {
  return status === 401 || status === 403 || status === 404 || status === 410
}

function discardPortraitsExcept(keepEpoch?: number): void {
  // Detach every stale entry before an abort or revoke can start another read.
  const blobs: string[] = []
  const controllers: AbortController[] = []
  for (const [key, entry] of portraitEntries) {
    if (entry.epoch === keepEpoch) continue
    portraitEntries.delete(key)
    if (entry.kind === 'ok') blobs.push(entry.blobUrl)
  }
  for (const [key, flight] of inFlightPortraits) {
    if (flight.epoch === keepEpoch) continue
    inFlightPortraits.delete(key)
    controllers.push(flight.controller)
  }
  for (const controller of controllers) controller.abort()
  if (typeof URL !== 'undefined' && typeof URL.revokeObjectURL === 'function') {
    for (const blob of blobs) {
      try {
        URL.revokeObjectURL(blob)
      } catch {
        /* ignore revoke errors in non-browser test envs */
      }
    }
  }
}

sessionEpoch.subscribe(() => discardPortraitsExcept(currentSessionEpoch()))

export function getCachedAuthenticatedPortrait(url: string | null): {
  readonly hit: boolean
  readonly blobUrl: string | null
} {
  if (!url) return { hit: true, blobUrl: null }
  if (isDirectImageSrc(url)) return { hit: true, blobUrl: url }

  const session = authSession.peek()
  if (!canFetchPortraitForSession(session)) return { hit: true, blobUrl: null }

  const resolvedUrl = resolveWorkspaceUrl(url)
  const key = `${currentSessionEpoch()}:${sessionCacheTag(session)}:${resolvedUrl}`
  const existing = portraitEntries.get(key)
  if (!existing) return { hit: false, blobUrl: null }
  return {
    hit: true,
    blobUrl: existing.kind === 'ok' ? existing.blobUrl : null,
  }
}

async function fetchPortrait(
  url: string, key: string, epoch: number, signal: AbortSignal, fetchImpl: typeof fetch,
): Promise<string | null> {
  try {
    const response = await fetchImpl(url, {
      method: 'GET',
      credentials: 'same-origin',
      headers: { Accept: 'image/png,image/*;q=0.9,*/*;q=0.1' },
      signal,
    })
    if (signal.aborted || !isEpochCurrent(epoch)) return null
    if (!response.ok) {
      if (isTerminalPortraitMissStatus(response.status)) portraitEntries.set(key, { kind: 'miss', epoch })
      return null
    }
    const ct = (response.headers.get('content-type') ?? '').toLowerCase()
    if (ct && !ct.startsWith('image/')) {
      portraitEntries.set(key, { kind: 'miss', epoch })
      return null
    }
    const blob = await response.blob()
    if (signal.aborted || !isEpochCurrent(epoch)) return null
    if (blob.size === 0) {
      portraitEntries.set(key, { kind: 'miss', epoch })
      return null
    }
    const blobUrl = URL.createObjectURL(blob)
    portraitEntries.set(key, { kind: 'ok', epoch, blobUrl })
    return blobUrl
  } catch {
    return null
  }
}

export async function loadAuthenticatedPortrait(
  url: string,
  fetchImpl: typeof fetch = globalThis.fetch,
  reader?: AbortSignal,
): Promise<string | null> {
  if (!url || reader?.aborted) return null
  if (isDirectImageSrc(url)) return url
  if (typeof URL === 'undefined' || typeof URL.createObjectURL !== 'function') return null

  const session = authSession.peek()
  if (!canFetchPortraitForSession(session)) return null

  const epoch = currentSessionEpoch()
  const resolvedUrl = resolveWorkspaceUrl(url)
  const key = `${epoch}:${sessionCacheTag(session)}:${resolvedUrl}`
  const cached = portraitEntries.get(key)
  if (cached) return cached.kind === 'ok' ? cached.blobUrl : null

  let pending = inFlightPortraits.get(key)
  let startFetch: (() => void) | undefined
  if (!pending) {
    const controller = new AbortController()
    const result = new Promise<string | null>(resolve => {
      startFetch = () => resolve(controller.signal.aborted
        ? null
        : fetchPortrait(resolvedUrl, key, epoch, controller.signal, fetchImpl))
    }).finally(() => {
      if (inFlightPortraits.get(key)?.controller === controller) inFlightPortraits.delete(key)
    })
    pending = { epoch, controller, result, readers: 0 }
    inFlightPortraits.set(key, pending)
  }

  const flight = pending
  flight.readers++
  let attached = true
  const leave = () => {
    if (!attached) return
    attached = false
    if (--flight.readers === 0 && inFlightPortraits.get(key) === flight) {
      inFlightPortraits.delete(key)
      flight.controller.abort()
    }
  }
  reader?.addEventListener('abort', leave, { once: true })
  if (reader?.aborted) leave()
  try {
    // Transport may synchronously cancel this reader or join the same request.
    startFetch?.()
    const src = await flight.result
    return reader?.aborted ? null : src
  } finally {
    reader?.removeEventListener('abort', leave)
    leave()
  }
}

export function useAuthenticatedPortrait(url: string | null): string | null {
  const epoch = sessionEpoch.value
  const session = authSession.value
  const sessionKey = sessionCacheTag(session)
  const eligible = url !== null && (isDirectImageSrc(url) || canFetchPortraitForSession(session))

  const [, repaint] = useState(0)

  useEffect(() => {
    if (!url || !eligible || getCachedAuthenticatedPortrait(url).hit) return
    const reader = new AbortController()
    void loadAuthenticatedPortrait(url, globalThis.fetch, reader.signal).then(blobUrl => {
      if (!reader.signal.aborted && blobUrl !== null) repaint(revision => revision + 1)
    })
    return () => reader.abort()
  }, [url, eligible, epoch, sessionKey])

  // Only the current session and requested outfit can supply this frame.
  return eligible ? getCachedAuthenticatedPortrait(url).blobUrl : null
}

export function resetPortraitCacheForTests(): void {
  discardPortraitsExcept()
}
