import { describe, expect, it } from 'vitest'
import {
  cableReceiverOf,
  cablesReachingLane,
  lanesTouchedByPatch,
  patchTouchesLane,
  patchWiringOf,
  type CableEnd,
  type LaneReach,
  type PatchReachFields,
  type ReachCable,
} from './lane-patch-reach'
import type { PatchbayCable } from './patchbay-model'

function cable(fromJack: string, toJack: string): PatchbayCable {
  return { id: `${fromJack}->${toJack}`, fromJack, toJack, wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null, lastDigest: null }
}

function lane(over: Partial<LaneReach>): LaneReach {
  return { laneId: 'lane:x', title: 'x', keeperNames: [], groups: [], goalIds: [], addonModules: [], ...over }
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

describe('cablesReachingLane: a cable reaches a lane by its two ends', () => {
  const patches = [
    {
      id: 'cycle',
      cables: [
        cable('domain:tasks.out.task_created', 'group:makers.in.dispatch_one'),
        cable('group:makers.out.task_submitted', 'group:reviewers.in.dispatch_one'),
        cable('group:makers.out.verdict_rejected', 'group:makers.in.route_owner'),
        cable('group:makers.out.verdict_approved', 'keeper:growth.in.inbox'),
        cable('tool:masc_goal_measure.out.succeeded', 'utility:gate.in.trigger'),
      ],
    },
  ]

  it('says which way each cable runs and names the far end only when it is a Keeper or a group', () => {
    const rows = cablesReachingLane(patches, lane({ groups: ['makers'] }))
    expect(rows.map((row) => [row.cable.toJack, row.direction, row.peer])).toEqual([
      ['group:makers.in.dispatch_one', 'in', null],
      ['group:reviewers.in.dispatch_one', 'out', { kind: 'group', id: 'reviewers' }],
      ['group:makers.in.route_owner', 'within', null],
      ['keeper:growth.in.inbox', 'out', { kind: 'keeper', name: 'growth' }],
    ])
    expect(rows.every((row) => row.patch === patches[0])).toBe(true)

    const reviewers = cablesReachingLane(patches, lane({ groups: ['reviewers'] }))
    expect(reviewers.map((row) => [row.direction, row.peer])).toEqual([['in', { kind: 'group', id: 'makers' }]])
  })

  it('names whom of the lane a cable ends at, and tells a Keeper named itself from one named through its group', () => {
    const rows = cablesReachingLane(patches, lane({ groups: ['makers'] }))
    expect(rows.map((row) => row.receiver)).toEqual([
      { kind: 'group', id: 'makers' },
      null,
      { kind: 'group', id: 'makers' },
      null,
    ])
    const maker = { name: 'maker-1', group: 'makers' }
    expect(rows.map((row) => cableReceiverOf(row, maker))).toEqual(['group', null, 'group', null])
    // A Keeper that only shares the group's name is not in it.
    expect(rows.map((row) => cableReceiverOf(row, { name: 'makers', group: null }))).toEqual([null, null, null, null])

    const growth = cablesReachingLane(patches, lane({ keeperNames: ['growth'] }))
    expect(growth.map((row) => row.receiver)).toEqual([{ kind: 'keeper', name: 'growth' }])
    expect(cableReceiverOf(growth[0]!, { name: 'growth', group: null })).toBe('keeper')
    expect(cableReceiverOf(growth[0]!, { name: 'other', group: 'growth' })).toBeNull()
  })

  it('draws a cable to or from an Add-on module of the lane, with no Keeper or group at that end', () => {
    const addonPatches = [
      {
        id: 'publish',
        cables: [
          cable('keeper:writer.out.turn_closed', 'addon:run1/wkbl.in.refresh'),
          cable('addon:run1/wkbl.out.summary', 'keeper:writer.in.inbox'),
          cable('addon:run1/wkbl.out.summary', 'addon:run1/wkbl.in.act:publish_card'),
        ],
      },
    ]
    const addonLane = lane({ addonModules: [{ runId: 'run1', installationId: 'wkbl' }] })
    expect(cablesReachingLane(addonPatches, addonLane).map((row) => [row.direction, row.peer, row.receiver])).toEqual([
      ['in', { kind: 'keeper', name: 'writer' }, null],
      ['out', { kind: 'keeper', name: 'writer' }, null],
      ['within', null, null],
    ])
    // Another installation of the same run is another module.
    expect(cablesReachingLane(addonPatches, lane({ addonModules: [{ runId: 'run1', installationId: 'other' }] }))).toEqual([])
  })

  it('leaves out a cable whose two ends are outside the lane, and a jack the parser refuses', () => {
    expect(cablesReachingLane(patches, lane({ keeperNames: ['gate', 'masc_goal_measure', 'makers'] }))).toEqual([])
    const malformed = [{ id: 'bad', cables: [cable('domain:tasks.out.task_submitted', 'keeper:qa')] }]
    expect(cablesReachingLane(malformed, lane({ keeperNames: ['qa'] }))).toEqual([])
  })
})

describe('patchWiringOf: what the patches that are switched on wire', () => {
  const cycle = {
    enabled: true,
    cables: [
      cable('goal:g-1.out.executing', 'group:leads.in.dispatch_one'),
      cable('goal:g-1.out.completed', 'keeper:closer.in.inbox'),
      cable('domain:tasks.out.task_created', 'group:makers.in.dispatch_one'),
      cable('keeper:maker-1.out.task_submitted', 'group:reviewers.in.dispatch_one'),
      cable('domain:goals.out.executing', 'keeper:watcher.in.inbox'),
    ],
  }

  it('collects the Keepers and groups at either end of a cable', () => {
    const wiring = patchWiringOf([cycle])
    // A source the parsers do not read names no one, but the Keeper or group it wakes is still wired.
    expect([...wiring.keepers].sort()).toEqual(['closer', 'maker-1', 'watcher'])
    expect([...wiring.groups].sort()).toEqual(['leads', 'makers', 'reviewers'])
  })

  it('wires nothing through a patch that is switched off or a jack the parser refuses', () => {
    const off = patchWiringOf([{ ...cycle, enabled: false }])
    expect([off.keepers.size, off.groups.size]).toEqual([0, 0])
    const malformed = patchWiringOf([{ enabled: true, cables: [cable('domain:tasks.out.nope', 'keeper:qa')] }])
    expect([malformed.keepers.size, malformed.groups.size]).toEqual([0, 0])
  })
})

describe('a Goal at a cable end: the server names it, the patchbay parsers do not', () => {
  const fromGoal: ReachCable = {
    ...cable('goal:g-1.out.completed', 'keeper:qa.in.inbox'),
    ends: { source: { kind: 'goal', goalId: 'g-1' }, sink: { kind: 'keeper', name: 'qa' } },
  }
  const reach = (cables: readonly ReachCable[], over: Partial<LaneReach>) =>
    cablesReachingLane([{ cables }], lane(over)).map((row) => [row.direction, row.peer, row.receiver])

  it('reaches the lane that holds the Goal as a cable that leaves it, and names the Goal as the far end of the lane it wakes', () => {
    expect(reach([fromGoal], { goalIds: ['g-1'] })).toEqual([['out', { kind: 'keeper', name: 'qa' }, null]])
    expect(reach([fromGoal], { keeperNames: ['qa'] })).toEqual([
      ['in', { kind: 'goal', goalId: 'g-1' }, { kind: 'keeper', name: 'qa' }],
    ])
    // One lane that holds the Goal and the Keeper: the cable stays within it and has no far end.
    expect(reach([fromGoal], { goalIds: ['g-1'], keeperNames: ['qa'] })).toEqual([['within', null, { kind: 'keeper', name: 'qa' }]])
    // Another Goal, and a Keeper or group named like the Goal, are other modules.
    expect(reach([fromGoal], { goalIds: ['g-10', 'g'] })).toEqual([])
    expect(reach([fromGoal], { keeperNames: ['g-1'], groups: ['g-1'] })).toEqual([])
    expect(patchTouchesLane({ cables: [fromGoal] }, lane({ goalIds: ['g-1'] }))).toBe(true)
    expect(patchWiringOf([{ enabled: true, cables: [fromGoal] }])).toEqual({ keepers: new Set(['qa']), groups: new Set() })
  })

  it('leaves a cable the rack handed over to the patchbay parsers, which read no Goal', () => {
    const handedOver = cable('goal:g-1.out.completed', 'keeper:qa.in.inbox')
    expect(reach([handedOver], { goalIds: ['g-1'] })).toEqual([])
    // By its sink it still reaches the lane of the Keeper, with no far end to name.
    expect(reach([handedOver], { keeperNames: ['qa'] })).toEqual([['in', null, { kind: 'keeper', name: 'qa' }]])
  })

  // What the list decodes for every Goal at once (`domain:goals`); `lanes-patch-links.test.ts` holds the decode.
  it('holds an end outside every lane in no lane, whatever Goals the lane has', () => {
    const fromEveryGoal: ReachCable = {
      ...cable('domain:goals.out.all', 'keeper:qa.in.inbox'),
      ends: { source: { kind: 'outside' }, sink: { kind: 'keeper', name: 'qa' } },
    }
    expect(reach([fromEveryGoal], { goalIds: ['g-1'] })).toEqual([])
    expect(reach([fromEveryGoal], { keeperNames: ['qa'] })).toEqual([['in', null, { kind: 'keeper', name: 'qa' }]])
  })
})

describe('a cable that carries one Goal\'s signals leaves the lane of that Goal', () => {
  // As the list reads it: the Task store rings the cable, the filter lets only Tasks of g-1 through.
  const submitted = (whenFilter: string): ReachCable => ({
    ...cable('domain:tasks.out.task_submitted', 'keeper:lead.in.inbox'),
    whenFilter,
    ends: { source: { kind: 'outside' }, sink: { kind: 'keeper', name: 'lead' } },
  })
  const reach = (cables: readonly ReachCable[], over: Partial<LaneReach>) =>
    cablesReachingLane([{ cables }], lane(over)).map((row) => [row.direction, row.peer, row.receiver])
  const lead = { kind: 'keeper', name: 'lead' }
  const g1 = { kind: 'goal', goalId: 'g-1' }

  it('goes out of the lane that holds the Goal, and names the Goal as the far end of the lane it ends in', () => {
    expect(reach([submitted('goal:g-1')], { goalIds: ['g-1'] })).toEqual([['out', lead, null]])
    expect(reach([submitted('goal:g-1')], { keeperNames: ['lead'] })).toEqual([['in', g1, lead]])
    // Among several Goals of one lane, the one the filter names is enough.
    expect(reach([submitted('goal:g-1')], { goalIds: ['g-0', 'g-1', 'g-2'] })).toEqual([['out', lead, null]])
    // Another Goal, and a Keeper or group named like the Goal, are other modules.
    expect(reach([submitted('goal:g-1')], { goalIds: ['g-10', 'g'] })).toEqual([])
    expect(reach([submitted('goal:g-1')], { keeperNames: ['g-1'], groups: ['g-1'] })).toEqual([])
  })

  it('reaches no Goal lane through a filter that names no one Goal', () => {
    for (const whenFilter of ['any', '', 'goal:', 'has_ref:goal', 'verdict:approved', 'tool:goal:g-1', 'g-1', 'priority>3']) {
      expect(reach([submitted(whenFilter)], { goalIds: ['g-1'] })).toEqual([])
      expect(reach([submitted(whenFilter)], { keeperNames: ['lead'] })).toEqual([['in', null, lead]])
      expect(patchTouchesLane({ cables: [submitted(whenFilter)] }, lane({ goalIds: ['g-1'] }))).toBe(false)
    }
  })

  it('lets the two ends decide a cable that ends in the lane, whichever Goal it carries', () => {
    const fromMaker: ReachCable = {
      ...cable('keeper:maker.out.task_submitted', 'keeper:lead.in.inbox'),
      whenFilter: 'goal:g-1',
      ends: { source: { kind: 'keeper', name: 'maker' }, sink: { kind: 'keeper', name: 'lead' } },
    }
    const maker = { kind: 'keeper', name: 'maker' }
    // The lane of the Goal that also holds the receiver: the cable still comes in from the Keeper of another lane.
    expect(reach([fromMaker], { goalIds: ['g-1'], keeperNames: ['lead'] })).toEqual([['in', maker, lead]])
    expect(reach([fromMaker], { keeperNames: ['lead'] })).toEqual([['in', maker, lead]])
    expect(reach([fromMaker], { keeperNames: ['maker'] })).toEqual([['out', lead, null]])
    // The lane of the Goal alone, and the one that also holds the source Keeper, list the cable once as leaving.
    expect(reach([fromMaker], { goalIds: ['g-1'] })).toEqual([['out', lead, null]])
    expect(reach([fromMaker], { goalIds: ['g-1'], keeperNames: ['maker'] })).toEqual([['out', lead, null]])
    expect(reach([fromMaker], { goalIds: ['g-1'], keeperNames: ['maker', 'lead'] })).toEqual([['within', null, lead]])
    // From the Task store into the lane that holds both the Goal and the receiver: a Goal of the lane is no far end.
    expect(reach([submitted('goal:g-1')], { goalIds: ['g-1'], keeperNames: ['lead'] })).toEqual([['in', null, lead]])
  })

  it('names the Goal as the far end only when the source is no Keeper, group or Goal', () => {
    const from = (source: CableEnd, fromJack: string): ReachCable => ({
      ...cable(fromJack, 'keeper:lead.in.inbox'),
      whenFilter: 'goal:g-1',
      ends: { source, sink: { kind: 'keeper', name: 'lead' } },
    })
    const addon: CableEnd = { kind: 'addon', runId: 'run1', installationId: 'wkbl' }
    const group: CableEnd = { kind: 'group', id: 'makers' }
    expect(reach([from(addon, 'addon:run1/wkbl.out.action_completed:publish')], { keeperNames: ['lead'] })).toEqual([['in', g1, lead]])
    expect(reach([from(group, 'group:makers.out.task_submitted')], { keeperNames: ['lead'] })).toEqual([['in', group, lead]])
    expect(reach([from(group, 'group:makers.out.task_submitted')], { goalIds: ['g-1'] })).toEqual([['out', lead, null]])
  })

  it('reads no carried Goal off a cable plugged into a Goal\'s own jack, which rings for that Goal alone', () => {
    const fromOtherGoal: ReachCable = {
      ...cable('goal:g-2.out.completed', 'keeper:lead.in.inbox'),
      whenFilter: 'goal:g-1',
      ends: { source: { kind: 'goal', goalId: 'g-2' }, sink: { kind: 'keeper', name: 'lead' } },
    }
    // No signal of g-2 points at g-1, so the cable carries nothing of g-1 and stays off its card.
    expect(reach([fromOtherGoal], { goalIds: ['g-1'] })).toEqual([])
    expect(patchTouchesLane({ cables: [fromOtherGoal] }, lane({ goalIds: ['g-1'] }))).toBe(false)
    expect(reach([fromOtherGoal], { goalIds: ['g-2'] })).toEqual([['out', lead, null]])
    expect(reach([fromOtherGoal], { keeperNames: ['lead'] })).toEqual([['in', { kind: 'goal', goalId: 'g-2' }, lead]])
  })

  it('reads the filter of a cable the rack handed over, whose jacks name no Goal', () => {
    const handedOver = { ...cable('domain:tasks.out.task_submitted', 'keeper:lead.in.inbox'), whenFilter: 'goal:g-1' }
    expect(reach([handedOver], { goalIds: ['g-1'] })).toEqual([['out', lead, null]])
    expect(reach([handedOver], { keeperNames: ['lead'] })).toEqual([['in', g1, lead]])
  })

  it('makes the patch touch the lane of the Goal, and wires no one new', () => {
    const patch = { cables: [submitted('goal:g-1')] }
    expect(patchTouchesLane(patch, lane({ goalIds: ['g-1'] }))).toBe(true)
    expect(patchTouchesLane(patch, lane({ goalIds: ['g-2'] }))).toBe(false)
    const lanes = [lane({ laneId: 'lane:goal:g-1', goalIds: ['g-1'] }), lane({ laneId: 'lane:goal:g-2', goalIds: ['g-2'] }), lane({ laneId: 'lane:keeper:lead', keeperNames: ['lead'] })]
    expect(lanesTouchedByPatch(patch, lanes).map((l) => l.laneId)).toEqual(['lane:goal:g-1', 'lane:keeper:lead'])
    expect(patchWiringOf([{ enabled: true, ...patch }])).toEqual({ keepers: new Set(['lead']), groups: new Set() })
  })
})
