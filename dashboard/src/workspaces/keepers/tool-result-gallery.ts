import { useEffect, useState, type ReactNode } from 'react'
import { Images } from 'lucide-react'
import { buildAttachmentAuthHeaders } from '../../api/attachments'
import { fetchWithTimeout } from '../../api/core'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { useInViewOnce } from '../../components/attachments/attachment-cards'
import { authSession, canAccessAdmin, isEpochCurrent, resolveWorkspaceUrl, sessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import { ConnectorGallery } from './connector-gallery'
import { matchesRasterHeader } from './connector-media'
import type { InlineImage } from './connector-model'
import type { ToolImage, ToolPresentationPage } from './tool-result-presentation'

async function readRaster(image: ToolImage, signal: AbortSignal): Promise<Blob> {
  // Only the server-produced content address is used. The artifact route
  // enforces admin access and verifies the stored bytes against this digest.
  const buffer = await fetchWithTimeout(resolveWorkspaceUrl(`/api/v1/artifact-bytes/${image.sha256}`), {
    credentials: 'same-origin', mode: 'same-origin', cache: 'no-store', redirect: 'error',
    headers: buildAttachmentAuthHeaders('GET'), signal,
  }, DEFAULT_GET_TIMEOUT_MS, async response => {
    if (!response.ok) throw new Error('Image unavailable')
    return response.arrayBuffer()
  })
  const header = new Uint8Array(buffer, 0, Math.min(buffer.byteLength, 16))
  if (buffer.byteLength !== image.bytes || !matchesRasterHeader(image.mime, String.fromCharCode(...header))) {
    throw new Error('Invalid raster')
  }
  if (globalThis.crypto?.subtle) {
    const hash = new Uint8Array(await crypto.subtle.digest('SHA-256', buffer))
    const hex = Array.from(hash, byte => byte.toString(16).padStart(2, '0')).join('')
    if (hex !== image.sha256) throw new Error('Image contents changed')
  }
  return new Blob([buffer], { type: image.mime })
}

interface LoadedGallery {
  readonly page: ToolPresentationPage
  readonly images: readonly InlineImage[]
  readonly loading: boolean
  readonly retry: () => void
}

export function ToolResultGallery({ gallery, label, inTimeline = false }: {
  readonly gallery: ToolPresentationPage
  readonly label?: ReactNode
  readonly inTimeline?: boolean
}) {
  const [host, inView] = useInViewOnce<HTMLDivElement>()
  const [near, setNear] = useState(true)
  const [open, setOpen] = useState(false)
  const active = sessionEpoch.value === gallery.epoch && canAccessAdmin(authSession.value)
  useEffect(() => {
    const element = host.current
    if (!inTimeline || !active || !inView || !element || typeof IntersectionObserver !== 'function') return
    // Preserve the scroll position while releasing previously seen rasters.
    const observer = new IntersectionObserver(entries => {
      const latest = entries.at(-1)
      if (!latest) return
      if (!latest.isIntersecting) element.style.minHeight = `${latest.boundingClientRect.height}px`
      setNear(latest.isIntersecting)
    }, { rootMargin: '420px 0px' })
    observer.observe(element)
    return () => observer.disconnect()
  }, [host, active, inView, inTimeline])
  if (!active) return null
  return html`
    <div ref=${host} className="connector-results" role="group" aria-label="도구 이미지">
      ${label ?? html`
        <span className="connector-label">
          <${Images} size=${16} aria-hidden="true" />
          <strong>도구 이미지</strong>
          <span>${gallery.images.length}장</span>
        </span>
      `}
      ${inView && (!inTimeline || near || open) && html`
        <${GalleryImages} gallery=${gallery} onOpenChange=${inTimeline ? setOpen : undefined} />
      `}
    </div>
  `
}

function GalleryImages({ gallery, onOpenChange }: {
  readonly gallery: ToolPresentationPage
  readonly onOpenChange?: (open: boolean) => void
}) {
  const [loaded, setLoaded] = useState<LoadedGallery | null>(null)
  useEffect(() => {
    const controller = new AbortController()
    const slots: InlineImage[] = []
    const current = () => !controller.signal.aborted && isEpochCurrent(gallery.epoch)
      && canAccessAdmin(authSession.peek())
    let loading = false
    const update = () => setLoaded({ page: gallery, loading, images: slots.filter(Boolean), retry: readMissing })
    const readMissing = async () => {
      if (!current() || loading) return
      loading = true
      update()
      await Promise.allSettled(gallery.images.map(async (image, i) => {
        if (slots[i]) return
        const blob = await readRaster(image, controller.signal)
        if (!current()) return
        slots[i] = { src: URL.createObjectURL(blob), mime: image.mime, title: `이미지 ${i + 1}` }
        update()
      }))
      if (!current()) return
      loading = false
      update()
    }
    void readMissing()
    return () => {
      controller.abort()
      slots.forEach(image => URL.revokeObjectURL(image.src))
    }
  }, [gallery])

  const state = loaded?.page === gallery ? loaded : null
  return html`
      ${state && state.images.length > 0 && html`<${ConnectorGallery} images=${state.images} onOpenChange=${onOpenChange} />`}
      ${(!state || state.loading) && html`<span role="status">이미지를 불러오는 중…</span>`}
      ${state && !state.loading && state.images.length < gallery.images.length && html`
        <div role="status">
          이미지 ${gallery.images.length - state.images.length}장을 불러오지 못했습니다.
          <button type="button" className="btn btn-sm" onClick=${state.retry}>다시 시도</button>
        </div>
      `}
  `
}
