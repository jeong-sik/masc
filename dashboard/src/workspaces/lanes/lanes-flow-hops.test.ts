// @vitest-environment happy-dom
import { describe, expect, it } from 'vitest'
import { fireEvent, render } from '@testing-library/react'
import { h } from '../../lib/html'
import { readFlowHops, type DrawnFlowCable, type FlowArrival } from './lanes-flow-hops'
import { buildFlowList } from './lanes-flows'
import { FlowSection } from './lanes-flows-view'
import type { LaneActivity } from './lanes-model'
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

/** A seat of a layout: the bay's index and the module's slot in it. */
type SeatAt = readonly [bay: number, slot: number]

function routedAt(cableId: string, [fromBay, fromSlot]: SeatAt, [toBay, toSlot]: SeatAt): PatchbayRoutedCable {
  const geometry = toBay > fromBay ? 'FORWARD' : toBay === fromBay ? 'INTRA_BAY' : 'FEEDBACK'
  return { cableId, geometry, fromBay, fromSlot, toBay, toSlot }
}

function routed(cableId: string, fromBay: number, toBay: number): PatchbayRoutedCable {
  return routedAt(cableId, [fromBay, 0], [toBay, 0])
}

/** A layout from the Keepers of each bay, top to bottom. */
function baysOf(bays: readonly (readonly string[])[], cables: readonly PatchbayRoutedCable[]): PatchbayRackLayout {
  return {
    bays: bays.map((names, index) => ({
      index,
      bayId: `bay-${index}`,
      title: '',
      pinned: false,
      modules: names.map((name, slotIndex) => ({ address: `keeper:${name}`, kind: 'KEEPER', slotIndex })),
    })),
    cables,
  }
}

/**
 * Three hand-offs side by side in two bays, as a saved patch can hold them: research → lead, front → design
 * with a cable back, critic → polish.
 */
function sideBySideLayout(): PatchbayRackLayout {
  return baysOf(
    [['research', 'front', 'critic'], ['lead', 'design', 'polish']],
    [
      routedAt('research-to-lead', [0, 0], [1, 0]),
      routedAt('front-to-design', [0, 1], [1, 1]),
      routedAt('design-to-front', [1, 1], [0, 1]),
      routedAt('critic-to-polish', [0, 2], [1, 2]),
    ],
  )
}

function sideBySideCables(): PatchbayCable[] {
  return [
    cableOf('research-to-lead', {
      fromJack: 'keeper:research.out.task_submitted',
      toJack: 'keeper:lead.in.inbox',
      lastFiredAt: NOW_SEC - 29 * 60,
    }),
    cableOf('front-to-design', { fromJack: 'keeper:front.out.task_submitted', toJack: 'keeper:design.in.inbox' }),
    cableOf('design-to-front', { fromJack: 'keeper:design.out.task_submitted', toJack: 'keeper:front.in.inbox' }),
    cableOf('critic-to-polish', {
      fromJack: 'keeper:critic.out.task_submitted',
      toJack: 'keeper:polish.in.inbox',
      lastFiredAt: NOW_SEC - 5 * HOUR,
    }),
  ]
}

function hopsOf(layout: PatchbayRackLayout, cables: readonly DrawnFlowCable[], enabled = true) {
  return readFlowHops({ layout, cables, enabled, nowSec: NOW_SEC })
}

/** What stands in front of a stage: the kind of its arrival, or the arrow's word when cables reach it. */
function arrivalWord(arrival: FlowArrival): string | null {
  return arrival.kind === 'linked' ? arrival.signal?.word ?? null : arrival.kind
}

describe('readFlowHops: the modules a patch’s cables join, and what those cables are doing', () => {
  it('reads the cables that reach a stage from the stage before as one arrow, with when a signal last passed', () => {
    const hops = hopsOf(
      layoutOf([0, 1, 2], [routed('ab-1', 0, 1), routed('ab-2', 0, 1), routed('bc', 1, 2)]),
      [
        drawn('ab-1', 'warm', { lastFiredAt: NOW_SEC - 22 * HOUR }),
        drawn('ab-2', 'warm', { lastFiredAt: NOW_SEC - 19 * HOUR }),
        drawn('bc', 'standby'),
      ],
    )
    // Cables join all three Keepers, so they are one track.
    expect(hops.tracks.map((track) => track.stages.map((stage) => [stage.bay.bayId, stage.arrival]))).toEqual([[
      ['bay-0', { kind: 'first' }],
      // The newer of the two firings is the arrow's time.
      ['bay-1', { kind: 'linked', cableCount: 2, signal: { state: 'warm', word: '19시간 전' } }],
      // A stage no signal has reached yet says so in the rack's word.
      ['bay-2', { kind: 'linked', cableCount: 1, signal: { state: 'standby', word: '첫 신호 대기' } }],
    ]])
    expect(hops.tracks.map((track) => track.sides)).toEqual([[]])
    expect([hops.loose, hops.unplaced]).toEqual([[], null])
  })

  it('orders the stages by the index of each bay, not by the order the server lists them', () => {
    const hops = hopsOf(
      layoutOf([20, 0, 10], [routed('first-hop', 0, 10), routed('second-hop', 10, 20)]),
      [drawn('first-hop', 'standby'), drawn('second-hop', 'standby')],
    )
    expect(hops.tracks.map((track) => track.stages.map((stage) => [stage.bay.index, stage.arrival.kind]))).toEqual([[
      [0, 'first'],
      [10, 'linked'],
      [20, 'linked'],
    ]])
  })

  it('draws hand-offs that share no cable on tracks of their own, so no arrow stands for two of them', () => {
    const hops = hopsOf(
      sideBySideLayout(),
      sideBySideCables().map((cable) => ({ cable, state: cable.lastFiredAt === null ? 'standby' : 'warm' })),
    )
    expect(hops.tracks.map((track) => ({
      key: track.key,
      stages: track.stages.map((stage) => [stage.bay.modules.map((placed) => placed.address), arrivalWord(stage.arrival)]),
      sides: track.sides.map((side) => [side.kind, side.cableCount]),
    }))).toEqual([
      // In the order the rack reads the first bay: top to bottom.
      { key: 'keeper:research', stages: [[['keeper:research'], 'first'], [['keeper:lead'], '29분 전']], sides: [] },
      // The cable back belongs to the track it runs on, not to the row.
      { key: 'keeper:front', stages: [[['keeper:front'], 'first'], [['keeper:design'], '첫 신호 대기']], sides: [['back', 1]] },
      { key: 'keeper:critic', stages: [[['keeper:critic'], 'first'], [['keeper:polish'], '5시간 전']], sides: [] },
    ])
  })

  it('keeps modules of one bay on one stage, in slot order, when cables join them through another module', () => {
    // Senders that hand to shared receivers: all five are joined, however the cables are walked.
    const hops = hopsOf(
      baysOf([['a', 'b', 'd'], ['c', 'e']], [
        routedAt('a-to-c', [0, 0], [1, 0]),
        routedAt('d-to-c', [0, 2], [1, 0]),
        routedAt('d-to-e', [0, 2], [1, 1]),
        routedAt('b-to-e', [0, 1], [1, 1]),
      ]),
      [drawn('a-to-c', 'standby'), drawn('d-to-c', 'standby'), drawn('d-to-e', 'standby'), drawn('b-to-e', 'standby')],
    )
    expect(hops.tracks.map((track) => track.stages.map((stage) => [
      stage.bay.modules.map((placed) => placed.address),
      stage.arrival.kind === 'linked' ? stage.arrival.cableCount : stage.arrival.kind,
    ]))).toEqual([[[['keeper:a', 'keeper:b', 'keeper:d'], 'first'], [['keeper:c', 'keeper:e'], 4]]])
  })

  it('counts the stages of a track in its own bays: a cable over a bay that holds none of its modules is an arrow', () => {
    const hops = hopsOf(layoutOf([0, 1, 2], [routed('over', 0, 2)]), [drawn('over', 'standby')])
    expect(hops.tracks.map((track) => [
      track.key,
      track.stages.map((stage) => [stage.bay.bayId, stage.arrival.kind]),
      track.sides,
    ])).toEqual([['keeper:k-0', [['bay-0', 'first'], ['bay-2', 'linked']], []]])
    // The Keeper no cable touches is on no track.
    expect(hops.loose.map((placed) => placed.address)).toEqual(['keeper:k-1'])
  })

  it('lists the modules no cable touches apart, in the order the rack reads them', () => {
    const hops = hopsOf(
      baysOf([['a', 'idle-1'], ['idle-2', 'b']], [routedAt('a-to-b', [0, 0], [1, 1]), routedAt('b-to-b', [1, 1], [1, 1])]),
      [drawn('a-to-b', 'standby'), drawn('b-to-b', 'standby')],
    )
    expect(hops.tracks.map((track) => track.stages.map((stage) => stage.bay.modules.map((placed) => placed.address))))
      .toEqual([[['keeper:a'], ['keeper:b']]])
    expect(hops.loose.map((placed) => placed.address)).toEqual(['keeper:idle-1', 'keeper:idle-2'])
    // A module whose only cable runs back into itself is on a track: the cable is drawn beside it.
    const alone = hopsOf(layoutOf([0], [routed('loop', 0, 0)]), [drawn('loop', 'standby')])
    expect([alone.tracks.map((track) => [track.key, track.sides.map((side) => side.kind)]), alone.loose])
      .toEqual([[['keeper:k-0', ['within']]], []])
  })

  it('marks a stage of a track no cable reaches from the stage before as unlinked', () => {
    const hops = hopsOf(
      layoutOf([0, 1, 2], [routed('over', 0, 2), routed('bc', 1, 2)]),
      [drawn('over', 'standby'), drawn('bc', 'standby')],
    )
    expect(hops.tracks.map((track) => track.stages.map((stage) => stage.arrival.kind))).toEqual([
      ['first', 'unlinked', 'linked'],
    ])
    expect(hops.tracks.map((track) => track.sides.map((side) => [side.kind, side.cableCount]))).toEqual([[['skips', 1]]])
  })

  it('files a cable that joins no two neighbouring stages by where it runs, and one the layout does not place apart', () => {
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
    expect(hops.tracks.map((track) => track.sides)).toEqual([[
      // One cable has passed a signal and one waits: history speaks before waiting, as on a rack chip.
      { kind: 'back', cableCount: 2, signal: { state: 'warm', word: '3분 전' } },
      { kind: 'within', cableCount: 1, signal: { state: 'standby', word: '첫 신호 대기' } },
      { kind: 'skips', cableCount: 1, signal: { state: 'standby', word: '첫 신호 대기' } },
    ]])
    // A cable to a seat that holds no module and a cable the layout leaves out are on no track.
    expect(hops.unplaced).toEqual({ cableCount: 2, signal: { state: 'standby', word: '첫 신호 대기' } })
  })

  it('counts every cable of the patch once: in one arrow, in one side group, or among those not placed', () => {
    const cables = [...sideBySideCables(), cableOf('lead-to-lead'), cableOf('not-routed')]
    const layout = sideBySideLayout()
    const hops = hopsOf(
      { ...layout, cables: [...layout.cables, routedAt('lead-to-lead', [1, 0], [1, 0])] },
      cables.map((cable) => ({ cable, state: 'standby' })),
    )
    const inArrows = hops.tracks
      .flatMap((track) => track.stages)
      .reduce((sum, stage) => sum + (stage.arrival.kind === 'linked' ? stage.arrival.cableCount : 0), 0)
    const beside = hops.tracks.flatMap((track) => track.sides).reduce((sum, side) => sum + side.cableCount, 0)
    // Three in arrows, two beside the stages (one back, one inside a stage), one not placed: all six, none twice.
    expect([inArrows, beside, hops.unplaced?.cableCount]).toEqual([3, 2, 1])
  })

  it('reads several cables as the one state a rack chip would show for them', () => {
    const layout = layoutOf([0, 1], [routed('x', 0, 1), routed('y', 0, 1)])
    const signalFor = (x: CableFlowState, y: CableFlowState) => {
      const [track] = hopsOf(layout, [drawn('x', x, { lastFiredAt: NOW_SEC - HOUR }), drawn('y', y)]).tracks
      const arrival = track?.stages[1]?.arrival
      return arrival?.kind === 'linked' ? arrival.signal : undefined
    }
    // A closed gate, a stall and a jack nothing rings speak before a signal that passed an hour ago.
    expect(signalFor('warm', 'blocked')).toEqual({ state: 'blocked', word: '차단됨' })
    expect(signalFor('warm', 'stalled')).toEqual({ state: 'stalled', word: '정체' })
    expect(signalFor('warm', 'silent')).toEqual({ state: 'silent', word: '울리지 않음' })
    expect(signalFor('live', 'warm')).toEqual({ state: 'live', word: '지금 통과 중' })
    expect(signalFor('warm', 'standby')).toEqual({ state: 'warm', word: '1시간 전' })
    // Each cable brings its own state: two entries under one id are still read as two.
    const [twice] = hopsOf(layoutOf([0, 1], [routed('x', 0, 1)]), [drawn('x', 'blocked'), drawn('x', 'standby')]).tracks
    expect(twice?.stages[1]?.arrival).toEqual({ kind: 'linked', cableCount: 2, signal: { state: 'blocked', word: '차단됨' } })
  })

  it('says the rack’s word for history when the server kept no time for the signal that passed', () => {
    const [track] = hopsOf(layoutOf([0, 1], [routed('x', 0, 1)]), [drawn('x', 'warm', { lastSubjectKey: 'task-1' })]).tracks
    expect(track?.stages[1]?.arrival).toEqual({
      kind: 'linked',
      cableCount: 1,
      signal: { state: 'warm', word: '통과 이력' },
    })
  })

  it('says nothing about signals on a patch that is switched off, where none can pass', () => {
    const hops = hopsOf(
      layoutOf([0, 1], [routed('x', 0, 1), routed('y', 1, 0)]),
      [drawn('x', 'warm', { lastFiredAt: NOW_SEC - HOUR }), drawn('y', 'standby'), drawn('not-routed', 'standby')],
      false,
    )
    const [track] = hops.tracks
    expect(track?.stages[1]?.arrival).toEqual({ kind: 'linked', cableCount: 1, signal: null })
    expect(track?.sides).toEqual([{ kind: 'back', cableCount: 1, signal: null }])
    expect(hops.unplaced).toEqual({ cableCount: 1, signal: null })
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
    pendingDeliveries: null,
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

/** Two Keepers that no cable joins: the only cable runs from the first Keeper back into itself. */
function unjoinedPatch(): PatchbayPatch {
  return patchOf({
    id: 'unjoined',
    name: '안 이어진 패치',
    layout: layoutOf([0, 1], [routed('loop', 0, 0)]),
    cables: [cableOf('loop', { fromJack: 'keeper:k-0.out.task_submitted', toJack: 'keeper:k-0.in.inbox' })],
  })
}

/** Three Keepers where the second hands to the third and the first hands over the second: no cable joins the first two stages. */
function gapPatch(): PatchbayPatch {
  return patchOf({
    id: 'gap',
    name: '건너뛰는 패치',
    layout: layoutOf([0, 1, 2], [routed('over', 0, 2), routed('bc', 1, 2)]),
    cables: [
      cableOf('over', { fromJack: 'keeper:k-0.out.task_submitted', toJack: 'keeper:k-2.in.inbox' }),
      cableOf('bc', { fromJack: 'keeper:k-1.out.task_submitted', toJack: 'keeper:k-2.in.inbox' }),
      // A cable of the patch the layout does not route.
      cableOf('not-routed', { fromJack: 'keeper:k-0.out.task_submitted', toJack: 'keeper:k-9.in.inbox' }),
    ],
  })
}

function sideBySidePatch(): PatchbayPatch {
  return patchOf({ id: 'side-by-side', name: '나란한 패치', layout: sideBySideLayout(), cables: sideBySideCables() })
}

describe('a flow row carries how far signals have come', () => {
  const listOf = (patch: PatchbayPatch) =>
    buildFlowList({ snapshot: snapshotOf([patch]), activityByKeeper: new Map(), rack: null, goals: [], nowSec: NOW_SEC })

  it('gives each stage the arrow of the cables that reach it, in the state the rack draws them', () => {
    const [row] = listOf(handoffPatch(NOW_SEC - 3 * HOUR)).on
    expect(row?.tracks.map((track) => track.stages.map((stage) => [stage.key, stage.arrival]))).toEqual([[
      ['bay-0', { kind: 'first' }],
      ['bay-1', { kind: 'linked', cableCount: 1, signal: { state: 'warm', word: '3시간 전' } }],
      ['bay-2', { kind: 'linked', cableCount: 1, signal: { state: 'standby', word: '첫 신호 대기' } }],
    ]])
    expect(row?.tracks.map((track) => track.sides)).toEqual([
      [{ kind: 'back', cableCount: 1, signal: { state: 'standby', word: '첫 신호 대기' } }],
    ])
    expect([row?.loose, row?.unplaced]).toEqual([[], null])
  })

  it('gives a patch of hand-offs side by side one track for each, with the modules of that hand-off only', () => {
    const [row] = listOf(sideBySidePatch()).on
    expect(row?.tracks.map((track) => track.stages.map((stage) => [
      stage.stations.map((station) => station.title),
      arrivalWord(stage.arrival),
    ]))).toEqual([
      [[['research'], 'first'], [['lead'], '29분 전']],
      [[['front'], 'first'], [['design'], '첫 신호 대기']],
      [[['critic'], 'first'], [['polish'], '5시간 전']],
    ])
  })

  it('leaves a patch the server sent no layout for without tracks, loose modules and unplaced cables', () => {
    const [row] = listOf(patchOf({ cables: [cableOf('ab')] })).on
    expect([row?.tracks, row?.loose, row?.unplaced]).toEqual([[], [], null])
  })

  it('draws a line for each track with its arrows and side cables, then the loose modules and the unplaced cables', () => {
    const view = render(h(FlowSection, {
      read: {
        kind: 'value',
        snapshot: snapshotOf([
          handoffPatch(Date.now() / 1000 - 3 * HOUR),
          { ...sideBySidePatch(), cables: sideBySideCables().map((cable) => ({ ...cable, lastFiredAt: null })) },
          unjoinedPatch(),
          gapPatch(),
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
      onOpenKeeper: () => undefined,
      onOpenPatchbay: () => undefined,
    }))
    const text = (el: Element | null | undefined) => el?.textContent?.replace(/\s+/g, ' ').trim() ?? null
    /**
     * Each line of a row: its modules, what stands in front of each of its stages (nothing, a divider, or an
     * arrow with its state and word), and its side cables.
     */
    const linesOf = (patchId: string) =>
      [...view.getByTestId(`lanes-flow-${patchId}`).querySelectorAll('.ln-flow-track')].map((track) => ({
        modules: [...track.querySelectorAll('.ln-flow-station-name')].map(text),
        arrows: [...track.querySelectorAll('.ln-flow-stage')].map((stage) => {
          if (stage.querySelector('.ln-flow-gap') !== null) return 'divider'
          const hop = stage.querySelector('.ln-flow-hop')
          if (hop === null) return null
          return [hop.getAttribute('data-state'), text(hop.querySelector('.ln-flow-hop-word'))]
        }),
        sides: [...track.querySelectorAll('.ln-flow-side')].map(text),
      }))

    expect(linesOf('handoff')).toEqual([{
      modules: ['k-0', 'k-1', 'k-2'],
      arrows: [null, ['warm', '3시간 전'], ['standby', '첫 신호 대기']],
      sides: ['되돌아가는 케이블 1 · 첫 신호 대기'],
    }])
    // A screen reader hears how many cables the arrow stands for.
    expect(view.getByTestId('lanes-flow-handoff').querySelector('.ln-flow-hop .sr-only')?.textContent)
      .toBe('앞 단계에서 오는 케이블 1개 · ')
    // One line: its lists are named after the patch alone.
    expect([...view.getByTestId('lanes-flow-handoff').querySelectorAll('[role="list"]')].map((list) => list.getAttribute('aria-label')))
      .toEqual(['넘겨주기 단계', '넘겨주기 단계를 잇지 않는 케이블'])

    // Three hand-offs that share no cable: three lines, each with its own arrow, and the cable back under its own line.
    expect(linesOf('side-by-side')).toEqual([
      { modules: ['research', 'lead'], arrows: [null, ['standby', '첫 신호 대기']], sides: [] },
      { modules: ['front', 'design'], arrows: [null, ['standby', '첫 신호 대기']], sides: ['되돌아가는 케이블 1 · 첫 신호 대기'] },
      { modules: ['critic', 'polish'], arrows: [null, ['standby', '첫 신호 대기']], sides: [] },
    ])
    // Several lines: a screen reader hears which line a list belongs to.
    expect([...view.getByTestId('lanes-flow-side-by-side').querySelectorAll('ol[role="list"]')].map((list) => list.getAttribute('aria-label')))
      .toEqual(['나란한 패치 단계, 3줄 중 1번째', '나란한 패치 단계, 3줄 중 2번째', '나란한 패치 단계, 3줄 중 3번째'])

    // The Keeper whose only cable runs back into itself is a line; the Keeper no cable touches stands apart.
    expect(linesOf('unjoined')).toEqual([{ modules: ['k-0'], arrows: [null], sides: ['같은 단계 케이블 1 · 첫 신호 대기'] }])
    const loose = view.getByTestId('lanes-flow-loose-unjoined')
    expect([loose.getAttribute('aria-label'), [...loose.querySelectorAll('.ln-flow-station-name')].map(text)])
      .toEqual(['안 이어진 패치 케이블이 닿지 않는 모듈', ['k-1']])
    expect(view.queryByTestId('lanes-flow-loose-handoff')).toBeNull()

    // No cable runs from the first stage to the second: a divider with words for a screen reader, no arrow.
    expect(linesOf('gap')).toEqual([{
      modules: ['k-0', 'k-1', 'k-2'],
      arrows: [null, 'divider', ['standby', '첫 신호 대기']],
      sides: ['건너뛰는 케이블 1 · 첫 신호 대기'],
    }])
    expect(view.getByTestId('lanes-flow-gap').querySelector('.ln-flow-gap .sr-only')?.textContent)
      .toBe('앞 단계와 잇는 케이블 없음')
    // The cable the layout does not place is on no line: it is said once for the row.
    const unplaced = view.getByTestId('lanes-flow-unplaced-gap')
    expect([text(unplaced), unplaced.getAttribute('data-kind'), unplaced.closest('.ln-flow-track')])
      .toEqual(['배치에 없는 케이블 1 · 첫 신호 대기', 'unplaced', null])
    expect(view.queryByTestId('lanes-flow-unplaced-handoff')).toBeNull()

    // The same cables on a patch that is switched off: arrows and counts, no word about a signal.
    expect(linesOf('night')).toEqual([{
      modules: ['k-0', 'k-1', 'k-2'],
      arrows: [null, ['off', null], ['off', null]],
      sides: ['되돌아가는 케이블 1'],
    }])
    view.unmount()
  })

  it('opens a Keeper from its station and the patch from the row, and leaves a Keeper the roster lacks a label', () => {
    const opened: string[] = []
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
      // The roster was read: it holds k-0 and k-1 and has no k-2.
      activityByKeeper: new Map<string, LaneActivity>([['k-0', 'turning'], ['k-1', 'idle']]),
      rack: null,
      goals: [],
      offOpen: false,
      onOffOpenChange: () => undefined,
      onOpenPatch: (patchId) => { opened.push(`patch:${patchId}`) },
      onOpenKeeper: (name) => { opened.push(`keeper:${name}`) },
      onOpenPatchbay: () => undefined,
    }))
    const row = view.getByTestId('lanes-flow-handoff')
    const stations = [...row.querySelectorAll('.ln-flow-station')]
    expect(stations.map((station) => [station.tagName, station.querySelector('.ln-flow-station-name')?.textContent]))
      .toEqual([['BUTTON', 'k-0'], ['BUTTON', 'k-1'], ['SPAN', 'k-2']])

    fireEvent.click(stations[1]!)
    // A label has no click of its own.
    fireEvent.click(stations[2]!)
    fireEvent.click(row.querySelector('.ln-flow-open')!)
    // A module no cable touches and a module of a switched-off patch open their Keeper the same way.
    fireEvent.click(view.getByTestId('lanes-flow-loose-unjoined').querySelector('.ln-flow-station')!)
    fireEvent.click(view.getByTestId('lanes-flow-night').querySelector('.ln-flow-station')!)
    expect(opened).toEqual(['keeper:k-1', 'patch:handoff', 'keeper:k-1', 'keeper:k-0'])
    view.unmount()
  })
})
