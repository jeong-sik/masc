import { describe, expect, it } from 'vitest'
import { buildWorldSynthesisGraphLayout, makeEdgePath, type GraphEdgePath } from './memory-graph-model'
import { indexMemoryGraphScene } from './memory-graph-scene'

const worldLayout = buildWorldSynthesisGraphLayout({
  claims: [{
    claimId: 'root', claim: 'Shared claim', stage: 'canonical', supportingKeepers: ['atlas'],
    supportCount: 1, hasSourceBound: false, category: 'fact', scope: 'workspace', facets: [], revision: 1,
  }],
  edges: [],
  activeConflicts: [],
})
const sampleNode = worldLayout.nodes[0]!
const sampleCluster = worldLayout.clusters[0]!

describe('World Memory viewport scene', () => {
  it('queries an arbitrary two-dimensional viewport while preserving draw order', () => {
    const nodes = Array.from({ length: 80 }, (_, i) => ({
      ...sampleNode, id: `claim-${i}`, x: (i % 10) * 30 - 150, y: Math.floor(i / 10) * 30 - 120, w: 10, h: 10,
    })).reverse()
    const clusters = [
      { ...sampleCluster, id: 'overlapping', x: -40, y: -90, w: 160, h: 170 },
      { ...sampleCluster, id: 'outside', x: -150, y: -120, w: 20, h: 20 },
    ]
    const scene = indexMemoryGraphScene({ ...worldLayout, clusters, nodes })

    const visible = scene.visible({ left: -20, top: -20, right: 0, bottom: 0 })
    expect(visible.nodes.map(({ id }) => id)).toEqual(['claim-45', 'claim-44', 'claim-35', 'claim-34'])
    expect(visible.clusters.map(({ id }) => id)).toEqual(['overlapping'])
    expect(scene.visible({ left: -1000, top: -1000, right: 1000, bottom: 1000 }).nodes).toBe(nodes)
    expect(scene.visible({ left: 200, top: 200, right: 220, bottom: 220 })).toEqual({ nodes: [], edges: [], clusters: [] })
  })

  it('keeps an edge whose Bézier curve enters the viewport outside both endpoint boxes', () => {
    const from = { ...sampleNode, id: 'from', x: 0, y: 0, w: 10, h: 10 }
    const to = { ...sampleNode, id: 'to', x: 8, y: 0, w: 10, h: 10 }
    const curve: GraphEdgePath = {
      id: 'curve', fromId: from.id, toId: to.id, kind: 'refines', label: 'Refines', dashed: false, tone: 'info',
      ...makeEdgePath(from, to, true),
    }
    const { pathBounds: _, ...edgeWithoutBounds } = curve
    const scene = indexMemoryGraphScene({
      ...worldLayout, clusters: [], nodes: [from, to],
      edges: [curve, { ...edgeWithoutBounds, id: 'endpoint-box' }, { ...curve, id: 'missing', toId: 'not-in-scene' }],
    })

    const beyondCards = scene.visible({ left: 20, top: 4, right: 21, bottom: 6 })
    expect(beyondCards.nodes).toEqual([])
    expect(beyondCards.edges.map(({ id }) => id)).toEqual(['curve'])
    expect(scene.visible({ left: 8, top: 4, right: 10, bottom: 6 }).edges.map(({ id }) => id))
      .toEqual(['curve', 'endpoint-box'])
  })

  it('reveals Atlas links when both endpoints enter view while retaining overscan cards', () => {
    const from = { ...sampleNode, id: 'from', x: 0, y: 0, w: 10, h: 10 }
    const to = { ...sampleNode, id: 'to', x: 32, y: 0, w: 10, h: 10 }
    const farther = { ...sampleNode, id: 'farther', x: 62, y: 0, w: 10, h: 10 }
    const first: GraphEdgePath = {
      id: 'first', fromId: from.id, toId: to.id, kind: 'refines', label: 'Refines',
      dashed: false, tone: 'info', ...makeEdgePath(from, to, true),
    }
    const offscreen = { ...first, id: 'offscreen', toId: farther.id, ...makeEdgePath(from, farther, true) }
    const reverse = { ...first, id: 'reverse', fromId: to.id, toId: from.id, ...makeEdgePath(to, from, true) }
    const edges = [offscreen, reverse, first]
    const scene = indexMemoryGraphScene({ ...worldLayout, nodes: [from, to, farther], edges })
    const expectedOverscan = { left: -10, top: -10, right: 80, bottom: 20 }
    const firstView = scene.visibleWithEndpoints({ ...expectedOverscan, right: 45 }, expectedOverscan)

    expect(firstView.nodes).toEqual([from, to, farther])
    expect(firstView.edges).toEqual([reverse, first])
    expect(scene.visibleWithEndpoints(expectedOverscan, expectedOverscan).edges).toEqual(edges)
    expect(scene.visibleWithEndpoints({ ...expectedOverscan, top: 8 }, expectedOverscan).edges).toEqual([])
  })
})
