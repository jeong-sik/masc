import type { GraphClusterBox, MemoryGraphLayout } from './memory-graph-model'

const CORNER_RADIUS = 14
const COLUMN_BLEED = 14
const RING_INSETS = [8, 16]

interface ColumnBounds {
  left: number
  right: number
  bottom: number
}

interface TerritoryBounds {
  readonly cluster: GraphClusterBox
  readonly columns: Map<number, ColumnBounds>
  cardTop: number
}

interface DepthTransition {
  readonly start: number
  readonly end: number
  readonly startY: number
  readonly endY: number
}

export interface AtlasTerritoryShape {
  readonly boundary: string
  readonly rings: readonly string[]
}

function territoryShape({ cluster: { w, h }, columns, cardTop }: TerritoryBounds): AtlasTerritoryShape {
  const spans: ColumnBounds[] = []
  for (const column of [...columns.values()].sort((a, b) => a.left - b.left)) {
    const prior = spans.at(-1)
    // Keep curves in the space between cards, including when columns overlap.
    if (prior && column.left - prior.right <= COLUMN_BLEED * 2) {
      prior.right = Math.max(prior.right, column.right)
      prior.bottom = Math.max(prior.bottom, column.bottom)
    } else {
      spans.push({ ...column })
    }
  }

  const first = spans[0]
  const last = spans.at(-1)
  const leftBottom = Math.min(h, (first?.bottom ?? h) + COLUMN_BLEED)
  const rightBottom = Math.min(h, (last?.bottom ?? h) + COLUMN_BLEED)
  const rounding = Math.min(CORNER_RADIUS, w / 2, leftBottom / 2, rightBottom / 2)
  const topCorner = Math.min(rounding, cardTop)
  const leftCorner = Math.min(rounding, first?.left ?? rounding)
  const rightCorner = Math.min(rounding, last ? w - last.right : rounding)

  const transitions: DepthTransition[] = []
  let shallowestBottom = rightBottom
  for (let index = spans.length - 1; index > 0; index--) {
    const right = spans[index]!
    const left = spans[index - 1]!
    const startY = Math.min(h, right.bottom + COLUMN_BLEED)
    const endY = Math.min(h, left.bottom + COLUMN_BLEED)
    shallowestBottom = Math.min(shallowestBottom, endY)
    if (startY !== endY) transitions.push({ start: right.left - COLUMN_BLEED, end: left.right + COLUMN_BLEED, startY, endY })
  }
  const outerRightClearance = w - (transitions[0]?.start ?? 0)
  const outerLeftClearance = transitions.at(-1)?.end ?? w
  const maxInset = Math.min(w / 2, shallowestBottom / 2, outerRightClearance, outerLeftClearance)
  const ringInsets = RING_INSETS.filter((inset) => inset < maxInset)
  const deepestInset = ringInsets.at(-1) ?? 0
  const leftLimit = Math.max(deepestInset, leftCorner)
  const rightLimit = w - Math.max(deepestInset, rightCorner)

  // Every path has a continuous header and follows the lowest card in each
  // occupied column. For inner rings, move curves toward the deeper side as
  // well as upward so steep sections have room for a visible inset.
  const outline = (inset: number) => {
    const left = inset
    const right = w - inset
    const top = Math.max(inset, topCorner)
    const rightShoulder = w - Math.max(inset, rightCorner)
    const leftShoulder = Math.max(inset, leftCorner)
    const bottomRight = rightBottom - inset
    const bottomLeft = leftBottom - inset
    const path = [
      `M${top},${inset} H${w - top} Q${right},${inset} ${right},${top}`,
      `V${bottomRight - (right - rightShoulder)} Q${right},${bottomRight} ${rightShoulder},${bottomRight}`,
    ]
    for (const [index, transition] of transitions.entries()) {
      const widerToRight = transition.startY > transition.endY
      const available = widerToRight
        ? (transitions[index - 1]?.end ?? rightLimit) - transition.start
        : transition.end - (transitions[index + 1]?.start ?? leftLimit)
      // Two curves bordering the same plateau can each use half its width.
      const offset = Math.min(inset, available / 2) * (widerToRight ? 1 : -1)
      const from = transition.start + offset
      const to = transition.end + offset
      const startY = transition.startY - inset
      const endY = transition.endY - inset
      const midpoint = (from + to) / 2
      path.push(`H${from} C${midpoint},${startY} ${midpoint},${endY} ${to},${endY}`)
    }
    path.push(`H${leftShoulder} Q${left},${bottomLeft} ${left},${bottomLeft - (leftShoulder - left)} V${top} Q${left},${inset} ${top},${inset} Z`)
    return path.join(' ')
  }

  return { boundary: outline(0), rings: ringInsets.map(outline) }
}

/** Returns boundaries and inset rings in each territory's local SVG coordinates. */
export function buildAtlasTerritoryShapes(
  layout: Pick<MemoryGraphLayout, 'nodes' | 'clusters'>,
): ReadonlyMap<string, AtlasTerritoryShape> {
  const territories = new Map<string, TerritoryBounds>()
  for (const cluster of layout.clusters) {
    if (cluster.w > 0 && cluster.h > 0) {
      territories.set(cluster.id, { cluster, columns: new Map(), cardTop: cluster.h })
    }
  }
  for (const node of layout.nodes) {
    const territory = node.clusterId === null ? undefined : territories.get(node.clusterId)
    if (!territory) continue
    const { cluster, columns } = territory
    const left = Math.min(cluster.w, Math.max(0, node.x - cluster.x))
    const right = Math.min(cluster.w, left + node.w)
    const bottom = Math.min(cluster.h, Math.max(0, node.y + node.h - cluster.y))
    const column = columns.get(left)
    if (column) {
      column.right = Math.max(column.right, right)
      column.bottom = Math.max(column.bottom, bottom)
    } else {
      columns.set(left, { left, right, bottom })
    }
    territory.cardTop = Math.min(territory.cardTop, Math.max(0, node.y - cluster.y))
  }
  return new Map([...territories].map(([id, territory]) => [id, territoryShape(territory)]))
}
