import { act, fireEvent, within } from '@testing-library/react'
import { parse as parseToml } from 'smol-toml'
import { describe, expect, it } from 'vitest'
import { ok } from '../../lib/result'
import { newCable, type PatchbayPatch } from '../../patchbay/patchbay-model'
import {
  blankRackSnapshot, container, leavePage, makeMockTransport, mountRack, q, saveButton, setUpRack,
} from './patchbay-rack.test-fixture'

const keeper = 'b-1'
const rule = { keeper, writers: ['guest'], ask: ['posts_elsewhere'] }
const policy = { readable: true, problems: [], writers: rule.writers, effects: ['posts_elsewhere', 'runs_code', 'answers_here'] }
const from = 'keeper:b-1.out.tool_input'
const to = 'keeper:b-1.in.tool_run'
const click = async (control: Element) => { await act(async () => { fireEvent.click(control) }) }
const input = async (control: Element, value: string) => {
  await act(async () => { fireEvent.input(control, { target: { value } }) })
}
const select = async (control: Element, value: string) => {
  await act(async () => { fireEvent.change(control, { target: { value } }) })
}

function snapshot(edit: Partial<PatchbayPatch> = {}) {
  const base = blankRackSnapshot()
  return {
    ...base, configuredKeeperNames: [keeper, 'b-2'], outsideTextPolicy: policy,
    patches: [{ ...base.patches[0]!, outsideText: [rule], ...edit }],
  }
}

async function open() {
  const panel = within(q('pb-tool-wiring')!)
  await click(panel.getByRole('button', { name: '패치 전용 심판 연결' }))
  return panel
}

describe('connecting a Keeper to a patch judge', () => {
  setUpRack()

  it('adds the first judge with its cable, binds another effect and saves only on request', async () => {
    const saves: Array<{ id: string; toml: string }> = []
    const transport = {
      ...makeMockTransport(saves),
      approvalRoute: async () => ok({ mode: 'manual' as const, lane: null, recent: null }),
    }
    const reply = newCable([], 'keeper:b-1.out.connector_answer', 'keeper:b-1.in.connector_reply')
    await mountRack(snapshot({ cables: [reply] }), { transport })
    expect(q('pb-approval-route')).not.toBeNull()
    expect(q('pb-judges')).toBeNull()
    const panel = await open()
    const task = panel.getByRole('combobox', { name: '검토할 작업' })
    await select(task, 'posts_elsewhere')
    await click(panel.getByRole('button', { name: '연결 편집 시작' }))
    await click(panel.getByRole('button', { name: '새 심판 만들기' }))
    const id = panel.getByTestId('pb-judge-id')
    expect(document.activeElement).toBe(id)
    const add = panel.getByTestId<HTMLButtonElement>('pb-judge-add')
    expect(add.disabled).toBe(true)
    await input(id, 'post')
    await input(panel.getByTestId('pb-judge-instructions'), 'Check the channel.')
    expect(leavePage()).toBe(false)
    await click(add)
    expect(document.activeElement).toBe(within(container).getByRole('complementary', { name: '선택한 연결' }))
    expect(q('pb-cable-judge')).toHaveProperty('value', 'post')
    expect(leavePage()).toBe(true)
    await select(task, 'runs_code')
    await click(panel.getByRole('button', { name: '새 심판 만들기' }))
    await input(panel.getByTestId('pb-judge-id'), 'post')
    await input(panel.getByTestId('pb-judge-instructions'), 'Check the command.')
    expect(panel.getByTestId('pb-judge-add')).toHaveProperty('disabled', true)
    await input(panel.getByTestId('pb-judge-id'), 'code')
    await click(panel.getByTestId('pb-judge-add'))
    expect(q('pb-cable-judge')).toHaveProperty('value', 'code')
    await select(task, 'posts_elsewhere')
    await click(panel.getByRole('button', { name: /케이블 열기/ }))
    expect(q('pb-cable-judge')).toHaveProperty('value', 'post')
    expect(saves).toEqual([])
    await click(saveButton())
    expect(saves).toHaveLength(1)
    expect(parseToml(saves[0]!.toml)).toMatchObject({
      outside_text: [rule],
      judges: [{ id: 'post', instructions: 'Check the channel.' }, { id: 'code', instructions: 'Check the command.' }],
      cables: [
        { from: reply.fromJack, to: reply.toJack },
        { from, to, judge: 'post', when: 'effect:posts_elsewhere' },
        { from, to, judge: 'code', when: 'effect:runs_code' },
      ],
    })
  })

  it('leaves a cancelled judge out and reuses a judge only for the chosen Keeper and effect', async () => {
    const saves: Array<{ id: string; toml: string }> = []
    const existing = { id: 'careful', order: null, instructions: 'Ask before posting.' }
    await mountRack(snapshot({ judges: [existing], outsideText: [] }), { savedCalls: saves })
    const panel = await open()
    const pick = (name: string, value: string) => select(panel.getByRole('combobox', { name }), value)
    await pick('Keeper', 'b-2')
    expect(panel.getByRole('button', { name: '새 심판 만들기' })).toHaveProperty('disabled', true)
    await pick('검토할 작업', 'answers_here')
    await click(panel.getByRole('button', { name: '새 심판 만들기' }))
    await input(panel.getByTestId('pb-judge-instructions'), 'Do not retain this.')
    await click(panel.getByRole('button', { name: '취소' }))
    expect(leavePage()).toBe(false)
    await pick('패치 심판', existing.id)
    await click(panel.getByRole('button', { name: '초안에 연결' }))
    expect(saves).toEqual([])
    await click(saveButton())
    expect(parseToml(saves[0]!.toml)).toMatchObject({
      judges: [{ id: existing.id, instructions: existing.instructions }],
      cables: [{ from: 'keeper:b-2.out.tool_input', to: 'keeper:b-2.in.tool_run', when: 'effect:answers_here', judge: existing.id }],
    })
  })

  it.each(['any', 'effect:posts_elsewhere,runs_code'])('respects %s even behind a closed condition on another enabled patch', async whenFilter => {
    const data = snapshot()
    const other = { ...data.patches[0]!, id: 'other', name: 'Other patch', outsideText: [],
      judges: [{ id: 'check', order: null, instructions: 'Check this.' }],
      cables: [{ ...newCable([], from, to), whenFilter, gate: 'false', judge: 'check' }] }
    await mountRack({ ...data, patches: [...data.patches, other] }, { requestedPatchId: data.patches[0]!.id })
    const panel = await open()
    await select(panel.getByRole('combobox', { name: '검토할 작업' }), 'runs_code')
    expect(panel.queryByRole('button', { name: '새 심판 만들기' })).toBeNull()
    expect(panel.getByRole('status').textContent).toContain(other.name)
    await select(panel.getByRole('combobox', { name: 'Keeper' }), 'b-2')
    expect(panel.getByRole('button', { name: '새 심판 만들기' })).toHaveProperty('disabled', false)
    expect(leavePage()).toBe(false)
  })

  it.each([
    { isAdmin: false, canWrite: true, personal: false, editable: true },
    { isAdmin: true, canWrite: false, personal: false, editable: true },
    { isAdmin: true, canWrite: true, personal: true, editable: true },
    { isAdmin: true, canWrite: true, personal: false, editable: false },
  ])('keeps the shortcut inside the operator patch boundary %o', async ({ isAdmin, canWrite, personal, editable }) => {
    const access = { editable, deletable: editable, owner: personal ? { id: 'self', mine: true } : null }
    await mountRack(snapshot({ access }), { isAdmin, canWrite })
    expect(q('pb-tool-wiring')).toBeNull()
  })
})
