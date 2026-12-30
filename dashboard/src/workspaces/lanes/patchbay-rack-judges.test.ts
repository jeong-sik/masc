import { parse as parseToml } from 'smol-toml'
import { describe, expect, it, onTestFinished, vi } from 'vitest'
import { act, fireEvent, waitFor, within } from '@testing-library/react'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { validatePatchSlug } from '../../lib/patchbay-slug'
import {
  isPanelSeat,
  collectionInputs,
  removeUtilityFromPatch,
  renderPatchToml,
  type PatchbayCable,
  type PatchbayPatch,
  type PatchbayUtility,
  patchFromTemplate,
} from '../../patchbay/patchbay-model'
import { shippedPatchTemplates } from './patchbay-server-presets.test-fixture'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { makeSignedInSession } from '../../test-support/auth-session'
import { makeOrder, makeSettings, makeStep } from '../../test-support/model-settings'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import {
  armedStrip,
  blankRackSnapshot,
  container,
  makeAndReview,
  mountRack,
  openPresetMenu,
  setUpRack,
  startEditing,
  templateItem,
} from './patchbay-rack.test-fixture'
import { makeFixtureSnapshot } from './patchbay-snapshot.test-fixture'

describe('the model graph of a patch', () => {
  setUpRack()

  it('opens a template under its own id when the id is free, and under the next one when it is taken', () => {
    const template = makeAndReview()
    const first = patchFromTemplate(template, ['other'])
    expect(first.id).toBe('make-and-review')
    expect(first.enabled).toBe(false)
    expect(first.layout).toBeUndefined()
    // The text is this screen's rendering of the opened patch, not the template file's.
    expect(first.toml).toBe(renderPatchToml(first))
    expect(first.toml).toContain('from = "group:workers.out.verdict_approved"')
    expect(first.toml).not.toContain('the server')
    expect(patchFromTemplate(template, ['make-and-review']).id).toBe('make-and-review-1')
    expect(patchFromTemplate(template, ['make-and-review', 'make-and-review-1']).id).toBe('make-and-review-2')
    const fullLength = 'a'.repeat(64)
    const copied = patchFromTemplate({ ...template, templateId: fullLength }, [fullLength])
    expect(validatePatchSlug(copied.id)).toBe(true)
    expect(copied.id).not.toBe(fullLength)
    // A template file that is switched on still opens off: its modules are role seats.
    const on = patchFromTemplate({ ...template, patch: { ...template.patch, enabled: true } }, [])
    expect(on.enabled).toBe(false)
    expect(on.toml).toContain('enabled = false')
  })

  it('updates the affected collection as the user rewires a template and saves its external routing', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    const snapshot = blankRackSnapshot()
    const ordinary = makeAndReview().patch
    const fields = { branches: [], gate: null, panelPreset: 'workshop' }
    const modelSeat = { order: null, instructions: 'Review the request.', webTools: false, maxOutputTokens: null, timeoutS: null }
    const collector = { ...fields, kind: 'COLLECT', id: 'replies', minAnswered: 2 } as const
    const utilities: PatchbayUtility[] = [
      { ...fields, kind: 'PANEL_INPUT', id: 'input' },
      { ...fields, kind: 'MODEL', id: 'first', modelSeat },
      { ...fields, kind: 'MODEL', id: 'second',
        modelSeat: { ...modelSeat, order: 'second', maxOutputTokens: 512, timeoutS: 2.5 } },
      collector,
      { ...fields, kind: 'COMPARE', id: 'sources',
        modelSeat: { ...modelSeat, order: 'careful', webTools: true, instructions: 'Check the sources.' } },
      { ...fields, kind: 'MODEL', id: 'summary',
        modelSeat: { ...modelSeat, instructions: 'Report disagreements.' } },
      { ...fields, kind: 'PANEL_OUTPUT', id: 'output' },
    ]
    const edge = (id: string, fromJack: string, toJack: string): PatchbayCable =>
      ({ ...ordinary.cables[0]!, id, fromJack, toJack, excludeActor: false })
    const wire = (id: string, a: string, b: string) => edge(id, `utility:${a}.out.fire`, `utility:${b}.in.trigger`)
    const patch = { ...ordinary, id: 'panel-workshop', name: 'panel · workshop', operatorAuthority: true, utilities,
      mounted: ['panel:workshop'], cables: [
        edge('question-posted', 'board:panel-workshop.out.post_published', 'panel:workshop.in.deliberate'),
        edge('answer-settled', 'panel:workshop.out.settled', 'keeper:asker.in.inbox'),
        edge('answer-degraded', 'panel:workshop.out.degraded', 'keeper:asker.in.inbox'),
        wire('input-a', 'input', 'first'), wire('input-b', 'input', 'second'),
        wire('question', 'input', 'replies'), wire('a-first', 'first', 'replies'), wire('b-first', 'second', 'replies'),
        wire('collect-sources', 'replies', 'sources'), wire('sources-summary', 'sources', 'summary'),
        wire('summary-output', 'summary', 'output'),
      ],
    }
    expect(collectionInputs(collector, utilities, patch.cables)).toEqual({ answers: ['first', 'second'], original: true })
    expect(collectionInputs(collector, utilities, [...patch.cables].reverse()))
      .toEqual({ answers: ['second', 'first'], original: true })
    expect(collectionInputs(collector, utilities, patch.cables.filter(({ id }) => id !== 'question')))
      .toEqual({ answers: ['first', 'second'], original: false })
    // A second collection takes the comparison itself and one direct answer.
    // Neither the earlier collector's other answer nor its question is implicit.
    const second = { ...collector, id: 'handoff' }
    expect(collectionInputs(second, [...utilities, second], [
      ...patch.cables,
      wire('compare-to-handoff', 'sources', second.id),
      wire('first-to-handoff', 'first', second.id),
    ])).toEqual({ answers: ['sources', 'first'], original: false })
    await mountRack({ ...snapshot, templates: [{ templateId: patch.id, patch, groups: [], card: null }] }, { savedCalls })
    const click = async (selector: string) => {
      const el = container.querySelector(selector)
      expect(el).not.toBeNull()
      await act(async () => { fireEvent.click(el!) })
    }
    const jack = (address: string) => click(`[data-testid="pb-jack-${address}"]`)
    await openPresetMenu()
    await click('[data-testid="pb-template-panel-workshop"]')
    const minimum = () => within(container).getByLabelText('최소 응답 수')
    expect(minimum().getAttribute('aria-invalid')).toBe('false')
    const panelHit = '[data-testid="patchbay-cable-question-posted"] .pb-cable-hit'
    await click(panelHit)
    expect(container.querySelector('[data-caption-for="question-posted"]')?.textContent).toBe('심의 요청')
    expect(container.querySelector(panelHit)?.getAttribute('aria-label')).not.toContain('즉시 깨움')
    expect(container.querySelector('[data-testid="pb-wake-NOW"]')).toBeNull()
    await click('[data-testid="patchbay-cable-b-first"] .pb-cable-hit')
    expect(container.querySelector('[data-testid="pb-wake-AT_TICK"]')).toBeNull()
    await click('[data-testid="pb-cable-unplug"]')
    expect(minimum()).toHaveProperty('value', '2')
    expect(minimum().getAttribute('aria-invalid')).toBe('true')
    const warningId = minimum().getAttribute('aria-describedby')
    if (!warningId) throw new Error('The required count needs an explanation')
    expect(document.getElementById(warningId)?.getAttribute('role')).toBe('status')
    await act(async () => { fireEvent.input(minimum(), { target: { value: '1' } }) })
    expect(minimum().getAttribute('aria-invalid')).toBe('false')
    await act(async () => { fireEvent.input(minimum(), { target: { value: '2' } }) })
    expect(minimum().getAttribute('aria-invalid')).toBe('true')
    await jack('utility:second.out.fire')
    await jack('utility:replies.in.trigger')
    expect(minimum().getAttribute('aria-invalid')).toBe('false')
    await jack('panel:workshop.out.settled')
    await jack('addon:run1/wkbl.in.act:publish_card')
    await click('[data-testid="patchbay-save-btn"]')
    await waitFor(() => expect(savedCalls).toHaveLength(1))
    const { utilities: seats, cables } = parseToml(savedCalls[0]!.toml)
    expect(seats).toContainEqual({ id: 'first', kind: 'model', preset: 'workshop',
      instructions: 'Review the request.', web_tools: false })
    expect(seats).toContainEqual({ id: 'second', kind: 'model', preset: 'workshop',
      order: 'second', instructions: 'Review the request.', web_tools: false, max_output_tokens: 512, timeout_s: 2.5 })
    expect(seats).toContainEqual({ id: 'sources', kind: 'compare', preset: 'workshop',
      order: 'careful', instructions: 'Check the sources.', web_tools: true })
    expect(seats).toContainEqual({ id: 'summary', kind: 'model', preset: 'workshop',
      instructions: 'Report disagreements.', web_tools: false })
    expect(seats).toContainEqual({ id: 'replies', kind: 'collect', preset: 'workshop', min_answered: 2 })
    expect(cables).toContainEqual(expect.objectContaining({ from: 'utility:second.out.fire', to: 'utility:replies.in.trigger' }))
    expect(cables).toContainEqual(expect.objectContaining({ from: 'panel:workshop.out.settled', to: 'addon:run1/wkbl.in.act:publish_card' }))
  })

  const trioTemplate = () => {
    const trio = shippedPatchTemplates.find((template) => template.templateId === 'fusion-trio')
    if (!trio) throw new Error('No panel template to open')
    return trio
  }

  it('keeps the input and output together and lets an ordinary final call be removed', () => {
    const trio = trioTemplate().patch
    expect(removeUtilityFromPatch(trio, 'final').utilities.some((u) => u.id === 'final')).toBe(false)
    for (const id of ['input', 'output']) {
      expect(trio.utilities.some((u) => u.id === id)).toBe(true)
      expect(removeUtilityFromPatch(trio, id)).toBe(trio)
    }
  })

  it.each([false, true])('removes the shipped trio only after confirmation, with a second panel = %s', async (paired) => {
    const trio = trioTemplate().patch
    // The second panel shares the seat names and the board. Give it distinct module and cable IDs.
    const peerJack = (jack: string) => jack.replace('panel:trio.', 'panel:trio-b.').replace('utility:', 'utility:b-')
    const peerSeats = paired ? trio.utilities.filter(isPanelSeat).map((seat) => ({
      ...seat, panelPreset: 'trio-b', id: `b-${seat.id}`,
    })) : []
    const peerCables = paired ? trio.cables.map((cable) => ({
      ...cable, id: `b-${cable.id}`, fromJack: peerJack(cable.fromJack), toJack: peerJack(cable.toJack),
    })) : []
    const snapshot = makeFixtureSnapshot({ operatorAuthority: true })
    const ordinary = snapshot.patches[0]!
    const mixed = { bayId: 'mixed', title: 'Review', modules: ['utility:review-gate', 'walk:trio'] }
    const kept = { bayId: 'kept', title: 'Release', modules: ['utility:release-gate'] }
    const remaining: PatchbayPatch = {
      ...ordinary, enabled: false,
      mounted: ['keeper:asker', 'walk:trio', ...(paired ? ['panel:trio-b', 'utility:b-input'] : [])],
      bays: [mixed, kept],
      utilities: [...ordinary.utilities, ...peerSeats],
      cables: [...ordinary.cables, ...peerCables],
      walks: [{ id: 'trio', keeper: 'b-1', tools: [], memory: 'digest', review: null, instructions: 'Check changes.' }],
      judges: [{ id: 'post-check', order: null, instructions: 'Check the post.' }],
      outsideText: [{ keeper: 'b-1', writers: ['guest'], ask: ['runs_code'] }],
    }
    const expected = parseToml(renderPatchToml(remaining))
    const combined: PatchbayPatch = {
      ...remaining,
      mounted: [...trio.mounted!, 'utility:proposal', ...remaining.mounted!],
      bays: [
        { ...mixed, modules: ['panel:trio', ...mixed.modules, 'utility:input'] },
        { bayId: 'panel', title: 'Panel', modules: ['utility:final', 'utility:output'] },
        kept,
      ],
      utilities: [...trio.utilities, ...remaining.utilities],
      cables: [...trio.cables, ...remaining.cables],
    }
    const saved: Array<{ id: string; toml: string }> = []
    await mountRack({ ...snapshot, patches: [{ ...combined, toml: renderPatchToml(combined) }] }, { savedCalls: saved })
    const rack = within(container)
    const click = (el: Element) => act(async () => { fireEvent.click(el) })
    const seats = () => within(rack.getByTestId('pb-model-seats'))
    const name = 'trio 흐름 전체 삭제'
    const confirm = () => within(seats().getByRole('dialog', { name }))
    expect(seats().queryByRole('button', { name, hidden: true })).toBeNull()
    await startEditing(container)
    await click(rack.getByTestId('pb-model-seats').querySelector('summary')!)
    await act(async () => {
      fireEvent.input(within(rack.getByTestId('pb-model-flow-trio')).getByLabelText('모듈 ID'), { target: { value: 'new-reader' } })
    })
    await click(rack.getByTestId('pb-add-compare-trio'))
    await click(seats().getByRole('button', { name }))
    await click(confirm().getByRole('button', { name: '취소' }))
    expect(rack.getByTestId('pb-model-seat-new-reader')).toBeTruthy()
    expect(rack.getByTestId('pb-jack-panel:trio.in.deliberate')).toBeTruthy()
    await click(rack.getByTestId('pb-jack-utility:proposal.out.fire'))
    expect(armedStrip()).not.toBeNull()
    await click(seats().getByRole('button', { name }))
    await click(confirm().getByRole('button', { name: '흐름 전체 삭제' }))
    expect(armedStrip()).toBeNull()
    expect(rack.queryByTestId('pb-model-seat-new-reader')).toBeNull()
    expect(rack.queryByTestId('pb-jack-panel:trio.in.deliberate')).toBeNull()
    if (paired) {
      expect(seats().getByRole('button', { name: 'trio-b 흐름 전체 삭제' })).toBeTruthy()
      expect(rack.getByTestId('pb-jack-panel:trio-b.in.deliberate')).toBeTruthy()
    } else {
      expect(rack.queryByTestId('pb-model-flow-trio')).toBeNull()
      expect(rack.getByTestId('pb-add-flow')).toBeTruthy()
    }
    expect(saved).toEqual([])
    await click(rack.getByTestId('patchbay-save-btn'))
    expect(saved).toHaveLength(1)
    expect(saved[0]!.id).toBe(ordinary.id)
    expect(parseToml(saved[0]!.toml)).toEqual(expected)
  })

  it('does not offer operator model calls on an ordinary worker’s blank patch', async () => {
    await mountRack(blankRackSnapshot(), { isAdmin: false })
    expect(within(container).queryByTestId('pb-model-seats')).toBeNull()
  })

  it('requires confirmation before the last step of an incomplete flow takes its dock and cables with it', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const snapshot = blankRackSnapshot()
    const trio = trioTemplate().patch
    const keptBay = { bayId: 'shared', title: 'Shared', modules: ['panel:other'] }
    const kept: PatchbayPatch = {
      ...snapshot.patches[0]!, enabled: false, operatorAuthority: true,
      utilities: [{ id: 'separate', kind: 'PANEL_INPUT', panelPreset: 'other', gate: null, branches: [] }],
      mounted: ['panel:other'], bays: [keptBay],
    }
    const draft: PatchbayPatch = {
      ...kept,
      utilities: [...kept.utilities, ...trio.utilities.filter((u) => u.id === 'proposal' || u.id === 'answers')],
      mounted: ['panel:other', 'panel:trio', 'utility:proposal'],
      bays: [
        { ...keptBay, modules: ['panel:other', 'panel:trio'] },
        { bayId: 'model', title: 'Model', modules: ['utility:proposal'] },
      ],
      cables: trio.cables.filter((c) => c.id === 'proposal-to-answers'
        || c.fromJack.startsWith('panel:trio.') || c.toJack.startsWith('panel:trio.')),
    }
    const single = removeUtilityFromPatch(draft, 'answers')
    expect(removeUtilityFromPatch(single, 'proposal')).toBe(single)
    await mountRack({ ...snapshot, patches: [{ ...draft, toml: renderPatchToml(draft) }] }, { savedCalls: saved })
    await startEditing(container, 'all')
    const rack = within(container)
    const click = (el: Element) => act(async () => { fireEvent.click(el) })
    const remove = { name: '모듈과 연결 삭제' }
    const name = 'trio 흐름 전체 삭제'
    const confirm = () => within(rack.getByRole('dialog', { name }))
    await click(rack.getByTestId('pb-model-seats').querySelector('summary')!)
    await click(within(rack.getByTestId('pb-model-seat-answers')).getByRole('button', remove))
    const row = within(rack.getByTestId('pb-model-seat-proposal'))
    expect(row.queryByRole('button', remove)).toBeNull()
    expect(row.getByText(/마지막 모듈.*흐름 전체 삭제/)).toBeTruthy()
    const shelf = within(rack.getByTestId('pb-mod-util-proposal'))
    expect(shelf.queryByRole('button', { name: 'proposal 제거' })).toBeNull()
    await click(rack.getByRole('button', { name }))
    await click(confirm().getByRole('button', { name: '취소' }))
    expect(rack.getByTestId('pb-model-seat-proposal')).toBeTruthy()
    expect(rack.getByTestId('pb-jack-panel:trio.in.deliberate')).toBeTruthy()
    await click(rack.getByRole('button', { name }))
    await click(confirm().getByRole('button', { name: '흐름 전체 삭제' }))
    expect(rack.queryByTestId('pb-model-flow-trio')).toBeNull()
    expect(rack.queryByTestId('pb-jack-panel:trio.in.deliberate')).toBeNull()
    await click(rack.getByTestId('patchbay-save-btn'))
    await waitFor(() => expect(saved).toHaveLength(1))
    expect(parseToml(saved[0]!.toml)).toEqual(parseToml(renderPatchToml(kept)))
  })

  it('completes a disabled draft without replacing the existing input or its cable', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    const snapshot = blankRackSnapshot()
    const trio = trioTemplate().patch
    const partial = {
      ...snapshot.patches[0]!, enabled: false, operatorAuthority: true, mounted: ['panel:trio'],
      utilities: trio.utilities.filter((u) => u.id === 'input' || u.id === 'proposal'),
      cables: trio.cables.filter((c) => c.id === 'input-to-proposal'),
    }
    await mountRack({ ...snapshot, patches: [partial] }, { savedCalls: saved })
    await startEditing(container)
    const rack = within(container)
    await act(async () => { fireEvent.click(rack.getByTestId('pb-model-seats').querySelector('summary')!) })
    await act(async () => { fireEvent.click(rack.getByTestId('pb-complete-flow-trio')) })
    expect(rack.queryByTestId('pb-complete-flow-trio')).toBeNull()
    await act(async () => { fireEvent.click(rack.getByTestId('pb-jack-utility:proposal.out.fire')) })
    await act(async () => { fireEvent.click(rack.getByTestId('pb-jack-utility:output-1.in.trigger')) })
    await act(async () => { fireEvent.click(rack.getByTestId('patchbay-save-btn')) })
    const { patch, utilities, cables } = parseToml(saved[0]!.toml)
    expect(patch).toMatchObject({ mounted: ['panel:trio'], enabled: false })
    expect(utilities).toEqual([
      { id: 'input', kind: 'panel_input', preset: 'trio' },
      expect.objectContaining({ id: 'proposal', kind: 'model', preset: 'trio' }),
      { id: 'output-1', kind: 'panel_output', preset: 'trio' },
    ])
    expect(cables).toEqual([
      expect.objectContaining({ from: 'utility:input.out.fire', to: 'utility:proposal.in.trigger' }),
      expect.objectContaining({ from: 'utility:proposal.out.fire', to: 'utility:output-1.in.trigger' }),
    ])
  })

  it.each([false, true])('creates a flow in a blank patch, with collection and comparison = %s', async (compare) => {
    const saved: Array<{ id: string; toml: string }> = []
    await mountRack(blankRackSnapshot(), { savedCalls: saved })
    const rack = within(container)
    const click = (element: Element) => act(async () => { fireEvent.click(element) })
    const press = (id: string) => click(rack.getByTestId(id))
    const write = (field: HTMLElement, value: string) => act(async () => { fireEvent.input(field, { target: { value } }) })
    const wire = async (from: string, to: string) => {
      await press(`pb-jack-utility:${from}.out.fire`)
      await press(`pb-jack-utility:${to}.in.trigger`)
    }
    await click(rack.getByTestId('pb-model-seats').querySelector('summary')!)
    await write(rack.getByLabelText('흐름 ID'), 'manual')
    await press('pb-add-flow')
    expect(rack.getByTestId('pb-jack-panel:manual.in.deliberate')).toBeTruthy()
    const editor = within(rack.getByTestId('pb-model-flow-manual'))
    const moduleId = editor.getByLabelText('모듈 ID')
    const step = (id: string) => within(editor.getByTestId(`pb-model-seat-${id}`))
    const add = async (id: string, kind: 'model' | 'collect' | 'compare', instructions?: string) => {
      await write(moduleId, id)
      await press(`pb-add-${kind}-manual`)
      if (instructions) await write(step(id).getByTestId('pb-judge-instructions'), instructions)
    }
    await add('draft', 'model', 'Draft an answer.')
    await write(moduleId, 'draft')
    expect(editor.getByTestId('pb-add-compare-manual')).toHaveProperty('disabled', true)
    await wire('input-1', 'draft')
    if (compare) {
      await add('other', 'model', 'Assess cost.')
      await add('bundle', 'collect')
      await add('check', 'compare', 'Check the calculation.')
      await wire('input-1', 'other')
      await wire('input-1', 'bundle')
      await wire('draft', 'bundle')
      await wire('other', 'bundle')
      await wire('bundle', 'check')
      const minimum = step('bundle').getByLabelText('최소 응답 수')
      await write(minimum, '0')
      await press('patchbay-save-btn')
      expect(saved).toEqual([])
      await write(minimum, '2')
      expect(minimum.getAttribute('aria-invalid')).toBe('false')
      await click(step('other').getByRole('button', { name: '모듈과 연결 삭제' }))
      expect(minimum.getAttribute('aria-invalid')).toBe('true')
      await write(minimum, '1')
      await wire('check', 'output-1')
    } else {
      await wire('draft', 'output-1')
    }
    await press('patchbay-save-btn')
    await waitFor(() => expect(saved).toHaveLength(1))
    const { patch, utilities, cables } = parseToml(saved[0]!.toml)
    expect(patch).toMatchObject({ mounted: ['panel:manual'], operator_authority: true })
    expect(utilities).toEqual([
      { id: 'input-1', kind: 'panel_input', preset: 'manual' },
      { id: 'output-1', kind: 'panel_output', preset: 'manual' },
      { id: 'draft', kind: 'model', preset: 'manual', instructions: 'Draft an answer.', web_tools: false },
      ...(compare ? [
        { id: 'bundle', kind: 'collect', preset: 'manual', min_answered: 1 },
        { id: 'check', kind: 'compare', preset: 'manual', instructions: 'Check the calculation.', web_tools: false },
      ] : []),
    ])
    const link = (a: string, b: string) => expect.objectContaining({
      from: `utility:${a}.out.fire`, to: `utility:${b}.in.trigger`,
    })
    expect(cables).toEqual([
      link('input-1', 'draft'),
      ...(compare ? [link('input-1', 'bundle'), link('draft', 'bundle'), link('bundle', 'check')] : []),
      link(compare ? 'check' : 'draft', 'output-1'),
    ])
  })

  it('edits the shipped trio in a separate draft and keeps its current values after a refused save', async () => {
    const trio = trioTemplate()
    const originalSeats = structuredClone(trio.patch.utilities)
    const saved: Array<{ id: string; toml: string }> = []
    resetRelayEnvironmentForTest()
    onTestFinished(() => {
      resourceCache.clearAll()
      resetAuthStateForTests()
      resetRelayEnvironmentForTest()
    })
    authSession.value = makeSignedInSession({ role: 'admin' })
    const chosen = ' research '
    const orders = ['main', 'research', chosen].map((name) => makeOrder(name, [makeStep('example', 'review')]))
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      if (parseGraphqlRequest(input, init)?.op !== 'modelsScreenQuery') return new Response('{}', { status: 503 })
      return new Response(JSON.stringify({ data: { modelSettings: makeSettings({ orders }) } }),
        { status: 200, headers: { 'content-type': 'application/json' } })
    })
    await mountRack({ ...blankRackSnapshot(), templates: [trio], patches: [{ ...trio.patch, revision: 'first-copy' }] }, { savedCalls: saved })
    const rack = within(container)
    expect(rack.getByTestId('pb-model-seats').querySelector('textarea')).toBeNull()
    await openPresetMenu()
    await act(async () => { fireEvent.click(templateItem(trio.templateId)!) })
    await act(async () => { fireEvent.click(rack.getByTestId('pb-model-seats').querySelector('summary')!) })
    const panel = within(rack.getByTestId('pb-model-seat-proposal'))
    const answers = within(rack.getByTestId('pb-model-seat-answers'))
    const final = within(rack.getByTestId('pb-model-seat-final'))
    const order = panel.getByTestId('pb-judge-order')
    await waitFor(() => expect(order.querySelector(`option[value="${chosen}"]`)).not.toBeNull())
    const save = () => act(async () => { fireEvent.click(rack.getByTestId('patchbay-save-btn')) })
    const write = (field: HTMLElement, value: string) => act(async () => { fireEvent.input(field, { target: { value } }) })
    await act(async () => { fireEvent.change(order, { target: { value: chosen } }) })
    const prompt = panel.getByTestId('pb-judge-instructions')
    await write(prompt, '  ')
    await save()
    expect(saved).toEqual([])
    await write(prompt, 'Check the cited evidence.')
    const timeout = panel.getByLabelText('답을 기다리는 시간(초)')
    await write(timeout, '0')
    await save()
    expect(saved).toEqual([])
    await write(timeout, '12.5')
    await write(panel.getByLabelText('최대 출력 토큰 수'), '400')
    await act(async () => { fireEvent.click(panel.getByLabelText('웹 검색과 읽기')) })
    await write(answers.getByLabelText('최소 응답 수'), '2')
    await write(final.getByTestId('pb-judge-instructions'), 'Keep the dissenting answer.')
    await save()
    expect(saved[0]?.id).toBe('fusion-trio-1')
    const { utilities, patch } = parseToml(saved[0]!.toml)
    expect(patch).toMatchObject({ enabled: false, operator_authority: true })
    expect(utilities).toContainEqual(expect.objectContaining({
      id: 'proposal', order: chosen, instructions: 'Check the cited evidence.', web_tools: true, max_output_tokens: 400, timeout_s: 12.5,
    }))
    expect(utilities).toContainEqual(expect.objectContaining({
      id: 'final', kind: 'model', instructions: 'Keep the dissenting answer.',
    }))
    expect(utilities).toContainEqual({ id: 'answers', kind: 'collect', preset: 'trio', min_answered: 2 })
    expect(utilities).toContainEqual({ id: 'brief', kind: 'collect', preset: 'trio', min_answered: 1 })
    expect(trio.patch.utilities).toEqual(originalSeats)
  })
})
