// A workspace with two groups, one saved patch, a tool and an Add-on.
import {
  renderPatchToml,
  type PatchbayPatch,
  type PatchbaySnapshot,
  type PatchbayUtility,
} from '../../patchbay/patchbay-model'
import { shippedPresetTemplates } from './patchbay-server-presets.test-fixture'

export function makeUtilities(): readonly PatchbayUtility[] {
  return [
    { id: 'release-gate', kind: 'GATE', gate: 'true', branches: [] },
    { id: 'review-gate', kind: 'GATE', gate: 'group_has_idle:reviewers', branches: [] },
    { id: 'verdict-switch', kind: 'SWITCH', gate: null, branches: ['ok=verdict:approved', 'fix=verdict:rejected'] },
  ]
}

export function makeFixtureSnapshot(overrides?: { readonly operatorAuthority?: boolean }): PatchbaySnapshot {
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
