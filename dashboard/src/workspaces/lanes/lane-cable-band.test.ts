// @vitest-environment happy-dom
import { afterEach, describe, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render } from '@testing-library/react'
import { h } from '../../lib/html'
import {
  LaneCableBand,
  LaneCableSummary,
  laneCableCounts,
  laneCableRowsInFlowOrder,
  laneCableSilence,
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

function makerRows(patches: readonly LanePatchLink[] = [cycle]): readonly LaneCableRow[] {
  return cablesReachingLane(patches, { keeperNames: ['maker'], groups: ['makers'], addonModules: [] })
}

function bandProps(rows: readonly LaneCableRow[], over: Partial<LaneCableBandProps> = {}): LaneCableBandProps {
  return {
    laneId: 'lane:keeper:maker',
    laneTitle: 'maker 작업 흐름',
    rows,
    patchesPartlyRead: false,
    peerLaneOf: () => null,
    onOpenPatch: vi.fn(),
    onOpenPatchbay: vi.fn(),
    onJumpToLane: vi.fn(),
    ...over,
  }
}

describe('lane cable band: what a lane card says about the patchbay', () => {
  it('counts the cables each way and finds the one that fired last', () => {
    const rows = makerRows()
    expect(laneCableCounts(rows)).toEqual({ waking: 2, leaving: 1 })
    expect(laneLastFiredCable(rows)?.cable.id).toBe('to-reviewers')
    expect(laneLastFiredCable(rows.filter((row) => row.cable.lastFiredAt === null))).toBeNull()
    // What wakes the lane is listed before where its events go.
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
  })

  it('draws one row per cable with its direction, its two ends, and when it last fired for what', () => {
    const onOpenPatch = vi.fn()
    const onJumpToLane = vi.fn()
    const view = render(h(LaneCableBand, bandProps(makerRows(), {
      onOpenPatch,
      onJumpToLane,
      peerLaneOf: (row) => (row.peer?.kind === 'group' ? { id: 'lane:keeper:reviewer', title: 'reviewer 작업 흐름' } : null),
    })))
    const band = view.getByTestId('lane-cables-lane:keeper:maker')
    expect(band.getAttribute('data-count')).toBe('3')
    expect(band.textContent).toContain('깨우는 케이블 2 · 나가는 케이블 1')

    const incoming = view.getByTestId('lane-cable-lane:keeper:maker-cycle-to-makers')
    expect(incoming.getAttribute('data-direction')).toBe('in')
    expect(incoming.textContent).toContain('깨움')
    expect(incoming.textContent).toContain('작업 생성 → makers (빈 담당 1명)')
    expect(incoming.textContent).toContain('울림 · task-001')

    const outgoing = view.getByTestId('lane-cable-lane:keeper:maker-cycle-to-reviewers')
    expect(outgoing.getAttribute('data-direction')).toBe('out')
    expect(outgoing.textContent).toContain('reviewer 작업 흐름 ↗')

    // A source the dashboard's parsers do not read is printed as the patch wrote it, and a jack the
    // server cannot ring says so instead of "never fired".
    const fromGoal = view.getByTestId('lane-cable-lane:keeper:maker-cycle-goal-to-makers')
    expect(fromGoal.getAttribute('data-direction')).toBe('in')
    expect(fromGoal.textContent).toContain('goal:g-1.out.executing → makers (빈 담당 1명)')
    expect(fromGoal.textContent).toContain('이 잭은 지금 울릴 수 없어요')
    expect(fromGoal.getAttribute('data-silent')).toBe('true')

    fireEvent.click(outgoing.querySelector('.ln-cable-flow')!)
    expect(onOpenPatch).toHaveBeenCalledWith('cycle')
    fireEvent.click(outgoing.querySelector('.ln-peer-jump')!)
    expect(onJumpToLane).toHaveBeenCalledWith('lane:keeper:reviewer')
  })

  it('offers the patchbay on a lane no cable reaches, and does not claim so when patch files were refused', () => {
    const onOpenPatchbay = vi.fn()
    const view = render(h(LaneCableBand, bandProps([], { onOpenPatchbay })))
    expect(view.getByTestId('lane-cables-lane:keeper:maker').textContent).toContain('이 레인에 닿는 케이블이 없어요.')
    fireEvent.click(view.getByTestId('lane-cables-open-lane:keeper:maker'))
    expect(onOpenPatchbay).toHaveBeenCalledTimes(1)
    cleanup()

    const partial = render(h(LaneCableBand, bandProps([], { patchesPartlyRead: true })))
    expect(partial.getByTestId('lane-cables-lane:keeper:maker').textContent).toContain('읽은 패치에는 이 레인에 닿는 케이블이 없어요.')
  })

  it('sums a lane up in one line for a quiet row, and draws nothing for a lane without cables', () => {
    const view = render(h(LaneCableSummary, { laneId: 'lane:keeper:maker', rows: makerRows() }))
    const line = view.getByTestId('lane-cable-summary-lane:keeper:maker')
    expect(line.textContent).toContain('케이블 깨움 2 · 나감 1')
    expect(line.textContent).toContain('울림')
    cleanup()
    const none = render(h(LaneCableSummary, { laneId: 'lane:keeper:maker', rows: [] }))
    expect(none.container.textContent).toBe('')
  })
})
