// @vitest-environment happy-dom
import { afterEach, describe, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render } from '@testing-library/react'
import { h } from '../../lib/html'
import {
  keeperCableInputLabel,
  LaneCableBand,
  laneCableCountParts,
  laneCableCounts,
  laneCableEffect,
  laneCableFiring,
  laneCableRowsInFlowOrder,
  laneCableSilence,
  LaneCableSummary,
  laneLastFiredCable,
  type LaneCableBandProps,
  type LaneCableRow,
} from './lane-cable-band'
import { goalTitlesById, laneCableGoalSource } from './lane-cable-goal'
import { cablesReachingLane } from './lane-patch-reach'
import type { LaneCableFields, LaneCableOutPort, LanePatchLink } from './lanes-patch-links'
import { humanGateLabel } from './patchbay-model'

afterEach(cleanup)

function cable(id: string, fromJack: string, toJack: string, over: Partial<LaneCableFields> = {}): LaneCableFields {
  return {
    id, fromJack, toJack, wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null,
    lastFiredAt: null, lastSubjectKey: null, fromJackProduced: true, ...over,
  }
}

function patch(id: string, cables: readonly LaneCableFields[], over: Partial<LanePatchLink> = {}): LanePatchLink {
  return { id, name: id, enabled: true, archetype: null, mounted: [], cables, ...over }
}

const cycle = patch('cycle', [
  cable('to-makers', 'domain:tasks.out.task_created', 'group:makers.in.dispatch_one', {
    lastFiredAt: 1_797_000_000,
    lastSubjectKey: 'task-001',
  }),
  cable('to-reviewers', 'group:makers.out.task_submitted', 'group:reviewers.in.dispatch_one', {
    lastFiredAt: 1_797_000_060,
    lastSubjectKey: 'task-002',
  }),
  cable('goal-to-makers', 'goal:g-1.out.executing', 'group:makers.in.dispatch_one', { fromJackProduced: false }),
])

const MAKER_LANE = {
  keeperNames: ['maker'],
  groups: ['makers'],
  goalIds: [],
  addonModules: [{ runId: 'run1', installationId: 'wkbl' }],
}

function makerRows(patches: readonly LanePatchLink[] = [cycle]): readonly LaneCableRow[] {
  return cablesReachingLane(patches, MAKER_LANE)
}

function bandProps(rows: readonly LaneCableRow[], over: Partial<LaneCableBandProps> = {}): LaneCableBandProps {
  return {
    laneId: 'lane:keeper:maker',
    laneTitle: 'maker 작업 흐름',
    rows,
    firingsUnread: false,
    peerLaneOf: () => null,
    goalTitleOf: () => null,
    onOpenPatch: vi.fn(),
    onJumpToLane: vi.fn(),
    ...over,
  }
}

describe('lane cable band: what a lane card says about the patchbay', () => {
  it('says what each cable does for the lane: wakes, tells, enters or leaves', () => {
    const rows = makerRows([
      patch('kinds', [
        cable('wakes-now', 'domain:tasks.out.task_created', 'keeper:maker.in.inbox'),
        cable('wakes-at-tick', 'domain:tasks.out.task_created', 'group:makers.in.dispatch_one', { wake: 'AT_TICK' }),
        cable('tells', 'domain:tasks.out.task_created', 'keeper:maker.in.inbox', { wake: 'CARRY' }),
        cable('enters', 'keeper:other.out.turn_closed', 'addon:run1/wkbl.in.refresh'),
        cable('leaves', 'keeper:maker.out.task_submitted', 'keeper:other.in.inbox'),
        cable('within', 'keeper:maker.out.task_submitted', 'group:makers.in.route_owner'),
      ]),
    ])
    expect(rows.map((row) => [row.cable.id, laneCableEffect(row)])).toEqual([
      ['wakes-now', 'wakes'],
      ['wakes-at-tick', 'wakes'],
      ['tells', 'tells'],
      ['enters', 'enters'],
      ['leaves', 'leaves'],
      // A cable that starts and ends in the lane wakes it.
      ['within', 'wakes'],
    ])
    expect(laneCableCounts(rows)).toEqual({ waking: 3, telling: 1, entering: 1, leaving: 1, silent: 0 })
    expect(laneCableCountParts(laneCableCounts(rows))).toEqual(['깨움 3', '알림 1', '들어옴 1', '나감 1'])
  })

  it('counts a cable that cannot fire now as silent only, and finds the cable that fired last', () => {
    const rows = makerRows()
    expect(laneCableCounts(rows)).toEqual({ waking: 1, telling: 0, entering: 0, leaving: 1, silent: 1 })
    expect(laneCableCountParts(laneCableCounts(rows))).toEqual(['깨움 1', '나감 1', '못 울림 1'])
    // Every cable of a patch that is switched off is silent, whichever way it runs.
    const off = makerRows([patch('cycle', cycle.cables, { enabled: false })])
    expect(laneCableCounts(off)).toEqual({ waking: 0, telling: 0, entering: 0, leaving: 0, silent: 3 })

    const last = laneLastFiredCable(rows)
    expect([last?.row.cable.id, last?.at]).toEqual(['to-reviewers', 1_797_000_060])
    expect(laneLastFiredCable(rows.filter((row) => row.cable.lastFiredAt === null))).toBeNull()
    // What comes into the lane is listed before where its events go.
    expect(laneCableRowsInFlowOrder(rows).map((row) => row.cable.id)).toEqual([
      'to-makers',
      'goal-to-makers',
      'to-reviewers',
    ])
  })

  it('says why a cable cannot fire now: the patch is off, or the server finds nothing that can ring it', () => {
    const [toMakers, , goalToMakers] = makerRows()
    expect(laneCableSilence(toMakers!)).toBeNull()
    expect(laneCableSilence(goalToMakers!)).toBe('이 잭은 지금 울릴 수 없어요')
    const [offRow] = makerRows([patch('cycle', cycle.cables, { enabled: false })])
    expect(laneCableSilence(offRow!)).toBe('패치가 꺼져 있어요')
    // A cable the rack handed over carries no answer about its jack: nothing is claimed about it.
    const [unknown] = makerRows([
      patch('rack', [{
        id: 'c', fromJack: 'domain:tasks.out.task_created', toJack: 'keeper:maker.in.inbox', wake: 'NOW',
        whenFilter: 'any', excludeActor: false, gate: null, lastFiredAt: null, lastSubjectKey: null,
      }]),
    ])
    expect(laneCableSilence(unknown!)).toBeNull()
  })

  it('reads a firing from its time or its subject, since the server may hold a subject without a time', () => {
    expect(laneCableFiring({ lastFiredAt: 1_797_000_000, lastSubjectKey: 'task-1' })).toEqual({ at: 1_797_000_000, subject: 'task-1' })
    expect(laneCableFiring({ lastFiredAt: null, lastSubjectKey: 'task-1' })).toEqual({ at: null, subject: 'task-1' })
    expect(laneCableFiring({ lastFiredAt: 1_797_000_000, lastSubjectKey: null })).toEqual({ at: 1_797_000_000, subject: null })
    expect(laneCableFiring({ lastFiredAt: null, lastSubjectKey: '  ' })).toBeNull()
    expect(laneCableFiring({ lastFiredAt: null, lastSubjectKey: null })).toBeNull()
  })

  it('tells a Keeper its own cables from the cables of its group, and leaves out the ones that cannot wake it', () => {
    const rows = makerRows([
      patch('mix', [
        cable('own', 'domain:tasks.out.task_created', 'keeper:maker.in.inbox'),
        cable('group-1', 'domain:tasks.out.task_created', 'group:makers.in.dispatch_one'),
        cable('group-2', 'domain:tasks.out.task_submitted', 'group:makers.in.route_owner'),
        cable('carry', 'domain:tasks.out.task_created', 'keeper:maker.in.inbox', { wake: 'CARRY' }),
        cable('cannot-ring', 'goal:g-1.out.executing', 'keeper:maker.in.inbox', { fromJackProduced: false }),
        cable('leaves', 'keeper:maker.out.task_submitted', 'keeper:other.in.inbox'),
      ]),
    ])
    expect(keeperCableInputLabel(rows, { name: 'maker', group: 'makers' })).toBe('케이블 1개가 깨워요 · 그룹으로 오는 케이블 2개')
    expect(keeperCableInputLabel(rows, { name: 'maker', group: null })).toBe('케이블 1개가 깨워요')
    expect(keeperCableInputLabel(rows, { name: 'maker-2', group: 'makers' })).toBe('그룹으로 오는 케이블 2개')
    expect(keeperCableInputLabel(rows, { name: 'other', group: 'reviewers' })).toBeNull()
    // A patch that is switched off wakes no one.
    const off = makerRows([patch('mix', [cable('own', 'domain:tasks.out.task_created', 'keeper:maker.in.inbox')], { enabled: false })])
    expect(keeperCableInputLabel(off, { name: 'maker', group: 'makers' })).toBeNull()
  })

  it('draws one row per cable with what it does, its two ends, and when it last fired for what', () => {
    const onOpenPatch = vi.fn()
    const onJumpToLane = vi.fn()
    const view = render(h(LaneCableBand, bandProps(makerRows(), {
      onOpenPatch,
      onJumpToLane,
      peerLaneOf: (row) => (row.peer?.kind === 'group' ? { id: 'lane:keeper:reviewer', title: 'reviewer 작업 흐름' } : null),
    })))
    const band = view.getByTestId('lane-cables-lane:keeper:maker')
    expect(band.getAttribute('data-count')).toBe('3')
    expect(band.querySelector('.ln-cables-count')?.textContent).toBe('깨움 1 · 나감 1 · 못 울림 1')
    expect(view.queryByTestId('lane-cables-firings-unread-lane:keeper:maker')).toBeNull()

    const incoming = view.getByTestId('lane-cable-lane:keeper:maker-cycle/to-makers')
    expect(incoming.getAttribute('data-effect')).toBe('wakes')
    expect(incoming.querySelector('.ln-cable-dir')?.textContent).toBe('깨움')
    expect(incoming.textContent).toContain('작업 생성 → makers (쉬는 Keeper 1명)')
    expect(incoming.textContent).toContain('울림 · task-001')

    const outgoing = view.getByTestId('lane-cable-lane:keeper:maker-cycle/to-reviewers')
    expect(outgoing.getAttribute('data-effect')).toBe('leaves')
    expect(outgoing.querySelector('.ln-cable-dir')?.textContent).toBe('나감')
    expect(outgoing.textContent).toContain('reviewer 작업 흐름 ↗')

    // A source the dashboard's parsers do not read is printed as the patch wrote it, and a jack the
    // server cannot ring says so instead of "never fired".
    const fromGoal = view.getByTestId('lane-cable-lane:keeper:maker-cycle/goal-to-makers')
    expect(fromGoal.getAttribute('data-direction')).toBe('in')
    expect(fromGoal.textContent).toContain('goal:g-1.out.executing → makers (쉬는 Keeper 1명)')
    expect(fromGoal.querySelector('.ln-cable-last')?.textContent?.trim()).toBe('이 잭은 지금 울릴 수 없어요')
    expect(fromGoal.getAttribute('data-silent')).toBe('true')

    fireEvent.click(outgoing.querySelector('.ln-cable-flow')!)
    expect(onOpenPatch).toHaveBeenCalledWith('cycle')
    fireEvent.click(outgoing.querySelector('.ln-peer-jump')!)
    expect(onJumpToLane).toHaveBeenCalledWith('lane:keeper:reviewer')
  })

  it('does not call a cable unfired when it fired without a time, or when the firing record was not read', () => {
    const rows = makerRows([
      patch('p', [
        cable('no-time', 'domain:tasks.out.task_created', 'keeper:maker.in.inbox', { lastSubjectKey: 'task-9' }),
        cable('carry', 'domain:tasks.out.task_created', 'keeper:maker.in.inbox', { wake: 'CARRY' }),
      ]),
    ])
    const view = render(h(LaneCableBand, bandProps(rows)))
    const noTime = view.getByTestId('lane-cable-lane:keeper:maker-p/no-time')
    expect(noTime.querySelector('.ln-cable-last')?.getAttribute('data-fired')).toBe('true')
    expect(noTime.querySelector('.ln-cable-last')?.textContent?.replace(/\s+/g, ' ').trim()).toBe('울림 · task-9')
    const carry = view.getByTestId('lane-cable-lane:keeper:maker-p/carry')
    expect(carry.querySelector('.ln-cable-dir')?.textContent).toBe('알림')
    expect(carry.querySelector('.ln-cable-last')?.textContent?.trim()).toBe('아직 울린 적 없어요')
    cleanup()

    const unread = render(h(LaneCableBand, bandProps(rows, { firingsUnread: true })))
    expect(unread.getByTestId('lane-cables-firings-unread-lane:keeper:maker').textContent).toContain('울림 기록을 읽지 못해')
    expect(unread.getByTestId('lane-cable-lane:keeper:maker-p/carry').querySelector('.ln-cable-last')).toBeNull()
    // A firing the server did answer is still drawn.
    expect(unread.getByTestId('lane-cable-lane:keeper:maker-p/no-time').textContent).toContain('task-9')
  })

  it('draws no band on a lane no cable reaches', () => {
    const view = render(h(LaneCableBand, bandProps([])))
    expect(view.queryByTestId('lane-cables-lane:keeper:maker')).toBeNull()
  })

  it('sums a lane up in one line for a quiet row, and draws nothing for a lane without cables', () => {
    const view = render(h(LaneCableSummary, { laneId: 'lane:keeper:maker', rows: makerRows() }))
    const line = view.getByTestId('lane-cable-summary-lane:keeper:maker').textContent?.replace(/\s+/g, ' ').trim() ?? ''
    expect(line.startsWith('케이블 깨움 1 · 나감 1 · 못 울림 1 · ')).toBe(true)
    expect(line.endsWith('울림')).toBe(true)
    cleanup()
    const none = render(h(LaneCableSummary, { laneId: 'lane:keeper:maker', rows: [] }))
    expect(none.container.textContent).toBe('')
  })
})

describe('lane cable band: a cable that starts at a Goal', () => {
  const goalEnds = { source: { kind: 'goal', goalId: 'g-1' }, sink: { kind: 'group', id: 'makers' } } as const
  const fromGoal = (fromPort: LaneCableOutPort) =>
    cable('from-goal', 'goal:g-1.out.awaiting_confirmation', 'group:makers.in.dispatch_one', { ends: goalEnds, fromPort })
  const titleOf = (goalId: string) => (goalId === 'g-1' ? '출시 준비' : null)

  it('names the Goal by its title, or by its id when the list holds no such Goal, and each event in words', () => {
    expect(laneCableGoalSource(fromGoal('GOAL_AWAITING_CONFIRMATION'), titleOf)).toEqual({ goalId: 'g-1', name: '출시 준비', event: '확인 대기' })
    expect(laneCableGoalSource(fromGoal('GOAL_AWAITING_CONFIRMATION'), () => null)?.name).toBe('g-1')
    const events: readonly LaneCableOutPort[] = [
      'ALL', 'GOAL_PHASE_CHANGED', 'GOAL_EXECUTING', 'GOAL_VERIFYING', 'GOAL_AWAITING_CONFIRMATION',
      'GOAL_COMPLETED', 'GOAL_BLOCKED', 'GOAL_PAUSED', 'GOAL_DROPPED', 'GOAL_CRITERION_REVIEWED',
    ]
    // A phase is called what the rack calls it; none is left as the token the server spells.
    expect(events.map((event) => laneCableGoalSource(fromGoal(event), titleOf)?.event)).toEqual([
      '모든 이벤트', '단계 바뀜', '실행 중', '검증 중', '확인 대기', '완료', '차단됨', '일시 정지', '중단', '기준 검토',
    ])
    // An event no Goal has, and a cable the rack handed over, are drawn from the jack as written.
    expect(laneCableGoalSource(fromGoal('TASK_CREATED'), titleOf)).toBeNull()
    expect(laneCableGoalSource(cable('handed-over', 'goal:g-1.out.completed', 'group:makers.in.dispatch_one'), titleOf)).toBeNull()
  })

  it('draws the row with the Goal and its event, and offers the way to the lane of that Goal', () => {
    const rows = makerRows([patch('goal-wake', [fromGoal('GOAL_AWAITING_CONFIRMATION')])])
    const onJumpToLane = vi.fn()
    const { container } = render(h(LaneCableBand, bandProps(rows, {
      goalTitleOf: titleOf,
      peerLaneOf: (row) => (row.peer?.kind === 'goal' ? { id: `lane:goal:${row.peer.goalId}`, title: '출시 준비' } : null),
      onJumpToLane,
    })))
    const row = container.querySelector('[data-testid="lane-cable-lane:keeper:maker-goal-wake/from-goal"]')
    expect(row?.querySelector('.ln-cable-flow-text')?.textContent?.replace(/\s+/g, ' ').trim()).toBe('목표 출시 준비 · 확인 대기 → makers (쉬는 Keeper 1명)')
    // The title can be cut in the row, and two Goals can share one: the hover says it whole with the id.
    expect(row?.querySelector('.ln-cable-goal')?.getAttribute('title')).toBe('출시 준비 · g-1')
    expect(row?.querySelector('.ln-cable-flow')?.getAttribute('aria-label')).toContain('목표 「출시 준비」 · 확인 대기 → makers (쉬는 Keeper 1명)')
    fireEvent.click(row?.querySelector('.ln-peer-jump') as HTMLButtonElement)
    expect(onJumpToLane).toHaveBeenCalledWith('lane:goal:g-1')
  })

  it('does not write the Goal a second time as what the cable last fired for', () => {
    const lastOf = (lastSubjectKey: string) => {
      const fired = { ...fromGoal('GOAL_COMPLETED'), lastFiredAt: 1_797_000_000, lastSubjectKey }
      const { container } = render(h(LaneCableBand, bandProps(makerRows([patch('goal-wake', [fired])]), { goalTitleOf: titleOf })))
      const text = container.querySelector('.ln-cable-last')?.textContent?.replace(/\s+/g, ' ').trim()
      cleanup()
      return text
    }
    // The firing of a Goal's own jack is about that Goal: the row names it once, by its title.
    expect(lastOf('g-1')).toMatch(/울림$/)
    // Another subject is still said.
    expect(lastOf('task-009')).toMatch(/울림 · task-009$/)
  })

  it('writes a Goal the list does not hold by its id once, in the row and in the hover', () => {
    const rows = makerRows([patch('goal-wake', [fromGoal('GOAL_COMPLETED')])])
    const { container } = render(h(LaneCableBand, bandProps(rows, { goalTitleOf: () => null })))
    const goal = container.querySelector('.ln-cable-goal')
    expect(goal?.textContent).toBe('g-1')
    expect(goal?.getAttribute('title')).toBe('g-1')
  })
})

describe('lane cable band: what narrows a cable', () => {
  it('writes each condition of a cable beside it, and nothing beside a cable that has none', () => {
    const rows = makerRows([
      patch('narrowed', [
        cable('open', 'domain:tasks.out.task_created', 'keeper:maker.in.inbox'),
        cable('one-goal', 'domain:tasks.out.task_submitted', 'keeper:maker.in.inbox', {
          whenFilter: 'goal:g-1',
          excludeActor: true,
          gate: 'group_has_idle:makers',
        }),
      ]),
    ])
    const view = render(h(LaneCableBand, bandProps(rows, { goalTitleOf: (goalId) => (goalId === 'g-1' ? '출시 준비' : null) })))
    expect(view.queryByTestId('lane-cable-conds-lane:keeper:maker-narrowed/open')).toBeNull()
    const pills = [...view.getByTestId('lane-cable-conds-lane:keeper:maker-narrowed/one-goal').querySelectorAll('.ln-cable-cond')]
    expect(pills.map((pill) => [pill.getAttribute('data-kind'), pill.textContent])).toEqual([
      ['signals', '목표 「출시 준비」 신호만'],
      ['actor', '작성자 본인 제외'],
      // The gate is worded by the function the rack describes a gate with, whatever words it uses.
      ['gate', `통과 조건: ${humanGateLabel('group_has_idle:makers')}`],
    ])
    // The hover keeps the setting as the patch file writes it, which names the Goal by its id.
    expect(pills[0]?.getAttribute('title')).toBe('목표 「출시 준비」 신호만 (when = goal:g-1)')
  })
})

describe('lane cable band: a cable that carries one Goal\'s signals, on the card of that Goal', () => {
  it('lists it as a cable that leaves the lane, beside the filter that put it there and the way to where it ends', () => {
    const rows = cablesReachingLane(
      [
        patch('handoff', [
          cable('one-goal', 'domain:tasks.out.task_submitted', 'keeper:lead.in.inbox', {
            whenFilter: 'goal:g-1',
            wake: 'CARRY',
            lastFiredAt: 1_797_000_000,
            lastSubjectKey: 'task-005',
          }),
          cable('every-task', 'domain:tasks.out.task_submitted', 'keeper:lead.in.inbox'),
        ]),
      ],
      { keeperNames: [], groups: [], goalIds: ['g-1'], addonModules: [] },
    )
    // The twin with no filter carries Tasks of every Goal and of none, so it is no cable of this lane.
    expect(rows.map((row) => row.cable.id)).toEqual(['one-goal'])
    expect(laneCableCountParts(laneCableCounts(rows))).toEqual(['나감 1'])
    const view = render(h(LaneCableBand, bandProps(rows, {
      laneId: 'lane:goal:g-1',
      goalTitleOf: (goalId) => (goalId === 'g-1' ? '출시 준비' : null),
      peerLaneOf: (row) => (row.peer?.kind === 'keeper' ? { id: `lane:keeper:${row.peer.name}`, title: `${row.peer.name} 작업 흐름` } : null),
    })))
    const row = view.getByTestId('lane-cable-lane:goal:g-1-handoff/one-goal')
    expect([row.getAttribute('data-direction'), row.getAttribute('data-effect')]).toEqual(['out', 'leaves'])
    expect(row.querySelector('.ln-cable-dir')?.textContent).toBe('나감')
    expect([...row.querySelectorAll('.ln-cable-cond')].map((pill) => pill.textContent)).toEqual(['목표 「출시 준비」 신호만'])
    expect(row.querySelector('.ln-cable-last')?.textContent).toContain('task-005')
    expect(view.getByTestId('lane-cable-peer-lane:goal:g-1-handoff/one-goal').getAttribute('title')).toBe('lead 작업 흐름 카드로 이동')
  })
})

describe('the titles of the Goals the list holds', () => {
  it('names a Goal on a lane card and an active Goal no lane holds by its own title', () => {
    const titles = goalTitlesById(
      [{ goals: [{ id: 'g-1', title: '출시' }, { id: 'g-2', title: '회고' }] }, { goals: [] }],
      [{ id: 'g-3', title: '다음 분기' }],
    )
    expect([...titles].sort()).toEqual([['g-1', '출시'], ['g-2', '회고'], ['g-3', '다음 분기']])
    expect(titles.get('g-closed')).toBeUndefined()
  })
})
