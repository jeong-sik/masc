import { describe, expect, it } from 'vitest'
import type { CableFlowState, PatchbayCable } from './patchbay-model'
import {
  producedWord,
  summarizeModule,
  summaryPosition,
  type ModulePatchContext,
  type ModuleSummaryInput,
} from './patchbay-module-summary'

function cable(id: string, fromJack: string, toJack: string): PatchbayCable {
  return { id, fromJack, toJack, wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null, lastDigest: null }
}

const SUMMARY = 'addon:run1/wkbl.out.summary'
const DONE = 'addon:run1/wkbl.out.action_completed:publish_card'

const WKBL: ModuleSummaryInput = {
  kicker: 'Add-on',
  title: 'wkbl',
  description: null,
  outPorts: [
    { jack: SUMMARY, label: '요약' },
    { jack: DONE, label: '실행 끝남' },
  ],
  inPorts: [
    { jack: 'addon:run1/wkbl.in.refresh', label: '새로고침' },
    { jack: 'addon:run1/wkbl.in.act:publish_card', label: '실행: publish_card' },
  ],
  outJacks: [{ jack: SUMMARY, produced: true }],
}

function context(cables: readonly PatchbayCable[], states: readonly [string, CableFlowState][]): ModulePatchContext {
  return {
    cables,
    states: new Map(states),
    groupNameById: new Map([['reviewers', '리뷰어']]),
    utilById: new Map(),
  }
}

describe('summarizeModule', () => {
  it('lists each 내보냄 jack with whether the server rings it and the state of its cables', () => {
    const cables = [
      cable('to-data', SUMMARY, 'keeper:wkbl-data.in.inbox'),
      cable('to-reviewers', SUMMARY, 'group:reviewers.in.dispatch_one'),
    ]
    const summary = summarizeModule(WKBL, context(cables, [['to-data', 'live'], ['to-reviewers', 'blocked']]))
    expect(summary.emits).toEqual([
      // A stop speaks first, as on the flow chips.
      { jack: SUMMARY, label: '요약', produced: true, state: 'blocked' },
      // The server does not offer this jack here, so whether it rings is not known.
      { jack: DONE, label: '실행 끝남', produced: null, state: null },
    ])
  })

  it('names where each cable goes, in cable order, with the drawn state of that cable', () => {
    const cables = [
      cable('to-data', SUMMARY, 'keeper:wkbl-data.in.inbox'),
      cable('to-reviewers', SUMMARY, 'group:reviewers.in.dispatch_one'),
      cable('elsewhere', 'domain:verifier.out.verdict_approved', 'keeper:wkbl-data.in.inbox'),
    ]
    const summary = summarizeModule(WKBL, context(cables, [['to-data', 'live'], ['to-reviewers', 'blocked'], ['elsewhere', 'warm']]))
    expect(summary.destinations.map((d) => [d.cableId, d.from, d.state])).toEqual([
      ['to-data', '요약', 'live'],
      ['to-reviewers', '요약', 'blocked'],
    ])
    expect(summary.destinations[0]!.to).toContain('wkbl-data')
    expect(summary.destinations[1]!.to).toContain('리뷰어')
  })

  it('has no destination when no cable leaves the module, and names the cables that arrive at each 받음 jack', () => {
    const summary = summarizeModule(WKBL, context([cable('in', 'domain:tasks.out.task_submitted', 'addon:run1/wkbl.in.refresh')], [['in', 'warm']]))
    expect(summary.destinations).toEqual([])
    expect(summary.takes.map((p) => [p.label, p.arrivals.map((a) => [a.cableId, a.to, a.state])])).toEqual([
      ['새로고침', [['in', '새로고침', 'warm']]],
      ['실행: publish_card', []],
    ])
    expect(summary.takes[0]!.arrivals[0]!.from).not.toBe('')
    expect(summary.description).toBeNull()
  })

  it('opens under a top-shelf module and over a bottom-shelf one', () => {
    const module = { left: 100, top: 300, bottom: 360 }
    const card = { width: 240, height: 120 }
    const viewport = { width: 1100, height: 800 }
    expect(summaryPosition(module, card, 'top', viewport)).toEqual({ left: 100, top: 366 })
    expect(summaryPosition(module, card, 'bot', viewport)).toEqual({ left: 100, top: 174 })
  })

  it('moves back inside the window when the module sits near an edge', () => {
    const card = { width: 280, height: 200 }
    const viewport = { width: 1100, height: 800 }
    // The 보기 group's right end: the card would run 157 px past the window.
    expect(summaryPosition({ left: 977, top: 40, bottom: 90 }, card, 'top', viewport).left).toBe(1100 - 8 - 280)
    // A bottom-shelf module near the top has no room above it.
    expect(summaryPosition({ left: 10, top: 60, bottom: 120 }, card, 'bot', viewport).top).toBe(8)
    // A top-shelf module near the bottom has no room under it.
    expect(summaryPosition({ left: 10, top: 640, bottom: 700 }, card, 'top', viewport).top).toBe(800 - 8 - 200)
    // A card larger than the window keeps its top-left corner in sight.
    expect(summaryPosition({ left: 50, top: 50, bottom: 90 }, { width: 2000, height: 2000 }, 'top', viewport)).toEqual({ left: 8, top: 8 })
  })

  it('says whether a jack rings in words', () => {
    expect([producedWord(true), producedWord(false)]).toEqual(['울릴 수 있음', '울리지 않음'])
  })
})
