import { expect, it } from 'vitest'
import { createEmptyPatch, type PatchbayCable, type PatchbayGroup } from '../../patchbay/patchbay-model'
import { connectionSummary, workshopRoutes } from './addon-setup'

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

it('maps the actual output to its assigned team, never borrowing a neighbouring workflow or a receipt', () => {
  const active = { ...createEmptyPatch('editorial'), enabled: true, cables: [
    { ...cable(address + '.out.make', receiver), fromJackProduced: true, lastFiredAt: 42, gate: 'desk' },
    { ...cable(address + '.out.review', receiver), fromJackProduced: false },
    cable('addon:other/workshop.out.order', receiver),
    cable(address + '.out.plan', 'group:vacant.in.dispatch_one'),
    cable(address + '.out.reader', 'keeper:reader.in.inbox'),
  ] }
  const off = { ...createEmptyPatch('muted'), enabled: false, cables: [cable(address + '.out.message', receiver)] }
  const outlets = ['order', 'make', 'review', 'plan', 'message', 'reader'].map(port => ({ port, label: port }))
  const [start, build, review, plan, notify, read] = workshopRoutes(target, outlets,
    { ...base, groups: [staff, { ...staff, id: 'vacant', members: [] }], patches: [active, off] })
  expect(start?.paths).toEqual([])
  expect(build?.paths[0]).toMatchObject({ patchId: 'editorial', issue: null, destination: staff.name, last: 42, conditional: true })
  expect(build?.paths[0]?.members).toEqual(staff.members)
  expect(review?.paths[0]?.issue).toBe('보낼 신호 없음')
  expect(plan?.paths[0]?.issue).toBe('담당자 없음')
  expect(notify?.paths[0]?.issue).toBe('패치 꺼짐')
  expect(read?.paths[0]).toMatchObject({ keeper: 'reader', issue: null })
})

it('counts only the members a connection names', () => {
  const crew = { ...staff, members: ['a', 'b', 'c'].map(name => ({ name, status: 'IDLE' as const })) }
  const active = { ...createEmptyPatch('named'), enabled: true, cables: [
    { ...cable(address + '.out.make', receiver), members: ['a', 'b'] },
    { ...cable(address + '.out.review', receiver), members: ['b'] },
    { ...cable(address + '.out.plan', receiver), members: ['former'] },
  ] }
  const rack = { ...base, groups: [crew], patches: [active] }
  expect(connectionSummary(target, rack).matches[0]?.receivers).toEqual([{ name: 'Editors', workers: 2 }])
  const [make, plan] = workshopRoutes(target, ['make', 'plan'].map(port => ({ port, label: port })), rack)
  expect(make?.paths[0]?.members.map(member => member.name)).toEqual(['a', 'b'])
  expect(plan?.paths[0]?.issue).toBe('담당자 없음')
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
