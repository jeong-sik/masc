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
import { resolvePeleThemeVars } from '../../components/common/rich-code-preview'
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
const STAGE_VIEW_W = 920
const STAGE_VIEW_H = 460

function clamp(v: number, lo: number, hi: number): number {
  return Math.max(lo, Math.min(hi, v))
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

function injectPeleVars(svg: string, vars: Record<string, string>): string {
  const decl = Object.entries(vars).map(([k, v]) => `${k}:${v}`).join(';')
  return svg.replace('<svg', `<svg style="${decl}"`)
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
  const [svgMarkup, setSvgMarkup] = useState<string | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [loading, setLoading] = useState(true)
  const [copied, setCopied] = useState(false)

  useEffect(() => {
    let active = true
    setLoading(true)
    setError(null)
    setSvgMarkup(null)

    void import('pele/lazy')
      .then(async (pele) => {
        if (!active) return
        const res = await pele.renderAsync(source)
        if (!active) return
        const rawSvg = res?.svg?.trim() ?? ''
        if (!rawSvg.startsWith('<svg')) {
          setError('Pele 다이어그램 SVG를 생성하지 못했습니다.')
          return
        }
        const themeVars = resolvePeleThemeVars(hostRef.current)
        setSvgMarkup(injectPeleVars(rawSvg, themeVars))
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

  const dataUri = useMemo(
    () => (svgMarkup ? `data:image/svg+xml;charset=utf-8,${encodeURIComponent(svgMarkup)}` : null),
    [svgMarkup],
  )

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

  return html`
    <div ref=${hostRef} class="mg-mermaid-panel" data-testid="mg-mermaid-pane">
      <div class="mg-controls-row">
        <span class="mg-subtitle">Pele 브라우저 Mermaid 렌더러</span>
        <div class="mg-zoom-bar">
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
        <div class="mg-mermaid-stage">
          <img class="mg-mermaid-img" src=${dataUri} alt="Memory Mermaid Diagram" />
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
  const [zoom, setZoom] = useState(1)
  const [pan, setPan] = useState<{ readonly x: number; readonly y: number }>({ x: 0, y: 0 })
  const [panning, setPanning] = useState(false)
  const dragOrigin = useRef<{ x: number; y: number; panX: number; panY: number } | null>(null)
  const shellRef = useRef<HTMLElement | null>(null)
  const zoomRef = useRef(zoom)
  zoomRef.current = zoom
  const primaryLayoutRef = useRef(props.primaryLayout)
  primaryLayoutRef.current = props.primaryLayout
  const graphSourceRef = useRef(graphSource)
  graphSourceRef.current = graphSource
  const lastHandledFocusSeqRef = useRef<number | null>(null)
  const skipNextFitRef = useRef(false)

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

  // External focus sync (versioned request: fires ONLY on a new seq, never fights zoom/pan/selection)
  const focusSeq = props.focusRequest?.seq ?? null
  const focusRawId = props.focusRequest?.rawId ?? null
  useEffect(() => {
    if (focusSeq === null || !focusRawId || focusSeq === lastHandledFocusSeqRef.current) return
    lastHandledFocusSeqRef.current = focusSeq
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
      setPan({ x: Math.round(STAGE_VIEW_W / 2 - cx * curZoom), y: Math.round(STAGE_VIEW_H / 2 - cy * curZoom) })
    }
  }, [focusSeq, focusRawId])

  // Fit graph nicely whenever layout dimensions or mode change
  const fitToView = (layout: MemoryGraphLayout) => {
    const scaleX = (STAGE_VIEW_W - 24) / Math.max(1, layout.width)
    const scaleY = (STAGE_VIEW_H - 24) / Math.max(1, layout.height)
    const nextZoom = clamp(Number(Math.min(1, scaleX, scaleY).toFixed(2)), MIN_ZOOM, 1)
    setZoom(nextZoom)
    setPan({
      x: Math.round(Math.max(12, (STAGE_VIEW_W - layout.width * nextZoom) / 2)),
      y: Math.round(Math.max(12, (STAGE_VIEW_H - layout.height * nextZoom) / 2)),
    })
  }

  useEffect(() => {
    if (skipNextFitRef.current) {
      skipNextFitRef.current = false
      return
    }
    fitToView(activeGraphLayout)
  }, [activeGraphLayout.mode, activeGraphLayout.width, activeGraphLayout.height])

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

  const handlePointerDown = (e: PointerEvent) => {
    if (e.button !== 0) return
    const target = e.target as Element | null
    if (target?.closest('[data-mg-node="true"]')) return
    setPanning(true)
    dragOrigin.current = { x: e.clientX, y: e.clientY, panX: pan.x, panY: pan.y }
  }

  const handlePointerMove = (e: PointerEvent) => {
    if (!dragOrigin.current) return
    const dx = e.clientX - dragOrigin.current.x
    const dy = e.clientY - dragOrigin.current.y
    setPan({ x: dragOrigin.current.panX + dx, y: dragOrigin.current.panY + dy })
  }

  const handlePointerUp = () => {
    dragOrigin.current = null
    setPanning(false)
  }

  const handleWheel = (e: WheelEvent) => {
    if (!e.ctrlKey && !e.metaKey) return
    e.preventDefault()
    const delta = e.deltaY < 0 ? ZOOM_STEP : -ZOOM_STEP
    setZoom((z) => clamp(Number((z + delta).toFixed(2)), MIN_ZOOM, MAX_ZOOM))
  }

  const handleMinimapClick = (e: MouseEvent) => {
    const svg = e.currentTarget as SVGSVGElement
    const rect = svg.getBoundingClientRect()
    if (rect.width <= 0 || rect.height <= 0) return
    const rx = (e.clientX - rect.left) / rect.width
    const ry = (e.clientY - rect.top) / rect.height
    const worldX = rx * activeGraphLayout.width
    const worldY = ry * activeGraphLayout.height
    setPan({
      x: Math.round(STAGE_VIEW_W / 2 - worldX * zoom),
      y: Math.round(STAGE_VIEW_H / 2 - worldY * zoom),
    })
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

          <div class="mg-zoom-bar" role="group" aria-label="그래프 확대/축소">
            <button type="button" class="mg-zoom-btn" aria-label="축소" onClick=${() => setZoom((z) => clamp(Number((z - ZOOM_STEP).toFixed(2)), MIN_ZOOM, MAX_ZOOM))}>−</button>
            <span class="mg-seg-count">${Math.round(zoom * 100)}%</span>
            <button type="button" class="mg-zoom-btn" aria-label="확대" onClick=${() => setZoom((z) => clamp(Number((z + ZOOM_STEP).toFixed(2)), MIN_ZOOM, MAX_ZOOM))}>+</button>
            <button type="button" class="mg-zoom-btn" onClick=${() => fitToView(activeGraphLayout)}>맞춤</button>
          </div>
        </div>

        ${activeGraphLayout.nodes.length === 0
          ? html`<div class="mg-empty" role="status">현재 조건에 해당하는 메모리 노드나 병합 이벤트가 없습니다.</div>`
          : html`
              <div class="mg-stage-wrap">
                <svg
                  class=${`mg-stage-svg ${panning ? 'is-panning' : ''}`}
                  viewBox=${`0 0 ${STAGE_VIEW_W} ${STAGE_VIEW_H}`}
                  data-testid="mg-svg-canvas"
                  onPointerDown=${handlePointerDown}
                  onPointerMove=${handlePointerMove}
                  onPointerUp=${handlePointerUp}
                  onPointerLeave=${handlePointerUp}
                  onWheel=${handleWheel}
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
                      const isDimmed = connectedIds !== null && !connectedIds.has(node.id)
                      const [titleLine1, titleLine2] = splitNodeTitleLines(node.fullClaim, 34)
                      return html`
                        <g
                          key=${node.id}
                          data-mg-node="true"
                          data-testid="mg-node"
                          role="button"
                          tabindex="0"
                          aria-label=${`${node.tag} ${node.category}: ${node.title}`}
                          aria-pressed=${isSelected}
                          class=${`mg-node ${isSelected ? 'is-selected' : ''} ${isDimmed ? 'is-dimmed' : ''}`}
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
                        </g>
                      `
                    })}
                  </g>
                </svg>

                <svg
                  class="mg-minimap"
                  viewBox=${`0 0 ${activeGraphLayout.width} ${activeGraphLayout.height}`}
                  data-testid="mg-minimap"
                  aria-label="그래프 미니맵"
                  onClick=${handleMinimapClick}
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
