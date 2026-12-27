import { describe, expect, it } from 'vitest'
import {
  cableFlowStateLabel,
  newestUndelivered,
  type CableFlowState,
  type PatchbayCable,
  type PatchbayGroup,
  type PatchbayUndelivered,
  type PatchbayUtility,
} from '../../patchbay/patchbay-model'
import {
  cableGateExpr,
  chipBlockedReasons,
  chipFlowState,
  drawnCableState,
  drawnCableStates,
  jackRingsFor,
  LAST_PASS_UNKNOWN,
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
    ...extra,
  }
}

function gateUtility(id: string, gate: string): PatchbayUtility {
  return { id, kind: 'GATE', gate, branches: [] }
}

function group(id: string, name: string, statuses: readonly ('IDLE' | 'BUSY')[]): PatchbayGroup {
  return {
    id,
    name,
    description: '',
    instructions: '',
    goals: [],
    members: statuses.map((status, i) => ({ name: `${id}-${i}`, status })),
    requiredIdentities: [],
    outJacks: [],
    checks: [],
    checkRuns: null,
  }
}

const REVIEWERS_BUSY = [group('reviewers', '리뷰어', ['BUSY'])]

function drawContext(utilities: readonly PatchbayUtility[] = []): CableDrawContext {
  return { utilities, gateContext: { groups: REVIEWERS_BUSY }, nowSec: NOW, producedByJack: new Map() }
}

function statusOf(
  cables: readonly PatchbayCable[],
  extra: Partial<PatchStatusInput> & { readonly observed?: ReadonlySet<string> } = {},
): PatchStatusInput {
  const utilities = extra.utilities ?? []
  return {
    enabled: true,
    cables,
    states: drawnCableStates(cables, drawContext(utilities), extra.observed ?? new Set()),
    utilities,
    groupNameById: new Map([['reviewers', '리뷰어']]),
    nowSec: NOW,
    ...extra,
  }
}

// The shape of 「WKBL 넘겨주기」: one domain port wired to three Keepers.
const HANDOFF = [
  cable('c1', 'domain:verifier.out.verdict_approved', 'keeper:wkbl-data.in.inbox', { lastFiredAt: NOW - 30, lastSubjectKey: 'task-1' }),
  cable('c2', 'domain:verifier.out.verdict_approved', 'keeper:wkbl-front.in.inbox', { lastFiredAt: NOW - 600 }),
  cable('c3', 'domain:verifier.out.verdict_approved', 'keeper:wkbl-web-leader.in.inbox'),
]
const GATED = cable('gated', 'utility:g.out.fire', 'keeper:a.in.inbox', { lastSubjectKey: 'task-4' })
const CLOSED_GATE = [gateUtility('g', 'group_has_idle:reviewers')]

describe('cableGateExpr', () => {
  it('requires both the source utility and the cable to pass', () => {
    for (const gate of [null, 'true', 'approval_clear', 'goal_phase:g=complete']) {
      const output = { ...GATED, gate }
      expect(drawnCableState(output, drawContext(CLOSED_GATE), false).flowState).toBe('blocked')
    }
    const open = drawContext([gateUtility('g', 'approval_clear')])
    expect(drawnCableState({ ...GATED, gate: 'false' }, open, false).gateState).toBe('closed')
    expect(drawnCableState({ ...GATED, gate: 'true' }, open, false).gateState).toBe('open')
    expect(drawnCableState({ ...GATED, gate: 'goal_phase:g=complete' }, open, false).gateState).toBe('dynamic')
  })

  it('keeps both conditions legible on the blocked route', () => {
    const output = { ...GATED, gate: 'approval_clear' }
    const reasons = chipBlockedReasons([output.id], statusOf([output], { utilities: CLOSED_GATE }))
    expect(reasons).toHaveLength(1)
    expect(reasons[0]).toContain('리뷰어')
    expect(reasons[0]).toContain('승인 대기 없을 때')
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

  it('draws a cable leaving a closed GATE as blocked', () => {
    expect(drawnCableState(GATED, drawContext(CLOSED_GATE), false)).toMatchObject({ kind: 'gate', gateState: 'closed', flowState: 'blocked' })
  })

  it('draws a cable with a new dispatch as live', () => {
    expect(drawnCableStates(HANDOFF, drawContext(), new Set(['c3'])).get('c3')).toBe('live')
  })
})

describe('chipFlowState', () => {
  const states = new Map<string, CableFlowState>([
    ['live', 'live'],
    ['warm', 'warm'],
    ['standby', 'standby'],
    ['blocked', 'blocked'],
  ])

  it('lets a stop speak before a signal, and a signal before history', () => {
    expect(chipFlowState(['live', 'blocked'], states)).toBe('blocked')
    expect(chipFlowState(['warm', 'live'], states)).toBe('live')
    expect(chipFlowState(['standby', 'warm'], states)).toBe('warm')
  })

  it('reads a chip whose cables have no state as waiting', () => {
    expect(chipFlowState(['gone'], states)).toBe('standby')
    expect(chipFlowState([], states)).toBe('standby')
  })

  it('returns a non-empty overlay label for each state', () => {
    for (const s of ['live', 'warm', 'standby', 'blocked'] as const) {
      expect(cableFlowStateLabel(s).length).toBeGreaterThan(0)
    }
  })
})

describe('readPatchStatus', () => {
  it('says the handoff is on, passed 30 seconds ago, carries one signal now and has nothing blocked', () => {
    const parts = readPatchStatus(statusOf(HANDOFF))
    expect(patchStatusSentence(parts)).toBe('켜짐 · 마지막 통과 30초 전 · 최근 활동 1')
    expect(parts.flowingCount).toBe(1)
  })

  it('says a patch with no pass has passed nothing yet, and leaves out counts of zero', () => {
    const parts = readPatchStatus(statusOf([cable('c', 'domain:tasks.out.task_submitted', 'keeper:a.in.inbox')], { enabled: false }))
    expect(patchStatusSentence(parts)).toBe('꺼짐 · 마지막 통과 아직 없음')
    expect(parts.enabled).toBe(false)
  })

  it('counts a closed gate as 차단 with its cable and condition', () => {
    const parts = readPatchStatus(statusOf([GATED], { utilities: CLOSED_GATE }))
    expect(parts.blockedCount).toBe(1)
    expect(parts.blocked).toMatch(/^차단 1 \(.+ → .+: 통과 조건 닫힘: 리뷰어에 쉬는 Keeper 있을 때\)$/)
  })

  it('counts a newly observed dispatch as recent activity', () => {
    expect(readPatchStatus(statusOf(HANDOFF, { observed: new Set(['c3']) })).flowing).toBe('최근 활동 2')
  })
})

describe('a cable whose newest event was not delivered', () => {
  // The passage record says the group had no member to take an event a minute ago.
  const NO_MEMBER: readonly PatchbayUndelivered[] = [{ reason: 'no_group_member', lastAt: NOW - 60 }]
  const HELD = cable('held', 'domain:tasks.out.task_submitted', 'group:g.in.dispatch_one', {
    lastFiredAt: NOW - 600,
    undelivered: NO_MEMBER,
  })
  // The same line on a cable that has delivered since.
  const SINCE = cable('since', 'domain:tasks.out.task_submitted', 'keeper:a.in.inbox', {
    lastFiredAt: NOW - 30,
    undelivered: NO_MEMBER,
  })

  it('is drawn 전하지 않음 and counted in the 상태 sentence, until a delivery is newer', () => {
    const cables = [HELD, SINCE]
    const states = drawnCableStates(cables, drawContext(), new Set())
    expect([...states.entries()]).toEqual([['held', 'undelivered'], ['since', 'live']])
    expect(patchStatusSentence(readPatchStatus({ ...statusOf(cables), states })))
      .toBe('켜짐 · 마지막 통과 30초 전 · 최근 활동 1 · 전하지 않음 1')
    expect(chipFlowState(['held', 'since'], states)).toBe('undelivered')
  })

  it('keeps the newest event’s reasons until a delivery is newer', () => {
    expect(newestUndelivered(HELD)).toEqual(NO_MEMBER)
    expect(newestUndelivered(SINCE)).toEqual([])
  })
})

describe('a cable a closed condition held', () => {
  const SHUT_LINES: readonly PatchbayUndelivered[] = [{ reason: 'gate_shut', lastAt: NOW - 60 }]
  const SHUT = cable('shut', 'domain:tasks.out.task_submitted', 'utility:g.in.trigger', { undelivered: SHUT_LINES })

  it('is neither drawn nor counted as 전하지 않음, and its record still names the condition', () => {
    const states = drawnCableStates([SHUT], drawContext(), new Set())
    expect(states.get('shut')).toBe('standby')
    expect(readPatchStatus({ ...statusOf([SHUT]), states }).undelivered).toBeNull()
    expect(newestUndelivered(SHUT)).toEqual(SHUT_LINES)
  })
})

describe('a cable whose passage record the server could not read', () => {
  // The server sends no passage for a saved cable only when it could not read the record.
  const UNREAD = cable('unread', 'domain:tasks.out.task_submitted', 'keeper:a.in.inbox', { lastFiredAt: null, undelivered: null })

  it('is drawn unknown, not waiting for a first signal, and leaves the last pass unknown', () => {
    const states = drawnCableStates([UNREAD], drawContext(), new Set())
    expect(states.get('unread')).toBe('unknown')
    expect(newestUndelivered(UNREAD)).toBeNull()
    expect(readPatchStatus({ ...statusOf([UNREAD]), states }).lastPass).toBe(LAST_PASS_UNKNOWN)
  })
})

describe('a cable from a jack nothing rings', () => {
  // The server answers per out jack whether something rings it; group:reviewers.out.artifact_published it says not.
  const SILENT = cable('s1', 'group:reviewers.out.artifact_published', 'keeper:a.in.inbox')
  const silentContext = (): CableDrawContext => ({
    ...drawContext(),
    producedByJack: new Map([['group:reviewers.out.artifact_published', false], ['domain:tasks.out.task_submitted', true]]),
  })

  it('is drawn silent, not standby, while nothing has passed it', () => {
    expect(drawnCableState(SILENT, silentContext(), false).flowState).toBe('silent')
    expect(cableFlowStateLabel('silent')).not.toBe(cableFlowStateLabel('standby'))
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

  it('is counted in the 상태 sentence, and a chip with it says so before a signal now', () => {
    const cables = [SILENT, cable('r1', 'domain:tasks.out.task_submitted', 'keeper:a.in.inbox', { lastFiredAt: NOW - 10 })]
    const states = drawnCableStates(cables, silentContext(), new Set())
    const parts = readPatchStatus({ ...statusOf(cables), states })
    expect(parts.silent).toBe(`${cableFlowStateLabel('silent')} 1`)
    expect(patchStatusSentence(parts)).toContain(parts.silent!)
    expect(chipFlowState(['s1', 'r1'], states)).toBe('silent')
  })
})

describe('a patch in the patch list', () => {
  it('says on or off, the last pass and the counts, without why a cable is blocked', () => {
    const parts = {
      enabled: true,
      power: '켜짐',
      lastPass: '마지막 통과 3분 전',
      flowing: '최근 활동 1',
      undelivered: '전하지 않음 1',
      blocked: '차단 2 (작업 제출 → reviewers: 승인 대기 없을 때)',
      silent: '울리지 않음 1',
      flowingCount: 1,
      blockedCount: 2,
    }
    expect(patchListLine(parts))
      .toBe('켜짐 · 마지막 통과 3분 전 · 최근 활동 1 · 전하지 않음 1 · 차단 2 · 울리지 않음 1')
    expect(patchListLine({
      ...parts, enabled: false, power: '꺼짐', flowing: null, undelivered: null, blocked: null, blockedCount: 0, silent: null,
    }))
      .toBe('꺼짐 · 마지막 통과 3분 전')
  })
})
