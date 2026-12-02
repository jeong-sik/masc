import { makeEdgePath, type GraphClusterBox, type GraphNodeBox, type MemoryGraphLayout } from './memory-graph-model'

const PADDING = 18
const COLUMN_HEADER = 26
const CARD_W = 220
const CARD_H = 58
const COLUMN_GAP = 68
const ROW_GAP = 14

export function layoutMemoryDependencies(layout: MemoryGraphLayout): MemoryGraphLayout {
  if (layout.mode === 'merge' || layout.nodes.length === 0) return layout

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

  // Reverse postorder keeps dependencies in order. A cycle's return edge is
  // still drawn in its recorded direction and does not raise an earlier column.
  const postorder: string[] = []
  const discovered = new Set<string>()
  for (const { id } of layout.nodes) {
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

  const nodeById = new Map(nodes.map((node) => [node.id, node]))
  const edges = layout.edges.flatMap((edge) => {
    const from = nodeById.get(edge.fromId)
    const to = nodeById.get(edge.toId)
    return from && to ? [{ ...edge, ...makeEdgePath(from, to, true) }] : []
  })
  return { ...layout, nodes, edges, clusters, width: width + PADDING, height: height + PADDING }
}
