import { expect, it } from 'vitest'
import { planAtlasEdgeLabels } from './memory-atlas-edge-labels'
import { buildWorldSynthesisGraphLayout, type GraphEdgePath } from './memory-graph-model'
import { indexMemoryGraphScene } from './memory-graph-scene'

it('admits only readable selected labels, prioritizing conflict and warning text at shared anchors', () => {
  const layout = buildWorldSynthesisGraphLayout({
    claims: [{
      claimId: 'claim', claim: 'A nearby memory', stage: 'canonical', category: 'fact',
      supportingKeepers: [], supportCount: 1, hasSourceBound: false, scope: 'workspace', facets: [], revision: 1,
    }],
    edges: [], activeConflicts: [],
  })
  const { visibleNodes } = indexMemoryGraphScene({
    ...layout, nodes: [{ ...layout.nodes[0]!, x: 395, y: 25, w: 40, h: 40 }],
  })
  const relationship: GraphEdgePath = {
    id: 'regular', fromId: 'first', toId: 'second', kind: 'refines',
    label: '보완', labelX: 90, labelY: 45, pathD: '', dashed: false, tone: 'info',
  }
  const labels = planAtlasEdgeLabels([
    relationship,
    { ...relationship, id: 'under-warning', labelX: 195 },
    { ...relationship, id: 'warning', label: '경고', tone: 'warn', labelX: 195 },
    { ...relationship, id: 'conflict', label: '충돌', tone: 'err', kind: 'contradicts', dashed: true },
    { ...relationship, id: 'card', labelX: 410 },
    { ...relationship, id: 'clipped', labelX: 476 },
    { ...relationship, id: 'long', label: '보완하는기억관계가있어요🔗계속', labelX: 290, labelY: 95 },
    { ...relationship, id: 'late-at-anchor', labelX: 290, labelY: 95 },
  ], { left: 0, top: 0, right: 480, bottom: 140 }, visibleNodes)

  expect([...labels]).toEqual([
    ['conflict', '충돌'],
    ['warning', '경고'],
    ['long', '보완하는기억관계가있어요🔗…'],
  ])
})
