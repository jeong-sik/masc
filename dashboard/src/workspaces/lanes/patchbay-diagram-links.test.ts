import { describe, expect, it } from 'vitest'
import { diagramLinks, type DiagramCable } from './patchbay-diagram-links'
import type { PatchbayCable } from '../../patchbay/patchbay-model'

function wire(id: string, from: string, to: string, props: Partial<PatchbayCable> = {}): DiagramCable {
  return {
    from, to, geometry: 'INTRA_BAY',
    cable: {
      id, fromJack: `addon:r/${from}.out.${id}`, toJack: `keeper:${to}.in.inbox`,
      wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null, ...props,
    },
  }
}

describe('diagramLinks', () => {
  it('preserves directions and distinct conditions when bundling interleaved ports in first-appearance order', () => {
    const wires = [
      wire('ask', 'n0', 'n1'), wire('other', 'n0', 'n2'),
      wire('held', 'n0', 'n1', { gate: 'approval_clear' }), wire('reply', 'n1', 'n0'),
      wire('edit', 'n0', 'n1'), wire('self', 'n1', 'n1'), wire('again', 'n1', 'n0'),
      wire('rejected', 'n0', 'n1', { whenFilter: 'verdict:rejected' }),
      wire('busy', 'n0', 'n1', { gate: 'group_has_idle:editors' }),
      wire('others', 'n0', 'n1', { excludeActor: true }),
    ]
    const links = diagramLinks(wires)
    expect(links.map(({ first, cableIds }) => [first.from, first.to, cableIds])).toEqual([
      ['n0', 'n1', ['ask', 'edit']],
      ['n0', 'n2', ['other']],
      ['n0', 'n1', ['held']],
      ['n1', 'n0', ['reply', 'again']],
      ['n1', 'n1', ['self']],
      ['n0', 'n1', ['rejected']],
      ['n0', 'n1', ['busy']],
      ['n0', 'n1', ['others']],
    ])
    expect(links.flatMap(link => link.cableIds).sort()).toEqual(wires.map(wire => wire.cable.id).sort())
  })
})
