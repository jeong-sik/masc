import { parse as parseToml } from 'smol-toml'
import { describe, expect, it, onTestFinished, vi } from 'vitest'
import { act, fireEvent, waitFor, within } from '@testing-library/react'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { validatePatchSlug } from '../../lib/patchbay-slug'
import {
  isFusionSeat,
  panelAnswerCapacity,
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

describe('the panel and judges of a patch', () => {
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

  it('edits the seat wiring of a template and saves its panel, judges and external result together', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    const snapshot = blankRackSnapshot()
    const ordinary = makeAndReview().patch
    const fields = { branches: [], gate: null, fusionPreset: 'workshop' }
    const modelSeat = { order: null, instructions: 'Review the request.', webTools: false, maxOutputTokens: null, timeoutS: null }
    const utilities: PatchbayUtility[] = [
      { ...fields, kind: 'FUSION_INPUT', id: 'input' },
      { ...fields, kind: 'FUSION_PANEL', id: 'panel-1', fusionMember: 'review-one', modelSeat },
      { ...fields, kind: 'FUSION_PANEL', id: 'panel-2', fusionMember: 'review-two',
        modelSeat: { ...modelSeat, order: 'second', maxOutputTokens: 512, timeoutS: 2.5 } },
      { ...fields, kind: 'FUSION_JUDGE', id: 'judge-1', fusionMember: 'left',
        modelSeat: { ...modelSeat, order: 'careful', webTools: true, instructions: 'Check the sources.' } },
      { ...fields, kind: 'FUSION_FINAL', id: 'final-judge',
        modelSeat: { ...modelSeat, instructions: 'Report disagreements.', minAnswered: 2 } },
      { ...fields, kind: 'FUSION_OUTPUT', id: 'output' },
    ]
    const edge = (id: string, fromJack: string, toJack: string): PatchbayCable =>
      ({ ...ordinary.cables[0]!, id, fromJack, toJack, excludeActor: false })
    const wire = (id: string, a: string, b: string) => edge(id, `utility:${a}.out.fire`, `utility:${b}.in.trigger`)
    const patch = { ...ordinary, id: 'fusion-workshop', name: 'Fusion · workshop', operatorAuthority: true, utilities,
      mounted: ['fusion:workshop'], cables: [
        edge('question-posted', 'board:fusion-workshop.out.post_published', 'fusion:workshop.in.deliberate'),
        edge('answer-settled', 'fusion:workshop.out.settled', 'keeper:asker.in.inbox'),
        edge('answer-degraded', 'fusion:workshop.out.degraded', 'keeper:asker.in.inbox'),
        wire('input-a', 'input', 'panel-1'), wire('input-b', 'input', 'panel-2'),
        wire('a-first', 'panel-1', 'judge-1'), wire('b-first', 'panel-2', 'judge-1'),
        wire('first-final', 'judge-1', 'final-judge'), wire('final-output', 'final-judge', 'output'),
      ],
    }
    const connectedWithout = (removed: string) => panelAnswerCapacity(
      'workshop', utilities, patch.cables.filter(({ id }) => id !== removed),
    )
    expect(connectedWithout('input-b')).toEqual({ total: 2, connected: 1 })
    expect(connectedWithout('first-final')).toEqual({ total: 2, connected: 0 })
    expect(connectedWithout('final-output')).toEqual({ total: 2, connected: 0 })
    expect(panelAnswerCapacity('workshop', utilities, [
      ...patch.cables, wire('a-direct', 'panel-1', 'final-judge'),
    ])).toEqual({ total: 2, connected: 2 })
    await mountRack({ ...snapshot, templates: [{ templateId: patch.id, patch, groups: [], card: null }] }, { savedCalls })
    const click = async (selector: string) => {
      const el = container.querySelector(selector)
      expect(el).not.toBeNull()
      await act(async () => { fireEvent.click(el!) })
    }
    const jack = (address: string) => click(`[data-testid="pb-jack-${address}"]`)
    await openPresetMenu()
    await click('[data-testid="pb-template-fusion-workshop"]')
    const minimum = () => within(container).getByLabelText('심의에 필요한 답')
    expect(minimum().getAttribute('aria-invalid')).toBe('false')
    const fusionHit = '[data-testid="patchbay-cable-question-posted"] .pb-cable-hit'
    await click(fusionHit)
    expect(container.querySelector('[data-caption-for="question-posted"]')?.textContent).toBe('심의 요청')
    expect(container.querySelector(fusionHit)?.getAttribute('aria-label')).not.toContain('즉시 깨움')
    expect(container.querySelector('[data-testid="pb-wake-NOW"]')).toBeNull()
    await click('[data-testid="patchbay-cable-b-first"] .pb-cable-hit')
    expect(container.querySelector('[data-testid="pb-wake-AT_TICK"]')).toBeNull()
    await click('[data-testid="pb-cable-unplug"]')
    expect(minimum()).toHaveProperty('value', '2')
    expect(minimum().getAttribute('aria-invalid')).toBe('true')
    const warningId = minimum().getAttribute('aria-describedby')
    if (!warningId) throw new Error('The required count needs an explanation')
    expect(document.getElementById(warningId)?.getAttribute('role')).toBe('status')
    await act(async () => { fireEvent.change(minimum(), { target: { value: '1' } }) })
    expect(minimum().getAttribute('aria-invalid')).toBe('false')
    await act(async () => { fireEvent.change(minimum(), { target: { value: '2' } }) })
    expect(minimum().getAttribute('aria-invalid')).toBe('true')
    await jack('utility:panel-2.out.fire')
    await jack('utility:final-judge.in.trigger')
    expect(minimum().getAttribute('aria-invalid')).toBe('false')
    expect(minimum().hasAttribute('aria-describedby')).toBe(false)
    expect(document.getElementById(warningId)).toBeNull()
    await jack('fusion:workshop.out.settled')
    await jack('addon:run1/wkbl.in.act:publish_card')
    await click('[data-testid="patchbay-save-btn"]')
    await waitFor(() => expect(savedCalls).toHaveLength(1))
    const { utilities: seats, cables } = parseToml(savedCalls[0]!.toml)
    expect(seats).toContainEqual({ id: 'panel-1', kind: 'fusion_panel', preset: 'workshop', seat: 'review-one',
      instructions: 'Review the request.', web_tools: false })
    expect(seats).toContainEqual({ id: 'panel-2', kind: 'fusion_panel', preset: 'workshop', seat: 'review-two',
      order: 'second', instructions: 'Review the request.', web_tools: false, max_output_tokens: 512, timeout_s: 2.5 })
    expect(seats).toContainEqual({ id: 'judge-1', kind: 'fusion_judge', preset: 'workshop', seat: 'left',
      order: 'careful', instructions: 'Check the sources.', web_tools: true })
    expect(seats).toContainEqual({ id: 'final-judge', kind: 'fusion_final', preset: 'workshop',
      instructions: 'Report disagreements.', web_tools: false, min_answered: 2 })
    expect(cables).toContainEqual(expect.objectContaining({ from: 'utility:panel-2.out.fire', to: 'utility:final-judge.in.trigger' }))
    expect(cables).not.toContainEqual(expect.objectContaining({ from: 'utility:panel-2.out.fire', to: 'utility:judge-1.in.trigger' }))
    expect(cables).toContainEqual(expect.objectContaining({ from: 'fusion:workshop.out.settled', to: 'addon:run1/wkbl.in.act:publish_card' }))
  })

  const trioTemplate = () => {
    const trio = shippedPatchTemplates.find((template) => template.templateId === 'fusion-trio')
    if (!trio) throw new Error('No panel template to open')
    return trio
  }

  it('keeps a panel’s input, final judge and output when asked to remove one on its own', () => {
    const trio = trioTemplate().patch
    for (const id of ['input', 'final-judge', 'output']) {
      expect(trio.utilities.some((u) => u.id === id)).toBe(true)
      expect(removeUtilityFromPatch(trio, id)).toBe(trio)
    }
  })

  it.each([false, true])('removes the shipped trio only after confirmation, with a second panel = %s', async (paired) => {
    const trio = trioTemplate().patch
    // The second panel shares the seat names and the board. Give it distinct module and cable IDs.
    const peerJack = (jack: string) => jack.replace('fusion:trio.', 'fusion:trio-b.').replace('utility:', 'utility:b-')
    const peerSeats = paired ? trio.utilities.filter(isFusionSeat).map((seat) => ({
      ...seat, fusionPreset: 'trio-b', id: `b-${seat.id}`,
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
      mounted: ['keeper:asker', 'walk:trio', ...(paired ? ['fusion:trio-b', 'utility:b-input'] : [])],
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
      mounted: [...trio.mounted!, 'utility:panel-1', ...remaining.mounted!],
      bays: [
        { ...mixed, modules: ['fusion:trio', ...mixed.modules, 'utility:input'] },
        { bayId: 'panel', title: 'Panel', modules: ['utility:final-judge', 'utility:output'] },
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
    const name = 'trio 패널 전체 삭제'
    const confirm = () => within(seats().getByRole('dialog', { name }))
    expect(seats().queryByRole('button', { name, hidden: true })).toBeNull()
    await startEditing(container)
    await click(rack.getByTestId('pb-model-seats').querySelector('summary')!)
    await click(rack.getByTestId('pb-add-judge-trio'))
    await click(seats().getByRole('button', { name }))
    await click(confirm().getByRole('button', { name: '취소' }))
    expect(rack.getByTestId('pb-model-seat-judge-1')).toBeTruthy()
    expect(rack.getByTestId('pb-jack-fusion:trio.in.deliberate')).toBeTruthy()
    await click(rack.getByTestId('pb-jack-utility:panel-1.out.fire'))
    expect(armedStrip()).not.toBeNull()
    await click(seats().getByRole('button', { name }))
    await click(confirm().getByRole('button', { name: '패널 전체 삭제' }))
    expect(armedStrip()).toBeNull()
    expect(rack.queryByTestId('pb-model-seat-judge-1')).toBeNull()
    expect(rack.queryByTestId('pb-jack-fusion:trio.in.deliberate')).toBeNull()
    if (paired) {
      expect(seats().getByRole('button', { name: 'trio-b 패널 전체 삭제' })).toBeTruthy()
      expect(rack.getByTestId('pb-jack-fusion:trio-b.in.deliberate')).toBeTruthy()
    } else {
      expect(rack.queryByTestId('pb-model-seats')).toBeNull()
    }
    expect(saved).toEqual([])
    await click(rack.getByTestId('patchbay-save-btn'))
    expect(saved).toHaveLength(1)
    expect(saved[0]!.id).toBe(ordinary.id)
    expect(parseToml(saved[0]!.toml)).toEqual(expected)
  })

  it('adds and wires another panel member and a first judge on the shipped trio', async () => {
    const saved: Array<{ id: string; toml: string }> = []
    await mountRack({ ...blankRackSnapshot(), templates: [trioTemplate()] }, { savedCalls: saved })
    const rack = within(container)
    const press = (id: string) => act(async () => { fireEvent.click(rack.getByTestId(id)) })
    const write = (field: HTMLElement, value: string) => act(async () => { fireEvent.input(field, { target: { value } }) })
    const wire = async (from: string, to: string) => {
      await press(`pb-jack-utility:${from}.out.fire`)
      await press(`pb-jack-utility:${to}.in.trigger`)
    }
    await openPresetMenu()
    await press('pb-template-fusion-trio')
    await act(async () => { fireEvent.click(rack.getByTestId('pb-model-seats').querySelector('summary')!) })
    await press('pb-add-panel-trio')
    await press('pb-add-judge-trio')
    const seat = (id: string) => within(rack.getByTestId(`pb-model-seat-${id}`))
    const panel = seat('panel-4')
    const judge = seat('judge-1')
    await write(panel.getByTestId('pb-judge-instructions'), 'Assess cost.')
    await write(judge.getByTestId('pb-judge-instructions'), 'Check the calculation.')
    await write(panel.getByLabelText('자리 이름'), seat('panel-1').getByLabelText<HTMLInputElement>('자리 이름').value)
    await press('patchbay-save-btn')
    expect(saved).toEqual([])
    await write(panel.getByLabelText('자리 이름'), 'cost')
    await write(judge.getByLabelText('자리 이름'), 'cost')
    await wire('input', 'panel-4')
    await wire('panel-4', 'judge-1')
    await wire('judge-1', 'final-judge')
    await act(async () => { fireEvent.click(seat('panel-2').getByRole('button', { name: '자리와 연결 삭제' })) })
    await press('patchbay-save-btn')
    const { utilities, cables } = parseToml(saved[0]!.toml)
    expect(utilities).toContainEqual(expect.objectContaining({ id: 'panel-4', kind: 'fusion_panel', preset: 'trio',
      seat: 'cost', instructions: 'Assess cost.' }))
    expect(utilities).toContainEqual(expect.objectContaining({ id: 'judge-1', kind: 'fusion_judge', preset: 'trio',
      seat: 'cost', instructions: 'Check the calculation.' }))
    expect(utilities).not.toContainEqual(expect.objectContaining({ id: 'panel-2' }))
    expect(cables).not.toContainEqual(expect.objectContaining({ from: 'utility:panel-2.out.fire' }))
    expect(cables).not.toContainEqual(expect.objectContaining({ to: 'utility:panel-2.in.trigger' }))
    expect(cables).toContainEqual(expect.objectContaining({ from: 'utility:input.out.fire', to: 'utility:panel-4.in.trigger' }))
    expect(cables).toContainEqual(expect.objectContaining({ from: 'utility:panel-4.out.fire', to: 'utility:judge-1.in.trigger' }))
    expect(cables).toContainEqual(expect.objectContaining({ from: 'utility:judge-1.out.fire', to: 'utility:final-judge.in.trigger' }))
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
    const panel = within(rack.getByTestId('pb-model-seat-panel-1'))
    const final = within(rack.getByTestId('pb-model-seat-final-judge'))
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
    await act(async () => { fireEvent.change(final.getByLabelText('심의에 필요한 답'), { target: { value: '2' } }) })
    await write(final.getByTestId('pb-judge-instructions'), 'Keep the dissenting answer.')
    await save()
    expect(saved[0]?.id).toBe('fusion-trio-1')
    const { utilities, patch } = parseToml(saved[0]!.toml)
    expect(patch).toMatchObject({ enabled: false, operator_authority: true })
    expect(utilities).toContainEqual(expect.objectContaining({
      id: 'panel-1', order: chosen, instructions: 'Check the cited evidence.', web_tools: true, max_output_tokens: 400, timeout_s: 12.5,
    }))
    expect(utilities).toContainEqual(expect.objectContaining({
      id: 'final-judge', min_answered: 2, instructions: 'Keep the dissenting answer.',
    }))
    expect(trio.patch.utilities).toEqual(originalSeats)
  })
})
