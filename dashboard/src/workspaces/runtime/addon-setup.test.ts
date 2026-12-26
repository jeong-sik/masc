import { expect, it } from 'vitest'
import { createEmptyPatch, type PatchbayCable, type PatchbayGroup } from '../../patchbay/patchbay-model'
import { connectionSummary } from './addon-setup'

const target = { installationId: 'workshop', runId: 'primary' }
const address = 'addon:primary/workshop'
const staff: PatchbayGroup = {
  id: 'editors', name: 'Editors', description: '', instructions: '', goals: [], requiredIdentities: [],
  members: [{ name: 'keeper-a', status: 'BUSY' }, { name: 'keeper-b', status: 'STOPPED' }],
  outJacks: [], checks: [], checkRuns: null,
}
const cable = (fromJack: string, toJack: string): PatchbayCable => ({
  id: fromJack, fromJack, toJack, wake: 'NOW', whenFilter: '', excludeActor: false, gate: null,
})
const receiver = 'group:editors.in.dispatch_one'
const base = { groups: [staff], refusedGroups: [], refusedPatches: [] }

it('attributes connections by installation and run, without counting downstream groups or duplicate receivers', () => {
  const wrong = { ...createEmptyPatch('unrelated'), cables: [
    cable('addon:other/workshop.out.ready', receiver), cable('addon:primary/workshop-two.out.ready', receiver),
    cable('group:editors.out.done', 'addon:primary/other.in.refresh'),
  ] }
  const wired = { ...createEmptyPatch('wired', 'Workflow'), enabled: true, cables: [
    cable(address + '.out.ready', receiver), { ...cable(address + '.out.repair', receiver), fromJackProduced: false },
    cable('group:editors.out.review', 'group:downstream.in.dispatch_one'),
    cable('group:editors.out.done', address + '.in.act:send'),
  ] }
  const summary = connectionSummary(target, { ...base, patches: [wrong, wired] })
  expect(summary).toEqual({ incomplete: false, matches: [{
    id: 'wired', name: 'Workflow', enabled: true, operatorOnly: true,
    incoming: 1, outgoing: 2, receivers: [{ name: 'Editors', workers: 1 }], silent: 1,
  }] })
})

it('keeps a disabled connection distinct from missing group data and a stopped group', () => {
  const patch = { ...createEmptyPatch('off'), enabled: false, cables: [
    cable(address + '.out.ready', receiver), cable(address + '.out.change', 'group:absent.in.dispatch_one'),
  ] }
  const result = connectionSummary(target, { ...base, groups: [{ ...staff, members: staff.members.slice(1) }],
    refusedGroups: [{ idOrFile: 'absent', reason: 'unreadable', detail: null }], patches: [patch] })
  expect(result.incomplete).toBe(true)
  expect(result.matches[0]).toMatchObject({
    enabled: false, receivers: [{ name: 'Editors', workers: 0 }, { name: 'absent', workers: null }],
  })
  expect(connectionSummary(target, { ...base, patches: [] })).toEqual({ matches: [], incomplete: false })
})
