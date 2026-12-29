import { act, fireEvent, waitFor, within } from '@testing-library/react'
import { parse as parseToml } from 'smol-toml'
import { describe, expect, it, vi } from 'vitest'
import { ok } from '../../lib/result'
import { bumpSessionEpoch } from '../../core/auth'
import { newCable, type PatchbayPatch, type PatchbaySnapshot } from '../../patchbay/patchbay-model'
import {
  blankRackSnapshot, choosePatch, container, leavePage, leaveRack, makeMockTransport, mountListening, mountRack,
  patchbayChanged, patchSelect, powerButton, q, saveButton, setUpRack, startEditing,
} from './patchbay-rack.test-fixture'

const keeper = 'b-1'
const rule = { keeper, writers: ['guest'], ask: ['posts_elsewhere'] }
const policy = { readable: true, problems: [], writers: rule.writers, effects: ['posts_elsewhere', 'runs_code', 'answers_here'] }
const from = 'keeper:b-1.out.tool_input'
const to = 'keeper:b-1.in.tool_run'
const bundled = { ...newCable([], from, to), id: 'all-work', judge: 'team', gate: 'approval_clear' }
const team = { id: 'team', order: null, instructions: 'Review the request.' }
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
    expect(leavePage()).toBe(true)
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

  it('splits one effect out of all calls without opening its gate, and retries the same draft after a failed save', async () => {
    const data = snapshot({ cables: [bundled], judges: [team, { id: 'code', order: null, instructions: 'Check code.' }] })
    const transport = makeMockTransport([])
    const save = vi.mocked(transport.savePatch)
    save.mockResolvedValueOnce(ok({ kind: 'storage_failure', reason: 'disk_full' }))
    await mountRack(data, { transport })
    const panel = await open()
    await select(panel.getByRole('combobox', { name: '검토할 작업' }), 'runs_code')
    const start = () => panel.getByRole('button', { name: '이 작업만 분리' })
    await click(start())
    const chooseTarget = () => panel.getByRole('combobox', { name: '패치 심판' })
    expect(document.activeElement).toBe(chooseTarget())
    expect(panel.queryByRole('option', { name: 'team' })).toBeNull()
    await select(chooseTarget(), 'code')
    await click(panel.getByRole('button', { name: '분리 취소' }))
    expect(document.activeElement).toBe(start())
    expect(leavePage()).toBe(false)
    await click(start())
    const apply = panel.getByRole('button', { name: '초안에서 분리' })
    expect(apply).toHaveProperty('disabled', true)
    await select(chooseTarget(), 'code')
    await click(apply)
    expect(q('pb-cable-judge')).toHaveProperty('value', 'code')
    expect(leavePage()).toBe(true)
    expect(save).not.toHaveBeenCalled()
    await click(saveButton())
    expect(leavePage()).toBe(true)
    expect(saveButton().disabled).toBe(false)
    const original = data.patches[0]!
    expect(save).toHaveBeenCalledWith(original.id, expect.any(String), false, original.revision)
    const toml = save.mock.calls[0]![1]
    expect(parseToml(toml)).toMatchObject({
      outside_text: [rule],
      cables: [
        { id: bundled.id, from, to, judge: team.id, gate: bundled.gate, when: 'effect:posts_elsewhere,answers_here' },
        { from, to, judge: 'code', gate: bundled.gate, when: 'effect:runs_code' },
      ],
    })
    await click(saveButton())
    expect(save.mock.calls[1]).toEqual(save.mock.calls[0])
  })

  it('resumes a split with a new judge and keeps only the other selected effects on the old cable', async () => {
    const saves: Array<{ id: string; toml: string }> = []
    const data = snapshot({
      cables: [{ ...bundled, gate: 'false', whenFilter: 'effect:posts_elsewhere,runs_code' }], judges: [team],
    })
    await mountRack(data, { savedCalls: saves })
    const panel = await open()
    await select(panel.getByRole('combobox', { name: '검토할 작업' }), 'runs_code')
    await click(panel.getByRole('button', { name: '이 작업만 분리' }))
    await click(panel.getByRole('button', { name: '새 심판 만들기' }))
    await input(panel.getByTestId('pb-judge-id'), 'inspect')
    await input(panel.getByTestId('pb-judge-instructions'), 'Only review commands.')
    await leaveRack()
    await mountRack(data, { savedCalls: saves })
    expect(q('pb-judge-instructions')).toHaveProperty('value', 'Only review commands.')
    await click(q('pb-judge-add')!)
    expect(q('pb-cable-judge')).toHaveProperty('value', 'inspect')
    expect(saves).toEqual([])
    await click(saveButton())
    expect(saves).toHaveLength(1)
    expect(parseToml(saves[0]!.toml)).toMatchObject({
      judges: [{ id: team.id, instructions: team.instructions }, { id: 'inspect', instructions: 'Only review commands.' }],
      cables: [
        { id: bundled.id, judge: team.id, gate: 'false', when: 'effect:posts_elsewhere' },
        { judge: 'inspect', gate: 'false', when: 'effect:runs_code' },
      ],
    })
  })

  it('starts from the inspected wire in view mode and returns to it on cancel before moving just the chosen action', async () => {
    const saves: Array<{ id: string; toml: string }> = []
    const second = {
      ...bundled, fromJack: 'keeper:b-2.out.tool_input', toJack: 'keeper:b-2.in.tool_run',
      whenFilter: 'effect:posts_elsewhere,runs_code',
    }
    await mountRack(snapshot({
      cables: [second], judges: [team, { id: 'code', order: null, instructions: 'Review commands.' }],
    }), { savedCalls: saves })
    await click(within(q('pb-local-judges')!).getByRole('button', { name: /b-2/ }))
    const inspector = within(container).getByRole('complementary', { name: '선택한 연결' })
    const choices = within(inspector).getByRole('combobox', { name: '분리할 작업' })
    expect(within(choices).queryByRole('option', { name: '같은 대화에 게시' })).toBeNull()
    const preview = within(inspector).getByRole('button', { name: '분리 미리보기' })
    expect(preview).toHaveProperty('disabled', true)
    await select(choices, 'runs_code')
    await click(preview)
    const panel = within(q('pb-tool-wiring')!)
    expect(panel.getByRole('combobox', { name: 'Keeper' })).toHaveProperty('value', 'b-2')
    expect(panel.getByRole('combobox', { name: '검토할 작업' })).toHaveProperty('value', 'runs_code')
    const target = () => panel.getByRole('combobox', { name: '패치 심판' })
    expect(document.activeElement).toBe(target())
    expect(leavePage()).toBe(false)
    await click(panel.getByRole('button', { name: '분리 취소' }))
    expect(document.activeElement).toBe(preview)
    await click(preview)
    await select(target(), 'code')
    await click(panel.getByRole('button', { name: '초안에서 분리' }))
    expect(q('pb-cable-judge')).toHaveProperty('value', 'code')
    expect(within(inspector).queryByRole('button', { name: '분리 미리보기' })).toBeNull()
    expect(saves).toEqual([])
    await click(saveButton())
    expect(parseToml(saves[0]!.toml)).toMatchObject({
      cables: [
        { id: second.id, from: second.fromJack, to: second.toJack, when: 'effect:posts_elsewhere', judge: 'team' },
        { from: second.fromJack, to: second.toJack, when: 'effect:runs_code', judge: 'code' },
      ],
    })
  })

  it('cancels only the split, not instructions entered separately in the list of judges', async () => {
    await mountRack(snapshot({ cables: [bundled], judges: [team] }))
    await click(within(q('pb-local-judges')!).getByRole('button', { name: /b-1/ }))
    const inspector = within(within(container).getByRole('complementary', { name: '선택한 연결' }))
    await select(inspector.getByRole('combobox', { name: '분리할 작업' }), 'runs_code')
    const preview = inspector.getByRole('button', { name: '분리 미리보기' })
    await click(preview)
    const judges = within(q('pb-judges')!)
    await click(judges.getByText(/도구 호출 심판/))
    await click(judges.getByTestId('pb-judge-start'))
    const writing = within(judges.getByTestId('pb-judge-new'))
    await input(writing.getByTestId('pb-judge-instructions'), 'Save this for later.')
    expect(preview).toHaveProperty('disabled', true)
    await click(within(q('pb-tool-wiring')!).getByRole('button', { name: '분리 취소' }))
    expect(within(judges.getByTestId('pb-judge-new')).getByTestId('pb-judge-instructions'))
      .toHaveProperty('value', 'Save this for later.')
    expect(leavePage()).toBe(true)
    await click(writing.getByRole('button', { name: '취소' }))
    expect(leavePage()).toBe(false)
  })

  it('keeps the unfinished judge without replacing a changed source, expanding new effects or overriding a peer', async () => {
    const data = snapshot({ cables: [bundled], judges: [team] })
    const original = data.patches[0]!
    const next: { current: PatchbaySnapshot } = { current: data }
    const { send, transport } = await mountListening(data, next)
    const panel = await open()
    await select(panel.getByRole('combobox', { name: '검토할 작업' }), 'runs_code')
    await click(panel.getByRole('button', { name: '이 작업만 분리' }))
    await click(panel.getByRole('button', { name: '새 심판 만들기' }))
    await input(panel.getByTestId('pb-judge-instructions'), 'Stay with my wire.')
    const add = () => panel.getByTestId('pb-judge-add')
    expect(add()).toHaveProperty('disabled', false)
    for (const change of [
      { patches: [{ ...original, cables: [{ ...bundled, gate: null }] }] },
      { patches: [{ ...original, cables: [] }] },
      { outsideTextPolicy: { ...policy, effects: [...policy.effects, 'sends_to_network'] } },
      { patches: [original, { ...original, id: 'peer' }] },
    ]) {
      next.current = { ...data, ...change }
      await send(patchbayChanged())
      await waitFor(() => expect(add()).toHaveProperty('disabled', true))
      expect(panel.getByTestId('pb-judge-instructions')).toHaveProperty('value', 'Stay with my wire.')
      next.current = data
      await send(patchbayChanged())
      await waitFor(() => expect(add()).toHaveProperty('disabled', false))
    }
    await click(panel.getByRole('button', { name: '취소' }))
    expect(leavePage()).toBe(false)
    expect(transport.savePatch).not.toHaveBeenCalled()
  })

  it.each(['effect:runs_code', 'effect:runs_code,unlisted', 'effect:'])('leaves %s to the cable editor', async whenFilter => {
    const posts = { ...bundled, id: 'posts-only', whenFilter: 'effect:posts_elsewhere' }
    await mountRack(snapshot({ cables: [{ ...bundled, whenFilter }, posts], judges: [team] }))
    const panel = await open()
    await select(panel.getByRole('combobox', { name: '검토할 작업' }), 'runs_code')
    expect(panel.queryByRole('button', { name: '이 작업만 분리' })).toBeNull()
    await click(panel.getByRole('button', { name: /케이블 열기/ }))
    expect(document.activeElement).toBe(within(container).getByRole('complementary', { name: '선택한 연결' }))
    expect(within(container).queryByRole('button', { name: '분리 미리보기' })).toBeNull()
    expect(within(container).queryByRole('group', { name: '함께 확인할 케이블' })).toBeNull()
    expect(leavePage()).toBe(false)
  })

  it('keeps the unfinished instructions across navigation and rechecks the Keeper and effect before saving', async () => {
    const data = snapshot()
    const first = data.patches[0]!
    const other = { ...first, id: 'other', name: 'Other' }
    const saves: Array<{ id: string; toml: string }> = []
    await mountRack({ ...data, patches: [first, other] }, { savedCalls: saves, requestedPatchId: first.id })
    const panel = await open()
    await select(panel.getByRole('combobox', { name: 'Keeper' }), 'b-2')
    await select(panel.getByRole('combobox', { name: '검토할 작업' }), 'runs_code')
    await click(panel.getByRole('button', { name: '새 심판 만들기' }))
    expect(leavePage()).toBe(false)
    await input(panel.getByTestId('pb-judge-instructions'), 'Keep only with b-2.')
    await choosePatch(other.id)
    expect(patchSelect().value).toBe(first.id)
    expect(document.activeElement).toBe(panel.getByTestId('pb-judge-id'))
    await leaveRack()
    expect(leavePage()).toBe(true)
    await mountRack({ ...data, outsideTextPolicy: { ...policy, effects: ['answers_here'] } }, { savedCalls: saves })
    expect(q('pb-judge-add')).toHaveProperty('disabled', true)
    expect(saveButton().disabled).toBe(true)
    await leaveRack()
    await mountRack(data, { savedCalls: saves })
    const resumed = within(q('pb-tool-wiring')!)
    expect(resumed.getByRole('combobox', { name: 'Keeper' })).toHaveProperty('value', 'b-2')
    expect(resumed.getByRole('combobox', { name: '검토할 작업' })).toHaveProperty('value', 'runs_code')
    expect(resumed.getByTestId('pb-judge-instructions')).toHaveProperty('value', 'Keep only with b-2.')
    await click(powerButton())
    await click(saveButton())
    expect(saves).toEqual([])
    await click(resumed.getByTestId('pb-judge-add'))
    await click(saveButton())
    expect(parseToml(saves[0]!.toml)).toMatchObject({
      judges: [{ instructions: 'Keep only with b-2.' }],
      cables: [{ from: 'keeper:b-2.out.tool_input', to: 'keeper:b-2.in.tool_run', when: 'effect:runs_code' }],
    })
  })

  it('follows the next external change after restoring and saving a patch edit with unfinished instructions', async () => {
    const data = snapshot()
    const original = data.patches[0]!
    await mountRack(data)
    await click(powerButton())
    const panel = await open()
    await select(panel.getByRole('combobox', { name: '검토할 작업' }), 'runs_code')
    await click(panel.getByRole('button', { name: '새 심판 만들기' }))
    await input(panel.getByTestId('pb-judge-id'), 'code')
    await input(panel.getByTestId('pb-judge-instructions'), 'Check the command.')
    await leaveRack()

    const saved = {
      ...original, revision: 'mine', enabled: false,
      judges: [{ id: 'code', instructions: 'Check the command.', order: null }],
      cables: [{ ...newCable([], from, to), judge: 'code', whenFilter: 'effect:runs_code' }],
    }
    const external = { ...saved, revision: 'next', enabled: true }
    const { send, transport } = await mountListening(data, { current: { ...data, patches: [external] } })
    expect(powerButton().getAttribute('aria-checked')).toBe('false')
    expect(q('pb-judge-instructions')).toHaveProperty('value', 'Check the command.')
    vi.mocked(transport.savePatch).mockResolvedValueOnce(ok({ kind: 'saved', patch: saved }))
    await click(q('pb-judge-add')!)
    await click(saveButton())
    expect(transport.savePatch).toHaveBeenCalledWith(original.id, expect.any(String), false, original.revision)
    expect(parseToml(vi.mocked(transport.savePatch).mock.calls[0]![1])).toMatchObject({
      judges: [{ id: 'code', instructions: 'Check the command.' }], cables: [{ judge: 'code', when: 'effect:runs_code' }],
    })
    expect(leavePage()).toBe(false)
    expect(powerButton().getAttribute('aria-checked')).toBe('false')
    await send(patchbayChanged())
    await waitFor(() => expect(powerButton().getAttribute('aria-checked')).toBe('true'))
    expect(transport.savePatch).toHaveBeenCalledOnce()
  })

  it('parks instructions while a read removes the editor and never puts them on the replacement patch', async () => {
    const first = snapshot()
    const original = first.patches[0]!
    const next: { current: PatchbaySnapshot } = { current: first }
    const { send, transport } = await mountListening(first, next)
    const panel = await open()
    await select(panel.getByRole('combobox', { name: '검토할 작업' }), 'runs_code')
    await click(panel.getByRole('button', { name: '새 심판 만들기' }))
    await input(panel.getByTestId('pb-judge-instructions'), 'Private draft.')
    for (const change of [
      { outsideTextPolicy: { ...policy, readable: false } },
      { patches: [{ ...original, access: { editable: false, deletable: false, owner: null } }] },
      { patches: [{ ...original, id: 'replacement' }] },
    ]) {
      next.current = { ...first, ...change }
      await send(patchbayChanged())
      await waitFor(() => expect(q('pb-judge-held')).not.toBeNull())
      expect(q('pb-judge-instructions')).toBeNull()
      if (change.patches?.[0]?.id === 'replacement') expect(q('pb-judge-held')?.textContent).toContain('원본 패치')
      expect(leavePage()).toBe(true)
      next.current = first
      await send(patchbayChanged())
      await waitFor(() => expect(q('pb-judge-instructions')).toHaveProperty('value', 'Private draft.'))
      expect(patchSelect().value).toBe(original.id)
    }
    expect(transport.savePatch).not.toHaveBeenCalled()
    await leaveRack()
    bumpSessionEpoch()
    expect(leavePage()).toBe(false)
    await mountRack(first)
    expect(q('pb-judge-instructions')).toBeNull()
  })

  it('protects the original judge form too and clears the warning after explicit cancellation', async () => {
    const data = snapshot({ judges: [{ id: 'one', instructions: 'Existing.', order: null }] })
    await mountRack(data)
    const judges = within(q('pb-judges')!)
    await click(judges.getByText(/도구 호출 심판/))
    await click(judges.getByTestId('pb-judge-start'))
    await input(judges.getByTestId('pb-judge-id'), 'check-later')
    await leaveRack()
    await mountRack(data)
    expect(q('pb-judge-id')).toHaveProperty('value', 'check-later')
    expect(leavePage()).toBe(true)
    await click(within(q('pb-judges')!).getByRole('button', { name: '취소' }))
    expect(leavePage()).toBe(false)
    expect(saveButton().disabled).toBe(true)
  })

  it('follows a partial overlap to a fully covered cable and back, then clears the conflict without saving', async () => {
    const savedCalls: Array<{ id: string; toml: string }> = []
    const posts = { ...bundled, whenFilter: 'effect:posts_elsewhere,answers_here' }
    const code = { ...bundled, id: 'only-code', judge: 'code', whenFilter: 'effect:runs_code', gate: 'false' }
    await mountRack(snapshot({ cables: [posts, code], judges: [team, { ...team, id: 'code' }] }), { savedCalls })
    await startEditing(container)
    await click(within(q('pb-local-judges')!).getByRole('button', { name: /다른 대화에 게시/ }))
    const inspector = within(container).getByRole('complementary', { name: '선택한 연결' })
    const view = within(inspector)
    const conflicts = () => view.queryByRole('group', { name: '함께 확인할 케이블' })
    const picks = () => view.getByRole('combobox', { name: '분리할 작업' })
    const includeCode = () => view.getByRole('checkbox', { name: '코드 실행' })
    const notice = () => view.getByRole('status', { name: '작업 겹침 알림' })
    const before = notice()
    const clear = before.textContent
    expect(conflicts()).toBeNull()
    await click(includeCode())
    expect(notice()).toBe(before)
    expect(before.textContent).toContain(code.id)
    expect(within(picks()).queryByRole('option', { name: '코드 실행' })).toBeNull()
    await select(picks(), 'posts_elsewhere')
    expect(view.getByRole('button', { name: '분리 미리보기' })).toHaveProperty('disabled', false)
    await click(within(conflicts()!).getByRole('button', { name: /only-code/ }))
    expect(document.activeElement).toBe(inspector)
    expect(q('pb-cable-judge')).toHaveProperty('value', 'code')
    expect(view.queryByRole('combobox', { name: '분리할 작업' })).toBeNull()
    const current = notice()
    const closed = current.textContent
    const gate = view.getByTestId('pb-cable-gate-kind')
    expect(gate).toHaveProperty('value', 'always_closed')
    await select(gate, 'always_open')
    expect(notice()).toBe(current)
    expect(current.textContent).not.toBe(closed)
    expect(current.textContent).toContain(posts.id)
    await click(within(conflicts()!).getByRole('button', { name: /all-work/ }))
    expect(q('pb-cable-judge')).toHaveProperty('value', 'team')
    expect(includeCode()).toHaveProperty('checked', true)
    const back = notice()
    await click(includeCode())
    expect(conflicts()).toBeNull()
    expect(notice()).toBe(back)
    expect(back.textContent).toBe(clear)
    expect(picks()).toHaveProperty('value', '')
    expect(savedCalls).toEqual([])
  })

  it('names all competing wires, separates unknown scopes and opens the chosen local wire', async () => {
    const wire = newCable([], from, to)
    const data = snapshot({
      cables: [{ ...wire, id: 'a', judge: 'post' }, { ...wire, id: 'b', judge: 'code', whenFilter: 'effect:runs_code' }],
      judges: ['post', 'code'].map(id => ({ id, instructions: 'Check calls.', order: null })),
    })
    const first = data.patches[0]!
    const peer = { ...first, id: 'server', name: 'Other', outsideText: [], cables: [
      { ...wire, id: 'third', whenFilter: 'effect:' }, { ...wire, id: 'fourth', whenFilter: 'effect:runs_code' },
    ] }
    await mountRack({ ...data, patches: [first, peer] }, { requestedPatchId: first.id })
    const panel = await open()
    await select(panel.getByRole('combobox', { name: '검토할 작업' }), 'runs_code')
    const entries = within(panel.getByRole('status'))
    expect(entries.getByText(/Other.*third.*확인 불가/)).toBeTruthy()
    expect(entries.getByText(/Other.*fourth.*코드 실행/)).toBeTruthy()
    await click(panel.getByRole('button', { name: /code.*케이블 열기/ }))
    expect(q('pb-cable-judge')).toHaveProperty('value', 'code')
    await click(panel.getByRole('button', { name: /post.*케이블 열기/ }))
    expect(q('pb-cable-judge')).toHaveProperty('value', 'post')
    expect(within(container).queryByRole('combobox', { name: '분리할 작업' })).toBeNull()
    const overlap = within(within(container).getByRole('group', { name: '함께 확인할 케이블' }))
    // The peer patch is informative only. Opening the sole action stays
    // in our patch and still works after the local change of selection.
    await click(overlap.getByRole('button'))
    expect(q('pb-cable-judge')).toHaveProperty('value', 'code')
    expect(patchSelect().value).toBe(first.id)
    expect(leavePage()).toBe(false)
  })

  it('explains a blocked connection and allows the same selection after cancelling a pending rule', async () => {
    await mountRack(snapshot())
    const panel = await open()
    await select(panel.getByRole('combobox', { name: '검토할 작업' }), 'runs_code')
    const create = panel.getByRole('button', { name: '새 심판 만들기' })
    const rules = within(container.querySelector<HTMLElement>('.pb-approval')!)
    await click(rules.getByText(/도구 실행 승인/))
    await click(rules.getByText('승인 규칙 추가'))
    const fresh = within(rules.getByText('취소').closest<HTMLElement>('.pb-approval-row')!)
    await click(fresh.getByText('코드 실행'))
    expect(create).toHaveProperty('disabled', true)
    expect(panel.getByRole('status').textContent).toContain('승인 규칙')
    await click(fresh.getByText('취소'))
    expect(create).toHaveProperty('disabled', false)
    await click(create)
    expect(panel.getByTestId('pb-judge-id')).toBe(document.activeElement)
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
    await mountRack(snapshot({ access, cables: [bundled], judges: [team] }), { isAdmin, canWrite })
    expect(q('pb-tool-wiring')).toBeNull()
    await click(within(q('pb-local-judges')!).getByRole('button', { name: /b-1/ }))
    const inspector = within(container).getByRole('complementary', { name: '선택한 연결' })
    expect(within(inspector).queryByRole('combobox', { name: '분리할 작업' })).toBeNull()
    expect(leavePage()).toBe(false)
  })
})
