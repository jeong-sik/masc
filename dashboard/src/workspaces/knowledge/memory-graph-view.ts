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
import { injectPeleThemeIntoSvg, resolvePeleThemeVars } from '../../components/common/rich-code-preview'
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

interface Pan { readonly x: number; readonly y: number }

function clamp(v: number, lo: number, hi: number): number {
  return Math.max(lo, Math.min(hi, v))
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
        const styledSvg = injectPeleThemeIntoSvg(res?.svg ?? '', resolvePeleThemeVars(hostRef.current))
        if (!styledSvg) {
          setError('Pele 다이어그램 SVG를 생성하지 못했습니다.')
          return
        }
        setSvgMarkup(styledSvg)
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
  const [zoom, setZoom] = useState(1)
  const [pan, setPan] = useState<Pan>({ x: 0, y: 0 })
  const [viewport, setViewport] = useState({ w: STAGE_VIEW_W, h: STAGE_VIEW_H })
  const [compactAtlas, setCompactAtlas] = useState(() => typeof window !== 'undefined' && window.innerWidth < ATLAS_COMPACT_WIDTH)
  const [panning, setPanning] = useState(false)
  const [atlasSurface, setAtlasSurface] = useState<'auto' | 'index' | 'map'>('auto')
  const dragOrigin = useRef<{ id: number; x: number; y: number; pan: Pan; moving: boolean } | null>(null)
  const dragFrame = useRef<number | null>(null)
  const dragPan = useRef<Pan | null>(null)
  const territoryFocus = useRef<string | null>(null)
  const shellRef = useRef<HTMLElement | null>(null)
  const stageRef = useRef<HTMLDivElement>(null)
  const canvasRef = useRef<SVGSVGElement>(null)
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
    Math.max(1, viewport.w - 24) / activeGraphLayout.width,
    Math.max(1, viewport.h - 24) / activeGraphLayout.height,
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
  }, [graphVisible, isAtlas, activeGraphLayout.nodes.length > 0])

  const centerNode = (node: GraphNodeBox, scale: number) => {
    setPan({
      x: viewport.w / 2 - (node.x + node.w / 2) * scale,
      y: viewport.h / 2 - (node.y + node.h / 2) * scale,
    })
  }

  const minZoom = Math.min(MIN_ZOOM, fitScale)
  const fitToView = (readableStart: boolean) => {
    const nextZoom = readableStart && isDependencyMap && !isAtlas && fitScale < MIN_ZOOM ? READABLE_ZOOM : fitScale
    setZoom(nextZoom)
    setPan({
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
    setAtlasSurface('map')
    resetCamera()
  }

  const positionTerritory = (cluster: GraphClusterBox) => {
    const usableWidth = viewport.w - 40
    const usableHeight = viewport.h - 40
    const scale = clamp(Math.min(usableWidth / cluster.w, usableHeight / cluster.h), READABLE_ZOOM, 1)
    setZoom(scale)
    setPan({
      x: Math.max(20, (viewport.w - cluster.w * scale) / 2) - cluster.x * scale,
      y: Math.max(20, (viewport.h - cluster.h * scale) / 2) - cluster.y * scale,
    })
  }

  const enterTerritory = (cluster: GraphClusterBox) => {
    if (!props.worldSelection && selectedNodeId && !cluster.nodeIds.includes(selectedNodeId)) selectNode(null)
    territoryFocus.current = cluster.id
    positionTerritory(cluster)
    setAtlasSurface('map')
    if (showAtlasIndex) {
      pendingAtlasFocus.current = 'canvas'
    } else {
      canvasRef.current?.focus({ preventScroll: true })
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
      const stage = stageRef.current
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
    stageRef.current?.scrollIntoView?.({ block: 'start', behavior: 'instant' })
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
    if (!isAtlas || !match) shellRef.current?.scrollIntoView?.({ behavior: 'smooth', block: 'nearest' })
    if (match) {
      const scale = Math.max(zoom, READABLE_ZOOM)
      rememberTerritory(match)
      if (isAtlas) {
        if (!showAtlasIndex && selectedNodeId === match.id) revealInspector()
        else focusInspectorRef.current = 'reveal'
      }
      selectNode(match)
      setZoom(scale)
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

  const handlePointerDown = (e: PointerEvent) => {
    if (e.button !== 0 || dragOrigin.current) return
    const target = e.target as Element | null
    if (target?.closest('[data-mg-node="true"]')) return
    dragOrigin.current = { id: e.pointerId, x: e.clientX, y: e.clientY, pan, moving: false }
  }

  const flushDragPan = () => {
    if (dragFrame.current !== null) cancelAnimationFrame(dragFrame.current)
    dragFrame.current = null
    if (!dragPan.current) return
    setPan(dragPan.current)
    dragPan.current = null
  }

  const handlePointerMove = (e: PointerEvent) => {
    const origin = dragOrigin.current
    if (!origin || e.pointerId !== origin.id) return
    const dx = e.clientX - origin.x
    const dy = e.clientY - origin.y
    if (!origin.moving) {
      if (Math.hypot(dx, dy) < 3) return
      origin.moving = true
      territoryFocus.current = null
      const svg = e.currentTarget as SVGSVGElement
      svg.setPointerCapture?.(e.pointerId)
      setPanning(true)
    }
    dragPan.current = { x: origin.pan.x + dx, y: origin.pan.y + dy }
    if (dragFrame.current === null) dragFrame.current = requestAnimationFrame(flushDragPan)
  }

  const handlePointerEnd = (e: PointerEvent) => {
    // Taking capture from the touched territory sends it a bubbling loss event.
    if (e.type === 'lostpointercapture' && e.target !== e.currentTarget) return
    const origin = dragOrigin.current
    if (!origin || e.pointerId !== origin.id) return
    if (origin.moving && e.type === 'pointerup') {
      dragPan.current = {
        x: origin.pan.x + e.clientX - origin.x,
        y: origin.pan.y + e.clientY - origin.y,
      }
    }
    dragOrigin.current = null
    flushDragPan()
    setPanning(false)
  }

  useEffect(() => () => {
    if (dragFrame.current !== null) cancelAnimationFrame(dragFrame.current)
  }, [])

  const handleCanvasKey = (event: KeyboardEvent) => {
    if (event.target !== event.currentTarget) return
    if (event.key === 'Home') {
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
    setPan((current) => ({ x: current.x + x, y: current.y + y }))
  }

  const handleWheel = (e: WheelEvent) => {
    if (!e.ctrlKey && !e.metaKey) return
    e.preventDefault()
    const delta = e.deltaY < 0 ? ZOOM_STEP : -ZOOM_STEP
    const point = (e.currentTarget as SVGSVGElement).getBoundingClientRect()
    changeZoom(delta, { x: e.clientX - point.left, y: e.clientY - point.top })
  }

  const changeZoom = (delta: number, anchor: Pan = { x: viewport.w / 2, y: viewport.h / 2 }) => {
    territoryFocus.current = null
    const next = clamp(zoom + delta, minZoom, MAX_ZOOM)
    const ratio = next / zoom
    setZoom(next)
    setPan({
      x: anchor.x + (pan.x - anchor.x) * ratio,
      y: anchor.y + (pan.y - anchor.y) * ratio,
    })
  }

  const handleMinimapClick = (e: MouseEvent) => {
    const svg = e.currentTarget as SVGSVGElement
    const matrix = svg.getScreenCTM()
    if (!matrix) return
    territoryFocus.current = null
    const point = new DOMPoint(e.clientX, e.clientY).matrixTransform(matrix.inverse())
    const worldX = clamp(point.x, 0, activeGraphLayout.width)
    const worldY = clamp(point.y, 0, activeGraphLayout.height)
    setPan({
      x: viewport.w / 2 - worldX * zoom,
      y: viewport.h / 2 - worldY * zoom,
    })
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
    <section ref=${shellRef} class=${`mg-shell ${isAtlas ? 'mg-shell--atlas' : ''}`} data-testid=${`${prefix}-shell`}
      aria-label=${props.chronologyPane ? '월드 메모리' : activeGraphLayout.title}>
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

          <div class="mg-zoom-bar" role="group" aria-label="그래프 확대/축소" onFocusIn=${keepFocusedAtlasSurface}>
            ${isAtlas && html`
              <button type="button" class="mg-zoom-btn" ref=${indexToggleRef} onClick=${() => {
                pendingAtlasFocus.current = 'search'
                setAtlasSurface('index')
              }}>묶음 목록</button>
            `}
            <button type="button" class="mg-zoom-btn" aria-label="축소" onClick=${() => changeZoom(-ZOOM_STEP)}>−</button>
            <span class="mg-seg-count">${Math.round(zoom * 100)}%</span>
            <button type="button" class="mg-zoom-btn" aria-label="확대" onClick=${() => changeZoom(ZOOM_STEP)}>+</button>
            <button type="button" class="mg-zoom-btn" onClick=${resetCamera}>전체 맞춤</button>
          </div>
        </div>
      `}
      <div class=${twoColumns ? 'mg-content mg-content--interactive' : 'mg-content'}>
      ${graphVisible && html`
        ${activeGraphLayout.nodes.length === 0
          ? html`<div class="mg-empty" role="status">현재 조건에 해당하는 메모리 노드나 병합 이벤트가 없습니다.</div>`
          : html`
              <div class=${showAtlasIndex ? 'mg-stage-wrap mg-stage-wrap--index' : 'mg-stage-wrap'} ref=${stageRef}
                onFocusIn=${keepFocusedAtlasSurface}>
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
                  ref=${canvasRef}
                  class=${`mg-stage-svg ${panning ? 'is-panning' : ''}`}
                  viewBox=${`0 0 ${viewport.w} ${viewport.h}`}
                  data-testid="mg-svg-canvas"
                  role="group"
                  aria-label="기억 지도. 방향키로 이동, 더하기와 빼기로 확대 및 축소"
                  tabindex="0"
                  onKeyDown=${handleCanvasKey}
                  onPointerDown=${handlePointerDown}
                  onPointerMove=${handlePointerMove}
                  onPointerUp=${handlePointerEnd}
                  onPointerCancel=${handlePointerEnd}
                  onLostPointerCapture=${handlePointerEnd}
                  onPointerLeave=${(event: PointerEvent) => {
                    if (!dragOrigin.current?.moving) handlePointerEnd(event)
                  }}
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
                      return html`
                        <g key=${edge.id} data-testid="mg-edge">
                          <path
                            d=${edge.pathD}
                            class=${`mg-edge-path mg-edge--${edge.tone} ${isActive ? 'is-active' : ''} ${isDimmed ? 'is-dimmed' : ''}`}
                            stroke-dasharray=${edge.dashed ? '6 4' : undefined}
                            marker-end=${edge.kind === 'contradicts' ? undefined : `url(#mg-arrow-${prefix}-${edge.tone})`}
                          />
                          ${edge.label && (!isDependencyMap || isActive) && html`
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

                    ${!atlasOverview && visibleScene.nodes.map((node) => {
                      const isSelected = selectedNode?.id === node.id
                      const isDimmed = connectedIds !== null && !connectedIds.has(node.id)
                      const scopeMatch = props.highlightedClaimIds?.has(node.rawId)
                      const [titleLine1, titleLine2] = splitNodeTitleLines(node.fullClaim, isAtlas ? 23 : isDependencyMap ? 17 : 34)
                      const nodeTone = isAtlas ? toneForCategory(node.category) : node.tone
                      const participantCount = props.worldParticipants?.get(node.rawId)?.size ?? new Set(node.keepers).size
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
                          class=${`mg-node ${isSelected ? 'is-selected' : ''} ${isDimmed ? 'is-dimmed' : ''}`}
                          transform=${`translate(${node.x}, ${node.y})`}
                          onClick=${() => toggleNode(node)}
                          onKeyDown=${(ev: KeyboardEvent) => {
                            if (ev.key === 'Enter' || ev.key === ' ') {
                              ev.preventDefault()
                              toggleNode(node)
                            }
                          }}
                        >
                          <rect x="0" y="0" width=${node.w} height=${node.h} rx="8" class="mg-node-rect" />
                          ${isAtlas ? html`
                            <rect x="3" y="9" width="3" height=${node.h - 18} rx="1.5" class=${`mg-node-accent--${nodeTone}`} />
                            ${participantCount > 1 && html`
                              <g class="mg-atlas-contributors" aria-hidden="true" transform=${`translate(${node.w - 25}, 14)`}>
                                <circle cx="-4" cy="0" r="3.5" /><circle cx="2" cy="0" r="3.5" />
                              </g>
                            `}
                          ` : html`<rect x="0" y="0" width="5" height=${node.h} rx="2" class=${`mg-node-accent--${nodeTone}`} />`}
                          <text x="14" y=${isDependencyMap ? 15 : 20} class="mg-node-tag">${isDependencyMap ? node.category : `${node.tag} · ${node.category}`}</text>
                          ${!isDependencyMap && html`<text x=${node.w - 10} y="20" text-anchor="end" class="mg-node-badge">${node.badge}</text>`}
                          <text x="14" y=${isDependencyMap ? 33 : 44} class="mg-node-title">${titleLine1}</text>
                          ${titleLine2 && html`<text x="14" y=${isDependencyMap ? 49 : 62} class="mg-node-title">${titleLine2}</text>`}
                          ${!isDependencyMap && html`<text x="14" y="80" class="mg-node-sub">${node.subtitle}</text>`}
                        </g>
                      `
                    })}
                  </g>
                </svg>

                ${!atlasOverview && html`<svg
                  class="mg-minimap"
                  viewBox=${`0 0 ${activeGraphLayout.width} ${activeGraphLayout.height}`}
                  data-testid="mg-minimap"
                  aria-label="그래프 미니맵"
                  onClick=${handleMinimapClick}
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
