import { expect, it } from 'vitest'
import { buildAtlasTerritoryShapes } from './memory-atlas-contours'
import { layoutMemoryDependencies } from './memory-dependency-layout'
import { buildWorldSynthesisGraphLayout } from './memory-graph-model'

function atlasLayout() {
  return layoutMemoryDependencies(buildWorldSynthesisGraphLayout({
    claims: ['a', 'b', 'c', 'd', 'e', 'isolated'].map((claimId) => ({
      claimId, claim: claimId, category: 'fact', supportingKeepers: [], revision: 1,
      stage: 'canonical', supportCount: 1, hasSourceBound: false, scope: 'workspace', facets: [],
    })),
    edges: ([['b', 'a'], ['c', 'a'], ['d', 'b'], ['e', 'd']] as const).map(([from, to]) => ({
      fromFactId: from, toFactId: to, kind: 'refines', reason: '', createdAt: null, createdSeq: null, actor: null,
    })),
    activeConflicts: [],
  }))
}

it('follows changes in card depth through the gaps between dependency columns', () => {
  const layout = atlasLayout()
  const cluster = layout.clusters.find(({ id }) => id !== 'territory:isolated')!
  const outline = buildAtlasTerritoryShapes(layout).get(cluster.id)!.boundary
  const byId = new Map(layout.nodes.map((node) => [node.rawId, node]))
  const [first, second, third] = ['a', 'c', 'd'].map((id) => byId.get(id)!)
  const steps = [...outline.matchAll(/H(\d+) C[\d.]+,(\d+) [\d.]+,\d+ (\d+),(\d+)/g)]
  expect(steps).toHaveLength(2)
  for (const [step, right, left] of [[steps[0]!, third!, second!], [steps[1]!, second!, first!]] as const) {
    const [, startX, startY, endX, endY] = step.map(Number)
    expect(startX).toBeLessThan(right.x - cluster.x)
    expect(endX).toBeGreaterThan(left.x + left.w - cluster.x)
    expect(startX).toBeGreaterThan(endX!)
    expect(startY).toBeGreaterThan(right.y + right.h - cluster.y)
    expect(endY).toBeGreaterThan(left.y + left.h - cluster.y)
    expect(Math.max(startY!, endY!)).toBeLessThanOrEqual(cluster.h)
  }
  expect(outline).toMatch(/^M\d+,0 H\d+/)
  expect(buildAtlasTerritoryShapes({
    clusters: layout.clusters.map((item) => ({ ...item, x: item.x + 1000, y: item.y + 500 })),
    nodes: [...layout.nodes].reverse().map((node) => ({ ...node, x: node.x + 1000, y: node.y + 500 })),
  }).get(cluster.id)?.boundary).toBe(outline)
})

it('keeps isolated and empty territory outlines bounded', () => {
  const layout = atlasLayout()
  const isolated = layout.clusters.find(({ id }) => id === 'territory:isolated')!
  const empty = { ...isolated, id: 'empty', w: 1, h: 1, nodeIds: [] }
  const contours = buildAtlasTerritoryShapes({
    nodes: layout.nodes,
    clusters: [...layout.clusters, empty, { ...empty, id: 'collapsed', w: 0 }],
  })
  expect(contours.get(isolated.id)?.boundary).toContain(`Q${isolated.w},0 ${isolated.w},14`)
  expect(contours.get(isolated.id)?.boundary).not.toContain(' C')
  expect(contours.get(empty.id)).toEqual({
    boundary: 'M0.5,0 H0.5 Q1,0 1,0.5 V0.5 Q1,1 0.5,1 H0.5 Q0,1 0,0.5 V0.5 Q0,0 0.5,0 Z',
    rings: [],
  })
  expect(contours.has('collapsed')).toBe(false)
})

it('summarizes thousands of card rows without adding commands for individual cards', () => {
  const layout = atlasLayout()
  const center = layout.nodes.find(({ rawId }) => rawId === 'b')!
  const cluster = layout.clusters.find(({ id }) => id === center.clusterId)!
  const rows = Array.from({ length: 4096 }, (_, row) => ({ ...center, id: `row:${row}`, y: center.y + row * center.h }))
  const h = rows.at(-1)!.y + center.h + 16 - cluster.y
  const { boundary, rings } = buildAtlasTerritoryShapes({
    nodes: [...rows, ...layout.nodes.filter(({ rawId }) => rawId !== 'b' && rawId !== 'c')],
    clusters: [{ ...cluster, h }],
  }).get(cluster.id)!

  const startPoints = (outline: string) => [...outline.matchAll(/H(\d+) C[\d.]+,(\d+)/g)].map(([, x, y]) => ({ x: Number(x), y: Number(y) }))
  const [shallowToDeep, deepToShallow] = startPoints(boundary)
  expect(startPoints(boundary)).toHaveLength(2)
  expect(boundary.length).toBeLessThan(210)
  expect(deepToShallow?.y).toBe(h - 2)
  expect(rings.map(startPoints)).toEqual([8, 16].map((inset) => [
    { x: shallowToDeep!.x - inset, y: shallowToDeep!.y - inset },
    { x: deepToShallow!.x + inset, y: deepToShallow!.y - inset },
  ]))
})
