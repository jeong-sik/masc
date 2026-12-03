import { authSession, canWriteWorkspaceContent, isEpochCurrent, resolveWorkspaceUrl } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { apiMutate } from '../../core/transport'
import { parseUrl } from '../../lib/parse-url'
import { ok } from '../../lib/result'

interface LinkPreview {
  readonly title: string | null
  readonly description: string | null
  readonly siteName: string | null
  readonly imageId: string | null
  readonly imageAlt: string | null
}

const MAX_BATCH_SIZE = 4
const queue: Array<{
  readonly url: string
  readonly signal: AbortSignal
  readonly finish: (preview: LinkPreview | null) => void
}> = []
let draining = false

function record(value: unknown): Record<string, unknown> | undefined {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
    ? value as Record<string, unknown> : undefined
}

function previewOf(raw: unknown): LinkPreview | null {
  const fields = record(raw)
  if (!fields) return null
  const text = (key: string) => typeof fields[key] === 'string' ? fields[key].trim() || null : null
  const title = text('title')
  const description = text('description')
  const candidate = text('image_preview_id')
  const imageId = candidate && /^[0-9a-f]{64}$/.test(candidate) ? candidate : null
  if (!title && !description && !imageId) return null
  return { title, description, siteName: text('site_name'), imageId, imageAlt: text('image_alt') }
}

async function drainQueue() {
  try {
    while (queue.length > 0) {
      const group = queue.splice(0, MAX_BATCH_SIZE).filter(({ signal, finish }) => {
        if (signal.aborted) finish(null)
        return !signal.aborted
      })
      const first = group[0]
      if (!first) continue
      const reply = canWriteWorkspaceContent(authSession.peek())
        ? await apiMutate<unknown>('POST', '/api/v1/dashboard/link-previews', {
            urls: group.map(({ url }) => url),
          }, { signal: first.signal, timeoutMs: 4_000 }).catch(() => null)
        : null
      const previews = reply?.ok ? record(record(reply.value)?.previews) : undefined
      for (const { url, finish } of group) {
        finish(previewOf(previews?.[url]))
      }
    }
  } finally {
    draining = false
  }
}

function queuedPreview(url: string, signal: AbortSignal): Promise<LinkPreview | null> {
  return new Promise((finish) => {
    queue.push({ url, signal, finish })
    if (draining) return
    draining = true
    // Separate documents, such as a Board post and its comments, share a batch.
    queueMicrotask(() => { void drainQueue() })
  })
}

function standaloneExternalLink(paragraph: HTMLElement): { anchor: HTMLAnchorElement; url: URL } | null {
  const nodes = [...paragraph.childNodes].filter((node) => node.nodeType !== 3 || node.textContent?.trim())
  const anchor = nodes[0]
  if (nodes.length !== 1 || !(anchor instanceof HTMLAnchorElement)
    || anchor.querySelector('img, picture, video, audio, .masc-media-slot')) return null
  const href = anchor.getAttribute('href')
  if (!href) return null
  const url = parseUrl(href)
  if (!url || (url.protocol !== 'https:' && url.protocol !== 'http:')
    || url.username || url.password || url.origin === window.location.origin) return null
  url.hash = ''
  return { anchor, url }
}

function showPreview(anchor: HTMLAnchorElement, url: URL, preview: LinkPreview): () => void {
  const document = anchor.ownerDocument
  const label = anchor.textContent?.trim() ?? ''
  const original = document.createElement('span')
  original.className = 'masc-link-preview-label'
  original.append(...anchor.childNodes)
  original.hidden = !label || parseUrl(label)?.href === anchor.href || label === preview.title || !preview.title

  const copy = document.createElement('span')
  copy.className = 'masc-link-preview-copy'
  const source = document.createElement('span')
  source.className = 'masc-link-preview-source'
  source.textContent = preview.siteName && preview.siteName !== url.host
    ? `${preview.siteName} · ${url.host}` : url.host
  const title = document.createElement('strong')
  title.className = 'masc-link-preview-title'
  title.textContent = preview.title ?? label
  copy.append(source, title, original)
  if (preview.description) {
    const summary = document.createElement('span')
    summary.className = 'masc-link-preview-description'
    summary.textContent = preview.description
    copy.append(summary)
  }

  anchor.classList.add('masc-link-preview')
  anchor.append(copy)
  let image: HTMLImageElement | undefined
  if (preview.imageId) {
    image = document.createElement('img')
    image.className = 'masc-link-preview-image'
    image.alt = preview.imageAlt ?? ''
    image.loading = 'lazy'
    image.decoding = 'async'
    image.addEventListener('error', () => image?.remove(), { once: true })
    anchor.append(image)
    image.src = resolveWorkspaceUrl(`/api/v1/dashboard/link-preview-image?id=${encodeURIComponent(preview.imageId)}`)
  }

  return () => {
    anchor.classList.remove('masc-link-preview')
    anchor.append(...original.childNodes)
    copy.remove()
    image?.remove()
  }
}

export function hydrateExternalLinkPreviews(root: HTMLElement, epoch: number): () => void {
  if (!canWriteWorkspaceContent(authSession.peek())) return () => {}
  let active = true
  const restore: Array<() => void> = []
  const pending = new Map<Element, () => void>()
  const observer = typeof IntersectionObserver === 'undefined'
    ? undefined
    : new IntersectionObserver((entries) => {
      for (const entry of entries) {
        if (!entry.isIntersecting) continue
        observer?.unobserve(entry.target)
        pending.get(entry.target)?.()
        pending.delete(entry.target)
      }
    }, { rootMargin: '160px' })

  for (const paragraph of root.querySelectorAll<HTMLElement>(':scope > p')) {
    const link = standaloneExternalLink(paragraph)
    if (!link) continue
    const { anchor, url } = link
    const load = () => {
      if (!active || !isEpochCurrent(epoch) || !canWriteWorkspaceContent(authSession.peek())) return
      const href = anchor.href
      const requested = url.href
      void resourceCache.fetch<LinkPreview>(
        `markdown:external-preview:${requested}`, async (signal) => ok(await queuedPreview(requested, signal)),
        { ttlMs: 300_000 },
      ).then((result) => {
        if (result.kind === 'value' && active && isEpochCurrent(epoch)
          && anchor.href === href && root.contains(anchor)) restore.push(showPreview(anchor, url, result.data))
      })
    }
    if (observer) {
      pending.set(paragraph, load)
      observer.observe(paragraph)
    } else load()
  }
  return () => {
    active = false
    observer?.disconnect()
    pending.clear()
    restore.forEach((undo) => undo())
  }
}
