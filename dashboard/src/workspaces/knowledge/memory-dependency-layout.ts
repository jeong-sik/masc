import { makeEdgePath, toneForCategory, type GraphClusterBox, type GraphNodeBox, type GraphTone, type MemoryGraphLayout } from './memory-graph-model'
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

function rankDependencies(layout: MemoryGraphLayout, orderedNodes: readonly GraphNodeBox[]) {
  const nodeIds = new Set(layout.nodes.map((node) => node.id))
  const relatedIds = new Set<string>()
  const successors = new Map<string, string[]>()
  for (const edge of layout.edges) {
    if (!nodeIds.has(edge.fromId) || !nodeIds.has(edge.toId)) continue
    relatedIds.add(edge.fromId)
    relatedIds.add(edge.toId)
    if (edge.kind === 'contradicts') continue
    const outgoing = successors.get(edge.fromId)
    if (outgoing) outgoing.push(edge.toId)
    else successors.set(edge.fromId, [edge.toId])
  }
  if (layout.mode === 'world') {
    for (const targets of successors.values()) targets.sort()
  }

  // Reverse postorder keeps dependencies in order. A cycle's return edge is
  // still drawn in its recorded direction and does not raise an earlier column.
  const postorder: string[] = []
  const discovered = new Set<string>()
  for (const { id } of orderedNodes) {
    if (!relatedIds.has(id) || discovered.has(id)) continue
    discovered.add(id)
    const stack = [{ id, outgoing: (successors.get(id) ?? []).values() }]
    while (stack.length > 0) {
      const frame = stack[stack.length - 1]!
      const next = frame.outgoing.next()
      if (next.done) {
        postorder.push(frame.id)
        stack.pop()
      } else if (!discovered.has(next.value)) {
        discovered.add(next.value)
        stack.push({ id: next.value, outgoing: (successors.get(next.value) ?? []).values() })
      }
    }
  }

  const ranks = new Map<string, number>()
  const ranked = new Set<string>()
  for (const id of postorder.reverse()) {
    ranked.add(id)
    const nextRank = (ranks.get(id) ?? 0) + 1
    for (const target of successors.get(id) ?? []) {
      if (!ranked.has(target)) ranks.set(target, Math.max(ranks.get(target) ?? 0, nextRank))
    }
  }
  return { relatedIds, ranks }
}

function routeDependencies(layout: MemoryGraphLayout, nodes: readonly GraphNodeBox[]) {
  const nodeById = new Map(nodes.map((node) => [node.id, node]))
  return layout.edges.flatMap((edge) => {
    const from = nodeById.get(edge.fromId)
    const to = nodeById.get(edge.toId)
    return from && to ? [{ ...edge, ...makeEdgePath(from, to, true) }] : []
  })
}

function layoutWorldTerritories(layout: MemoryGraphLayout, compact: boolean): MemoryGraphLayout {
  const orderedNodes = [...layout.nodes].sort((a, b) => a.id.localeCompare(b.id))
  const { relatedIds, ranks } = rankDependencies(layout, orderedNodes)
  const { bundles, bundleByClaim } = indexWorldMemoryBundles(layout)
  const columnsByBundle = new Map<string, GraphNodeBox[][]>()
  const isolated: GraphNodeBox[] = []
  for (const node of orderedNodes) {
    if (!relatedIds.has(node.id)) {
      isolated.push(node)
      continue
    }
    const bundleId = bundleByClaim.get(node.rawId)!
    const columns = columnsByBundle.get(bundleId) ?? []
    const column = columns[ranks.get(node.id) ?? 0] ??= []
    column.push(node)
    columnsByBundle.set(bundleId, columns)
  }

  const territories: { id: string; label: string; count: number; columns: GraphNodeBox[][]; w: number; h: number; tone: GraphTone }[] = []
  const addTerritory = (id: string, label: string, count: number, columns: GraphNodeBox[][], tone: GraphTone) => {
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
    const columns = Array.from({ length: columnCount }, (): GraphNodeBox[] => [])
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
  const nodes: GraphNodeBox[] = []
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
  return {
    ...layout, nodes, edges: routeDependencies(layout, nodes), clusters,
    width: width + PADDING, height: top + rowHeight + PADDING,
    stats: { ...layout.stats, clusters: clusters.length },
  }
}

export function layoutMemoryDependencies(layout: MemoryGraphLayout, compact = false): MemoryGraphLayout {
  if (layout.mode === 'merge' || layout.nodes.length === 0) return layout
  if (layout.mode === 'world') return layoutWorldTerritories(layout, compact)

  const { relatedIds, ranks } = rankDependencies(layout, layout.nodes)

  const columns: GraphNodeBox[][] = []
  const disconnected: GraphNodeBox[] = []
  for (const node of layout.nodes) {
    if (!relatedIds.has(node.id)) {
      disconnected.push(node)
      continue
    }
    const rank = ranks.get(node.id) ?? 0
    const column = columns[rank] ??= []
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
