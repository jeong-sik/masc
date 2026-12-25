import type { GraphBounds, GraphEdgePath, GraphNodeBox, MemoryGraphLayout } from './memory-graph-model'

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

export function intersects(a: GraphBounds, b: GraphBounds): boolean {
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
  const buildIntersectingEdges = () => indexBoxes(layout.edges, (edge) => {
    const from = nodeBounds.get(edge.fromId)
    const to = nodeBounds.get(edge.toId)
    if (!from || !to) return undefined
    // Paths from makeEdgePath include the control points; caller-supplied edges
    // without curve geometry keep the previous endpoint-box behavior.
    return edge.pathBounds ?? enclosingBounds([{ bounds: from }, { bounds: to }])
  })
  type OrderedEdge = { readonly edge: GraphEdgePath; readonly order: number }
  const outgoing = new Map<string, Map<string, OrderedEdge[]>>()
  let nextEndpoint = 0
  function warmEndpoints(hasTime: () => boolean): boolean {
    while (nextEndpoint < layout.edges.length && hasTime()) {
      const order = nextEndpoint++
      const edge = layout.edges[order]!
      let targets = outgoing.get(edge.fromId)
      if (!targets) {
        targets = new Map()
        outgoing.set(edge.fromId, targets)
      }
      const pair = targets.get(edge.toId)
      if (pair) pair.push({ edge, order })
      else targets.set(edge.toId, [{ edge, order }])
    }
    return nextEndpoint < layout.edges.length
  }
  let findIntersectingEdges: ReturnType<typeof buildIntersectingEdges> | undefined

  return {
    visibleClusters: findClusters,
    visibleNodes: findNodes,
    warmEndpoints,
    visible(bounds: GraphBounds) {
      const findEdges = findIntersectingEdges ??= buildIntersectingEdges()
      return { nodes: findNodes(bounds), edges: findEdges(bounds), clusters: findClusters(bounds) }
    },
    visibleWithEndpoints(bounds: GraphBounds, overscan: GraphBounds) {
      const endpoints = new Set(findNodes(bounds).map(({ id }) => id))
      warmEndpoints(() => true)
      const visibleEdges: OrderedEdge[] = []
      for (const source of endpoints) {
        const targets = outgoing.get(source)
        if (!targets) continue
        // Query only local endpoints when a hub has many offscreen targets.
        const candidates = targets.size < endpoints.size ? targets.keys() : endpoints
        for (const target of candidates) {
          if (!endpoints.has(target)) continue
          const links = targets.get(target)
          if (!links) continue
          for (const link of links) {
            const pathBounds = link.edge.pathBounds
            if (!pathBounds || intersects(pathBounds, bounds)) visibleEdges.push(link)
          }
        }
      }
      visibleEdges.sort((a, b) => a.order - b.order)
      return {
        nodes: findNodes(overscan),
        edges: visibleEdges.map(({ edge }) => edge),
        clusters: findClusters(overscan),
      }
    },
  }
}

function createPreparedGraph(layout: MemoryGraphLayout) {
  let nodesById: ReadonlyMap<string, GraphNodeBox> | undefined
  let nodeIdsByRawId: ReadonlyMap<string, string> | undefined
  let incidentEdges: ReadonlyMap<string, readonly GraphEdgePath[]> | undefined
  let spatialIndex: ReturnType<typeof indexMemoryGraphScene> | undefined
  let minimapPath: string | undefined
  return {
    get nodesById() {
      return nodesById ??= new Map(layout.nodes.map((node) => [node.id, node]))
    },
    get nodeIdsByRawId() {
      return nodeIdsByRawId ??= new Map(layout.nodes.map((node) => [node.rawId, node.id]))
    },
    get incidentEdges() {
      if (!incidentEdges) {
        const byNode = new Map<string, GraphEdgePath[]>()
        const append = (id: string, edge: GraphEdgePath) => {
          const edges = byNode.get(id)
          if (edges) edges.push(edge)
          else byNode.set(id, [edge])
        }
        for (const edge of layout.edges) {
          append(edge.fromId, edge)
          if (edge.toId !== edge.fromId) append(edge.toId, edge)
        }
        incidentEdges = byNode
      }
      return incidentEdges
    },
    get spatialIndex() {
      return spatialIndex ??= indexMemoryGraphScene(layout)
    },
    get minimapPath() {
      return minimapPath ??= layout.nodes.map(({ x, y, w, h }) => `M${x},${y}h${w}v${h}h-${w}z`).join(' ')
    },
  }
}

const preparedGraphs = new WeakMap<MemoryGraphLayout, ReturnType<typeof createPreparedGraph>>()

/** Keep immutable geometry and indexes available while alternate views are open. */
export function prepareMemoryGraph(layout: MemoryGraphLayout) {
  const cached = preparedGraphs.get(layout)
  if (cached) return cached
  const prepared = createPreparedGraph(layout)
  preparedGraphs.set(layout, prepared)
  return prepared
}
