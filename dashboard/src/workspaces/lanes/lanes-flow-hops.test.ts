// @vitest-environment happy-dom
import { describe, expect, it } from 'vitest'
import { render } from '@testing-library/react'
import { h } from '../../lib/html'
import { readFlowHops, type FlowHopsInput } from './lanes-flow-hops'
import { buildFlowList } from './lanes-flows'
import { FlowSection } from './lanes-flows-view'
import type {
  CableFlowState,
  PatchbayCable,
  PatchbayPatch,
  PatchbayRackLayout,
  PatchbayRoutedCable,
  PatchbaySnapshot,
} from './patchbay-model'

/** A moment the fixtures read time against, in epoch seconds. */
const NOW_SEC = 1_800_000_000
const HOUR = 3600

function cableOf(id: string, over: Partial<PatchbayCable> = {}): PatchbayCable {
  return {
    id,
    fromJack: 'keeper:a.out.task_submitted',
    toJack: 'keeper:b.in.inbox',
    wake: 'NOW',
    whenFilter: 'any',
    excludeActor: false,
    gate: null,
    lastDigest: null,
    lastSubjectKey: null,
    lastFiredAt: null,
    ...over,
  }
}

/** A layout of one Keeper per stage. `bayIndexes` are the indexes the server gave, in the order it lists them. */
function layoutOf(bayIndexes: readonly number[], cables: readonly PatchbayRoutedCable[]): PatchbayRackLayout {
  return {
    bays: bayIndexes.map((index) => ({
      index,
      bayId: `bay-${index}`,
      title: '',
      pinned: false,
      modules: [{ address: `keeper:k-${index}`, kind: 'KEEPER', slotIndex: 0 }],
    })),
    cables,
  }
}

function routed(cableId: string, fromBay: number, toBay: number): PatchbayRoutedCable {
  const geometry = toBay > fromBay ? 'FORWARD' : toBay === fromBay ? 'INTRA_BAY' : 'FEEDBACK'
  return { cableId, geometry, fromBay, fromSlot: 0, toBay, toSlot: 0 }
}

function hopsOf(over: Partial<FlowHopsInput> & Pick<FlowHopsInput, 'layout' | 'cables'>) {
  return readFlowHops({ states: new Map(), nowSec: NOW_SEC, ...over })
}

describe('readFlowHops: what the cables between two neighbouring stages are doing', () => {
  it('reads the cables that reach a stage from the stage before as one arrow, with when a signal last passed', () => {
    const hops = hopsOf({
      layout: layoutOf([0, 1, 2], [routed('ab-1', 0, 1), routed('ab-2', 0, 1), routed('bc', 1, 2)]),
      cables: [
        cableOf('ab-1', { lastFiredAt: NOW_SEC - 22 * HOUR }),
        cableOf('ab-2', { lastFiredAt: NOW_SEC - 19 * HOUR }),
        cableOf('bc'),
      ],
      states: new Map<string, CableFlowState>([['ab-1', 'warm'], ['ab-2', 'warm'], ['bc', 'standby']]),
    })
    expect(hops.stages.map((stage) => [stage.bay.bayId, stage.arrival])).toEqual([
      ['bay-0', { kind: 'first' }],
      // The newer of the two firings is the arrow's time.
      ['bay-1', { kind: 'linked', cableCount: 2, state: 'warm', word: '19시간 전' }],
      // A stage no signal has reached yet says so in the rack's word.
      ['bay-2', { kind: 'linked', cableCount: 1, state: 'standby', word: '첫 신호 대기' }],
    ])
    expect(hops.sides).toEqual([])
  })

  it('orders the stages by the index of each bay, not by the order the server lists them', () => {
    const hops = hopsOf({
      layout: layoutOf([20, 0, 10], [routed('first-hop', 0, 10), routed('second-hop', 10, 20)]),
      cables: [cableOf('first-hop'), cableOf('second-hop')],
    })
    expect(hops.stages.map((stage) => [stage.bay.index, stage.arrival.kind])).toEqual([
      [0, 'first'],
      [10, 'linked'],
      [20, 'linked'],
    ])
  })

  it('draws no arrow in front of a stage no cable reaches from the stage before', () => {
    const hops = hopsOf({
      layout: layoutOf([0, 1, 2], [routed('over', 0, 2)]),
      cables: [cableOf('over')],
    })
    expect(hops.stages.map((stage) => stage.arrival.kind)).toEqual(['first', 'unlinked', 'unlinked'])
    expect(hops.sides.map((side) => [side.kind, side.cableCount])).toEqual([['skips', 1]])
  })

  it('files a cable that joins no two neighbouring stages by where it runs', () => {
    const hops = hopsOf({
      layout: layoutOf([0, 1, 2], [
        routed('next', 0, 1),
        routed('back-1', 1, 0),
        routed('back-2', 2, 0),
        routed('within', 1, 1),
        routed('skips', 0, 2),
        routed('to-no-stage', 0, 7),
      ]),
      cables: [
        cableOf('next'),
        cableOf('back-1'),
        cableOf('back-2', { lastFiredAt: NOW_SEC - 180 }),
        cableOf('within'),
        cableOf('skips'),
        cableOf('to-no-stage'),
        // A cable of the patch the layout does not route at all.
        cableOf('not-routed'),
      ],
      states: new Map<string, CableFlowState>([['back-1', 'standby'], ['back-2', 'warm']]),
    })
    expect(hops.sides).toEqual([
      // One cable has passed a signal and one waits: history speaks before waiting, as on a rack chip.
      { kind: 'back', cableCount: 2, state: 'warm', word: '3분 전' },
      { kind: 'within', cableCount: 1, state: 'standby', word: '첫 신호 대기' },
      { kind: 'skips', cableCount: 1, state: 'standby', word: '첫 신호 대기' },
      { kind: 'unplaced', cableCount: 2, state: 'standby', word: '첫 신호 대기' },
    ])
  })

  it('counts every cable of the patch once: in one arrow or in one side group', () => {
    const cables = ['a', 'b', 'c', 'd', 'e', 'f'].map((id) => cableOf(id))
    const hops = hopsOf({
      layout: layoutOf([0, 1, 2], [
        routed('a', 0, 1),
        routed('b', 1, 2),
        routed('c', 2, 0),
        routed('d', 0, 0),
        routed('e', 0, 2),
      ]),
      cables,
    })
    const inArrows = hops.stages.reduce(
      (sum, stage) => sum + (stage.arrival.kind === 'linked' ? stage.arrival.cableCount : 0),
      0,
    )
    const beside = hops.sides.reduce((sum, side) => sum + side.cableCount, 0)
    expect([inArrows, beside]).toEqual([2, 4])
    expect(inArrows + beside).toBe(cables.length)
  })

  it('reads several cables as the one state a rack chip would show for them', () => {
    const layout = layoutOf([0, 1], [routed('x', 0, 1), routed('y', 0, 1)])
    const cables = [cableOf('x', { lastFiredAt: NOW_SEC - HOUR }), cableOf('y')]
    const wordFor = (x: CableFlowState, y: CableFlowState) => {
      const arrival = hopsOf({ layout, cables, states: new Map([['x', x], ['y', y]]) }).stages[1]?.arrival
      return arrival?.kind === 'linked' ? [arrival.state, arrival.word] : null
    }
    expect(wordFor('warm', 'blocked')).toEqual(['blocked', '차단됨'])
    expect(wordFor('warm', 'silent')).toEqual(['silent', '울리지 않음'])
    expect(wordFor('live', 'warm')).toEqual(['live', '지금 통과 중'])
    expect(wordFor('warm', 'stalled')).toEqual(['stalled', '정체'])
    expect(wordFor('warm', 'standby')).toEqual(['warm', '1시간 전'])
  })

  it('says the rack’s word for history when the server kept no time for the signal that passed', () => {
    const hops = hopsOf({
      layout: layoutOf([0, 1], [routed('x', 0, 1)]),
      cables: [cableOf('x', { lastSubjectKey: 'task-1' })],
      states: new Map<string, CableFlowState>([['x', 'warm']]),
    })
    expect(hops.stages[1]?.arrival).toEqual({ kind: 'linked', cableCount: 1, state: 'warm', word: '통과 이력' })
  })
})

function patchOf(over: Partial<PatchbayPatch>): PatchbayPatch {
  return {
    id: 'handoff',
    name: '넘겨주기',
    description: '',
    enabled: true,
    operatorAuthority: false,
    archetype: null,
    toml: '',
    utilities: [],
    cables: [],
    inserts: [],
    ...over,
  }
}

function snapshotOf(patch: PatchbayPatch): PatchbaySnapshot {
  return {
    groups: [],
    refusedGroups: [],
    unresolvedKeepers: [],
    patches: [patch],
    refusedPatches: [],
    templates: [],
    refusedTemplates: [],
    availableTools: [],
    availableAddons: [],
    outJacks: [],
    goalThroughput: { linkedGoalIds: [] },
    stateError: null,
  }
}

/** Three Keepers in a line, a signal that crossed the first hop only, and one cable back to the first Keeper. */
function handoffPatch(firedAt: number): PatchbayPatch {
  return patchOf({
    layout: layoutOf([0, 1, 2], [routed('ab', 0, 1), routed('bc', 1, 2), routed('ca', 2, 0)]),
    cables: [
      cableOf('ab', {
        fromJack: 'keeper:k-0.out.task_submitted',
        toJack: 'keeper:k-1.in.inbox',
        lastFiredAt: firedAt,
        lastSubjectKey: 'task-9',
      }),
      cableOf('bc', { fromJack: 'keeper:k-1.out.task_submitted', toJack: 'keeper:k-2.in.inbox' }),
      cableOf('ca', { fromJack: 'keeper:k-2.out.verdict_approved', toJack: 'keeper:k-0.in.inbox', wake: 'CARRY' }),
    ],
  })
}

describe('a flow row carries how far signals have come', () => {
  it('gives each stage the arrow of the cables that reach it, in the state the rack draws them', () => {
    const list = buildFlowList({
      snapshot: snapshotOf(handoffPatch(NOW_SEC - 3 * HOUR)),
      activityByKeeper: new Map(),
      rack: null,
      goals: [],
      nowSec: NOW_SEC,
    })
    const [row] = list.on
    expect(row?.stages.map((stage) => [stage.key, stage.arrival])).toEqual([
      ['bay-0', { kind: 'first' }],
      ['bay-1', { kind: 'linked', cableCount: 1, state: 'warm', word: '3시간 전' }],
      ['bay-2', { kind: 'linked', cableCount: 1, state: 'standby', word: '첫 신호 대기' }],
    ])
    expect(row?.sides).toEqual([{ kind: 'back', cableCount: 1, state: 'standby', word: '첫 신호 대기' }])
  })

  it('leaves a patch the server sent no layout for without stages and without side cables', () => {
    const list = buildFlowList({
      snapshot: snapshotOf(patchOf({ cables: [cableOf('ab')] })),
      activityByKeeper: new Map(),
      rack: null,
      goals: [],
      nowSec: NOW_SEC,
    })
    expect([list.on[0]?.stages, list.on[0]?.sides]).toEqual([[], []])
  })

  it('draws the arrows and the side cables on the row', () => {
    const view = render(h(FlowSection, {
      read: { kind: 'value', snapshot: snapshotOf(handoffPatch(Date.now() / 1000 - 3 * HOUR)), refreshError: null },
      activityByKeeper: new Map(),
      rack: null,
      goals: [],
      offOpen: false,
      onOffOpenChange: () => undefined,
      onOpenPatch: () => undefined,
      onOpenPatchbay: () => undefined,
    }))
    const row = view.getByTestId('lanes-flow-handoff')
    const stages = [...row.querySelectorAll('.ln-flow-stage')]
    expect(stages.map((stage) => {
      const hop = stage.querySelector('.ln-flow-hop')
      return hop === null ? null : [hop.getAttribute('data-state'), hop.querySelector('.ln-flow-hop-word')?.textContent]
    })).toEqual([null, ['warm', '3시간 전'], ['standby', '첫 신호 대기']])
    // A screen reader hears how many cables the arrow stands for.
    expect(stages[1]?.querySelector('.ln-flow-hop .sr-only')?.textContent).toBe('앞 단계에서 오는 케이블 1개 · ')
    const sides = view.getByTestId('lanes-flow-sides-handoff')
    expect([...sides.querySelectorAll('.ln-flow-side')].map((side) => side.textContent?.replace(/\s+/g, ' ').trim()))
      .toEqual(['되돌아가는 케이블 1 · 첫 신호 대기'])
    view.unmount()
  })
})
