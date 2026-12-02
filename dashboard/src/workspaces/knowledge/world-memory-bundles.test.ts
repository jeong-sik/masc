import { describe, expect, it } from 'vitest'
import { buildWorldSynthesisGraphLayout, type WorldMemoryEdge } from './memory-graph-model'
import type { WorldClaimRow } from './types'
import { indexWorldMemoryBundles } from './world-memory-bundles'

function claim(claimId: string, text: string): WorldClaimRow {
  return {
    claimId, claim: text, stage: 'canonical', supportingKeepers: ['atlas'],
    supportCount: 1, hasSourceBound: false, category: 'fact', scope: 'workspace',
    facets: [], revision: 1,
  }
}

function edge(fromFactId: string, toFactId: string, kind: WorldMemoryEdge['kind'] = 'refines'): WorldMemoryEdge {
  return { fromFactId, toFactId, kind, reason: '', createdAt: null, createdSeq: null, actor: null }
}

describe('indexWorldMemoryBundles', () => {
  it('keeps disconnected groups and isolated claims distinct and names a group after a root', () => {
    const layout = buildWorldSynthesisGraphLayout({
      claims: [
        claim('wf-a', 'Refined claim'), claim('wf-z', 'Earlier claim'),
        claim('wf-b', 'Independent claim'), claim('wf-c', 'Other independent claim'),
        claim('wf-d', 'Synthesized claim'), claim('wf-e', 'Synthesis source'),
      ],
      edges: [edge('wf-a', 'wf-z'), edge('wf-d', 'wf-e', 'synthesizes_from')],
      activeConflicts: [],
    })

    const { bundles, bundleByClaim } = indexWorldMemoryBundles(layout)
    expect(bundles).toEqual([
      { id: 'wc:wf-a', label: 'Earlier claim', nodeCount: 2 },
      { id: 'wc:wf-d', label: 'Synthesis source', nodeCount: 2 },
      { id: 'wc:wf-b', label: 'Independent claim', nodeCount: 1 },
      { id: 'wc:wf-c', label: 'Other independent claim', nodeCount: 1 },
    ])
    expect(bundleByClaim).toEqual(new Map([
      ['wf-a', 'wc:wf-a'], ['wf-z', 'wc:wf-a'], ['wf-b', 'wc:wf-b'], ['wf-c', 'wc:wf-c'],
      ['wf-d', 'wc:wf-d'], ['wf-e', 'wc:wf-d'],
    ]))
  })

  it('uses the same identity and label for a cycle in either input order', () => {
    const layout = buildWorldSynthesisGraphLayout({
      claims: [claim('wf-b', 'Claim B'), claim('wf-a', 'Claim A'), claim('wf-c', 'Claim C')],
      edges: [edge('wf-a', 'wf-b'), edge('wf-b', 'wf-c'), edge('wf-c', 'wf-a')],
      activeConflicts: [],
    })

    const result = indexWorldMemoryBundles(layout)
    expect(result.bundles).toEqual([{ id: 'wc:wf-a', label: 'Claim A', nodeCount: 3 }])
    expect(indexWorldMemoryBundles({
      ...layout, nodes: [...layout.nodes].reverse(), edges: [...layout.edges].reverse(),
    })).toEqual(result)
  })

  it('indexes visible conflicts without following edges through hidden claims', () => {
    const layout = buildWorldSynthesisGraphLayout({
      claims: [claim('wf-a', 'Claim A'), claim('wf-b', 'Claim B'), claim('wf-c', 'Claim C')],
      edges: [edge('wf-b', 'wf-a', 'contradicts')],
      activeConflicts: [],
    })
    const conflict = layout.edges[0]!

    const { bundles, bundleByClaim } = indexWorldMemoryBundles({
      ...layout,
      edges: [
        conflict,
        { ...conflict, id: 'missing-a', fromId: 'wc:wf-a', toId: 'wc:wf-hidden' },
        { ...conflict, id: 'missing-c', fromId: 'wc:wf-hidden', toId: 'wc:wf-c' },
      ],
    })
    expect(bundles).toEqual([
      { id: 'wc:wf-a', label: 'Claim A', nodeCount: 2 },
      { id: 'wc:wf-c', label: 'Claim C', nodeCount: 1 },
    ])
    expect(bundleByClaim.get('wf-c')).toBe('wc:wf-c')
    expect(bundleByClaim.has('wf-hidden')).toBe(false)
  })
})
