// Link preview cards for chat lines that are one bare URL. The server fetches
// and parses the page (`POST /api/v1/dashboard/link-previews`, at most 4 URLs a
// request); this module keeps a per-URL client cache so the same link shown in
// several messages costs one request, and shares one in-flight request between
// callers that ask for the same URL at once.

import { post } from './core'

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

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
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
  const pending = inFlight.get(url)
  if (pending) return pending

  const request: Promise<LinkPreview | null> = post<unknown>(LINK_PREVIEW_PATH, { urls: [url] })
    .then(raw => {
      const preview = parseLinkPreview(raw, url)
      cache.set(url, { at: Date.now(), preview })
      return preview
    })
    .catch(() => {
      cache.set(url, { at: Date.now(), preview: null })
      return null
    })
    .finally(() => {
      inFlight.delete(url)
    })
  inFlight.set(url, request)
  return request
}
