/**
 * Reusable interactive Multi-Node Memory Graph View for both Keeper Memory OS
 * and World Memory MVCC (`MemoryGraphView`).
 *
 * Modes:
 * - Interactive SVG Category/Derivation or World Relation Graph (pan/zoom + minimap + inspector)
 * - Interactive SVG Merge & Consolidation Process Pipeline (Keeper mode, chart-brushing aware)
 * - Pele / Mermaid lazy SVG renderer (reusing theme token injection + SVG download + source)
 * - Accessible collapsible Formation Tree with scroll-shadows and KeeperBadge attribution
 */

import './memory-graph-view.css'
import './memory-atlas.css'
import { html } from '../../lib/html'
import { useManualTabs, useToggleToolbar } from '../../components/primitives/use-manual-tabs'
import {
  type ReactNode,
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
  type PointerEvent as ReactPointerEvent,
  type FocusEvent as ReactFocusEvent,
  type SyntheticEvent,
  type MouseEvent as ReactMouseEvent,
} from 'react'
import { injectPeleThemeIntoSvg, isValidSvgDocument, resolvePeleThemeVars } from '../../components/common/rich-code-preview'
import { KeeperBadge } from '../../components/keeper-badge'
import { formatBrushRangeLabel, type UPlotBrushRange } from '../../components/primitives/uplot-chart'
import { layoutMemoryDependencies } from './memory-dependency-layout'
import { buildAtlasTerritoryShapes } from './memory-atlas-contours'
import { AtlasIndex } from './memory-atlas-index'
import { ATLAS_EDGE_LABEL_BASELINE, planAtlasEdgeLabels } from './memory-atlas-edge-labels'
import {
  AtlasTerritory,
  atlasOverviewPaths,
  atlasTerritoryLabelFits,
  projectAtlasX,
  singleTerritoryOverview,
  viewportWithinTerritory,
} from './memory-atlas-overview'
import { prepareMemoryGraph } from './memory-graph-scene'
import { rememberWorldMemoryBundles } from './world-memory-bundles'
import {
  hydrateWorldAtlasLayout, isWorldAtlasPacket, packWorldAtlasRequest, unpackWorldAtlasBundles, type WorldAtlasPacket,
} from './world-memory-atlas-packet'
import { GraphPageControls, MemoryRelationshipFlow, OffscreenMemoryRelations, type ReplacementRecords } from './memory-graph-relations'
import type { WorldMemoryScope } from './world-memory-scope'
import {
  boardMemorySourceHref,
  generateMemoryMermaid,
  shortMemoryId,
  toneForCategory,
  type GraphBounds,
  type GraphClusterBox,
  type GraphEdge,
  type GraphEdgePath,
  type GraphNode,
  type GraphNodeBox,
  type MemoryGraphLayout,
  type WorldMemoryTopology,
  type WorldRelationSnapshot,
} from './memory-graph-model'
import { isImeComposing } from '../../lib/keyboard'

export type MemoryGraphTab = 'chronology' | 'browse' | 'matrix' | 'categories' | 'merge' | 'mermaid' | 'tree'

export interface MemoryGraphFocusRequest {
  /** A null target opens the relationship map without selecting a claim. */
  readonly rawId: string | null
  readonly seq: number
  readonly destination?: 'replacement' | 'preserve'
}

export interface MemoryGraphViewProps {
  /** Primary graph layout: Keeper Category/Derivation graph OR World Relation graph */
  readonly primaryLayout: MemoryGraphLayout | WorldMemoryTopology
  /** Optional Keeper Merge & Consolidation Pipeline layout (shown as dedicated tab when supplied) */
  readonly mergeLayout?: MemoryGraphLayout | null
  readonly defaultTab?: MemoryGraphTab
  readonly activeCategoryFilter?: string | null
  readonly primarySearchQuery?: string
  readonly onCategoryFilterChange?: (category: string | null) => void
  readonly availableCategories?: readonly { readonly category: string; readonly count: number; readonly pendingMolt?: boolean }[]
  readonly focusRequest?: MemoryGraphFocusRequest | null
  readonly highlightedClaimIds?: ReadonlySet<string>
  readonly worldParticipants?: ReadonlyMap<string, ReadonlySet<string>>
  readonly worldScope?: WorldMemoryScope
  readonly scopeControls?: () => ReactNode
  readonly chronologyPane?: ReactNode
  /** Optional first stage of idle preparation for the World snapshot. */
  readonly prewarmWorldBundles?: () => void
  readonly worldAtlasSnapshot?: WorldRelationSnapshot | null
  readonly overviewSubtitle?: string
  readonly chronologyRequest?: number
  readonly focusChronologyRecord?: () => void
  readonly onSelectView?: () => void
  readonly categoryPane?: ReactNode
  readonly matrixPane?: () => ReactNode
  readonly worldSelection?: {
    readonly claimId: string | null
    readonly onChange: (claimId: string | null) => void
    readonly onReveal: (claimId: string) => void
    readonly onCopyClaim?: (claimId: string) => void
    readonly inspectorDates?: ReactNode
    readonly replacement?: ReplacementRecords
    readonly replacementRoute?: {
      readonly content: ReactNode
      readonly focus: () => void
    }
    readonly context?: {
      readonly content: ReactNode
      readonly onClear: () => void
    }
    readonly replyContext?: {
      readonly claimId: string
      readonly renderRail: (onDismiss: () => void) => ReactNode
      readonly version?: number
      readonly reveal: () => void
    }
  }
  readonly pinnedClaimIds?: ReadonlySet<string>
  readonly onTogglePinnedClaim?: (id: string) => void
  readonly onSelectForRetract?: (memoryId: string) => void
  readonly brushRange?: UPlotBrushRange | null
  /** Declares which graph source(s) are genuinely filtered by `brushRange`. Omit when neither layout is time-filtered. */
  readonly brushAppliesTo?: 'primary' | 'merge' | 'both'
  readonly onClearBrush?: () => void
  readonly testIdPrefix?: string
}

const ATLAS_REPLACEMENT_DATE = new Intl.DateTimeFormat('ko-KR', { month: 'short', day: 'numeric' })
const ATLAS_REPLACEMENT_DASH = '9 3 2 3'
const MIN_ZOOM = 0.45
const MAX_ZOOM = 2.0
const ZOOM_STEP = 0.2
const KEYBOARD_PAN_STEP = 48
const STAGE_VIEW_W = 920
const STAGE_VIEW_H = 460
const READABLE_ZOOM = 0.85
const CANVAS_OVERSCAN = 80
const ATLAS_DETAIL_ZOOM = 0.8
const ATLAS_COMPACT_WIDTH = 650
const ATLAS_LABEL_MIN_ZOOM = 0.24
const NO_NODES: ReadonlyMap<string, GraphNodeBox> = new Map()
const NO_EDGES: readonly GraphEdgePath[] = []
const NO_VISIBLE_SCENE = { clusters: [], nodes: [], edges: [] }

interface Pan { readonly x: number; readonly y: number }

interface Camera { readonly zoom: number; readonly pan: Pan }

type AtlasCameraTarget =
  | { readonly kind: 'fit' }
  | { readonly kind: 'territory'; readonly id: string }
  | { readonly kind: 'memory'; readonly id: string; readonly scale: number }

interface PinchMeasurement { readonly midpoint: Pan; readonly distance: number }

interface AtlasPinch {
  readonly ids: readonly [number, number]
  readonly left: number
  readonly top: number
  readonly scaleX: number
  readonly scaleY: number
  origin: (PinchMeasurement & Camera) | null
}

interface MapFrame {
  readonly layout: MemoryGraphLayout
  readonly viewport: { readonly w: number; readonly h: number }
  readonly selected: string | null
  readonly visible: boolean
  readonly scope: object
  readonly compact: boolean
}

function boxCenter({ x, y, w, h }: { x: number; y: number; w: number; h: number }): Pan {
  return { x: x + w / 2, y: y + h / 2 }
}

function boxIntersectsViewport({ x, y, w, h }: Pick<GraphNodeBox, 'x' | 'y' | 'w' | 'h'>, bounds: GraphBounds): boolean {
  return x < bounds.right && x + w > bounds.left && y < bounds.bottom && y + h > bounds.top
}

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

function relationLabel(edge: GraphEdge): string {
  if (edge.label) return edge.label
  switch (edge.kind) {
    case 'activity_in': return '이벤트 입력'
    case 'activity_out': return '이벤트 결과'
    case 'activity_conflict': return '철회·제거 기록'
    case 'activity_unconfirmed': return '관계 미확인'
    default: return edge.kind
  }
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
    <div ref=${hostRef} className="mg-mermaid-panel" data-testid="mg-mermaid-pane">
      <div className="mg-controls-row">
        <span className="mg-subtitle">방향키·스와이프로 이동 · 핀치/⌘ 확대</span>
        <div className="mg-zoom-bar">
          <button
            type="button"
            className="mg-zoom-btn"
            aria-label="다이어그램 축소"
            onClick=${() => applyTransform(clamp(Number((zoomRef.current - ZOOM_STEP).toFixed(2)), MIN_ZOOM, 3.0), panRef.current)}
          >−</button>
          <span className="mg-seg-count">${Math.round(zoom * 100)}%</span>
          <button
            type="button"
            className="mg-zoom-btn"
            aria-label="다이어그램 확대"
            onClick=${() => applyTransform(clamp(Number((zoomRef.current + ZOOM_STEP).toFixed(2)), MIN_ZOOM, 3.0), panRef.current)}
          >+</button>
          <button type="button" className="mg-zoom-btn" onClick=${() => applyTransform(1, { x: 0, y: 0 })}>맞춤</button>
          <button type="button" className="mg-zoom-btn" onClick=${() => void handleCopy()}>
            ${copied ? '복사됨' : 'Mermaid 복사'}
          </button>
          ${svgMarkup && html`
            <button type="button" className="mg-zoom-btn" onClick=${() => downloadSvg(svgMarkup, filename)}>
              SVG 저장
            </button>
          `}
        </div>
      </div>

      ${loading && html`<div className="mg-empty" role="status">Pele 다이어그램 렌더링 중…</div>`}
      ${!loading && error && html`
        <div className="ap-error" role="alert" data-testid="mg-mermaid-error">
          다이어그램 렌더링 오류: ${error}
        </div>
      `}
      ${!loading && !error && dataUri && html`
        <div
          ref=${stageRef}
          className=${`mg-mermaid-stage ${dragging ? 'is-panning' : ''}`}
          role="region"
          tabIndex=${0}
          aria-label="Mermaid 다이어그램"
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
            className="mg-mermaid-transform"
            style=${{ transform: `translate3d(${pan.x}px, ${pan.y}px, 0) scale(${zoom})` }}
          >
            <img ref=${imgRef} className="mg-mermaid-img" src=${dataUri} alt="Memory Mermaid Diagram" draggable=${false} />
          </div>
        </div>
      `}

      <details className="ap-disclosure">
        <summary className="ap-disclosure-trigger">Mermaid 원본 코드 보기</summary>
        <div className="ap-disclosure-body">
          <pre className="mg-mermaid-src"><code>${source}</code></pre>
        </div>
      </details>
    </div>
  `
}

const TREE_NODES_PER_PAGE = 24
const TREE_RELATIONS_PER_PAGE = 12
function FormationTreeRelations({ node, edges, nodeById, onFocusedPagerRemoved }: {
  readonly node: GraphNode
  readonly edges: readonly GraphEdge[]
  readonly nodeById: ReadonlyMap<string, GraphNode>
  readonly onFocusedPagerRemoved: (nodeId: string) => void
}) {
  const [requestedPage, setPage] = useState(0)
  const pagerHostRef = useRef<HTMLDivElement>(null)
  useLayoutEffect(() => {
    const pagerHost = pagerHostRef.current
    return () => {
      if (pagerHost?.contains(pagerHost.ownerDocument.activeElement)) {
        onFocusedPagerRemoved(node.id)
      }
    }
  }, [node.id, onFocusedPagerRemoved])
  const page = Math.min(requestedPage, Math.ceil(edges.length / TREE_RELATIONS_PER_PAGE) - 1)
  const start = page * TREE_RELATIONS_PER_PAGE
  return html`
    ${edges.slice(start, start + TREE_RELATIONS_PER_PAGE).map((edge) => {
      const target = nodeById.get(edge.toId)
      const prefix = edge.dashed ? '└┄▶' : edge.kind === 'merges' ? '└─⊕' : '└─▶'
      return html`
        <div key=${edge.id} className=${`mg-tree-edge ${edge.tone === 'err' ? 'mg-tree-edge--err' : ''}`}>
          ${prefix} ${edge.label || edge.kind} → ${target ? `${target.tag} (${shortMemoryId(target.rawId)})` : edge.toId}
        </div>
      `
    })}
    <div ref=${pagerHostRef} style=${{ display: 'contents' }}>
      <${GraphPageControls} label=${`기억 ${node.rawId}의 관계 페이지`} count=${edges.length}
        page=${page} pageSize=${TREE_RELATIONS_PER_PAGE} onPage=${setPage} />
    </div>
  `
}

function FormationTreePane({
  layout,
  scope,
  selectedId,
  highlightedClaimIds,
  onSelectNode,
}: {
  readonly layout: MemoryGraphLayout | WorldMemoryTopology
  readonly scope: object
  readonly selectedId: string | null
  readonly highlightedClaimIds?: ReadonlySet<string>
  readonly onSelectNode: (nodeId: string) => void
}) {
  const nodeById = useMemo(() => new Map(layout.nodes.map((n) => [n.id, n])), [layout.nodes])
  const outgoing = useMemo(() => {
    const map = new Map<string, GraphEdge[]>()
    for (const edge of layout.edges) {
      const edges = map.get(edge.fromId)
      if (edges) edges.push(edge)
      else map.set(edge.fromId, [edge])
    }
    return map
  }, [layout.edges])
  const { rows, rowById } = useMemo(() => {
    const rows: { cluster: GraphClusterBox; node: GraphNode }[] = []
    const rowById = new Map<string, number>()
    for (const cluster of layout.clusters) {
      for (const id of cluster.nodeIds) {
        const node = nodeById.get(id)
        if (!node) continue
        rowById.set(id, rows.length)
        rows.push({ cluster, node })
      }
    }
    return { rows, rowById }
  }, [layout.clusters, nodeById])
  const selectedRow = selectedId === null ? undefined : rowById.get(selectedId)
  const selectedPage = selectedRow === undefined ? 0 : Math.floor(selectedRow / TREE_NODES_PER_PAGE)
  const [pageRequest, setPageRequest] = useState<{ scope: object; selectedId: string | null; page: number } | null>(null)
  const activeRequest = pageRequest?.scope === scope && pageRequest.selectedId === selectedId ? pageRequest : null
  const lastPage = Math.max(0, Math.ceil(rows.length / TREE_NODES_PER_PAGE) - 1)
  const page = Math.min(lastPage, activeRequest?.page ?? selectedPage)
  const start = page * TREE_NODES_PER_PAGE
  const groups = new Map<GraphClusterBox, GraphNode[]>()
  for (const { cluster, node } of rows.slice(start, start + TREE_NODES_PER_PAGE)) {
    const nodes = groups.get(cluster)
    if (nodes) nodes.push(node)
    else groups.set(cluster, [node])
  }
  const panelRef = useRef<HTMLDivElement>(null)
  const selectedRef = useRef<HTMLLIElement>(null)
  const removedPagerNode = useRef<string | null>(null)
  const rememberRemovedPager = useCallback((nodeId: string) => {
    removedPagerNode.current = nodeId
  }, [])

  useLayoutEffect(() => {
    if (pageRequest !== activeRequest) setPageRequest(null)
    else if (activeRequest && activeRequest.page !== page) setPageRequest({ ...activeRequest, page })
  }, [activeRequest, page, pageRequest])

  useLayoutEffect(() => {
    if (panelRef.current) panelRef.current.scrollTop = 0
  }, [page, scope])

  useLayoutEffect(() => {
    const panel = panelRef.current
    const selected = selectedRef.current
    if (!panel || !selected) return
    const details = selected.closest('details')
    if (details) details.open = true
    const bounds = panel.getBoundingClientRect()
    const row = selected.getBoundingClientRect()
    if (row.top < bounds.top || row.bottom > bounds.bottom) {
      panel.scrollTop += row.top - bounds.top
    }
  }, [selectedId, selectedRow, page, scope])

  useLayoutEffect(() => {
    const nodeId = removedPagerNode.current
    removedPagerNode.current = null
    const panel = panelRef.current
    if (!nodeId || !panel || panel.ownerDocument.activeElement !== panel.ownerDocument.body) return
    // A regrouped row is recreated under a different category.
    const row = [...panel.querySelectorAll<HTMLLIElement>('[data-tree-node-id]')]
      .find((item) => item.dataset.treeNodeId === nodeId)
    row?.querySelector<HTMLButtonElement>('.mg-tree-item-head > button')?.focus({ preventScroll: true })
  })

  if (rows.length === 0) {
    return html`<div className="mg-empty" role="status">표시할 포메이션 트리 항목이 없습니다.</div>`
  }

  return html`
    <div>
      <${GraphPageControls} label="포메이션 트리 페이지" count=${rows.length}
        page=${page} pageSize=${TREE_NODES_PER_PAGE}
        onPage=${(page: number) => setPageRequest({ scope, selectedId, page })} />
      <div ref=${panelRef} className="mg-tree-panel" data-testid="mg-tree-pane" role="region" aria-label="Memory Formation Tree">
        ${[...groups].map(([cluster, nodes]) => html`
          <details key=${cluster.id} className="mg-tree-cluster" open=${true}>
            <summary className="mg-tree-summary">
              <span>${cluster.label}</span>
              <span className="mg-seg-count">${cluster.subtitle}</span>
            </summary>
            <ul className="mg-tree-list">
              ${nodes.map((node) => {
                const selected = selectedId === node.id
                const edges = outgoing.get(node.id)
                return html`
                  <li key=${node.id} ref=${selected ? selectedRef : undefined} className="mg-tree-item" data-tree-node-id=${node.id}>
                    <div className="mg-tree-item-head">
                      <div className="mg-cat-chips">
                        <span className="mono">${node.tag}</span>
                        <span className="kn-badge">${node.badge}</span>
                        ${highlightedClaimIds && html`
                          <span className="kn-badge">${highlightedClaimIds.has(node.rawId) ? '직접 일치' : '연결된 기억'}</span>
                        `}
                        ${node.hasSourceBound && html`<span className="kn-badge kn-badge--ok">Source-Bound</span>`}
                        ${layout.mode === 'world' && node.keepers.slice(0, 3).map((k) => html`
                          <${KeeperBadge} key=${k} id=${k} size="sm" />
                        `)}
                      </div>
                      <button type="button" className="mg-link-btn"
                        aria-pressed=${selected} onClick=${() => onSelectNode(node.id)}>
                        ${selected ? '선택됨' : '상세'}
                      </button>
                    </div>
                    <p className="mg-inspector-claim">${node.fullClaim}</p>
                    ${edges && html`<${FormationTreeRelations} node=${node} edges=${edges} nodeById=${nodeById}
                      onFocusedPagerRemoved=${rememberRemovedPager} />`}
                  </li>
                `
              })}
            </ul>
          </details>
        `)}
      </div>
    </div>
  `
}

function MemoryEvidence({ node }: {
  readonly node: GraphNodeBox
}) {
  const evidence = node.evidence
  if (!evidence) return null

  let sources
  if (evidence.kind === 'keeper') {
    const { basis } = evidence
    switch (basis.kind) {
      case 'observed_board': {
        sources = html`<a href=${boardMemorySourceHref(basis)}>${basis.commentId ? 'Board 댓글 열기' : 'Board 게시물 열기'}</a>`
        break
      }
      case 'derived':
        sources = basis.derivations.map((derivation) => html`
          <div key=${JSON.stringify([derivation.ruleId, ...derivation.premiseIds])}>
            ${derivation.ruleId && html`<strong>${derivation.ruleId}</strong>`}
            ${derivation.premiseIds.length > 0 && html`
              <ul>${derivation.premiseIds.map((id) => html`<li key=${id}><code>${id}</code></li>`)}</ul>
            `}
          </div>
        `)
        break
      case 'personal':
        sources = html`
          <div>${basis.scopeLabel}</div>
          ${basis.messageIds.length > 0 && html`
            <ul>${basis.messageIds.map((id) => html`<li key=${id}><code>${id}</code></li>`)}</ul>
          `}
        `
        break
      case 'observed':
      case 'unknown':
        if (!evidence.origin) return null
        break
    }
  } else {
    const { provenance } = evidence
    const proposals = provenance.kind === 'proposed_by' ? [provenance] : provenance.proposals
    sources = proposals.map((proposal) => html`
      <div key=${proposal.keeperId}>
        <span>제안 · <${KeeperBadge} id=${proposal.keeperId} size="sm" /></span>
        ${proposal.sourceFactIds.length > 0 && html`
          <ul>${proposal.sourceFactIds.map((id) => html`<li key=${id}><code>${id}</code></li>`)}</ul>
        `}
      </div>
    `)
  }

  return html`
    <section className="mg-evidence" aria-label="원본 근거">
      <h4>원본 근거</h4>
      ${evidence.kind === 'keeper' && evidence.origin && html`<div>${evidence.origin}</div>`}
      ${sources}
    </section>
  `
}

export function MemoryGraphView(props: MemoryGraphViewProps) {
  const hasMergeTab = props.mergeLayout !== undefined && props.mergeLayout !== null
  const [requestedTab, setTab] = useState<MemoryGraphTab>(props.defaultTab ?? (props.chronologyPane ? 'chronology' : 'categories'))
  // Facts and journal rows refresh independently. Keep the visible graph,
  // selected tab and accessible panel name on the same available source.
  const missing = (requestedTab === 'merge' && !hasMergeTab)
    || (requestedTab === 'chronology' && !props.chronologyPane)
    || (requestedTab === 'browse' && !props.categoryPane)
    || (requestedTab === 'matrix' && !props.matrixPane)
  const tab = missing ? 'categories' : requestedTab
  const rendererBar = useToggleToolbar(tab === 'merge' ? 'categories' : tab)
  const viewTabs = useManualTabs(props.chronologyPane && (tab === 'mermaid' || tab === 'tree') ? 'categories' : tab)
  const [chronologyVisited, setChronologyVisited] = useState(tab === 'chronology')
  const chronologyTabRef = useRef<HTMLButtonElement>(null)
  const lastChronologyRequest = useRef(props.chronologyRequest)
  const pendingChronologyFocus = useRef<(() => void) | undefined>(undefined)
  useLayoutEffect(() => {
    const request = props.chronologyRequest
    if (request === undefined || request === lastChronologyRequest.current) return
    lastChronologyRequest.current = request
    setChronologyVisited(true)
    setTab('chronology')
    pendingChronologyFocus.current = props.focusChronologyRecord
    if (!pendingChronologyFocus.current) chronologyTabRef.current?.focus()
  }, [props.chronologyRequest, props.focusChronologyRecord])
  useLayoutEffect(() => {
    if (tab !== 'chronology') return
    pendingChronologyFocus.current?.()
    pendingChronologyFocus.current = undefined
  }, [tab, props.chronologyRequest])
  const [graphSource, setGraphSource] = useState<'categories' | 'merge'>(
    props.defaultTab === 'merge' && hasMergeTab ? 'merge' : 'categories',
  )
  useLayoutEffect(() => {
    if (missing) setTab('categories')
    if (missing || !hasMergeTab) setGraphSource('categories')
  }, [missing, hasMergeTab])
  const [localSelectedNodeId, setLocalSelectedNodeId] = useState<string | null>(null)
  const [nodeQuery, setNodeQuery] = useState('')
  const [matchCursor, setMatchCursor] = useState<number | null>(null)
  const [zoom, setZoom] = useState(1)
  const [pan, setPan] = useState<Pan>({ x: 0, y: 0 })
  const [viewport, setViewport] = useState({ w: STAGE_VIEW_W, h: STAGE_VIEW_H })
  const [compactAtlas, setCompactAtlas] = useState(() => typeof window !== 'undefined' && window.innerWidth < ATLAS_COMPACT_WIDTH)
  const [panning, setPanning] = useState(false)
  const [atlasSurface, setAtlasSurface] = useState<'auto' | 'index' | 'map'>('auto')
  const dragOrigin = useRef<{
    id: number
    x: number
    y: number
    pan: Pan
    moving: boolean
    scaleX: number
    scaleY: number
    lastX: number
    lastY: number
    lastT: number
    vx: number
    vy: number
  } | null>(null)
  const draggedAtlasPointer = useRef(false)
  const atlasTouchPoints = useMemo(() => new Map<number, Pan>(), [])
  const atlasPinch = useRef<AtlasPinch | null>(null)
  const minimapDraggingRef = useRef(false)
  const minimapDraggedRef = useRef(false)
  const dragFrame = useRef<number | null>(null)
  const dragCamera = useRef<Camera | null>(null)
  const territoryFocus = useRef<string | null>(null)
  const shellRef = useRef<HTMLElement | null>(null)
  const stageRef = useRef<HTMLDivElement>(null)
  const atlasTabRef = useRef<HTMLButtonElement>(null)
  const restoreEmptyMapFocus = useRef(false)
  const attachStage = useCallback((element: HTMLDivElement | null) => {
    const previous = stageRef.current
    stageRef.current = element
    if (!element && restoreEmptyMapFocus.current && previous?.contains(previous.ownerDocument.activeElement)) {
      atlasTabRef.current?.focus({ preventScroll: true })
    }
  }, [])
  const canvasRef = useRef<SVGSVGElement>(null)
  const zoomRef = useRef(zoom)
  zoomRef.current = zoom
  const panRef = useRef(pan)
  panRef.current = pan
  const inertiaRafRef = useRef<number | null>(null)
  const wheelRafRef = useRef<number | null>(null)
  const wheelIdleTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  const indexToggleRef = useRef<HTMLButtonElement>(null)
  const pendingAtlasFocus = useRef<'canvas' | 'search' | 'toggle' | null>(null)
  const pendingAtlasCamera = useRef<AtlasCameraTarget | null>(null)
  const inspectorRef = useRef<HTMLElement>(null)
  const claimRef = useRef<HTMLElement>(null)
  const focusInspectorRef = useRef(false)
  const overviewTab = tab === 'chronology' || tab === 'browse' || tab === 'matrix'
  const primaryMap = useMemo(() => {
    const { primaryLayout } = props
    let map: MemoryGraphLayout | undefined
    let captured: {
      readonly snapshot: WorldRelationSnapshot
      readonly packet: WorldAtlasPacket
      readonly hydration: ReturnType<typeof hydrateWorldAtlasLayout>
    } | undefined
    const advance = () => {
      if (!captured) return false
      try {
        const step = captured.hydration.next()
        if (!step.done) return true
        const bundles = unpackWorldAtlasBundles(captured.snapshot, captured.packet)
        rememberWorldMemoryBundles(primaryLayout, bundles)
        map = step.value
      } catch { /* The direct map remains available if the worker's packet cannot be joined. */ }
      captured = undefined
      return false
    }
    return {
      read: () => {
        while (advance()) { /* Finish work already performed in idle callbacks. */ }
        return map ??= layoutMemoryDependencies(primaryLayout, compactAtlas)
      },
      ready: () => map !== undefined,
      hasHydration: () => captured !== undefined,
      warm: (deadline: IdleDeadline, schedule: (callback: IdleRequestCallback) => void) => {
        while (captured && deadline.timeRemaining() > 0) advance()
        if (captured) return true
        if (map) {
          const prepared = prepareMemoryGraph(map)
          const warmViewport: IdleRequestCallback = (idle) => {
            const hasTime = () => idle.timeRemaining() > 0
            if (!hasTime() || prepared.spatialIndex.warmEndpoints(hasTime)) schedule(warmViewport)
          }
          schedule(warmViewport)
        }
        return false
      },
      accept: (snapshot: WorldRelationSnapshot, packet: unknown) => {
        if (map === undefined && isWorldAtlasPacket(packet, snapshot)) {
          captured = { snapshot, packet, hydration: hydrateWorldAtlasLayout(snapshot, primaryLayout, packet) }
          return true
        }
        return false
      },
    }
  }, [props.primaryLayout, compactAtlas])
  const { prewarmWorldBundles, worldAtlasSnapshot } = props
  const pendingAtlasWork = useRef<Worker | null>(null)
  const activeTab = useRef(tab)
  activeTab.current = tab
  useLayoutEffect(() => () => {
    pendingAtlasWork.current?.terminate()
    pendingAtlasWork.current = null
  }, [prewarmWorldBundles, primaryMap, worldAtlasSnapshot, tab])
  useLayoutEffect(() => {
    if (!prewarmWorldBundles || tab !== 'chronology' || primaryMap.ready() || pendingAtlasWork.current !== null
      || typeof window.requestIdleCallback !== 'function') return
    let idle: number | undefined
    const measuredCompactMode = () => {
      const width = shellRef.current?.clientWidth ?? 0
      return width > 0 ? width < ATLAS_COMPACT_WIDTH : null
    }
    const mayWarmLocally = () => activeTab.current === 'chronology' && measuredCompactMode() === compactAtlas
    const warmLocally = () => {
      prewarmWorldBundles()
      idle = window.requestIdleCallback(() => {
        if (!mayWarmLocally()) return
        const prepared = prepareMemoryGraph(primaryMap.read())
        idle = window.requestIdleCallback(() => {
          if (mayWarmLocally()) void prepared.spatialIndex
        })
      })
    }
    const scheduleOnChronology = (callback: IdleRequestCallback) => {
      idle = window.requestIdleCallback(deadline => {
        if (mayWarmLocally()) callback(deadline)
      })
    }
    const warmAtlas: IdleRequestCallback = (deadline) => {
      if (primaryMap.warm(deadline, scheduleOnChronology)) scheduleOnChronology(warmAtlas)
    }
    if (primaryMap.hasHydration()) {
      scheduleOnChronology(warmAtlas)
      return () => { if (idle !== undefined) window.cancelIdleCallback(idle) }
    }
    const frame = window.requestAnimationFrame(() => {
      idle = window.requestIdleCallback(() => {
        if (activeTab.current !== 'chronology' || pendingAtlasWork.current !== null) return
        if (!worldAtlasSnapshot || typeof Worker !== 'function') {
          warmLocally()
          return
        }
        // A split pane can be narrower than the window before a stage is mounted.
        if (measuredCompactMode() !== compactAtlas) return
        try {
          const worker = new Worker(new URL('./world-memory-atlas-worker.ts', import.meta.url), { type: 'module' })
          pendingAtlasWork.current = worker
          const settle = (result?: unknown) => {
            if (pendingAtlasWork.current !== worker) return
            pendingAtlasWork.current = null
            worker.terminate()
            if (activeTab.current === 'chronology' && result !== undefined
              && measuredCompactMode() === compactAtlas && primaryMap.accept(worldAtlasSnapshot, result)) {
              scheduleOnChronology(warmAtlas)
            }
          }
          worker.onmessage = ({ data }: MessageEvent<unknown>) => settle(data)
          worker.onerror = () => settle()
          worker.onmessageerror = () => settle()
          const request = packWorldAtlasRequest(worldAtlasSnapshot, compactAtlas)
          worker.postMessage(request, [request.relationInputs.buffer, request.sequences.buffer])
        } catch {
          pendingAtlasWork.current?.terminate()
          pendingAtlasWork.current = null
        }
      })
    })
    return () => {
      window.cancelAnimationFrame(frame)
      if (idle !== undefined) window.cancelIdleCallback(idle)
    }
  }, [prewarmWorldBundles, primaryMap, worldAtlasSnapshot, compactAtlas, tab])
  const lastHandledFocusSeqRef = useRef<number | null>(null)
  const lastMapFrame = useRef<MapFrame | null>(null)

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
    if (next !== 'chronology') {
      pendingAtlasWork.current?.terminate()
      pendingAtlasWork.current = null
    }
    setTab(next)
    if (next === 'chronology') setChronologyVisited(true)
    if (next === 'categories' || next === 'merge') {
      setGraphSource(next)
    }
  }
  const selectView = (next: MemoryGraphTab) => {
    props.onSelectView?.()
    selectTab(next)
  }

  const activeSource: 'primary' | 'merge' = graphSource === 'merge' && props.mergeLayout ? 'merge' : 'primary'
  const graphVisible = tab === 'categories' || tab === 'merge'
  const isDependencyMap = activeSource === 'primary'
  const activeSourceLayout = activeSource === 'merge' && props.mergeLayout
    ? props.mergeLayout
    : props.primaryLayout
  const activeMapLayout = overviewTab ? null : isDependencyMap ? primaryMap.read() : props.mergeLayout ?? null
  const activeGraphLayout = activeMapLayout ?? activeSourceLayout
  const preparedGraph = activeMapLayout ? prepareMemoryGraph(activeMapLayout) : null
  const isAtlas = activeGraphLayout.mode === 'world'
  const mapHasNodes = graphVisible && activeGraphLayout.nodes.length > 0
  restoreEmptyMapFocus.current = isAtlas && tab === 'categories' && !mapHasNodes
  const sharedClaimId = props.worldSelection?.claimId ?? null
  const selectionContext = props.worldSelection?.context
  const replyContext = props.worldSelection?.replyContext
  const replacementDate = props.worldSelection?.replacement?.dateFor
  const replacementRoute = tab === 'categories' ? props.worldSelection?.replacementRoute : undefined
  const hasReplacementRoute = replacementRoute !== undefined
  const lastReplacementFocus = useRef<HTMLElement | null>(null)
  useLayoutEffect(() => {
    const target = lastReplacementFocus.current
    if (hasReplacementRoute || !target || target.isConnected) return
    lastReplacementFocus.current = null
    if (tab === 'categories' && target.ownerDocument.activeElement === target.ownerDocument.body) {
      atlasTabRef.current?.focus({ preventScroll: true })
    }
  }, [hasReplacementRoute, tab])
  const focusSelectedView = () => shellRef.current?.querySelector<HTMLButtonElement>('.mg-header [role="tab"][aria-selected="true"]')
    ?.focus({ preventScroll: true })
  const selectedNodeId = props.worldSelection
    ? (sharedClaimId === null ? null : preparedGraph?.nodeIdsByRawId.get(sharedClaimId) ?? null)
    : localSelectedNodeId
  const selectNode = (node: GraphNodeBox | null) => {
    if (props.worldSelection) props.worldSelection.onChange(node?.rawId ?? null)
    else setLocalSelectedNodeId(node?.id ?? null)
  }

  const fitScale = graphVisible ? Math.min(1,
    Math.max(1, viewport.w - 24) / activeGraphLayout.width,
    Math.max(1, viewport.h - 24) / activeGraphLayout.height,
  ) : 1
  const needsReadableOverview = graphVisible && isAtlas && atlasSurface === 'auto'
    && (fitScale < ATLAS_LABEL_MIN_ZOOM
      || activeGraphLayout.clusters.some(cluster => !atlasTerritoryLabelFits(cluster, fitScale)))
  const showAtlasIndex = graphVisible && isAtlas
    && (atlasSurface === 'index' || (!props.chronologyPane && needsReadableOverview))
  const keepFocusedAtlasSurface = isAtlas && atlasSurface === 'auto'
    ? () => setAtlasSurface(showAtlasIndex ? 'index' : 'map')
    : undefined
  const canvasVisible = graphVisible && !showAtlasIndex
  // Mount the stage to measure it, then draw the first World scene at the
  // measured camera. This avoids drawing a second scene at the default size.
  const canvasReady = canvasVisible && (!isAtlas || !props.chronologyPane || lastMapFrame.current !== null)
  const atlasTerritoryShapes = useMemo(() => canvasReady && isAtlas && activeMapLayout ? buildAtlasTerritoryShapes(activeMapLayout) : null,
    [activeMapLayout, canvasReady, isAtlas])
  const atlasOverview = canvasReady && isAtlas && zoom < ATLAS_DETAIL_ZOOM
  useLayoutEffect(() => {
    const target = pendingAtlasFocus.current
    if (!graphVisible || !target) return
    const element = target === 'search'
      ? stageRef.current?.querySelector<HTMLInputElement>('input[type="search"]')
      : target === 'toggle' ? indexToggleRef.current : canvasRef.current
    if (!element) return
    pendingAtlasFocus.current = null
    element.focus({ preventScroll: true })
  }, [showAtlasIndex, graphVisible])
  const showBrushBanner = Boolean(
    props.brushRange
    && (
      props.brushAppliesTo === 'both'
      || (props.brushAppliesTo === 'merge' && activeSource === 'merge')
      || (props.brushAppliesTo === 'primary' && activeSource === 'primary')
    ),
  )

  // Refreshes replace the graph layout. The tree's paging scope follows the active filters instead.
  const treeCategory = activeSource === 'primary' ? props.activeCategoryFilter : undefined
  const treeQuery = activeSource === 'primary' ? props.primarySearchQuery?.trim().toLowerCase() : undefined
  const treeFrom = showBrushBanner ? props.brushRange?.fromSec : undefined
  const treeTo = showBrushBanner ? props.brushRange?.toSec : undefined
  const worldCategories = props.worldScope?.categories
  const worldBundles = props.worldScope?.bundles
  const worldKeepers = props.worldScope?.keepers
  const worldCommonOnly = props.worldScope?.commonOnly
  const worldPins = props.worldScope?.pinnedOnly ? props.worldScope.pinned : undefined
  const treeScope = useMemo(() => ({
    activeSource, treeCategory, treeQuery, treeFrom, treeTo,
    worldCategories, worldBundles, worldKeepers, worldCommonOnly, worldPins,
  }), [activeSource, treeCategory, treeQuery, treeFrom, treeTo,
    worldCategories, worldBundles, worldKeepers, worldCommonOnly, worldPins])

  useLayoutEffect(() => {
    const stage = stageRef.current
    if (!stage) return
    const measure = () => {
      const { clientWidth: w, clientHeight: h } = stage
      if (w > 0 && h > 0) setViewport((previous) => previous.w === w && previous.h === h ? previous : { w, h })
      const shellWidth = shellRef.current?.clientWidth ?? 0
      if (isAtlas && shellWidth > 0) setCompactAtlas(shellWidth < ATLAS_COMPACT_WIDTH)
    }
    measure()
    if (typeof ResizeObserver === 'undefined') return
    const observer = new ResizeObserver(measure)
    observer.observe(stage)
    return () => observer.disconnect()
  }, [graphVisible, isAtlas, mapHasNodes])

  const clampPanToLayout = (
    rawPan: { readonly x: number; readonly y: number },
    curZoom: number,
    layout: Pick<MemoryGraphLayout, 'width' | 'height'>,
  ): { readonly x: number; readonly y: number } => {
    const contentW = layout.width * curZoom
    const contentH = layout.height * curZoom
    const marginX = 96
    const marginY = 72
    const minX = Math.min(marginX, viewport.w - contentW - marginX)
    const maxX = Math.max(marginX, viewport.w - contentW)
    const minY = Math.min(marginY, viewport.h - contentH - marginY)
    const maxY = Math.max(marginY, viewport.h - contentH)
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

  const applyTransform = (nextZoom: number, nextPan: { readonly x: number; readonly y: number }) => {
    cancelMotionRafs()
    zoomRef.current = nextZoom
    panRef.current = nextPan
    setZoom(nextZoom)
    setPan(nextPan)
  }

  const centerNode = (node: GraphNodeBox, scale: number) => {
    if (isAtlas && !canvasVisible) {
      pendingAtlasCamera.current = { kind: 'memory', id: node.id, scale }
      return
    }
    const center = boxCenter(node)
    applyTransform(scale, {
      x: viewport.w / 2 - center.x * scale,
      y: viewport.h / 2 - center.y * scale,
    })
  }

  const minZoom = Math.min(MIN_ZOOM, fitScale)
  const fitToView = (readableStart: boolean) => {
    const nextZoom = readableStart && isDependencyMap && !isAtlas && fitScale < MIN_ZOOM ? READABLE_ZOOM : fitScale
    applyTransform(nextZoom, {
      x: Math.max(12, (viewport.w - activeGraphLayout.width * nextZoom) / 2),
      y: Math.max(12, (viewport.h - activeGraphLayout.height * nextZoom) / 2),
    })
  }

  const resetCamera = () => {
    territoryFocus.current = null
    if (isAtlas && !props.worldSelection) selectNode(null)
    fitToView(false)
  }

  const showWholeMap = () => {
    pendingAtlasFocus.current = 'canvas'
    pendingAtlasCamera.current = { kind: 'fit' }
    setAtlasSurface('map')
  }

  const positionTerritory = (cluster: GraphClusterBox) => {
    const usableWidth = viewport.w - 40
    const usableHeight = viewport.h - 40
    const scale = clamp(Math.min(usableWidth / cluster.w, usableHeight / cluster.h), READABLE_ZOOM, 1)
    applyTransform(scale, {
      x: Math.max(20, (viewport.w - cluster.w * scale) / 2) - cluster.x * scale,
      y: Math.max(20, (viewport.h - cluster.h * scale) / 2) - cluster.y * scale,
    })
  }

  const enterTerritory = (cluster: GraphClusterBox) => {
    if (!props.worldSelection && selectedNodeId && !cluster.nodeIds.includes(selectedNodeId)) selectNode(null)
    territoryFocus.current = cluster.id
    if (showAtlasIndex) {
      pendingAtlasCamera.current = { kind: 'territory', id: cluster.id }
      pendingAtlasFocus.current = 'canvas'
    } else {
      positionTerritory(cluster)
      canvasRef.current?.focus({ preventScroll: true })
    }
    setAtlasSurface('map')
  }

  const rememberTerritory = (node: GraphNodeBox) => {
    if (!isAtlas) return
    territoryFocus.current = node.clusterId
    setAtlasSurface('map')
  }

  const toggleNode = (node: GraphNodeBox) => {
    rememberTerritory(node)
    selectNode(selectedNodeId === node.id ? null : node)
  }

  const nodeById = preparedGraph?.nodesById ?? NO_NODES

  const selectedNode = selectedNodeId ? nodeById.get(selectedNodeId) ?? null : null
  const isReplyClaim = replyContext !== undefined && selectedNode?.rawId === replyContext.claimId
  const mapViewportReady = () => {
    const stage = stageRef.current
    if (!stage) return true
    if (stage.clientWidth && stage.clientHeight
      && (stage.clientWidth !== viewport.w || stage.clientHeight !== viewport.h)) return false
    const shellWidth = shellRef.current?.clientWidth ?? 0
    return !isAtlas || !shellWidth || compactAtlas === (shellWidth < ATLAS_COMPACT_WIDTH)
  }

  useLayoutEffect(() => {
    const previous = lastMapFrame.current
    if (!graphVisible || !activeMapLayout) {
      if (previous?.visible) {
        lastMapFrame.current = { ...previous, visible: false }
        cancelMotionRafs()
      }
      return
    }
    if (showAtlasIndex || !mapViewportReady()) return
    const openedAnotherMemory = selectedNode !== null && previous?.visible === false && previous.selected !== selectedNodeId
    lastMapFrame.current = {
      layout: activeMapLayout, viewport, selected: selectedNodeId, visible: true,
      scope: treeScope, compact: compactAtlas,
    }
    const territoryId = territoryFocus.current
    const territory = territoryId && activeGraphLayout.clusters.find(({ id }) => id === territoryId)
    // The catalogue is wider than the docked map. Frame explicit requests
    // after the map viewport has been measured, including its new track width.
    const requestedCamera = pendingAtlasCamera.current
    pendingAtlasCamera.current = null
    if (requestedCamera?.kind === 'fit') {
      resetCamera()
      return
    }
    if (requestedCamera?.kind === 'territory') {
      const cluster = activeGraphLayout.clusters.find(({ id }) => id === requestedCamera.id)
      if (cluster) {
        positionTerritory(cluster)
        return
      }
    }
    if (requestedCamera?.kind === 'memory' && selectedNode?.id === requestedCamera.id) {
      centerNode(selectedNode, requestedCamera.scale)
      return
    }
    const sameAtlasScope = isAtlas && previous?.layout.mode === 'world'
      && previous.scope === treeScope && previous.compact === compactAtlas
    if (previous && !openedAnotherMemory && (previous.layout === activeGraphLayout || sameAtlasScope)) {
      const scale = zoomRef.current
      let nextPan = {
        x: panRef.current.x + (viewport.w - previous.viewport.w) / 2,
        y: panRef.current.y + (viewport.h - previous.viewport.h) / 2,
      }
      if (previous.layout !== activeGraphLayout) {
        // Keep the framing relative to the same memory or territory when its coordinates change.
        const previousSelected = selectedNodeId !== null && previous.selected === selectedNodeId
          ? prepareMemoryGraph(previous.layout).nodesById.get(selectedNodeId) : undefined
        const before = previousSelected
          ?? (territoryId && previous.layout.clusters.find(({ id }) => id === territoryId))
        const after = previousSelected ? selectedNode : territory
        if (before && after) {
          const from = boxCenter(before)
          const to = boxCenter(after)
          nextPan = { x: nextPan.x + (from.x - to.x) * scale, y: nextPan.y + (from.y - to.y) * scale }
        } else if (previous.layout.width !== activeGraphLayout.width || previous.layout.height !== activeGraphLayout.height) {
          nextPan = clampPanToLayout(nextPan, scale, activeGraphLayout)
        }
      }
      if (nextPan.x !== panRef.current.x || nextPan.y !== panRef.current.y) applyTransform(scale, nextPan)
      return
    }
    const firstTerritory = activeGraphLayout.clusters[0]
    if (isAtlas && props.chronologyPane && atlasSurface === 'auto') {
      setAtlasSurface('map')
      if (!selectedNode && !territory && firstTerritory && needsReadableOverview) {
        territoryFocus.current = firstTerritory.id
        positionTerritory(firstTerritory)
        return
      }
    }
    if (selectedNode) centerNode(selectedNode, zoomRef.current)
    else if (territory) positionTerritory(territory)
    else fitToView(true)
  }, [activeMapLayout, activeGraphLayout, viewport, graphVisible, compactAtlas, selectedNodeId, treeScope, showAtlasIndex])

  useEffect(() => { setMatchCursor(null) }, [activeSourceLayout, compactAtlas])

  const revealInspector = () => {
    claimRef.current?.focus({ preventScroll: true })
    claimRef.current?.scrollIntoView?.({ block: 'nearest', behavior: 'instant' })
  }

  const focusSeq = props.focusRequest?.seq ?? null
  const focusRawId = props.focusRequest?.rawId ?? null
  const focusDestination = props.focusRequest?.destination
  const focusReplacementRoute = props.worldSelection?.replacementRoute?.focus
  useLayoutEffect(() => {
    if (focusSeq === null || focusSeq === lastHandledFocusSeqRef.current) return
    if (tab !== 'categories') {
      selectTab('categories')
      return
    }
    if (focusRawId === null) {
      lastHandledFocusSeqRef.current = focusSeq
      setNodeQuery('')
      setMatchCursor(null)
      atlasTabRef.current?.focus({ preventScroll: true })
      return
    }
    if (focusDestination && showAtlasIndex) {
      setAtlasSurface('map')
      return
    }
    if (!mapViewportReady()) return
    if (!activeMapLayout) return
    const match = activeMapLayout.nodes.find((node) => node.rawId === focusRawId)
    lastHandledFocusSeqRef.current = focusSeq
    setNodeQuery('')
    setMatchCursor(null)
    if (!isAtlas || !match) shellRef.current?.scrollIntoView?.({ behavior: prefersReducedMotion() ? 'auto' : 'smooth', block: 'nearest' })
    if (match) {
      const scale = Math.max(zoomRef.current, READABLE_ZOOM)
      rememberTerritory(match)
      if (focusDestination === 'replacement' && focusReplacementRoute) {
        focusReplacementRoute()
      } else if (isAtlas && focusDestination !== 'preserve') {
        if (!showAtlasIndex && selectedNodeId === match.id) revealInspector()
        else focusInspectorRef.current = true
      }
      selectNode(match)
      centerNode(match, scale)
    }
  }, [focusSeq, focusRawId, focusDestination, focusReplacementRoute, tab, activeMapLayout, viewport, compactAtlas, showAtlasIndex])

  const relatedEdges = selectedNode ? preparedGraph?.incidentEdges.get(selectedNode.id) ?? NO_EDGES : NO_EDGES
  const connectedIds = useMemo(() => selectedNode
    ? new Set([selectedNode.id, ...relatedEdges.flatMap((edge) => [edge.fromId, edge.toId])])
    : null, [selectedNode, relatedEdges])
  const followNode = (node: GraphNodeBox, destination: 'inspector' | 'map' = 'inspector') => {
    if (selectedNodeId !== node.id) focusInspectorRef.current = destination === 'inspector'
    rememberTerritory(node)
    selectNode(node)
    const scale = Math.max(zoomRef.current, READABLE_ZOOM)
    centerNode(node, scale)
    if (destination === 'map') canvasRef.current?.focus({ preventScroll: true })
  }
  useLayoutEffect(() => {
    if (showAtlasIndex) return
    if (inspectorRef.current) inspectorRef.current.scrollTop = 0
    const focus = focusInspectorRef.current
    focusInspectorRef.current = false
    if (focus) revealInspector()
  }, [selectedNodeId, showAtlasIndex])

  const mermaidSource = useMemo(
    () => tab === 'mermaid' ? generateMemoryMermaid(activeSourceLayout, props.highlightedClaimIds) : '',
    [tab, activeSourceLayout, props.highlightedClaimIds],
  )

  const searchMatches = useMemo(() => {
    const q = nodeQuery.trim().toLowerCase()
    if (!q || isAtlas) return [] as GraphNode[]
    return activeSourceLayout.nodes.filter((n) =>
      n.fullClaim.toLowerCase().includes(q)
      || n.category.toLowerCase().includes(q)
      || n.tag.toLowerCase().includes(q)
      || n.rawId.toLowerCase().includes(q),
    )
  }, [activeSourceLayout, isAtlas, nodeQuery])

  const searchMatchIds = useMemo(
    () => (searchMatches.length > 0 ? new Set(searchMatches.map((n) => n.id)) : null),
    [searchMatches],
  )

  const stepSearchMatch = (delta: number) => {
    if (searchMatches.length === 0) return
    const nextIdx = matchCursor === null
      ? (delta >= 0 ? 0 : searchMatches.length - 1)
      : (matchCursor + delta + searchMatches.length) % searchMatches.length
    setMatchCursor(nextIdx)
    const hit = searchMatches[nextIdx]
    const target = hit && nodeById.get(hit.id)
    if (target) {
      rememberTerritory(target)
      selectNode(target)
      centerNode(target, Math.max(zoomRef.current, READABLE_ZOOM))
    }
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
    const wrap = stageRef.current
    if (!wrap || !canvasVisible || activeGraphLayout.nodes.length === 0) return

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
      if (atlasTouchPoints.size > 0) return
      const svgEl = canvasRef.current
      const rect = svgEl?.getBoundingClientRect() ?? wrap.getBoundingClientRect()
      if (rect.width <= 0 || rect.height <= 0) return

      const { dx, dy } = normalizeGraphWheelDelta(e)
      const scaleX = viewport.w / rect.width
      const scaleY = viewport.h / rect.height

      if (wheelRafRef.current === null) {
        pendingZoom = zoomRef.current
        pendingPan = panRef.current
      }

      if (e.ctrlKey || e.metaKey) {
        e.preventDefault()
        territoryFocus.current = null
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
          minZoom,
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
      const contentOverflowsY = activeGraphLayout.height * pendingZoom > viewport.h - 12

      // Never trap normal vertical page scroll when the graph fits vertically or is already at its vertical edge
      if (!horizontalDominant && (!contentOverflowsY || !movedY)) {
        return
      }
      if (!movedX && !movedY) return

      e.preventDefault()
      territoryFocus.current = null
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
      atlasPinch.current = null
      atlasTouchPoints.clear()
      setPanning(false)
      minimapDraggingRef.current = false
      if (dragFrame.current !== null) cancelAnimationFrame(dragFrame.current)
      dragFrame.current = null
      dragCamera.current = null
    }
  }, [canvasVisible, activeGraphLayout, minZoom, viewport, atlasTouchPoints])

  const startDrag = (id: number, { x, y }: Pan, moving = false) => {
    const rect = canvasRef.current?.getBoundingClientRect()
    dragOrigin.current = {
      id, x, y,
      pan: panRef.current,
      moving,
      scaleX: rect && rect.width > 0 ? viewport.w / rect.width : 1,
      scaleY: rect && rect.height > 0 ? viewport.h / rect.height : 1,
      lastX: x,
      lastY: y,
      lastT: performance.now(),
      vx: 0,
      vy: 0,
    }
  }

  const flushDragCamera = () => {
    if (dragFrame.current !== null) cancelAnimationFrame(dragFrame.current)
    dragFrame.current = null
    const next = dragCamera.current
    if (!next) return
    dragCamera.current = null
    panRef.current = next.pan
    zoomRef.current = next.zoom
    setPan(next.pan)
    setZoom(next.zoom)
  }

  const queueDragCamera = (next: Camera) => {
    dragCamera.current = next
    if (dragFrame.current === null) dragFrame.current = requestAnimationFrame(flushDragCamera)
  }

  const measurePinch = (pinch: AtlasPinch): PinchMeasurement | null => {
    const first = atlasTouchPoints.get(pinch.ids[0])
    const second = atlasTouchPoints.get(pinch.ids[1])
    if (!first || !second) return null
    return {
      midpoint: {
        x: ((first.x + second.x) / 2 - pinch.left) * pinch.scaleX,
        y: ((first.y + second.y) / 2 - pinch.top) * pinch.scaleY,
      },
      distance: Math.hypot((first.x - second.x) * pinch.scaleX, (first.y - second.y) * pinch.scaleY),
    }
  }

  const captureTouch = (svg: SVGSVGElement, id: number) => {
    try { svg.setPointerCapture?.(id) } catch { /* The contact can end before capture is applied. */ }
  }

  const startPinch = (svg: SVGSVGElement, ids: AtlasPinch['ids']) => {
    const rect = svg.getBoundingClientRect()
    const pinch: AtlasPinch = {
      ids, left: rect.left, top: rect.top,
      scaleX: rect.width > 0 ? viewport.w / rect.width : 1,
      scaleY: rect.height > 0 ? viewport.h / rect.height : 1,
      origin: null,
    }
    const measurement = measurePinch(pinch)
    if (measurement && measurement.distance > 0) {
      pinch.origin = { ...measurement, pan: panRef.current, zoom: zoomRef.current }
    }
    atlasPinch.current = pinch
    dragOrigin.current = null
    draggedAtlasPointer.current = true
    territoryFocus.current = null
    setPanning(true)
    for (const id of ids) captureTouch(svg, id)
  }

  const movePinch = (pinch: AtlasPinch) => {
    const current = measurePinch(pinch)
    if (!current) return
    const origin = pinch.origin
    if (!origin) {
      if (current.distance > 0) pinch.origin = { ...current, pan: panRef.current, zoom: zoomRef.current }
      return
    }
    const zoom = clamp(origin.zoom * (current.distance / origin.distance), minZoom, MAX_ZOOM)
    const scale = zoom / origin.zoom
    queueDragCamera({
      zoom,
      pan: {
        x: current.midpoint.x - (origin.midpoint.x - origin.pan.x) * scale,
        y: current.midpoint.y - (origin.midpoint.y - origin.pan.y) * scale,
      },
    })
  }

  const handlePointerDown = (e: ReactPointerEvent) => {
    if (e.button !== 0) return
    const point = { x: e.clientX, y: e.clientY }
    const touches = atlasTouchPoints
    const svg = e.currentTarget as SVGSVGElement
    if (isAtlas && e.pointerType === 'touch') {
      if (touches.size === 0 && dragOrigin.current) return
      const first = touches.keys().next().value
      touches.set(e.pointerId, point)
      if (first !== undefined) {
        if (atlasPinch.current) captureTouch(svg, e.pointerId)
        else {
          flushDragCamera()
          startPinch(svg, [first, e.pointerId])
        }
        return
      }
    } else if (dragOrigin.current || touches.size > 0) return

    draggedAtlasPointer.current = false
    const target = e.target as Element | null
    const atlasTouch = isAtlas && (e.pointerType === 'touch' || e.pointerType === 'pen')
    if (!atlasTouch && target?.closest('[data-mg-node="true"]')) return
    cancelMotionRafs()
    startDrag(e.pointerId, point)
  }

  const handlePointerMove = (e: ReactPointerEvent) => {
    if (atlasTouchPoints.has(e.pointerId)) {
      atlasTouchPoints.set(e.pointerId, { x: e.clientX, y: e.clientY })
      const pinch = atlasPinch.current
      if (pinch) {
        if (pinch.ids.includes(e.pointerId)) movePinch(pinch)
        return
      }
    }
    const origin = dragOrigin.current
    if (!origin || e.pointerId !== origin.id) return
    const dx = e.clientX - origin.x
    const dy = e.clientY - origin.y
    if (!origin.moving) {
      if (Math.hypot(dx, dy) < 3) return
      origin.moving = true
      draggedAtlasPointer.current = isAtlas
      territoryFocus.current = null
      const svg = e.currentTarget as SVGSVGElement
      svg.setPointerCapture?.(e.pointerId)
      setPanning(true)
    }
    const now = performance.now()
    const dt = Math.max(1, now - origin.lastT)
    const stepVx = ((e.clientX - origin.lastX) * origin.scaleX / dt) * 16
    const stepVy = ((e.clientY - origin.lastY) * origin.scaleY / dt) * 16
    origin.vx = origin.vx * 0.55 + stepVx * 0.45
    origin.vy = origin.vy * 0.55 + stepVy * 0.45
    origin.lastX = e.clientX
    origin.lastY = e.clientY
    origin.lastT = now
    const nextPan = {
      x: origin.pan.x + dx * origin.scaleX,
      y: origin.pan.y + dy * origin.scaleY,
    }
    const zoom = zoomRef.current
    queueDragCamera({ zoom, pan: isAtlas ? nextPan : clampPanToLayout(nextPan, zoom, activeGraphLayout) })
  }

  const handlePointerEnd = (e: ReactPointerEvent) => {
    // Taking capture from the touched territory sends it a bubbling loss event.
    if (e.type === 'lostpointercapture' && e.target !== e.currentTarget) return
    const touches = atlasTouchPoints
    const pinch = atlasPinch.current
    if (touches.delete(e.pointerId) && pinch) {
      if (!pinch.ids.includes(e.pointerId)) return
      flushDragCamera()
      atlasPinch.current = null
      const [first, second] = touches
      const svg = e.currentTarget as SVGSVGElement
      if (first && second) startPinch(svg, [first[0], second[0]])
      else if (first) {
        startDrag(first[0], first[1], true)
        captureTouch(svg, first[0])
      } else setPanning(false)
      return
    }
    const origin = dragOrigin.current
    if (!origin || e.pointerId !== origin.id) return
    if (origin.moving && e.type === 'pointerup') {
      const nextPan = {
        x: origin.pan.x + (e.clientX - origin.x) * origin.scaleX,
        y: origin.pan.y + (e.clientY - origin.y) * origin.scaleY,
      }
      const zoom = zoomRef.current
      dragCamera.current = { zoom, pan: isAtlas ? nextPan : clampPanToLayout(nextPan, zoom, activeGraphLayout) }
    }
    dragOrigin.current = null
    flushDragCamera()
    setPanning(false)
    if (!isAtlas && origin.moving && e.type === 'pointerup' && performance.now() - origin.lastT < 90) {
      startPanInertia(clamp(origin.vx, -28, 28), clamp(origin.vy, -28, 28))
    }
  }

  useEffect(() => () => {
    if (dragFrame.current !== null) cancelAnimationFrame(dragFrame.current)
  }, [])

  const handleCanvasKey = (event: ReactKeyboardEvent) => {
    if (event.key === 'Escape' && selectedNodeId !== null) {
      event.preventDefault()
      selectNode(null)
      return
    }
    if (event.target !== event.currentTarget) return
    if (event.key === 'Home' || event.key === '0') {
      event.preventDefault()
      resetCamera()
      return
    }
    if (event.key === '+' || event.key === '=' || event.key === '-') {
      event.preventDefault()
      changeZoom(event.key === '-' ? -ZOOM_STEP : ZOOM_STEP)
      return
    }
    const stepX = viewport.w / 3
    const stepY = viewport.h / 3
    const offsets = {
      ArrowLeft: [stepX, 0],
      ArrowRight: [-stepX, 0],
      ArrowUp: [0, stepY],
      ArrowDown: [0, -stepY],
    } as const
    if (!Object.hasOwn(offsets, event.key)) return
    const [x, y] = offsets[event.key as keyof typeof offsets]
    event.preventDefault()
    territoryFocus.current = null
    applyPanImmediate({ x: panRef.current.x + x, y: panRef.current.y + y })
  }

  const changeZoom = (delta: number, anchor: Pan = { x: viewport.w / 2, y: viewport.h / 2 }) => {
    territoryFocus.current = null
    const current = zoomRef.current
    const next = clamp(current + delta, minZoom, MAX_ZOOM)
    const ratio = next / current
    applyTransform(next, clampPanToLayout({
      x: anchor.x + (panRef.current.x - anchor.x) * ratio,
      y: anchor.y + (panRef.current.y - anchor.y) * ratio,
    }, next, activeGraphLayout))
  }

  const scrubMinimap = (svg: SVGSVGElement, clientX: number, clientY: number) => {
    const matrix = svg.getScreenCTM()
    if (!matrix) return
    territoryFocus.current = null
    const point = new DOMPoint(clientX, clientY).matrixTransform(matrix.inverse())
    const worldX = clamp(point.x, 0, activeGraphLayout.width)
    const worldY = clamp(point.y, 0, activeGraphLayout.height)
    applyPanImmediate({
      x: viewport.w / 2 - worldX * zoomRef.current,
      y: viewport.h / 2 - worldY * zoomRef.current,
    })
  }

  const handleMinimapClick = (e: ReactMouseEvent) => {
    if (minimapDraggedRef.current) {
      minimapDraggedRef.current = false
      return
    }
    scrubMinimap(e.currentTarget as SVGSVGElement, e.clientX, e.clientY)
  }

  const endMinimapDrag = (e: ReactPointerEvent) => {
    minimapDraggingRef.current = false
    try { (e.currentTarget as SVGSVGElement).releasePointerCapture(e.pointerId) } catch { /* ignore */ }
  }

  const viewportBox = useMemo(() => {
    if (!canvasVisible || !activeMapLayout) return null
    const { width, height } = activeMapLayout
    const x = clamp(-pan.x / zoom, 0, width)
    const y = clamp(-pan.y / zoom, 0, height)
    return { x, y, w: clamp((viewport.w - pan.x) / zoom, x, width) - x,
      h: clamp((viewport.h - pan.y) / zoom, y, height) - y }
  }, [activeMapLayout, canvasVisible, pan, viewport, zoom])
  const sceneIndex = canvasReady && isDependencyMap ? preparedGraph?.spatialIndex : undefined
  const visibleBounds = useMemo<GraphBounds>(() => ({
    left: -pan.x / zoom,
    top: -pan.y / zoom,
    right: (viewport.w - pan.x) / zoom,
    bottom: (viewport.h - pan.y) / zoom,
  }), [pan, viewport, zoom])
  const overviewProjection = useMemo(() => atlasOverview
    ? singleTerritoryOverview(activeGraphLayout.clusters, viewport.w, zoom) : null,
  [atlasOverview, activeGraphLayout, viewport.w, zoom])
  const atlasBounds = useMemo(() => overviewProjection
    ? viewportWithinTerritory(visibleBounds, overviewProjection) : visibleBounds, [overviewProjection, visibleBounds])
  const selectedCenter = isAtlas && selectedNode ? boxCenter(selectedNode) : null
  const selectedOutsideView = selectedCenter !== null && (
    selectedCenter.x < atlasBounds.left || selectedCenter.x > atlasBounds.right
    || selectedCenter.y < atlasBounds.top || selectedCenter.y > atlasBounds.bottom
  )
  const visibleScene = useMemo(() => {
    if (!activeMapLayout || !canvasReady) return NO_VISIBLE_SCENE
    if (!sceneIndex) return activeMapLayout
    const padding = CANVAS_OVERSCAN / zoom
    const overscan = {
      left: atlasBounds.left - padding,
      top: atlasBounds.top - padding,
      right: atlasBounds.right + padding,
      bottom: atlasBounds.bottom + padding,
    }
    return isAtlas ? sceneIndex.visibleWithEndpoints(atlasBounds, overscan) : sceneIndex.visible(overscan)
  }, [activeMapLayout, canvasReady, isAtlas, sceneIndex, atlasBounds, zoom])
  const atlasRelationships = useMemo(() => {
    if (!isAtlas || atlasOverview || !sceneIndex || selectedNode === null) return null
    const background: GraphEdgePath[] = []
    const direct: GraphEdgePath[] = []
    for (const edge of visibleScene.edges) {
      if (edge.fromId === selectedNode.id || edge.toId === selectedNode.id) direct.push(edge)
      else background.push(edge)
    }
    // Keep the conflict or replacement trace legible when multiple relationships share a path.
    const paintOrder = (edge: GraphEdgePath) => edge.kind === 'contradicts' ? 2 : edge.kind === 'supersedes' ? 1 : 0
    direct.sort((a, b) => paintOrder(a) - paintOrder(b))
    return {
      edges: background.concat(direct),
      direct,
      labels: planAtlasEdgeLabels(direct, visibleBounds, sceneIndex.visibleNodes, ({ replacementRevision }) => {
        const date = replacementRevision && replacementDate?.(replacementRevision)
        return date && ATLAS_REPLACEMENT_DATE.format(date)
      }),
    }
  }, [isAtlas, atlasOverview, sceneIndex, selectedNode, visibleScene.edges, visibleBounds, replacementDate])
  const overviewPaths = useMemo(
    () => atlasOverview ? atlasOverviewPaths(visibleScene, zoom, props.highlightedClaimIds, overviewProjection) : null,
    [atlasOverview, visibleScene, zoom, props.highlightedClaimIds, overviewProjection],
  )
  const overviewSelection = atlasOverview && selectedCenter && !selectedOutsideView
    ? { x: projectAtlasX(selectedCenter.x, overviewProjection), y: selectedCenter.y }
    : null
  const minimapNodes = canvasReady && !atlasOverview ? preparedGraph?.minimapPath ?? '' : ''

  const prefix = props.testIdPrefix ?? 'mg'
  const interactive = mapHasNodes
  const twoColumns = interactive && !showAtlasIndex && !isAtlas
  const atlasContext = interactive && canvasVisible && isAtlas
  const focusedTerritory = graphVisible && isAtlas && territoryFocus.current
    ? activeGraphLayout.clusters.find(({ id }) => id === territoryFocus.current)
    : undefined
  const overviewTerritoriesInView = atlasOverview
    ? visibleScene.clusters.filter((cluster) => boxIntersectsViewport(cluster, atlasBounds)) : []
  const namedTerritory = focusedTerritory
    ?? (overviewTerritoriesInView.length === 1 ? overviewTerritoriesInView[0] : undefined)
  const renderer = props.chronologyPane ? rendererBar.toggle : viewTabs.tab
  const rendererTabs = html`
    <button type="button" ...${renderer('mermaid')} className="mg-seg-btn" data-testid="mg-tab-mermaid"
      onClick=${() => selectView('mermaid')}>Pele / Mermaid</button>
    <button type="button" ...${renderer('tree')} className="mg-seg-btn" data-testid="mg-tab-tree"
      onClick=${() => selectView('tree')}>포메이션 트리</button>
  `

  return html`
    <section ref=${shellRef}
      className=${`mg-shell${isAtlas ? ' mg-shell--atlas' : ''}${props.matrixPane ? ' mg-shell--world-explorer' : ''}`}
      data-testid=${`${prefix}-shell`} aria-label=${props.chronologyPane ? '월드 메모리' : activeGraphLayout.title}>
      <header className="mg-header">
        <div className="mg-heading">
          <h3 className="mg-title">${isAtlas ? props.chronologyPane ? '월드 메모리' : '월드 메모리 지도' : activeGraphLayout.title}</h3>
          ${selectionContext ? html`
            <div className="mg-selection-context" role="group" aria-label="현재 선택">
              ${selectionContext.content}
              <button type="button" aria-label="선택한 기억 또는 변경 지우기"
                onClick=${() => {
                  selectionContext.onClear()
                  focusSelectedView()
                }}>×</button>
            </div>` : html`<span className="mg-subtitle mono">${(overviewTab ? props.overviewSubtitle : undefined) ?? activeGraphLayout.subtitle}</span>`}
        </div>

        <div className=${`mg-segmented${props.chronologyPane ? ' mg-segmented--world' : ''}${props.matrixPane ? ' mg-segmented--matrix' : ''}`} ...${viewTabs.list} aria-label="메모리 시각화 모드">
          ${props.chronologyPane && html`
            <button type="button" ...${viewTabs.tab('chronology')} className="mg-seg-btn" ref=${chronologyTabRef} data-testid="mg-tab-chronology" onClick=${() => selectView('chronology')}>연대기</button>
          `}
          ${props.categoryPane && html`
            <button type="button" ...${viewTabs.tab('browse')} className="mg-seg-btn" data-testid="mg-tab-browse" onClick=${() => selectView('browse')}>카테고리</button>
          `}
          <button
            type="button"
            ...${viewTabs.tab('categories')}
            className="mg-seg-btn"
            ref=${atlasTabRef}
            data-testid="mg-tab-categories"
            onClick=${() => selectView('categories')}
          >
            ${isAtlas ? '관계도' : html`의존 관계 지도 <span className="mg-seg-count">${props.primaryLayout.stats.nodes}</span>`}
          </button>
          ${props.matrixPane && html`
            <button type="button" ...${viewTabs.tab('matrix')} className="mg-seg-btn" data-testid="mg-tab-matrix" onClick=${() => selectView('matrix')}>관계 행렬</button>
          `}
          ${hasMergeTab && html`
            <button
              type="button"
              ...${viewTabs.tab('merge')}
              className="mg-seg-btn"
              data-testid="mg-tab-merge"
              onClick=${() => selectView('merge')}
            >
              병합 · 변천
              <span className="mg-seg-count">${props.mergeLayout!.stats.edges}</span>
            </button>
          `}
          ${!props.chronologyPane && rendererTabs}
        </div>
      </header>

      <div className="ap-tab-body" ...${viewTabs.panel}>
      ${replyContext?.renderRail(focusSelectedView)}
      ${!overviewTab && props.scopeControls?.()}

      ${chronologyVisited && props.chronologyPane && html`
        <div hidden=${tab !== 'chronology'}>${props.chronologyPane}</div>
      `}
      ${tab === 'browse' && props.categoryPane}
      ${tab === 'matrix' && props.matrixPane?.()}
      ${graphVisible && sharedClaimId !== null && selectedNodeId === null && html`
        <div className="mg-brush-banner" role="status">
          <span>선택한 기억이 현재 지도 범위 밖에 있습니다.</span>
          <button type="button" className="mg-zoom-btn" onClick=${() => props.worldSelection?.onReveal(sharedClaimId)}>지도에 펼치기</button>
        </div>
      `}
      ${props.chronologyPane && !overviewTab && html`
        <div className="mg-segmented mg-world-renderers" ...${rendererBar.list} aria-label="관계도 렌더링">
          <button type="button" ...${rendererBar.toggle('categories')} className="mg-seg-btn"
            onClick=${() => {
              selectView('categories')
              if (showAtlasIndex) {
                pendingAtlasFocus.current = 'canvas'
                setAtlasSurface('map')
              }
            }}>지도</button>
          ${rendererTabs}
        </div>
      `}

      ${showBrushBanner && props.brushRange && html`
        <div className="mg-brush-banner" data-testid="mg-brush-banner" role="status">
          <span>차트 시간 범위 필터 적용 중: <strong className="mono">${formatBrushRangeLabel(props.brushRange)}</strong></span>
          ${props.onClearBrush && html`
            <button type="button" className="mg-zoom-btn" onClick=${props.onClearBrush}>필터 해제</button>
          `}
        </div>
      `}

      ${!overviewTab && activeGraphLayout.notes.map((note, idx) => html`
        <div key=${idx} className="mg-note-banner" role="note">${note}</div>
      `)}

      ${replacementRoute && html`
        <div
          onFocus=${(event: ReactFocusEvent) => {
            if (event.target instanceof HTMLElement) lastReplacementFocus.current = event.target
          }}
          onBlur=${(event: ReactFocusEvent) => {
            const target = lastReplacementFocus.current
            if (target !== event.target) return
            if (event.relatedTarget !== null) lastReplacementFocus.current = null
            else queueMicrotask(() => {
              if (lastReplacementFocus.current === target && target?.isConnected
                && target.ownerDocument.activeElement !== target) lastReplacementFocus.current = null
            })
          }}>
          ${replacementRoute.content}
        </div>
      `}

      ${graphVisible && !showAtlasIndex && html`
        <div className=${isAtlas ? 'mg-controls-row mg-atlas-controls' : 'mg-controls-row'}>
          ${isAtlas ? html`<span className="mg-atlas-caption">
            ${namedTerritory ? html`기억 묶음 <strong className="mg-atlas-caption-territory" title=${namedTerritory.label}>${namedTerritory.label}</strong>` : html`
              기억 묶음 <strong>${activeGraphLayout.clusters.length.toLocaleString()}</strong>`}
          </span>
          <div className="mg-zoom-bar mg-atlas-selection-actions" role="group" aria-label="선택한 기억 탐색"
            onFocus=${keepFocusedAtlasSurface}>
            <button type="button" className="mg-zoom-btn" disabled=${!selectedNode || (!selectedOutsideView && !replacementRoute)} onClick=${() => {
              if (!selectedNode) return
              centerNode(selectedNode, Math.max(zoomRef.current, READABLE_ZOOM))
              canvasRef.current?.focus({ preventScroll: true })
              if (replacementRoute) canvasRef.current?.scrollIntoView?.({ block: 'center', behavior: 'instant' })
            }}>${replacementRoute ? '지도에서 선택 위치로' : '선택 위치로'}</button>
            <button type="button" className="mg-zoom-btn" disabled=${!selectedNode} onClick=${revealInspector}>기억 상세</button>
          </div>` : html`
          <div className="mg-cat-chips" role="group" aria-label="카테고리 필터">
            ${props.availableCategories && props.availableCategories.length > 0 && props.onCategoryFilterChange && tab === 'categories' && html`
              <button
                type="button"
                className="mg-cat-chip"
                aria-pressed=${!props.activeCategoryFilter}
                onClick=${() => props.onCategoryFilterChange?.(null)}
              >
                전체
              </button>
              ${props.availableCategories.map((c) => html`
                <button
                  key=${c.category}
                  type="button"
                  className=${`mg-cat-chip ${c.pendingMolt ? 'mg-cat-chip--molt' : ''}`}
                  aria-pressed=${props.activeCategoryFilter === c.category}
                  onClick=${() => props.onCategoryFilterChange?.(props.activeCategoryFilter === c.category ? null : c.category)}
                >
                  <span>${c.category}</span>
                  <span className="mg-seg-count">${c.count}${c.pendingMolt ? ' ⚠' : ''}</span>
                </button>
              `)}
            `}
          </div>
          `}

          <div className=${isAtlas ? 'mg-zoom-bar mg-atlas-viewport-controls' : 'mg-zoom-bar'} role="group" aria-label="그래프 탐색 및 확대/축소"
            onFocus=${keepFocusedAtlasSurface}>
            ${!isAtlas && html`<div className="mg-node-search">
              <input
                type="search"
                className="mg-search-input"
                data-testid="mg-node-search"
                placeholder="노드 찾기…"
                aria-label="그래프 노드 찾기"
                value=${nodeQuery}
                onInput=${(e: SyntheticEvent) => {
                  const val = (e.currentTarget as HTMLInputElement).value
                  setNodeQuery(val)
                  setMatchCursor(null)
                }}
                onKeyDown=${(e: ReactKeyboardEvent) => {
                  if (isImeComposing(e)) return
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
                <span className="mg-seg-count" data-testid="mg-search-count">
                  ${searchMatches.length > 0
                    ? (matchCursor === null ? `${searchMatches.length}건` : `${Math.min(matchCursor + 1, searchMatches.length)}/${searchMatches.length}`)
                    : '0'}
                </span>
                ${searchMatches.length > 0 && html`
                  <button type="button" className="mg-zoom-btn" aria-label="이전 일치 노드" onClick=${() => stepSearchMatch(-1)}>‹</button>
                  <button type="button" className="mg-zoom-btn" aria-label="다음 일치 노드" onClick=${() => stepSearchMatch(1)}>›</button>
                `}
              `}
            </div>`}
            ${isAtlas && html`
              <button type="button" className="mg-zoom-btn" ref=${indexToggleRef} onClick=${() => {
                pendingAtlasFocus.current = 'search'
                setAtlasSurface('index')
              }}>묶음 목록</button>
            `}
            <button type="button" className="mg-zoom-btn" aria-label="축소" onClick=${() => changeZoom(-ZOOM_STEP)}>−</button>
            <span className="mg-seg-count">${Math.round(zoom * 100)}%</span>
            <button type="button" className="mg-zoom-btn" aria-label="확대" onClick=${() => changeZoom(ZOOM_STEP)}>+</button>
            <button type="button" className="mg-zoom-btn" onClick=${resetCamera}>전체 맞춤</button>
          </div>
        </div>
      `}
      <div className=${`mg-content${twoColumns ? ' mg-content--interactive' : ''}${atlasContext ? ' mg-content--atlas-context' : ''}`}>
      ${graphVisible && html`
        ${activeGraphLayout.nodes.length === 0
          ? html`<div className="mg-empty" role="status">현재 조건에 해당하는 메모리 노드나 병합 이벤트가 없습니다.</div>`
          : html`
              <div className=${showAtlasIndex ? 'mg-stage-wrap mg-stage-wrap--index' : 'mg-stage-wrap'} ref=${attachStage}
                onFocus=${keepFocusedAtlasSurface}>
                ${showAtlasIndex ? html`
                  <div className="mg-atlas-index-wrap" onKeyDown=${(event: ReactKeyboardEvent) => {
                    if (atlasSurface !== 'index' || event.key !== 'Escape') return
                    event.preventDefault()
                    pendingAtlasFocus.current = 'toggle'
                    setAtlasSurface('map')
                  }}>
                    <${AtlasIndex} clusters=${activeGraphLayout.clusters} onEnter=${enterTerritory} onShowMap=${showWholeMap} />
                  </div>
                ` : html`
                ${selectedNode && !selectedOutsideView && atlasRelationships && atlasRelationships.direct.length < relatedEdges.length && html`
                  <${OffscreenMemoryRelations} key=${selectedNode.id} currentId=${selectedNode.id}
                    edges=${relatedEdges} visibleEdges=${atlasRelationships.direct} nodes=${nodeById}
                    label=${relationLabel} onFollow=${(node: GraphNodeBox) => followNode(node, 'map')} canvas=${canvasRef} />
                `}
                <svg
                  ref=${canvasRef}
                  className=${`mg-stage-svg${isAtlas ? ' mg-world-map' : ''}${panning ? ' is-panning' : ''}`}
                  viewBox=${`0 0 ${viewport.w} ${viewport.h}`}
                  data-testid="mg-svg-canvas"
                  role="group"
                  aria-label="기억 지도. 방향키로 이동, 더하기와 빼기로 확대 및 축소"
                  tabIndex="0"
                  onKeyDown=${handleCanvasKey}
                  onPointerDown=${handlePointerDown}
                  onPointerMove=${handlePointerMove}
                  onPointerUp=${handlePointerEnd}
                  onPointerCancel=${handlePointerEnd}
                  onLostPointerCapture=${handlePointerEnd}
                  onPointerLeave=${(event: ReactPointerEvent) => {
                    if (!atlasPinch.current && !dragOrigin.current?.moving) handlePointerEnd(event)
                  }}
                  onClickCapture=${(event: ReactMouseEvent) => {
                    // Pointer capture can still produce a click when a gesture ends.
                    if (event.detail > 0 && draggedAtlasPointer.current) event.stopPropagation()
                  }}
                >
                  <defs>
                    ${isAtlas && html`
                      <radialGradient id=${`mg-context-light-${prefix}`}>
                        <stop offset="0%" className="mg-atlas-light-core" />
                        <stop offset="48%" className="mg-atlas-light-mid" />
                        <stop offset="100%" className="mg-atlas-light-edge" />
                      </radialGradient>
                    `}
                    ${(['ok', 'info', 'warn', 'err', 'brass', 'stalled'] as const).map((tone) => html`
                      <marker
                        key=${tone}
                        id=${`mg-arrow-${prefix}-${tone}`}
                        markerWidth="8"
                        markerHeight="8"
                        refX="7"
                        refY="4"
                        orient="auto"
                        className=${`mg-edge--${tone}`}
                      >
                        ${isAtlas
                          ? html`<path d="M1 1.5 6.5 4 1 6.5" fill="none" stroke="currentColor" strokeWidth="1.1" strokeLinejoin="round" />`
                          : html`<path d="M 0 1 L 7 4 L 0 7 z" fill="currentColor" />`}
                      </marker>
                    `)}
                  </defs>

                  <g transform=${`translate(${pan.x}, ${pan.y}) scale(${zoom})`}
                    data-testid=${atlasOverview ? 'mg-atlas-overview' : undefined}>
                    ${visibleScene.clusters.map((cluster) => isAtlas ? html`
                      <${AtlasTerritory} key=${cluster.id} cluster=${cluster} overview=${atlasOverview}
                        shape=${atlasTerritoryShapes?.get(cluster.id)} selected=${selectedNode?.clusterId === cluster.id}
                        overviewWidth=${overviewProjection?.cluster === cluster ? overviewProjection.width : undefined}
                        inTabOrder=${boxIntersectsViewport(cluster, atlasBounds)}
                        zoom=${zoom} onEnter=${enterTerritory} />
                    ` : html`
                      <g key=${cluster.id} data-testid="mg-cluster">
                        <rect
                          x=${cluster.x}
                          y=${cluster.y}
                          width=${cluster.w}
                          height=${cluster.h}
                          rx="10"
                          className=${`mg-cluster-box mg-cluster-box--${cluster.tone}`}
                        />
                        ${cluster.label && html`<text x=${cluster.x + 10} y=${cluster.y + 18} className="mg-cluster-title">${cluster.label}</text>`}
                        ${cluster.subtitle && html`<text x=${cluster.x + cluster.w - 14} y=${cluster.y + 22} textAnchor="end" className="mg-cluster-sub">${cluster.subtitle}</text>`}
                      </g>
                    `)}

                    ${isAtlas && !atlasOverview && selectedNode && boxIntersectsViewport(selectedNode, visibleBounds) && html`
                      <ellipse aria-hidden="true" className="mg-atlas-context-light"
                        cx=${selectedNode.x + selectedNode.w / 2} cy=${selectedNode.y + selectedNode.h / 2}
                        rx=${selectedNode.w * 0.85} ry=${selectedNode.h * 1.8} fill=${`url(#mg-context-light-${prefix})`} />
                    `}
                    ${overviewPaths && html`
                      <g className="mg-atlas-overview" aria-hidden="true">
                        ${overviewPaths.edges.map(({ key, kind, tone, path, dashed, count, width }) => html`
                          <path key=${key} d=${path} className=${`mg-edge--${kind === 'supersedes' ? 'stalled' : tone} mg-atlas-overview-links`}
                            data-relations=${count} style=${{ strokeWidth: width }}
                            strokeDasharray=${kind === 'supersedes' ? ATLAS_REPLACEMENT_DASH : dashed ? '3 3' : undefined} />
                        `)}
                        ${overviewPaths.nodes.map(({ key, tone, path, context }) => html`
                          <path key=${key} d=${path} className=${`mg-atlas-territory--${tone} mg-atlas-overview-marks ${context ? 'is-context' : ''}`} />
                        `)}
                        ${overviewSelection && html`
                          <g className="mg-atlas-overview-selection" transform=${`translate(${overviewSelection.x} ${overviewSelection.y}) scale(${1 / zoom})`}>
                            <circle r="14" fill=${`url(#mg-context-light-${prefix})`} />
                            <circle r="5.5" className="mg-atlas-overview-selection-ring" />
                            <circle r="2.4" className="mg-atlas-overview-selection-pin" />
                          </g>
                        `}
                      </g>
                    `}
                    ${!atlasOverview && (atlasRelationships?.edges ?? visibleScene.edges).map((edge) => {
                      const isActive = selectedNode !== null && (edge.fromId === selectedNode.id || edge.toId === selectedNode.id)
                      const isDimmed = selectedNode !== null && !isActive
                      const replacement = isAtlas && edge.kind === 'supersedes'
                      const tone = replacement ? 'stalled' : edge.tone
                      const dash = replacement ? ATLAS_REPLACEMENT_DASH : edge.dashed ? '6 4' : undefined
                      const label = !isDependencyMap || isActive ? edge.label : ''
                      const displayLabel = label.length > 14 ? `${label.slice(0, 13)}…` : label
                      return html`
                        <g key=${edge.id} data-testid="mg-edge">
                          ${isAtlas && isActive && html`
                            <path aria-hidden="true" d=${edge.pathD} className=${`mg-atlas-link-light mg-edge--${tone}`}
                              strokeDasharray=${dash} />
                          `}
                          <path
                            d=${edge.pathD}
                            className=${`mg-edge-path mg-edge--${tone} ${isActive ? 'is-active' : ''} ${isDimmed ? 'is-dimmed' : ''}`}
                            strokeDasharray=${dash}
                            markerEnd=${edge.kind === 'contradicts' ? undefined : `url(#mg-arrow-${prefix}-${tone})`}
                          />
                          ${!isAtlas && displayLabel && html`
                            <g transform=${`translate(${edge.labelX}, ${edge.labelY})`} opacity=${isDimmed ? 0.25 : 1}>
                              <rect x="-42" y="-10" width="84" height="18" rx="9" className="mg-edge-pill-bg" />
                              <text x="0" y="3" textAnchor="middle" className="mg-edge-pill-text">
                                ${displayLabel}
                              </text>
                            </g>
                          `}
                        </g>
                      `
                    })}

                    ${atlasRelationships?.direct.map((edge) => {
                      const label = atlasRelationships.labels.get(edge.id)
                      return label && html`
                        <text key=${edge.id} x=${edge.labelX} y=${edge.labelY + ATLAS_EDGE_LABEL_BASELINE}
                          textAnchor="middle" className=${edge.kind === 'supersedes'
                            ? 'mg-atlas-edge-label mg-atlas-edge-label--replacement' : 'mg-atlas-edge-label'}>${label}</text>
                      `
                    })}

                    ${!atlasOverview && visibleScene.nodes.map((node) => {
                      const isSelected = selectedNode?.id === node.id
                      const isSearchMatch = searchMatchIds?.has(node.id) === true
                      const isDimmed = (connectedIds !== null && !connectedIds.has(node.id))
                        || (searchMatchIds !== null && !isSearchMatch)
                      const scopeMatch = props.highlightedClaimIds?.has(node.rawId)
                      const canTabToNode = !isAtlas || boxIntersectsViewport(node, visibleBounds)
                      const titleLines = isAtlas ? null : splitNodeTitleLines(node.fullClaim, isDependencyMap ? 17 : 34)
                      const nodeTone = isAtlas ? toneForCategory(node.category) : node.tone
                      const participantCount = props.worldParticipants?.get(node.rawId)?.size ?? new Set(node.keepers).size
                      const heatLabel = node.retrievedCount !== null && node.retrievedCount > 0 ? `×${node.retrievedCount}` : null
                      return html`
                        <g
                          key=${node.id}
                          data-mg-node="true"
                          data-testid="mg-node"
                          data-scope-match=${scopeMatch === undefined ? undefined : scopeMatch ? 'direct' : 'context'}
                          role="button"
                          tabIndex=${canTabToNode ? 0 : -1}
                          aria-label=${`${node.tag} ${node.category}: ${isAtlas ? node.fullClaim : node.title}${isAtlas && participantCount > 1 ? ` · Keeper ${participantCount}명 공동 기여` : ''}${scopeMatch === undefined ? '' : scopeMatch ? ' · 직접 일치' : ' · 연결된 기억'}`}
                          aria-pressed=${isSelected}
                          className=${`mg-node ${isSelected ? 'is-selected' : ''} ${isSearchMatch ? 'is-matched' : ''} ${isDimmed ? 'is-dimmed' : ''}`}
                          transform=${`translate(${node.x}, ${node.y})`}
                          onClick=${() => toggleNode(node)}
                          onKeyDown=${(ev: ReactKeyboardEvent) => {
                            if (ev.key === 'Enter' || ev.key === ' ') {
                              ev.preventDefault()
                              toggleNode(node)
                            }
                          }}
                        >
                          <rect x="0" y="0" width=${node.w} height=${node.h} rx=${isAtlas ? 0 : 8} className="mg-node-rect" />
                          ${isAtlas ? html`
                            ${isSelected && html`
                              <path aria-hidden="true" className="mg-atlas-selection-corners"
                                d=${`M0 9V0H9 M${node.w - 9} 0h9v9 M0 ${node.h - 9}v9h9 M${node.w - 9} ${node.h}h9v-9`} />
                              <circle cx="14" cy="11.5" r="5.7" className="mg-atlas-selection-ring" aria-hidden="true" />
                            `}
                            <circle cx="14" cy="11.5" r="2.75" className=${`mg-atlas-category-mark mg-atlas-territory--${nodeTone}`} aria-hidden="true" />
                            ${participantCount > 1 && html`
                              <g className="mg-atlas-contributors" aria-hidden="true" transform=${`translate(${node.w - 25}, 14)`}>
                                <circle cx="-4" cy="0" r="3.5" /><circle cx="2" cy="0" r="3.5" />
                              </g>
                            `}
                          ` : html`<rect x="0" y="0" width="5" height=${node.h} rx="2" className=${`mg-node-accent--${nodeTone}`} />`}
                          <text x=${isAtlas ? 22 : 14} y=${isDependencyMap ? 15 : 20} className="mg-node-tag">
                            ${isAtlas ? node.category.replaceAll('_', ' ') : isDependencyMap ? node.category : `${node.tag} · ${node.category}`}
                          </text>
                          ${!isDependencyMap && html`<text x=${node.w - 10} y="20" textAnchor="end" className="mg-node-badge">${node.badge}</text>`}
                          ${titleLines ? html`
                            <text x="14" y=${isDependencyMap ? 33 : 44} className="mg-node-title">${titleLines[0]}</text>
                            ${titleLines[1] && html`<text x="14" y=${isDependencyMap ? 49 : 62} className="mg-node-title">${titleLines[1]}</text>`}
                          ` : html`
                            <foreignObject x="14" y="21" width=${node.w - 28} height=${node.h - 22}
                              className="mg-atlas-node-title-box" aria-hidden="true">
                              <div dir="auto" className="mg-atlas-node-title">${node.fullClaim}</div>
                            </foreignObject>
                          `}
                          ${!isDependencyMap && html`<text x="14" y="80" className="mg-node-sub">${node.subtitle}</text>`}
                          ${heatLabel && html`<text x=${node.w - 10} y=${isDependencyMap ? 15 : 80} textAnchor="end" className="mg-node-heat">${heatLabel}</text>`}
                        </g>
                      `
                    })}
                  </g>
                </svg>

                <span className="mg-gesture-hint" aria-hidden="true">${isAtlas ? '드래그 이동 · 핀치 또는 +/− 확대' : '드래그 이동 · +/− 확대'}</span>

                ${!atlasOverview && viewportBox && html`<svg
                  className="mg-minimap"
                  viewBox=${`0 0 ${activeGraphLayout.width} ${activeGraphLayout.height}`}
                  data-testid="mg-minimap"
                  aria-label="그래프 미니맵"
                  onClick=${handleMinimapClick}
                  onPointerDown=${(e: ReactPointerEvent) => {
                    if (e.button !== 0) return
                    minimapDraggingRef.current = true
                    minimapDraggedRef.current = true
                    const svg = e.currentTarget as SVGSVGElement
                    try { svg.setPointerCapture(e.pointerId) } catch { /* ignore */ }
                    scrubMinimap(svg, e.clientX, e.clientY)
                  }}
                  onPointerMove=${(e: ReactPointerEvent) => {
                    if (!minimapDraggingRef.current) return
                    scrubMinimap(e.currentTarget as SVGSVGElement, e.clientX, e.clientY)
                  }}
                  onPointerUp=${endMinimapDrag}
                  onPointerCancel=${endMinimapDrag}
                >
                  ${activeGraphLayout.clusters.map((c) => html`
                    <rect key=${c.id} x=${c.x} y=${c.y} width=${c.w} height=${c.h} rx="6" className="mg-minimap-cluster" />
                  `)}
                  <path d=${minimapNodes} className="mg-minimap-node" />
                  ${selectedNode && html`<rect
                    x=${selectedNode.x} y=${selectedNode.y} width=${selectedNode.w} height=${selectedNode.h}
                    className="mg-minimap-node--selected"
                  />`}
                  <rect
                    x=${viewportBox.x}
                    y=${viewportBox.y}
                    width=${viewportBox.w}
                    height=${viewportBox.h}
                    className="mg-minimap-viewport"
                  />
                </svg>`}
                `}
              </div>

              ${showAtlasIndex ? null : isAtlas ? html`
                <div className="mg-legend mg-atlas-legend" aria-label="지도 기호">
                  <span className="mg-legend-item"><i className="mg-atlas-line" /> 구체화</span>
                  <span className="mg-legend-item"><i className="mg-atlas-line mg-atlas-line--replacement" /> 대체</span>
                  <span className="mg-legend-item"><i className="mg-atlas-line mg-atlas-line--conflict" /> 충돌</span>
                  <span className="mg-legend-item"><i className="mg-atlas-line mg-atlas-line--people" /> 여러 Keeper 기여</span>
                  ${overviewPaths && activeGraphLayout.edges.length > 0 && html`
                    <span className="mg-legend-item mg-atlas-visible-relations" data-testid="mg-overview-relations">
                      화면 안 관계 ${overviewPaths.relationCount.toLocaleString('ko-KR')} / ${activeGraphLayout.edges.length.toLocaleString('ko-KR')}개
                      ${overviewPaths.edges.length < overviewPaths.relationCount && ' · 여러 관계가 묶인 선은 굵게 표시'}
                    </span>
                  `}
                  ${atlasRelationships && selectedOutsideView && atlasRelationships.direct.length < relatedEdges.length && html`
                    <span className="mg-legend-item mg-atlas-visible-relations" data-testid="mg-visible-relations">
                      선택 관계 화면에 ${atlasRelationships.direct.length.toLocaleString('ko-KR')} / ${relatedEdges.length.toLocaleString('ko-KR')}개
                    </span>
                  `}
                </div>
              ` : html`<div className="mg-legend">
                <span className="mg-legend-item"><i className="mg-dot mg-dot--ok" /> 정본 · 관측</span>
                <span className="mg-legend-item"><i className="mg-dot mg-dot--info" /> 유도 · 구체화</span>
                <span className="mg-legend-item"><i className="mg-dot mg-dot--brass" /> 병합 · 흡수</span>
                <span className="mg-legend-item"><i className="mg-dot mg-dot--warn" /> 정리 대기 · 관계 미확인</span>
                <span className="mg-legend-item"><i className="mg-dot mg-dot--err" /> 충돌 · 철회 · 근거 상실</span>
              </div>`}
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
          layout=${activeSourceLayout}
          scope=${treeScope}
          selectedId=${selectedNodeId}
          highlightedClaimIds=${props.highlightedClaimIds}
          onSelectNode=${(nid: string) => {
            const node = nodeById.get(nid)
            if (node) followNode(node)
          }}
        />
      `}

      ${selectedNode && !overviewTab && !showAtlasIndex ? html`
        <aside ref=${inspectorRef} className=${atlasContext ? 'mg-inspector mg-atlas-record' : 'mg-inspector'}
          data-testid="mg-inspector" aria-label="선택한 메모리 노드 상세">
          <div className="mg-inspector-head">
            <div className="mg-inspector-meta">
              <strong className="mono">${selectedNode.tag}</strong>
              <span className="kn-badge">${selectedNode.category}</span>
              <span className="kn-badge">${selectedNode.badge}</span>
              <span className="mono">${selectedNode.rawId}</span>
              ${selectedNode.revision !== null && html`<span className="mono">r${selectedNode.revision}</span>`}
              ${selectedNode.hasSourceBound && html`<span className="kn-badge kn-badge--ok">Source-Bound</span>`}
            </div>
            <div className="mg-zoom-bar">
              ${props.onTogglePinnedClaim && selectedNode.kind === 'claim' && html`
                <button type="button" className="mg-cat-chip" data-testid="world-scope-pin"
                  aria-pressed=${props.pinnedClaimIds?.has(selectedNode.rawId) === true}
                  onClick=${() => props.onTogglePinnedClaim?.(selectedNode.rawId)}>
                  기억 고정
                </button>
              `}
              ${selectedNode.kind === 'claim' && props.worldSelection?.onCopyClaim && html`
                <button type="button" className="mg-cat-chip"
                  onClick=${() => props.worldSelection?.onCopyClaim?.(selectedNode.rawId)}>기억 링크 복사</button>
              `}
              ${props.onSelectForRetract && selectedNode.kind === 'fact' && selectedNode.status !== 'consumed' && html`
                <button
                  type="button"
                  className="mg-link-btn"
                  onClick=${() => props.onSelectForRetract?.(selectedNode.rawId)}
                >
                  철회 대상 선택
                </button>
              `}
              <button type="button" className="mg-zoom-btn" onClick=${() => {
                if (atlasContext) canvasRef.current?.focus()
                selectNode(null)
              }}>닫기</button>
            </div>
          </div>

          <${MemoryRelationshipFlow} key=${selectedNode.id} current=${selectedNode} edges=${relatedEdges}
            nodeById=${nodeById} label=${relationLabel} onFollow=${followNode} readingOrder=${atlasContext}
            replacement=${atlasContext ? props.worldSelection?.replacement : undefined}>
            ${atlasContext
              ? html`<h4 className="mg-inspector-claim" ref=${claimRef} tabIndex="-1">${selectedNode.fullClaim}</h4>`
              : html`<p className="mg-inspector-claim" ref=${claimRef} tabIndex="-1">${selectedNode.fullClaim}</p>`}

            ${atlasContext && replyContext && html`
              <button type="button" className="mg-reply-context-link" onClick=${replyContext.reveal}
                aria-label=${isReplyClaim ? '답변에 쓰인 기억 보기' : undefined}>
                <span>${isReplyClaim ? '답변에 쓰인 기억' : '답변의 원래 기억 보기'}</span>
                ${isReplyClaim && replyContext.version !== undefined && html`<strong>버전 ${replyContext.version}</strong>`}
                <span aria-hidden="true">↗</span>
              </button>
            `}
            ${selectedNode.keepers.length > 0 && html`
              <div className="mg-cat-chips">
                ${selectedNode.keepers.map((k) => html`<${KeeperBadge} key=${k} id=${k} size="sm" />`)}
              </div>
            `}

            ${atlasContext && props.worldSelection?.inspectorDates}
            <${MemoryEvidence} node=${selectedNode} />
          </${MemoryRelationshipFlow}>
        </aside>
      ` : atlasContext ? html`
        <aside className="mg-inspector mg-atlas-record mg-atlas-record--empty" aria-label="기억 상세">
          <h4>기억 상세</h4>
          <p>지도에서 기억을 선택하면 원본 근거와 연결을 볼 수 있습니다.</p>
        </aside>
      ` : interactive && !isAtlas && html`
        <aside className="mg-inspector mg-inspector--empty">기억을 선택하면 연결과 원본 근거가 표시됩니다.</aside>
      `}
      </div>
      </div>
    </section>
  `
}
