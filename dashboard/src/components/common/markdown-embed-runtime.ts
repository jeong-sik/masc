// Authenticated embed metadata batching, lazy workspace media hydration
// (images + audio/video/MIDI/document fallback), YouTube click-to-play slots,
// and lazy MathML hydration for `markdown-renderer.ts`.

import { html } from '../../lib/html'
import { preventRepeatedEnter } from '../../lib/keyboard'
import { createIsland, type Island } from '../../lib/island'
import { wrapWithVirtualRowPin, type VirtualRowPinContextValue } from '../primitives/virtual-row-pin'
import type { AttachmentRef } from '../../api/attachments'
import {
  authSession,
  canAccessMemberWorkspace,
  isEpochCurrent,
  isSharedWorkspaceReadOnly,
} from '../../core/auth'
import { graphql, readInlineData } from 'relay-runtime'
import { noticeNamesFor } from '../../core/observer-notice'
import { fetchRelayQuery } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import type { ApiError } from '../../core/transport'
import type { MarkdownEmbedRuntimeArtifactsQuery } from '../../__generated__/MarkdownEmbedRuntimeArtifactsQuery.graphql'
import type { MarkdownEmbedRuntimeWikiPagesQuery } from '../../__generated__/MarkdownEmbedRuntimeWikiPagesQuery.graphql'
import type { WikiEmbedCard_page$key } from '../../__generated__/WikiEmbedCard_page.graphql'
import {
  classifyWorkspaceMediaMime,
  extractAttachmentIdFromPath,
  extractWorkspaceMediaSha256,
  isValidPublishedArtifactId,
  isValidWikiSlug,
  isValidYoutubeVideoId,
  isWorkspaceAttachmentPath,
  isWorkspaceMediaPath,
  withDefaultAttachmentThumbnail,
} from '../../lib/keeper-media'
import { err, ok, type Result } from '../../lib/result'
import {
  acquireWorkspaceMediaObjectUrl,
  fetchWorkspaceAttachmentMeta,
  peekWorkspaceMediaObjectUrl,
  type WorkspaceMediaError,
  type WorkspaceMediaObjectUrlLease,
} from '../../lib/workspace-media-cache'
import { ROUTE } from '../../routes/paths'
import { asNonEmptyString } from '../../lib/json-coerce'
import { decodeFailed } from '../../core/transport'

const MEDIA_OBSERVER_ROOT_MARGIN = '200px'
const DEFAULT_MEDIA_ALT = '작업 공간 이미지'
const MARKDOWN_THUMBNAIL_MAX_PX = 640
const EMBED_INDEX_TTL_MS = 15_000
const ARTIFACT_EMBED_META_KEY = 'embed-meta:artifacts'

// ── Optional Authenticated Embed Metadata Cache (resourceCache-backed) ──

type EmbedMetadata =
  | { readonly status: 'found'; readonly title: string; readonly summary: string | null; readonly meta: string }
  | { readonly status: 'not_found' }

export function clearEmbedMetadataCache(): void {
  resourceCache.invalidateKey(ARTIFACT_EMBED_META_KEY)
}

const markdownEmbedRuntimeArtifactsQuery = graphql`
  query MarkdownEmbedRuntimeArtifactsQuery {
    publishedArtifacts {
      __typename
      ... on PublishedArtifactsListing {
        publishedArtifacts {
          artifactId
          latestRevision {
            title
            summary
            format
            revision
          }
        }
      }
      ... on PublishedArtifactsUnavailable {
        message
      }
    }
  }
`

type RelayEmbedArtifactFormat = Extract<
  MarkdownEmbedRuntimeArtifactsQuery['response']['publishedArtifacts'],
  { readonly __typename: 'PublishedArtifactsListing' }
>['publishedArtifacts'][number]['latestRevision']['format']

function formatEmbedArtifactLabel(format: RelayEmbedArtifactFormat): string | null {
  switch (format) {
    case 'HTML':
    case 'HTML_WITH_SCRIPTS':
      return 'HTML'
    case 'MARKDOWN':
      return 'MARKDOWN'
    default: {
      const unnamed: '%future added value' = format
      void unnamed
      return null
    }
  }
}

async function loadArtifactIndexMetaMap(signal: AbortSignal): Promise<Result<Map<string, EmbedMetadata>, ApiError>> {
  const res = await fetchRelayQuery<MarkdownEmbedRuntimeArtifactsQuery>(
    markdownEmbedRuntimeArtifactsQuery,
    {},
    { signal },
  )
  if (!res.ok) return res
  const listing = res.value?.publishedArtifacts
  if (!listing) {
    return err(decodeFailed('Invalid publishedArtifacts GraphQL payload', 'decode'))
  }
  switch (listing.__typename) {
    case 'PublishedArtifactsListing': {
      const map = new Map<string, EmbedMetadata>()
      for (const row of listing.publishedArtifacts) {
        const id = asNonEmptyString(row.artifactId)
        if (!id) continue
        const latest = row.latestRevision
        const format = formatEmbedArtifactLabel(latest.format)
        if (!format) continue
        const title = asNonEmptyString(latest.title) ?? id
        const summary = asNonEmptyString(latest.summary)
        const rev = typeof latest.revision === 'number' && Number.isFinite(latest.revision)
          ? `rev ${latest.revision}`
          : null
        const meta = rev ? `${format} · ${rev}` : format
        map.set(id, { status: 'found', title, summary, meta })
      }
      return ok(map)
    }
    case 'PublishedArtifactsUnavailable':
      return err({
        kind: 'server',
        status: 500,
        code: 'published_artifacts_unavailable',
        message: listing.message,
        retryable: true,
      })
    default: {
      const unnamed: '%other' = listing.__typename
      return err(decodeFailed(`Unknown publishedArtifacts GraphQL union member: ${String(unnamed)}`, 'decode'))
    }
  }
}

const markdownEmbedRuntimeWikiPagesQuery = graphql`
  query MarkdownEmbedRuntimeWikiPagesQuery($slugs: [String!]!) {
    wikiPages(slugs: $slugs) {
      ...WikiEmbedCard_page
    }
  }
`

const wikiEmbedCardFragment = graphql`
  fragment WikiEmbedCard_page on WikiPage @inline {
    slug
    title
    summary
    revision
  }
`

async function fetchWikiEmbedMetaMap(
  slugs: readonly string[],
  epoch: number,
  signal: AbortSignal,
): Promise<ReadonlyMap<string, EmbedMetadata> | null> {
  if (slugs.length === 0 || !canAccessMemberWorkspace(authSession.peek()) || !isEpochCurrent(epoch)) return null
  const result = await fetchRelayQuery<MarkdownEmbedRuntimeWikiPagesQuery>(
    markdownEmbedRuntimeWikiPagesQuery,
    { slugs: [...slugs] },
    { signal },
  )
  if (!result.ok || signal.aborted || !isEpochCurrent(epoch)) return null
  const pages = result.value.wikiPages
  if (!Array.isArray(pages)) return null
  const metadata = new Map<string, EmbedMetadata>()
  for (const [index, slug] of slugs.entries()) {
    const pageRef = pages[index]
    if (!pageRef) {
      metadata.set(slug, { status: 'not_found' })
      continue
    }
    const row = readInlineData<WikiEmbedCard_page$key>(wikiEmbedCardFragment, pageRef)
    const title = asNonEmptyString(row.title) ?? slug
    const summary = asNonEmptyString(row.summary)
    const rev = Number.isFinite(row.revision) ? `rev ${row.revision}` : null
    const meta = rev ? `${ROUTE.knowledgeWiki}/${slug} · ${rev}` : `${ROUTE.knowledgeWiki}/${slug}`
    metadata.set(slug, { status: 'found', title, summary, meta })
  }
  return metadata
}

async function fetchArtifactEmbedMeta(id: string, epoch: number, signal: AbortSignal): Promise<EmbedMetadata | null> {
  if (!canAccessMemberWorkspace(authSession.peek()) || !isEpochCurrent(epoch)) return null
  const obs = await resourceCache.fetch<Map<string, EmbedMetadata>>(
    ARTIFACT_EMBED_META_KEY,
    loadArtifactIndexMetaMap,
    { ttlMs: EMBED_INDEX_TTL_MS, topics: noticeNamesFor(['published_artifacts']), reason: 'mount' },
  )
  if (obs.kind !== 'value' || signal.aborted || !isEpochCurrent(epoch)) return null
  return obs.data.get(id) ?? { status: 'not_found' }
}

function applyEmbedMetadata(anchor: HTMLAnchorElement, kind: 'wiki' | 'artifact', meta: EmbedMetadata): void {
  const doc = anchor.ownerDocument
  const head = anchor.querySelector('.masc-embed-card-head')
  if (!head) return
  if (meta.status === 'not_found') {
    if (!head.querySelector('.masc-embed-missing')) {
      const pill = doc.createElement('span')
      pill.className = 'masc-embed-missing'
      pill.textContent = kind === 'wiki' ? '문서 없음' : '산출물 없음'
      head.append(pill)
    }
    return
  }

  head.querySelector('.masc-embed-missing')?.remove()
  const customLabel = anchor.getAttribute('data-masc-embed-label')?.trim() ?? ''
  const titleEl = head.querySelector('.masc-embed-title')
  if (titleEl && !customLabel) {
    titleEl.textContent = meta.title
  }
  const metaEl = head.querySelector('.masc-embed-meta')
  if (metaEl) {
    metaEl.textContent = meta.meta
  }
  if (meta.summary) {
    let summaryEl = anchor.querySelector<HTMLElement>('.masc-embed-summary')
    if (!summaryEl) {
      summaryEl = doc.createElement('span')
      summaryEl.className = 'masc-embed-summary'
      anchor.append(summaryEl)
    }
    summaryEl.textContent = meta.summary
  }
}

export function hydrateEmbedCards(container: HTMLElement, epoch: number): () => void {
  const controllers: AbortController[] = []
  const pending = new Map<Element, () => void>()
  const wikiTargets: { readonly anchor: HTMLAnchorElement; readonly slug: string }[] = []
  const wikiSlugs: string[] = []
  const seenWikiSlugs = new Set<string>()
  let wikiMetadataPromise: Promise<ReadonlyMap<string, EmbedMetadata> | null> | null = null
  const observer = typeof IntersectionObserver === 'undefined'
    ? undefined
    : new IntersectionObserver((entries) => {
        for (const entry of entries) {
          if (!entry.isIntersecting) continue
          observer?.unobserve(entry.target)
          pending.get(entry.target)?.()
          pending.delete(entry.target)
        }
      }, { rootMargin: MEDIA_OBSERVER_ROOT_MARGIN })

  const loadWikiMetadata = () => {
    if (wikiMetadataPromise === null) {
      const controller = new AbortController()
      controllers.push(controller)
      wikiMetadataPromise = fetchWikiEmbedMetaMap(wikiSlugs, epoch, controller.signal)
    }
    return wikiMetadataPromise
  }

  for (const anchor of container.querySelectorAll<HTMLAnchorElement>('a.masc-embed-card[data-masc-embed-kind]')) {
    const kind = anchor.getAttribute('data-masc-embed-kind')
    const target = anchor.getAttribute('data-masc-embed-target')?.trim() ?? ''
    const href = anchor.getAttribute('href')?.trim() ?? ''
    if (kind === 'wiki' && isValidWikiSlug(target) && href === `#/knowledge/wiki/${encodeURIComponent(target)}`) {
      if (!canAccessMemberWorkspace(authSession.peek())) continue
      wikiTargets.push({ anchor, slug: target })
      if (!seenWikiSlugs.has(target)) {
        seenWikiSlugs.add(target)
        wikiSlugs.push(target)
      }
    } else if (kind === 'artifact' && isValidPublishedArtifactId(target) && href === `#/knowledge/artifacts/${encodeURIComponent(target)}`) {
      if (!canAccessMemberWorkspace(authSession.peek())) continue
      const load = () => {
        const controller = new AbortController()
        controllers.push(controller)
        void fetchArtifactEmbedMeta(target, epoch, controller.signal).then((meta) => {
          if (meta && !controller.signal.aborted && isEpochCurrent(epoch) && anchor.isConnected) {
            applyEmbedMetadata(anchor, 'artifact', meta)
          }
        })
      }
      if (observer) {
        pending.set(anchor, load)
        observer.observe(anchor)
      } else {
        load()
      }
    }
  }

  for (const { anchor, slug } of wikiTargets) {
    const load = () => {
      void loadWikiMetadata().then((metadata) => {
        const meta = metadata?.get(slug)
        if (meta && isEpochCurrent(epoch) && anchor.isConnected) {
          applyEmbedMetadata(anchor, 'wiki', meta)
        }
      })
    }
    if (observer) {
      pending.set(anchor, load)
      observer.observe(anchor)
    } else {
      load()
    }
  }

  return () => {
    observer?.disconnect()
    pending.clear()
    for (const controller of controllers) controller.abort()
  }
}

// ── Workspace Media Slot Hydration (Lazy IntersectionObserver + Cache + Non-Image Fallback) ──

/** What a slot asks the lightbox to show: the image as written, not the
 * `?max_px=640` thumbnail the slot drew, so the large view is readable. */
export interface MarkdownLightboxRequest {
  readonly path: string
  readonly alt: string
}

function shouldFallbackToTypedCard(error: WorkspaceMediaError): boolean {
  if (error.kind === 'http_error' && error.status === 422) return true
  if (error.kind === 'unsupported_mime') {
    const bare = (error.contentType ?? '').split(';', 1)[0]?.trim().toLowerCase() ?? ''
    // Keep image/svg+xml strictly blocked (stored XSS vector).
    return bare !== '' && bare !== 'image/svg+xml'
  }
  return false
}

function stripMediaQueryAndFragment(path: string): string {
  const noFrag = path.split('#', 1)[0] ?? path
  const qIdx = noFrag.indexOf('?')
  return qIdx >= 0 ? noFrag.slice(0, qIdx) : noFrag
}

function synthesizeAttachmentRef(
  path: string,
  mimeType: string,
  caption: string | null,
): AttachmentRef | null {
  const cleanUrl = stripMediaQueryAndFragment(path)
  const sha = extractWorkspaceMediaSha256(cleanUrl)
  if (!sha) return null
  const id = extractAttachmentIdFromPath(cleanUrl) ?? `att_${sha}`
  const mediaKind = classifyWorkspaceMediaMime(mimeType)
  const kind: AttachmentRef['kind'] =
    mediaKind === 'image'
      ? 'image'
      : mediaKind === 'video'
        ? 'video'
        : mediaKind === 'audio' || mediaKind === 'midi'
          ? 'audio'
          : 'document'
  return {
    id,
    attachment_id: id,
    sha256: sha,
    url: cleanUrl,
    mime_type: mimeType.split(';', 1)[0]?.trim() || 'application/octet-stream',
    kind,
    bytes: null,
    width: null,
    height: null,
    filename: null,
    caption: caption || null,
  }
}

function describeMediaError(error: WorkspaceMediaError): string {
  switch (error.kind) {
    case 'http_error':
      return `미디어를 불러올 수 없습니다 (HTTP ${error.status})`
    case 'unsupported_mime':
      return `지원되지 않는 미디어 형식입니다 (${error.contentType})`
    default:
      return '이미지를 불러올 수 없습니다'
  }
}

export function hydrateWorkspaceMediaSlots(
  container: HTMLElement,
  epoch: number,
  onOpenLightbox: (request: MarkdownLightboxRequest) => void,
  rowPin?: VirtualRowPinContextValue | null,
): () => void {
  const controllers: AbortController[] = []
  const leases = new Set<WorkspaceMediaObjectUrlLease>()
  const mountedCards = new Map<HTMLElement, Island>()
  const pending = new Map<Element, () => void>()
  let disposed = false

  const observer = typeof IntersectionObserver === 'undefined'
    ? undefined
    : new IntersectionObserver((entries) => {
        for (const entry of entries) {
          if (!entry.isIntersecting) continue
          observer?.unobserve(entry.target)
          pending.get(entry.target)?.()
          pending.delete(entry.target)
        }
      }, { rootMargin: MEDIA_OBSERVER_ROOT_MARGIN })

  const releaseSlotLease = (lease: WorkspaceMediaObjectUrlLease | null) => {
    if (!lease) return
    leases.delete(lease)
    lease.release()
  }

  const unmountSlotCard = (slot: HTMLElement) => {
    mountedCards.get(slot)?.remove()
    mountedCards.delete(slot)
  }

  for (const slot of container.querySelectorAll<HTMLElement>('.masc-media-slot[data-masc-media-src]')) {
    const path = slot.getAttribute('data-masc-media-src')?.trim() ?? ''
    if (!isWorkspaceMediaPath(path)) continue

    const rawAlt = slot.getAttribute('data-masc-media-alt')?.trim() ?? ''
    const alt = rawAlt || DEFAULT_MEDIA_ALT
    const isBlockEmbed = slot.getAttribute('data-masc-embed-kind') === 'media'
    const insideLink = Boolean(slot.closest('a'))
    const fetchPath = withDefaultAttachmentThumbnail(path, MARKDOWN_THUMBNAIL_MAX_PX)
    let activeSlotLease: WorkspaceMediaObjectUrlLease | null = null

    const renderLoading = () => {
      unmountSlotCard(slot)
      slot.setAttribute('data-masc-media-state', 'loading')
      slot.replaceChildren()
      const status = container.ownerDocument.createElement('span')
      status.setAttribute('role', 'status')
      status.textContent = rawAlt ? `${rawAlt} 불러오는 중…` : '이미지 불러오는 중…'
      slot.append(status)
    }

    const renderError = (message = '이미지를 불러올 수 없습니다') => {
      unmountSlotCard(slot)
      slot.setAttribute('data-masc-media-state', 'error')
      slot.replaceChildren()
      const box = container.ownerDocument.createElement('span')
      box.className = 'masc-media-error'
      const msg = container.ownerDocument.createElement('span')
      msg.setAttribute('role', 'status')
      msg.textContent = message
      const retry = container.ownerDocument.createElement('button')
      retry.type = 'button'
      retry.className = 'masc-media-retry'
      retry.setAttribute('aria-label', '이미지 다시 불러오기')
      retry.textContent = '다시 시도'
      retry.addEventListener('click', (event) => {
        event.preventDefault()
        event.stopPropagation()
        if (!disposed) startFetch()
      })
      box.append(msg, retry)
      slot.append(box)
    }

    const mountImageLease = (lease: WorkspaceMediaObjectUrlLease) => {
      unmountSlotCard(slot)
      activeSlotLease = lease
      leases.add(lease)

      slot.setAttribute('data-masc-media-state', 'ready')
      slot.replaceChildren()

      const img = container.ownerDocument.createElement('img')
      img.className = 'masc-media-img'
      img.src = lease.url
      img.alt = alt
      img.setAttribute('decoding', 'async')
      img.setAttribute('loading', 'lazy')
      img.addEventListener('error', () => {
        if (disposed) return
        releaseSlotLease(lease)
        if (activeSlotLease === lease) activeSlotLease = null
        renderError()
      }, { once: true })

      if (insideLink) {
        slot.append(img)
      } else {
        const trigger = container.ownerDocument.createElement('button')
        trigger.type = 'button'
        trigger.className = 'masc-media-trigger'
        trigger.setAttribute('aria-haspopup', 'dialog')
        trigger.addEventListener('keydown', preventRepeatedEnter)
        trigger.setAttribute('aria-label', `${alt} 크게 보기`)
        trigger.addEventListener('click', (event) => {
          event.preventDefault()
          event.stopPropagation()
          if (disposed || activeSlotLease !== lease) return
          trigger.focus({ preventScroll: true })
          onOpenLightbox({ path, alt })
        })
        trigger.append(img)
        slot.append(trigger)
      }

      if (isBlockEmbed && rawAlt) {
        const caption = container.ownerDocument.createElement('span')
        caption.className = 'masc-media-caption'
        caption.textContent = rawAlt
        slot.append(caption)
      }
    }

    const mountTypedAttachmentCard = async (
      fallbackError: WorkspaceMediaError,
      controller: AbortController,
    ) => {
      let ref: AttachmentRef | null = null
      let metaFailureMessage: string | null = null
      if (isWorkspaceAttachmentPath(path) && !isSharedWorkspaceReadOnly(authSession.peek())) {
        const metaRes = await fetchWorkspaceAttachmentMeta(path, {
          epoch,
          signal: controller.signal,
        })
        if (disposed || controller.signal.aborted || !isEpochCurrent(epoch) || !slot.isConnected) {
          return
        }
        if (metaRes.ok) {
          ref = rawAlt && !metaRes.value.caption
            ? { ...metaRes.value, caption: rawAlt }
            : metaRes.value
        } else if (metaRes.error.kind === 'aborted') {
          return
        } else {
          metaFailureMessage = describeMediaError(metaRes.error)
        }
      }
      if (!ref && fallbackError.kind === 'unsupported_mime' && fallbackError.contentType) {
        ref = synthesizeAttachmentRef(path, fallbackError.contentType, rawAlt || null)
      }

      if (!ref) {
        renderError(metaFailureMessage ?? describeMediaError(fallbackError))
        return
      }

      const mediaKind = classifyWorkspaceMediaMime(ref.mime_type, ref.filename)
      if (mediaKind === 'image') {
        renderError()
        return
      }

      const cards = await import('../attachments/attachment-cards')
      if (disposed || controller.signal.aborted || !isEpochCurrent(epoch) || !slot.isConnected) {
        return
      }

      slot.setAttribute('data-masc-media-state', 'ready')
      slot.setAttribute('data-masc-media-kind', mediaKind)
      unmountSlotCard(slot)
      slot.replaceChildren()
      const island = createIsland(slot)
      mountedCards.set(slot, island)

      let vnode
      switch (mediaKind) {
        case 'midi':
          vnode = html`<${cards.MidiAttachmentCard} attachment=${ref} workspaceEpoch=${epoch} />`
          break
        case 'audio':
          vnode = html`<${cards.AudioAttachmentCard} attachment=${ref} workspaceEpoch=${epoch} />`
          break
        case 'video':
          vnode = html`<${cards.VideoAttachmentCard} attachment=${ref} workspaceEpoch=${epoch} />`
          break
        case 'document':
          vnode = html`<${cards.DocumentAttachmentCard} attachment=${ref} />`
          break
      }
      island.render(wrapWithVirtualRowPin(rowPin, vnode))
    }

    const startFetch = () => {
      if (disposed || !isEpochCurrent(epoch) || !slot.isConnected) return
      releaseSlotLease(activeSlotLease)
      activeSlotLease = null

      const hotLease = peekWorkspaceMediaObjectUrl(fetchPath, epoch)
      if (hotLease) {
        mountImageLease(hotLease)
        return
      }

      renderLoading()

      const controller = new AbortController()
      controllers.push(controller)

      void acquireWorkspaceMediaObjectUrl(fetchPath, {
        epoch,
        signal: controller.signal,
      }).then((res) => {
        if (disposed || controller.signal.aborted || !isEpochCurrent(epoch) || !slot.isConnected) {
          if (res.ok) res.value.release()
          return
        }
        if (!res.ok) {
          if (res.error.kind === 'aborted') return
          if (shouldFallbackToTypedCard(res.error)) {
            void mountTypedAttachmentCard(res.error, controller)
            return
          }
          renderError()
          return
        }

        mountImageLease(res.value)
      })
    }

    // Synchronous zero-flash hit when already cached in LRU (eliminates streaming flicker).
    const immediateHot = peekWorkspaceMediaObjectUrl(fetchPath, epoch)
    if (immediateHot) {
      mountImageLease(immediateHot)
      continue
    }

    renderLoading()
    if (observer) {
      pending.set(slot, startFetch)
      observer.observe(slot)
    } else {
      startFetch()
    }
  }

  return () => {
    disposed = true
    observer?.disconnect()
    pending.clear()
    for (const controller of controllers) controller.abort()
    for (const slot of [...mountedCards.keys()]) {
      unmountSlotCard(slot)
    }
    for (const lease of [...leases]) {
      leases.delete(lease)
      lease.release()
    }
  }
}

// ── YouTube Click-to-Play Slot Hydration (Zero Third-Party Network Until Click) ──

export function hydrateYoutubeSlots(
  container: HTMLElement,
  rowPin?: VirtualRowPinContextValue | null,
): () => void {
  const slots = Array.from(
    container.querySelectorAll<HTMLElement>('.masc-youtube-slot[data-masc-embed-kind="youtube"][data-masc-youtube-id]'),
  )
  if (slots.length === 0) return () => undefined

  let disposed = false
  const mounted: Island[] = []

  void import('../attachments/attachment-cards').then(({ YoutubeEmbedCard }) => {
    if (disposed) return
    for (const slot of slots) {
      if (!slot.isConnected) continue
      const videoId = slot.getAttribute('data-masc-youtube-id')?.trim() ?? ''
      if (!isValidYoutubeVideoId(videoId)) continue
      const rawStart = slot.getAttribute('data-masc-youtube-start')?.trim() ?? ''
      const parsedStart = /^\d+$/.test(rawStart) ? Number.parseInt(rawStart, 10) : null
      const startSec = parsedStart !== null && parsedStart > 0 ? parsedStart : null
      const label = slot.getAttribute('data-masc-embed-label')?.trim() || null
      slot.replaceChildren()
      const island = createIsland(slot)
      island.render(
        wrapWithVirtualRowPin(
          rowPin,
          html`<${YoutubeEmbedCard} videoId=${videoId} startSec=${startSec} label=${label} />`,
        ),
      )
      mounted.push(island)
    }
  })

  return () => {
    disposed = true
    for (const island of mounted) island.remove()
  }
}

// ── Safe MathML Slot Hydration (Lazy Chunk, Raw Fallback on Parse Error) ──

export function hydrateMathSlots(container: HTMLElement): () => void {
  const slots = Array.from(
    container.querySelectorAll<HTMLElement>('.masc-math-slot[data-masc-math-mode][data-masc-math-tex]'),
  )
  if (slots.length === 0) return () => undefined

  let disposed = false
  void import('./math-renderer').then(({ renderTexToMathMl }) => {
    if (disposed) return
    for (const slot of slots) {
      if (!slot.isConnected) continue
      const mode = slot.getAttribute('data-masc-math-mode')
      const rawTex = slot.getAttribute('data-masc-math-tex') ?? ''
      let tex = ''
      try {
        tex = decodeURIComponent(rawTex)
      } catch {
        continue
      }
      if ((mode !== 'inline' && mode !== 'display') || !tex.trim()) continue
      const rendered = renderTexToMathMl(slot.ownerDocument, tex, mode === 'display')
      slot.replaceChildren()
      if (rendered.ok) {
        slot.setAttribute('data-masc-math-state', 'ready')
        slot.append(rendered.value)
      } else {
        slot.setAttribute('data-masc-math-state', 'error')
        const fallback = slot.ownerDocument.createElement('code')
        fallback.className = 'masc-math-fallback'
        fallback.textContent = mode === 'display' ? `$$${tex}$$` : `$${tex}$`
        slot.append(fallback)
      }
    }
  })

  return () => {
    disposed = true
  }
}
