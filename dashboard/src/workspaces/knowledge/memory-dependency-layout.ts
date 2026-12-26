import { makeEdgePath, toneForCategory, type GraphClusterBox, type GraphNode, type GraphNodeBox, type GraphTone, type MemoryGraphLayout, type WorldAtlasPlacementNode, type WorldAtlasPlacementTopology, type WorldMemoryTopology } from './memory-graph-model'
import { WorldAtlasPlacedRelation } from './memory-atlas-relation-path'
import { indexWorldMemoryBundles } from './world-memory-bundles'

const PADDING = 18
const COLUMN_HEADER = 26
const CARD_W = 220
const CARD_H = 58
const COLUMN_GAP = 68
const ROW_GAP = 14
const ISOLATED_COLUMNS = 4
const TERRITORY_HEADER = 56
const TERRITORY_PAD = 16
const TERRITORY_ROW_GAP = 24
const TERRITORY_COLUMN_GAP = 26
const COLUMN_PITCH = CARD_W + COLUMN_GAP
const ROW_PITCH = CARD_H + ROW_GAP

interface RankedNode {
  readonly id: string
  successors?: RankedNode[]
  nextSuccessor: number
  connected: boolean
  discovered: boolean
  ranked: boolean
  rank: number
}

function rankDependencies(layout: Pick<WorldAtlasPlacementTopology, 'mode' | 'edges'>, orderedNodes: readonly Pick<GraphNode, 'id'>[]) {
  const nodes = new Map<string, RankedNode>()
  for (const { id } of orderedNodes) {
    nodes.set(id, { id, nextSuccessor: 0, connected: false, discovered: false, ranked: false, rank: 0 })
  }
  for (const edge of layout.edges) {
    const from = nodes.get(edge.fromId)
    const to = nodes.get(edge.toId)
    if (!from || !to) continue
    from.connected = true
    to.connected = true
    if (edge.kind !== 'contradicts') (from.successors ??= []).push(to)
  }
  if (layout.mode === 'world') {
    for (const { successors } of nodes.values()) {
      // Match the default string sort used for successor IDs.
      successors?.sort((left, right) => {
        if (left.id === right.id) return 0
        return left.id < right.id ? -1 : 1
      })
    }
  }

  // Reverse postorder keeps dependencies in order. A cycle's return edge is
  // still drawn in its recorded direction and does not raise an earlier column.
  const postorder: RankedNode[] = []
  const stack: RankedNode[] = []
  for (const node of nodes.values()) {
    if (!node.connected || node.discovered) continue
    node.discovered = true
    stack.push(node)
    while (stack.length > 0) {
      const frame = stack[stack.length - 1]!
      const next = frame.successors?.[frame.nextSuccessor++]
      if (!next) {
        postorder.push(frame)
        stack.pop()
      } else if (!next.discovered) {
        next.discovered = true
        stack.push(next)
      }
    }
  }

  for (const node of postorder.reverse()) {
    node.ranked = true
    const nextRank = node.rank + 1
    for (const target of node.successors ?? []) {
      if (!target.ranked) target.rank = Math.max(target.rank, nextRank)
    }
  }
  return nodes
}

function routeDependencies(layout: MemoryGraphLayout | WorldMemoryTopology, nodes: readonly GraphNodeBox[]) {
  const nodeById = new Map(nodes.map((node) => [node.id, node]))
  const paths = []
  for (const edge of layout.edges) {
    const from = nodeById.get(edge.fromId)
    const to = nodeById.get(edge.toId)
    if (!from || !to) continue
    paths.push(layout.mode === 'world'
      ? new WorldAtlasPlacedRelation(edge, from, to)
      : { ...edge, ...makeEdgePath(from, to, true) })
  }
  return paths
}

export function placeWorldTerritories<Node extends WorldAtlasPlacementNode>(
  layout: Omit<WorldAtlasPlacementTopology, 'nodes'> & { readonly nodes: readonly Node[] }, compact: boolean,
) {
  const orderedNodes = [...layout.nodes].sort((a, b) => a.id.localeCompare(b.id))
  const ranks = rankDependencies(layout, orderedNodes)
  const { bundles, bundleByClaim } = indexWorldMemoryBundles(layout)
  const columnsByBundle = new Map<string, Node[][]>()
  const isolated: Node[] = []
  for (const node of orderedNodes) {
    const ranked = ranks.get(node.id)
    if (!ranked?.connected) {
      isolated.push(node)
      continue
    }
    const bundleId = bundleByClaim.get(node.rawId)!
    let columns = columnsByBundle.get(bundleId)
    if (!columns) {
      columns = []
      columnsByBundle.set(bundleId, columns)
    }
    const column = columns[ranked.rank] ??= []
    column.push(node)
  }

  const territories: { id: string; label: string; count: number; columns: Node[][]; w: number; h: number; tone: GraphTone }[] = []
  const addTerritory = (id: string, label: string, count: number, columns: Node[][], tone: GraphTone) => {
    const rowCount = columns.reduce((last, column) => Math.max(last, column.length), 0)
    const w = (columns.length - 1) * COLUMN_PITCH + CARD_W + 2 * TERRITORY_PAD
    const h = TERRITORY_HEADER + (rowCount - 1) * ROW_PITCH + CARD_H + TERRITORY_PAD
    territories.push({ id, label, count, columns, w, h, tone })
  }
  for (const bundle of bundles) {
    const columns = columnsByBundle.get(bundle.id)
    if (!columns) continue
    const root = columns[0]?.find((node) => node.title.trim() === bundle.label) ?? columns[0]?.[0]
    addTerritory(`territory:${bundle.id}`, bundle.label, bundle.nodeCount, columns, root ? toneForCategory(root.category) : 'info')
  }
  if (isolated.length > 0) {
    const columnCount = Math.min(ISOLATED_COLUMNS, Math.ceil(Math.sqrt(isolated.length)))
    const columns = Array.from({ length: columnCount }, (): Node[] => [])
    for (const [index, node] of isolated.entries()) columns[index % columnCount]!.push(node)
    addTerritory('territory:isolated', '연결 없는 기억', isolated.length, columns, 'stalled')
  }

  const widths = territories.map(({ w }) => w).sort((a, b) => a - b)
  const typicalWidth = widths[Math.floor((widths.length - 1) / 2)] ?? 0
  const area = territories.reduce((total, { w, h }) => total + (w + TERRITORY_COLUMN_GAP) * (h + TERRITORY_ROW_GAP), 0)
  // A wide map gets multiple familiar-sized territories per row. Long chains
  // can overflow the row target without stretching the rows of shorter groups.
  const targetWidth = Math.max(Math.sqrt(area * (compact ? 0.58 : 2)),
    compact ? typicalWidth : 2 * typicalWidth + TERRITORY_COLUMN_GAP)
  const nodes: (Node & Pick<GraphNodeBox, 'x' | 'y' | 'w' | 'h'> & { readonly clusterId: string })[] = []
  const clusters: GraphClusterBox[] = []
  let width = 0
  let rowX = 0
  let top = PADDING
  let rowHeight = 0
  for (const { id, label, count, columns, w, h, tone } of territories) {
    if (rowX > 0 && rowX + w > targetWidth) {
      top += rowHeight + TERRITORY_ROW_GAP
      rowX = 0
      rowHeight = 0
    }
    const x = PADDING + rowX
    const nodeIds: string[] = []
    columns.forEach((column, rank) => {
      for (const [row, node] of column.entries()) {
        nodes.push({
          ...node, clusterId: id,
          x: x + TERRITORY_PAD + rank * COLUMN_PITCH,
          y: top + TERRITORY_HEADER + row * ROW_PITCH,
          w: CARD_W, h: CARD_H,
        })
        nodeIds.push(node.id)
      }
    })
    clusters.push({
      id, label, subtitle: `${count}건`, tone, pendingMolt: false,
      x, y: top, w, h, nodeIds,
    })
    rowX += w + TERRITORY_COLUMN_GAP
    rowHeight = Math.max(rowHeight, h)
    width = Math.max(width, x + w)
  }
  return { nodes, clusters, width: width + PADDING, height: top + rowHeight + PADDING }
}

export function layoutMemoryDependencies(layout: MemoryGraphLayout | WorldMemoryTopology, compact = false): MemoryGraphLayout {
  if (layout.mode === 'world') {
    if (layout.nodes.length === 0) return { ...layout, nodes: [], edges: [] }
    const placed = placeWorldTerritories(layout, compact)
    return {
      mode: 'world', title: layout.title, subtitle: layout.subtitle, notes: layout.notes,
      ...placed, edges: routeDependencies(layout, placed.nodes),
      stats: { ...layout.stats, clusters: placed.clusters.length },
    }
  }
  if (layout.mode === 'merge' || layout.nodes.length === 0) return layout

  const ranks = rankDependencies(layout, layout.nodes)

  const columns: GraphNodeBox[][] = []
  const disconnected: GraphNodeBox[] = []
  for (const node of layout.nodes) {
    const ranked = ranks.get(node.id)
    if (!ranked?.connected) {
      disconnected.push(node)
      continue
    }
    const column = columns[ranked.rank] ??= []
    column.push(node)
  }

  const nodes: GraphNodeBox[] = []
  const clusters: GraphClusterBox[] = []
  let width = 0
  let height = 0
  const placeColumn = (items: readonly GraphNodeBox[], column: number, y: number, label: string) => {
    const x = PADDING + column * (CARD_W + COLUMN_GAP)
    const bottom = y + COLUMN_HEADER + items.length * (CARD_H + ROW_GAP)
    for (const [row, node] of items.entries()) {
      nodes.push({ ...node, x, y: y + COLUMN_HEADER + row * (CARD_H + ROW_GAP), w: CARD_W, h: CARD_H })
    }
    const w = CARD_W + 16
    clusters.push({
      id: `lane:${y}:${column}`, label, subtitle: '', tone: 'info', pendingMolt: false,
      x: x - 8, y, w, h: bottom - y - 4, nodeIds: items.map((node) => node.id),
    })
    width = Math.max(width, x + CARD_W + PADDING)
    height = Math.max(height, bottom)
  }

  columns.forEach((items, i) => placeColumn(items, i, PADDING, i === 0 && columns.length > 1 ? '기억 관계' : ''))
  const unlinkedTop = height > 0 ? height + ROW_GAP : PADDING
  const isolatedColumnCount = Math.max(3, Math.ceil(Math.sqrt(disconnected.length / 3)))
  const perColumn = Math.ceil(disconnected.length / isolatedColumnCount)
  for (let offset = 0; offset < disconnected.length; offset += perColumn) {
    placeColumn(disconnected.slice(offset, offset + perColumn), offset / perColumn, unlinkedTop,
      offset === 0 ? '표시할 연결이 없는 기억' : '')
  }

  return {
    ...layout, nodes, edges: routeDependencies(layout, nodes), clusters,
    width: width + PADDING, height: height + PADDING,
  }
}
