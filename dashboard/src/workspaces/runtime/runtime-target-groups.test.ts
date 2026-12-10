import { describe, expect, it } from 'vitest'
import { groupRuntimeTargets } from './runtime-target-groups'
import { standingCauseLabel, standingStateLabel } from './standing-view'
import type { RuntimeLaneSnapshot, RuntimeResolution, RuntimeStanding } from './types'

function runtime(id: string, state: RuntimeStanding['state'], cause: RuntimeStanding['cause'] = null): RuntimeResolution {
  return { id, standing: { state, cause, until: null, until_by: null } } as RuntimeResolution
}

function lane(id: string, runtimeIds: readonly string[], declared = true): RuntimeLaneSnapshot {
  return { id, declared, runtime_ids: runtimeIds }
}

const RUNTIMES = [
  runtime('refused', 'blocked_account', 'credential'),
  runtime('resting', 'deferred', 'rate'),
  runtime('fresh', 'unverified'),
  runtime('works', 'verified'),
  runtime('down', 'blocked', 'connection'),
  runtime('also-works', 'verified'),
]

describe('groupRuntimeTargets', () => {
  it('puts verified first and blocked last, keeping the server order inside a group', () => {
    const groups = groupRuntimeTargets(
      ['refused', 'resting', 'fresh', 'works', 'down', 'also-works'],
      { runtimes: RUNTIMES, lanes: [] },
    )
    expect(groups.map((group) => [group.label, group.options.map((option) => option.value)])).toEqual([
      [standingStateLabel('verified'), ['works', 'also-works']],
      [standingStateLabel('unverified'), ['fresh']],
      [standingStateLabel('deferred'), ['resting']],
      [standingStateLabel('blocked'), ['refused', 'down']],
    ])
    expect(groups[3]!.options.map((option) => option.label)).toEqual(['refused · 인증', 'down · 연결'])
  })

  it('puts a declared lane in the group of its best candidate', () => {
    const lanes = [
      lane('mixed', ['refused', 'fresh']),
      lane('held', ['down', 'resting']),
      lane('shut', ['refused', 'down']),
    ]
    const groups = groupRuntimeTargets(['mixed', 'held', 'shut'], { runtimes: RUNTIMES, lanes })
    expect(groups.map((group) => [group.key, group.options.map((option) => option.label)])).toEqual([
      ['unverified', ['mixed (lane)']],
      ['deferred', [`held (lane) · ${standingCauseLabel('rate', 'deferred')}`]],
      ['blocked', ['shut (lane) · 인증']],
    ])
  })

  it('lets a declared lane win over a runtime of the same id, and files a refused account with the blocked', () => {
    const groups = groupRuntimeTargets(
      ['works', 'refused'],
      { runtimes: RUNTIMES, lanes: [lane('works', ['down'])] },
    )
    expect(groups.map((group) => [group.key, group.options.map((option) => option.label)])).toEqual([
      ['blocked', ['works (lane) · 연결', 'refused · 인증']],
    ])
  })

  it('reads an undeclared lane as its runtime and keeps a value the document does not describe', () => {
    const groups = groupRuntimeTargets(
      ['works', 'gone'],
      { runtimes: RUNTIMES, lanes: [lane('works', ['works'], false)] },
    )
    expect(groups.map((group) => [group.key, group.options.map((option) => option.label)])).toEqual([
      ['verified', ['works']],
      ['unknown', ['gone']],
    ])
  })
})
