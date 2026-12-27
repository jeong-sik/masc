// @vitest-environment happy-dom
import { readdirSync, readFileSync } from 'node:fs'
import { dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { parse as parseToml } from 'smol-toml'
import { afterEach, beforeEach, describe, expect, it, onTestFinished, vi } from 'vitest'
import { act, fireEvent, render, waitFor, within } from '@testing-library/react'
import { h } from '../../lib/html'
import { err, ok } from '../../lib/result'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import * as clipboard from '../../components/common/copyable-code'
import * as observer from '../../core/observer'
import type { ObserverFrame, ObserverListener } from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import * as addonAddress from '../runtime/addon-address'
import { LANE_ADDONS_CACHE_KEY, type LaneAddonsPayload } from '../runtime/types'
import { shellToasts } from '../../shell/shell-state'
import {
  CABLE_PASSAGES_SHOWN,
  CABLE_PASSAGES_TEXT,
  cablePassagesCountText,
  cablePassagesFailedText,
  passageOutcomeLabel,
} from './patchbay-cable-passages'
import {
  computePosterVariation,
} from './lane-generative-poster'
import {
  AI_COVER_EXHAUSTED_NOTE,
  AI_COVER_UNAVAILABLE_STATUS,
  BUILT_IN_LANE_COVERS,
  isAiCoverQuotaExhausted,
  LaneHeadTile,
  resetAiCoverSessionForTest,
  resolveLaneCoverSrc,
} from './lane-head-tile'
import {
  isPosterCoverSlug,
  isValidLaneCover,
  nextPosterCoverSlug,
  LANE_ARCHETYPE_META,
  LANE_ARCHETYPES,
  resolvePatchIdentity,
} from './lane-identity'
import { computeCableGeometry } from './patchbay-cables-svg'
import { validatePatchSlug } from '../../lib/patchbay-slug'
import { moduleAddrKey, parseModuleAddr } from '../../lib/patchbay-address'
import {
  buildFlowSummaryChips,
  canConnectJacks,
  classifyCableSignal,
  classifyCableTemporalState,
  encodeFilterExpr,
  encodeGateExpr,
  evaluateGateState,
  filterPatchByGoal,
  formatLastActivityKo,
  formatRelativeTimeKo,
  GOAL_PHASE_OPTIONS,
  humanGateLabel,
  isFusionSeat,
  LIVE_SIGNAL_WINDOW_SEC,
  panelAnswerCapacity,
  parseFilterExpr,
  parseGateExpr,
  parseInJack,
  parseOutJack,
  patchRequiresOperatorAuthority,
  removeUtilityFromPatch,
  renderPatchToml,
  wakeModeFromToml,
  wakeModeToToml,
  wakeOptionsFor,
  type PatchbayCable,
  type PatchbayCheckRun,
  type PatchbayGroup,
  type PatchbayGroupCheck,
  type PatchbayPatch,
  type PatchbaySnapshot,
  type PatchbayTemplate,
  type PatchbayUtility,
  nextFreePatchId,
  patchFromTemplate,
} from '../../patchbay/patchbay-model'
import {
  missingWalkthroughGroupIds,
  PATCHBAY_WALKTHROUGH_TRACKS,
  buildWalkthroughSandboxGroups,
  WALKTHROUGH_AI_COVER_NOTE,
  walkthroughKeepBlockedCopy,
} from './patchbay-walkthrough'
import { JACK_DRAG_START_DISTANCE_PX } from './patchbay-jack-drag'
import { forgetUnsavedPatch, keepUnsavedPatch } from '../../patchbay/patchbay-drafts'
import { hiddenModulesByPatch } from './patchbay-hidden-modules'
import { PatchbayRack } from './patchbay-rack'
import { clonePatch, storageFailureMessage } from './patchbay-rack-helpers'
import { savePatchDocument } from './patchbay-rack-writes'
import { asCurrentDraft, versionsFor } from './patchbay-revisions'
import {
  PATCHBAY_PRESET_CATEGORIES,
  resolvePatchbayPresets,
  buildPresetPreviewGroups,
} from './patchbay-presets'
import { PATCHBAY_PRESETS, findPatchbayPreset, shippedPatchTemplates, shippedPresetTemplates } from './patchbay-server-presets.test-fixture'
import { defaultPatchbayTransport, type PatchbayTransport } from '../../patchbay/patchbay-relay'
import { SUMMARY_LINES_SHOWN } from './patchbay-module-summary'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { makeSignedInSession } from '../../test-support/auth-session'
import { makeOrder, makeSettings, makeStep } from '../../test-support/model-settings'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import { KEEPER_CARD_TEXT, patchbayMemberLabel, wakeModeText, type KeeperNowIndex } from './patchbay-keeper-card'
import { WALK_CARD_TEXT } from './patchbay-walk-card'
import { WALK_FORM_TEXT } from './patchbay-walk-form'
import { refusedReasonLabel } from '../../lib/patchbay-refused-reason'
import { WALK_REFUSED_LEAD, walkLawText } from '../../patchbay/patchbay-walk-law'
import { traceCablePulse, traceSignalFlow } from './patchbay-signal-flow'
import {
  readKeeperIdentityConnections,
  useKeeperIdentityConnections,
  type IdentityConnection,
  type KeeperIdentityConnections,
} from '../keepers/keeper-identity-connections'
import type { Observed } from '../../core/resource-cache'

// The rack reads Keeper attachments only for a group that names a service. Both calls keep their real
// behaviour unless a test stands in a read.
vi.mock('../keepers/keeper-identity-connections', async (importOriginal) => {
  const actual = await importOriginal<typeof import('../keepers/keeper-identity-connections')>()
  return {
    ...actual,
    readKeeperIdentityConnections: vi.fn(actual.readKeeperIdentityConnections),
    useKeeperIdentityConnections: vi.fn(actual.useKeeperIdentityConnections),
  }
})

// A patch left unsaved outlives the rack for the signed-in session. Each test starts a new one.
beforeEach(() => {
  bumpSessionEpoch()
})

function makeUtilities(): readonly PatchbayUtility[] {
  return [
    { id: 'release-gate', kind: 'GATE', gate: 'true', branches: [] },
    { id: 'review-gate', kind: 'GATE', gate: 'group_has_idle:reviewers', branches: [] },
    { id: 'verdict-switch', kind: 'SWITCH', gate: null, branches: ['ok=verdict:approved', 'fix=verdict:rejected'] },
  ]
}

function makeFixtureSnapshot(overrides?: { readonly operatorAuthority?: boolean }): PatchbaySnapshot {
  const patch: PatchbayPatch = {
    id: 'build-review-loop',
    revision: 'saved-original',
    name: 'Build Review Loop',
    description: '',
    enabled: true,
    operatorAuthority: overrides?.operatorAuthority ?? false,
    toml: '',
    walks: [],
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
      },
      {
        id: 'gate-to-review',
        fromJack: 'utility:review-gate.out.fire',
        toJack: 'group:reviewers.in.dispatch_one',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: true,
        gate: null,
      },
      {
        id: 'reject-to-builders',
        fromJack: 'group:reviewers.out.verdict_rejected',
        toJack: 'group:builders.in.route_owner',
        wake: 'NOW',
        whenFilter: 'verdict:rejected',
        excludeActor: true,
        gate: null,
      },
      {
        id: 'tool-to-refresh',
        fromJack: 'tool:masc_transition.out.succeeded',
        toJack: 'addon:run1/wkbl.in.refresh',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
      },
      {
        id: 'addon-to-gate',
        fromJack: 'addon:run1/wkbl.out.summary',
        toJack: 'utility:release-gate.in.trigger',
        wake: 'CARRY',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
      },
    ],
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
        requiredIdentities: [],
        outJacks: [],
        checks: [],
        checkRuns: null,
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
        requiredIdentities: [],
        outJacks: [],
        checks: [],
        checkRuns: null,
      },
    ],
    refusedGroups: [],
    unresolvedKeepers: [],
    patches: [{ ...patch, toml: renderPatchToml(patch) }],
    refusedPatches: [],
    shutGuestPaths: [],
    templates: shippedPresetTemplates,
    refusedTemplates: [],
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
        outJacks: [
          { jack: 'addon:run1/wkbl.out.summary', produced: true },
          { jack: 'addon:run1/wkbl.out.action_completed:publish_card', produced: false },
          { jack: 'addon:run1/wkbl.out.all', produced: true },
        ],
      },
    ],
    outJacks: [],
    goalThroughput: {
      linkedGoalIds: ['g-alpha', 'g-beta'],
    },
    passageReadError: null,
    passageUnreadQueues: [],
    passageOldestAt: null,
    passageUnreadableLines: 0,
  }
}

/** A saved patch with a cable opens in 보기, and wiring it starts with 「편집 시작」. */
async function startEditing(root: ParentNode): Promise<void> {
  const toggle = root.querySelector<HTMLButtonElement>('[data-testid="pb-mode-toggle"]')
  expect(toggle?.dataset.mode).toBe('view')
  await act(async () => {
    fireEvent.click(toggle!)
  })
  expect(toggle?.dataset.mode).toBe('edit')
}

/** In the preset sheet, opens the step of a group and checks or clears one Keeper there. */
async function toggleSeat(root: ParentNode, groupId: string, name: string): Promise<void> {
  await act(async () => {
    fireEvent.click(root.querySelector<HTMLButtonElement>(`[data-testid="pb-preset-step-${groupId}"]`)!)
  })
  await act(async () => {
    fireEvent.click(root.querySelector<HTMLInputElement>(`[data-testid="pb-preset-seat-${groupId}-${name}"]`)!)
  })
}

describe('server jack grammar in the rack', () => {
  it('accepts each Goal phase on the Goal and workspace stream and refuses other facts and inputs', () => {
    for (const owner of ['goal:release', 'goal:release.out.1 beta', 'domain:goals']) {
      for (const port of ['phase_changed', 'criterion_reviewed', ...GOAL_PHASE_OPTIONS.map((phase) => phase.value)]) {
        const output = `${owner}.out.${port}`
        expect(canConnectJacks(output, 'keeper:reader.in.inbox')).toEqual({ ok: true })
      }
      expect(canConnectJacks(`${owner}.out.task_done`, 'keeper:reader.in.inbox').ok).toBe(false)
      expect(canConnectJacks('domain:tasks.out.task_done', `${owner}.in.inbox`).ok).toBe(false)
    }
  })

  it('connects dotted Keeper IDs and refuses padded Goal IDs', () => {
    expect(canConnectJacks('keeper:dev.out.one.out.turn_closed', 'keeper:ops.in.one.in.inbox')).toEqual({ ok: true })
    expect(canConnectJacks('goal: draft.out.completed', 'keeper:ops.in.inbox').ok).toBe(false)
  })

  // The server ends a jack's marker at the last dot, so a name can hold one and a port cannot.
  it('refuses a port that holds a dot', () => {
    expect(parseOutJack('addon:run1/wkbl.out.summary')?.portName).toBe('summary')
    expect(parseOutJack('addon:run1/wkbl.out.summary.daily')).toBeNull()
    expect(parseInJack('addon:run1/wkbl.in.act:send.now')).toBeNull()
  })

  it('accepts Task transition ports on their domain and refuses removed sources', () => {
    for (const port of ['task_claimed', 'task_started', 'task_done', 'task_cancelled']) {
      expect(canConnectJacks(`domain:tasks.out.${port}`, 'keeper:reader.in.inbox', [], [])).toEqual({ ok: true })
      expect(canConnectJacks(`keeper:writer.out.${port}`, 'keeper:reader.in.inbox', [], []).ok).toBe(false)
    }
    for (const source of ['schedule:hourly.out.completed', 'schedule:hourly.out.failed', 'connector:slack.out.message_received',
      'domain:artifacts.out.all', 'domain:candle.out.payout_recorded', 'group:desk.out.artifact_published']) {
      expect(canConnectJacks(source, 'keeper:reader.in.inbox', [], []).ok).toBe(false)
    }
  })
})

describe('patchbay-model', () => {
  const utils = makeUtilities()

  it('offers an active-turn cue only on individual add-on outputs to a Keeper inbox', () => {
    const signals = (fromJack: string, toJack = 'keeper:dj.in.inbox') =>
      wakeOptionsFor({ fromJack, toJack }).map(option => option.mode)
    const source = 'addon:show/live.out.return'
    expect(signals(source)).toContain('STEER')
    for (const other of ['addon:show/live.out.all', 'addon:show/live.out.action_completed:send',
      'schedule:alarm.out.tick', 'keeper:producer.out.all']) {
      expect(signals(other)).not.toContain('STEER')
    }
    expect(signals(source, 'group:hosts.in.dispatch_one')).not.toContain('STEER')
    expect(wakeModeFromToml(wakeModeToToml('STEER'))).toBe('STEER')
  })

  it('keeps literal IDs distinct from escaped schedule components in cable endpoints', () => {
    for (const [id, address] of [
      ['radio.am', 'schedule:.radio%2Eam'],
      ['radio%2Eam', 'schedule:radio%2Eam'],
      ['.radio%2Eam', 'schedule:.%2Eradio%252Eam'],
      [' DJ.out.밤\n', 'schedule:.%20DJ%2Eout%2E%EB%B0%A4%0A'],
    ] as const) {
      const owner = { kind: 'schedule', id } as const
      expect(moduleAddrKey(owner)).toBe(address)
      expect(parseOutJack(`${address}.out.tick`)?.owner).toEqual(owner)
      expect(canConnectJacks(`${address}.out.tick`, 'keeper:radio-dj.in.inbox')).toEqual({ ok: true })
    }
    for (const invalid of ['schedule:.radio', 'schedule:.radio%2eam', 'schedule:.%20', 'schedule:.%FF%20']) {
      expect(parseModuleAddr(invalid)).toBeNull()
    }
  })

  it('writes every Add-on id into an address and reads the same id back', () => {
    for (const [runId, installationId, address] of [
      ['home', 'kitchen:radio', 'addon:home/kitchen:radio'],
      ['home', '라디오', 'addon:home/라디오'],
      ['home', 'radio.main', 'addon:home/.radio%2Emain'],
      ['home', 'my radio', 'addon:home/.my%20radio'],
      ['a', 'b/c', 'addon:a/.b%2Fc'],
      ['a/b', 'c', 'addon:.a%2Fb/c'],
    ] as const) {
      const owner = { kind: 'addon', runId, installationId } as const
      expect(moduleAddrKey(owner)).toBe(address)
      expect(parseOutJack(`${address}.out.rows`)?.owner).toEqual(owner)
      expect(canConnectJacks(`${address}.out.rows`, 'keeper:dj.in.inbox')).toEqual({ ok: true })
    }
    for (const invalid of ['addon:home/radio.main', 'addon:home/.radio', 'addon:a/b/c', 'addon:/c', 'addon:a/']) {
      expect(parseModuleAddr(invalid)).toBeNull()
    }
  })

  it('connects schedule outputs only to direct Keeper inboxes', () => {
    const otherInputs = [
      'group:crew.in.broadcast', 'group:crew.in.dispatch_one', 'group:crew.in.route_owner', 'group:crew.in.quorum:2',
      'addon:run1/player.in.refresh', 'addon:run1/player.in.act:play', 'fusion:show.in.deliberate',
      'utility:review-gate.in.trigger',
    ]
    for (const port of ['tick', 'all']) {
      const source = `schedule:radio-clock.out.${port}`
      for (const inbox of ['keeper:radio-dj.in.inbox', 'keeper:producer.in.inbox']) {
        expect(canConnectJacks(source, inbox)).toEqual({ ok: true })
      }
      for (const target of otherInputs) {
        expect(canConnectJacks(source, target, utils)).toEqual({ ok: false, reason: 'incompatible_module_port' })
      }
    }
    const panel: PatchbayUtility = { id: 'show-input', kind: 'FUSION_INPUT', fusionPreset: 'show', branches: [], gate: null }
    for (const target of otherInputs) {
      expect(canConnectJacks('domain:tasks.out.all', target, [...utils, panel])).toEqual({ ok: true })
    }
    expect(canConnectJacks('schedule:radio-clock.out.tick', 'schedule:another-clock.in.inbox'))
      .toEqual({ ok: false, reason: 'output_only_target' })
  })

  it('lets a cable start at each ending of a check, from a group or a Keeper', () => {
    for (const port of ['check_passed', 'check_failed', 'check_stopped', 'check_invalid']) {
      for (const from of ['group:web-desk', 'keeper:page-maker']) {
        expect(canConnectJacks(`${from}.out.${port}`, 'keeper:lead.in.inbox', utils), `${from} ${port}`).toEqual({ ok: true })
      }
      expect(canConnectJacks(`domain:tasks.out.${port}`, 'keeper:lead.in.inbox', utils))
        .toEqual({ ok: false, reason: 'invalid_from_jack' })
    }
  })

  it('lets a cable start at a rejection whose flaws did not shrink, where a verdict starts', () => {
    for (const from of ['domain:verifier', 'group:web-desk', 'keeper:page-maker']) {
      expect(canConnectJacks(`${from}.out.verdict_stopped`, 'keeper:lead.in.inbox', utils), from).toEqual({ ok: true })
    }
    expect(canConnectJacks('domain:tasks.out.verdict_stopped', 'keeper:lead.in.inbox', utils))
      .toEqual({ ok: false, reason: 'invalid_from_jack' })
  })

  it('validates slugs strictly', () => {
    expect(validatePatchSlug('build-review-1')).toBe(true)
    expect(validatePatchSlug('')).toBe(false)
    expect(validatePatchSlug('Build_Upper')).toBe(false)
    expect(validatePatchSlug('-leading')).toBe(false)
    expect(validatePatchSlug('a'.repeat(65))).toBe(false)
  })

  it('lets a cable start at each moment of an approval, from a Keeper or a group', () => {
    expect(canConnectJacks('keeper:dev-1.out.approval_requested', 'keeper:lead.in.inbox', utils)).toEqual({ ok: true })
    expect(canConnectJacks('group:builders.out.approval_approved', 'keeper:lead.in.inbox', utils)).toEqual({ ok: true })
    expect(canConnectJacks('keeper:dev-1.out.approval_rejected', 'group:reviewers.in.dispatch_one', utils)).toEqual({ ok: true })
    // No other kind of module has the ports.
    expect(canConnectJacks('domain:tasks.out.approval_requested', 'keeper:lead.in.inbox', utils)).toEqual({
      ok: false,
      reason: 'invalid_from_jack',
    })
    expect(canConnectJacks('tool:Bash.out.approval_requested', 'keeper:lead.in.inbox', utils)).toEqual({
      ok: false,
      reason: 'invalid_from_jack',
    })
  })

  it('enforces closed-sum jack compatibility including tools, bidirectional addons, and cycle rules', () => {
    // Valid tool -> addon refresh & act (in.act requires admin authority when specified)
    expect(canConnectJacks('tool:masc_transition.out.succeeded', 'addon:run1/wkbl.in.refresh', utils)).toEqual({ ok: true })
    expect(canConnectJacks('tool:masc_lane_act.out.failed', 'addon:run1/wkbl.in.act:publish_card', utils, [], { isAdmin: true })).toEqual({ ok: true })
    expect(canConnectJacks('tool:masc_lane_act.out.failed', 'addon:run1/wkbl.in.act:publish_card', utils, [], { isAdmin: false })).toEqual({
      ok: false,
      reason: 'operator_authority_required',
    })
    expect(canConnectJacks('addon:run1/wkbl.out.action_completed:publish_card', 'group:reviewers.in.dispatch_one', utils)).toEqual({ ok: true })

    // Output-only targets rejected
    expect(canConnectJacks('domain:tasks.out.task_submitted', 'tool:masc_transition.in.inbox', utils)).toEqual({
      ok: false,
      reason: 'output_only_target',
    })
    expect(canConnectJacks('group:builders.out.task_submitted', 'domain:tasks.in.trigger', utils)).toEqual({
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
    expect(canConnectJacks('utility:verdict-switch.out.branch:missing', 'keeper:a.in.inbox', utils)).toEqual({
      ok: false,
      reason: 'undeclared_switch_branch',
    })

    // Duplicate cable rejected
    const existing: PatchbayCable[] = [
      {
        id: 'c1',
        fromJack: 'utility:review-gate.out.fire',
        toJack: 'utility:release-gate.in.trigger',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
      },
      {
        id: 'c2',
        fromJack: 'utility:release-gate.out.fire',
        toJack: 'utility:verdict-switch.in.trigger',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
      },
    ]
    expect(
      canConnectJacks('utility:review-gate.out.fire', 'utility:release-gate.in.trigger', utils, existing),
    ).toEqual({ ok: false, reason: 'duplicate_cable' })

    // 0-delay combinational utility cycle rejected (self & 3-node)
    expect(
      canConnectJacks('utility:review-gate.out.fire', 'utility:review-gate.in.trigger', utils, existing),
    ).toEqual({ ok: false, reason: 'combinational_cycle' })
    expect(
      canConnectJacks('utility:verdict-switch.out.branch:ok', 'utility:review-gate.in.trigger', utils, existing),
    ).toEqual({ ok: false, reason: 'combinational_cycle' })

    // Async Keeper/Group turn-boundary feedback cycles ARE allowed, while turnless addon/utility cycles are rejected.
    const loopFixture: PatchbayCable[] = [
      {
        id: 'g1',
        fromJack: 'group:builders.out.task_submitted',
        toJack: 'group:reviewers.in.dispatch_one',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: true,
        gate: null,
      },
      {
        id: 'k1',
        fromJack: 'keeper:dev-1.out.turn_closed',
        toJack: 'utility:review-gate.in.trigger',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
      },
      {
        id: 'a1',
        fromJack: 'addon:run1/wkbl.out.summary',
        toJack: 'utility:review-gate.in.trigger',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
      },
    ]
    expect(
      canConnectJacks('group:reviewers.out.verdict_rejected', 'group:builders.in.route_owner', utils, loopFixture),
    ).toEqual({ ok: true })
    expect(
      canConnectJacks('utility:review-gate.out.fire', 'keeper:dev-1.in.inbox', utils, loopFixture),
    ).toEqual({ ok: true })
    expect(
      canConnectJacks('utility:review-gate.out.fire', 'addon:run1/wkbl.in.refresh', utils, loopFixture),
    ).toEqual({ ok: false, reason: 'turnless_addon_cycle' })
    expect(
      canConnectJacks('addon:run1/wkbl.out.summary', 'addon:run1/wkbl.in.refresh', utils, []),
    ).toEqual({ ok: false, reason: 'turnless_addon_cycle' })

    // Cross-patch turnless addon cycle detection across enabled peer patches (utility IDs stay patch-scoped!).
    const peerEnabled: PatchbayPatch = {
      id: 'peer-a',
      name: 'Peer A',
      description: '',
      enabled: true,
      operatorAuthority: false,
      toml: '',
      walks: [],
      utilities: [{ id: 'review-gate', kind: 'GATE', gate: 'true', branches: [] }],
      cables: [
        {
          id: 'p1',
          fromJack: 'addon:run1/b.out.summary',
          toJack: 'utility:review-gate.in.trigger',
          wake: 'NOW',
          whenFilter: 'any',
          excludeActor: false,
          gate: null,
        },
        {
          id: 'p2',
          fromJack: 'utility:review-gate.out.fire',
          toJack: 'addon:run1/a.in.refresh',
          wake: 'NOW',
          whenFilter: 'any',
          excludeActor: false,
          gate: null,
        },
      ],
    }
    expect(
      canConnectJacks('addon:run1/a.out.summary', 'addon:run1/b.in.refresh', utils, [], {
        isAdmin: true,
        peerEnabledPatches: [peerEnabled],
      }),
    ).toEqual({ ok: false, reason: 'turnless_addon_cycle' })
    // Disabled peer patch does NOT trigger a cross-patch cycle.
    expect(
      canConnectJacks('addon:run1/a.out.summary', 'addon:run1/b.in.refresh', utils, [], {
        isAdmin: true,
        peerEnabledPatches: [{ ...peerEnabled, enabled: false }],
      }),
    ).toEqual({ ok: true })
    // Same utility slug `review-gate` in candidate vs peer never falsely merges utility vertices!
    expect(
      canConnectJacks('addon:run1/a.out.summary', 'utility:review-gate.in.trigger', utils, [], {
        isAdmin: true,
        peerEnabledPatches: [peerEnabled],
      }),
    ).toEqual({ ok: true })

    // Domain source rejects foreign domain out ports
    expect(
      canConnectJacks('domain:tasks.out.verdict_approved', 'keeper:k1.in.inbox', utils),
    ).toEqual({ ok: false, reason: 'invalid_from_jack' })
  })

  it('scopes panel jacks and the loops through them to the patch that declares the seats', () => {
    const input: PatchbayUtility = { id: 'ask', kind: 'FUSION_INPUT', fusionPreset: 'show', branches: [], gate: null }
    const output: PatchbayUtility = { id: 'answer', kind: 'FUSION_OUTPUT', fusionPreset: 'show', branches: [], gate: null }
    const seats = [input, output]
    const patch = makeFixtureSnapshot({ operatorAuthority: true }).patches[0]!
    const back = { ...patch.cables[0]!, whenFilter: 'any', fromJack: 'fusion:show.out.settled', toJack: 'addon:run1/a.in.refresh' }
    const copy = { ...patch, utilities: seats, mounted: ['fusion:show'], cables: [back] }
    const source = 'addon:run1/a.out.summary'
    const target = 'fusion:show.in.deliberate'
    expect(canConnectJacks(source, target, seats, [], { peerEnabledPatches: [copy] })).toEqual({ ok: true })
    expect(canConnectJacks(source, target, seats, [back])).toEqual({ ok: false, reason: 'turnless_addon_cycle' })
    expect(canConnectJacks(source, target, [], [], { peerEnabledPatches: [copy] })).toEqual({ ok: false, reason: 'undeclared_panel' })
    expect(removeUtilityFromPatch(copy, 'ask')).toBe(copy)
    expect(removeUtilityFromPatch(copy, 'answer')).toBe(copy)
  })

  it('accepts task_created from the owners that accept task_submitted', () => {
    for (const owner of ['keeper:coordinator', 'group:builders', 'domain:tasks']) {
      expect(canConnectJacks(`${owner}.out.task_created`, 'group:workers.in.dispatch_one', utils)).toEqual({ ok: true })
      expect(canConnectJacks(`${owner}.out.task_created`, 'keeper:k1.in.inbox', utils)).toEqual({ ok: true })
    }
    expect(
      canConnectJacks('domain:verifier.out.task_created', 'keeper:k1.in.inbox', utils),
    ).toEqual({ ok: false, reason: 'invalid_from_jack' })
  })

  it('renders canonical TOML supporting tool:, addon in.refresh/in.act:, escaping, and forcing operator_authority = true on in.act', () => {
    const patch: PatchbayPatch = {
      id: 'tool-addon-patch',
      name: 'Tool "Quote" \\ Loop',
      description: 'line1\nline2',
      enabled: true,
      operatorAuthority: false, // Promoted to true: a cable targets in.act.
      toml: '',
      walks: [],
      utilities: [
        { id: 'g1', kind: 'GATE', gate: 'approval_clear', branches: [] },
        { id: 's1', kind: 'SWITCH', gate: null, branches: ['ok=verdict:approved'] },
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
        },
        {
          id: 'c-act',
          fromJack: 'addon:run1/wkbl.out.action_completed:publish_card',
          toJack: 'addon:run1/pub.in.act:notify',
          wake: 'AT_TICK',
          whenFilter: 'has_ref:addon_output',
          excludeActor: true,
          gate: 'group_has_idle:reviewers',
        },
      ],
    }

    const toml = renderPatchToml(patch)
    expect(toml).toContain('[patch]')
    // Never emit `id =` inside [patch] header (id lives only in [[utilities]]/[[cables]]).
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
    expect(patchRequiresOperatorAuthority(patch)).toBe(true)

    // Without the in.act cable, operator_authority stays false.
    const refreshOnly: PatchbayPatch = { ...patch, cables: [patch.cables[0]!] }
    expect(patchRequiresOperatorAuthority(refreshOnly)).toBe(false)
    expect(renderPatchToml(refreshOnly)).toContain('operator_authority = false')
  })

  it('writes back the walks it read', () => {
    const patch: PatchbayPatch = {
      id: 'with-walk',
      name: 'With walk',
      description: '',
      enabled: false,
      operatorAuthority: false,
      toml: '',
      utilities: [],
      walks: [
        {
          id: 'imp-guest',
          keeper: 'imp',
          tools: ['masc_web_search'],
          memory: 'none',
          review: 'imp-guest-check',
          instructions: 'Answer "briefly".',
        },
        { id: 'imp-guest-check', keeper: 'imp', tools: [], memory: 'digest', review: null, instructions: '' },
      ],
      cables: [],
    }
    // The server writes these two walks as this file, key for key
    // (test_patchbay_core reads the same file). A key the editor leaves out is
    // read back as its default: a walk saved without `memory` forgets, and one
    // saved without `review` is no longer reviewed.
    const written = readFileSync(
      resolve(dirname(fileURLToPath(import.meta.url)), '../../../../test/fixtures/patchbay-walks-written.toml'),
      'utf8',
    )
    expect(renderPatchToml(patch)).toContain(`\n${written}`)
    expect(renderPatchToml({ ...patch, walks: [] })).not.toContain('[[walks]]')
  })

  // As `Patchbay_toml.to_toml_string`: the server refuses an answer cable that does not say who reviews it.
  it('writes who reviews a connector answer cable, and nothing of it on another cable', () => {
    const answer = {
      id: 'guest-out', fromJack: 'keeper:imp.out.connector_answer', toJack: 'keeper:imp.in.connector_reply',
      wake: 'NOW' as const, whenFilter: 'any', excludeActor: false, gate: null,
    }
    const patch: PatchbayPatch = {
      id: 'guests', name: 'Guests', description: '', enabled: false, operatorAuthority: true, toml: '',
      utilities: [], walks: [], cables: [{ ...answer, review: 'check' }],
    }
    expect(renderPatchToml(patch)).toContain([
      'from = "keeper:imp.out.connector_answer"',
      'to = "keeper:imp.in.connector_reply"',
      'wake = "now"',
      'when = "any"',
      'exclude_actor = false',
      'review = "check"',
    ].join('\n'))
    for (const unreviewed of [answer, { ...answer, review: null }]) {
      expect(renderPatchToml({ ...patch, cables: [unreviewed] })).toContain('review = ""')
    }
    const message = { ...answer, fromJack: 'keeper:imp.out.connector_message', toJack: 'keeper:imp.in.connector_turn' }
    expect(renderPatchToml({ ...patch, cables: [message] })).not.toContain('review =')
  })

  it('derives concise plain-Korean flow summary chips collapsing 1-to-1 GATE passthroughs', () => {
    const snap = makeFixtureSnapshot()
    const patch = snap.patches[0]!
    const chips = buildFlowSummaryChips(patch.cables, snap.groups, patch.utilities)
    // submit-to-gate + gate-to-review collapses into one readable end-to-end chip!
    const gateChain = chips.find((c) => c.cableIds.includes('submit-to-gate'))
    expect(gateChain?.cableIds).toEqual(['submit-to-gate', 'gate-to-review'])
    expect(gateChain?.label).toContain('작업 제출')
    expect(gateChain?.label).toContain('구성원 1명')
    expect(chips.every((c) => c.cableIds.length >= 1)).toBe(true)
  })

  it('round-trips structured Korean Gate and Filter dropdown DSL codecs cleanly', () => {
    // Gate codecs (including not(...) inversion and custom fallback)
    expect(encodeGateExpr(parseGateExpr('group_has_idle:reviewers'))).toBe('group_has_idle:reviewers')
    expect(parseGateExpr('not(group_has_idle:reviewers)')).toMatchObject({
      kind: 'group_has_idle',
      negated: true,
      groupId: 'reviewers',
    })
    expect(encodeGateExpr(parseGateExpr('not(approval_clear)'))).toBe('not(approval_clear)')
    expect(parseGateExpr('goal_phase:g-alpha=executing')).toMatchObject({
      kind: 'goal_phase',
      goalId: 'g-alpha',
      phase: 'executing',
      negated: false,
    })
    expect(encodeGateExpr(parseGateExpr('goal_phase:g-alpha=verifying'))).toBe('goal_phase:g-alpha=verifying')
    // The server reads these seven names and no other spelling, so the editor offers exactly them.
    expect(GOAL_PHASE_OPTIONS.map((opt) => opt.value)).toEqual([
      'executing',
      'verifying',
      'awaiting_confirmation',
      'blocked',
      'paused',
      'completed',
      'dropped',
    ])
    expect(
      encodeGateExpr({ ...parseGateExpr('approval_clear'), kind: 'goal_phase', goalId: 'g-alpha' }),
    ).toBe('goal_phase:g-alpha=executing')
    expect(humanGateLabel('goal_phase:g-alpha=awaiting_confirmation')).toBe('목표 g-alpha가 확인 대기 단계일 때')
    expect(encodeGateExpr(parseGateExpr('true'), true)).toBeNull()
    expect(parseGateExpr('all(approval_clear,group_has_idle:reviewers)').kind).toBe('custom')
    expect(encodeGateExpr(parseGateExpr('all(approval_clear,group_has_idle:reviewers)'))).toBe(
      'all(approval_clear,group_has_idle:reviewers)',
    )

    // Filter codecs
    expect(encodeFilterExpr(parseFilterExpr('any'))).toBe('any')
    expect(encodeFilterExpr(parseFilterExpr('verdict:approved'))).toBe('verdict:approved')
    expect(encodeFilterExpr(parseFilterExpr('has_ref:goal'))).toBe('has_ref:goal')
    expect(parseFilterExpr('tool:masc_transition')).toMatchObject({ kind: 'tool', value: 'masc_transition' })
    expect(encodeFilterExpr(parseFilterExpr('goal:g-alpha'))).toBe('goal:g-alpha')
    expect(parseFilterExpr('custom_expr').kind).toBe('custom')
  })

  it('classifies honest 4-state temporal flow (live / warm / standby / blocked) without 24/7 fake beads', () => {
    const nowSec = 1_700_000_000
    const baseCable: PatchbayCable = {
      id: 'c',
      fromJack: 'domain:tasks.out.task_submitted',
      toJack: 'group:builders.in.dispatch_one',
      wake: 'NOW',
      whenFilter: 'any',
      excludeActor: false,
      gate: null,
      lastSubjectKey: null,
      lastFiredAt: null,
    }

    // Never fired -> standby
    expect(classifyCableTemporalState(baseCable, 'trigger', 'open', { nowSec, hasNewDispatch: false, fromJackSilent: false })).toBe('standby')
    // Fired within 45s window -> live
    expect(
      classifyCableTemporalState(
        { ...baseCable, lastFiredAt: nowSec - LIVE_SIGNAL_WINDOW_SEC },
        'trigger',
        'open',
        { nowSec, hasNewDispatch: false, fromJackSilent: false },
      ),
    ).toBe('live')
    // Fired 46s ago -> warm (static colored curve, NO moving beads!)
    expect(
      classifyCableTemporalState(
        { ...baseCable, lastFiredAt: nowSec - (LIVE_SIGNAL_WINDOW_SEC + 1) },
        'trigger',
        'open',
        { nowSec, hasNewDispatch: false, fromJackSilent: false },
      ),
    ).toBe('warm')
    // A newly observed dispatch can be active even when the timestamp is old
    expect(classifyCableTemporalState(baseCable, 'trigger', 'open', { nowSec, hasNewDispatch: true, fromJackSilent: false })).toBe('live')
    // Closed gate -> blocked even with pulse/recent fire
    expect(
      classifyCableTemporalState(
        { ...baseCable, lastFiredAt: nowSec - 2 },
        'gate',
        'closed',
        { nowSec, hasNewDispatch: true, fromJackSilent: false },
      ),
    ).toBe('blocked')

    expect(formatRelativeTimeKo(nowSec - 2, nowSec)).toBe('방금 전')
    expect(formatRelativeTimeKo(nowSec - 18, nowSec)).toBe('18초 전')
    expect(formatRelativeTimeKo(nowSec - 180, nowSec)).toBe('3분 전')
    expect(formatLastActivityKo({ ...baseCable, lastSubjectKey: 'task-42', lastFiredAt: nowSec - 18 }, nowSec)).toBe(
      '마지막 통과: task-42 · 18초 전',
    )
  })

  it('classifies signal kinds, evaluates gate expressions, and filters cables by focused Goal', () => {
    const snap = makeFixtureSnapshot()
    const patch = snap.patches[0]!
    expect(classifyCableSignal(patch.cables[0]!, patch.utilities)).toBe('gate')
    expect(classifyCableSignal(patch.cables[3]!, patch.utilities)).toBe('tool')
    expect(classifyCableSignal(patch.cables[4]!, patch.utilities)).toBe('gate')

    expect(evaluateGateState('group_has_idle:reviewers', { groups: snap.groups })).toBe('open')
    expect(evaluateGateState('not(group_has_idle:reviewers)', { groups: snap.groups })).toBe('closed')
    expect(
      evaluateGateState('all(approval_clear,goal_phase:g-alpha=executing)', {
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
    ])
    // Feedback cycle back into submit-to-gate is caught without looping infinitely.
    expect(wave.cycleEdgesDetected).toContain('submit-to-gate')
    expect(wave.hops[1]!.delayMs).toBeGreaterThan(wave.hops[0]!.delayMs)
  })

  it('does not carry a wave out through a jack nothing rings', () => {
    const snap = makeFixtureSnapshot()
    const patch = snap.patches[0]!
    const rejectJack = patch.cables.find((c) => c.id === 'reject-to-builders')!.fromJack
    const wave = traceSignalFlow('group:builders.out.task_submitted', patch.cables, patch.utilities, {
      gateContext: { groups: snap.groups },
      silentJacks: new Set([rejectJack]),
    })
    expect(wave.hops.map((h) => h.cableId)).toEqual(['submit-to-gate', 'gate-to-review'])
    expect(traceSignalFlow(rejectJack, patch.cables, patch.utilities, { silentJacks: new Set([rejectJack]) }).hops).toEqual([])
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
      { id: 'in', fromJack: 'domain:verifier.out.verdict_approved', toJack: 'utility:verdict-switch.in.trigger', wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null },
      { id: 'b-ok', fromJack: 'utility:verdict-switch.out.branch:ok', toJack: 'utility:release-gate.in.trigger', wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null },
      { id: 'b-fix', fromJack: 'utility:verdict-switch.out.branch:fix', toJack: 'keeper:fixer.in.inbox', wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null },
      { id: 'j-out', fromJack: 'utility:release-gate.out.fire', toJack: 'keeper:lead.in.inbox', wake: 'CARRY', whenFilter: 'any', excludeActor: false, gate: null },
    ]
    const wave = traceCablePulse('in', cables, utils)
    expect(wave.hops.map((h) => [h.cableId, h.hopIndex])).toEqual([
      ['in', 0],
      ['b-ok', 1],
      ['b-fix', 1],
      ['j-out', 2],
    ])
  })

  it('routes every corridor cable strictly inside the open central corridor without intersecting card bodies', () => {
    const corridor = { top: 240, bottom: 360 }

    const topRelaxed = computeCableGeometry({ x: 180, y: 232 }, { x: 520, y: 232 }, 'top', 'top', 0, corridor, false)
    const topLifted = computeCableGeometry({ x: 180, y: 232 }, { x: 520, y: 232 }, 'top', 'top', 0, corridor, true)
    expect(topRelaxed.isFeedback).toBe(false)
    expect(topRelaxed.mid.y).toBeGreaterThan(232)
    expect(topRelaxed.mid.y).toBeLessThan(corridor.bottom)
    expect(topLifted.mid.y).toBeLessThan(topRelaxed.mid.y)

    const botLoop = computeCableGeometry({ x: 640, y: 368 }, { x: 260, y: 368 }, 'bot', 'bot', 1, corridor, false)
    expect(botLoop.isFeedback).toBe(true)
    expect(botLoop.mid.y).toBeLessThan(368)
    expect(botLoop.mid.y).toBeGreaterThan(corridor.top)

    const topToBot = computeCableGeometry({ x: 300, y: 232 }, { x: 760, y: 368 }, 'top', 'bot', 0, corridor, false)
    expect(topToBot.isFeedback).toBe(false)
    expect(topToBot.mid.y).toBeGreaterThanOrEqual(232)
    expect(topToBot.mid.y).toBeLessThanOrEqual(368)

    const botToTop = computeCableGeometry({ x: 820, y: 368 }, { x: 460, y: 232 }, 'bot', 'top', 0, corridor, false)
    expect(botToTop.isFeedback).toBe(true)
    expect(botToTop.mid.y).toBeGreaterThanOrEqual(232)
    expect(botToTop.mid.y).toBeLessThanOrEqual(368)
    expect(botToTop.pathD).not.toContain('NaN')
  })
})

function leavePage(): boolean {
  const event = new Event('beforeunload', { cancelable: true })
  window.dispatchEvent(event)
  return event.defaultPrevented
}

describe('PatchbayRack DOM integration', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    // Provide deterministic two-shelf horizontal geometry so happy-dom renders corridor SVG cables.
    vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
      if (this.dataset.testid === 'patchbay-chassis') {
        return new DOMRect(0, 0, 1180, 560)
      }
      if (this.dataset.pbCorridor === 'true') {
        return new DOMRect(14, 224, 1152, 114)
      }
      const jack = this.dataset.pbJack
      if (jack) {
        let hash = 0
        for (let i = 0; i < jack.length; i += 1) hash = (hash * 31 + jack.charCodeAt(i)) % 980
        const isBot = this.dataset.pbShelf === 'bot'
        return new DOMRect(60 + hash, isBot ? 345 : 200, 18, 18)
      }
      return new DOMRect(0, 0, 120, 28)
    })
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    vi.restoreAllMocks()
  })

  function makeMockTransport(
    savedCalls: Array<{ id: string; toml: string }>,
    assignedCalls: Array<{ keeperName: string; groupId: string | null }> = [],
  ): PatchbayTransport {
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
        group: { ...input, requiredIdentities: [], members: [], outJacks: [], checks: [], checkRuns: null },
      })),
      deleteGroup: vi.fn(async (id: string) => ok({ kind: 'deleted' as const, id })),
      setKeeperGroup: vi.fn(async (keeperName: string, groupId: string | null) => {
        assignedCalls.push({ keeperName, groupId })
        return ok({ kind: 'updated' as const, keeperName, groupId })
      }),
    }
  }

  it('saves a named Goal review to the installed webhook action from the shelf', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const from = 'goal:release.out.criterion_reviewed'
    const to = 'addon:webhook-demo/webhook.in.act:send'
    const snapshot: PatchbaySnapshot = {
      ...makeFixtureSnapshot(),
      outJacks: ['domain:goals.out.phase_changed', from, 'goal:archived.out.completed']
        .map((jack) => ({ jack, produced: true })),
      availableAddons: [{
        runId: 'webhook-demo', installationId: 'webhook', outputs: ['received'], actions: ['send'],
        inPorts: ['refresh', 'act:send'], outPorts: ['received', 'action_completed:send'], outJacks: [],
      }],
    }
    const transport = { ...makeMockTransport(saved), loadSnapshot: vi.fn(async () => ok(snapshot)) }
    await act(async () => {
      render(h(PatchbayRack, { isAdmin: true, canWrite: true, initialSnapshot: snapshot, transport }), { container })
    })
    await startEditing(container)
    const rack = within(container)
    const scope = rack.getByRole('combobox', { name: /^목표 신호원/ })
    await act(async () => { fireEvent.change(scope, { target: { value: 'goal:release' } }) })
    expect(rack.queryByTestId('pb-jack-goal:release.out.completed')).toBeNull()
    await act(async () => { fireEvent.click(rack.getByTestId(`pb-jack-${from}`)) })
    await act(async () => { fireEvent.click(rack.getByTestId(`pb-jack-${to}`)) })

    await act(async () => { fireEvent.change(scope, { target: { value: 'goal:archived' } }) })
    expect(rack.getByTestId('pb-jack-goal:archived.out.completed')).toBeTruthy()
    expect(rack.getByTestId(`pb-jack-${from}`)).toBeTruthy()
    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-save-btn')) })
    await waitFor(() => expect(saved).toHaveLength(1))
    expect(saved[0]!.toml).toContain(`from = "${from}"\nto = "${to}"`)
    expect(saved[0]!.toml).toContain('operator_authority = true')
  })

  it('shows a mounted schedule on the shelf with only its live outputs', async () => {
    const base = makeFixtureSnapshot()
    const patch = base.patches[0]!
    const snapshot = { ...base, patches: [{ ...patch, mounted: [...(patch.mounted ?? []), 'schedule:radio-clock'] }] }
    const transport = { ...makeMockTransport([]), loadSnapshot: vi.fn(async () => ok(snapshot)) }
    await act(async () => {
      render(h(PatchbayRack, { isAdmin: false, canWrite: true, initialSnapshot: snapshot, transport }), { container })
    })
    await startEditing(container)

    const schedule = within(within(container).getByTestId('pb-mod-schedule:radio-clock'))
    expect(schedule.getByTestId('pb-jack-schedule:radio-clock.out.tick')).toBeTruthy()
    expect(schedule.getByTestId('pb-jack-schedule:radio-clock.out.all')).toBeTruthy()
    expect(schedule.queryByTestId('pb-jack-schedule:radio-clock.out.completed')).toBeNull()
    expect(schedule.queryByTestId('pb-jack-schedule:radio-clock.out.failed')).toBeNull()
  })

  const connectorCable = (id: string, fromJack: string, toJack: string) =>
    ({ id, fromJack, toJack, wake: 'NOW' as const, whenFilter: 'any', excludeActor: false, gate: null })
  // A patch of `imp`: its connector path, a walk its Tasks run, and a second walk that reviews the walk's answers.
  // What the server says a walk may hold, to an operator: one tool, the two memory modes, and `imp` to borrow.
  const walkVocabulary = { tools: ['masc_web_search'], memories: ['none', 'digest'], hostKeepers: ['imp'] }
  const mountConnectorPatch = async (
    over: Partial<PatchbayPatch> = {},
    as: {
      readonly isAdmin?: boolean
      readonly snapshot?: Partial<PatchbaySnapshot>
      readonly saved?: Array<{ id: string; toml: string }>
      readonly savePatch?: PatchbayTransport['savePatch']
    } = {},
  ) => {
    const base = makeFixtureSnapshot()
    const patch: PatchbayPatch = {
      ...base.patches[0]!,
      id: 'imp-guests',
      name: 'imp guests',
      operatorAuthority: true,
      utilities: [],
      walks: [
        { id: 'imp-guest', keeper: 'imp', tools: ['masc_web_search'], memory: 'none', review: 'imp-guest-check', instructions: 'Answer briefly.' },
        { id: 'imp-guest-check', keeper: 'imp', tools: [], memory: 'digest', review: null, instructions: '' },
      ],
      cables: [
        connectorCable('walk-in', 'keeper:imp.out.task_created', 'walk:imp-guest.in.run'),
        connectorCable('guest-in', 'keeper:imp.out.connector_message', 'keeper:imp.in.connector_turn'),
        connectorCable('guest-out', 'keeper:imp.out.connector_answer', 'keeper:imp.in.connector_reply'),
      ],
      ...over,
    }
    const snapshot = {
      ...base,
      patches: [{ ...patch, toml: renderPatchToml(patch) }],
      outsideTextPolicy: {
        readable: true, problems: [], effects: [],
        writers: ['guest', 'linked_person', 'stranger', 'bot', 'unknown', 'web', 'workspace_file', 'addon_outside'],
      },
      // The server offers the connector jacks on every Keeper.
      outJacks: [
        ...base.outJacks,
        ...['imp', 'b-1'].flatMap((name) =>
          ['connector_message', 'connector_answer'].map((port) => ({ jack: `keeper:${name}.out.${port}`, produced: true }))),
      ],
      ...as.snapshot,
    }
    const mock = makeMockTransport(as.saved ?? [])
    const transport = { ...mock, savePatch: as.savePatch ?? mock.savePatch, loadSnapshot: vi.fn(async () => ok(snapshot)) }
    await act(async () => {
      render(h(PatchbayRack, { isAdmin: as.isAdmin ?? true, canWrite: true, initialSnapshot: snapshot, transport }), { container })
    })
    return within(container)
  }

  it('draws a Keeper\'s connector path, and the walk its Tasks run with its reviewer inside its card', async () => {
    const rack = await mountConnectorPatch()

    // 보기 draws what the cables name: the walk, and the one Keeper whose Tasks run it.
    const walk = within(within(rack.getByTestId('pb-zone-walks')).getByTestId('pb-mod-walk:imp-guest'))
    for (const jack of ['walk:imp-guest.in.run', 'walk:imp-guest.out.answered', 'walk:imp-guest.out.blocked', 'walk:imp-guest.out.failed']) {
      expect(walk.getByTestId(`pb-jack-${jack}`)).toBeTruthy()
    }
    // A reviewer takes no cable, so it has no card of its own: the walk it reviews shows what it declares.
    expect(rack.queryByTestId('pb-mod-walk:imp-guest-check')).toBeNull()
    expect(within(walk.getByTestId('pb-walk-card-reviewer-imp-guest')).getByTestId('pb-walk-card-memory-warning-imp-guest-check')).toBeTruthy()

    const keepers = within(rack.getByTestId('pb-mod-keepers'))
    for (const jack of ['out.connector_message', 'in.connector_turn', 'out.connector_answer', 'in.connector_reply']) {
      expect(keepers.getByTestId(`pb-jack-keeper:imp.${jack}`).dataset.wired).toBe('true')
    }
    expect(keepers.getByTestId('pb-jack-keeper:imp.in.connector_turn').getAttribute('aria-label')).toBe('받음 imp 채널 턴')
    expect(keepers.getByTestId('pb-jack-keeper:imp.in.connector_reply').getAttribute('aria-label')).toBe('받음 imp 채널로 답장')

    expect(rack.getByTestId('patchbay-cable-guest-in')).toBeTruthy()
    expect(rack.getByTestId('patchbay-cable-guest-out')).toBeTruthy()

    // A channel turn bypasses the Keeper's inbox, so the Keeper's card lists no wake.
    await act(async () => { fireEvent.click(rack.getByTestId('pb-direct-keeper-imp')) })
    expect(rack.getByTestId('pb-keeper-card-imp').textContent).toContain(KEEPER_CARD_TEXT.noInbound)
    await act(async () => { fireEvent.click(rack.getByTestId('pb-direct-keeper-imp')) })

    // Any Keeper can be wired. Unused outputs fold away as before.
    await startEditing(container)
    for (const name of ['imp', 'b-1']) {
      expect(rack.getByTestId(`pb-jack-keeper:${name}.in.connector_turn`)).toBeTruthy()
      expect(rack.getByTestId(`pb-jack-keeper:${name}.in.connector_reply`)).toBeTruthy()
    }

    // The original writer and the gate apply independently on each direction.
    for (const id of ['guest-in', 'guest-out']) {
      await act(async () => {
        fireEvent.click(container.querySelector(`[data-testid="patchbay-cable-${id}"] .pb-cable-hit`)!)
      })
      const strip = within(rack.getByTestId('patchbay-cable-strip'))
      expect(strip.queryByLabelText('필터 조건')).toBeNull()
      expect(strip.getByTestId('pb-cable-writers')).toBeTruthy()
      expect(strip.getByTestId('pb-cable-gate-kind')).toBeTruthy()
      expect(strip.queryByTestId('pb-cable-excl')).toBeNull()
    }
  })

  it('edits writer choices and a gate independently on both cables of an owned patch', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const rack = await mountConnectorPatch({
      operatorAuthority: false, access: { editable: true, deletable: true, owner: { id: 'user-1', mine: true } }, walks: [],
      cables: [
        connectorCable('receive', 'keeper:imp.out.connector_message', 'keeper:imp.in.connector_turn'),
        { ...connectorCable('reply', 'keeper:imp.out.connector_answer', 'keeper:imp.in.connector_reply'),
          whenFilter: 'writer:guest' },
      ],
    }, { isAdmin: false, saved })
    const selectCable = async (id: string) => {
      await act(async () => { fireEvent.click(rack.getByTestId(`patchbay-cable-${id}`).querySelector('.pb-cable-hit')!) })
      return within(rack.getByTestId('pb-cable-writers'))
    }
    const view = await selectCable('reply')
    expect(view.getByLabelText<HTMLInputElement>('초대받은 손님').checked).toBe(true)
    expect(rack.getByTestId<HTMLFieldSetElement>('pb-cable-writers').disabled).toBe(true)
    await startEditing(container)
    const incoming = await selectCable('receive')
    expect(incoming.getAllByRole('checkbox')).toHaveLength(5)
    expect(incoming.queryByText('외부 Add-on')).toBeNull()
    expect(incoming.getByRole('button', { name: '모든 작성자' }).getAttribute('aria-pressed')).toBe('true')
    await act(async () => { fireEvent.click(incoming.getByLabelText('연결된 사람')) })
    // Clearing the last writer must not silently open the cable to everyone.
    expect(incoming.getByLabelText<HTMLInputElement>('연결된 사람').disabled).toBe(true)
    await act(async () => { fireEvent.click(incoming.getByLabelText('초대받은 손님')) })
    expect(incoming.getByLabelText<HTMLInputElement>('연결된 사람').disabled).toBe(false)
    await act(async () => { fireEvent.change(rack.getByTestId('pb-cable-gate-kind'), { target: { value: 'approval_clear' } }) })
    const outgoing = await selectCable('reply')
    expect(outgoing.getByLabelText<HTMLInputElement>('연결된 사람').checked).toBe(false)
    expect(outgoing.getByLabelText<HTMLInputElement>('초대받은 손님').checked).toBe(true)
    expect(rack.getByTestId<HTMLSelectElement>('pb-cable-gate-kind').value).toBe('always_open')
    await act(async () => { fireEvent.click(outgoing.getByRole('button', { name: '모든 작성자' })) })
    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-save-btn')) })
    expect(saved).toHaveLength(1)
    const [header, receive, reply] = saved[0]!.toml.split('[[cables]]')
    expect(header).toContain('operator_authority = false')
    expect(receive).toContain('when = "writer:guest,linked_person"')
    expect(receive).toContain('gate = "approval_clear"')
    expect(receive).not.toContain('review =')
    expect(reply).toContain('when = "any"')
    expect(reply).toContain('review = ""')
    expect(reply).not.toContain('gate =')
  })

  it('picks the channels whose posts call the owner, and offers the jack to an operator only', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const calls = connectorCable('calls', 'keeper:imp.out.owner_mention', 'keeper:imp.in.inbox')
    const rack = await mountConnectorPatch({ walks: [], cables: [{ ...calls, whenFilter: 'channel:any' }] }, { saved })
    await startEditing(container)
    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-cable-calls').querySelector('.pb-cable-hit')!) })
    const strip = within(rack.getByTestId('patchbay-cable-strip'))
    expect(strip.queryByLabelText('필터 조건')).toBeNull()
    expect(strip.queryByTestId('pb-cable-writers')).toBeNull()
    expect(strip.queryByTestId('pb-cable-excl')).toBeNull()
    expect(strip.queryByTestId('pb-wake-AT_TICK')).toBeNull()
    expect(strip.getByRole('button', { name: '모든 채널' }).getAttribute('aria-pressed')).toBe('true')
    await act(async () => { fireEvent.change(strip.getByLabelText('채널 ID'), { target: { value: 'c0123456789, G0987' } }) })
    expect(strip.getByLabelText<HTMLInputElement>('채널 ID').value).toBe('C0123456789,G0987')
    expect(strip.getByRole('button', { name: '모든 채널' }).getAttribute('aria-pressed')).toBe('false')
    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-save-btn')) })
    expect(saved[0]!.toml).toContain('operator_authority = true')
    expect(saved[0]!.toml).toContain('from = "keeper:imp.out.owner_mention"')
    expect(saved[0]!.toml).toContain('when = "channel:C0123456789,G0987"')
  })

  it('keeps channel labels and settings with their own app when two teams use the same channel id', async () => {
    resetRelayEnvironmentForTest()
    onTestFinished(resetAuthStateForTests)
    authSession.value = makeSignedInSession({ role: 'admin' })
    const asked: unknown[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const request = parseGraphqlRequest(String(input))
      if (request?.op !== 'GateSlackAppChannelsReadQuery') return new Response('{}', { status: 503 })
      asked.push(request.vars)
      const name = request.vars['keeper'] === 'imp' ? 'general' : 'builds'
      return new Response(JSON.stringify({
        data: { gateSlackAppChannels: [{ mappingId: 'C0123456789', name }] },
      }), { status: 200, headers: { 'content-type': 'application/json' } })
    })
    const calls = connectorCable('calls', 'keeper:imp.out.owner_mention', 'keeper:imp.in.inbox')
    const other = connectorCable('other', 'keeper:b-1.out.owner_mention', 'keeper:b-1.in.inbox')
    const rack = await mountConnectorPatch({
      walks: [], cables: [
        { ...calls, whenFilter: 'channel:C0123456789,G0987' },
        { ...other, whenFilter: 'channel:C0123456789' },
      ],
    })
    await waitFor(() => expect(rack.getByTestId('pb-flow-chip-1').textContent).toContain('채널 #general, G0987'))
    expect(rack.getByTestId('pb-flow-chip-2').textContent).toContain('채널 #builds')
    expect(asked).toHaveLength(2)
    expect(asked).toEqual(expect.arrayContaining([{ keeper: 'imp' }, { keeper: 'b-1' }]))
    await act(async () => { fireEvent.click(rack.getByTestId('pb-flow-chip-1')) })
    const settings = rack.getByTestId('pb-cable-channels')
    expect(settings.textContent).toContain('채널 #general, G0987')
    expect(within(settings).queryByRole('button')).toBeNull()
  })

  it('saves a new owner-mention cable only after its channels are chosen', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const rack = await mountConnectorPatch({ walks: [], cables: [] }, { saved, snapshot: { configuredKeeperNames: ['imp'] } })
    await act(async () => { fireEvent.click(rack.getByTestId('pb-expand-keepers')) })
    await act(async () => { fireEvent.click(rack.getByTestId('pb-jack-keeper:imp.out.owner_mention')) })
    await act(async () => { fireEvent.click(rack.getByTestId('pb-jack-keeper:imp.in.inbox')) })
    const every = () => within(rack.getByTestId('pb-cable-channels')).getByRole('button', { name: '모든 채널' })
    expect(every().getAttribute('aria-pressed')).toBe('false')
    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-save-btn')) })
    expect(saved).toEqual([])
    expect(container.textContent).toContain('주인을 부른 글을 받을 채널을 고르세요')
    await act(async () => { fireEvent.click(every()) })
    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-save-btn')) })
    expect(saved[0]!.toml).toContain('when = "channel:any"')
  })

  it('keeps unrecognized writer filters intact while editing a gate', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const rack = await mountConnectorPatch({
      cables: [
        { ...connectorCable('in', 'keeper:imp.out.connector_message', 'keeper:imp.in.connector_turn'),
          whenFilter: 'writer:guest,future' },
        connectorCable('out', 'keeper:imp.out.connector_answer', 'keeper:imp.in.connector_reply'),
      ],
    }, { saved })
    await startEditing(container)
    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-cable-in').querySelector('.pb-cable-hit')!) })
    expect(rack.getByTestId('pb-cable-writers').textContent).toContain('writer:guest,future')
    expect(within(rack.getByTestId('pb-cable-writers')).queryByRole('checkbox')).toBeNull()
    await act(async () => { fireEvent.change(rack.getByTestId('pb-cable-gate-kind'), { target: { value: 'always_closed' } }) })
    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-save-btn')) })
    expect(saved[0]!.toml).toContain('when = "writer:guest,future"')
    expect(saved[0]!.toml).toContain('gate = "false"')
  })

  it('keeps the card and jacks of a reviewer a cable touches, which a patch that is switched off may hold', async () => {
    // The server holds only a patch that is switched on to the walk laws, so this one arrives as it was written.
    const rack = await mountConnectorPatch({
      enabled: false,
      cables: [
        connectorCable('walk-in', 'keeper:imp.out.task_created', 'walk:imp-guest.in.run'),
        connectorCable('check-out', 'walk:imp-guest-check.out.answered', 'keeper:imp.in.inbox'),
      ],
    })

    const reviewer = within(rack.getByTestId('pb-mod-walk:imp-guest-check'))
    expect(reviewer.getByTestId('pb-jack-walk:imp-guest-check.out.answered').dataset.wired).toBe('true')
    expect(rack.getByTestId('patchbay-cable-check-out')).toBeTruthy()
    // The walk it reviews still says who reviews it.
    expect(within(rack.getByTestId('pb-mod-walk:imp-guest')).getByTestId('pb-walk-card-reviewer-imp-guest')).toBeTruthy()
  })

  it('lets an operator start a walk, write what it declares, plug its cables and a connector path, and save the patch', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const rack = await mountConnectorPatch(
      { operatorAuthority: false, walks: [], cables: [] },
      { saved, snapshot: { walkVocabulary, configuredKeeperNames: ['imp', 'b-1'] } },
    )
    // A patch with no cable opens in 편집.
    expect(rack.getByTestId('pb-mode-toggle').dataset.mode).toBe('edit')
    const startWalk = async (id: string) => {
      await act(async () => { fireEvent.click(rack.getByTestId('pb-add-menu-btn')) })
      await act(async () => { fireEvent.click(rack.getByTestId('pb-add-walk')) })
      await act(async () => { fireEvent.input(rack.getByTestId('pb-walk-create-id'), { target: { value: id } }) })
      await act(async () => { fireEvent.submit(rack.getByTestId('pb-walk-create-form')) })
    }
    const plug = async (from: string, to: string) => {
      await act(async () => { fireEvent.click(rack.getByTestId(`pb-jack-${from}`)) })
      await act(async () => { fireEvent.click(rack.getByTestId(`pb-jack-${to}`)) })
    }

    // A walk is written on the shelf: adding one from another view brings the shelf back with the form.
    await act(async () => { fireEvent.click(rack.getByTestId('pb-view-diagram')) })
    expect(rack.queryByTestId('patchbay-chassis')).toBeNull()
    // The form holds an id the patch's cables can name, and says why it starts no walk.
    await startWalk('Imp Guest')
    expect(rack.getByTestId('pb-view-shelf').getAttribute('aria-pressed')).toBe('true')
    expect(rack.getByTestId('pb-walk-create-problem').textContent).toBe(WALK_FORM_TEXT.idNotSlug)
    expect(rack.queryByTestId('pb-mod-walk:Imp Guest')).toBeNull()
    await act(async () => { fireEvent.input(rack.getByTestId('pb-walk-create-id'), { target: { value: 'imp-guest' } }) })
    await act(async () => { fireEvent.submit(rack.getByTestId('pb-walk-create-form')) })
    expect(rack.queryByTestId('pb-walk-create-form')).toBeNull()

    // The walk's form offers what the server says a walk may hold.
    const form = within(rack.getByTestId('pb-walk-form-imp-guest'))
    expect([...form.getByTestId<HTMLSelectElement>('pb-walk-form-imp-guest-keeper').options].map((o) => o.value)).toEqual(['imp'])
    await act(async () => { fireEvent.click(form.getByTestId('pb-walk-form-imp-guest-tool-masc_web_search')) })
    await act(async () => {
      fireEvent.input(form.getByTestId('pb-walk-form-imp-guest-instructions'), { target: { value: 'Answer briefly.\nName no one.' } })
    })

    // A second walk of the same id is not started; one of another id becomes the first one's reviewer.
    await startWalk('imp-guest')
    expect(rack.getByTestId('pb-walk-create-problem').textContent).toBe(WALK_FORM_TEXT.idTaken)
    await act(async () => { fireEvent.input(rack.getByTestId('pb-walk-create-id'), { target: { value: 'imp-guest-check' } }) })
    await act(async () => { fireEvent.submit(rack.getByTestId('pb-walk-create-form')) })
    await act(async () => {
      fireEvent.change(rack.getByTestId('pb-walk-form-imp-guest-check-memory'), { target: { value: 'digest' } })
    })
    expect(rack.getByTestId('pb-walk-card-memory-warning-imp-guest-check')).toBeTruthy()
    await act(async () => {
      fireEvent.change(rack.getByTestId('pb-walk-form-imp-guest-review'), { target: { value: 'imp-guest-check' } })
    })
    // A reviewer takes no cable, so its strip keeps its form and offers no jack.
    expect(rack.getByTestId('pb-walk-form-imp-guest-check')).toBeTruthy()
    expect(rack.queryByTestId('pb-jack-walk:imp-guest-check.in.run')).toBeNull()

    // The end of a Keeper's turn runs the walk, and its answer wakes the Keeper.
    await act(async () => { fireEvent.click(rack.getByTestId('pb-expand-keepers')) })
    await plug('keeper:imp.out.turn_closed', 'walk:imp-guest.in.run')
    await plug('walk:imp-guest.out.answered', 'keeper:imp.in.inbox')

    // The connector inputs stay visible across Keepers. Only the matching pair is a legal target.
    expect(rack.getByTestId('pb-jack-keeper:b-1.out.connector_message')).toBeTruthy()
    expect(rack.getByTestId('pb-jack-keeper:imp.in.connector_turn')).toBeTruthy()
    await act(async () => { fireEvent.click(rack.getByTestId('pb-jack-keeper:imp.out.connector_message')) })
    expect(rack.getByTestId('pb-jack-keeper:imp.in.connector_turn').dataset.compat).toBe('yes')
    expect(rack.getByTestId('pb-jack-keeper:imp.in.connector_reply').dataset.compat).toBe('no')
    expect(rack.getByTestId('pb-jack-keeper:b-1.in.connector_turn').dataset.compat).toBe('no')
    await act(async () => { fireEvent.click(rack.getByTestId('pb-jack-keeper:imp.in.connector_turn')) })
    await plug('keeper:imp.out.connector_answer', 'keeper:imp.in.connector_reply')

    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-save-btn')) })
    expect(saved).toHaveLength(1)
    const toml = saved[0]!.toml
    expect(toml).toContain('operator_authority = true')
    expect(toml).toContain([
      '[[walks]]',
      'id = "imp-guest"',
      'keeper = "imp"',
      'tools = ["masc_web_search"]',
      'memory = "none"',
      'review = "imp-guest-check"',
      'instructions = "Answer briefly.\\nName no one."',
    ].join('\n'))
    expect(toml).toContain(['[[walks]]', 'id = "imp-guest-check"', 'keeper = "imp"', 'tools = []', 'memory = "digest"', 'instructions = ""'].join('\n'))
    for (const [from, to] of [
      ['keeper:imp.out.turn_closed', 'walk:imp-guest.in.run'],
      ['walk:imp-guest.out.answered', 'keeper:imp.in.inbox'],
      ['keeper:imp.out.connector_message', 'keeper:imp.in.connector_turn'],
      ['keeper:imp.out.connector_answer', 'keeper:imp.in.connector_reply'],
    ]) {
      expect(toml).toContain(`from = "${from}"\nto = "${to}"`)
    }
  })

  it('says in Korean which walk laws refused a save, on the walk each is about, until the draft changes', async () => {
    const savePatch = vi.fn<PatchbayTransport['savePatch']>(async () => ok({
      kind: 'walk_refused',
      refusals: [
        { law: 'DUPLICATE_WALK', about: { kind: 'walk', walk: 'imp-guest' } },
        // A walk declared twice breaks the host law once for each declaration: one sentence.
        { law: 'HOST_NOT_OPERATOR', about: { kind: 'walk', walk: 'imp-guest' } },
        { law: 'HOST_NOT_OPERATOR', about: { kind: 'walk', walk: 'imp-guest' } },
        { law: 'CONNECTOR_REPLY_OTHER_INPUT', about: { kind: 'keeper_cables', keeper: 'imp' } },
      ],
    }))
    const rack = await mountConnectorPatch({}, { savePatch, snapshot: { walkVocabulary } })
    await startEditing(container)
    const setReviewer = async (value: string) => {
      await act(async () => {
        fireEvent.change(rack.getByTestId('pb-walk-form-imp-guest-review'), { target: { value } })
      })
    }
    await setReviewer('')
    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-save-btn')) })
    expect(savePatch).toHaveBeenCalledTimes(1)

    // The alert lists every refusal with what it is about; the walk's strip lists its own.
    expect(rack.getByTestId('patchbay-error').textContent).toContain([
      WALK_REFUSED_LEAD,
      `walk imp-guest · ${walkLawText('DUPLICATE_WALK')}`,
      `walk imp-guest · ${walkLawText('HOST_NOT_OPERATOR')}`,
      `Keeper imp · ${walkLawText('CONNECTOR_REPLY_OTHER_INPUT')}`,
    ].join(' '))
    expect([...rack.getByTestId('pb-walk-refusals-imp-guest').querySelectorAll('li')].map((li) => li.textContent)).toEqual([
      walkLawText('DUPLICATE_WALK'),
      walkLawText('HOST_NOT_OPERATOR'),
    ])
    expect(rack.queryByTestId('pb-walk-refusals-imp-guest-check')).toBeNull()
    // The draft was not saved and is still the operator's to fix.
    expect(rack.getByTestId<HTMLSelectElement>('pb-walk-form-imp-guest-review').value).toBe('')

    // The refusals were about the draft that was sent: an edit takes them off the strip.
    await setReviewer('imp-guest-check')
    expect(rack.queryByTestId('pb-walk-refusals-imp-guest')).toBeNull()
  })

  it('removes a walk with its cables, and the walk it reviewed says the patch no longer declares it', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const rack = await mountConnectorPatch({}, { saved, snapshot: { walkVocabulary } })
    await startEditing(container)

    // While an operator edits, the reviewer has a strip of its own to be written in.
    await act(async () => { fireEvent.click(rack.getByTestId('pb-walk-remove-imp-guest-check')) })
    expect(rack.queryByTestId('pb-mod-walk:imp-guest-check')).toBeNull()
    expect(rack.getByTestId('pb-walk-form-imp-guest-review-note').textContent).toContain(WALK_CARD_TEXT.reviewerUndeclared)
    expect(rack.getByTestId<HTMLSelectElement>('pb-walk-form-imp-guest-review').value).toBe('imp-guest-check')

    await act(async () => { fireEvent.click(rack.getByTestId('pb-walk-remove-imp-guest')) })
    expect(rack.queryByTestId('pb-mod-walk:imp-guest')).toBeNull()
    // With no walk left, the shelf shows the empty walk slot.
    expect(within(rack.getByTestId('pb-zone-walks')).getByTestId('pb-walk-blank').textContent).toContain('비어 있음')
    expect(rack.queryByTestId('patchbay-cable-walk-in')).toBeNull()
    // The connector path names no walk, so it stays.
    expect(rack.getByTestId('patchbay-cable-guest-in')).toBeTruthy()
    expect(rack.getByTestId('patchbay-cable-guest-out')).toBeTruthy()

    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-save-btn')) })
    expect(saved[0]!.toml).not.toContain('[[walks]]')
    expect(saved[0]!.toml).not.toContain('walk:imp-guest')
    expect(saved[0]!.toml).toContain('from = "keeper:imp.out.connector_message"')
  })

  it('names on the answer cable the walk that checks a channel answer, and keeps that walk off the cables', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const rack = await mountConnectorPatch({
      walks: [{ id: 'guest-answer-check', keeper: 'imp', tools: [], memory: 'digest', review: null, instructions: '' }],
      cables: [
        connectorCable('guest-in', 'keeper:imp.out.connector_message', 'keeper:imp.in.connector_turn'),
        { ...connectorCable('guest-out', 'keeper:imp.out.connector_answer', 'keeper:imp.in.connector_reply'), review: 'guest-answer-check' },
      ],
    }, { saved, snapshot: { walkVocabulary } })
    const pick = async (cableId: string) => {
      await act(async () => {
        fireEvent.click(container.querySelector(`[data-testid="patchbay-cable-${cableId}"] .pb-cable-hit`)!)
      })
    }
    const review = () => rack.getByTestId<HTMLSelectElement>('pb-cable-review')

    // 보기: the answer cable's strip names its reviewer and changes nothing.
    await pick('guest-out')
    expect(review().value).toBe('guest-answer-check')
    expect(review().disabled).toBe(true)
    const scopeId = review().getAttribute('aria-describedby')!
    expect(within(rack.getByTestId('patchbay-cable-strip')).getByRole('note').id).toBe(scopeId)
    // Only the channel answer names a reviewer.
    await pick('guest-in')
    expect(rack.queryByTestId('pb-cable-review')).toBeNull()
    expect(document.getElementById(scopeId)).toBeNull()

    // The reviewer is in use though no cable touches it, and it takes no cable, so its strip offers no jack.
    await startEditing(container)
    const reviewer = rack.getByTestId('pb-mod-walk:guest-answer-check')
    expect(reviewer.dataset.unused).toBe('false')
    expect(within(reviewer).queryByTestId('pb-jack-walk:guest-answer-check.in.run')).toBeNull()

    // Removing it leaves its name on the cable until the operator picks another or none.
    await act(async () => { fireEvent.click(rack.getByTestId('pb-walk-remove-guest-answer-check')) })
    await pick('guest-out')
    expect(review().disabled).toBe(false)
    expect(review().value).toBe('guest-answer-check')
    expect(within(review()).getByText('guest-answer-check (패치에 없음)')).toBeTruthy()
    await act(async () => { fireEvent.change(review(), { target: { value: '' } }) })
    expect(review().hasAttribute('aria-describedby')).toBe(false)

    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-save-btn')) })
    const { cables } = parseToml(saved[0]!.toml)
    expect(cables).toContainEqual(expect.objectContaining({ from: 'keeper:imp.out.connector_answer', review: '' }))
    expect(cables).not.toContainEqual(expect.objectContaining({ review: 'guest-answer-check' }))
  })

  it('shows an operator the empty walk slot of a patch with no walk and starts a walk from it', async () => {
    const rack = await mountConnectorPatch(
      { operatorAuthority: false, walks: [], cables: [] },
      { snapshot: { walkVocabulary, configuredKeeperNames: ['imp', 'b-1'] } },
    )
    // A patch with no cable opens in 편집.
    const toggle = rack.getByTestId('pb-mode-toggle')
    expect(toggle.dataset.mode).toBe('edit')
    expect(within(rack.getByTestId('pb-zone-walks')).getByTestId('pb-walk-blank').textContent).toContain('비어 있음')

    // 보기 shows only what the patch uses, so the slot is not there.
    await act(async () => { fireEvent.click(toggle) })
    expect(toggle.dataset.mode).toBe('view')
    expect(rack.queryByTestId('pb-zone-walks')).toBeNull()
    await act(async () => { fireEvent.click(toggle) })
    expect(toggle.dataset.mode).toBe('edit')

    await act(async () => { fireEvent.click(rack.getByTestId('pb-walk-blank-create')) })
    expect(rack.getByTestId('pb-walk-create-form')).toBeTruthy()
    expect(rack.queryByTestId('pb-walk-blank')).toBeNull()
    // The button is gone with its card, so the form takes the focus.
    expect(document.activeElement).toBe(rack.getByTestId('pb-walk-create-id'))

    await act(async () => { fireEvent.input(rack.getByTestId('pb-walk-create-id'), { target: { value: 'imp-guest' } }) })
    await act(async () => { fireEvent.submit(rack.getByTestId('pb-walk-create-form')) })
    expect(rack.getByTestId('pb-mod-walk:imp-guest')).toBeTruthy()

    // The slot stays after the walks, for the one that reviews.
    expect(rack.getByTestId('pb-walk-blank').textContent).not.toContain('비어 있음')
    await act(async () => { fireEvent.click(rack.getByTestId('pb-walk-blank-create')) })
    await act(async () => { fireEvent.input(rack.getByTestId('pb-walk-create-id'), { target: { value: 'imp-guest-check' } }) })
    await act(async () => { fireEvent.submit(rack.getByTestId('pb-walk-create-form')) })
    expect(rack.getByTestId('pb-mod-walk:imp-guest-check')).toBeTruthy()
  })

  it('offers an operator no walk slot when there is no operator Keeper to borrow', async () => {
    const rack = await mountConnectorPatch(
      { operatorAuthority: false, walks: [], cables: [] },
      { snapshot: { walkVocabulary: { ...walkVocabulary, hostKeepers: [] } } },
    )
    expect(rack.getByTestId('pb-mode-toggle').dataset.mode).toBe('edit')
    expect(rack.queryByTestId('pb-walk-blank')).toBeNull()
  })

  it('shows a writer who is not an operator what a walk declares and offers no form', async () => {
    const rack = await mountConnectorPatch({}, { isAdmin: false, snapshot: { walkVocabulary: { ...walkVocabulary, hostKeepers: [] } } })
    await startEditing(container)

    expect(rack.getByTestId('pb-walk-card-imp-guest')).toBeTruthy()
    expect(rack.queryByTestId('pb-walk-form-imp-guest')).toBeNull()
    expect(rack.queryByTestId('pb-walk-remove-imp-guest')).toBeNull()
    await act(async () => { fireEvent.click(rack.getByTestId('pb-add-menu-btn')) })
    expect(rack.getByTestId('pb-add-gate')).toBeTruthy()
    expect(rack.queryByTestId('pb-add-walk')).toBeNull()
  })

  it('offers a writer who is not an operator no walk to add, in a patch nothing locks', async () => {
    const rack = await mountConnectorPatch(
      { operatorAuthority: false, walks: [], cables: [] },
      { isAdmin: false, snapshot: { walkVocabulary: { ...walkVocabulary, hostKeepers: [] } } },
    )
    expect(rack.getByTestId('pb-mode-toggle').dataset.mode).toBe('edit')
    expect(rack.queryByTestId('pb-walk-blank')).toBeNull()

    await act(async () => { fireEvent.click(rack.getByTestId('pb-add-menu-btn')) })
    expect(rack.getByTestId('pb-add-gate')).toBeTruthy()
    expect(rack.queryByTestId('pb-add-walk')).toBeNull()
  })

  it('renders 2-bar header, unified bidirectional plugin card, A2 IN/OUT sockets, honest 4-state flow, dropdown DSL, click-to-patch, and PULSE', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    const transport = makeMockTransport(savedCalls)
    const nowSec = 1_700_000_000
    const base = makeFixtureSnapshot()
    const snap: PatchbaySnapshot = {
      ...base,
      availableAddons: base.availableAddons.map((addon) => ({ ...addon, actions: [...addon.actions, 'private_export'] })),
      patches: [{
        ...base.patches[0]!,
        cables: base.patches[0]!.cables.map((c) =>
          c.id === 'submit-to-gate'
            ? { ...c, lastSubjectKey: 'task-99', lastFiredAt: nowSec - 12 }
            : c.id === 'tool-to-refresh'
              ? { ...c, lastSubjectKey: 'task-70', lastFiredAt: nowSec - 300 }
              : c,
        ),
      }],
    }

    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          initialSnapshot: snap,
          transport,
          nowSec,
        }),
        { container },
      )
    })
    await startEditing(container)

    // Zero nested buttons & strictly 2 compact header bars (Bar 1 + Bar 2).
    expect(container.querySelectorAll('button button')).toHaveLength(0)
    expect(container.querySelectorAll('.pb-header')).toHaveLength(1)
    expect(container.querySelectorAll('.pb-bar2')).toHaveLength(1)

    // Unified bidirectional Plugin card: `wkbl` renders EXACTLY ONCE (zero duplicate Row-1/Row-2 cards!).
    expect(container.querySelectorAll('[data-testid="pb-mod-addon-run1-wkbl"]')).toHaveLength(1)
    expect(container.querySelectorAll('.pb-sock--in').length).toBeGreaterThan(0)
    expect(container.querySelectorAll('.pb-sock--out').length).toBeGreaterThan(0)

    // Zero raw code DSL text inputs on Gate card (uses structured Korean <select> dropdowns).
    const gateKindSelect = container.querySelector('[data-testid="pb-gate-review-gate-kind"]') as HTMLSelectElement
    expect(gateKindSelect).not.toBeNull()
    expect(gateKindSelect.value).toBe('group_has_idle')

    // Unwired secondary tool jack is hidden initially, then revealed via `+N 잭`.
    expect(container.querySelector('[data-testid="pb-jack-tool:masc_lane_act.out.failed"]')).toBeNull()
    expect(container.querySelector('[data-testid="pb-jack-addon:run1/wkbl.in.act:publish_card"]')).toBeNull()

    // Honest 4-state temporal flow assertions:
    // 1. `submit-to-gate` fired 12s ago -> recent, with no animated replay on entry
    expect(container.querySelector('[data-testid="patchbay-cable-submit-to-gate"]')?.getAttribute('data-flow-state')).toBe('live')
    expect(container.querySelector('[data-testid="patchbay-cable-submit-to-gate"] .pb-pulse-packet')).toBeNull()
    // 2. `tool-to-refresh` fired 300s ago -> `warm` static colored line with ZERO moving beads!
    expect(container.querySelector('[data-testid="patchbay-cable-tool-to-refresh"]')?.getAttribute('data-flow-state')).toBe('warm')
    expect(container.querySelector('[data-testid="patchbay-cable-tool-to-refresh"] .pb-pulse-packet')).toBeNull()
    // 3. `reject-to-builders` never fired -> `standby`
    expect(container.querySelector('[data-testid="patchbay-cable-reject-to-builders"]')?.getAttribute('data-flow-state')).toBe('standby')
    expect(container.querySelector('[data-testid="patchbay-cable-reject-to-builders"] .pb-pulse-packet')).toBeNull()
    // The 상태 row says the same in words, and each chip names its state.
    expect(container.querySelector('[data-testid="pb-flow-legend"]')).toBeNull()
    expect(container.querySelector('[data-testid="pb-status-line"]')?.textContent?.replace(/\s+/g, ' ').trim()).toBe(
      '켜짐 · 마지막 통과 12초 전 · 최근 활동 1',
    )
    // ① submit → gate → review holds the cable that fired 12s ago, so its chip reads 최근 활동.
    expect([...container.querySelectorAll('.pb-flow-state')].map((el) => el.textContent?.trim())).toEqual([
      '최근 활동',
      '첫 신호 대기',
      '통과 이력',
      '첫 신호 대기',
    ])
    const chipState = (n: number) => container.querySelector(`[data-testid="pb-flow-chip-${n}"]`)?.getAttribute('data-state')
    const drawnState = (id: string) => container.querySelector(`[data-testid="patchbay-cable-${id}"]`)?.getAttribute('data-flow-state')
    expect(chipState(1)).toBe(drawnState('submit-to-gate'))
    expect(chipState(3)).toBe(drawnState('tool-to-refresh'))
    expect(container.querySelectorAll('.pb-cable[data-flow-state="live"]')).toHaveLength(1)

    // Flow summary chip highlights its chain, swaps Bar 2 in-place to Cable Inspector (still 1 `.pb-bar2`!).
    const firstChip = container.querySelector('[data-testid="pb-flow-chip-1"]') as HTMLButtonElement
    expect(firstChip).not.toBeNull()
    await act(async () => {
      fireEvent.click(firstChip)
    })
    expect(container.querySelectorAll('.pb-bar2')).toHaveLength(1)
    expect(container.querySelector('[data-testid="pb-cable-activity"]')?.textContent).toContain('마지막 통과: task-99 · 12초 전')
    expect(container.querySelector('[data-testid="patchbay-cable-submit-to-gate"]')?.classList.contains('pb-cable--dimmed')).toBe(false)
    expect(container.querySelector('[data-testid="patchbay-cable-tool-to-refresh"]')?.classList.contains('pb-cable--dimmed')).toBe(true)
    await act(async () => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' }))
    })

    // Expand Tools strip to access unwired tool:masc_lane_act.out.failed.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-expand-tools"]') as HTMLButtonElement)
    })
    const outJack = container.querySelector('[data-testid="pb-jack-tool:masc_lane_act.out.failed"]') as HTMLButtonElement
    expect(outJack).not.toBeNull()

    // Arming an Out jack automatically reveals compatible target In jacks!
    await act(async () => {
      fireEvent.click(outJack)
    })
    expect(outJack.dataset.armed).toBe('true')
    const info = container.querySelector<HTMLDetailsElement>('[data-testid="pb-mod-tools"] details')!
    await act(async () => { fireEvent.click(info.querySelector('summary')!) })
    expect(info.open).toBe(true)
    expect(outJack.dataset.armed).toBe('true')
    const inActJack = container.querySelector('[data-testid="pb-jack-addon:run1/wkbl.in.act:publish_card"]') as HTMLButtonElement
    expect(inActJack).not.toBeNull()
    expect(inActJack.dataset.compat).toBe('yes')
    expect(container.querySelector('[data-testid="pb-jack-addon:run1/wkbl.in.act:private_export"]')).toBeNull()
    expect(container.querySelector('[data-testid="patchbay-armed-strip"]')).not.toBeNull()

    // Verify duplicate jack gets dimmed as incompatible.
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
      fireEvent.click(container.querySelector('[data-testid="pb-jack-addon:run1/wkbl.in.act:publish_card"]') as HTMLButtonElement)
    })

    // New unsaved cable renders with dashed unsaved marker until saved.
    expect(container.querySelector('[data-testid="patchbay-cable-cable-1"]')?.getAttribute('data-unsaved')).toBe('true')

    // An Add-on action does not schedule a Keeper wake or exclude an actor.
    await waitFor(() => {
      expect(container.querySelector('[data-testid="patchbay-cable-strip"]')).not.toBeNull()
    })
    expect(container.querySelector('[data-testid="pb-wake-AT_TICK"]')).toBeNull()
    expect(container.querySelector('[data-testid="pb-cable-excl"]')).toBeNull()
    expect(container.querySelector('[data-testid="pb-cable-when-kind"]')).not.toBeNull()
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="patchbay-save-btn"]') as HTMLButtonElement)
    })

    await waitFor(() => {
      expect(savedCalls).toHaveLength(1)
    })
    expect(savedCalls[0]!.id).toBe('build-review-loop')
    expect(savedCalls[0]!.toml).toContain('operator_authority = true')
    expect(savedCalls[0]!.toml).toContain('from = "tool:masc_lane_act.out.failed"')
    expect(savedCalls[0]!.toml).toContain('to = "addon:run1/wkbl.in.act:publish_card"')

    // Trigger PULSE via Shift+click on group:builders.out.task_submitted -> pulsing classes cascade across cables & sockets.
    const buildersSub = container.querySelector('[data-testid="pb-jack-group:builders.out.task_submitted"]') as HTMLButtonElement
    await act(async () => {
      fireEvent.click(buildersSub, { shiftKey: true })
    })

    const cable0 = container.querySelector('[data-testid="patchbay-cable-submit-to-gate"]')
    const cable1 = container.querySelector('[data-testid="patchbay-cable-gate-to-review"]')
    expect(cable0?.classList.contains('pb-cable--pulsing')).toBe(true)
    expect(cable0?.getAttribute('data-pulsing')).toBe('true')
    expect(cable0?.getAttribute('data-activity')).toBe('preview')
    expect(container.querySelector('[data-testid="pb-activity"]')?.textContent).toContain('배선 미리보기')
    expect(cable0?.getAttribute('data-hop')).toBe('0')
    expect(cable1?.classList.contains('pb-cable--pulsing')).toBe(true)
    expect(cable1?.getAttribute('data-hop')).toBe('1')
    expect(
      container.querySelector('[data-testid="pb-jack-group:reviewers.in.dispatch_one"]')?.getAttribute('data-flashing'),
    ).toBe('true')
  })

  it('keeps an operator patch in view mode for a member while allowing a cable preview', async () => {
    const transport = makeMockTransport([])
    const snapshot = makeFixtureSnapshot({ operatorAuthority: true })
    const access = { editable: false, deletable: false, owner: null }
    await mountRack({ ...snapshot, patches: [{ ...snapshot.patches[0]!, access }] }, { isAdmin: false, transport })
    expect(q('pb-mode-toggle')).toBeNull()
    expect((q('patchbay-toggle-enabled') as HTMLButtonElement).disabled).toBe(true)
    const outJack = q('pb-jack-tool:masc_transition.out.succeeded')!
    expect(outJack.getAttribute('aria-disabled')).toBe('true')
    await act(async () => { fireEvent.click(outJack) })
    expect(armedStrip()).toBeNull()

    // Read the preview before its own timer clears it, even on a busy host.
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    try {
      await act(async () => { fireEvent.doubleClick(outJack) })
      const cable = q('patchbay-cable-tool-to-refresh')!
      expect(cable.getAttribute('data-pulsing')).toBe('true')
      expect(cable.getAttribute('data-flow-state')).toBe('standby')
      await act(async () => { vi.runOnlyPendingTimers() })
      expect(q('patchbay-cable-tool-to-refresh')!.getAttribute('data-pulsing')).toBe('false')
    } finally {
      vi.useRealTimers()
    }
    expect(transport.savePatch).not.toHaveBeenCalled()
  })

  it('locks a local Add-on action for a member even without the operator flag', async () => {
    const snapshot = blankRackSnapshot()
    const patch = { ...snapshot.patches[0]!, cables: [{
      id: 'act-cable',
      fromJack: 'tool:masc_transition.out.failed',
      toJack: 'addon:run1/wkbl.in.act:publish_card',
      wake: 'NOW' as const,
      whenFilter: 'any',
      excludeActor: false,
      gate: null,
    }] }
    await mountRack({ ...snapshot, patches: [patch] }, { isAdmin: false })
    await startEditing(container)
    expect((q('patchbay-toggle-enabled') as HTMLButtonElement).disabled).toBe(true)
    expect(saveButton().disabled).toBe(true)
  })

  it('preserves dirty draft and renders role="alert" when savePatch returns authority_denied, and requires 2-click confirmation to delete', async () => {
    const transport: PatchbayTransport = {
      ...makeMockTransport([]),
      savePatch: vi.fn(async () => ok({ kind: 'authority_denied' as const, reason: 'operator_authority_required' })),
    }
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

    // Toggle enabled to mark draft dirty, then attempt Save.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="patchbay-toggle-enabled"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="patchbay-save-btn"]') as HTMLButtonElement)
    })

    await waitFor(() => {
      const alert = container.querySelector('[role="alert"]')
      expect(alert).not.toBeNull()
      expect(alert?.textContent).toContain('operator_authority_required')
    })
    // Dirty draft toggle state is preserved after server refusal!
    expect(container.querySelector('[data-testid="patchbay-power-state"]')?.textContent?.trim()).toBe('꺼짐')
    expect(container.querySelector('[data-testid="patchbay-save-btn"]')?.textContent?.trim()).toBe('저장 *')

    // The switch and the save above ran in 보기. Deleting is a 편집 step.
    await startEditing(container)
    // 2-click delete guard: first click asks confirmation, cancel aborts without calling deletePatch.
    const delBtn = container.querySelector('[data-testid="patchbay-delete-btn"]') as HTMLButtonElement
    await act(async () => {
      fireEvent.click(delBtn)
    })
    expect(transport.deletePatch).not.toHaveBeenCalled()
    expect(delBtn.textContent?.trim()).toBe('삭제 확인')
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="patchbay-delete-cancel"]') as HTMLButtonElement)
    })
    expect(delBtn.textContent?.trim()).toBe('삭제')
    expect(transport.deletePatch).not.toHaveBeenCalled()

    // Two consecutive clicks invoke deletePatch.
    await act(async () => {
      fireEvent.click(delBtn)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="patchbay-delete-btn"]') as HTMLButtonElement)
    })
    await waitFor(() => {
      expect(transport.deletePatch).toHaveBeenCalledWith('build-review-loop', snap.patches[0]!.revision)
    })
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
        walks: [],
        utilities: [],
        cables: [],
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
    expect(container.querySelector('[data-testid="pb-mod-tools"]')?.textContent).toContain('도구 선택은 Keeper 자율')
    expect(container.querySelector('[data-testid="pb-mod-group-builders"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="pb-util-blank"]')).not.toBeNull()

    // Open `+ 추가 ▾` popover, add a gate, and wire domain:tasks.out.task_submitted -> utility:gate-1.in.trigger.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-add-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-add-gate"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="pb-mod-util-gate-1"]')).not.toBeNull()

    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-jack-domain:tasks.out.task_submitted"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-jack-utility:gate-1.in.trigger"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="patchbay-cable-strip"]')).not.toBeNull()
    expect(container.querySelectorAll('[data-cable-id]')).toHaveLength(1)

    // Unplug removes the cable immediately.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-cable-unplug"]') as HTMLButtonElement)
    })
    expect(container.querySelectorAll('[data-cable-id]')).toHaveLength(0)
  })

  it('renders wired secondary .out.all / group / keeper ports without dropping cables and says no signal has passed yet', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    const transport = makeMockTransport(savedCalls)
    const base = makeFixtureSnapshot()
    const snap: PatchbaySnapshot = {
      ...base,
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
          },
          {
            id: 'c-addon-all',
            fromJack: 'addon:run1/wkbl.out.all',
            toJack: 'keeper:b-2.in.inbox',
            wake: 'CARRY',
            whenFilter: 'any',
            excludeActor: false,
            gate: null,
          },
          {
            id: 'c-dom-ver-all',
            fromJack: 'domain:verifier.out.all',
            toJack: 'group:reviewers.in.broadcast',
            wake: 'AT_TICK',
            whenFilter: 'any',
            excludeActor: false,
            gate: null,
          },
          {
            id: 'c-grp-closed',
            fromJack: 'group:builders.out.turn_closed',
            toJack: 'addon:run1/wkbl.in.refresh',
            wake: 'NOW',
            whenFilter: 'any',
            excludeActor: false,
            gate: null,
          },
          {
            id: 'c-kpr-submitted',
            fromJack: 'keeper:b-1.out.task_submitted',
            toJack: 'group:reviewers.in.dispatch_one',
            wake: 'NOW',
            whenFilter: 'any',
            excludeActor: false,
            gate: null,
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

    // No cable has activity yet, so the 상태 row says so instead of a count.
    expect(container.querySelector('[data-testid="pb-status-line"]')?.textContent?.replace(/\s+/g, ' ').trim()).toBe(
      '켜짐 · 마지막 통과 아직 없음',
    )
    // All 5 secondary-port cables render with sockets present.
    expect(container.querySelectorAll('[data-cable-id]')).toHaveLength(5)
    expect(container.querySelector('[data-testid="patchbay-cable-c-tool-all"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="patchbay-cable-c-addon-all"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="patchbay-cable-c-dom-ver-all"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="patchbay-cable-c-grp-closed"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="patchbay-cable-c-kpr-submitted"]')).not.toBeNull()
    // Zero audio-gear skeuomorphism props survive in DOM; A2 sockets rendered cleanly.
    expect(container.querySelectorAll('.pb-bolt, .pb-screw-svg, .pb-rail, .pb-jack-nut, .pb-out-pad, .pb-pulse-btn, .pb-cable-braid, .pb-plug-knurl')).toHaveLength(0)
    expect(container.querySelectorAll('.pb-sock').length).toBeGreaterThan(0)
    expect(container.querySelectorAll('[data-pb-corridor="true"]')).toHaveLength(1)
    // Zero HTML entities or banned cryptic abbreviations appear as visible labels.
    const visibleText = container.textContent ?? ''
    expect(visibleText).not.toContain('&amp;')
    for (const banned of ['DISP_1', 'BCAST', 'ARTF', 'APPR', 'REJ', 'SUB', 'VCA', 'MUX', 'STEAL Q', 'TPL', 'EXCL', 'UNPLUG', 'SEND/RET', 'PLG', 'GRP', 'DOM', 'TICK', 'CARRY']) {
      expect(visibleText).not.toMatch(new RegExp(`\\b${banned}\\b`))
    }
  })

  it('draws a walkthrough group the server lacks empty, with no delete button, and says its cables have passed nothing', async () => {
    const snap = makeFixtureSnapshot()
    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          initialSnapshot: { ...snap, groups: [] },
          transport: makeMockTransport([]),
        }),
        { container },
      )
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-track-basic-handoff"]') as HTMLButtonElement)
    })
    for (const id of ['builders', 'reviewers']) {
      const card = container.querySelector(`[data-testid="pb-mod-group-${id}"]`)!
      expect(card.textContent).toContain('배정된 Keeper 없음')
      expect(card.querySelector('.pb-member')).toBeNull()
    }
    expect(container.querySelectorAll('button[title="그룹 삭제"]')).toHaveLength(0)
    // The 상태 sentence reads the sandbox's own cables, which no signal has passed yet.
    expect(container.querySelector('[data-testid="pb-status-line"]')?.textContent).toContain('마지막 통과 아직 없음')
  })

  it('reads a gate over a group the preview does not have as unknown, not closed', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          initialSnapshot: makeFixtureSnapshot(),
          transport: makeMockTransport(savedCalls),
        }),
        { container },
      )
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-tool-tapout-rescue"]') as HTMLButtonElement)
    })
    // `group_has_idle:incident-group` asks who is idle in a group no one has been assigned to yet.
    const states = [...container.querySelectorAll('.pb-gate-status')].map((el) => el.getAttribute('data-state'))
    expect(states).toEqual(['dynamic'])
    // The 상태 sentence does not count a gate it cannot read as a stop.
    expect(container.querySelector('[data-testid="pb-status-line"]')?.textContent).not.toContain('차단')
    // A signal sent from the tool jack passes the gate: it is not read as closed.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-jack-tool:masc_lane_act.out.failed"]') as HTMLButtonElement, { shiftKey: true })
    })
    expect(container.querySelector('[data-testid="patchbay-cable-act-fail-gate"]')?.getAttribute('data-pulsing')).toBe('true')
    expect(container.querySelector('[data-testid="patchbay-cable-gate-to-incident"]')?.getAttribute('data-pulsing')).toBe('true')
    expect(savedCalls).toHaveLength(0)
  })

  it('previews domain workflow presets with Korean titles, duty subtitles, no invented members, server cables, PULSE, and exits cleanly via 닫기 / Escape', async () => {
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

    // Open `프리셋 ▾` popover and stage 출판·교열 (publishing house: 4 Korean groups, 5 cables).
    expect(container.querySelectorAll('[data-cable-id]')).toHaveLength(5)
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="pb-preset-deck"]')).not.toBeNull()
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-publishing-house"]') as HTMLButtonElement)
    })

    expect(container.querySelector('[data-testid="pb-mod-group-writers-desk"]')?.textContent).toContain('집필 데스크')
    expect(container.querySelector('[data-testid="pb-mod-group-copy-edit"]')?.textContent).toContain('교열·교정 그룹')
    expect(container.querySelector('[data-testid="pb-mod-group-art-layout"]')?.textContent).toContain('조판·디자인')
    expect(container.querySelector('[data-testid="pb-mod-group-chief-press"]')?.textContent).toContain('편집장')

    const roles = [...container.querySelectorAll('.pb-role-sub')].map((el) => el.textContent?.trim())
    expect(roles).toEqual(expect.arrayContaining(['원고 집필·개정', '팩트체크·교정', '표지·본문 조판', '인쇄 승인']))
    // The server has none of these groups, so the preview draws them empty: no member chip, no 예시 tag, and
    // no 그룹 삭제 button for a group that is not stored.
    expect(container.querySelector('[data-testid="pb-mod-group-writers-desk"]')?.textContent).toContain('배정된 Keeper 없음')
    expect(container.querySelectorAll('.pb-tpl-note')).toHaveLength(0)
    expect(container.querySelectorAll('[data-testid^="pb-mod-group-"] .pb-member')).toHaveLength(0)
    expect(container.querySelectorAll('button[title="그룹 삭제"]')).toHaveLength(0)
    expect(container.querySelectorAll('[data-cable-id]')).toHaveLength(5)
    expect(container.querySelectorAll('button button')).toHaveLength(0)

    // Shift+click PULSE fires cascading signal waves on staged preset cables.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-jack-group:writers-desk.out.task_submitted"]') as HTMLButtonElement, { shiftKey: true })
    })
    expect(container.querySelector('[data-testid="patchbay-cable-draft-to-proof"]')?.getAttribute('data-pulsing')).toBe('true')
    expect(container.querySelector('[data-testid="patchbay-cable-draft-to-layout"]')?.getAttribute('data-pulsing')).toBe('true')

    // 닫기 restores previous patch non-destructively without persisting.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-exit"]') as HTMLButtonElement)
    })
    expect(savedCalls).toHaveLength(0)
    expect(container.querySelectorAll('[data-cable-id]')).toHaveLength(5)
    expect(container.querySelector('[data-testid="pb-mod-group-builders"]')).not.toBeNull()

    // Stage 음악 제작 via popover and dismiss via Escape key.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-music-studio"]') as HTMLButtonElement)
    })
    expect(container.querySelectorAll('[data-cable-id]')).toHaveLength(6)
    expect(container.querySelector('[data-testid="pb-mod-group-stem-synths"]')?.textContent).toContain('작곡·신스')

    await act(async () => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' }))
    })
    expect(container.querySelector('[data-testid="pb-mod-group-builders"]')).not.toBeNull()
    expect(container.querySelectorAll('[data-cable-id]')).toHaveLength(5)
  })

  it('opens 1-step preset Keeper role sheet, runs saveGroup -> setKeeperGroup -> savePatch sequentially, preserves errors, and skips admin steps for writers', async () => {
    const adminSaved: Array<{ id: string; toml: string }> = []
    const assignedCalls: Array<{ keeperName: string; groupId: string | null }> = []
    const callOrder: string[] = []
    const baseTransport = makeMockTransport(adminSaved, assignedCalls)
    const adminTransport: PatchbayTransport = {
      ...baseTransport,
      saveGroup: vi.fn(async (input) => {
        callOrder.push(`saveGroup:${input.id}`)
        return baseTransport.saveGroup(input)
      }),
      setKeeperGroup: vi.fn(async (keeperName, groupId) => {
        callOrder.push(`setKeeperGroup:${keeperName}->${groupId}`)
        return baseTransport.setKeeperGroup!(keeperName, groupId)
      }),
      savePatch: vi.fn(async (id, toml, createOnly) => {
        callOrder.push(`savePatch:${id}`)
        return baseTransport.savePatch(id, toml, createOnly)
      }),
    }
    const base = makeFixtureSnapshot()
    const snapWithExisting: PatchbaySnapshot = {
      ...base,
      configuredKeeperNames: ['real-dev-1', 'k-jiwon', 'k-taeho'],
      groups: [
        ...base.groups,
        {
          id: 'app-builders',
          name: 'App Builders Live',
          description: 'BUILD',
          instructions: 'live',
          goals: ['g-alpha'],
          members: [{ name: 'real-dev-1', status: 'IDLE' }],
          requiredIdentities: [],
          outJacks: [],
          checks: [],
          checkRuns: null,
        },
      ],
    }

    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          initialSnapshot: snapWithExisting,
          transport: adminTransport,
        }),
        { container },
      )
    })

    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-it-studio"]') as HTMLButtonElement)
    })
    // Live member on existing group is preserved (not marked 예시).
    const existingGroupCard = container.querySelector('[data-testid="pb-mod-group-app-builders"]')!
    expect(existingGroupCard.textContent).toContain('real-dev-1')
    expect(existingGroupCard.querySelectorAll('.pb-tpl-note')).toHaveLength(0)

    // Clicking `이 프리셋 적용` opens the 1-step Keeper role assignment sheet.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-apply"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="pb-preset-sheet"]')).not.toBeNull()

    // The destination is an existing, renamed group, not the preset's default name.
    const existing = container.querySelector('[data-testid="pb-preset-step-app-builders"]')!
    expect(existing.textContent).toContain('App Builders Live')
    expect(existing.textContent).toContain('app-builders')
    expect(container.querySelector('.pb-sheet-groups')!.textContent).toContain('App Builders Live')
    // The group the workspace has is used as it is, and the sheet says so.
    const notes = [...container.querySelectorAll('.pb-sheet-groups li')].map((row) =>
      [...row.querySelectorAll('.pb-tpl-note')].map((note) => note.textContent).join(' '))
    expect(notes).toEqual(['기존 그룹 사용', '신규', '신규'])
    const duties = [...container.querySelectorAll('.pb-sheet-groups .pb-sheet-role-desc')].map((duty) => duty.textContent)
    const carried = findPatchbayPreset('preset-it-studio')!.groups
    expect(duties).toEqual(['BUILD', carried[1]!.description, carried[2]!.description])
    // The first step is the stored group: its member stays, so the box is checked and fixed.
    const member = container.querySelector<HTMLInputElement>('[data-testid="pb-preset-seat-app-builders-real-dev-1"]')!
    expect(member.checked).toBe(true)
    expect(member.disabled).toBe(true)
    expect(member.closest('label')!.textContent).toContain('지금 구성원')

    // Assign `k-jiwon` to `code-review` and `k-taeho` to `sre-release`.
    await toggleSeat(container, 'code-review', 'k-jiwon')
    await toggleSeat(container, 'sre-release', 'k-taeho')
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-sheet-submit"]') as HTMLButtonElement)
    })

    await waitFor(() => {
      expect(adminSaved).toHaveLength(1)
    })
    expect(adminTransport.saveGroup).toHaveBeenCalledTimes(2)
    // A new group is written with what the template's group file holds.
    for (const id of ['code-review', 'sre-release']) {
      const carried = findPatchbayPreset('preset-it-studio')!.groups.find((group) => group.id === id)!
      expect(carried.instructions).not.toBe('')
      expect(adminTransport.saveGroup).toHaveBeenCalledWith({
        id,
        createOnly: true,
        name: carried.name,
        description: carried.description,
        instructions: carried.instructions,
        goals: carried.goals,
        requiredIdentities: carried.requiredIdentities,
        checks: carried.checks,
      })
    }
    expect(assignedCalls).toEqual([
      { keeperName: 'k-jiwon', groupId: 'code-review' },
      { keeperName: 'k-taeho', groupId: 'sre-release' },
    ])
    expect(callOrder).toEqual([
      'saveGroup:code-review',
      'saveGroup:sre-release',
      'setKeeperGroup:k-jiwon->code-review',
      'setKeeperGroup:k-taeho->sre-release',
      'savePatch:preset-it-studio',
    ])
    expect(adminSaved[0]!.id).toBe('preset-it-studio')
    expect(adminSaved[0]!.toml).toContain('operator_authority = false')

    // Re-previewing an already-applied preset must never emit duplicate <option value> entries.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-it-studio"]') as HTMLButtonElement)
    })
    const select = container.querySelector('[data-testid="patchbay-patch-select"]') as HTMLSelectElement
    const optionValues = [...select.options].map((o) => o.value)
    expect(new Set(optionValues).size).toBe(optionValues.length)

    // Non-admin writer skips saveGroup & setKeeperGroup and persists patch directly after confirming sheet.
    const writerSaved: Array<{ id: string; toml: string }> = []
    const writerTransport = makeMockTransport(writerSaved)
    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: false,
          canWrite: true,
          initialSnapshot: makeFixtureSnapshot(),
          transport: writerTransport,
        }),
        { container },
      )
    })

    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-music-studio"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-apply"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-sheet-submit"]') as HTMLButtonElement)
    })
    await waitFor(() => {
      expect(writerSaved).toHaveLength(1)
    })
    expect(writerTransport.saveGroup).not.toHaveBeenCalled()
    expect(writerTransport.setKeeperGroup).not.toHaveBeenCalled()
    expect(writerSaved[0]!.id).toBe('preset-music-studio')
  })

  it('creates a template group with the checks its file defines and leaves the runner and the harness to the operator', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const base = makeMockTransport(saved, [])
    const saveGroup = vi.fn(base.saveGroup)
    const shipped: PatchbayGroupCheck = {
      name: 'page',
      runner: null,
      harnessSha256: null,
      timeoutSec: 600,
      argv: ['sh', '-c', 'sh harness/check.sh deliverable.tar'],
      steps: ['schema', 'render'],
    }
    const snapshot = makeFixtureSnapshot()
    const templates = snapshot.templates.map((template) => template.templateId !== 'preset-it-studio'
      ? template
      : {
          ...template,
          groups: template.groups.map((group) => (group.id === 'code-review' ? { ...group, checks: [shipped] } : group)),
        })
    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          initialSnapshot: { ...snapshot, templates, configuredKeeperNames: ['k-jiwon'] },
          transport: { ...base, saveGroup },
        }),
        { container },
      )
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-it-studio"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-apply"]') as HTMLButtonElement)
    })
    await toggleSeat(container, 'code-review', 'k-jiwon')
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-sheet-submit"]') as HTMLButtonElement)
    })
    await waitFor(() => {
      expect(saved).toHaveLength(1)
    })
    const sent = new Map(saveGroup.mock.calls.map(([input]) => [input.id, input.checks]))
    expect(sent.get('code-review')).toEqual([shipped])
    expect(sent.get('sre-release')).toEqual([])
  })

  /* ── Picking up a cable: drag, no patch yet, read-only, Keeper 받은함 ── */

  const blankRackSnapshot = (): PatchbaySnapshot => ({
    ...makeFixtureSnapshot(),
    patches: [{
      id: 'blank-rack',
      revision: 'blank-original',
      name: 'blank-rack',
      description: '',
      enabled: true,
      operatorAuthority: false,
      toml: '',
      walks: [],
      utilities: [],
      cables: [],
    }],
  })
  const OUT_JACK = 'domain:tasks.out.task_submitted'
  const IN_JACK = 'group:builders.in.dispatch_one'
  const jackEl = (jack: string) =>
    container.querySelector(`[data-testid="pb-jack-${jack}"]`) as HTMLButtonElement | null
  const chassisEl = () => container.querySelector('[data-testid="patchbay-chassis"]') as HTMLDivElement
  const armedStrip = () => container.querySelector('[data-testid="patchbay-armed-strip"]')
  const cableCount = () => container.querySelectorAll('[data-cable-id]').length
  const pointerAt = (clientX: number, clientY: number) => ({
    pointerId: 1,
    isPrimary: true,
    button: 0,
    clientX,
    clientY,
  })

  async function mountRack(
    snapshot: PatchbaySnapshot | undefined,
    options: {
      readonly requestedPatchId?: string
      readonly canWrite?: boolean
      readonly isAdmin?: boolean
      readonly personalKeepers?: ReadonlySet<string>
      readonly savedCalls?: Array<{ id: string; toml: string }>
      readonly transport?: PatchbayTransport
    } = {},
  ): Promise<void> {
    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: options.isAdmin ?? true,
          canWrite: options.canWrite ?? true,
          initialSnapshot: snapshot,
          requestedPatchId: options.requestedPatchId,
          personalKeepers: options.personalKeepers,
          transport: options.transport ?? makeMockTransport(options.savedCalls ?? []),
        }),
        { container },
      )
    })
  }

  /** Presses the 내보냄 jack and moves just far enough for the press to be a drag. */
  async function dragCableOutOf(jack: string): Promise<void> {
    await act(async () => {
      fireEvent.pointerDown(jackEl(jack)!, pointerAt(100, 200))
    })
    await act(async () => {
      fireEvent.pointerMove(chassisEl(), pointerAt(100, 200 + JACK_DRAG_START_DISTANCE_PX))
    })
  }

  it('connects two jacks when a cable is dragged out of 내보냄 and released over 받음', async () => {
    await mountRack(blankRackSnapshot())
    expect(cableCount()).toBe(0)

    await dragCableOutOf(OUT_JACK)
    expect(armedStrip()).not.toBeNull()

    // The release renders before the click the browser sends after it, and
    // that click goes to the rack around both jacks. No timer runs in between.
    act(() => {
      fireEvent.pointerUp(jackEl(IN_JACK)!, pointerAt(320, 350))
    })
    expect(cableCount()).toBe(1)
    expect(armedStrip()).toBeNull()
    act(() => {
      fireEvent.click(chassisEl())
    })
    // That click belonged to the drag: the new cable is still the selected one.
    expect(container.querySelector('[data-testid="patchbay-cable-strip"]')).not.toBeNull()

    // A later click on the empty rack is a click again.
    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 0))
    })
    await act(async () => {
      fireEvent.click(chassisEl())
    })
    expect(container.querySelector('[data-testid="patchbay-cable-strip"]')).toBeNull()
    expect(cableCount()).toBe(1)
  })

  it('leaves a press that does not move as the click that picks the cable up', async () => {
    await mountRack(blankRackSnapshot())
    const out = jackEl(OUT_JACK)!
    await act(async () => {
      fireEvent.pointerDown(out, pointerAt(100, 200))
      fireEvent.pointerMove(chassisEl(), pointerAt(100, 200 + JACK_DRAG_START_DISTANCE_PX - 1))
      fireEvent.pointerUp(out, pointerAt(100, 200))
      fireEvent.click(out)
    })
    expect(armedStrip()).not.toBeNull()
    await act(async () => {
      fireEvent.click(jackEl(IN_JACK)!)
    })
    expect(cableCount()).toBe(1)
  })

  it('puts the cable down when the drag is released over nothing or cancelled', async () => {
    await mountRack(blankRackSnapshot())

    await dragCableOutOf(OUT_JACK)
    await act(async () => {
      fireEvent.pointerUp(chassisEl(), pointerAt(500, 280))
    })
    expect(armedStrip()).toBeNull()
    expect(cableCount()).toBe(0)

    await dragCableOutOf(OUT_JACK)
    expect(armedStrip()).not.toBeNull()
    await act(async () => {
      fireEvent.pointerCancel(chassisEl(), pointerAt(500, 280))
    })
    expect(armedStrip()).toBeNull()

    // Escape ends the drag; the release that follows plugs nothing in.
    await dragCableOutOf(OUT_JACK)
    const target = jackEl(IN_JACK)!
    await act(async () => {
      fireEvent.keyDown(window, { key: 'Escape' })
    })
    expect(armedStrip()).toBeNull()
    // The button is still down. Where the pointer goes now is not the cable's end.
    await act(async () => {
      fireEvent.pointerMove(chassisEl(), pointerAt(480, 300))
    })
    await act(async () => {
      fireEvent.pointerUp(target, pointerAt(320, 350))
    })
    expect(cableCount()).toBe(0)
    // Picked up again without a pointer move, the cable has no loose end to draw.
    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 0))
    })
    await act(async () => {
      fireEvent.click(jackEl(OUT_JACK)!)
    })
    expect(armedStrip()).not.toBeNull()
    expect(container.querySelector('[data-testid="patchbay-ghost-wire"]')).toBeNull()
  })

  it('says why a jack refuses the cable and puts the cable down', async () => {
    await mountRack(blankRackSnapshot())
    await dragCableOutOf(OUT_JACK)
    await act(async () => {
      fireEvent.pointerUp(jackEl(IN_JACK)!, pointerAt(320, 350))
    })
    expect(cableCount()).toBe(1)

    // The same pair again is a duplicate.
    await dragCableOutOf(OUT_JACK)
    await act(async () => {
      fireEvent.pointerUp(jackEl(IN_JACK)!, pointerAt(320, 350))
    })
    expect(cableCount()).toBe(1)
    expect(armedStrip()).toBeNull()
    expect(container.querySelector('[data-testid="patchbay-error"]')?.textContent).toContain('→')
  })

  it('names the loop the server found on the patch, step by step', async () => {
    const base = makeFixtureSnapshot()
    const first = base.patches[0]!
    await mountRack({
      ...base,
      patches: [{
        ...first,
        selfRunningLoop: [
          { patchId: first.id, cableId: first.cables[0]!.id, keeperName: 'lead' },
          { patchId: 'night-watch', cableId: 'c9', keeperName: null },
        ],
      }],
    })
    const steps = [...container.querySelectorAll('[data-testid="patchbay-loop-notice"] li')]
      .map((step) => step.textContent?.trim() ?? '')
    expect(steps).toHaveLength(2)
    // A cable of the patch on the rack is named as the rack names it, with the Keeper whose turn it opens.
    expect(steps[0]).toMatch(/ → .+lead/)
    // A cable of another patch is named by its ids.
    expect(steps[1]).toBe('패치 night-watch의 케이블 c9')
  })

  it('says a disk failure on save is the server disk, unlike a validation failure', async () => {
    for (const outcome of [
      { kind: 'storage_failure', reason: 'disk_full' },
      { kind: 'validation_failure', reason: 'invalid_toml' },
    ] as const) {
      const transport: PatchbayTransport = {
        ...makeMockTransport([]),
        savePatch: vi.fn(async () => ok(outcome)),
      }
      await mountRack({ ...makeFixtureSnapshot(), patches: [] }, { transport })
      await dragCableOutOf(OUT_JACK)
      await act(async () => {
        fireEvent.pointerUp(jackEl(IN_JACK)!, pointerAt(320, 350))
      })
      await act(async () => {
        fireEvent.click(container.querySelector('[data-testid="patchbay-save-btn"]') as HTMLButtonElement)
      })
      await waitFor(() => {
        expect(container.querySelector('[data-testid="patchbay-error"]')?.textContent).toContain(outcome.reason)
      })
      const shown = container.querySelector('[data-testid="patchbay-error"]')?.textContent ?? ''
      expect(shown.includes(storageFailureMessage(outcome.reason))).toBe(outcome.kind === 'storage_failure')
      await act(async () => {
        render(null, { container })
      })
    }
  })

  it.each(['diagram', 'stage'] as const)('restores first-cable editing after closing a %s preset preview without a saved patch', async view => {
    await mountRack({ ...makeFixtureSnapshot(), patches: [] })
    expect(jackEl(OUT_JACK)).not.toBeNull()
    await previewPreset()
    await act(async () => {
      fireEvent.click(q(`pb-view-${view}`)!)
    })
    expect(q(`pb-view-${view}`)?.getAttribute('aria-pressed')).toBe('true')
    await act(async () => {
      fireEvent.click(q('pb-preset-exit')!)
    })
    expect(q('pb-view-toggle')).toBeNull()
    expect(jackEl(OUT_JACK)).not.toBeNull()
    await connectByDrag()
    expect(patchSelect().value).toBe('patch-1')
    expect(q('pb-view-shelf')?.getAttribute('aria-pressed')).toBe('true')
    expect(cableCount()).toBe(1)
  })

  it('starts an unsaved patch for the first cable when the workspace has none', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    await mountRack({ ...makeFixtureSnapshot(), patches: [] }, { savedCalls })
    const select = () => container.querySelector('[data-testid="patchbay-patch-select"]') as HTMLSelectElement
    expect(select().value).toBe('')
    expect(container.querySelector('[data-testid="pb-corridor-hint"]')?.textContent).toContain('끌어다 놓거나')
    expect(jackEl(OUT_JACK)!.getAttribute('aria-disabled')).toBeNull()

    // Holding the cable changes nothing yet.
    await dragCableOutOf(OUT_JACK)
    expect(armedStrip()).not.toBeNull()
    expect(select().value).toBe('')
    await act(async () => {
      fireEvent.pointerUp(jackEl(IN_JACK)!, pointerAt(320, 350))
    })
    expect(select().value).toBe('patch-1')
    expect(cableCount()).toBe(1)

    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="patchbay-save-btn"]') as HTMLButtonElement)
    })
    await waitFor(() => {
      expect(savedCalls).toHaveLength(1)
    })
    expect(savedCalls[0]!.id).toBe('patch-1')
    expect(savedCalls[0]!.toml).toContain(`from = "${OUT_JACK}"`)
    expect(savedCalls[0]!.toml).toContain(`to = "${IN_JACK}"`)
  })

  it('tells a reader why no cable can be picked up', async () => {
    await mountRack(blankRackSnapshot(), { canWrite: false })
    expect(container.querySelector('[data-testid="pb-corridor-hint"]')?.textContent).toContain('읽기 전용')
    expect(container.querySelector('[data-testid="patchbay-new-patch-btn"]')).toBeNull()
    expect(jackEl(OUT_JACK)!.getAttribute('aria-disabled')).toBe('true')

    // Both clicks of a double-click say why, in one toast. No line is added
    // above the rack, so the jack stays where the second click expects it.
    const reasons = () => shellToasts.peek().filter((t) => t.message.includes('읽기 전용')).length
    const before = reasons()
    await act(async () => {
      fireEvent.click(jackEl(OUT_JACK)!)
    })
    await act(async () => {
      fireEvent.click(jackEl(OUT_JACK)!)
    })
    expect(armedStrip()).toBeNull()
    expect(reasons()).toBe(before + 1)
    expect(container.querySelector('[data-testid="patchbay-error"]')).toBeNull()

    await dragCableOutOf(OUT_JACK)
    expect(armedStrip()).toBeNull()
  })

  it('makes no patch for a cable that is only held', async () => {
    await mountRack({ ...makeFixtureSnapshot(), patches: [] })
    const select = () => container.querySelector('[data-testid="patchbay-patch-select"]') as HTMLSelectElement
    const canSave = () => {
      const button = container.querySelector('[data-testid="patchbay-save-btn"]')
      return button instanceof HTMLButtonElement && !button.disabled
    }
    expect(canSave()).toBe(false)

    // A double-click sends a test signal. Its two clicks pick the cable up and
    // put it down again.
    const out = jackEl(OUT_JACK)!
    await act(async () => {
      fireEvent.click(out)
    })
    expect(armedStrip()).not.toBeNull()
    await act(async () => {
      fireEvent.click(out)
    })
    await act(async () => {
      fireEvent.dblClick(out)
    })
    expect(armedStrip()).toBeNull()
    expect(select().value).toBe('')
    expect(canSave()).toBe(false)

    // Picked up and put down with Escape: still nothing to save.
    await act(async () => {
      fireEvent.click(out)
    })
    await act(async () => {
      fireEvent.keyDown(window, { key: 'Escape' })
    })
    expect(select().value).toBe('')
    expect(canSave()).toBe(false)

    // The click that plugs it in is what starts the patch.
    await act(async () => {
      fireEvent.click(out)
    })
    await act(async () => {
      fireEvent.click(jackEl(IN_JACK)!)
    })
    expect(select().value).toBe('patch-1')
    expect(cableCount()).toBe(1)
    expect(canSave()).toBe(true)
  })

  it('keeps a press that shakes on the jack as the click that picks the cable up', async () => {
    await mountRack(blankRackSnapshot())
    const out = jackEl(OUT_JACK)!
    // In browser order: the pointer travels past the drag distance without
    // leaving the jack, the release renders, then the click arrives.
    act(() => {
      fireEvent.pointerDown(out, pointerAt(100, 200))
      fireEvent.pointerMove(out, pointerAt(100, 200 + JACK_DRAG_START_DISTANCE_PX + 1))
      fireEvent.pointerUp(out, pointerAt(100, 200 + JACK_DRAG_START_DISTANCE_PX + 1))
    })
    act(() => {
      fireEvent.click(out)
    })
    expect(armedStrip()).not.toBeNull()
  })

  it('finishes a drag that is released before the rack has redrawn', async () => {
    await mountRack(blankRackSnapshot())
    // Press, leave the jack and release inside one frame: the release is
    // handled by the render that had not yet seen the cable picked up.
    act(() => {
      fireEvent.pointerDown(jackEl(OUT_JACK)!, pointerAt(100, 200))
      fireEvent.pointerMove(chassisEl(), pointerAt(100, 200 + JACK_DRAG_START_DISTANCE_PX))
      fireEvent.pointerUp(chassisEl(), pointerAt(500, 280))
    })
    expect(armedStrip()).toBeNull()
    expect(cableCount()).toBe(0)

    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 0))
    })
    act(() => {
      fireEvent.pointerDown(jackEl(OUT_JACK)!, pointerAt(100, 200))
      fireEvent.pointerMove(chassisEl(), pointerAt(100, 200 + JACK_DRAG_START_DISTANCE_PX))
      fireEvent.pointerUp(jackEl(IN_JACK)!, pointerAt(320, 350))
    })
    expect(armedStrip()).toBeNull()
    expect(cableCount()).toBe(1)
  })

  /* ── A new patch is saved only under a free id ─────────────────── */

  /** A transport that records each save and answers the first `refusals` of
   *  them as an id already used. */
  function makeRecordingTransport(
    saves: Array<{ id: string; toml: string; createOnly: boolean }>,
    options: { readonly refusals?: number; readonly listedAfterRefusal?: PatchbaySnapshot } = {},
  ): PatchbayTransport {
    const base = makeMockTransport([])
    let refusalsLeft = options.refusals ?? 0
    return {
      ...base,
      loadSnapshot: vi.fn(async () => ok(options.listedAfterRefusal ?? makeFixtureSnapshot())),
      savePatch: vi.fn(async (id: string, toml: string, createOnly: boolean) => {
        saves.push({ id, toml, createOnly })
        if (refusalsLeft > 0) {
          refusalsLeft -= 1
          return ok({ kind: 'already_exists' as const, id })
        }
        return base.savePatch(id, toml, createOnly)
      }),
    }
  }

  it('saves a patch no one saved yet as create-only, and a stored patch as a replacement', async () => {
    const newSaves: Array<{ id: string; toml: string; createOnly: boolean }> = []
    await mountRack({ ...makeFixtureSnapshot(), patches: [] }, { transport: makeRecordingTransport(newSaves) })
    await connectByDrag()
    await act(async () => {
      fireEvent.click(saveButton())
    })
    await waitFor(() => {
      expect(newSaves).toHaveLength(1)
    })
    expect(newSaves[0]!.id).toBe('patch-1')
    expect(newSaves[0]!.createOnly).toBe(true)

    await leaveRack()
    const storedSaves: Array<{ id: string; toml: string; createOnly: boolean }> = []
    await mountRack(blankRackSnapshot(), { transport: makeRecordingTransport(storedSaves) })
    await connectByDrag()
    await act(async () => {
      fireEvent.click(saveButton())
    })
    await waitFor(() => {
      expect(storedSaves).toHaveLength(1)
    })
    expect(storedSaves[0]!.id).toBe('blank-rack')
    expect(storedSaves[0]!.createOnly).toBe(false)
  })

  it('keeps the draft under a free id when the server says its id is already used', async () => {
    const base = makeFixtureSnapshot()
    // What the server lists by now: someone saved patch-1, and patch-2 is a file it cannot read.
    const listedAfterRefusal: PatchbaySnapshot = {
      ...base,
      patches: [{ ...base.patches[0]!, id: 'patch-1', name: 'theirs' }],
      refusedPatches: [{ idOrFile: 'patch-2', reason: 'invalid_toml', detail: 'not a patch' }],
    }
    const saves: Array<{ id: string; toml: string; createOnly: boolean }> = []
    await mountRack(
      { ...base, patches: [] },
      { transport: makeRecordingTransport(saves, { refusals: 1, listedAfterRefusal }) },
    )
    await connectByDrag()
    expect(patchSelect().value).toBe('patch-1')

    await act(async () => {
      fireEvent.click(saveButton())
    })
    await waitFor(() => {
      expect(patchSelect().value).toBe('patch-3')
    })
    // Nothing of the draft is lost, and the stored patch-1 is now listed beside it.
    expect(cableCount()).toBe(1)
    expect(saveButton().disabled).toBe(false)
    expect([...patchSelect().options].map((o) => o.value)).toEqual(['patch-3', 'patch-1'])
    const notice = container.querySelector('[data-testid="patchbay-error"]')?.textContent ?? ''
    expect(notice).toContain('patch-1')
    expect(notice).toContain('patch-3')

    await act(async () => {
      fireEvent.click(saveButton())
    })
    await waitFor(() => {
      expect(saves).toHaveLength(2)
    })
    expect(saves[1]!.id).toBe('patch-3')
    expect(saves[1]!.createOnly).toBe(true)
    expect(saves[1]!.toml).toContain(`from = "${OUT_JACK}"`)
  })

  it('does not give a new patch the id of a patch file it could not read', async () => {
    await mountRack({
      ...makeFixtureSnapshot(),
      patches: [],
      refusedPatches: [{ idOrFile: 'patch-1', reason: 'invalid_toml', detail: 'not a patch' }],
    })
    await connectByDrag()
    expect(patchSelect().value).toBe('patch-2')
  })

  it('applies a preset as create-only unless it replaces a patch this screen lists', async () => {
    const saves: Array<{ id: string; toml: string; createOnly: boolean }> = []
    await mountRack(
      { ...makeFixtureSnapshot(), patches: [] },
      { transport: makeRecordingTransport(saves, { refusals: 1 }) },
    )
    const applyPreset = async (mode: 'skip-only' | 'overwrite'): Promise<void> => {
      await act(async () => {
        fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
      })
      await act(async () => {
        fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-it-studio"]') as HTMLButtonElement)
      })
      await act(async () => {
        fireEvent.click(container.querySelector('[data-testid="pb-preset-apply"]') as HTMLButtonElement)
      })
      if (mode === 'overwrite') {
        await act(async () => {
          fireEvent.click(container.querySelector('[data-testid="pb-preset-mode-overwrite"]') as HTMLInputElement)
        })
      }
      await act(async () => {
        fireEvent.click(container.querySelector('[data-testid="pb-preset-sheet-submit"]') as HTMLButtonElement)
      })
    }

    // The server already holds the preset's id: nothing is written and the sheet says so.
    await applyPreset('skip-only')
    await waitFor(() => {
      expect(saves).toHaveLength(1)
    })
    expect(saves[0]).toMatchObject({ id: 'preset-it-studio', createOnly: true })
    const refusal = container.querySelector('[data-testid="pb-preset-sheet-error"]')?.textContent ?? ''
    expect(refusal).toContain('preset-it-studio')
    expect(refusal).toContain('덮어쓰지 않았습니다')

    // Applied for real, the preset is listed; choosing to overwrite it is the one save that may replace.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-sheet-submit"]') as HTMLButtonElement)
    })
    await waitFor(() => {
      expect(container.querySelector('[data-testid="pb-preset-sheet"]')).toBeNull()
    })
    expect(saves[1]).toMatchObject({ id: 'preset-it-studio', createOnly: true })
    await applyPreset('overwrite')
    await waitFor(() => {
      expect(saves).toHaveLength(3)
    })
    expect(saves[2]).toMatchObject({ id: 'preset-it-studio', createOnly: false })
  })

  it('numbers a taken patch id onward', () => {
    expect(nextFreePatchId('patch-1', ['patch-1', 'patch-2'])).toBe('patch-3')
    expect(nextFreePatchId('patch-1', [])).toBe('patch-2')
    expect(nextFreePatchId('release', ['release'])).toBe('release-1')
    expect(nextFreePatchId('my-flow', ['my-flow', 'my-flow-1'])).toBe('my-flow-2')
  })

  /* ── Keepers are put in a group from its card ───────────────────── */

  const keeperMoves = (groupId: string) =>
    container.querySelector<HTMLSelectElement>(`[data-testid="pb-group-keepers-${groupId}"]`)
  const memberNames = (groupId: string) =>
    [...container.querySelectorAll(`[data-testid="pb-mod-group-${groupId}"] .pb-member-name`)].map((el) => el.textContent)
  const moveOptions = (groupId: string) =>
    [...keeperMoves(groupId)!.querySelectorAll('optgroup')].map((og) => [
      og.label,
      [...og.querySelectorAll('option')].map((o) => `${o.textContent?.trim()}${o.disabled ? ' [off]' : ''}`),
    ])
  const chooseMove = async (groupId: string, value: string) => {
    await act(async () => {
      fireEvent.change(keeperMoves(groupId)!, { target: { value } })
    })
  }
  /** `spare` has a profile and no group; `acct` is a Keeper the workspace lists without a profile.
   *  Moving members is a 편집 step, so the rack opens in 편집. */
  const mountWithSpareKeepers = async (
    transport: PatchbayTransport,
    options: {
      readonly isAdmin?: boolean
      readonly moreGroups?: PatchbaySnapshot['groups']
      /** The services `builders` asks its members to hold. */
      readonly buildersRequire?: readonly string[]
    } = {},
  ) => {
    const base = makeFixtureSnapshot()
    const snapshot: PatchbaySnapshot = {
      ...base,
      groups: [
        ...base.groups.map((g) =>
          g.id === 'builders' ? { ...g, requiredIdentities: options.buildersRequire ?? [] } : g,
        ),
        ...(options.moreGroups ?? []),
      ],
      configuredKeeperNames: ['b-1', 'b-2', 'r-1', 'r-2', 'spare'],
    }
    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: options.isAdmin ?? true,
          canWrite: true,
          initialSnapshot: snapshot,
          transport,
          keeperNames: ['acct'],
        }),
        { container },
      )
    })
    await startEditing(container)
  }

  describe('a group card with checks', () => {
    const live: PatchbayCheckRun = {
      id: 'run-live',
      check: 'page',
      keeper: 'b-1',
      task: 'task-7',
      runner: 'web-checker',
      artifacts: ['index.html'],
      startedAt: 1_700_000_000,
      timeoutSec: 600,
      status: { kind: 'running', stopRequestedBy: null },
    }
    const mountWithChecks = async (isAdmin: boolean, cancelCheckRun: PatchbayTransport['cancelCheckRun']) => {
      const base = makeFixtureSnapshot()
      const snapshot: PatchbaySnapshot = {
        ...base,
        groups: base.groups.map((g) => g.id === 'builders'
          ? {
              ...g,
              checks: [{
                name: 'page',
                runner: 'web-checker',
                harnessSha256: 'a'.repeat(64),
                timeoutSec: 600,
                argv: ['sh', 'harness/check.sh'],
                steps: ['render'],
              }],
              checkRuns: { kind: 'listing', runs: [live], unreadableRows: 0, endVerified: true },
            }
          : g),
      }
      await act(async () => {
        render(
          h(PatchbayRack, {
            isAdmin,
            canWrite: true,
            initialSnapshot: snapshot,
            transport: { ...makeMockTransport([]), cancelCheckRun },
          }),
          { container },
        )
      })
    }
    const stopButton = () => container.querySelector('[data-testid="pb-mod-group-builders"] [data-testid="pb-group-check-run-stop-run-live"]')

    it('shows the checks of a group that defines one, and lets the operator stop a running run while editing', async () => {
      const cancelCheckRun = vi.fn(async (_runId: string) => ok('stop_requested' as const))
      await mountWithChecks(true, cancelCheckRun)
      expect(container.querySelector('[data-testid="pb-mod-group-builders"] [data-testid="pb-group-check-page"]')).not.toBeNull()
      expect(container.querySelector('[data-testid="pb-mod-group-builders"] [data-testid="pb-group-check-run-run-live"]')).not.toBeNull()
      // A group that defines no check and has no run on record shows no checks.
      expect(container.querySelector('[data-testid="pb-mod-group-reviewers"] [data-testid="pb-group-checks"]')).toBeNull()
      // Stopping a run is a 편집 step, like moving members.
      expect(stopButton()).toBeNull()
      await startEditing(container)
      await act(async () => {
        fireEvent.click(stopButton()!)
      })
      expect(cancelCheckRun).toHaveBeenCalledWith('run-live')
    })

    it('offers no stop to a reader who is not the operator', async () => {
      const cancelCheckRun = vi.fn(async (_runId: string) => ok('stop_requested' as const))
      await mountWithChecks(false, cancelCheckRun)
      await startEditing(container)
      expect(container.querySelector('[data-testid="pb-mod-group-builders"] [data-testid="pb-group-check-run-run-live"]')).not.toBeNull()
      expect(stopButton()).toBeNull()
    })
  })

  it('lists who can join a group and who can leave it, and says why a Keeper cannot join', async () => {
    await mountWithSpareKeepers(makeMockTransport([]))
    expect(moveOptions('builders')).toEqual([
      ['이 그룹에 넣기', [
        'acct · 설정 파일이 없어 그룹에 넣을 수 없음 [off]',
        'r-1 (지금 reviewers)',
        'r-2 (지금 reviewers)',
        'spare',
      ]],
      ['이 그룹에서 빼기', ['b-1', 'b-2']],
    ])
    // No group names a service, so the rack does not ask which Keepers hold one.
    expect(vi.mocked(useKeeperIdentityConnections)).toHaveBeenLastCalledWith(false)
  })

  it('says which members lack a service the group names, and offers the Keepers that hold it first', async () => {
    const on = (providerId: string): IdentityConnection => ({ providerId, providerLabel: providerId, state: { kind: 'on' } })
    const off = (providerId: string): IdentityConnection => ({ providerId, providerLabel: providerId, state: { kind: 'off' } })
    // `acct` is not in the read, so whether it holds the service is not known.
    const read: Observed<KeeperIdentityConnections> = {
      kind: 'value',
      stale: false,
      updatedAt: 0,
      data: {
        byKeeper: new Map([
          ['b-1', [on('cloudflare')]],
          ['b-2', [off('cloudflare')]],
          ['r-1', []],
          ['r-2', [on('cloudflare'), on('github')]],
          ['spare', [on('cloudflare')]],
        ]),
      },
    }
    const reading = vi.mocked(readKeeperIdentityConnections)
    const realRead = reading.getMockImplementation()
    reading.mockImplementation(() => read)
    try {
      await mountWithSpareKeepers(makeMockTransport([]), { buildersRequire: ['cloudflare'] })
      expect(vi.mocked(useKeeperIdentityConnections)).toHaveBeenLastCalledWith(true)

      const noteOf = (member: string) =>
        container.querySelector(`[data-testid="pb-member-qualification-builders:${member}"]`)
      expect(noteOf('b-1')).toBeNull()
      expect(noteOf('b-2')?.textContent).toBe('자격 모자람 · cloudflare(꺼짐)')
      // The note is read with the chip it belongs to.
      const chip = container.querySelector('[data-testid="pb-member-builders:b-2"]')!
      expect(chip.getAttribute('aria-describedby')).toBe(noteOf('b-2')?.id)
      expect(container.querySelector('[data-testid="pb-member-builders:b-1"]')?.hasAttribute('aria-describedby')).toBe(false)
      // A group that names nothing writes nothing beside its members.
      expect(container.querySelector('[data-testid^="pb-member-qualification-reviewers:"]')).toBeNull()

      // Holders first, then the one not read, then the one short of the service. Each can still be picked.
      expect(moveOptions('builders')).toEqual([
        ['이 그룹에 넣기', [
          'r-2 (지금 reviewers)',
          'spare',
          'acct · 설정 파일이 없어 그룹에 넣을 수 없음 [off]',
          'r-1 (지금 reviewers) · 자격 모자람 · cloudflare',
        ]],
        ['이 그룹에서 빼기', ['b-1', 'b-2']],
      ])
    } finally {
      if (realRead !== undefined) reading.mockImplementation(realRead)
    }
  })

  it('lists the Keepers a preset step can seat by the services its group asks for, without picking any', async () => {
    const on = (providerId: string): IdentityConnection => ({ providerId, providerLabel: providerId, state: { kind: 'on' } })
    const off = (providerId: string): IdentityConnection => ({ providerId, providerLabel: providerId, state: { kind: 'off' } })
    // `acct` is not in the read, so whether it holds the service is not known.
    const read: Observed<KeeperIdentityConnections> = {
      kind: 'value',
      stale: false,
      updatedAt: 0,
      data: {
        byKeeper: new Map([
          ['b-1', [on('cloudflare')]],
          ['b-2', [off('cloudflare')]],
          ['r-1', []],
          ['r-2', [on('cloudflare')]],
          ['spare', [on('cloudflare')]],
        ]),
      },
    }
    const reading = vi.mocked(readKeeperIdentityConnections)
    const realRead = reading.getMockImplementation()
    reading.mockImplementation(() => read)
    try {
      // The stored `app-builders` is used as it is, so its step asks for what the stored group names.
      await mountWithSpareKeepers(makeMockTransport([]), {
        moreGroups: [{
          id: 'app-builders',
          name: 'App Builders Live',
          description: '',
          instructions: '',
          goals: [],
          members: [],
          requiredIdentities: ['cloudflare'],
          outJacks: [],
          checks: [],
          checkRuns: null,
        }],
      })
      for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply']) {
        await act(async () => {
          fireEvent.click(container.querySelector<HTMLElement>(`[data-testid="${id}"]`)!)
        })
      }
      const seats = () => [...container.querySelectorAll<HTMLInputElement>('.pb-sheet-seats input[type="checkbox"]')]
      const prefix = 'pb-preset-seat-app-builders-'
      // Holders first and, among them, the Keeper in no group; then the short ones. `acct` has no profile, so
      // it cannot be seated and comes last.
      expect(seats().map((seat) => seat.dataset.testid!.slice(prefix.length)))
        .toEqual(['spare', 'b-1', 'r-2', 'b-2', 'r-1', 'acct'])
      expect(seats().every((seat) => !seat.checked)).toBe(true)
      const label = (name: string) =>
        container.querySelector(`[data-testid="${prefix}${name}"]`)!.closest('label')!.textContent
      expect(label('b-2')).toContain('자격 모자람 · cloudflare(꺼짐)')
      expect(label('b-2')).toContain('지금 · builders')
      expect(label('acct')).toContain('자격 읽지 못함')
      // A group that names nothing orders by who is free and writes no qualification note.
      await act(async () => {
        fireEvent.click(container.querySelector<HTMLElement>('[data-testid="pb-preset-step-code-review"]')!)
      })
      expect(seats().map((seat) => seat.dataset.testid!.slice('pb-preset-seat-code-review-'.length)))
        .toEqual(['spare', 'b-1', 'b-2', 'r-1', 'r-2', 'acct'])
      // Checking a Keeper leaves the rows where they are.
      await act(async () => {
        fireEvent.click(container.querySelector<HTMLElement>('[data-testid="pb-preset-seat-code-review-r-1"]')!)
      })
      expect(seats().map((seat) => seat.dataset.testid!.slice('pb-preset-seat-code-review-'.length)))
        .toEqual(['spare', 'b-1', 'b-2', 'r-1', 'r-2', 'acct'])
      expect(container.querySelector('.pb-sheet-seats')!.textContent).not.toContain('자격')
    } finally {
      if (realRead !== undefined) reading.mockImplementation(realRead)
    }
  })

  it('puts a Keeper in a group, moves one from another group, and takes one out', async () => {
    const assigned: Array<{ keeperName: string; groupId: string | null }> = []
    await mountWithSpareKeepers(makeMockTransport([], assigned))

    await chooseMove('builders', 'join:spare')
    await waitFor(() => {
      expect(memberNames('builders')).toEqual(['b-1', 'b-2', 'spare'])
    })
    // A Keeper is in one group: joining here leaves the other.
    await chooseMove('builders', 'join:r-1')
    await waitFor(() => {
      expect(memberNames('builders')).toEqual(['b-1', 'b-2', 'spare', 'r-1'])
    })
    expect(memberNames('reviewers')).toEqual(['r-2'])

    await chooseMove('builders', 'leave:b-1')
    await waitFor(() => {
      expect(memberNames('builders')).toEqual(['b-2', 'spare', 'r-1'])
    })
    expect(assigned).toEqual([
      { keeperName: 'spare', groupId: 'builders' },
      { keeperName: 'r-1', groupId: 'builders' },
      { keeperName: 'b-1', groupId: null },
    ])
    // The list is an action menu: it shows no choice as taken.
    expect(keeperMoves('builders')!.value).toBe('')
  })

  it('leaves the group as it is when the server refuses the move, and does not send a blocked one', async () => {
    const base = makeMockTransport([])
    const setKeeperGroup = vi.fn(async () =>
      ok({ kind: 'keeper_not_found' as const, reason: 'Keeper를 찾을 수 없습니다: spare' }))
    await mountWithSpareKeepers({ ...base, setKeeperGroup })

    await chooseMove('builders', 'join:spare')
    await waitFor(() => {
      expect(container.querySelector('[data-testid="patchbay-error"]')?.textContent).toContain('spare')
    })
    expect(memberNames('builders')).toEqual(['b-1', 'b-2'])

    await chooseMove('builders', 'join:acct')
    expect(setKeeperGroup).toHaveBeenCalledTimes(1)
  })

  it('offers the member list to admins only, and not on a preset preview', async () => {
    await mountWithSpareKeepers(makeMockTransport([]), { isAdmin: false })
    expect(keeperMoves('builders')).toBeNull()

    await act(async () => {
      render(null, { container })
    })
    // `app-builders` is stored, and the preset below previews a group with the same id.
    await mountWithSpareKeepers(makeMockTransport([]), {
      moreGroups: [{
        id: 'app-builders',
        name: 'App Builders Live',
        description: '',
        instructions: '',
        goals: [],
        members: [],
        requiredIdentities: [],
        outJacks: [],
        checks: [],
        checkRuns: null,
      }],
    })
    // No cable reaches app-builders: its card is drawn because the rack is in 편집.
    expect(keeperMoves('builders')).not.toBeNull()
    expect(keeperMoves('app-builders')).not.toBeNull()
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-it-studio"]') as HTMLButtonElement)
    })
    // The preview is a sandbox: even the card of the stored group takes no members there.
    expect(container.querySelector('[data-testid="pb-mod-group-app-builders"]')).not.toBeNull()
    expect(container.querySelector('[data-testid^="pb-group-keepers-"]')).toBeNull()

    // The role sheet of the preset does not let a Keeper without a profile be picked either.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-apply"]') as HTMLButtonElement)
    })
    const blockedPick = container.querySelector<HTMLInputElement>('[data-testid="pb-preset-seat-app-builders-acct"]')
    const openPick = container.querySelector<HTMLInputElement>('[data-testid="pb-preset-seat-app-builders-spare"]')
    expect(blockedPick?.disabled).toBe(true)
    expect(blockedPick?.closest('label')?.textContent).toContain('설정 파일이 없어')
    expect(openPick?.disabled).toBe(false)
  })

  /* ── The rack as signal stages ──────────────────────────────────── */

  it('shows the patch on its stages in the 신호 단 view, lays an edit out again, and returns to the shelf', async () => {
    const base = blankRackSnapshot()
    const snapshot: PatchbaySnapshot = {
      ...base,
      patches: [{
        ...base.patches[0]!,
        cables: [{ id: 'c1', fromJack: OUT_JACK, toJack: IN_JACK, wake: 'NOW', whenFilter: 'any', excludeActor: true, gate: null }],
        layout: {
          bays: [
            { index: 0, bayId: 'stage-1', title: '1단', pinned: false, modules: [{ address: 'domain:tasks', kind: 'TASKS', slotIndex: 0 }] },
            { index: 1, bayId: 'stage-2', title: '2단', pinned: false, modules: [{ address: 'group:builders', kind: 'GROUP', slotIndex: 0 }] },
          ],
          cables: [{ cableId: 'c1', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 }],
        },
      }],
    }
    const asked: Array<{ id: string; toml: string }> = []
    const transport: PatchbayTransport = {
      ...makeMockTransport([]),
      viewDraft: vi.fn(async (id: string, toml: string) => {
        asked.push({ id, toml })
        return ok({
          kind: 'viewed' as const,
          patch: { ...snapshot.patches[0]!, cables: [], layout: { bays: [], cables: [] } },
        })
      }),
    }
    await mountRack(snapshot, { transport })
    await startEditing(container)
    const onRack = (testId: string) => container.querySelector(`[data-testid="${testId}"]`)

    expect(onRack('patchbay-chassis')).not.toBeNull()
    expect(onRack('pb-stage')).toBeNull()
    expect(onRack('pb-view-shelf')?.getAttribute('aria-pressed')).toBe('true')

    await act(async () => {
      fireEvent.click(onRack('pb-view-stage')!)
    })
    expect(onRack('pb-view-stage')?.getAttribute('aria-pressed')).toBe('true')
    expect(onRack('patchbay-chassis')).toBeNull()
    expect(onRack('pb-stage-card-domain:tasks')).not.toBeNull()
    expect(onRack('pb-stage-card-group:builders')).not.toBeNull()
    // The stored patch came with its layout: the server is not asked again.
    expect(asked).toEqual([])

    // A cable picked on the stages opens the same settings as on the shelf,
    // and taking it out there sends the edited document to be laid out.
    await act(async () => {
      fireEvent.click(onRack('pb-stage-wire-c1')!)
    })
    expect(onRack('patchbay-cable-strip')).not.toBeNull()
    await act(async () => {
      fireEvent.click(onRack('pb-cable-unplug')!)
    })
    await waitFor(() => {
      expect(asked).toHaveLength(1)
    })
    expect(asked[0]!.id).toBe('blank-rack')
    expect(asked[0]!.toml).not.toContain(OUT_JACK)
    await waitFor(() => {
      expect(onRack('pb-stage-empty')).not.toBeNull()
    })
    expect(onRack('pb-stage-card-domain:tasks')).toBeNull()

    await act(async () => {
      fireEvent.click(onRack('pb-view-shelf')!)
    })
    expect(onRack('patchbay-chassis')).not.toBeNull()
    expect(onRack('pb-stage')).toBeNull()
  })

  it('draws the patch as a flowchart in the 그림 view, and leaves the shelf for it', async () => {
    const base = blankRackSnapshot()
    const snapshot: PatchbaySnapshot = {
      ...base,
      patches: [{
        ...base.patches[0]!,
        cables: [{ id: 'c1', fromJack: OUT_JACK, toJack: IN_JACK, wake: 'NOW', whenFilter: 'any', excludeActor: true, gate: null }],
        layout: {
          bays: [
            { index: 0, bayId: 'stage-1', title: '1단', pinned: false, modules: [{ address: 'domain:tasks', kind: 'TASKS', slotIndex: 0 }] },
            { index: 1, bayId: 'stage-2', title: '2단', pinned: false, modules: [{ address: 'group:builders', kind: 'GROUP', slotIndex: 0 }] },
          ],
          cables: [{ cableId: 'c1', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 }],
        },
      }],
    }
    await mountRack(snapshot)
    await startEditing(container)
    const onRack = (testId: string) => container.querySelector(`[data-testid="${testId}"]`)

    await act(async () => {
      fireEvent.click(onRack('pb-view-diagram')!)
    })
    expect(onRack('pb-view-diagram')?.getAttribute('aria-pressed')).toBe('true')
    expect(onRack('patchbay-chassis')).toBeNull()
    expect(onRack('pb-stage')).toBeNull()
    await waitFor(() => expect(container.querySelector('[data-testid="pb-diagram"] [data-testid="pele-canvas"] img')).not.toBeNull(), { timeout: 20_000 })
    const source = container.querySelector('[data-testid="pb-diagram"] .pc-src')?.textContent ?? ''
    expect(source.split('\n').filter((line) => line.includes('@--'))).toHaveLength(1)

    await act(async () => {
      fireEvent.click(onRack('pb-view-shelf')!)
    })
    expect(onRack('patchbay-chassis')).not.toBeNull()
    expect(onRack('pb-diagram')).toBeNull()
  })

  it('folds the template picture in the preset sheet and draws it from the server layout only when opened', async () => {
    const starter = shippedPresetTemplates.find((t) => t.templateId === 'preset-starter-handoff')!
    expect(starter.patch.cables.map((c) => c.id)).toEqual(['submit-to-review', 'reject-to-builder'])
    const laidOut: PatchbayTemplate = {
      ...starter,
      patch: {
        ...starter.patch,
        layout: {
          bays: [
            { index: 0, bayId: 'auto-0', title: '1단', pinned: false, modules: [{ address: 'group:builders', kind: 'GROUP', slotIndex: 0 }] },
            { index: 1, bayId: 'auto-1', title: '2단', pinned: false, modules: [{ address: 'group:reviewers', kind: 'GROUP', slotIndex: 0 }] },
          ],
          cables: [
            { cableId: 'submit-to-review', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 },
            { cableId: 'reject-to-builder', geometry: 'INTRA_BAY', fromBay: 0, fromSlot: 0, toBay: 0, toSlot: 0 },
          ],
        },
      },
    }
    // A workspace without the template's groups: applying the preset would make them.
    await mountRack({
      ...blankRackSnapshot(),
      groups: [],
      templates: shippedPresetTemplates.map((t) => (t.templateId === starter.templateId ? laidOut : t)),
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-starter-handoff"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-apply"]') as HTMLButtonElement)
    })
    const fold = container.querySelector<HTMLDetailsElement>('[data-testid="pb-preset-sheet"] [data-testid="pb-preset-diagram"]')!
    expect(fold).not.toBeNull()
    expect(fold.querySelector('[data-testid="pele-canvas"]')).toBeNull()
    await act(async () => {
      fold.open = true
      fireEvent(fold, new Event('toggle'))
    })
    await waitFor(() => expect(fold.querySelector('[data-testid="pele-canvas"] img')).not.toBeNull(), { timeout: 20_000 })
    // The groups are not in the workspace yet, so their names come from the template.
    const source = fold.querySelector('.pc-src')?.textContent ?? ''
    for (const group of starter.groups) expect(source).toContain(group.name)
    expect(starter.groups.map((g) => g.name)).toEqual(['구현 그룹', '리뷰 그룹'])
  })

  it('draws in the preset sheet the edited preview that 적용 would save, laid out by the server', async () => {
    const starter = shippedPresetTemplates.find((t) => t.templateId === 'preset-starter-handoff')!
    const bays = [
      { index: 0, bayId: 'auto-0', title: '1단', pinned: false, modules: [{ address: 'group:builders', kind: 'GROUP' as const, slotIndex: 0 }] },
      { index: 1, bayId: 'auto-1', title: '2단', pinned: false, modules: [{ address: 'group:reviewers', kind: 'GROUP' as const, slotIndex: 0 }] },
    ]
    const forward = { cableId: 'submit-to-review', geometry: 'FORWARD' as const, fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 }
    const laidOut: PatchbayTemplate = {
      ...starter,
      patch: {
        ...starter.patch,
        layout: {
          bays,
          cables: [forward, { cableId: 'reject-to-builder', geometry: 'INTRA_BAY', fromBay: 0, fromSlot: 0, toBay: 0, toSlot: 0 }],
        },
      },
    }
    const asked: string[] = []
    const transport: PatchbayTransport = {
      ...makeMockTransport([]),
      viewDraft: vi.fn(async (_id: string, toml: string) => {
        asked.push(toml)
        const kept = laidOut.patch.cables.filter((c) => c.id === 'submit-to-review')
        return ok({ kind: 'viewed' as const, patch: { ...laidOut.patch, cables: kept, layout: { bays, cables: [forward] } } })
      }),
    }
    await mountRack({
      ...blankRackSnapshot(),
      groups: [],
      templates: shippedPresetTemplates.map((t) => (t.templateId === starter.templateId ? laidOut : t)),
    }, { transport })
    const click = async (selector: string) => {
      const el = container.querySelector(selector)
      expect(el).not.toBeNull()
      await act(async () => { fireEvent.click(el!) })
    }
    await click('[data-testid="pb-preset-menu-btn"]')
    await click('[data-testid="pb-preset-preset-starter-handoff"]')
    // The preview is edited before it is applied: the rejection cable comes out.
    await click('[data-testid="patchbay-cable-reject-to-builder"] .pb-cable-hit')
    await click('[data-testid="pb-cable-unplug"]')
    await click('[data-testid="pb-preset-apply"]')
    const fold = container.querySelector<HTMLDetailsElement>('[data-testid="pb-preset-diagram"]')!
    expect(asked).toEqual([])
    await act(async () => {
      fold.open = true
      fireEvent(fold, new Event('toggle'))
    })
    await waitFor(() => expect(fold.querySelector('[data-testid="pele-canvas"] img')).not.toBeNull(), { timeout: 20_000 })
    expect(asked).toHaveLength(1)
    expect(asked[0]).not.toContain('reject-to-builder')
    const source = fold.querySelector('.pc-src')?.textContent ?? ''
    expect(source.split('\n').filter((line) => line.includes('@--'))).toHaveLength(1)
  })

  it('takes the patch after a cable drawn on the stages as the edited patch, without laying it out twice', async () => {
    const base = blankRackSnapshot()
    const stages = (cabled: boolean) => ({
      bays: [
        { index: 0, bayId: 'stage-1', title: '1단', pinned: false, modules: [{ address: 'domain:tasks', kind: 'TASKS' as const, slotIndex: 0 }] },
        { index: 1, bayId: 'stage-2', title: '2단', pinned: false, modules: [{ address: 'group:builders', kind: 'GROUP' as const, slotIndex: 0 }] },
      ],
      cables: cabled ? [{ cableId: 'c1', geometry: 'FORWARD' as const, fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 }] : [],
    })
    const stored: PatchbayPatch = { ...base.patches[0]!, mounted: ['domain:tasks', 'group:builders'], layout: stages(false) }
    const afterDrop: PatchbayPatch = {
      ...stored,
      cables: [{ id: 'c1', fromJack: OUT_JACK, toJack: IN_JACK, wake: 'NOW', whenFilter: 'any', excludeActor: true, gate: null }],
      layout: stages(true),
    }
    const laidOutAgain: Array<{ id: string }> = []
    const drops: Array<{ subject: unknown; target: unknown }> = []
    const savedCalls: Array<{ id: string; toml: string }> = []
    const transport: PatchbayTransport = {
      ...makeMockTransport(savedCalls),
      viewDraft: vi.fn(async (id: string) => {
        laidOutAgain.push({ id })
        return ok({ kind: 'viewed' as const, patch: afterDrop })
      }),
      dockTargets: vi.fn(async () => ok({ kind: 'checked' as const, checks: [{ takes: false as const, code: 'OUTPUT_ONLY_TARGET' as const, detail: '내보내기만 합니다' }, { takes: true as const }] })),
      dock: vi.fn(async (_draft, subject, target) => {
        drops.push({ subject, target })
        return ok({ kind: 'docked' as const, patch: afterDrop, focusModule: 'group:builders' })
      }),
    }
    await mountRack({ ...base, patches: [stored] }, { transport })
    const onRack = (testId: string) => container.querySelector(`[data-testid="${testId}"]`)
    const press = async (testId: string) => {
      await act(async () => {
        fireEvent.click(onRack(testId)!)
      })
    }

    await press('pb-view-stage')
    expect(onRack('pb-stage-wire-c1')).toBeNull()
    await press('pb-stage-link-domain:tasks')
    await waitFor(() => {
      expect(onRack('pb-stage-drop-group:builders')).not.toBeNull()
    })
    await press('pb-stage-drop-group:builders')
    await waitFor(() => {
      expect(onRack('pb-stage-wire-c1')).not.toBeNull()
    })
    expect(drops).toEqual([
      { subject: { kind: 'cable_from_card', address: 'domain:tasks' }, target: { kind: 'in_card', address: 'group:builders' } },
    ])
    // The server sent the layout with the patch after the drop: it is not asked for again.
    expect(laidOutAgain).toEqual([])
    // The drop is an unsaved edit of the patch on the rack.
    expect((onRack('patchbay-save-btn') as HTMLButtonElement).disabled).toBe(false)
    await press('patchbay-save-btn')
    await waitFor(() => {
      expect(savedCalls).toHaveLength(1)
    })
    expect(savedCalls[0]!.toml).toContain(`from = "${OUT_JACK}"`)
  })

  it('puts a Keeper the rack knows in a template\'s seat from the stages, as an unsaved edit', async () => {
    const base = blankRackSnapshot()
    const stages = (keeper: string) => ({
      bays: [
        { index: 0, bayId: 'stage-1', title: '1단', pinned: false, modules: [{ address: 'domain:tasks', kind: 'TASKS' as const, slotIndex: 0 }] },
        { index: 1, bayId: 'stage-2', title: '2단', pinned: false, modules: [{ address: `keeper:${keeper}`, kind: 'KEEPER' as const, slotIndex: 0 }] },
      ],
      cables: [{ cableId: 'c1', geometry: 'FORWARD' as const, fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 }],
    })
    const seated = (keeper: string): PatchbayPatch => ({
      ...base.patches[0]!,
      cables: [{ id: 'c1', fromJack: OUT_JACK, toJack: `keeper:${keeper}.in.inbox`, wake: 'NOW', whenFilter: 'any', excludeActor: true, gate: null }],
      layout: stages(keeper),
    })
    const reseats: Array<{ id: string; seat: string; occupant: string }> = []
    const savedCalls: Array<{ id: string; toml: string }> = []
    const transport: PatchbayTransport = {
      ...makeMockTransport(savedCalls),
      dockTargets: vi.fn(async () => ok({ kind: 'checked' as const, checks: [] })),
      dock: vi.fn(async () => ok({ kind: 'refused' as const, code: 'INVALID_PAIR' as const, detail: 'not asked here' })),
      reseat: vi.fn(async (draft, seat, occupant) => {
        reseats.push({ id: draft.id, seat, occupant })
        return ok({ kind: 'viewed' as const, patch: seated('alice') })
      }),
    }
    await mountRack({ ...base, patches: [seated('coordinator')], configuredKeeperNames: ['alice', 'b-1'] }, { transport })
    await startEditing(container)
    const onRack = (testId: string) => container.querySelector<HTMLElement>(`[data-testid="${testId}"]`)
    const press = async (testId: string) => {
      await act(async () => {
        fireEvent.click(onRack(testId)!)
      })
    }

    await press('pb-view-stage')
    // No Keeper is called coordinator: the card is a seat to fill.
    expect(onRack('pb-stage-seat-keeper:coordinator')?.textContent?.trim()).toBe('빈 자리')
    await press('pb-stage-reseat-btn-keeper:coordinator')
    const options = [...onRack('pb-stage-reseat-select-keeper:coordinator')!.querySelectorAll('option')].map((o) => o.value)
    // The Keepers the server has a profile for, and the groups.
    expect(options).toEqual(['', 'keeper:alice', 'keeper:b-1', 'group:builders', 'group:reviewers'])
    // A group is listed under the name its card carries.
    const labels = [...onRack('pb-stage-reseat-select-keeper:coordinator')!.querySelectorAll('optgroup[label="그룹"] option')].map((o) => o.textContent)
    expect(labels).toEqual(base.groups.map((g) => g.name))

    const toastMark = Math.max(0, ...shellToasts.peek().map((t) => t.id))
    await act(async () => {
      fireEvent.change(onRack('pb-stage-reseat-select-keeper:coordinator')!, { target: { value: 'keeper:alice' } })
    })
    await press('pb-stage-reseat-submit-keeper:coordinator')
    await waitFor(() => {
      expect(onRack('pb-stage-card-keeper:alice')).not.toBeNull()
    })
    expect(reseats).toEqual([{ id: 'blank-rack', seat: 'keeper:coordinator', occupant: 'keeper:alice' }])
    expect(onRack('pb-stage-card-keeper:coordinator')).toBeNull()
    expect(onRack('pb-stage-seat-keeper:alice')).toBeNull()
    expect(shellToasts.peek().filter((t) => t.id > toastMark).map((t) => t.message)).toEqual([
      '자리를 바꿨습니다: coordinator → alice. 저장 버튼으로 반영할 수 있습니다.',
    ])

    // The change is an unsaved edit of the patch on the rack.
    await press('patchbay-save-btn')
    await waitFor(() => {
      expect(savedCalls).toHaveLength(1)
    })
    expect(savedCalls[0]!.toml).toContain('to = "keeper:alice.in.inbox"')
  })

  it('calls no card an empty seat while the snapshot does not say which Keepers there are', async () => {
    const base = blankRackSnapshot()
    const patch: PatchbayPatch = {
      ...base.patches[0]!,
      cables: [{ id: 'c1', fromJack: OUT_JACK, toJack: 'keeper:coordinator.in.inbox', wake: 'NOW', whenFilter: 'any', excludeActor: true, gate: null }],
      layout: {
        bays: [
          { index: 0, bayId: 'stage-1', title: '1단', pinned: false, modules: [{ address: 'domain:tasks', kind: 'TASKS', slotIndex: 0 }] },
          { index: 1, bayId: 'stage-2', title: '2단', pinned: false, modules: [{ address: 'keeper:coordinator', kind: 'KEEPER', slotIndex: 0 }] },
        ],
        cables: [{ cableId: 'c1', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 }],
      },
    }
    const { configuredKeeperNames: _unsaid, ...silent } = base
    const transport: PatchbayTransport = {
      ...makeMockTransport([]),
      dockTargets: vi.fn(async () => ok({ kind: 'checked' as const, checks: [] })),
      dock: vi.fn(async () => ok({ kind: 'refused' as const, code: 'INVALID_PAIR' as const, detail: 'not asked here' })),
      reseat: vi.fn(async () => ok({ kind: 'validation_failure' as const, reason: 'not asked here' })),
    }
    await mountRack({ ...silent, patches: [patch] }, { transport })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-view-stage"]')!)
    })
    expect(container.querySelector('[data-testid="pb-stage-card-keeper:coordinator"]')).not.toBeNull()
    expect(container.querySelector('[data-testid^="pb-stage-seat-"]')).toBeNull()
    expect(container.querySelector('[data-testid^="pb-stage-reseat-btn-"]')).toBeNull()
  })

  it('tells two groups of one name apart by their ids when a seat is filled', async () => {
    const base = blankRackSnapshot()
    const twin = { ...base.groups[0]!, id: 'builders-2', members: [] }
    const patch: PatchbayPatch = {
      ...base.patches[0]!,
      cables: [{ id: 'c1', fromJack: OUT_JACK, toJack: 'keeper:coordinator.in.inbox', wake: 'NOW', whenFilter: 'any', excludeActor: true, gate: null }],
      layout: {
        bays: [
          { index: 0, bayId: 'stage-1', title: '1단', pinned: false, modules: [{ address: 'domain:tasks', kind: 'TASKS', slotIndex: 0 }] },
          { index: 1, bayId: 'stage-2', title: '2단', pinned: false, modules: [{ address: 'keeper:coordinator', kind: 'KEEPER', slotIndex: 0 }] },
        ],
        cables: [{ cableId: 'c1', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 }],
      },
    }
    const transport: PatchbayTransport = {
      ...makeMockTransport([]),
      dockTargets: vi.fn(async () => ok({ kind: 'checked' as const, checks: [] })),
      dock: vi.fn(async () => ok({ kind: 'refused' as const, code: 'INVALID_PAIR' as const, detail: 'not asked here' })),
      reseat: vi.fn(async () => ok({ kind: 'validation_failure' as const, reason: 'not asked here' })),
    }
    await mountRack({ ...base, groups: [base.groups[0]!, twin], patches: [patch], configuredKeeperNames: [] }, { transport })
    await startEditing(container)
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-view-stage"]')!)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-stage-reseat-btn-keeper:coordinator"]')!)
    })
    const name = base.groups[0]!.name
    expect([...container.querySelectorAll('[data-testid="pb-stage-reseat-select-keeper:coordinator"] optgroup option')].map((o) => o.textContent)).toEqual([
      `${name} (${base.groups[0]!.id})`,
      `${name} (builders-2)`,
    ])
  })

  it('keeps one Keeper\'s status card open across the shelf and the stages', async () => {
    const base = makeFixtureSnapshot()
    const snapshot: PatchbaySnapshot = {
      ...base,
      patches: [{
        ...base.patches[0]!,
        id: 'crew',
        cables: [
          { id: 'c1', fromJack: OUT_JACK, toJack: IN_JACK, wake: 'NOW', whenFilter: 'any', excludeActor: true, gate: null },
          { id: 'c2', fromJack: OUT_JACK, toJack: 'keeper:b-2.in.inbox', wake: 'NOW', whenFilter: 'any', excludeActor: true, gate: null },
        ],
        layout: {
          bays: [
            { index: 0, bayId: 'stage-1', title: '1단', pinned: false, modules: [{ address: 'domain:tasks', kind: 'TASKS', slotIndex: 0 }] },
            {
              index: 1,
              bayId: 'stage-2',
              title: '2단',
              pinned: false,
              modules: [
                { address: 'group:builders', kind: 'GROUP', slotIndex: 0 },
                { address: 'keeper:b-2', kind: 'KEEPER', slotIndex: 1 },
              ],
            },
          ],
          cables: [
            { cableId: 'c1', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 },
            { cableId: 'c2', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 1 },
          ],
        },
      }],
    }
    await mountRack(snapshot)
    const onRack = (testId: string) => container.querySelector(`[data-testid="${testId}"]`)
    const press = async (testId: string) => {
      await act(async () => {
        fireEvent.click(onRack(testId)!)
      })
    }

    await press('pb-view-stage')
    expect(onRack('pb-stage-member-builders:b-1')).not.toBeNull()
    // A member with a card of its own on the stages is known by that card's address.
    expect(onRack('pb-stage-keeper-keeper:b-2')?.getAttribute('aria-expanded')).toBe('false')
    await press('pb-stage-member-builders:b-1')
    expect(onRack('pb-keeper-card-b-1')).not.toBeNull()
    expect(onRack('pb-stage-member-builders:b-1')?.getAttribute('aria-expanded')).toBe('true')
    // The cables it lists are the ones the shelf's card lists: those that end at the group.
    expect(onRack('pb-keeper-card-b-1')?.textContent).toContain('구성원 1명')

    // The shelf shows the same card open, and closing it there closes it on the stages.
    await press('pb-view-shelf')
    expect(onRack('pb-member-builders:b-1')?.getAttribute('aria-expanded')).toBe('true')
    expect(onRack('pb-keeper-card-b-1')).not.toBeNull()
    await press('pb-member-builders:b-1')
    await press('pb-view-stage')
    expect(onRack('pb-keeper-card-b-1')).toBeNull()

    // Pressing the member again on the stages closes its card.
    await press('pb-stage-member-builders:b-1')
    expect(onRack('pb-keeper-card-b-1')).not.toBeNull()
    await press('pb-stage-member-builders:b-1')
    expect(onRack('pb-keeper-card-b-1')).toBeNull()

    // The same Keeper has a group button and a title, but just one panel.
    for (const id of ['pb-stage-member-builders:b-2', 'pb-stage-keeper-keeper:b-2']) {
      const opener = onRack(id) as HTMLButtonElement
      await act(async () => { opener.focus() })
      expect(fireEvent.keyDown(opener, { key: 'Enter', repeat: true })).toBe(false)
      expect(fireEvent.keyDown(opener, { key: 'Enter', repeat: true, isComposing: true })).toBe(true)
      await press(id)
      const panel = onRack('pb-keeper-card-b-2') as HTMLElement
      expect(document.getElementById(opener.getAttribute('aria-controls')!)).toBe(panel)
      const close = within(panel).getByRole('button', { name: 'b-2 상태 닫기' })
      expect(fireEvent.keyDown(close, { key: 'Enter', repeat: true })).toBe(false)
      await act(async () => {
        close.focus()
        fireEvent.keyDown(close, { key: 'Escape' })
      })
      expect(onRack('pb-keeper-card-b-2')).toBeNull()
      expect(document.activeElement).toBe(opener)
    }
  })

  it('seats a Keeper in no group on the stages with its own card, which lists the cables that end at it', async () => {
    const base = makeFixtureSnapshot()
    const snapshot: PatchbaySnapshot = {
      ...base,
      patches: [{
        ...base.patches[0]!,
        id: 'solo-crew',
        cables: [
          { id: 'to-solo', fromJack: OUT_JACK, toJack: 'keeper:solo.in.inbox', wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null },
        ],
        layout: {
          bays: [
            { index: 0, bayId: 'stage-1', title: '1단', pinned: false, modules: [{ address: 'domain:tasks', kind: 'TASKS', slotIndex: 0 }] },
            { index: 1, bayId: 'stage-2', title: '2단', pinned: false, modules: [{ address: 'keeper:solo', kind: 'KEEPER', slotIndex: 0 }] },
          ],
          cables: [{ cableId: 'to-solo', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 }],
        },
      }],
    }
    await mountRack(snapshot)
    const onRack = (testId: string) => container.querySelector(`[data-testid="${testId}"]`)
    await act(async () => {
      fireEvent.click(onRack('pb-view-stage')!)
    })
    const title = onRack('pb-stage-keeper-keeper:solo')
    expect(title?.getAttribute('aria-label')).toContain('solo')
    await act(async () => {
      fireEvent.click(title!)
    })
    const card = onRack('pb-keeper-card-solo')?.textContent ?? ''
    expect(card).toContain(KEEPER_CARD_TEXT.inboundKeeper)
    expect(card).toContain(wakeModeText('NOW'))
  })

  /* ── Templates the server ships ─────────────────────────────────── */

  const makeAndReview = (): PatchbayTemplate => {
    const patch: PatchbayPatch = {
      id: 'make-and-review',
      name: '만들고 검수하기',
      description: 'coordinator 는 조정자 Keeper 자리, workers 는 일꾼 그룹 자리예요.',
      enabled: false,
      operatorAuthority: false,
      archetype: 'pipeline',
      cover: null,
      toml: '# the server\'s own text\n[patch]\n',
      walks: [],
      utilities: [],
      cables: [{
        id: 'approved-to-coordinator',
        fromJack: 'group:workers.out.verdict_approved',
        toJack: 'keeper:coordinator.in.inbox',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
      }],
      layout: { bays: [], cables: [] },
    }
    return { templateId: 'make-and-review', patch, groups: [], card: null }
  }
  const openPresetMenu = async () => {
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    })
  }
  const templateItem = (id: string) =>
    container.querySelector<HTMLButtonElement>(`[data-testid="pb-template-${id}"]`)
  const selectedPatch = () =>
    (container.querySelector('[data-testid="patchbay-patch-select"]') as HTMLSelectElement).value

  it('opens a template under its own id when the id is free, and under the next one when it is taken', () => {
    const template = makeAndReview()
    const first = patchFromTemplate(template, ['other'])
    expect(first.id).toBe('make-and-review')
    expect(first.enabled).toBe(false)
    expect(first.layout).toBeUndefined()
    // The text is this screen's rendering of the opened patch, not the template file's.
    expect(first.toml).toBe(renderPatchToml(first))
    expect(first.toml).toContain('from = "group:workers.out.verdict_approved"')
    expect(first.toml).not.toContain('the server')
    expect(patchFromTemplate(template, ['make-and-review']).id).toBe('make-and-review-1')
    expect(patchFromTemplate(template, ['make-and-review', 'make-and-review-1']).id).toBe('make-and-review-2')
    const fullLength = 'a'.repeat(64)
    const copied = patchFromTemplate({ ...template, templateId: fullLength }, [fullLength])
    expect(validatePatchSlug(copied.id)).toBe(true)
    expect(copied.id).not.toBe(fullLength)
    // A template file that is switched on still opens off: its modules are role seats.
    const on = patchFromTemplate({ ...template, patch: { ...template.patch, enabled: true } }, [])
    expect(on.enabled).toBe(false)
    expect(on.toml).toContain('enabled = false')
  })

  it('edits the seat wiring of a template and saves its panel, judges and external result together', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    const snapshot = blankRackSnapshot()
    const ordinary = makeAndReview().patch
    const fields = { branches: [], gate: null, fusionPreset: 'workshop' }
    const modelSeat = { order: null, instructions: 'Review the request.', webTools: false, maxOutputTokens: null, timeoutS: null }
    const utilities: PatchbayUtility[] = [
      { ...fields, kind: 'FUSION_INPUT', id: 'input' },
      { ...fields, kind: 'FUSION_PANEL', id: 'panel-1', fusionMember: 'review-one', modelSeat },
      { ...fields, kind: 'FUSION_PANEL', id: 'panel-2', fusionMember: 'review-two',
        modelSeat: { ...modelSeat, order: 'second', maxOutputTokens: 512, timeoutS: 2.5 } },
      { ...fields, kind: 'FUSION_JUDGE', id: 'judge-1', fusionMember: 'left',
        modelSeat: { ...modelSeat, order: 'careful', webTools: true, instructions: 'Check the sources.' } },
      { ...fields, kind: 'FUSION_FINAL', id: 'final-judge',
        modelSeat: { ...modelSeat, instructions: 'Report disagreements.', minAnswered: 2 } },
      { ...fields, kind: 'FUSION_OUTPUT', id: 'output' },
    ]
    const edge = (id: string, fromJack: string, toJack: string): PatchbayCable =>
      ({ ...ordinary.cables[0]!, id, fromJack, toJack, excludeActor: false })
    const wire = (id: string, a: string, b: string) => edge(id, `utility:${a}.out.fire`, `utility:${b}.in.trigger`)
    const patch = { ...ordinary, id: 'fusion-workshop', name: 'Fusion · workshop', operatorAuthority: true, utilities,
      mounted: ['fusion:workshop'], cables: [
        edge('question-posted', 'board:fusion-workshop.out.post_published', 'fusion:workshop.in.deliberate'),
        edge('answer-settled', 'fusion:workshop.out.settled', 'keeper:asker.in.inbox'),
        edge('answer-degraded', 'fusion:workshop.out.degraded', 'keeper:asker.in.inbox'),
        wire('input-a', 'input', 'panel-1'), wire('input-b', 'input', 'panel-2'),
        wire('a-first', 'panel-1', 'judge-1'), wire('b-first', 'panel-2', 'judge-1'),
        wire('first-final', 'judge-1', 'final-judge'), wire('final-output', 'final-judge', 'output'),
      ],
    }
    const connectedWithout = (removed: string) => panelAnswerCapacity(
      'workshop', utilities, patch.cables.filter(({ id }) => id !== removed),
    )
    expect(connectedWithout('input-b')).toEqual({ total: 2, connected: 1 })
    expect(connectedWithout('first-final')).toEqual({ total: 2, connected: 0 })
    expect(connectedWithout('final-output')).toEqual({ total: 2, connected: 0 })
    expect(panelAnswerCapacity('workshop', utilities, [
      ...patch.cables, wire('a-direct', 'panel-1', 'final-judge'),
    ])).toEqual({ total: 2, connected: 2 })
    await mountRack({ ...snapshot, templates: [{ templateId: patch.id, patch, groups: [], card: null }] }, { savedCalls })
    const click = async (selector: string) => {
      const el = container.querySelector(selector)
      expect(el).not.toBeNull()
      await act(async () => { fireEvent.click(el!) })
    }
    const jack = (address: string) => click(`[data-testid="pb-jack-${address}"]`)
    await openPresetMenu()
    await click('[data-testid="pb-template-fusion-workshop"]')
    const minimum = () => within(container).getByLabelText('심의에 필요한 답')
    expect(minimum().getAttribute('aria-invalid')).toBe('false')
    const fusionHit = '[data-testid="patchbay-cable-question-posted"] .pb-cable-hit'
    await click(fusionHit)
    expect(container.querySelector('.pb-cable--selected .pb-cable-label')?.textContent).toBe('심의 요청')
    expect(container.querySelector(fusionHit)?.getAttribute('aria-label')).not.toContain('즉시 깨움')
    expect(container.querySelector('[data-testid="pb-wake-NOW"]')).toBeNull()
    await click('[data-testid="patchbay-cable-b-first"] .pb-cable-hit')
    expect(container.querySelector('[data-testid="pb-wake-AT_TICK"]')).toBeNull()
    await click('[data-testid="pb-cable-unplug"]')
    expect(minimum()).toHaveProperty('value', '2')
    expect(minimum().getAttribute('aria-invalid')).toBe('true')
    const warningId = minimum().getAttribute('aria-describedby')
    if (!warningId) throw new Error('The required count needs an explanation')
    expect(document.getElementById(warningId)?.getAttribute('role')).toBe('status')
    await act(async () => { fireEvent.change(minimum(), { target: { value: '1' } }) })
    expect(minimum().getAttribute('aria-invalid')).toBe('false')
    await act(async () => { fireEvent.change(minimum(), { target: { value: '2' } }) })
    expect(minimum().getAttribute('aria-invalid')).toBe('true')
    await jack('utility:panel-2.out.fire')
    await jack('utility:final-judge.in.trigger')
    expect(minimum().getAttribute('aria-invalid')).toBe('false')
    expect(minimum().hasAttribute('aria-describedby')).toBe(false)
    expect(document.getElementById(warningId)).toBeNull()
    await jack('fusion:workshop.out.settled')
    await jack('addon:run1/wkbl.in.act:publish_card')
    await click('[data-testid="patchbay-save-btn"]')
    await waitFor(() => expect(savedCalls).toHaveLength(1))
    const { utilities: seats, cables } = parseToml(savedCalls[0]!.toml)
    expect(seats).toContainEqual({ id: 'panel-1', kind: 'fusion_panel', preset: 'workshop', seat: 'review-one',
      instructions: 'Review the request.', web_tools: false })
    expect(seats).toContainEqual({ id: 'panel-2', kind: 'fusion_panel', preset: 'workshop', seat: 'review-two',
      order: 'second', instructions: 'Review the request.', web_tools: false, max_output_tokens: 512, timeout_s: 2.5 })
    expect(seats).toContainEqual({ id: 'judge-1', kind: 'fusion_judge', preset: 'workshop', seat: 'left',
      order: 'careful', instructions: 'Check the sources.', web_tools: true })
    expect(seats).toContainEqual({ id: 'final-judge', kind: 'fusion_final', preset: 'workshop',
      instructions: 'Report disagreements.', web_tools: false, min_answered: 2 })
    expect(cables).toContainEqual(expect.objectContaining({ from: 'utility:panel-2.out.fire', to: 'utility:final-judge.in.trigger' }))
    expect(cables).not.toContainEqual(expect.objectContaining({ from: 'utility:panel-2.out.fire', to: 'utility:judge-1.in.trigger' }))
    expect(cables).toContainEqual(expect.objectContaining({ from: 'fusion:workshop.out.settled', to: 'addon:run1/wkbl.in.act:publish_card' }))
  })

  const trioTemplate = () => {
    const trio = shippedPatchTemplates.find((template) => template.templateId === 'fusion-trio')
    if (!trio) throw new Error('No panel template to open')
    return trio
  }

  it('keeps the edit revision when a panel is refused and restores only the same editable file', async () => {
    const access = { editable: true, deletable: true, owner: { id: 'me', mine: true } }
    const stored = { ...trioTemplate().patch, access, revision: 'one' }
    const draft: PatchbayPatch = {
      ...clonePatch(stored),
      utilities: stored.utilities.map(seat => seat.kind === 'FUSION_FINAL'
        ? { ...seat, modelSeat: { ...seat.modelSeat, instructions: ' ' } }
        : seat),
    }
    const saved = { ...stored, revision: 'two' }
    const savePatch = vi.fn<PatchbayTransport['savePatch']>(async () => ok({ kind: 'saved' as const, patch: saved }))
    const transport = { ...defaultPatchbayTransport, savePatch }
    expect(await savePatchDocument(transport, draft, false)).toMatchObject({ ok: true, value: { kind: 'validation_failure' } })
    expect(savePatch).not.toHaveBeenCalled()
    expect(draft.editBase?.current).toBe(stored)

    const versions = (listed: PatchbayPatch) => versionsFor(draft, listed, true, false)
    expect(versions({ ...stored, access: { ...access, editable: false } })).toEqual([])
    expect(versions({ ...stored, access: { ...access, owner: { id: 'other', mine: false } } })).toEqual([])
    expect(versions(saved)).toEqual([])
    const [base] = versions(stored)
    if (base?.kind !== 'base') throw new Error('Expected the stored panel')
    const restored = asCurrentDraft(draft, stored, base)
    await savePatchDocument(transport, restored, false)
    expect(savePatch).toHaveBeenCalledExactlyOnceWith(stored.id, restored.toml, false, stored.revision)
    expect(draft.editBase?.current).toBe(saved)
  })

  it('keeps a panel’s input, final judge and output when asked to remove one on its own', () => {
    const trio = trioTemplate().patch
    for (const id of ['input', 'final-judge', 'output']) {
      expect(trio.utilities.some((u) => u.id === id)).toBe(true)
      expect(removeUtilityFromPatch(trio, id)).toBe(trio)
    }
  })

  it.each([false, true])('removes the shipped trio only after confirmation, with a second panel = %s', async (paired) => {
    const trio = trioTemplate().patch
    // The second panel shares the seat names and the board. Give it distinct module and cable IDs.
    const peerJack = (jack: string) => jack.replace('fusion:trio.', 'fusion:trio-b.').replace('utility:', 'utility:b-')
    const peerSeats = paired ? trio.utilities.filter(isFusionSeat).map((seat) => ({
      ...seat, fusionPreset: 'trio-b', id: `b-${seat.id}`,
    })) : []
    const peerCables = paired ? trio.cables.map((cable) => ({
      ...cable, id: `b-${cable.id}`, fromJack: peerJack(cable.fromJack), toJack: peerJack(cable.toJack),
    })) : []
    const snapshot = makeFixtureSnapshot({ operatorAuthority: true })
    const ordinary = snapshot.patches[0]!
    const mixed = { bayId: 'mixed', title: 'Review', modules: ['utility:review-gate', 'walk:trio'] }
    const kept = { bayId: 'kept', title: 'Release', modules: ['utility:release-gate'] }
    const remaining: PatchbayPatch = {
      ...ordinary, enabled: false,
      mounted: ['keeper:asker', 'walk:trio', ...(paired ? ['fusion:trio-b', 'utility:b-input'] : [])],
      bays: [mixed, kept],
      utilities: [...ordinary.utilities, ...peerSeats],
      cables: [...ordinary.cables, ...peerCables],
      walks: [{ id: 'trio', keeper: 'b-1', tools: [], memory: 'digest', review: null, instructions: 'Check changes.' }],
      judges: [{ id: 'post-check', order: null, instructions: 'Check the post.' }],
      outsideText: [{ keeper: 'b-1', writers: ['guest'], ask: ['runs_code'] }],
    }
    const expected = parseToml(renderPatchToml(remaining))
    const combined: PatchbayPatch = {
      ...remaining,
      mounted: [...trio.mounted!, 'utility:panel-1', ...remaining.mounted!],
      bays: [
        { ...mixed, modules: ['fusion:trio', ...mixed.modules, 'utility:input'] },
        { bayId: 'panel', title: 'Panel', modules: ['utility:final-judge', 'utility:output'] },
        kept,
      ],
      utilities: [...trio.utilities, ...remaining.utilities],
      cables: [...trio.cables, ...remaining.cables],
    }
    const saved: Array<{ id: string; toml: string }> = []
    await mountRack({ ...snapshot, patches: [{ ...combined, toml: renderPatchToml(combined) }] }, { savedCalls: saved })
    const rack = within(container)
    const click = (el: Element) => act(async () => { fireEvent.click(el) })
    const seats = () => within(rack.getByTestId('pb-model-seats'))
    const name = 'trio 패널 전체 삭제'
    const confirm = () => within(seats().getByRole('dialog', { name }))
    expect(seats().queryByRole('button', { name, hidden: true })).toBeNull()
    await startEditing(container)
    await click(rack.getByTestId('pb-model-seats').querySelector('summary')!)
    await click(rack.getByTestId('pb-add-judge-trio'))
    await click(seats().getByRole('button', { name }))
    await click(confirm().getByRole('button', { name: '취소' }))
    expect(rack.getByTestId('pb-model-seat-judge-1')).toBeTruthy()
    expect(rack.getByTestId('pb-jack-fusion:trio.in.deliberate')).toBeTruthy()
    await click(rack.getByTestId('pb-jack-utility:panel-1.out.fire'))
    expect(armedStrip()).not.toBeNull()
    await click(seats().getByRole('button', { name }))
    await click(confirm().getByRole('button', { name: '패널 전체 삭제' }))
    expect(armedStrip()).toBeNull()
    expect(rack.queryByTestId('pb-model-seat-judge-1')).toBeNull()
    expect(rack.queryByTestId('pb-jack-fusion:trio.in.deliberate')).toBeNull()
    if (paired) {
      expect(seats().getByRole('button', { name: 'trio-b 패널 전체 삭제' })).toBeTruthy()
      expect(rack.getByTestId('pb-jack-fusion:trio-b.in.deliberate')).toBeTruthy()
    } else {
      expect(rack.queryByTestId('pb-model-seats')).toBeNull()
    }
    expect(saved).toEqual([])
    await click(rack.getByTestId('patchbay-save-btn'))
    expect(saved).toHaveLength(1)
    expect(saved[0]!.id).toBe(ordinary.id)
    expect(parseToml(saved[0]!.toml)).toEqual(expected)
  })

  it('adds and wires another panel member and a first judge on the shipped trio', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    await mountRack({ ...blankRackSnapshot(), templates: [trioTemplate()] }, { savedCalls: saved })
    const rack = within(container)
    const press = (id: string) => act(async () => { fireEvent.click(rack.getByTestId(id)) })
    const write = (field: HTMLElement, value: string) => act(async () => { fireEvent.input(field, { target: { value } }) })
    const wire = async (from: string, to: string) => {
      await press(`pb-jack-utility:${from}.out.fire`)
      await press(`pb-jack-utility:${to}.in.trigger`)
    }
    await openPresetMenu()
    await press('pb-template-fusion-trio')
    await act(async () => { fireEvent.click(rack.getByTestId('pb-model-seats').querySelector('summary')!) })
    await press('pb-add-panel-trio')
    await press('pb-add-judge-trio')
    const seat = (id: string) => within(rack.getByTestId(`pb-model-seat-${id}`))
    const panel = seat('panel-4')
    const judge = seat('judge-1')
    await write(panel.getByTestId('pb-judge-instructions'), 'Assess cost.')
    await write(judge.getByTestId('pb-judge-instructions'), 'Check the calculation.')
    await write(panel.getByLabelText('자리 이름'), seat('panel-1').getByLabelText<HTMLInputElement>('자리 이름').value)
    await press('patchbay-save-btn')
    expect(saved).toEqual([])
    await write(panel.getByLabelText('자리 이름'), 'cost')
    await write(judge.getByLabelText('자리 이름'), 'cost')
    await wire('input', 'panel-4')
    await wire('panel-4', 'judge-1')
    await wire('judge-1', 'final-judge')
    await act(async () => { fireEvent.click(seat('panel-2').getByRole('button', { name: '자리와 연결 삭제' })) })
    await press('patchbay-save-btn')
    const { utilities, cables } = parseToml(saved[0]!.toml)
    expect(utilities).toContainEqual(expect.objectContaining({ id: 'panel-4', kind: 'fusion_panel', preset: 'trio',
      seat: 'cost', instructions: 'Assess cost.' }))
    expect(utilities).toContainEqual(expect.objectContaining({ id: 'judge-1', kind: 'fusion_judge', preset: 'trio',
      seat: 'cost', instructions: 'Check the calculation.' }))
    expect(utilities).not.toContainEqual(expect.objectContaining({ id: 'panel-2' }))
    expect(cables).not.toContainEqual(expect.objectContaining({ from: 'utility:panel-2.out.fire' }))
    expect(cables).not.toContainEqual(expect.objectContaining({ to: 'utility:panel-2.in.trigger' }))
    expect(cables).toContainEqual(expect.objectContaining({ from: 'utility:input.out.fire', to: 'utility:panel-4.in.trigger' }))
    expect(cables).toContainEqual(expect.objectContaining({ from: 'utility:panel-4.out.fire', to: 'utility:judge-1.in.trigger' }))
    expect(cables).toContainEqual(expect.objectContaining({ from: 'utility:judge-1.out.fire', to: 'utility:final-judge.in.trigger' }))
  })

  it('edits the shipped trio in a separate draft and keeps its current values after a refused save', async () => {
    const trio = trioTemplate()
    const originalSeats = structuredClone(trio.patch.utilities)
    const saved: Array<{ id: string; toml: string }> = []
    resetRelayEnvironmentForTest()
    onTestFinished(() => {
      resourceCache.clearAll()
      resetAuthStateForTests()
      resetRelayEnvironmentForTest()
    })
    authSession.value = makeSignedInSession({ role: 'admin' })
    const chosen = ' research '
    const orders = ['main', 'research', chosen].map((name) => makeOrder(name, [makeStep('example', 'review')]))
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      if (parseGraphqlRequest(input, init)?.op !== 'modelsScreenQuery') return new Response('{}', { status: 503 })
      return new Response(JSON.stringify({ data: { modelSettings: makeSettings({ orders }) } }),
        { status: 200, headers: { 'content-type': 'application/json' } })
    })
    await mountRack({ ...blankRackSnapshot(), templates: [trio], patches: [{ ...trio.patch, revision: 'first-copy' }] }, { savedCalls: saved })
    const rack = within(container)
    expect(rack.getByTestId('pb-model-seats').querySelector('textarea')).toBeNull()
    await openPresetMenu()
    await act(async () => { fireEvent.click(templateItem(trio.templateId)!) })
    await act(async () => { fireEvent.click(rack.getByTestId('pb-model-seats').querySelector('summary')!) })
    const panel = within(rack.getByTestId('pb-model-seat-panel-1'))
    const final = within(rack.getByTestId('pb-model-seat-final-judge'))
    const order = panel.getByTestId('pb-judge-order')
    await waitFor(() => expect(order.querySelector(`option[value="${chosen}"]`)).not.toBeNull())
    const save = () => act(async () => { fireEvent.click(rack.getByTestId('patchbay-save-btn')) })
    const write = (field: HTMLElement, value: string) => act(async () => { fireEvent.input(field, { target: { value } }) })
    await act(async () => { fireEvent.change(order, { target: { value: chosen } }) })
    const prompt = panel.getByTestId('pb-judge-instructions')
    await write(prompt, '  ')
    await save()
    expect(saved).toEqual([])
    await write(prompt, 'Check the cited evidence.')
    const timeout = panel.getByLabelText('답을 기다리는 시간(초)')
    await write(timeout, '0')
    await save()
    expect(saved).toEqual([])
    await write(timeout, '12.5')
    await write(panel.getByLabelText('최대 출력 토큰 수'), '400')
    await act(async () => { fireEvent.click(panel.getByLabelText('웹 검색과 읽기')) })
    await act(async () => { fireEvent.change(final.getByLabelText('심의에 필요한 답'), { target: { value: '2' } }) })
    await write(final.getByTestId('pb-judge-instructions'), 'Keep the dissenting answer.')
    await save()
    expect(saved[0]?.id).toBe('fusion-trio-1')
    const { utilities, patch } = parseToml(saved[0]!.toml)
    expect(patch).toMatchObject({ enabled: false, operator_authority: true })
    expect(utilities).toContainEqual(expect.objectContaining({
      id: 'panel-1', order: chosen, instructions: 'Check the cited evidence.', web_tools: true, max_output_tokens: 400, timeout_s: 12.5,
    }))
    expect(utilities).toContainEqual(expect.objectContaining({
      id: 'final-judge', min_answered: 2, instructions: 'Keep the dissenting answer.',
    }))
    expect(trio.patch.utilities).toEqual(originalSeats)
  })

  it('lists the server\'s templates in the preset menu and opens one as an unsaved patch that is off', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    await mountRack({ ...blankRackSnapshot(), templates: [makeAndReview()] }, { savedCalls })
    await openPresetMenu()
    const item = templateItem('make-and-review')!
    expect(item.textContent).toContain('만들고 검수하기')
    expect(item.textContent).toContain('1선')
    expect(item.textContent).toContain('조정자 Keeper 자리')
    expect(item.disabled).toBe(false)
    // The template names no cover, so its row draws a poster and no picture is picked for it.
    expect(item.querySelector('.lh-tile')?.getAttribute('data-has-cover')).toBe('false')
    expect(item.querySelector('svg.lh-poster-svg')).not.toBeNull()
    expect(item.querySelector('.pb-pop-badge[data-archetype="pipeline"]')).not.toBeNull()

    const toastMark = Math.max(0, ...shellToasts.peek().map((t) => t.id))
    await act(async () => {
      fireEvent.click(item)
    })
    expect(container.querySelector('[data-testid="pb-preset-deck"]')).toBeNull()
    expect(selectedPatch()).toBe('make-and-review')
    expect(container.querySelector('[data-testid="patchbay-toggle-enabled"]')?.getAttribute('data-active')).toBe('false')
    expect(shellToasts.peek().filter((t) => t.id > toastMark).map((t) => t.message).join(' ')).toContain('꺼진 초안 make-and-review')

    const saveBtn = container.querySelector('[data-testid="patchbay-save-btn"]') as HTMLButtonElement
    expect(saveBtn.disabled).toBe(false)
    await act(async () => {
      fireEvent.click(saveBtn)
    })
    await waitFor(() => {
      expect(savedCalls).toHaveLength(1)
    })
    expect(savedCalls[0]!.id).toBe('make-and-review')
    expect(savedCalls[0]!.toml).toContain('enabled = false')
    expect(savedCalls[0]!.toml).toContain('from = "group:workers.out.verdict_approved"')
    expect(savedCalls[0]!.toml).toContain('to = "keeper:coordinator.in.inbox"')
  })

  it.each([null, 'poster-a78'])('draws one poster for a template in the menu and on the rack (cover %s)', async (cover) => {
    const base = blankRackSnapshot()
    const template = makeAndReview()
    const patch = { ...template.patch, cover }
    const music = { ...base.groups[0]!, id: 'workers', name: '음악 녹음 스튜디오', description: 'music mix mastering song album' }
    await mountRack({
      ...base,
      groups: [music],
      patches: [{ ...base.patches[0]!, id: template.templateId, name: 'mine' }],
      templates: [{ ...template, patch }],
    })
    // The gradient ids are React's own, one per tile, so they are left out of the comparison.
    const poster = (tile: Element | null | undefined) =>
      tile?.querySelector('svg.lh-poster-svg')?.outerHTML.replace(/(id="|url\(#)[^")]+/g, '$1')
    await openPresetMenu()
    const item = templateItem(template.templateId)!
    const listed = poster(item.querySelector('.lh-tile'))
    await act(async () => { fireEvent.click(item) })
    expect(selectedPatch()).toBe('make-and-review-1')
    expect(listed).toBeTruthy()
    expect(poster(container.querySelector('.lh-tile--pb-flagship'))).toBe(listed)
  })

  it('opens a template under a free id when a patch already has the template\'s id', async () => {
    const base = blankRackSnapshot()
    await mountRack({
      ...base,
      patches: [{ ...base.patches[0]!, id: 'make-and-review', name: 'mine' }],
      refusedPatches: [{ idOrFile: 'make-and-review-1', reason: 'invalid_toml', detail: null }],
      templates: [makeAndReview()],
    })
    await openPresetMenu()
    await act(async () => {
      fireEvent.click(templateItem('make-and-review')!)
    })
    expect(selectedPatch()).toBe('make-and-review-2')
  })

  it('shows templates to a reader who cannot write, and opens none', async () => {
    await mountRack({ ...blankRackSnapshot(), templates: [makeAndReview()] }, { canWrite: false })
    await openPresetMenu()
    expect(templateItem('make-and-review')!.disabled).toBe(true)
    expect(templateItem('make-and-review')!.title).toContain('쓰기 권한')
    await act(async () => {
      fireEvent.click(templateItem('make-and-review')!)
    })
    expect(container.querySelector('[data-testid="pb-preset-deck"]')).not.toBeNull()
    expect(selectedPatch()).toBe('blank-rack')
  })

  it('shows an unreadable approval policy before the file error even with no editable patch', async () => {
    await mountRack({
      ...blankRackSnapshot(), patches: [],
      outsideTextPolicy: { readable: false, problems: [], writers: [], effects: [] },
      refusedPatches: [{ idOrFile: 'bad.toml', reason: 'invalid_toml', detail: 'line 2' }],
    }, { canWrite: false })
    const faults = container.querySelector('[data-testid="pb-mod-faults"]')!
    expect(faults.textContent).toContain('2건')
    expect(faults.querySelector('.pb-fault-list')?.firstElementChild?.textContent).toContain('승인 규칙을 모두 읽지 못했습니다')
  })

  it('keeps runtime problems visible after the original patch was saved', async () => {
    const problem = 'desk의 내장 도구는 승인 없이 외부에서 작업할 수 있습니다.'
    await mountRack({
      ...blankRackSnapshot(),
      outsideTextPolicy: { readable: true, problems: [problem], writers: [], effects: [] },
    })
    expect(container.querySelector('[data-testid="pb-fault-approval"]')?.textContent).toContain(problem)
  })

  it('has no template section when the server ships none, and names a template file it could not read', async () => {
    await mountRack({
      ...blankRackSnapshot(),
      templates: [],
      refusedTemplates: [{ idOrFile: 'broken.toml', reason: 'invalid_toml', detail: 'line 3' }],
    })
    await openPresetMenu()
    expect(container.querySelector('[data-testid="pb-template-list"]')).toBeNull()
    expect(container.querySelector('[data-testid="pb-fault-template-broken.toml"]')?.textContent).toContain('템플릿 broken.toml')
    expect(container.querySelector('[data-testid="pb-mod-faults"]')?.textContent).toContain('1건')
  })

  it('says in words why a patch file was set aside, with the server\'s sentence under it', async () => {
    const detail = "walk:imp-guest of patch 'imp-guests' reads the memory digest and holds a tool that sends text outside masc"
    await mountRack({
      ...blankRackSnapshot(),
      refusedPatches: [
        { idOrFile: 'imp-guests.toml', reason: 'walk_law', detail },
        { idOrFile: 'later.toml', reason: 'a_code_added_later', detail: null },
      ],
    })
    const refused = container.querySelector<HTMLElement>('[data-testid="pb-fault-patch-imp-guests.toml"]')!
    expect(refused.textContent).toContain(`imp-guests.toml · ${refusedReasonLabel('walk_law')}`)
    expect(refused.querySelector('.pb-fault-detail')?.textContent).toBe(detail)
    expect(refused.title).toBe('walk_law')
    // A code this screen does not know is shown as the server sent it.
    const later = container.querySelector<HTMLElement>('[data-testid="pb-fault-patch-later.toml"]')!
    expect(later.textContent?.trim()).toBe('later.toml · a_code_added_later')
  })

  it('never substitutes local preset wiring for an empty or refused server catalog', async () => {
    await mountRack({ ...blankRackSnapshot(), templates: [], refusedTemplates: [
      { idOrFile: 'preset-starter-handoff', reason: 'invalid_graph', detail: 'source jack refused' },
    ] })
    await openPresetMenu()
    expect(container.querySelector('[data-testid="pb-presets-empty"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="pb-preset-preset-starter-handoff"]')).toBeNull()
    expect(container.querySelector('[data-testid="pb-preset-deck"]')?.textContent).toContain('source jack refused')
  })

  // A running installation whose worker exports no tool the template's groups use: the binding
  // reads outputs, never a package's tools or names. `studio-broken` is never rung.
  type BindingSetup = { readonly target?: PatchbayPatch; readonly presetId: string; readonly templates: readonly PatchbayTemplate[]; readonly outputs: readonly string[] }
  const STUDIO = { panel: 'addon:radio/radio.out.studio-discuss', editors: 'addon:radio/radio.out.studio-check' }
  // No shipped template binds its outputs to an installation the operator picks, so the tests bring one.
  const shipped = findPatchbayPreset('preset-it-studio')!
  const studio: PatchbayTemplate = {
    templateId: 'preset-bound-studio',
    card: { order: 12, category: 'pipeline', shortLabel: '출력을 골라 묶기', summary: '고른 설치의 출력에 그룹을 묶습니다.',
      outputBinding: 'chosen_installation' },
    groups: ['studio-editors', 'studio-hosts', 'studio-panel'].map(id => ({ ...shipped.groups[0]!, id, name: id, checks: [] })),
    patch: { ...shipped.patch, id: 'preset-bound-studio', utilities: [], walks: [],
      cables: [['floor', 'hosts'], ['discuss', 'panel'], ['check', 'editors']].map(([output, group]) => ({
        ...shipped.patch.cables[0]!, id: `cue-${output}`, fromJack: `addon:radio/radio.out.studio-${output}`,
        toJack: `group:studio-${group}.in.dispatch_one`, wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null })) },
  }
  const STUDIO_SETUP: BindingSetup = {
    presetId: studio.templateId,
    templates: [studio],
    outputs: ['studio-check', 'studio-outdoors', 'studio-broken', 'studio-unknown', 'script_review'],
  }
  async function mountBindingSheet(viewDraft?: PatchbayTransport['viewDraft'], setup: BindingSetup = STUDIO_SETUP) {
    const saved: Array<{ id: string; toml: string }> = []
    const { outputs, templates } = setup
    // A stopped apply reads the server again. The preset stays on the rack only while the server still lists it.
    const transport = { ...makeMockTransport(saved), viewDraft,
      loadSnapshot: vi.fn(async () => ok({ ...makeFixtureSnapshot(), templates })) }
    const inventory: LaneAddonsPayload = {
      rows: [], coverage: [],
      configuration: { directory: '', complete: true, issues: [], declarations: [{
        id: 'festival', run_id: 'east', source_path: '', enabled: true, title: null, ui_category: 'voice_media',
        instance_id: 'running', source_revision: 'v1', desired_revision: 'v1',
        application: { kind: 'applied', instance_id: 'running' },
      }] },
      instances: [{
        instance_id: 'running', incarnation: 'first', addon_id: 'festival', run_id: 'east', title: 'FM',
        revision: 'v1', phase: { kind: 'attached' }, runtime_presence: 'live', stopping: false, action_schema: null,
        observation_seq: 1, rows_count: 0, package: { id: 'festival', ui_category: 'voice_media', exported_tools: [] },
      }],
    }
    const publish = (data: LaneAddonsPayload) =>
      resourceCache.fetch(LANE_ADDONS_CACHE_KEY, async () => ok(data), { reason: 'manual' })
    vi.spyOn(addonAddress, 'readLaneAddons').mockImplementation(() => publish(inventory))
    const snapshot = blankRackSnapshot()
    await mountRack({ ...snapshot, patches: setup.target ? [setup.target] : snapshot.patches,
      templates, availableAddons: [{
      runId: 'east', installationId: 'festival', outputs, actions: [], inPorts: [], outPorts: outputs,
      outJacks: outputs.map(id => ({ jack: `addon:east/festival.out.${id}`, produced: id !== 'studio-broken' })),
    }] }, { transport, personalKeepers: new Set(['r-2']) })
    for (const id of ['pb-preset-menu-btn', `pb-preset-${setup.presetId}`, 'pb-preset-apply']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    const submit = () => q('pb-preset-sheet-submit') as HTMLButtonElement
    const panel = within(container.querySelector<HTMLElement>('[aria-label="Add-on 출력 연결"]')!)
    /** Gives one of the installation's outputs the place of one of the template's, or of none. */
    const seatOutput = (output: string, jack: string) =>
      fireEvent.change(panel.getByLabelText(output), { target: { value: jack } })
    const selectInstallation = () => {
      const installation = panel.getByRole('combobox', { name: '설치' }) as HTMLSelectElement
      fireEvent.change(installation, { target: { value: installation.options[1]!.value } })
    }
    return { submit, selectInstallation, seatOutput, panel, publish, inventory, transport, saved }
  }

  it('previews only the installation outputs selected for the patch that 적용 saves', async () => {
    const asked: Array<{ id: string; toml: string }> = []
    const { selectInstallation, submit, seatOutput, saved } = await mountBindingSheet(async (id, toml) => {
      asked.push({ id, toml })
      if (!toml.includes('addon:east/festival.out.studio-outdoors')) {
        return ok({ kind: 'validation_failure', reason: 'not the chosen output' })
      }
      return ok({ kind: 'viewed', patch: {
        ...studio.patch,
        cables: [{ ...studio.patch.cables[0]!, id: 'studio-outdoors',
          fromJack: 'addon:east/festival.out.studio-outdoors', toJack: 'group:studio-panel.in.dispatch_one' }],
        layout: {
          bays: [
            { index: 0, bayId: 'source', title: '1단', pinned: false, modules: [{ address: 'addon:east/festival', kind: 'ADDON', slotIndex: 0 }] },
            { index: 1, bayId: 'target', title: '2단', pinned: false, modules: [{ address: 'group:studio-panel', kind: 'GROUP', slotIndex: 0 }] },
          ],
          cables: [{ cableId: 'studio-outdoors', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 }],
        },
      } })
    })
    const fold = q('pb-preset-diagram') as HTMLDetailsElement
    await act(async () => {
      fold.open = true
      fireEvent(fold, new Event('toggle'))
    })
    expect(asked).toEqual([])
    selectInstallation()
    await waitFor(() => expect(asked.at(-1)?.toml).toContain('addon:east/festival.out.studio-check'))
    seatOutput('studio-check', '')
    expect(fold.querySelector('[data-testid="pele-canvas"]')).toBeNull()
    seatOutput('studio-outdoors', STUDIO.panel)
    await waitFor(() => expect(fold.querySelector('.pc-src')?.textContent).toContain('festival'))
    expect(fold.querySelector('.pc-src')?.textContent).toContain('studio-panel')
    expect(asked).toHaveLength(2)
    await act(async () => { fireEvent.click(submit()) })
    expect(saved).toEqual([asked[1]])
    act(() => { resourceCache.clearAll() })
  })

  it.each(['copy', 'overwrite'])('combines only the selected Add-on preset rules on %s', async mode => {
    const retained = { keeper: 'host', writers: ['guest', 'web'], ask: ['persists', 'hands_off'] }
    const added = { keeper: 'host', writers: ['web'], ask: ['runs_code'] }
    const duplicate = { keeper: 'host', writers: ['web', 'guest'], ask: ['hands_off', 'persists'] }
    const template = { ...studio, patch: { ...studio.patch, outsideText: [added, duplicate] } }
    const toolCable: PatchbayCable = { ...studio.patch.cables[0]!,
      fromJack: 'keeper:host.out.tool_input', toJack: 'keeper:host.in.tool_run', judge: 'post-check' }
    const target = { ...studio.patch, revision: 'bound-base', enabled: true, cables: [...studio.patch.cables.slice(1), toolCable],
      judges: [{ id: 'post-check', order: null, instructions: 'Stop a wrong post.' }],
      outsideText: [retained, { keeper: 'separate', writers: ['guest'], ask: ['writes_outside'] }] }
    const { selectInstallation, submit, saved, transport } = await mountBindingSheet(
      undefined, { ...STUDIO_SETUP, templates: [template], target },
    )
    selectInstallation()
    if (mode === 'overwrite') await act(async () => { fireEvent.click(q('pb-preset-mode-overwrite')!) })
    const summary = q('pb-preset-approval')?.textContent
    const judgesOff = q('pb-preset-judges-off')
    await act(async () => { fireEvent.click(submit()) })
    expect(saved).toHaveLength(1)
    const toml = saved[0]!.toml
    expect(toml).toContain('addon:east/festival.out.studio-check')
    expect(toml).toContain('ask = ["runs_code"]')
    expect(toml).toContain('enabled = false')
    const revision = vi.mocked(transport.savePatch).mock.calls[0]![3]
    if (mode === 'overwrite') {
      expect(revision).toBe('bound-base')
      expect(toml).toContain('ask = ["persists", "hands_off"]')
      expect(toml).toContain('keeper = "separate"')
      expect(toml).toContain('[[judges]]\nid = "post-check"')
      // The judge judges nothing without the cable that takes the calls to it.
      expect(toml).toContain('from = "keeper:host.out.tool_input"')
      expect(toml).toContain('judge = "post-check"')
      const cableIds = [...toml.matchAll(/\[\[cables\]\]\nid = "([^"]+)"/gu)].map(([, id]) => id)
      expect(cableIds).toHaveLength(new Set(cableIds).size)
      expect(judgesOff?.textContent).toContain('심판이 도구 호출을 판정하지 않습니다')
      expect(toml.match(/\[\[outside_text\]\]/gu)).toHaveLength(3)
      expect(summary).toContain('separate')
      expect(summary).toContain('기존 승인 규칙도 적용되지 않습니다')
    } else {
      expect(revision).toBeUndefined()
      expect(toml).not.toContain('separate')
      expect(toml).not.toContain('[[judges]]')
      expect(toml).not.toContain('tool_input')
      expect(judgesOff).toBeNull()
      expect(toml.match(/\[\[outside_text\]\]/gu)).toHaveLength(2)
      expect(summary).not.toContain('separate')
    }
    expect(summary).toContain('코드 실행')
    act(() => { resourceCache.clearAll() })
  })

  it('saves one cable for the tool calls of a Keeper and names the judge that the preset replaces', async () => {
    const toolCable = (keeper: string, whenFilter: string): PatchbayCable => ({ ...studio.patch.cables[0]!, id: `judged-${keeper}`,
      fromJack: `keeper:${keeper}.out.tool_input`, toJack: `keeper:${keeper}.in.tool_run`, whenFilter, judge: 'post-check' })
    const judge = (id: string, instructions: string) => ({ id, order: null, instructions })
    const template = { ...studio, patch: { ...studio.patch,
      cables: [...studio.patch.cables, toolCable('host', 'effect:runs_code'), toolCable('editor', 'any')],
      judges: [judge('post-check', 'Stop a command.'), judge('same', 'Stop nothing.')] } }
    const target = { ...studio.patch, revision: 'bound-base', enabled: true,
      cables: [toolCable('host', 'effect:answers_here'), toolCable('guest', 'effect:answers_here'), toolCable('editor', 'any')],
      judges: [judge('post-check', 'Stop a wrong post.'), judge('same', 'Stop nothing.')] }
    const { selectInstallation, submit, saved } = await mountBindingSheet(
      undefined, { ...STUDIO_SETUP, templates: [template], target },
    )
    selectInstallation()
    expect(q('pb-preset-judges-replaced')).toBeNull()
    await act(async () => { fireEvent.click(q('pb-preset-mode-overwrite')!) })
    const replaced = q('pb-preset-judges-replaced')?.textContent
    const replacedCables = q('pb-preset-tool-cables-replaced')?.textContent
    await act(async () => { fireEvent.click(submit()) })
    const toml = saved[0]!.toml
    expect(toml.match(/from = "keeper:host\.out\.tool_input"/gu)).toHaveLength(1)
    expect(toml).toContain('when = "effect:runs_code"')
    expect(toml).toContain('from = "keeper:guest.out.tool_input"')
    expect(toml.match(/\[\[judges\]\]/gu)).toHaveLength(2)
    expect(toml).toContain('Stop a command.')
    expect(replaced).toContain('post-check')
    expect(replaced).not.toContain('same')
    expect(replacedCables).toContain('host')
    expect(replacedCables).not.toContain('guest')
    expect(replacedCables).not.toContain('editor')
    act(() => { resourceCache.clearAll() })
  })

  it.each([
    { before: 'approval_clear', after: null },
    { before: null, after: 'approval_clear' },
  ])('names the Keeper whose gate changes from $before to $after, ignoring the order of effects', async ({ before, after }) => {
    const cable = (keeper: string, gate: string | null, whenFilter: string): PatchbayCable => ({
      ...studio.patch.cables[0]!, id: `judged-${keeper}`, judge: 'post-check', gate, whenFilter,
      fromJack: `keeper:${keeper}.out.tool_input`, toJack: `keeper:${keeper}.in.tool_run`,
    })
    const judges = [{ id: 'post-check', order: null, instructions: 'Stop a wrong post.' }]
    const template = { ...studio, patch: { ...studio.patch, judges, cables: [...studio.patch.cables,
      cable('host', after, 'any'), cable('editor', null, 'effect:runs_code,answers_here')] } }
    const target = { ...studio.patch, revision: 'bound-base', judges, cables: [
      cable('host', before, 'any'), cable('editor', null, 'effect:answers_here,runs_code')] }
    const { selectInstallation, submit, saved } = await mountBindingSheet(
      undefined, { ...STUDIO_SETUP, templates: [template], target },
    )
    selectInstallation()
    const replacements = () => q('pb-preset-tool-cables-replaced')
    expect(replacements()).toBeNull()
    await act(async () => { fireEvent.click(q('pb-preset-mode-overwrite')!) })
    const named = replacements()?.textContent
    await act(async () => { fireEvent.click(submit()) })
    const { cables } = parseToml(saved[0]!.toml)
    const host = { from: 'keeper:host.out.tool_input' }
    expect(cables).toContainEqual(expect.objectContaining(host))
    if (after === null) {
      expect(cables).not.toContainEqual(expect.objectContaining({ ...host, gate: expect.anything() }))
    } else {
      expect(cables).toContainEqual(expect.objectContaining({ ...host, gate: after }))
    }
    expect(named).toContain('host')
    expect(named).not.toContain('editor')
    act(() => { resourceCache.clearAll() })
  })

  it('creates a disabled patch with its own tool cable when no patch has the preset id', async () => {
    const toolCable: PatchbayCable = { ...studio.patch.cables[0]!, id: 'judged',
      fromJack: 'keeper:host.out.tool_input', toJack: 'keeper:host.in.tool_run', judge: 'post-check' }
    const template = { ...studio, patch: { ...studio.patch, cables: [...studio.patch.cables, toolCable],
      judges: [{ id: 'post-check', order: null, instructions: 'Stop a wrong post.' }] } }
    const { selectInstallation, submit, saved, transport } = await mountBindingSheet(undefined, { ...STUDIO_SETUP, templates: [template] })
    selectInstallation()
    expect(q('pb-preset-judges-off')).not.toBeNull()
    expect(q('pb-preset-tool-cables-replaced')).toBeNull()
    await act(async () => { fireEvent.click(submit()) })
    const { toml } = saved[0]!
    expect(transport.savePatch).toHaveBeenCalledWith(studio.templateId, toml, true, undefined)
    expect(parseToml(toml)).toMatchObject({
      patch: { enabled: false },
      cables: expect.arrayContaining([expect.objectContaining({ from: toolCable.fromJack, judge: toolCable.judge })]),
    })
    act(() => { resourceCache.clearAll() })
  })

  it('binds an output by its id alone and keeps the template cables that do not start at an Add-on', async () => {
    const editors = studio.patch.cables.find(cable => cable.toJack === 'group:studio-editors.in.dispatch_one')!
    const handoff = { ...editors, id: 'handoff', fromJack: 'domain:tasks.out.task_submitted', toJack: 'keeper:coordinator.in.inbox' }
    const template: PatchbayTemplate = {
      ...studio,
      templateId: 'preset-chosen-sample',
      patch: { ...studio.patch, id: 'preset-chosen-sample', cables: [{ ...editors, fromJack: 'addon:sample/sample.out.alpha' }, handoff] },
    }
    const { submit, selectInstallation, panel, saved } = await mountBindingSheet(undefined,
      { presetId: 'preset-chosen-sample', templates: [template], outputs: ['alpha', 'beta'] })
    selectInstallation()
    expect((panel.getByLabelText('alpha') as HTMLSelectElement).value).toBe('addon:sample/sample.out.alpha')
    expect((panel.getByLabelText('beta') as HTMLSelectElement).value).toBe('')
    await act(async () => { fireEvent.click(submit()) })
    expect(saved).toHaveLength(1)
    expect(saved[0]!.toml.match(/\[\[cables\]\]/g)).toHaveLength(2)
    expect(saved[0]!.toml).toContain('from = "domain:tasks.out.task_submitted"')
    expect(saved[0]!.toml).toContain('from = "addon:east/festival.out.alpha"')
    expect(saved[0]!.toml).not.toContain('addon:sample/sample')
    act(() => { resourceCache.clearAll() })
  })

  it('keeps every cable and group of a bound template, wherever its outputs lead', async () => {
    const cable = (id: string, fromJack: string, toJack: string, held: Partial<PatchbayCable> = {}): PatchbayCable =>
      ({ ...studio.patch.cables[0]!, id, fromJack, toJack, ...held })
    const template: PatchbayTemplate = {
      ...studio,
      templateId: 'preset-table-sample',
      groups: ['party', 'judges', 'gm', 'ops'].map(id => ({ ...studio.groups[0]!, id, name: id })),
      patch: {
        ...studio.patch,
        id: 'preset-table-sample',
        mounted: ['addon:table/table'],
        cables: [
          cable('scene', 'addon:table/table.out.scene', 'group:party.in.broadcast'),
          cable('scene-log', 'addon:table/table.out.scene', 'keeper:scribe.in.inbox'),
          cable('digest', 'addon:table/table.out.digest', 'group:party.in.broadcast',
            { wake: 'CARRY', gate: 'not(group_has_idle:judges)' }),
          // No output takes this place. The gate above still watches the judges, so only ops goes.
          cable('alarm', 'addon:table/table.out.alarm', 'group:ops.in.dispatch_one'),
          cable('alarm-judges', 'addon:table/table.out.alarm', 'group:judges.in.dispatch_one'),
          cable('close', 'group:party.out.all_idle', 'group:gm.in.dispatch_one'),
          cable('reread', 'group:gm.out.turn_closed', 'addon:table/table.in.refresh'),
        ],
      },
    }
    const { submit, selectInstallation, seatOutput, panel, transport, saved } = await mountBindingSheet(undefined,
      { presetId: 'preset-table-sample', templates: [template], outputs: ['scene', 'digest', 'weather'] })
    selectInstallation()
    expect(panel.getByText(/비어 있는 자리/).textContent).toContain('alarm')
    seatOutput('weather', 'addon:table/table.out.digest')
    await act(async () => { fireEvent.click(submit()) })
    const patch = parseCanonicalExamplePatchToml('preset-table-sample', saved[0]!.toml.replace(/^mounted = .*\n/m, ''))
    expect(patch.cables.map(({ id, fromJack, toJack, wake, gate }) => [id, fromJack, toJack, wake, gate])).toEqual([
      ['scene', 'addon:east/festival.out.scene', 'group:party.in.broadcast', 'NOW', null],
      ['scene-log', 'addon:east/festival.out.scene', 'keeper:scribe.in.inbox', 'NOW', null],
      ['digest', 'addon:east/festival.out.digest', 'group:party.in.broadcast', 'CARRY', 'not(group_has_idle:judges)'],
      ['digest-1', 'addon:east/festival.out.weather', 'group:party.in.broadcast', 'CARRY', 'not(group_has_idle:judges)'],
      ['close', 'group:party.out.all_idle', 'group:gm.in.dispatch_one', 'NOW', null],
      ['reread', 'group:gm.out.turn_closed', 'addon:east/festival.in.refresh', 'NOW', null],
    ])
    expect(saved[0]!.toml).toContain('mounted = ["addon:east/festival"]')
    expect(vi.mocked(transport.saveGroup).mock.calls.map(([group]) => group.id)).toEqual(['party', 'judges', 'gm'])
    act(() => { resourceCache.clearAll() })
  })

  it('lays out the disabled preset copy under its actual new id and restores the original on overwrite', async () => {
    const starter = shippedPresetTemplates.find(t => t.templateId === 'preset-starter-handoff')!
    const saved: Array<{ id: string; toml: string }> = []
    const asked: typeof saved = []
    const transport: PatchbayTransport = {
      ...makeMockTransport(saved),
      viewDraft: async (id, toml) => {
        asked.push({ id, toml })
        return ok({ kind: 'validation_failure', reason: 'capture the submitted document' })
      },
    }
    await mountRack({ ...blankRackSnapshot(), patches: [starter.patch] }, { transport })
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-starter-handoff', 'pb-preset-apply']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    const fold = q('pb-preset-diagram') as HTMLDetailsElement
    await act(async () => {
      fold.open = true
      fireEvent(fold, new Event('toggle'))
    })
    expect(asked).toHaveLength(1)
    expect(asked[0]!.id).not.toBe(starter.patch.id)
    expect(asked[0]!.toml).toContain('enabled = false')
    await act(async () => { fireEvent.click(q('pb-preset-mode-overwrite')!) })
    expect(asked[1]?.id).toBe(starter.patch.id)
    await act(async () => { fireEvent.click(q('pb-preset-mode-new')!) })
    expect(asked[2]).toEqual(asked[0])
    await act(async () => { fireEvent.click(q('pb-preset-sheet-submit')!) })
    expect(saved).toEqual([asked[0]])
  })

  it('binds template groups only to selected, produced outputs of the running installation', async () => {
    const { submit, selectInstallation, seatOutput, panel, publish, inventory, transport, saved } = await mountBindingSheet()
    expect(submit().disabled).toBe(true)
    expect((q('patchbay-toggle-enabled') as HTMLButtonElement).disabled).toBe(true)
    selectInstallation()
    // Every output the installation rings, in Patchbay's order; only the one the template names starts connected.
    expect([...container.querySelectorAll('.pb-output-binding code')].map(code => code.textContent))
      .toEqual(['studio-check', 'studio-outdoors', 'studio-unknown', 'script_review'])
    expect(['studio-outdoors', 'studio-unknown', 'script_review']
      .map(id => (panel.getByLabelText(id) as HTMLSelectElement).value)).toEqual(['', '', ''])
    await act(async () => { fireEvent.click(q('pb-preset-step-studio-editors')!) })
    expect((q('pb-preset-seat-studio-editors-r-2') as HTMLInputElement).disabled).toBe(true)
    expect((panel.getByLabelText('studio-check') as HTMLSelectElement).value).toBe(STUDIO.editors)
    await toggleSeat(container, 'studio-editors', 'r-1')
    expect(q('pb-preset-sheet-skip')).toBeTruthy()
    seatOutput('studio-check', '')
    expect(submit().disabled).toBe(true)
    expect(q('pb-preset-sheet-skip')).toBeNull()
    seatOutput('studio-outdoors', STUDIO.panel)
    expect(submit().disabled).toBe(false)
    // A worker the server is retiring still reads `attached`.
    for (const gone of [{ stopping: true }, { runtime_presence: 'retained' as const }]) {
      await act(async () => { await publish({ ...inventory, instances: [{ ...inventory.instances[0]!, ...gone }] }) })
      expect(submit().disabled).toBe(true)
    }
    expect(transport.saveGroup).not.toHaveBeenCalled()
    await act(async () => { await publish({ ...inventory, instances: [{ ...inventory.instances[0]!, incarnation: 'second' }] }) })
    expect(submit().disabled).toBe(true)
    selectInstallation()
    seatOutput('studio-check', '')
    seatOutput('studio-outdoors', STUDIO.panel)
    await act(async () => { fireEvent.click(submit()) })
    expect(transport.saveGroup).toHaveBeenCalledTimes(1)
    expect(transport.saveGroup).toHaveBeenCalledWith(expect.objectContaining({ id: 'studio-panel', createOnly: true }))
    expect(transport.setKeeperGroup).not.toHaveBeenCalled()
    expect(saved).toHaveLength(1)
    expect(saved[0]!.toml).toContain('from = "addon:east/festival.out.studio-outdoors"')
    expect(saved[0]!.toml).toContain('to = "group:studio-panel.in.dispatch_one"')
    expect(saved[0]!.toml).toContain('enabled = false')
    expect(saved[0]!.toml).toContain('operator_authority = false')
    expect(saved[0]!.toml.match(/\[\[cables\]\]/g)).toHaveLength(1)
    act(() => { resourceCache.clearAll() })
  })

  it('keeps an editor assigned when a second installation output joins a different group', async () => {
    const { submit, selectInstallation, seatOutput, transport, saved } = await mountBindingSheet()
    selectInstallation()
    await toggleSeat(container, 'studio-editors', 'r-1')
    seatOutput('studio-outdoors', STUDIO.panel)
    await act(async () => { fireEvent.click(submit()) })
    expect(transport.saveGroup).toHaveBeenCalledTimes(2)
    expect(transport.setKeeperGroup).toHaveBeenCalledExactlyOnceWith('r-1', 'studio-editors')
    expect(saved).toHaveLength(1)
    act(() => { resourceCache.clearAll() })
  })

  it('forgets an assignment once the last output to its group is removed', async () => {
    const { submit, selectInstallation, seatOutput, transport } = await mountBindingSheet()
    selectInstallation()
    await toggleSeat(container, 'studio-editors', 'r-1')
    seatOutput('studio-outdoors', STUDIO.editors)
    seatOutput('studio-check', '')
    // The editors keep a step while one output still goes to them, and the Keeper keeps the seat.
    expect((q('pb-preset-seat-studio-editors-r-1') as HTMLInputElement).checked).toBe(true)
    seatOutput('studio-outdoors', STUDIO.panel)
    seatOutput('studio-check', STUDIO.editors)
    await act(async () => { fireEvent.click(submit()) })
    expect(transport.saveGroup).toHaveBeenCalledTimes(2)
    expect(transport.setKeeperGroup).not.toHaveBeenCalled()
    act(() => { resourceCache.clearAll() })
  })

  it.each(['group', 'assignment'])('stops a bound apply if the worker changes during the %s write', async step => {
    const { submit, selectInstallation, publish, inventory, transport } = await mountBindingSheet()
    selectInstallation()
    await toggleSeat(container, 'studio-editors', 'r-1')
    const replace = () => publish({ ...inventory, instances: [{ ...inventory.instances[0]!, incarnation: 'replacement' }] })
    if (step === 'group') {
      vi.mocked(transport.saveGroup).mockImplementationOnce(async input => {
        await replace()
        return ok({ kind: 'saved', group: { ...input, members: [], outJacks: [], checks: [], checkRuns: null, requiredIdentities: [] } })
      })
    } else {
      vi.mocked(transport.setKeeperGroup!).mockImplementationOnce(async (keeperName, groupId) => {
        await replace()
        return ok({ kind: 'updated', keeperName, groupId })
      })
    }
    await act(async () => { fireEvent.click(submit()) })
    expect(transport.saveGroup).toHaveBeenCalledTimes(1)
    expect(transport.setKeeperGroup).toHaveBeenCalledTimes(step === 'group' ? 0 : 1)
    expect(transport.savePatch).not.toHaveBeenCalled()
    expect(q('pb-preset-sheet-error')?.textContent).toContain(step === 'group' ? '그룹 생성 1개' : 'Keeper 배정 1명')
    act(() => { resourceCache.clearAll() })
  })

  it('stops applying a preset when someone else just created its group', async () => {
    const transport = makeMockTransport([])
    vi.mocked(transport.saveGroup).mockResolvedValueOnce(ok({
      kind: 'validation_failure', reason: 'Group already exists',
    }))
    await mountRack(makeFixtureSnapshot(), { transport })
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply', 'pb-preset-sheet-submit']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    expect(transport.saveGroup).toHaveBeenCalledTimes(1)
    expect(transport.saveGroup).toHaveBeenCalledWith(expect.objectContaining({ createOnly: true }))
    expect(transport.setKeeperGroup).not.toHaveBeenCalled()
    expect(transport.savePatch).not.toHaveBeenCalled()
    expect(q('pb-preset-sheet-error')?.textContent).toContain('Group already exists')
  })

  it('previews and applies the server document with the existing preset role workflow', async () => {
    const original = shippedPresetTemplates.find((template) => template.templateId === 'preset-starter-handoff')!
    const template: PatchbayTemplate = { ...original, patch: { ...original.patch, cables: [{
      ...original.patch.cables[0]!, id: 'server-new-wiring', fromJack: 'domain:tasks.out.task_created',
    }] } }
    const savedCalls: Array<{ id: string; toml: string }> = []
    const transport = makeMockTransport(savedCalls)
    await mountRack({ ...blankRackSnapshot(), templates: [template] }, { transport })
    await openPresetMenu()
    expect(templateItem(template.templateId)).toBeNull() // one catalog card, not a second plain-template card
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-starter-handoff"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-apply"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="pb-preset-sheet"]')).not.toBeNull()
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-sheet-submit"]') as HTMLButtonElement)
    })
    expect(savedCalls).toHaveLength(1)
    expect(savedCalls[0]!.toml).toContain('id = "server-new-wiring"')
    expect(savedCalls[0]!.toml).toContain('from = "domain:tasks.out.task_created"')
    expect(savedCalls[0]!.toml).toContain('enabled = false')
    expect(savedCalls[0]!.toml).not.toContain('reject-to-builder')
  })

  /* ── An unsaved patch outlives the rack ─────────────────────────── */

  const leaveRack = async () => {
    await act(async () => {
      render(null, { container })
    })
  }
  const q = (testId: string) => container.querySelector<HTMLElement>(`[data-testid="${testId}"]`)
  const saveButton = () => container.querySelector('[data-testid="patchbay-save-btn"]') as HTMLButtonElement
  const patchSelect = () => container.querySelector('[data-testid="patchbay-patch-select"]') as HTMLSelectElement
  const connectByDrag = async () => {
    await dragCableOutOf(OUT_JACK)
    await act(async () => {
      fireEvent.pointerUp(jackEl(IN_JACK)!, pointerAt(320, 350))
    })
  }

  it('lets a member change their own patch but only copy a preset over another person’s id', async () => {
    const starter = shippedPresetTemplates.find(t => t.templateId === 'preset-starter-handoff')!
    const other = { ...starter.patch, revision: 'theirs',
      access: { editable: false, deletable: false, owner: { id: 'user-2', mine: false } } }
    const mine = { ...blankRackSnapshot().patches[0]!,
      access: { editable: true, deletable: true, owner: { id: 'user-1', mine: true } } }
    const transport = makeMockTransport([])
    await mountRack({ ...makeFixtureSnapshot(), patches: [other, mine] }, { transport, isAdmin: false })
    const click = (id: string) => act(async () => { fireEvent.click(q(id)!) })
    expect(patchSelect().value).toBe(other.id)
    expect(q('pb-mode-toggle')).toBeNull()
    expect(q('patchbay-delete-btn')).toBeNull()
    expect((q('patchbay-toggle-enabled') as HTMLButtonElement).disabled).toBe(true)
    await act(async () => { fireEvent.change(patchSelect(), { target: { value: mine.id } }) })
    await click('patchbay-toggle-enabled')
    await click('patchbay-save-btn')
    expect(transport.savePatch).toHaveBeenCalledWith(mine.id, expect.any(String), false, mine.revision)
    await click('pb-preset-menu-btn')
    await click(`pb-preset-${starter.templateId}`)
    await click('pb-preset-apply')
    expect(q('pb-preset-mode-overwrite')).toBeNull()
    await click('pb-preset-sheet-submit')
    const [copyId, copy, creating, revision] = vi.mocked(transport.savePatch).mock.calls[1]!
    expect(vi.mocked(transport.savePatch).mock.calls.some(([id]) => id === other.id)).toBe(false)
    expect(copyId).not.toBe(other.id)
    expect(creating).toBe(true)
    expect(revision).toBeUndefined()
    expect(parseToml(copy)).toMatchObject({ patch: { enabled: false } })
    expect(transport.deletePatch).not.toHaveBeenCalled()
  })

  it('allows an operator to delete a read-only patch only after confirmation, with its revision', async () => {
    const patch = { ...blankRackSnapshot().patches[0]!,
      access: { editable: false, deletable: true, owner: { id: 'user-2', mine: false } } }
    const transport = makeMockTransport([])
    await mountRack({ ...blankRackSnapshot(), patches: [patch] }, { transport })
    expect(q('pb-mode-toggle')).toBeNull()
    expect((q('patchbay-toggle-enabled') as HTMLButtonElement).disabled).toBe(true)
    const remove = () => act(async () => { fireEvent.click(q('patchbay-delete-btn')!) })
    await remove()
    expect(transport.deletePatch).not.toHaveBeenCalled()
    await remove()
    expect(transport.deletePatch).toHaveBeenCalledWith(patch.id, patch.revision)
    expect(transport.savePatch).not.toHaveBeenCalled()
  })

  it('shows the unsaved patch again when the rack is left and reopened, until it is saved', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    await mountRack(blankRackSnapshot(), { savedCalls })
    expect(leavePage()).toBe(false)
    await connectByDrag()
    expect(cableCount()).toBe(1)
    expect(leavePage()).toBe(true)

    await leaveRack()
    expect(leavePage()).toBe(true)
    await mountRack(blankRackSnapshot(), { savedCalls })
    expect(patchSelect().value).toBe('blank-rack')
    expect(cableCount()).toBe(1)
    expect(saveButton().disabled).toBe(false)
    expect(saveButton().textContent).toContain('*')

    await act(async () => {
      fireEvent.click(saveButton())
    })
    await waitFor(() => {
      expect(savedCalls).toHaveLength(1)
    })
    expect(savedCalls[0]!.toml).toContain(`from = "${OUT_JACK}"`)
    expect(leavePage()).toBe(false)

    // Saved: reopening shows what the workspace holds.
    await leaveRack()
    await mountRack(blankRackSnapshot())
    expect(cableCount()).toBe(0)
    expect(saveButton().disabled).toBe(true)
  })

  it('brings back a patch that was never saved as a new one', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    const noPatches: PatchbaySnapshot = { ...makeFixtureSnapshot(), patches: [] }
    await mountRack(noPatches)
    await connectByDrag()
    expect(patchSelect().value).toBe('patch-1')

    await leaveRack()
    await mountRack(noPatches, { savedCalls })
    expect(patchSelect().value).toBe('patch-1')
    expect(cableCount()).toBe(1)
    await act(async () => {
      fireEvent.click(saveButton())
    })
    await waitFor(() => {
      expect(savedCalls).toHaveLength(1)
    })
    expect(savedCalls[0]!.id).toBe('patch-1')
  })

  it('keeps the unsaved patch through the load that follows reopening and through a refresh, until the reader drops it', async () => {
    const transport: PatchbayTransport = {
      ...makeMockTransport([]),
      loadSnapshot: vi.fn(async () => ok(blankRackSnapshot())),
    }
    const mountLoading = async (refreshToken: number) => {
      await act(async () => {
        render(h(PatchbayRack, { isAdmin: true, canWrite: true, transport, refreshToken }), { container })
      })
      await waitFor(() => {
        expect(chassisEl().getAttribute('data-loading')).toBe('false')
      })
    }
    await mountLoading(0)
    await connectByDrag()
    expect(cableCount()).toBe(1)

    await leaveRack()
    await mountLoading(0)
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(2)
    expect(cableCount()).toBe(1)
    expect(saveButton().disabled).toBe(false)
    // The rack around the patch is the one just loaded.
    expect(container.querySelector('[data-testid="pb-mod-group-builders"]')).not.toBeNull()

    // A refresh reads the list again and leaves the edits where they are.
    // Toasts expire and the shell keeps only the last few, so the check reads
    // the ones pushed after this point by id.
    const toastMark = Math.max(0, ...shellToasts.peek().map((t) => t.id))
    await mountLoading(1)
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(3)
    expect(cableCount()).toBe(1)
    expect(leavePage()).toBe(true)
    expect(
      shellToasts.peek().filter((t) => t.id > toastMark).map((t) => t.message).join(' '),
    ).toContain('저장하지 않은 변경은 그대로')

    // The reader drops them: the stored patch is back and nothing is held.
    await act(async () => {
      fireEvent.click(q('patchbay-revert-btn')!)
    })
    expect(q('patchbay-unsaved-save')).toBeNull()
    await act(async () => {
      fireEvent.click(q('patchbay-unsaved-discard')!)
    })
    expect(cableCount()).toBe(0)
    expect(q('patchbay-unsaved-ask')).toBeNull()
    expect(q('patchbay-revert-btn')).toBeNull()
    expect(leavePage()).toBe(false)
    await leaveRack()
    await mountLoading(1)
    expect(cableCount()).toBe(0)
  })

  /* ── The server says the patchbay changed ───────────────────────── */

  const patchbayChanged = (): ObserverFrame => ({
    id: null,
    event: 'message',
    raw: '',
    data: { type: 'workspace_dataset_changed', dataset: 'patchbay', ts_unix: 1_700_000_200 },
  })
  const storedWithCable = (): PatchbaySnapshot => {
    const base = blankRackSnapshot()
    return {
      ...base,
      patches: [{
        ...base.patches[0]!,
        cables: [{
          id: 'stored-cable',
          fromJack: OUT_JACK,
          toJack: IN_JACK,
          wake: 'NOW',
          whenFilter: 'any',
          excludeActor: false,
          gate: null,
        }],
      }],
    }
  }
  /** Mounts a loading rack whose observer frames, reconnects and gaps the
   *  test sends. The first read answers `first`; each read after it answers
   *  what `next` holds. */
  async function mountListening(
    first: PatchbaySnapshot,
    next: { current: PatchbaySnapshot },
    onShownPatchChange?: (patchId: string | null) => void,
  ) {
    const frameListeners = new Set<ObserverListener>()
    const reconnectListeners = new Set<() => void>()
    const resyncListeners = new Set<(reason: string) => void>()
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      frameListeners.add(listener)
      return () => { frameListeners.delete(listener) }
    })
    vi.spyOn(observer, 'subscribeObserverReconnect').mockImplementation((listener) => {
      reconnectListeners.add(listener)
      return () => { reconnectListeners.delete(listener) }
    })
    vi.spyOn(observer, 'subscribeObserverResync').mockImplementation((listener) => {
      resyncListeners.add(listener)
      return () => { resyncListeners.delete(listener) }
    })
    const synced = vi.spyOn(observer, 'markViewSynced').mockImplementation(() => {})
    let reads = 0
    const transport: PatchbayTransport = {
      ...makeMockTransport([]),
      loadSnapshot: vi.fn(async () => {
        reads += 1
        return ok(reads === 1 ? first : next.current)
      }),
    }
    await act(async () => {
      render(h(PatchbayRack, { isAdmin: true, canWrite: true, transport, onShownPatchChange }), { container })
    })
    await waitFor(() => {
      expect(chassisEl().getAttribute('data-loading')).toBe('false')
    })
    const send = async (frame: ObserverFrame) => {
      await act(async () => {
        for (const listener of frameListeners) listener(frame)
      })
    }
    const reconnect = async () => {
      await act(async () => {
        for (const listener of reconnectListeners) listener()
      })
    }
    const resync = async () => {
      await act(async () => {
        for (const listener of resyncListeners) listener('gap')
      })
    }
    return { transport, send, reconnect, resync, synced }
  }

  it('keeps the draft but withdraws its save when the server withdraws edit access', async () => {
    const snapshot = blankRackSnapshot()
    const initial = snapshot.patches[0]!
    const withAccess = (editable: boolean) => ({
      ...snapshot, patches: [{ ...initial, access: { editable, deletable: false, owner: null } }],
    })
    const next = { current: withAccess(false) }
    const { send, transport } = await mountListening(withAccess(true), next)
    await act(async () => { fireEvent.click(q('patchbay-toggle-enabled')!) })
    expect(saveButton().disabled).toBe(false)
    await send(patchbayChanged())
    await waitFor(() => expect(saveButton().disabled).toBe(true))
    await act(async () => { fireEvent.click(saveButton()) })
    expect(transport.savePatch).not.toHaveBeenCalled()
    next.current = withAccess(true)
    await send(patchbayChanged())
    await waitFor(() => expect(saveButton().disabled).toBe(false))
    await act(async () => { fireEvent.click(saveButton()) })
    const [id, toml, create, revision] = vi.mocked(transport.savePatch).mock.calls[0]!
    expect([id, create, revision]).toEqual([initial.id, false, initial.revision])
    expect(parseToml(toml)).toMatchObject({ patch: { enabled: false } })
  })

  it('keeps a missing original selected and its edits copyable, without borrowing its old rights', async () => {
    const snapshot = blankRackSnapshot()
    const original = { ...snapshot.patches[0]!, access: { editable: true, deletable: true, owner: null } }
    const other = { ...original, id: 'other', name: 'other' }
    const next: { current: PatchbaySnapshot } = { current: { ...snapshot, patches: [other] } }
    const shown = vi.fn()
    const copy = vi.spyOn(clipboard, 'copyToClipboard').mockResolvedValue(true)
    const { send, transport } = await mountListening({ ...snapshot, patches: [original, other] }, next, shown)
    const click = (button: Element) => act(async () => { fireEvent.click(button) })
    await click(powerButton())
    await click(q('patchbay-delete-btn')!)
    expect(saveButton().disabled).toBe(false)
    await send(patchbayChanged())
    await waitFor(() => expect(shown).toHaveBeenLastCalledWith(null))
    expect(patchSelect().value).toBe(original.id)
    expect(powerButton().disabled).toBe(true)
    expect(saveButton().disabled).toBe(true)
    expect(q('patchbay-delete-btn')).toBeNull()
    await click(saveButton())
    await click(q('pb-bar-state')!.querySelector('[data-testid="patchbay-unsaved-copy"]')!)
    expect(parseToml(copy.mock.calls[0]![0])).toMatchObject({ patch: { name: original.name, enabled: false } })
    await choosePatch(other.id)
    expect(q('patchbay-unsaved-save')).toBeNull()
    expect(q('pb-bar-state')!.contains(q('patchbay-unsaved-copy'))).toBe(false)
    await click(q('patchbay-unsaved-ask')!.querySelector('[data-testid="patchbay-unsaved-copy"]')!)
    expect(copy.mock.calls[1]![0]).toBe(copy.mock.calls[0]![0])
    await click(q('patchbay-unsaved-cancel')!)
    expect(leavePage()).toBe(true)
    expect(transport.savePatch).not.toHaveBeenCalled()
    expect(transport.deletePatch).not.toHaveBeenCalled()

    next.current = { ...snapshot, patches: [other, { ...original, revision: 'newer' }] }
    await send(patchbayChanged())
    await waitFor(() => expect(saveButton().disabled).toBe(false))
    expect(patchSelect().value).toBe(original.id)
    expect(q('patchbay-unsaved-copy')).toBeNull()
    expect(powerButton().getAttribute('aria-checked')).toBe('false')
    expect(q('patchbay-delete-btn')?.dataset.confirm).toBe('false')
    await click(saveButton())
    expect(transport.savePatch).toHaveBeenCalledWith(original.id, copy.mock.calls[0]![0], false, original.revision)
  })

  it('keeps an open name field copyable without applying the edit after a withdrawal', async () => {
    const snapshot = blankRackSnapshot()
    const withAccess = (editable: boolean) => ({
      ...snapshot, patches: [{ ...snapshot.patches[0]!, access: { editable, deletable: false, owner: null } }],
    })
    const next = { current: withAccess(false) }
    const { send, transport } = await mountListening(withAccess(true), next)
    await act(async () => { fireEvent.click(q('patchbay-rename-btn')!) })
    const field = q('patchbay-rename-name') as HTMLInputElement
    await act(async () => { fireEvent.input(field, { target: { value: 'proposed name' } }) })
    await send(patchbayChanged())
    await waitFor(() => expect(field.readOnly).toBe(true))
    const form = q('patchbay-rename-form')!
    expect(form.querySelector<HTMLButtonElement>('[type=submit]')!.disabled).toBe(true)
    await act(async () => { fireEvent.submit(form) })
    expect(field.isConnected).toBe(true)
    expect(field.value).toBe('proposed name')
    expect(leavePage()).toBe(false)
    expect(transport.savePatch).not.toHaveBeenCalled()
    next.current = withAccess(true)
    await send(patchbayChanged())
    await waitFor(() => expect(field.readOnly).toBe(false))
    await act(async () => { fireEvent.submit(form) })
    await act(async () => { fireEvent.click(saveButton()) })
    const [, toml] = vi.mocked(transport.savePatch).mock.calls[0]!
    expect(parseToml(toml)).toMatchObject({ patch: { name: 'proposed name' } })
  })

  it('uses the current owner to decide whether a dirty patch can take approval rules', async () => {
    const snapshot = blankRackSnapshot()
    const withOwner = (owner: { id: string; mine: boolean } | null): PatchbaySnapshot => ({
      ...snapshot, configuredKeeperNames: ['b-1'],
      outsideTextPolicy: { readable: true, problems: [], writers: ['guest'], effects: ['runs_code'] },
      patches: [{ ...snapshot.patches[0]!, access: { editable: true, deletable: true, owner } }],
    })
    const next = { current: withOwner({ id: 'user-1', mine: true }) }
    const { send } = await mountListening(withOwner(null), next)
    const add = () => within(container).queryByRole<HTMLButtonElement>('button', { name: '승인 규칙 추가' })
    await act(async () => { fireEvent.click(powerButton()) })
    expect(add()?.disabled).toBe(false)
    await send(patchbayChanged())
    await waitFor(() => expect(add()).toBeNull())
    expect(saveButton().disabled).toBe(false)
    next.current = withOwner(null)
    await send(patchbayChanged())
    await waitFor(() => expect(add()?.disabled).toBe(false))
    expect(powerButton().getAttribute('aria-checked')).toBe('false')
  })

  it('waits for the first listing before a restored draft can write its original', async () => {
    const snapshot = blankRackSnapshot()
    const original = { ...snapshot.patches[0]!, access: { editable: true, deletable: true, owner: null } }
    keepUnsavedPatch({ ...original, enabled: false }, false)
    const transport = makeMockTransport([])
    let finish!: () => void
    const pending = new Promise<void>((resolve) => { finish = resolve })
    vi.mocked(transport.loadSnapshot).mockImplementationOnce(async () => {
      await pending
      return ok({ ...snapshot, patches: [original] })
    })
    await act(async () => {
      render(h(PatchbayRack, { isAdmin: true, canWrite: true, transport }), { container })
    })
    expect(patchSelect().value).toBe(original.id)
    expect(saveButton().disabled).toBe(true)
    expect(q('patchbay-delete-btn')).toBeNull()
    await act(async () => { fireEvent.click(saveButton()) })
    expect(transport.savePatch).not.toHaveBeenCalled()
    await act(async () => { finish() })
    await waitFor(() => expect(saveButton().disabled).toBe(false))
    await act(async () => { fireEvent.click(saveButton()) })
    expect(transport.savePatch).toHaveBeenCalledWith(original.id, expect.any(String), false, original.revision)
  })

  it.each(['empty', 'failed'])('can copy a restored draft without a second patch (%s listing)', async outcome => {
    const original = blankRackSnapshot().patches[0]!
    keepUnsavedPatch({ ...original, enabled: false, access: { editable: true, deletable: true, owner: null } }, false)
    const empty = { ...blankRackSnapshot(), patches: [] }
    const transport = makeMockTransport([])
    vi.mocked(transport.loadSnapshot).mockResolvedValueOnce(outcome === 'empty' ? ok(empty)
      : err({ kind: 'network', status: 0, code: 'network', message: 'offline', retryable: true }))
    const copy = vi.spyOn(clipboard, 'copyToClipboard').mockResolvedValue(true)
    await act(async () => {
      render(h(PatchbayRack, { isAdmin: true, canWrite: true, transport }), { container })
    })
    await waitFor(() => expect(chassisEl().getAttribute('data-loading')).toBe('false'))
    expect(patchSelect().value).toBe(original.id)
    expect(patchSelect().disabled).toBe(true)
    expect(q('pb-bar-state')?.textContent).toContain(outcome === 'empty' ? '목록에 원본이 없습니다' : '목록을 읽지 못했습니다')
    expect(saveButton().disabled).toBe(true)
    expect(q('patchbay-unsaved-ask')).toBeNull()
    await act(async () => { fireEvent.click(q('patchbay-unsaved-copy')!) })
    expect(parseToml(copy.mock.calls[0]![0])).toMatchObject({ patch: { name: original.name, enabled: false } })
    expect(leavePage()).toBe(true)
    expect(transport.savePatch).not.toHaveBeenCalled()
    expect(transport.deletePatch).not.toHaveBeenCalled()
  })

  it('withdraws a selected preset overwrite when its original leaves the listing', async () => {
    const snapshot = blankRackSnapshot()
    const starter = shippedPresetTemplates.find(t => t.templateId === 'preset-starter-handoff')!
    const original = { ...starter.patch, revision: 'seen', access: { editable: true, deletable: true, owner: null } }
    const { send, transport } = await mountListening({ ...snapshot, patches: [original] }, { current: snapshot })
    const click = (id: string) => act(async () => { fireEvent.click(q(id)!) })
    await click('pb-preset-menu-btn')
    await click(`pb-preset-${starter.templateId}`)
    await click('pb-preset-apply')
    await click('pb-preset-mode-overwrite')
    expect((q('pb-preset-mode-overwrite') as HTMLInputElement).checked).toBe(true)
    await send(patchbayChanged())
    await waitFor(() => expect(q('pb-preset-mode-overwrite')).toBeNull())
    await click('pb-preset-sheet-submit')
    expect(transport.savePatch).toHaveBeenCalledTimes(1)
    const [id, toml, creating, revision] = vi.mocked(transport.savePatch).mock.calls[0]!
    expect(id).not.toBe(original.id)
    expect([creating, revision]).toEqual([true, undefined])
    expect(parseToml(toml)).toMatchObject({ patch: { enabled: false } })
  })

  it.each(['missing', 'denied', 'replaced', 'unreadable', 'unchanged'] as const)(
    'rechecks a preset overwrite between group writes when the original is %s',
    async (change) => {
      const snapshot = blankRackSnapshot()
      const original = { ...snapshot.patches[0]!, id: 'preset-it-studio',
        access: { editable: true, deletable: true, owner: null } }
      const first = { ...snapshot, patches: [original] }
      const next: { current: PatchbaySnapshot } = { current: {
        ...snapshot, patches: change === 'missing' ? [] : [{
          ...original,
          revision: change === 'replaced' ? 'changed' : original.revision,
          access: { ...original.access, editable: change !== 'denied' },
        }],
      } }
      const { send, transport } = await mountListening(first, next)
      let finish!: () => void
      const pending = new Promise<void>((resolve) => { finish = resolve })
      vi.mocked(transport.saveGroup).mockImplementationOnce(async input => {
        await pending
        return ok({ kind: 'saved', group: {
          ...input, members: [], outJacks: [], checks: [], checkRuns: null, requiredIdentities: [],
        } })
      })
      for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply',
        'pb-preset-mode-overwrite', 'pb-preset-sheet-submit']) {
        await act(async () => { fireEvent.click(q(id)!) })
      }
      expect(transport.saveGroup).toHaveBeenCalledTimes(1)
      if (change === 'unreadable') {
        vi.mocked(transport.loadSnapshot).mockResolvedValueOnce(err({
          kind: 'network', status: 0, code: 'network', message: 'offline', retryable: true,
        }))
      }
      await send(patchbayChanged())
      // Access returning before the receipt cannot authorize the rest of a stopped apply.
      next.current = first
      await send(patchbayChanged())
      await act(async () => { finish() })
      if (change === 'unchanged') {
        expect(transport.savePatch).toHaveBeenCalledWith(original.id, expect.any(String), false, original.revision)
        return
      }
      expect(transport.saveGroup).toHaveBeenCalledTimes(1)
      expect(transport.setKeeperGroup).not.toHaveBeenCalled()
      expect(transport.savePatch).not.toHaveBeenCalled()
      expect(q('pb-preset-sheet-error')?.textContent).toContain('그룹 생성 1개')
      if (change === 'unreadable') expect(q('pb-preset-sheet-error')?.textContent).toContain('목록을 읽지 못해')
      expect((q('pb-preset-mode-new') as HTMLInputElement).checked).toBe(true)
    },
  )

  it('drops a pending deletion when permission is withdrawn even if the revision is unchanged', async () => {
    const snapshot = blankRackSnapshot()
    const withAccess = (deletable: boolean) => ({
      ...snapshot, patches: [{ ...snapshot.patches[0]!, access: { editable: false, deletable, owner: null } }],
    })
    const next = { current: withAccess(false) }
    const { send, transport } = await mountListening(withAccess(true), next)
    const remove = () => act(async () => { fireEvent.click(q('patchbay-delete-btn')!) })
    await remove()
    await send(patchbayChanged())
    await waitFor(() => expect(q('patchbay-delete-btn')).toBeNull())
    next.current = withAccess(true)
    await send(patchbayChanged())
    await waitFor(() => expect(q('patchbay-delete-btn')).not.toBeNull())
    await remove()
    expect(transport.deletePatch).not.toHaveBeenCalled()
    await remove()
    expect(transport.deletePatch).toHaveBeenCalledWith('blank-rack', snapshot.patches[0]!.revision)
  })

  it('keeps dirty edits but requires a new delete confirmation after a refresh withdraws permission', async () => {
    const snapshot = blankRackSnapshot()
    const patch = snapshot.patches[0]!
    const withAccess = (deletable: boolean) => ({
      ...snapshot, patches: [{ ...patch, access: { editable: deletable, deletable, owner: null } }],
    })
    const transport = makeMockTransport([])
    const initialSnapshot = withAccess(true)
    const rack = (refreshToken: number) => h(PatchbayRack, {
      initialSnapshot, isAdmin: true, canWrite: true, transport, refreshToken,
    })
    const remove = () => act(async () => { fireEvent.click(q('patchbay-delete-btn')!) })
    const refresh = async (token: number, deletable: boolean) => {
      vi.mocked(transport.loadSnapshot).mockResolvedValueOnce(ok(withAccess(deletable)))
      await act(async () => { render(rack(token), { container }) })
      await waitFor(() => expect(chassisEl().getAttribute('data-loading')).toBe('false'))
    }
    await act(async () => { render(rack(0), { container }) })
    await act(async () => { fireEvent.click(q('patchbay-toggle-enabled')!) })
    await remove()
    await refresh(1, false)
    expect(q('patchbay-delete-btn')).toBeNull()
    await refresh(2, true)
    expect(saveButton().disabled).toBe(false)
    await remove()
    expect(transport.deletePatch).not.toHaveBeenCalled()
    await remove()
    expect(transport.deletePatch).toHaveBeenCalledWith(patch.id, patch.revision)
  })

  it('lights a cable from the turn that took its row until a read says the turn ended', async () => {
    const snapshot = makeFixtureSnapshot()
    const patch = snapshot.patches[0]!
    const withTurns = (turns: PatchbayPatch['cables'][number]['turns']): PatchbaySnapshot => ({
      ...snapshot,
      patches: [{
        ...patch,
        cables: patch.cables.map((cable) => ({ ...cable, turns: cable.id === 'gate-to-review' ? turns : [] })),
      }],
    })
    const next = { current: withTurns([]) }
    const { transport, send } = await mountListening(
      withTurns([{ keeperName: 'reviewer-1', startedAt: Date.now() / 1000 - 150 }]), next)
    const lit = () => [...container.querySelectorAll<SVGGElement>('[data-at-work="true"]')].map((el) => el.dataset.cableId)
    const sayChanged = () => send(patchbayChanged())
    expect(lit()).toEqual(['gate-to-review'])
    expect(container.querySelector('[data-testid="patchbay-cable-gate-to-review"] .pb-cable-hit')?.getAttribute('aria-label'))
      .toContain('지금 작업 중: reviewer-1(2분째)')

    await sayChanged()
    await waitFor(() => { expect(lit()).toEqual([]) })

    // Whether that turn still runs is not known while the server does not answer.
    next.current = withTurns([{ keeperName: 'reviewer-1', startedAt: Date.now() / 1000 }])
    await sayChanged()
    await waitFor(() => { expect(lit()).toEqual(['gate-to-review']) })
    vi.mocked(transport.loadSnapshot).mockResolvedValueOnce(
      err({ kind: 'network', status: 0, code: 'network', message: 'offline', retryable: true }))
    await sayChanged()
    await waitFor(() => { expect(lit()).toEqual([]) })
  })

  it.each(['mount', 'refresh'])('rereads a change received during the %s request', async (phase) => {
    const listeners = new Set<ObserverListener>()
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      listeners.add(listener)
      return () => { listeners.delete(listener) }
    })
    const first = storedWithCable()
    let release: () => void = () => {}
    const held = new Promise<void>((resolve) => { release = resolve })
    // A concurrent Relay subscriber shares the in-flight response, even after a change.
    let settled = false
    const transport: PatchbayTransport = {
      ...makeMockTransport([]),
      loadSnapshot: vi.fn(async () => {
        if (settled) return ok(first)
        await held
        settled = true
        return ok(first)
      }),
    }
    const rack = (refreshToken: number) => h(PatchbayRack, {
      isAdmin: true, canWrite: true, transport, refreshToken,
      initialSnapshot: phase === 'refresh' ? first : undefined,
    })
    await act(async () => { render(rack(0), { container }) })
    if (phase === 'refresh') await act(async () => { render(rack(1), { container }) })
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(1)
    await act(async () => {
      for (const listener of listeners) listener(patchbayChanged())
      release()
    })
    await waitFor(() => expect(chassisEl().getAttribute('data-loading')).toBe('false'))
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(2)
  })

  it('rereads a change during the lookup for a free patch id without losing edits', async () => {
    const listeners = new Set<ObserverListener>()
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      listeners.add(listener)
      return () => { listeners.delete(listener) }
    })
    let release: () => void = () => {}
    const held = new Promise<void>((resolve) => { release = resolve })
    const listed = { ...storedWithCable(), patches: [] }
    const transport: PatchbayTransport = {
      ...makeRecordingTransport([], { refusals: 1 }),
      loadSnapshot: vi.fn()
        .mockImplementationOnce(async () => { await held; return ok(listed) })
        .mockImplementation(async () => ok(listed)),
    }
    await mountRack(listed, { transport })
    await connectByDrag()
    await act(async () => { fireEvent.click(saveButton()) })
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(1)
    await act(async () => {
      for (const listener of listeners) listener(patchbayChanged())
      release()
    })
    await waitFor(() => expect(patchSelect().value).toBe('patch-2'))
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(2)
    expect(cableCount()).toBe(1)
    expect(saveButton().disabled).toBe(false)
  })

  // The blank rack and a second stored patch with one cable.
  const twoPatches = (): PatchbaySnapshot => {
    const first = blankRackSnapshot()
    const patch = { ...storedWithCable().patches[0]!, id: 'triage', name: '검토 팀' }
    return { ...first, patches: [first.patches[0]!, patch] }
  }

  it('applies a typed name to the newly announced wiring and keeps the server description', async () => {
    const snapshot = twoPatches()
    const other = snapshot.patches[1]!
    const updated = { ...other, description: 'remote description',
      cables: other.cables.map((c) => ({ ...c, toJack: 'keeper:updated.in.inbox' })) }
    const { send, transport } = await mountListening(snapshot, {
      current: { ...snapshot, patches: [snapshot.patches[0]!, updated] },
    })
    await choosePatch(other.id)
    await act(async () => { fireEvent.click(q('patchbay-rename-btn')!) })
    await act(async () => { fireEvent.input(q('patchbay-rename-name')!, { target: { value: 'my title' } }) })
    await send(patchbayChanged())
    await act(async () => { fireEvent.submit(q('patchbay-rename-form')!) })
    await act(async () => { fireEvent.click(saveButton()) })
    const toml = vi.mocked(transport.savePatch).mock.calls[0]![1]
    expect(toml).toContain('name = "my title"')
    expect(toml).toContain('description = "remote description"')
    expect(toml).toContain('to = "keeper:updated.in.inbox"')
    expect(toml).not.toContain(IN_JACK)
  })

  it('does not rename a replacement patch when the original disappears', async () => {
    const { send, transport } = await mountListening(twoPatches(), { current: blankRackSnapshot() })
    await choosePatch('triage')
    await act(async () => { fireEvent.click(q('patchbay-rename-btn')!) })
    await act(async () => { fireEvent.input(q('patchbay-rename-name')!, { target: { value: 'keep for me' } }) })
    await send(patchbayChanged())
    await act(async () => { fireEvent.submit(q('patchbay-rename-form')!) })
    expect(patchSelect().value).toBe('blank-rack')
    expect((q('patchbay-rename-name') as HTMLInputElement).value).toBe('keep for me')
    expect(q('patchbay-error')).not.toBeNull()
    expect(leavePage()).toBe(false)
    expect(transport.savePatch).not.toHaveBeenCalled()
  })

  it.each(['create', 'cancel'] as const)(
    'keeps a typed new patch ID after the server withdraws a preset until %s',
    async (choice) => {
      const initial = { ...twoPatches(), templates: [...shippedPresetTemplates] }
      const { send, transport } = await mountListening(initial, { current: { ...initial, templates: [] } })
      await previewPreset()
      await act(async () => { fireEvent.click(q('patchbay-new-patch-btn')!) })
      const id = () => q('patchbay-new-patch-input') as HTMLInputElement | null
      await act(async () => { fireEvent.input(id()!, { target: { value: 'review-ideas' } }) })
      await send(patchbayChanged())
      await waitFor(() => expect(q('patchbay-error')?.textContent).toContain('프리셋'))
      expect(patchSelect().value).toBe('blank-rack')
      expect(id()?.value).toBe('review-ideas')
      const form = id()!.closest('form')!
      await act(async () => {
        if (choice === 'create') fireEvent.submit(form)
        else fireEvent.click(within(form).getByText('취소'))
      })
      expect(id()).toBeNull()
      expect(patchSelect().value).toBe(choice === 'create' ? 'review-ideas' : 'blank-rack')
      expect(transport.savePatch).not.toHaveBeenCalled()
    },
  )

  it('keeps a typed new patch ID until its form is submitted or cancelled', async () => {
    await mountRack(twoPatches())
    await act(async () => { fireEvent.click(q('patchbay-new-patch-btn')!) })
    await act(async () => {
      fireEvent.input(q('patchbay-new-patch-input')!, { target: { value: 'release-flow' } })
    })
    await choosePatch('triage')
    const field = q('patchbay-new-patch-input') as HTMLInputElement
    expect(field.value).toBe('release-flow')
    expect(document.activeElement).toBe(field)
    await act(async () => { fireEvent.submit(field.closest('form')!) })
    expect(patchSelect().value).toBe('release-flow')
    await choosePatch('triage')
    expect(q('patchbay-unsaved-ask')).not.toBeNull()
  })

  it('keeps a held menu Enter from submitting the group it refocused', async () => {
    const transport = makeMockTransport([])
    await mountRack(blankRackSnapshot(), { transport })
    const openGroup = async () => {
      await act(async () => { fireEvent.click(q('pb-add-menu-btn')!) })
      await act(async () => { fireEvent.click(q('pb-add-group')!) })
    }
    await openGroup()
    const field = within(q('pb-group-form')!).getByLabelText('그룹 ID')
    await act(async () => { fireEvent.input(field, { target: { value: 'release-team' } }) })
    await openGroup()
    expect(document.activeElement).toBe(field)
    // A browser submits the form by default on Enter. The DOM fixture only
    // dispatches the keydown, so check which events retain their default.
    expect(fireEvent.keyDown(field, { key: 'Enter', repeat: true })).toBe(false)
    expect(fireEvent.keyDown(field, { key: 'Enter', repeat: true, isComposing: true })).toBe(true)
    expect(transport.saveGroup).not.toHaveBeenCalled()
    expect(fireEvent.keyDown(field, { key: 'Enter' })).toBe(true)
    await act(async () => { fireEvent.submit(q('pb-group-form')!) })
    expect(vi.mocked(transport.saveGroup).mock.calls.map(([row]) => [row.id, row.createOnly]))
      .toEqual([['release-team', true]])
  })

  it('dismisses only the menu while Escape is held over a group draft', async () => {
    await mountRack(blankRackSnapshot())
    const add = q('pb-add-menu-btn')!
    await act(async () => { fireEvent.click(add) })
    await act(async () => { fireEvent.click(q('pb-add-group')!) })
    const field = within(q('pb-group-form')!).getByLabelText('그룹 이름')
    await act(async () => { fireEvent.input(field, { target: { value: 'release team' } }) })
    await act(async () => { fireEvent.click(add) })
    await act(async () => { fireEvent.keyDown(q('pb-add-group')!, { key: 'Escape' }) })
    expect(q('pb-add-group')).toBeNull()
    await act(async () => { fireEvent.keyDown(add, { key: 'Escape', repeat: true }) })
    expect(q('pb-group-form')?.contains(field)).toBe(true)
    expect((field as HTMLInputElement).value).toBe('release team')
    await act(async () => { fireEvent.keyDown(add, { key: 'Escape' }) })
    expect(q('pb-group-form')).toBeNull()
  })

  it('protects typed group fields and releases that form on loss of admin access', async () => {
    const input = twoPatches()
    const transport = makeMockTransport([])
    await mountRack(input, { transport })
    await act(async () => { fireEvent.click(q('pb-add-menu-btn')!) })
    await act(async () => { fireEvent.click(q('pb-add-group')!) })
    const controls = () => within(q('pb-group-form')!).getAllByRole('textbox') as HTMLInputElement[]
    await act(async () => { fireEvent.input(controls()[1]!, { target: { value: 'release team' } }) })
    await choosePatch('triage')
    expect(controls()[1]!.value).toBe('release team')
    expect(document.activeElement).toBe(controls()[0])
    expect(patchSelect().value).toBe('blank-rack')
    await mountRack(input, { transport, isAdmin: false })
    expect(q('pb-group-form')).toBeNull()
    await choosePatch('triage')
    expect(patchSelect().value).toBe('triage')
    await mountRack(input, { transport, isAdmin: true })
    expect(q('pb-group-form')).toBeNull()
  })

  it.each(['view', 'delete', 'delete in flight'] as const)(
    'resumes a group draft after the rack closes the form on %s',
    async (path) => {
      let release!: () => void
      const held = new Promise<void>((resolve) => { release = resolve })
      const base = makeMockTransport([])
      const transport: PatchbayTransport = {
        ...base,
        deletePatch: async (...args) => { await held; return base.deletePatch(...args) },
      }
      await mountRack(twoPatches(), { transport })
      const click = async (id: string) => { await act(async () => { fireEvent.click(q(id)!) }) }
      const open = async () => {
        await click('pb-add-menu-btn')
        await click('pb-add-group')
      }
      const remove = async () => {
        await click('patchbay-delete-btn')
        await click('patchbay-delete-btn')
      }
      const values = ['qa-team', 'QA', 'review-1, review-2']
      const fields = () => within(q('pb-group-form')!).getAllByRole('textbox') as HTMLInputElement[]
      if (path === 'delete in flight') await remove()
      await open()
      for (const [index, value] of values.entries()) {
        await act(async () => { fireEvent.input(fields()[index]!, { target: { value } }) })
      }
      if (path === 'view') {
        await click('pb-mode-toggle')
      } else {
        if (path === 'delete') await remove()
        await act(async () => { release() })
        expect(patchSelect().value).toBe('triage')
      }
      expect(q('pb-group-form')).toBeNull()
      await startEditing(container)
      await click('pb-add-menu-btn')
      expect(q('pb-add-group')!.textContent).toContain('그룹 초안 계속')
      await click('pb-add-group')
      expect(fields().map((field) => field.value)).toEqual(values)
      await act(async () => { fireEvent.click(within(q('pb-group-form')!).getByText('취소')) })
      await open()
      expect(fields().map((field) => field.value)).toEqual(['', '', ''])
    },
  )

  it('drops a hidden group draft when admin access is lost', async () => {
    const input = twoPatches()
    const transport = makeMockTransport([])
    await mountRack(input, { transport })
    await act(async () => { fireEvent.click(q('pb-add-menu-btn')!) })
    await act(async () => { fireEvent.click(q('pb-add-group')!) })
    const field = () => within(q('pb-group-form')!).getByLabelText('그룹 ID') as HTMLInputElement
    await act(async () => { fireEvent.input(field(), { target: { value: 'qa-team' } }) })
    await act(async () => { fireEvent.click(q('pb-mode-toggle')!) })
    await mountRack(input, { transport, isAdmin: false })
    await mountRack(input, { transport, isAdmin: true })
    await startEditing(container)
    await act(async () => { fireEvent.click(q('pb-add-menu-btn')!) })
    expect(q('pb-add-group')!.textContent).toContain('새 그룹')
    await act(async () => { fireEvent.click(q('pb-add-group')!) })
    expect(field().value).toBe('')
  })

  it.each([false, true])('matches a group save to the hidden group draft (edited %s)', async (edited) => {
    let release!: () => void
    const held = new Promise<void>((resolve) => { release = resolve })
    const base = makeMockTransport([])
    const transport: PatchbayTransport = {
      ...base,
      saveGroup: async (row) => { await held; return base.saveGroup(row) },
    }
    await mountRack(twoPatches(), { transport })
    const click = async (id: string) => { await act(async () => { fireEvent.click(q(id)!) }) }
    await click('pb-add-menu-btn')
    await click('pb-add-group')
    const field = () => within(q('pb-group-form')!).getByLabelText('그룹 ID') as HTMLInputElement
    await act(async () => { fireEvent.input(field(), { target: { value: 'qa-team' } }) })
    await act(async () => { fireEvent.submit(q('pb-group-form')!) })
    if (edited) await act(async () => { fireEvent.input(field(), { target: { value: 'release-team' } }) })
    await click('pb-mode-toggle')
    expect(q('pb-group-form')).toBeNull()
    await act(async () => { release() })
    await startEditing(container)
    await click('pb-add-menu-btn')
    await click('pb-add-group')
    expect(field().value).toBe(edited ? 'release-team' : '')
    expect(vi.mocked(base.saveGroup).mock.calls.map(([row]) => row.id)).toEqual(['qa-team'])
  })

  it('acknowledges the submitted group without erasing new input in the form', async () => {
    let release!: () => void
    const held = new Promise<void>((resolve) => { release = resolve })
    const base = makeMockTransport([])
    const transport: PatchbayTransport = {
      ...base,
      saveGroup: async (row) => { await held; return base.saveGroup(row) },
    }
    await mountRack(twoPatches(), { transport })
    await act(async () => { fireEvent.click(q('pb-add-menu-btn')!) })
    await act(async () => { fireEvent.click(q('pb-add-group')!) })
    const field = (label: string) => within(q('pb-group-form')!).getByLabelText(label) as HTMLInputElement
    await act(async () => { fireEvent.input(field('그룹 ID'), { target: { value: 'delivery-team' } }) })
    await act(async () => { fireEvent.submit(q('pb-group-form')!) })
    await act(async () => { fireEvent.input(field('그룹 이름'), { target: { value: 'new name' } }) })
    await act(async () => { release() })
    expect(field('그룹 이름').value).toBe('new name')
    expect(field('그룹 ID').value).toBe('delivery-team')
    vi.mocked(base.saveGroup).mockResolvedValueOnce(ok({
      kind: 'validation_failure', reason: 'Group delivery-team already exists',
    }))
    await act(async () => { fireEvent.submit(q('pb-group-form')!) })
    expect(field('그룹 이름').value).toBe('new name')
    await act(async () => { fireEvent.input(field('그룹 ID'), { target: { value: 'delivery-team-2' } }) })
    await act(async () => { fireEvent.submit(q('pb-group-form')!) })
    expect(q('pb-group-form')).toBeNull()
    expect(vi.mocked(base.saveGroup).mock.calls.map(([row]) => [row.id, row.name, row.createOnly])).toEqual([
      ['delivery-team', 'delivery-team', true],
      ['delivery-team', 'new name', true],
      ['delivery-team-2', 'new name', true],
    ])
  })

  it.each(['edit', 'cancel', 'continue'] as const)(
    'honours %s while the save before opening another patch is in flight',
    async (choice) => {
      let release!: () => void
      const held = new Promise<void>((resolve) => { release = resolve })
      const writes: Array<{ id: string; toml: string }> = []
      const base = makeMockTransport(writes)
      const transport: PatchbayTransport = {
        ...base,
        savePatch: async (id, toml, createOnly) => {
          await held
          return base.savePatch(id, toml, createOnly)
        },
      }
      await mountRack(twoPatches(), { transport })
      await connectByDrag()
      await choosePatch('triage')
      await act(async () => { fireEvent.click(q('patchbay-unsaved-save')!) })
      if (choice === 'edit') await act(async () => { fireEvent.click(q('pb-wake-AT_TICK')!) })
      if (choice === 'cancel') await act(async () => { fireEvent.click(q('patchbay-unsaved-cancel')!) })
      await act(async () => { release() })
      await waitFor(() => expect(writes).toHaveLength(1))
      expect(writes[0]!.toml).toContain('wake = "now"')
      expect(q('patchbay-unsaved-ask')).toBeNull()
      expect(patchSelect().value).toBe(choice === 'continue' ? 'triage' : 'blank-rack')
      expect(leavePage()).toBe(choice === 'edit')
      if (choice === 'edit') {
        expect(q('pb-wake-AT_TICK')?.getAttribute('aria-pressed')).toBe('true')
        await act(async () => { fireEvent.click(saveButton()) })
        await waitFor(() => expect(writes).toHaveLength(2))
        expect(writes[1]!.toml).toContain('wake = "at_tick"')
      }
    },
  )

  it('keeps typing begun after the move was requested, even if saving has already started', async () => {
    let release!: () => void
    const held = new Promise<void>((resolve) => { release = resolve })
    const base = makeMockTransport([])
    const transport: PatchbayTransport = { ...base, savePatch: async (...args) => {
      await held
      return base.savePatch(...args)
    } }
    await mountRack(twoPatches(), { transport })
    await connectByDrag()
    await act(async () => { fireEvent.click(q('patchbay-rename-btn')!) })
    await choosePatch('triage')
    await act(async () => { fireEvent.click(q('patchbay-unsaved-save')!) })
    await act(async () => { fireEvent.input(q('patchbay-rename-name')!, { target: { value: 'after save' } }) })
    expect(q('patchbay-unsaved-ask')).toBeNull()
    await act(async () => { release() })
    expect(patchSelect().value).toBe('blank-rack')
    expect((q('patchbay-rename-name') as HTMLInputElement).value).toBe('after save')
  })

  it.each(['removed', 'rewired'])('uses the latest patch list after the destination was %s during save', async (change) => {
    const snapshot = twoPatches()
    const destination = snapshot.patches[1]!
    const next = { current: change === 'removed' ? blankRackSnapshot() : {
      ...snapshot, patches: [snapshot.patches[0]!, { ...destination, cables: [] }],
    } }
    const { send, transport } = await mountListening(snapshot, next)
    let release!: () => void
    const held = new Promise<void>((resolve) => { release = resolve })
    vi.mocked(transport.savePatch).mockImplementationOnce(async (id, toml) => {
      await held
      return ok({ kind: 'saved', patch: { ...storedWithCable().patches[0]!, id, toml } })
    })
    await connectByDrag()
    await choosePatch(destination.id)
    await act(async () => { fireEvent.click(q('patchbay-unsaved-save')!) })
    await send(patchbayChanged())
    await act(async () => { release() })
    if (change === 'removed') {
      expect(patchSelect().value).toBe('blank-rack')
      expect(q('patchbay-error')).not.toBeNull()
    } else {
      expect(patchSelect().value).toBe(destination.id)
      expect(cableCount()).toBe(0)
    }
  })

  it('saves a newer edit to the just-created patch without creating it twice', async () => {
    let release!: () => void
    const held = new Promise<void>((resolve) => { release = resolve })
    const requests: Array<{ id: string; toml: string; createOnly: boolean }> = []
    const transport: PatchbayTransport = {
      ...makeMockTransport([]),
      savePatch: async (id, toml, createOnly) => {
        requests.push({ id, toml, createOnly })
        await held
        return ok({ kind: 'saved', patch: { ...storedWithCable().patches[0]!, id, toml } })
      },
    }
    await mountRack(twoPatches(), { transport })
    await makeNewPatch()
    await connectByDrag()
    await choosePatch('triage')
    await act(async () => { fireEvent.click(q('patchbay-unsaved-save')!) })
    expect((q('pb-preset-menu-btn') as HTMLButtonElement).disabled).toBe(true)
    expect((q('pb-walkthrough-menu-btn') as HTMLButtonElement).disabled).toBe(true)
    await act(async () => { fireEvent.click(q('pb-wake-AT_TICK')!) })
    await act(async () => { release() })
    expect(patchSelect().value).toBe(requests[0]!.id)
    expect(saveButton().disabled).toBe(false)
    await act(async () => { fireEvent.click(saveButton()) })
    expect(requests.map(({ id, createOnly }) => [id, createOnly])).toEqual([
      ['patch-1', true], ['patch-1', false],
    ])
    expect(requests[1]!.toml).toContain('wake = "at_tick"')
  })
  it('reads the patches again when the server says the patchbay changed, and on no other dataset', async () => {
    const next = { current: storedWithCable() }
    const { transport, send } = await mountListening(blankRackSnapshot(), next)
    expect(cableCount()).toBe(0)

    await send({ ...patchbayChanged(), data: { type: 'workspace_dataset_changed', dataset: 'machine_live' } })
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(1)

    await send(patchbayChanged())
    await waitFor(() => {
      expect(cableCount()).toBe(1)
    })
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(2)
    // A stored copy is not an edit.
    expect(leavePage()).toBe(false)
  })

  it('reads the clock again with the patches, so a cable that rang between two ticks is drawn 최근 활동', async () => {
    vi.useFakeTimers({ toFake: ['Date'] })
    try {
      const tick = 1_800_000_000
      vi.setSystemTime(tick * 1000)
      const rang = storedWithCable()
      const next = {
        current: {
          ...rang,
          patches: [{
            ...rang.patches[0]!,
            cables: rang.patches[0]!.cables.map((c) => ({ ...c, lastFiredAt: tick + 5.5, lastSubjectKey: 'task-1' })),
          }],
        },
      }
      const { send } = await mountListening(storedWithCable(), next)
      // 5.5 s after the last tick the cable rings and the server says so; the next tick is 4.5 s away.
      vi.setSystemTime((tick + 5.5) * 1000)
      await send(patchbayChanged())
      await waitFor(() => {
        expect(container.querySelector('[data-testid="patchbay-cable-stored-cable"]')?.getAttribute('data-flow-state')).toBe('live')
      })
    } finally {
      vi.useRealTimers()
    }
  })

  it('releases focus and Escape when a live update removes the open module picker', async () => {
    const { send } = await mountListening(storedWithCable(), { current: blankRackSnapshot() })
    const fullscreen = container.querySelector<HTMLButtonElement>('[data-testid="pb-fullscreen-toggle"]')!
    await act(async () => { fireEvent.click(fullscreen) })
    await act(async () => { fireEvent.click(container.querySelector('[data-testid="pb-modules-menu-btn"]')!) })
    expect(container.querySelector('[data-testid="pb-modules-menu"]')?.contains(document.activeElement)).toBe(true)
    await send(patchbayChanged())
    await waitFor(() => expect(container.querySelector('[data-testid="pb-modules-menu-btn"]')).toBeNull())
    expect(document.activeElement).toBe(fullscreen)
    await act(async () => { fireEvent.keyDown(fullscreen, { key: 'Escape' }) })
    expect(fullscreen.getAttribute('aria-pressed')).toBe('false')
  })

  it('remeasures a saved cable when only its source jack changes inside the same module', async () => {
    const first = storedWithCable()
    const patch = first.patches[0]!
    const fromJack = 'domain:tasks.out.task_created'
    const changed = { ...patch, cables: [{ ...patch.cables[0]!, fromJack }] }
    const { send } = await mountListening(first, { current: { ...first, patches: [changed] } })
    await waitFor(() => expect(cableCount()).toBe(1))
    await send(patchbayChanged())
    await waitFor(() => {
      expect(jackEl(fromJack)).not.toBeNull()
      expect(cableCount()).toBe(1)
    })
  })

  it('draws the group of the open preset draft when a new template names a different group', async () => {
    const base = storedWithCable()
    const seed = base.patches[0]!
    const templateId = 'preset-it-studio'
    const snapshot = (toJack: string) => ({
      ...base,
      templates: [{
        templateId,
        patch: { ...seed, id: templateId, cables: [{ ...seed.cables[0]!, toJack }] },
        groups: [],
        card: findPatchbayPreset(templateId)!,
      }],
    })
    const before = 'group:triage.in.dispatch_one'
    const after = 'group:escalation.in.dispatch_one'
    const { send, synced } = await mountListening(snapshot(before), { current: snapshot(after) })
    await act(async () => { fireEvent.click(q('pb-preset-menu-btn')!) })
    await act(async () => { fireEvent.click(q(`pb-preset-${templateId}`)!) })
    expect(jackEl(before)).not.toBeNull()
    synced.mockClear()
    await send(patchbayChanged())
    await waitFor(() => expect(synced).toHaveBeenCalled())
    expect(jackEl(before)).not.toBeNull()
    expect(jackEl(after)).toBeNull()
    expect(cableCount()).toBe(1)
  })

  it('keeps unsaved edits through an announced change and says nothing about it', async () => {
    const next = { current: blankRackSnapshot() }
    const { transport, send } = await mountListening(blankRackSnapshot(), next)
    await connectByDrag()
    expect(cableCount()).toBe(1)
    const toastMark = Math.max(0, ...shellToasts.peek().map((t) => t.id))

    await send(patchbayChanged())
    await waitFor(() => {
      expect(transport.loadSnapshot).toHaveBeenCalledTimes(2)
    })
    expect(cableCount()).toBe(1)
    expect(saveButton().disabled).toBe(false)
    expect(leavePage()).toBe(true)
    expect(shellToasts.peek().filter((t) => t.id > toastMark)).toHaveLength(0)
    forgetUnsavedPatch()
  })

  it('reads once more after a burst, not once per frame', async () => {
    const next = { current: storedWithCable() }
    let release: () => void = () => {}
    const held = new Promise<void>((resolve) => { release = resolve })
    const { transport, send } = await mountListening(blankRackSnapshot(), next)
    const answer = transport.loadSnapshot as ReturnType<typeof vi.fn>
    answer.mockImplementationOnce(async () => {
      await held
      return ok(blankRackSnapshot())
    })

    await send(patchbayChanged())
    await send(patchbayChanged())
    await send(patchbayChanged())
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(2)
    await act(async () => {
      release()
    })
    // The changes heard while the read ran start one read, and it sees the last one.
    await waitFor(() => {
      expect(cableCount()).toBe(1)
    })
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(3)
  })

  it('reads again when the observer stream comes back, and not when it drops', async () => {
    const next = { current: storedWithCable() }
    const { transport, reconnect, resync } = await mountListening(blankRackSnapshot(), next)
    expect(cableCount()).toBe(0)

    await resync()
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(1)
    await reconnect()
    await waitFor(() => {
      expect(cableCount()).toBe(1)
    })
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(2)
  })

  it('tells the observer the view caught up only when a read lands', async () => {
    const next = { current: storedWithCable() }
    const { transport, send, synced } = await mountListening(blankRackSnapshot(), next)
    expect(synced).not.toHaveBeenCalled()

    await send(patchbayChanged())
    await waitFor(() => {
      expect(cableCount()).toBe(1)
    })
    expect(synced).toHaveBeenCalledTimes(1)

    const answer = transport.loadSnapshot as ReturnType<typeof vi.fn>
    answer.mockImplementationOnce(async () =>
      err({ kind: 'server', status: 500, code: null, message: 'read failed', retryable: true }))
    await send(patchbayChanged())
    await waitFor(() => {
      expect(q('patchbay-error')?.textContent).toContain('read failed')
    })
    expect(synced).toHaveBeenCalledTimes(1)
  })

  /* ── Edits are not dropped without a word ───────────────────────── */

  const twoPatchSnapshot = (): PatchbaySnapshot => {
    const base = blankRackSnapshot()
    return { ...base, patches: [base.patches[0]!, { ...base.patches[0]!, id: 'other', name: 'other' }] }
  }
  const choosePatch = async (id: string) => {
    await act(async () => {
      fireEvent.change(patchSelect(), { target: { value: id } })
    })
  }

  describe('outside_text removal on the rack', () => {
    const rule = { keeper: 'b-1', writers: ['guest'], ask: ['runs_code'] }
    const withRules = (outsideText: PatchbayPatch['outsideText']): PatchbaySnapshot => {
      const base = twoPatches()
      return {
        ...base, configuredKeeperNames: ['b-1'],
        outsideTextPolicy: { readable: true, problems: [], writers: ['guest'], effects: ['runs_code'] },
        patches: [{ ...base.patches[0]!, outsideText, revision: JSON.stringify(outsideText ?? []) }, { ...base.patches[1]!, outsideText: [] }],
      }
    }
    const click = async (el: Element) => { await act(async () => { fireEvent.click(el) }) }
    const control = (name: string) => within(container.querySelector<HTMLElement>('.pb-approval')!).getByText(name)
    const remove = async () => click(control('규칙 삭제'))
    const add = async () => {
      for (const name of ['승인 규칙 추가', '초대받은 손님', '코드 실행', '패치에 추가']) await click(control(name))
    }
    const save = async () => {
      expect(saveButton().disabled).toBe(false)
      await click(saveButton())
    }
    const wrote = (t: PatchbayTransport, index = 0) => vi.mocked(t.savePatch).mock.calls[index]![1]
    const rootClear = /^outside_text\s*=\s*\[\]\s*\n\[patch\]/u
    const noClear = (text: string) => expect(text).not.toMatch(/^outside_text\s*=/mu)
    const start = async () => {
      if (q('pb-mode-toggle')?.dataset.mode === 'view') await startEditing(container)
      await click(container.querySelector('.pb-approval summary')!)
    }

    it('inspects the saved choices without turning an unsaved removal into a server change', async () => {
      const first = withRules([rule])
      const transport = makeMockTransport([])
      await mountRack(first, { transport })
      await start()
      await remove()
      await click(control('저장된 승인 범위 보기'))
      const scope = within(container).getByRole('group', { name: '저장된 승인 범위' })
      const choose = async (name: string, value: string) => {
        await act(async () => { fireEvent.change(within(scope).getByRole('combobox', { name }), { target: { value } }) })
      }
      await choose('승인 범위를 볼 Keeper', rule.keeper)
      await choose('승인 범위를 볼 글의 출처', rule.writers[0]!)
      expect(within(scope).getByText('코드 실행').parentElement?.textContent).toContain(first.patches[0]!.id)
      expect(transport.savePatch).not.toHaveBeenCalled()
      await save()
      expect(parseToml(wrote(transport)).outside_text).toEqual([])
    })

    it('saves the replacement rule and cable together, never just the removal', async () => {
      const first = withRules([rule])
      const transport = makeMockTransport([])
      await mountRack(first, { transport })
      await start()
      await remove()
      await click(control('승인 규칙 추가'))
      await click(control('초대받은 손님'))
      const section = container.querySelector<HTMLDetailsElement>('.pb-approval details')!
      const pending = within(section)
      section.open = false
      await save()
      expect(transport.savePatch).not.toHaveBeenCalled()
      expect(section.open).toBe(true)
      expect(document.activeElement).toBe(pending.getByRole('combobox', { description: /패치에 추가/ }))
      await click(control('코드 실행'))
      await connectByDrag()
      await choosePatch(first.patches[1]!.id)
      expect(patchSelect().value).toBe(first.patches[0]!.id)
      expect(q('patchbay-unsaved-discard')).toBeNull()
      await save()
      expect(transport.savePatch).not.toHaveBeenCalled()
      await click(control('패치에 추가'))
      await save()
      expect(transport.savePatch).toHaveBeenCalledOnce()
      expect(parseToml(wrote(transport))).toMatchObject({
        outside_text: [rule], cables: [{ from: OUT_JACK, to: IN_JACK }],
      })
      expect(vi.mocked(transport.savePatch).mock.calls[0]![3]).toBe(first.patches[0]!.revision)
    })

    it('focuses unfinished rule input before asking to discard patch edits', async () => {
      const initial = withRules([rule])
      await mountRack(initial, { transport: makeMockTransport([]) })
      await start()
      await remove()
      await click(control('승인 규칙 추가'))
      await click(control('초대받은 손님'))
      const revert = q('patchbay-revert-btn')!
      await click(revert)
      const panel = within(container.querySelector<HTMLElement>('.pb-approval')!)
      expect(document.activeElement).toBe(panel.getByRole('combobox', { description: /패치에 추가/ }))
      expect(q('patchbay-unsaved-discard')).toBeNull()
      await click(control('취소'))
      await click(revert)
      expect(q('patchbay-unsaved-discard')).not.toBeNull()
    })

    it('lets a user leave a new rule untouched, undo its choices, or explicitly cancel', async () => {
      const first = withRules([])
      const transport = makeMockTransport([])
      await mountRack(first, { transport })
      await start()
      await click(control('승인 규칙 추가'))
      await choosePatch(first.patches[1]!.id)
      expect(patchSelect().value).toBe(first.patches[1]!.id)
      await choosePatch(first.patches[0]!.id)
      await start()
      await click(control('승인 규칙 추가'))
      await click(control('초대받은 손님'))
      await choosePatch(first.patches[1]!.id)
      expect(patchSelect().value).toBe(first.patches[0]!.id)
      await click(control('초대받은 손님'))
      await choosePatch(first.patches[1]!.id)
      expect(patchSelect().value).toBe(first.patches[1]!.id)
      await choosePatch(first.patches[0]!.id)
      await start()
      await click(powerButton())
      await click(control('승인 규칙 추가'))
      await click(control('코드 실행'))
      await click(control('취소'))
      await save()
      expect(transport.savePatch).toHaveBeenCalledOnce()
      expect(parseToml(wrote(transport)).outside_text).toBeUndefined()
    })

    it('restores an unfinished replacement beside the removal after leaving the rack', async () => {
      const initial = withRules([rule])
      const transport = makeMockTransport([])
      await mountRack(initial, { transport })
      await start()
      await remove()
      for (const name of ['승인 규칙 추가', '초대받은 손님', '코드 실행']) await click(control(name))
      await leaveRack()
      await mountRack(initial, { transport })
      await save()
      expect(transport.savePatch).not.toHaveBeenCalled()
      const panel = within(container.querySelector<HTMLElement>('.pb-approval')!)
      expect(panel.getByRole('checkbox', { name: '초대받은 손님', checked: true })).toBeTruthy()
      expect(panel.getByRole('checkbox', { name: '코드 실행', checked: true })).toBeTruthy()
      await click(control('패치에 추가'))
      await save()
      expect(transport.savePatch).toHaveBeenCalledOnce()
      expect(parseToml(wrote(transport)).outside_text).toEqual([rule])
    })

    it('restores just a partial selection without making a clean patch dirty and drops it on session change', async () => {
      const first = withRules([])
      const transport = makeMockTransport([])
      await mountRack(first, { transport })
      await start()
      await click(control('승인 규칙 추가'))
      expect(leavePage()).toBe(false)
      await click(control('코드 실행'))
      await leaveRack()
      expect(leavePage()).toBe(true)
      const saved = { ...first.patches[0]!, enabled: !first.patches[0]!.enabled }
      const mark = Math.max(0, ...shellToasts.peek().map((t) => t.id))
      vi.mocked(transport.loadSnapshot).mockResolvedValueOnce(ok({ ...first, patches: [first.patches[1]!, saved] }))
      await mountRack(undefined, { transport, requestedPatchId: first.patches[1]!.id })
      await waitFor(() => expect(patchSelect().options).toHaveLength(2))
      expect(patchSelect().value).toBe(saved.id)
      const toasts = shellToasts.peek().filter((t) => t.id > mark)
      expect(toasts.map((t) => t.tone)).toEqual(['info'])
      expect(toasts[0]?.message).toContain(saved.name)
      await start()
      expect(powerButton().getAttribute('aria-checked')).toBe(String(saved.enabled))
      const panel = within(container.querySelector<HTMLElement>('.pb-approval')!)
      expect(panel.getByRole('checkbox', { name: '코드 실행', checked: true })).toBeTruthy()
      expect(saveButton().disabled).toBe(true)
      expect((control('패치에 추가') as HTMLButtonElement).disabled).toBe(true)
      await click(control('취소'))
      expect(leavePage()).toBe(false)
      expect(saveButton().disabled).toBe(true)
      await click(control('승인 규칙 추가'))
      await click(control('초대받은 손님'))
      await leaveRack()
      await act(async () => { bumpSessionEpoch() })
      await mountRack(first, { transport })
      await start()
      expect(leavePage()).toBe(false)
      expect(control('승인 규칙 추가')).toBeTruthy()
      expect(transport.savePatch).not.toHaveBeenCalled()
    })

    it('keeps the rule on its saved patch when the link names a missing patch', async () => {
      const first = withRules([])
      const saved = { ...first.patches[0]!, revision: 'reread' }
      const transport = makeMockTransport([])
      keepUnsavedPatch(first.patches[0]!, false, {
        rule: { initialKeeper: rule.keeper, rule }, patchEdited: false,
      })
      const mark = Math.max(0, ...shellToasts.peek().map((t) => t.id))
      vi.mocked(transport.loadSnapshot).mockResolvedValueOnce(ok({ ...first, patches: [first.patches[1]!, saved] }))
      await mountRack(undefined, { transport, requestedPatchId: 'retired' })
      await waitFor(() => expect(patchSelect().options).toHaveLength(2))
      expect(patchSelect().value).toBe(saved.id)
      const errors = shellToasts.peek().filter((t) => t.id > mark && t.tone === 'error')
      expect(errors).toHaveLength(1)
      expect(errors[0]?.message).toContain('retired')
      expect(errors[0]?.message).not.toContain(saved.id)
      await start()
      await click(control('패치에 추가'))
      await save()
      expect(transport.savePatch).toHaveBeenCalledOnce()
      const [id, toml, , revision] = vi.mocked(transport.savePatch).mock.calls[0]!
      expect(id).toBe(saved.id)
      expect(revision).toBe(saved.revision)
      expect(parseToml(toml).outside_text).toEqual([rule])
    })

    it('distinguishes a new draft from a file with the same id created elsewhere', async () => {
      const first = withRules([])
      const other = { ...first.patches[0]!, id: 'fresh', name: 'other tab', revision: 'theirs' }
      const { send, transport } = await mountListening(first, {
        current: { ...first, patches: [...first.patches, other] },
      })
      await click(q('patchbay-new-patch-btn')!)
      const field = q('patchbay-new-patch-input')!
      await act(async () => { fireEvent.input(field, { target: { value: other.id } }) })
      await act(async () => { fireEvent.submit(field.closest('form')!) })
      await start()
      await add()
      await send(patchbayChanged())
      await waitFor(() => expect(transport.loadSnapshot).toHaveBeenCalledTimes(2))
      expect(patchSelect().value).not.toBe(other.id)
      await choosePatch(other.id)
      await click(q('patchbay-unsaved-cancel')!)
      await save()
      expect(vi.mocked(transport.savePatch).mock.calls[0]).toEqual([
        other.id, expect.stringContaining('[[outside_text]]'), true, undefined,
      ])
    })

    it.each(['delete', 'save'] as const)('reads again when a new rule arrives before a %s receipt', async action => {
      const first = withRules([])
      const newer = withRules([rule])
      const { send, transport } = await mountListening(first, { current: newer })
      const { id } = first.patches[0]!
      let finish!: () => void
      const pending = new Promise<void>(resolve => { finish = resolve })
      await start()
      if (action === 'delete') {
        vi.mocked(transport.deletePatch).mockImplementationOnce(async () => {
          await pending
          return ok({ kind: 'deleted', id })
        })
        await click(q('patchbay-delete-btn')!)
        await click(q('patchbay-delete-btn')!)
      } else {
        vi.mocked(transport.savePatch).mockImplementationOnce(async () => {
          await pending
          return ok({ kind: 'saved', patch: { ...first.patches[0]!, enabled: false, revision: 'accepted' } })
        })
        await click(powerButton())
        await save()
      }
      await send(patchbayChanged())
      await waitFor(() => expect(transport.loadSnapshot).toHaveBeenCalledTimes(2))
      await act(async () => { finish() })
      await waitFor(() => expect(transport.loadSnapshot).toHaveBeenCalledTimes(3))
      if (patchSelect().value !== id) await choosePatch(id)
      await click(powerButton())
      await save()
      const latest = vi.mocked(transport.savePatch).mock.calls.at(-1)!
      expect(latest[1]).toContain('[[outside_text]]')
      expect(latest[3]).toBe(newer.patches[0]!.revision)
    })

    it('asks before keeping a practice patch over an edited approval rule', async () => {
      const first = withRules([])
      const transport = makeMockTransport([])
      await mountRack(first, { transport })
      await start()
      await add()
      await click(q('pb-walkthrough-menu-btn')!)
      await click(q('pb-walkthrough-track-basic-handoff')!)
      for (let i = 0; i < 4; i++) await click(q('pb-walkthrough-autofill')!)
      await click(q('pb-walkthrough-keep')!)
      expect(transport.savePatch).not.toHaveBeenCalled()
      await click(q('patchbay-unsaved-cancel')!)
      await save()
      expect(wrote(transport)).toContain('[[outside_text]]')
      expect(vi.mocked(transport.savePatch).mock.calls[0]![3]).toBe(first.patches[0]!.revision)
    })

    it.each(['add', 'cancel'] as const)('keeps a pending rule through an id collision until %s', async action => {
      const snapshot = withRules([])
      const transport = makeMockTransport([])
      const write = vi.mocked(transport.savePatch)
      let finish!: () => void
      const waiting = new Promise<void>(resolve => { finish = resolve })
      write.mockImplementationOnce(async id => {
        await waiting
        return ok({ kind: 'already_exists', id })
      })
      await mountRack({ ...snapshot, patches: [] }, { transport })
      await connectByDrag()
      const taken = patchSelect().value
      vi.mocked(transport.loadSnapshot).mockResolvedValueOnce(ok({
        ...snapshot, patches: [{ ...snapshot.patches[0]!, id: taken, name: 'another file' }],
      }))
      await start()
      await save()
      expect(write.mock.calls[0]).toEqual([taken, expect.any(String), true, undefined])
      await click(control('승인 규칙 추가'))
      await click(control('초대받은 손님'))
      await act(async () => { finish() })
      await waitFor(() => expect(patchSelect().value).not.toBe(taken))
      const free = patchSelect().value
      expect(free).toBeTruthy()
      const section = container.querySelector<HTMLDetailsElement>('.pb-approval details')!
      section.open = false
      await save()
      expect(write).toHaveBeenCalledOnce()
      expect(section.open).toBe(true)
      expect(document.activeElement).toBe(section.querySelector('select'))
      expect(within(section).getByRole('checkbox', { name: '초대받은 손님', checked: true })).toBeTruthy()
      if (action === 'add') {
        await click(control('코드 실행'))
        await click(control('패치에 추가'))
      } else await click(control('취소'))
      await save()
      expect(write.mock.calls.map(([id, , create, base]) => [id, create, base])).toEqual([
        [taken, true, undefined], [free, true, undefined],
      ])
      const written = parseToml(wrote(transport, 1))
      expect(written.cables).toMatchObject([{ from: OUT_JACK, to: IN_JACK }])
      expect(written.outside_text).toEqual(action === 'add' ? [rule] : undefined)
    })

    it.each(['added', 'pending'] as const)('keeps a rule %s during deletion in a create-only draft', async state => {
      const first = withRules([])
      const transport = makeMockTransport([])
      const { id } = first.patches[0]!
      let finish!: () => void
      const pending = new Promise<void>(resolve => { finish = resolve })
      vi.mocked(transport.deletePatch).mockImplementationOnce(async () => {
        await pending
        return ok({ kind: 'deleted', id })
      })
      await mountRack(first, { transport })
      await start()
      await click(q('patchbay-delete-btn')!)
      await click(q('patchbay-delete-btn')!)
      expect(transport.deletePatch).toHaveBeenCalledOnce()
      if (state === 'added') await add()
      else {
        await click(control('승인 규칙 추가'))
        await click(control('초대받은 손님'))
      }
      await act(async () => { finish() })
      expect(leavePage()).toBe(true)
      if (state === 'pending') {
        await save()
        expect(transport.savePatch).not.toHaveBeenCalled()
        await click(control('코드 실행'))
        await click(control('패치에 추가'))
      }
      await save()
      expect(vi.mocked(transport.savePatch).mock.calls[0]).toEqual([id, expect.any(String), true, undefined])
      expect(parseToml(wrote(transport)).outside_text).toEqual([rule])
    })

    it('cancels a delete confirmation when the stored rules change', async () => {
      const first = withRules([])
      const next = { current: withRules([rule]) }
      const { transport, send } = await mountListening(first, next)
      await start()
      await click(q('patchbay-delete-btn')!)
      expect(q('patchbay-delete-btn')?.dataset.confirm).toBe('true')
      await send(patchbayChanged())
      await waitFor(() => expect(q('patchbay-delete-btn')?.dataset.confirm).toBe('false'))
      await click(q('patchbay-delete-btn')!)
      expect(transport.deletePatch).not.toHaveBeenCalled()
      await click(q('patchbay-delete-btn')!)
      expect(transport.deletePatch).toHaveBeenCalledWith(next.current.patches[0]!.id, next.current.patches[0]!.revision)
    })

    it('deletes only the saved revision that a dirty draft started editing', async () => {
      const first = withRules([])
      const next = { current: withRules([rule]) }
      const { transport, send } = await mountListening(first, next)
      vi.mocked(transport.deletePatch).mockResolvedValueOnce(ok({ kind: 'validation_failure', reason: 'changed elsewhere' }))
      await start()
      await click(powerButton())
      await send(patchbayChanged())
      await waitFor(() => expect(transport.loadSnapshot).toHaveBeenCalledTimes(2))
      await click(q('patchbay-delete-btn')!)
      await click(q('patchbay-delete-btn')!)
      expect(transport.deletePatch).toHaveBeenCalledWith(first.patches[0]!.id, first.patches[0]!.revision)
      expect(saveButton().disabled).toBe(false)
      await save()
      expect(vi.mocked(transport.savePatch).mock.calls[0]![3]).toBe(first.patches[0]!.revision)
    })

    it('keeps the editing revision after an announced rule and copies a rejected draft before a fresh read', async () => {
      const first = withRules([rule])
      const next = { current: withRules([rule, { ...rule, ask: ['writes_outside'] }]) }
      const { transport, send } = await mountListening(first, next)
      const copy = vi.spyOn(clipboard, 'copyToClipboard').mockResolvedValue(true)
      vi.mocked(transport.savePatch).mockResolvedValueOnce(ok({ kind: 'validation_failure', reason: 'changed elsewhere' }))
      await click(powerButton())
      await send(patchbayChanged())
      await waitFor(() => expect(transport.loadSnapshot).toHaveBeenCalledTimes(2))
      await save()
      const firstCall = vi.mocked(transport.savePatch).mock.calls[0]!
      expect(firstCall.slice(2)).toEqual([false, first.patches[0]!.revision])
      expect(q('patchbay-error')?.textContent).toContain('changed elsewhere')
      expect(leavePage()).toBe(true)
      await click(q('patchbay-revert-btn')!)
      await click(q('patchbay-unsaved-copy')!)
      expect(copy).toHaveBeenCalledWith(firstCall[1])
      expect(leavePage()).toBe(true)
      next.current = withRules([rule, rule, rule])
      await click(q('patchbay-unsaved-discard')!)
      expect(transport.loadSnapshot).toHaveBeenCalledTimes(3)
      expect(leavePage()).toBe(false)
      await leaveRack()
      await mountRack(next.current, { transport })
      expect(saveButton().disabled).toBe(true)
      await click(powerButton())
      await save()
      expect(vi.mocked(transport.savePatch).mock.calls[1]![3]).toBe(next.current.patches[0]!.revision)
      expect(wrote(transport, 1).match(/\[\[outside_text\]\]/gu)).toHaveLength(3)
    })

    it.each(['error', 'edit'] as const)('keeps the draft when discard is interrupted by a read %s', async cause => {
      const initial = withRules([rule])
      const transport = makeMockTransport([])
      let release!: () => void
      const held = new Promise<void>(resolve => { release = resolve })
      vi.mocked(transport.loadSnapshot).mockImplementationOnce(async () => {
        await held
        return cause === 'error'
          ? err({ kind: 'network', status: 0, code: 'network', message: 'offline', retryable: true })
          : ok(withRules([]))
      })
      await mountRack(initial, { transport })
      await click(powerButton())
      await click(q('patchbay-revert-btn')!)
      await click(q('patchbay-unsaved-discard')!)
      if (cause === 'edit') await connectByDrag()
      await act(async () => { release() })
      expect(leavePage()).toBe(true)
      if (cause === 'error') expect(q('patchbay-error')?.textContent).toContain('offline')
      await save()
      expect(vi.mocked(transport.savePatch).mock.calls[0]![3]).toBe(initial.patches[0]!.revision)
      expect(wrote(transport)).toContain('enabled = false')
      if (cause === 'edit') expect(wrote(transport)).toContain(OUT_JACK)
    })

    it.each(['before', 'after'] as const)('advances an ordinary edit only from the save received %s returning to Rack', async when => {
      const initial = withRules([rule])
      const transport = makeMockTransport([])
      let finish!: () => void
      const held = new Promise<void>(resolve => { finish = resolve })
      vi.mocked(transport.savePatch).mockImplementationOnce(async () => {
        await held
        return ok({ kind: 'saved', patch: { ...initial.patches[0]!, revision: 'accepted' } })
      })
      await mountRack(initial, { transport })
      await click(powerButton())
      await save()
      await connectByDrag()
      await leaveRack()
      if (when === 'before') await act(async () => { finish() })
      await mountRack(withRules([rule, rule]), { transport })
      if (when === 'after') await act(async () => { finish() })
      await save()
      expect(vi.mocked(transport.savePatch).mock.calls.map(call => call[3]))
        .toEqual([initial.patches[0]!.revision, 'accepted'])
      expect(wrote(transport, 1)).toContain(OUT_JACK)
    })

    it('cannot resume a previous session’s save in a new session with the same file id', async () => {
      const initial = withRules([rule])
      const transport = makeMockTransport([])
      let finish!: () => void
      const held = new Promise<void>(resolve => { finish = resolve })
      vi.mocked(transport.savePatch).mockImplementationOnce(async () => {
        await held
        return ok({ kind: 'saved', patch: { ...initial.patches[0]!, revision: 'old-session' } })
      })
      await mountRack(initial, { transport })
      await click(powerButton())
      await save()
      await leaveRack()
      await act(async () => { bumpSessionEpoch() })
      const next = withRules([rule, rule])
      await mountRack(next, { transport })
      expect(leavePage()).toBe(false)
      await click(powerButton())
      await act(async () => { finish() })
      await save()
      expect(vi.mocked(transport.savePatch).mock.calls[1]![3]).toBe(next.patches[0]!.revision)
    })

    it('remembers a new patch’s first save across unmount without borrowing a newer tab’s revision', async () => {
      const initial = { ...withRules([]), patches: [] }
      const transport = makeMockTransport([])
      let finish!: () => void
      const held = new Promise<void>(resolve => { finish = resolve })
      const saved = { ...blankRackSnapshot().patches[0]!, id: 'patch-1', revision: 'first-save' }
      vi.mocked(transport.savePatch).mockImplementationOnce(async () => {
        await held
        return ok({ kind: 'saved', patch: saved })
      })
      await mountRack(initial, { transport })
      await connectByDrag()
      await save()
      await leaveRack()
      await act(async () => { finish() })
      await mountRack({ ...initial, patches: [{ ...saved, revision: 'another-tab' }] }, { transport })
      await click(powerButton())
      await save()
      expect(vi.mocked(transport.savePatch).mock.calls.map(call => call.slice(2)))
        .toEqual([[true, undefined], [false, 'first-save']])
    })

    it('shows the next patch it hears of after a patch whose first save ended on another rack is deleted', async () => {
      const empty = { ...withRules([]), patches: [] }
      const patch = blankRackSnapshot().patches[0]!
      const saved = { ...patch, id: 'patch-1' }
      const revision = 'first-save'
      const first = makeMockTransport([])
      let finish!: () => void
      const held = new Promise<void>(resolve => { finish = resolve })
      vi.mocked(first.savePatch).mockImplementationOnce(async () => {
        await held
        return ok({ kind: 'saved', patch: { ...saved, revision } })
      })
      await mountRack(empty, { transport: first })
      await connectByDrag()
      await save()
      await leaveRack()
      const next: { current: PatchbaySnapshot } = { current: { ...empty, patches: [{ ...saved, revision }] } }
      const shown = vi.fn()
      const { transport, send } = await mountListening(empty, next, shown)
      await act(async () => { finish() })
      await send(patchbayChanged())
      await waitFor(() => expect(q('patchbay-delete-btn')).not.toBeNull())
      vi.mocked(transport.deletePatch).mockResolvedValueOnce(ok({ kind: 'deleted', id: saved.id }))
      await click(q('patchbay-delete-btn')!)
      await click(q('patchbay-delete-btn')!)
      expect(transport.deletePatch).toHaveBeenCalledWith(saved.id, revision)
      next.current = { ...empty, patches: [{ ...patch, id: 'heard', name: 'heard' }] }
      await send(patchbayChanged())
      await waitFor(() => expect(shown).toHaveBeenLastCalledWith('heard'))
    })

    it('never writes an existing document without its version', async () => {
      const transport = makeMockTransport([])
      const snapshot = withRules([rule])
      await mountRack({ ...snapshot, patches: [{ ...snapshot.patches[0]!, revision: undefined }] }, { transport })
      await click(powerButton())
      await save()
      expect(transport.savePatch).not.toHaveBeenCalled()
      expect(leavePage()).toBe(true)
    })

    it.each(['before', 'after'] as const)('outside_text history consumes a save that finished %s the editor returned', async when => {
      const initial = withRules([rule])
      const transport = makeMockTransport([])
      let release!: () => void
      const held = new Promise<void>((resolve) => { release = resolve })
      vi.mocked(transport.savePatch).mockImplementationOnce(async () => {
        await held
        return ok({ kind: 'saved', patch: withRules([]).patches[0]! })
      })
      await mountRack(initial, { transport })
      await start()
      await remove()
      await save()
      expect(wrote(transport)).toMatch(rootClear)
      await act(async () => { render(null, { container }) })
      if (when === 'before') await act(async () => { release() })
      const reloaded = await mountListening(withRules([]), { current: withRules([rule]) })
      if (when === 'after') await act(async () => { release() })
      await reloaded.send(patchbayChanged())
      await waitFor(() => expect(reloaded.transport.loadSnapshot).toHaveBeenCalledTimes(2))
      await click(powerButton())
      await save()
      noClear(wrote(reloaded.transport))
    })

    it('outside_text history preserves a failed removal after leaving the editor during the request', async () => {
      const initial = withRules([rule])
      const transport = makeMockTransport([])
      let release!: () => void
      const held = new Promise<void>((resolve) => { release = resolve })
      vi.mocked(transport.savePatch).mockImplementationOnce(async () => {
        await held
        return ok({ kind: 'storage_failure', reason: 'disk_full' })
      })
      await mountRack(initial, { transport })
      await start()
      await remove()
      await save()
      await act(async () => { render(null, { container }) })
      await act(async () => { release() })
      await mountRack(initial, { transport })
      await save()
      expect(wrote(transport, 1)).toMatch(rootClear)
    })

    it.each(['old', 'saved'] as const)('outside_text history preserves a later deletion while an addition was saved off screen (%s list)', async list => {
      const initial = withRules([])
      const transport = makeMockTransport([])
      let release!: () => void
      const held = new Promise<void>((resolve) => { release = resolve })
      vi.mocked(transport.savePatch).mockImplementationOnce(async () => {
        await held
        return ok({ kind: 'saved', patch: withRules([rule]).patches[0]! })
      })
      await mountRack(initial, { transport })
      await start()
      await add()
      await save()
      await remove()
      await act(async () => { render(null, { container }) })
      await act(async () => { release() })
      await mountRack(list === 'old' ? initial : withRules([rule]), { transport })
      await save()
      expect(wrote(transport, 1)).toMatch(rootClear)
      expect(vi.mocked(transport.savePatch).mock.calls[1]![3]).toBe(withRules([rule]).patches[0]!.revision)
    })

    it.each(['succeeded', 'failed'] as const)('outside_text history handles reversed responses when the later write %s', async later => {
      const original = withRules([rule])
      const first = makeMockTransport([])
      const added = withRules([rule, rule])
      let finishFirst!: () => void
      const waitFirst = new Promise<void>((resolve) => { finishFirst = resolve })
      vi.mocked(first.savePatch).mockImplementationOnce(async () => {
        await waitFirst
        return ok({ kind: 'saved', patch: added.patches[0]! })
      })
      await mountRack(original, { transport: first })
      await start()
      await click(control('승인 규칙 추가'))
      const pending = within(control('패치에 추가').closest<HTMLElement>('.pb-approval-row')!)
      for (const name of ['초대받은 손님', '코드 실행', '패치에 추가']) await click(pending.getByText(name))
      await save()
      await click(within(container.querySelector<HTMLElement>('.pb-approval')!).getAllByText('규칙 삭제')[1]!)
      await remove()
      await act(async () => { render(null, { container }) })
      const { transport, send } = await mountListening(original, { current: added })
      let finishNext!: () => void
      const waitNext = new Promise<void>((resolve) => { finishNext = resolve })
      vi.mocked(transport.savePatch).mockImplementationOnce(async () => {
        await waitNext
        return later === 'succeeded'
          ? ok({ kind: 'saved', patch: withRules([]).patches[0]! })
          : ok({ kind: 'storage_failure', reason: 'disk_full' })
      })
      await save()
      expect(wrote(transport)).toMatch(rootClear)
      await connectByDrag()
      await act(async () => { finishNext() })
      await act(async () => { finishFirst() })
      await send(patchbayChanged())
      await waitFor(() => expect(transport.loadSnapshot).toHaveBeenCalledTimes(2))
      await save()
      if (later === 'succeeded') noClear(wrote(transport, 1))
      else expect(wrote(transport, 1)).toMatch(rootClear)
    })

    it('clears the stored judges with the save that removes the last one, and not after it', async () => {
      const transport = makeMockTransport([])
      const base = withRules([])
      const judged = { ...base.patches[0]!, judges: [{ id: 'check', order: null, instructions: 'Stop a wrong post.' }] }
      vi.mocked(transport.savePatch).mockResolvedValueOnce(ok({ kind: 'saved', patch: { ...judged, judges: [], revision: 'none' } }))
      await mountRack({ ...base, patches: [judged, base.patches[1]!] }, { transport })
      await start()
      await click(within(q('pb-judges')!).getByText('심판 삭제'))
      await save()
      expect(wrote(transport)).toMatch(/^judges = \[\]\n\n\[patch\]/u)
      await click(powerButton())
      await save()
      expect(wrote(transport, 1)).not.toMatch(/^judges\s*=/mu)
    })

    it('sends one root clear for the last removed row, retries a failed save, then forgets it', async () => {
      const transport = makeMockTransport([])
      const snapshot = withRules([rule])
      vi.mocked(transport.savePatch)
        .mockResolvedValueOnce(ok({ kind: 'storage_failure', reason: 'disk_full' }))
        .mockResolvedValueOnce(ok({ kind: 'saved', patch: withRules([]).patches[0]! }))
      await mountRack(snapshot, { transport })
      await start()
      await remove()
      await save()
      expect(wrote(transport)).toMatch(rootClear)
      await save()
      expect(wrote(transport, 1)).toMatch(rootClear)
      await click(powerButton())
      await save()
      noClear(wrote(transport, 2))
    })

    it.each(['absent', 'empty'] as const)('preserves an %s tab through an announced rule change', async state => {
      const initial = withRules(state === 'absent' ? undefined : [])
      const { send, transport } = await mountListening(initial, { current: withRules([rule]) })
      await click(powerButton())
      await send(patchbayChanged())
      await waitFor(() => expect(transport.loadSnapshot).toHaveBeenCalledTimes(2))
      await save()
      noClear(wrote(transport))
      expect(wrote(transport)).not.toContain('[[outside_text]]')
    })

    it('does not turn adding and undoing a local row into a deletion on a different revision', async () => {
      const { send, transport } = await mountListening(withRules([]), { current: withRules([rule]) })
      await start()
      await add()
      await send(patchbayChanged())
      await waitFor(() => expect(transport.loadSnapshot).toHaveBeenCalledTimes(2))
      await remove()
      await save()
      noClear(wrote(transport))
    })

    it('does not carry a discarded clear to another file', async () => {
      const transport = makeMockTransport([])
      await mountRack(withRules([rule]), { transport })
      await start()
      await remove()
      await choosePatch('triage')
      await click(q('patchbay-unsaved-discard')!)
      await click(powerButton())
      await save()
      expect(vi.mocked(transport.savePatch).mock.calls[0]![0]).toBe('triage')
      noClear(wrote(transport))
    })

    it.each(['before', 'after'] as const)('settles only the edit sent when deletion is %s the save request', async timing => {
      const initial = withRules([rule])
      const { transport, send } = await mountListening(initial, { current: withRules([rule]) })
      let release!: () => void
      const held = new Promise<void>((resolve) => { release = resolve })
      vi.mocked(transport.savePatch).mockImplementationOnce(async () => {
        await held
        return ok({ kind: 'saved', patch: withRules(timing === 'before' ? [] : [rule]).patches[0]! })
      })
      await start()
      await connectByDrag()
      if (timing === 'before') await remove()
      await save()
      if (timing === 'before') await click(q('pb-wake-AT_TICK')!)
      else await remove()
      await act(async () => { release() })
      await send(patchbayChanged())
      await waitFor(() => expect(transport.loadSnapshot).toHaveBeenCalledTimes(2))
      await save()
      expect(wrote(transport, timing === 'before' ? 0 : 1)).toMatch(rootClear)
      noClear(wrote(transport, timing === 'before' ? 1 : 0))
      if (timing === 'before') expect(wrote(transport, 1)).toContain('wake = "at_tick"')
    })

    it('does not authorize deletion of replacement rules announced after a local removal', async () => {
      const first = withRules([rule])
      const newer = withRules([{ ...rule, ask: ['hands_off'] }])
      const { send, transport } = await mountListening(first, { current: newer })
      vi.mocked(transport.savePatch).mockImplementationOnce(async (_id, _toml, createOnly, revision) => {
        expect(createOnly).toBe(false)
        expect(revision).toBe(first.patches[0]!.revision)
        expect(revision).not.toBe(newer.patches[0]!.revision)
        return ok({ kind: 'validation_failure', reason: 'revision conflict' })
      })
      await start()
      await remove()
      await send(patchbayChanged())
      await waitFor(() => expect(transport.loadSnapshot).toHaveBeenCalledTimes(2))
      await save()
      expect(wrote(transport)).toMatch(rootClear)
      expect(q('patchbay-error')?.textContent).toContain('revision conflict')
      expect(leavePage()).toBe(true)
    })

    it('can remove a newly added row while its first save is still pending', async () => {
      const snapshot = withRules([])
      const transport = makeMockTransport([])
      let release!: () => void
      const held = new Promise<void>((resolve) => { release = resolve })
      vi.mocked(transport.savePatch).mockImplementationOnce(async () => {
        await held
        return ok({ kind: 'saved', patch: withRules([rule]).patches[0]! })
      })
      await mountRack(snapshot, { transport })
      await start()
      await add()
      await save()
      await remove()
      await act(async () => { release() })
      await save()
      expect(wrote(transport)).toContain('[[outside_text]]')
      expect(wrote(transport, 1)).toMatch(rootClear)
    })

    it('never treats adding and removing a row on a new file as deleting saved rules', async () => {
      const transport = makeMockTransport([])
      await mountRack(withRules([rule]), { transport })
      await click(q('patchbay-new-patch-btn')!)
      const field = q('patchbay-new-patch-input')!
      await act(async () => { fireEvent.input(field, { target: { value: 'fresh' } }) })
      await act(async () => { fireEvent.submit(field.closest('form')!) })
      await start()
      await add()
      await remove()
      await save()
      expect(vi.mocked(transport.savePatch).mock.calls[0]!.slice(2)).toEqual([true, undefined])
      noClear(wrote(transport))
    })

    it('does not clear a stored patch when opening a template with that id as a copy', async () => {
      const transport = makeMockTransport([])
      const base = withRules([rule])
      const template = makeAndReview()
      const patch = { ...template.patch, outsideText: [rule], revision: 'template' }
      await mountRack({ ...base, patches: [patch], templates: [{ ...template, patch }] }, { transport })
      await openPresetMenu()
      await click(templateItem(template.templateId)!)
      await start()
      await remove()
      await save()
      expect(vi.mocked(transport.savePatch).mock.calls[0]![0]).toBe(template.templateId + '-1')
      expect(vi.mocked(transport.savePatch).mock.calls[0]!.slice(2)).toEqual([true, undefined])
      noClear(wrote(transport))
    })

    it.each(['copy', 'overwrite', 'new'] as const)('keeps approval rules on the correct side of a preset %s', async mode => {
      const prior = { ...rule, ask: ['persists'] }
      const base = withRules([prior])
      const patch = { ...base.patches[0]!, id: 'preset-it-studio', revision: 'target' }
      const transport = makeMockTransport([])
      await mountRack({
        ...base, patches: mode === 'new' ? base.patches : [patch],
        outsideTextPolicy: { ...base.outsideTextPolicy!, effects: ['runs_code', 'persists'] },
      }, { transport })
      await openPresetMenu()
      await click(q('pb-preset-preset-it-studio')!)
      await start()
      await add()
      await click(q('pb-preset-apply')!)
      if (mode !== 'new') {
        await click(q('pb-preset-mode-overwrite')!)
        if (mode === 'copy') await click(q('pb-preset-mode-new')!)
      }
      const summary = q('pb-preset-approval')?.textContent
      await click(q('pb-preset-sheet-submit')!)
      expect(transport.savePatch).toHaveBeenCalledTimes(1)
      const [, toml, createOnly, expectedRevision] = vi.mocked(transport.savePatch).mock.calls[0]!
      expect(toml).toContain('ask = ["runs_code"]')
      expect(toml).toContain('enabled = false')
      if (mode === 'overwrite') {
        expect([createOnly, expectedRevision]).toEqual([false, 'target'])
        expect(toml).toContain('ask = ["persists"]')
        expect(toml.match(/\[\[outside_text\]\]/gu)).toHaveLength(2)
        expect(summary).toContain('기존')
        expect(summary).toContain('저장하거나 변경')
        expect(summary).toContain('기존 승인 규칙도 적용되지 않습니다')
      } else {
        expect([createOnly, expectedRevision]).toEqual([true, undefined])
        expect(toml).not.toContain('persists')
        expect(summary).not.toContain('저장하거나 변경')
      }
      expect(summary).toContain('코드 실행')
      expect(summary).toContain('b-1')
    })

    it.each([
      ['copy', false], ['overwrite', false], ['copy', true], ['overwrite', true],
    ] as const)('never treats a preset %s as a deliberate rule removal (undone preview rule %s)', async (mode, undo) => {
      const base = withRules([rule])
      const patch = { ...base.patches[0]!, id: 'preset-it-studio' }
      const { send, transport: listening } = await mountListening({ ...base, patches: [patch] }, {
        current: { ...base, patches: [{ ...patch, revision: 'other-tab' }] },
      })
      await openPresetMenu()
      await click(q('pb-preset-preset-it-studio')!)
      if (undo) {
        await start()
        await add()
        await remove()
      }
      await click(q('pb-preset-apply')!)
      if (mode === 'overwrite') await click(q('pb-preset-mode-overwrite')!)
      await send(patchbayChanged())
      await waitFor(() => expect(listening.loadSnapshot).toHaveBeenCalledTimes(2))
      await click(q('pb-preset-sheet-submit')!)
      expect(vi.mocked(listening.savePatch).mock.calls[0]!.slice(2))
        .toEqual(mode === 'copy' ? [true, undefined] : [false, patch.revision])
      noClear(wrote(listening))
      expect(wrote(listening).includes('[[outside_text]]')).toBe(mode === 'overwrite')
    })

    it('keeps an unsaved deletion when the same stored document is reopened', async () => {
      const transport = makeMockTransport([])
      const snapshot = withRules([rule])
      await mountRack(snapshot, { transport })
      await start()
      await remove()
      await act(async () => { render(null, { container }) })
      await mountRack(snapshot, { transport })
      await save()
      expect(wrote(transport)).toMatch(rootClear)
    })

    it.each(['removed', 'edited'])('keeps only an explicit removal across a stage drop when the rule was %s', async change => {
      const base = withRules([rule])
      const stages = (cabled: boolean) => ({
        bays: [
          { index: 0, bayId: 'stage-1', title: '1단', pinned: false, modules: [{ address: 'domain:tasks', kind: 'TASKS' as const, slotIndex: 0 }] },
          { index: 1, bayId: 'stage-2', title: '2단', pinned: false, modules: [{ address: 'group:builders', kind: 'GROUP' as const, slotIndex: 0 }] },
        ],
        cables: cabled ? [{ cableId: 'c1', geometry: 'FORWARD' as const, fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 }] : [],
      })
      const stored = { ...base.patches[0]!, mounted: ['domain:tasks', 'group:builders'], layout: stages(false) }
      const afterDrop: PatchbayPatch = {
        ...stored, outsideText: [], revision: 'unsaved-layout',
        cables: [{ id: 'c1', fromJack: OUT_JACK, toJack: IN_JACK, wake: 'NOW', whenFilter: 'any', excludeActor: true, gate: null }],
        layout: stages(true),
      }
      const transport: PatchbayTransport = {
        ...makeMockTransport([]),
        viewDraft: vi.fn(async () => ok({ kind: 'viewed' as const, patch: stored })),
        dockTargets: vi.fn(async () => ok({ kind: 'checked' as const, checks: [
          { takes: false as const, code: 'OUTPUT_ONLY_TARGET' as const, detail: '내보내기만 합니다' }, { takes: true as const },
        ] })),
        dock: vi.fn(async () => ok({ kind: 'docked' as const, patch: afterDrop, focusModule: 'group:builders' })),
      }
      await mountRack({ ...base, patches: [stored],
        outsideTextPolicy: { ...base.outsideTextPolicy!, effects: ['runs_code', 'persists'] },
      }, { transport })
      await start()
      if (change === 'removed') await remove()
      else await click(control('저장하거나 변경'))
      await click(q('pb-view-stage')!)
      await waitFor(() => expect(q('pb-stage-link-domain:tasks')).not.toBeNull())
      await click(q('pb-stage-link-domain:tasks')!)
      await waitFor(() => expect(q('pb-stage-drop-group:builders')).not.toBeNull())
      await click(q('pb-stage-drop-group:builders')!)
      await waitFor(() => expect(q('pb-stage-wire-c1')).not.toBeNull())
      await save()
      expect(vi.mocked(transport.savePatch).mock.calls[0]![3]).toBe(stored.revision)
      if (change === 'removed') expect(wrote(transport)).toMatch(rootClear)
      else noClear(wrote(transport))
    })
  })

  it('moves to the first patch when the one on the rack was removed elsewhere', async () => {
    const base = blankRackSnapshot()
    const wired = { ...storedWithCable().patches[0]!, id: 'other', name: 'other' }
    const next = { current: blankRackSnapshot() }
    // The saved patch the rack reports showing. A select whose value names no option
    // still shows its first one, so the select alone cannot tell the choice moved.
    const shown: Array<string | null> = []
    const { send } = await mountListening(
      { ...base, patches: [base.patches[0]!, wired] },
      next,
      (patchId) => shown.push(patchId),
    )
    await choosePatch('other')
    expect(cableCount()).toBe(1)
    expect(shown.at(-1)).toBe('other')

    await send(patchbayChanged())
    await waitFor(() => {
      expect(shown.at(-1)).toBe('blank-rack')
    })
    // The first patch is on the rack: its identity line is drawn, and the removed
    // patch's cable left with it.
    expect(q('pb-lane-head-btn')).not.toBeNull()
    expect(cableCount()).toBe(0)
    expect(leavePage()).toBe(false)
  })

  it('opens another patch at once when nothing is unsaved', async () => {
    await mountRack(twoPatchSnapshot())
    await choosePatch('other')
    expect(q('patchbay-unsaved-ask')).toBeNull()
    expect(patchSelect().value).toBe('other')
  })

  it('asks before another patch replaces unsaved edits, and drops them only when told to', async () => {
    await mountRack(twoPatchSnapshot())
    await connectByDrag()
    expect(cableCount()).toBe(1)

    await choosePatch('other')
    expect(q('patchbay-unsaved-ask')?.textContent).toContain('blank-rack')
    expect(patchSelect().value).toBe('blank-rack')
    expect(cableCount()).toBe(1)

    await act(async () => {
      fireEvent.click(q('patchbay-unsaved-cancel')!)
    })
    expect(q('patchbay-unsaved-ask')).toBeNull()
    expect(patchSelect().value).toBe('blank-rack')
    expect(cableCount()).toBe(1)
    expect(leavePage()).toBe(true)

    await choosePatch('other')
    await act(async () => {
      fireEvent.click(q('patchbay-unsaved-discard')!)
    })
    expect(q('patchbay-unsaved-ask')).toBeNull()
    expect(patchSelect().value).toBe('other')
    expect(cableCount()).toBe(0)
    expect(leavePage()).toBe(false)
  })

  it('saves the edits and then opens the other patch', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    await mountRack(twoPatchSnapshot(), { savedCalls })
    await connectByDrag()
    await choosePatch('other')
    await act(async () => {
      fireEvent.click(q('patchbay-unsaved-save')!)
    })
    await waitFor(() => {
      expect(patchSelect().value).toBe('other')
    })
    expect(savedCalls).toHaveLength(1)
    expect(savedCalls[0]!.id).toBe('blank-rack')
    expect(savedCalls[0]!.toml).toContain(`from = "${OUT_JACK}"`)
    expect(q('patchbay-unsaved-ask')).toBeNull()
    expect(leavePage()).toBe(false)
  })

  it('stays on the edited patch when the save before the move is refused', async () => {
    const transport: PatchbayTransport = {
      ...makeMockTransport([]),
      savePatch: vi.fn(async () => ok({ kind: 'validation_failure' as const, reason: 'cable c-1: unknown jack' })),
    }
    await mountRack(twoPatchSnapshot(), { transport })
    await connectByDrag()
    await choosePatch('other')
    await act(async () => {
      fireEvent.click(q('patchbay-unsaved-save')!)
    })
    await waitFor(() => {
      expect(q('patchbay-error')?.textContent).toContain('unknown jack')
    })
    expect(patchSelect().value).toBe('blank-rack')
    expect(cableCount()).toBe(1)
    expect(q('patchbay-unsaved-ask')).not.toBeNull()
  })

  it('asks before a new patch replaces unsaved edits', async () => {
    await mountRack(twoPatchSnapshot())
    await connectByDrag()
    await act(async () => {
      fireEvent.click(q('patchbay-new-patch-btn')!)
    })
    await act(async () => {
      fireEvent.submit(q('patchbay-new-patch-input')!.closest('form')!)
    })
    expect(q('patchbay-unsaved-ask')?.textContent).toContain('새 패치')
    expect(patchSelect().value).toBe('blank-rack')
    expect(cableCount()).toBe(1)

    const toastMark = Math.max(0, ...shellToasts.peek().map((t) => t.id))
    await act(async () => {
      fireEvent.click(q('patchbay-unsaved-discard')!)
    })
    expect(patchSelect().value).toBe('patch-1')
    expect(cableCount()).toBe(0)
    // An empty patch has nothing to be told about.
    expect(shellToasts.peek().filter((t) => t.id > toastMark)).toEqual([])
  })

  it('asks before a template replaces unsaved edits, and says what it opened once it has', async () => {
    await mountRack({ ...twoPatchSnapshot(), templates: [makeAndReview(), ...shippedPresetTemplates] })
    await connectByDrag()
    await openPresetMenu()
    const toastMark = Math.max(0, ...shellToasts.peek().map((t) => t.id))
    await act(async () => {
      fireEvent.click(templateItem('make-and-review')!)
    })
    // The edits stay on the rack and nothing is said to be open yet.
    expect(q('patchbay-unsaved-ask')?.textContent).toContain('템플릿을 새 패치로 열기 전에')
    expect(patchSelect().value).toBe('blank-rack')
    expect(cableCount()).toBe(1)
    expect(shellToasts.peek().filter((t) => t.id > toastMark)).toEqual([])

    await act(async () => {
      fireEvent.click(q('patchbay-unsaved-cancel')!)
    })
    expect(patchSelect().value).toBe('blank-rack')
    expect(shellToasts.peek().filter((t) => t.id > toastMark)).toEqual([])

    await openPresetMenu()
    await act(async () => {
      fireEvent.click(templateItem('make-and-review')!)
    })
    await act(async () => {
      fireEvent.click(q('patchbay-unsaved-discard')!)
    })
    expect(patchSelect().value).toBe('make-and-review')
    expect(shellToasts.peek().filter((t) => t.id > toastMark).map((t) => t.message).join(' ')).toContain('꺼진 초안 make-and-review')
  })

  it('opens a template under the next id when the edits it asked about were saved under its own', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    await mountRack({ ...blankRackSnapshot(), templates: [makeAndReview()] }, { savedCalls })
    // The template is on the rack, unsaved, under its own id. It is asked for again.
    await openPresetMenu()
    await act(async () => {
      fireEvent.click(templateItem('make-and-review')!)
    })
    expect(patchSelect().value).toBe('make-and-review')
    await openPresetMenu()
    const toastMark = Math.max(0, ...shellToasts.peek().map((t) => t.id))
    await act(async () => {
      fireEvent.click(templateItem('make-and-review')!)
    })
    expect(q('patchbay-unsaved-ask')).not.toBeNull()

    await act(async () => {
      fireEvent.click(q('patchbay-unsaved-save')!)
    })
    await waitFor(() => {
      expect(savedCalls.map((call) => call.id)).toEqual(['make-and-review'])
    })
    // The first is stored under the template's id, so the second takes the next one.
    await waitFor(() => {
      expect(patchSelect().value).toBe('make-and-review-1')
    })
    expect(shellToasts.peek().filter((t) => t.id > toastMark).map((t) => t.message).join(' ')).toContain('꺼진 초안 make-and-review-1')
  })

  const previewPreset = async () => {
    await act(async () => {
      fireEvent.click(q('pb-preset-menu-btn')!)
    })
    await act(async () => {
      fireEvent.click(q('pb-preset-preset-it-studio')!)
    })
    expect(q('pb-preset-exit')).not.toBeNull()
  }

  it('asks about the edited patch a preset preview set aside before a template or a new patch replaces it', async () => {
    await mountRack({ ...twoPatchSnapshot(), templates: [makeAndReview(), ...shippedPresetTemplates] })
    await connectByDrag()
    await previewPreset()
    await openPresetMenu()
    await act(async () => {
      fireEvent.click(templateItem('make-and-review')!)
    })
    // The preview is left and the edited patch is back on the rack, with the question.
    expect(q('pb-preset-exit')).toBeNull()
    expect(q('patchbay-unsaved-ask')?.textContent).toContain('템플릿을 새 패치로 열기 전에')
    expect(patchSelect().value).toBe('blank-rack')
    expect(cableCount()).toBe(1)
    await act(async () => {
      fireEvent.click(q('patchbay-unsaved-cancel')!)
    })
    expect(patchSelect().value).toBe('blank-rack')
    expect(cableCount()).toBe(1)

    // A new patch made during a preview asks the same way.
    await previewPreset()
    await act(async () => {
      fireEvent.click(q('patchbay-new-patch-btn')!)
    })
    await act(async () => {
      fireEvent.submit(q('patchbay-new-patch-input')!.closest('form')!)
    })
    expect(q('pb-preset-exit')).toBeNull()
    expect(q('patchbay-unsaved-ask')?.textContent).toContain('새 패치를 만들기 전에')
    expect(cableCount()).toBe(1)
    await act(async () => {
      fireEvent.click(q('patchbay-unsaved-discard')!)
    })
    expect(patchSelect().value).toBe('patch-1')
  })

  it('asks about the edited patch a preset preview set aside before another patch replaces it', async () => {
    await mountRack(twoPatchSnapshot())
    await connectByDrag()
    await previewPreset()

    // Another patch: the preview ends, the edited patch is back, and the question is about it.
    await choosePatch('other')
    expect(q('pb-preset-exit')).toBeNull()
    expect(patchSelect().value).toBe('blank-rack')
    expect(cableCount()).toBe(1)
    expect(q('patchbay-unsaved-ask')?.textContent).toContain('blank-rack')
    await act(async () => {
      fireEvent.click(q('patchbay-unsaved-cancel')!)
    })

    // The patch that was set aside: it comes back with its edits and nothing is asked.
    await previewPreset()
    await choosePatch('blank-rack')
    expect(q('pb-preset-exit')).toBeNull()
    expect(q('patchbay-unsaved-ask')).toBeNull()
    expect(patchSelect().value).toBe('blank-rack')
    expect(cableCount()).toBe(1)
    expect(leavePage()).toBe(true)
  })

  it('brings the edited patch back when a refresh ends the preview that set it aside', async () => {
    const transport: PatchbayTransport = {
      ...makeMockTransport([]),
      loadSnapshot: vi.fn(async () => ok(blankRackSnapshot())),
    }
    const mountLoading = async (refreshToken: number) => {
      await act(async () => {
        render(h(PatchbayRack, { isAdmin: true, canWrite: true, transport, refreshToken }), { container })
      })
      await waitFor(() => {
        expect(chassisEl().getAttribute('data-loading')).toBe('false')
      })
    }
    await mountLoading(0)
    await connectByDrag()
    await previewPreset()

    await mountLoading(1)
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(2)
    expect(q('pb-preset-exit')).toBeNull()
    expect(patchSelect().value).toBe('blank-rack')
    expect(cableCount()).toBe(1)
    expect(saveButton().disabled).toBe(false)
    expect(leavePage()).toBe(true)
  })

  /* ── The patch head: on and off, and the name ───────────────────── */

  const powerState = () => q('patchbay-power-state')?.textContent?.trim()
  const powerButton = () => q('patchbay-toggle-enabled') as HTMLButtonElement
  const toastsSince = (mark: number) =>
    shellToasts.peek().filter((t) => t.id > mark).map((t) => t.message).join(' ')
  const toastMarkNow = () => Math.max(0, ...shellToasts.peek().map((t) => t.id))
  const makeNewPatch = async () => {
    await act(async () => {
      fireEvent.click(q('patchbay-new-patch-btn')!)
    })
    await act(async () => {
      fireEvent.submit(q('patchbay-new-patch-input')!.closest('form')!)
    })
  }

  it('recovers the server revision after a lost first save response without creating another patch', async () => {
    const transport = makeMockTransport([])
    const offline = err({ kind: 'network' as const, status: 0, code: 'network', message: 'offline', retryable: true })
    vi.mocked(transport.savePatch).mockResolvedValueOnce(offline)
    const copy = vi.spyOn(clipboard, 'copyToClipboard').mockResolvedValue(true)
    const click = async (el: Element) => { await act(async () => { fireEvent.click(el) }) }
    const initial = blankRackSnapshot()
    await mountRack(initial, { transport })
    await makeNewPatch()
    await click(saveButton())
    const [id, toml, createOnly] = vi.mocked(transport.savePatch).mock.calls[0]!
    expect(createOnly).toBe(true)
    const stored = { ...initial.patches[0]!, id, name: id, enabled: false, toml, revision: 'accepted' }
    vi.mocked(transport.loadSnapshot)
      .mockResolvedValueOnce(offline)
      .mockResolvedValueOnce(ok({ ...initial, patches: [...initial.patches, stored] }))
    await click(q('patchbay-revert-btn')!)
    await click(q('patchbay-unsaved-copy')!)
    expect(copy).toHaveBeenCalledWith(toml)
    expect(q('patchbay-unsaved-save')).toBeNull()
    await click(q('patchbay-unsaved-discard')!)
    expect(leavePage()).toBe(true)
    expect(patchSelect().value).toBe(id)
    await click(q('patchbay-revert-btn')!)
    await click(q('patchbay-unsaved-discard')!)
    expect(leavePage()).toBe(false)
    expect(patchSelect().value).toBe(id)
    expect(transport.savePatch).toHaveBeenCalledTimes(1)
    expect(transport.deletePatch).not.toHaveBeenCalled()
    await click(powerButton())
    await click(saveButton())
    expect(vi.mocked(transport.savePatch).mock.calls[1]).toEqual([id, expect.any(String), false, stored.revision])
  })

  it.each(['empty', 'other'] as const)('reports a missing draft id without writing when the server returns %s', async mode => {
    const initial = { ...blankRackSnapshot(), patches: [] }
    const fresh = mode === 'empty' ? initial : blankRackSnapshot()
    const transport = makeMockTransport([])
    vi.mocked(transport.loadSnapshot).mockResolvedValueOnce(ok(fresh))
    await mountRack(initial, { transport })
    await connectByDrag()
    const id = patchSelect().value
    const mark = toastMarkNow()
    await act(async () => { fireEvent.click(q('patchbay-revert-btn')!) })
    expect(q('patchbay-unsaved-ask')?.textContent).toContain(id)
    await act(async () => { fireEvent.click(q('patchbay-unsaved-discard')!) })
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(1)
    expect(transport.savePatch).not.toHaveBeenCalled()
    expect(transport.deletePatch).not.toHaveBeenCalled()
    expect(toastsSince(mark)).toContain(id)
    const other = fresh.patches[0]
    if (other) {
      expect(patchSelect().value).toBe(other.id)
      expect(toastsSince(mark)).toContain(other.id)
    }
    expect(cableCount()).toBe(0)
    expect(leavePage()).toBe(false)
  })

  it('starts a new patch switched off, says so when it is saved, and names the button by what it does', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    const base = makeMockTransport(savedCalls)
    // The stored patch comes back on or off as the document sent says.
    const transport: PatchbayTransport = {
      ...base,
      savePatch: vi.fn(async (id: string, toml: string, createOnly: boolean) => {
        const res = await base.savePatch(id, toml, createOnly)
        return res.ok && res.value.kind === 'saved'
          ? ok({ kind: 'saved' as const, patch: { ...res.value.patch, enabled: toml.includes('enabled = true') } })
          : res
      }),
    }
    await mountRack(blankRackSnapshot(), { transport })
    // A stored patch that is on: the visible state and the switch agree.
    expect(powerState()).toBe('켜짐')
    expect(powerButton().getAttribute('aria-checked')).toBe('true')

    await makeNewPatch()
    expect(patchSelect().value).toBe('patch-1')
    expect(powerState()).toBe('꺼짐')
    expect(powerButton().getAttribute('aria-checked')).toBe('false')

    let mark = toastMarkNow()
    await act(async () => {
      fireEvent.click(saveButton())
    })
    await waitFor(() => {
      expect(savedCalls).toHaveLength(1)
    })
    expect(savedCalls[0]!.toml).toContain('enabled = false')
    await waitFor(() => {
      expect(toastsSince(mark)).toContain('꺼져 있습니다')
    })

    await act(async () => {
      fireEvent.click(powerButton())
    })
    expect(powerState()).toBe('켜짐')
    expect(powerButton().getAttribute('aria-checked')).toBe('true')
    mark = toastMarkNow()
    await act(async () => {
      fireEvent.click(saveButton())
    })
    await waitFor(() => {
      expect(savedCalls).toHaveLength(2)
    })
    expect(savedCalls[1]!.toml).toContain('enabled = true')
    await waitFor(() => {
      expect(toastsSince(mark)).toContain('저장됨')
    })
    expect(toastsSince(mark)).not.toContain('꺼져 있습니다')
  })

  it('makes the patch a first cable starts switched off, and says how to turn it on', async () => {
    await mountRack({ ...makeFixtureSnapshot(), patches: [] })
    const mark = toastMarkNow()
    await connectByDrag()
    expect(powerState()).toBe('꺼짐')
    expect(toastsSince(mark)).toContain('꺼진 채로')
  })

  it('renames a patch and edits its description, and keeps its id', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    await mountRack(blankRackSnapshot(), { savedCalls })
    const nameInput = () => q('patchbay-rename-name') as HTMLInputElement
    const descriptionInput = () => q('patchbay-rename-description') as HTMLInputElement
    const submitRename = async () => {
      await act(async () => {
        fireEvent.submit(q('patchbay-rename-form')!)
      })
    }

    expect(q('patchbay-rename-form')).toBeNull()
    await act(async () => {
      fireEvent.click(q('patchbay-rename-btn')!)
    })
    expect(nameInput().value).toBe('blank-rack')
    expect(descriptionInput().value).toBe('')
    expect(q('patchbay-rename-form')?.textContent).toContain('ID blank-rack')
    // A patch saved without a description takes no line for it.
    expect(q('patchbay-description')).toBeNull()

    // A name is needed: the strip stays open and nothing changes.
    await act(async () => {
      fireEvent.input(nameInput(), { target: { value: '   ' } })
    })
    await submitRename()
    expect(q('patchbay-rename-form')).not.toBeNull()
    expect(q('patchbay-error')?.textContent).toContain('패치 이름')
    expect(saveButton().disabled).toBe(true)

    await act(async () => {
      fireEvent.input(nameInput(), { target: { value: '  릴리스 점검  ' } })
      fireEvent.input(descriptionInput(), { target: { value: ' 배포 전에 도는 흐름 ' } })
    })
    await submitRename()
    expect(q('patchbay-rename-form')).toBeNull()
    expect(q('patchbay-error')).toBeNull()
    expect(patchSelect().value).toBe('blank-rack')
    expect(patchSelect().selectedOptions[0]?.textContent).toContain('릴리스 점검')
    expect(q('patchbay-description')?.textContent).toBe('배포 전에 도는 흐름')

    await act(async () => {
      fireEvent.click(saveButton())
    })
    await waitFor(() => {
      expect(savedCalls).toHaveLength(1)
    })
    expect(savedCalls[0]!.id).toBe('blank-rack')
    expect(savedCalls[0]!.toml).toContain('name = "릴리스 점검"')
    expect(savedCalls[0]!.toml).toContain('description = "배포 전에 도는 흐름"')
  })

  it('closes the rename strip on Escape or 취소 without changing the patch', async () => {
    await mountRack(blankRackSnapshot())
    await act(async () => {
      fireEvent.click(q('patchbay-rename-btn')!)
    })
    await act(async () => {
      fireEvent.input(q('patchbay-rename-name')!, { target: { value: 'other name' } })
    })
    await act(async () => {
      fireEvent.keyDown(window, { key: 'Escape' })
    })
    expect(q('patchbay-rename-form')).toBeNull()
    expect(saveButton().disabled).toBe(true)

    await act(async () => {
      fireEvent.click(q('patchbay-rename-btn')!)
    })
    // The strip opens with the patch's name again, not with what was typed before.
    expect((q('patchbay-rename-name') as HTMLInputElement).value).toBe('blank-rack')
    await act(async () => {
      fireEvent.click([...q('patchbay-rename-form')!.querySelectorAll('button')].find((b) => b.textContent?.trim() === '취소')!)
    })
    expect(q('patchbay-rename-form')).toBeNull()
    expect(patchSelect().selectedOptions[0]?.textContent).toContain('blank-rack')
  })

  it('keeps keyboard focus in the preset sheet and closes one layer at a time', async () => {
    await mountRack(makeFixtureSnapshot())
    const click = async (name: string) => {
      await act(async () => { fireEvent.click(q(name)!) })
    }
    await click('pb-preset-menu-btn')
    await click('pb-preset-preset-it-studio')
    const apply = q('pb-preset-apply')!
    apply.focus()
    await click('pb-preset-apply')
    const sheet = q('pb-preset-sheet')!
    expect(sheet.contains(document.activeElement)).toBe(true)
    const first = within(sheet).getByRole('button', { name: '닫기' })
    const last = q('pb-preset-sheet-submit')!
    first.focus()
    fireEvent.keyDown(first, { key: 'Tab', shiftKey: true })
    expect(document.activeElement).toBe(last)
    fireEvent.keyDown(last, { key: 'Tab' })
    expect(document.activeElement).toBe(first)
    for (const marks of [{ repeat: true }, { isComposing: true }, { keyCode: 229 }]) {
      await act(async () => { fireEvent.keyDown(first, { key: 'Escape', ...marks }) })
      expect(q('pb-preset-sheet')).toBe(sheet)
    }
    await act(async () => { fireEvent.keyDown(first, { key: 'Escape' }) })
    expect(q('pb-preset-sheet')).toBeNull()
    expect(document.activeElement).toBe(apply)
    expect(fireEvent.keyDown(apply, { key: 'Enter', repeat: true })).toBe(false)
    expect(fireEvent.keyDown(apply, { key: 'Enter' })).toBe(true)
    await act(async () => { fireEvent.keyDown(apply, { key: 'Escape', repeat: true }) })
    expect(q('pb-preset-apply')).toBe(apply)
    await act(async () => { fireEvent.keyDown(apply, { key: 'Escape' }) })
    expect(q('pb-preset-apply')).toBeNull()
  })

  it.each(['read first', 'save first'])('holds a preset across a delayed refresh (%s)', async (order) => {
    const snapshot = makeFixtureSnapshot()
    let finish!: () => void
    const pending = new Promise<void>(resolve => { finish = resolve })
    let releaseRead!: () => void
    const staleRead = new Promise<void>(resolve => { releaseRead = resolve })
    let settled = false
    const transport: PatchbayTransport = {
      ...makeMockTransport([]),
      loadSnapshot: vi.fn(async () => {
        if (settled) return ok(snapshot)
        await staleRead
        return ok({ ...snapshot, templates: [] })
      }),
      savePatch: async () => {
        await pending
        settled = true
        return ok({ kind: 'storage_failure', reason: 'disk_full' })
      },
    }
    const rack = (refreshToken: number) => h(PatchbayRack, {
      initialSnapshot: snapshot, canWrite: true, isAdmin: false, transport, refreshToken,
    })
    const { rerender } = render(rack(0), { container })
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply', 'pb-preset-sheet-submit']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    const sheet = q('pb-preset-sheet')!
    await act(async () => { rerender(rack(1)) })
    if (order === 'read first') await act(async () => { releaseRead() })
    expect(sheet.isConnected).toBe(true)
    await act(async () => { finish() })
    if (order === 'save first') await act(async () => { releaseRead() })
    expect(sheet.contains(q('pb-preset-sheet-error'))).toBe(true)
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(2)
  })

  it.each(['', 'stored role'])('keeps the reused group role %j across preview and apply', async (description) => {
    const base = makeFixtureSnapshot()
    const stored = { ...base.groups[0]!, id: 'app-builders', name: 'Local builders', description, instructions: '' }
    const transport = makeMockTransport([])
    await mountRack({ ...base, groups: [...base.groups, stored] }, { transport })
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    const role = q('pb-mod-group-app-builders')!.querySelector('.pb-role-sub')
    expect.soft(role?.textContent ?? '').toBe(description)
    expect.soft(role?.getAttribute('title') ?? '').toBe(description)
    await act(async () => { fireEvent.click(q('pb-preset-apply')!) })
    const row = within(q('pb-preset-sheet')!).getByText('기존 그룹 사용').closest('li')!
    expect.soft(row.querySelector('.pb-sheet-role-desc')!.textContent).toBe(description)
    await act(async () => { fireEvent.click(q('pb-preset-sheet-submit')!) })
    expect(transport.saveGroup).not.toHaveBeenCalledWith(expect.objectContaining({ id: stored.id }))
    expect(transport.saveGroup).toHaveBeenCalledTimes(2)
    expect(transport.savePatch).toHaveBeenCalledTimes(1)
  })

  it('does not repeat an accepted move on retry after an external group change', async () => {
    const first = makeFixtureSnapshot()
    const next = { current: first }
    const { transport, send } = await mountListening(first, next)
    vi.mocked(transport.savePatch).mockResolvedValueOnce(ok({ kind: 'storage_failure', reason: 'disk_full' }))
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    await toggleSeat(container, 'code-review', 'b-1')
    const apply = async () => {
      await act(async () => { fireEvent.click(q('pb-preset-sheet-submit')!) })
    }
    await apply()
    expect(q('pb-preset-sheet-error')).not.toBeNull()
    expect(transport.setKeeperGroup).toHaveBeenCalledTimes(1)
    // Another administrator moved b-1 back to builders before the retry.
    await send(patchbayChanged())
    expect(q('pb-preset-sheet-skip')).toBeNull()
    await apply()
    expect(transport.savePatch).toHaveBeenCalledTimes(2)
    expect(transport.setKeeperGroup).toHaveBeenCalledTimes(1)
  })

  it.each([
    ['app-builders', 'invalid_toml', 'pb-preset-sheet-submit'],
    ['app-builders', 'io_error', 'pb-preset-sheet-skip'],
    ['groups', 'dir_error', 'pb-preset-sheet-skip'],
  ])('does not replace an unread preset group (%s, %s) via %s', async (idOrFile, reason, action) => {
    const transport = makeMockTransport([])
    await mountRack({
      ...makeFixtureSnapshot(),
      refusedGroups: [{ idOrFile, reason, detail: 'unreadable' }],
    }, { transport })
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    await toggleSeat(container, 'code-review', 'b-1')
    await act(async () => { fireEvent.click(q(action)!) })
    expect(transport.saveGroup).not.toHaveBeenCalled()
    expect(transport.setKeeperGroup).not.toHaveBeenCalled()
    expect(transport.savePatch).not.toHaveBeenCalled()
    expect(within(q('pb-preset-sheet')!).getByRole('alert')).toBeTruthy()
  })

  it('can still apply a preset when an unrelated group is unreadable', async () => {
    const transport = makeMockTransport([])
    await mountRack({
      ...makeFixtureSnapshot(),
      refusedGroups: [{ idOrFile: 'unrelated', reason: 'invalid_toml', detail: null }],
    }, { transport })
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply', 'pb-preset-sheet-submit']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    expect(transport.saveGroup).toHaveBeenCalledWith(expect.objectContaining({ id: 'app-builders' }))
    expect(transport.savePatch).toHaveBeenCalledTimes(1)
  })

  it('rechecks group availability after the assignment sheet opens', async () => {
    const first = makeFixtureSnapshot()
    const next: { current: PatchbaySnapshot } = {
      current: { ...first, refusedGroups: [{ idOrFile: 'code-review', reason: 'io_error', detail: null }] },
    }
    const { send, transport } = await mountListening(first, next)
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    await send(patchbayChanged())
    const apply = async () => {
      await act(async () => { fireEvent.click(q('pb-preset-sheet-submit')!) })
    }
    await apply()
    expect(transport.saveGroup).not.toHaveBeenCalled()
    next.current = { ...first, groups: [...first.groups, { ...first.groups[0]!, id: 'code-review', members: [] }] }
    await send(patchbayChanged())
    await apply()
    expect(transport.saveGroup).not.toHaveBeenCalledWith(expect.objectContaining({ id: 'code-review' }))
    expect(transport.savePatch).toHaveBeenCalledTimes(1)
  })

  it('blocks a stale role assignment after its Keeper loses the profile', async () => {
    const first = { ...makeFixtureSnapshot(), configuredKeeperNames: ['b-1', 'r-1'] }
    const next = { current: { ...first, configuredKeeperNames: ['r-1'] } }
    const { transport, send } = await mountListening(first, next)
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    await toggleSeat(container, 'code-review', 'b-1')
    const field = q('pb-preset-seat-code-review-b-1') as HTMLInputElement
    expect(field.checked).toBe(true)
    await send(patchbayChanged())
    const submit = q('pb-preset-sheet-submit') as HTMLButtonElement
    expect(submit.disabled).toBe(true)
    expect(field.disabled).toBe(true)
    const warning = within(q('pb-preset-sheet')!).getByRole('alert')
    await act(async () => { fireEvent.click(within(warning).getByRole('button')) })
    expect(submit.disabled).toBe(false)
    await act(async () => { fireEvent.click(submit) })
    expect(transport.setKeeperGroup).not.toHaveBeenCalled()
    expect(transport.savePatch).toHaveBeenCalledTimes(1)
  })

  it('explains an empty assignment list and applies the preset without moving anyone', async () => {
    const transport = makeMockTransport([])
    await mountRack({ ...makeFixtureSnapshot(), groups: [], configuredKeeperNames: [], unresolvedKeepers: [] }, { transport })
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    const sheet = within(q('pb-preset-sheet')!)
    expect(sheet.getByRole('status').textContent).toContain('배정할 Keeper')
    expect(sheet.queryByRole('searchbox')).toBeNull()
    expect(q('pb-preset-sheet-skip')).toBeNull()
    await act(async () => { fireEvent.click(q('pb-preset-sheet-submit')!) })
    expect(transport.setKeeperGroup).not.toHaveBeenCalled()
    expect(transport.savePatch).toHaveBeenCalledTimes(1)
  })

  it('clears the Keeper search before dismissing the sheet from a filtered seat', async () => {
    const transport = makeMockTransport([])
    await mountRack(makeFixtureSnapshot(), { transport })
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    const sheet = q('pb-preset-sheet')!
    const search = within(sheet).getByRole('searchbox') as HTMLInputElement
    await act(async () => { fireEvent.input(search, { target: { value: 'b-1' } }) })
    const seat = q('pb-preset-seat-app-builders-b-1') as HTMLInputElement
    seat.focus()
    await act(async () => { fireEvent.click(seat) })
    expect(seat.checked).toBe(true)
    expect(q('pb-preset-seat-app-builders-b-2')).toBeNull()
    await act(async () => { fireEvent.keyDown(seat, { key: 'Escape' }) })
    expect(sheet.isConnected).toBe(true)
    expect(search.value).toBe('')
    expect(document.activeElement).toBe(search)
    expect(q('pb-preset-seat-app-builders-b-2')).not.toBeNull()
    expect(seat.checked).toBe(true)
    await act(async () => { fireEvent.keyDown(search, { key: 'Escape', repeat: true }) })
    expect(sheet.isConnected).toBe(true)
    await act(async () => { fireEvent.click(q('pb-preset-sheet-submit')!) })
    expect(transport.setKeeperGroup).toHaveBeenCalledTimes(1)
  })

  it('keeps the entered query on a repeated escape and stops a held Enter skipping steps', async () => {
    await mountRack(makeFixtureSnapshot())
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    const sheet = q('pb-preset-sheet')!
    const next = q('pb-preset-step-next')!
    next.focus()
    await act(async () => { fireEvent.click(next) })
    expect(q('pb-preset-step-code-review')!.getAttribute('aria-current')).toBe('step')
    const held = fireEvent.keyDown(next, { key: 'Enter', repeat: true })
    expect.soft(held).toBe(false)
    const search = within(sheet).getByRole('searchbox') as HTMLInputElement
    search.focus()
    await act(async () => { fireEvent.input(search, { target: { value: 'b-1' } }) })
    await act(async () => { fireEvent.keyDown(search, { key: 'Escape', repeat: true }) })
    expect(search.value).toBe('b-1')
    expect(sheet.isConnected).toBe(true)
  })

  it('seats Keepers group by group and separates applying a patch from moving people', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const transport = makeMockTransport(saved)
    await mountRack(makeFixtureSnapshot(), { transport })
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    const sheet = q('pb-preset-sheet')!
    expect(q('pb-preset-sheet-skip')).toBeNull()
    // The steps are the template's groups in its order, and the first one is open.
    expect([...sheet.querySelectorAll('.pb-sheet-step')].map((step) => step.getAttribute('data-testid')))
      .toEqual(['pb-preset-step-app-builders', 'pb-preset-step-code-review', 'pb-preset-step-sre-release'])
    expect(q('pb-preset-step-app-builders')!.getAttribute('aria-current')).toBe('step')
    expect(q('pb-preset-step-prev')!.getAttribute('aria-disabled')).toBe('true')
    await act(async () => { fireEvent.click(q('pb-preset-step-next')!) })
    expect(q('pb-preset-step-code-review')!.getAttribute('aria-current')).toBe('step')
    const seat = q('pb-preset-seat-code-review-b-1') as HTMLInputElement
    expect(seat.closest('label')!.textContent).toContain('지금 · builders')
    await act(async () => { fireEvent.click(seat) })
    expect(seat.checked).toBe(true)
    expect(q('pb-preset-step-code-review')!.textContent).toContain('1명')
    // A Keeper sits in one group: the next step shows where b-1 was chosen instead of a second box.
    await act(async () => { fireEvent.click(q('pb-preset-step-next')!) })
    const elsewhere = q('pb-preset-seat-sre-release-b-1') as HTMLInputElement
    expect(elsewhere.checked).toBe(false)
    const codeReview = findPatchbayPreset('preset-it-studio')!.groups.find((group) => group.id === 'code-review')!
    expect(elsewhere.closest('label')!.textContent).toContain(`${codeReview.name}에 고름`)
    // The last step's 다음 button keeps the focus and does nothing.
    const last = q('pb-preset-step-next')!
    expect(last.getAttribute('aria-disabled')).toBe('true')
    await act(async () => { fireEvent.click(last) })
    expect(q('pb-preset-step-sre-release')!.getAttribute('aria-current')).toBe('step')
    const search = within(sheet).getByRole('searchbox') as HTMLInputElement
    await act(async () => { fireEvent.input(search, { target: { value: 'R-1' } }) })
    expect(q('pb-preset-seat-sre-release-b-1')).toBeNull()
    expect(q('pb-preset-seat-sre-release-r-1')).not.toBeNull()
    await act(async () => { fireEvent.keyDown(search, { key: 'Escape' }) })
    expect(search.value).toBe('')
    expect(sheet.isConnected).toBe(true)
    await toggleSeat(container, 'code-review', 'b-1')
    expect((q('pb-preset-seat-code-review-b-1') as HTMLInputElement).checked).toBe(false)
    expect(q('pb-preset-sheet-skip')).toBeNull()
    await toggleSeat(container, 'app-builders', 'r-1')
    await act(async () => { fireEvent.click(q('pb-preset-sheet-skip')!) })
    expect(transport.setKeeperGroup).not.toHaveBeenCalled()
    expect(saved.map(p => p.id)).toEqual(['preset-it-studio'])
  })

  it('reads which services Keepers hold once the open preset has a group that asks for one', async () => {
    const templates = shippedPresetTemplates.map((template) => template.templateId !== 'preset-it-studio'
      ? template
      : {
          ...template,
          groups: template.groups.map((group) =>
            group.id === 'code-review' ? { ...group, requiredIdentities: ['github'] } : group),
        })
    await mountRack({ ...makeFixtureSnapshot(), templates }, { transport: makeMockTransport([]) })
    expect(vi.mocked(useKeeperIdentityConnections)).toHaveBeenLastCalledWith(false)
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    expect(vi.mocked(useKeeperIdentityConnections)).toHaveBeenLastCalledWith(true)
  })

  it('does not write a preset preview through the save button', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    await mountRack({ ...makeFixtureSnapshot(), patches: [] }, { savedCalls })
    await act(async () => {
      fireEvent.click(q('pb-preset-menu-btn')!)
    })
    await act(async () => {
      fireEvent.click(q('pb-preset-preset-it-studio')!)
    })
    expect(q('pb-preset-apply')).not.toBeNull()
    expect(saveButton().disabled).toBe(true)
    expect(saveButton().title).toContain('이 프리셋 적용')
    await act(async () => {
      fireEvent.click(saveButton())
    })
    expect(savedCalls).toEqual([])
  })

  it('keeps the unsaved patch when another preset is applied successfully', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    const transport = makeMockTransport(savedCalls)
    await mountRack(blankRackSnapshot(), { transport })
    await connectByDrag()
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply', 'pb-preset-sheet-submit']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    expect(savedCalls.map(patch => patch.id)).toEqual(['preset-it-studio'])
    expect(transport.loadSnapshot).not.toHaveBeenCalled()
    expect(patchSelect().value).toBe('blank-rack')
    expect(cableCount()).toBe(1)
    expect(saveButton().disabled).toBe(false)
    await leaveRack()
    await mountRack(blankRackSnapshot())
    expect(cableCount()).toBe(1)
  })

  it('does not offer to overwrite a saved patch with an open draft of that ID', async () => {
    const base = blankRackSnapshot()
    const savedCalls: Array<{ id: string; toml: string }> = []
    await mountRack({ ...base, patches: [{ ...base.patches[0]!, id: 'preset-it-studio' }] }, { savedCalls })
    await connectByDrag()
    for (const id of ['pb-preset-menu-btn', 'pb-preset-preset-it-studio', 'pb-preset-apply']) {
      await act(async () => { fireEvent.click(q(id)!) })
    }
    expect(q('pb-preset-mode-overwrite')).toBeNull()
    await act(async () => { fireEvent.click(q('pb-preset-sheet-submit')!) })
    expect(savedCalls.map(patch => patch.id)).toEqual(['preset-it-studio-1'])
    expect(patchSelect().value).toBe('preset-it-studio')
    expect(cableCount()).toBe(1)
  })

  it('keeps the patch that a preset preview set aside, not the preview', async () => {
    await mountRack(blankRackSnapshot())
    await connectByDrag()
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-it-studio"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="pb-preset-exit"]')).not.toBeNull()

    await leaveRack()
    await mountRack(blankRackSnapshot())
    expect(container.querySelector('[data-testid="pb-preset-exit"]')).toBeNull()
    expect(patchSelect().value).toBe('blank-rack')
    expect(cableCount()).toBe(1)
  })

  it('forgets the unsaved patch when the session changes', async () => {
    await mountRack(blankRackSnapshot())
    await connectByDrag()
    await leaveRack()
    bumpSessionEpoch()
    expect(leavePage()).toBe(false)
    await mountRack(blankRackSnapshot())
    expect(cableCount()).toBe(0)
    expect(saveButton().disabled).toBe(true)
  })

  it('shows every Keeper 받은함 jack before a cable is picked up', async () => {
    await mountRack(blankRackSnapshot())
    expect(container.querySelector('[data-testid="pb-mod-keepers"]')).not.toBeNull()
    for (const keeper of ['b-1', 'b-2', 'r-1', 'r-2']) {
      expect(jackEl(`keeper:${keeper}.in.inbox`)).not.toBeNull()
    }
  })

  // One card holds the jacks of every Keeper; a long name cut short must not take the event with it.
  it('names a Keeper card jack by its Keeper and its event on lines of their own, never by its address', async () => {
    const snap = blankRackSnapshot()
    const cable: PatchbayCable = {
      id: 'b1-done-to-r1',
      fromJack: 'keeper:b-1.out.turn_closed',
      toJack: 'keeper:r-1.in.inbox',
      wake: 'NOW',
      whenFilter: 'any',
      excludeActor: false,
      gate: null,
    }
    await mountRack({ ...snap, patches: [{ ...snap.patches[0]!, cables: [cable] }] })
    const socket = jackEl('keeper:b-1.out.turn_closed')!
    const port = socket.closest('.pb-port')!
    expect(port.querySelector('.pb-port-owner')?.textContent).toBe('b-1')
    expect(port.querySelector('.pb-port-event')?.textContent).toBe('턴 종료')
    expect(socket.getAttribute('aria-label')).toBe('내보냄 b-1 턴 종료')
    const tips = [...port.querySelectorAll('[title]')].map((el) => el.getAttribute('title') ?? '')
    expect(tips.length).toBeGreaterThan(0)
    expect(tips.filter((tip) => tip.includes('keeper:'))).toEqual([])
  })

  it('lists the endings of a check on a group that has one and on its members, and on no other card', async () => {
    const snap = blankRackSnapshot()
    const check = { name: 'page', runner: 'web-checker', harnessSha256: 'a'.repeat(64), timeoutSec: 600, argv: ['sh', 'check.sh'], steps: ['render'] }
    await mountRack({
      ...snap,
      groups: snap.groups.map((group) => (group.id === 'builders' ? { ...group, checks: [check] } : group)),
    })
    for (const button of [...container.querySelectorAll<HTMLButtonElement>('[data-testid^="pb-expand-"]')]) {
      await act(async () => {
        fireEvent.click(button)
      })
    }
    for (const port of ['check_passed', 'check_failed', 'check_stopped', 'check_invalid']) {
      for (const module of ['group:builders', 'keeper:b-1', 'keeper:b-2']) {
        expect(jackEl(`${module}.out.${port}`), `${module} ${port}`).not.toBeNull()
      }
      for (const module of ['group:reviewers', 'keeper:r-1']) {
        expect(jackEl(`${module}.out.${port}`), `${module} ${port}`).toBeNull()
      }
    }
    expect(jackEl('group:reviewers.out.task_submitted')).not.toBeNull()
    expect(jackEl('keeper:r-1.out.turn_closed')).not.toBeNull()
  })

  it('gives every jack on the rack its own spoken name, so two group cards never share one', async () => {
    await mountRack(makeFixtureSnapshot())
    await startEditing(container)
    for (const button of [...container.querySelectorAll<HTMLButtonElement>('[data-testid^="pb-expand-"]')]) {
      await act(async () => {
        fireEvent.click(button)
      })
    }
    const names = [...container.querySelectorAll('.pb-sock')].map((el) => el.getAttribute('aria-label') ?? '')
    expect(names).toContain('받음 builders 구성원 1명')
    expect(names).toContain('받음 reviewers 구성원 1명')
    expect(names.filter((name, i) => names.indexOf(name) !== i)).toEqual([])
  })

  it('offers tool results without proposing an unproduced call, and honors a server that produces it', async () => {
    const snap = makeFixtureSnapshot()
    const live = 'tool:masc_lane_act.out.called'
    await mountRack({ ...snap, outJacks: [{ jack: live, produced: true }] })
    await startEditing(container)
    await act(async () => { fireEvent.click(container.querySelector('[data-testid="pb-expand-tools"]')!) })
    expect(jackEl('tool:masc_transition.out.called')).toBeNull()
    expect(jackEl('tool:masc_transition.out.succeeded')).not.toBeNull()
    expect(jackEl('tool:masc_transition.out.failed')).not.toBeNull()
    expect(jackEl(live)).not.toBeNull()
  })

  it('preserves a saved tool call wire without offering a second silent wire', async () => {
    const fromJack = 'tool:masc_transition.out.called'
    const snap = makeFixtureSnapshot()
    const patch = snap.patches[0]!
    const cable = { ...patch.cables.find((wire) => wire.id === 'tool-to-refresh')!, fromJack }
    await mountRack({
      ...snap, outJacks: [{ jack: fromJack, produced: false }],
      patches: [{ ...patch, cables: [cable] }],
    })
    expect(jackEl(fromJack)?.getAttribute('data-silent')).toBe('true')
    expect(moduleAddrKey(parseOutJack(fromJack)!.owner)).toBe(fromJack.split('.out.')[0])
    expect(container.querySelector('[data-testid="patchbay-cable-tool-to-refresh"]')?.getAttribute('data-flow-state')).toBe('silent')
    await startEditing(container)
    const jack = jackEl(fromJack)!
    expect(jack.getAttribute('aria-disabled')).toBe('true')
    await act(async () => { fireEvent.click(jack) })
    expect(armedStrip()).toBeNull()
    await dragCableOutOf(fromJack)
    expect(armedStrip()).toBeNull()
  })

  it('marks a jack the server says nothing rings, and draws its cable 울리지 않음 instead of waiting for a first signal', async () => {
    const snap = blankRackSnapshot()
    const cable: PatchbayCable = {
      id: 'b1-submits-to-r1',
      fromJack: 'keeper:b-1.out.task_submitted',
      toJack: 'keeper:r-1.in.inbox',
      wake: 'NOW',
      whenFilter: 'any',
      excludeActor: false,
      gate: null,
    }
    await mountRack({
      ...snap,
      outJacks: [{ jack: 'keeper:b-1.out.task_submitted', produced: false }, { jack: 'keeper:b-1.out.turn_closed', produced: true }],
      patches: [{ ...snap.patches[0]!, cables: [cable] }],
    })
    const socket = jackEl('keeper:b-1.out.task_submitted')!
    expect(socket.getAttribute('data-silent')).toBe('true')
    expect(socket.getAttribute('aria-label')).toContain('출력 없음')
    expect(container.querySelector('[data-testid="patchbay-cable-b1-submits-to-r1"]')?.getAttribute('data-flow-state')).toBe('silent')
    expect(container.querySelector('[data-testid="pb-status-line"]')?.textContent).toContain('출력 없음 1')
 
    // A preview from it would draw a signal that cannot happen, so the rack says why and draws none.
    const toastMark = Math.max(0, ...shellToasts.peek().map((t) => t.id))
    await act(async () => {
      fireEvent.click(socket, { shiftKey: true })
    })
    expect(shellToasts.peek().filter((t) => t.id > toastMark)).toHaveLength(1)
    expect(container.querySelector('[data-testid="patchbay-cable-b1-submits-to-r1"]')?.getAttribute('data-pulsing')).not.toBe('true')
    expect(socket.getAttribute('title')).not.toContain('통과 미리보기')
  })

  it('takes the saved cable’s answer inside its patch over the snapshot’s for the same jack', async () => {
    const snap = blankRackSnapshot()
    const cable: PatchbayCable = {
      id: 'done-to-r1',
      fromJack: 'addon:run1/wkbl.out.action_completed:publish_card',
      toJack: 'keeper:r-1.in.inbox',
      wake: 'NOW',
      whenFilter: 'any',
      excludeActor: false,
      gate: null,
      fromJackProduced: false,
    }
    await mountRack({
      ...snap,
      outJacks: [{ jack: 'addon:run1/wkbl.out.action_completed:publish_card', produced: true }],
      patches: [{ ...snap.patches[0]!, cables: [cable] }],
    })
    expect(container.querySelector('[data-testid="patchbay-cable-done-to-r1"]')?.getAttribute('data-flow-state')).toBe('silent')
  })

  it.each(['sender', 'receiver', 'filter'] as const)('keeps a restored draft’s passage log tied to both saved jacks after a %s edit', async (edit) => {
    const snapshot = makeFixtureSnapshot()
    const draft = snapshot.patches[0]!
    const picked = draft.cables.find((c) => c.id === 'gate-to-review')!
    const change = edit === 'sender' ? { fromJack: 'utility:release-gate.out.fire' }
      : edit === 'receiver' ? { toJack: 'keeper:r-1.in.inbox' } : { whenFilter: 'has_ref:task' }
    const saved = { ...draft, cables: draft.cables.map((c) => c.id === picked.id ? { ...c, ...change } : c) }
    keepUnsavedPatch({ ...draft, toml: renderPatchToml(draft) }, false)
    const read = vi.fn(async () => ok({
      kind: 'lines' as const, total: 0, newest: [], waiting: null, unreadQueues: [],
    }))
    await mountRack({ ...snapshot, patches: [{ ...saved, toml: renderPatchToml(saved) }] }, {
      transport: { ...makeMockTransport([]), cablePassages: read },
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="patchbay-cable-gate-to-review"] .pb-cable-hit')!)
    })
    const strip = within(within(container).getByTestId('patchbay-cable-strip'))
    const open = strip.queryByTestId('pb-cable-passages-btn')
    if (edit === 'filter') {
      expect(open).not.toBeNull()
      await act(async () => { fireEvent.click(open!) })
      expect(read).toHaveBeenCalledWith(draft.id, picked.id, picked.fromJack, picked.toJack,
        CABLE_PASSAGES_SHOWN, expect.anything())
    } else {
      expect(open).toBeNull()
      expect(read).not.toHaveBeenCalled()
    }
  })

  it('reads a saved cable’s passage lines only when its log is opened, and says why the log is empty', async () => {
    const asked: Array<{
      readonly patchId: string
      readonly cableId: string
      readonly fromJack: string
      readonly toJack: string
      readonly limit: number
    }> = []
    const nowSec = Date.now() / 1000
    type Answer = Awaited<ReturnType<NonNullable<PatchbayTransport['cablePassages']>>>
    let answer: Answer = ok({
      kind: 'lines',
      total: 12,
      newest: [
        { at: nowSec - 125, subjectKey: 'task-7', channelId: null, keeperName: 'reviewer-1', outcome: { kind: 'delivered' }, inQueue: false },
        {
          at: nowSec - 3700,
          subjectKey: 'task-6',
          channelId: null,
          keeperName: null,
          outcome: { kind: 'undelivered', reason: 'keeper_absent', detail: null },
          inQueue: null,
        },
      ],
      waiting: { rowCount: 0, oldestAt: null },
      unreadQueues: [],
    })
    let held: ((value: Answer) => void) | null = null
    const transport: PatchbayTransport = {
      ...makeMockTransport([]),
      cablePassages: vi.fn((patchId: string, cableId: string, fromJack: string, toJack: string, limit: number) => {
        asked.push({ patchId, cableId, fromJack, toJack, limit })
        if (held === null) return Promise.resolve(answer)
        return new Promise<Answer>((resolve) => {
          held = resolve
        })
      }),
    }
    const snapshot = makeFixtureSnapshot()
    const patch = snapshot.patches[0]!
    await mountRack(snapshot, { transport })
    const onRack = (testId: string) => container.querySelector(`[data-testid="${testId}"]`)
    const press = async (testId: string) => {
      await act(async () => {
        fireEvent.click(onRack(testId)!)
      })
    }
    const pickCable = async (id: string) => {
      await act(async () => {
        fireEvent.click(container.querySelector(`[data-testid="patchbay-cable-${id}"] .pb-cable-hit`)!)
      })
      expect(onRack('patchbay-cable-strip')).not.toBeNull()
    }
    const logText = () => onRack('pb-cable-passages')?.textContent ?? ''

    // Every saved cable has the log: the record holds a line for a cable into a utility too.
    await pickCable('submit-to-gate')
    expect(onRack('pb-cable-passages-btn')).not.toBeNull()

    await pickCable('gate-to-review')
    expect(onRack('pb-cable-passages')).toBeNull()
    expect(asked).toEqual([])
    await press('pb-cable-passages-btn')
    await waitFor(() => {
      expect(container.querySelectorAll('[data-testid="pb-cable-passage"]')).toHaveLength(2)
    })
    const gateToReview = patch.cables.find((c) => c.id === 'gate-to-review')!
    expect(asked).toEqual([{
      patchId: patch.id,
      cableId: 'gate-to-review',
      fromJack: gateToReview.fromJack,
      toJack: gateToReview.toJack,
      limit: CABLE_PASSAGES_SHOWN,
    }])
    const rows = [...container.querySelectorAll('[data-testid="pb-cable-passage"]')].map((row) => row.textContent ?? '')
    expect(rows[0]).toContain('task-7')
    expect(rows[0]).toContain('reviewer-1')
    expect(rows[0]).toContain(passageOutcomeLabel({ kind: 'delivered' }, 'receiver')[0])
    expect(rows[0]).toContain('2분 전')
    expect(rows[1]).toContain(passageOutcomeLabel({ kind: 'undelivered', reason: 'keeper_absent', detail: null }, 'receiver')[0])
    expect(logText()).toContain(cablePassagesCountText(2, 12))

    answer = ok({ kind: 'lines', total: 0, newest: [], waiting: { rowCount: 0, oldestAt: null }, unreadQueues: [] })
    await press('pb-cable-passages-reread')
    await waitFor(() => {
      expect(logText()).toContain(CABLE_PASSAGES_TEXT.none)
    })

    answer = ok({ kind: 'unreadable', detail: '2026-12/11.jsonl: bad json' })
    await press('pb-cable-passages-reread')
    await waitFor(() => {
      expect(logText()).toContain(cablePassagesFailedText('2026-12/11.jsonl: bad json'))
    })

    answer = err({ kind: 'network', status: 0, code: 'network', message: 'offline', retryable: true })
    await press('pb-cable-passages-reread')
    await waitFor(() => {
      expect(logText()).toContain(cablePassagesFailedText('offline'))
    })

    // An answer that comes after the log was closed does not open it again.
    held = () => undefined
    await press('pb-cable-passages-reread')
    expect(logText()).toContain(CABLE_PASSAGES_TEXT.reading)
    const late = held
    await press('pb-cable-passages-btn')
    expect(onRack('pb-cable-passages')).toBeNull()
    await act(async () => {
      late(ok({
        kind: 'lines',
        total: 1,
        newest: [{ at: nowSec, subjectKey: 'task-9', channelId: null, keeperName: 'late', outcome: { kind: 'delivered' }, inQueue: false }],
        waiting: { rowCount: 0, oldestAt: null },
        unreadQueues: [],
      }))
      await Promise.resolve()
    })
    expect(onRack('pb-cable-passages')).toBeNull()
    expect(container.querySelector('[data-testid="pb-cable-passage"]')).toBeNull()
    held = null
  })

  describe('보기 and 편집', () => {
    // 「WKBL 넘겨주기」: one domain port wired to three Keepers, on a rack whose Add-on, groups,
    // tools and other Keeper this patch does not use. A second patch has no cable yet.
    const handoffSnapshot = (): PatchbaySnapshot => {
      const base = makeFixtureSnapshot()
      const toKeeper = (id: string, keeper: string): PatchbayCable => ({
        id,
        fromJack: 'domain:verifier.out.verdict_approved',
        toJack: `keeper:${keeper}.in.inbox`,
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
      })
      return {
        ...base,
        configuredKeeperNames: ['wkbl-data', 'wkbl-front', 'wkbl-web-leader', 'music-keeper'],
        patches: [
          {
            id: 'wkbl-handoff',
            revision: 'handoff-base',
            name: 'WKBL 넘겨주기',
            description: '',
            enabled: true,
            operatorAuthority: false,
            toml: '',
            walks: [],
            utilities: [],
            cables: [toKeeper('c1', 'wkbl-data'), toKeeper('c2', 'wkbl-front'), toKeeper('c3', 'wkbl-web-leader')],
          },
          blankRackSnapshot().patches[0]!,
        ],
      }
    }
    const onRack = (testId: string) => container.querySelector<HTMLElement>(`[data-testid="${testId}"]`)
    const press = async (testId: string) => {
      await act(async () => {
        fireEvent.click(onRack(testId)!)
      })
    }
    const choosePatch = async (patchId: string) => {
      await act(async () => {
        fireEvent.change(onRack('patchbay-patch-select')!, { target: { value: patchId } })
      })
    }
    const mode = () => onRack('pb-mode-toggle')?.dataset.mode
    // What a reader hid lives in this browser across tests; each test starts with every module shown.
    afterEach(() => {
      hiddenModulesByPatch.value = new Map()
    })

    // 「새 패치」 lived only in the 추가 menu, which 보기 does not draw, so a reader on a saved
    // patch with cables had no way to start another patch.
    it('starts a new patch from 보기', async () => {
      await mountRack(handoffSnapshot())
      expect(mode()).toBe('view')

      await press('patchbay-new-patch-btn')
      expect(mode()).toBe('view')
      const input = onRack('patchbay-new-patch-input') as HTMLInputElement
      const slug = input.value
      expect(slug).not.toBe('')
      await act(async () => {
        fireEvent.submit(input.closest('form')!)
      })

      expect((onRack('patchbay-patch-select') as HTMLSelectElement).value).toBe(slug)
      expect(mode()).toBe('edit')
    })

    it('opens a saved patch with cables in 보기 and draws only the modules its cables name', async () => {
      await mountRack(handoffSnapshot())
      expect(mode()).toBe('view')
      expect(onRack('pb-mode-toggle')?.textContent?.trim()).toBe('편집 시작')

      expect(onRack('pb-jack-domain:verifier.out.verdict_approved')).not.toBeNull()
      expect(onRack('pb-jack-domain:tasks.out.task_submitted')).toBeNull()
      for (const keeper of ['wkbl-data', 'wkbl-front', 'wkbl-web-leader']) {
        expect(onRack(`pb-jack-keeper:${keeper}.in.inbox`)).not.toBeNull()
      }
      expect(onRack('pb-jack-keeper:music-keeper.in.inbox')).toBeNull()
      expect(onRack('pb-jack-keeper:b-1.in.inbox')).toBeNull()
      expect(onRack('pb-mod-addon-run1-wkbl')).toBeNull()
      expect(onRack('pb-mod-group-builders')).toBeNull()
      expect(onRack('pb-mod-tools')).toBeNull()
      expect(onRack('pb-zone-logic')).toBeNull()

      // Adding, saving and deleting are 편집 steps; a patch with nothing unsaved has nothing to save.
      expect(onRack('pb-add-menu-btn')).toBeNull()
      expect(onRack('patchbay-delete-btn')).toBeNull()
      expect(onRack('patchbay-save-btn')).toBeNull()

      // A jack does not pick up a cable here, and says how to change that.
      const toastMark = Math.max(0, ...shellToasts.peek().map((t) => t.id))
      await press('pb-jack-domain:verifier.out.verdict_approved')
      expect(onRack('patchbay-armed-strip')).toBeNull()
      expect(shellToasts.peek().filter((t) => t.id > toastMark).map((t) => t.message))
        .toEqual(['보기 중입니다. 연결을 바꾸려면 「편집 시작」을 누르세요.'])

      // A cable's settings are shown, not changed.
      await press('pb-flow-chip-1')
      expect(onRack('patchbay-cable-strip')).not.toBeNull()
      expect(onRack('pb-cable-unplug')).toBeNull()
      expect((onRack('pb-wake-NOW') as HTMLButtonElement).disabled).toBe(true)
    })

    it('closes the card of a Keeper in no group when its module is hidden, so showing it again leaves the card shut', async () => {
      await mountRack(handoffSnapshot())
      const chip = () => onRack('pb-direct-keeper-wkbl-front')
      await press('pb-direct-keeper-wkbl-front')
      expect(chip()?.getAttribute('aria-expanded')).toBe('true')
      await press('pb-modules-menu-btn')
      await press('pb-module-toggle-keeper:wkbl-front')
      expect(chip()).toBeNull()
      expect(container.querySelectorAll('.pb-keeper-card').length).toBe(0)
      await press('pb-module-toggle-keeper:wkbl-front')
      expect(chip()).not.toBeNull()
      expect(container.querySelectorAll('.pb-keeper-card').length).toBe(0)
    })

    it('spends Esc on a pinned flow chip, not on the card of a hidden Keeper', async () => {
      await mountRack(handoffSnapshot())
      await press('pb-direct-keeper-wkbl-front')
      await press('pb-modules-menu-btn')
      await press('pb-module-toggle-keeper:wkbl-front')
      await press('pb-modules-menu-btn')
      await press('pb-flow-chip-1')
      expect(onRack('patchbay-cable-strip')).not.toBeNull()
      await act(async () => {
        fireEvent.keyDown(window, { key: 'Escape' })
      })
      expect(onRack('patchbay-cable-strip')).toBeNull()
    })

    it('keeps the card of a Keeper in no group open across the stages, which seat it on its own Keeper card', async () => {
      await mountRack(handoffSnapshot())
      await press('pb-direct-keeper-wkbl-front')
      expect(container.querySelectorAll('.pb-keeper-card').length).toBe(1)
      await press('pb-view-stage')
      await press('pb-view-shelf')
      // The stages seat it as a Keeper card and its key stays; the shelf draws the same card again.
      expect(onRack('pb-direct-keeper-wkbl-front')?.getAttribute('aria-expanded')).toBe('true')
    })

    it('hides a module from this patch’s 보기, remembers it per patch, and draws it again in 편집', async () => {
      // Another patch's choice is its own: it hides nothing here.
      hiddenModulesByPatch.value = new Map([['blank-rack', ['keeper:wkbl-front']]])
      await mountRack(handoffSnapshot())
      const titles = () => [...container.querySelectorAll('[data-testid^="pb-module-toggle-"] .pb-pop-title')]
        .map((el) => el.textContent)
      const drawnCables = () => container.querySelectorAll('[data-cable-id]').length
      const statusLine = () => onRack('pb-status-line')?.textContent

      // The patch list says how the other patch is doing; the 상태 row beside it speaks for the open one.
      const options = [...container.querySelectorAll<HTMLOptionElement>('[data-testid="patchbay-patch-select"] option')]
        .map((option) => option.textContent?.replace(/\s+/g, ' ').trim())
      expect(options).toEqual(['WKBL 넘겨주기', 'blank-rack · 켜짐 · 마지막 통과 아직 없음'])

      expect(onRack('pb-jack-keeper:wkbl-front.in.inbox')).not.toBeNull()
      expect(onRack('pb-modules-menu-btn')?.getAttribute('aria-pressed')).toBe('false')
      await press('pb-modules-menu-btn')
      expect(titles()).toEqual(['기본 이벤트 · 검증', 'Keeper · wkbl-data', 'Keeper · wkbl-front', 'Keeper · wkbl-web-leader'])

      const cablesBefore = drawnCables()
      const statusBefore = statusLine()
      await press('pb-module-toggle-keeper:wkbl-front')
      expect(onRack('pb-jack-keeper:wkbl-front.in.inbox')).toBeNull()
      expect(onRack('pb-jack-keeper:wkbl-data.in.inbox')).not.toBeNull()
      // Its cable goes with it; the 상태 row still counts every cable.
      expect(drawnCables()).toBe(cablesBefore - 1)
      expect(statusLine()).toBe(statusBefore)
      expect(onRack('pb-module-toggle-keeper:wkbl-front')?.getAttribute('aria-checked')).toBe('false')
      expect(onRack('pb-modules-menu-btn')?.getAttribute('aria-pressed')).toBe('true')
      expect(hiddenModulesByPatch.peek()).toEqual(new Map([
        ['blank-rack', ['keeper:wkbl-front']],
        ['wkbl-handoff', ['keeper:wkbl-front']],
      ]))

      // 편집 draws every module, and there is nothing to hide there.
      await press('pb-mode-toggle')
      expect(mode()).toBe('edit')
      expect(onRack('pb-jack-keeper:wkbl-front.in.inbox')).not.toBeNull()
      expect(onRack('pb-modules-menu-btn')).toBeNull()

      // Coming back to 보기 finds the module still hidden.
      await choosePatch('blank-rack')
      await choosePatch('wkbl-handoff')
      expect(mode()).toBe('view')
      expect(onRack('pb-jack-keeper:wkbl-front.in.inbox')).toBeNull()

      await press('pb-modules-menu-btn')
      await press('pb-modules-show-all')
      expect(onRack('pb-jack-keeper:wkbl-front.in.inbox')).not.toBeNull()
      expect(drawnCables()).toBe(cablesBefore)
      expect(onRack('pb-modules-menu-btn')?.getAttribute('aria-pressed')).toBe('false')
      expect(hiddenModulesByPatch.peek()).toEqual(new Map([['blank-rack', ['keeper:wkbl-front']]]))
    })

    it('opens a saved patch whose id is also a name every object has', async () => {
      const snap = handoffSnapshot()
      await mountRack({ ...snap, patches: [{ ...snap.patches[0]!, id: 'constructor' }] })
      expect(onRack('patchbay-rack-root')).not.toBeNull()
      expect(mode()).toBe('view')
      expect(onRack('pb-modules-menu-btn')?.getAttribute('aria-pressed')).toBe('false')
    })

    it('says the other patches’ state from the server’s groups while a preset is previewed', async () => {
      const snap = handoffSnapshot()
      const groups = snap.groups.map((g) =>
        g.id === 'reviewers' ? { ...g, members: g.members.map((m) => ({ ...m, status: 'BUSY' as const })) } : g)
      const gated: PatchbayPatch = {
        ...snap.patches[1]!,
        id: 'gated',
        name: 'gated',
        cables: [{
          id: 'g1',
          fromJack: 'domain:verifier.out.verdict_approved',
          toJack: 'keeper:wkbl-data.in.inbox',
          wake: 'NOW',
          whenFilter: 'any',
          excludeActor: false,
          gate: 'group_has_idle:reviewers',
        }],
      }
      await mountRack({ ...snap, groups, patches: [...snap.patches, gated] })
      const gatedLine = () =>
        [...container.querySelectorAll<HTMLOptionElement>('[data-testid="patchbay-patch-select"] option')]
          .find((o) => o.value === 'gated')?.textContent?.replace(/\s+/g, ' ').trim()
      expect(gatedLine()).toBe('gated · 켜짐 · 마지막 통과 아직 없음 · 차단 1')
      // The preview draws its own groups on the rack; the saved patch still runs on the server's.
      await press('pb-preset-menu-btn')
      await press('pb-preset-preset-tool-tapout-rescue')
      expect(gatedLine()).toBe('gated · 켜짐 · 마지막 통과 아직 없음 · 차단 1')
    })

    it('lets a pinned flow chip go when Esc puts it down, though the pointer never left it', async () => {
      await mountRack(handoffSnapshot())
      // Pressing the chip swaps the chip row for the cable strip under the pointer, so no mouseleave comes.
      await act(async () => {
        fireEvent.mouseEnter(onRack('pb-flow-chip-1')!)
      })
      await press('pb-flow-chip-1')
      expect(onRack('patchbay-cable-strip')).not.toBeNull()
      await act(async () => {
        fireEvent.keyDown(window, { key: 'Escape' })
      })
      expect(onRack('patchbay-cable-strip')).toBeNull()
      expect(onRack('pb-flow-chip-1')?.dataset.active).toBe('false')
      expect(container.querySelector('.pb-cable--focused')).toBeNull()
    })

    it('draws the whole rack in 편집 and marks the modules the patch does not use', async () => {
      await mountRack(handoffSnapshot())
      await startEditing(container)
      expect(onRack('pb-mode-toggle')?.textContent?.trim()).toBe('보기로 돌아가기')

      expect(onRack('pb-mod-domain')?.dataset.unused).toBe('false')
      expect(onRack('pb-mod-keepers')?.dataset.unused).toBe('false')
      expect(onRack('pb-mod-addon-run1-wkbl')?.dataset.unused).toBe('true')
      expect(onRack('pb-mod-group-builders')?.dataset.unused).toBe('true')
      expect(onRack('pb-mod-tools')?.dataset.unused).toBe('true')
      expect(onRack('pb-mod-util-release-gate')).toBeNull()
      expect(onRack('pb-jack-keeper:music-keeper.in.inbox')).not.toBeNull()
      expect(onRack('pb-add-menu-btn')).not.toBeNull()
      expect(onRack('patchbay-delete-btn')).not.toBeNull()
      expect((onRack('patchbay-save-btn') as HTMLButtonElement).disabled).toBe(true)

      await press('pb-jack-domain:verifier.out.verdict_approved')
      expect(onRack('patchbay-armed-strip')).not.toBeNull()
      // Going back to 보기 puts the cable down.
      await press('pb-mode-toggle')
      expect(mode()).toBe('view')
      expect(onRack('patchbay-armed-strip')).toBeNull()
    })

    it('opens each patch in its own mode: a patch with no cable, a new patch, a preset and a walkthrough in 편집', async () => {
      const snap = handoffSnapshot()
      const handoff = snap.patches[0]!
      const template: PatchbayTemplate = {
        templateId: 'handoff-template',
        patch: { ...handoff, id: 'handoff-template', name: 'WKBL 넘겨주기 틀' },
        groups: [],
        card: null,
      }
      await mountRack({ ...snap, templates: [template, ...shippedPresetTemplates] })
      // Every step starts in 보기, so each 편집 below comes from the patch shown, not from the last mode.
      expect(mode()).toBe('view')
      await choosePatch('blank-rack')
      expect(mode()).toBe('edit')
      // The choice made on one patch is not carried to the next.
      await choosePatch('wkbl-handoff')
      expect(mode()).toBe('view')

      await press('pb-preset-menu-btn')
      await press(`pb-preset-${PATCHBAY_PRESETS[0]!.id}`)
      expect(mode()).toBe('edit')
      await press('pb-preset-exit')
      expect(mode()).toBe('view')

      await press('pb-walkthrough-menu-btn')
      await press(`pb-walkthrough-${PATCHBAY_WALKTHROUGH_TRACKS[0]!.id}`)
      expect(mode()).toBe('edit')
      expect((onRack('pb-mode-toggle') as HTMLButtonElement).disabled).toBe(true)
      await press('pb-walkthrough-exit')
      expect(mode()).toBe('view')

      // A template opened from 보기 is a new patch with cables: it opens in 편집, unsaved.
      await press('pb-preset-menu-btn')
      await press('pb-template-handoff-template')
      expect((onRack('patchbay-patch-select') as HTMLSelectElement).value).toBe('handoff-template')
      expect(onRack('patchbay-unsaved-tag')).not.toBeNull()
      expect(mode()).toBe('edit')
    })

    // The handoff with a tool cable into the builders group and an empty group it reaches.
    const handoffWithGroups = (): PatchbaySnapshot => {
      const snap = handoffSnapshot()
      const handoff = snap.patches[0]!
      const extra = (id: string, fromJack: string, toJack: string): PatchbayCable => ({
        id,
        fromJack,
        toJack,
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
      })
      const emptyCrew: PatchbayGroup = { ...snap.groups[0]!, id: 'empty-crew', name: 'empty-crew', members: [] }
      return {
        ...snap,
        groups: [...snap.groups, emptyCrew],
        patches: [
          {
            ...handoff,
            operatorAuthority: true,
            cables: [
              ...handoff.cables,
              extra('c4', 'tool:masc_transition.out.succeeded', 'group:builders.in.dispatch_one'),
              extra('c5', 'domain:verifier.out.verdict_rejected', 'group:empty-crew.in.dispatch_one'),
            ],
          },
          snap.patches[1]!,
        ],
      }
    }

    it('changes neither the patch nor the server\'s groups in 보기: no member moves, no group delete', async () => {
      const assigned: Array<{ keeperName: string; groupId: string | null }> = []
      await mountRack(handoffWithGroups(), { transport: makeMockTransport([], assigned) })
      expect(mode()).toBe('view')
      expect(onRack('pb-mod-group-builders')).not.toBeNull()
      expect(onRack('pb-mod-group-empty-crew')).not.toBeNull()

      // Members stay where they are, and an empty group stays.
      expect(onRack('pb-group-keepers-builders')).toBeNull()
      expect(onRack('pb-mod-group-empty-crew')?.querySelector('button[title="그룹 삭제"]')).toBeNull()

      await startEditing(container)
      expect(onRack('pb-group-keepers-builders')).not.toBeNull()
      expect(onRack('pb-mod-group-empty-crew')?.querySelector('button[title="그룹 삭제"]')).not.toBeNull()
      await press('pb-mode-toggle')
      expect(mode()).toBe('view')
      expect(assigned).toEqual([])
    })

    const wiredTool = 'pb-jack-tool:masc_transition.out.succeeded'
    const searchTools = async (text: string) => {
      if (onRack('pb-tool-filter') === null) await press('pb-expand-tools')
      await act(async () => {
        fireEvent.input(onRack('pb-tool-filter')!, { target: { value: text } })
      })
    }

    it('keeps the tool search to 편집: 보기 draws every wired tool, and 편집 gets the search back', async () => {
      await mountRack(handoffWithGroups())
      expect(onRack(wiredTool)).not.toBeNull()

      await startEditing(container)
      await searchTools('zzz')
      expect(onRack(wiredTool)).toBeNull()
      await press('pb-mode-toggle')
      expect(mode()).toBe('view')
      expect(onRack(wiredTool)).not.toBeNull()
      expect(onRack('pb-tool-filter')).toBeNull()

      await startEditing(container)
      expect((onRack('pb-tool-filter') as HTMLInputElement).value).toBe('zzz')
      expect(onRack(wiredTool)).toBeNull()
    })

    it('draws the wired tool when a delete leaves the rack in 보기 on the next patch', async () => {
      const snap = handoffWithGroups()
      const handoff = snap.patches[0]!
      const oldRoute: PatchbayPatch = { ...handoff, id: 'old-route', name: '옛 길', cables: handoff.cables.slice(0, 1) }
      await mountRack({ ...snap, patches: [oldRoute, handoff] })
      expect((onRack('patchbay-patch-select') as HTMLSelectElement).value).toBe('old-route')

      await startEditing(container)
      await searchTools('zzz')
      await press('patchbay-delete-btn')
      await press('patchbay-delete-btn')
      await waitFor(() => {
        expect((onRack('patchbay-patch-select') as HTMLSelectElement).value).toBe('wkbl-handoff')
      })
      expect(mode()).toBe('view')
      expect(onRack(wiredTool)).not.toBeNull()
    })

    it('draws the wired tool when closing a preset preview brings the rack back to 보기', async () => {
      await mountRack(handoffWithGroups())
      await startEditing(container)
      await searchTools('zzz')
      await press('pb-preset-menu-btn')
      await press(`pb-preset-${PATCHBAY_PRESETS[0]!.id}`)
      expect(mode()).toBe('edit')
      await press('pb-preset-exit')
      expect(mode()).toBe('view')
      expect(onRack(wiredTool)).not.toBeNull()
    })

    it('hides 「이 프리셋 적용」 in 보기: applying makes groups and seats Keepers', async () => {
      await mountRack(handoffSnapshot())
      await press('pb-preset-menu-btn')
      await press(`pb-preset-${PATCHBAY_PRESETS[0]!.id}`)
      expect(mode()).toBe('edit')
      expect(onRack('pb-preset-apply')).not.toBeNull()
      await press('pb-mode-toggle')
      expect(mode()).toBe('view')
      expect(onRack('pb-preset-apply')).toBeNull()
    })

    it('keeps a failed save on the notice line when the mode changes', async () => {
      const transport: PatchbayTransport = {
        ...makeMockTransport([]),
        savePatch: vi.fn(async () =>
          err({ kind: 'server' as const, status: 500, code: null, message: 'write failed', retryable: true })),
      }
      await mountRack(handoffSnapshot(), { transport })
      expect(mode()).toBe('view')
      await press('patchbay-toggle-enabled')
      await press('patchbay-save-btn')
      await waitFor(() => {
        expect(onRack('patchbay-error')?.textContent).toContain('write failed')
      })
      await press('pb-mode-toggle')
      expect(mode()).toBe('edit')
      expect(onRack('patchbay-error')?.textContent).toContain('write failed')
    })

    it('opens the 분류 menu from its button\'s right edge, since the 보기 group sits at the right end', async () => {
      await mountRack(handoffSnapshot())
      await press('pb-filter-menu-btn')
      const filter = onRack('pb-group-view')?.querySelector('[role="dialog"]')
      expect(filter?.getAttribute('data-align')).toBe('right')
      expect(filter).toBe(document.activeElement)
      expect(onRack('pb-filter-menu-btn')?.getAttribute('aria-controls')).toBe(filter?.id)
      await act(async () => { fireEvent.keyDown(filter!, { key: 'Escape' }) })
      expect(onRack('pb-filter-menu-btn')).toBe(document.activeElement)
      expect(onRack('pb-filter-menu-btn')?.getAttribute('aria-expanded')).toBe('false')
    })

    it('traverses the module choices and returns to the trigger without dismissing on IME Escape', async () => {
      await mountRack(handoffSnapshot())
      const trigger = onRack('pb-modules-menu-btn')!
      const key = async (target: Element, key: string, isComposing = false) => {
        await act(async () => { fireEvent.keyDown(target, { key, isComposing }) })
      }
      await key(trigger, 'ArrowUp')
      const choices = onRack('pb-modules-menu')!.querySelectorAll('[role="menuitemcheckbox"]')
      expect(document.activeElement).toBe(choices[choices.length - 1])
      await key(document.activeElement!, 'ArrowDown')
      expect(document.activeElement).toBe(choices[0])
      await key(document.activeElement!, 'Escape', true)
      expect(trigger.getAttribute('aria-expanded')).toBe('true')
      await key(document.activeElement!, 'Escape')
      expect(document.activeElement).toBe(trigger)
      expect(onRack('pb-modules-menu')).toBeNull()
    })

    it('keeps unsaved edits and the save button in sight after leaving 편집', async () => {
      const savedCalls: Array<{ id: string; toml: string }> = []
      await mountRack(handoffSnapshot(), { savedCalls })
      await startEditing(container)
      await press('patchbay-toggle-enabled')
      expect(onRack('patchbay-unsaved-tag')?.textContent?.trim()).toBe('저장 안 한 변경')

      expect(onRack('pb-group-edit')?.contains(onRack('patchbay-save-btn'))).toBe(true)

      await press('pb-mode-toggle')
      expect(mode()).toBe('view')
      expect(onRack('patchbay-unsaved-tag')).not.toBeNull()
      expect(onRack('patchbay-power-state')?.textContent?.trim()).toBe('꺼짐')
      const save = onRack('patchbay-save-btn') as HTMLButtonElement
      // 보기 has no 편집 tools, so the save button waits in the 상태 row.
      expect(onRack('pb-bar-state')?.contains(save)).toBe(true)
      expect(save.disabled).toBe(false)
      expect(save.textContent?.trim()).toBe('저장 *')

      await press('patchbay-save-btn')
      await waitFor(() => {
        expect(savedCalls.map((c) => c.id)).toEqual(['wkbl-handoff'])
      })
      expect(savedCalls[0]!.toml).toContain('enabled = false')
      await waitFor(() => {
        expect(onRack('patchbay-unsaved-tag')).toBeNull()
      })
      expect(onRack('patchbay-save-btn')).toBeNull()
      expect(mode()).toBe('view')
    })

    it('says in words whether the handoff is working, and gives each chip its state', async () => {
      const nowSec = 1_700_000_000
      const snap = handoffSnapshot()
      const handoff = snap.patches[0]!
      const fired = {
        c1: { lastFiredAt: nowSec - 30, lastSubjectKey: 'task-7' },
        c2: { lastFiredAt: nowSec - 600 },
      } as const
      const withActivity: PatchbaySnapshot = {
        ...snap,
        patches: [
          { ...handoff, cables: handoff.cables.map((c) => (c.id === 'c1' || c.id === 'c2' ? { ...c, ...fired[c.id] } : c)) },
          snap.patches[1]!,
        ],
      }
      await act(async () => {
        render(
          h(PatchbayRack, { isAdmin: true, canWrite: true, initialSnapshot: withActivity, transport: makeMockTransport([]), nowSec }),
          { container },
        )
      })
      expect(mode()).toBe('view')
      const status = onRack('pb-status-line')
      expect(status?.textContent?.replace(/\s+/g, ' ').trim()).toBe('켜짐 · 마지막 통과 30초 전 · 최근 활동 1')
      expect(status?.dataset.blocked).toBe('false')
      expect(onRack('pb-bar-state')?.contains(status ?? null)).toBe(true)
      expect([...container.querySelectorAll<HTMLElement>('.pb-flow-btn')].map((chip) => [
        chip.querySelector('.pb-flow-text')?.textContent?.trim(),
        chip.dataset.state,
        chip.querySelector('.pb-flow-state')?.textContent?.trim(),
      ])).toEqual([
        ['검증 승인 → wkbl-data', 'live', '최근 활동'],
        ['검증 승인 → wkbl-front', 'warm', '통과 이력'],
        ['검증 승인 → wkbl-web-leader', 'standby', '첫 신호 대기'],
      ])
      // Each chip holds one cable here; the chip and the drawn cable give the same state.
      for (const [n, id] of [[1, 'c1'], [2, 'c2'], [3, 'c3']] as const) {
        expect(onRack(`pb-flow-chip-${n}`)?.dataset.state).toBe(onRack(`patchbay-cable-${id}`)?.getAttribute('data-flow-state'))
      }
      expect(container.querySelectorAll('.pb-cable[data-flow-state="live"]')).toHaveLength(1)

      // The old count row and its line legend are gone.
      expect(onRack('pb-flow-legend')).toBeNull()
      expect(onRack('pb-meter-groups')).toBeNull()
    })

    it('says 차단 for a cable behind a closed gate on the chip, in the sentence and in the drawing', async () => {
      const nowSec = 1_700_000_000
      const snap = handoffSnapshot()
      const handoff = snap.patches[0]!
      const gated: PatchbaySnapshot = {
        ...snap,
        patches: [
          { ...handoff, cables: handoff.cables.map((c) => (c.id === 'c2' ? { ...c, gate: 'false', lastFiredAt: nowSec - 20 } : c)) },
          snap.patches[1]!,
        ],
      }
      await act(async () => {
        render(
          h(PatchbayRack, { isAdmin: true, canWrite: true, initialSnapshot: gated, transport: makeMockTransport([]), nowSec }),
          { container },
        )
      })
      expect(onRack('patchbay-cable-c2')?.getAttribute('data-flow-state')).toBe('blocked')
      expect(onRack('pb-flow-chip-2')?.dataset.state).toBe('blocked')
      expect(onRack('pb-flow-chip-state-2')?.textContent?.trim()).toBe('차단됨')
      expect(onRack('pb-flow-chip-2')?.title).toContain('통과 조건 닫힘: 항상 차단')
      const status = onRack('pb-status-line')
      expect(status?.dataset.blocked).toBe('true')
      expect(status?.textContent?.replace(/\s+/g, ' ').trim())
        .toBe('켜짐 · 마지막 통과 20초 전 · 차단 1 (검증 승인 → wkbl-front · 받은함: 통과 조건 닫힘: 항상 차단)')
    })

    describe('module summary card', () => {
      const nowSec = 1_700_000_000
      const ADDON_CARD = 'pb-mod-addon-run1-wkbl'
      // One cable from the wkbl Add-on's 요약 output to wkbl-data, fired 30 seconds ago.
      const addonRoute = (): PatchbaySnapshot => {
        const snap = handoffSnapshot()
        const handoff = snap.patches[0]!
        const fromAddon: PatchbayCable = {
          ...handoff.cables[0]!,
          id: 'addon-to-data',
          fromJack: 'addon:run1/wkbl.out.summary',
          lastFiredAt: nowSec - 30,
          lastSubjectKey: 'task-9',
        }
        return { ...snap, patches: [{ ...handoff, id: 'addon-route', name: 'wkbl 요약 넘기기', cables: [fromAddon] }, snap.patches[1]!] }
      }
      const mountAt = async (snapshot: PatchbaySnapshot) => {
        await act(async () => {
          render(
            h(PatchbayRack, { isAdmin: true, canWrite: true, initialSnapshot: snapshot, transport: makeMockTransport([]), nowSec }),
            { container },
          )
        })
      }
      const rows = (testId: string) =>
        [...(onRack(testId)?.querySelectorAll('li') ?? [])].map((li) => li.textContent?.replace(/\s+/g, ' ').trim())

      it('opens on hover in 보기 with what the Add-on sends out, where it goes and what it takes', async () => {
        await mountAt(addonRoute())
        expect(mode()).toBe('view')
        const card = onRack(ADDON_CARD)!
        expect(card.getAttribute('title')).toBeNull()
        await act(async () => {
          fireEvent.mouseEnter(card)
        })
        expect(onRack('pb-module-summary')?.getAttribute('role')).toBe('tooltip')
        expect(onRack('pb-module-summary')?.querySelector('strong')?.textContent).toBe('wkbl (run1)')
        expect(card.getAttribute('aria-describedby')).toBe('pb-module-summary')
        // 내보내는 것: the card's 내보냄 jacks, whether the server rings each, and the state of its cable.
        expect(rows('pb-module-summary-emits')).toEqual([
          '요약 · 출력 발생 가능 · 최근 활동',
          '완료: publish_card · 출력 없음',
        ])
        // 가는 곳: the cable leaving 요약, named as the receiving end, in the state it is drawn in.
        expect(rows('pb-module-summary-destinations')).toEqual(['요약 → wkbl-data · 받은함 · 최근 활동'])
        expect(onRack('patchbay-cable-addon-to-data')?.getAttribute('data-flow-state')).toBe('live')
        expect(onRack('pb-flow-chip-state-1')?.textContent?.trim()).toBe('최근 활동')
        // 받는 것: the 받음 jacks, the Add-on's actions among them. No cable arrives at either.
        expect(rows('pb-module-summary-takes')).toEqual(['새로고침', '실행: publish_card'])
        // The server sends no Add-on description yet, so the line is not drawn.
        expect(onRack('pb-module-summary-description')).toBeNull()

        await act(async () => {
          fireEvent.mouseLeave(card)
        })
        expect(onRack('pb-module-summary')).toBeNull()
        expect(card.getAttribute('aria-describedby')).toBeNull()
      })

      it('says no cable leaves the Add-on when none does', async () => {
        await mountAt(addonRoute())
        await choosePatch('blank-rack')
        expect(mode()).toBe('edit')
        await act(async () => {
          fireEvent.mouseEnter(onRack(ADDON_CARD)!)
        })
        expect(rows('pb-module-summary-destinations')).toEqual(['여기서 나가는 케이블 없음'])
        expect(rows('pb-module-summary-emits')).toEqual(['요약 · 출력 발생 가능', '완료: publish_card · 출력 없음'])
      })

      it('names each cable that arrives at a 받음 jack, from its sending end, in the state it is drawn in', async () => {
        const snap = addonRoute()
        const route = snap.patches[0]!
        const intoRefresh: PatchbayCable = {
          ...route.cables[0]!,
          id: 'verdict-to-refresh',
          fromJack: 'domain:verifier.out.verdict_approved',
          toJack: 'addon:run1/wkbl.in.refresh',
          lastFiredAt: undefined,
          lastSubjectKey: undefined,
        }
        await mountAt({ ...snap, patches: [{ ...route, cables: [...route.cables, intoRefresh] }, snap.patches[1]!] })
        await act(async () => {
          fireEvent.mouseEnter(onRack(ADDON_CARD)!)
        })
        expect(rows('pb-module-summary-takes')).toEqual(['검증 승인 → 새로고침 · 첫 신호 대기', '실행: publish_card'])
        expect(onRack('patchbay-cable-verdict-to-refresh')?.getAttribute('data-flow-state')).toBe('standby')
        // A module that only receives is still in the patch; the empty line is about what leaves it.
        expect(rows('pb-module-summary-destinations')).toEqual(['요약 → wkbl-data · 받은함 · 최근 활동'])
      })

      it('lists the first lines under a heading and counts the rest, so a busy module stays inside the window', async () => {
        const snap = addonRoute()
        const route = snap.patches[0]!
        const keepers = Array.from({ length: SUMMARY_LINES_SHOWN + 2 }, (_, i) => `fan-${i + 1}`)
        const fanOut = keepers.map((keeper): PatchbayCable => ({
          ...route.cables[0]!,
          id: `to-${keeper}`,
          toJack: `keeper:${keeper}.in.inbox`,
        }))
        await mountAt({
          ...snap,
          configuredKeeperNames: [...(snap.configuredKeeperNames ?? []), ...keepers],
          patches: [{ ...route, cables: fanOut }, snap.patches[1]!],
        })
        await act(async () => {
          fireEvent.mouseEnter(onRack(ADDON_CARD)!)
        })
        const lines = rows('pb-module-summary-destinations')
        expect(lines).toHaveLength(SUMMARY_LINES_SHOWN + 1)
        expect(lines.at(-1)).toBe('외 2개')
      })

      it('opens on keyboard focus, stays open while focus moves inside the card, and closes on Esc and on leaving', async () => {
        await mountAt(addonRoute())
        const card = onRack(ADDON_CARD)!
        expect(card.tabIndex).toBe(0)
        await act(async () => {
          card.focus()
        })
        expect(onRack('pb-module-summary')).not.toBeNull()

        const jack = card.querySelector<HTMLButtonElement>('button')!
        await act(async () => {
          jack.focus()
        })
        expect(onRack('pb-module-summary')).not.toBeNull()

        await act(async () => {
          fireEvent.keyDown(jack, { key: 'Escape' })
        })
        expect(onRack('pb-module-summary')).toBeNull()

        await act(async () => {
          card.focus()
        })
        expect(onRack('pb-module-summary')).not.toBeNull()
        await act(async () => {
          onRack('pb-mode-toggle')!.focus()
        })
        expect(onRack('pb-module-summary')).toBeNull()
      })

      it('opens in 편집 too, and a group card gives its duty as the line under the title', async () => {
        await mountAt(addonRoute())
        await startEditing(container)
        await act(async () => {
          fireEvent.mouseEnter(onRack(ADDON_CARD)!)
        })
        expect(rows('pb-module-summary-destinations')).toEqual(['요약 → wkbl-data · 받은함 · 최근 활동'])
        await act(async () => {
          fireEvent.mouseLeave(onRack(ADDON_CARD)!)
        })

        await act(async () => {
          fireEvent.mouseEnter(onRack('pb-mod-group-builders')!)
        })
        expect(onRack('pb-module-summary-description')?.textContent?.trim()).toBe('Build pool')
        expect(rows('pb-module-summary-destinations')).toEqual(['여기서 나가는 케이블 없음'])
      })

      it('gives the card back to the focused module when the pointer leaves another one', async () => {
        await mountAt(addonRoute())
        // 편집 draws the groups this patch does not use.
        await startEditing(container)
        const addon = onRack(ADDON_CARD)!
        const group = onRack('pb-mod-group-builders')!
        await act(async () => {
          addon.focus()
        })
        await act(async () => {
          fireEvent.mouseEnter(group)
        })
        expect(group.getAttribute('aria-describedby')).toBe('pb-module-summary')
        expect(addon.getAttribute('aria-describedby')).toBeNull()
        await act(async () => {
          fireEvent.mouseLeave(group)
        })
        expect(onRack('pb-module-summary')?.querySelector('strong')?.textContent).toBe('wkbl (run1)')
        expect(addon.getAttribute('aria-describedby')).toBe('pb-module-summary')
        expect(group.getAttribute('aria-describedby')).toBeNull()
      })

      it('names the card in aria-describedby only while it is drawn, and a cable in hand hides it', async () => {
        await mountAt(addonRoute())
        await startEditing(container)
        await press('pb-jack-addon:run1/wkbl.out.summary')
        const addon = onRack(ADDON_CARD)!
        await act(async () => {
          fireEvent.mouseEnter(addon)
        })
        expect(onRack('pb-module-summary')).toBeNull()
        expect(addon.getAttribute('aria-describedby')).toBeNull()
        // Esc puts the cable down; the card, no longer in the way, opens over the module the pointer is on.
        await act(async () => {
          fireEvent.keyDown(document.body, { key: 'Escape' })
        })
        expect(onRack('pb-module-summary')).not.toBeNull()
        expect(addon.getAttribute('aria-describedby')).toBe('pb-module-summary')
      })

      it('places the card again when the page scrolls, inside the window', async () => {
        await mountAt(addonRoute())
        const addon = onRack(ADDON_CARD)!
        let moduleLeft = 100
        // This module is measured on its own; the suite's stub gives the card a 120 px wide box.
        const cardWidth = 120
        addon.getBoundingClientRect = () => new DOMRect(moduleLeft, 20, 160, 80)
        await act(async () => {
          fireEvent.mouseEnter(addon)
        })
        const card = () => onRack('pb-module-summary')!
        expect(card().style.left).toBe('100px')
        moduleLeft = window.innerWidth + 400
        await act(async () => {
          fireEvent.scroll(container)
        })
        // The module is now past the window's right edge; the card's right edge stops 8 px short of it.
        expect(card().style.left).toBe(`${window.innerWidth - 8 - cardWidth}px`)
      })

      it('leaves Esc to a text field and to an IME composition, and closes on the next plain Esc', async () => {
        await mountAt(addonRoute())
        await startEditing(container)
        if (onRack('pb-tool-filter') === null) await press('pb-expand-tools')
        await act(async () => {
          fireEvent.mouseEnter(onRack(ADDON_CARD)!)
        })
        expect(onRack('pb-module-summary')).not.toBeNull()
        const search = onRack('pb-tool-filter')!
        await act(async () => {
          search.focus()
          fireEvent.keyDown(search, { key: 'Escape' })
        })
        expect(onRack('pb-module-summary')).not.toBeNull()
        await act(async () => {
          fireEvent.keyDown(document.body, { key: 'Escape', isComposing: true })
        })
        expect(onRack('pb-module-summary')).not.toBeNull()
        await act(async () => {
          fireEvent.keyDown(document.body, { key: 'Escape' })
        })
        expect(onRack('pb-module-summary')).toBeNull()
      })

      it('closes when its module leaves the page', async () => {
        await mountAt(addonRoute())
        const addon = onRack(ADDON_CARD)!
        await act(async () => {
          fireEvent.mouseEnter(addon)
        })
        expect(onRack('pb-module-summary')).not.toBeNull()
        // The module goes without a mouseleave, as when a refresh drops it; the next placement finds it gone.
        addon.remove()
        await act(async () => {
          fireEvent.scroll(container)
        })
        expect(onRack('pb-module-summary')).toBeNull()
      })

      it('closes on Esc inside 따라해보기 and leaves the walkthrough running', async () => {
        await mountAt(addonRoute())
        await press('pb-walkthrough-menu-btn')
        await press(`pb-walkthrough-${PATCHBAY_WALKTHROUGH_TRACKS[0]!.id}`)
        expect(onRack('pb-walkthrough-exit')).not.toBeNull()
        await act(async () => {
          fireEvent.mouseEnter(onRack('pb-mod-group-builders')!)
        })
        expect(onRack('pb-module-summary')).not.toBeNull()
        await act(async () => {
          fireEvent.keyDown(document.body, { key: 'Escape' })
        })
        expect(onRack('pb-module-summary')).toBeNull()
        expect(onRack('pb-walkthrough-exit')).not.toBeNull()
        // The next Esc, with no card open, is the rack's again.
        await act(async () => {
          fireEvent.keyDown(document.body, { key: 'Escape' })
        })
        expect(onRack('pb-walkthrough-exit')).toBeNull()
      })

      it('closes on Esc inside 전체화면 and keeps the rack in fullscreen', async () => {
        await mountAt(addonRoute())
        await press('pb-fullscreen-toggle')
        const root = () => onRack('patchbay-rack-root')!.dataset.fullscreen
        expect(root()).toBe('true')
        const addon = onRack(ADDON_CARD)!
        await act(async () => {
          addon.focus()
        })
        expect(onRack('pb-module-summary')).not.toBeNull()
        await act(async () => {
          fireEvent.keyDown(addon, { key: 'Escape' })
        })
        expect(onRack('pb-module-summary')).toBeNull()
        expect(root()).toBe('true')
        await act(async () => {
          fireEvent.keyDown(addon, { key: 'Escape' })
        })
        expect(root()).toBe('false')
      })
    })
  })

  describe('전체화면', () => {
    const rootEl = () => container.querySelector('[data-testid="patchbay-rack-root"]') as HTMLElement
    const toggleEl = () => container.querySelector('[data-testid="pb-fullscreen-toggle"]') as HTMLButtonElement
    const pressEscape = async () => {
      await act(async () => {
        fireEvent.keyDown(document.activeElement!, { key: 'Escape' })
      })
    }

    it('shows the rack alone in the window from the header button and leaves with Esc', async () => {
      await mountRack(makeFixtureSnapshot())
      expect(rootEl().dataset.fullscreen).toBe('false')
      expect(toggleEl().getAttribute('aria-pressed')).toBe('false')
      expect(toggleEl().textContent?.trim()).toBe('전체화면')

      await act(async () => {
        fireEvent.click(toggleEl())
      })
      expect(rootEl().dataset.fullscreen).toBe('true')
      expect(toggleEl().getAttribute('aria-pressed')).toBe('true')
      expect(toggleEl().textContent?.trim()).toBe('전체화면 닫기')

      await pressEscape()
      expect(rootEl().dataset.fullscreen).toBe('false')
    })

    it('closes an open popover with Esc before it leaves fullscreen', async () => {
      await mountRack(makeFixtureSnapshot())
      await act(async () => {
        fireEvent.click(toggleEl())
      })
      await act(async () => {
        fireEvent.click(container.querySelector('[data-testid="pb-lane-head-btn"]') as HTMLButtonElement)
      })
      expect(container.querySelector('[aria-expanded="true"][data-testid="pb-lane-head-btn"]')).not.toBeNull()

      await pressEscape()
      expect(container.querySelector('[aria-expanded="true"][data-testid="pb-lane-head-btn"]')).toBeNull()
      expect(rootEl().dataset.fullscreen).toBe('true')

      await pressEscape()
      expect(rootEl().dataset.fullscreen).toBe('false')
    })
  })

  describe('Keeper 상태 카드', () => {
    const memberEl = (key: string) => container.querySelector(`[data-testid="pb-member-${key}"]`) as HTMLButtonElement
    const cardText = (name: string) =>
      container.querySelector(`[data-testid="pb-keeper-card-${name}"]`)?.textContent ?? null
    const mountWithKeeperNow = async (keeperNow: KeeperNowIndex | null) => {
      await act(async () => {
        render(
          h(PatchbayRack, {
            isAdmin: true,
            canWrite: true,
            initialSnapshot: makeFixtureSnapshot(),
            transport: makeMockTransport([]),
            keeperNow,
          }),
          { container },
        )
      })
    }
    const click = async (el: Element) => {
      await act(async () => {
        fireEvent.click(el)
      })
    }

    it('opens under the member the person pressed, answers from the list row, and closes on a second press', async () => {
      await mountWithKeeperNow(
        new Map([
          [
            'r-1',
            {
              name: 'r-1',
              statusKind: 'running' as const,
              statusLabel: '실행 중',
              tone: 'info' as const,
              startedAtMs: null,
              whatText: 'task-42 검토 중',
              whyText: 'Patchbay: gate-to-review',
              whereText: '로컬 · reviewers',
            },
          ],
        ]),
      )
      expect(cardText('r-1')).toBeNull()
      await click(memberEl('reviewers:r-1'))
      expect(memberEl('reviewers:r-1').getAttribute('aria-expanded')).toBe('true')
      const text = cardText('r-1') ?? ''
      expect(text).toContain('task-42 검토 중')
      expect(text).toContain('Patchbay: gate-to-review')
      expect(text).toContain('로컬 · reviewers')
      // The list's why text is shown as the situation; it is not called the reason the Keeper woke.
      expect(text).not.toContain('깨운 이유')

      await click(memberEl('reviewers:r-1'))
      expect(cardText('r-1')).toBeNull()
    })

    it('shows one card at a time and closes it with Esc', async () => {
      await mountWithKeeperNow(new Map())
      await click(memberEl('reviewers:r-1'))
      await click(memberEl('builders:b-1'))
      expect(cardText('r-1')).toBeNull()
      expect(cardText('b-1')).not.toBeNull()

      await act(async () => {
        fireEvent.keyDown(window, { key: 'Escape' })
      })
      expect(cardText('b-1')).toBeNull()
    })

    it.each(['Escape', 'button'])('returns from the status card to its own Keeper via %s', async method => {
      await mountWithKeeperNow(new Map())
      const opener = memberEl('builders:b-2')
      await act(async () => { opener.focus() })
      await click(opener)
      const card = q('pb-keeper-card-b-2')!
      const close = within(card).getByRole('button', { name: 'b-2 상태 닫기' })
      await act(async () => { close.focus() })
      expect(q('pb-module-summary')).toBeNull()
      for (const marks of [{ isComposing: true }, { repeat: true }]) {
        await act(async () => { fireEvent.keyDown(close, { key: 'Escape', ...marks }) })
        expect(card.isConnected).toBe(true)
      }
      if (method === 'Escape') {
        await act(async () => { fireEvent.keyDown(close, { key: 'Escape' }) })
      } else {
        await click(close)
      }
      expect(card.isConnected).toBe(false)
      expect(document.activeElement).toBe(opener)
      expect(fireEvent.keyDown(opener, { key: 'Enter', repeat: true })).toBe(false)
      expect(opener.hasAttribute('aria-controls')).toBe(false)
    })

    it('does not take focus from another control when Esc collapses a status card', async () => {
      await mountWithKeeperNow(new Map())
      const opener = memberEl('reviewers:r-1')
      await act(async () => { opener.focus() })
      await click(opener)
      expect(document.getElementById(opener.getAttribute('aria-controls')!)).toBe(q('pb-keeper-card-r-1'))
      const other = memberEl('builders:b-1')
      await act(async () => { other.focus() })
      await act(async () => { fireEvent.keyDown(window, { key: 'Escape' }) })
      expect(cardText('r-1')).toBeNull()
      expect(document.activeElement).toBe(other)
    })

    it('closes a member’s card when the category leaves its group off the shelves, so it does not come back open', async () => {
      const pickCategory = async (id: string) => {
        if (container.querySelector(`[data-testid="pb-cat-${id}"]`) === null) {
          await click(container.querySelector('[data-testid="pb-filter-menu-btn"]')!)
        }
        await click(container.querySelector(`[data-testid="pb-cat-${id}"]`)!)
      }
      await mountWithKeeperNow(new Map())
      await click(memberEl('builders:b-1'))
      expect(cardText('b-1')).not.toBeNull()
      await pickCategory('tools')
      expect(container.querySelector('[data-testid="pb-member-builders:b-1"]')).toBeNull()
      await pickCategory('all')
      expect(memberEl('builders:b-1').getAttribute('aria-expanded')).toBe('false')
      expect(cardText('b-1')).toBeNull()
    })

    it('says it cannot tell while the list has not read its lanes', async () => {
      await mountWithKeeperNow(null)
      await click(memberEl('builders:b-2'))
      expect(cardText('b-2')).toContain(KEEPER_CARD_TEXT.unread)
    })

    it('reads a member the list holds with no card as running no turn, though the patchbay last read it busy', async () => {
      // The list shows a card for every Keeper whose turn runs; the patchbay's BUSY can be from before the turn ended.
      await mountWithKeeperNow(new Map([['b-1', null]]))
      expect(memberEl('builders:b-1').dataset.status).toBe('idle')
      await click(memberEl('builders:b-1'))
      const text = cardText('b-1') ?? ''
      expect(text).toContain(KEEPER_CARD_TEXT.quiet)
      expect(container.querySelector('[data-testid="pb-keeper-card-turn-b-1"]')).toBeNull()
    })

    it('shows the patchbay’s read for a member whose turn the list did not read, and says it cannot tell', async () => {
      await mountWithKeeperNow(new Map())
      await click(memberEl('builders:b-1'))
      expect(memberEl('builders:b-1').dataset.status).toBe('busy')
      const text = cardText('b-1') ?? ''
      expect(text).toContain(KEEPER_CARD_TEXT.untold)
      expect(text).toContain(patchbayMemberLabel('BUSY'))
    })

    it('says on the chip what the list row says, and leaves the patchbay’s older read of the turn out of the card', async () => {
      await mountWithKeeperNow(
        new Map([
          [
            'r-1',
            {
              name: 'r-1',
              statusKind: 'working' as const,
              statusLabel: '작업 진행',
              tone: 'ok' as const,
              startedAtMs: null,
              whatText: 'task-42 검토 중',
              whyText: null,
              whereText: '로컬 · reviewers',
            },
          ],
        ]),
      )
      // r-1 is IDLE in the group snapshot and the list says it has a task in progress.
      expect(memberEl('reviewers:r-1').dataset.status).toBe('idle')
      expect(memberEl('reviewers:r-1').textContent).toContain('작업 진행')
      expect(memberEl('reviewers:r-1').title).toBe('r-1 · 작업 진행 · task-42 검토 중')
      await click(memberEl('reviewers:r-1'))
      expect(cardText('r-1')).toContain('task-42 검토 중')
      expect(cardText('r-1')).not.toContain('Patchbay 표시')
      // b-1 is BUSY and the list does not hold it: the card shows the patchbay's read, and says the list does not hold it.
      await click(memberEl('builders:b-1'))
      expect(cardText('b-1')).toContain(patchbayMemberLabel('BUSY'))
      expect(cardText('b-1')).toContain(KEEPER_CARD_TEXT.untold)
    })

    it('shows a turn the list saw start as running, with its time, though the patchbay last read the member idle', async () => {
      const startedAt = Date.now() - 83_000
      await act(async () => {
        render(
          h(PatchbayRack, {
            isAdmin: true,
            canWrite: true,
            initialSnapshot: makeFixtureSnapshot(),
            transport: makeMockTransport([]),
            keeperNow: new Map([
              ['r-1', {
                name: 'r-1',
                statusKind: 'running' as const,
                statusLabel: '실행 중',
                tone: 'info' as const,
                startedAtMs: startedAt,
                whatText: '리뷰 요청을 읽는 중',
                whyText: null,
                whereText: '로컬 · reviewers',
              }],
            ]),
            turnsObservation: { observedAt: Date.now(), stale: false },
          }),
          { container },
        )
      })
      const chip = memberEl('reviewers:r-1')
      expect(chip.dataset.status).toBe('busy')
      expect(chip.querySelector('.pb-dot')?.getAttribute('data-state')).toBe('busy')
      const progress = chip.querySelector('[data-testid="pb-member-reviewers:r-1-progress"]')
      expect(progress?.textContent).toContain('실행 중')
      expect(progress?.querySelector('[role="timer"]')?.textContent).toMatch(/^1m 2\ds$/)
    })

    it('gives each Keeper the patch calls by name, in no group, a chip and a card of its own', async () => {
      const base = makeFixtureSnapshot()
      const solo: PatchbayCable = {
        id: 'to-solo',
        fromJack: 'domain:verifier.out.verdict_approved',
        toJack: 'keeper:solo.in.inbox',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
      }
      await act(async () => {
        render(
          h(PatchbayRack, {
            isAdmin: true,
            canWrite: true,
            initialSnapshot: { ...base, patches: [{ ...base.patches[0]!, cables: [...base.patches[0]!.cables, solo] }] },
            transport: makeMockTransport([]),
            keeperNow: new Map(),
          }),
          { container },
        )
      })
      const chip = container.querySelector<HTMLElement>('[data-testid="pb-direct-keeper-solo"]')!
      // The list did not read its turn and no group reads it, so the dot says nothing.
      expect(chip.dataset.status).toBe('unknown')
      expect(chip.querySelector('.pb-dot')?.hasAttribute('data-state')).toBe(false)
      await click(chip)
      expect(chip.getAttribute('aria-expanded')).toBe('true')
      const card = cardText('solo') ?? ''
      expect(card).toContain(KEEPER_CARD_TEXT.inboundKeeper)
      // The cable that ends at it is listed, with how it wakes the Keeper.
      expect(card).toContain(wakeModeText('NOW'))
      expect(card).not.toContain('Patchbay 표시')
      await click(chip)
      expect(cardText('solo')).toBeNull()
    })

    it('reads a Keeper in no group that the list holds with no card as running no turn', async () => {
      const base = makeFixtureSnapshot()
      const solo: PatchbayCable = {
        id: 'to-solo',
        fromJack: 'domain:verifier.out.verdict_approved',
        toJack: 'keeper:solo.in.inbox',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
      }
      await act(async () => {
        render(
          h(PatchbayRack, {
            isAdmin: true,
            canWrite: true,
            initialSnapshot: { ...base, patches: [{ ...base.patches[0]!, cables: [...base.patches[0]!.cables, solo] }] },
            transport: makeMockTransport([]),
            keeperNow: new Map([['solo', null]]),
          }),
          { container },
        )
      })
      const chip = container.querySelector<HTMLElement>('[data-testid="pb-direct-keeper-solo"]')!
      expect(chip.dataset.status).toBe('idle')
      expect(chip.title).toBe('solo · 실행 중인 턴 없음')
    })

    it('keeps an armed out jack when a member is pressed, because a member is not empty rack', async () => {
      await mountWithKeeperNow(new Map())
      await startEditing(container)
      const outJack = container.querySelector('button.pb-sock--out[data-readonly="false"]') as HTMLButtonElement
      expect(outJack).not.toBeNull()
      await click(outJack)
      expect(outJack.dataset.armed).toBe('true')
      expect(container.querySelector('[data-testid="patchbay-armed-strip"]')).not.toBeNull()

      await click(memberEl('builders:b-2'))
      expect(cardText('b-2')).not.toBeNull()
      expect(outJack.dataset.armed).toBe('true')
      expect(container.querySelector('[data-testid="patchbay-armed-strip"]')).not.toBeNull()
      await act(async () => { fireEvent.keyDown(memberEl('builders:b-2'), { key: 'Escape' }) })
      expect(cardText('b-2')).toBeNull()
      expect(outJack.dataset.armed).toBe('true')
    })

    it('still closes an open popover when a member is pressed', async () => {
      await mountWithKeeperNow(new Map())
      await click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
      expect(container.querySelector('[data-testid="pb-preset-deck"]')).not.toBeNull()
      await click(memberEl('builders:b-2'))
      expect(container.querySelector('[data-testid="pb-preset-deck"]')).toBeNull()
      expect(cardText('b-2')).not.toBeNull()
    })

    it('closes the card when its member leaves the rack and does not reopen it when the name returns', async () => {
      const withoutR1 = (): PatchbaySnapshot => {
        const snapshot = makeFixtureSnapshot()
        return {
          ...snapshot,
          groups: snapshot.groups.map((g) =>
            g.id === 'reviewers' ? { ...g, members: g.members.filter((m) => m.name !== 'r-1') } : g),
        }
      }
      let next: () => PatchbaySnapshot = makeFixtureSnapshot
      const transport: PatchbayTransport = { ...makeMockTransport([]), loadSnapshot: vi.fn(async () => ok(next())) }
      const mount = async (refreshToken: number) => {
        await act(async () => {
          render(
            h(PatchbayRack, {
              isAdmin: true,
              canWrite: true,
              initialSnapshot: makeFixtureSnapshot(),
              transport,
              keeperNow: new Map(),
              refreshToken,
            }),
            { container },
          )
        })
      }
      await mount(0)
      await click(memberEl('reviewers:r-1'))
      expect(cardText('r-1')).not.toBeNull()

      next = withoutR1
      await mount(1)
      await waitFor(() => expect(memberEl('reviewers:r-1')).toBeNull())
      expect(cardText('r-1')).toBeNull()

      next = makeFixtureSnapshot
      await mount(2)
      await waitFor(() => expect(memberEl('reviewers:r-1')).not.toBeNull())
      expect(cardText('r-1')).toBeNull()
    })

    it('names the cables that end at the group with their wake mode and says which has never passed a signal', async () => {
      await mountWithKeeperNow(new Map())
      await click(memberEl('builders:b-1'))
      const lines = container.querySelectorAll('[data-testid="pb-keeper-card-b-1"] .pb-keeper-card-inbound li')
      // Only `reject-to-builders` ends at group:builders, and it has never fired.
      expect(lines).toHaveLength(1)
      expect(lines[0]?.textContent).toContain(KEEPER_CARD_TEXT.neverPassed)
      expect(lines[0]?.textContent).toContain('즉시 깨움')

    })
  })
})

describe('patchbay-presets cartridge invariants', () => {
  it('lists the server templates that carry a card, in card order and then by id, with their roles', () => {
    expect(resolvePatchbayPresets([])).toEqual([])
    const template = shippedPresetTemplates[0]!
    const withCard = (templateId: string, order: number): PatchbayTemplate =>
      ({ ...template, templateId, card: { ...template.card!, order } })
    const presets = resolvePatchbayPresets([
      withCard('c', 2),
      { ...template, templateId: 'plain', card: null },
      withCard('b', 1),
      withCard('a', 2),
    ])
    expect(presets.map((preset) => [preset.id, preset.order])).toEqual([['b', 1], ['a', 2], ['c', 2]])
    expect(presets[0]?.patch).toBe(template.patch)
    expect(presets[0]?.groups).toBe(template.groups)
    expect(presets[0]?.shortLabel).toBe(template.card!.shortLabel)
  })

  it('validates every shipped preset: valid non-cyclic cables, canonical TOML, operator_authority = false, and cycle-safe signal flow', () => {
    const seenArchetypes = new Set<string>()
    const seenCovers = new Set<string>()

    for (const preset of PATCHBAY_PRESETS) {
      seenArchetypes.add(preset.patch.archetype ?? '')
      seenCovers.add(preset.patch.cover ?? '')
      expect(preset.summary.trim().length).toBeGreaterThan(0)
      expect(findPatchbayPreset(preset.id)?.id).toBe(preset.id)
      expect(validatePatchSlug(preset.patch.id)).toBe(true)
      expect(preset.patch.operatorAuthority).toBe(false)
      expect(preset.patch.cables.length).toBeGreaterThanOrEqual(2)

      const prior: PatchbayCable[] = []
      for (const cable of preset.patch.cables) {
        expect(validatePatchSlug(cable.id)).toBe(true)
        expect(
          canConnectJacks(cable.fromJack, cable.toJack, preset.patch.utilities, prior),
          `${preset.id}/${cable.id}: ${cable.fromJack} -> ${cable.toJack}`,
        ).toEqual({ ok: true })
        // The engine refreshes an add-on at once and never reads the cable's wake for in.refresh.
        if (cable.toJack.endsWith('.in.refresh')) expect(cable.wake).toBe('NOW')
        prior.push(cable)
      }

      const toml = renderPatchToml(preset.patch)
      const header = toml.split('[[')[0] ?? ''
      expect(header).not.toMatch(/^id = /m)
      expect(header).toContain('operator_authority = false')

      const preview = buildPresetPreviewGroups(preset, [])
      expect(preview.groups).toHaveLength(preset.groups.length)
      expect(preview.roleByGroupId.size).toBe(preset.groups.length)

      // Signal wave terminates safely across feedback loops.
      const firstFrom = preset.patch.cables[0]!.fromJack
      const wave = traceSignalFlow(firstFrom, preset.patch.cables, preset.patch.utilities, {
        gateContext: { groups: preview.groups },
      })
      expect(wave.hops.length).toBeGreaterThanOrEqual(1)
    }

    // A preset cannot name a workspace Goal, so none carries the goal kind.
    expect(seenArchetypes).toEqual(new Set(['solo', 'watch', 'pipeline']))
    // Every built-in cover is on a preset.
    expect(seenCovers.size).toBe(12)
  })
})

describe('preset previews', () => {
  it('draws a group the server lacks empty and names it, and keeps a stored group as it is', () => {
    const preset = findPatchbayPreset('preset-starter-handoff')!
    const stored: PatchbayGroup = {
      id: 'builders',
      name: 'stored builders',
      description: 'd',
      instructions: '',
      goals: [],
      members: [{ name: 'real-dev-1', status: 'BUSY' }],
      requiredIdentities: [],
      outJacks: [],
      checks: [],
      checkRuns: null,
    }
    const preview = buildPresetPreviewGroups(preset, [stored])
    const builders = preview.groups.find((g) => g.id === 'builders')!
    const reviewers = preview.groups.find((g) => g.id === 'reviewers')!
    expect(builders.members).toEqual([{ name: 'real-dev-1', status: 'BUSY' }])
    expect(reviewers.members).toEqual([])
    expect([...preview.previewOnlyGroupIds]).toEqual(['reviewers'])
  })

  it('keeps a stored group with no members as the stored group', () => {
    const preset = findPatchbayPreset('preset-starter-handoff')!
    const empty: PatchbayGroup = {
      id: 'builders',
      name: 'empty builders',
      description: 'd',
      instructions: 'stored instructions',
      goals: [],
      members: [],
      requiredIdentities: [],
      outJacks: [],
      checks: [],
      checkRuns: null,
    }
    const preview = buildPresetPreviewGroups(preset, [empty])
    expect(preview.groups.find((g) => g.id === 'builders')?.instructions).toBe('stored instructions')
    expect(preview.previewOnlyGroupIds.has('builders')).toBe(false)
  })

  it('gives a preview group the server lacks the checks the template defines, so the rack offers their jacks, and keeps a stored group\'s own', () => {
    const preset = findPatchbayPreset('preset-starter-handoff')!
    const shipped: PatchbayGroupCheck = {
      name: 'page',
      runner: null,
      harnessSha256: null,
      timeoutSec: null,
      argv: ['sh', 'check.sh'],
      steps: ['render'],
    }
    const carrying = { ...preset, groups: preset.groups.map((group) => ({ ...group, checks: [shipped] })) }
    const [first, second] = carrying.groups
    const stored: PatchbayGroup = {
      id: first!.id,
      name: 'stored',
      description: '',
      instructions: '',
      goals: [],
      members: [],
      requiredIdentities: [],
      outJacks: [],
      checks: [],
      checkRuns: null,
    }
    const preview = buildPresetPreviewGroups(carrying, [stored])
    expect(preview.groups.find((g) => g.id === first!.id)?.checks).toEqual([])
    expect(preview.groups.find((g) => g.id === second!.id)?.checks).toEqual([shipped])
  })
})

describe('walkthrough sandbox groups', () => {
  it('draws every group the server lacks empty, names it, and keeps a stored group as it is', () => {
    for (const track of PATCHBAY_WALKTHROUGH_TRACKS) {
      const none = buildWalkthroughSandboxGroups(track, [])
      expect(none.groups).toHaveLength(track.groups.length)
      expect(none.groups.every((g) => g.members.length === 0)).toBe(true)
      expect([...none.previewOnlyGroupIds].sort()).toEqual(track.groups.map((g) => g.id).sort())

      const first = track.groups[0]!
      const stored: PatchbayGroup = {
        id: first.id,
        name: 'stored',
        description: '',
        instructions: '',
        goals: [],
        members: [{ name: 'real-dev-1', status: 'BUSY' }],
        requiredIdentities: [],
        outJacks: [],
        checks: [],
        checkRuns: null,
      }
      const some = buildWalkthroughSandboxGroups(track, [stored])
      expect(some.groups.find((g) => g.id === first.id)?.members).toEqual(stored.members)
      expect(some.previewOnlyGroupIds.has(first.id)).toBe(false)
      expect(some.roleByGroupId.get(first.id)).toBe(first.role)
    }
  })

  it('keeps a stored group with no members as the stored group, with its own name', () => {
    const track = PATCHBAY_WALKTHROUGH_TRACKS[0]!
    const first = track.groups[0]!
    const empty: PatchbayGroup = {
      id: first.id,
      name: 'stored name',
      description: '',
      instructions: '',
      goals: [],
      members: [],
      requiredIdentities: [],
      outJacks: [],
      checks: [],
      checkRuns: null,
    }
    const built = buildWalkthroughSandboxGroups(track, [empty])
    const group = built.groups.find((g) => g.id === first.id)!
    expect(group.name).toBe('stored name')
    expect(group.instructions).toBe(first.instructions)
    expect(built.previewOnlyGroupIds.has(first.id)).toBe(false)
  })
})

describe('defaultPatchbayTransport (Relay artifacts + schema.graphql contract)', () => {
  beforeEach(() => {
    resetRelayEnvironmentForTest()
    resetAuthStateForTests()
    resourceCache.clearAll()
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
                  requiredIdentities: [],
                  members: [{ name: 'b-1', status: 'IDLE' }],
                  outJacks: [],
                  checks: [
                    {
                      name: 'page',
                      runner: null,
                      harnessSha256: 'a'.repeat(64),
                      timeoutSec: 600,
                      argv: ['sh', 'harness/check.sh'],
                      steps: ['render'],
                    },
                  ],
                  checkRuns: {
                    __typename: 'PatchbayCheckRunsListing',
                    unreadableRows: 1,
                    endVerified: false,
                    runs: [
                      {
                        id: 'run-live',
                        check: 'page',
                        keeper: 'b-1',
                        task: 'task-7',
                        runner: 'web-checker',
                        artifacts: ['index.html'],
                        startedAt: 1700000200,
                        timeoutSec: 600,
                        status: { __typename: 'PatchbayCheckRunRunning', stopRequestedBy: 'OPERATOR' },
                      },
                      {
                        id: 'run-ended',
                        check: 'page',
                        keeper: 'b-1',
                        task: 'task-7',
                        runner: 'web-checker',
                        artifacts: ['index.html'],
                        startedAt: 1700000100,
                        timeoutSec: 600,
                        status: {
                          __typename: 'PatchbayCheckRunEnded',
                          endedAt: 1700000150,
                          ending: 'FAILED',
                          failedSteps: ['render'],
                          progress: 'SHRUNK',
                          sentence: 'The check page failed at render.',
                        },
                      },
                      // The reader may not read the Keeper that started this one.
                      {
                        id: 'run-withheld',
                        check: 'page',
                        keeper: 'b-2',
                        task: 'task-8',
                        runner: 'web-checker',
                        artifacts: null,
                        startedAt: 1700000050,
                        timeoutSec: 600,
                        status: {
                          __typename: 'PatchbayCheckRunEnded',
                          endedAt: 1700000080,
                          ending: 'PASSED',
                          failedSteps: [],
                          progress: null,
                          sentence: null,
                        },
                      },
                    ],
                  },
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
                  authority: { __typename: 'PatchbaySharedPatch', editable: true, deletable: true },
                  archetype: 'PIPELINE',
                  cover: 'it-studio',
                  mounted: ['keeper:b-1'],
                  bays: [{ bayId: 'intake', title: 'Intake', modules: ['keeper:b-1'] }],
                  layout: {
                    bays: [
                      {
                        index: 0,
                        bayId: 'intake',
                        title: 'Intake',
                        pinned: true,
                        modules: [{ address: 'keeper:b-1', kind: 'KEEPER', slotIndex: 0 }],
                      },
                    ],
                    cables: [
                      {
                        cableId: 'shared-c',
                        geometry: 'FORWARD',
                        fromBay: 0,
                        fromSlot: 0,
                        toBay: 1,
                        toSlot: 0,
                      },
                    ],
                  },
                  toml: '[patch]\nname = "Patch A"\n',
                  utilities: [
                    {
                      id: 'shared-u',
                      kind: 'SWITCH',
                      gate: null,
                      branches: [{ branch: 'ok', whenFilter: 'verdict:approved' }],
                    },
                  ],
                  revision: 'relay-document',
                  outsideText: [{ keeper: 'b-1', writers: ['guest', 'web'], ask: ['runs_code'] }],
                  judges: [{ id: 'post-check', order: 'careful', instructions: 'Stop a wrong post.' }, { id: 'usual', order: null, instructions: 'Ask me.' }],
                  walks: [
                    {
                      id: 'imp-guest',
                      keeper: 'imp',
                      tools: ['masc_web_search'],
                      memory: 'digest',
                      review: 'imp-guest-check',
                      instructions: 'Answer briefly',
                    },
                    {
                      id: 'imp-guest-check',
                      keeper: 'imp',
                      tools: [],
                      memory: 'none',
                      review: null,
                      instructions: '',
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
                      lastSubjectKey: 'task-42',
                      lastFiredAt: 1700000123.5,
                      passage: { waiting: null, undelivered: [], recentDeliveries: [] },
                    },
                  ],
                },
                {
                  id: 'patch-b',
                  name: 'Patch B',
                  description: '',
                  enabled: true,
                  authority: { __typename: 'PatchbayOperatorPatch', editable: true, deletable: true },
                  archetype: null,
                  cover: null,
                  mounted: [],
                  bays: [],
                  layout: null,
                  toml: '[patch]\nname = "Patch B"\n',
                  utilities: [
                    {
                      id: 'shared-u',
                      kind: 'GATE',
                      gate: 'approval_clear',
                      branches: [],
                    },
                  ],
                  revision: 'relay-document',
                  outsideText: [],
                  judges: [],
                  walks: [],
                  cables: [
                    {
                      id: 'shared-c',
                      fromJack: 'domain:tasks.out.task_submitted',
                      toJack: 'group:builders.in.dispatch_one',
                      wake: 'AT_TICK',
                      whenFilter: 'has_ref:task',
                      excludeActor: true,
                      gate: null,
                      lastSubjectKey: null,
                      lastFiredAt: null,
                      passage: { waiting: { rowCount: 0, oldestAt: null, turns: [] }, undelivered: [], recentDeliveries: [] },
                    },
                  ],
                },
              ],
              refusedPatches: [{ idOrFile: 'bad.toml', reason: 'invalid_toml', detail: 'line 1' }],
              shutGuestPaths: [{ keeperName: 'b-1', reason: 'TURNED_OFF', patchId: 'b-1-guests' }],
              templates: [
                {
                  templateId: 'make-and-review',
                  patch: {
                    id: 'make-and-review',
                    revision: 'relay-template',
                    name: '만들고 검수하기',
                    description: 'coordinator 는 조정자 Keeper 자리예요.',
                    enabled: false,
                    authority: { __typename: 'PatchbaySharedPatch', editable: true, deletable: true },
                    archetype: 'PIPELINE',
                    cover: null,
                    mounted: [],
                    bays: [],
                    layout: null,
                    toml: '[patch]\nname = "만들고 검수하기"\n',
                    utilities: [],
                    outsideText: [],
                    judges: [],
                    walks: [],
                    cables: [
                      {
                        id: 'approved-to-coordinator',
                        fromJack: 'group:workers.out.verdict_approved',
                        toJack: 'keeper:coordinator.in.inbox',
                        wake: 'NOW',
                        whenFilter: 'any',
                        excludeActor: false,
                        gate: null,
                        lastSubjectKey: null,
                        lastFiredAt: null,
                      },
                    ],
                  },
                  groups: [],
                  card: {
                    order: 3,
                    category: 'TOOLS_ADDONS',
                    shortLabel: '만들고 검수하기',
                    summary: '일꾼이 만든 것을 조정자가 검수합니다.',
                    outputBinding: 'CHOSEN_INSTALLATION',
                  },
                },
              ],
              refusedTemplates: [{ idOrFile: 'broken.toml', reason: 'invalid_toml', detail: '' }],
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
                  outJacks: [
                    { jack: 'addon:run1/wkbl.out.summary', produced: true },
                    { jack: 'addon:run1/wkbl.out.action_completed:publish_card', produced: false },
                  ],
                },
              ],
              outJacks: [
                { jack: 'domain:tasks.out.task_submitted', produced: true },
                { jack: 'group:reviewers.out.turn_closed', produced: false },
              ],
              goalThroughput: {
                linkedGoalIds: ['g-1'],
              },
              passageRecord: { readError: null, unreadQueues: [], oldestAt: null, unreadableLineCount: 0 },
              configuredKeeperNames: ['b-1', 'b-2', 'stray'],
              outsideTextWriters: ['guest', 'web'],
              outsideTextEffects: ['runs_code'],
              outsideTextReadable: true,
              outsideTextProblems: ['b-1의 내장 도구를 확인해 주세요.'],
              walkToolNames: ['masc_web_search'],
              walkMemoryNames: ['none', 'digest'],
              walkHostKeeperNames: ['b-1'],
              aiCoverAvailable: true,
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
    // The editor draws neither yet; it must still read them to write them back on save.
    expect(res.value.patches.map((p) => [p.mounted, p.bays])).toEqual([
      [['keeper:b-1'], [{ bayId: 'intake', title: 'Intake', modules: ['keeper:b-1'] }]],
      [[], []],
    ])
    // The editor does not edit walks either; it reads them to write them back.
    expect(res.value.outsideTextPolicy).toEqual({
      writers: ['guest', 'web'], effects: ['runs_code'], readable: true,
      problems: ['b-1의 내장 도구를 확인해 주세요.'],
    })
    const [protectedPatch] = res.value.patches
    expect(protectedPatch!.revision).toBe('relay-document')
    expect(res.value.patches.map((patch) => patch.cables[0]?.turns)).toEqual([null, []])
    expect(protectedPatch!.outsideText).toEqual([{ keeper: 'b-1', writers: ['guest', 'web'], ask: ['runs_code'] }])
    expect(protectedPatch!.judges).toEqual([
      { id: 'post-check', order: 'careful', instructions: 'Stop a wrong post.' },
      { id: 'usual', order: null, instructions: 'Ask me.' },
    ])
    expect(renderPatchToml({ ...protectedPatch!, name: 'Renamed' }))
      .toContain('[[outside_text]]\nkeeper = "b-1"\nwriters = ["guest", "web"]\nask = ["runs_code"]')
    expect(res.value.patches.map((p) => p.walks)).toEqual([
      [
        {
          id: 'imp-guest',
          keeper: 'imp',
          tools: ['masc_web_search'],
          memory: 'digest',
          review: 'imp-guest-check',
          instructions: 'Answer briefly',
        },
        { id: 'imp-guest-check', keeper: 'imp', tools: [], memory: 'none', review: null, instructions: '' },
      ],
      [],
    ])
    expect(res.value.patches[0]?.layout).toEqual({
      bays: [
        {
          index: 0,
          bayId: 'intake',
          title: 'Intake',
          pinned: true,
          modules: [{ address: 'keeper:b-1', kind: 'KEEPER', slotIndex: 0 }],
        },
      ],
      cables: [
        {
          cableId: 'shared-c',
          geometry: 'FORWARD',
          fromBay: 0,
          fromSlot: 0,
          toBay: 1,
          toSlot: 0,
        },
      ],
    })
    expect(res.value.patches[1]?.layout).toBeUndefined()
    expect(res.value.availableTools[0]?.outPorts).toEqual(['all', 'called', 'succeeded', 'failed'])
    expect(res.value.availableAddons[0]?.inPorts).toEqual(['refresh', 'act:publish_card'])
    expect(res.value.availableAddons[0]?.outJacks).toEqual([
      { jack: 'addon:run1/wkbl.out.summary', produced: true },
      { jack: 'addon:run1/wkbl.out.action_completed:publish_card', produced: false },
    ])
    expect(res.value.outJacks).toEqual([
      { jack: 'domain:tasks.out.task_submitted', produced: true },
      { jack: 'group:reviewers.out.turn_closed', produced: false },
    ])
    expect(res.value.unresolvedKeepers[0]?.groupRef).toBe('ghost')
    expect(res.value.groups[0]?.checks).toEqual([{
      name: 'page',
      runner: null,
      harnessSha256: 'a'.repeat(64),
      timeoutSec: 600,
      argv: ['sh', 'harness/check.sh'],
      steps: ['render'],
    }])
    const checkRuns = res.value.groups[0]?.checkRuns
    expect(checkRuns?.kind === 'listing'
      ? [checkRuns.unreadableRows, checkRuns.endVerified, checkRuns.runs.map((r) => [r.id, r.status])]
      : checkRuns)
      .toEqual([1, false, [
        ['run-live', { kind: 'running', stopRequestedBy: 'OPERATOR' }],
        ['run-ended', {
          kind: 'ended',
          endedAt: 1700000150,
          ending: 'FAILED',
          failedSteps: ['render'],
          progress: 'SHRUNK',
          sentence: 'The check page failed at render.',
        }],
        ['run-withheld', {
          kind: 'ended',
          endedAt: 1700000080,
          ending: 'PASSED',
          failedSteps: [],
          progress: null,
          sentence: null,
        }],
      ]])
    expect(res.value.patches[0]?.utilities[0]?.branches).toEqual(['ok=verdict:approved'])
    expect(res.value.patches[0]?.archetype).toBe('pipeline')
    expect(res.value.patches[0]?.cover).toBe('it-studio')
    expect(res.value.patches[1]?.archetype).toBeNull()
    expect(res.value.patches[1]?.cover).toBeNull()
    expect(res.value.patches[0]?.cables[0]?.fromJack).toBe('tool:masc_transition.out.succeeded')
    expect(res.value.patches[0]?.cables[0]?.lastSubjectKey).toBe('task-42')
    expect(res.value.patches[0]?.cables[0]?.lastFiredAt).toBe(1700000123.5)
    expect(res.value.configuredKeeperNames).toEqual(['b-1', 'b-2', 'stray'])
    expect(res.value.templates?.map((t) => [t.templateId, t.patch.name, t.patch.enabled, t.patch.archetype])).toEqual([
      ['make-and-review', '만들고 검수하기', false, 'pipeline'],
    ])
    expect(res.value.templates?.[0]?.patch.cables.map((c) => [c.fromJack, c.toJack])).toEqual([
      ['group:workers.out.verdict_approved', 'keeper:coordinator.in.inbox'],
    ])
    expect(res.value.templates?.[0]?.card).toEqual({
      order: 3,
      category: 'tools_addons',
      shortLabel: '만들고 검수하기',
      summary: '일꾼이 만든 것을 조정자가 검수합니다.',
      outputBinding: 'chosen_installation',
    })
    expect(res.value.shutGuestPaths).toEqual([{ keeperName: 'b-1', reason: 'TURNED_OFF', patchId: 'b-1-guests' }])
    expect(res.value.refusedTemplates).toEqual([{ idOrFile: 'broken.toml', reason: 'invalid_toml', detail: null }])
    expect(res.value.aiCoverAvailable).toBe(true)
    expect(res.value.walkVocabulary).toEqual({ tools: ['masc_web_search'], memories: ['none', 'digest'], hostKeepers: ['b-1'] })
    expect(res.value.patches[1]?.cables[0]?.fromJack).toBe('domain:tasks.out.task_submitted')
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

    const res = await defaultPatchbayTransport.savePatch('locked', '[patch]\nname="x"\n', false)
    expect(res.ok).toBe(true)
    if (!res.ok) return
    expect(methods).toEqual(['POST'])
    expect(res.value).toEqual({ kind: 'authority_denied', reason: 'operator_authority_required' })
  })

  it('decodes PatchStorageFailure from savePatch and deletePatch as storage_failure', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (_input, init) => {
      const body = typeof init?.body === 'string' ? init.body : ''
      const field = body.includes('deletePatch') ? 'deletePatch' : 'savePatch'
      return new Response(
        JSON.stringify({
          data: {
            [field]: {
              __typename: 'PatchStorageFailure',
              reason: 'the server could not read the stored patch file',
            },
          },
        }),
        { status: 200, headers: { 'content-type': 'application/json' } },
      )
    })

    const saved = await defaultPatchbayTransport.savePatch('io-probe', '[patch]\nname="x"\n', false)
    expect(saved).toEqual(ok({ kind: 'storage_failure', reason: 'the server could not read the stored patch file' }))
    const deleted = await defaultPatchbayTransport.deletePatch('io-probe', 'reviewed')
    expect(deleted).toEqual(ok({ kind: 'storage_failure', reason: 'the server could not read the stored patch file' }))
  })

  it('decodes the walk laws a refused save names and fails closed on a refusal it cannot read', async () => {
    const answer = (refusals: unknown) => new Response(
      JSON.stringify({ data: { savePatch: { __typename: 'PatchWalkLawFailure', refusals } } }),
      { status: 200, headers: { 'content-type': 'application/json' } },
    )
    const fetchSpy = vi.spyOn(globalThis, 'fetch')
    const save = () => defaultPatchbayTransport.savePatch('imp-guests', '[patch]\nname="x"\n', false)

    fetchSpy.mockImplementationOnce(async () => answer([
      { law: 'REVIEW_MISSING', walk: 'imp-guest', keeper: null },
      { law: 'CONNECTOR_MESSAGE_TWICE', walk: null, keeper: 'imp' },
    ]))
    expect(await save()).toEqual(ok({
      kind: 'walk_refused',
      refusals: [
        { law: 'REVIEW_MISSING', about: { kind: 'walk', walk: 'imp-guest' } },
        { law: 'CONNECTOR_MESSAGE_TWICE', about: { kind: 'keeper_cables', keeper: 'imp' } },
      ],
    }))

    // A law newer than this screen, and a refusal that names neither or both, are not shown as a guess.
    for (const refusal of [
      { law: 'NEWER_LAW', walk: 'imp-guest', keeper: null },
      { law: 'REVIEW_MISSING', walk: null, keeper: null },
      { law: 'REVIEW_MISSING', walk: 'imp-guest', keeper: 'imp' },
    ]) {
      fetchSpy.mockImplementationOnce(async () => answer([refusal]))
      const res = await save()
      expect(res.ok).toBe(false)
    }
  })

  it('sends createOnly with Mutation.savePatch and decodes an id that is already used', async () => {
    const sentVariables: unknown[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (_input, init) => {
      const body: unknown = JSON.parse(typeof init?.body === 'string' ? init.body : '{}')
      if (typeof body === 'object' && body !== null && 'variables' in body) sentVariables.push(body.variables)
      return new Response(
        JSON.stringify({ data: { savePatch: { __typename: 'PatchAlreadyExists', id: 'patch-1' } } }),
        { status: 200, headers: { 'content-type': 'application/json' } },
      )
    })

    const res = await defaultPatchbayTransport.savePatch('patch-1', '[patch]\nname="x"\n', true)
    expect(res.ok).toBe(true)
    if (!res.ok) return
    expect(sentVariables).toEqual([{ id: 'patch-1', toml: '[patch]\nname="x"\n', createOnly: true, expectedRevision: null }])
    expect(res.value).toEqual({ kind: 'already_exists', id: 'patch-1' })
    await defaultPatchbayTransport.savePatch('patch-1', 'edited', false, 'opened-version')
    expect(sentVariables[1]).toEqual({ id: 'patch-1', toml: 'edited', createOnly: false, expectedRevision: 'opened-version' })
  })

  it('sends Mutation.cancelCheckRun with the run id and fails closed on an answer it does not know', async () => {
    const answers = ['STOP_REQUESTED', 'ALREADY_ENDED', 'UNKNOWN_RUN', 'PAUSED']
    const sentVariables: unknown[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (_input, init) => {
      const body: unknown = JSON.parse(typeof init?.body === 'string' ? init.body : '{}')
      if (typeof body === 'object' && body !== null && 'variables' in body) sentVariables.push(body.variables)
      return new Response(
        JSON.stringify({ data: { cancelCheckRun: answers[sentVariables.length - 1] } }),
        { status: 200, headers: { 'content-type': 'application/json' } },
      )
    })

    const read = async () => {
      const res = await defaultPatchbayTransport.cancelCheckRun!('run-1')
      return res.ok ? res.value : res.error.kind
    }
    expect([await read(), await read(), await read(), await read()])
      .toEqual(['stop_requested', 'already_ended', 'unknown_run', 'decode'])
    expect(sentVariables).toEqual(answers.map(() => ({ runId: 'run-1' })))
  })

  it('sends Mutation.saveKeeperGroup checks only when the input names them, so a save without them keeps the file\'s', async () => {
    const sentChecks: unknown[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (_input, init) => {
      const body: unknown = JSON.parse(typeof init?.body === 'string' ? init.body : '{}')
      if (typeof body === 'object' && body !== null && 'variables' in body) {
        const variables: unknown = body.variables
        if (typeof variables === 'object' && variables !== null && 'checks' in variables) sentChecks.push(variables.checks)
      }
      return new Response(
        JSON.stringify({ data: { saveKeeperGroup: { __typename: 'KeeperGroupValidationFailure', reason: 'held' } } }),
        { status: 200, headers: { 'content-type': 'application/json' } },
      )
    })
    const input = { id: 'design', createOnly: true, name: 'Design', description: '', instructions: '', goals: [] }
    const shipped: PatchbayGroupCheck = {
      name: 'page',
      runner: null,
      harnessSha256: null,
      timeoutSec: 600,
      argv: ['sh', 'check.sh'],
      steps: ['render'],
    }
    await defaultPatchbayTransport.saveGroup(input)
    await defaultPatchbayTransport.saveGroup({ ...input, checks: [shipped] })
    await defaultPatchbayTransport.saveGroup({ ...input, checks: [] })
    // The server reads null as "keep the file's checks" and [] as "clear them".
    expect(sentChecks).toEqual([null, [shipped], []])
  })

  it('sends Mutation.setKeeperGroup via POST /graphql and decodes SetKeeperGroupResult closed union', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementationOnce(async () =>
      new Response(
        JSON.stringify({
          data: {
            setKeeperGroup: {
              __typename: 'SetKeeperGroupSuccess',
              keeperName: 'dev-1',
              groupId: 'builders',
            },
          },
        }),
        { status: 200, headers: { 'content-type': 'application/json' } },
      ),
    ).mockImplementationOnce(async () =>
      new Response(
        JSON.stringify({
          data: {
            setKeeperGroup: {
              __typename: 'KeeperProfileNotFound',
              keeperName: 'ghost',
            },
          },
        }),
        { status: 200, headers: { 'content-type': 'application/json' } },
      ),
    )

    const okRes = await defaultPatchbayTransport.setKeeperGroup!('dev-1', 'builders')
    expect(okRes.ok).toBe(true)
    if (okRes.ok) {
      expect(okRes.value).toEqual({ kind: 'updated', keeperName: 'dev-1', groupId: 'builders' })
    }
    const missRes = await defaultPatchbayTransport.setKeeperGroup!('ghost', 'builders')
    expect(missRes.ok).toBe(true)
    if (missRes.ok) {
      expect(missRes.value.kind).toBe('keeper_not_found')
    }
  })

  it('round trips model seats through a draft read and refuses a reply that would lose their instructions', async () => {
    const modelSeat = { order: 'research', instructions: 'Cite the source.\nExplain "why".', webTools: true,
      maxOutputTokens: 1024, timeoutS: 4.5, minAnswered: null }
    const member = { id: 'panelist', kind: 'FUSION_PANEL', gate: null, branches: [], fusionPreset: 'team', fusionMember: 'fact-check' }
    const final = { ...member, id: 'combine', kind: 'FUSION_FINAL', fusionMember: null,
      modelSeat: { ...modelSeat, order: null, minAnswered: 1 } }
    const reply = (seat: typeof modelSeat | null) => new Response(JSON.stringify({ data: { patchbayDraft: {
      __typename: 'PatchbayDraftView',
      patch: {
        id: 'local', name: 'Local', description: '', enabled: false,
        authority: { __typename: 'PatchbayOperatorPatch', editable: true, deletable: true },
        archetype: null, cover: null, mounted: [], bays: [], layout: null, toml: '', revision: 'observed',
        utilities: [{ ...member, modelSeat: seat }, final], outsideText: [], judges: [], walks: [], cables: [],
      },
    } } }), { status: 200, headers: { 'content-type': 'application/json' } })
    vi.spyOn(globalThis, 'fetch').mockImplementationOnce(async () => reply(modelSeat)).mockImplementationOnce(async () => reply(null))
    const view = (name: string) => defaultPatchbayTransport.viewDraft!('local', `[patch]\nname = "${name}"\n`, new AbortController().signal)
    const result = await view('Local')
    if (!result.ok || result.value.kind !== 'viewed') throw new Error('Expected a draft with its model seats')
    const { utilities } = parseToml(renderPatchToml(result.value.patch))
    expect(utilities).toContainEqual({ id: 'panelist', kind: 'fusion_panel', preset: 'team', seat: 'fact-check',
      order: 'research', instructions: modelSeat.instructions, web_tools: true, max_output_tokens: 1024, timeout_s: 4.5 })
    expect(utilities).toContainEqual({ id: 'combine', kind: 'fusion_final', preset: 'team', min_answered: 1,
      instructions: modelSeat.instructions, web_tools: true, max_output_tokens: 1024, timeout_s: 4.5 })
    expect((await view('Incomplete')).ok).toBe(false)
  })

  it('fetches Query.patchbayDraft and decodes PatchbayDraftView, PatchValidationFailure, and unknown union fail-closed', async () => {
    vi.spyOn(globalThis, 'fetch')
      .mockImplementationOnce(async () =>
        new Response(
          JSON.stringify({
            data: {
              patchbayDraft: {
                __typename: 'PatchbayDraftView',
                patch: {
                  id: 'draft-1',
                  name: 'Draft 1',
                  description: '',
                  enabled: false,
                  authority: { __typename: 'PatchbayOwnedPatch', owner: 'user-2', mine: false,
                    editable: false, deletable: true },
                  archetype: null,
                  cover: null,
                  mounted: ['keeper:b-1'],
                  bays: [],
                  layout: {
                    bays: [
                      {
                        index: 0,
                        bayId: 'bay-0',
                        title: 'Stage 1',
                        pinned: false,
                        modules: [{ address: 'keeper:b-1', kind: 'KEEPER', slotIndex: 0 }],
                      },
                    ],
                    cables: [],
                  },
                  toml: '[patch]\nname = "Draft 1"\n',
                  utilities: [],
                  revision: 'relay-document',
                  outsideText: [],
                  judges: [],
                  walks: [],
                  cables: [],
                },
              },
            },
          }),
          { status: 200, headers: { 'content-type': 'application/json' } },
        ),
      )
      .mockImplementationOnce(async () =>
        new Response(
          JSON.stringify({
            data: {
              patchbayDraft: {
                __typename: 'PatchValidationFailure',
                reason: 'invalid_toml',
              },
            },
          }),
          { status: 200, headers: { 'content-type': 'application/json' } },
        ),
      )
      .mockImplementationOnce(async () =>
        new Response(
          JSON.stringify({
            data: {
              patchbayDraft: {
                __typename: 'FutureDraftResult',
              },
            },
          }),
          { status: 200, headers: { 'content-type': 'application/json' } },
        ),
      )

    const viewed = await defaultPatchbayTransport.viewDraft!(
      'draft-1',
      '[patch]\nname = "Draft 1"\n',
      new AbortController().signal,
    )
    expect(viewed.ok).toBe(true)
    if (viewed.ok) {
      expect(viewed.value.kind).toBe('viewed')
      if (viewed.value.kind === 'viewed') {
        expect(viewed.value.patch.id).toBe('draft-1')
        expect(viewed.value.patch.access).toEqual({
          editable: false, deletable: true, owner: { id: 'user-2', mine: false },
        })
        expect(viewed.value.patch.layout?.bays[0]?.modules[0]).toEqual({
          address: 'keeper:b-1',
          kind: 'KEEPER',
          slotIndex: 0,
        })
      }
    }

    const invalid = await defaultPatchbayTransport.viewDraft!(
      'draft-1',
      'not toml',
      new AbortController().signal,
    )
    expect(invalid.ok).toBe(true)
    if (invalid.ok) {
      expect(invalid.value).toEqual({ kind: 'validation_failure', reason: 'invalid_toml' })
    }

    const unknown = await defaultPatchbayTransport.viewDraft!(
      'draft-1',
      '[patch]\nname = "Draft 1"\n',
      new AbortController().signal,
    )
    expect(unknown.ok).toBe(false)
  })

  it('fetches Query.patchbayReseat with the seat and the occupant, and decodes its three answers fail-closed', async () => {
    const replies: readonly unknown[] = [
      {
        __typename: 'PatchbayDraftView',
        patch: {
          id: 'draft-1',
          name: 'Draft 1',
          description: '',
          enabled: false,
          authority: { __typename: 'PatchbaySharedPatch', editable: true, deletable: true },
          archetype: null,
          cover: null,
          mounted: ['keeper:alice'],
          bays: [],
          layout: {
            bays: [{ index: 0, bayId: 'bay-0', title: 'Stage 1', pinned: false, modules: [{ address: 'keeper:alice', kind: 'KEEPER', slotIndex: 0 }] }],
            cables: [],
          },
          toml: '[patch]\nname = "Draft 1"\n',
          utilities: [],
          revision: 'relay-document',
          outsideText: [],
          judges: [],
          walks: [],
          cables: [],
        },
      },
      { __typename: 'PatchValidationFailure', reason: 'keeper:alice cannot be put where this patch names group:workers: the gate of cable c1' },
      { __typename: 'FutureDraftResult' },
    ]
    // The variables of each request, whether it went as GET or as POST.
    const sent: unknown[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (typeof init?.body === 'string') {
        const body: unknown = JSON.parse(init.body)
        if (typeof body === 'object' && body !== null && 'variables' in body) sent.push(body.variables)
      } else {
        const raw = new URL(url, 'http://localhost').searchParams.get('variables')
        sent.push(raw === null ? null : JSON.parse(raw))
      }
      return new Response(JSON.stringify({ data: { patchbayReseat: replies[sent.length - 1] } }), {
        status: 200,
        headers: { 'content-type': 'application/json' },
      })
    })
    const draft = { id: 'draft-1', toml: '[patch]\nname = "Draft 1"\n' }

    const seated = await defaultPatchbayTransport.reseat!(draft, 'keeper:coordinator', 'keeper:alice', new AbortController().signal)
    expect(seated.ok && seated.value.kind === 'viewed' ? seated.value.patch.layout?.bays[0]?.modules[0]?.address : null).toBe('keeper:alice')
    // The seat and the occupant go out under their own names: both are strings.
    expect(sent).toEqual([{ patchId: 'draft-1', toml: draft.toml, seat: 'keeper:coordinator', occupant: 'keeper:alice' }])

    const refused = await defaultPatchbayTransport.reseat!(draft, 'group:workers', 'keeper:alice', new AbortController().signal)
    expect(refused.ok ? refused.value : null).toEqual({
      kind: 'validation_failure',
      reason: 'keeper:alice cannot be put where this patch names group:workers: the gate of cable c1',
    })

    const unknown = await defaultPatchbayTransport.reseat!(draft, 'keeper:coordinator', 'keeper:alice', new AbortController().signal)
    expect(unknown.ok).toBe(false)
  })
})

describe('v6 lane identity, hybrid covers & TOML metadata', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    resetAiCoverSessionForTest()
  })

  afterEach(() => {
    container.remove()
    resetAiCoverSessionForTest()
    vi.restoreAllMocks()
    resetRelayEnvironmentForTest()
    resetAuthStateForTests()
    resourceCache.clearAll()
  })

  it('enforces strict CSP-safe cover slug and root-relative path validation', () => {
    for (const opt of BUILT_IN_LANE_COVERS) {
      expect(isValidLaneCover(opt.slug)).toBe(true)
      expect(resolveLaneCoverSrc(opt.slug)).toBeTruthy()
    }
    expect(isValidLaneCover('goal-q4-2026')).toBe(true)
    expect(isValidLaneCover('/dashboard/assets/lanes/custom_01.webp')).toBe(true)
    expect(resolveLaneCoverSrc('/dashboard/assets/custom.webp')).toBe('/dashboard/assets/custom.webp')

    const badCovers = [
      '',
      '   ',
      'Upper-Slug',
      '-leading-dash',
      'trailing-dash-',
      'double--dash',
      'a'.repeat(65),
      '/',
      `/${'a'.repeat(256)}`,
      '//evil.example/cover.png',
      '/assets/../secret.png',
      '../escape.png',
      'https://evil.example/cover.png',
      'http://evil.example/cover.png',
      'javascript:alert(1)',
      'data:image/svg+xml;base64,PHN2Zz4=',
      '/assets/with space.png',
      '/assets/ctrl\nchar.png',
    ]
    for (const bad of badCovers) {
      expect(isValidLaneCover(bad)).toBe(false)
      expect(resolveLaneCoverSrc(bad)).toBeNull()
    }
  })

  it('emits optional archetype and cover in renderPatchToml without requiring operator_authority', () => {
    const patch: PatchbayPatch = {
      id: 'meta-patch',
      name: '메타 패치',
      description: '',
      enabled: true,
      operatorAuthority: false,
      archetype: 'goal',
      cover: 'goal-campaign',
      toml: '',
      walks: [],
      utilities: [],
      cables: [],
    }
    const toml = renderPatchToml(patch)
    expect(toml).toContain('operator_authority = false')
    expect(toml).toContain('archetype = "goal"')
    expect(toml).toContain('cover = "goal-campaign"')

    const omitted = renderPatchToml({ ...patch, archetype: null, cover: null })
    expect(omitted).not.toContain('archetype =')
    expect(omitted).not.toContain('cover =')

    // Every shipped template names a kind and a cover the rack can draw; the values live in its TOML.
    expect(PATCHBAY_PRESETS.length).toBeGreaterThan(0)
    for (const preset of PATCHBAY_PRESETS) {
      expect(preset.patch.toml).toContain('operator_authority = false')
      expect(preset.patch.archetype).not.toBeNull()
      expect(isValidLaneCover(preset.patch.cover ?? '')).toBe(true)
    }
  })

  it('writes mounted modules and pinned bays back when a patch is saved', () => {
    const patch: PatchbayPatch = {
      id: 'staged',
      name: 'Staged',
      description: '',
      enabled: true,
      operatorAuthority: false,
      mounted: ['keeper:scout', 'utility:hold'],
      bays: [
        { bayId: 'intake', title: 'Intake "first"', modules: ['domain:tasks', 'keeper:scout'] },
        { bayId: 'review', title: 'Review', modules: ['utility:hold'] },
      ],
      toml: '',
      walks: [],
      utilities: [{ id: 'hold', kind: 'GATE', gate: 'true', branches: [] }],
      cables: [],
    }
    const toml = renderPatchToml(patch)
    // `mounted` is a key of [patch], so it sits before the first table header.
    const header = toml.split('[[')[0] ?? ''
    expect(header).toContain('mounted = ["keeper:scout", "utility:hold"]')
    expect(toml).toContain(
      ['[[bays]]', 'id = "intake"', 'title = "Intake \\"first\\""', 'modules = ["domain:tasks", "keeper:scout"]'].join('\n'),
    )
    expect(toml).toContain(['[[bays]]', 'id = "review"', 'title = "Review"', 'modules = ["utility:hold"]'].join('\n'))
    expect(toml.indexOf('id = "intake"')).toBeLessThan(toml.indexOf('id = "review"'))

    // A patch with neither writes neither key.
    const bare = renderPatchToml({ ...patch, mounted: [], bays: [] })
    expect(bare).not.toContain('mounted =')
    expect(bare).not.toContain('[[bays]]')
    const { mounted: _mounted, bays: _bays, ...withoutBoth } = patch
    expect(renderPatchToml(withoutBoth)).toBe(bare)
  })

  it('removes a utility with its cables, its mounted card and its place in pinned bays', () => {
    const patch: PatchbayPatch = {
      id: 'staged',
      name: 'Staged',
      description: '',
      enabled: true,
      operatorAuthority: false,
      mounted: ['keeper:scout', 'utility:hold', 'utility:holder'],
      bays: [
        { bayId: 'intake', title: 'Intake', modules: ['keeper:scout', 'utility:hold'] },
        { bayId: 'review', title: 'Review', modules: ['utility:hold'] },
      ],
      toml: '',
      walks: [],
      utilities: [
        { id: 'hold', kind: 'GATE', gate: 'true', branches: [] },
        { id: 'holder', kind: 'GATE', gate: 'true', branches: [] },
      ],
      cables: [
        {
          id: 'into-hold',
          fromJack: 'keeper:scout.out.turn_closed',
          toJack: 'utility:hold.in.signal',
          wake: 'CARRY',
          whenFilter: 'any',
          excludeActor: false,
          gate: null,
        },
        {
          id: 'into-holder',
          fromJack: 'keeper:scout.out.turn_closed',
          toJack: 'utility:holder.in.signal',
          wake: 'CARRY',
          whenFilter: 'any',
          excludeActor: false,
          gate: null,
        },
      ],
    }
    const next = removeUtilityFromPatch(patch, 'hold')
    expect(next.utilities.map((u) => u.id)).toEqual(['holder'])
    expect(next.cables.map((c) => c.id)).toEqual(['into-holder'])
    // `utility:holder` only shares a prefix with the removed address and stays.
    expect(next.mounted).toEqual(['keeper:scout', 'utility:holder'])
    // The server refuses a pinned bay with no module, so `review` goes with its last card.
    expect(next.bays).toEqual([{ bayId: 'intake', title: 'Intake', modules: ['keeper:scout'] }])
    expect(renderPatchToml(next)).not.toContain('utility:hold"')
  })

  it('leaves the kind empty until a person picks it: no patch gets one from its contents', () => {
    const cabled: PatchbayPatch = {
      id: 'signals',
      name: 'Signals',
      description: '',
      enabled: true,
      operatorAuthority: false,
      toml: '',
      walks: [],
      utilities: [{ id: 'hold', kind: 'GATE', gate: 'goal_phase:g-9=executing', branches: [] }],
      cables: [
        { id: 'a', fromJack: 'addon:run1/wkbl.out.summary', toJack: 'group:builders.in.dispatch_one', wake: 'NOW', whenFilter: 'goal:g-9', excludeActor: false, gate: null },
        { id: 'b', fromJack: 'tool:masc_transition.out.failed', toJack: 'group:reviewers.in.dispatch_one', wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null },
      ],
    }
    expect(resolvePatchIdentity(cabled).archetype).toBeNull()
    expect(resolvePatchIdentity({ ...cabled, archetype: 'watch' }).archetype).toBe('watch')

    // Four kinds, four names, no cover shares one, and a preset category named after a kind uses that kind's name.
    const names = LANE_ARCHETYPES.map((meta) => meta.label)
    expect(new Set(names).size).toBe(names.length)
    expect(BUILT_IN_LANE_COVERS.filter((cover) => names.includes(cover.label))).toEqual([])
    expect(PATCHBAY_PRESET_CATEGORIES.find((cat) => cat.id === 'pipeline')?.label.startsWith(LANE_ARCHETYPE_META.pipeline.label)).toBe(true)
  })

  it('opens the patch the address names when it mounts, keeps a restored draft, and says when the patch is missing', async () => {
    const base = makeFixtureSnapshot()
    const snap: PatchbaySnapshot = {
      ...base,
      patches: [base.patches[0]!, { ...base.patches[0]!, id: 'second', name: 'Second' }],
    }
    const transport: PatchbayTransport = {
      loadSnapshot: async () => ok(snap),
      savePatch: async (id, toml) => ok({ kind: 'saved', patch: { ...snap.patches[0]!, id, toml } }),
      deletePatch: async (id) => ok({ kind: 'deleted', id }),
      saveGroup: async (input) => ok({ kind: 'saved', group: { ...input, requiredIdentities: [], members: [], outJacks: [], checks: [], checkRuns: null } }),
      deleteGroup: async (id) => ok({ kind: 'deleted', id }),
    }
    const lastToastId = () => Math.max(0, ...shellToasts.peek().map((t) => t.id))
    const tonesAfter = (mark: number) => shellToasts.peek().filter((t) => t.id > mark).map((t) => t.tone)
    const messagesAfter = (mark: number) => shellToasts.peek().filter((t) => t.id > mark).map((t) => t.message)
    // Each view switch mounts a new rack, so each case renders into a new host.
    const mount = (requestedPatchId: string, using: PatchbayTransport = transport, initialSnapshot?: PatchbaySnapshot) => {
      const host = document.createElement('div')
      document.body.appendChild(host)
      const shown: Array<string | null> = []
      const rendered = render(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          transport: using,
          initialSnapshot,
          requestedPatchId,
          onShownPatchChange: (patchId: string | null) => shown.push(patchId),
        }),
        { container: host },
      )
      return {
        // The saved patch the rack reported showing, which the address follows.
        shown: () => shown.at(-1),
        select: () => (host.querySelector('[data-testid="patchbay-patch-select"]') as HTMLSelectElement | null)?.value,
        loaded: () => host.querySelectorAll('[data-testid="patchbay-patch-select"] option').length === 2,
        enabled: () => host.querySelector('[data-testid="patchbay-toggle-enabled"]')?.getAttribute('data-active'),
        unmount: () => {
          rendered.unmount()
          host.remove()
        },
      }
    }

    // The address names the second patch: the rack opens it.
    forgetUnsavedPatch()
    let mark = lastToastId()
    const opened = mount('second')
    await waitFor(() => expect(opened.loaded()).toBe(true))
    expect(opened.select()).toBe('second')
    expect(opened.shown()).toBe('second')
    expect(tonesAfter(mark)).toEqual([])
    opened.unmount()

    // A draft not saved yet holds the rack: it stays, and the notice says the named patch did not open.
    keepUnsavedPatch({ ...snap.patches[0]!, enabled: false }, false)
    mark = lastToastId()
    const held = mount('second')
    await waitFor(() => expect(held.loaded()).toBe(true))
    expect(held.select()).toBe(base.patches[0]!.id)
    expect(held.enabled()).toBe('false')
    expect(held.shown()).toBe(base.patches[0]!.id)
    expect(tonesAfter(mark)).toEqual(['info'])
    expect(messagesAfter(mark)[0]).toContain(snap.patches[0]!.name)
    held.unmount()
    forgetUnsavedPatch()

    // The rule's patch disappeared. The link still names a saved patch and the rule must not follow it.
    for (const initial of [undefined, snap]) {
      const gone = { ...snap.patches[0]!, id: 'removed', name: 'previous' }
      keepUnsavedPatch(gone, false, {
        rule: { initialKeeper: 'desk', rule: { keeper: 'desk', writers: ['guest'], ask: [] } },
        patchEdited: false,
      })
      mark = lastToastId()
      const removed = mount('second', transport, initial)
      await waitFor(() => expect(removed.shown()).toBe('second'))
      expect(removed.select()).toBe('second')
      expect(tonesAfter(mark)).toEqual(['info'])
      expect(messagesAfter(mark)[0]).toContain(gone.name)
      removed.unmount()
      expect(leavePage()).toBe(false)
    }

    // A patch the list does not hold: the first patch opens, and an error says why.
    mark = lastToastId()
    const missing = mount('missing')
    await waitFor(() => expect(missing.loaded()).toBe(true))
    expect(missing.select()).toBe(base.patches[0]!.id)
    expect(missing.shown()).toBe(base.patches[0]!.id)
    expect(tonesAfter(mark)).toEqual(['error'])
    expect(messagesAfter(mark)[0]).toContain('missing')
    expect(messagesAfter(mark)[0]).toContain(base.patches[0]!.id)
    missing.unmount()

    // With no patch at all nothing opens, and the notice does not claim one did.
    mark = lastToastId()
    const empty = mount('missing', { ...transport, loadSnapshot: async () => ok({ ...snap, patches: [] }) })
    await waitFor(() => expect(tonesAfter(mark)).toEqual(['error']))
    expect(messagesAfter(mark)[0]).toContain('missing')
    expect(messagesAfter(mark)[0]).not.toContain(base.patches[0]!.id)
    expect(empty.shown()).toBeNull()
    empty.unmount()
  })

  it('shows a patch kind only when its TOML holds one, under the name the list uses', async () => {
    const snap = makeFixtureSnapshot()
    expect(snap.patches[0]!.archetype ?? null).toBeNull()
    await act(async () => {
      render(h(PatchbayRack, { isAdmin: true, canWrite: true, initialSnapshot: snap }), { container })
    })
    const headBtn = container.querySelector('[data-testid="pb-lane-head-btn"]') as HTMLButtonElement
    expect(headBtn.hasAttribute('data-archetype')).toBe(false)
    expect(headBtn.querySelector('.pb-lane-head-arch')).toBeNull()

    await act(async () => {
      fireEvent.click(headBtn)
    })
    const popover = container.querySelector('[data-testid="pb-lane-head-popover"]') as HTMLElement
    expect(popover.querySelector('[data-testid="pb-lane-head-popover-arch-none"]')?.getAttribute('aria-pressed')).toBe('true')
    expect(popover.querySelector('[data-testid="pb-lane-head-popover-arch-note"]')).not.toBeNull()
    // A patch keeps the kind in its TOML, not on this device.

    await act(async () => {
      fireEvent.click(popover.querySelector('[data-testid="pb-lane-head-popover-arch-watch"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="pb-lane-head-btn"] .pb-lane-head-arch')?.textContent?.trim())
      .toBe(LANE_ARCHETYPE_META.watch.label)
    expect(container.querySelector('[data-testid="pb-lane-head-popover-arch-watch"]')?.textContent?.trim())
      .toBe(LANE_ARCHETYPE_META.watch.label)
  })

  it('falls back to geometric SVG signature tile when a root-relative cover image fails to load', async () => {
    await act(async () => {
      render(
        h(LaneHeadTile, {
          archetype: 'watch',
          seed: 'fallback-seed',
          cover: '/dashboard/assets/missing.webp',
          size: 'flagship',
        }),
        { container },
      )
    })
    const img = container.querySelector('img.lh-cover-img')
    expect(img).not.toBeNull()
    expect(container.querySelector('.lh-tile')?.getAttribute('data-has-cover')).toBe('true')

    await act(async () => {
      fireEvent.error(img!)
    })
    expect(container.querySelector('img.lh-cover-img')).toBeNull()
    expect(container.querySelector('svg.lh-crest-svg')).not.toBeNull()
    expect(container.querySelector('.lh-tile')?.getAttribute('data-has-cover')).toBe('false')
  })

  it('renders Bar 1 Representative Head, bounded zones, preset covers, and persists archetype/cover via savePatch', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    const snap = makeFixtureSnapshot()
    const transport: PatchbayTransport = {
      loadSnapshot: async () => ok(snap),
      savePatch: async (id, toml) => {
        savedCalls.push({ id, toml })
        return ok({
          kind: 'saved',
          patch: { ...snap.patches[0]!, id, toml, archetype: 'goal', cover: 'goal-campaign' },
        })
      },
      deletePatch: async (id) => ok({ kind: 'deleted', id }),
      saveGroup: async (input) => ok({
        kind: 'saved',
        group: { ...input, requiredIdentities: [], members: [], outJacks: [], checks: [], checkRuns: null },
      }),
      deleteGroup: async (id) => ok({ kind: 'deleted', id }),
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

    // Strictly 2 header bars + the 상태 sentence + bounded functional zones
    expect(container.querySelectorAll('.pb-header, .pb-bar2')).toHaveLength(2)
    expect(container.querySelector('[data-testid="pb-status-line"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="pb-zone-sources"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="pb-zone-logic"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="pb-zone-voices"]')).not.toBeNull()
    // Zero nested buttons
    expect(container.querySelectorAll('button button')).toHaveLength(0)

    // Open head config popover & override archetype + cover
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-lane-head-btn"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="pb-lane-head-popover"]')).not.toBeNull()
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-lane-head-popover-arch-goal"]') as HTMLButtonElement)
      fireEvent.click(container.querySelector('[data-testid="pb-lane-head-popover-cover-goal-campaign"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="pb-lane-head-btn"] img.lh-cover-img')).not.toBeNull()

    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="patchbay-save-btn"]') as HTMLButtonElement)
    })
    await waitFor(() => {
      expect(savedCalls).toHaveLength(1)
    })
    expect(savedCalls[0]!.toml).toContain('archetype = "goal"')
    expect(savedCalls[0]!.toml).toContain('cover = "goal-campaign"')
    expect(savedCalls[0]!.toml).toContain('operator_authority = false')

    // Reset to the defaults: no kind and no cover, so the head draws the patch's own poster
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-lane-head-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-lane-head-popover-reset"]') as HTMLButtonElement)
    })
    const headPoster = () => container.querySelector('[data-testid="pb-lane-head-btn"] svg.lh-poster-svg')
    expect(container.querySelector('[data-testid="pb-lane-head-btn"] img.lh-cover-img')).toBeNull()
    const own = headPoster()?.outerHTML
    expect(own).toBeTruthy()

    // Click `새 포스터 구도` reroll button -> draws another poster and keeps its slug
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="lane-head-reroll"]') as HTMLButtonElement)
    })
    expect(headPoster()).not.toBeNull()
    expect(headPoster()?.outerHTML).not.toBe(own)
    expect(container.querySelector('[data-testid="lane-head-reroll"]')?.getAttribute('aria-pressed')).toBe('true')

    // Preset menu shows `.webp` cover thumbnails grouped into 4 categories
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    })
    expect(container.querySelectorAll('[data-testid="pb-preset-deck"] img.lh-cover-img')).toHaveLength(14)
    expect(container.querySelector('[data-testid="pb-preset-cat-starter"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="pb-preset-cat-tools_addons"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="pb-preset-cat-operations"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="pb-preset-cat-pipeline"]')).not.toBeNull()
  })

  it('exits an edited preset preview cleanly on snapshot refresh without binding another patch to preset id (P2-1)', async () => {
    const base = makeFixtureSnapshot()
    const refreshedSnap: PatchbaySnapshot = {
      ...base,
      patches: [
        {
          ...base.patches[0]!,
          name: '서버에서 갱신된 기본 패치',
          archetype: 'pipeline',
          cover: 'it-studio',
        },
      ],
    }
    const savedCalls: Array<{ id: string; toml: string }> = []
    let loadCount = 0
    const transport: PatchbayTransport = {
      loadSnapshot: async () => {
        loadCount += 1
        return ok(refreshedSnap)
      },
      savePatch: async (id, toml) => {
        savedCalls.push({ id, toml })
        return ok({ kind: 'saved', patch: { ...base.patches[0]!, id, toml } })
      },
      deletePatch: async (id) => ok({ kind: 'deleted', id }),
      saveGroup: async (input) => ok({
        kind: 'saved',
        group: { ...input, requiredIdentities: [], members: [], outJacks: [], checks: [], checkRuns: null },
      }),
      deleteGroup: async (id) => ok({ kind: 'deleted', id }),
    }

    const { rerender } = render(
      h(PatchbayRack, {
        isAdmin: true,
        canWrite: true,
        initialSnapshot: base,
        refreshToken: 0,
        transport,
      }),
      { container },
    )

    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-it-studio"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="pb-preset-apply"]')).not.toBeNull()
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-lane-head-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-lane-head-popover-arch-goal"]') as HTMLButtonElement)
    })

    // Open role sheet, then trigger refresh while preview is active
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-apply"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="pb-preset-sheet"]')).not.toBeNull()

    await act(async () => {
      rerender(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          initialSnapshot: base,
          refreshToken: 1,
          transport,
        }),
      )
    })
    await waitFor(() => {
      expect(loadCount).toBe(1)
    })

    // Preview & sheet are cleanly cleared; active selection restored to server patch (not bound to preset id)
    expect(container.querySelector('[data-testid="pb-preset-sheet"]')).toBeNull()
    expect(container.querySelector('[data-testid="pb-preset-apply"]')).toBeNull()
    const select = container.querySelector('[data-testid="patchbay-patch-select"]') as HTMLSelectElement
    expect(select.value).toBe(base.patches[0]!.id)
    expect(savedCalls).toHaveLength(0)
  })

  it('protects an existing same-ID patch by defaulting to nextUniqueSlug and only overwriting on explicit opt-in (P2-2)', async () => {
    const base = makeFixtureSnapshot()
    const existingPreset: PatchbayPatch = {
      ...base.patches[0]!,
      id: 'preset-it-studio',
      name: '운영자 커스텀 IT 패치',
    }
    const existingPresetCopy: PatchbayPatch = {
      ...base.patches[0]!,
      id: 'preset-it-studio-1',
      name: '복사본 1',
    }
    const snap: PatchbaySnapshot = {
      ...base,
      patches: [existingPreset, existingPresetCopy],
    }
    const savedCalls: Array<{ id: string; toml: string }> = []
    const transport: PatchbayTransport = {
      loadSnapshot: async () => ok(snap),
      savePatch: async (id, toml) => {
        savedCalls.push({ id, toml })
        const enabledMatch = /^enabled\s*=\s*(true|false)$/m.exec(toml)
        const nameMatch = /^name\s*=\s*"([^"]+)"$/m.exec(toml)
        return ok({
          kind: 'saved',
          patch: {
            ...findPatchbayPreset('preset-it-studio')!.patch,
            id,
            name: nameMatch?.[1] ?? id,
            enabled: enabledMatch ? enabledMatch[1] === 'true' : true,
            toml,
          },
        })
      },
      deletePatch: async (id) => ok({ kind: 'deleted', id }),
      saveGroup: async (input) => ok({
        kind: 'saved',
        group: { ...input, requiredIdentities: [], members: [], outJacks: [], checks: [], checkRuns: null },
      }),
      deleteGroup: async (id) => ok({ kind: 'deleted', id }),
      setKeeperGroup: async (keeperName, groupId) => ok({ kind: 'updated', keeperName, groupId }),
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

    // Preview preset-it-studio when preset-it-studio & preset-it-studio-1 already exist -> default saves to preset-it-studio-2
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-it-studio"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-apply"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="pb-preset-conflict-box"]')).not.toBeNull()
    expect((container.querySelector('[data-testid="pb-preset-mode-new"]') as HTMLInputElement).checked).toBe(true)
    expect(container.querySelector('[data-testid="pb-preset-conflict-box"]')?.textContent).toContain('preset-it-studio-2')

    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-sheet-submit"]') as HTMLButtonElement)
    })
    await waitFor(() => {
      expect(savedCalls).toHaveLength(1)
    })
    expect(savedCalls[0]!.id).toBe('preset-it-studio-2')
    expect(savedCalls[0]!.toml).toContain('enabled = false')
    expect(savedCalls[0]!.toml).toContain('(사본)')
    // Existing preset-it-studio option remains preserved
    const opts = [...container.querySelectorAll('[data-testid="patchbay-patch-select"] option')].map((o) => o.textContent)
    expect(opts.some((t) => t?.includes('운영자 커스텀 IT 패치'))).toBe(true)

    // Re-open preset-it-studio: conflict mode resets to safe 'new'; explicitly opt into overwrite -> preserves the server disabled state
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-it-studio"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-apply"]') as HTMLButtonElement)
    })
    expect((container.querySelector('[data-testid="pb-preset-mode-new"]') as HTMLInputElement).checked).toBe(true)
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-mode-overwrite"]') as HTMLInputElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-sheet-submit"]') as HTMLButtonElement)
    })
    await waitFor(() => {
      expect(savedCalls).toHaveLength(2)
    })
    expect(savedCalls[1]!.id).toBe('preset-it-studio')
    expect(savedCalls[1]!.toml).toContain('enabled = false')
    expect(savedCalls[1]!.toml).not.toContain('(사본)')
  })

  it('preserves the server template disabled state when applying the same preset twice', async () => {
    const base = makeFixtureSnapshot()
    const snap: PatchbaySnapshot = { ...base, patches: [] }
    const snapshots: PatchbaySnapshot[] = []
    const transport: PatchbayTransport = {
      loadSnapshot: async () => ok(snap),
      savePatch: async (id, toml) => {
        const enabled = !/^enabled\s*=\s*false$/m.test(toml)
        const nameMatch = /^name\s*=\s*"([^"]+)"$/m.exec(toml)
        return ok({
          kind: 'saved',
          patch: {
            ...findPatchbayPreset('preset-it-studio')!.patch,
            id,
            name: nameMatch?.[1] ?? id,
            enabled,
            toml,
          },
        })
      },
      deletePatch: async (id) => ok({ kind: 'deleted', id }),
      saveGroup: async (input) => ok({
        kind: 'saved',
        group: { ...input, requiredIdentities: [], members: [], outJacks: [], checks: [], checkRuns: null },
      }),
      deleteGroup: async (id) => ok({ kind: 'deleted', id }),
      setKeeperGroup: async (keeperName, groupId) => ok({ kind: 'updated', keeperName, groupId }),
    }

    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          initialSnapshot: snap,
          transport,
          onSnapshotChange: (s) => { snapshots.push(s) },
        }),
        { container },
      )
    })

    // Both the original template and a duplicate start disabled.
    for (let i = 0; i < 2; i += 1) {
      await act(async () => {
        fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
      })
      await act(async () => {
        fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-it-studio"]') as HTMLButtonElement)
      })
      await act(async () => {
        fireEvent.click(container.querySelector('[data-testid="pb-preset-apply"]') as HTMLButtonElement)
      })
      await act(async () => {
        fireEvent.click(container.querySelector('[data-testid="pb-preset-sheet-submit"]') as HTMLButtonElement)
      })
      await waitFor(() => {
        expect(container.querySelector('[data-testid="pb-preset-sheet"]')).toBeNull()
      })
    }

    const latest = snapshots.at(-1)
    expect(latest).toBeDefined()
    if (!latest) return
    const first = latest.patches.find((p) => p.id === 'preset-it-studio')
    const copy = latest.patches.find((p) => p.id === 'preset-it-studio-1')
    expect(first?.enabled).toBe(false)
    expect(copy?.enabled).toBe(false)
    expect(copy?.name).toContain('(사본)')
    expect(latest.patches.filter((p) => p.enabled)).toHaveLength(0)
  })

  it('validates poster-<hex> slugs, round-trips TOML without operator_authority, and produces unique scoped SVG defs', async () => {
    expect(isPosterCoverSlug('poster-a1f3c2')).toBe(true)
    expect(isValidLaneCover('poster-a1f3c2')).toBe(true)
    expect(resolveLaneCoverSrc('poster-a1f3c2')).toBeNull()
    expect(isPosterCoverSlug('poster-')).toBe(false)
    expect(isPosterCoverSlug('poster-UPPER')).toBe(false)
    expect(isPosterCoverSlug('it-studio')).toBe(false)

    const r1 = nextPosterCoverSlug(null, 'lane:1', 101)
    const r2 = nextPosterCoverSlug(r1, 'lane:1', 102)
    expect(isPosterCoverSlug(r1)).toBe(true)
    expect(isPosterCoverSlug(r2)).toBe(true)
    expect(r1).not.toBe(r2)

    // Determinism & seed-driven variation
    expect(computePosterVariation('it-studio', r1)).toEqual(computePosterVariation('it-studio', r1))
    const varied = new Set(
      ['poster-000001', 'poster-1a2b3c', 'poster-9f8e7d', 'poster-44cc22', 'poster-deadbe'].map((s) =>
        JSON.stringify(computePosterVariation('data-prism', s)),
      ),
    )
    expect(varied.size).toBeGreaterThanOrEqual(4)

    const toml = renderPatchToml({
      id: 'poster-demo',
      name: '포스터 테스트',
      description: '',
      enabled: true,
      operatorAuthority: false,
      archetype: 'solo',
      cover: 'poster-a1f3c2',
      toml: '',
      walks: [],
      utilities: [],
      cables: [],
    })
    expect(toml).toContain('operator_authority = false')
    expect(toml).toContain('cover = "poster-a1f3c2"')

    // Two sibling tactile poster tiles have strictly distinct <defs> gradient IDs
    await act(async () => {
      render(
        h('div', null,
          h(LaneHeadTile, { archetype: 'pipeline', seed: 'tile-a', cover: 'poster-a1f3c2', size: 'flagship' }),
          h(LaneHeadTile, { archetype: 'pipeline', seed: 'tile-b', cover: 'poster-9f8e7d', size: 'pb-slim' }),
        ),
        { container },
      )
    })
    const gradIds = [...container.querySelectorAll('linearGradient, radialGradient')].map((el) => el.id)
    expect(gradIds.length).toBe(4)
    expect(new Set(gradIds).size).toBe(4)
  })

  it('syncs created groups and reassigned keepers into snapshot with applied count summary when savePatch fails mid-apply (P2-3)', async () => {
    const base = makeFixtureSnapshot()
    const snap: PatchbaySnapshot = {
      ...base,
      configuredKeeperNames: ['b-1', 'b-2'],
    }
    const createdGroupIds: string[] = []
    const assignedCalls: Array<{ keeperName: string; groupId: string | null }> = []
    const snapshots: PatchbaySnapshot[] = []
    let failSave = true
    let releaseSave!: () => void
    const saving = new Promise<void>((resolve) => { releaseSave = resolve })

    const transport: PatchbayTransport = {
      loadSnapshot: async () => ok(snap),
      saveGroup: async (input) => {
        createdGroupIds.push(input.id)
        return ok({
          kind: 'saved',
          group: { ...input, requiredIdentities: [], members: [], outJacks: [], checks: [], checkRuns: null },
        })
      },
      setKeeperGroup: async (keeperName, groupId) => {
        assignedCalls.push({ keeperName, groupId })
        return ok({ kind: 'updated', keeperName, groupId })
      },
      savePatch: async (id, toml) => {
        if (failSave) {
          await saving
          return ok({ kind: 'storage_failure', reason: 'disk_full' })
        }
        return ok({ kind: 'saved', patch: { ...findPatchbayPreset('preset-it-studio')!.patch, id, toml } })
      },
      deletePatch: async (id) => ok({ kind: 'deleted', id }),
      deleteGroup: async (id) => ok({ kind: 'deleted', id }),
    }

    await act(async () => {
      render(
        h(PatchbayRack, {
          isAdmin: true,
          canWrite: true,
          initialSnapshot: snap,
          transport,
          onSnapshotChange: (s) => { snapshots.push(s) },
        }),
        { container },
      )
    })

    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-preset-it-studio"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-apply"]') as HTMLButtonElement)
    })
    await toggleSeat(container, 'app-builders', 'b-1')
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-sheet-submit"]') as HTMLButtonElement)
    })

    // Group and Keeper changes are committed before the final patch response.
    // Esc must not restore an editable patch underneath that response.
    const sheet = container.querySelector<HTMLElement>('[data-testid="pb-preset-sheet"]')!
    expect(container.querySelector<HTMLButtonElement>('[data-testid="pb-preset-sheet-submit"]')!.disabled).toBe(true)
    await act(async () => { fireEvent.keyDown(document.body, { key: 'Escape' }) })
    expect(sheet.isConnected).toBe(true)
    expect(sheet.contains(document.activeElement)).toBe(true)
    await act(async () => { releaseSave() })
    await waitFor(() => {
      expect(container.querySelector('[data-testid="pb-preset-sheet-error"]')).not.toBeNull()
    })
    const errText = container.querySelector('[data-testid="pb-preset-sheet-error"]')?.textContent ?? ''
    expect(errText).toContain('disk_full')
    expect(errText).toContain(storageFailureMessage('disk_full'))
    expect(errText).toContain('그룹 생성 3개')
    expect(errText).toContain('Keeper 배정 1명')

    // Snapshot was updated with the newly created groups and reassigned keeper b-1
    const synced = snapshots.at(-1)
    expect(synced).toBeDefined()
    if (!synced) return
    const appBuilders = synced.groups.find((g) => g.id === 'app-builders')
    expect(appBuilders?.members.map((m) => m.name)).toContain('b-1')
    const oldBuilders = synced.groups.find((g) => g.id === 'builders')
    expect(oldBuilders?.members.map((m) => m.name)).not.toContain('b-1')

    // Retrying skips already-created groups and already-assigned keeper b-1
    failSave = false
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-preset-sheet-submit"]') as HTMLButtonElement)
    })
    await waitFor(() => {
      expect(container.querySelector('[data-testid="pb-preset-sheet"]')).toBeNull()
    })
    expect(createdGroupIds).toHaveLength(3)
    expect(assignedCalls).toHaveLength(1)
    expect(document.activeElement).toBe(container.querySelector('[data-testid="patchbay-patch-select"]'))
  })

  it('supports credit-aware AI cover generation: success, unavailable circuit-breaker fallback, quiet unavailable mode, transient retry, and draft-switch guard', async () => {
    const attUrl = `/api/v1/attachments/att_${'a'.repeat(64)}`
    const savedCalls: Array<{ id: string; toml: string }> = []
    const base = makeFixtureSnapshot()

    // (a) aiCoverAvailable = false -> quiet status, zero AI button rendered
    const quietSnap: PatchbaySnapshot = { ...base, aiCoverAvailable: false }
    const quietTransport: PatchbayTransport = {
      loadSnapshot: async () => ok(quietSnap),
      savePatch: async (id, toml) => ok({ kind: 'saved', patch: { ...base.patches[0]!, id, toml } }),
      deletePatch: async (id) => ok({ kind: 'deleted', id }),
      saveGroup: async (input) => ok({ kind: 'saved', group: { ...input, requiredIdentities: [], members: [], outJacks: [], checks: [], checkRuns: null } }),
      deleteGroup: async (id) => ok({ kind: 'deleted', id }),
      generateLaneCover: async () => ok({ kind: 'generated', coverUrl: attUrl, runtimeId: 'gemini-image' }),
    }
    const { unmount: unmountQuiet } = render(
      h(PatchbayRack, { isAdmin: true, canWrite: true, initialSnapshot: quietSnap, transport: quietTransport }),
      { container },
    )
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-lane-head-btn"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="lane-head-ai-generate"]')).toBeNull()
    expect(container.querySelector('[data-testid="lane-head-ai-status"]')?.textContent).toBe(AI_COVER_UNAVAILABLE_STATUS)
    unmountQuiet()

    // (b) aiCoverAvailable = true + success -> sets cover to /api/v1/attachments/att_... and saves in TOML
    //     followed by `unavailable` -> trips session circuit breaker & shows non-blocking note!
    vi.spyOn(globalThis, 'fetch').mockResolvedValue(
      new Response(new Uint8Array([0x89, 0x50, 0x4e, 0x47]), {
        status: 200,
        headers: { 'content-type': 'image/png' },
      }),
    )
    const liveContainer = document.createElement('div')
    document.body.appendChild(liveContainer)
    let callIdx = 0
    const liveSnap: PatchbaySnapshot = { ...base, aiCoverAvailable: true }
    const liveTransport: PatchbayTransport = {
      ...quietTransport,
      loadSnapshot: async () => ok(liveSnap),
      savePatch: async (id, toml) => {
        savedCalls.push({ id, toml })
        return ok({ kind: 'saved', patch: { ...base.patches[0]!, id, toml, cover: attUrl } })
      },
      generateLaneCover: async () => {
        callIdx += 1
        if (callIdx === 1) {
          return ok({ kind: 'generated', coverUrl: attUrl, runtimeId: 'gemini-image' })
        }
        return ok({ kind: 'unavailable', reason: 'painter.paint: the API key file is missing' })
      },
    }
    try {
      await act(async () => {
        render(
          h(PatchbayRack, { isAdmin: true, canWrite: true, initialSnapshot: liveSnap, transport: liveTransport }),
          { container: liveContainer },
        )
      })
      await act(async () => {
        fireEvent.click(liveContainer.querySelector('[data-testid="pb-lane-head-btn"]') as HTMLButtonElement)
      })
      const genBtn = liveContainer.querySelector('[data-testid="lane-head-ai-generate"]') as HTMLButtonElement
      expect(genBtn).not.toBeNull()
      await act(async () => {
        fireEvent.click(genBtn)
      })
      await waitFor(() => {
        expect(callIdx).toBe(1)
      })
      await act(async () => {
        fireEvent.click(liveContainer.querySelector('[data-testid="patchbay-save-btn"]') as HTMLButtonElement)
      })
      await waitFor(() => {
        expect(savedCalls).toHaveLength(1)
      })
      expect(savedCalls[0]!.toml).toContain(`cover = "${attUrl}"`)
      expect(savedCalls[0]!.toml).toContain('operator_authority = false')

      if (liveContainer.querySelector('[data-testid="pb-lane-head-popover"]') === null) {
        await act(async () => {
          fireEvent.click(liveContainer.querySelector('[data-testid="pb-lane-head-btn"]') as HTMLButtonElement)
        })
      }
      // Second click hits `unavailable` -> trips session circuit breaker cleanly
      await act(async () => {
        fireEvent.click(liveContainer.querySelector('[data-testid="lane-head-ai-generate"]') as HTMLButtonElement)
      })
      await waitFor(() => {
        expect(isAiCoverQuotaExhausted()).toBe(true)
      })
      expect(liveContainer.querySelector('[data-testid="lane-head-ai-generate"]')).toBeNull()
      expect(liveContainer.querySelector('[data-testid="lane-head-ai-note"]')?.textContent)
        .toBe(`${AI_COVER_EXHAUSTED_NOTE}: painter.paint: the API key file is missing`)
    } finally {
      liveContainer.remove()
    }

    // (c1) Transient transport error (!res.ok) shows error note without tripping
    //      the session quota circuit breaker, so manual retry succeeds.
    resetAiCoverSessionForTest()
    const retryContainer = document.createElement('div')
    document.body.appendChild(retryContainer)
    let retryCalls = 0
    const retryTransport: PatchbayTransport = {
      ...liveTransport,
      generateLaneCover: async () => {
        retryCalls += 1
        if (retryCalls === 1) {
          return err({
            kind: 'network',
            status: 503,
            code: null,
            message: 'network timeout',
            retryable: true,
          })
        }
        return ok({ kind: 'generated', coverUrl: attUrl, runtimeId: 'gemini-image' })
      },
    }
    try {
      await act(async () => {
        render(
          h(PatchbayRack, { isAdmin: true, canWrite: true, initialSnapshot: liveSnap, transport: retryTransport }),
          { container: retryContainer },
        )
      })
      await act(async () => {
        fireEvent.click(retryContainer.querySelector('[data-testid="pb-lane-head-btn"]') as HTMLButtonElement)
      })
      await act(async () => {
        fireEvent.click(retryContainer.querySelector('[data-testid="lane-head-ai-generate"]') as HTMLButtonElement)
      })
      await waitFor(() => {
        expect(retryContainer.querySelector('[data-testid="lane-head-ai-note"]')?.textContent).toBe('network timeout')
      })
      expect(isAiCoverQuotaExhausted()).toBe(false)
      const retryBtn = retryContainer.querySelector('[data-testid="lane-head-ai-generate"]') as HTMLButtonElement | null
      expect(retryBtn).not.toBeNull()
      expect(retryBtn?.disabled).toBe(false)
      await act(async () => {
        fireEvent.click(retryBtn!)
      })
      await waitFor(() => {
        expect(retryCalls).toBe(2)
      })
      expect(isAiCoverQuotaExhausted()).toBe(false)
    } finally {
      retryContainer.remove()
    }

    // (c2) Switching to another patch draft while generateLaneCover is in flight
    //      neither dirties the new draft nor fires the success toast.
    resetAiCoverSessionForTest()
    // The scenarios above left an unsaved patch behind, and a rack that opens
    // with one asks before another patch replaces it. This scenario is about a
    // rack with nothing unsaved.
    forgetUnsavedPatch()
    const switchContainer = document.createElement('div')
    document.body.appendChild(switchContainer)
    let resolveDeferred!: (value: Awaited<ReturnType<NonNullable<PatchbayTransport['generateLaneCover']>>>) => void
    const deferredGen = new Promise<Awaited<ReturnType<NonNullable<PatchbayTransport['generateLaneCover']>>>>((resolve) => {
      resolveDeferred = resolve
    })
    const patchAlpha = { ...base.patches[0]!, id: 'p-alpha', name: 'Alpha', cover: null }
    const patchBeta = { ...base.patches[0]!, id: 'p-beta', name: 'Beta', cover: null }
    const twoPatchSnap: PatchbaySnapshot = {
      ...base,
      aiCoverAvailable: true,
      patches: [patchAlpha, patchBeta],
    }
    let switchGenCalls = 0
    const switchTransport: PatchbayTransport = {
      ...liveTransport,
      loadSnapshot: async () => ok(twoPatchSnap),
      generateLaneCover: () => {
        switchGenCalls += 1
        return deferredGen
      },
    }
    try {
      await act(async () => {
        render(
          h(PatchbayRack, { isAdmin: true, canWrite: true, initialSnapshot: twoPatchSnap, transport: switchTransport }),
          { container: switchContainer },
        )
      })
      // P2 regression: PatchbayRack never triggers generateLaneCover automatically on mount.
      expect(switchGenCalls).toBe(0)
      await act(async () => {
        fireEvent.click(switchContainer.querySelector('[data-testid="pb-lane-head-btn"]') as HTMLButtonElement)
      })
      // Toasts expire after a few seconds and the shell keeps only the last few, so the check reads the
      // toasts pushed after this point instead of comparing how many are on screen.
      const toastMark = Math.max(0, ...shellToasts.peek().map((t) => t.id))
      await act(async () => {
        fireEvent.click(switchContainer.querySelector('[data-testid="lane-head-ai-generate"]') as HTMLButtonElement)
      })
      await act(async () => {
        const select = switchContainer.querySelector('[data-testid="patchbay-patch-select"]') as HTMLSelectElement
        fireEvent.change(select, { target: { value: 'p-beta' } })
      })
      await act(async () => {
        resolveDeferred(ok({ kind: 'generated', coverUrl: attUrl, runtimeId: 'gemini-image' }))
        await Promise.resolve()
      })
      // p-beta opens in 보기. A cover written into it would show 「저장 안 한 변경」 and its save button.
      expect(switchContainer.querySelector('[data-testid="patchbay-unsaved-tag"]')).toBeNull()
      expect(switchContainer.querySelector('[data-testid="patchbay-save-btn"]')).toBeNull()
      expect(switchContainer.querySelector('[data-testid="lane-head-ai-note"]')).toBeNull()
      expect(shellToasts.peek().filter((t) => t.id > toastMark && t.message.includes('AI 커버가 생성되었습니다'))).toEqual([])
    } finally {
      switchContainer.remove()
    }
  })

  it('decodes Mutation.generateLaneCover closed union via POST /graphql', async () => {
    const attUrl = `/api/v1/attachments/att_${'b'.repeat(64)}`
    vi.spyOn(globalThis, 'fetch')
      .mockImplementationOnce(async () =>
        new Response(
          JSON.stringify({
            data: {
              generateLaneCover: {
                __typename: 'GenerateLaneCoverSuccess',
                coverUrl: attUrl,
                runtimeId: 'gemini-image',
              },
            },
          }),
          { status: 200, headers: { 'content-type': 'application/json' } },
        ),
      )
      .mockImplementationOnce(async () =>
        new Response(
          JSON.stringify({
            data: {
              generateLaneCover: {
                __typename: 'LaneCoverGeneratorUnavailable',
                reason: 'no_image_generator_available',
              },
            },
          }),
          { status: 200, headers: { 'content-type': 'application/json' } },
        ),
      )

    const okRes = await defaultPatchbayTransport.generateLaneCover!({
      title: '릴리스 캠페인',
      archetype: 'goal',
    })
    expect(okRes.ok).toBe(true)
    if (okRes.ok) {
      expect(okRes.value).toEqual({ kind: 'generated', coverUrl: attUrl, runtimeId: 'gemini-image' })
    }
    const unavailRes = await defaultPatchbayTransport.generateLaneCover!({
      title: '릴리스 캠페인',
      archetype: null,
    })
    expect(unavailRes.ok).toBe(true)
    if (unavailRes.ok) {
      expect(unavailRes.value).toEqual({ kind: 'unavailable', reason: 'no_image_generator_available' })
    }
  })
})

describe('patchbay interactive walkthrough', () => {
  function makeWalkthroughTransport(
    saved: Array<{ id: string; toml: string }>,
    snapshot: PatchbaySnapshot = makeFixtureSnapshot(),
  ): PatchbayTransport {
    return {
      loadSnapshot: vi.fn(async () => ok(snapshot)),
      savePatch: vi.fn(async (id: string, toml: string) => {
        saved.push({ id, toml })
        const base = makeFixtureSnapshot().patches[0]!
        return ok({ kind: 'saved' as const, patch: { ...base, id, toml } })
      }),
      deletePatch: vi.fn(async (id: string) => ok({ kind: 'deleted' as const, id })),
      saveGroup: vi.fn(async (input) => ok({
        kind: 'saved' as const,
        group: { ...input, requiredIdentities: [], members: [], outJacks: [], checks: [], checkRuns: null },
      })),
      deleteGroup: vi.fn(async (id: string) => ok({ kind: 'deleted' as const, id })),
      setKeeperGroup: vi.fn(async (keeperName: string, groupId: string | null) =>
        ok({ kind: 'updated' as const, keeperName, groupId }),
      ),
    }
  }

  // The workspace's groups, each with one voice, replacing the fixture's groups.
  function withGroups(snapshot: PatchbaySnapshot, groupIds: readonly string[]): PatchbaySnapshot {
    return {
      ...snapshot,
      groups: groupIds.map((id) => ({
        id,
        name: id,
        description: '',
        instructions: '',
        goals: [],
        members: [{ name: `${id}-voice`, status: 'IDLE' as const }],
        requiredIdentities: [],
        outJacks: [],
        checks: [],
        checkRuns: null,
      })),
    }
  }

  afterEach(() => {
    vi.restoreAllMocks()
  })

  it('completes track-basic-handoff interactively (incl. pb-cable-excl check) and restores prior dirty draft on exit', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const transport = makeWalkthroughTransport(saved)
    const snap = makeFixtureSnapshot()
    const { container } = render(
      h(PatchbayRack, {
        isAdmin: false,
        canWrite: true,
        initialSnapshot: snap,
        transport,
      }),
    )

    // Mutate initial patch draft so `dirty === true` before entering walkthrough.
    const toggleBtn = container.querySelector('[data-testid="patchbay-toggle-enabled"]') as HTMLButtonElement
    expect(toggleBtn.getAttribute('aria-checked')).toBe('true')
    expect(container.querySelector('[data-testid="patchbay-power-state"]')?.textContent?.trim()).toBe('켜짐')
    await act(async () => {
      fireEvent.click(toggleBtn)
    })
    expect(toggleBtn.getAttribute('aria-checked')).toBe('false')
    const saveBtn = container.querySelector('[data-testid="patchbay-save-btn"]') as HTMLButtonElement
    expect(saveBtn.textContent?.trim()).toBe('저장 *')

    // Start Track 1 via `따라해보기 ▾`.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-menu-btn"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="pb-walkthrough-deck"]')).not.toBeNull()
    expect(PATCHBAY_WALKTHROUGH_TRACKS).toHaveLength(2)
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-track-basic-handoff"]') as HTMLButtonElement)
    })

    const coach = () => container.querySelector('[data-testid="pb-walkthrough-coach"]') as HTMLElement | null
    expect(coach()?.getAttribute('data-track-id')).toBe('track-basic-handoff')
    expect(coach()?.getAttribute('data-done')).toBe('false')
    expect(coach()?.textContent).toContain('0/4')
    expect((container.querySelector('[data-testid="patchbay-save-btn"]') as HTMLButtonElement).disabled).toBe(true)
    expect(container.querySelector('[data-testid="patchbay-new-patch-btn"]')).toBeNull()

    const src1 = container.querySelector('[data-testid="pb-jack-domain:tasks.out.task_created"]') as HTMLButtonElement
    expect(src1.getAttribute('data-walkthrough-target')).toBe('true')

    // Step 1: a new Task starts work. A builder submission should go only to review.
    await act(async () => {
      fireEvent.click(src1)
    })
    expect(coach()?.textContent).toContain('1/4')
    const dst1 = container.querySelector('[data-testid="pb-jack-group:builders.in.dispatch_one"]') as HTMLButtonElement
    expect(dst1.getAttribute('data-walkthrough-target')).toBe('true')

    // Step 2: connect to `group:builders.in.dispatch_one`.
    await act(async () => {
      fireEvent.click(dst1)
    })
    expect(coach()?.textContent).toContain('2/4')
    const src2 = container.querySelector('[data-testid="pb-jack-group:builders.out.task_submitted"]') as HTMLButtonElement
    expect(src2).not.toBeNull()
    expect(src2.getAttribute('data-walkthrough-target')).toBe('true')

    // Step 3: connect `builders -> reviewers` (`excludeActor` defaults to true -> 3/4),
    // verify toggling `pb-cable-excl` off reverts step 3 & targets `pb-cable-excl`, then toggle back on.
    await act(async () => {
      fireEvent.click(src2)
    })
    const dst2 = container.querySelector('[data-testid="pb-jack-group:reviewers.in.dispatch_one"]') as HTMLButtonElement
    expect(dst2.getAttribute('data-walkthrough-target')).toBe('true')
    await act(async () => {
      fireEvent.click(dst2)
    })
    expect(coach()?.textContent).toContain('3/4')

    const exclBtn = container.querySelector('[data-testid="pb-cable-excl"]') as HTMLButtonElement
    await act(async () => {
      fireEvent.click(exclBtn)
    })
    expect(coach()?.textContent).toContain('2/4')
    expect(exclBtn.getAttribute('data-walkthrough-target')).toBe('true')
    await act(async () => {
      fireEvent.click(exclBtn)
    })
    expect(coach()?.textContent).toContain('3/4')

    // Step 4: pulse selected cable.
    const pulseBtn = container.querySelector('[data-testid="pb-cable-pulse"]') as HTMLButtonElement
    expect(pulseBtn.getAttribute('data-walkthrough-target')).toBe('true')
    await act(async () => {
      fireEvent.click(pulseBtn)
    })
    expect(coach()?.getAttribute('data-done')).toBe('true')
    expect(coach()?.textContent).toContain('4/4')
    // Both groups of the course (`builders`, `reviewers`) are in the workspace, so keeping is on.
    const keepBtn = container.querySelector('[data-testid="pb-walkthrough-keep"]') as HTMLButtonElement | null
    expect(keepBtn).not.toBeNull()
    expect(keepBtn?.disabled).toBe(false)
    expect(container.querySelector('[data-testid="pb-walkthrough-keep-blocked"]')).toBeNull()

    // Exit restores prior dirty draft without touching server savePatch.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-exit"]') as HTMLButtonElement)
    })
    expect(coach()).toBeNull()
    expect((container.querySelector('[data-testid="patchbay-patch-select"]') as HTMLSelectElement).value).toBe(
      snap.patches[0]!.id,
    )
    expect(container.querySelector('[data-testid="patchbay-power-state"]')?.textContent?.trim()).toBe('꺼짐')
    expect((container.querySelector('[data-testid="patchbay-save-btn"]') as HTMLButtonElement).textContent?.trim()).toBe('저장 *')
    expect(saved).toHaveLength(0)
  })

  it('shows only the ringing tool ports in track-tools-tapout even when the server lists called', async () => {
    const transport = makeWalkthroughTransport([])
    const snap = makeFixtureSnapshot()
    // The server lists every port of a tool, `called` included, though no producer rings it yet.
    expect(snap.availableTools.find((tool) => tool.toolName === 'masc_lane_act')?.outPorts).toContain('called')
    const { container } = render(
      h(PatchbayRack, { isAdmin: false, canWrite: false, initialSnapshot: snap, transport }),
    )
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-track-tools-tapout"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-expand-tools"]') as HTMLButtonElement)
    })
    const jack = (id: string) => container.querySelector(`[data-testid="pb-jack-${id}"]`)
    for (const tool of ['masc_lane_act', 'masc_transition']) {
      expect(jack(`tool:${tool}.out.succeeded`)).not.toBeNull()
      expect(jack(`tool:${tool}.out.failed`)).not.toBeNull()
      expect(jack(`tool:${tool}.out.called`)).toBeNull()
    }
  })

  it('completes track-tools-tapout interactively on empty availableTools in read-only mode without offering keep/save', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const transport = makeWalkthroughTransport(saved)
    const emptyToolsSnap: PatchbaySnapshot = {
      ...makeFixtureSnapshot(),
      availableTools: [],
    }
    const { container } = render(
      h(PatchbayRack, {
        isAdmin: false,
        canWrite: false,
        initialSnapshot: emptyToolsSnap,
        transport,
      }),
    )

    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-track-tools-tapout"]') as HTMLButtonElement)
    })

    const coach = () => container.querySelector('[data-testid="pb-walkthrough-coach"]') as HTMLElement | null
    expect(coach()?.textContent).toContain('0/4')

    // Step 1: expand collapsed `도구 실행` strip (`+3 잭`). The sandbox tools offer only ports that
    // ring: 성공 and 실패.
    const expandBtn = container.querySelector('[data-testid="pb-expand-tools"]') as HTMLButtonElement
    expect(expandBtn).not.toBeNull()
    expect(expandBtn.textContent?.trim()).toBe('+3 잭')
    expect(expandBtn.getAttribute('data-walkthrough-target')).toBe('true')
    await act(async () => {
      fireEvent.click(expandBtn)
    })
    expect(coach()?.textContent).toContain('1/4')

    // Step 2: wire `tool:masc_lane_act.out.failed -> group:incident-group.in.dispatch_one`.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-jack-tool:masc_lane_act.out.failed"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-jack-group:incident-group.in.dispatch_one"]') as HTMLButtonElement)
    })
    expect(coach()?.textContent).toContain('2/4')

    // Step 3: wire `tool:masc_transition.out.succeeded -> group:ops-chronicle.in.broadcast` with `CARRY`.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-jack-tool:masc_transition.out.succeeded"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-jack-group:ops-chronicle.in.broadcast"]') as HTMLButtonElement)
    })
    const carryBtn = container.querySelector('[data-testid="pb-wake-CARRY"]') as HTMLButtonElement
    expect(carryBtn.getAttribute('data-walkthrough-target')).toBe('true')
    await act(async () => {
      fireEvent.click(carryBtn)
    })
    expect(coach()?.textContent).toContain('3/4')

    // Step 4: pulse wave -> completed; read-only viewer does NOT see `pb-walkthrough-keep`.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-cable-pulse"]') as HTMLButtonElement)
    })
    expect(coach()?.getAttribute('data-done')).toBe('true')
    expect(coach()?.textContent).toContain('4/4')
    expect(container.querySelector('[data-testid="pb-walkthrough-keep"]')).toBeNull()
    expect(saved).toHaveLength(0)
  })

  it('names the groups a practice patch wires that the workspace does not have, once each, in the order the cables name them', () => {
    const base = makeFixtureSnapshot().patches[0]!
    const cable = (id: string, fromJack: string, toJack: string): PatchbayCable => ({
      id,
      fromJack,
      toJack,
      wake: 'NOW',
      whenFilter: 'any',
      excludeActor: false,
      gate: null,
    })
    const wired: PatchbayPatch = {
      ...base,
      // `builders` is first named as a target, `reviewers` only as a source, and `builders` is named again.
      cables: [
        cable('c1', 'domain:tasks.out.task_submitted', 'group:builders.in.dispatch_one'),
        cable('c2', 'group:reviewers.out.verdict_rejected', 'utility:review-gate.in.trigger'),
        cable('c3', 'tool:masc_lane_act.out.failed', 'utility:review-gate.in.trigger'),
        cable('c4', 'group:builders.out.task_submitted', 'utility:review-gate.in.trigger'),
      ],
    }
    const group = (id: string) => withGroups(makeFixtureSnapshot(), [id]).groups[0]!

    expect(missingWalkthroughGroupIds(null, [])).toEqual([])
    expect(missingWalkthroughGroupIds({ ...wired, cables: [] }, [])).toEqual([])
    expect(missingWalkthroughGroupIds(wired, [])).toEqual(['builders', 'reviewers'])
    expect(missingWalkthroughGroupIds(wired, [group('builders')])).toEqual(['reviewers'])
    // A group the workspace has counts as present even with no voice: the rack draws it.
    expect(missingWalkthroughGroupIds(wired, [{ ...group('builders'), members: [] }, group('reviewers')])).toEqual([])
  })

  it('tells who can make the missing groups', () => {
    expect(walkthroughKeepBlockedCopy(['builders', 'reviewers'], true)).toContain('builders, reviewers')
    expect(walkthroughKeepBlockedCopy(['release-group'], true)).toContain('「새 그룹」')
    const member = walkthroughKeepBlockedCopy(['release-group'], false)
    expect(member).toContain('관리자')
    expect(member).not.toContain('「새 그룹」')
  })

  async function finishWalkthrough(container: HTMLElement, trackTestId: string, autofillClicks: number): Promise<void> {
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector(`[data-testid="${trackTestId}"]`) as HTMLButtonElement)
    })
    for (let step = 0; step < autofillClicks; step += 1) {
      await act(async () => {
        fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-autofill"]') as HTMLButtonElement)
      })
    }
  }

  it('does not offer 연습 패치 남기기 in a workspace without the course groups, and says which groups are missing', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const snapshot: PatchbaySnapshot = { ...makeFixtureSnapshot(), groups: [], patches: [] }
    const { container } = render(
      h(PatchbayRack, {
        isAdmin: false,
        canWrite: true,
        initialSnapshot: snapshot,
        transport: makeWalkthroughTransport(saved, snapshot),
      }),
    )
    await finishWalkthrough(container, 'pb-walkthrough-track-basic-handoff', 4)

    const coach = () => container.querySelector('[data-testid="pb-walkthrough-coach"]') as HTMLElement | null
    expect(coach()?.getAttribute('data-done')).toBe('true')
    const keep = container.querySelector('[data-testid="pb-walkthrough-keep"]') as HTMLButtonElement
    expect(keep.disabled).toBe(true)
    expect(container.querySelector('[data-testid="pb-walkthrough-keep-blocked"]')?.textContent).toBe(
      walkthroughKeepBlockedCopy(['builders', 'reviewers'], false),
    )

    // The practice goes on: nothing is saved, and the course can still be left.
    await act(async () => {
      fireEvent.click(keep)
    })
    expect(coach()).not.toBeNull()
    expect(saved).toHaveLength(0)
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-exit"]') as HTMLButtonElement)
    })
    expect(coach()).toBeNull()
  })

  it('names only the missing group when the workspace has some of the course groups', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    // The workspace has `builders`; the course wires `builders` and `reviewers`.
    const snapshot = withGroups(makeFixtureSnapshot(), ['builders'])
    const { container } = render(
      h(PatchbayRack, {
        isAdmin: true,
        canWrite: true,
        initialSnapshot: snapshot,
        transport: makeWalkthroughTransport(saved, snapshot),
      }),
    )
    await finishWalkthrough(container, 'pb-walkthrough-track-basic-handoff', 4)

    expect((container.querySelector('[data-testid="pb-walkthrough-keep"]') as HTMLButtonElement).disabled).toBe(true)
    const why = container.querySelector('[data-testid="pb-walkthrough-keep-blocked"]')?.textContent ?? ''
    expect(why).toBe(walkthroughKeepBlockedCopy(['reviewers'], true))
    expect(why).not.toContain('builders')
    expect(saved).toHaveLength(0)
  })

  it('does not offer the AI cover request while the practice sandbox is open, and offers it again after', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const snapshot: PatchbaySnapshot = { ...makeFixtureSnapshot(), aiCoverAvailable: true }
    const generateLaneCover = vi.fn(async () =>
      ok({ kind: 'generated' as const, coverUrl: `/api/v1/attachments/att_${'a'.repeat(64)}`, runtimeId: 'gemini-image' }),
    )
    const transport: PatchbayTransport = { ...makeWalkthroughTransport(saved, snapshot), generateLaneCover }
    const { container } = render(
      h(PatchbayRack, { isAdmin: true, canWrite: true, initialSnapshot: snapshot, transport }),
    )
    const toggleCoverPicker = async () => {
      await act(async () => {
        fireEvent.click(container.querySelector('[data-testid="pb-lane-head-btn"]') as HTMLButtonElement)
      })
    }
    const aiButton = () => container.querySelector('[data-testid="lane-head-ai-generate"]')

    // Outside the sandbox the request is offered.
    await toggleCoverPicker()
    expect(aiButton()).not.toBeNull()
    await toggleCoverPicker()

    // Inside it, the picker says why there is none and the transport is not called.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-menu-btn"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-track-basic-handoff"]') as HTMLButtonElement)
    })
    await toggleCoverPicker()
    expect(aiButton()).toBeNull()
    expect(container.querySelector('[data-testid="lane-head-ai-note"]')?.textContent).toBe(WALKTHROUGH_AI_COVER_NOTE)
    expect(generateLaneCover).not.toHaveBeenCalled()
    await toggleCoverPicker()

    // Leaving the practice gives the request back.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="pb-walkthrough-exit"]') as HTMLButtonElement)
    })
    await toggleCoverPicker()
    expect(aiButton()).not.toBeNull()
  })

  it('validates the canonical docs/examples/patches/*.toml files against server schema rules, canConnectJacks, and byte-exact renderPatchToml parity', () => {
    const dir = resolve(dirname(fileURLToPath(import.meta.url)), '../../../../docs/examples/patches')
    const files = readdirSync(dir)
      .filter((name) => name.endsWith('.toml'))
      .sort()
    expect(files).not.toEqual([])

    for (const file of files) {
      const id = file.replace(/\.toml$/, '')
      const raw = readFileSync(resolve(dir, file), 'utf8')
      const parsed = parseCanonicalExamplePatchToml(id, raw)

      const header = raw.split('[[')[0] ?? ''
      expect(header).not.toMatch(/^id = /m)
      // The reader chooses the installed recipients before enabling an example.
      expect(parsed.enabled).toBe(false)
      expect(parsed.operatorAuthority).toBe(patchRequiresOperatorAuthority(parsed))
      if (file === '07-operator-approval-audit.toml') {
        expect(parsed.operatorAuthority).toBe(true)
      } else {
        expect(parsed.operatorAuthority).toBe(false)
      }

      const prior: PatchbayCable[] = []
      for (const cable of parsed.cables) {
        expect(validatePatchSlug(cable.id)).toBe(true)
        expect(
          canConnectJacks(cable.fromJack, cable.toJack, parsed.utilities, prior, {
            isAdmin: parsed.operatorAuthority,
          }),
        ).toEqual({ ok: true })
        // The engine refreshes an add-on at once and never reads the cable's wake for in.refresh.
        if (cable.toJack.endsWith('.in.refresh')) expect(cable.wake).toBe('NOW')
        prior.push(cable)
      }

      expect(renderPatchToml(parsed)).toBe(raw)
    }
  })
})

function parseTomlStringLiteral(raw: string, ctx: string): string {
  const trimmed = raw.trim()
  if (!trimmed.startsWith('"') || !trimmed.endsWith('"')) {
    throw new Error(`${ctx}: expected quoted string, got ${raw}`)
  }
  return JSON.parse(trimmed) as string
}

function parseTomlBoolLiteral(raw: string, ctx: string): boolean {
  const trimmed = raw.trim()
  if (trimmed === 'true') return true
  if (trimmed === 'false') return false
  throw new Error(`${ctx}: expected bool, got ${raw}`)
}

function parseTomlStringArrayLiteral(raw: string, ctx: string): readonly string[] {
  const trimmed = raw.trim()
  if (!trimmed.startsWith('[') || !trimmed.endsWith(']')) {
    throw new Error(`${ctx}: expected string array, got ${raw}`)
  }
  const parsed: unknown = JSON.parse(trimmed)
  if (!Array.isArray(parsed) || !parsed.every((v) => typeof v === 'string')) {
    throw new Error(`${ctx}: expected string[] elements, got ${raw}`)
  }
  return parsed
}

function parseCanonicalExamplePatchToml(id: string, raw: string): PatchbayPatch {
  type SectionKind = 'patch' | 'utilities' | 'cables'
  let section: SectionKind | null = null
  const patchFields: Record<string, string> = {}
  const rawUtilities: Array<Record<string, string>> = []
  const rawCables: Array<Record<string, string>> = []
  let current: Record<string, string> | null = null

  const lines = raw.split(/\r?\n/)
  for (let i = 0; i < lines.length; i += 1) {
    const line = lines[i]!.trim()
    if (line.length === 0) continue
    if (line.startsWith('#')) {
      throw new Error(`${id}:${i + 1}: canonical example TOML must not contain comment lines`)
    }
    if (line === '[patch]') {
      if (Object.keys(patchFields).length > 0 || section === 'patch') {
        throw new Error(`${id}:${i + 1}: duplicate [patch] table`)
      }
      section = 'patch'
      current = patchFields
      continue
    }
    if (line === '[[utilities]]') {
      section = 'utilities'
      current = {}
      rawUtilities.push(current)
      continue
    }
    if (line === '[[cables]]') {
      section = 'cables'
      current = {}
      rawCables.push(current)
      continue
    }
    if (line.startsWith('[')) {
      throw new Error(`${id}:${i + 1}: unknown top-level table ${line}`)
    }
    if (current === null || section === null) {
      throw new Error(`${id}:${i + 1}: key outside table: ${line}`)
    }
    const eq = line.indexOf('=')
    if (eq === -1) {
      throw new Error(`${id}:${i + 1}: expected key = value, got ${line}`)
    }
    const key = line.slice(0, eq).trim()
    const val = line.slice(eq + 1).trim()
    if (Object.prototype.hasOwnProperty.call(current, key)) {
      throw new Error(`${id}:${i + 1}: duplicate key '${key}' in ${section}`)
    }
    current[key] = val
  }

  const allowedPatchKeys = new Set([
    'name',
    'description',
    'enabled',
    'operator_authority',
    'archetype',
    'cover',
  ])
  for (const key of Object.keys(patchFields)) {
    if (!allowedPatchKeys.has(key)) {
      throw new Error(`${id}: disallowed [patch] key '${key}'`)
    }
  }
  const name = parseTomlStringLiteral(patchFields.name ?? '', `${id}.patch.name`)
  const description = parseTomlStringLiteral(patchFields.description ?? '', `${id}.patch.description`)
  const enabled = parseTomlBoolLiteral(patchFields.enabled ?? '', `${id}.patch.enabled`)
  const operatorAuthority = parseTomlBoolLiteral(
    patchFields.operator_authority ?? '',
    `${id}.patch.operator_authority`,
  )
  const archetypeRaw =
    patchFields.archetype !== undefined
      ? parseTomlStringLiteral(patchFields.archetype, `${id}.patch.archetype`)
      : null
  const archetype = LANE_ARCHETYPES.find((meta) => meta.id === archetypeRaw)?.id ?? null
  if (archetypeRaw !== null && archetype === null) {
    throw new Error(`${id}: invalid archetype '${archetypeRaw}'`)
  }
  const cover =
    patchFields.cover !== undefined
      ? parseTomlStringLiteral(patchFields.cover, `${id}.patch.cover`)
      : null
  if (cover !== null && !isValidLaneCover(cover)) {
    throw new Error(`${id}: invalid cover '${cover}'`)
  }

  const utilities: PatchbayUtility[] = rawUtilities.map((entry, idx) => {
    const ctx = `${id}.utilities[${idx}]`
    const uid = parseTomlStringLiteral(entry.id ?? '', `${ctx}.id`)
    const kind = parseTomlStringLiteral(entry.kind ?? '', `${ctx}.kind`)
    if (kind === 'gate') {
      const allowed = new Set(['id', 'kind', 'gate'])
      for (const k of Object.keys(entry)) if (!allowed.has(k)) throw new Error(`${ctx}: unknown key '${k}'`)
      return {
        id: uid,
        kind: 'GATE',
        gate: parseTomlStringLiteral(entry.gate ?? '', `${ctx}.gate`),
        branches: [],
      }
    }
    if (kind === 'switch') {
      const allowed = new Set(['id', 'kind', 'branches'])
      for (const k of Object.keys(entry)) if (!allowed.has(k)) throw new Error(`${ctx}: unknown key '${k}'`)
      return {
        id: uid,
        kind: 'SWITCH',
        gate: null,
        branches: parseTomlStringArrayLiteral(entry.branches ?? '', `${ctx}.branches`),
      }
    }
    throw new Error(`${ctx}: unknown utility kind '${kind}'`)
  })

  const cables: PatchbayCable[] = rawCables.map((entry, idx) => {
    const ctx = `${id}.cables[${idx}]`
    const allowed = new Set(['id', 'from', 'to', 'wake', 'when', 'exclude_actor', 'gate'])
    for (const k of Object.keys(entry)) if (!allowed.has(k)) throw new Error(`${ctx}: unknown key '${k}'`)
    const wakeRaw = parseTomlStringLiteral(entry.wake ?? '', `${ctx}.wake`)
    const wake = wakeModeFromToml(wakeRaw)
    if (wake === null) throw new Error(`${ctx}: invalid wake '${wakeRaw}'`)
    return {
      id: parseTomlStringLiteral(entry.id ?? '', `${ctx}.id`),
      fromJack: parseTomlStringLiteral(entry.from ?? '', `${ctx}.from`),
      toJack: parseTomlStringLiteral(entry.to ?? '', `${ctx}.to`),
      wake,
      whenFilter: parseTomlStringLiteral(entry.when ?? '', `${ctx}.when`),
      excludeActor: parseTomlBoolLiteral(entry.exclude_actor ?? '', `${ctx}.exclude_actor`),
      gate: entry.gate !== undefined ? parseTomlStringLiteral(entry.gate, `${ctx}.gate`) : null,
      lastSubjectKey: null,
      lastFiredAt: null,
    }
  })

  return {
    id,
    name,
    description,
    enabled,
    operatorAuthority,
    archetype,
    cover,
    toml: raw,
    walks: [],
    utilities,
    cables,
  }
}

describe('the first Keeper of an empty workspace', () => {
  let container: HTMLDivElement
  const notCalled = async (): Promise<never> => { throw new Error('the slot saves nothing on the rack') }
  const emptyWorkspace = (configuredKeeperNames: readonly string[] = []): PatchbaySnapshot => ({
    ...makeFixtureSnapshot(), groups: [], patches: [], unresolvedKeepers: [], configuredKeeperNames,
  })
  const transportOf = (snapshot: PatchbaySnapshot): PatchbayTransport => ({
    loadSnapshot: vi.fn(async () => ok(snapshot)),
    savePatch: notCalled,
    deletePatch: notCalled,
    saveGroup: notCalled,
    deleteGroup: notCalled,
  })
  const mount = async (snapshot: PatchbaySnapshot, isAdmin: boolean) => {
    await act(async () => {
      render(h(PatchbayRack, { isAdmin, canWrite: true, initialSnapshot: snapshot, transport: transportOf(snapshot) }), {
        container,
      })
    })
  }
  const dialog = () => document.querySelector<HTMLElement>('[role="dialog"][aria-label="새 Keeper 만들기"]')

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    // The dialog asks the server for the fields it shows; the answer does not matter here.
    vi.spyOn(globalThis, 'fetch').mockImplementation(() => new Promise<Response>(() => {}))
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    vi.restoreAllMocks()
  })

  it('offers an operator a place on the shelf that opens the Keeper create dialog', async () => {
    await mount(emptyWorkspace(), true)
    const slot = within(container.querySelector<HTMLElement>('[data-testid="pb-zone-voices"]')!)
      .getByTestId('pb-keeper-blank')
    expect(slot.textContent).toContain('비어 있음')

    await act(async () => { fireEvent.click(within(slot).getByTestId('pb-keeper-blank-create')) })
    await waitFor(() => expect(dialog()).not.toBeNull())

    // A click on the backdrop closes the dialog, and the place stays until a Keeper exists.
    await act(async () => { fireEvent.click(dialog()!) })
    expect(dialog()).toBeNull()
    expect(container.querySelector('[data-testid="pb-keeper-blank"]')).not.toBeNull()
  })

  it('leaves the rack as it was when Escape closes the dialog', async () => {
    await mount(emptyWorkspace(), true)
    const root = container.querySelector<HTMLElement>('[data-testid="patchbay-rack-root"]')!
    await act(async () => { fireEvent.click(container.querySelector<HTMLElement>('[data-testid="pb-fullscreen-toggle"]')!) })
    expect(root.getAttribute('data-fullscreen')).toBe('true')

    await act(async () => { fireEvent.click(container.querySelector<HTMLElement>('[data-testid="pb-keeper-blank-create"]')!) })
    await waitFor(() => expect(dialog()).not.toBeNull())
    await act(async () => { fireEvent.keyDown(dialog()!.querySelector('input')!, { key: 'Escape' }) })
    expect(dialog()).toBeNull()
    // The rack's own Escape (leave fullscreen) did not run for the dialog's key.
    expect(root.getAttribute('data-fullscreen')).toBe('true')
  })

  it('closes the dialog when the operator can no longer administer the workspace', async () => {
    await mount(emptyWorkspace(), true)
    await act(async () => { fireEvent.click(container.querySelector<HTMLElement>('[data-testid="pb-keeper-blank-create"]')!) })
    await waitFor(() => expect(dialog()).not.toBeNull())
    await mount(emptyWorkspace(), false)
    expect(dialog()).toBeNull()
    expect(container.querySelector('[data-testid="pb-keeper-blank"]')).toBeNull()
  })

  it('offers no place to someone who cannot administer the workspace', async () => {
    await mount(emptyWorkspace(), false)
    expect(container.querySelector('[data-testid="pb-keeper-blank"]')).toBeNull()
  })

  it('offers no place once the workspace declares a Keeper', async () => {
    await mount(emptyWorkspace(['first']), true)
    expect(container.querySelector('[data-testid="pb-keeper-blank"]')).toBeNull()
  })
})
