import { exampleSignals as events } from './patchbay-example-signals'
import { act, fireEvent, waitFor, within } from '@testing-library/react'
import { parse } from 'smol-toml'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { readRehearsal, type DraftTrial, type Rehearse, type Rehearsal } from '../../api/patchbay-plan-wire'
import { makeSignedInSession } from '../../test-support/auth-session'
import { err, ok } from '../../lib/result'
import { inJack, moduleAddrKey, outJack } from '../../lib/patchbay-address'
import { isPanelSeat, newCable, parseInJack, parseOutJack, renderPatchToml, type PatchbaySnapshot } from '../../patchbay/patchbay-model'
import { patchbayManualPath, ROUTE } from '../../routes/paths'
import { shippedPatchTemplates } from './patchbay-server-presets.test-fixture'
import { panelTemplate } from './patchbay-panel.test-fixture'
import {
  container, makeMockTransport, mountListening, mountRack,
  patchbayChanged, patchSelect, q, saveButton, setUpRack, storedWithCable,
} from './patchbay-rack.test-fixture'
import { traceSignalFlow } from './patchbay-signal-flow'
import { recipes } from './recipes/catalog'
import { exampleOutput, recipePorts } from './patchbay-recipes.test-fixture'
import { compose, newRoute } from './recipes/wiring'

const submit = outJack('domain:tasks', 'task_submitted')
const change = outJack('addon:contracts/joint-review', 'review_state')
const board = outJack('board:requests', 'post_published')

function available(withReview = true): PatchbaySnapshot {
  return {
    ...storedWithCable(), templates: shippedPatchTemplates, configuredKeeperNames: ['coordinator', 'auditor'],
    outJacks: [
      { jack: submit, produced: true, exampleInput: 'task', signalCases: [events.submission] },
      { jack: board, produced: true, exampleInput: 'fixed', signalCases: [events.board] },
      { jack: outJack('goal:pilot', 'executing'), produced: true, exampleInput: 'fixed', signalCases: [events.goal] },
      { jack: change, produced: withReview, exampleInput: 'fixed', signalCases: [events.publication] },
      { jack: outJack('tool:masc_lane_act', 'failed'), produced: true, exampleInput: 'fixed', signalCases: [events.tool] },
      { jack: outJack('board:requests', 'comment_published'), produced: true, exampleInput: 'fixed', signalCases: [events.board] },
    ],
  }
}

function click(id: string) {
  fireEvent.click(within(container).getByTestId(id))
}

function select(id: string, value: string) {
  fireEvent.change(within(container).getByTestId(id), { target: { value } })
}

function selectPanel(templateId: string, preset: string) {
  const picker = within(container).getByTestId<HTMLSelectElement>('recipe-panel')
  const choice = Array.from(picker.options).find(option =>
    option.dataset.template === templateId && option.dataset.preset === preset)
  if (!choice) throw new Error(`Panel unavailable in ${templateId}: ${preset}`)
  select('recipe-panel', choice.value)
}

async function configure(id: string) {
  click('pb-recipes-open')
  const sheet = within(await within(container).findByRole('dialog'))
  await sheet.findByTestId(`recipe-${id}`)
  click(`recipe-${id}`)
  click('recipe-configure')
  return sheet
}

describe('choosing work recipes in the rack', () => {
  setUpRack()
  afterEach(() => { act(() => resetAuthStateForTests()) })

  it('builds a wizard draft using current outputs, goal groups and live capacity without silently assigning anyone', async () => {
    const fixture = available(false)
    const initial = {
      ...fixture, groups: fixture.groups.map(group => group.id === 'builders' ? {
        ...group, goals: ['pilot'], members: [{ name: 'coordinator', status: 'IDLE' as const }],
      } : { ...group, goals: [], members: [] }),
    }
    const next: { current: PatchbaySnapshot } = { current: initial }
    const rack = await mountListening(initial, next)
    click('pb-recipes-open')
    const sheet = within(await within(container).findByRole('dialog'))
    await sheet.findByTestId('recipe-01')
    const offers = (key: string, value: string) => q(key)?.querySelector(`option[value="${value}"]`)
    expect(offers('recipe-source-filter', 'reviews')).toBeNull()
    select('recipe-source-filter', 'submit')
    expect(q('recipe-64')).toBeNull()
    click('recipe-01')
    click('recipe-wizard')
    // The missing review output must be omitted by the user.
    click('setup-step-3')
    expect(q('recipe-apply')).toHaveProperty('disabled', true)
    click('setup-step-1')
    expect(q('recipe-include-2')).toHaveProperty('checked', true)
    click('recipe-include-2')
    select('recipe-goal', 'pilot')
    click('setup-next')
    expect(q('recipe-to-0')).toHaveProperty('value', '')
    click('setup-filter-goal')
    expect(offers('recipe-to-0', 'group:builders')).toBeTruthy()
    expect(offers('recipe-to-0', 'group:reviewers')).toBeNull()
    click('setup-filter-available')
    expect(offers('recipe-to-0', 'group:builders')).toBeTruthy()
    next.current = { ...initial, groups: initial.groups.map(group => ({
      ...group, members: group.members.map(member => ({ ...member, status: 'BUSY' as const })),
    })) }
    await rack.send(patchbayChanged())
    await waitFor(() => expect(offers('recipe-to-0', 'group:builders')).toBeNull())
    click('setup-filter-any')
    select('recipe-to-0', 'group:builders')
    fireEvent.click(sheet.getByLabelText('쉬는 멤버가 있을 때만'))
    select('recipe-otherwise-0', 'keeper:auditor')
    click('setup-next')
    click('setup-filter-keeper')
    expect(offers('recipe-to-1', 'group:builders')).toBeNull()
    select('recipe-to-1', 'keeper:coordinator')
    click('setup-next')
    expect(q('recipe-apply')).toHaveProperty('disabled', false)
    click('recipe-switch')
    expect(q('recipe-to-0')).toHaveProperty('value', 'group:builders')
    expect(q('recipe-otherwise-0')).toHaveProperty('value', 'keeper:auditor')
    expect(q('recipe-include-2')).toHaveProperty('checked', false)
    click('recipe-switch')
    click('setup-step-3')
    click('recipe-apply')
    expect(rack.transport.savePatch).not.toHaveBeenCalled()
    expect(patchSelect().value).toBe('recipe-01')
    await act(async () => { fireEvent.click(saveButton()) })
    const packet = parse(vi.mocked(rack.transport.savePatch).mock.calls[0]![1])
    expect(packet.patch).toMatchObject({ enabled: false })
    expect(packet.cables).toMatchObject([
      { from: submit, to: inJack('group:builders', 'dispatch_one'), gate: 'group_has_idle:builders', when: 'goal:pilot' },
      { from: submit, to: inJack('keeper:auditor', 'inbox'), gate: 'not(group_has_idle:builders)', when: 'goal:pilot' },
      { from: submit, to: inJack('keeper:coordinator', 'inbox'), when: 'goal:pilot' },
    ])
  })

  it('reopens the affected wizard row when a manual reread removes an endpoint or output', async () => {
    const initial = available()
    const next: { current: PatchbaySnapshot } = { current: initial }
    const { transport } = await mountListening(initial, next)
    click('pb-recipes-open')
    const sheet = within(await within(container).findByRole('dialog'))
    fireEvent.click(await sheet.findByLabelText('추천 출력 모두 있음'))
    click('recipe-01')
    click('recipe-configure')
    select('recipe-to-0', 'group:builders')
    select('recipe-to-1', 'group:reviewers')
    select('recipe-to-2', 'keeper:auditor')
    click('recipe-switch')
    click('setup-step-3')
    expect(q('recipe-apply')).toHaveProperty('disabled', false)
    const reload = async () => {
      await act(async () => { fireEvent.click(sheet.getByTestId('recipe-refresh')) })
      await waitFor(() => expect(q('recipe-refresh')).toHaveProperty('disabled', false))
    }
    vi.mocked(transport.loadSnapshot).mockResolvedValueOnce(err({
      kind: 'network', status: null, code: null, message: 'offline', retryable: true,
    }))
    await reload()
    expect(q('recipe-apply')).toHaveProperty('disabled', true)
    expect(q('recipe-trial')).toBeNull()
    expect(sheet.getByRole('alert')).toBeTruthy()
    next.current = { ...initial, configuredKeeperNames: ['coordinator'] }
    await reload()
    expect(q('recipe-apply')).toHaveProperty('disabled', true)
    click('recipe-fix')
    expect(document.activeElement).toBe(q('recipe-to-2'))
    expect(q('recipe-to-2')?.getAttribute('aria-invalid')).toBe('true')
    select('recipe-to-2', 'keeper:coordinator')
    click('setup-next')
    expect(q('recipe-apply')).toHaveProperty('disabled', false)
    next.current = { ...next.current, outJacks: next.current.outJacks.filter(entry => entry.jack !== change) }
    await reload()
    expect(q('recipe-apply')).toHaveProperty('disabled', true)
    click('recipe-fix')
    expect(q('recipe-from-2')).toHaveProperty('disabled', true)
    expect(document.activeElement).toBe(q('recipe-event-2'))
    click('setup-omit')
    expect(q('recipe-include-2')).toHaveProperty('checked', false)
    click('recipe-back')
    expect(q('recipe-01')).toBeNull()
    click('recipe-wizard')
    expect(q('recipe-include-2')).toHaveProperty('checked', false)
    click('setup-step-3')
    click('recipe-apply')
    expect(patchSelect().value).toBe('recipe-01')
    expect(transport.savePatch).not.toHaveBeenCalled()
  })

  it('finds a contract, binds parallel reviews, explicitly omits an unavailable result and saves only on command', async () => {
    const transport = makeMockTransport([])
    await mountRack(available(false), { isAdmin: false, transport })
    click('pb-recipes-open')
    const search = await within(container).findByTestId('recipe-search')
    fireEvent.change(search, { target: { value: '계약 법무' } })
    expect(q('recipe-73')).toBeNull()
    click('recipe-01')
    click('recipe-configure')
    expect(q('recipe-panel')).toBeNull()
    expect(q('recipe-from-2')).toHaveProperty('disabled', true)
    expect(within(q('recipe-apply')!.closest('dialog')!).queryByRole('link', { name: /Add-on/ })).toBeNull()
    select('recipe-goal', 'pilot')
    click('recipe-fix')
    expect(document.activeElement).toBe(q('recipe-to-0'))
    select('recipe-to-0', 'group:builders')
    click('recipe-fix')
    expect(document.activeElement).toBe(q('recipe-to-1'))
    select('recipe-to-1', 'group:reviewers')
    expect(q('recipe-apply')).toHaveProperty('disabled', true)
    click('recipe-fix')
    expect(document.activeElement).toBe(q('recipe-include-2'))
    click('recipe-include-2')
    const first = within(q('recipe-to-0')!.closest('section')!)
    const exclude = first.getByLabelText<HTMLInputElement>('사건 작성자 제외')
    expect(exclude.checked).toBe(true)
    fireEvent.change(first.getByLabelText('수신 방식'), { target: { value: 'quorum' } })
    expect(exclude.checked).toBe(false)
    fireEvent.click(exclude)
    const count = first.getByLabelText('받을 인원')
    fireEvent.change(count, { target: { value: '0' } })
    expect(q('recipe-apply')).toHaveProperty('disabled', true)
    click('recipe-fix')
    expect(count.closest('details')?.open).toBe(true)
    expect(document.activeElement).toBe(count)
    fireEvent.change(count, { target: { value: '2' } })
    fireEvent.change(first.getByLabelText('전달 시점'), { target: { value: 'CARRY' } })
    fireEvent.click(first.getByLabelText('쉬는 멤버가 있을 때만'))
    select('recipe-guard-0', 'goal_phase')
    click('recipe-fix')
    expect(document.activeElement).toBe(q('recipe-watch-0'))
    select('recipe-watch-0', 'pilot')
    select('recipe-otherwise-0', 'keeper:auditor')
    click('recipe-back')
    fireEvent.change(search, { target: { value: '장비' } })
    expect(q('recipe-01')).toBeNull()
    fireEvent.change(search, { target: { value: '계약 법무' } })
    click('recipe-01')
    click('recipe-configure')
    expect(q('recipe-to-0')).toHaveProperty('value', 'group:builders')
    expect(q('recipe-include-2')).toHaveProperty('checked', false)
    click('recipe-apply')
    expect(transport.savePatch).not.toHaveBeenCalled()
    expect(transport.setKeeperGroup).not.toHaveBeenCalled()
    expect(transport.saveGroup).not.toHaveBeenCalled()
    expect(patchSelect().value).toBe('recipe-01')
    await act(async () => { fireEvent.click(saveButton()) })
    expect(transport.savePatch).toHaveBeenCalledExactlyOnceWith('recipe-01', expect.anything(), true, undefined)
    const packet = parse(vi.mocked(transport.savePatch).mock.calls[0]![1])
    expect(packet.patch).toMatchObject({ enabled: false, operator_authority: false })
    expect(packet.cables).toEqual([
      expect.objectContaining({ from: submit, to: inJack('group:builders', 'quorum:2'), wake: 'carry',
        gate: 'all(goal_phase:pilot=executing,group_has_idle:builders)', exclude_actor: true, when: 'goal:pilot' }),
      expect.objectContaining({ from: submit, to: inJack('keeper:auditor', 'inbox'), wake: 'carry',
        gate: 'not(all(goal_phase:pilot=executing,group_has_idle:builders))', exclude_actor: true, when: 'goal:pilot' }),
      expect.objectContaining({ from: submit, to: inJack('group:reviewers', 'dispatch_one') }),
    ])
  })

  it('does not silently broaden a contract review when a refresh removes goal support', async () => {
    const base = available()
    const team = outJack('group:builders', 'task_submitted')
    const first: PatchbaySnapshot = { ...base,
      outJacks: [...base.outJacks, { jack: team, produced: true, signalCases: [events.submission] }] }
    const next = { current: first }
    const savePatch = makeMockTransport([]).savePatch
    const rack = await mountListening(first, next, undefined, { savePatch })
    await configure('01')
    click('recipe-include-2')
    select('recipe-from-0', submit)
    select('recipe-from-1', team)
    select('recipe-goal', 'pilot')
    select('recipe-to-0', 'group:builders')
    select('recipe-to-1', 'group:reviewers')
    expect(q('recipe-apply')).toHaveProperty('disabled', false)
    next.current = { ...first, outJacks: first.outJacks.map(entry => entry.jack === submit
      ? { ...entry, signalCases: [{ canNameActor: false, filters: ['has_ref_task'] }] } : entry) }
    await rack.send(patchbayChanged())
    await waitFor(() => expect(q('recipe-apply')).toHaveProperty('disabled', true))
    expect(q('recipe-goal')).toHaveProperty('value', 'pilot')
    select('recipe-goal', '')
    expect(q('recipe-apply')).toHaveProperty('disabled', false)
    click('recipe-apply')
    expect(savePatch).not.toHaveBeenCalled()
    await act(async () => { fireEvent.click(saveButton()) })
    await waitFor(() => expect(savePatch).toHaveBeenCalledOnce())
    const packet = parse(vi.mocked(savePatch).mock.calls[0]![1])
    expect(packet.cables).toMatchObject([
      { from: submit, when: 'any', exclude_actor: false },
      { from: team, when: 'any', exclude_actor: true },
    ])
  })

  it('applies actor exclusion only to events that can name one, including after a source change', async () => {
    const transport = makeMockTransport([])
    await mountRack(available(), { transport })
    await configure('01')
    click('recipe-include-1')
    select('recipe-to-0', 'group:builders')
    select('recipe-to-2', 'group:reviewers')
    const first = q('recipe-to-0')!.closest('section')!
    fireEvent.click(first.querySelector('summary')!)
    const submission = within(first)
    const addon = within(q('recipe-to-2')!.closest('section')!)
    const label = '사건 작성자 제외'
    expect(submission.getByLabelText<HTMLInputElement>(label).checked).toBe(true)
    expect(addon.queryByLabelText(label)).toBeNull()
    fireEvent.change(submission.getByLabelText('수신 방식'), { target: { value: 'broadcast' } })
    fireEvent.click(submission.getByLabelText(label))
    const restore = submission.getByRole('button', { name: '작성자 제외 기본값 복원' })
    restore.focus()
    fireEvent.click(restore)
    expect(document.activeElement).toBe(submission.getByLabelText(label))
    expect(submission.getByLabelText<HTMLInputElement>(label).checked).toBe(false)
    fireEvent.click(submission.getByLabelText(label))
    select('recipe-event-0', 'reviews')
    expect(submission.queryByLabelText(label)).toBeNull()
    expect(submission.queryByRole('button', { name: '작성자 제외 기본값 복원' })).toBeNull()
    select('recipe-event-0', 'submit')
    expect(submission.getByLabelText<HTMLInputElement>(label).checked).toBe(true)
    select('recipe-event-0', 'reviews')
    click('recipe-apply')
    expect(transport.savePatch).not.toHaveBeenCalled()
    await act(async () => { fireEvent.click(saveButton()) })
    const packet = parse(vi.mocked(transport.savePatch).mock.calls[0]![1])
    expect(packet.cables).toMatchObject([
      { from: change, to: inJack('group:builders', 'broadcast'), exclude_actor: false },
      { from: change, to: inJack('group:reviewers', 'dispatch_one'), exclude_actor: false },
    ])
  })

  it('shows opposite primary and alternative defaults and saves each wire or the shared choice', async () => {
    const transport = makeMockTransport([])
    await mountRack(available(), { transport })
    await configure('01')
    click('recipe-include-2')
    select('recipe-to-0', 'keeper:coordinator')
    select('recipe-guard-0', 'goal_phase')
    select('recipe-watch-0', 'pilot')
    select('recipe-otherwise-0', 'group:builders')
    select('recipe-to-1', 'group:reviewers')
    select('recipe-guard-1', 'goal_phase')
    select('recipe-watch-1', 'pilot')
    select('recipe-otherwise-1', 'keeper:auditor')
    const setting = (id: string) => within(q(id)!.closest('section')!)
      .getByLabelText<HTMLSelectElement>('두 경로의 사건 작성자')
    const toKeeper = setting('recipe-to-0')
    const toGroup = setting('recipe-to-1')
    expect(toKeeper.selectedOptions[0]?.textContent).toContain('대체 경로만 제외')
    expect(toGroup.selectedOptions[0]?.textContent).toContain('주 경로만 제외')
    fireEvent.change(toKeeper, { target: { value: 'exclude' } })
    expect(toKeeper.value).toBe('exclude')
    fireEvent.change(toKeeper, { target: { value: 'default' } })
    fireEvent.change(toGroup, { target: { value: 'include' } })
    click('recipe-apply')
    expect(transport.savePatch).not.toHaveBeenCalled()
    await act(async () => { fireEvent.click(saveButton()) })
    const packet = parse(vi.mocked(transport.savePatch).mock.calls[0]![1])
    expect(packet.cables).toMatchObject([
      { from: submit, to: inJack('keeper:coordinator', 'inbox'), exclude_actor: false },
      { from: submit, to: inJack('group:builders', 'dispatch_one'), exclude_actor: true },
      { from: submit, to: inJack('group:reviewers', 'dispatch_one'), exclude_actor: false },
      { from: submit, to: inJack('keeper:auditor', 'inbox'), exclude_actor: false },
    ])
  })

  it.each([3, 1])('repairs a shortage for %i seats and retries the same event only on request', async required => {
    authSession.value = makeSignedInSession()
    const stalled = outJack('domain:verifier', 'verdict_stopped')
    const before = inJack('group:builders', `quorum:${required}`)
    const after = required > 1 ? inJack('group:builders', 'quorum:2') : inJack('keeper:coordinator', 'inbox')
    const destinations: string[] = []
    const rehearse = vi.fn<Rehearse>(async (_, request) => {
      const packet = parse(request.draftToml)
      const cable = (packet.cables as Array<{ id: string; from: string; to: string }>).find(c => c.from === stalled)!
      destinations.push(cable.to)
      const kind = cable.to === before ? 'quorum_short' : 'wake'
      const sample = { from: stalled, actor: null, producer: 'coordinator', effects: [{ kind, cables: [cable.id] }] }
      return ok(readRehearsal({
        kind: 'rehearsed', sample: { ...sample, goal_id: 'pilot' }, without_goal: { ...sample, goal_id: null },
      }, request))
    })
    const transport = { ...makeMockTransport([]), rehearse }
    const initial = available()
    await mountRack({ ...initial, outJacks: [...initial.outJacks, { jack: stalled, produced: true, exampleInput: 'verdict', signalCases: [events.rejected] }] }, { transport })
    const sheet = await configure('55')
    select('recipe-to-0', 'keeper:auditor')
    click('recipe-include-2')
    click('recipe-include-3')
    select('recipe-to-1', 'group:builders')
    const last = within(q('recipe-to-1')!.closest('section')!)
    fireEvent.change(last.getByLabelText('수신 방식'), { target: { value: 'quorum' } })
    fireEvent.change(last.getByLabelText('받을 인원'), { target: { value: String(required) } })
    click('recipe-trial')
    select('recipe-trial-from', stalled)
    select('recipe-trial-producer', 'coordinator')
    select('recipe-trial-goal', 'pilot')
    await act(async () => { click('recipe-trial-run') })
    if (required > 1) {
      fireEvent.click(sheet.getByRole('button', { name: '기술 책임 배정 인원 조정' }))
      const count = sheet.getByLabelText('받을 인원')
      expect(count.closest('details')?.open).toBe(true)
      expect(document.activeElement).toBe(count)
      fireEvent.change(count, { target: { value: '2' } })
    } else {
      fireEvent.click(sheet.getByRole('button', { name: '기술 책임 받는 곳 변경' }))
      expect(document.activeElement).toBe(q('recipe-to-1'))
      select('recipe-to-1', 'keeper:coordinator')
    }
    expect(q('recipe-to-0')).toHaveProperty('value', 'keeper:auditor')
    click('recipe-trial')
    expect(q('recipe-trial-from')).toHaveProperty('value', stalled)
    expect(q('recipe-trial-producer')).toHaveProperty('value', 'coordinator')
    expect(q('recipe-trial-goal')).toHaveProperty('value', 'pilot')
    expect(q('recipe-trial-results')).toBeNull()
    expect(rehearse).toHaveBeenCalledTimes(1)
    await act(async () => { click('recipe-trial-run') })
    expect(destinations).toEqual([before, after])
    expect(q('recipe-trial-results')?.querySelector('[data-effect="wake"]')).toBeTruthy()
    expect(transport.savePatch).not.toHaveBeenCalled()
  })

  it('binds the chosen lineage installation after refresh without taking a generic or review output', async () => {
    const base = available()
    const general = outJack('addon:knowledge/notes', 'received')
    const north = outJack('addon:knowledge/north', 'lineage_state')
    const south = outJack('addon:knowledge/south', 'lineage_state')
    const other = [...base.outJacks, { jack: general, produced: true, signalCases: [events.publication] }]
    const initial = { ...base, outJacks: [...other, { jack: north, produced: false, signalCases: [events.publication] }] }
    const next = { current: { ...base, outJacks: [...other, { jack: north, produced: true, signalCases: [events.publication] }, { jack: south, produced: true, signalCases: [events.publication] }] } }
    const rack = await mountListening(initial, next)
    const sheet = await configure('83')
    click('recipe-include-1')
    select('recipe-to-0', 'keeper:auditor')
    const source = () => sheet.getByTestId<HTMLSelectElement>('recipe-from-0')
    expect(source().disabled).toBe(true)
    expect(q('recipe-apply')).toHaveProperty('disabled', true)
    expect(sheet.getByRole('link', { name: /Add-on 설정/ }).getAttribute('href')).toBe('#' + ROUTE.lanesAddons)
    await rack.send(patchbayChanged())
    await waitFor(() => expect(source().disabled).toBe(false))
    expect(source().value).toBe('')
    expect(new Set(Array.from(source().options, opt => opt.value))).toEqual(new Set(['', north, south]))
    select('recipe-from-0', south)
    click('recipe-apply')
    expect(rack.transport.savePatch).not.toHaveBeenCalled()
    await act(async () => { fireEvent.click(saveButton()) })
    const packet = parse(vi.mocked(rack.transport.savePatch).mock.calls[0]![1])
    expect(packet.patch).toMatchObject({ enabled: false })
    expect(packet.cables).toEqual([expect.objectContaining({ from: south, to: inJack('keeper:auditor', 'inbox') })])
  })

  it('fills only unbound parallel inputs and keeps independent choices in the document', async () => {
    const inventory = available()
    const team = outJack('group:builders', 'task_submitted')
    const verifying = outJack('goal:pilot', 'verifying')
    const transport = makeMockTransport([])
    await mountRack({ ...inventory, outJacks: [...inventory.outJacks,
      { jack: team, produced: true, signalCases: [events.submission] }, { jack: verifying, produced: true, signalCases: [events.goal] },
      { jack: outJack('keeper:auditor', 'task_submitted'), produced: false }] }, { transport })
    const sheet = await configure('46')
    select('recipe-from-1', submit)
    click('recipe-switch')
    click('setup-next')
    expect(q('setup-source-keeper')).toBeNull()
    click('setup-source-group')
    const source = () => sheet.getByTestId<HTMLSelectElement>('recipe-from-0')
    expect(Array.from(source().options, item => item.value)).toEqual(['', team])
    select('recipe-from-0', team)
    click('setup-source-workspace')
    expect(source().value).toBe(team)
    fireEvent.click(within(q('recipe-from-0')!.closest('section')!).getByRole('button', { name: '같은 사건의 비어 있는 출력 채우기' }))
    click('recipe-switch')
    expect(q('recipe-from-1')).toHaveProperty('value', submit)
    expect(q('recipe-from-2')).toHaveProperty('value', team)
    expect(q('recipe-from-3')).toHaveProperty('value', change)
    fireEvent.click(sheet.getByRole('button', { name: /알림 추가/ }))
    select('recipe-event-4', 'verifying')
    select('recipe-goal', 'pilot')
    for (const [i, to] of ['keeper:coordinator', 'group:builders', 'keeper:auditor', 'group:reviewers', 'keeper:auditor'].entries()) {
      select(`recipe-to-${i}`, to)
    }
    click('recipe-apply')
    await act(async () => { fireEvent.click(saveButton()) })
    const packet = parse(vi.mocked(transport.savePatch).mock.calls[0]![1])
    expect(packet.cables).toMatchObject([team, submit, team, change, verifying].map((from, i) =>
      ({ from, when: i < 3 ? 'goal:pilot' : 'any' })))
  })

  it('rejects duplicate routes, preserves existing cables and the optimistic write base when appending', async () => {
    const transport = makeMockTransport([])
    await mountRack(available(), { transport })
    await configure('01')
    select('recipe-mode', 'append')
    select('recipe-to-0', 'group:builders')
    select('recipe-to-1', 'group:reviewers')
    select('recipe-to-2', 'keeper:coordinator')
    expect(q('recipe-apply')).toHaveProperty('disabled', true)
    click('recipe-include-0')
    click('recipe-apply')
    expect(q('patchbay-unsaved-tag')).toBeTruthy()
    const bar = within(q('pb-draft-bar')!)
    await act(async () => { fireEvent.click(bar.getByRole('button', { name: '변경 검토' })) })
    const comparison = within(bar.getByRole('dialog'))
    expect(comparison.queryByRole('combobox')).toBeNull()
    expect(comparison.getAllByRole('listitem').map(row => row.dataset.change)).toEqual(['add', 'add'])
    expect(comparison.getByRole('button', { name: '저장본으로 되돌리기' })).toHaveProperty('disabled', false)
    await act(async () => { fireEvent.click(comparison.getByRole('button', { name: '현재 내용 유지' })) })
    expect(transport.savePatch).not.toHaveBeenCalled()
    await act(async () => { fireEvent.click(saveButton()) })
    expect(transport.savePatch).toHaveBeenCalledExactlyOnceWith('blank-rack', expect.anything(), false, 'blank-original')
    const packet = parse(vi.mocked(transport.savePatch).mock.calls[0]![1])
    expect(packet.patch).toMatchObject({ enabled: true })
    expect(packet.cables).toEqual([
      expect.objectContaining({ id: 'stored-cable', to: inJack('group:builders', 'dispatch_one') }),
      expect.objectContaining({ from: submit, to: inJack('group:reviewers', 'dispatch_one') }),
      expect.objectContaining({ from: change, to: inJack('keeper:coordinator', 'inbox') }),
    ])
  })

  it('uses the actual panel graph, routes both outcomes and asks before replacing an unsaved draft', async () => {
    const transport = makeMockTransport([])
    await mountRack(available(), { transport })
    await configure('64')
    const template = shippedPatchTemplates.find(t => t.patch.utilities.some(isPanelSeat))
    const seat = template?.patch.utilities.find(isPanelSeat)
    if (!template || !seat) throw new Error('Expected a shipped panel')
    const address = moduleAddrKey({ kind: 'panel', id: seat.panelPreset })
    select('recipe-to-0', 'keeper:coordinator')
    select('recipe-to-1', 'keeper:auditor')
    const first = within(q('recipe-to-0')!.closest('section')!)
    fireEvent.click(first.getByLabelText('사건 작성자 제외'))
    selectPanel(template.templateId, seat.panelPreset)
    expect(q('recipe-panel-route')).toHaveProperty('value', '')
    expect(q('recipe-apply')).toHaveProperty('disabled', true)
    expect(q('recipe-failure')).toBeNull()
    select('recipe-panel-route', '1')
    expect(q('recipe-apply')).toHaveProperty('disabled', false)
    click('recipe-include-1')
    expect(q('recipe-apply')).toHaveProperty('disabled', true)
    select('recipe-panel-route', '0')
    expect(first.queryByLabelText('사건 작성자 제외')).toBeNull()
    select('recipe-failure', 'keeper:auditor')
    select('recipe-guard-0', 'approval_clear')
    select('recipe-otherwise-0', 'group:builders')
    expect(first.getByLabelText<HTMLInputElement>('대체 경로에서 사건 작성자 제외').checked).toBe(true)
    click('recipe-apply')
    expect(patchSelect().value).toBe('recipe-64')
    const bar = within(q('pb-draft-bar')!)
    await act(async () => { fireEvent.click(bar.getByRole('button', { name: '변경 검토' })) })
    const comparison = within(bar.getByRole('dialog'))
    expect(comparison.getByRole('list', { name: '연결 변경' }).querySelector('[data-change="add"]')).not.toBeNull()
    expect(comparison.queryByRole('button', { name: /복원|되돌리기/ })).toBeNull()
    await act(async () => { fireEvent.click(comparison.getByRole('button', { name: '닫기' })) })
    await configure('01')
    select('recipe-to-0', 'group:builders')
    click('recipe-include-1')
    click('recipe-include-2')
    click('recipe-apply')
    expect(q('patchbay-unsaved-ask')).toBeTruthy()
    expect(q('pb-draft-bar')).toBeNull()
    click('patchbay-unsaved-cancel')
    expect(patchSelect().value).toBe('recipe-64')
    expect(within(q('pb-draft-bar')!).getByTestId('patchbay-save-btn')).toBe(saveButton())
    expect(transport.savePatch).not.toHaveBeenCalled()
    await act(async () => { fireEvent.click(saveButton()) })
    const packet = parse(vi.mocked(transport.savePatch).mock.calls[0]![1])
    expect(packet.patch).toMatchObject({ enabled: false, operator_authority: true })
    expect(packet.cables).toEqual(expect.arrayContaining([
      expect.objectContaining({ from: board, to: inJack(address, 'deliberate'), gate: 'approval_clear' }),
      expect.objectContaining({ from: outJack(address, 'settled'), to: inJack('keeper:coordinator', 'inbox'), exclude_actor: false }),
      expect.objectContaining({ from: outJack(address, 'degraded'), to: inJack('keeper:auditor', 'inbox'), exclude_actor: false }),
      expect.objectContaining({ from: board, to: inJack('group:builders', 'dispatch_one'), gate: 'not(approval_clear)', exclude_actor: true }),
    ]))
    const selected = template.patch.utilities.filter(isPanelSeat).filter(u => u.panelPreset === seat.panelPreset)
    expect(packet.utilities).toMatchObject(selected.map(u => ({ id: u.id, kind: u.kind.toLowerCase(), preset: u.panelPreset })))
  })

  it.each(['model', 'collect'] as const)('imports a %s output without requiring a comparison', async output => {
    const preset = 'short'
    const template = panelTemplate('choice', [output === 'model'
      ? { preset, output } : { preset, output, connected: true }])
    const transport = makeMockTransport([])
    await mountRack({ ...available(), templates: [template] }, { transport })
    const sheet = await configure('64')
    select('recipe-to-0', 'keeper:coordinator')
    click('recipe-include-1')
    const menu = within(sheet.getByTestId('recipe-panel'))
    const choice = menu.getByRole<HTMLOptionElement>('option', { name: output === 'model' ? /답변/ : /응답 목록/ })
    select('recipe-panel', choice.value)
    const preview = sheet.getByRole('region', { name: '선택한 패널 배선' })
    expect(preview.querySelectorAll('[data-collector]')).toHaveLength(output === 'model' ? 0 : 1)
    expect(within(preview).queryByRole('alert')).toBeNull()
    const last = output === 'model' ? 'short-left' : 'short-answers'
    expect(preview.querySelector<HTMLElement>('[data-output]')?.dataset).toMatchObject({
      output: last, kind: output.toUpperCase(),
    })
    click('recipe-apply')
    await act(async () => { fireEvent.click(saveButton()) })
    const packet = parse(vi.mocked(transport.savePatch).mock.calls[0]![1])
    expect(packet.utilities).toContainEqual(expect.objectContaining({ id: last, kind: output }))
    expect(packet.utilities).not.toContainEqual(expect.objectContaining({ kind: 'compare' }))
    expect(packet.cables).toContainEqual(expect.objectContaining({
      from: outJack('utility:' + last, 'fire'), to: inJack('utility:short-out', 'trigger'),
    }))
  })

  it('follows a rewired output on refresh and never guesses a missing or ambiguous result', async () => {
    const template = panelTemplate('design', [{ preset: 'review', output: 'compare', connected: true }])
    const initial = { ...available(), templates: [template] }
    const next: { current: PatchbaySnapshot } = { current: initial }
    const rack = await mountListening(initial, next)
    const sheet = await configure('64')
    select('recipe-to-0', 'keeper:coordinator')
    click('recipe-include-1')
    selectPanel('design', 'review')
    const preview = () => sheet.getByRole('region', { name: '선택한 패널 배선' })
    const result = () => preview().querySelector<HTMLElement>('[data-output]')?.dataset
    const reroute = async (...sources: string[]) => {
      const to = inJack('utility:review-out', 'trigger')
      const cables = template.patch.cables.filter(c => c.toJack !== to)
      for (const id of sources) cables.push(newCable(cables, outJack('utility:' + id, 'fire'), to))
      const patch = { ...template.patch, cables }
      next.current = { ...initial, templates: [{ ...template, patch: { ...patch, toml: renderPatchToml(patch) } }] }
      await rack.send(patchbayChanged())
    }
    expect(result()).toMatchObject({ output: 'review-end', kind: 'COMPARE' })
    await reroute('review-answers')
    await waitFor(() => expect(result()).toMatchObject({ output: 'review-answers', kind: 'COLLECT' }))
    await reroute('review-end', 'review-left')
    await waitFor(() => expect(result()).toBeUndefined())
    expect(within(preview()).getByRole('alert')).toBeTruthy()
    await reroute('review-left')
    await waitFor(() => expect(result()).toMatchObject({ output: 'review-left', kind: 'MODEL' }))
    expect(within(preview()).queryByRole('alert')).toBeNull()
    await reroute()
    await waitFor(() => expect(result()).toBeUndefined())
    expect(within(preview()).getByRole('alert')).toBeTruthy()
    expect(rack.transport.savePatch).not.toHaveBeenCalled()
  })

  it('takes just one panel from a mixed template and never substitutes another template on reload', async () => {
    const one = panelTemplate('north', [{ preset: 'price', output: 'compare', connected: true }])
    const two = panelTemplate('south', [
      { preset: 'legal', output: 'compare', connected: true, order: ' audit ' }, { preset: 'price', output: 'compare', connected: false },
    ])
    const initial = { ...available(), templates: [one, two] }
    const next: { current: PatchbaySnapshot } = { current: initial }
    const rack = await mountListening(initial, next)
    const sheet = await configure('64')
    select('recipe-to-0', 'keeper:coordinator')
    click('recipe-include-1')
    const preview = () => sheet.getByRole('region', { name: '선택한 패널 배선' })
    const picker = () => sheet.getByTestId<HTMLSelectElement>('recipe-panel')
    const chooseFrom = (label: string, preset: string) => {
      const group = Array.from(picker().querySelectorAll('optgroup')).find(item => item.label === label)
      const option = Array.from(group?.querySelectorAll('option') ?? []).find(item => item.dataset.preset === preset)
      if (!option) throw new Error(`Panel unavailable in ${label}: ${preset}`)
      select('recipe-panel', option.value)
    }
    expect(picker().value).toBe('')
    const north = `${one.patch.name} (${one.templateId})`
    const south = `${two.patch.name} (${two.templateId})`
    const priceOptions = () => Array.from(picker().options).filter(o => o.dataset.preset === 'price')
    const label = (template: string) => priceOptions().find(o => o.dataset.template === template)?.textContent
    expect(label('north')).not.toBe(label('south'))
    chooseFrom(south, 'legal')
    expect(preview().dataset).toMatchObject({ template: 'south', preset: 'legal', connected: '3' })
    expect(preview().querySelector<HTMLElement>('[data-output]')?.dataset)
      .toMatchObject({ output: 'legal-end', kind: 'COMPARE' })
    fireEvent.click(within(preview()).getByText(/호출별 연결과 모델 순서/))
    expect(within(preview()).getByText('모델 순서 " audit "', { collapseWhitespace: false })).toBeTruthy()
    expect(within(preview()).getAllByText('작업공간 기본 순서')).toHaveLength(2)
    chooseFrom(south, 'price')
    expect(preview().dataset).toMatchObject({ template: 'south', preset: 'price', total: '3', connected: '2' })
    expect(preview().querySelector<HTMLElement>('[data-collector="price-answers"]')?.dataset)
      .toMatchObject({ connected: '1', minimum: '2' })
    expect(within(preview()).getByRole('alert')).toBeTruthy()
    expect(within(preview()).getByText(/연결 끊김/).closest('li')?.dataset.seat).toBe('price-right')
    expect(q('recipe-apply')).toHaveProperty('disabled', false)
    next.current = { ...initial, templates: [two, one] }
    await rack.send(patchbayChanged())
    expect(preview().dataset.template).toBe('south')
    next.current = { ...initial, templates: [one] }
    await rack.send(patchbayChanged())
    await waitFor(() => expect(q('recipe-apply')).toHaveProperty('disabled', true))
    expect(sheet.queryByRole('region', { name: '선택한 패널 배선' })).toBeNull()
    await waitFor(() => expect(priceOptions().map(o => o.dataset.template)).toEqual(['north']))
    expect(rack.transport.savePatch).not.toHaveBeenCalled()
    next.current = { ...initial, templates: [] }
    await rack.send(patchbayChanged())
    await waitFor(() => expect(q('recipe-panel')?.querySelector('option[data-template]')).toBeNull())
    expect(q('recipe-apply')).toHaveProperty('disabled', true)
    next.current = { ...initial, templates: [two, one] }
    await rack.send(patchbayChanged())
    await waitFor(() => expect(preview().dataset.template).toBe('south'))
    chooseFrom(north, 'price')
    expect(preview().dataset.template).toBe('north')
    expect(within(preview()).queryByRole('alert')).toBeNull()
    expect(within(preview()).queryByText(/연결 끊김/)).toBeNull()
    chooseFrom(south, 'legal')
    select('recipe-failure', 'keeper:auditor')
    click('recipe-apply')
    expect(rack.transport.savePatch).not.toHaveBeenCalled()
    await act(async () => { fireEvent.click(saveButton()) })
    const packet = parse(vi.mocked(rack.transport.savePatch).mock.calls[0]![1])
    expect(packet.patch).toMatchObject({ enabled: false, operator_authority: true, mounted: ['panel:legal'] })
    const selected = two.patch.utilities.filter(isPanelSeat).filter(seat => seat.panelPreset === 'legal')
    expect(packet.utilities).toMatchObject(selected.map(seat => ({ id: seat.id, preset: seat.panelPreset })))
    expect(packet.utilities).toContainEqual(expect.objectContaining({ id: 'legal-left', order: ' audit ' }))
    expect(packet.utilities).toContainEqual(expect.objectContaining({ kind: 'compare', instructions: 'south · legal' }))
    const internal = two.patch.cables.filter(c => selected.some(s => outJack('utility:' + s.id, 'fire') === c.fromJack))
    expect(packet.cables).toMatchObject([
      ...internal.map(c => ({ from: c.fromJack, to: c.toJack })),
      { from: board, to: 'panel:legal.in.deliberate' },
      { from: 'panel:legal.out.settled', to: 'keeper:coordinator.in.inbox' },
      { from: 'panel:legal.out.degraded', to: 'keeper:auditor.in.inbox' },
    ])
  })

  it('compares the entire edited revision and abandons a stale response, without applying it', async () => {
    const session = makeSignedInSession({ role: 'worker' })
    authSession.value = session
    let answer!: (value: Awaited<ReturnType<Rehearse>>) => void
    const pending = new Promise<Awaited<ReturnType<Rehearse>>>(resolve => { answer = resolve })
    const rehearse = vi.fn<Rehearse>().mockReturnValueOnce(pending)
    const transport = { ...makeMockTransport([]), rehearse }
    await mountRack(available(), { isAdmin: false, transport })
    await configure('01')
    select('recipe-mode', 'append')
    select('recipe-goal', 'pilot')
    select('recipe-to-0', 'keeper:auditor')
    select('recipe-guard-0', 'goal_phase')
    select('recipe-watch-0', 'pilot')
    click('recipe-include-1')
    click('recipe-include-2')
    click('recipe-trial')
    click('recipe-trial-run')
    const [account, request, signal] = rehearse.mock.calls[0]!
    expect(account).toBe(session.accountId)
    expect(request.expectedRevision).toBe('blank-original')
    const packet = parse(request.draftToml)
    expect(packet.patch).toMatchObject({ enabled: true })
    expect(packet.cables).toMatchObject([{ id: 'stored-cable' }, { from: submit, when: 'goal:pilot' }])
    expect(request.sample).toEqual({ from: submit, actor: null, goalId: 'pilot' })
    const changed = [...request.cableIds].find(id => id !== 'stored-cable')!
    const decision = (ask: DraftTrial): Rehearsal => readRehearsal({
      kind: 'rehearsed',
      sample: { from: submit, actor: ask.sample.actor, goal_id: 'pilot',
        effects: [{ kind: 'wake', cables: ['stored-cable'] }, { kind: 'gate_unread', cables: [changed] }] },
      without_goal: { from: submit, actor: ask.sample.actor, goal_id: null,
        effects: [{ kind: 'wake', cables: ['stored-cable'] }], skipped: [{ cable: changed, reason: 'goal_mismatch' }] },
    }, ask)
    select('recipe-trial-actor', 'coordinator')
    expect(signal.aborted).toBe(true)
    rehearse.mockImplementationOnce(async (_, ask) => ok(decision(ask)))
    await act(async () => { click('recipe-trial-run') })
    const report = q('recipe-trial-results')!
    expect(report.querySelector(`[data-cable="${changed}"] [data-skip="goal_mismatch"]`)).toBeTruthy()
    expect(report.querySelector(`[data-cable="${changed}"] [data-effect="gate_unread"]`)).toBeTruthy()
    select('recipe-trial-actor', '')
    await act(async () => { answer(ok(decision(request))) })
    expect(q('recipe-trial-results')).toBeNull()
    expect(transport.savePatch).not.toHaveBeenCalled()
    click('recipe-trial')
    expect(q('recipe-to-0')).toHaveProperty('value', 'keeper:auditor')
    expect(q('patchbay-unsaved-tag')).toBeNull()
  })

  it('tries a member approval against one Goal without contacting a tool or silently choosing a requester', async () => {
    authSession.value = makeSignedInSession()
    const from = outJack('group:builders', 'approval_requested')
    const initial = available()
    const snapshot: PatchbaySnapshot = {
      ...initial, availableTools: ['masc_transition', 'masc_claim'].map(toolName => ({ toolName, category: 'task', outPorts: [] })),
      groups: initial.groups.map(g => g.id === 'builders'
        ? { ...g, members: [{ name: 'coordinator', status: 'IDLE' as const }] } : g),
      outJacks: [...initial.outJacks, { jack: from, produced: true, exampleInput: 'member_approval', signalCases: [events.approval] }],
    }
    const rehearse = vi.fn<Rehearse>(async (_, ask) => {
      const event = { from, actor: 'coordinator', tool_name: 'masc_transition' }
      return ok(readRehearsal({
        kind: 'rehearsed', sample: { ...event, goal_id: 'pilot', effects: [{ kind: 'wake', cables: [...ask.cableIds] }] },
        without_goal: { ...event, goal_id: null, effects: [],
          skipped: [...ask.cableIds].map(cable => ({ cable, reason: 'goal_mismatch' })) },
      }, ask))
    })
    const transport = { ...makeMockTransport([]), rehearse }
    await mountRack(snapshot, { transport })
    const sheet = await configure('21')
    click('recipe-include-1')
    click('recipe-include-2')
    select('recipe-to-0', 'keeper:auditor')
    select('recipe-goal', 'pilot')
    click('recipe-trial')
    const member = sheet.getByLabelText<HTMLSelectElement>('승인을 요청한 그룹 멤버')
    expect([...member.options].map(o => o.value)).toEqual(['', 'coordinator'])
    expect(q('recipe-trial-run')).toHaveProperty('disabled', true)
    select('recipe-trial-tool', 'masc_transition')
    select('recipe-trial-actor', 'coordinator')
    expect(q('recipe-trial-goal')).toHaveProperty('value', 'pilot')
    await act(async () => { click('recipe-trial-run') })
    const ask = rehearse.mock.calls[0]![1]
    expect(ask.context).toBe('member_approval')
    expect(ask.sample).toEqual({ from, actor: 'coordinator', toolName: 'masc_transition', goalId: 'pilot' })
    expect(parse(ask.draftToml).cables).toMatchObject([{ from, to: inJack('keeper:auditor', 'inbox'), when: 'goal:pilot' }])
    expect(q('recipe-trial-results')?.querySelector('[data-effect="wake"]')).toBeTruthy()
    expect(q('recipe-trial-results')?.querySelector('[data-skip="goal_mismatch"]')).toBeTruthy()
    select('recipe-trial-tool', 'masc_claim')
    expect(q('recipe-trial-results')).toBeNull()
    expect(rehearse).toHaveBeenCalledTimes(1)
    // The same wiring against a server without skip evidence. An absent
    // goal in the comparison cannot, by itself, explain a non-delivery.
    rehearse.mockImplementationOnce(async (_, retry) => {
      const event = { from, actor: 'coordinator', tool_name: 'masc_claim', effects: [] }
      return ok(readRehearsal({
        kind: 'rehearsed', sample: { ...event, goal_id: 'pilot' }, without_goal: { ...event, goal_id: null },
      }, retry))
    })
    await act(async () => { click('recipe-trial-run') })
    expect(q('recipe-trial-results')?.querySelectorAll('[data-effect="none"]')).toHaveLength(2)
    expect(q('recipe-trial-results')?.querySelector('[data-skip]')).toBeNull()
    expect(transport.savePatch).not.toHaveBeenCalled()
  })

  it('requires the very same approval tool on both sides of a comparison', () => {
    const from = outJack('keeper:coordinator', 'approval_requested')
    const ask: DraftTrial = {
      patchId: 'example', draftToml: '', expectedRevision: null, context: 'approval',
      cableIds: new Set(['audit']), sample: { from, actor: null, goalId: 'pilot', toolName: 'masc_transition' },
    }
    const sample = { from, actor: null, tool_name: 'masc_transition', goal_id: 'pilot', effects: [] }
    const compare = { kind: 'rehearsed', sample, without_goal: { ...sample, goal_id: null } }
    expect(readRehearsal(compare, ask)).toMatchObject({ withoutGoal: { goalId: null, toolName: 'masc_transition' } })
    expect(() => readRehearsal({ ...compare, without_goal: { ...compare.without_goal, tool_name: 'masc_claim' } }, ask)).toThrow()
    expect(() => readRehearsal({ ...compare, sample: { ...sample, tool_name: 'masc_claim' } }, ask)).toThrow()
    expect(() => readRehearsal({ ...compare, without_goal: null }, ask)).toThrow()
  })

  it('keeps the verdict producer and result across live status updates without inventing a reviewer', async () => {
    authSession.value = makeSignedInSession()
    const first = available()
    const verdict = outJack('domain:verifier', 'verdict_approved')
    const initial = { ...first, outJacks: [...first.outJacks, { jack: verdict, produced: true, exampleInput: 'verdict' as const, signalCases: [events.accepted] }] }
    const next: { current: PatchbaySnapshot } = { current: initial }
    let finish!: (value: Awaited<ReturnType<Rehearse>>) => void
    const rehearse = vi.fn<Rehearse>().mockImplementation(() => new Promise<Awaited<ReturnType<Rehearse>>>(resolve => { finish = resolve }))
    const listener = await mountListening(initial, next, undefined, { rehearse })
    const sheet = await configure('55')
    for (const i of [0, 1, 3]) click(`recipe-include-${i}`)
    select('recipe-to-2', 'keeper:coordinator')
    click('recipe-trial')
    select('recipe-trial-goal', 'pilot')
    expect(q('recipe-trial-actor')).toBeNull()
    fireEvent.change(sheet.getByLabelText('작업한 Keeper'), { target: { value: 'coordinator' } })
    click('recipe-trial-run')
    const [, request, signal] = rehearse.mock.calls[0]!
    expect(request.sample).toEqual({ from: verdict, actor: null, producer: 'coordinator', goalId: 'pilot' })
    next.current = { ...initial, groups: initial.groups.map(group => ({
      ...group, members: group.members.map(member => ({ ...member, status: 'BUSY' as const })),
    })) }
    await listener.send(patchbayChanged())
    expect(signal.aborted).toBe(false)
    const sample = { from: verdict, actor: null, producer: 'coordinator', effects: [{ kind: 'wake', cables: [...request.cableIds] }] }
    await act(async () => finish(ok(readRehearsal({
      kind: 'rehearsed', sample: { ...sample, goal_id: 'pilot' }, without_goal: { ...sample, goal_id: null },
    }, request))))
    expect(q('recipe-trial-results')?.querySelector('[data-effect="wake"]')).toBeTruthy()
    next.current = initial
    await listener.send(patchbayChanged())
    expect(q('recipe-trial-actor')).toBeNull()
    expect(q('recipe-trial-producer')).toHaveProperty('value', 'coordinator')
    expect(q('recipe-trial-goal')).toHaveProperty('value', 'pilot')
    expect(q('recipe-trial-results')?.querySelector('[data-effect="wake"]')).toBeTruthy()
    expect(rehearse).toHaveBeenCalledTimes(1)
    select('recipe-trial-producer', '')
    expect(q('recipe-trial-results')).toBeNull()
  })

  it('wires the actual verdict Switch and keeps stalled rejections visible on both paths', async () => {
    const first = available()
    const verifier = (event: string) => outJack('domain:verifier', event)
    const verdicts = [
      { jack: verifier('all'), produced: true, signalCases: [events.accepted, events.rejected] },
      { jack: verifier('verdict_approved'), produced: true, exampleInput: 'verdict' as const, signalCases: [events.accepted] },
      { jack: verifier('verdict_rejected'), produced: true, exampleInput: 'verdict' as const, signalCases: [events.rejected] },
      { jack: verifier('verdict_stopped'), produced: true, exampleInput: 'verdict' as const, signalCases: [events.rejected] },
    ]
    const transport = makeMockTransport([])
    await mountRack({ ...first, outJacks: [...first.outJacks, ...verdicts] }, { transport })
    await configure('55')
    select('recipe-goal', 'pilot')
    select('recipe-to-0', 'group:reviewers')
    select('recipe-to-1', 'keeper:coordinator')
    select('recipe-to-2', 'group:builders')
    select('recipe-to-3', 'keeper:auditor')
    click('recipe-split')
    click('recipe-include-3')
    expect(q('recipe-apply')).toHaveProperty('disabled', true)
    click('recipe-include-3')
    click('recipe-apply')
    await act(async () => { fireEvent.click(saveButton()) })
    const packet = parse(vi.mocked(transport.savePatch).mock.calls[0]![1])
    expect(packet.utilities).toMatchObject([{ kind: 'switch', branches: ['ok=verdict:approved', 'fix=verdict:rejected'] }])
    const [utility] = packet.utilities as Array<{ id: string }>
    const address = `utility:${utility!.id}`
    expect(packet.cables).toEqual(expect.arrayContaining([
      expect.objectContaining({ from: verifier('all'), when: 'goal:pilot', to: inJack(address, 'trigger') }),
      expect.objectContaining({ from: verifier('verdict_stopped'), when: 'goal:pilot', to: inJack('keeper:coordinator', 'inbox') }),
      expect.objectContaining({ from: outJack(address, 'branch:ok'), when: 'any', exclude_actor: false, to: inJack('group:builders', 'dispatch_one') }),
      expect.objectContaining({ from: outJack(address, 'branch:fix'), when: 'any', to: inJack('keeper:auditor', 'inbox') }),
    ]))
    expect(packet.cables).not.toContainEqual(expect.objectContaining({ from: verifier('verdict_approved') }))
  })

  it('binds each side to its own cable ids and to one event including its producer and goal', () => {
    const ask: DraftTrial = {
      patchId: 'example', draftToml: '', expectedRevision: 'base', context: 'verdict',
      cableIds: new Set(['added']), beforeCableIds: new Set(['removed']),
      sample: { from: 'domain:verifier.out.verdict_rejected', actor: null, producer: 'author', goalId: 'pilot' },
    }
    const packet = (id: string) => ({ from: ask.sample.from, actor: null, producer: 'author', goal_id: 'pilot',
      effects: [{ kind: 'wake', cables: [id] }] })
    const before = packet('removed')
    const sample = packet('added')
    const good = { kind: 'compared', before, sample }
    const explanation = { cable: 'removed', reason: 'goal_mismatch' }
    const stopped = { ...before, effects: [], skipped: [explanation] }
    expect(readRehearsal({ ...good, before: stopped }, ask)).toMatchObject({ before: { skipped: [explanation] } })
    expect(readRehearsal(good, ask)).toMatchObject({ kind: 'compared', before: { effects: before.effects } })
    for (const result of [
      { ...good, before: sample }, { ...good, sample: before }, { ...good, before: { ...before, goal_id: null } },
      { ...good, before: { ...before, producer: 'other' } }, { ...good, sample: { ...sample, actor: 'other' } },
      { ...good, before: { ...before, skipped: [explanation] } }, // The same cable also woke a Keeper.
      { ...good, sample: { ...sample, effects: [], skipped: [explanation] } }, // Only the previous document has this cable.
      { ...good, before: { ...stopped, skipped: [explanation, explanation] } },
      { ...good, before: { ...stopped, skipped: [{ ...explanation, reason: 'unknown' }] } },
      { ...good, before: null }, { ...good, without_goal: null }, { ...good, kind: 'rehearsed' },
    ]) expect(() => readRehearsal(result, ask)).toThrow()
  })

  it('refuses a missing control run, swapped inputs and a result from another draft', () => {
    const ask: DraftTrial = {
      patchId: 'example', draftToml: '', expectedRevision: null, context: 'check',
      cableIds: new Set(['valid']), sample: { from: submit, actor: 'tester', goalId: 'rollout' },
    }
    const sample = { from: submit, actor: 'tester', goal_id: 'rollout', effects: [] }
    const other = { ...sample, goal_id: null }
    for (const comparison of [null, sample, { ...other, actor: 'changed' }, { ...other, producer: 'different' },
      { ...other, effects: [{ kind: 'wake', cables: ['someone-else'] }] },
      { ...other, effects: [{ kind: 'wake', cables: [] }] }]) {
      expect(() => readRehearsal({ kind: 'rehearsed', sample, without_goal: comparison }, ask)).toThrow()
    }
  })

  it('never uses a lost jack, a changed original or choices made in an earlier session', async () => {
    const initial = available()
    const next = { current: initial }
    const listener = await mountListening(initial, next)
    const sheet = await configure('01')
    select('recipe-mode', 'append')
    click('recipe-include-0')
    click('recipe-include-1')
    select('recipe-to-2', 'keeper:coordinator')
    expect(q('recipe-apply')).toHaveProperty('disabled', false)
    next.current = available(false)
    await listener.send(patchbayChanged())
    await waitFor(() => expect(q('recipe-apply')).toHaveProperty('disabled', true))
    const setup = sheet.getByRole('link', { name: /Add-on/ })
    expect(setup.getAttribute('href')).toBe('#' + ROUTE.lanesAddons)
    expect(setup.getAttribute('target')).toBe('_blank')
    next.current = { ...initial, patches: [{ ...initial.patches[0]!, revision: 'another' }] }
    await listener.send(patchbayChanged())
    await waitFor(() => expect(q('recipe-from-2')).toHaveProperty('disabled', false))
    expect(q('recipe-apply')).toHaveProperty('disabled', true)
    act(() => { bumpSessionEpoch() })
    expect(q('recipe-apply')).toBeNull()
    expect(listener.transport.savePatch).not.toHaveBeenCalled()
  })

  it('lets a read-only user inspect cases without a draft action', async () => {
    const transport = makeMockTransport([])
    await mountRack(available(), { canWrite: false, transport })
    click('pb-recipes-open')
    const sheet = await within(container).findByRole('dialog')
    click('recipe-more-filters')
    const filter = within(sheet).getByLabelText('모듈 분야와 기능')
    fireEvent.change(filter, { target: { value: '합의 대조' } })
    expect(q('recipe-01')).toBeTruthy()
    expect(q('recipe-64')).toBeNull()
    fireEvent.change(filter, { target: { value: 'axis/모델' } })
    expect(q('recipe-64')).toBeTruthy()
    expect(q('recipe-01')).toBeNull()
    fireEvent.change(filter, { target: { value: 'Add-on' } })
    expect(q('recipe-04')).toBeTruthy()
    fireEvent.change(filter, { target: { value: '그룹 검사' } })
    expect(q('recipe-25')).toBeTruthy()
    fireEvent.change(filter, { target: { value: '' } })
    const basis = within(sheet).getByLabelText('참고 자료')
    const availableOnly = within(sheet).getByLabelText('추천 출력 모두 있음')
    const noExtension = within(sheet).getByLabelText('확장 제안 없음')
    fireEvent.change(basis, { target: { value: 'company' } })
    expect(q('recipe-64')).toBeNull()
    expect(q('recipe-37')).toBeNull()
    expect(q('recipe-38')).toBeTruthy()
    click('recipe-55')
    expect(within(sheet).getByRole('link', { name: /GitLab/ }).getAttribute('href'))
      .toBe('https://handbook.gitlab.com/handbook/engineering/workflow/code-review/')
    fireEvent.click(noExtension)
    expect(q('recipe-01')).toBeNull()
    expect(q('recipe-55')).toBeTruthy()
    expect(q('recipe-64')).toBeNull()
    fireEvent.click(availableOnly)
    expect(q('recipe-55')).toBeNull()
    fireEvent.click(availableOnly)
    fireEvent.change(basis, { target: { value: 'research' } })
    expect(q('recipe-64')).toBeTruthy()
    expect(q('recipe-55')).toBeNull()
    fireEvent.change(basis, { target: { value: '' } })
    expect(q('recipe-55')).toBeTruthy()
    expect(q('recipe-01')).toBeNull()
    fireEvent.click(noExtension)
    fireEvent.change(basis, { target: { value: 'product' } })
    click('recipe-37')
    expect(within(sheet).getByRole('link', { name: /Microsoft Learn/ }).getAttribute('href'))
      .toBe('https://learn.microsoft.com/en-us/dynamics365/finance/accounts-payable/three-way-matching-policies')
    fireEvent.change(basis, { target: { value: 'none' } })
    expect(q('recipe-37')).toBeNull()
    expect(q('recipe-02')).toBeTruthy()
    fireEvent.click(within(sheet).getByRole('button', { name: '초기화' }))
    click('recipe-99')
    expect(q('recipe-99')?.getAttribute('aria-current')).toBe('true')
    expect(q('recipe-configure')).toBeNull()
    expect(q('recipe-wizard')).toBeNull()
    fireEvent(sheet, new Event('cancel', { cancelable: true }))
    expect(container.querySelector('dialog')).toBeNull()
    expect(transport.savePatch).not.toHaveBeenCalled()
  })

  it('keeps missing group checks out of the picker and follows registration and setup changes in place', async () => {
    const base = available(false)
    const offered = ['check_passed', 'check_failed', 'check_invalid', 'check_stopped'].map(port =>
      ({ jack: outJack('group:builders', port), produced: true, signalCases: [events.check] }))
    const initial = { ...base, outJacks: offered }
    const incomplete = { ...initial, refusedGroups: [{ idOrFile: 'qa', reason: 'invalid_toml', detail: 'not read' }] }
    const next: { current: PatchbaySnapshot } = { current: incomplete }
    const rack = await mountListening(incomplete, next)
    click('pb-recipes-open')
    const sheet = within(await within(container).findByRole('dialog'))
    fireEvent.click(await sheet.findByTestId('recipe-100'))
    const needs = () => sheet.getByRole('region', { name: '출력 준비 확인' })
    expect(within(needs()).getByRole('link', { name: /Add-on 설정/ }).getAttribute('href')).toBe('#' + ROUTE.lanesAddons)
    click('recipe-102')
    expect(within(needs()).getByRole('link').getAttribute('href')).toBe('#' + patchbayManualPath('events'))
    expect(within(needs()).getByRole('alert').textContent).toContain('설정 오류')
    expect(needs().textContent).not.toContain('검사를 등록한 그룹이 없습니다')
    click('recipe-wizard')
    expect(within(needs()).getByRole('alert')).toBeTruthy()
    click('setup-next')
    expect(q('recipe-from-0')).toHaveProperty('disabled', true)
    expect(sheet.getByText(/읽지 못한 그룹 설정이 있어/, { selector: '.pb-recipe-route p' })).toBeTruthy()
    click('setup-step-1')
    next.current = initial
    await rack.send(patchbayChanged())
    await waitFor(() => expect(within(needs()).queryByRole('alert')).toBeNull())
    expect(needs().textContent).toContain('검사를 등록한 그룹이 없습니다')
    click('setup-next')
    expect(q('recipe-from-0')).toHaveProperty('disabled', true)
    click('setup-step-1')
    const definition = { name: 'walk', runner: 'box', harnessSha256: 'e'.repeat(64), argv: ['test'], steps: ['visit'] }
    const refresh = async (timeoutSec: number | null) => {
      next.current = { ...initial, groups: base.groups.map(g => g.id === 'builders'
        ? { ...g, checks: [{ ...definition, timeoutSec }] } : g) }
      await rack.send(patchbayChanged())
    }
    await refresh(null)
    await waitFor(() => expect(needs().textContent).toContain('실행 설정이 비었습니다'))
    await refresh(30)
    await waitFor(() => expect(sheet.queryByRole('region', { name: '출력 준비 확인' })).toBeNull())
    click('setup-next')
    const from = q('recipe-from-0') as HTMLSelectElement
    expect(from.disabled).toBe(false)
    expect(from.value).toBe('')
    select('recipe-from-0', offered[0]!.jack)
    expect(from.value).toBe(offered[0]!.jack)
    expect(q('recipe-to-0')).toHaveProperty('value', '')
    expect(rack.transport.savePatch).not.toHaveBeenCalled()
  })

  it('pairs only offered outputs of one tool on request, keeping exclusions, different choices and recipients', async () => {
    const result = (name: string, port: string, produced = true) =>
      ({ jack: outJack('tool:' + name, port), produced, signalCases: [events.tool] })
    const first = result('appointments', 'succeeded')
    const counterpart = result('appointments', 'failed')
    const other = result('notices', 'failed')
    const initial = { ...available(), outJacks: [other, first, result('other', 'succeeded'),
      result('other', 'failed', false), counterpart] }
    const next: { current: PatchbaySnapshot } = { current: initial }
    const rack = await mountListening(initial, next)
    const sheet = await configure('103')
    const fill = () => sheet.queryByRole('button', { name: '실패 알림도 이 도구로 받기' })
    expect(sheet.getByRole('region', { name: '출력 준비 확인' }).textContent).toContain('도구 1개')
    click('recipe-include-0')
    click('recipe-include-1')
    select('recipe-to-2', 'keeper:coordinator')
    select('recipe-to-3', 'keeper:auditor')
    select('recipe-from-2', outJack('tool:other', 'succeeded'))
    expect(fill()).toBeNull()
    select('recipe-from-2', first.jack)
    click('recipe-include-3')
    expect(fill()).toBeNull()
    click('recipe-include-3')
    expect(q('recipe-from-3')).toHaveProperty('value', '')
    fireEvent.click(fill()!)
    expect(q('recipe-from-3')).toHaveProperty('value', counterpart.jack)
    expect(document.activeElement).toBe(q('recipe-from-2'))
    const warning = () => within(sheet.getByRole('region', { name: '출력 준비 확인' })).queryByRole('status')
    fireEvent.click(sheet.getByRole('button', { name: '+ 알림 추가' }))
    select('recipe-event-4', 'error')
    select('recipe-from-4', other.jack)
    expect(warning()).toBeNull()
    expect(q('recipe-from-3')).toHaveProperty('value', counterpart.jack)
    expect(q('recipe-from-4')).toHaveProperty('value', other.jack)
    click('recipe-include-4')
    select('recipe-from-3', other.jack)
    expect(fill()).toBeNull()
    expect(warning()).toBeTruthy()
    select('recipe-from-3', '')
    expect(warning()).toBeNull()
    next.current = { ...initial, outJacks: initial.outJacks.filter(out => out !== counterpart) }
    await rack.send(patchbayChanged())
    await waitFor(() => expect(fill()).toBeNull())
    expect(q('recipe-from-3')).toHaveProperty('value', '')
    next.current = initial
    await rack.send(patchbayChanged())
    await waitFor(() => expect(fill()).toBeTruthy())
    select('recipe-from-3', counterpart.jack)
    select('recipe-from-2', '')
    fireEvent.click(sheet.getByRole('button', { name: '성공 알림도 이 도구로 받기' }))
    expect(q('recipe-include-4')).toHaveProperty('checked', false)
    click('recipe-apply')
    expect(rack.transport.savePatch).not.toHaveBeenCalled()
    await act(async () => { fireEvent.click(saveButton()) })
    const packet = parse(vi.mocked(rack.transport.savePatch).mock.calls[0]![1])
    expect(packet.patch).toMatchObject({ enabled: false })
    expect(packet.cables).toMatchObject([
      { from: first.jack, to: inJack('keeper:coordinator', 'inbox') },
      { from: counterpart.jack, to: inJack('keeper:auditor', 'inbox') },
    ])
  })

  it('groups fan-out signals and only offers a Switch for actual workspace branches and a capable input', async () => {
    const transport = makeMockTransport([])
    await mountRack(available(false), { canWrite: false, transport })
    click('pb-recipes-open')
    const sheet = within(await within(container).findByRole('dialog'))
    await sheet.findByTestId('recipe-01')
    click('recipe-01')

    const map01 = sheet.getByTestId('recipe-wire-map')
    const groups01 = Array.from(map01.querySelectorAll<HTMLElement>('.pb-recipe-wire-group'))
    expect(groups01.map(g => g.dataset.signal)).toEqual(['submit', 'reviews'])

    const submitGroup = groups01[0]!
    expect(submitGroup.dataset.fanout).toBe('true')
    expect(submitGroup.dataset.ready).toBe('true')
    expect(submitGroup.querySelector('.pb-recipe-wire-pill')?.textContent).toBe('출력 1개')
    expect(Array.from(submitGroup.querySelectorAll('.pb-recipe-wire-role b'), el => el.textContent))
      .toEqual(['법무 검토', '재무 검토'])

    const reviewsGroup = groups01[1]!
    expect(reviewsGroup.dataset.fanout).toBeUndefined()
    expect(reviewsGroup.dataset.ready).toBe('false')
    expect(reviewsGroup.querySelector('.pb-recipe-wire-pill')?.textContent).toBe('출력 없음')
    expect(sheet.queryByTestId('recipe-switch-eligible')).toBeNull()

    // The recommendation alone cannot supply a missing workspace verdict.
    click('recipe-55')
    expect(sheet.queryByTestId('recipe-switch-eligible')).toBeNull()
    expect(transport.savePatch).not.toHaveBeenCalled()
  })

  it('offers a Switch only while the combined output and both workspace jacks are visible', async () => {
    const input = { jack: outJack('domain:verifier', 'all'), produced: true, signalCases: [events.accepted, events.rejected] }
    const pass = { jack: exampleOutput.pass, produced: true, signalCases: [events.accepted] }
    const reject = { jack: exampleOutput.reject, produced: true, signalCases: [events.rejected] }
    const initial = { ...available(), outJacks: [input, pass, { ...reject, jack: outJack('group:builders', 'verdict_rejected') }] }
    const next: { current: PatchbaySnapshot } = { current: initial }
    const rack = await mountListening(initial, next)
    click('pb-recipes-open')
    const sheet = within(await within(container).findByRole('dialog'))
    fireEvent.click(await sheet.findByTestId('recipe-55'))
    expect(q('recipe-switch-eligible')).toBeNull()
    next.current = { ...initial, outJacks: [input, pass, reject] }
    await rack.send(patchbayChanged())
    await waitFor(() => expect(q('recipe-switch-eligible')).toBeTruthy())
    next.current = { ...initial, outJacks: [{ ...input, signalCases: [events.accepted] }, pass, reject] }
    await rack.send(patchbayChanged())
    await waitFor(() => expect(q('recipe-switch-eligible')).toBeNull())
  })
})

// Check the selectable routes as graphs. Disabled or unbound input is covered by the live-rack cases.
it('can wire and trace every suggested route with a populated inventory', () => {
  const ports = recipePorts(['coordinator', 'auditor'])
  const withoutActor = new Set([
    exampleOutput.output, exampleOutput.acted, exampleOutput.reviews, exampleOutput.lineage, exampleOutput.idle,
    exampleOutput.pass, exampleOutput.reject, exampleOutput.stalled, exampleOutput.criteria,
  ])
  for (const recipe of recipes) {
    const routes = recipe.wires.map(([signal, role], key) => ({
      ...newRoute(key, role, signal, ports), target: ['group:builders', 'keeper:auditor', 'keeper:coordinator'][key % 3]!,
    }))
    const result = compose({ recipe, ports, routes, id: `test-${recipe.id}`, taken: [], panels: [],
      base: null, isAdmin: false, panel: null })
    if (!result.ok) throw new Error(`${recipe.id} · ${result.reason}`)
    const { patch } = result
    expect(patch.enabled).toBe(false)
    for (const row of routes) {
      const wave = traceSignalFlow(exampleOutput[row.signal], patch.cables, patch.utilities, { crossAsyncBoundaries: false })
      expect(parseOutJack(row.source)).not.toBeNull()
      const cable = patch.cables.find(c => c.fromJack === row.source && wave.reachedJacks.includes(c.toJack)
        && c.toJack === inJack(row.target, ports.targets.get(row.target)?.group ? 'dispatch_one' : 'inbox'))
      expect(cable && parseInJack(cable.toJack)).toBeTruthy()
      expect(cable?.excludeActor).toBe(!!ports.targets.get(row.target)?.group && !withoutActor.has(row.source))
    }
  }
})
