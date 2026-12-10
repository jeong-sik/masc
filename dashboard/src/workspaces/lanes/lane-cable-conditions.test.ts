import { describe, expect, it } from 'vitest'
import { laneCableConditions } from './lane-cable-conditions'
import type { CableEnd } from './lane-patch-reach'
import { humanFilterLabel, humanGateLabel } from './patchbay-model'

type Cable = Parameters<typeof laneCableConditions>[0]

const OPEN: Cable = {
  fromJack: 'domain:tasks.out.task_submitted',
  toJack: 'keeper:maker.in.inbox',
  whenFilter: 'any',
  excludeActor: false,
  gate: null,
}
const noTitle = () => null
const labels = (cable: Cable, goalTitleOf: (goalId: string) => string | null = noTitle) =>
  laneCableConditions(cable, goalTitleOf).map((condition) => condition.label)

describe('what narrows a cable, as a lane card writes it', () => {
  it('says nothing of a cable that fires for every event of its jack', () => {
    expect(laneCableConditions(OPEN, noTitle)).toEqual([])
    // An empty filter and a gate that always passes narrow nothing either.
    expect(laneCableConditions({ ...OPEN, whenFilter: '', gate: 'true' }, noTitle)).toEqual([])
  })

  it('names the Goal of a Goal filter by its title, or by its id when the list holds no such Goal', () => {
    const cable = { ...OPEN, whenFilter: 'goal:g-1' }
    expect(labels(cable, (goalId) => (goalId === 'g-1' ? '출시 준비' : null))).toEqual(['목표 「출시 준비」 신호만'])
    expect(labels(cable)).toEqual(['목표 「g-1」 신호만'])
    expect(labels({ ...OPEN, whenFilter: 'tool:masc_transition' })).toEqual(['도구 masc_transition 신호만'])
  })

  it('words every other filter and every gate as the rack describes that expression', () => {
    for (const filter of ['has_ref:task', 'has_ref:goal', 'verdict:approved', 'verdict:rejected', 'has_ref:board_post']) {
      expect([filter, labels({ ...OPEN, whenFilter: filter })]).toEqual([filter, [humanFilterLabel(filter)]])
    }
    // A form neither parser knows still narrows the cable: it is printed as the patch wrote it.
    expect(labels({ ...OPEN, whenFilter: 'priority>3' })).toEqual(['priority>3'])
    for (const gate of ['false', 'approval_clear', 'not(approval_clear)', 'group_has_idle:makers', 'all(approval_clear,group_has_idle:makers)']) {
      expect([gate, labels({ ...OPEN, gate })]).toEqual([gate, [`통과 조건: ${humanGateLabel(gate)}`]])
    }
  })

  it('writes each condition with the setting a patch file holds, in the order the file writes them', () => {
    expect(laneCableConditions({ ...OPEN, whenFilter: ' has_ref:goal ', excludeActor: true, gate: ' not(approval_clear) ' }, noTitle)).toEqual([
      { kind: 'signals', label: humanFilterLabel('has_ref:goal'), setting: 'when = has_ref:goal' },
      { kind: 'actor', label: '작성자 본인 제외', setting: 'exclude_actor = true' },
      { kind: 'gate', label: `통과 조건: ${humanGateLabel('not(approval_clear)')}`, setting: 'gate = not(approval_clear)' },
    ])
  })

  it('writes the left-out author only where the server leaves one out: at a Keeper and at a group', () => {
    const setting = { ...OPEN, excludeActor: true }
    const source: CableEnd = { kind: 'group', id: 'makers' }
    const kindsAt = (sink: CableEnd) => laneCableConditions({ ...setting, ends: { source, sink } }, noTitle).map((condition) => condition.kind)
    expect(kindsAt({ kind: 'keeper', name: 'maker' })).toEqual(['actor'])
    expect(kindsAt({ kind: 'group', id: 'reviewers' })).toEqual(['actor'])
    expect(kindsAt({ kind: 'addon', runId: 'run1', installationId: 'wkbl' })).toEqual([])
    expect(kindsAt({ kind: 'goal', goalId: 'g-1' })).toEqual([])
    expect(kindsAt({ kind: 'outside' })).toEqual([])
    // A cable the rack handed over carries no answer about its ends: its sink is read from the jack.
    expect(labels({ ...setting, toJack: 'group:reviewers.in.dispatch_one' })).toEqual(['작성자 본인 제외'])
    expect(labels({ ...setting, toJack: 'addon:run1/wkbl.in.refresh' })).toEqual([])
    // A jack no parser reads names no one, so nobody is said to be left out.
    expect(labels({ ...setting, toJack: 'somewhere' })).toEqual([])
  })
})
