import { fireEvent, render } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { AtlasTerritory, atlasOverviewPaths, singleTerritoryOverview } from './memory-atlas-overview'
import { layoutMemoryDependencies } from './memory-dependency-layout'
import { buildWorldRelationGraphLayout, type WorldMemoryEdge } from './memory-graph-model'

const edge = (fromFactId: string, toFactId: string, kind: WorldMemoryEdge['kind']): WorldMemoryEdge => ({
  fromFactId, toFactId, kind, reason: '', createdSeq: null,
})

describe('Atlas relationship overview', () => {
  it('combines close directed endpoints by kind and retains each source record in the count', () => {
    const layout = layoutMemoryDependencies(buildWorldRelationGraphLayout({
      claims: ['first', 'second', 'third', 'fourth'].map((claimId) => ({
        claimId, claim: claimId, category: 'fact', supportingKeepers: [], revision: 1,
        stage: 'canonical', supportCount: 1, scope: 'workspace', facets: [],
      })),
      edges: [
        edge('first', 'third', 'refines'),
        edge('second', 'fourth', 'refines'),
        edge('first', 'fourth', 'supersedes'),
        edge('fourth', 'second', 'refines'),
        edge('second', 'fourth', 'contradicts'),
      ],
    }))
    const nodeIds = new Set(['first', 'second'])
    const nodes = layout.nodes.map((node) => ({
      ...node, w: 10, h: 10, x: nodeIds.has(node.rawId) ? 0 : 200, y: 0,
    }))
    const overview = atlasOverviewPaths({ nodes, edges: layout.edges }, 0.25, new Set(['first']))
    expect(overview.relationCount).toBe(5)
    expect(overview.edges.map(({ kind, count }) => [kind, count]).sort()).toEqual([
      ['contradicts', 1], ['refines', 1], ['refines', 2], ['supersedes', 1],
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

  it('prevents page scroll on held Space repeat without re-entering a territory', () => {
    const layout = layoutMemoryDependencies(buildWorldRelationGraphLayout({
      claims: [{
        claimId: 'first', claim: 'first', category: 'fact', supportingKeepers: [], revision: 1,
        stage: 'canonical', supportCount: 1, scope: 'workspace', facets: [],
      }],
      edges: [],
    }))
    const cluster = layout.clusters[0]!
    const onEnter = vi.fn()
    const { getByTestId, unmount } = render(html`
      <svg>
        <${AtlasTerritory}
          cluster=${cluster}
          shape=${undefined}
          selected=${false}
          overview=${true}
          inTabOrder=${true}
          zoom=${1}
          onEnter=${onEnter}
        />
      </svg>
    `)
    try {
      const territory = getByTestId('mg-cluster')

      const repeatContinued = fireEvent.keyDown(territory, { key: ' ', repeat: true })
      expect(repeatContinued).toBe(false)
      expect(onEnter).not.toHaveBeenCalled()

      const altContinued = fireEvent.keyDown(territory, { key: ' ', altKey: true })
      expect(altContinued).toBe(true)
      expect(onEnter).not.toHaveBeenCalled()

      const spaceContinued = fireEvent.keyDown(territory, { key: ' ' })
      expect(spaceContinued).toBe(false)
      expect(onEnter).toHaveBeenCalledTimes(1)
      expect(onEnter).toHaveBeenCalledWith(cluster)
    } finally {
      unmount()
    }
  })
})
