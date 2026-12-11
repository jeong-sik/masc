import { describe, expect, it } from 'vitest'
import {
  cableFlowStateLabel,
  type CableFlowState,
  type PatchbayCable,
  type PatchbayGroup,
  type PatchbayUtility,
} from './patchbay-model'
import {
  cableGateExpr,
  chipFlowState,
  drawnCableState,
  drawnCableStates,
  jackRingsFor,
  patchListLine,
  patchStatusSentence,
  readPatchStatus,
  type CableDrawContext,
  type PatchStatusInput,
} from './patchbay-rack-status'

const NOW = 1_700_000_000

function cable(id: string, fromJack: string, toJack: string, extra: Partial<PatchbayCable> = {}): PatchbayCable {
  return {
    id,
    fromJack,
    toJack,
    wake: 'NOW',
    whenFilter: 'any',
    excludeActor: false,
    gate: null,
    lastDigest: null,
    ...extra,
  }
}

function gateUtility(id: string, gate: string): PatchbayUtility {
  return { id, kind: 'GATE', slots: [], gate, branches: [], joinProgress: [] }
}

function group(id: string, name: string, statuses: readonly ('IDLE' | 'BUSY')[]): PatchbayGroup {
  return {
    id,
    name,
    description: '',
    instructions: '',
    goals: [],
    members: statuses.map((status, i) => ({ name: `${id}-${i}`, status })),
    inboxDepth: 0,
    inboxItems: [],
    outJacks: [],
  }
}

const REVIEWERS_BUSY = [group('reviewers', '리뷰어', ['BUSY'])]

function drawContext(utilities: readonly PatchbayUtility[] = []): CableDrawContext {
  return { utilities, gateContext: { groups: REVIEWERS_BUSY }, groups: REVIEWERS_BUSY, nowSec: NOW, producedByJack: new Map() }
}

function statusOf(
  cables: readonly PatchbayCable[],
  extra: Partial<PatchStatusInput> & { readonly pulsing?: ReadonlySet<string> } = {},
): PatchStatusInput {
  const utilities = extra.utilities ?? []
  return {
    enabled: true,
    cables,
    states: drawnCableStates(cables, drawContext(utilities), extra.pulsing ?? new Set()),
    utilities,
    groupNameById: new Map([['reviewers', '리뷰어']]),
    nowSec: NOW,
    ...extra,
  }
}

// The shape of 「WKBL 넘겨주기」: one domain port wired to three Keepers.
const HANDOFF = [
  cable('c1', 'domain:verifier.out.verdict_approved', 'keeper:wkbl-data.in.inbox', { lastFiredAt: NOW - 30, lastSubjectKey: 'task-1' }),
  cable('c2', 'domain:verifier.out.verdict_approved', 'keeper:wkbl-front.in.inbox', { lastFiredAt: NOW - 600, lastDigest: 'd2' }),
  cable('c3', 'domain:verifier.out.verdict_approved', 'keeper:wkbl-web-leader.in.inbox'),
]
const GATED = cable('gated', 'utility:g.out.fire', 'keeper:a.in.inbox', { lastSubjectKey: 'task-4' })
const STALL = cable('stall', 'keeper:a.out.stalled', 'group:reviewers.in.dispatch_one', { lastDigest: 's' })
const CLOSED_GATE = [gateUtility('g', 'group_has_idle:reviewers')]

describe('cableGateExpr', () => {
  it('reads the cable gate first, then the gate of the GATE utility the cable leaves', () => {
    const gate = gateUtility('g', 'group_has_idle:reviewers')
    expect(cableGateExpr(cable('a', 'utility:g.out.fire', 'keeper:a.in.inbox', { gate: 'false' }), [gate])).toBe('false')
    expect(cableGateExpr(cable('a', 'utility:g.out.fire', 'keeper:a.in.inbox'), [gate])).toBe('group_has_idle:reviewers')
  })

  it('finds no gate on a plain cable or on one entering the GATE utility', () => {
    const gate = gateUtility('g', 'false')
    expect(cableGateExpr(cable('a', 'domain:tasks.out.task_submitted', 'keeper:a.in.inbox'), [gate])).toBeNull()
    expect(cableGateExpr(cable('a', 'domain:tasks.out.task_submitted', 'utility:g.in.trigger'), [gate])).toBeNull()
  })
})

describe('drawnCableState', () => {
  it('gives the handoff cables the states the overlay draws: now, history, waiting', () => {
    expect([...drawnCableStates(HANDOFF, drawContext(), new Set()).entries()])
      .toEqual([['c1', 'live'], ['c2', 'warm'], ['c3', 'standby']])
  })

  it('draws a cable leaving a closed GATE as blocked and a stall alert with a record as stalled', () => {
    expect(drawnCableState(GATED, drawContext(CLOSED_GATE), false)).toMatchObject({ kind: 'gate', gateState: 'closed', flowState: 'blocked' })
    expect(drawnCableState(STALL, drawContext(), false).flowState).toBe('stalled')
  })

  it('draws a cable under a simulated pulse as live', () => {
    expect(drawnCableStates(HANDOFF, drawContext(), new Set(['c3'])).get('c3')).toBe('live')
  })
})

describe('chipFlowState', () => {
  const states = new Map<string, CableFlowState>([
    ['live', 'live'],
    ['warm', 'warm'],
    ['standby', 'standby'],
    ['blocked', 'blocked'],
    ['stalled', 'stalled'],
  ])

  it('lets a stop speak before a signal, and a signal before history', () => {
    expect(chipFlowState(['live', 'blocked'], states)).toBe('blocked')
    expect(chipFlowState(['live', 'stalled'], states)).toBe('stalled')
    expect(chipFlowState(['warm', 'live'], states)).toBe('live')
    expect(chipFlowState(['standby', 'warm'], states)).toBe('warm')
  })

  it('reads a chip whose cables have no state as waiting', () => {
    expect(chipFlowState(['gone'], states)).toBe('standby')
    expect(chipFlowState([], states)).toBe('standby')
  })

  it('names each state with the overlay label', () => {
    expect((['live', 'warm', 'standby', 'blocked', 'stalled'] as const).map(cableFlowStateLabel))
      .toEqual(['지금 통과 중', '통과 이력', '첫 신호 대기', '차단됨', '정체'])
  })
})

describe('readPatchStatus', () => {
  it('says the handoff is on, passed 30 seconds ago, carries one signal now and has nothing blocked', () => {
    const parts = readPatchStatus(statusOf(HANDOFF))
    expect(patchStatusSentence(parts)).toBe('켜짐 · 마지막 통과 30초 전 · 통과 중 1')
    expect(parts.flowingCount).toBe(1)
  })

  it('says a patch with no pass has passed nothing yet, and leaves out counts of zero', () => {
    const parts = readPatchStatus(statusOf([cable('c', 'domain:tasks.out.task_submitted', 'keeper:a.in.inbox')], { enabled: false }))
    expect(patchStatusSentence(parts)).toBe('꺼짐 · 마지막 통과 아직 없음')
    expect(parts.enabled).toBe(false)
  })

  it('says the time is unknown when cables passed but none kept a time', () => {
    expect(readPatchStatus(statusOf([STALL])).lastPass).toBe('마지막 통과 시각 모름')
  })

  it('counts a closed gate as 차단 with its cable and condition, and not a stall alert', () => {
    const parts = readPatchStatus(statusOf([STALL, GATED], { utilities: CLOSED_GATE }))
    expect(parts.blockedCount).toBe(1)
    expect(parts.blocked).toMatch(/^차단 1 \(.+ → .+: 통과 조건 닫힘: 리뷰어에 쉬는 Keeper 있을 때\)$/)
  })

  it('counts a cable under a simulated pulse as 통과 중, as it is drawn', () => {
    expect(readPatchStatus(statusOf(HANDOFF, { pulsing: new Set(['c3']) })).flowing).toBe('통과 중 2')
  })
})

describe('a cable from a jack nothing rings', () => {
  // The server answers per out jack whether something rings it; for an add-on that is not installed it says not.
  const SILENT = cable('s1', 'addon:gone/wkbl.out.action_completed:publish', 'keeper:a.in.inbox')
  const silentContext = (): CableDrawContext => ({
    ...drawContext(),
    producedByJack: new Map([['addon:gone/wkbl.out.action_completed:publish', false], ['domain:tasks.out.task_submitted', true]]),
  })

  it('is drawn 울리지 않음, not 첫 신호 대기, while nothing has passed it', () => {
    expect(drawnCableState(SILENT, silentContext(), false).flowState).toBe('silent')
    expect(cableFlowStateLabel('silent')).toBe('울리지 않음')
    // A jack the server rings, or one it does not name, still waits for its first signal.
    expect(drawnCableState(cable('r1', 'domain:tasks.out.task_submitted', 'keeper:a.in.inbox'), silentContext(), false).flowState).toBe('standby')
    expect(drawnCableState(cable('u1', 'utility:join.out.fire', 'keeper:a.in.inbox'), silentContext(), false).flowState).toBe('standby')
  })

  it('is drawn 울리지 않음 behind a closed gate too: opening the gate would not let a signal through', () => {
    const behindGate = cable('gs', 'utility:g.out.fire', 'keeper:a.in.inbox')
    const ctx = { ...drawContext(CLOSED_GATE), producedByJack: new Map([['utility:g.out.fire', false]]) }
    expect(drawnCableState(behindGate, ctx, false).flowState).toBe('silent')
    expect(drawnCableState(behindGate, drawContext(CLOSED_GATE), false).flowState).toBe('blocked')
  })

  it('takes a saved cable’s answer inside its patch over the snapshot’s, which does not cover utility outputs', () => {
    const rings = jackRingsFor(
      [{ jack: 'addon:run1/wkbl.out.action_completed:publish', produced: true }, { jack: 'domain:tasks.out.task_created', produced: true }],
      [
        cable('a', 'addon:run1/wkbl.out.action_completed:publish', 'keeper:a.in.inbox', { fromJackProduced: false }),
        cable('u', 'utility:join.out.fire', 'keeper:a.in.inbox', { fromJackProduced: false }),
        cable('draft', 'domain:tasks.out.task_created', 'keeper:a.in.inbox'),
      ],
    )
    expect([...rings]).toEqual([
      ['addon:run1/wkbl.out.action_completed:publish', false],
      ['domain:tasks.out.task_created', true],
      ['utility:join.out.fire', false],
    ])
  })

  it('keeps its history when a signal did pass it once', () => {
    const passed = cable('s2', 'addon:gone/wkbl.out.action_completed:publish', 'keeper:a.in.inbox', { lastDigest: 'd1' })
    expect(drawnCableState(passed, silentContext(), false).flowState).toBe('warm')
  })

  it('is counted in the 상태 sentence, and a chip with it says so before a signal now', () => {
    const cables = [SILENT, cable('r1', 'domain:tasks.out.task_submitted', 'keeper:a.in.inbox', { lastFiredAt: NOW - 10 })]
    const states = drawnCableStates(cables, silentContext(), new Set())
    const parts = readPatchStatus({ ...statusOf(cables), states })
    expect(patchStatusSentence(parts)).toBe('켜짐 · 마지막 통과 10초 전 · 통과 중 1 · 울리지 않음 1')
    expect(chipFlowState(['s1', 'r1'], states)).toBe('silent')
  })
})

describe('a patch in the patch list', () => {
  it('says on or off, the last pass and the counts, without why a cable is blocked', () => {
    const parts = {
      enabled: true,
      power: '켜짐',
      lastPass: '마지막 통과 3분 전',
      flowing: '통과 중 1',
      blocked: '차단 2 (작업 제출 → reviewers: 승인 대기 없을 때)',
      silent: '울리지 않음 1',
      flowingCount: 1,
      blockedCount: 2,
    }
    expect(patchListLine(parts)).toBe('켜짐 · 마지막 통과 3분 전 · 통과 중 1 · 차단 2 · 울리지 않음 1')
    expect(patchListLine({ ...parts, enabled: false, power: '꺼짐', flowing: null, blocked: null, blockedCount: 0, silent: null }))
      .toBe('꺼짐 · 마지막 통과 3분 전')
  })
})
