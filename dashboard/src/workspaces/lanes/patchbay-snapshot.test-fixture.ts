import type { PatchbaySnapshot } from '../../patchbay/patchbay-model'
import { makePatchFixture, type PatchFixtureOptions } from '../../patchbay/patchbay-model.test-fixture'
import { shippedPresetTemplates } from './patchbay-server-presets.test-fixture'

// Only the rack needs the shipped presets and the rest of the workspace.
export function makeFixtureSnapshot(overrides?: PatchFixtureOptions): PatchbaySnapshot {
  return {
    ...makePatchFixture(overrides),
    refusedGroups: [],
    unresolvedKeepers: [],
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
