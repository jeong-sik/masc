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
import { useEffect, useLayoutEffect, useMemo, useRef, useState } from 'preact/hooks'
import { injectPeleThemeIntoSvg, resolvePeleThemeVars } from '../../components/common/rich-code-preview'
import { KeeperBadge } from '../../components/keeper-badge'
import { formatBrushRangeLabel, type UPlotBrushRange } from '../../components/primitives/uplot-chart'
import { layoutMemoryDependencies } from './memory-dependency-layout'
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
  readonly highlightedClaimIds?: ReadonlySet<string>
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
  const [tab, setTab] = useState<MemoryGraphTab>(props.defaultTab ?? 'categories')
  const [graphSource, setGraphSource] = useState<'categories' | 'merge'>(
    props.defaultTab === 'merge' && hasMergeTab ? 'merge' : 'categories',
  )
  const [selectedNodeId, setSelectedNodeId] = useState<string | null>(null)
  const [zoom, setZoom] = useState(1)
  const [pan, setPan] = useState<{ readonly x: number; readonly y: number }>({ x: 0, y: 0 })
  const [viewport, setViewport] = useState({ w: STAGE_VIEW_W, h: STAGE_VIEW_H })
  const [panning, setPanning] = useState(false)
  const dragOrigin = useRef<{ x: number; y: number; panX: number; panY: number } | null>(null)
  const shellRef = useRef<HTMLElement | null>(null)
  const stageRef = useRef<HTMLDivElement>(null)
  const inspectorRef = useRef<HTMLElement>(null)
  const claimRef = useRef<HTMLParagraphElement>(null)
  const focusInspectorRef = useRef(false)
  const primaryGraph = useMemo(() => layoutMemoryDependencies(props.primaryLayout), [props.primaryLayout])
  const lastHandledFocusSeqRef = useRef<number | null>(null)

  const selectTab = (next: MemoryGraphTab) => {
    setTab(next)
    if (next === 'categories' || next === 'merge') {
      setGraphSource(next)
    }
  }

  const activeSource: 'primary' | 'merge' = graphSource === 'merge' && props.mergeLayout ? 'merge' : 'primary'
  const graphVisible = tab === 'categories' || tab === 'merge'
  const isDependencyMap = activeSource === 'primary'
  const activeSourceLayout = activeSource === 'merge' && props.mergeLayout
    ? props.mergeLayout
    : props.primaryLayout
  const activeGraphLayout = isDependencyMap ? primaryGraph : activeSourceLayout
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
    }
    measure()
    if (typeof ResizeObserver === 'undefined') return
    const observer = new ResizeObserver(measure)
    observer.observe(stage)
    return () => observer.disconnect()
  }, [graphVisible, activeGraphLayout.nodes.length > 0])

  const centerNode = (node: GraphNodeBox, scale: number) => {
    setPan({
      x: viewport.w / 2 - (node.x + node.w / 2) * scale,
      y: viewport.h / 2 - (node.y + node.h / 2) * scale,
    })
  }

  const fitScale = Math.min(1,
    Math.max(1, viewport.w - 24) / activeGraphLayout.width,
    Math.max(1, viewport.h - 24) / activeGraphLayout.height,
  )
  const minZoom = Math.min(MIN_ZOOM, fitScale)
  const fitToView = (readableStart: boolean) => {
    const nextZoom = readableStart && isDependencyMap && fitScale < MIN_ZOOM ? READABLE_ZOOM : fitScale
    setZoom(nextZoom)
    setPan({
      x: Math.max(12, (viewport.w - activeGraphLayout.width * nextZoom) / 2),
      y: Math.max(12, (viewport.h - activeGraphLayout.height * nextZoom) / 2),
    })
  }

  const nodeById = useMemo(
    () => new Map<string, GraphNodeBox>(activeGraphLayout.nodes.map((n) => [n.id, n])),
    [activeGraphLayout.nodes],
  )

  const selectedNode = selectedNodeId ? nodeById.get(selectedNodeId) ?? null : null
  useLayoutEffect(() => {
    if (selectedNode) centerNode(selectedNode, zoom)
    else fitToView(true)
  }, [activeGraphLayout, viewport])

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
    shellRef.current?.scrollIntoView?.({ behavior: 'smooth', block: 'nearest' })
    if (match) {
      const scale = Math.max(zoom, READABLE_ZOOM)
      setSelectedNodeId(match.id)
      setZoom(scale)
      centerNode(match, scale)
    }
  }, [focusSeq, focusRawId, tab, primaryGraph])

  const edgesByNode = useMemo(() => {
    const incident = new Map<string, GraphEdgePath[]>()
    for (const edge of activeGraphLayout.edges) {
      for (const id of new Set([edge.fromId, edge.toId])) {
        const list = incident.get(id)
        if (list) list.push(edge)
        else incident.set(id, [edge])
      }
    }
    return incident
  }, [activeGraphLayout.edges])

  const relatedEdges = selectedNode ? edgesByNode.get(selectedNode.id) ?? [] : []
  const connectedIds = selectedNode
    ? new Set([selectedNode.id, ...relatedEdges.flatMap((edge) => [edge.fromId, edge.toId])])
    : null
  const followNode = (node: GraphNodeBox) => {
    if (selectedNodeId !== node.id) focusInspectorRef.current = true
    setSelectedNodeId(node.id)
    const scale = Math.max(zoom, READABLE_ZOOM)
    setZoom(scale)
    centerNode(node, scale)
  }
  useLayoutEffect(() => {
    if (inspectorRef.current) inspectorRef.current.scrollTop = 0
    if (focusInspectorRef.current) {
      focusInspectorRef.current = false
      claimRef.current?.focus({ preventScroll: true })
    }
  }, [selectedNodeId])

  const mermaidSource = useMemo(
    () => tab === 'mermaid' ? generateMemoryMermaid(activeSourceLayout, props.highlightedClaimIds) : '',
    [tab, activeSourceLayout, props.highlightedClaimIds],
  )

  const handlePointerDown = (e: PointerEvent) => {
    if (e.button !== 0) return
    const target = e.target as Element | null
    if (target?.closest('[data-mg-node="true"]')) return
    const svg = e.currentTarget as SVGSVGElement
    svg.setPointerCapture?.(e.pointerId)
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

  const handleCanvasKey = (event: KeyboardEvent) => {
    if (event.target !== event.currentTarget) return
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
    setPan((current) => ({ x: current.x + x, y: current.y + y }))
  }

  const handleWheel = (e: WheelEvent) => {
    if (!e.ctrlKey && !e.metaKey) return
    e.preventDefault()
    const delta = e.deltaY < 0 ? ZOOM_STEP : -ZOOM_STEP
    changeZoom(delta)
  }

  const changeZoom = (delta: number) => {
    const next = clamp(zoom + delta, minZoom, MAX_ZOOM)
    const ratio = next / zoom
    setZoom(next)
    setPan({
      x: viewport.w / 2 + (pan.x - viewport.w / 2) * ratio,
      y: viewport.h / 2 + (pan.y - viewport.h / 2) * ratio,
    })
  }

  const handleMinimapClick = (e: MouseEvent) => {
    const svg = e.currentTarget as SVGSVGElement
    const matrix = svg.getScreenCTM()
    if (!matrix) return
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
  const visibleScene = useMemo(() => {
    if (!isDependencyMap) return activeGraphLayout
    const left = (-pan.x - CANVAS_OVERSCAN) / zoom
    const top = (-pan.y - CANVAS_OVERSCAN) / zoom
    const right = (viewport.w - pan.x + CANVAS_OVERSCAN) / zoom
    const bottom = (viewport.h - pan.y + CANVAS_OVERSCAN) / zoom
    const inside = (x: number, y: number, w: number, h: number) =>
      x + w >= left && y + h >= top && x <= right && y <= bottom
    return {
      clusters: activeGraphLayout.clusters.filter(({ x, y, w, h }) => inside(x, y, w, h)),
      nodes: activeGraphLayout.nodes.filter(({ x, y, w, h }) => inside(x, y, w, h)),
      edges: activeGraphLayout.edges.filter(({ fromId, toId }) => {
        const from = nodeById.get(fromId)
        const to = nodeById.get(toId)
        if (!from || !to) return false
        const x = Math.min(from.x, to.x)
        const y = Math.min(from.y, to.y)
        return inside(x, y, Math.max(from.x + from.w, to.x + to.w) - x, Math.max(from.y + from.h, to.y + to.h) - y)
      }),
    }
  }, [activeGraphLayout, isDependencyMap, nodeById, pan, viewport, zoom])
  const minimapNodes = useMemo(
    () => activeGraphLayout.nodes.map(({ x, y, w, h }) => `M${x},${y}h${w}v${h}h-${w}z`).join(' '),
    [activeGraphLayout.nodes],
  )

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
            의존 관계 지도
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

      ${graphVisible && html`
        <div class="mg-controls-row">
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

          <div class="mg-zoom-bar" role="group" aria-label="그래프 확대/축소">
            <button type="button" class="mg-zoom-btn" aria-label="축소" onClick=${() => changeZoom(-ZOOM_STEP)}>−</button>
            <span class="mg-seg-count">${Math.round(zoom * 100)}%</span>
            <button type="button" class="mg-zoom-btn" aria-label="확대" onClick=${() => changeZoom(ZOOM_STEP)}>+</button>
            <button type="button" class="mg-zoom-btn" onClick=${() => fitToView(false)}>전체 맞춤</button>
          </div>
        </div>
      `}
      <div class=${graphVisible && activeGraphLayout.nodes.length > 0 ? 'mg-content mg-content--interactive' : 'mg-content'}>
      ${graphVisible && html`
        ${activeGraphLayout.nodes.length === 0
          ? html`<div class="mg-empty" role="status">현재 조건에 해당하는 메모리 노드나 병합 이벤트가 없습니다.</div>`
          : html`
              <div class="mg-stage-wrap" ref=${stageRef}>
                <svg
                  class=${`mg-stage-svg ${panning ? 'is-panning' : ''}`}
                  viewBox=${`0 0 ${viewport.w} ${viewport.h}`}
                  data-testid="mg-svg-canvas"
                  role="group"
                  aria-label="기억 지도. 방향키로 이동"
                  tabindex="0"
                  onKeyDown=${handleCanvasKey}
                  onPointerDown=${handlePointerDown}
                  onPointerMove=${handlePointerMove}
                  onPointerUp=${handlePointerUp}
                  onPointerCancel=${handlePointerUp}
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
                    ${visibleScene.clusters.map((cluster) => html`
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

                    ${visibleScene.edges.map((edge) => {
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

                    ${visibleScene.nodes.map((node) => {
                      const isSelected = selectedNode?.id === node.id
                      const isDimmed = connectedIds !== null && !connectedIds.has(node.id)
                      const scopeMatch = props.highlightedClaimIds?.has(node.rawId)
                      const [titleLine1, titleLine2] = splitNodeTitleLines(node.fullClaim, isDependencyMap ? 17 : 34)
                      return html`
                        <g
                          key=${node.id}
                          data-mg-node="true"
                          data-testid="mg-node"
                          data-scope-match=${scopeMatch === undefined ? undefined : scopeMatch ? 'direct' : 'context'}
                          role="button"
                          tabindex="0"
                          aria-label=${`${node.tag} ${node.category}: ${node.title}${scopeMatch === undefined ? '' : scopeMatch ? ' · 직접 일치' : ' · 연결된 기억'}`}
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
          layout=${activeSourceLayout}
          selectedId=${selectedNodeId}
          highlightedClaimIds=${props.highlightedClaimIds}
          onSelectNode=${(nid: string) => {
            const node = nodeById.get(nid)
            if (node) followNode(node)
          }}
        />
      `}

      ${selectedNode ? html`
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
              <button type="button" class="mg-zoom-btn" onClick=${() => setSelectedNodeId(null)}>닫기</button>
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
      ` : graphVisible && activeGraphLayout.nodes.length > 0 && html`
        <aside class="mg-inspector mg-inspector--empty">기억을 선택하면 연결과 원본 근거가 표시됩니다.</aside>
      `}
      </div>
    </section>
  `
}
