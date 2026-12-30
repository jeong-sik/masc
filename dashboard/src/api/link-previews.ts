// Link preview cards for chat lines that are one bare URL. The server fetches
// and parses the page (`POST /api/v1/dashboard/link-previews`, at most 4 URLs a
// request); this module keeps a per-URL client cache so the same link shown in
// several messages costs one request, and shares one in-flight request between
// callers that ask for the same URL at once.

import { DEFAULT_POST_TIMEOUT_MS } from '../config/constants'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../core/auth'
import { apiReadOnce } from '../core/transport'
import { isRecord } from '../lib/type-guards'

export interface LinkPreview {
  /** The URL the message showed. */
  readonly url: string
  readonly title: string | null
  readonly description: string | null
  readonly site_name: string | null
  readonly image_url: string | null
}

export const LINK_PREVIEW_PATH = '/api/v1/dashboard/link-previews'

/** Only http(s) URLs are previewed; anything else keeps its plain link. */
export function isHttpUrl(url: string): boolean {
  return /^https?:\/\/\S+$/i.test(url)
}

function nullableString(value: unknown): string | null {
  return typeof value === 'string' ? value : null
}

/** The preview the server sent for `url`, or null when it sent none worth a card. */
export function parseLinkPreview(raw: unknown, url: string): LinkPreview | null {
  if (!isRecord(raw) || !isRecord(raw.previews)) return null
  const candidate: unknown = raw.previews[url]
  if (!isRecord(candidate)) return null
  return {
    url,
    title: nullableString(candidate.title),
    description: nullableString(candidate.description),
    site_name: nullableString(candidate.site_name),
    image_url: nullableString(candidate.image_url),
  }
}

/** A successful preview is reused for longer than a recorded failure. */
const SUCCESS_TTL_MS = 15 * 60_000
const ERROR_TTL_MS = 5 * 60_000

type CacheEntry = { readonly at: number; readonly preview: LinkPreview | null }

const cache = new Map<string, CacheEntry>()
const inFlight = new Map<string, Promise<LinkPreview | null>>()

export function clearLinkPreviewCache(): void {
  cache.clear()
  inFlight.clear()
}

sessionEpoch.subscribe(clearLinkPreviewCache)

function cached(entry: CacheEntry | undefined, now: number): LinkPreview | null | undefined {
  if (!entry) return undefined
  const ttl = entry.preview ? SUCCESS_TTL_MS : ERROR_TTL_MS
  return now - entry.at < ttl ? entry.preview : undefined
}

/**
 * Resolves the preview of one URL, or null when the server could not read the
 * page (unreachable, not html, refused address). Null answers are cached too,
 * briefly, so a dead link in a long chat is not asked for again on every render.
 */
export function loadLinkPreview(url: string): Promise<LinkPreview | null> {
  const hit = cached(cache.get(url), Date.now())
  if (hit !== undefined) return Promise.resolve(hit)
  // A session change ends its requests, so a later caller does not join them.
  const startEpoch = currentSessionEpoch()
  const flight = `${startEpoch} ${url}`
  const pending = inFlight.get(flight)
  if (pending) return pending

  const request = apiReadOnce<unknown>(
    { method: 'POST', path: LINK_PREVIEW_PATH, body: { urls: [url] } },
    { timeoutMs: DEFAULT_POST_TIMEOUT_MS },
  ).then(answer => {
    const preview = answer.ok ? parseLinkPreview(answer.value, url) : null
    // An ended request says nothing about the page, and a reply from a prior session never seeds the new one.
    if (isEpochCurrent(startEpoch) && (answer.ok || answer.error.kind !== 'epoch_stale')) {
      cache.set(url, { at: Date.now(), preview })
    }
    return preview
  }).finally(() => {
    if (inFlight.get(flight) === request) inFlight.delete(flight)
  })
  inFlight.set(flight, request)
  return request
}
