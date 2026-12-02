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
import './memory-atlas.css'
import { html } from 'htm/preact'
import type { ComponentChildren } from 'preact'
import { useEffect, useLayoutEffect, useMemo, useRef, useState } from 'preact/hooks'
import { injectPeleThemeIntoSvg, isValidSvgDocument, resolvePeleThemeVars } from '../../components/common/rich-code-preview'
import { KeeperBadge } from '../../components/keeper-badge'
import { formatBrushRangeLabel, type UPlotBrushRange } from '../../components/primitives/uplot-chart'
import { layoutMemoryDependencies } from './memory-dependency-layout'
import { AtlasIndex } from './memory-atlas-index'
import { AtlasTerritory, atlasOverviewPaths, atlasTerritoryLabelFits } from './memory-atlas-overview'
import { indexMemoryGraphScene } from './memory-graph-scene'
import {
  generateMemoryMermaid,
  shortMemoryId,
  toneForCategory,
  type GraphBounds,
  type GraphClusterBox,
  type GraphEdgePath,
  type GraphNodeBox,
  type MemoryGraphLayout,
} from './memory-graph-model'

export type MemoryGraphTab = 'chronology' | 'browse' | 'matrix' | 'categories' | 'merge' | 'mermaid' | 'tree'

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
  readonly highlightedClaimIds?: ReadonlySet<string>
  readonly worldParticipants?: ReadonlyMap<string, ReadonlySet<string>>
  readonly scopeControls?: ComponentChildren
  readonly chronologyPane?: ComponentChildren
  readonly categoryPane?: ComponentChildren
  readonly matrixPane?: ComponentChildren
  readonly worldSelection?: {
    readonly claimId: string | null
    readonly onChange: (claimId: string | null) => void
    readonly onReveal: (claimId: string) => void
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

const MIN_ZOOM = 0.45
const MAX_ZOOM = 2.0
const ZOOM_STEP = 0.2
const STAGE_VIEW_W = 920
const STAGE_VIEW_H = 460
const READABLE_ZOOM = 0.85
const CANVAS_OVERSCAN = 80
const ATLAS_DETAIL_ZOOM = 0.58
const ATLAS_COMPACT_WIDTH = 650
const ATLAS_LABEL_MIN_ZOOM = 0.24
const ATLAS_EDGE_LABEL_BASELINE = -5

interface Pan { readonly x: number; readonly y: number }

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
  const nextZoom = clamp(safeZoom * factor, minZoom, maxZoom)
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

function relationLabel(edge: GraphEdgePath): string {
  if (edge.label) return edge.label
  switch (edge.kind) {
    case 'activity_in': return '이벤트 입력'
    case 'activity_out': return '이벤트 결과'
    case 'activity_conflict': return '철회·제거 기록'
    case 'activity_unconfirmed': return '관계 미확인'
    default: return edge.kind
  }
}

function atlasEdgeLabelBounds({ labelX, labelY }: GraphEdgePath, text: string): GraphBounds {
  // Reserve space for 10.5px glyphs and the text halo in world coordinates.
  const halfWidth = text.length * 6 + 3
  const baseline = labelY + ATLAS_EDGE_LABEL_BASELINE
  return { left: labelX - halfWidth, top: baseline - 14, right: labelX + halfWidth, bottom: baseline + 5 }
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

  return html`
    <div ref=${hostRef} class="mg-mermaid-panel" data-testid="mg-mermaid-pane">
      <div class="mg-controls-row">
        <span class="mg-subtitle">Pele 브라우저 Mermaid 렌더러 · 스와이프 이동 · 핀치/⌘ 확대</span>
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
  highlightedClaimIds,
  onSelectNode,
}: {
  readonly layout: MemoryGraphLayout
  readonly selectedId: string | null
  readonly highlightedClaimIds?: ReadonlySet<string>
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
                      ${highlightedClaimIds && html`
                        <span class="kn-badge">${highlightedClaimIds.has(node.rawId) ? '직접 일치' : '연결된 기억'}</span>
                      `}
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

function MemoryEvidence({ node, findClaim, onFollow }: {
  readonly node: GraphNodeBox
  readonly findClaim: (rawId: string) => GraphNodeBox | undefined
  readonly onFollow: (node: GraphNodeBox) => void
}) {
  const evidence = node.evidence
  if (!evidence) return null

  let sources
  if (evidence.kind === 'keeper') {
    const { basis } = evidence
    switch (basis.kind) {
      case 'observed_board': {
        const path = `#/knowledge/board/${encodeURIComponent(basis.postId)}`
        const href = basis.commentId ? `${path}?comment=${encodeURIComponent(basis.commentId)}` : path
        sources = html`<a href=${href}>${basis.commentId ? 'Board 댓글 열기' : 'Board 게시물 열기'}</a>`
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
    const ids = provenance.kind === 'proposed_by' ? provenance.sourceFactIds : provenance.sourceWorldFactIds
    sources = html`
      ${provenance.kind === 'proposed_by'
        ? html`<span>제안 · <${KeeperBadge} id=${provenance.keeperId} size="sm" /></span>`
        : html`<span>Keeper 간 종합</span>`}
      ${ids.length > 0 && html`<ul>${ids.map((id) => {
        const target = provenance.kind === 'cross_keeper_synthesized' ? findClaim(id) : undefined
        return html`<li key=${id}>${target
          ? html`<button type="button" class="mg-link-btn" onClick=${() => onFollow(target)}>${target.fullClaim}</button>`
          : html`<code>${id}</code>`}</li>`
      })}</ul>`}
    `
  }

  return html`
    <section class="mg-evidence" aria-label="원본 근거">
      <h4>원본 근거</h4>
      ${evidence.kind === 'keeper' && evidence.origin && html`<div>${evidence.origin}</div>`}
      ${sources}
    </section>
  `
}

export function MemoryGraphView(props: MemoryGraphViewProps) {
  const hasMergeTab = props.mergeLayout !== undefined && props.mergeLayout !== null
  const [tab, setTab] = useState<MemoryGraphTab>(props.defaultTab ?? (props.chronologyPane ? 'chronology' : 'categories'))
  const [graphSource, setGraphSource] = useState<'categories' | 'merge'>(
    props.defaultTab === 'merge' && hasMergeTab ? 'merge' : 'categories',
  )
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
    moving: boolean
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
  const dragFrame = useRef<number | null>(null)
  const dragPan = useRef<Pan | null>(null)
  const territoryFocus = useRef<string | null>(null)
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
  const indexToggleRef = useRef<HTMLButtonElement>(null)
  const pendingAtlasFocus = useRef<'canvas' | 'search' | 'toggle' | null>(null)
  const inspectorRef = useRef<HTMLElement>(null)
  const claimRef = useRef<HTMLParagraphElement>(null)
  const focusInspectorRef = useRef<'follow' | 'reveal' | null>(null)
  const overviewTab = tab === 'chronology' || tab === 'browse' || tab === 'matrix'
  const primaryGraph = useMemo(
    () => overviewTab ? props.primaryLayout : layoutMemoryDependencies(props.primaryLayout, compactAtlas),
    [props.primaryLayout, compactAtlas, overviewTab],
  )
  const lastHandledFocusSeqRef = useRef<number | null>(null)

  const cancelMotionRafs = () => {
    if (dragFrame.current !== null) cancelAnimationFrame(dragFrame.current)
    dragFrame.current = null
    dragPan.current = null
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
    if (next === 'categories' && props.chronologyPane) {
      setAtlasSurface((current) => current === 'index' ? 'map' : current)
    }
  }

  const activeSource: 'primary' | 'merge' = graphSource === 'merge' && props.mergeLayout ? 'merge' : 'primary'
  const graphVisible = tab === 'categories' || tab === 'merge'
  const isDependencyMap = activeSource === 'primary'
  const activeSourceLayout = activeSource === 'merge' && props.mergeLayout
    ? props.mergeLayout
    : props.primaryLayout
  const activeGraphLayout = isDependencyMap ? primaryGraph : activeSourceLayout
  const isAtlas = activeGraphLayout.mode === 'world'
  const sharedClaimId = props.worldSelection?.claimId ?? null
  const hasWorldSelection = props.worldSelection !== undefined
  const claimsByRawId = useMemo(() => hasWorldSelection && !overviewTab
    ? new Map(activeGraphLayout.nodes.map((node) => [node.rawId, node.id]))
    : null, [activeGraphLayout.nodes, overviewTab, hasWorldSelection])
  const selectedNodeId = props.worldSelection
    ? (sharedClaimId === null ? null : claimsByRawId?.get(sharedClaimId) ?? null)
    : localSelectedNodeId
  const selectNode = (node: GraphNodeBox | null) => {
    if (props.worldSelection) props.worldSelection.onChange(node?.rawId ?? null)
    else setLocalSelectedNodeId(node?.id ?? null)
  }

  const fitScale = Math.min(1,
    Math.max(1, viewport.w - 24) / Math.max(1, activeGraphLayout.width),
    Math.max(1, viewport.h - 24) / Math.max(1, activeGraphLayout.height),
  )
  const needsReadableOverview = graphVisible && isAtlas && atlasSurface === 'auto'
    && (fitScale < ATLAS_LABEL_MIN_ZOOM
      || activeGraphLayout.clusters.some(cluster => !atlasTerritoryLabelFits(cluster, fitScale)))
  const showAtlasIndex = graphVisible && isAtlas
    && (atlasSurface === 'index' || (!props.chronologyPane && needsReadableOverview))
  const keepFocusedAtlasSurface = isAtlas && atlasSurface === 'auto'
    ? () => setAtlasSurface(showAtlasIndex ? 'index' : 'map')
    : undefined
  const canvasVisible = graphVisible && !showAtlasIndex
  const atlasOverview = canvasVisible && isAtlas && zoom < ATLAS_DETAIL_ZOOM
  const drawOverviewPaths = atlasOverview && zoom >= ATLAS_LABEL_MIN_ZOOM
  useLayoutEffect(() => {
    const target = pendingAtlasFocus.current
    if (!graphVisible || !target) return
    const element = target === 'search'
      ? stageWrapRef.current?.querySelector<HTMLInputElement>('input[type="search"]')
      : target === 'toggle' ? indexToggleRef.current : stageSvgRef.current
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

  useLayoutEffect(() => {
    const stage = stageWrapRef.current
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
  }, [graphVisible, isAtlas, activeGraphLayout.nodes.length > 0])

  const clampPanToLayout = (
    rawPan: { readonly x: number; readonly y: number },
    curZoom: number,
    layout: MemoryGraphLayout,
  ): { readonly x: number; readonly y: number } => {
    const contentW = layout.width * curZoom
    const contentH = layout.height * curZoom
    const marginX = isDependencyMap ? viewport.w / 2 : 96
    const marginY = isDependencyMap ? viewport.h / 2 : 72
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
    territoryFocus.current = null
    cancelMotionRafs()
    const clamped = clampPanToLayout(nextPan, zoomRef.current, activeGraphLayout)
    panRef.current = clamped
    setPan(clamped)
  }

  const minZoom = Math.min(MIN_ZOOM, fitScale)

  const applyZoomImmediate = (nextZoom: number) => {
    territoryFocus.current = null
    cancelMotionRafs()
    const clampedZoom = clamp(Number(nextZoom.toFixed(2)), minZoom, MAX_ZOOM)
    const ratio = clampedZoom / zoomRef.current
    const centeredPan = {
      x: viewport.w / 2 + (panRef.current.x - viewport.w / 2) * ratio,
      y: viewport.h / 2 + (panRef.current.y - viewport.h / 2) * ratio,
    }
    const clampedPan = clampPanToLayout(centeredPan, clampedZoom, activeGraphLayout)
    zoomRef.current = clampedZoom
    panRef.current = clampedPan
    setZoom(clampedZoom)
    setPan(clampedPan)
  }

  const centerNode = (node: GraphNodeBox, scale: number) => {
    cancelMotionRafs()
    const centered = clampPanToLayout({
      x: viewport.w / 2 - (node.x + node.w / 2) * scale,
      y: viewport.h / 2 - (node.y + node.h / 2) * scale,
    }, scale, activeGraphLayout)
    zoomRef.current = scale
    panRef.current = centered
    setZoom(scale)
    setPan(centered)
  }

  const fitToView = (readableStart: boolean) => {
    cancelMotionRafs()
    const nextZoom = readableStart && isDependencyMap && !isAtlas && fitScale < MIN_ZOOM ? READABLE_ZOOM : fitScale
    const nextPan = {
      x: Math.max(12, (viewport.w - activeGraphLayout.width * nextZoom) / 2),
      y: Math.max(12, (viewport.h - activeGraphLayout.height * nextZoom) / 2),
    }
    zoomRef.current = nextZoom
    panRef.current = nextPan
    setZoom(nextZoom)
    setPan(nextPan)
  }

  useEffect(() => {
    setMatchCursor(null)
  }, [activeGraphLayout])

  const resetCamera = () => {
    territoryFocus.current = null
    if (isAtlas && !props.worldSelection) selectNode(null)
    fitToView(false)
  }

  const showWholeMap = () => {
    pendingAtlasFocus.current = 'canvas'
    setAtlasSurface('map')
    resetCamera()
  }

  const positionTerritory = (cluster: GraphClusterBox) => {
    const usableWidth = viewport.w - 40
    const usableHeight = viewport.h - 40
    const scale = clamp(Math.min(usableWidth / cluster.w, usableHeight / cluster.h), READABLE_ZOOM, 1)
    cancelMotionRafs()
    const nextPan = {
      x: Math.max(20, (viewport.w - cluster.w * scale) / 2) - cluster.x * scale,
      y: Math.max(20, (viewport.h - cluster.h * scale) / 2) - cluster.y * scale,
    }
    zoomRef.current = scale
    panRef.current = nextPan
    setZoom(scale)
    setPan(nextPan)
  }

  const enterTerritory = (cluster: GraphClusterBox) => {
    if (!props.worldSelection && selectedNodeId && !cluster.nodeIds.includes(selectedNodeId)) selectNode(null)
    territoryFocus.current = cluster.id
    positionTerritory(cluster)
    setAtlasSurface('map')
    if (showAtlasIndex) {
      pendingAtlasFocus.current = 'canvas'
    } else {
      stageSvgRef.current?.focus({ preventScroll: true })
    }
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

  const nodeById = useMemo(
    () => new Map<string, GraphNodeBox>(overviewTab ? [] : activeGraphLayout.nodes.map((n) => [n.id, n])),
    [activeGraphLayout.nodes, overviewTab],
  )

  const selectedNode = selectedNodeId ? nodeById.get(selectedNodeId) ?? null : null
  useLayoutEffect(() => {
    if (!graphVisible) return
    const territory = territoryFocus.current && activeGraphLayout.clusters.find(({ id }) => id === territoryFocus.current)
    const firstTerritory = activeGraphLayout.clusters[0]
    if (isAtlas && props.chronologyPane && atlasSurface === 'auto') {
      const stage = stageWrapRef.current
      const shellWidth = shellRef.current?.clientWidth ?? 0
      if (stage?.clientWidth && stage.clientHeight && (stage.clientWidth !== viewport.w || stage.clientHeight !== viewport.h
        || (shellWidth > 0 && compactAtlas !== (shellWidth < ATLAS_COMPACT_WIDTH)))) return
      setAtlasSurface('map')
      if (!selectedNode && !territory && firstTerritory && needsReadableOverview) {
        territoryFocus.current = firstTerritory.id
        positionTerritory(firstTerritory)
        return
      }
    }
    if (selectedNode) centerNode(selectedNode, zoom)
    else if (territory) positionTerritory(territory)
    else fitToView(true)
  }, [activeGraphLayout, viewport, graphVisible, compactAtlas])

  const revealInspector = () => {
    stageWrapRef.current?.scrollIntoView?.({ block: 'start', behavior: 'instant' })
    claimRef.current?.focus({ preventScroll: true })
    claimRef.current?.scrollIntoView?.({ block: 'nearest', behavior: 'instant' })
  }

  const focusSeq = props.focusRequest?.seq ?? null
  const focusRawId = props.focusRequest?.rawId ?? null
  useLayoutEffect(() => {
    if (focusSeq === null || !focusRawId || focusSeq === lastHandledFocusSeqRef.current) return
    if (tab !== 'categories') {
      selectTab('categories')
      return
    }
    const match = primaryGraph.nodes.find((node) => node.rawId === focusRawId)
    lastHandledFocusSeqRef.current = focusSeq
    setNodeQuery('')
    setMatchCursor(null)
    if (!isAtlas || !match) shellRef.current?.scrollIntoView?.({ behavior: 'smooth', block: 'nearest' })
    if (match) {
      const scale = Math.max(zoomRef.current, READABLE_ZOOM)
      rememberTerritory(match)
      if (isAtlas) {
        if (!showAtlasIndex && selectedNodeId === match.id) revealInspector()
        else focusInspectorRef.current = 'reveal'
      }
      selectNode(match)
      centerNode(match, scale)
    }
  }, [focusSeq, focusRawId, tab, primaryGraph])

  const edgesByNode = useMemo(() => {
    const incident = new Map<string, GraphEdgePath[]>()
    if (overviewTab) return incident
    for (const edge of activeGraphLayout.edges) {
      for (const id of new Set([edge.fromId, edge.toId])) {
        const list = incident.get(id)
        if (list) list.push(edge)
        else incident.set(id, [edge])
      }
    }
    return incident
  }, [activeGraphLayout.edges, overviewTab])

  const relatedEdges = selectedNode ? edgesByNode.get(selectedNode.id) ?? [] : []
  const connectedIds = useMemo(() => selectedNode
    ? new Set([selectedNode.id, ...relatedEdges.flatMap((edge) => [edge.fromId, edge.toId])])
    : null, [selectedNode, relatedEdges])
  const followNode = (node: GraphNodeBox) => {
    if (selectedNodeId !== node.id) focusInspectorRef.current = 'follow'
    rememberTerritory(node)
    selectNode(node)
    const scale = Math.max(zoom, READABLE_ZOOM)
    setZoom(scale)
    centerNode(node, scale)
  }
  useLayoutEffect(() => {
    if (showAtlasIndex) return
    if (inspectorRef.current) inspectorRef.current.scrollTop = 0
    const focus = focusInspectorRef.current
    focusInspectorRef.current = null
    if (focus === 'reveal') revealInspector()
    if (focus === 'follow') claimRef.current?.focus({ preventScroll: true })
  }, [selectedNodeId, showAtlasIndex])

  const mermaidSource = useMemo(
    () => tab === 'mermaid' ? generateMemoryMermaid(activeSourceLayout, props.highlightedClaimIds) : '',
    [tab, activeSourceLayout, props.highlightedClaimIds],
  )

  const searchMatches = useMemo(() => {
    const q = nodeQuery.trim().toLowerCase()
    if (!q) return [] as GraphNodeBox[]
    const matches: GraphNodeBox[] = []
    for (const { id } of activeSourceLayout.nodes) {
      const node = nodeById.get(id)
      if (node && (
        node.fullClaim.toLowerCase().includes(q)
        || node.category.toLowerCase().includes(q)
        || node.tag.toLowerCase().includes(q)
        || node.rawId.toLowerCase().includes(q)
      )) matches.push(node)
    }
    return matches
  }, [activeSourceLayout.nodes, nodeById, nodeQuery])

  const searchMatchIds = useMemo(
    () => (searchMatches.length > 0 ? new Set(searchMatches.map((n) => n.id)) : null),
    [searchMatches],
  )

  const centerOnNode = (node: GraphNodeBox) => {
    cancelMotionRafs()
    rememberTerritory(node)
    selectNode(node)
    const curZoom = zoomRef.current
    const cx = node.x + node.w / 2
    const cy = node.y + node.h / 2
    const nextPan = clampPanToLayout(
      {
        x: Math.round(viewport.w / 2 - cx * curZoom),
        y: Math.round(viewport.h / 2 - cy * curZoom),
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
      if (dragOrigin.current?.moving) return
      const svgEl = stageSvgRef.current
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
      setPanning(false)
      minimapDraggingRef.current = false
    }
  }, [canvasVisible, activeGraphLayout, viewport])

  const handlePointerDown = (e: PointerEvent) => {
    if (e.button !== 0 || dragOrigin.current) return
    const target = e.target as Element | null
    if (target?.closest('[data-mg-node="true"]')) return
    cancelMotionRafs()
    const rect = stageSvgRef.current?.getBoundingClientRect()
    dragOrigin.current = {
      id: e.pointerId,
      moving: false,
      x: e.clientX,
      y: e.clientY,
      panX: panRef.current.x,
      panY: panRef.current.y,
      scaleX: rect && rect.width > 0 ? viewport.w / rect.width : 1,
      scaleY: rect && rect.height > 0 ? viewport.h / rect.height : 1,
      lastX: e.clientX,
      lastY: e.clientY,
      lastT: performance.now(),
      vx: 0,
      vy: 0,
    }
  }

  const flushDragPan = () => {
    if (dragFrame.current !== null) cancelAnimationFrame(dragFrame.current)
    dragFrame.current = null
    const nextPan = dragPan.current
    if (!nextPan) return
    dragPan.current = null
    panRef.current = nextPan
    setPan(nextPan)
  }

  const dragTargetPan = (origin: NonNullable<typeof dragOrigin.current>, e: PointerEvent) =>
    clampPanToLayout({
      x: origin.panX + (e.clientX - origin.x) * origin.scaleX,
      y: origin.panY + (e.clientY - origin.y) * origin.scaleY,
    }, zoomRef.current, activeGraphLayout)

  const handlePointerMove = (e: PointerEvent) => {
    const origin = dragOrigin.current
    if (!origin || e.pointerId !== origin.id) return
    if (!origin.moving) {
      if (Math.hypot(e.clientX - origin.x, e.clientY - origin.y) < 3) return
      origin.moving = true
      territoryFocus.current = null
      try { stageSvgRef.current?.setPointerCapture(e.pointerId) } catch { /* ignore */ }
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
    dragPan.current = dragTargetPan(origin, e)
    if (dragFrame.current === null) dragFrame.current = requestAnimationFrame(flushDragPan)
  }

  const handlePointerEnd = (e: PointerEvent) => {
    // Taking capture from the touched territory sends it a bubbling loss event.
    if (e.type === 'lostpointercapture' && e.target !== e.currentTarget) return
    const origin = dragOrigin.current
    if (!origin || e.pointerId !== origin.id) return
    dragOrigin.current = null
    if (!origin.moving) return
    if (e.type === 'pointerup') dragPan.current = dragTargetPan(origin, e)
    flushDragPan()
    setPanning(false)
    try { stageSvgRef.current?.releasePointerCapture(e.pointerId) } catch { /* ignore */ }
    if (e.type === 'pointerup' && performance.now() - origin.lastT < 90) {
      startPanInertia(clamp(origin.vx, -28, 28), clamp(origin.vy, -28, 28))
    }
  }

  const scrubMinimap = (svg: SVGSVGElement, clientX: number, clientY: number) => {
    const rect = svg.getBoundingClientRect()
    if (rect.width <= 0 || rect.height <= 0) return
    const matrix = svg.getScreenCTM?.()
    const point = matrix ? new DOMPoint(clientX, clientY).matrixTransform(matrix.inverse()) : {
      x: (clientX - rect.left) / rect.width * activeGraphLayout.width,
      y: (clientY - rect.top) / rect.height * activeGraphLayout.height,
    }
    const worldX = clamp(point.x, 0, activeGraphLayout.width)
    const worldY = clamp(point.y, 0, activeGraphLayout.height)
    applyPanImmediate({
      x: viewport.w / 2 - worldX * zoomRef.current,
      y: viewport.h / 2 - worldY * zoomRef.current,
    })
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
    if (e.target !== e.currentTarget) return
    if (e.key === '+' || e.key === '=') {
      e.preventDefault()
      applyZoomImmediate(zoomRef.current + ZOOM_STEP)
    } else if (e.key === '-') {
      e.preventDefault()
      applyZoomImmediate(zoomRef.current - ZOOM_STEP)
    } else if (e.key === '0' || e.key === 'Home') {
      e.preventDefault()
      resetCamera()
    } else if (e.key === 'ArrowLeft') {
      e.preventDefault()
      applyPanImmediate(clampPanToLayout({ x: panRef.current.x + viewport.w / 3, y: panRef.current.y }, zoomRef.current, activeGraphLayout))
    } else if (e.key === 'ArrowRight') {
      e.preventDefault()
      applyPanImmediate(clampPanToLayout({ x: panRef.current.x - viewport.w / 3, y: panRef.current.y }, zoomRef.current, activeGraphLayout))
    } else if (e.key === 'ArrowUp') {
      e.preventDefault()
      applyPanImmediate(clampPanToLayout({ x: panRef.current.x, y: panRef.current.y + viewport.h / 3 }, zoomRef.current, activeGraphLayout))
    } else if (e.key === 'ArrowDown') {
      e.preventDefault()
      applyPanImmediate(clampPanToLayout({ x: panRef.current.x, y: panRef.current.y - viewport.h / 3 }, zoomRef.current, activeGraphLayout))
    } else if (e.key === 'Escape' && selectedNodeId !== null) {
      e.preventDefault()
      selectNode(null)
    }
  }

  const viewX = clamp(-pan.x / zoom, 0, activeGraphLayout.width)
  const viewY = clamp(-pan.y / zoom, 0, activeGraphLayout.height)
  const viewportBox = {
    x: viewX,
    y: viewY,
    w: clamp((viewport.w - pan.x) / zoom, viewX, activeGraphLayout.width) - viewX,
    h: clamp((viewport.h - pan.y) / zoom, viewY, activeGraphLayout.height) - viewY,
  }
  const sceneIndex = useMemo(
    () => canvasVisible && isDependencyMap ? indexMemoryGraphScene(activeGraphLayout) : null,
    [activeGraphLayout, canvasVisible, isDependencyMap],
  )
  const visibleScene = useMemo(() => {
    if (!sceneIndex) return activeGraphLayout
    const bounds = {
      left: (-pan.x - CANVAS_OVERSCAN) / zoom,
      top: (-pan.y - CANVAS_OVERSCAN) / zoom,
      right: (viewport.w - pan.x + CANVAS_OVERSCAN) / zoom,
      bottom: (viewport.h - pan.y + CANVAS_OVERSCAN) / zoom,
    }
    return atlasOverview ? { clusters: sceneIndex.visibleClusters(bounds), nodes: [], edges: [] } : sceneIndex.visible(bounds)
  }, [activeGraphLayout, atlasOverview, sceneIndex, pan, viewport, zoom])
  const overviewPaths = useMemo(
    () => drawOverviewPaths ? atlasOverviewPaths(activeGraphLayout, props.highlightedClaimIds) : null,
    [activeGraphLayout, drawOverviewPaths, props.highlightedClaimIds],
  )
  const minimapNodes = useMemo(
    () => canvasVisible && !atlasOverview
      ? activeGraphLayout.nodes.map(({ x, y, w, h }) => `M${x},${y}h${w}v${h}h-${w}z`).join(' ')
      : '',
    [activeGraphLayout.nodes, atlasOverview, canvasVisible],
  )

  const prefix = props.testIdPrefix ?? 'mg'
  const interactive = graphVisible && activeGraphLayout.nodes.length > 0
  const twoColumns = interactive && !showAtlasIndex && (!isAtlas || selectedNode !== null)
  const focusedTerritory = isAtlas && territoryFocus.current
    ? activeGraphLayout.clusters.find(({ id }) => id === territoryFocus.current)
    : undefined
  const rendererTabs = html`
    <button type="button" role="tab" class="mg-seg-btn" data-testid="mg-tab-mermaid"
      aria-selected=${tab === 'mermaid'} onClick=${() => selectTab('mermaid')}>Pele / Mermaid</button>
    <button type="button" role="tab" class="mg-seg-btn" data-testid="mg-tab-tree"
      aria-selected=${tab === 'tree'} onClick=${() => selectTab('tree')}>포메이션 트리</button>
  `

  return html`
    <section ref=${shellRef}
      class=${`mg-shell${isAtlas ? ' mg-shell--atlas' : ''}${props.matrixPane ? ' mg-shell--world-explorer' : ''}`}
      data-testid=${`${prefix}-shell`} aria-label=${props.chronologyPane ? '월드 메모리' : activeGraphLayout.title}>
      <header class="mg-header">
        <div class="mg-heading">
          <h3 class="mg-title">${isAtlas ? props.chronologyPane ? '월드 메모리' : '월드 메모리 지도' : activeGraphLayout.title}</h3>
          <span class="mg-subtitle mono">${activeGraphLayout.subtitle}</span>
        </div>

        <div class=${`mg-segmented${props.chronologyPane ? ' mg-segmented--world' : ''}${props.matrixPane ? ' mg-segmented--matrix' : ''}`} role="tablist" aria-label="메모리 시각화 모드">
          ${props.chronologyPane && html`
            <button type="button" role="tab" class="mg-seg-btn" data-testid="mg-tab-chronology"
              aria-selected=${tab === 'chronology'} onClick=${() => selectTab('chronology')}>연대기</button>
          `}
          ${props.categoryPane && html`
            <button type="button" role="tab" class="mg-seg-btn" data-testid="mg-tab-browse"
              aria-selected=${tab === 'browse'} onClick=${() => selectTab('browse')}>카테고리</button>
          `}
          <button
            type="button"
            role="tab"
            class="mg-seg-btn"
            data-testid="mg-tab-categories"
            aria-selected=${tab === 'categories' || Boolean(props.chronologyPane && (tab === 'mermaid' || tab === 'tree'))}
            onClick=${() => selectTab('categories')}
          >
            ${isAtlas ? '관계도' : html`의존 관계 지도 <span class="mg-seg-count">${props.primaryLayout.stats.nodes}</span>`}
          </button>
          ${props.matrixPane && html`
            <button type="button" role="tab" class="mg-seg-btn" data-testid="mg-tab-matrix"
              aria-selected=${tab === 'matrix'} onClick=${() => selectTab('matrix')}>관계 행렬</button>
          `}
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
          ${!props.chronologyPane && rendererTabs}
        </div>
      </header>

      ${!overviewTab && props.scopeControls}

      ${tab === 'chronology' && props.chronologyPane}
      ${tab === 'browse' && props.categoryPane}
      ${tab === 'matrix' && props.matrixPane}
      ${graphVisible && sharedClaimId !== null && selectedNodeId === null && html`
        <div class="mg-brush-banner" role="status">
          <span>선택한 기억이 현재 지도 범위 밖에 있습니다.</span>
          <button type="button" class="mg-zoom-btn" onClick=${() => props.worldSelection?.onReveal(sharedClaimId)}>지도에 펼치기</button>
        </div>
      `}
      ${props.chronologyPane && !overviewTab && html`
        <div class="mg-segmented mg-world-renderers" role="tablist" aria-label="관계도 렌더링">
          <button type="button" role="tab" class="mg-seg-btn" aria-selected=${tab === 'categories'}
            onClick=${() => selectTab('categories')}>지도</button>
          ${rendererTabs}
        </div>
      `}

      ${showBrushBanner && props.brushRange && html`
        <div class="mg-brush-banner" data-testid="mg-brush-banner" role="status">
          <span>차트 시간 범위 필터 적용 중: <strong class="mono">${formatBrushRangeLabel(props.brushRange)}</strong></span>
          ${props.onClearBrush && html`
            <button type="button" class="mg-zoom-btn" onClick=${props.onClearBrush}>필터 해제</button>
          `}
        </div>
      `}

      ${!overviewTab && activeGraphLayout.notes.map((note, idx) => html`
        <div key=${idx} class="mg-note-banner" role="note">${note}</div>
      `)}

      ${graphVisible && !showAtlasIndex && html`
        <div class="mg-controls-row">
          ${isAtlas ? html`<span class="mg-atlas-caption">
            ${focusedTerritory ? html`<strong>${focusedTerritory.label}</strong>` : html`
              기억 묶음 <strong>${activeGraphLayout.clusters.length.toLocaleString()}</strong>`}
            ${atlasOverview && !drawOverviewPaths && html`<span class="mg-atlas-zoom-hint">확대하면 관계선이 표시됩니다</span>`}
          </span>` : html`
          <div class="mg-cat-chips" role="group" aria-label="카테고리 필터">
            ${props.availableCategories && props.availableCategories.length > 0 && props.onCategoryFilterChange && tab === 'categories' && html`
              <button
                type="button"
                class="mg-cat-chip"
                aria-pressed=${!props.activeCategoryFilter}
                onClick=${() => props.onCategoryFilterChange?.(null)}
              >
                전체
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
          `}

          <div class="mg-zoom-bar" role="group" aria-label="그래프 탐색 및 확대/축소" onFocusIn=${keepFocusedAtlasSurface}>
            ${isAtlas && html`
              <button type="button" class="mg-zoom-btn" ref=${indexToggleRef} onClick=${() => {
                pendingAtlasFocus.current = 'search'
                setAtlasSurface('index')
              }}>묶음 목록</button>
            `}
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
            <button type="button" class="mg-zoom-btn" onClick=${resetCamera}>전체 맞춤</button>
          </div>
        </div>
      `}
      <div class=${twoColumns ? 'mg-content mg-content--interactive' : 'mg-content'}>
      ${graphVisible && html`
        ${activeGraphLayout.nodes.length === 0
          ? html`<div class="mg-empty" role="status">현재 조건에 해당하는 메모리 노드나 병합 이벤트가 없습니다.</div>`
          : html`
              <div class=${showAtlasIndex ? 'mg-stage-wrap mg-stage-wrap--index' : 'mg-stage-wrap'}
                ref=${stageWrapRef}
                role="region"
                aria-label=${showAtlasIndex ? '기억 묶음' : '메모리 그래프 캔버스'}
                onFocusIn=${keepFocusedAtlasSurface}
              >
                ${showAtlasIndex ? html`
                  <div class="mg-atlas-index-wrap" onKeyDown=${(event: KeyboardEvent) => {
                    if (atlasSurface !== 'index' || event.key !== 'Escape') return
                    event.preventDefault()
                    pendingAtlasFocus.current = 'toggle'
                    setAtlasSurface('map')
                  }}>
                    <${AtlasIndex} clusters=${activeGraphLayout.clusters} onEnter=${enterTerritory} onShowMap=${showWholeMap} />
                  </div>
                ` : html`
                <svg
                  ref=${stageSvgRef}
                  class=${`mg-stage-svg${isAtlas ? ' mg-world-map' : ''}${panning ? ' is-panning' : ''}`}
                  viewBox=${`0 0 ${viewport.w} ${viewport.h}`}
                  data-testid="mg-svg-canvas"
                  role="group"
                  aria-label="기억 지도. 방향키로 이동, 더하기와 빼기로 확대 및 축소"
                  tabindex="0"
                  onKeyDown=${handleStageKeyDown}
                  onPointerDown=${handlePointerDown}
                  onPointerMove=${handlePointerMove}
                  onPointerUp=${handlePointerEnd}
                  onPointerCancel=${handlePointerEnd}
                  onLostPointerCapture=${handlePointerEnd}
                  onPointerLeave=${(event: PointerEvent) => {
                    if (!dragOrigin.current?.moving) handlePointerEnd(event)
                  }}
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
                        ${isAtlas
                          ? html`<path d="M1 1.5 6.5 4 1 6.5" fill="none" stroke="currentColor" stroke-width="1.1" stroke-linejoin="round" />`
                          : html`<path d="M 0 1 L 7 4 L 0 7 z" fill="currentColor" />`}
                      </marker>
                    `)}
                  </defs>

                  <g transform=${`translate(${pan.x}, ${pan.y}) scale(${zoom})`}
                    data-testid=${atlasOverview ? 'mg-atlas-overview' : undefined}>
                    ${visibleScene.clusters.map((cluster) => isAtlas ? html`
                      <${AtlasTerritory} key=${cluster.id} cluster=${cluster} overview=${atlasOverview}
                        zoom=${zoom} onEnter=${enterTerritory} />
                    ` : html`
                      <g key=${cluster.id} data-testid="mg-cluster">
                        <rect
                          x=${cluster.x}
                          y=${cluster.y}
                          width=${cluster.w}
                          height=${cluster.h}
                          rx="10"
                          class=${`mg-cluster-box mg-cluster-box--${cluster.tone}`}
                        />
                        ${cluster.label && html`<text x=${cluster.x + 10} y=${cluster.y + 18} class="mg-cluster-title">${cluster.label}</text>`}
                        ${cluster.subtitle && html`<text x=${cluster.x + cluster.w - 14} y=${cluster.y + 22} text-anchor="end" class="mg-cluster-sub">${cluster.subtitle}</text>`}
                      </g>
                    `)}

                    ${overviewPaths && html`
                      <g class="mg-atlas-overview" aria-hidden="true">
                        ${overviewPaths.edges.map(({ key, tone, path, dashed }) => html`
                          <path key=${key} d=${path} class=${`mg-edge--${tone} mg-atlas-overview-links`}
                            stroke-dasharray=${dashed ? '2 3' : undefined} />
                        `)}
                        ${overviewPaths.nodes.map(({ key, tone, path, context }) => html`
                          <path key=${key} d=${path} class=${`mg-atlas-territory--${tone} mg-atlas-overview-marks ${context ? 'is-context' : ''}`} />
                        `)}
                      </g>
                    `}
                    ${!atlasOverview && visibleScene.edges.map((edge) => {
                      const isActive = selectedNode !== null && (edge.fromId === selectedNode.id || edge.toId === selectedNode.id)
                      const isDimmed = selectedNode !== null && !isActive
                      const label = !isDependencyMap || isActive ? edge.label : ''
                      const displayLabel = label.length > 14 ? `${label.slice(0, 13)}…` : label
                      const showLabel = displayLabel && (!isAtlas
                        || !sceneIndex?.visibleNodes(atlasEdgeLabelBounds(edge, displayLabel)).length)
                      return html`
                        <g key=${edge.id} data-testid="mg-edge">
                          <path
                            d=${edge.pathD}
                            class=${`mg-edge-path mg-edge--${edge.tone} ${isActive ? 'is-active' : ''} ${isDimmed ? 'is-dimmed' : ''}`}
                            stroke-dasharray=${edge.dashed ? '6 4' : undefined}
                            marker-end=${edge.kind === 'contradicts' ? undefined : `url(#mg-arrow-${prefix}-${edge.tone})`}
                          />
                          ${showLabel && html`
                            <g transform=${`translate(${edge.labelX}, ${edge.labelY})`} opacity=${isDimmed ? 0.25 : 1}>
                              ${!isAtlas && html`<rect x="-42" y="-10" width="84" height="18" rx="9" class="mg-edge-pill-bg" />`}
                              <text x="0" y=${isAtlas ? ATLAS_EDGE_LABEL_BASELINE : 3} text-anchor="middle"
                                class=${isAtlas ? 'mg-atlas-edge-label' : 'mg-edge-pill-text'}>
                                ${displayLabel}
                              </text>
                            </g>
                          `}
                        </g>
                      `
                    })}

                    ${!atlasOverview && visibleScene.nodes.map((node) => {
                      const isSelected = selectedNode?.id === node.id
                      const isSearchMatch = searchMatchIds !== null && searchMatchIds.has(node.id)
                      const isDimmed = (connectedIds !== null && !connectedIds.has(node.id))
                        || (nodeQuery.trim() !== '' && searchMatchIds !== null && !isSearchMatch)
                      const scopeMatch = props.highlightedClaimIds?.has(node.rawId)
                      const [titleLine1, titleLine2] = splitNodeTitleLines(node.fullClaim, isAtlas ? 23 : isDependencyMap ? 17 : 34)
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
                          tabindex="0"
                          aria-label=${`${node.tag} ${node.category}: ${node.title}${isAtlas && participantCount > 1 ? ` · Keeper ${participantCount}명 공동 기여` : ''}${scopeMatch === undefined ? '' : scopeMatch ? ' · 직접 일치' : ' · 연결된 기억'}`}
                          aria-pressed=${isSelected}
                          class=${`mg-node ${isSelected ? 'is-selected' : ''} ${isSearchMatch ? 'is-matched' : ''} ${isDimmed ? 'is-dimmed' : ''}`}
                          transform=${`translate(${node.x}, ${node.y})`}
                          onClick=${() => toggleNode(node)}
                          onKeyDown=${(ev: KeyboardEvent) => {
                            if (ev.key === 'Enter' || ev.key === ' ') {
                              ev.preventDefault()
                              toggleNode(node)
                            }
                          }}
                        >
                          <rect x="0" y="0" width=${node.w} height=${node.h} rx=${isAtlas ? 0 : 8} class="mg-node-rect" />
                          ${isAtlas ? html`
                            <circle cx="14" cy="11.5" r="2.75" class=${`mg-atlas-category-mark mg-atlas-territory--${nodeTone}`} aria-hidden="true" />
                            ${participantCount > 1 && html`
                              <g class="mg-atlas-contributors" aria-hidden="true" transform=${`translate(${node.w - 25}, 14)`}>
                                <circle cx="-4" cy="0" r="3.5" /><circle cx="2" cy="0" r="3.5" />
                              </g>
                            `}
                          ` : html`<rect x="0" y="0" width="5" height=${node.h} rx="2" class=${`mg-node-accent--${nodeTone}`} />`}
                          <text x=${isAtlas ? 22 : 14} y=${isDependencyMap ? 15 : 20} class="mg-node-tag">
                            ${isAtlas ? node.category.replaceAll('_', ' ') : isDependencyMap ? node.category : `${node.tag} · ${node.category}`}
                          </text>
                          ${!isDependencyMap && html`<text x=${node.w - 10} y="20" text-anchor="end" class="mg-node-badge">${node.badge}</text>`}
                          <text x="14" y=${isDependencyMap ? 33 : 44} class="mg-node-title">${titleLine1}</text>
                          ${titleLine2 && html`<text x="14" y=${isDependencyMap ? 49 : 62} class="mg-node-title">${titleLine2}</text>`}
                          ${!isDependencyMap && html`<text x="14" y="80" class="mg-node-sub">${node.subtitle}</text>`}
                          ${!isDependencyMap && heatLabel && html`
                            <text x=${node.w - 10} y="80" text-anchor="end" class="mg-node-heat">${heatLabel}</text>
                          `}
                        </g>
                      `
                    })}
                  </g>
                </svg>

                <span class="mg-gesture-hint" aria-hidden="true">스와이프 이동 · 핀치/⌘ 확대</span>

                ${!atlasOverview && html`<svg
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
                  <path d=${minimapNodes} class="mg-minimap-node" />
                  ${selectedNode && html`<rect
                    x=${selectedNode.x} y=${selectedNode.y} width=${selectedNode.w} height=${selectedNode.h}
                    class="mg-minimap-node--selected"
                  />`}
                  <rect
                    x=${viewportBox.x}
                    y=${viewportBox.y}
                    width=${viewportBox.w}
                    height=${viewportBox.h}
                    class="mg-minimap-viewport"
                  />
                </svg>`}
                `}
              </div>

              ${showAtlasIndex ? null : isAtlas ? html`
                <div class="mg-legend mg-atlas-legend" aria-label="지도 기호">
                  <span class="mg-legend-item"><i class="mg-atlas-line mg-atlas-line--blue" /> 구체화 · 대체</span>
                  <span class="mg-legend-item"><i class="mg-atlas-line mg-atlas-line--gold" /> 종합</span>
                  <span class="mg-legend-item"><i class="mg-atlas-line mg-atlas-line--conflict" /> 충돌</span>
                  <span class="mg-legend-item"><i class="mg-atlas-line mg-atlas-line--people" /> 여러 Keeper 기여</span>
                </div>
              ` : html`<div class="mg-legend">
                <span class="mg-legend-item"><i class="mg-dot mg-dot--ok" /> 정본 · 관측</span>
                <span class="mg-legend-item"><i class="mg-dot mg-dot--info" /> 유도 · 구체화</span>
                <span class="mg-legend-item"><i class="mg-dot mg-dot--brass" /> 병합 · 흡수 · 종합</span>
                <span class="mg-legend-item"><i class="mg-dot mg-dot--warn" /> 정리 대기 · 관계 미확인</span>
                <span class="mg-legend-item"><i class="mg-dot mg-dot--err" /> 충돌 · 철회 · 근거 상실</span>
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
          selectedId=${selectedNodeId}
          highlightedClaimIds=${props.highlightedClaimIds}
          onSelectNode=${(nid: string) => {
            const node = nodeById.get(nid)
            if (node) followNode(node)
          }}
        />
      `}

      ${selectedNode && !overviewTab && !showAtlasIndex ? html`
        <aside ref=${inspectorRef} class="mg-inspector" data-testid="mg-inspector" aria-label="선택한 메모리 노드 상세">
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
              ${props.onTogglePinnedClaim && selectedNode.kind === 'claim' && html`
                <button type="button" class="mg-cat-chip" data-testid="world-scope-pin"
                  aria-pressed=${props.pinnedClaimIds?.has(selectedNode.rawId) === true}
                  onClick=${() => props.onTogglePinnedClaim?.(selectedNode.rawId)}>
                  기억 고정
                </button>
              `}
              ${props.onSelectForRetract && selectedNode.kind === 'fact' && selectedNode.status !== 'consumed' && html`
                <button
                  type="button"
                  class="mg-link-btn"
                  onClick=${() => props.onSelectForRetract?.(selectedNode.rawId)}
                >
                  철회 대상 선택
                </button>
              `}
              <button type="button" class="mg-zoom-btn" onClick=${() => selectNode(null)}>닫기</button>
            </div>
          </div>

          <p class="mg-inspector-claim" ref=${claimRef} tabindex="-1">${selectedNode.fullClaim}</p>

          ${selectedNode.keepers.length > 0 && html`
            <div class="mg-cat-chips">
              ${selectedNode.keepers.map((k) => html`<${KeeperBadge} key=${k} id=${k} size="sm" />`)}
            </div>
          `}

          <${MemoryEvidence} node=${selectedNode} findClaim=${(id: string) => nodeById.get(`wc:${id}`)} onFollow=${followNode} />

          ${([
            { title: '선행 기억', direction: '←', edges: relatedEdges.filter((edge) => edge.kind !== 'contradicts' && edge.toId === selectedNode.id) },
            { title: '후속 기억', direction: '→', edges: relatedEdges.filter((edge) => edge.kind !== 'contradicts' && edge.fromId === selectedNode.id) },
            { title: '충돌', direction: '↔', edges: relatedEdges.filter((edge) => edge.kind === 'contradicts') },
          ]).map(({ title, direction, edges }) => edges.length > 0 && html`
            <section key=${title} class="mg-relations" aria-label=${title}>
              <h4>${title}</h4>
              <ul>${edges.map((edge) => {
                const otherId = edge.fromId === selectedNode.id ? edge.toId : edge.fromId
                const target = nodeById.get(otherId)
                if (!target) return null
                return html`
                  <li key=${edge.id}>
                    <button type="button" class="mg-link-btn mg-relation" onClick=${() => followNode(target)}>
                      <span class="mg-relation-kind"><span aria-hidden="true">${direction}</span> ${relationLabel(edge)}</span>
                      <span>${target.fullClaim}</span>
                    </button>
                    ${edge.reason && html`<p class="mg-relation-reason">${edge.reason}</p>`}
                  </li>
                `
              })}</ul>
            </section>
          `)}
        </aside>
      ` : interactive && !isAtlas && html`
        <aside class="mg-inspector mg-inspector--empty">기억을 선택하면 연결과 원본 근거가 표시됩니다.</aside>
      `}
      </div>
    </section>
  `
}
