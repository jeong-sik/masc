/**
 * Unified Media Lightbox for Images & Videos across Markdown,
 * Keeper Chat, Board, Wiki, and Published Artifacts.
 *
 * Replaces duplicate `MarkdownImageLightbox` + inline `WorkspaceChatImage`
 * modal implementations with one accessible portal dialog featuring:
 * - Closed `MediaLightboxContent` union (`loading | error | image | video`)
 * - Step zoom (`50%..400%`), Fit vs `1:1` toggle, and keyboard `+`/`-`/`0`
 * - Optional interactive `image-hotspots` annotation pins with detail callout
 * - Download, Copy ID/URL, and metadata footer (`lightbox-meta-*`)
 */

import { ChevronDown, ChevronLeft, ChevronRight, Maximize, Minus, MousePointer2, Plus, RotateCcw, RotateCw, X } from 'lucide-react'
import { isDismissEscape, isEditableTarget, isImeComposing, isUnmodifiedKeyDown, preventRepeatedEnter } from '../../lib/keyboard'
import { html } from '../../lib/html'
import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
  type ReactNode,
  type SyntheticEvent,
} from 'react'
import { createIsland, type Island } from '../../lib/island'
import { isMobileViewport } from '../../shell/shell-state'
import { DialogOverlay } from './dialog'
import { usePinVirtualRow } from '../primitives/virtual-row-pin'
import { useWorkspacePlayback } from './use-workspace-playback'
import './rich-code-preview.css'

export interface ImageHotspot {
  readonly id: string
  /** Horizontal coordinate in `[0, 100]` percent. */
  readonly xPercent: number
  /** Vertical coordinate in `[0, 100]` percent. */
  readonly yPercent: number
  readonly label: string
  readonly detail?: string
  /** What its mark says. Its place in the list, when absent. */
  readonly text?: string
  /** Drawn as a mouse pointer with its tip on the place. A pin covers what is there. */
  readonly pointer?: true
}

export type MediaLightboxContent =
  | { readonly kind: 'loading'; readonly label?: string }
  | { readonly kind: 'error'; readonly message?: string }
  | {
      readonly kind: 'image'
      /** Stable slide identity across resolution upgrades and late arrivals.
       * Without it, two identical inline images remain separate slides. */
      readonly imageKey?: string
      readonly src: string
      readonly alt: string
      readonly hotspots?: readonly ImageHotspot[]
      /** The displayed pixels are a thumbnail until the original is available. */
      readonly thumbnail?: 'loading' | { readonly retry: () => void }
      readonly onDecodeError?: () => void
    }
  | {
      readonly kind: 'video'
      readonly src: string
      readonly poster?: string | null
      readonly workspaceEpoch?: number
      readonly onPlaybackError?: () => void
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

export interface GalleryNavigation {
  readonly index: number
  readonly count: number
  readonly select: (index: number) => void
}

// Past this a pointer would run off the picture, so it leans the other way.
const POINTER_LEANS_AT_PERCENT = 85
// A longer text, such as the numbers of several steps, goes to the side with more room.
const POINTER_SHORT_TEXT_CHARS = 2

/** How a hotspot looks on its picture. The viewer draws it on a button, and the
 *  picture that opens the viewer as a plain mark. */
export function hotspotMark(spot: ImageHotspot, order: number, angle = 0) {
  let x = clampPercent(spot.xPercent)
  let y = clampPercent(spot.yPercent)
  for (let i = 0; i < angle; i += 90) [x, y] = [100 - y, x]
  const text = spot.text ?? String(order + 1)
  const style = { left: `${x}%`, top: `${y}%` }
  if (!spot.pointer) return { className: 'media-hotspot-pin', style, face: text }
  const turned = x > (text.length > POINTER_SHORT_TEXT_CHARS ? 50 : POINTER_LEANS_AT_PERCENT) ? ' is-turned' : ''
  const raised = y > POINTER_LEANS_AT_PERCENT ? ' is-raised' : ''
  return {
    className: `media-hotspot-pin media-hotspot-pin--pointer${turned}${raised}`, style,
    face: html`<${MousePointer2} size=${20} aria-hidden="true" /><span>${text}</span>`,
  }
}

// WebKit does not always scroll a focused overflow area on arrow keys.
// The gallery still owns left/right when the whole image fits horizontally.
function panImage(event: ReactKeyboardEvent<HTMLDivElement>) {
  if (event.target !== event.currentTarget || !isUnmodifiedKeyDown(event)) return
  const viewport = event.currentTarget
  const x = event.key === 'ArrowLeft' ? -1 : event.key === 'ArrowRight' ? 1 : 0
  const y = event.key === 'ArrowUp' ? -1 : event.key === 'ArrowDown' ? 1 : 0
  if (x && viewport.scrollWidth > viewport.clientWidth) {
    event.preventDefault()
    viewport.scrollLeft += x * 40
  } else if (y && viewport.scrollHeight > viewport.clientHeight) {
    event.preventDefault()
    viewport.scrollTop += y * 40
  }
}

function stageStyle(size: { width: number; height: number } | null, angle: number, zoom: LightboxZoomMode) {
  if (!size) return undefined
  const swapped = angle === 90 || angle === 270
  const width = swapped ? size.height : size.width
  const height = swapped ? size.width : size.height
  return {
    aspectRatio: `${width} / ${height}`,
    width: zoom.kind === 'fit'
      ? `min(100%, ${width}px, ${100 * width / height}cqh)`
      : `${Math.max(1, Math.round(width * zoom.value / 100))}px`,
    '--art-width': swapped ? `${100 * height / width}%` : '100%',
    '--art-height': swapped ? `${100 * width / height}%` : '100%',
    '--art-angle': `${angle}deg`,
  }
}

export interface MediaLightboxProps {
  readonly gallery?: GalleryNavigation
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
  gallery,
  content,
  actions,
  footer,
  errorBanner,
  onClose,
}: MediaLightboxProps & { readonly labelledBy: string }) {
  const [zoom, setZoom] = useState<LightboxZoomMode>({ kind: 'fit' })
  const [angle, setAngle] = useState(0)
  const [failed, setFailed] = useState(false)
  const video = content.kind === 'video' ? content : null
  const videoRef = useWorkspacePlayback<HTMLVideoElement>(video?.src ?? null, video?.workspaceEpoch)
  const [expanded, setExpanded] = useState(false)
  const close = useRef<HTMLButtonElement>(null)
  const info = useRef<HTMLButtonElement>(null)
  const tools = useRef<HTMLDivElement>(null)
  const [activeHotspotId, setActiveHotspotId] = useState<string | null>(null)
  const [naturalSize, setNaturalSize] = useState<{ readonly width: number; readonly height: number } | null>(null)
  const isImage = content.kind === 'image'
  const imageKey = isImage ? content.imageKey ?? content.src : undefined
  const slotKey = isImage ? content.imageKey ?? gallery?.index : undefined

  useLayoutEffect(() => {
    setZoom({ kind: 'fit' })
    setAngle(0)
    setActiveHotspotId(null)
  }, [slotKey, imageKey])

  useLayoutEffect(() => {
    setFailed(false)
    setNaturalSize(null)
  }, [slotKey, isImage ? content.src : undefined])

  useEffect(() => {
    if (!isImage && !gallery) return undefined
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.defaultPrevented || event.metaKey || event.ctrlKey || event.altKey) return
      if (isImeComposing(event) || isEditableTarget(event.target)) return
      const panel = document.getElementById(labelledBy)?.closest('.media-lightbox-panel')
      if (!panel || (event.target instanceof Element && !panel.contains(event.target))) return
      if (gallery && gallery.count > 1 && (event.key === 'ArrowLeft' || event.key === 'ArrowRight')) {
        event.preventDefault()
        const next = gallery.index + (event.key === 'ArrowLeft' ? -1 : 1)
        if (next >= 0 && next < gallery.count) gallery.select(next)
        return
      }
      if (!isImage) return
      if (event.key === '+' || event.key === '=') {
        event.preventDefault()
        setZoom((cur) => stepLightboxZoom(cur, 'in'))
      } else if (event.key === '-' || event.key === '_') {
        event.preventDefault()
        setZoom((cur) => stepLightboxZoom(cur, 'out'))
      } else if (event.key === '0') {
        event.preventDefault()
        setZoom({ kind: 'fit' })
        setAngle(0)
      } else if (event.key === 'r' || event.key === 'R') {
        event.preventDefault()
        setAngle(a => (a + (event.shiftKey ? 270 : 90)) % 360)
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [isImage, gallery, labelledBy])

  const zoomed = isImage && !failed && zoom.kind === 'percent'
  const thumbnail = isImage && !failed ? content.thumbnail : undefined
  const toggleLabel = zoom.kind !== 'fit' ? '화면에 맞추기'
    : thumbnail ? '축소판 크기 (1:1)' : '이미지 크기 (1:1)'
  const detailsId = `${labelledBy}-details`
  const showDetails = Boolean(footer && expanded)
  const onKeyDown = (event: ReactKeyboardEvent) => {
    if (!showDetails || !isDismissEscape(event)) return
    event.preventDefault()
    if (event.repeat) return
    setExpanded(false)
    info.current?.focus()
  }
  const zoomLabel = zoom.kind === 'fit' ? '맞춤' : `${zoom.value}%`
  const hotspots = content.kind === 'image' ? (content.hotspots ?? []) : []
  const activeHotspot = hotspots.find((h) => h.id === activeHotspotId) ?? null

  return html`
    <${DialogOverlay}
      labelledBy=${labelledBy}
      initialFocusRef=${close}
      onClose=${onClose}
      overlayClass="media-lightbox-overlay fixed inset-0 z-[var(--z-modal)] flex items-center justify-center bg-[var(--dialog-overlay-bg)] backdrop-blur-sm"
      panelClass="media-lightbox-panel relative flex flex-col overflow-auto rounded-[var(--radius-xl)] border border-[var(--dialog-panel-border)] bg-[var(--dialog-panel-bg)] shadow-[var(--shadow-3)]"
    >
      <div className="contents" onKeyDown=${onKeyDown}>
        <div className="media-lightbox-actions" data-expanded=${showDetails}>
          <div className="media-lightbox-title-wrap">
            <span id=${labelledBy} className="media-lightbox-title" title=${title}>${title}</span>
            ${subtitle && !footer && html`<span className="media-lightbox-subtitle mono">${subtitle}</span>`}
          </div>
          ${gallery && gallery.count > 1 && html`
            <div className="media-lightbox-group" role="group" aria-label="갤러리">
              <button type="button" className="btn-ghost btn-compact" aria-label="이전 이미지" aria-keyshortcuts="ArrowLeft"
                aria-disabled=${gallery.index === 0}
                onClick=${() => { if (gallery.index > 0) gallery.select(gallery.index - 1) }}>
                <${ChevronLeft} size=${16} aria-hidden="true" />
              </button>
              <span className="tnum" role="status">${gallery.index + 1} / ${gallery.count}</span>
              <button type="button" className="btn-ghost btn-compact" aria-label="다음 이미지" aria-keyshortcuts="ArrowRight"
                aria-disabled=${gallery.index + 1 === gallery.count}
                onClick=${() => { if (gallery.index + 1 < gallery.count) gallery.select(gallery.index + 1) }}>
                <${ChevronRight} size=${16} aria-hidden="true" />
              </button>
            </div>
          `}
          ${footer ? html`
            <button ref=${info} type="button" className="btn-ghost btn-compact"
              aria-label="파일 정보와 작업" title="파일 정보와 작업"
              aria-expanded=${showDetails} aria-controls=${detailsId}
              onKeyDown=${preventRepeatedEnter}
              onClick=${() => setExpanded(open => !open)}>
              파일 <${ChevronDown} size=${14} aria-hidden="true" />
            </button>
            <div id=${detailsId} className="media-lightbox-footer" hidden=${!showDetails}>
              <div className="media-lightbox-files" onKeyDown=${preventRepeatedEnter}>${actions}</div>
              ${footer}
            </div>
          ` : content.kind !== 'video' && actions}
          <button ref=${close} type="button" className="btn-ghost btn-compact media-lightbox-close"
            aria-label="닫기" title="닫기 (Esc)" onKeyDown=${preventRepeatedEnter} onClick=${onClose}>
            <${X} size=${16} aria-hidden="true" />
          </button>
        </div>
        ${isImage && !failed && html`
          <div ref=${tools} className="media-lightbox-tools">
            <div className="media-lightbox-group" role="group" aria-label="확대/축소">
              <button
                type="button"
                className="btn-ghost btn-compact"
                aria-label="축소"
                data-testid="lightbox-zoom-out"
                onClick=${() => setZoom((cur) => stepLightboxZoom(cur, 'out'))}
              >
                <${Minus} size=${16} aria-hidden="true" />
              </button>
              <span role="status" className="media-lightbox-zoom-readout mono" data-testid="lightbox-zoom-level">
                ${zoomLabel}
              </span>
              <button
                type="button"
                className="btn-ghost btn-compact"
                aria-label="확대"
                data-testid="lightbox-zoom-in"
                onClick=${() => setZoom((cur) => stepLightboxZoom(cur, 'in'))}
              >
                <${Plus} size=${16} aria-hidden="true" />
              </button>
              <button
                type="button"
                className="btn-ghost btn-compact"
                data-testid="lightbox-zoom-toggle"
                aria-label=${toggleLabel}
                title=${toggleLabel}
                onClick=${() => setZoom((cur) => (cur.kind === 'fit' ? { kind: 'percent', value: 100 } : { kind: 'fit' }))}
              >
                ${zoom.kind === 'fit' ? '1:1' : html`<${Maximize} size=${16} aria-hidden="true" />`}
              </button>
            </div>
            <div className="media-lightbox-group" role="group" aria-label="이미지 회전">
              <button type="button" className="btn-ghost btn-compact" aria-label="왼쪽으로 90도 회전"
                aria-keyshortcuts="Shift+R" title="왼쪽 회전 (Shift+R)" onClick=${() => setAngle(a => (a + 270) % 360)}>
                <${RotateCcw} size=${16} aria-hidden="true" />
              </button>
              <span role="status" className="media-lightbox-angle mono">${angle}°</span>
              <button type="button" className="btn-ghost btn-compact" aria-label="오른쪽으로 90도 회전"
                aria-keyshortcuts="R" title="오른쪽 회전 (R)" onClick=${() => setAngle(a => (a + 90) % 360)}>
                <${RotateCw} size=${16} aria-hidden="true" />
              </button>
            </div>
          </div>
        `}

        <div className="media-lightbox-body chat-preview-modal-body" data-image=${isImage || undefined}
          onKeyDown=${zoomed ? panImage : undefined}
          tabIndex=${zoomed ? 0 : -1}
          role=${zoomed ? 'region' : undefined}
          aria-label=${zoomed ? '확대 이미지' : undefined}>
          ${failed && html`<p role="alert">이미지를 표시할 수 없습니다.</p>`}
          ${content.kind === 'image'
            ? html`
                <div
                  className=${zoom.kind === 'fit' ? 'media-lightbox-stage is-fit' : 'media-lightbox-stage is-zoomed'}
                  data-testid="lightbox-stage"
                  style=${stageStyle(naturalSize, angle, zoom)}
                  data-sized=${Boolean(naturalSize)}
                  hidden=${failed}
                >
                  <div className="media-lightbox-art">
                    <img
                      key=${slotKey}
                      src=${content.src}
                      onError=${(event: SyntheticEvent<HTMLImageElement>) => {
                        const stage = event.currentTarget.closest('.media-lightbox-stage')
                        const focused = document.activeElement
                        if (tools.current?.contains(focused) || stage?.parentElement?.contains(focused)) {
                          close.current?.focus()
                        }
                        setFailed(true)
                        content.onDecodeError?.()
                      }}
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
                  </div>
                  ${hotspots.map((spot, idx) => {
                    const selected = spot.id === activeHotspotId
                    const mark = hotspotMark(spot, idx, angle)
                    return html`
                      <button
                        key=${spot.id}
                        type="button"
                        className=${selected ? `${mark.className} is-active` : mark.className}
                        style=${mark.style}
                        aria-label=${spot.label}
                        aria-pressed=${selected ? 'true' : 'false'}
                        data-testid=${`lightbox-hotspot-${spot.id}`}
                        onClick=${(event: SyntheticEvent) => {
                          event.stopPropagation()
                          setActiveHotspotId((cur) => (cur === spot.id ? null : spot.id))
                        }}
                      >
                        ${mark.face}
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
                    ref=${videoRef}
                    className="att-video-modal-el"
                    data-testid="lightbox-video"
                    tabIndex=${0}
                    aria-label=${title}
                    controls
                    playsInline
                    preload="metadata"
                    src=${content.workspaceEpoch === undefined ? content.src : undefined}
                    poster=${content.poster ?? undefined}
                    onError=${content.onPlaybackError}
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
        </div>
        ${content.kind === 'video' && !footer && actions && html`
          <div className="media-lightbox-files justify-end">${actions}</div>
        `}
        ${thumbnail && html`
          <div className="flex flex-wrap items-center justify-center gap-2 text-xs">
            <span role="status">${thumbnail === 'loading'
              ? '축소판 · 원본 불러오는 중…'
              : '원본을 불러오지 못했습니다. 축소판 표시 중'}</span>
            ${thumbnail !== 'loading' && html`
              <button type="button" className="btn-ghost btn-compact" onKeyDown=${preventRepeatedEnter}
                onClick=${() => {
                  close.current?.focus()
                  thumbnail.retry()
                }}>원본 다시 불러오기</button>
            `}
          </div>
        `}
        ${errorBanner && html`
          <div className="ap-error" role="alert" data-testid="lightbox-download-error">${errorBanner}</div>
        `}
      </div>
    <//>
  `
}

export function MediaLightbox(props: MediaLightboxProps) {
  usePinVirtualRow(true)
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
          gallery=${props.gallery}
          content=${props.content}
          actions=${props.actions}
          footer=${props.footer}
          errorBanner=${props.errorBanner}
          onClose=${stableOnClose}
        />
      `,
    )
  }, [props.actions, props.gallery, props.content, props.errorBanner, props.footer, props.subtitle, props.title, stableOnClose])

  return null
}
