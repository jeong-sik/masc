import { parse as parseToml } from 'smol-toml'
import { describe, expect, it, vi } from 'vitest'
import { act, fireEvent, render, waitFor, within } from '@testing-library/react'
import { err, ok } from '../../lib/result'
import { bumpSessionEpoch } from '../../core/auth'
import * as observer from '../../core/observer'
import type { ScopedDecision } from '../../api/dashboard-gate-read'
import * as runtimeSettings from '../settings/runtime-settings'
import * as clipboard from '../../components/common/copyable-code'
import { patchbayManualPath } from '../../routes/paths'
import { shellToasts } from '../../shell/shell-state'
import { newCable, type PatchbayPatch, type PatchbaySnapshot } from '../../patchbay/patchbay-model'
import { keepUnsavedPatch } from '../../patchbay/patchbay-drafts'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import {
  blankRackSnapshot,
  choosePatch,
  connectByDrag,
  container,
  IN_JACK,
  leavePage,
  leaveRack,
  makeAndReview,
  makeMockTransport,
  mountListening,
  mountRack,
  openPresetMenu,
  OUT_JACK,
  patchbayChanged,
  patchSelect,
  powerButton,
  q,
  saveButton,
  setUpRack,
  startEditing,
  templateItem,
  twoPatches,
} from './patchbay-rack.test-fixture'

describe('outside_text removal on the rack', () => {
  setUpRack()

  const rule = { keeper: 'b-1', writers: ['guest'], ask: ['runs_code'] }
  const withRules = (outsideText: PatchbayPatch['outsideText']): PatchbaySnapshot => {
    const base = twoPatches()
    return {
      ...base, configuredKeeperNames: ['b-1'],
      outsideTextPolicy: { readable: true, problems: [], writers: ['guest'], effects: ['runs_code'] },
      patches: [{ ...base.patches[0]!, outsideText, revision: JSON.stringify(outsideText ?? []) }, { ...base.patches[1]!, outsideText: [] }],
    }
  }
  const click = async (el: Element) => { await act(async () => { fireEvent.click(el) }) }
  const control = (name: string) => within(container.querySelector<HTMLElement>('.pb-approval')!).getByText(name)
  const remove = async () => click(control('규칙 삭제'))
  const add = async () => {
    for (const name of ['승인 규칙 추가', '초대받은 손님', '코드 실행', '패치에 추가']) await click(control(name))
  }
  const save = async () => {
    expect(saveButton().disabled).toBe(false)
    await click(saveButton())
  }
  const wrote = (t: PatchbayTransport, index = 0) => vi.mocked(t.savePatch).mock.calls[index]![1]
  const rootClear = /^outside_text\s*=\s*\[\]\s*\n\[patch\]/u
  const noClear = (text: string) => expect(text).not.toMatch(/^outside_text\s*=/mu)
  const start = async () => {
    if (q('pb-mode-toggle')?.dataset.mode === 'view') await startEditing(container)
    await click(container.querySelector('.pb-approval summary')!)
  }

  type ReadRoute = NonNullable<PatchbayTransport['approvalRoute']>
  const lane = { status: 'available', lane_id: 'judge/one', slots: ['model-a', 'model-b'] } as const
  const route = () => q('pb-approval-route')
  const openRoute = async (name: RegExp) => {
    const panel = within(route()!)
    await click(panel.getByRole('button', { name }))
    return panel
  }

  it('follows the shared judge from an always-allow workspace without wiring it into the patch', async () => {
    const first = withRules([rule])
    const settings = vi.spyOn(runtimeSettings, 'loadRuntimeSettings').mockResolvedValue({ kind: 'absent' })
    const recent = { partial: true, byKeeper: new Map<string, ScopedDecision>([
      [rule.keeper, { tool: 'held-post', source: 'auto_judge', decision: 'approve', resolvedAt: 1_800_000_000,
        evidence: { slot: 'historic-model', reason: 'same thread' } }],
      ['elsewhere', { tool: 'unrelated', source: 'auto_judge', decision: 'reject', resolvedAt: 1_800_000_001 }],
    ]) }
    const approvalRoute = vi.fn<ReadRoute>().mockResolvedValue(ok({ mode: 'always_allow', lane, recent }))
    const transport = { ...makeMockTransport([]), approvalRoute }
    await mountRack(first, { transport })
    expect(settings).not.toHaveBeenCalled()
    const panel = await openRoute(/공용 Judge/)
    expect(settings).toHaveBeenCalledOnce()
    expect(approvalRoute.mock.calls[0]![1]).toBe(true)
    await openRoute(/최근 승인 기록/)
    expect(panel.getByText('held-post')).toBeDefined()
    expect(panel.getByText('historic-model')).toBeDefined()
    expect(panel.getByText('same thread')).toBeDefined()
    expect(panel.queryByText('unrelated')).toBeNull()
    await openRoute(/공용 Judge/)
    expect(panel.getAllByRole('listitem').map(el => el.textContent)).toEqual(lane.slots)
    const targets = panel.getAllByRole('link').map(el => el.getAttribute('href'))
    expect(targets).toEqual(expect.arrayContaining([
      '#/settings?q=approval.judge_reads_instructions_and_results', '#/settings/prompts?prompt=judge.effect',
      '#/models?job=judge%2Fone', '#/observability/job-runs?job=judge%2Fone',
    ]))
    const judge = panel.getByRole('button', { name: /공용 Judge/ })
    const model = panel.getByRole('link', { name: '모델 설정' })
    model.focus()
    await act(async () => { fireEvent.keyDown(model, { key: 'Escape' }) })
    expect(document.activeElement).toBe(judge)
    expect(panel.queryByRole('list')).toBeNull()
    expect(leavePage()).toBe(false)
    await start()
    await remove()
    expect(panel.getByRole('button', { name: /공용 Judge/ }).textContent).toContain(lane.lane_id)
    await click(control('저장된 승인 범위 보기'))
    const scope = within(container).getByRole('group', { name: '저장된 승인 범위' })
    const choose = async (name: string, value: string) => {
      await act(async () => { fireEvent.change(within(scope).getByRole('combobox', { name }), { target: { value } }) })
    }
    await choose('승인 범위를 볼 Keeper', rule.keeper)
    await choose('승인 범위를 볼 글의 출처', rule.writers[0]!)
    expect(within(scope).getByText('코드 실행').parentElement?.textContent).toContain(first.patches[0]!.id)
    expect(transport.savePatch).not.toHaveBeenCalled()
    await save()
    expect(parseToml(wrote(transport))).toMatchObject({ outside_text: [] })
    expect(parseToml(wrote(transport)).judges).toBeUndefined()
    expect(parseToml(wrote(transport)).cables).toBeUndefined()
    expect(route()).toBeNull()
  })

  it('finds the separate approval patch by the receiving Keeper and keeps other sources out', async () => {
    const base = withRules([rule, { ...rule, keeper: 'another-keeper' }])
    const guard = base.patches[0]!
    const wired = base.patches[1]!
    const receiver = { ...wired, cables: [{
      ...wired.cables[0]!, fromJack: 'keeper:b-1.out.owner_mention', toJack: 'keeper:b-1.in.inbox',
    }, {
      ...newCable(wired.cables, 'keeper:b-1.out.connector_answer', 'keeper:b-1.in.connector_reply'),
      whenFilter: 'writer:guest', review: 'final-check',
    }] }
    const off = { ...guard, id: 'inactive', name: 'inactive', enabled: false }
    const approvalRoute = vi.fn<ReadRoute>().mockResolvedValue(ok({ mode: 'auto_judge', lane, recent: null }))
    await mountRack({ ...base, patches: [guard, receiver, off] }, {
      requestedPatchId: receiver.id, transport: { ...makeMockTransport([]), approvalRoute },
    })
    expect(patchSelect().value).toBe(receiver.id)
    const panel = await openRoute(/도구 호출/)
    const targets = panel.getAllByRole('link').map(el => el.getAttribute('href'))
    expect(targets).toContain('#' + patchbayManualPath('approval'))
    expect(targets).toContain(`#/lanes?view=patchbay&patch=${guard.id}`)
    expect(targets).not.toContain(`#/lanes?view=patchbay&patch=${off.id}`)
    expect(route()?.textContent).not.toContain('another-keeper')
    expect(panel.getByText(/초대받은 손님.*답장 검토 final-check/)).toBeDefined()
    await click(panel.getByRole('button', { name: '이 답장 케이블 보기' }))
    const replyReview = within(container).getByTestId<HTMLSelectElement>('pb-cable-review')
    expect(replyReview.value).toBe('final-check')
    await startEditing(container)
    await act(async () => { fireEvent.change(replyReview, { target: { value: '' } }) })
    await click(panel.getByRole('button', { name: '초안의 답장 케이블 보기' }))
    expect(replyReview.value).toBe('')
    expect(panel.getByText(/초대받은 손님.*답장 검토 final-check/)).toBeDefined()
    await openRoute(/승인 Gate/)
    expect(panel.queryByText(/final-check/)).toBeNull()
    expect(panel.getByRole('button', { name: /공용 Judge/ }).textContent).toContain(lane.lane_id)
  })

  it('keeps focus during a queue refresh but drops a late judge response when the policy changes', async () => {
    const listeners = new Set<observer.ObserverListener>()
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation(listener => {
      listeners.add(listener)
      return () => { listeners.delete(listener) }
    })
    let release!: () => void
    const pending = new Promise<void>(resolve => { release = resolve })
    const notice = (topic: 'gate_queue' | 'gate_policy') => act(async () => {
      for (const listen of listeners) listen({
        ...patchbayChanged(),
        data: { type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic },
      })
    })
    const approvalRoute = vi.fn<ReadRoute>()
      .mockResolvedValueOnce(ok({ mode: 'auto_judge', lane, recent: null }))
      .mockImplementationOnce(async () => { await pending; return ok({ mode: 'auto_judge', lane, recent: null }) })
      .mockResolvedValue(ok({ mode: 'manual', lane, recent: null }))
    await mountRack(withRules([rule]), { transport: { ...makeMockTransport([]), approvalRoute } })
    const panel = await openRoute(/승인 Gate/)
    const prompt = panel.getByRole('link', { name: /판정 프롬프트/ })
    prompt.focus()
    await notice('gate_queue')
    await waitFor(() => expect(approvalRoute).toHaveBeenCalledTimes(2))
    expect(document.activeElement).toBe(prompt)
    await notice('gate_policy')
    await waitFor(() => expect(approvalRoute.mock.calls[1]![0].aborted).toBe(true))
    await act(async () => { release() })
    expect(panel.getByRole('link', { name: /운영자/ }).getAttribute('href')).toBe('#/work/inbox')
    expect(panel.queryByRole('button', { name: /공용 Judge/ })).toBeNull()
    expect(panel.queryByRole('link', { name: /판정 프롬프트/ })).toBeNull()
    expect(route()?.textContent).not.toContain(lane.lane_id)
  })

  it('allows a failed read to recover, with only member destinations and no account slots for a member', async () => {
    const settings = vi.spyOn(runtimeSettings, 'loadRuntimeSettings').mockResolvedValue({ kind: 'absent' })
    const recent = { partial: false, byKeeper: new Map<string, ScopedDecision>([
      [rule.keeper, { tool: 'member-post', source: 'auto_judge', decision: 'reject', resolvedAt: 1_800_000_000,
        evidence: { slot: 'private-slot', reason: 'operator-only reason' } }],
    ]) }
    const approvalRoute = vi.fn<ReadRoute>()
      .mockResolvedValueOnce(err({ kind: 'network', status: null, code: null, message: 'offline', retryable: true }))
      .mockResolvedValue(ok({ mode: 'auto_judge', lane, recent }))
    const transport = { ...makeMockTransport([]), approvalRoute }
    await mountRack(withRules([rule]), { transport, isAdmin: false, canWrite: false })
    const panel = await openRoute(/승인 Gate/)
    expect(panel.queryByRole('list')).toBeNull()
    await click(panel.getByRole('button', { name: '승인 방식 다시 읽기' }))
    expect(panel.getByRole('button', { name: /공용 Judge/ }).textContent).toContain(lane.lane_id)
    expect(panel.getAllByRole('link').map(el => el.getAttribute('href')).sort())
      .toEqual(['#' + patchbayManualPath('approval'), '#/settings/prompts?prompt=judge.effect', '#/work/inbox'])
    expect(route()?.textContent).not.toContain(lane.slots[0])
    await openRoute(/공용 Judge/)
    const split = panel.getByRole<HTMLAnchorElement>('link', { name: /작업별 심판 분리 실습/ })
    expect(split.hash).toBe('#' + patchbayManualPath('judges'))
    expect(split.target).toBe('_blank')
    expect(approvalRoute.mock.calls[1]![1]).toBe(false)
    expect(settings).not.toHaveBeenCalled()
    await openRoute(/최근 승인 기록/)
    expect(panel.getByRole<HTMLAnchorElement>('link', { name: /판정 기록 읽기 실습/ }).hash).toBe('#' + patchbayManualPath('trace'))
    expect(panel.getByText('member-post')).toBeDefined()
    expect(panel.queryByText('private-slot')).toBeNull()
    expect(panel.queryByText('operator-only reason')).toBeNull()
    expect(panel.queryByRole('list')).toBeNull()
    expect(panel.queryByRole('link', { name: '모델 설정' })).toBeNull()
    expect(transport.savePatch).not.toHaveBeenCalled()
  })

  it('does not ask the judge lane about a disabled patch or one with only cables', async () => {
    const first = withRules([rule])
    const approvalRoute = vi.fn<ReadRoute>()
    await mountRack({ ...first, patches: [{ ...first.patches[0]!, enabled: false }, first.patches[1]!] },
      { transport: { ...makeMockTransport([]), approvalRoute } })
    const panel = await openRoute(/승인 Gate/)
    expect(panel.queryByRole('list')).toBeNull()
    await choosePatch(first.patches[1]!.id)
    expect(route()).toBeNull()
    expect(approvalRoute).not.toHaveBeenCalled()
  })

  it('follows the bound patch judge to its own editor, even when its name matches the shared lane', async () => {
    const base = withRules([rule])
    const one = { id: 'first', instructions: 'Unwired', order: null }
    const bound = { id: 'review', instructions: 'Check this operation', order: null }
    const cable = { ...newCable([], 'keeper:b-1.out.tool_input', 'keeper:b-1.in.tool_run'), judge: bound.id }
    const patch = { ...base.patches[0]!, judges: [one, bound], cables: [cable] }
    const approvalRoute = vi.fn<ReadRoute>().mockResolvedValue(ok({
      mode: 'auto_judge', lane: { ...lane, lane_id: bound.id }, recent: null,
    }))
    const transport = { ...makeMockTransport([]), approvalRoute }
    await mountRack({ ...base, patches: [patch] }, { transport })
    const local = within(q('pb-local-judges')!)
    expect(local.queryByRole('button', { name: /first/ })).toBeNull()
    await click(local.getByRole('button', { name: /패치 Judge.*review/ }))
    expect(q('pb-judges')!.querySelector('details')?.open).toBe(true)
    await click(local.getByRole('button', { name: /전용 지시문/ }))
    expect(document.activeElement).toBe(within(q('pb-judges')!).getByText(bound.instructions))
    expect(transport.savePatch).not.toHaveBeenCalled()
    await startEditing(container)
    await click(local.getByRole('button', { name: /b-1/ }))
    expect((q('pb-cable-judge') as HTMLSelectElement).value).toBe(bound.id)
    await click(local.getByRole('button', { name: /전용 지시문/ }))
    const edit = document.activeElement as HTMLTextAreaElement
    expect(edit.value).toBe(bound.instructions)
    await act(async () => { fireEvent.input(edit, { target: { value: 'Explain the post' } }) })
    await save()
    expect(parseToml(wrote(transport))).toMatchObject({
      judges: [{ id: one.id, instructions: one.instructions }, { id: bound.id, instructions: 'Explain the post' }],
      cables: [{ judge: bound.id }], outside_text: [rule],
    })
  })

  it('saves the replacement rule and cable together, never just the removal', async () => {
    const first = withRules([rule])
    const transport = makeMockTransport([])
    await mountRack(first, { transport })
    await start()
    await remove()
    await click(control('승인 규칙 추가'))
    await click(control('초대받은 손님'))
    const section = container.querySelector<HTMLDetailsElement>('.pb-approval details')!
    const pending = within(section)
    section.open = false
    await save()
    expect(transport.savePatch).not.toHaveBeenCalled()
    expect(section.open).toBe(true)
    expect(document.activeElement).toBe(pending.getByRole('combobox', { description: /패치에 추가/ }))
    await click(control('코드 실행'))
    await connectByDrag()
    await choosePatch(first.patches[1]!.id)
    expect(patchSelect().value).toBe(first.patches[0]!.id)
    expect(q('patchbay-unsaved-discard')).toBeNull()
    await save()
    expect(transport.savePatch).not.toHaveBeenCalled()
    await click(control('패치에 추가'))
    await save()
    expect(transport.savePatch).toHaveBeenCalledOnce()
    expect(parseToml(wrote(transport))).toMatchObject({
      outside_text: [rule], cables: [{ from: OUT_JACK, to: IN_JACK }],
    })
    expect(vi.mocked(transport.savePatch).mock.calls[0]![3]).toBe(first.patches[0]!.revision)
  })

  it('focuses unfinished rule input before asking to discard patch edits', async () => {
    const initial = withRules([rule])
    await mountRack(initial, { transport: makeMockTransport([]) })
    await start()
    await remove()
    await click(control('승인 규칙 추가'))
    await click(control('초대받은 손님'))
    const revert = q('patchbay-revert-btn')!
    await click(revert)
    const panel = within(container.querySelector<HTMLElement>('.pb-approval')!)
    expect(document.activeElement).toBe(panel.getByRole('combobox', { description: /패치에 추가/ }))
    expect(q('patchbay-unsaved-discard')).toBeNull()
    await click(control('취소'))
    await click(revert)
    expect(q('patchbay-unsaved-discard')).not.toBeNull()
  })

  it('lets a user leave a new rule untouched, undo its choices, or explicitly cancel', async () => {
    const first = withRules([])
    const transport = makeMockTransport([])
    await mountRack(first, { transport })
    await start()
    await click(control('승인 규칙 추가'))
    await choosePatch(first.patches[1]!.id)
    expect(patchSelect().value).toBe(first.patches[1]!.id)
    await choosePatch(first.patches[0]!.id)
    await start()
    await click(control('승인 규칙 추가'))
    await click(control('초대받은 손님'))
    await choosePatch(first.patches[1]!.id)
    expect(patchSelect().value).toBe(first.patches[0]!.id)
    await click(control('초대받은 손님'))
    await choosePatch(first.patches[1]!.id)
    expect(patchSelect().value).toBe(first.patches[1]!.id)
    await choosePatch(first.patches[0]!.id)
    await start()
    await click(powerButton())
    await click(control('승인 규칙 추가'))
    await click(control('코드 실행'))
    await click(control('취소'))
    await save()
    expect(transport.savePatch).toHaveBeenCalledOnce()
    expect(parseToml(wrote(transport)).outside_text).toBeUndefined()
  })

  it.each(['persists', 'runs_code'])('restores an unfinished replacement of %s beside the removal after leaving the rack', async effect => {
    const base = withRules([{ ...rule, ask: [effect] }])
    const initial = {
      ...base,
      outsideTextPolicy: { ...base.outsideTextPolicy!, effects: ['runs_code', 'persists'] },
    }
    const transport = makeMockTransport([])
    await mountRack(initial, { transport })
    await start()
    await remove()
    for (const name of ['승인 규칙 추가', '초대받은 손님', '코드 실행']) await click(control(name))
    await leaveRack()
    await mountRack(initial, { transport })
    await save()
    expect(transport.savePatch).not.toHaveBeenCalled()
    const panel = within(container.querySelector<HTMLElement>('.pb-approval')!)
    expect(panel.getByRole('checkbox', { name: '초대받은 손님', checked: true })).toBeTruthy()
    expect(panel.getByRole('checkbox', { name: '코드 실행', checked: true })).toBeTruthy()
    await click(control('패치에 추가'))
    if (effect === 'runs_code') {
      // The form restored the exact stored rule. Neither the removal nor
      // a redundant replacement should be sent or block navigation.
      expect(q('pb-draft-bar')).toBeNull()
      expect(saveButton().disabled).toBe(true)
      expect(leavePage()).toBe(false)
      expect(transport.savePatch).not.toHaveBeenCalled()
      return
    }
    await save()
    expect(transport.savePatch).toHaveBeenCalledOnce()
    expect(parseToml(wrote(transport)).outside_text).toEqual([rule])
    expect(vi.mocked(transport.savePatch).mock.calls[0]![3]).toBe(initial.patches[0]!.revision)
  })

  it('restores just a partial selection without making a clean patch dirty and drops it on session change', async () => {
    const first = withRules([])
    const transport = makeMockTransport([])
    await mountRack(first, { transport })
    await start()
    await click(control('승인 규칙 추가'))
    expect(leavePage()).toBe(false)
    await click(control('코드 실행'))
    await leaveRack()
    expect(leavePage()).toBe(true)
    const saved = { ...first.patches[0]!, enabled: !first.patches[0]!.enabled }
    const mark = Math.max(0, ...shellToasts.peek().map((t) => t.id))
    vi.mocked(transport.loadSnapshot).mockResolvedValueOnce(ok({ ...first, patches: [first.patches[1]!, saved] }))
    await mountRack(undefined, { transport, requestedPatchId: first.patches[1]!.id })
    await waitFor(() => expect(patchSelect().options).toHaveLength(2))
    expect(patchSelect().value).toBe(saved.id)
    const toasts = shellToasts.peek().filter((t) => t.id > mark)
    expect(toasts.map((t) => t.tone)).toEqual(['info'])
    expect(toasts[0]?.message).toContain(saved.name)
    await start()
    expect(powerButton().getAttribute('aria-checked')).toBe(String(saved.enabled))
    const panel = within(container.querySelector<HTMLElement>('.pb-approval')!)
    expect(panel.getByRole('checkbox', { name: '코드 실행', checked: true })).toBeTruthy()
    expect(saveButton().disabled).toBe(true)
    expect((control('패치에 추가') as HTMLButtonElement).disabled).toBe(true)
    await click(control('취소'))
    expect(leavePage()).toBe(false)
    expect(saveButton().disabled).toBe(true)
    await click(control('승인 규칙 추가'))
    await click(control('초대받은 손님'))
    await leaveRack()
    await act(async () => { bumpSessionEpoch() })
    await mountRack(first, { transport })
    await start()
    expect(leavePage()).toBe(false)
    expect(control('승인 규칙 추가')).toBeTruthy()
    expect(transport.savePatch).not.toHaveBeenCalled()
  })

  it('keeps the rule on its saved patch when the link names a missing patch', async () => {
    const first = withRules([])
    const saved = { ...first.patches[0]!, revision: 'reread' }
    const transport = makeMockTransport([])
    keepUnsavedPatch(first.patches[0]!, false, {
      rule: { initialKeeper: rule.keeper, rule }, patchEdited: false,
    })
    const mark = Math.max(0, ...shellToasts.peek().map((t) => t.id))
    vi.mocked(transport.loadSnapshot).mockResolvedValueOnce(ok({ ...first, patches: [first.patches[1]!, saved] }))
    await mountRack(undefined, { transport, requestedPatchId: 'retired' })
    await waitFor(() => expect(patchSelect().options).toHaveLength(2))
    expect(patchSelect().value).toBe(saved.id)
    const errors = shellToasts.peek().filter((t) => t.id > mark && t.tone === 'error')
    expect(errors).toHaveLength(1)
    expect(errors[0]?.message).toContain('retired')
    expect(errors[0]?.message).not.toContain(saved.id)
    await start()
    await click(control('패치에 추가'))
    await save()
    expect(transport.savePatch).toHaveBeenCalledOnce()
    const [id, toml, , revision] = vi.mocked(transport.savePatch).mock.calls[0]!
    expect(id).toBe(saved.id)
    expect(revision).toBe(saved.revision)
    expect(parseToml(toml).outside_text).toEqual([rule])
  })

  it('distinguishes a new draft from a file with the same id created elsewhere', async () => {
    const first = withRules([])
    const other = { ...first.patches[0]!, id: 'fresh', name: 'other tab', revision: 'theirs' }
    const { send, transport } = await mountListening(first, {
      current: { ...first, patches: [...first.patches, other] },
    })
    await click(q('patchbay-new-patch-btn')!)
    const field = q('patchbay-new-patch-input')!
    await act(async () => { fireEvent.input(field, { target: { value: other.id } }) })
    await act(async () => { fireEvent.submit(field.closest('form')!) })
    await start()
    await add()
    await send(patchbayChanged())
    await waitFor(() => expect(transport.loadSnapshot).toHaveBeenCalledTimes(2))
    expect(patchSelect().value).not.toBe(other.id)
    await choosePatch(other.id)
    await click(q('patchbay-unsaved-cancel')!)
    await save()
    expect(vi.mocked(transport.savePatch).mock.calls[0]).toEqual([
      other.id, expect.stringContaining('[[outside_text]]'), true, undefined,
    ])
  })

  it.each(['delete', 'save'] as const)('reads again when a new rule arrives before a %s receipt', async action => {
    const first = withRules([])
    const newer = withRules([rule])
    const { send, transport } = await mountListening(first, { current: newer })
    const { id } = first.patches[0]!
    let finish!: () => void
    const pending = new Promise<void>(resolve => { finish = resolve })
    await start()
    if (action === 'delete') {
      vi.mocked(transport.deletePatch).mockImplementationOnce(async () => {
        await pending
        return ok({ kind: 'deleted', id })
      })
      await click(q('patchbay-delete-btn')!)
      await click(q('patchbay-delete-btn')!)
    } else {
      vi.mocked(transport.savePatch).mockImplementationOnce(async () => {
        await pending
        return ok({ kind: 'saved', patch: { ...first.patches[0]!, enabled: false, revision: 'accepted' } })
      })
      await click(powerButton())
      await save()
    }
    await send(patchbayChanged())
    await waitFor(() => expect(transport.loadSnapshot).toHaveBeenCalledTimes(2))
    await act(async () => { finish() })
    await waitFor(() => expect(transport.loadSnapshot).toHaveBeenCalledTimes(3))
    if (patchSelect().value !== id) await choosePatch(id)
    await click(powerButton())
    await save()
    const latest = vi.mocked(transport.savePatch).mock.calls.at(-1)!
    expect(latest[1]).toContain('[[outside_text]]')
    expect(latest[3]).toBe(newer.patches[0]!.revision)
  })

  it('asks before keeping a practice patch over an edited approval rule', async () => {
    const first = withRules([])
    const transport = makeMockTransport([])
    await mountRack(first, { transport })
    await start()
    await add()
    await click(q('pb-walkthrough-menu-btn')!)
    await click(q('pb-walkthrough-track-basic-handoff')!)
    for (let i = 0; i < 4; i++) await click(q('pb-walkthrough-autofill')!)
    await click(q('pb-walkthrough-keep')!)
    expect(transport.savePatch).not.toHaveBeenCalled()
    await click(q('patchbay-unsaved-cancel')!)
    await save()
    expect(wrote(transport)).toContain('[[outside_text]]')
    expect(vi.mocked(transport.savePatch).mock.calls[0]![3]).toBe(first.patches[0]!.revision)
  })

  it.each(['add', 'cancel'] as const)('keeps a pending rule through an id collision until %s', async action => {
    const snapshot = withRules([])
    const transport = makeMockTransport([])
    const write = vi.mocked(transport.savePatch)
    let finish!: () => void
    const waiting = new Promise<void>(resolve => { finish = resolve })
    write.mockImplementationOnce(async id => {
      await waiting
      return ok({ kind: 'already_exists', id })
    })
    await mountRack({ ...snapshot, patches: [] }, { transport })
    await connectByDrag()
    const taken = patchSelect().value
    vi.mocked(transport.loadSnapshot).mockResolvedValueOnce(ok({
      ...snapshot, patches: [{ ...snapshot.patches[0]!, id: taken, name: 'another file' }],
    }))
    await start()
    await save()
    expect(write.mock.calls[0]).toEqual([taken, expect.any(String), true, undefined])
    await click(control('승인 규칙 추가'))
    await click(control('초대받은 손님'))
    await act(async () => { finish() })
    await waitFor(() => expect(patchSelect().value).not.toBe(taken))
    const free = patchSelect().value
    expect(free).toBeTruthy()
    const section = container.querySelector<HTMLDetailsElement>('.pb-approval details')!
    section.open = false
    await save()
    expect(write).toHaveBeenCalledOnce()
    expect(section.open).toBe(true)
    expect(document.activeElement).toBe(section.querySelector('select'))
    expect(within(section).getByRole('checkbox', { name: '초대받은 손님', checked: true })).toBeTruthy()
    if (action === 'add') {
      await click(control('코드 실행'))
      await click(control('패치에 추가'))
    } else await click(control('취소'))
    await save()
    expect(write.mock.calls.map(([id, , create, base]) => [id, create, base])).toEqual([
      [taken, true, undefined], [free, true, undefined],
    ])
    const written = parseToml(wrote(transport, 1))
    expect(written.cables).toMatchObject([{ from: OUT_JACK, to: IN_JACK }])
    expect(written.outside_text).toEqual(action === 'add' ? [rule] : undefined)
  })

  it.each(['added', 'pending'] as const)('keeps a rule %s during deletion in a create-only draft', async state => {
    const first = withRules([])
    const transport = makeMockTransport([])
    const { id } = first.patches[0]!
    let finish!: () => void
    const pending = new Promise<void>(resolve => { finish = resolve })
    vi.mocked(transport.deletePatch).mockImplementationOnce(async () => {
      await pending
      return ok({ kind: 'deleted', id })
    })
    await mountRack(first, { transport })
    await start()
    await click(q('patchbay-delete-btn')!)
    await click(q('patchbay-delete-btn')!)
    expect(transport.deletePatch).toHaveBeenCalledOnce()
    if (state === 'added') await add()
    else {
      await click(control('승인 규칙 추가'))
      await click(control('초대받은 손님'))
    }
    await act(async () => { finish() })
    expect(leavePage()).toBe(true)
    if (state === 'pending') {
      await save()
      expect(transport.savePatch).not.toHaveBeenCalled()
      await click(control('코드 실행'))
      await click(control('패치에 추가'))
    }
    await save()
    expect(vi.mocked(transport.savePatch).mock.calls[0]).toEqual([id, expect.any(String), true, undefined])
    expect(parseToml(wrote(transport)).outside_text).toEqual([rule])
  })

  it('cancels a delete confirmation when the stored rules change', async () => {
    const first = withRules([])
    const next = { current: withRules([rule]) }
    const { transport, send } = await mountListening(first, next)
    await start()
    await click(q('patchbay-delete-btn')!)
    expect(q('patchbay-delete-btn')?.dataset.confirm).toBe('true')
    await send(patchbayChanged())
    await waitFor(() => expect(q('patchbay-delete-btn')?.dataset.confirm).toBe('false'))
    await click(q('patchbay-delete-btn')!)
    expect(transport.deletePatch).not.toHaveBeenCalled()
    await click(q('patchbay-delete-btn')!)
    expect(transport.deletePatch).toHaveBeenCalledWith(next.current.patches[0]!.id, next.current.patches[0]!.revision)
  })

  it('deletes only the saved revision that a dirty draft started editing', async () => {
    const first = withRules([])
    const next = { current: withRules([rule]) }
    const { transport, send } = await mountListening(first, next)
    vi.mocked(transport.deletePatch).mockResolvedValueOnce(ok({ kind: 'validation_failure', reason: 'changed elsewhere' }))
    await start()
    await click(powerButton())
    await send(patchbayChanged())
    await waitFor(() => expect(transport.loadSnapshot).toHaveBeenCalledTimes(2))
    await click(q('patchbay-delete-btn')!)
    await click(q('patchbay-delete-btn')!)
    expect(transport.deletePatch).toHaveBeenCalledWith(first.patches[0]!.id, first.patches[0]!.revision)
    expect(saveButton().disabled).toBe(false)
    await save()
    expect(vi.mocked(transport.savePatch).mock.calls[0]![3]).toBe(first.patches[0]!.revision)
  })

  it('keeps the editing revision after an announced rule and copies a rejected draft before a fresh read', async () => {
    const first = withRules([rule])
    const next = { current: withRules([rule, { ...rule, ask: ['writes_outside'] }]) }
    const { transport, send } = await mountListening(first, next)
    const copy = vi.spyOn(clipboard, 'copyToClipboard').mockResolvedValue(true)
    vi.mocked(transport.savePatch).mockResolvedValueOnce(ok({ kind: 'validation_failure', reason: 'changed elsewhere' }))
    await click(powerButton())
    await send(patchbayChanged())
    await waitFor(() => expect(transport.loadSnapshot).toHaveBeenCalledTimes(2))
    await save()
    const firstCall = vi.mocked(transport.savePatch).mock.calls[0]!
    expect(firstCall.slice(2)).toEqual([false, first.patches[0]!.revision])
    expect(q('patchbay-error')?.textContent).toContain('changed elsewhere')
    expect(leavePage()).toBe(true)
    await click(q('patchbay-revert-btn')!)
    await click(q('patchbay-unsaved-copy')!)
    expect(copy).toHaveBeenCalledWith(firstCall[1])
    expect(leavePage()).toBe(true)
    next.current = withRules([rule, rule, rule])
    await click(q('patchbay-unsaved-discard')!)
    expect(transport.loadSnapshot).toHaveBeenCalledTimes(3)
    expect(leavePage()).toBe(false)
    await leaveRack()
    await mountRack(next.current, { transport })
    expect(saveButton().disabled).toBe(true)
    await click(powerButton())
    await save()
    expect(vi.mocked(transport.savePatch).mock.calls[1]![3]).toBe(next.current.patches[0]!.revision)
    expect(wrote(transport, 1).match(/\[\[outside_text\]\]/gu)).toHaveLength(3)
  })

  it.each(['error', 'edit'] as const)('keeps the draft when discard is interrupted by a read %s', async cause => {
    const initial = withRules([rule])
    const transport = makeMockTransport([])
    let release!: () => void
    const held = new Promise<void>(resolve => { release = resolve })
    vi.mocked(transport.loadSnapshot).mockImplementationOnce(async () => {
      await held
      return cause === 'error'
        ? err({ kind: 'network', status: 0, code: 'network', message: 'offline', retryable: true })
        : ok(withRules([]))
    })
    await mountRack(initial, { transport })
    await click(powerButton())
    await click(q('patchbay-revert-btn')!)
    await click(q('patchbay-unsaved-discard')!)
    if (cause === 'edit') await connectByDrag()
    await act(async () => { release() })
    expect(leavePage()).toBe(true)
    if (cause === 'error') expect(q('patchbay-error')?.textContent).toContain('offline')
    await save()
    expect(vi.mocked(transport.savePatch).mock.calls[0]![3]).toBe(initial.patches[0]!.revision)
    expect(wrote(transport)).toContain('enabled = false')
    if (cause === 'edit') expect(wrote(transport)).toContain(OUT_JACK)
  })

  it.each(['before', 'after'] as const)('advances an ordinary edit only from the save received %s returning to Rack', async when => {
    const initial = withRules([rule])
    const transport = makeMockTransport([])
    let finish!: () => void
    const held = new Promise<void>(resolve => { finish = resolve })
    vi.mocked(transport.savePatch).mockImplementationOnce(async () => {
      await held
      return ok({ kind: 'saved', patch: { ...initial.patches[0]!, revision: 'accepted' } })
    })
    await mountRack(initial, { transport })
    await click(powerButton())
    await save()
    await connectByDrag()
    await leaveRack()
    if (when === 'before') await act(async () => { finish() })
    await mountRack(withRules([rule, rule]), { transport })
    if (when === 'after') await act(async () => { finish() })
    await save()
    expect(vi.mocked(transport.savePatch).mock.calls.map(call => call[3]))
      .toEqual([initial.patches[0]!.revision, 'accepted'])
    expect(wrote(transport, 1)).toContain(OUT_JACK)
  })

  it('cannot resume a previous session’s save in a new session with the same file id', async () => {
    const initial = withRules([rule])
    const transport = makeMockTransport([])
    let finish!: () => void
    const held = new Promise<void>(resolve => { finish = resolve })
    vi.mocked(transport.savePatch).mockImplementationOnce(async () => {
      await held
      return ok({ kind: 'saved', patch: { ...initial.patches[0]!, revision: 'old-session' } })
    })
    await mountRack(initial, { transport })
    await click(powerButton())
    await save()
    await leaveRack()
    await act(async () => { bumpSessionEpoch() })
    const next = withRules([rule, rule])
    await mountRack(next, { transport })
    expect(leavePage()).toBe(false)
    await click(powerButton())
    await act(async () => { finish() })
    await save()
    expect(vi.mocked(transport.savePatch).mock.calls[1]![3]).toBe(next.patches[0]!.revision)
  })

  it('remembers a new patch’s first save across unmount without borrowing a newer tab’s revision', async () => {
    const initial = { ...withRules([]), patches: [] }
    const transport = makeMockTransport([])
    let finish!: () => void
    const held = new Promise<void>(resolve => { finish = resolve })
    const saved = { ...blankRackSnapshot().patches[0]!, id: 'patch-1', revision: 'first-save' }
    vi.mocked(transport.savePatch).mockImplementationOnce(async () => {
      await held
      return ok({ kind: 'saved', patch: saved })
    })
    await mountRack(initial, { transport })
    await connectByDrag()
    await save()
    await leaveRack()
    await act(async () => { finish() })
    await mountRack({ ...initial, patches: [{ ...saved, revision: 'another-tab' }] }, { transport })
    await click(powerButton())
    await save()
    expect(vi.mocked(transport.savePatch).mock.calls.map(call => call.slice(2)))
      .toEqual([[true, undefined], [false, 'first-save']])
  })

  it('shows the next patch it hears of after a patch whose first save ended on another rack is deleted', async () => {
    const empty = { ...withRules([]), patches: [] }
    const patch = blankRackSnapshot().patches[0]!
    const saved = { ...patch, id: 'patch-1' }
    const revision = 'first-save'
    const first = makeMockTransport([])
    let finish!: () => void
    const held = new Promise<void>(resolve => { finish = resolve })
    vi.mocked(first.savePatch).mockImplementationOnce(async () => {
      await held
      return ok({ kind: 'saved', patch: { ...saved, revision } })
    })
    await mountRack(empty, { transport: first })
    await connectByDrag()
    await save()
    await leaveRack()
    const next: { current: PatchbaySnapshot } = { current: { ...empty, patches: [{ ...saved, revision }] } }
    const shown = vi.fn()
    const { transport, send } = await mountListening(empty, next, shown)
    await act(async () => { finish() })
    await send(patchbayChanged())
    await waitFor(() => expect(q('patchbay-delete-btn')).not.toBeNull())
    vi.mocked(transport.deletePatch).mockResolvedValueOnce(ok({ kind: 'deleted', id: saved.id }))
    await click(q('patchbay-delete-btn')!)
    await click(q('patchbay-delete-btn')!)
    expect(transport.deletePatch).toHaveBeenCalledWith(saved.id, revision)
    next.current = { ...empty, patches: [{ ...patch, id: 'heard', name: 'heard' }] }
    await send(patchbayChanged())
    await waitFor(() => expect(shown).toHaveBeenLastCalledWith('heard'))
  })

  it('never writes an existing document without its version', async () => {
    const transport = makeMockTransport([])
    const snapshot = withRules([rule])
    await mountRack({ ...snapshot, patches: [{ ...snapshot.patches[0]!, revision: undefined }] }, { transport })
    await click(powerButton())
    await save()
    expect(transport.savePatch).not.toHaveBeenCalled()
    expect(leavePage()).toBe(true)
  })

  it.each(['before', 'after'] as const)('outside_text history consumes a save that finished %s the editor returned', async when => {
    const initial = withRules([rule])
    const transport = makeMockTransport([])
    let release!: () => void
    const held = new Promise<void>((resolve) => { release = resolve })
    vi.mocked(transport.savePatch).mockImplementationOnce(async () => {
      await held
      return ok({ kind: 'saved', patch: withRules([]).patches[0]! })
    })
    await mountRack(initial, { transport })
    await start()
    await remove()
    await save()
    expect(wrote(transport)).toMatch(rootClear)
    await act(async () => { render(null, { container }) })
    if (when === 'before') await act(async () => { release() })
    const reloaded = await mountListening(withRules([]), { current: withRules([rule]) })
    if (when === 'after') await act(async () => { release() })
    await reloaded.send(patchbayChanged())
    await waitFor(() => expect(reloaded.transport.loadSnapshot).toHaveBeenCalledTimes(2))
    await click(powerButton())
    await save()
    noClear(wrote(reloaded.transport))
  })

  it('outside_text history preserves a failed removal after leaving the editor during the request', async () => {
    const initial = withRules([rule])
    const transport = makeMockTransport([])
    let release!: () => void
    const held = new Promise<void>((resolve) => { release = resolve })
    vi.mocked(transport.savePatch).mockImplementationOnce(async () => {
      await held
      return ok({ kind: 'storage_failure', reason: 'disk_full' })
    })
    await mountRack(initial, { transport })
    await start()
    await remove()
    await save()
    await act(async () => { render(null, { container }) })
    await act(async () => { release() })
    await mountRack(initial, { transport })
    await save()
    expect(wrote(transport, 1)).toMatch(rootClear)
  })

  it.each(['old', 'saved'] as const)('outside_text history preserves a later deletion while an addition was saved off screen (%s list)', async list => {
    const initial = withRules([])
    const transport = makeMockTransport([])
    let release!: () => void
    const held = new Promise<void>((resolve) => { release = resolve })
    vi.mocked(transport.savePatch).mockImplementationOnce(async () => {
      await held
      return ok({ kind: 'saved', patch: withRules([rule]).patches[0]! })
    })
    await mountRack(initial, { transport })
    await start()
    await add()
    await save()
    await remove()
    await act(async () => { render(null, { container }) })
    await act(async () => { release() })
    await mountRack(list === 'old' ? initial : withRules([rule]), { transport })
    await save()
    expect(wrote(transport, 1)).toMatch(rootClear)
    expect(vi.mocked(transport.savePatch).mock.calls[1]![3]).toBe(withRules([rule]).patches[0]!.revision)
  })

  it.each(['succeeded', 'failed'] as const)('outside_text history handles reversed responses when the later write %s', async later => {
    const original = withRules([rule])
    const first = makeMockTransport([])
    const added = withRules([rule, rule])
    let finishFirst!: () => void
    const waitFirst = new Promise<void>((resolve) => { finishFirst = resolve })
    vi.mocked(first.savePatch).mockImplementationOnce(async () => {
      await waitFirst
      return ok({ kind: 'saved', patch: added.patches[0]! })
    })
    await mountRack(original, { transport: first })
    await start()
    await click(control('승인 규칙 추가'))
    const pending = within(control('패치에 추가').closest<HTMLElement>('.pb-approval-row')!)
    for (const name of ['초대받은 손님', '코드 실행', '패치에 추가']) await click(pending.getByText(name))
    await save()
    await click(within(container.querySelector<HTMLElement>('.pb-approval')!).getAllByText('규칙 삭제')[1]!)
    await remove()
    await act(async () => { render(null, { container }) })
    const { transport, send } = await mountListening(original, { current: added })
    let finishNext!: () => void
    const waitNext = new Promise<void>((resolve) => { finishNext = resolve })
    vi.mocked(transport.savePatch).mockImplementationOnce(async () => {
      await waitNext
      return later === 'succeeded'
        ? ok({ kind: 'saved', patch: withRules([]).patches[0]! })
        : ok({ kind: 'storage_failure', reason: 'disk_full' })
    })
    await save()
    expect(wrote(transport)).toMatch(rootClear)
    await connectByDrag()
    await act(async () => { finishNext() })
    await act(async () => { finishFirst() })
    await send(patchbayChanged())
    await waitFor(() => expect(transport.loadSnapshot).toHaveBeenCalledTimes(2))
    await save()
    if (later === 'succeeded') noClear(wrote(transport, 1))
    else expect(wrote(transport, 1)).toMatch(rootClear)
  })

  it('clears the stored judges with the save that removes the last one, and not after it', async () => {
    const transport = makeMockTransport([])
    const base = withRules([])
    const judged = { ...base.patches[0]!, judges: [{ id: 'check', order: null, instructions: 'Stop a wrong post.' }] }
    vi.mocked(transport.savePatch).mockResolvedValueOnce(ok({ kind: 'saved', patch: { ...judged, judges: [], revision: 'none' } }))
    await mountRack({ ...base, patches: [judged, base.patches[1]!] }, { transport })
    await start()
    await click(within(q('pb-judges')!).getByText('심판 삭제'))
    await save()
    expect(wrote(transport)).toMatch(/^judges = \[\]\n\n\[patch\]/u)
    await click(powerButton())
    await save()
    expect(wrote(transport, 1)).not.toMatch(/^judges\s*=/mu)
  })

  it('sends one root clear for the last removed row, retries a failed save, then forgets it', async () => {
    const transport = makeMockTransport([])
    const snapshot = withRules([rule])
    vi.mocked(transport.savePatch)
      .mockResolvedValueOnce(ok({ kind: 'storage_failure', reason: 'disk_full' }))
      .mockResolvedValueOnce(ok({ kind: 'saved', patch: withRules([]).patches[0]! }))
    await mountRack(snapshot, { transport })
    await start()
    await remove()
    await save()
    expect(wrote(transport)).toMatch(rootClear)
    await save()
    expect(wrote(transport, 1)).toMatch(rootClear)
    await click(powerButton())
    await save()
    noClear(wrote(transport, 2))
  })

  it.each(['absent', 'empty'] as const)('preserves an %s tab through an announced rule change', async state => {
    const initial = withRules(state === 'absent' ? undefined : [])
    const { send, transport } = await mountListening(initial, { current: withRules([rule]) })
    await click(powerButton())
    await send(patchbayChanged())
    await waitFor(() => expect(transport.loadSnapshot).toHaveBeenCalledTimes(2))
    await save()
    noClear(wrote(transport))
    expect(wrote(transport)).not.toContain('[[outside_text]]')
  })

  it('does not turn adding and undoing a local row into a deletion on a different revision', async () => {
    const { send, transport } = await mountListening(withRules([]), { current: withRules([rule]) })
    await start()
    await add()
    await send(patchbayChanged())
    await waitFor(() => expect(transport.loadSnapshot).toHaveBeenCalledTimes(2))
    await remove()
    await save()
    noClear(wrote(transport))
  })

  it('does not carry a discarded clear to another file', async () => {
    const transport = makeMockTransport([])
    await mountRack(withRules([rule]), { transport })
    await start()
    await remove()
    await choosePatch('triage')
    await click(q('patchbay-unsaved-discard')!)
    await click(powerButton())
    await save()
    expect(vi.mocked(transport.savePatch).mock.calls[0]![0]).toBe('triage')
    noClear(wrote(transport))
  })

  it.each(['before', 'after'] as const)('settles only the edit sent when deletion is %s the save request', async timing => {
    const initial = withRules([rule])
    const { transport, send } = await mountListening(initial, { current: withRules([rule]) })
    let release!: () => void
    const held = new Promise<void>((resolve) => { release = resolve })
    vi.mocked(transport.savePatch).mockImplementationOnce(async () => {
      await held
      return ok({ kind: 'saved', patch: withRules(timing === 'before' ? [] : [rule]).patches[0]! })
    })
    await start()
    await connectByDrag()
    if (timing === 'before') await remove()
    await save()
    if (timing === 'before') await click(q('pb-wake-AT_TICK')!)
    else await remove()
    await act(async () => { release() })
    await send(patchbayChanged())
    await waitFor(() => expect(transport.loadSnapshot).toHaveBeenCalledTimes(2))
    await save()
    expect(wrote(transport, timing === 'before' ? 0 : 1)).toMatch(rootClear)
    noClear(wrote(transport, timing === 'before' ? 1 : 0))
    if (timing === 'before') expect(wrote(transport, 1)).toContain('wake = "at_tick"')
  })

  it('does not authorize deletion of replacement rules announced after a local removal', async () => {
    const first = withRules([rule])
    const newer = withRules([{ ...rule, ask: ['hands_off'] }])
    const { send, transport } = await mountListening(first, { current: newer })
    vi.mocked(transport.savePatch).mockImplementationOnce(async (_id, _toml, createOnly, revision) => {
      expect(createOnly).toBe(false)
      expect(revision).toBe(first.patches[0]!.revision)
      expect(revision).not.toBe(newer.patches[0]!.revision)
      return ok({ kind: 'validation_failure', reason: 'revision conflict' })
    })
    await start()
    await remove()
    await send(patchbayChanged())
    await waitFor(() => expect(transport.loadSnapshot).toHaveBeenCalledTimes(2))
    await save()
    expect(wrote(transport)).toMatch(rootClear)
    expect(q('patchbay-error')?.textContent).toContain('revision conflict')
    expect(leavePage()).toBe(true)
  })

  it('can remove a newly added row while its first save is still pending', async () => {
    const snapshot = withRules([])
    const transport = makeMockTransport([])
    let release!: () => void
    const held = new Promise<void>((resolve) => { release = resolve })
    vi.mocked(transport.savePatch).mockImplementationOnce(async () => {
      await held
      return ok({ kind: 'saved', patch: withRules([rule]).patches[0]! })
    })
    await mountRack(snapshot, { transport })
    await start()
    await add()
    await save()
    await remove()
    await act(async () => { release() })
    await save()
    expect(wrote(transport)).toContain('[[outside_text]]')
    expect(wrote(transport, 1)).toMatch(rootClear)
  })

  it('never treats adding and removing a row on a new file as deleting saved rules', async () => {
    const transport = makeMockTransport([])
    await mountRack(withRules([rule]), { transport })
    await click(q('patchbay-new-patch-btn')!)
    const field = q('patchbay-new-patch-input')!
    await act(async () => { fireEvent.input(field, { target: { value: 'fresh' } }) })
    await act(async () => { fireEvent.submit(field.closest('form')!) })
    await start()
    await add()
    await remove()
    await save()
    expect(vi.mocked(transport.savePatch).mock.calls[0]!.slice(2)).toEqual([true, undefined])
    noClear(wrote(transport))
  })

  it('does not clear a stored patch when opening a template with that id as a copy', async () => {
    const transport = makeMockTransport([])
    const base = withRules([rule])
    const template = makeAndReview()
    const patch = { ...template.patch, outsideText: [rule], revision: 'template' }
    await mountRack({ ...base, patches: [patch], templates: [{ ...template, patch }] }, { transport })
    await openPresetMenu()
    await click(templateItem(template.templateId)!)
    await start()
    await remove()
    await save()
    expect(vi.mocked(transport.savePatch).mock.calls[0]![0]).toBe(template.templateId + '-1')
    expect(vi.mocked(transport.savePatch).mock.calls[0]!.slice(2)).toEqual([true, undefined])
    noClear(wrote(transport))
  })

  it.each(['copy', 'overwrite', 'new'] as const)('keeps approval rules on the correct side of a preset %s', async mode => {
    const prior = { ...rule, ask: ['persists'] }
    const base = withRules([prior])
    const patch = { ...base.patches[0]!, id: 'preset-it-studio', revision: 'target' }
    const transport = makeMockTransport([])
    await mountRack({
      ...base, patches: mode === 'new' ? base.patches : [patch],
      outsideTextPolicy: { ...base.outsideTextPolicy!, effects: ['runs_code', 'persists'] },
    }, { transport })
    await openPresetMenu()
    await click(q('pb-preset-preset-it-studio')!)
    await start()
    await add()
    await click(q('pb-preset-apply')!)
    if (mode !== 'new') {
      await click(q('pb-preset-mode-overwrite')!)
      if (mode === 'copy') await click(q('pb-preset-mode-new')!)
    }
    const summary = q('pb-preset-approval')?.textContent
    await click(q('pb-preset-sheet-submit')!)
    expect(transport.savePatch).toHaveBeenCalledTimes(1)
    const [, toml, createOnly, expectedRevision] = vi.mocked(transport.savePatch).mock.calls[0]!
    expect(toml).toContain('ask = ["runs_code"]')
    expect(toml).toContain('enabled = false')
    if (mode === 'overwrite') {
      expect([createOnly, expectedRevision]).toEqual([false, 'target'])
      expect(toml).toContain('ask = ["persists"]')
      expect(toml.match(/\[\[outside_text\]\]/gu)).toHaveLength(2)
      expect(summary).toContain('기존')
      expect(summary).toContain('저장하거나 변경')
      expect(summary).toContain('기존 승인 규칙도 적용되지 않습니다')
    } else {
      expect([createOnly, expectedRevision]).toEqual([true, undefined])
      expect(toml).not.toContain('persists')
      expect(summary).not.toContain('저장하거나 변경')
    }
    expect(summary).toContain('코드 실행')
    expect(summary).toContain('b-1')
  })

  it.each([
    ['copy', false], ['overwrite', false], ['copy', true], ['overwrite', true],
  ] as const)('never treats a preset %s as a deliberate rule removal (undone preview rule %s)', async (mode, undo) => {
    const base = withRules([rule])
    const patch = { ...base.patches[0]!, id: 'preset-it-studio' }
    const { send, transport: listening } = await mountListening({ ...base, patches: [patch] }, {
      current: { ...base, patches: [{ ...patch, revision: 'other-tab' }] },
    })
    await openPresetMenu()
    await click(q('pb-preset-preset-it-studio')!)
    if (undo) {
      await start()
      await add()
      await remove()
    }
    await click(q('pb-preset-apply')!)
    if (mode === 'overwrite') await click(q('pb-preset-mode-overwrite')!)
    await send(patchbayChanged())
    await waitFor(() => expect(listening.loadSnapshot).toHaveBeenCalledTimes(2))
    await click(q('pb-preset-sheet-submit')!)
    expect(vi.mocked(listening.savePatch).mock.calls[0]!.slice(2))
      .toEqual(mode === 'copy' ? [true, undefined] : [false, patch.revision])
    noClear(wrote(listening))
    expect(wrote(listening).includes('[[outside_text]]')).toBe(mode === 'overwrite')
  })

  it('keeps an unsaved deletion when the same stored document is reopened', async () => {
    const transport = makeMockTransport([])
    const snapshot = withRules([rule])
    await mountRack(snapshot, { transport })
    await start()
    await remove()
    await act(async () => { render(null, { container }) })
    await mountRack(snapshot, { transport })
    await save()
    expect(wrote(transport)).toMatch(rootClear)
  })

  it.each(['removed', 'edited'])('keeps only an explicit removal across a stage drop when the rule was %s', async change => {
    const base = withRules([rule])
    const stages = (cabled: boolean) => ({
      bays: [
        { index: 0, bayId: 'stage-1', title: '1단', pinned: false, modules: [{ address: 'domain:tasks', kind: 'TASKS' as const, slotIndex: 0 }] },
        { index: 1, bayId: 'stage-2', title: '2단', pinned: false, modules: [{ address: 'group:builders', kind: 'GROUP' as const, slotIndex: 0 }] },
      ],
      cables: cabled ? [{ cableId: 'c1', geometry: 'FORWARD' as const, fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 }] : [],
    })
    const stored = { ...base.patches[0]!, mounted: ['domain:tasks', 'group:builders'], layout: stages(false) }
    const afterDrop: PatchbayPatch = {
      ...stored, outsideText: [], revision: 'unsaved-layout',
      cables: [{ id: 'c1', fromJack: OUT_JACK, toJack: IN_JACK, wake: 'NOW', whenFilter: 'any', excludeActor: true, gate: null }],
      layout: stages(true),
    }
    const transport: PatchbayTransport = {
      ...makeMockTransport([]),
      viewDraft: vi.fn(async () => ok({ kind: 'viewed' as const, patch: stored })),
      dockTargets: vi.fn(async () => ok({ kind: 'checked' as const, checks: [
        { takes: false as const, code: 'OUTPUT_ONLY_TARGET' as const, detail: '내보내기만 합니다' }, { takes: true as const },
      ] })),
      dock: vi.fn(async () => ok({ kind: 'docked' as const, patch: afterDrop, focusModule: 'group:builders' })),
    }
    await mountRack({ ...base, patches: [stored],
      outsideTextPolicy: { ...base.outsideTextPolicy!, effects: ['runs_code', 'persists'] },
    }, { transport })
    await start()
    if (change === 'removed') await remove()
    else await click(control('저장하거나 변경'))
    await click(q('pb-view-stage')!)
    await waitFor(() => expect(q('pb-stage-link-domain:tasks')).not.toBeNull())
    await click(q('pb-stage-link-domain:tasks')!)
    await waitFor(() => expect(q('pb-stage-drop-group:builders')).not.toBeNull())
    await click(q('pb-stage-drop-group:builders')!)
    await waitFor(() => expect(q('pb-stage-wire-c1')).not.toBeNull())
    await save()
    expect(vi.mocked(transport.savePatch).mock.calls[0]![3]).toBe(stored.revision)
    if (change === 'removed') expect(wrote(transport)).toMatch(rootClear)
    else noClear(wrote(transport))
  })
})
