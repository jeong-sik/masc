import { html } from 'htm/preact'
import { toneForCategory, type GraphClusterBox, type GraphTone, type MemoryGraphLayout } from './memory-graph-model'

export function atlasOverviewPaths(layout: MemoryGraphLayout, matched?: ReadonlySet<string>) {
  const nodes = new Map<string, { tone: GraphTone; context: boolean; parts: string[] }>()
  const edges = new Map<string, { tone: GraphTone; dashed: boolean; parts: string[] }>()
  for (const node of layout.nodes) {
    const tone = toneForCategory(node.category)
    const context = matched !== undefined && !matched.has(node.rawId)
    const key = `${tone}:${context}`
    let path = nodes.get(key)
    if (!path) nodes.set(key, path = { tone, context, parts: [] })
    const x = node.x + node.w * 0.14
    const y = node.y + node.h * 0.47
    path.parts.push(`M${x},${y}h${node.w * 0.68}`)
  }
  for (const edge of layout.edges) {
    const key = `${edge.tone}:${edge.dashed}`
    let path = edges.get(key)
    if (!path) edges.set(key, path = { tone: edge.tone, dashed: edge.dashed, parts: [] })
    path.parts.push(edge.pathD)
  }
  return {
    nodes: [...nodes].map(([key, { tone, context, parts }]) => ({ key, tone, context, path: parts.join(' ') })),
    edges: [...edges].map(([key, { tone, dashed, parts }]) => ({ key, tone, dashed, path: parts.join(' ') })),
  }
}

export function atlasTerritoryLabelFits(cluster: GraphClusterBox, zoom: number): boolean {
  return cluster.w * zoom >= 105 && cluster.h * zoom >= 40
}

export function AtlasTerritory({ cluster, overview, zoom, onEnter }: {
  readonly cluster: GraphClusterBox
  readonly overview: boolean
  readonly zoom: number
  readonly onEnter: (cluster: GraphClusterBox) => void
}) {
  const { x, y, w, h, label, subtitle, tone } = cluster
  const labelUnits = Math.min(60, Math.max(19, 12 / zoom))
  const canShowTitle = !overview || atlasTerritoryLabelFits(cluster, zoom)
  const labelY = Math.max(34, labelUnits * 0.84 + 8)
  const maxLength = Math.max(3, Math.floor((w - Math.max(70, labelUnits * 3.5)) / (labelUnits * 0.8)))
  const title = label.length > maxLength ? `${label.slice(0, maxLength - 1)}…` : label
  return html`
    <g class=${`mg-atlas-territory mg-atlas-territory--${tone}${canShowTitle ? '' : ' is-compressed'}`}
      data-testid="mg-cluster"
      data-territory-id=${cluster.id}
      role=${overview ? 'button' : undefined}
      tabIndex=${overview ? 0 : undefined}
      aria-label=${overview ? `${label}, ${subtitle}` : undefined}
      onClick=${overview ? () => onEnter(cluster) : undefined}
      onKeyDown=${overview ? (event: KeyboardEvent) => {
        if (event.key !== 'Enter' && event.key !== ' ') return
        event.preventDefault()
        event.stopPropagation()
        onEnter(cluster)
      } : undefined}>
      <rect class="mg-atlas-territory-box" x=${x} y=${y} width=${w} height=${h} />
      ${canShowTitle && html`
        <circle class="mg-atlas-category-mark" cx=${x + 19} cy=${y + labelY - labelUnits * 0.34}
          r=${labelUnits * 0.15} aria-hidden="true" />
        <text class="mg-atlas-territory-title" x=${x + 32} y=${y + labelY} style=${{ fontSize: `${labelUnits}px` }}>${title}</text>
        <text class="mg-atlas-territory-count" x=${x + w - 16} y=${y + labelY} text-anchor="end"
          style=${{ fontSize: `${labelUnits * 0.76}px` }}>${subtitle}</text>
        <path class="mg-atlas-territory-rule" d=${`M${x + 16},${y + Math.max(46, labelY + 12)}h${Math.max(0, w - 32)}`} />
      `}
    </g>
  `
}
