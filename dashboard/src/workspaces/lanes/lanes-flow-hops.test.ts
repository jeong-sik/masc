// @vitest-environment happy-dom
import { describe, expect, it } from 'vitest'
import { render } from '@testing-library/react'
import { h } from '../../lib/html'
import { readFlowHops, type DrawnFlowCable } from './lanes-flow-hops'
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

/** A cable in the state the rack draws it in. */
function drawn(id: string, state: CableFlowState, over: Partial<PatchbayCable> = {}): DrawnFlowCable {
  return { cable: cableOf(id, over), state }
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

function hopsOf(layout: PatchbayRackLayout, cables: readonly DrawnFlowCable[], enabled = true) {
  return readFlowHops({ layout, cables, enabled, nowSec: NOW_SEC })
}

describe('readFlowHops: what the cables between two neighbouring stages are doing', () => {
  it('reads the cables that reach a stage from the stage before as one arrow, with when a signal last passed', () => {
    const hops = hopsOf(
      layoutOf([0, 1, 2], [routed('ab-1', 0, 1), routed('ab-2', 0, 1), routed('bc', 1, 2)]),
      [
        drawn('ab-1', 'warm', { lastFiredAt: NOW_SEC - 22 * HOUR }),
        drawn('ab-2', 'warm', { lastFiredAt: NOW_SEC - 19 * HOUR }),
        drawn('bc', 'standby'),
      ],
    )
    expect(hops.stages.map((stage) => [stage.bay.bayId, stage.arrival])).toEqual([
      ['bay-0', { kind: 'first' }],
      // The newer of the two firings is the arrow's time.
      ['bay-1', { kind: 'linked', cableCount: 2, signal: { state: 'warm', word: '19시간 전' } }],
      // A stage no signal has reached yet says so in the rack's word.
      ['bay-2', { kind: 'linked', cableCount: 1, signal: { state: 'standby', word: '첫 신호 대기' } }],
    ])
    expect(hops.sides).toEqual([])
  })

  it('orders the stages by the index of each bay, not by the order the server lists them', () => {
    const hops = hopsOf(
      layoutOf([20, 0, 10], [routed('first-hop', 0, 10), routed('second-hop', 10, 20)]),
      [drawn('first-hop', 'standby'), drawn('second-hop', 'standby')],
    )
    expect(hops.stages.map((stage) => [stage.bay.index, stage.arrival.kind])).toEqual([
      [0, 'first'],
      [10, 'linked'],
      [20, 'linked'],
    ])
  })

  it('marks a stage no cable reaches from the stage before as unlinked', () => {
    const hops = hopsOf(layoutOf([0, 1, 2], [routed('over', 0, 2)]), [drawn('over', 'standby')])
    expect(hops.stages.map((stage) => stage.arrival.kind)).toEqual(['first', 'unlinked', 'unlinked'])
    expect(hops.sides.map((side) => [side.kind, side.cableCount])).toEqual([['skips', 1]])
  })

  it('files a cable that joins no two neighbouring stages by where it runs', () => {
    const hops = hopsOf(
      layoutOf([0, 1, 2], [
        routed('next', 0, 1),
        routed('back-1', 1, 0),
        routed('back-2', 2, 0),
        routed('within', 1, 1),
        routed('skips', 0, 2),
        routed('to-no-stage', 0, 7),
      ]),
      [
        drawn('next', 'standby'),
        drawn('back-1', 'standby'),
        drawn('back-2', 'warm', { lastFiredAt: NOW_SEC - 180 }),
        drawn('within', 'standby'),
        drawn('skips', 'standby'),
        drawn('to-no-stage', 'standby'),
        // A cable of the patch the layout does not route at all.
        drawn('not-routed', 'standby'),
      ],
    )
    expect(hops.sides).toEqual([
      // One cable has passed a signal and one waits: history speaks before waiting, as on a rack chip.
      { kind: 'back', cableCount: 2, signal: { state: 'warm', word: '3분 전' } },
      { kind: 'within', cableCount: 1, signal: { state: 'standby', word: '첫 신호 대기' } },
      { kind: 'skips', cableCount: 1, signal: { state: 'standby', word: '첫 신호 대기' } },
      { kind: 'unplaced', cableCount: 2, signal: { state: 'standby', word: '첫 신호 대기' } },
    ])
  })

  it('counts every cable of the patch once: in one arrow or in one side group', () => {
    const hops = hopsOf(
      layoutOf([0, 1, 2], [
        routed('a', 0, 1),
        routed('b', 1, 2),
        routed('c', 2, 0),
        routed('d', 0, 0),
        routed('e', 0, 2),
      ]),
      ['a', 'b', 'c', 'd', 'e', 'f'].map((id) => drawn(id, 'standby')),
    )
    const inArrows = hops.stages.reduce(
      (sum, stage) => sum + (stage.arrival.kind === 'linked' ? stage.arrival.cableCount : 0),
      0,
    )
    const beside = hops.sides.reduce((sum, side) => sum + side.cableCount, 0)
    // Two in arrows and four beside the stages: all six, none twice.
    expect([inArrows, beside]).toEqual([2, 4])
  })

  it('reads several cables as the one state a rack chip would show for them', () => {
    const layout = layoutOf([0, 1], [routed('x', 0, 1), routed('y', 0, 1)])
    const signalFor = (x: CableFlowState, y: CableFlowState) => {
      const arrival = hopsOf(layout, [drawn('x', x, { lastFiredAt: NOW_SEC - HOUR }), drawn('y', y)]).stages[1]?.arrival
      return arrival?.kind === 'linked' ? arrival.signal : undefined
    }
    // A closed gate, a stall and a jack nothing rings speak before a signal that passed an hour ago.
    expect(signalFor('warm', 'blocked')).toEqual({ state: 'blocked', word: '차단됨' })
    expect(signalFor('warm', 'stalled')).toEqual({ state: 'stalled', word: '정체' })
    expect(signalFor('warm', 'silent')).toEqual({ state: 'silent', word: '울리지 않음' })
    expect(signalFor('live', 'warm')).toEqual({ state: 'live', word: '지금 통과 중' })
    expect(signalFor('warm', 'standby')).toEqual({ state: 'warm', word: '1시간 전' })
    // Each cable brings its own state: two entries under one id are still read as two.
    const twice = hopsOf(layoutOf([0, 1], [routed('x', 0, 1)]), [drawn('x', 'blocked'), drawn('x', 'standby')])
    expect(twice.stages[1]?.arrival).toEqual({ kind: 'linked', cableCount: 2, signal: { state: 'blocked', word: '차단됨' } })
  })

  it('says the rack’s word for history when the server kept no time for the signal that passed', () => {
    const hops = hopsOf(layoutOf([0, 1], [routed('x', 0, 1)]), [drawn('x', 'warm', { lastSubjectKey: 'task-1' })])
    expect(hops.stages[1]?.arrival).toEqual({
      kind: 'linked',
      cableCount: 1,
      signal: { state: 'warm', word: '통과 이력' },
    })
  })

  it('says nothing about signals on a patch that is switched off, where none can pass', () => {
    const hops = hopsOf(
      layoutOf([0, 1], [routed('x', 0, 1), routed('y', 1, 0)]),
      [drawn('x', 'warm', { lastFiredAt: NOW_SEC - HOUR }), drawn('y', 'standby')],
      false,
    )
    expect(hops.stages[1]?.arrival).toEqual({ kind: 'linked', cableCount: 1, signal: null })
    expect(hops.sides).toEqual([{ kind: 'back', cableCount: 1, signal: null }])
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

function snapshotOf(patches: readonly PatchbayPatch[]): PatchbaySnapshot {
  return {
    groups: [],
    refusedGroups: [],
    unresolvedKeepers: [],
    patches,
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
function handoffPatch(firedAt: number, over: Partial<PatchbayPatch> = {}): PatchbayPatch {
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
    ...over,
  })
}

/** Two Keepers side by side that no cable joins: the only cable runs inside the first stage. */
function unjoinedPatch(): PatchbayPatch {
  return patchOf({
    id: 'unjoined',
    name: '안 이어진 패치',
    layout: layoutOf([0, 1], [routed('loop', 0, 0)]),
    cables: [cableOf('loop', { fromJack: 'keeper:k-0.out.task_submitted', toJack: 'keeper:k-0.in.inbox' })],
  })
}

describe('a flow row carries how far signals have come', () => {
  const listOf = (patch: PatchbayPatch) =>
    buildFlowList({ snapshot: snapshotOf([patch]), activityByKeeper: new Map(), rack: null, goals: [], nowSec: NOW_SEC })

  it('gives each stage the arrow of the cables that reach it, in the state the rack draws them', () => {
    const [row] = listOf(handoffPatch(NOW_SEC - 3 * HOUR)).on
    expect(row?.stages.map((stage) => [stage.key, stage.arrival])).toEqual([
      ['bay-0', { kind: 'first' }],
      ['bay-1', { kind: 'linked', cableCount: 1, signal: { state: 'warm', word: '3시간 전' } }],
      ['bay-2', { kind: 'linked', cableCount: 1, signal: { state: 'standby', word: '첫 신호 대기' } }],
    ])
    expect(row?.sides).toEqual([{ kind: 'back', cableCount: 1, signal: { state: 'standby', word: '첫 신호 대기' } }])
  })

  it('leaves a patch the server sent no layout for without stages and without side cables', () => {
    const [row] = listOf(patchOf({ cables: [cableOf('ab')] })).on
    expect([row?.stages, row?.sides]).toEqual([[], []])
  })

  it('draws the arrows, the divider between stages no cable joins, and the side cables on the rows', () => {
    const view = render(h(FlowSection, {
      read: {
        kind: 'value',
        snapshot: snapshotOf([
          handoffPatch(Date.now() / 1000 - 3 * HOUR),
          unjoinedPatch(),
          handoffPatch(Date.now() / 1000 - 3 * HOUR, { id: 'night', name: '꺼진 패치', enabled: false }),
        ]),
        refreshError: null,
      },
      activityByKeeper: new Map(),
      rack: null,
      goals: [],
      offOpen: true,
      onOffOpenChange: () => undefined,
      onOpenPatch: () => undefined,
      onOpenPatchbay: () => undefined,
    }))
    /** What stands in front of each stage of a row: nothing, a divider, or an arrow with its state and word. */
    const arrowsOf = (patchId: string) =>
      [...view.getByTestId(`lanes-flow-${patchId}`).querySelectorAll('.ln-flow-stage')].map((stage) => {
        if (stage.querySelector('.ln-flow-gap') !== null) return 'divider'
        const hop = stage.querySelector('.ln-flow-hop')
        if (hop === null) return null
        return [hop.getAttribute('data-state'), hop.querySelector('.ln-flow-hop-word')?.textContent ?? null]
      })
    const sidesOf = (patchId: string) =>
      [...view.getByTestId(`lanes-flow-sides-${patchId}`).querySelectorAll('.ln-flow-side')]
        .map((side) => side.textContent?.replace(/\s+/g, ' ').trim())

    expect(arrowsOf('handoff')).toEqual([null, ['warm', '3시간 전'], ['standby', '첫 신호 대기']])
    expect(sidesOf('handoff')).toEqual(['되돌아가는 케이블 1 · 첫 신호 대기'])
    // A screen reader hears how many cables the arrow stands for.
    expect(view.getByTestId('lanes-flow-handoff').querySelector('.ln-flow-hop .sr-only')?.textContent)
      .toBe('앞 단계에서 오는 케이블 1개 · ')

    // No cable runs from the first stage to the second: a divider with words for a screen reader, no arrow.
    expect(arrowsOf('unjoined')).toEqual([null, 'divider'])
    expect(view.getByTestId('lanes-flow-unjoined').querySelector('.ln-flow-gap .sr-only')?.textContent)
      .toBe('앞 단계와 잇는 케이블 없음')
    expect(sidesOf('unjoined')).toEqual(['같은 단계 케이블 1 · 첫 신호 대기'])

    // The same cables on a patch that is switched off: arrows and counts, no word about a signal.
    expect(arrowsOf('night')).toEqual([null, ['off', null], ['off', null]])
    expect(sidesOf('night')).toEqual(['되돌아가는 케이블 1'])
    view.unmount()
  })
})
