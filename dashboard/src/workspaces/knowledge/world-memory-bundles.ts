import type { WorldAtlasPlacementEdge, WorldAtlasPlacementNode } from './memory-graph-model'

export interface WorldMemoryBundle {
  readonly id: string
  readonly label: string
  readonly nodeCount: number
}

interface BundleNode {
  readonly node: WorldAtlasPlacementNode
  readonly neighbors: BundleNode[]
  hasIncoming: boolean
}

interface BundleTopology {
  readonly nodes: readonly WorldAtlasPlacementNode[]
  readonly edges: readonly WorldAtlasPlacementEdge[]
}

export interface WorldMemoryBundleIndex {
  readonly bundles: readonly WorldMemoryBundle[]
  readonly bundleByClaim: ReadonlyMap<string, string>
}

const bundleIndexes = new WeakMap<BundleTopology, WorldMemoryBundleIndex>()

export function rememberWorldMemoryBundles(layout: BundleTopology, index: WorldMemoryBundleIndex) {
  if (!bundleIndexes.has(layout)) bundleIndexes.set(layout, index)
}

export function indexWorldMemoryBundles(layout: BundleTopology): WorldMemoryBundleIndex {
  const cached = bundleIndexes.get(layout)
  if (cached) return cached
  const nodes = new Map<string, BundleNode>(layout.nodes.map((node) => [
    node.id, { node, neighbors: [], hasIncoming: false },
  ]))
  for (const edge of layout.edges) {
    const from = nodes.get(edge.fromId)
    const to = nodes.get(edge.toId)
    if (!from || !to) continue
    from.neighbors.push(to)
    to.neighbors.push(from)
    if (edge.kind !== 'contradicts') to.hasIncoming = true
  }

  const visited = new Set<BundleNode>()
  const bundles: WorldMemoryBundle[] = []
  const bundleByClaim = new Map<string, string>()
  for (const seed of nodes.values()) {
    if (visited.has(seed)) continue
    const members = [seed]
    visited.add(seed)
    let first = seed.node
    let firstTitled: WorldAtlasPlacementNode | undefined
    let titledRoot: WorldAtlasPlacementNode | undefined
    // Each discovered neighbor is appended once to the traversal queue.
    for (const member of members) {
      const { node, neighbors, hasIncoming } = member
      if (node.id < first.id) first = node
      if (node.title.trim()) {
        if (!firstTitled || node.id < firstTitled.id) firstTitled = node
        if (!hasIncoming && (!titledRoot || node.id < titledRoot.id)) titledRoot = node
      }
      for (const neighbor of neighbors) {
        if (visited.has(neighbor)) continue
        visited.add(neighbor)
        members.push(neighbor)
      }
    }

    const id = first.id
    const label = (titledRoot ?? firstTitled)?.title.trim() ?? first.rawId
    bundles.push({ id, label, nodeCount: members.length })
    for (const { node } of members) bundleByClaim.set(node.rawId, id)
  }

  bundles.sort((a, b) => b.nodeCount - a.nodeCount || a.id.localeCompare(b.id))
  const index = { bundles, bundleByClaim }
  bundleIndexes.set(layout, index)
  return index
}
