import { html } from '../../lib/html'
import { isUnmodifiedKeyDown } from '../../lib/keyboard'
import type { AtlasTerritoryShape } from './memory-atlas-contours'
import {
  toneForCategory,
  type GraphBounds,
  type GraphClusterBox,
  type GraphEdgePath,
  type GraphTone,
  type MemoryGraphLayout,
} from './memory-graph-model'
import type { KeyboardEvent as ReactKeyboardEvent } from 'react'

const CELL_MIN_PX = 24
const READABLE_TERRITORY_PX = 144

interface TerritoryProjection {
  readonly cluster: GraphClusterBox
  readonly width: number
  readonly centerX: number
  readonly scaleX: number
}

export function singleTerritoryOverview(
  clusters: readonly GraphClusterBox[], viewportWidth: number, zoom: number,
): TerritoryProjection | null {
  if (clusters.length !== 1) return null
  const cluster = clusters[0]!
  // A single very tall territory can become a narrow stripe when fitted. Spread
  // its overview horizontally without changing the camera or detail geometry.
  const width = Math.min(READABLE_TERRITORY_PX, viewportWidth / 2) / zoom
  return width > cluster.w ? {
    cluster, width, centerX: cluster.x + cluster.w / 2, scaleX: width / cluster.w,
  } : null
}

export function viewportWithinTerritory(
  bounds: GraphBounds, { centerX, scaleX }: TerritoryProjection,
): GraphBounds {
  return {
    ...bounds,
    left: centerX + (bounds.left - centerX) / scaleX,
    right: centerX + (bounds.right - centerX) / scaleX,
  }
}

export function projectAtlasX(x: number, projection?: TerritoryProjection | null): number {
  return projection ? projection.centerX + (x - projection.centerX) * projection.scaleX : x
}

interface ClusterMark {
  readonly tone: GraphTone
  readonly context: boolean
  xSum: number
  ySum: number
  count: number
}

interface OverviewCell {
  readonly key: string
  readonly marks: Map<string, ClusterMark>
  xSum: number
  ySum: number
  count: number
}

interface RelationBand {
  readonly from: OverviewCell
  readonly to: OverviewCell
  readonly tone: GraphTone
  readonly dashed: boolean
  count: number
}

function relationPath({ from, to }: RelationBand, lane: number, zoom: number, stretched: boolean): string {
  const x = from.xSum / from.count
  const y = from.ySum / from.count
  const toX = to.xSum / to.count
  const toY = to.ySum / to.count
  const distance = Math.hypot(toX - x, toY - y)
  const step = 4 / zoom
  const round = Math.round
  if (distance === 0) return `M${round(x - step)},${round(y + lane * step)}h${round(2 * step)}`
  const spanX = Math.abs(toX - x)
  const spanY = Math.abs(toY - y)
  if (stretched && spanX > step && spanY > 2 * spanX) {
    // Stack links sharing a distant column along the same narrow channel.
    // Direct diagonals would converge into a filled wedge around a busy memory.
    const sx = Math.sign(toX - x)
    const sy = Math.sign(toY - y)
    const radius = Math.min(step * 2, spanX / (3 + 2 * Math.abs(lane)))
    const spine = (x + toX) / 2 + lane * radius * sx
    return [
      `M${round(x)},${round(y)}H${round(spine - radius * sx)}`,
      `Q${round(spine)},${round(y)} ${round(spine)},${round(y + radius * sy)}`,
      `V${round(toY - radius * sy)}`,
      `Q${round(spine)},${round(toY)} ${round(spine + radius * sx)},${round(toY)}H${round(toX)}`,
    ].join('')
  }
  const bend = Math.min(step, distance / 4) * (0.5 + lane)
  const midX = (x + toX) / 2 - (toY - y) * bend / distance
  const midY = (y + toY) / 2 + (toX - x) * bend / distance
  return `M${round(x)},${round(y)}Q${round(midX)},${round(midY)} ${round(toX)},${round(toY)}`
}

export function atlasOverviewPaths(
  scene: Pick<MemoryGraphLayout, 'nodes' | 'edges'>,
  zoom: number,
  matched?: ReadonlySet<string>,
  projection?: TerritoryProjection | null,
) {
  // Snap grid resolution to powers of two so small zoom and pan changes keep the same groups.
  const cellSize = CELL_MIN_PX / 2 ** Math.floor(Math.log2(zoom))
  const cells = new Map<string, OverviewCell>()
  const cellByNode = new Map<string, OverviewCell>()
  for (const node of scene.nodes) {
    const x = projectAtlasX(node.x + node.w / 2, projection)
    const y = node.y + node.h / 2
    const cellKey = `${Math.floor(x / cellSize)},${Math.floor(y / cellSize)}:${node.clusterId ?? ''}`
    let cell = cells.get(cellKey)
    if (!cell) {
      cell = { key: cellKey, xSum: 0, ySum: 0, count: 0, marks: new Map() }
      cells.set(cellKey, cell)
    }
    cellByNode.set(node.id, cell)
    cell.xSum += x
    cell.ySum += y
    cell.count++

    const tone = toneForCategory(node.category)
    const context = matched !== undefined && !matched.has(node.rawId)
    const key = `${tone}:${context}`
    let mark = cell.marks.get(key)
    if (!mark) {
      mark = { tone, context, xSum: 0, ySum: 0, count: 0 }
      cell.marks.set(key, mark)
    }
    mark.xSum += x
    mark.ySum += y
    mark.count++
  }

  const nodes = new Map<string, { tone: GraphTone; context: boolean; parts: string[] }>()
  const markHalfWidth = 2.5 / zoom
  for (const { marks } of cells.values()) {
    for (const [key, { tone, context, xSum, ySum, count }] of marks) {
      let shape = nodes.get(key)
      if (!shape) {
        shape = { tone, context, parts: [] }
        nodes.set(key, shape)
      }
      shape.parts.push(`M${Math.round(xSum / count - markHalfWidth)},${Math.round(ySum / count)}h${Math.round(2 * markHalfWidth)}`)
    }
  }

  const pairs = new Map<string, Map<GraphEdgePath['kind'], RelationBand>>()
  let relationCount = 0
  for (const { fromId, toId, kind, tone, dashed } of scene.edges) {
    const from = cellByNode.get(fromId)
    const to = cellByNode.get(toId)
    if (!from || !to) continue
    relationCount++
    const pairKey = JSON.stringify([from.key, to.key])
    let pair = pairs.get(pairKey)
    if (!pair) {
      pair = new Map()
      pairs.set(pairKey, pair)
    }
    const band = pair.get(kind)
    if (band) band.count++
    else pair.set(kind, { from, to, tone, dashed, count: 1 })
  }
  const edges = [...pairs].flatMap(([key, pair]) =>
    [...pair].map(([kind, band], index) => ({
      key: `${key}:${kind}`,
      kind,
      tone: band.tone,
      dashed: band.dashed,
      count: band.count,
      path: relationPath(band, index - (pair.size - 1) / 2, zoom, projection != null),
      width: Math.min(4, 0.8 + Math.log2(band.count) * 0.6),
    })),
  )
  return {
    relationCount,
    nodes: [...nodes].map(([key, { tone, context, parts }]) => ({ key, tone, context, path: parts.join(' ') })),
    edges,
  }
}

export function atlasTerritoryLabelFits(cluster: GraphClusterBox, zoom: number): boolean {
  return cluster.w * zoom >= 105 && cluster.h * zoom >= 40
}

export function AtlasTerritory({ cluster, shape, selected, overview, overviewWidth, inTabOrder, zoom, onEnter }: {
  readonly cluster: GraphClusterBox
  readonly shape: AtlasTerritoryShape | undefined
  readonly selected: boolean
  readonly overview: boolean
  readonly overviewWidth?: number
  readonly inTabOrder: boolean
  readonly zoom: number
  readonly onEnter: (cluster: GraphClusterBox) => void
}) {
  const { x, y, w, h, label, subtitle, tone } = cluster
  const labelUnits = Math.min(60, Math.max(19, 12 / zoom))
  const canShowTitle = !overview || atlasTerritoryLabelFits(cluster, zoom)
  const labelY = Math.max(34, labelUnits * 0.84 + 8)
  const maxLength = Math.max(3, Math.floor((w - Math.max(70, labelUnits * 3.5)) / (labelUnits * 0.8)))
  const title = label.length > maxLength ? `${label.slice(0, maxLength - 1)}…` : label
  const tabIndex = inTabOrder ? 0 : -1
  const projectedWidth = overviewWidth ?? w
  const projectedX = x + (w - projectedWidth) / 2
  return html`
    <g className=${`mg-atlas-territory mg-atlas-territory--${tone}${canShowTitle ? '' : ' is-compressed'}${selected ? ' has-selection' : ''}`}
      data-testid="mg-cluster"
      data-territory-id=${cluster.id}
      role=${overview ? 'button' : undefined}
      tabIndex=${overview ? tabIndex : undefined}
      aria-label=${overview ? `${label}, ${subtitle}` : undefined}
      onClick=${overview ? () => onEnter(cluster) : undefined}
      onKeyDown=${overview ? (event: ReactKeyboardEvent) => {
        if (!isUnmodifiedKeyDown(event) || (event.key !== 'Enter' && event.key !== ' ')) return
        event.preventDefault()
        event.stopPropagation()
        if (!event.repeat) onEnter(cluster)
      } : undefined}>
      ${shape && html`
        <g transform=${`translate(${projectedX} ${y}) scale(${projectedWidth / w} 1)`}
          className="mg-atlas-territory-land" aria-hidden="true">
          <path className="mg-atlas-territory-boundary" d=${shape.boundary} />
          ${canShowTitle && shape.rings.map((path, index) => html`
            <path key=${index} className="mg-atlas-territory-contour" d=${path} />
          `)}
        </g>
      `}
      <rect className="mg-atlas-territory-hitbox" x=${projectedX} y=${y} width=${projectedWidth} height=${h} />
      ${canShowTitle && html`
        <circle className="mg-atlas-category-mark" cx=${x + 19} cy=${y + labelY - labelUnits * 0.34}
          r=${labelUnits * 0.15} aria-hidden="true" />
        <text className="mg-atlas-territory-title" x=${x + 32} y=${y + labelY} style=${{ fontSize: `${labelUnits}px` }}>${title}</text>
        <text className="mg-atlas-territory-count" x=${x + w - 16} y=${y + labelY} textAnchor="end"
          style=${{ fontSize: `${labelUnits * 0.76}px` }}>${subtitle}</text>
        <path className="mg-atlas-territory-rule" d=${`M${x + 16},${y + Math.max(46, labelY + 12)}h${Math.max(0, w - 32)}`} />
      `}
    </g>
  `
}
