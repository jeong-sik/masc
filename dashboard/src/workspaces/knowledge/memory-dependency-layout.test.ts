import { describe, expect, it } from 'vitest'
import { layoutMemoryDependencies } from './memory-dependency-layout'
import { buildWorldSynthesisGraphLayout, type WorldMemoryEdge } from './memory-graph-model'

function relation(result: string, source: string, kind: WorldMemoryEdge['kind'] = 'refines'): WorldMemoryEdge {
  return { fromFactId: result, toFactId: source, kind, reason: 'Recorded reason', createdAt: null, createdSeq: null, actor: null }
}

function worldGraph(ids: readonly string[], edges: readonly WorldMemoryEdge[]) {
  return buildWorldSynthesisGraphLayout({
    claims: ids.map((claimId) => ({
      claimId, claim: `Claim ${claimId}`, stage: 'canonical', supportingKeepers: ['atlas'],
      supportCount: 1, hasSourceBound: false, category: 'fact', scope: 'workspace', facets: [], revision: 1,
    })),
    edges,
    activeConflicts: [],
  })
}

describe('World Memory territory layout', () => {
  it('places independent linked territories on a shared shelf and unattached claims in a compact grid', () => {
    const isolatedIds = Array.from({ length: 12 }, (_, index) => `wf-unlinked-${index}`)
    const source = worldGraph(['wf-a', 'wf-b', 'wf-c', 'wf-d', ...isolatedIds], [
      relation('wf-b', 'wf-a'), relation('wf-d', 'wf-c', 'synthesizes_from'),
    ])
    const layout = layoutMemoryDependencies(source)
    const [first, second, isolated] = layout.clusters
    expect(layout.stats.clusters).toBe(3)
    expect(layout.nodes).toHaveLength(source.nodes.length)
    expect(first).toMatchObject({ label: 'Claim wf-a', subtitle: '2건', nodeIds: ['wc:wf-a', 'wc:wf-b'] })
    expect(second).toMatchObject({ label: 'Claim wf-c', subtitle: '2건', nodeIds: ['wc:wf-c', 'wc:wf-d'] })
    expect(first!.y).toBe(second!.y)
    expect(first!.x + first!.w).toBeLessThan(second!.x)
    expect(isolated).toMatchObject({ id: 'territory:isolated', label: '연결 없는 기억', subtitle: '12건' })
    expect(isolated!.nodeIds).toHaveLength(isolatedIds.length)
    expect(isolated!.y).toBeGreaterThan(first!.y + first!.h)

    const nodes = new Map(layout.nodes.map((node) => [node.id, node]))
    for (const territory of layout.clusters) {
      for (const id of territory.nodeIds) {
        const node = nodes.get(id)!
        expect(node.clusterId).toBe(territory.id)
        expect(node.x).toBeGreaterThan(territory.x)
        expect(node.y - territory.y).toBeGreaterThanOrEqual(54)
        expect(node.x + node.w).toBeLessThan(territory.x + territory.w)
        expect(node.y + node.h).toBeLessThan(territory.y + territory.h)
      }
    }
    const isolatedNodes = isolated!.nodeIds.map((id) => nodes.get(id)!)
    expect(new Set(isolatedNodes.map((node) => node.x)).size).toBe(4)
    expect(new Set(isolatedNodes.map((node) => node.y)).size).toBe(3)
    expect(layout.edges.map(({ id, fromId, toId, kind, reason }) => ({ id, fromId, toId, kind, reason })))
      .toEqual(source.edges.map(({ id, fromId, toId, kind, reason }) => ({ id, fromId, toId, kind, reason })))
    for (const edge of layout.edges) {
      const from = nodes.get(edge.fromId)!
      const to = nodes.get(edge.toId)!
      expect(from.x).toBeLessThan(to.x)
      expect(edge.pathD).toContain(`M ${from.x + from.w} ${from.y + from.h / 2} `)
    }
  })

  it('keeps a deep territory at full width and places cyclic and conflict records deterministically', () => {
    const chain = Array.from({ length: 8 }, (_, index) => `wf-chain-${index}`)
    const source = worldGraph([...chain, 'wf-cycle-a', 'wf-cycle-b', 'wf-conflict-a', 'wf-conflict-b'], [
      ...chain.slice(1).map((id, index) => relation(id, chain[index]!)),
      relation('wf-cycle-b', 'wf-cycle-a'), relation('wf-cycle-a', 'wf-cycle-b'),
      relation('wf-conflict-a', 'wf-conflict-b', 'contradicts'),
    ])
    const layout = layoutMemoryDependencies(source)
    const reordered = layoutMemoryDependencies({ ...source, nodes: [...source.nodes].reverse(), edges: [...source.edges].reverse() })
    expect(reordered.clusters).toEqual(layout.clusters)
    expect(reordered.nodes).toEqual(layout.nodes)
    expect(layout.edges).toHaveLength(source.edges.length)

    const nodes = new Map(layout.nodes.map((node) => [node.rawId, node]))
    const chainX = chain.map((id) => nodes.get(id)!.x)
    expect(chainX).toEqual([...chainX].sort((a, b) => a - b))
    expect(new Set(chainX).size).toBe(chain.length)
    const [deep, conflict, cycle] = layout.clusters
    expect(deep!.w).toBeGreaterThan(cycle!.w + conflict!.w)
    expect(deep!.y + deep!.h).toBeLessThan(cycle!.y)
    expect(cycle!.y).toBe(conflict!.y)
    expect(nodes.get('wf-conflict-a')!.x).toBe(nodes.get('wf-conflict-b')!.x)

    const cycleEdges = layout.edges.filter(({ fromId }) => fromId.startsWith('wc:wf-cycle-'))
    const xForNodeId = (id: string) => layout.nodes.find((node) => node.id === id)!.x
    expect(cycleEdges.filter(({ fromId, toId }) => xForNodeId(fromId) > xForNodeId(toId))).toHaveLength(1)
  })

  it('puts equally wide territories side by side on a wide atlas and stacks them on a narrow atlas', () => {
    const chains = Array.from({ length: 8 }, (_, chain) =>
      Array.from({ length: 5 }, (_, rank) => `wf-${chain}-${rank}`))
    const source = worldGraph(chains.flat(), chains.flatMap((chain) =>
      chain.slice(1).map((node, rank) => relation(node, chain[rank]!))))
    const wide = layoutMemoryDependencies(source)
    const narrow = layoutMemoryDependencies(source, true)
    expect(new Set(wide.clusters.map(({ x }) => x)).size).toBeGreaterThan(1)
    expect(new Set(narrow.clusters.map(({ x }) => x)).size).toBe(1)
    expect(wide.height).toBeLessThan(narrow.height)
    expect(wide.clusters.map(({ id, nodeIds }) => ({ id, nodeIds })))
      .toEqual(narrow.clusters.map(({ id, nodeIds }) => ({ id, nodeIds })))
    for (const [index, a] of wide.clusters.entries()) {
      for (const b of wide.clusters.slice(index + 1)) {
        expect(a.x + a.w < b.x || b.x + b.w < a.x || a.y + a.h < b.y || b.y + b.h < a.y).toBe(true)
      }
    }
  })
})
