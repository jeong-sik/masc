import { act, fireEvent, waitFor, within } from '@testing-library/react'
import { parse } from 'smol-toml'
import { describe, expect, it, vi } from 'vitest'
import { bumpSessionEpoch } from '../../core/auth'
import { inJack, outJack } from '../../lib/patchbay-address'
import { parseInJack, parseOutJack, type PatchbaySnapshot } from '../../patchbay/patchbay-model'
import { ROUTE } from '../../routes/paths'
import { shippedPatchTemplates } from './patchbay-server-presets.test-fixture'
import {
  blankRackSnapshot, container, makeMockTransport, mountListening, mountRack,
  patchbayChanged, patchSelect, q, saveButton, setUpRack, storedWithCable,
} from './patchbay-rack.test-fixture'
import { traceSignalFlow } from './patchbay-signal-flow'
import { recipes } from './recipes/catalog'
import { indexPorts } from './recipes/ports'
import { compose, newRoute } from './recipes/wiring'

const submit = outJack('domain:tasks', 'task_submitted')
const change = outJack('addon:contracts/joint-review', 'review_state')
const board = outJack('board:requests', 'post_published')

function available(withReview = true): PatchbaySnapshot {
  return {
    ...storedWithCable(), templates: shippedPatchTemplates, configuredKeeperNames: ['coordinator', 'auditor'],
    outJacks: [
      { jack: submit, produced: true }, { jack: board, produced: true }, { jack: outJack('goal:pilot', 'executing'), produced: true },
      { jack: change, produced: withReview }, { jack: outJack('tool:masc_lane_act', 'failed'), produced: true },
      { jack: outJack('board:requests', 'comment_published'), produced: true },
    ],
  }
}

function click(id: string) {
  fireEvent.click(within(container).getByTestId(id))
}

function select(id: string, value: string) {
  fireEvent.change(within(container).getByTestId(id), { target: { value } })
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
    expect(within(q('recipe-apply')!.closest('dialog')!).queryByRole('link')).toBeNull()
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
    fireEvent.click(first.getByLabelText('쉬는 멤버가 없으면 건너뛰기'))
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
        gate: 'group_has_idle:builders', exclude_actor: true, when: 'goal:pilot' }),
      expect.objectContaining({ from: submit, to: inJack('group:reviewers', 'dispatch_one') }),
    ])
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
    select('recipe-panel', 'fusion-trio')
    select('recipe-to-0', 'keeper:coordinator')
    click('recipe-include-1')
    click('recipe-apply')
    expect(patchSelect().value).toBe('recipe-64')
    await configure('01')
    select('recipe-to-0', 'group:builders')
    click('recipe-include-1')
    click('recipe-include-2')
    click('recipe-apply')
    expect(q('patchbay-unsaved-ask')).toBeTruthy()
    click('patchbay-unsaved-cancel')
    expect(patchSelect().value).toBe('recipe-64')
    expect(transport.savePatch).not.toHaveBeenCalled()
    await act(async () => { fireEvent.click(saveButton()) })
    const packet = parse(vi.mocked(transport.savePatch).mock.calls[0]![1])
    expect(packet.patch).toMatchObject({ enabled: false, operator_authority: true })
    expect(packet.cables).toEqual(expect.arrayContaining([
      expect.objectContaining({ from: board, to: inJack('fusion:trio', 'deliberate') }),
      ...['settled', 'degraded'].map(port => expect.objectContaining({
        from: outJack('fusion:trio', port), to: inJack('keeper:coordinator', 'inbox'),
      })),
    ]))
    expect(packet.utilities).toContainEqual(expect.objectContaining({ kind: 'fusion_final', preset: 'trio' }))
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
    const setup = sheet.getByRole('link')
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
    click('recipe-99')
    expect(q('recipe-99')?.getAttribute('aria-current')).toBe('true')
    expect(q('recipe-configure')).toBeNull()
    fireEvent(sheet, new Event('cancel', { cancelable: true }))
    expect(container.querySelector('dialog')).toBeNull()
    expect(transport.savePatch).not.toHaveBeenCalled()
  })
})

// Check the selectable routes as graphs. Disabled or unbound input is covered by the live-rack cases.
it('can wire and trace every suggested route with a populated inventory', () => {
  const inventory = available()
  const qa = { ...inventory.groups[0]!, checks: [{ name: 'qa', runner: null, harnessSha256: null,
    timeoutSec: null, argv: ['check'], steps: ['page'] }] }
  const offer = (address: string, ...names: string[]) => names.map(port => ({ jack: outJack(address, port), produced: true }))
  const ports = indexPorts({
    ...blankRackSnapshot(), groups: [qa], configuredKeeperNames: inventory.configuredKeeperNames,
    outJacks: [
      ...inventory.outJacks,
      ...offer('board:requests', 'upvoted'),
      ...offer('domain:tasks', 'task_created', 'task_done', 'task_cancelled'),
      ...offer('domain:verifier', 'verdict_approved', 'verdict_rejected', 'verdict_stopped'),
      ...offer('goal:pilot', 'blocked', 'completed', 'criterion_reviewed', 'awaiting_confirmation'),
      ...offer('group:builders', 'all_idle', 'check_passed', 'check_failed', 'check_stopped', 'check_invalid',
        'approval_requested', 'approval_approved', 'approval_rejected'),
      ...offer('tool:masc_transition', 'succeeded'),
      ...offer('addon:work/export', 'received', 'action_completed:report'),
    ],
  })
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
      const wave = traceSignalFlow(row.source, patch.cables, patch.utilities, { crossAsyncBoundaries: false })
      expect(parseOutJack(row.source)).not.toBeNull()
      const cable = patch.cables.find(c => c.fromJack === row.source && wave.reachedJacks.includes(c.toJack)
        && c.toJack === inJack(row.target, ports.targets.get(row.target)?.group ? 'dispatch_one' : 'inbox'))
      expect(cable && parseInJack(cable.toJack)).toBeTruthy()
      expect(cable?.excludeActor).toBe(!!ports.targets.get(row.target)?.group)
    }
  }
})
