import type { PatchbayRelayPatch_patch$data } from '../__generated__/PatchbayRelayPatch_patch.graphql'
import {
  renderPatchToml,
  type PatchbayPatch,
  type PatchbaySnapshot,
  type PatchbayUtility,
} from './patchbay-model'

// Relay adds the fragment marker locally. All selected patch fields, even
// nullable ones, belong in a successful response from the server.
export type PatchResponse = Omit<PatchbayRelayPatch_patch$data, ' $fragmentType'>

export function makeUtilities(): readonly PatchbayUtility[] {
  return [
    { id: 'release-gate', kind: 'GATE', gate: 'true', branches: [] },
    { id: 'review-gate', kind: 'GATE', gate: 'group_has_idle:reviewers', branches: [] },
    { id: 'verdict-switch', kind: 'SWITCH', gate: null, branches: ['ok=verdict:approved', 'fix=verdict:rejected'] },
  ]
}

export interface PatchFixtureOptions {
  readonly operatorAuthority?: boolean
}

// The model and the rack exercise the same groups, connections and serialized patch.
export function makePatchFixture(overrides?: PatchFixtureOptions): Pick<PatchbaySnapshot, 'groups' | 'patches'> {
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
    patches: [{ ...patch, toml: renderPatchToml(patch) }],
  }
}
