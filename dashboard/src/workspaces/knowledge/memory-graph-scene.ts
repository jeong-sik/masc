import type { GraphBounds, MemoryGraphLayout } from './memory-graph-model'

interface Box {
  readonly bounds: GraphBounds
}

interface Entry<T> extends Box {
  readonly value: T
  readonly order: number
}

type Branch<T> = Box & (
  | { readonly entries: readonly Entry<T>[] }
  | { readonly children: readonly Branch<T>[] }
)

const BRANCH_SIZE = 16

function boundsOfRect({ x, y, w, h }: { x: number; y: number; w: number; h: number }): GraphBounds {
  return { left: x, top: y, right: x + w, bottom: y + h }
}

function intersects(a: GraphBounds, b: GraphBounds): boolean {
  return a.left <= b.right && a.right >= b.left && a.top <= b.bottom && a.bottom >= b.top
}

function contains(outer: GraphBounds, inner: GraphBounds): boolean {
  return outer.left <= inner.left && outer.right >= inner.right
    && outer.top <= inner.top && outer.bottom >= inner.bottom
}

function enclosingBounds(boxes: readonly Box[]): GraphBounds {
  let left = Infinity
  let top = Infinity
  let right = -Infinity
  let bottom = -Infinity
  for (const { bounds } of boxes) {
    left = Math.min(left, bounds.left)
    top = Math.min(top, bounds.top)
    right = Math.max(right, bounds.right)
    bottom = Math.max(bottom, bounds.bottom)
  }
  return { left, top, right, bottom }
}

function pack<T extends Box>(boxes: T[]): { bounds: GraphBounds; items: T[] }[] {
  const groupCount = Math.ceil(boxes.length / BRANCH_SIZE)
  const groupsPerColumn = Math.ceil(Math.sqrt(groupCount))
  const columnSize = groupsPerColumn * BRANCH_SIZE
  // Pack nearby boxes together in two dimensions, from columns of x centers
  // into groups ordered by y center. Draw order is tracked independently.
  boxes.sort((a, b) => (a.bounds.left + a.bounds.right) - (b.bounds.left + b.bounds.right))
  const groups: { bounds: GraphBounds; items: T[] }[] = []
  for (let offset = 0; offset < boxes.length; offset += columnSize) {
    const column = boxes.slice(offset, offset + columnSize)
    column.sort((a, b) => (a.bounds.top + a.bounds.bottom) - (b.bounds.top + b.bounds.bottom))
    for (let start = 0; start < column.length; start += BRANCH_SIZE) {
      const items = column.slice(start, start + BRANCH_SIZE)
      groups.push({ bounds: enclosingBounds(items), items })
    }
  }
  return groups
}

function indexBoxes<T>(values: readonly T[], boundsOf: (value: T) => GraphBounds | undefined) {
  const entries: Entry<T>[] = []
  values.forEach((value, order) => {
    const bounds = boundsOf(value)
    if (bounds) entries.push({ bounds, value, order })
  })
  const all: readonly T[] = entries.length === values.length ? values : entries.map(({ value }) => value)
  let level: Branch<T>[] = pack(entries).map(({ bounds, items }) => ({ bounds, entries: items }))
  while (level.length > 1) {
    level = pack(level).map(({ bounds, items }) => ({ bounds, children: items }))
  }
  const root = level[0]

  return (viewport: GraphBounds): readonly T[] => {
    if (!root || !intersects(root.bounds, viewport)) return []
    if (contains(viewport, root.bounds)) return all
    const matches: Entry<T>[] = []
    const pending = [root]
    while (pending.length > 0) {
      const branch = pending.pop()!
      if (!intersects(branch.bounds, viewport)) continue
      if ('children' in branch) {
        for (const child of branch.children) pending.push(child)
      } else {
        for (const entry of branch.entries) {
          if (intersects(entry.bounds, viewport)) matches.push(entry)
        }
      }
    }
    matches.sort((a, b) => a.order - b.order)
    return matches.map(({ value }) => value)
  }
}

/** Index immutable scene geometry once. Viewport queries preserve SVG draw order. */
export function indexMemoryGraphScene(layout: MemoryGraphLayout) {
  const nodeBounds = new Map(layout.nodes.map((node) => [node.id, boundsOfRect(node)]))
  const findNodes = indexBoxes(layout.nodes, (node) => nodeBounds.get(node.id))
  const findClusters = indexBoxes(layout.clusters, boundsOfRect)
  const findEdges = indexBoxes(layout.edges, (edge) => {
    const from = nodeBounds.get(edge.fromId)
    const to = nodeBounds.get(edge.toId)
    if (!from || !to) return undefined
    // Paths from makeEdgePath include the control points; caller-supplied edges
    // without curve geometry keep the previous endpoint-box behavior.
    return edge.pathBounds ?? enclosingBounds([{ bounds: from }, { bounds: to }])
  })
  return {
    visibleClusters: findClusters,
    visibleNodes: findNodes,
    visible(bounds: GraphBounds) {
      return { nodes: findNodes(bounds), edges: findEdges(bounds), clusters: findClusters(bounds) }
    },
  }
}
