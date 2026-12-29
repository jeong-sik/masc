/**
 * A Mermaid picture drawn by Pele, moved and zoomed in place (RFC a-patch-draws-itself-as-a-flowchart D2).
 *
 * Pele draws the text to an SVG once; the page's theme colours go into that SVG, which shows as an `<img>` data
 * URI, so page CSS never reaches inside it. The canvas pans with the pointer, the wheel and the arrow keys, zooms
 * with a pinch or ⌘ and the buttons, copies the text and saves the SVG.
 */

import './pele-canvas.css'
import {
  useEffect,
  useMemo,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
  type PointerEvent as ReactPointerEvent,
} from 'react'
import { html } from '../../lib/html'
import { useThemeRevision } from '../../lib/use-theme-revision'
import { copyToClipboard } from './copyable-code'
import {
  clamp,
  computeCursorCenteredTransform,
  normalizeGraphWheelDelta,
  prefersReducedMotion,
} from './pan-zoom'
import { resolveCssColorToRgba } from './alphatab-score'
import { paintPeleEdges } from './pele-edges'
import { injectPeleThemeIntoSvg, isValidSvgDocument, resolvePeleThemeVars } from './rich-code-preview'

const MIN_ZOOM = 0.45
const MAX_ZOOM = 3.0
const ZOOM_STEP = 0.2
const KEYBOARD_PAN_STEP = 48

function downloadSvg(svgMarkup: string, filename: string): void {
  if (typeof URL === 'undefined' || typeof URL.createObjectURL !== 'function' || typeof document === 'undefined') return
  const blob = new Blob([svgMarkup], { type: 'image/svg+xml;charset=utf-8' })
  const href = URL.createObjectURL(blob)
  const a = document.createElement('a')
  a.href = href
  a.download = filename
  a.style.display = 'none'
  document.body.appendChild(a)
  a.click()
  a.remove()
  setTimeout(() => {
    try { URL.revokeObjectURL(href) } catch { /* ignore */ }
  }, 1200)
}

export function PeleCanvas({ source, drawing = source, filename, label, edgeColors }: {
  /** The original Mermaid text to show and copy. */
  readonly source: string
  /** A visual expansion of the same edges, e.g. return paths drawn out to named jacks. */
  readonly drawing?: string
  /**
   * Lines to colour, by the `data-id` Pele gives each line, to the name of a CSS colour variable read where the
   * canvas sits, as the theme colours are. A colour change repaints the drawn picture; Pele does not run again.
   */
  readonly edgeColors?: ReadonlyMap<string, string>
  /** The file name 「SVG 저장」 offers. */
  readonly filename: string
  /** What the picture shows, read out for the canvas and the image. */
  readonly label: string
}) {
  const hostRef = useRef<HTMLDivElement>(null)
  const stageRef = useRef<HTMLDivElement>(null)
  const imgRef = useRef<HTMLImageElement>(null)
  const themeRevision = useThemeRevision()
  const [rawSvg, setRawSvg] = useState<string | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [loading, setLoading] = useState(true)
  const [copied, setCopied] = useState<boolean | null>(null)
  const [zoom, setZoom] = useState(1)
  const [pan, setPan] = useState<{ readonly x: number; readonly y: number }>({ x: 0, y: 0 })
  const [dragging, setDragging] = useState(false)
  const zoomRef = useRef(zoom)
  zoomRef.current = zoom
  const panRef = useRef(pan)
  panRef.current = pan
  const wheelRafRef = useRef<number | null>(null)
  const dragRef = useRef<{ x: number; y: number; panX: number; panY: number } | null>(null)

  const cancelWheelRaf = () => {
    if (wheelRafRef.current !== null && typeof cancelAnimationFrame === 'function') {
      cancelAnimationFrame(wheelRafRef.current)
      wheelRafRef.current = null
    }
  }

  const clampMermaidPan = (
    rawPan: { readonly x: number; readonly y: number },
    curZoom: number,
  ): { readonly x: number; readonly y: number } => {
    const stage = stageRef.current
    const img = imgRef.current
    if (!stage || !img) return rawPan
    const stageW = stage.clientWidth
    const stageH = stage.clientHeight
    if (stageW <= 0 || stageH <= 0) return rawPan
    const baseW = img.offsetWidth || img.naturalWidth || stageW
    const baseH = img.offsetHeight || img.naturalHeight || stageH
    const contentW = baseW * curZoom
    const contentH = baseH * curZoom
    const pad = 28
    // The image is centered inside a full-width transform. Pan around its
    // midpoint so the scaled side margins cannot push a narrow SVG offscreen.
    const maxX = contentW > stageW - pad ? (contentW - stageW) / 2 + pad : 0
    const minY = contentH > stageH - pad ? stageH - contentH - pad : 0
    const maxY = contentH > stageH - pad ? pad : 0
    return {
      x: clamp(rawPan.x, -maxX, maxX),
      y: clamp(rawPan.y, minY, maxY),
    }
  }

  const applyTransform = (nextZoom: number, nextPan: { readonly x: number; readonly y: number }) => {
    cancelWheelRaf()
    const clampedPan = clampMermaidPan(nextPan, nextZoom)
    zoomRef.current = nextZoom
    panRef.current = clampedPan
    setZoom(nextZoom)
    setPan(clampedPan)
  }

  useEffect(() => {
    let active = true
    dragRef.current = null
    setDragging(false)
    setLoading(true)
    setError(null)
    setRawSvg(null)
    applyTransform(1, { x: 0, y: 0 })

    void import('pele/lazy')
      .then(async (pele) => {
        if (!active) return
        const res = await pele.renderAsync(drawing)
        if (!active) return
        const candidate = res?.svg?.trim() ?? ''
        if (!isValidSvgDocument(candidate)) {
          setError('Pele 다이어그램 SVG를 생성하지 못했습니다.')
          return
        }
        setRawSvg(candidate)
      })
      .catch((err) => {
        if (!active) return
        setError(err instanceof Error && err.message.trim() ? err.message.trim() : 'Mermaid 렌더링에 실패했습니다.')
      })
      .finally(() => {
        if (active) setLoading(false)
      })

    return () => { active = false }
  }, [drawing])

  // The map is new on every render of the caller; its entries decide whether the picture is painted again.
  const edgeColorsRef = useRef(edgeColors)
  edgeColorsRef.current = edgeColors
  const edgeKey = JSON.stringify(edgeColors === undefined ? [] : [...edgeColors])
  const svgMarkup = useMemo(() => {
    if (!rawSvg) return null
    const host = hostRef.current
    const themed = injectPeleThemeIntoSvg(rawSvg, resolvePeleThemeVars(host))
    const styles = host && typeof getComputedStyle === 'function' ? getComputedStyle(host) : null
    const painted = new Map<string, string>()
    for (const [edgeId, variable] of edgeColorsRef.current ?? []) {
      // A variable the page does not define leaves the line in Pele's colour.
      const color = resolveCssColorToRgba(styles?.getPropertyValue(variable), '')
      if (color) painted.set(edgeId, color)
    }
    return paintPeleEdges(themed, painted)
  }, [rawSvg, themeRevision, edgeKey])

  const dataUri = useMemo(
    () => (svgMarkup ? `data:image/svg+xml;charset=utf-8,${encodeURIComponent(svgMarkup)}` : null),
    [svgMarkup],
  )

  // The picture's stage is on screen. A repaint swaps the picture inside it, which must not end a drag.
  const stageShown = !loading && error === null && dataUri !== null

  // Non-passive smooth wheel pan & pinch-zoom on the Pele / Mermaid canvas
  useEffect(() => {
    const el = stageRef.current
    if (!el || !stageShown) return
    let pendingZoom = zoomRef.current
    let pendingPan = panRef.current

    const flush = () => {
      wheelRafRef.current = null
      zoomRef.current = pendingZoom
      panRef.current = pendingPan
      setZoom(pendingZoom)
      setPan(pendingPan)
    }

    const schedule = () => {
      if (prefersReducedMotion() || typeof requestAnimationFrame !== 'function') {
        flush()
        return
      }
      if (wheelRafRef.current === null) wheelRafRef.current = requestAnimationFrame(flush)
    }

    const onWheel = (e: WheelEvent) => {
      if (wheelRafRef.current === null) {
        pendingZoom = zoomRef.current
        pendingPan = panRef.current
      }
      const { dx, dy } = normalizeGraphWheelDelta(e)
      if (e.ctrlKey || e.metaKey) {
        e.preventDefault()
        const rect = el.getBoundingClientRect()
        const anchorX = rect.width > 0 ? e.clientX - rect.left - rect.width / 2 : 0
        const anchorY = rect.height > 0 ? e.clientY - rect.top : 0
        const factor = clamp(Math.exp(-dy * 0.008), 0.75, 1.35)
        const next = computeCursorCenteredTransform({
          curZoom: pendingZoom,
          curPan: pendingPan,
          factor,
          anchorX,
          anchorY,
          minZoom: MIN_ZOOM,
          maxZoom: MAX_ZOOM,
        })
        pendingZoom = next.zoom
        pendingPan = clampMermaidPan(next.pan, next.zoom)
        schedule()
        return
      }
      const horizontalDominant = Math.abs(dx) > Math.abs(dy) * 1.1
      const nextPan = clampMermaidPan(
        { x: pendingPan.x - dx, y: pendingPan.y - dy },
        pendingZoom,
      )
      const movedX = Math.abs(nextPan.x - pendingPan.x) > 0.25
      const movedY = Math.abs(nextPan.y - pendingPan.y) > 0.25
      // Pass vertical scroll through to the page when diagram fits vertically or is already at its top/bottom edge
      if (!horizontalDominant && !movedY) return
      if (!movedX && !movedY) return

      e.preventDefault()
      pendingPan = nextPan
      schedule()
    }

    el.addEventListener('wheel', onWheel, { passive: false })
    return () => {
      el.removeEventListener('wheel', onWheel)
      cancelWheelRaf()
      dragRef.current = null
      setDragging(false)
    }
  }, [stageShown])

  const copyTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  useEffect(() => () => {
    if (copyTimerRef.current !== null) clearTimeout(copyTimerRef.current)
  }, [])

  const handleCopy = async () => {
    const copied = await copyToClipboard(source, hostRef.current ?? undefined)
    if (hostRef.current === null) return
    setCopied(copied)
    if (copyTimerRef.current !== null) clearTimeout(copyTimerRef.current)
    copyTimerRef.current = setTimeout(() => {
      copyTimerRef.current = null
      setCopied(null)
    }, 1400)
  }

  const endMermaidDrag = (e: ReactPointerEvent) => {
    dragRef.current = null
    setDragging(false)
    try { (e.currentTarget as HTMLElement).releasePointerCapture(e.pointerId) } catch { /* ignore */ }
  }

  const handlePanKeyDown = (event: ReactKeyboardEvent) => {
    if (event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return
    const { x, y } = panRef.current
    let next: { x: number; y: number }
    switch (event.key) {
      case 'ArrowLeft':
        next = { x: x + KEYBOARD_PAN_STEP, y }
        break
      case 'ArrowRight':
        next = { x: x - KEYBOARD_PAN_STEP, y }
        break
      case 'ArrowUp':
        next = { x, y: y + KEYBOARD_PAN_STEP }
        break
      case 'ArrowDown':
        next = { x, y: y - KEYBOARD_PAN_STEP }
        break
      default:
        return
    }
    event.preventDefault()
    applyTransform(zoomRef.current, next)
  }

  return html`
    <div ref=${hostRef} className="pc-panel" data-testid="pele-canvas">
      <div className="pc-controls">
        <span className="pc-hint">방향키·스와이프로 이동 · 핀치/⌘ 확대</span>
        <div className="pc-zoom-bar">
          <button
            type="button"
            className="pc-btn"
            aria-label="다이어그램 축소"
            onClick=${() => applyTransform(clamp(Number((zoomRef.current - ZOOM_STEP).toFixed(2)), MIN_ZOOM, MAX_ZOOM), panRef.current)}
          >−</button>
          <span className="pc-zoom-value">${Math.round(zoom * 100)}%</span>
          <button
            type="button"
            className="pc-btn"
            aria-label="다이어그램 확대"
            onClick=${() => applyTransform(clamp(Number((zoomRef.current + ZOOM_STEP).toFixed(2)), MIN_ZOOM, MAX_ZOOM), panRef.current)}
          >+</button>
          <button type="button" className="pc-btn" onClick=${() => applyTransform(1, { x: 0, y: 0 })}>맞춤</button>
          <button type="button" className="pc-btn" aria-live="polite" onClick=${() => void handleCopy()}>
            ${copied === null ? 'Mermaid 복사' : copied ? '복사됨' : '복사 실패'}
          </button>
          ${svgMarkup && html`
            <button type="button" className="pc-btn" onClick=${() => downloadSvg(svgMarkup, filename)}>
              SVG 저장
            </button>
          `}
        </div>
      </div>

      ${loading && html`<div className="pc-empty" role="status">Pele 다이어그램 렌더링 중…</div>`}
      ${!loading && error && html`
        <div className="ap-error" role="alert" data-testid="pele-canvas-error">
          다이어그램 렌더링 오류: ${error}
        </div>
      `}
      ${stageShown && html`
        <div
          ref=${stageRef}
          className=${`pc-stage ${dragging ? 'is-panning' : ''}`}
          role="region"
          tabIndex=${0}
          aria-label=${label}
          aria-description="방향키로 이동"
          onKeyDown=${handlePanKeyDown}
          onPointerDown=${(e: ReactPointerEvent) => {
            if (e.button !== 0) return
            cancelWheelRaf()
            setDragging(true)
            dragRef.current = { x: e.clientX, y: e.clientY, panX: panRef.current.x, panY: panRef.current.y }
            try { (e.currentTarget as HTMLElement).setPointerCapture(e.pointerId) } catch { /* ignore */ }
          }}
          onPointerMove=${(e: ReactPointerEvent) => {
            if (!dragRef.current) return
            const next = clampMermaidPan(
              {
                x: dragRef.current.panX + (e.clientX - dragRef.current.x),
                y: dragRef.current.panY + (e.clientY - dragRef.current.y),
              },
              zoomRef.current,
            )
            panRef.current = next
            setPan(next)
          }}
          onPointerUp=${endMermaidDrag}
          onPointerCancel=${endMermaidDrag}
        >
          <div
            className="pc-transform"
            style=${{ transform: `translate3d(${pan.x}px, ${pan.y}px, 0) scale(${zoom})` }}
          >
            <img ref=${imgRef} className="pc-img" src=${dataUri} alt=${label} draggable=${false} />
          </div>
        </div>
      `}

      <details className="ap-disclosure">
        <summary className="ap-disclosure-trigger">Mermaid 원본 코드 보기</summary>
        <div className="ap-disclosure-body">
          <pre className="pc-src"><code>${source}</code></pre>
        </div>
      </details>
    </div>
  `
}
