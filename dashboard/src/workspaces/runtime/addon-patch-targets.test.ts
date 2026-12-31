import { createHash } from 'node:crypto'
import { cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, sessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import { ok } from '../../lib/result'
import { makeSignedInSession } from '../../test-support/auth-session'
import { forgetUnsavedPatch, keepUnsavedPatch } from '../../patchbay/patchbay-drafts'
import {
  createEmptyPatch, newCable, renderPatchToml, type PatchbayPatch, type PatchbaySnapshot,
} from '../../patchbay/patchbay-model'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import { modulesOf, rackOf } from './addon-rack'
import { AddonPatchTargets } from './addon-patch-targets'
import * as addonReader from './lane-addons-relay'
import type { LaneAddonsPayload } from './types'

const installed: LaneAddonsPayload = {
  rows: [], coverage: [],
  configuration: { directory: 'addons', complete: true, issues: [], declarations: [{
    id: 'atlas', run_id: 'desk', source_path: 'atlas.toml', enabled: true, title: '자료실', ui_category: null,
    application: { kind: 'applied', instance_id: 'worker' }, instance_id: 'worker', source_revision: 'r1', desired_revision: 'd',
  }] },
  instances: [{
    instance_id: 'worker', incarnation: 'one', revision: 'v1', run_id: 'desk', addon_id: 'paper', title: '자료실',
    runtime_presence: 'live', stopping: false, phase: { kind: 'attached' }, action_schema: null,
    observation_seq: 0, rows_count: 0, binding: { sources: [] }, visibility: { kind: 'operator' },
    package: { outputs: { draft: {}, filed: {}, quiet: {} }, exact_outputs: { judgment: {} },
      exported_tools: [], contributions: ['observe'], refresh_policy: 'every_hint', model_access: 'disabled' },
  }],
}
const module = modulesOf(rackOf(installed, []))[0]!
const draft = 'addon:desk/atlas.out.draft'
const filed = 'addon:desk/atlas.out.filed'
const team = 'group:review.in.dispatch_one'
const solo = 'keeper:lee.in.inbox'
const primary = { ...newCable([], draft, team), id: 'check', wake: 'AT_TICK' as const, excludeActor: false,
  whenFilter: 'has_ref:addon_output', gate: 'true' }
const other = { ...newCable([], 'addon:other/atlas.out.draft', solo), id: 'another' }
function doc(patch: PatchbayPatch) {
  const toml = renderPatchToml(patch)
  return { ...patch, toml, revision: createHash('sha256').update(toml).digest('hex') }
}
const patch = doc({
  ...createEmptyPatch('inbox', '검토 흐름'), enabled: true, operatorAuthority: true,
  access: { editable: true, deletable: true, owner: null },
  mounted: ['group:review'], description: '함께 검토', cables: [primary, other],
  walks: [{ id: 'read', keeper: 'lee', tools: [], memory: 'none', review: null, sites: [], runtime: null, instructions: '검토' }],
})
const snapshot: PatchbaySnapshot = {
  groups: [{ id: 'review', name: '검토팀', description: '', instructions: '', goals: [], requiredIdentities: [],
    members: [{ name: 'kim', status: 'IDLE' }], outJacks: [], checks: [], checkRuns: null }],
  walkVocabulary: { tools: [], siteTools: [], memories: [], hostKeepers: ['lee', 'kim'] },
  configuredKeeperNames: ['lee', 'kim'], patches: [patch, doc({ ...patch, id: 'away', name: '다른 설치', cables: [other] })],
  availableAddons: [{
    installationId: 'atlas', runId: 'desk', enabled: true, outputs: ['draft', 'filed', 'quiet', 'judgment'],
    actions: [], outPorts: [], inPorts: [],
    outJacks: [
      { jack: draft, produced: true }, { jack: filed, produced: true }, { jack: 'addon:desk/atlas.out.quiet', produced: false },
      { jack: 'addon:desk/atlas.out.judgment', produced: true }, { jack: other.fromJack, produced: true },
    ],
  }],
  refusedGroups: [], unresolvedKeepers: [], refusedPatches: [], shutGuestPaths: [], templates: [], refusedTemplates: [], availableTools: [],
  outJacks: [], goalThroughput: { linkedGoalIds: [] }, passageReadError: null, passageUnreadQueues: [],
  passageOldestAt: null, passageUnreadableLines: null,
}

function setup(initial = snapshot) {
  const readAddons = vi.spyOn(addonReader, 'fetchLaneAddonsRelay').mockResolvedValue(ok(installed))
  const loadSnapshot = vi.fn<PatchbayTransport['loadSnapshot']>().mockResolvedValue(ok(initial))
  const viewDraft = vi.fn<NonNullable<PatchbayTransport['viewDraft']>>()
  const savePatch = vi.fn<PatchbayTransport['savePatch']>()
  const transport = { loadSnapshot, viewDraft, savePatch }
  const screen = render(html`<${AddonPatchTargets} module=${module} transport=${transport} />`)
  const open = async () => {
    fireEvent.click(screen.getByRole('button', { name: /담당자 연결/ }))
    await screen.findByLabelText('추가할 신호')
  }
  const choose = (name: string, value: string) => fireEvent.change(screen.getByLabelText(name), { target: { value } })
  const save = () => fireEvent.click(screen.getByRole('button', { name: '연결 저장' }))
  function accept(candidate: PatchbayPatch) {
    const projected = doc(candidate)
    viewDraft.mockResolvedValue(ok({ kind: 'viewed', patch: projected }))
    savePatch.mockImplementation(async () => {
      loadSnapshot.mockResolvedValue(ok({ ...initial, patches: [projected] }))
      return ok({ kind: 'saved', patch: projected })
    })
  }
  return { loadSnapshot, savePatch, viewDraft, readAddons, screen, open, choose, save, accept }
}

beforeEach(() => { authSession.value = makeSignedInSession() })
afterEach(() => {
  cleanup()
  forgetUnsavedPatch()
  resetAuthStateForTests()
  vi.restoreAllMocks()
})

const reassigned = doc({ ...patch, cables: [{ ...primary, toJack: solo }, other] })

it('leaves a read-only route intact and lets the reader switch to an editable patch', async () => {
  const foreign = doc({
    ...patch, id: 'other', operatorAuthority: false, walks: [],
    access: { editable: false, deletable: true, owner: { id: 'another', mine: false } },
  })
  const editable = doc({ ...patch, enabled: false })
  const changed = doc({ ...reassigned, enabled: false })
  const t = setup({ ...snapshot, patches: [foreign, editable] })
  await t.open()
  const picker = t.screen.getByLabelText('편집할 Patch')
  expect(picker).toHaveProperty('value', foreign.id)
  expect(picker).toHaveProperty('disabled', false)
  expect(document.getElementById(picker.getAttribute('aria-describedby')!)).toBe(t.screen.getByRole('note'))
  expect(t.screen.getByLabelText('draft 담당자').closest('fieldset')).toHaveProperty('disabled', true)
  t.choose('draft 담당자', solo)
  t.save()
  expect(t.viewDraft).not.toHaveBeenCalled()
  expect(t.savePatch).not.toHaveBeenCalled()

  t.choose('편집할 Patch', editable.id)
  expect(picker.hasAttribute('aria-describedby')).toBe(false)
  expect(t.screen.queryByRole('note')).toBeNull()
  expect(t.screen.getByLabelText('draft 담당자').closest('fieldset')).toHaveProperty('disabled', false)
  t.choose('draft 담당자', solo)
  t.accept(changed)
  t.save()
  await t.screen.findByRole('status')
  expect(t.savePatch).toHaveBeenCalledWith(editable.id, changed.toml, false, editable.revision)
})

it('retargets one event and adds a team on another, preserving the conditions, walks and unrelated cables', async () => {
  const t = setup()
  expect(t.loadSnapshot).not.toHaveBeenCalled()
  await t.open()
  const choices = t.screen.getByLabelText('추가할 신호')
  expect(choices.textContent).toContain('filed')
  expect(choices.textContent).not.toMatch(/quiet|judgment|other/)
  expect(t.screen.getByLabelText('편집할 Patch').textContent).not.toContain('다른 설치')
  expect(t.screen.queryByText(/알림 전담자/)).toBeNull()
  t.choose('draft 담당자', solo)
  expect(t.screen.getByText(/알림 전담자/)).toBeTruthy()
  t.choose('추가할 신호', filed)
  t.choose('추가할 담당자', team)
  const candidate = doc({ ...reassigned, cables: [...reassigned.cables, newCable(reassigned.cables, filed, team)] })
  t.accept(candidate)
  t.save()
  const receipt = await t.screen.findByRole('status')
  expect(receipt.textContent).toMatch(/담당자 승인.*알림 권한.*별도로/)
  expect(t.screen.queryByText(/알림 전담자/)).toBeNull()
  expect(t.viewDraft).toHaveBeenCalledWith('inbox', candidate.toml, expect.anything())
  expect(t.savePatch).toHaveBeenCalledWith('inbox', candidate.toml, false, patch.revision)
  expect(t.loadSnapshot).toHaveBeenCalledTimes(3)
  expect(t.screen.getByLabelText('filed 담당자')).toHaveProperty('value', team)
})

it('keeps the connector review and outside-text rules when changing an Add-on recipient', async () => {
  const inbound = { ...newCable([], 'keeper:lee.out.connector_message', 'keeper:lee.in.connector_turn'), id: 'in' }
  const reply = { ...newCable([], 'keeper:lee.out.connector_answer', 'keeper:lee.in.connector_reply'), id: 'reply', review: 'read' }
  const original = doc({
    ...patch, cables: [primary, inbound, reply],
    outsideText: [{ keeper: 'lee', writers: ['guest'], ask: ['writes_outside'] }],
  })
  const t = setup({ ...snapshot, patches: [original] })
  await t.open()
  t.choose('draft 담당자', solo)
  const candidate = doc({ ...original, cables: [{ ...primary, toJack: solo }, inbound, reply] })
  t.accept(candidate)
  t.save()
  await t.screen.findByRole('status')
  expect(t.viewDraft).toHaveBeenCalledWith(original.id, candidate.toml, expect.anything())
  expect(t.savePatch).toHaveBeenCalledWith(original.id, candidate.toml, false, original.revision)
})

it('never turns a missing initial revision into an unconditional replacement', async () => {
  const t = setup({ ...snapshot, patches: [{ ...patch, revision: undefined }] })
  await t.open()
  t.choose('draft 담당자', solo)
  t.accept(reassigned)
  t.loadSnapshot.mockResolvedValue(ok(snapshot))
  t.save()
  await t.screen.findByRole('alert')
  expect(t.savePatch).not.toHaveBeenCalled()
})

it('creates a switched-off patch without replacing existing files and supports two destinations per event', async () => {
  const t = setup({ ...snapshot, patches: [] })
  await t.open()
  for (const target of [team, solo]) {
    t.choose('추가할 신호', draft)
    t.choose('추가할 담당자', target)
  }
  expect(t.screen.getAllByLabelText('draft 담당자')).toHaveLength(2)
  const first = newCable([], draft, team)
  const candidate = doc({ ...createEmptyPatch('atlas-1', '자료실 담당자'), cables: [first, newCable([first], draft, solo)] })
  t.accept(candidate)
  t.save()
  const receipt = await t.screen.findByRole('status')
  expect(receipt.textContent).toMatch(/꺼져.*워커 설정/)
  expect(t.savePatch).toHaveBeenCalledWith('atlas-1', candidate.toml, true)
})

it('offers only verified operator Keepers for a new shared patch and counts admitted team members', async () => {
  const group = snapshot.groups[0]!
  const person = { name: 'lee', status: 'IDLE' as const }
  const t = setup({ ...snapshot, patches: [],
    walkVocabulary: { tools: [], siteTools: [], memories: [], hostKeepers: ['kim'] },
    groups: [{ ...group, members: [...group.members, person] }, { ...group, id: 'private', name: '기타', members: [person] }],
  })
  await t.open()
  t.choose('추가할 신호', filed)
  const target = t.screen.getByLabelText('추가할 담당자')
  expect(target.querySelector(`option[value="${solo}"]`)).toBeNull()
  expect(target.querySelector(`option[value="${team}"]`)?.textContent).toContain('1명')
  expect(target.querySelector('option[value="group:private.in.dispatch_one"]')).toHaveProperty('disabled', true)
  t.choose('추가할 담당자', team)
  const patch = createEmptyPatch('atlas-1', '자료실 담당자')
  const candidate = doc({ ...patch, cables: [newCable([], filed, team)] })
  t.accept(candidate)
  t.save()
  await t.screen.findByRole('status')
  expect(t.savePatch).toHaveBeenCalledWith(patch.id, candidate.toml, true)
})

it('does not offer a shared route when no operator roster was read', async () => {
  const t = setup({ ...snapshot, patches: [], walkVocabulary: undefined })
  await t.open()
  t.choose('추가할 신호', filed)
  const target = t.screen.getByLabelText('추가할 담당자')
  expect(target.querySelector(`option[value="${solo}"]`)).toBeNull()
  expect(target.querySelector(`option[value="${team}"]`)).toHaveProperty('disabled', true)
  expect(t.screen.getByRole('button', { name: '연결 저장' })).toHaveProperty('disabled', true)
})

it('copies the event conditions when adding another recipient', async () => {
  const t = setup()
  await t.open()
  t.choose('추가할 신호', draft)
  t.choose('추가할 담당자', solo)
  const added = { ...primary, id: 'cable-1', toJack: solo }
  const candidate = doc({ ...patch, cables: [primary, other, added] })
  t.accept(candidate)
  t.save()
  await t.screen.findByRole('status')
  expect(t.savePatch).toHaveBeenCalledWith('inbox', candidate.toml, false, patch.revision)
})

it('keeps a route with multiple policies in the full editor instead of adding an unguarded delivery', async () => {
  const direct = { ...primary, id: 'second', toJack: solo, gate: null }
  const t = setup({ ...snapshot, patches: [doc({ ...patch, cables: [primary, other, direct] })] })
  await t.open()
  t.choose('추가할 신호', draft)
  expect(t.screen.queryByLabelText('추가할 담당자')).toBeNull()
  expect(t.screen.getByRole('link')).toHaveProperty('hash', '#/lanes?view=patchbay&patch=inbox')
  expect(t.savePatch).not.toHaveBeenCalled()
})

it('reloads the same patch by ID after losing edit access, even when another enabled patch has its name', async () => {
  const first = doc({ ...patch, id: 'first', cables: [{ ...primary, fromJack: filed }] })
  const t = setup({ ...snapshot, patches: [first, patch] })
  await t.open()
  t.choose('편집할 Patch', patch.id)
  t.choose('draft 담당자', solo)
  t.accept(reassigned)
  t.loadSnapshot.mockResolvedValue(ok({
    ...snapshot, patches: [first, { ...patch, access: { editable: false, deletable: false, owner: null } }],
  }))
  t.save()
  await t.screen.findByRole('alert')
  expect(t.savePatch).not.toHaveBeenCalled()
  expect(t.screen.getByLabelText('draft 담당자')).toHaveProperty('value', solo)
  expect(t.screen.queryByRole('button', { name: '연결 저장' })).toBeNull()
  fireEvent.click(t.screen.getByRole('button', { name: '다시 불러오기' }))
  const saved = await t.screen.findByLabelText('draft 담당자')
  expect(saved).toHaveProperty('value', team)
  expect(saved.closest('fieldset')).toHaveProperty('disabled', true)
  expect(t.screen.getByLabelText('편집할 Patch')).toHaveProperty('value', patch.id)
  expect(t.screen.getByLabelText('편집할 Patch')).toHaveProperty('disabled', false)
  expect(t.savePatch).not.toHaveBeenCalled()
})

it.each(['no patches', 'no outputs'] as const)('opens a newly available connection after an initial read with %s', async reason => {
  const t = setup({ ...snapshot, patches: [], availableAddons: reason === 'no outputs' ? [] : snapshot.availableAddons })
  fireEvent.click(t.screen.getByRole('button', { name: /담당자 연결/ }))
  const retry = await t.screen.findByRole('button', { name: '다시 불러오기' })
  t.loadSnapshot.mockResolvedValue(ok(snapshot))
  fireEvent.click(retry)
  expect(await t.screen.findByLabelText('편집할 Patch')).toHaveProperty('value', patch.id)
  expect(t.screen.getByLabelText('draft 담당자')).toHaveProperty('value', team)
  expect(t.savePatch).not.toHaveBeenCalled()
})

it('keeps the new draft after the reader starts editing it in an empty installation', async () => {
  const t = setup({ ...snapshot, patches: [] })
  await t.open()
  fireEvent.click(t.screen.getByRole('checkbox'))
  t.loadSnapshot.mockResolvedValue(ok(snapshot))
  fireEvent.click(t.screen.getByRole('button', { name: '다시 불러오기' }))
  expect(await t.screen.findByLabelText('편집할 Patch')).toHaveProperty('value', '')
  expect(t.screen.queryByLabelText('draft 담당자')).toBeNull()
  expect(t.savePatch).not.toHaveBeenCalled()
})

it('keeps the new-patch choice on reload even with an enabled patch on the installation', async () => {
  const t = setup()
  await t.open()
  t.choose('편집할 Patch', '')
  fireEvent.click(t.screen.getByRole('button', { name: '다시 불러오기' }))
  expect(await t.screen.findByLabelText('편집할 Patch')).toHaveProperty('value', '')
  expect(t.screen.queryByLabelText('draft 담당자')).toBeNull()
  expect(t.savePatch).not.toHaveBeenCalled()
})

it('reads back the submitted ID after a lost create response without sending a second write', async () => {
  const t = setup()
  await t.open()
  t.choose('편집할 Patch', '')
  t.choose('추가할 신호', filed)
  t.choose('추가할 담당자', solo)
  const candidate = doc({
    ...createEmptyPatch('atlas-1', '자료실 담당자'), cables: [newCable([], filed, solo)],
    access: { editable: true, deletable: true, owner: null },
  })
  t.viewDraft.mockResolvedValue(ok({ kind: 'viewed', patch: candidate }))
  t.savePatch.mockImplementation(async () => {
    t.loadSnapshot.mockResolvedValue(ok({ ...snapshot, patches: [patch, candidate] }))
    throw new Error('lost reply')
  })
  t.save()
  await t.screen.findByRole('alert')
  expect(t.savePatch).toHaveBeenCalledWith(candidate.id, candidate.toml, true)
  fireEvent.click(t.screen.getByRole('button', { name: '다시 불러오기' }))
  expect(await t.screen.findByLabelText('편집할 Patch')).toHaveProperty('value', candidate.id)
  expect(t.screen.getByLabelText('filed 담당자')).toHaveProperty('value', solo)
  expect(t.savePatch).toHaveBeenCalledTimes(1)
})

it('keeps the selected ID through a failed read and checks fresh permissions on retry', async () => {
  const second = doc({ ...patch, id: 'second', enabled: false })
  const t = setup({ ...snapshot, patches: [patch, second] })
  await t.open()
  t.choose('편집할 Patch', second.id)
  t.loadSnapshot.mockRejectedValueOnce(new Error('offline'))
  t.loadSnapshot.mockResolvedValue(ok({ ...snapshot, patches: [
    patch, { ...second, access: { editable: false, deletable: false, owner: null } },
  ] }))
  const retry = () => fireEvent.click(t.screen.getByRole('button', { name: '다시 불러오기' }))
  retry()
  await t.screen.findByRole('alert')
  retry()
  expect(await t.screen.findByLabelText('편집할 Patch')).toHaveProperty('value', second.id)
  expect(t.screen.getByLabelText('draft 담당자').closest('fieldset')).toHaveProperty('disabled', true)
  expect(t.savePatch).not.toHaveBeenCalled()
})

it('does not open a different patch on its own when the selected one disappears', async () => {
  const t = setup()
  await t.open()
  const replacement = doc({ ...patch, id: 'replacement' })
  t.loadSnapshot.mockResolvedValue(ok({ ...snapshot, patches: [replacement] }))
  fireEvent.click(t.screen.getByRole('button', { name: '다시 불러오기' }))
  await t.screen.findByRole('alert')
  expect(t.screen.queryByLabelText('draft 담당자')).toBeNull()
  expect(t.screen.queryByRole('link')).toBeNull()
  expect(t.screen.queryByRole('button', { name: '연결 저장' })).toBeNull()
  fireEvent.click(t.screen.getByRole('button', { name: '목록 열기' }))
  expect(await t.screen.findByLabelText('편집할 Patch')).toHaveProperty('value', replacement.id)
  expect(t.savePatch).not.toHaveBeenCalled()
})

it('links to the stored patch if the last disconnection was saved but its reply was lost', async () => {
  const t = setup()
  await t.open()
  const disconnected = doc({ ...patch, cables: [other] })
  t.viewDraft.mockResolvedValue(ok({ kind: 'viewed', patch: disconnected }))
  t.savePatch.mockImplementation(async () => {
    t.loadSnapshot.mockResolvedValue(ok({ ...snapshot, patches: [disconnected] }))
    throw new Error('lost reply')
  })
  fireEvent.click(t.screen.getByRole('button', { name: 'draft 연결 해제' }))
  t.save()
  await t.screen.findByRole('alert')
  fireEvent.click(t.screen.getByRole('button', { name: '다시 불러오기' }))
  await t.screen.findByRole('button', { name: '목록 열기' })
  expect(t.screen.getByRole('link')).toHaveProperty('hash', '#/lanes?view=patchbay&patch=inbox')
  expect(t.screen.queryByRole('button', { name: '연결 저장' })).toBeNull()
  expect(t.savePatch).toHaveBeenCalledTimes(1)
})

it('keeps the saved patch selected when the reader removes its last route for this installation', async () => {
  const t = setup()
  await t.open()
  const disconnected = doc({ ...patch, cables: [other] })
  t.accept(disconnected)
  fireEvent.click(t.screen.getByRole('button', { name: 'draft 연결 해제' }))
  t.save()
  await t.screen.findByRole('status')
  expect(t.savePatch).toHaveBeenCalledWith(patch.id, disconnected.toml, false, patch.revision)
  expect(t.screen.getByLabelText('편집할 Patch')).toHaveProperty('value', patch.id)
  expect(t.screen.queryByLabelText('draft 담당자')).toBeNull()
})

it.each(['changed patch', 'changed instance', 'incomplete config', 'output stopped', 'missing recipient', 'open draft'] as const)(
  'does not overwrite a stale %s', async condition => {
    const t = setup()
    await t.open()
    t.choose('draft 담당자', solo)
    t.accept(reassigned)
    switch (condition) {
      case 'changed patch':
        t.loadSnapshot.mockResolvedValue(ok({ ...snapshot, patches: [doc({ ...patch, enabled: false })] }))
        break
      case 'changed instance':
        t.readAddons.mockResolvedValue(ok({ ...installed, instances: [{ ...installed.instances[0]!, incarnation: 'two' }] }))
        break
      case 'incomplete config':
        t.readAddons.mockResolvedValue(ok({ ...installed, configuration: { ...installed.configuration!, complete: false } }))
        break
      case 'output stopped':
        t.loadSnapshot.mockResolvedValue(ok({ ...snapshot, availableAddons: [] }))
        break
      case 'missing recipient':
        t.loadSnapshot.mockResolvedValue(ok({ ...snapshot, configuredKeeperNames: ['kim'] }))
        break
      case 'open draft':
        t.viewDraft.mockImplementation(async () => {
          keepUnsavedPatch(patch, false)
          return ok({ kind: 'viewed', patch: reassigned })
        })
    }
    t.save()
    await t.screen.findByRole('alert')
    expect(t.savePatch).not.toHaveBeenCalled()
  })

it('keeps a removed cable id out of new delivery history', async () => {
  const old = { ...primary, id: 'cable-1' }
  const original = doc({ ...patch, cables: [old, other] })
  const t = setup({ ...snapshot, patches: [original] })
  await t.open()
  fireEvent.click(t.screen.getByRole('button', { name: 'draft 연결 해제' }))
  t.choose('추가할 신호', filed)
  t.choose('추가할 담당자', team)
  const candidate = doc({ ...patch, cables: [other, newCable(original.cables, filed, team)] })
  t.accept(candidate)
  t.save()
  await t.screen.findByRole('status')
  expect(t.savePatch).toHaveBeenCalledWith('inbox', candidate.toml, false, original.revision)
})

it('refuses a new route after team membership changes', async () => {
  const t = setup()
  await t.open()
  t.choose('추가할 신호', filed)
  t.choose('추가할 담당자', team)
  t.accept({ ...patch, cables: [...patch.cables, newCable(patch.cables, filed, team)] })
  t.loadSnapshot.mockResolvedValue(ok({ ...snapshot, groups: [{
    ...snapshot.groups[0]!, members: [{ name: 'lee', status: 'IDLE' }],
  }] }))
  t.save()
  await t.screen.findByRole('alert')
  expect(t.savePatch).not.toHaveBeenCalled()
})

it('refuses a self-running server draft before sending the save', async () => {
  const t = setup()
  await t.open()
  t.choose('draft 담당자', solo)
  t.viewDraft.mockResolvedValue(ok({ kind: 'viewed', patch: { ...reassigned, selfRunningLoop: [
    { patchId: patch.id, cableId: primary.id, keeperName: 'lee' },
  ] } }))
  t.save()
  await t.screen.findByRole('alert')
  expect(t.savePatch).not.toHaveBeenCalled()
})

it('keeps a direct turn on its Keeper and blocks an invalid wake change', async () => {
  const steer = { ...primary, toJack: solo, wake: 'STEER' as const }
  const t = setup({ ...snapshot, patches: [doc({ ...patch, cables: [steer] })] })
  await t.open()
  expect(t.screen.getByLabelText('draft 담당자').querySelector(`option[value="${team}"]`)).toHaveProperty('disabled', true)
  t.choose('draft 담당자', team)
  expect(t.screen.getByLabelText('draft 담당자')).toHaveProperty('value', solo)
  expect(t.savePatch).not.toHaveBeenCalled()
})

it('stops an in-flight edit when the locked server comparison fails', async () => {
  const t = setup()
  await t.open()
  t.choose('draft 담당자', solo)
  t.accept(reassigned)
  t.savePatch.mockResolvedValueOnce(ok({ kind: 'validation_failure', reason: 'Patch가 변경되었습니다.' }))
  t.save()
  await t.screen.findByRole('alert')
  expect(t.savePatch).toHaveBeenCalledWith(patch.id, reassigned.toml, false, patch.revision)
  expect(t.screen.queryByRole('button', { name: '연결 저장' })).toBeNull()
  expect(t.screen.getByRole('button', { name: '다시 불러오기' })).toBeTruthy()
})

it.each(['member', 'group', 'output', 'installation'] as const)('marks an acknowledged write for recheck on %s drift', async drift => {
  const shared = doc({ ...patch, operatorAuthority: false, walks: [] })
  const current = { ...snapshot, patches: [shared] }
  const t = setup(current)
  await t.open()
  t.choose('추가할 신호', filed)
  t.choose('추가할 담당자', solo)
  const candidate = doc({ ...shared, cables: [...shared.cables, newCable(shared.cables, filed, solo)] })
  t.viewDraft.mockResolvedValue(ok({ kind: 'viewed', patch: candidate }))
  t.savePatch.mockImplementation(async () => {
    const next = { ...current, patches: [candidate] }
    switch (drift) {
      case 'member':
        t.loadSnapshot.mockResolvedValue(ok({ ...next, walkVocabulary: { tools: [], siteTools: [], memories: [], hostKeepers: ['kim'] } }))
        break
      case 'group':
        t.loadSnapshot.mockResolvedValue(ok({ ...next, groups: [{ ...snapshot.groups[0]!, members: [] }] }))
        break
      case 'output': t.loadSnapshot.mockResolvedValue(ok({ ...next, availableAddons: [] })); break
      case 'installation':
        t.loadSnapshot.mockResolvedValue(ok(next))
        t.readAddons.mockResolvedValue(ok({ ...installed, instances: [] }))
    }
    return ok({ kind: 'saved', patch: candidate })
  })
  t.save()
  await t.screen.findByRole('alert')
  expect(t.savePatch).toHaveBeenCalledTimes(1)
  expect(t.screen.queryByRole('status')).toBeNull()
  expect(t.screen.queryByRole('button', { name: '연결 저장' })).toBeNull()
})

it('retains edits on authority denial and asks to read back an unconfirmed write', async () => {
  const t = setup()
  await t.open()
  t.choose('draft 담당자', solo)
  t.accept(reassigned)
  t.savePatch.mockResolvedValueOnce(ok({ kind: 'authority_denied', reason: 'private' }))
  t.save()
  await t.screen.findByRole('alert')
  expect(t.screen.getByLabelText('draft 담당자')).toHaveProperty('value', solo)
  t.savePatch.mockResolvedValueOnce(ok({ kind: 'saved', patch: reassigned }))
  t.save()
  await t.screen.findByRole('button', { name: '다시 불러오기' })
  expect(t.screen.queryByRole('status')).toBeNull()
  expect(t.savePatch).toHaveBeenCalledTimes(2)
})

it('discards a late validation from a different session', async () => {
  const t = setup()
  await t.open()
  t.choose('draft 담당자', solo)
  t.viewDraft.mockImplementation(async () => {
    sessionEpoch.value += 1
    return ok({ kind: 'viewed', patch: reassigned })
  })
  t.save()
  expect(t.viewDraft).toHaveBeenCalled()
  await vi.waitFor(() => expect(t.screen.queryByRole('button', { name: '연결 저장' })).toBeNull())
  expect(t.savePatch).not.toHaveBeenCalled()
})

it('does not load a private patch list for a read-only workspace', () => {
  authSession.value = makeSignedInSession({ contentAccess: 'shared_read_only' })
  const t = setup()
  expect(t.screen.queryByRole('button')).toBeNull()
  expect(t.loadSnapshot).not.toHaveBeenCalled()
})
