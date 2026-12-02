/**
 * Reusable interactive Multi-Node Memory Graph View for both Keeper Memory OS
 * and World Memory MVCC (`MemoryGraphView`).
 *
 * Modes:
 * - Interactive SVG Category/Derivation or World Synthesis Graph (pan/zoom + minimap + inspector)
 * - Interactive SVG Merge & Consolidation Process Pipeline (Keeper mode, chart-brushing aware)
 * - Pele / Mermaid lazy SVG renderer (reusing theme token injection + SVG download + source)
 * - Accessible collapsible Formation Tree with scroll-shadows and KeeperBadge attribution
 */

import './memory-graph-view.css'
import { html } from 'htm/preact'
import { useEffect, useMemo, useRef, useState } from 'preact/hooks'
import { injectPeleThemeIntoSvg, isValidSvgDocument, resolvePeleThemeVars } from '../../components/common/rich-code-preview'
import { KeeperBadge } from '../../components/keeper-badge'
import { formatBrushRangeLabel, type UPlotBrushRange } from '../../components/primitives/uplot-chart'
import {
  generateMemoryMermaid,
  shortMemoryId,
  type GraphEdgePath,
  type GraphNodeBox,
  type MemoryGraphLayout,
} from './memory-graph-model'

export type MemoryGraphTab = 'categories' | 'merge' | 'mermaid' | 'tree'

export interface MemoryGraphFocusRequest {
  readonly rawId: string
  readonly seq: number
}

export interface MemoryGraphViewProps {
  /** Primary graph layout: Keeper Category/Derivation graph OR World Synthesis graph */
  readonly primaryLayout: MemoryGraphLayout
  /** Optional Keeper Merge & Consolidation Pipeline layout (shown as dedicated tab when supplied) */
  readonly mergeLayout?: MemoryGraphLayout | null
  readonly defaultTab?: MemoryGraphTab
  readonly activeCategoryFilter?: string | null
  readonly onCategoryFilterChange?: (category: string | null) => void
  readonly availableCategories?: readonly { readonly category: string; readonly count: number; readonly pendingMolt?: boolean }[]
  readonly focusRequest?: MemoryGraphFocusRequest | null
  readonly onSelectForRetract?: (memoryId: string) => void
  readonly brushRange?: UPlotBrushRange | null
  /** Declares which graph source(s) are genuinely filtered by `brushRange`. Omit when neither layout is time-filtered. */
  readonly brushAppliesTo?: 'primary' | 'merge' | 'both'
  readonly onClearBrush?: () => void
  readonly testIdPrefix?: string
}

const MIN_ZOOM = 0.45
const MAX_ZOOM = 2.0
const ZOOM_STEP = 0.2
const KEYBOARD_PAN_STEP = 48
const STAGE_VIEW_W = 920
const STAGE_VIEW_H = 460

function clamp(v: number, lo: number, hi: number): number {
  return Math.max(lo, Math.min(hi, v))
}

export function normalizeGraphWheelDelta(e: {
  readonly deltaX: number
  readonly deltaY: number
  readonly deltaMode: number
}): { readonly dx: number; readonly dy: number } {
  const scale = e.deltaMode === 1 ? 16 : e.deltaMode === 2 ? 240 : 1
  return {
    dx: Number.isFinite(e.deltaX) ? e.deltaX * scale : 0,
    dy: Number.isFinite(e.deltaY) ? e.deltaY * scale : 0,
  }
}

export function computeCursorCenteredTransform(params: {
  readonly curZoom: number
  readonly curPan: { readonly x: number; readonly y: number }
  readonly factor: number
  readonly anchorX: number
  readonly anchorY: number
  readonly minZoom: number
  readonly maxZoom: number
}): { readonly zoom: number; readonly pan: { readonly x: number; readonly y: number } } {
  const { curZoom, curPan, factor, anchorX, anchorY, minZoom, maxZoom } = params
  const safeZoom = Math.max(minZoom, curZoom)
  const nextZoom = clamp(Number((safeZoom * factor).toFixed(3)), minZoom, maxZoom)
  const ratio = nextZoom / safeZoom
  return {
    zoom: nextZoom,
    pan: {
      x: anchorX - (anchorX - curPan.x) * ratio,
      y: anchorY - (anchorY - curPan.y) * ratio,
    },
  }
}

function prefersReducedMotion(): boolean {
  if (typeof document !== 'undefined' && document.documentElement.getAttribute('data-reduce-motion') === 'on') {
    return true
  }
  if (typeof window !== 'undefined' && typeof window.matchMedia === 'function') {
    return window.matchMedia('(prefers-reduced-motion: reduce)').matches
  }
  return false
}

function useThemeRevision(): number {
  const [rev, setRev] = useState(0)
  useEffect(() => {
    if (typeof MutationObserver === 'undefined' || typeof document === 'undefined') return
    const observer = new MutationObserver(() => setRev((v) => v + 1))
    observer.observe(document.documentElement, {
      attributes: true,
      attributeFilter: ['data-theme', 'data-contrast', 'data-theme-preset', 'data-accent'],
    })
    return () => observer.disconnect()
  }, [])
  return rev
}

function splitNodeTitleLines(text: string, maxChars = 34): readonly [string, string] {
  const clean = text.replace(/\s+/g, ' ').trim()
  if (clean.length <= maxChars) return [clean, '']
  let breakAt = clean.lastIndexOf(' ', maxChars)
  if (breakAt < Math.floor(maxChars * 0.45)) breakAt = maxChars
  const line1 = clean.slice(0, breakAt).trim()
  const rest = clean.slice(breakAt).trim()
  const line2 = rest.length > maxChars ? `${rest.slice(0, maxChars - 1).trimEnd()}…` : rest
  return [line1, line2]
}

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

function PeleMermaidPane({ source, filename }: { readonly source: string; readonly filename: string }) {
  const hostRef = useRef<HTMLDivElement>(null)
  const stageRef = useRef<HTMLDivElement>(null)
  const imgRef = useRef<HTMLImageElement>(null)
  const themeRevision = useThemeRevision()
  const [rawSvg, setRawSvg] = useState<string | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [loading, setLoading] = useState(true)
  const [copied, setCopied] = useState(false)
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
    const minX = contentW > stageW - pad ? stageW - contentW - pad : 0
    const maxX = contentW > stageW - pad ? pad : 0
    const minY = contentH > stageH - pad ? stageH - contentH - pad : 0
    const maxY = contentH > stageH - pad ? pad : 0
    return {
      x: clamp(rawPan.x, minX, maxX),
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
        const res = await pele.renderAsync(source)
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
  }, [source])

  const svgMarkup = useMemo(() => {
    if (!rawSvg) return null
    const themeVars = resolvePeleThemeVars(hostRef.current)
    return injectPeleThemeIntoSvg(rawSvg, themeVars)
  }, [rawSvg, themeRevision])

  const dataUri = useMemo(
    () => (svgMarkup ? `data:image/svg+xml;charset=utf-8,${encodeURIComponent(svgMarkup)}` : null),
    [svgMarkup],
  )

  // Non-passive smooth wheel pan & pinch-zoom on the Pele / Mermaid canvas
  useEffect(() => {
    const el = stageRef.current
    if (!el || loading || error || !dataUri) return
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
        const anchorX = rect.width > 0 ? e.clientX - rect.left : 0
        const anchorY = rect.height > 0 ? e.clientY - rect.top : 0
        const factor = clamp(Math.exp(-dy * 0.008), 0.75, 1.35)
        const next = computeCursorCenteredTransform({
          curZoom: pendingZoom,
          curPan: pendingPan,
          factor,
          anchorX,
          anchorY,
          minZoom: MIN_ZOOM,
          maxZoom: 3.0,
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
  }, [dataUri, loading, error])

  const copyTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  useEffect(() => () => {
    if (copyTimerRef.current !== null) clearTimeout(copyTimerRef.current)
  }, [])

  const handleCopy = async () => {
    try {
      await navigator.clipboard?.writeText(source)
      setCopied(true)
      if (copyTimerRef.current !== null) clearTimeout(copyTimerRef.current)
      copyTimerRef.current = setTimeout(() => {
        copyTimerRef.current = null
        setCopied(false)
      }, 1400)
    } catch {
      // Clipboard may be unavailable in restricted contexts
    }
  }

  const endMermaidDrag = (e: PointerEvent) => {
    dragRef.current = null
    setDragging(false)
    try { (e.currentTarget as HTMLElement).releasePointerCapture(e.pointerId) } catch { /* ignore */ }
  }

  const handlePanKeyDown = (event: KeyboardEvent) => {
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
    <div ref=${hostRef} class="mg-mermaid-panel" data-testid="mg-mermaid-pane">
      <div class="mg-controls-row">
        <span class="mg-subtitle">방향키·스와이프로 이동 · 핀치/⌘ 확대</span>
        <div class="mg-zoom-bar">
          <button
            type="button"
            class="mg-zoom-btn"
            aria-label="다이어그램 축소"
            onClick=${() => applyTransform(clamp(Number((zoomRef.current - ZOOM_STEP).toFixed(2)), MIN_ZOOM, 3.0), panRef.current)}
          >−</button>
          <span class="mg-seg-count">${Math.round(zoom * 100)}%</span>
          <button
            type="button"
            class="mg-zoom-btn"
            aria-label="다이어그램 확대"
            onClick=${() => applyTransform(clamp(Number((zoomRef.current + ZOOM_STEP).toFixed(2)), MIN_ZOOM, 3.0), panRef.current)}
          >+</button>
          <button type="button" class="mg-zoom-btn" onClick=${() => applyTransform(1, { x: 0, y: 0 })}>맞춤</button>
          <button type="button" class="mg-zoom-btn" onClick=${() => void handleCopy()}>
            ${copied ? '복사됨' : 'Mermaid 복사'}
          </button>
          ${svgMarkup && html`
            <button type="button" class="mg-zoom-btn" onClick=${() => downloadSvg(svgMarkup, filename)}>
              SVG 저장
            </button>
          `}
        </div>
      </div>

      ${loading && html`<div class="mg-empty" role="status">Pele 다이어그램 렌더링 중…</div>`}
      ${!loading && error && html`
        <div class="ap-error" role="alert" data-testid="mg-mermaid-error">
          다이어그램 렌더링 오류: ${error}
        </div>
      `}
      ${!loading && !error && dataUri && html`
        <div
          ref=${stageRef}
          class=${`mg-mermaid-stage ${dragging ? 'is-panning' : ''}`}
          role="region"
          tabIndex=${0}
          aria-label="Mermaid 다이어그램"
          aria-description="방향키로 이동"
          onKeyDown=${handlePanKeyDown}
          onPointerDown=${(e: PointerEvent) => {
            if (e.button !== 0) return
            cancelWheelRaf()
            setDragging(true)
            dragRef.current = { x: e.clientX, y: e.clientY, panX: panRef.current.x, panY: panRef.current.y }
            try { (e.currentTarget as HTMLElement).setPointerCapture(e.pointerId) } catch { /* ignore */ }
          }}
          onPointerMove=${(e: PointerEvent) => {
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
            class="mg-mermaid-transform"
            style=${{ transform: `translate3d(${pan.x}px, ${pan.y}px, 0) scale(${zoom})` }}
          >
            <img ref=${imgRef} class="mg-mermaid-img" src=${dataUri} alt="Memory Mermaid Diagram" draggable=${false} />
          </div>
        </div>
      `}

      <details class="ap-disclosure">
        <summary class="ap-disclosure-trigger">Mermaid 원본 코드 보기</summary>
        <div class="ap-disclosure-body">
          <pre class="mg-mermaid-src"><code>${source}</code></pre>
        </div>
      </details>
    </div>
  `
}

function FormationTreePane({
  layout,
  selectedId,
  onSelectNode,
}: {
  readonly layout: MemoryGraphLayout
  readonly selectedId: string | null
  readonly onSelectNode: (nodeId: string) => void
}) {
  const nodeById = useMemo(() => new Map(layout.nodes.map((n) => [n.id, n])), [layout.nodes])
  const outgoing = useMemo(() => {
    const map = new Map<string, GraphEdgePath[]>()
    for (const e of layout.edges) {
      const list = map.get(e.fromId) ?? []
      list.push(e)
      map.set(e.fromId, list)
    }
    return map
  }, [layout.edges])

  if (layout.clusters.length === 0) {
    return html`<div class="mg-empty" role="status">표시할 포메이션 트리 항목이 없습니다.</div>`
  }

  return html`
    <div class="mg-tree-panel" data-testid="mg-tree-pane" role="region" aria-label="Memory Formation Tree">
      ${layout.clusters.map((cluster) => html`
        <details key=${cluster.id} class="mg-tree-cluster" open=${true}>
          <summary class="mg-tree-summary">
            <span>${cluster.label}</span>
            <span class="mg-seg-count">${cluster.subtitle}</span>
          </summary>
          <ul class="mg-tree-list">
            ${cluster.nodeIds.map((nid) => {
              const node = nodeById.get(nid)
              if (!node) return null
              const outs = outgoing.get(nid) ?? []
              return html`
                <li key=${nid} class="mg-tree-item">
                  <div class="mg-tree-item-head">
                    <div class="mg-cat-chips">
                      <span class="mono">${node.tag}</span>
                      <span class="kn-badge">${node.badge}</span>
                      ${node.hasSourceBound && html`<span class="kn-badge kn-badge--ok">Source-Bound</span>`}
                      ${layout.mode === 'world' && node.keepers.slice(0, 3).map((k) => html`
                        <${KeeperBadge} key=${k} id=${k} size="sm" />
                      `)}
                    </div>
                    <button
                      type="button"
                      class="mg-link-btn"
                      aria-pressed=${selectedId === node.id}
                      onClick=${() => onSelectNode(node.id)}
                    >
                      ${selectedId === node.id ? '선택됨' : '상세'}
                    </button>
                  </div>
                  <p class="mg-inspector-claim">${node.fullClaim}</p>
                  ${outs.map((edge) => {
                    const target = nodeById.get(edge.toId)
                    const prefix = edge.dashed ? '└┄▶' : edge.kind === 'merges' ? '└─⊕' : '└─▶'
                    return html`
                      <div key=${edge.id} class=${`mg-tree-edge ${edge.tone === 'err' ? 'mg-tree-edge--err' : ''}`}>
                        ${prefix} ${edge.label || edge.kind} → ${target ? `${target.tag} (${shortMemoryId(target.rawId)})` : edge.toId}
                      </div>
                    `
                  })}
                </li>
              `
            })}
          </ul>
        </details>
      `)}
    </div>
  `
}

export function MemoryGraphView(props: MemoryGraphViewProps) {
  const hasMergeTab = props.mergeLayout !== undefined && props.mergeLayout !== null
  const [tab, setTab] = useState<MemoryGraphTab>(props.defaultTab ?? 'categories')
  const [graphSource, setGraphSource] = useState<'categories' | 'merge'>(
    props.defaultTab === 'merge' && hasMergeTab ? 'merge' : 'categories',
  )
  const [selectedNodeId, setSelectedNodeId] = useState<string | null>(null)
  const [nodeQuery, setNodeQuery] = useState('')
  const [matchCursor, setMatchCursor] = useState<number | null>(null)
  const [zoom, setZoom] = useState(1)
  const [pan, setPan] = useState<{ readonly x: number; readonly y: number }>({ x: 0, y: 0 })
  const [panning, setPanning] = useState(false)
  const dragOrigin = useRef<{
    x: number
    y: number
    panX: number
    panY: number
    scaleX: number
    scaleY: number
    lastX: number
    lastY: number
    lastT: number
    vx: number
    vy: number
  } | null>(null)
  const minimapDraggingRef = useRef(false)
  const minimapDraggedRef = useRef(false)
  const shellRef = useRef<HTMLElement | null>(null)
  const stageWrapRef = useRef<HTMLDivElement | null>(null)
  const stageSvgRef = useRef<SVGSVGElement | null>(null)
  const zoomRef = useRef(zoom)
  zoomRef.current = zoom
  const panRef = useRef(pan)
  panRef.current = pan
  const inertiaRafRef = useRef<number | null>(null)
  const wheelRafRef = useRef<number | null>(null)
  const wheelIdleTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  const primaryLayoutRef = useRef(props.primaryLayout)
  primaryLayoutRef.current = props.primaryLayout
  const graphSourceRef = useRef(graphSource)
  graphSourceRef.current = graphSource
  const lastHandledFocusSeqRef = useRef<number | null>(null)
  const skipNextFitRef = useRef(false)

  const cancelMotionRafs = () => {
    if (wheelIdleTimerRef.current !== null) {
      clearTimeout(wheelIdleTimerRef.current)
      wheelIdleTimerRef.current = null
    }
    if (inertiaRafRef.current !== null && typeof cancelAnimationFrame === 'function') {
      cancelAnimationFrame(inertiaRafRef.current)
      inertiaRafRef.current = null
    }
    if (wheelRafRef.current !== null && typeof cancelAnimationFrame === 'function') {
      cancelAnimationFrame(wheelRafRef.current)
      wheelRafRef.current = null
    }
  }

  useEffect(() => () => cancelMotionRafs(), [])

  const selectTab = (next: MemoryGraphTab) => {
    setTab(next)
    if (next === 'categories' || next === 'merge') {
      setGraphSource(next)
    }
  }

  const activeSource: 'primary' | 'merge' = graphSource === 'merge' && props.mergeLayout ? 'merge' : 'primary'
  const activeGraphLayout = activeSource === 'merge' && props.mergeLayout
    ? props.mergeLayout
    : props.primaryLayout
  const showBrushBanner = Boolean(
    props.brushRange
    && (
      props.brushAppliesTo === 'both'
      || (props.brushAppliesTo === 'merge' && activeSource === 'merge')
      || (props.brushAppliesTo === 'primary' && activeSource === 'primary')
    ),
  )

  const clampPanToLayout = (
    rawPan: { readonly x: number; readonly y: number },
    curZoom: number,
    layout: MemoryGraphLayout,
  ): { readonly x: number; readonly y: number } => {
    const contentW = layout.width * curZoom
    const contentH = layout.height * curZoom
    const marginX = 96
    const marginY = 72
    const minX = Math.min(marginX, STAGE_VIEW_W - contentW - marginX)
    const maxX = Math.max(marginX, STAGE_VIEW_W - contentW)
    const minY = Math.min(marginY, STAGE_VIEW_H - contentH - marginY)
    const maxY = Math.max(marginY, STAGE_VIEW_H - contentH)
    return {
      x: clamp(rawPan.x, minX, maxX),
      y: clamp(rawPan.y, minY, maxY),
    }
  }

  const applyPanImmediate = (nextPan: { readonly x: number; readonly y: number }) => {
    cancelMotionRafs()
    const clamped = clampPanToLayout(nextPan, zoomRef.current, activeGraphLayout)
    panRef.current = clamped
    setPan(clamped)
  }

  const applyZoomImmediate = (nextZoom: number) => {
    cancelMotionRafs()
    const clampedZoom = clamp(Number(nextZoom.toFixed(2)), MIN_ZOOM, MAX_ZOOM)
    const clampedPan = clampPanToLayout(panRef.current, clampedZoom, activeGraphLayout)
    zoomRef.current = clampedZoom
    panRef.current = clampedPan
    setZoom(clampedZoom)
    setPan(clampedPan)
  }

  // Fit graph nicely whenever layout dimensions or mode change (declared BEFORE focusRequest
  // so same-commit dimension changes from clearing categoryFilter fit first, then focus centers)
  const fitToView = (layout: MemoryGraphLayout) => {
    cancelMotionRafs()
    const scaleX = (STAGE_VIEW_W - 24) / Math.max(1, layout.width)
    const scaleY = (STAGE_VIEW_H - 24) / Math.max(1, layout.height)
    const nextZoom = clamp(Number(Math.min(1, scaleX, scaleY).toFixed(2)), MIN_ZOOM, 1)
    const nextPan = {
      x: Math.round(Math.max(12, (STAGE_VIEW_W - layout.width * nextZoom) / 2)),
      y: Math.round(Math.max(12, (STAGE_VIEW_H - layout.height * nextZoom) / 2)),
    }
    zoomRef.current = nextZoom
    panRef.current = nextPan
    setZoom(nextZoom)
    setPan(nextPan)
  }

  useEffect(() => {
    if (skipNextFitRef.current) {
      skipNextFitRef.current = false
      return
    }
    fitToView(activeGraphLayout)
  }, [activeGraphLayout.mode, activeGraphLayout.width, activeGraphLayout.height])

  useEffect(() => {
    setMatchCursor(null)
  }, [activeGraphLayout])

  // External focus sync (versioned request: fires ONLY on a new seq, never fights zoom/pan/selection)
  const focusSeq = props.focusRequest?.seq ?? null
  const focusRawId = props.focusRequest?.rawId ?? null
  useEffect(() => {
    if (focusSeq === null || !focusRawId || focusSeq === lastHandledFocusSeqRef.current) return
    lastHandledFocusSeqRef.current = focusSeq
    // Clear active inline search so the requested node is never dimmed
    setNodeQuery('')
    setMatchCursor(null)
    const layout = primaryLayoutRef.current
    const match = layout.nodes.find((n) => n.rawId === focusRawId)
    if (graphSourceRef.current !== 'categories') {
      skipNextFitRef.current = true
      setGraphSource('categories')
    }
    setTab('categories')
    shellRef.current?.scrollIntoView?.({ behavior: 'smooth', block: 'nearest' })
    if (match) {
      setSelectedNodeId(match.id)
      const cx = match.x + match.w / 2
      const cy = match.y + match.h / 2
      const curZoom = zoomRef.current
      const centered = clampPanToLayout(
        { x: Math.round(STAGE_VIEW_W / 2 - cx * curZoom), y: Math.round(STAGE_VIEW_H / 2 - cy * curZoom) },
        curZoom,
        layout,
      )
      cancelMotionRafs()
      panRef.current = centered
      setPan(centered)
    }
  }, [focusSeq, focusRawId])

  const nodeById = useMemo(
    () => new Map<string, GraphNodeBox>(activeGraphLayout.nodes.map((n) => [n.id, n])),
    [activeGraphLayout.nodes],
  )

  const selectedNode = selectedNodeId ? nodeById.get(selectedNodeId) ?? null : null

  const connectedIds = useMemo(() => {
    if (!selectedNode) return null
    const set = new Set<string>([selectedNode.id])
    for (const e of activeGraphLayout.edges) {
      if (e.fromId === selectedNode.id) set.add(e.toId)
      if (e.toId === selectedNode.id) set.add(e.fromId)
    }
    return set
  }, [selectedNode, activeGraphLayout.edges])

  const relatedEdges = useMemo(() => {
    if (!selectedNode) return { incoming: [] as GraphEdgePath[], outgoing: [] as GraphEdgePath[] }
    return {
      incoming: activeGraphLayout.edges.filter((e) => e.toId === selectedNode.id),
      outgoing: activeGraphLayout.edges.filter((e) => e.fromId === selectedNode.id),
    }
  }, [selectedNode, activeGraphLayout.edges])

  const mermaidSource = useMemo(() => generateMemoryMermaid(activeGraphLayout), [activeGraphLayout])

  const searchMatches = useMemo(() => {
    const q = nodeQuery.trim().toLowerCase()
    if (!q) return [] as GraphNodeBox[]
    return activeGraphLayout.nodes.filter((n) =>
      n.fullClaim.toLowerCase().includes(q)
      || n.category.toLowerCase().includes(q)
      || n.tag.toLowerCase().includes(q)
      || n.rawId.toLowerCase().includes(q),
    )
  }, [activeGraphLayout.nodes, nodeQuery])

  const searchMatchIds = useMemo(
    () => (searchMatches.length > 0 ? new Set(searchMatches.map((n) => n.id)) : null),
    [searchMatches],
  )

  const centerOnNode = (node: GraphNodeBox) => {
    cancelMotionRafs()
    setSelectedNodeId(node.id)
    const curZoom = zoomRef.current
    const cx = node.x + node.w / 2
    const cy = node.y + node.h / 2
    const nextPan = clampPanToLayout(
      {
        x: Math.round(STAGE_VIEW_W / 2 - cx * curZoom),
        y: Math.round(STAGE_VIEW_H / 2 - cy * curZoom),
      },
      curZoom,
      activeGraphLayout,
    )
    panRef.current = nextPan
    setPan(nextPan)
  }

  const stepSearchMatch = (delta: number) => {
    if (searchMatches.length === 0) return
    const nextIdx = matchCursor === null
      ? (delta >= 0 ? 0 : searchMatches.length - 1)
      : (matchCursor + delta + searchMatches.length) % searchMatches.length
    setMatchCursor(nextIdx)
    const target = searchMatches[nextIdx]
    if (target) centerOnNode(target)
  }

  const startPanInertia = (vxInit: number, vyInit: number) => {
    if (prefersReducedMotion() || typeof requestAnimationFrame !== 'function') return
    if (inertiaRafRef.current !== null && typeof cancelAnimationFrame === 'function') {
      cancelAnimationFrame(inertiaRafRef.current)
      inertiaRafRef.current = null
    }
    let vx = vxInit
    let vy = vyInit
    if (Math.hypot(vx, vy) < 0.8) return
    const step = () => {
      vx *= 0.88
      vy *= 0.88
      if (Math.hypot(vx, vy) < 0.35) {
        inertiaRafRef.current = null
        return
      }
      const next = clampPanToLayout(
        { x: panRef.current.x + vx, y: panRef.current.y + vy },
        zoomRef.current,
        activeGraphLayout,
      )
      if (Math.abs(next.x - panRef.current.x) < 0.1 && Math.abs(next.y - panRef.current.y) < 0.1) {
        inertiaRafRef.current = null
        return
      }
      panRef.current = next
      setPan(next)
      inertiaRafRef.current = requestAnimationFrame(step)
    }
    inertiaRafRef.current = requestAnimationFrame(step)
  }

  // Non-passive native wheel listener: cursor-centered pinch-zoom + bounded horizontal/zoomed pan
  // (vertical wheel over an unzoomed/edge-clamped graph passes through to page scrolling)
  useEffect(() => {
    const wrap = stageWrapRef.current
    if (!wrap || (tab !== 'categories' && tab !== 'merge') || activeGraphLayout.nodes.length === 0) return

    let pendingZoom = zoomRef.current
    let pendingPan = panRef.current
    let wheelVelX = 0
    let wheelVelY = 0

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
      if (wheelRafRef.current === null) {
        wheelRafRef.current = requestAnimationFrame(flush)
      }
    }

    const onWheel = (e: WheelEvent) => {
      const svgEl = stageSvgRef.current
      const rect = svgEl?.getBoundingClientRect() ?? wrap.getBoundingClientRect()
      if (rect.width <= 0 || rect.height <= 0) return

      const { dx, dy } = normalizeGraphWheelDelta(e)
      const scaleX = STAGE_VIEW_W / rect.width
      const scaleY = STAGE_VIEW_H / rect.height

      if (wheelRafRef.current === null) {
        pendingZoom = zoomRef.current
        pendingPan = panRef.current
      }

      if (e.ctrlKey || e.metaKey) {
        e.preventDefault()
        if (wheelIdleTimerRef.current !== null) {
          clearTimeout(wheelIdleTimerRef.current)
          wheelIdleTimerRef.current = null
        }
        if (inertiaRafRef.current !== null && typeof cancelAnimationFrame === 'function') {
          cancelAnimationFrame(inertiaRafRef.current)
          inertiaRafRef.current = null
        }
        const anchorX = (e.clientX - rect.left) * scaleX
        const anchorY = (e.clientY - rect.top) * scaleY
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
        pendingPan = clampPanToLayout(next.pan, next.zoom, activeGraphLayout)
        schedule()
        return
      }

      const horizontalDominant = Math.abs(dx) > Math.abs(dy) * 1.1
      const stepX = -dx * scaleX
      const stepY = -dy * scaleY
      const nextPan = clampPanToLayout(
        { x: pendingPan.x + stepX, y: pendingPan.y + stepY },
        pendingZoom,
        activeGraphLayout,
      )
      const movedX = Math.abs(nextPan.x - pendingPan.x) > 0.25
      const movedY = Math.abs(nextPan.y - pendingPan.y) > 0.25
      const contentOverflowsY = activeGraphLayout.height * pendingZoom > STAGE_VIEW_H - 12

      // Never trap normal vertical page scroll when the graph fits vertically or is already at its vertical edge
      if (!horizontalDominant && (!contentOverflowsY || !movedY)) {
        return
      }
      if (!movedX && !movedY) return

      e.preventDefault()
      if (inertiaRafRef.current !== null && typeof cancelAnimationFrame === 'function') {
        cancelAnimationFrame(inertiaRafRef.current)
        inertiaRafRef.current = null
      }
      const actualDx = nextPan.x - pendingPan.x
      const actualDy = nextPan.y - pendingPan.y
      // Feed only user-intended axis velocity into inertia (never clamp-correction snaps)
      const userDx = stepX === 0 ? 0 : (Math.sign(stepX) === Math.sign(actualDx) ? actualDx : 0)
      const userDy = stepY === 0 ? 0 : (Math.sign(stepY) === Math.sign(actualDy) ? actualDy : 0)
      pendingPan = nextPan
      wheelVelX = wheelVelX * 0.5 + userDx * 0.5
      wheelVelY = wheelVelY * 0.5 + userDy * 0.5
      schedule()

      if (wheelIdleTimerRef.current !== null) clearTimeout(wheelIdleTimerRef.current)
      wheelIdleTimerRef.current = setTimeout(() => {
        wheelIdleTimerRef.current = null
        const vx = clamp(wheelVelX * 0.45, -24, 24)
        const vy = clamp(wheelVelY * 0.45, -24, 24)
        wheelVelX = 0
        wheelVelY = 0
        startPanInertia(vx, vy)
      }, 64)
    }

    wrap.addEventListener('wheel', onWheel, { passive: false })
    return () => {
      wrap.removeEventListener('wheel', onWheel)
      cancelMotionRafs()
      dragOrigin.current = null
      setPanning(false)
      minimapDraggingRef.current = false
    }
  }, [tab, activeGraphLayout])

  const handlePointerDown = (e: PointerEvent) => {
    if (e.button !== 0) return
    const target = e.target as Element | null
    if (target?.closest('[data-mg-node="true"]')) return
    cancelMotionRafs()
    const svgEl = stageSvgRef.current
    const rect = svgEl?.getBoundingClientRect()
    const scaleX = rect && rect.width > 0 ? STAGE_VIEW_W / rect.width : 1
    const scaleY = rect && rect.height > 0 ? STAGE_VIEW_H / rect.height : 1
    setPanning(true)
    dragOrigin.current = {
      x: e.clientX,
      y: e.clientY,
      panX: panRef.current.x,
      panY: panRef.current.y,
      scaleX,
      scaleY,
      lastX: e.clientX,
      lastY: e.clientY,
      lastT: performance.now(),
      vx: 0,
      vy: 0,
    }
    try { svgEl?.setPointerCapture(e.pointerId) } catch { /* ignore */ }
  }

  const handlePointerMove = (e: PointerEvent) => {
    const origin = dragOrigin.current
    if (!origin) return
    const now = performance.now()
    const dt = Math.max(1, now - origin.lastT)
    const stepVx = ((e.clientX - origin.lastX) * origin.scaleX / dt) * 16
    const stepVy = ((e.clientY - origin.lastY) * origin.scaleY / dt) * 16
    origin.vx = origin.vx * 0.55 + stepVx * 0.45
    origin.vy = origin.vy * 0.55 + stepVy * 0.45
    origin.lastX = e.clientX
    origin.lastY = e.clientY
    origin.lastT = now

    const nextPan = clampPanToLayout(
      {
        x: origin.panX + (e.clientX - origin.x) * origin.scaleX,
        y: origin.panY + (e.clientY - origin.y) * origin.scaleY,
      },
      zoomRef.current,
      activeGraphLayout,
    )
    panRef.current = nextPan
    setPan(nextPan)
  }

  const handlePointerUp = (e: PointerEvent) => {
    const origin = dragOrigin.current
    if (!origin) return
    dragOrigin.current = null
    setPanning(false)
    try { stageSvgRef.current?.releasePointerCapture(e.pointerId) } catch { /* ignore */ }
    if (performance.now() - origin.lastT < 90) {
      startPanInertia(clamp(origin.vx, -28, 28), clamp(origin.vy, -28, 28))
    }
  }

  const scrubMinimap = (svg: SVGSVGElement, clientX: number, clientY: number) => {
    const rect = svg.getBoundingClientRect()
    if (rect.width <= 0 || rect.height <= 0) return
    const rx = clamp((clientX - rect.left) / rect.width, 0, 1)
    const ry = clamp((clientY - rect.top) / rect.height, 0, 1)
    const worldX = rx * activeGraphLayout.width
    const worldY = ry * activeGraphLayout.height
    applyPanImmediate(clampPanToLayout(
      {
        x: Math.round(STAGE_VIEW_W / 2 - worldX * zoomRef.current),
        y: Math.round(STAGE_VIEW_H / 2 - worldY * zoomRef.current),
      },
      zoomRef.current,
      activeGraphLayout,
    ))
  }

  const handleMinimapClick = (e: MouseEvent) => {
    if (minimapDraggedRef.current) {
      minimapDraggedRef.current = false
      return
    }
    scrubMinimap(e.currentTarget as SVGSVGElement, e.clientX, e.clientY)
  }

  const endMinimapDrag = (e: PointerEvent) => {
    minimapDraggingRef.current = false
    try { (e.currentTarget as SVGSVGElement).releasePointerCapture(e.pointerId) } catch { /* ignore */ }
  }

  const handleStageKeyDown = (e: KeyboardEvent) => {
    if ((e.target as HTMLElement | null)?.tagName === 'INPUT') return
    if (e.key === '+' || e.key === '=') {
      e.preventDefault()
      applyZoomImmediate(zoomRef.current + ZOOM_STEP)
    } else if (e.key === '-') {
      e.preventDefault()
      applyZoomImmediate(zoomRef.current - ZOOM_STEP)
    } else if (e.key === '0') {
      e.preventDefault()
      fitToView(activeGraphLayout)
    } else if (e.key === 'ArrowLeft') {
      e.preventDefault()
      applyPanImmediate(clampPanToLayout({ x: panRef.current.x + KEYBOARD_PAN_STEP, y: panRef.current.y }, zoomRef.current, activeGraphLayout))
    } else if (e.key === 'ArrowRight') {
      e.preventDefault()
      applyPanImmediate(clampPanToLayout({ x: panRef.current.x - KEYBOARD_PAN_STEP, y: panRef.current.y }, zoomRef.current, activeGraphLayout))
    } else if (e.key === 'ArrowUp') {
      e.preventDefault()
      applyPanImmediate(clampPanToLayout({ x: panRef.current.x, y: panRef.current.y + KEYBOARD_PAN_STEP }, zoomRef.current, activeGraphLayout))
    } else if (e.key === 'ArrowDown') {
      e.preventDefault()
      applyPanImmediate(clampPanToLayout({ x: panRef.current.x, y: panRef.current.y - KEYBOARD_PAN_STEP }, zoomRef.current, activeGraphLayout))
    } else if (e.key === 'Escape' && selectedNodeId !== null) {
      e.preventDefault()
      setSelectedNodeId(null)
    }
  }

  const viewportBox = {
    x: clamp(-pan.x / zoom, 0, activeGraphLayout.width),
    y: clamp(-pan.y / zoom, 0, activeGraphLayout.height),
    w: Math.min(activeGraphLayout.width, STAGE_VIEW_W / zoom),
    h: Math.min(activeGraphLayout.height, STAGE_VIEW_H / zoom),
  }

  const prefix = props.testIdPrefix ?? 'mg'

  return html`
    <section ref=${shellRef} class="mg-shell" data-testid=${`${prefix}-shell`} aria-label=${activeGraphLayout.title}>
      <header class="mg-header">
        <div class="mg-heading">
          <h3 class="mg-title">${activeGraphLayout.title}</h3>
          <span class="mg-subtitle mono">${activeGraphLayout.subtitle}</span>
        </div>

        <div class="mg-segmented" role="tablist" aria-label="메모리 시각화 모드">
          <button
            type="button"
            role="tab"
            class="mg-seg-btn"
            data-testid="mg-tab-categories"
            aria-selected=${tab === 'categories'}
            onClick=${() => selectTab('categories')}
          >
            ${props.primaryLayout.mode === 'world' ? '종합 · 충돌 그래프' : '카테고리 · 유도'}
            <span class="mg-seg-count">${props.primaryLayout.stats.nodes}</span>
          </button>
          ${hasMergeTab && html`
            <button
              type="button"
              role="tab"
              class="mg-seg-btn"
              data-testid="mg-tab-merge"
              aria-selected=${tab === 'merge'}
              onClick=${() => selectTab('merge')}
            >
              병합 · 변천
              <span class="mg-seg-count">${props.mergeLayout!.stats.edges}</span>
            </button>
          `}
          <button
            type="button"
            role="tab"
            class="mg-seg-btn"
            data-testid="mg-tab-mermaid"
            aria-selected=${tab === 'mermaid'}
            onClick=${() => selectTab('mermaid')}
          >
            Pele / Mermaid
          </button>
          <button
            type="button"
            role="tab"
            class="mg-seg-btn"
            data-testid="mg-tab-tree"
            aria-selected=${tab === 'tree'}
            onClick=${() => selectTab('tree')}
          >
            포메이션 트리
          </button>
        </div>
      </header>

      ${showBrushBanner && props.brushRange && html`
        <div class="mg-brush-banner" data-testid="mg-brush-banner" role="status">
          <span>차트 시간 범위 필터 적용 중: <strong class="mono">${formatBrushRangeLabel(props.brushRange)}</strong></span>
          ${props.onClearBrush && html`
            <button type="button" class="mg-zoom-btn" onClick=${props.onClearBrush}>필터 해제</button>
          `}
        </div>
      `}

      ${activeGraphLayout.notes.map((note, idx) => html`
        <div key=${idx} class="mg-note-banner" role="note">${note}</div>
      `)}

      ${(tab === 'categories' || tab === 'merge') && html`
        <div class="mg-controls-row">
          <div class="mg-cat-chips" role="group" aria-label="카테고리 필터">
            ${props.availableCategories && props.availableCategories.length > 0 && props.onCategoryFilterChange && tab === 'categories' && html`
              <button
                type="button"
                class="mg-cat-chip"
                aria-pressed=${!props.activeCategoryFilter}
                onClick=${() => props.onCategoryFilterChange?.(null)}
              >
                전체 <span class="mg-seg-count">${props.primaryLayout.stats.nodes}</span>
              </button>
              ${props.availableCategories.map((c) => html`
                <button
                  key=${c.category}
                  type="button"
                  class=${`mg-cat-chip ${c.pendingMolt ? 'mg-cat-chip--molt' : ''}`}
                  aria-pressed=${props.activeCategoryFilter === c.category}
                  onClick=${() => props.onCategoryFilterChange?.(props.activeCategoryFilter === c.category ? null : c.category)}
                >
                  <span>${c.category}</span>
                  <span class="mg-seg-count">${c.count}${c.pendingMolt ? ' ⚠' : ''}</span>
                </button>
              `)}
            `}
          </div>

          <div class="mg-zoom-bar" role="group" aria-label="그래프 탐색 및 확대/축소">
            <div class="mg-node-search">
              <input
                type="search"
                class="mg-search-input"
                data-testid="mg-node-search"
                placeholder="노드 찾기…"
                aria-label="그래프 노드 찾기"
                value=${nodeQuery}
                onInput=${(e: Event) => {
                  const val = (e.currentTarget as HTMLInputElement).value
                  setNodeQuery(val)
                  setMatchCursor(null)
                }}
                onKeyDown=${(e: KeyboardEvent) => {
                  if (e.isComposing || e.keyCode === 229) return
                  if (e.key === 'Enter' && searchMatches.length > 0) {
                    e.preventDefault()
                    stepSearchMatch(e.shiftKey ? -1 : 1)
                  } else if (e.key === 'Escape' && nodeQuery) {
                    e.preventDefault()
                    setNodeQuery('')
                    setMatchCursor(null)
                  }
                }}
              />
              ${nodeQuery.trim() !== '' && html`
                <span class="mg-seg-count" data-testid="mg-search-count">
                  ${searchMatches.length > 0
                    ? (matchCursor === null ? `${searchMatches.length}건` : `${Math.min(matchCursor + 1, searchMatches.length)}/${searchMatches.length}`)
                    : '0'}
                </span>
                ${searchMatches.length > 0 && html`
                  <button type="button" class="mg-zoom-btn" aria-label="이전 일치 노드" onClick=${() => stepSearchMatch(-1)}>‹</button>
                  <button type="button" class="mg-zoom-btn" aria-label="다음 일치 노드" onClick=${() => stepSearchMatch(1)}>›</button>
                `}
              `}
            </div>
            <button type="button" class="mg-zoom-btn" aria-label="축소" onClick=${() => applyZoomImmediate(zoomRef.current - ZOOM_STEP)}>−</button>
            <span class="mg-seg-count">${Math.round(zoom * 100)}%</span>
            <button type="button" class="mg-zoom-btn" aria-label="확대" onClick=${() => applyZoomImmediate(zoomRef.current + ZOOM_STEP)}>+</button>
            <button type="button" class="mg-zoom-btn" onClick=${() => fitToView(activeGraphLayout)}>맞춤</button>
          </div>
        </div>

        ${activeGraphLayout.nodes.length === 0
          ? html`<div class="mg-empty" role="status">현재 조건에 해당하는 메모리 노드나 병합 이벤트가 없습니다.</div>`
          : html`
              <div
                ref=${stageWrapRef}
                class="mg-stage-wrap"
                role="region"
                tabIndex=${0}
                aria-label="메모리 그래프 캔버스 — 스와이프로 이동, 핀치 또는 ⌘+휠로 확대/축소"
                onKeyDown=${handleStageKeyDown}
              >
                <svg
                  ref=${stageSvgRef}
                  class=${`mg-stage-svg ${panning ? 'is-panning' : ''}`}
                  viewBox=${`0 0 ${STAGE_VIEW_W} ${STAGE_VIEW_H}`}
                  data-testid="mg-svg-canvas"
                  onPointerDown=${handlePointerDown}
                  onPointerMove=${handlePointerMove}
                  onPointerUp=${handlePointerUp}
                  onPointerCancel=${handlePointerUp}
                >
                  <defs>
                    ${(['ok', 'info', 'warn', 'err', 'brass', 'stalled'] as const).map((tone) => html`
                      <marker
                        key=${tone}
                        id=${`mg-arrow-${prefix}-${tone}`}
                        markerWidth="8"
                        markerHeight="8"
                        refX="7"
                        refY="4"
                        orient="auto"
                        class=${`mg-edge--${tone}`}
                      >
                        <path d="M 0 1 L 7 4 L 0 7 z" fill="currentColor" />
                      </marker>
                    `)}
                  </defs>

                  <g transform=${`translate(${pan.x}, ${pan.y}) scale(${zoom})`}>
                    ${activeGraphLayout.clusters.map((cluster) => html`
                      <g key=${cluster.id} data-testid="mg-cluster">
                        <rect
                          x=${cluster.x}
                          y=${cluster.y}
                          width=${cluster.w}
                          height=${cluster.h}
                          rx="10"
                          class=${`mg-cluster-box mg-cluster-box--${cluster.tone}`}
                        />
                        <text x=${cluster.x + 14} y=${cluster.y + 22} class="mg-cluster-title">${cluster.label}</text>
                        <text x=${cluster.x + cluster.w - 14} y=${cluster.y + 22} text-anchor="end" class="mg-cluster-sub">${cluster.subtitle}</text>
                      </g>
                    `)}

                    ${activeGraphLayout.edges.map((edge) => {
                      const isActive = selectedNode !== null && (edge.fromId === selectedNode.id || edge.toId === selectedNode.id)
                      const isDimmed = selectedNode !== null && !isActive
                      return html`
                        <g key=${edge.id} data-testid="mg-edge">
                          <path
                            d=${edge.pathD}
                            class=${`mg-edge-path mg-edge--${edge.tone} ${isActive ? 'is-active' : ''} ${isDimmed ? 'is-dimmed' : ''}`}
                            stroke-dasharray=${edge.dashed ? '6 4' : undefined}
                            marker-end=${`url(#mg-arrow-${prefix}-${edge.tone})`}
                          />
                          ${edge.label && html`
                            <g transform=${`translate(${edge.labelX}, ${edge.labelY})`} opacity=${isDimmed ? 0.25 : 1}>
                              <rect x="-42" y="-10" width="84" height="18" rx="9" class="mg-edge-pill-bg" />
                              <text x="0" y="3" text-anchor="middle" class="mg-edge-pill-text">
                                ${edge.label.length > 14 ? `${edge.label.slice(0, 13)}…` : edge.label}
                              </text>
                            </g>
                          `}
                        </g>
                      `
                    })}

                    ${activeGraphLayout.nodes.map((node) => {
                      const isSelected = selectedNode?.id === node.id
                      const isSearchMatch = searchMatchIds !== null && searchMatchIds.has(node.id)
                      const isDimmed = (connectedIds !== null && !connectedIds.has(node.id))
                        || (nodeQuery.trim() !== '' && searchMatchIds !== null && !isSearchMatch)
                      const [titleLine1, titleLine2] = splitNodeTitleLines(node.fullClaim, 34)
                      const heatLabel = node.retrievedCount !== null && node.retrievedCount > 0 ? `×${node.retrievedCount}` : null
                      return html`
                        <g
                          key=${node.id}
                          data-mg-node="true"
                          data-testid="mg-node"
                          role="button"
                          tabindex="0"
                          aria-label=${`${node.tag} ${node.category}: ${node.title}`}
                          aria-pressed=${isSelected}
                          class=${`mg-node ${isSelected ? 'is-selected' : ''} ${isSearchMatch ? 'is-matched' : ''} ${isDimmed ? 'is-dimmed' : ''}`}
                          transform=${`translate(${node.x}, ${node.y})`}
                          onClick=${() => setSelectedNodeId((cur) => cur === node.id ? null : node.id)}
                          onKeyDown=${(ev: KeyboardEvent) => {
                            if (ev.key === 'Enter' || ev.key === ' ') {
                              ev.preventDefault()
                              setSelectedNodeId((cur) => cur === node.id ? null : node.id)
                            }
                          }}
                        >
                          <rect x="0" y="0" width=${node.w} height=${node.h} rx="8" class="mg-node-rect" />
                          <rect x="0" y="0" width="5" height=${node.h} rx="2" class=${`mg-node-accent--${node.tone}`} />
                          <text x="14" y="20" class="mg-node-tag">${node.tag} · ${node.category}</text>
                          <text x=${node.w - 10} y="20" text-anchor="end" class="mg-node-badge">${node.badge}</text>
                          <text x="14" y="44" class="mg-node-title">${titleLine1}</text>
                          <text x="14" y="62" class="mg-node-title">${titleLine2}</text>
                          <text x="14" y="80" class="mg-node-sub">${node.subtitle}</text>
                          ${heatLabel && html`
                            <text x=${node.w - 10} y="80" text-anchor="end" class="mg-node-heat">${heatLabel}</text>
                          `}
                        </g>
                      `
                    })}
                  </g>
                </svg>

                <span class="mg-gesture-hint" aria-hidden="true">스와이프 이동 · 핀치/⌘ 확대</span>

                <svg
                  class="mg-minimap"
                  viewBox=${`0 0 ${activeGraphLayout.width} ${activeGraphLayout.height}`}
                  data-testid="mg-minimap"
                  aria-label="그래프 미니맵"
                  onClick=${handleMinimapClick}
                  onPointerDown=${(e: PointerEvent) => {
                    if (e.button !== 0) return
                    minimapDraggingRef.current = true
                    minimapDraggedRef.current = true
                    const svg = e.currentTarget as SVGSVGElement
                    try { svg.setPointerCapture(e.pointerId) } catch { /* ignore */ }
                    scrubMinimap(svg, e.clientX, e.clientY)
                  }}
                  onPointerMove=${(e: PointerEvent) => {
                    if (!minimapDraggingRef.current) return
                    scrubMinimap(e.currentTarget as SVGSVGElement, e.clientX, e.clientY)
                  }}
                  onPointerUp=${endMinimapDrag}
                  onPointerCancel=${endMinimapDrag}
                >
                  ${activeGraphLayout.clusters.map((c) => html`
                    <rect key=${c.id} x=${c.x} y=${c.y} width=${c.w} height=${c.h} rx="6" class="mg-minimap-cluster" />
                  `)}
                  ${activeGraphLayout.nodes.map((n) => html`
                    <rect
                      key=${n.id}
                      x=${n.x}
                      y=${n.y}
                      width=${n.w}
                      height=${n.h}
                      rx="4"
                      class=${n.id === selectedNode?.id ? 'mg-minimap-node--selected' : 'mg-minimap-node'}
                    />
                  `)}
                  <rect
                    x=${viewportBox.x}
                    y=${viewportBox.y}
                    width=${viewportBox.w}
                    height=${viewportBox.h}
                    class="mg-minimap-viewport"
                  />
                </svg>
              </div>

              <div class="mg-legend">
                <span class="mg-legend-item"><i class="mg-dot mg-dot--ok" /> 정본 · 관측</span>
                <span class="mg-legend-item"><i class="mg-dot mg-dot--info" /> 유도 · 구체화</span>
                <span class="mg-legend-item"><i class="mg-dot mg-dot--brass" /> 병합 · 흡수 · 종합</span>
                <span class="mg-legend-item"><i class="mg-dot mg-dot--warn" /> 정리 대기 · 관계 미확인</span>
                <span class="mg-legend-item"><i class="mg-dot mg-dot--err" /> 충돌 · 철회 · 근거 상실</span>
              </div>
            `}
      `}

      ${tab === 'mermaid' && html`
        <${PeleMermaidPane}
          source=${mermaidSource}
          filename=${`masc-memory-${activeGraphLayout.mode}.svg`}
        />
      `}

      ${tab === 'tree' && html`
        <${FormationTreePane}
          layout=${activeGraphLayout}
          selectedId=${selectedNodeId}
          onSelectNode=${(nid: string) => setSelectedNodeId(nid)}
        />
      `}

      ${selectedNode && html`
        <aside class="mg-inspector" data-testid="mg-inspector" aria-label="선택한 메모리 노드 상세">
          <div class="mg-inspector-head">
            <div class="mg-inspector-meta">
              <strong class="mono">${selectedNode.tag}</strong>
              <span class="kn-badge">${selectedNode.category}</span>
              <span class="kn-badge">${selectedNode.badge}</span>
              <span class="mono">${selectedNode.rawId}</span>
              ${selectedNode.revision !== null && html`<span class="mono">r${selectedNode.revision}</span>`}
              ${selectedNode.hasSourceBound && html`<span class="kn-badge kn-badge--ok">Source-Bound</span>`}
            </div>
            <div class="mg-zoom-bar">
              ${props.onSelectForRetract && selectedNode.kind === 'fact' && selectedNode.status !== 'consumed' && html`
                <button
                  type="button"
                  class="mg-link-btn"
                  onClick=${() => props.onSelectForRetract?.(selectedNode.rawId)}
                >
                  철회 대상 선택
                </button>
              `}
              <button type="button" class="mg-zoom-btn" onClick=${() => setSelectedNodeId(null)}>닫기</button>
            </div>
          </div>

          <p class="mg-inspector-claim">${selectedNode.fullClaim}</p>

          ${selectedNode.keepers.length > 0 && html`
            <div class="mg-cat-chips">
              ${selectedNode.keepers.map((k) => html`<${KeeperBadge} key=${k} id=${k} size="sm" />`)}
            </div>
          `}

          ${(relatedEdges.incoming.length > 0 || relatedEdges.outgoing.length > 0) && html`
            <div class="mg-inspector-links">
              ${relatedEdges.incoming.map((e) => {
                const src = nodeById.get(e.fromId)
                return html`
                  <button key=${e.id} type="button" class="mg-link-btn" onClick=${() => src && setSelectedNodeId(src.id)}>
                    ← ${e.label || e.kind}: ${src ? `${src.tag} (${shortMemoryId(src.rawId)})` : e.fromId}
                  </button>
                `
              })}
              ${relatedEdges.outgoing.map((e) => {
                const dst = nodeById.get(e.toId)
                return html`
                  <button key=${e.id} type="button" class="mg-link-btn" onClick=${() => dst && setSelectedNodeId(dst.id)}>
                    → ${e.label || e.kind}: ${dst ? `${dst.tag} (${shortMemoryId(dst.rawId)})` : e.toId}
                  </button>
                `
              })}
            </div>
          `}
        </aside>
      `}
    </section>
  `
}
