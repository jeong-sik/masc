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
import { cablesReachingLane } from './lane-patch-reach'
import type { LaneCableFields, LanePatchLink } from './lanes-patch-links'

afterEach(cleanup)

function cable(id: string, fromJack: string, toJack: string, over: Partial<LaneCableFields> = {}): LaneCableFields {
  return { id, fromJack, toJack, wake: 'NOW', lastFiredAt: null, lastSubjectKey: null, fromJackProduced: true, ...over }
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
    patchesPartlyRead: false,
    firingsUnread: false,
    peerLaneOf: () => null,
    onOpenPatch: vi.fn(),
    onOpenPatchbay: vi.fn(),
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
      patch('rack', [{ id: 'c', fromJack: 'domain:tasks.out.task_created', toJack: 'keeper:maker.in.inbox', wake: 'NOW', lastFiredAt: null, lastSubjectKey: null }]),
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
    expect(incoming.textContent).toContain('작업 생성 → makers (빈 담당 1명)')
    expect(incoming.textContent).toContain('울림 · task-001')

    const outgoing = view.getByTestId('lane-cable-lane:keeper:maker-cycle/to-reviewers')
    expect(outgoing.getAttribute('data-effect')).toBe('leaves')
    expect(outgoing.querySelector('.ln-cable-dir')?.textContent).toBe('나감')
    expect(outgoing.textContent).toContain('reviewer 작업 흐름 ↗')

    // A source the dashboard's parsers do not read is printed as the patch wrote it, and a jack the
    // server cannot ring says so instead of "never fired".
    const fromGoal = view.getByTestId('lane-cable-lane:keeper:maker-cycle/goal-to-makers')
    expect(fromGoal.getAttribute('data-direction')).toBe('in')
    expect(fromGoal.textContent).toContain('goal:g-1.out.executing → makers (빈 담당 1명)')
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

  it('offers the patchbay on a lane no cable reaches, and does not claim so when patch files were refused', () => {
    const onOpenPatchbay = vi.fn()
    const view = render(h(LaneCableBand, bandProps([], { onOpenPatchbay })))
    expect(view.getByTestId('lane-cables-lane:keeper:maker').querySelector('.ln-cables-none')?.textContent?.trim())
      .toBe('이 흐름에 닿는 케이블이 없어요.')
    fireEvent.click(view.getByTestId('lane-cables-open-lane:keeper:maker'))
    expect(onOpenPatchbay).toHaveBeenCalledTimes(1)
    cleanup()

    const partial = render(h(LaneCableBand, bandProps([], { patchesPartlyRead: true })))
    expect(partial.getByTestId('lane-cables-lane:keeper:maker').querySelector('.ln-cables-none')?.textContent?.trim())
      .toBe('읽은 패치에는 이 흐름에 닿는 케이블이 없어요.')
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
