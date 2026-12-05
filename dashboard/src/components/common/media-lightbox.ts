/**
 * Unified Native-Preact Media Lightbox for Images & Videos across Markdown,
 * Keeper Chat, Board, Wiki, and Published Artifacts.
 *
 * Replaces duplicate `MarkdownImageLightbox` + inline `WorkspaceChatImage`
 * modal implementations with one accessible portal dialog featuring:
 * - Closed `MediaLightboxContent` union (`loading | error | image | video`)
 * - Step zoom (`50%..400%`), Fit vs `1:1` toggle, and keyboard `+`/`-`/`0`
 * - Optional interactive `image-hotspots` annotation pins with detail callout
 * - Download, Copy ID/URL, and metadata footer (`lightbox-meta-*`)
 */

import { html } from '../../lib/html'
import {
  useCallback,
  useEffect,
  useRef,
  useState,
  type ReactNode,
  type SyntheticEvent,
} from 'react'
import { createIsland, type Island } from '../../lib/island'
import { isMobileViewport } from '../../shell/shell-state'
import { DialogOverlay } from './dialog'
import './rich-code-preview.css'

export interface ImageHotspot {
  readonly id: string
  /** Horizontal coordinate in `[0, 100]` percent. */
  readonly xPercent: number
  /** Vertical coordinate in `[0, 100]` percent. */
  readonly yPercent: number
  readonly label: string
  readonly detail?: string
}

export type MediaLightboxContent =
  | { readonly kind: 'loading'; readonly label?: string }
  | { readonly kind: 'error'; readonly message?: string }
  | {
      readonly kind: 'image'
      readonly src: string
      readonly alt: string
      readonly hotspots?: readonly ImageHotspot[]
    }
  | {
      readonly kind: 'video'
      readonly src: string
      readonly poster?: string | null
    }

export const LIGHTBOX_ZOOM_STEPS = [50, 75, 100, 150, 200, 300, 400] as const
export type LightboxZoomMode =
  | { readonly kind: 'fit' }
  | { readonly kind: 'percent'; readonly value: number }

export function stepLightboxZoom(current: LightboxZoomMode, direction: 'in' | 'out'): LightboxZoomMode {
  const curVal = current.kind === 'fit' ? 100 : current.value
  if (direction === 'in') {
    const next = LIGHTBOX_ZOOM_STEPS.find((step) => step > curVal)
    return { kind: 'percent', value: next ?? LIGHTBOX_ZOOM_STEPS[LIGHTBOX_ZOOM_STEPS.length - 1]! }
  }
  let prev: number = LIGHTBOX_ZOOM_STEPS[0]
  for (const step of LIGHTBOX_ZOOM_STEPS) {
    if (step < curVal) prev = step
  }
  return { kind: 'percent', value: prev }
}

function clampPercent(value: number): number {
  if (!Number.isFinite(value)) return 50
  return Math.min(100, Math.max(0, value))
}

export interface MediaLightboxProps {
  readonly title: string
  readonly subtitle?: string
  readonly content: MediaLightboxContent
  readonly actions?: ReactNode
  readonly footer?: ReactNode
  readonly errorBanner?: string | null
  readonly onClose: () => void
}

let lightboxIdSeq = 0

function LightboxBody({
  title,
  subtitle,
  labelledBy,
  content,
  actions,
  footer,
  errorBanner,
  onClose,
}: MediaLightboxProps & { readonly labelledBy: string }) {
  const [zoom, setZoom] = useState<LightboxZoomMode>({ kind: 'fit' })
  const [activeHotspotId, setActiveHotspotId] = useState<string | null>(null)
  const [naturalSize, setNaturalSize] = useState<{ readonly width: number; readonly height: number } | null>(null)
  const isImage = content.kind === 'image'

  useEffect(() => {
    setZoom({ kind: 'fit' })
    setActiveHotspotId(null)
    setNaturalSize(null)
  }, [content.kind, content.kind === 'image' ? content.src : content.kind === 'video' ? content.src : ''])

  useEffect(() => {
    if (!isImage) return undefined
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.defaultPrevented || event.metaKey || event.ctrlKey || event.altKey) return
      if (event.key === '+' || event.key === '=') {
        event.preventDefault()
        setZoom((cur) => stepLightboxZoom(cur, 'in'))
      } else if (event.key === '-' || event.key === '_') {
        event.preventDefault()
        setZoom((cur) => stepLightboxZoom(cur, 'out'))
      } else if (event.key === '0') {
        event.preventDefault()
        setZoom({ kind: 'fit' })
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [isImage])

  const isActual = zoom.kind === 'percent' && zoom.value === 100
  const zoomLabel = zoom.kind === 'fit' ? '맞춤' : `${zoom.value}%`
  const hotspots = content.kind === 'image' ? (content.hotspots ?? []) : []
  const activeHotspot = hotspots.find((h) => h.id === activeHotspotId) ?? null

  return html`
    <${DialogOverlay}
      labelledBy=${labelledBy}
      onClose=${onClose}
      overlayClass="media-lightbox-overlay fixed inset-0 z-[var(--z-modal)] flex items-center justify-center bg-black/60 p-4 backdrop-blur-sm"
      panelClass="media-lightbox-panel relative flex max-h-[92vh] max-w-[92vw] flex-col overflow-hidden rounded-[var(--r-2)] border border-[var(--color-border-default)] bg-[var(--color-bg-surface)] p-4 shadow-[var(--shadow-3)]"
    >
      <div className="media-lightbox-head">
        <div className="media-lightbox-title-wrap">
          <span id=${labelledBy} className="media-lightbox-title">${title}</span>
          ${subtitle && html`<span className="media-lightbox-subtitle mono">${subtitle}</span>`}
        </div>
        <div className="media-lightbox-actions">
          ${isImage && html`
            <div className="media-lightbox-zoom" role="group" aria-label="확대/축소">
              <button
                type="button"
                className="btn-ghost btn-compact"
                aria-label="축소"
                data-testid="lightbox-zoom-out"
                onClick=${() => setZoom((cur) => stepLightboxZoom(cur, 'out'))}
              >
                −
              </button>
              <span className="media-lightbox-zoom-readout mono" data-testid="lightbox-zoom-level">
                ${zoomLabel}
              </span>
              <button
                type="button"
                className="btn-ghost btn-compact"
                aria-label="확대"
                data-testid="lightbox-zoom-in"
                onClick=${() => setZoom((cur) => stepLightboxZoom(cur, 'in'))}
              >
                +
              </button>
              <button
                type="button"
                className="btn-ghost btn-compact"
                data-testid="lightbox-zoom-toggle"
                onClick=${() => setZoom((cur) => (cur.kind === 'fit' ? { kind: 'percent', value: 100 } : { kind: 'fit' }))}
              >
                ${isActual || zoom.kind === 'percent' ? '화면에 맞추기' : '원본 크기 (1:1)'}
              </button>
            </div>
          `}
          ${actions}
          <button
            type="button"
            className="btn-ghost btn-compact media-lightbox-close"
            onClick=${onClose}
            aria-label="닫기"
          >
            ✕
          </button>
        </div>
      </div>

      <div className="media-lightbox-body chat-preview-modal-body">
        ${content.kind === 'image'
          ? html`
              <div
                className=${zoom.kind === 'fit' ? 'media-lightbox-stage is-fit' : 'media-lightbox-stage is-zoomed'}
                data-testid="lightbox-stage"
                style=${zoom.kind === 'percent'
                  ? {
                      width: naturalSize
                        ? `${Math.max(1, Math.round((naturalSize.width * zoom.value) / 100))}px`
                        : `${zoom.value}%`,
                    }
                  : undefined}
              >
                <img
                  src=${content.src}
                  alt=${content.alt}
                  decoding="async"
                  className=${zoom.kind === 'fit' ? 'media-lightbox-img is-fit' : 'media-lightbox-img is-zoomed'}
                  onLoad=${(event: SyntheticEvent) => {
                    const el = event.currentTarget as HTMLImageElement
                    if (el.naturalWidth > 0 && el.naturalHeight > 0) {
                      setNaturalSize({ width: el.naturalWidth, height: el.naturalHeight })
                    }
                  }}
                />
                ${hotspots.map((spot, idx) => {
                  const selected = spot.id === activeHotspotId
                  return html`
                    <button
                      key=${spot.id}
                      type="button"
                      className=${selected ? 'media-hotspot-pin is-active' : 'media-hotspot-pin'}
                      style=${{ left: `${clampPercent(spot.xPercent)}%`, top: `${clampPercent(spot.yPercent)}%` }}
                      aria-label=${spot.label}
                      aria-pressed=${selected ? 'true' : 'false'}
                      data-testid=${`lightbox-hotspot-${spot.id}`}
                      onClick=${(event: SyntheticEvent) => {
                        event.stopPropagation()
                        setActiveHotspotId((cur) => (cur === spot.id ? null : spot.id))
                      }}
                    >
                      ${idx + 1}
                    </button>
                  `
                })}
              </div>
              ${activeHotspot && html`
                <div className="media-hotspot-card" role="status" data-testid="lightbox-hotspot-detail">
                  <strong>${activeHotspot.label}</strong>
                  ${activeHotspot.detail && html`<span>${activeHotspot.detail}</span>`}
                </div>
              `}
            `
          : content.kind === 'video'
            ? html`
                <video
                  className="att-video-modal-el"
                  data-testid="lightbox-video"
                  controls
                  playsInline
                  preload="metadata"
                  src=${content.src}
                  poster=${content.poster ?? undefined}
                />
              `
            : html`
                <span
                  role="status"
                  className="media-lightbox-status"
                  data-testid=${content.kind === 'loading' ? 'lightbox-loading' : 'lightbox-error'}
                >
                  ${content.kind === 'loading'
                    ? (content.label ?? '원본 이미지 불러오는 중…')
                    : (content.message ?? '원본 이미지를 불러올 수 없습니다')}
                </span>
              `}
        ${errorBanner && html`
          <div className="ap-error mt-2" role="alert" data-testid="lightbox-download-error">${errorBanner}</div>
        `}
      </div>

      ${footer && html`
        <div className="media-lightbox-footer chat-preview-modal-footer">
          ${footer}
        </div>
      `}
    <//>
  `
}

export function MediaLightbox(props: MediaLightboxProps) {
  const mobile = isMobileViewport.value
  const titleIdRef = useRef<string | null>(null)
  if (titleIdRef.current === null) {
    lightboxIdSeq += 1
    titleIdRef.current = `masc-media-lightbox-title-${lightboxIdSeq}`
  }
  const hostRef = useRef<HTMLDivElement | null>(null)
  const islandRef = useRef<Island | null>(null)
  const onCloseRef = useRef(props.onClose)
  onCloseRef.current = props.onClose
  const stableOnClose = useCallback(() => {
    onCloseRef.current()
  }, [])

  // Render into document.body so fixed overlays escape content-visibility and
  // paint/layout containment. A portal would escape them too, but React hands a
  // portal's events to the component that rendered it. A tree of its own keeps
  // clicks inside the lightbox away from whatever opened it.
  useEffect(() => {
    const host = document.createElement('div')
    host.className = 'masc-media-lightbox-portal'
    host.setAttribute('data-mobile', mobile ? 'true' : 'false')
    document.body.appendChild(host)
    hostRef.current = host
    const island = createIsland(host)
    islandRef.current = island
    return () => {
      island.remove()
      host.remove()
      if (hostRef.current === host) hostRef.current = null
      if (islandRef.current === island) islandRef.current = null
    }
  }, [])

  useEffect(() => {
    const host = hostRef.current
    if (!host) return
    host.setAttribute('data-mobile', mobile ? 'true' : 'false')
  }, [mobile])

  useEffect(() => {
    const island = islandRef.current
    if (!island) return
    island.render(
      html`
        <${LightboxBody}
          title=${props.title}
          subtitle=${props.subtitle}
          labelledBy=${titleIdRef.current ?? 'masc-media-lightbox-title'}
          content=${props.content}
          actions=${props.actions}
          footer=${props.footer}
          errorBanner=${props.errorBanner}
          onClose=${stableOnClose}
        />
      `,
    )
  }, [props.actions, props.content, props.errorBanner, props.footer, props.subtitle, props.title, stableOnClose])

  return null
}
