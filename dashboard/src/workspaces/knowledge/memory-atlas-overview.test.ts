import { describe, expect, it } from 'vitest'
import { atlasOverviewPaths, singleTerritoryOverview } from './memory-atlas-overview'
import { layoutMemoryDependencies } from './memory-dependency-layout'
import { buildWorldSynthesisGraphLayout, type WorldMemoryEdge } from './memory-graph-model'

const edge = (fromFactId: string, toFactId: string, kind: WorldMemoryEdge['kind']): WorldMemoryEdge => ({
  fromFactId, toFactId, kind, reason: '', createdAt: null, createdSeq: null, actor: null,
})

describe('Atlas relationship overview', () => {
  it('combines close directed endpoints by kind and retains each source record in the count', () => {
    const layout = layoutMemoryDependencies(buildWorldSynthesisGraphLayout({
      claims: ['first', 'second', 'third', 'fourth'].map((claimId) => ({
        claimId, claim: claimId, category: 'fact', supportingKeepers: [], revision: 1,
        stage: 'canonical', supportCount: 1, hasSourceBound: false, scope: 'workspace', facets: [],
      })),
      edges: [
        edge('first', 'third', 'refines'),
        edge('second', 'fourth', 'refines'),
        edge('first', 'fourth', 'synthesizes_from'),
        edge('fourth', 'second', 'refines'),
        edge('second', 'fourth', 'contradicts'),
      ],
      activeConflicts: [],
    }))
    const nodeIds = new Set(['first', 'second'])
    const nodes = layout.nodes.map((node) => ({
      ...node, w: 10, h: 10, x: nodeIds.has(node.rawId) ? 0 : 200, y: 0,
    }))
    const overview = atlasOverviewPaths({ nodes, edges: layout.edges }, 0.25, new Set(['first']))
    expect(overview.relationCount).toBe(5)
    expect(overview.edges.map(({ kind, count }) => [kind, count]).sort()).toEqual([
      ['contradicts', 1], ['refines', 1], ['refines', 2], ['synthesizes_from', 1],
    ])
    expect(new Set(overview.edges.map(({ path }) => path)).size).toBe(overview.edges.length)
    expect(overview.edges.find(({ kind }) => kind === 'contradicts')?.dashed).toBe(true)
    expect(overview.edges.find(({ count }) => count === 2)?.width).toBeGreaterThan(
      overview.edges.find(({ count }) => count === 1)?.width ?? Infinity,
    )
    expect(overview.nodes.map(({ context }) => context).sort()).toEqual([false, true])

    const compressed = atlasOverviewPaths({ nodes, edges: layout.edges }, 0.01)
    expect(compressed.relationCount).toBe(5)
    expect(compressed.edges).toHaveLength(3)
    expect(compressed.edges.every(({ path }) => path.includes('h') && !path.includes('NaN'))).toBe(true)

    const territory = { ...layout.clusters[0]!, x: 0, w: 240 }
    const projection = singleTerritoryOverview([territory], 320, 0.01)
    expect(projection).toMatchObject({ cluster: territory })
    const expanded = atlasOverviewPaths({ nodes, edges: layout.edges }, 0.01, undefined, projection)
    expect(expanded.relationCount).toBe(5)
    expect(expanded.edges.some(({ path }) => path.includes('Q'))).toBe(true)
    expect(singleTerritoryOverview([territory, { ...territory, id: 'neighbor' }], 320, 0.01)).toBeNull()
  })
})
