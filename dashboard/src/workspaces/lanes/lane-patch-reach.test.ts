import { describe, expect, it } from 'vitest'
import { lanesTouchedByPatch, patchTouchesLane, type LaneReach, type PatchReachFields } from './lane-patch-reach'
import type { PatchbayCable } from './patchbay-model'

function cable(fromJack: string, toJack: string): PatchbayCable {
  return { id: `${fromJack}->${toJack}`, fromJack, toJack, wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null, lastDigest: null }
}

function lane(over: Partial<LaneReach>): LaneReach {
  return { laneId: 'lane:x', title: 'x', keeperNames: [], groups: [], addonModules: [], ...over }
}

describe('patchTouchesLane: a patch touches a lane only through an exact module of that lane', () => {
  it('matches a Keeper, a group and an Add-on module by the whole name', () => {
    const patch: PatchReachFields = {
      cables: [
        cable('domain:tasks.out.task_submitted', 'keeper:qa.in.inbox'),
        cable('group:builders.out.task_submitted', 'group:reviewers.in.dispatch_one'),
        cable('addon:run1/wkbl.out.summary', 'utility:hold.in.trigger'),
      ],
    }
    expect(patchTouchesLane(patch, lane({ keeperNames: ['qa'] }))).toBe(true)
    expect(patchTouchesLane(patch, lane({ groups: ['reviewers'] }))).toBe(true)
    expect(patchTouchesLane(patch, lane({ groups: ['builders'] }))).toBe(true)
    expect(patchTouchesLane(patch, lane({ addonModules: [{ runId: 'run1', installationId: 'wkbl' }] }))).toBe(true)

    // A name that contains, or is contained in, another name is another module.
    expect(patchTouchesLane(patch, lane({ keeperNames: ['qa-1', 'q'] }))).toBe(false)
    expect(patchTouchesLane(patch, lane({ groups: ['builders-2', 'review'] }))).toBe(false)
    // An Add-on module is its run and its installation together.
    expect(patchTouchesLane(patch, lane({ addonModules: [{ runId: 'run1', installationId: 'other' }] }))).toBe(false)
    expect(patchTouchesLane(patch, lane({ addonModules: [{ runId: 'run10', installationId: 'wkbl' }] }))).toBe(false)
    // The kind is part of the address: a Keeper named like a group is not that group.
    expect(patchTouchesLane(patch, lane({
      keeperNames: ['builders'],
      addonModules: [{ runId: 'wkbl', installationId: 'run1' }],
    }))).toBe(false)
  })

  it('counts mounted modules, and never domain, tool or utility modules', () => {
    expect(patchTouchesLane({ cables: [], mounted: ['keeper:scout'] }, lane({ keeperNames: ['scout'] }))).toBe(true)
    expect(patchTouchesLane(
      { cables: [], mounted: ['addon:ops/radar-feed'] },
      lane({ addonModules: [{ runId: 'ops', installationId: 'radar-feed' }] }),
    )).toBe(true)
    const signalsOnly: PatchReachFields = {
      cables: [
        cable('domain:tasks.out.task_submitted', 'utility:gate.in.trigger'),
        cable('tool:masc_transition.out.failed', 'utility:gate.in.trigger'),
      ],
      mounted: ['domain:board', 'tool:masc_transition'],
    }
    expect(patchTouchesLane(signalsOnly, lane({ keeperNames: ['masc_transition'], groups: ['tasks', 'board'] }))).toBe(false)
  })

  it('names nothing through a jack the patchbay parser refuses', () => {
    // No `.in.<port>` marker: the server refuses such a cable, so it names no module.
    const malformed: PatchReachFields = { cables: [cable('domain:tasks.out.task_submitted', 'keeper:qa')] }
    expect(patchTouchesLane(malformed, lane({ keeperNames: ['qa'] }))).toBe(false)
  })

  it('lists the lanes a patch touches in the order the list draws them', () => {
    const patch: PatchReachFields = { cables: [cable('group:builders.out.all', 'keeper:qa.in.inbox')] }
    const lanes = [
      lane({ laneId: 'lane:keeper:qa', keeperNames: ['qa'] }),
      lane({ laneId: 'lane:keeper:other', keeperNames: ['other'] }),
      lane({ laneId: 'lane:run:r', groups: ['builders'] }),
    ]
    expect(lanesTouchedByPatch(patch, lanes).map((l) => l.laneId)).toEqual(['lane:keeper:qa', 'lane:run:r'])
  })
})
