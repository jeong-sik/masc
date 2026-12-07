// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, fireEvent, render, waitFor } from '@testing-library/react'
import { h } from '../../lib/html'
import { ok } from '../../lib/result'
import { computeCableGeometry } from './patchbay-cables-svg'
import {
  canConnectJacks,
  classifyCableSignal,
  evaluateGateState,
  filterPatchByGoal,
  renderPatchToml,
  validatePatchSlug,
  type PatchbayCable,
  type PatchbayPatch,
  type PatchbaySnapshot,
  type PatchbayUtility,
} from './patchbay-model'
import { PatchbayRack } from './patchbay-rack'
import { defaultPatchbayTransport, type PatchbayTransport } from './patchbay-relay'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { traceCablePulse, traceSignalFlow } from './patchbay-signal-flow'

function makeUtilities(): readonly PatchbayUtility[] {
  return [
    {
      id: 'release-join',
      kind: 'JOIN',
      slots: ['build', 'qa', 'docs'],
      gate: null,
      branches: [],
      joinProgress: [
        {
          subjectKey: 'task-42',
          arrivedSlots: ['build', 'qa'],
          requiredSlots: ['build', 'qa', 'docs'],
          arrivedCount: 2,
          requiredCount: 3,
        },
      ],
    },
    {
      id: 'review-gate',
      kind: 'GATE',
      slots: [],
      gate: 'group_has_idle:reviewers',
      branches: [],
      joinProgress: [],
    },
    {
      id: 'verdict-switch',
      kind: 'SWITCH',
      slots: [],
      gate: null,
      branches: ['ok=verdict:approved', 'fix=verdict:rejected'],
      joinProgress: [],
    },
  ]
}

function makeFixtureSnapshot(overrides?: { readonly operatorAuthority?: boolean }): PatchbaySnapshot {
  const patch: PatchbayPatch = {
    id: 'build-review-loop',
    name: 'Build Review Loop',
    description: '',
    enabled: true,
    operatorAuthority: overrides?.operatorAuthority ?? false,
    toml: '',
    utilities: makeUtilities(),
    cables: [
      {
        id: 'submit-to-gate',
        fromJack: 'group:builders.out.task_submitted',
        toJack: 'utility:review-gate.in.trigger',
        wake: 'NOW',
        whenFilter: 'has_ref:task',
        excludeActor: true,
        gate: null,
        lastDigest: 'rev-a1',
      },
      {
        id: 'gate-to-review',
        fromJack: 'utility:review-gate.out.fire',
        toJack: 'group:reviewers.in.dispatch_one',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: true,
        gate: null,
        lastDigest: 'rev-a1',
      },
      {
        id: 'reject-to-builders',
        fromJack: 'group:reviewers.out.verdict_rejected',
        toJack: 'group:builders.in.route_owner',
        wake: 'NOW',
        whenFilter: 'verdict:rejected',
        excludeActor: true,
        gate: null,
        lastDigest: null,
      },
      {
        id: 'stalled-escalate',
        fromJack: 'group:builders.out.stalled',
        toJack: 'group:reviewers.in.quorum:2',
        wake: 'AT_TICK',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-stall',
      },
      {
        id: 'tool-to-refresh',
        fromJack: 'tool:masc_transition.out.succeeded',
        toJack: 'addon:run1/wkbl.in.refresh',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-t9',
      },
      {
        id: 'addon-to-join',
        fromJack: 'addon:run1/wkbl.out.summary',
        toJack: 'utility:release-join.in.slot:qa',
        wake: 'CARRY',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: null,
      },
    ],
    inserts: overrides?.operatorAuthority
      ? [{
          id: 'schema-guard',
          scope: 'group:builders',
          point: 'before_tool:masc_transition',
          addon: 'run1/policy:check',
          gate: 'approval_clear',
        }]
      : [],
  }
  return {
    groups: [
      {
        id: 'builders',
        name: 'builders',
        description: 'Build pool',
        instructions: '',
        goals: ['g-alpha'],
        members: [
          { name: 'b-1', status: 'BUSY' },
          { name: 'b-2', status: 'IDLE' },
        ],
        inboxDepth: 0,
        inboxItems: [],
      },
      {
        id: 'reviewers',
        name: 'reviewers',
        description: 'Review pool',
        instructions: '',
        goals: ['g-alpha', 'g-beta'],
        members: [
          { name: 'r-1', status: 'IDLE' },
          { name: 'r-2', status: 'BUSY' },
        ],
        inboxDepth: 2,
        inboxItems: [
          { eventId: 'ev-1', subjectKey: 'task-42', cableId: 'gate-to-review', actor: 'b-1' },
          { eventId: 'ev-2', subjectKey: 'task-43', cableId: 'gate-to-review', actor: 'b-2' },
        ],
      },
    ],
    refusedGroups: [],
    unresolvedKeepers: [],
    patches: [{ ...patch, toml: renderPatchToml(patch) }],
    refusedPatches: [],
    availableTools: [
      { toolName: 'masc_transition', category: 'task', outPorts: ['called', 'succeeded', 'failed', 'all'] },
      { toolName: 'masc_lane_act', category: 'lane', outPorts: ['called', 'succeeded', 'failed'] },
    ],
    availableAddons: [
      {
        runId: 'run1',
        installationId: 'wkbl',
        outputs: ['summary'],
        actions: ['publish_card'],
        inPorts: ['refresh', 'act:publish_card'],
        outPorts: ['summary', 'action_completed:publish_card', 'all'],
      },
    ],
    goalThroughput: {
      activeGoalCount: 2,
      patchedGroupCount: 2,
      idleVoiceCount: 2,
      busyVoiceCount: 2,
      queuedInboxCount: 2,
      stalledDigestCount: 1,
      activeCableCount: 6,
      linkedGoalIds: ['g-alpha', 'g-beta'],
    },
    stateError: null,
  }
}

describe('patchbay-model', () => {
  const utils = makeUtilities()

  it('validates slugs strictly', () => {
    expect(validatePatchSlug('build-review-1')).toBe(true)
    expect(validatePatchSlug('')).toBe(false)
    expect(validatePatchSlug('Build_Upper')).toBe(false)
    expect(validatePatchSlug('-leading')).toBe(false)
    expect(validatePatchSlug('a'.repeat(65))).toBe(false)
  })

  it('enforces closed-sum jack compatibility including tools, bidirectional addons, payload refs, and cycle rules', () => {
    // Valid tool -> addon refresh & act
    expect(canConnectJacks('tool:masc_transition.out.succeeded', 'addon:run1/wkbl.in.refresh', utils)).toEqual({ ok: true })
    expect(canConnectJacks('tool:masc_lane_act.out.failed', 'addon:run1/wkbl.in.act:publish_card', utils)).toEqual({ ok: true })
    expect(canConnectJacks('addon:run1/wkbl.out.action_completed:publish_card', 'group:reviewers.in.dispatch_one', utils)).toEqual({ ok: true })

    // Output-only targets rejected
    expect(canConnectJacks('domain:tasks.out.task_submitted', 'tool:masc_transition.in.inbox', utils)).toEqual({
      ok: false,
      reason: 'output_only_target',
    })
    expect(canConnectJacks('group:builders.out.stalled', 'domain:tasks.in.trigger', utils)).toEqual({
      ok: false,
      reason: 'output_only_target',
    })

    // Invalid quorum, undeclared utility/slot/branch
    expect(canConnectJacks('domain:tasks.out.all', 'group:reviewers.in.quorum:0', utils)).toEqual({
      ok: false,
      reason: 'invalid_quorum',
    })
    expect(canConnectJacks('domain:tasks.out.all', 'utility:missing.in.trigger', utils)).toEqual({
      ok: false,
      reason: 'undeclared_utility',
    })
    expect(canConnectJacks('domain:tasks.out.all', 'utility:release-join.in.slot:nope', utils)).toEqual({
      ok: false,
      reason: 'undeclared_join_slot',
    })
    expect(canConnectJacks('utility:verdict-switch.out.branch:missing', 'keeper:a.in.inbox', utils)).toEqual({
      ok: false,
      reason: 'undeclared_switch_branch',
    })

    // Duplicate cable rejected
    const existing: PatchbayCable[] = [
      {
        id: 'c1',
        fromJack: 'utility:review-gate.out.fire',
        toJack: 'utility:release-join.in.slot:build',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: null,
      },
      {
        id: 'c2',
        fromJack: 'utility:release-join.out.fire',
        toJack: 'utility:verdict-switch.in.trigger',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: null,
      },
    ]
    expect(
      canConnectJacks('utility:review-gate.out.fire', 'utility:release-join.in.slot:build', utils, existing),
    ).toEqual({ ok: false, reason: 'duplicate_cable' })

    // 0-delay combinational utility cycle rejected (self & 3-node)
    expect(
      canConnectJacks('utility:review-gate.out.fire', 'utility:review-gate.in.trigger', utils, existing),
    ).toEqual({ ok: false, reason: 'combinational_cycle' })
    expect(
      canConnectJacks('utility:verdict-switch.out.branch:ok', 'utility:review-gate.in.trigger', utils, existing),
    ).toEqual({ ok: false, reason: 'combinational_cycle' })

    // Async runtime boundary feedback cycles ARE allowed (group, keeper, addon)
    const asyncLoop: PatchbayCable[] = [
      {
        id: 'g1',
        fromJack: 'group:builders.out.task_submitted',
        toJack: 'group:reviewers.in.dispatch_one',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: true,
        gate: null,
        lastDigest: null,
      },
      {
        id: 'a1',
        fromJack: 'addon:run1/wkbl.out.summary',
        toJack: 'utility:review-gate.in.trigger',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: null,
      },
    ]
    expect(
      canConnectJacks('group:reviewers.out.verdict_rejected', 'group:builders.in.route_owner', utils, asyncLoop),
    ).toEqual({ ok: true })
    expect(
      canConnectJacks('utility:review-gate.out.fire', 'addon:run1/wkbl.in.refresh', utils, asyncLoop),
    ).toEqual({ ok: true })

    // Disjoint payload_ref filter rejected, while Goal_ref on task_submitted is allowed
    expect(
      canConnectJacks('domain:tasks.out.task_submitted', 'keeper:k1.in.inbox', utils, [], 'has_ref:goal'),
    ).toEqual({ ok: true })
    expect(
      canConnectJacks('domain:tasks.out.task_submitted', 'keeper:k1.in.inbox', utils, [], 'has_ref:artifact'),
    ).toEqual({ ok: false, reason: 'incompatible_payload_ref' })
    expect(
      canConnectJacks('group:builders.out.all_idle', 'keeper:k1.in.inbox', utils, [], 'has_ref:task'),
    ).toEqual({ ok: false, reason: 'incompatible_payload_ref' })
    // Domain source rejects foreign domain out ports
    expect(
      canConnectJacks('domain:tasks.out.verdict_approved', 'keeper:k1.in.inbox', utils),
    ).toEqual({ ok: false, reason: 'invalid_from_jack' })
  })

  it('renders canonical TOML supporting tool:, addon in.refresh/in.act:, escaping, and forcing operator_authority = true on inserts', () => {
    const patch: PatchbayPatch = {
      id: 'tool-addon-patch',
      name: 'Tool "Quote" \\ Loop',
      description: 'line1\nline2',
      enabled: true,
      operatorAuthority: false, // Must be promoted to true because inserts is non-empty!
      toml: '',
      utilities: [
        { id: 'j1', kind: 'JOIN', slots: ['a', 'b'], gate: null, branches: [], joinProgress: [] },
        { id: 'g1', kind: 'GATE', slots: [], gate: 'approval_clear', branches: [], joinProgress: [] },
        { id: 's1', kind: 'SWITCH', slots: [], gate: null, branches: ['ok=verdict:approved'], joinProgress: [] },
      ],
      cables: [
        {
          id: 'c-refresh',
          fromJack: 'tool:masc_transition.out.succeeded',
          toJack: 'addon:run1/wkbl.in.refresh',
          wake: 'NOW',
          whenFilter: 'any',
          excludeActor: false,
          gate: null,
          lastDigest: null,
        },
        {
          id: 'c-act',
          fromJack: 'addon:run1/wkbl.out.action_completed:publish_card',
          toJack: 'addon:run1/pub.in.act:notify',
          wake: 'AT_TICK',
          whenFilter: 'has_ref:addon_output',
          excludeActor: true,
          gate: 'group_has_idle:reviewers',
          lastDigest: null,
        },
      ],
      inserts: [
        {
          id: 'ins-1',
          scope: 'group:builders',
          point: 'before_tool:masc_transition',
          addon: 'run1/policy:check',
          gate: 'approval_clear',
        },
      ],
    }

    const toml = renderPatchToml(patch)
    expect(toml).toContain('[patch]')
    // Never emit `id =` inside [patch] header (id lives only in [[utilities]]/[[cables]]/[[inserts]]).
    const patchHeader = toml.split('[[utilities]]')[0] ?? ''
    expect(patchHeader).not.toMatch(/^id = /m)
    expect(toml).toContain('name = "Tool \\"Quote\\" \\\\ Loop"')
    expect(toml).toContain('description = "line1\\nline2"')
    expect(toml).toContain('operator_authority = true')
    expect(toml).toContain('from = "tool:masc_transition.out.succeeded"')
    expect(toml).toContain('to = "addon:run1/wkbl.in.refresh"')
    expect(toml).toContain('from = "addon:run1/wkbl.out.action_completed:publish_card"')
    expect(toml).toContain('to = "addon:run1/pub.in.act:notify"')
    expect(toml).toContain('wake = "at_tick"')
    expect(toml).toContain('gate = "group_has_idle:reviewers"')
    expect(toml).toContain('[[inserts]]')
    expect(toml).toContain('addon = "run1/policy:check"')
  })

  it('classifies signal kinds, evaluates gate expressions, and filters cables by focused Goal', () => {
    const snap = makeFixtureSnapshot()
    const patch = snap.patches[0]!
    expect(classifyCableSignal(patch.cables[0]!, patch.utilities)).toBe('gate')
    expect(classifyCableSignal(patch.cables[3]!, patch.utilities)).toBe('stalled')
    expect(classifyCableSignal(patch.cables[4]!, patch.utilities)).toBe('tool')
    expect(classifyCableSignal(patch.cables[5]!, patch.utilities)).toBe('join')

    expect(evaluateGateState('group_has_idle:reviewers', { groups: snap.groups })).toBe('open')
    expect(evaluateGateState('not(group_has_idle:reviewers)', { groups: snap.groups })).toBe('closed')
    expect(
      evaluateGateState('all(approval_clear,goal_phase:g-alpha=Executing)', {
        groups: snap.groups,
        goalPhases: new Map([['g-alpha', 'Executing']]),
      }),
    ).toBe('open')

    const scoped = filterPatchByGoal(patch, snap.groups, 'g-beta')
    expect(scoped.activeGroupIds.has('reviewers')).toBe(true)
    expect(scoped.visibleCables.some((c) => c.id === 'gate-to-review')).toBe(true)
  })
})

describe('patchbay-signal-flow & catenary geometry', () => {
  it('traces multi-hop waves across utilities and terminates safely on feedback cycles', () => {
    const snap = makeFixtureSnapshot()
    const patch = snap.patches[0]!
    const wave = traceSignalFlow('group:builders.out.task_submitted', patch.cables, patch.utilities, {
      waveId: 7,
      gateContext: { groups: snap.groups },
    })

    expect(wave.waveId).toBe(7)
    expect(wave.hops.map((h) => [h.cableId, h.hopIndex])).toEqual([
      ['submit-to-gate', 0],
      ['gate-to-review', 1],
      ['reject-to-builders', 2],
      ['stalled-escalate', 3],
    ])
    // Feedback cycle back into submit-to-gate is caught without looping infinitely.
    expect(wave.cycleEdgesDetected).toContain('submit-to-gate')
    expect(wave.hops[1]!.delayMs).toBeGreaterThan(wave.hops[0]!.delayMs)
  })

  it('halts propagation at a closed Gate VCA and marks blocked utilities', () => {
    const snap = makeFixtureSnapshot()
    const allBusyGroups = snap.groups.map((g) => ({
      ...g,
      members: g.members.map((m) => ({ ...m, status: 'BUSY' as const })),
    }))
    const patch = snap.patches[0]!
    const wave = traceSignalFlow('group:builders.out.task_submitted', patch.cables, patch.utilities, {
      gateContext: { groups: allBusyGroups },
    })
    expect(wave.hops.map((h) => h.cableId)).toEqual(['submit-to-gate'])
    expect(wave.blockedUtilities).toContain('review-gate')
  })

  it('traces Switch fan-out branches and direct cable pulse', () => {
    const utils = makeUtilities()
    const cables: PatchbayCable[] = [
      { id: 'in', fromJack: 'domain:verifier.out.verdict_approved', toJack: 'utility:verdict-switch.in.trigger', wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null, lastDigest: null },
      { id: 'b-ok', fromJack: 'utility:verdict-switch.out.branch:ok', toJack: 'utility:release-join.in.slot:build', wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null, lastDigest: null },
      { id: 'b-fix', fromJack: 'utility:verdict-switch.out.branch:fix', toJack: 'keeper:fixer.in.inbox', wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null, lastDigest: null },
      { id: 'j-out', fromJack: 'utility:release-join.out.fire', toJack: 'keeper:lead.in.inbox', wake: 'CARRY', whenFilter: 'any', excludeActor: false, gate: null, lastDigest: null },
    ]
    const wave = traceCablePulse('in', cables, utils)
    expect(wave.hops.map((h) => [h.cableId, h.hopIndex])).toEqual([
      ['in', 0],
      ['b-ok', 1],
      ['b-fix', 1],
      ['j-out', 2],
    ])
  })

  it('produces tighter forward catenary Bezier curves under tension lift and detects feedback routing', () => {
    const relaxed = computeCableGeometry({ x: 200, y: 100 }, { x: 520, y: 120 }, 0, 1200, false)
    const lifted = computeCableGeometry({ x: 200, y: 100 }, { x: 520, y: 120 }, 0, 1200, true)
    expect(relaxed.isFeedback).toBe(false)
    expect(lifted.mid.y).toBeLessThan(relaxed.mid.y)

    const fb = computeCableGeometry({ x: 1020, y: 260 }, { x: 820, y: 120 }, 0, 1200, false, 100)
    expect(fb.isFeedback).toBe(true)
    expect(fb.pathD.startsWith('M 1020 260 ')).toBe(true)
    expect(fb.mid.y).toBe(94)

    // Col 2 same-column utility->utility drop also uses clean inter-card gapY route.
    const col2 = computeCableGeometry({ x: 640, y: 160 }, { x: 480, y: 290 }, 0, 1200, false, 240)
    expect(col2.isFeedback).toBe(true)
    expect(col2.mid.y).toBe(234)
    expect(col2.pathD).not.toContain('NaN')
  })
})

describe('PatchbayRack DOM integration', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    // Provide deterministic socket geometry so happy-dom renders measured SVG cables.
    vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
      if (this.dataset.testid === 'patchbay-chassis') {
        return new DOMRect(0, 0, 1200, 720)
      }
      const jack = this.dataset.pbJack
      if (jack) {
        let hash = 0
        for (let i = 0; i < jack.length; i += 1) hash = (hash * 31 + jack.charCodeAt(i)) % 400
        const isOut = this.dataset.pbDir === 'out'
        const x = jack.startsWith('utility:')
          ? (isOut ? 640 : 480)
          : (jack.startsWith('group:') || jack.startsWith('keeper:') || (jack.startsWith('addon:') && !isOut)
            ? (isOut ? 1120 : 860)
            : 280)
        return new DOMRect(x, 80 + hash, 16, 16)
      }
      return new DOMRect(0, 0, 100, 24)
    })
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    vi.restoreAllMocks()
  })

  function makeMockTransport(savedCalls: Array<{ id: string; toml: string }>): PatchbayTransport {
    return {
      loadSnapshot: vi.fn(async () => ok(makeFixtureSnapshot())),
      savePatch: vi.fn(async (id: string, toml: string) => {
        savedCalls.push({ id, toml })
        const base = makeFixtureSnapshot().patches[0]!
        return ok({ kind: 'saved' as const, patch: { ...base, id, toml } })
      }),
      deletePatch: vi.fn(async (id: string) => ok({ kind: 'deleted' as const, id })),
      saveGroup: vi.fn(async (input) => ok({
        kind: 'saved' as const,
        group: { ...input, members: [], inboxDepth: 0, inboxItems: [] },
      })),
      deleteGroup: vi.fn(async (id: string) => ok({ kind: 'deleted' as const, id })),
    }
  }

  it('renders 6-module Eurorack chassis, supports click-to-patch into addon act jack, saves TOML, and animates PULSE', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    const transport = makeMockTransport(savedCalls)
    const snap = makeFixtureSnapshot()

    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          initialSnapshot: snap,
          transport,
        }),
        { container },
      )
    })

    // Zero nested buttons in the rendered DOM.
    expect(container.querySelectorAll('button button')).toHaveLength(0)

    // Stepped JOIN LED meter shows 2 lit segments out of 3.
    const meter = container.querySelector('[data-testid="pb-join-meter-release-join"]')!
    expect(meter.querySelectorAll('.pb-led-seg[data-lit="true"]')).toHaveLength(2)
    expect(meter.querySelectorAll('.pb-led-seg')).toHaveLength(3)
    expect(meter.textContent).toContain('2/3')

    // Click-to-patch: arm tool:masc_lane_act.out.failed -> illuminate compatible addon in.act:publish_card.
    const outJack = container.querySelector('[data-testid="pb-jack-tool:masc_lane_act.out.failed"]') as HTMLButtonElement
    const inActJack = container.querySelector('[data-testid="pb-jack-addon:run1/wkbl.in.act:publish_card"]') as HTMLButtonElement
    expect(outJack).not.toBeNull()
    expect(inActJack).not.toBeNull()

    await act(async () => {
      fireEvent.click(outJack)
    })
    expect(outJack.dataset.armed).toBe('true')
    expect(inActJack.dataset.compat).toBe('yes')
    expect(container.querySelector('[data-testid="patchbay-armed-strip"]')).not.toBeNull()

    // Also verify duplicate jack gets dimmed as incompatible.
    const outTrans = container.querySelector('[data-testid="pb-jack-tool:masc_transition.out.succeeded"]') as HTMLButtonElement
    const inRefresh = container.querySelector('[data-testid="pb-jack-addon:run1/wkbl.in.refresh"]') as HTMLButtonElement
    await act(async () => {
      fireEvent.click(outTrans)
    })
    expect(inRefresh.dataset.compat).toBe('no')

    // Now plug tool:masc_lane_act.out.failed -> addon:run1/wkbl.in.act:publish_card.
    await act(async () => {
      fireEvent.click(outJack)
    })
    await act(async () => {
      fireEvent.click(inActJack)
    })

    // Cable strip opens immediately; switch wake mode to AT_TICK and save.
    await waitFor(() => {
      expect(container.querySelector('[data-testid="patchbay-cable-strip"]')).not.toBeNull()
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-wake-AT_TICK"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="patchbay-save-btn"]') as HTMLButtonElement)
    })

    await waitFor(() => {
      expect(savedCalls).toHaveLength(1)
    })
    expect(savedCalls[0]!.id).toBe('build-review-loop')
    expect(savedCalls[0]!.toml).toContain('from = "tool:masc_lane_act.out.failed"')
    expect(savedCalls[0]!.toml).toContain('to = "addon:run1/wkbl.in.act:publish_card"')
    expect(savedCalls[0]!.toml).toContain('wake = "at_tick"')

    // Trigger PULSE on group:builders.out.task_submitted -> pulsing classes cascade across cables & sockets.
    const pulseBtn = container.querySelector('[data-testid="pb-pulse-group:builders.out.task_submitted"]') as HTMLButtonElement
    await act(async () => {
      fireEvent.click(pulseBtn)
    })

    const cable0 = container.querySelector('[data-testid="patchbay-cable-submit-to-gate"]')
    const cable1 = container.querySelector('[data-testid="patchbay-cable-gate-to-review"]')
    expect(cable0?.classList.contains('pb-cable--pulsing')).toBe(true)
    expect(cable0?.getAttribute('data-pulsing')).toBe('true')
    expect(cable0?.getAttribute('data-hop')).toBe('0')
    expect(cable1?.classList.contains('pb-cable--pulsing')).toBe(true)
    expect(cable1?.getAttribute('data-hop')).toBe('1')
    expect(
      container.querySelector('[data-testid="pb-jack-group:reviewers.in.dispatch_one"]')?.getAttribute('data-flashing'),
    ).toBe('true')
  })

  it('enforces graceful LOCK read-only mode on operator_authority patches for non-admins while keeping PULSE active', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    const transport = makeMockTransport(savedCalls)
    const snap = makeFixtureSnapshot({ operatorAuthority: true })

    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: false,
          canWrite: true,
          initialSnapshot: snap,
          transport,
        }),
        { container },
      )
    })

    expect(container.querySelector('[data-testid="patchbay-lock-badge"]')?.textContent?.trim()).toBe('LOCK')
    expect(container.querySelector('[data-testid="pb-mod-inserts"]')).not.toBeNull()
    expect((container.querySelector('[data-testid="patchbay-save-btn"]') as HTMLButtonElement).disabled).toBe(true)
    expect((container.querySelector('[data-testid="pb-jack-tool:masc_transition.out.succeeded"]') as HTMLButtonElement).disabled).toBe(true)

    // PULSE remains enabled even in read-only mode.
    const pulseBtn = container.querySelector('[data-testid="pb-pulse-tool:masc_transition.out.succeeded"]') as HTMLButtonElement
    expect(pulseBtn.disabled).toBe(false)
    await act(async () => {
      fireEvent.click(pulseBtn)
    })
    expect(container.querySelector('[data-testid="patchbay-cable-tool-to-refresh"]')?.getAttribute('data-pulsing')).toBe('true')
  })

  it('adds utilities, updates cable filter, unplugs cables, and renders real faceplates on empty patch', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    const transport = makeMockTransport(savedCalls)
    const emptyPatchSnap: PatchbaySnapshot = {
      ...makeFixtureSnapshot(),
      patches: [{
        id: 'blank-rack',
        name: 'blank-rack',
        description: '',
        enabled: true,
        operatorAuthority: false,
        toml: '',
        utilities: [],
        cables: [],
        inserts: [],
      }],
    }

    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          initialSnapshot: emptyPatchSnap,
          transport,
        }),
        { container },
      )
    })

    // Empty patch renders real hardware faceplates immediately without prose walls.
    expect(container.querySelector('[data-testid="pb-mod-domain"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="pb-mod-tools"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="pb-mod-group-builders"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="pb-util-blank"]')).not.toBeNull()

    // Quick-add JOIN and wire domain:tasks.out.task_submitted -> utility:join-1.in.slot:a.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-add-join"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="pb-mod-util-join-1"]')).not.toBeNull()

    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-jack-domain:tasks.out.task_submitted"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-jack-utility:join-1.in.slot:a"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="patchbay-cable-strip"]')).not.toBeNull()
    expect(container.querySelectorAll('[data-cable-id]')).toHaveLength(1)

    // Unplug removes the cable immediately.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-cable-unplug"]') as HTMLButtonElement)
    })
    expect(container.querySelectorAll('[data-cable-id]')).toHaveLength(0)
  })

  it('renders wired secondary .out.all / group / keeper ports without dropping cables and displays honest 0 patchedGroupCount', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    const transport = makeMockTransport(savedCalls)
    const base = makeFixtureSnapshot()
    const snap: PatchbaySnapshot = {
      ...base,
      goalThroughput: { ...base.goalThroughput, patchedGroupCount: 0 },
      patches: [{
        ...base.patches[0]!,
        cables: [
          {
            id: 'c-tool-all',
            fromJack: 'tool:masc_transition.out.all',
            toJack: 'keeper:b-1.in.inbox',
            wake: 'NOW',
            whenFilter: 'any',
            excludeActor: false,
            gate: null,
            lastDigest: null,
          },
          {
            id: 'c-addon-all',
            fromJack: 'addon:run1/wkbl.out.all',
            toJack: 'keeper:b-2.in.inbox',
            wake: 'CARRY',
            whenFilter: 'any',
            excludeActor: false,
            gate: null,
            lastDigest: null,
          },
          {
            id: 'c-dom-ver-all',
            fromJack: 'domain:verifier.out.all',
            toJack: 'group:reviewers.in.broadcast',
            wake: 'AT_TICK',
            whenFilter: 'any',
            excludeActor: false,
            gate: null,
            lastDigest: null,
          },
          {
            id: 'c-grp-closed',
            fromJack: 'group:builders.out.turn_closed',
            toJack: 'addon:run1/wkbl.in.refresh',
            wake: 'NOW',
            whenFilter: 'any',
            excludeActor: false,
            gate: null,
            lastDigest: null,
          },
          {
            id: 'c-kpr-stall',
            fromJack: 'keeper:b-1.out.stalled',
            toJack: 'group:reviewers.in.dispatch_one',
            wake: 'NOW',
            whenFilter: 'any',
            excludeActor: false,
            gate: null,
            lastDigest: null,
          },
        ],
      }],
    }

    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          initialSnapshot: snap,
          transport,
        }),
        { container },
      )
    })

    // GROUPS meter shows honest 0/2 instead of masking 0 with groups.length.
    expect(container.querySelector('[data-testid="pb-meter-groups"] dd')?.textContent?.trim()).toBe('0/2')
    // All 5 secondary-port cables render with sockets present.
    expect(container.querySelectorAll('[data-cable-id]')).toHaveLength(5)
    expect(container.querySelector('[data-testid="patchbay-cable-c-tool-all"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="patchbay-cable-c-addon-all"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="patchbay-cable-c-dom-ver-all"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="patchbay-cable-c-grp-closed"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="patchbay-cable-c-kpr-stall"]')).not.toBeNull()
    // Monochrome inline SVG bolt icons replace emoji.
    expect(container.querySelectorAll('.pb-pulse-btn .pb-bolt-icon').length).toBeGreaterThan(0)
  })
})

describe('defaultPatchbayTransport (Relay artifacts + schema.graphql contract)', () => {
  beforeEach(() => {
    resetRelayEnvironmentForTest()
  })

  afterEach(() => {
    vi.restoreAllMocks()
  })

  it('maps Query.patchbay via GET /graphql normalizing canonical outPorts/inPorts and preserving multi-patch cable/utility ids', async () => {
    const calls: Array<{ url: string; method: string }> = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      calls.push({ url, method: (init?.method ?? 'GET').toUpperCase() })
      return new Response(
        JSON.stringify({
          data: {
            patchbay: {
              groups: [
                {
                  id: 'builders',
                  name: 'builders',
                  description: '',
                  instructions: '',
                  goals: ['g-1'],
                  members: [{ name: 'b-1', status: 'IDLE' }],
                  inboxDepth: 1,
                  inboxItems: [
                    {
                      itemId: 'it-1',
                      eventId: 'ev-1',
                      source: 'domain:tasks',
                      subjectKey: 'task-1',
                      fact: 'task_submitted',
                      wake: 'NOW',
                      excludeActor: 'b-2',
                      cableId: 'shared-c',
                    },
                  ],
                },
              ],
              refusedGroups: [],
              unresolvedKeepers: [
                { keeperName: 'stray', rawGroup: 'ghost', status: 'MISSING_GROUP', detail: null },
              ],
              patches: [
                {
                  id: 'patch-a',
                  name: 'Patch A',
                  description: '',
                  enabled: true,
                  operatorAuthority: false,
                  toml: '[patch]\nname = "Patch A"\n',
                  utilities: [
                    {
                      id: 'shared-u',
                      kind: 'SWITCH',
                      slots: [],
                      gate: null,
                      branches: [{ branch: 'ok', whenFilter: 'verdict:approved' }],
                      joinProgress: [],
                    },
                  ],
                  cables: [
                    {
                      id: 'shared-c',
                      fromJack: 'tool:masc_transition.out.succeeded',
                      toJack: 'addon:run1/wkbl.in.refresh',
                      wake: 'NOW',
                      whenFilter: 'any',
                      excludeActor: false,
                      gate: null,
                      lastDigest: 'rev-1',
                    },
                  ],
                  inserts: [],
                },
                {
                  id: 'patch-b',
                  name: 'Patch B',
                  description: '',
                  enabled: true,
                  operatorAuthority: true,
                  toml: '[patch]\nname = "Patch B"\n',
                  utilities: [
                    {
                      id: 'shared-u',
                      kind: 'JOIN',
                      slots: ['a', 'b'],
                      gate: null,
                      branches: [],
                      joinProgress: [{ subjectKey: 'task-1', arrived: 1, total: 2, arrivedSlots: ['a'] }],
                    },
                  ],
                  cables: [
                    {
                      id: 'shared-c',
                      fromJack: 'domain:tasks.out.task_submitted',
                      toJack: 'group:builders.in.dispatch_one',
                      wake: 'AT_TICK',
                      whenFilter: 'has_ref:task',
                      excludeActor: true,
                      gate: null,
                      lastDigest: null,
                    },
                  ],
                  inserts: [
                    {
                      id: 'ins-1',
                      targetScope: 'group:builders',
                      point: 'before_tool:masc_transition',
                      handlerAddon: 'run1/policy:check',
                      gate: 'approval_clear',
                    },
                  ],
                },
              ],
              refusedPatches: [{ idOrFile: 'bad.toml', reason: 'invalid_toml', detail: 'line 1' }],
              availableTools: [
                {
                  toolName: 'masc_transition',
                  category: 'task',
                  outPorts: [
                    'tool:masc_transition.out.all',
                    'tool:masc_transition.out.called',
                    'tool:masc_transition.out.succeeded',
                    'tool:masc_transition.out.failed',
                  ],
                },
              ],
              availableAddons: [
                {
                  runId: 'run1',
                  installationId: 'wkbl',
                  enabled: true,
                  title: 'WKBL',
                  outputs: ['summary'],
                  actions: ['publish_card'],
                  inPorts: ['addon:run1/wkbl.in.refresh', 'addon:run1/wkbl.in.act:publish_card'],
                  outPorts: ['addon:run1/wkbl.out.summary', 'addon:run1/wkbl.out.action_completed:publish_card'],
                },
              ],
              goalThroughput: {
                activeGoalCount: 1,
                patchedGroupCount: 1,
                idleVoiceCount: 1,
                busyVoiceCount: 0,
                queuedInboxCount: 1,
                stalledDigestCount: 0,
                activeCableCount: 2,
                linkedGoalIds: ['g-1'],
              },
              stateError: null,
            },
          },
        }),
        { status: 200, headers: { 'content-type': 'application/json' } },
      )
    })

    const res = await defaultPatchbayTransport.loadSnapshot(new AbortController().signal)
    expect(res.ok).toBe(true)
    if (!res.ok) return
    expect(calls[0]?.method).toBe('GET')
    expect(calls[0]?.url).toContain('operationName=PatchbayRelayQuery')
    expect(res.value.availableTools[0]?.outPorts).toEqual(['all', 'called', 'succeeded', 'failed'])
    expect(res.value.availableAddons[0]?.inPorts).toEqual(['refresh', 'act:publish_card'])
    expect(res.value.unresolvedKeepers[0]?.groupRef).toBe('ghost')
    expect(res.value.patches[0]?.utilities[0]?.branches).toEqual(['ok=verdict:approved'])
    expect(res.value.patches[0]?.cables[0]?.fromJack).toBe('tool:masc_transition.out.succeeded')
    expect(res.value.patches[1]?.cables[0]?.fromJack).toBe('domain:tasks.out.task_submitted')
    expect(res.value.patches[1]?.utilities[0]?.joinProgress[0]).toEqual({
      subjectKey: 'task-1',
      arrivedSlots: ['a'],
      requiredSlots: ['a', 'b'],
      arrivedCount: 1,
      requiredCount: 2,
    })
    expect(res.value.patches[1]?.inserts[0]).toEqual({
      id: 'ins-1',
      scope: 'group:builders',
      point: 'before_tool:masc_transition',
      addon: 'run1/policy:check',
      gate: 'approval_clear',
    })
  })

  it('sends Mutation.savePatch via POST /graphql and decodes closed-sum authority union', async () => {
    const methods: string[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (_input, init) => {
      methods.push((init?.method ?? 'GET').toUpperCase())
      return new Response(
        JSON.stringify({
          data: {
            savePatch: {
              __typename: 'PatchAuthorityDenied',
              reason: 'operator_authority_required',
            },
          },
        }),
        { status: 200, headers: { 'content-type': 'application/json' } },
      )
    })

    const res = await defaultPatchbayTransport.savePatch('locked', '[patch]\nname="x"\n')
    expect(res.ok).toBe(true)
    if (!res.ok) return
    expect(methods).toEqual(['POST'])
    expect(res.value).toEqual({ kind: 'authority_denied', reason: 'operator_authority_required' })
  })
})
