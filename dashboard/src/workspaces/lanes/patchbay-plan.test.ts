// @vitest-environment happy-dom
import { act, cleanup, createEvent, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, currentSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { h } from '../../lib/html'
import { err, ok } from '../../lib/result'
import { makeSignedInSession } from '../../test-support/auth-session'
import { inJack, outJack } from '../../lib/patchbay-address'
import { createEmptyPatch, renderPatchToml, type PatchbayCable, type PatchbayPatch, type PatchbaySnapshot } from '../../patchbay/patchbay-model'
import { goalPlan, reviewedConnections, type Proposal } from './patchbay-plan'
import { PatchPlanAction, type PlanActionProps } from './patchbay-plan-sheet'
import { readPlanAnswer, readPlanRuntimes, readReviewedSelection, type PatchPlanner, type PlanAnswer, type ReviewedSelection } from '../../api/patchbay-plan-wire'
import { PatchbayRack } from './patchbay-rack'
import { PatchbayWebhooksDrawer } from './patchbay-webhooks-drawer'
import { clonePatch } from './patchbay-rack-helpers'
import { defaultPatchbayTransport, type PatchbayTransport } from '../../patchbay/patchbay-relay'

const saved: PatchbayPatch = { ...createEmptyPatch('work'), revision: 'first' }
const cable: PatchbayCable = {
  id: 'route', fromJack: outJack('domain:tasks', 'task_submitted'), toJack: inJack('keeper:review', 'inbox'),
  wake: 'NOW', gate: null, excludeActor: false, whenFilter: 'any',
}
const candidate = { ...saved, cables: [cable] }
const requestLine = { id: '1.1', text: '제출할 때 리뷰 담당자에게 전달' }
const proposal: Proposal = {
  evidence: { lines: [requestLine], links: [{ id: cable.id, sources: [requestLine.id] }] },
  examples: [{ from: cable.fromJack, context: 'task' }],
  kind: 'proposed', explanation: '제출 시 리뷰 담당자에게 전달합니다.', added: [cable.id], removed: [],
  toml: renderPatchToml(candidate), sincePrevious: null, activationBlocked: null, note: '반려하면 누구에게 전할까요?',
}
const signed = makeSignedInSession({ role: 'worker' })
const runtime = { id: 'mine', model: 'Reviewer', availability: 'available' as const }
const editor = { ...saved, editBase: { current: saved } }
const snapshot: PatchbaySnapshot = {
  patches: [saved], groups: [], refusedGroups: [], refusedPatches: [], shutGuestPaths: [],
  templates: [], refusedTemplates: [], availableTools: [], availableAddons: [], outJacks: [],
  goalThroughput: { linkedGoalIds: [] }, passageReadError: null, passageUnreadQueues: [],
  passageOldestAt: null, passageUnreadableLines: null, configuredKeeperNames: ['review'], unresolvedKeepers: [],
}
function inputs(ask: PatchPlanner['ask'] = async (_, request) => request.followUp
  ? ok({ kind: 'reply', message: '어느 팀에 알릴까요?' }) : ok(proposal)): PlanActionProps {
  return {
    account: signed.accountId, epoch: currentSessionEpoch(), draft: editor, stored: saved, isNew: false,
    taken: ['work'], groups: new Map(), goals: [], catalog: { keepers: ['review'], groups: [], tools: ['masc_transition'] },
    disabled: false, onOpen: vi.fn(), apply: vi.fn(),
    planner: {
      choices: async () => ok([runtime]), ask: vi.fn(ask),
      review: vi.fn(async () => ok({ ...proposal, sample: null })),
    },
    view: vi.fn(async () => ok({ kind: 'viewed' as const, patch: candidate })),
  }
}
async function requestRevision(view: ReturnType<typeof render>, value: string) {
  fireEvent.change(view.getByLabelText('답변 또는 수정 요청'), { target: { value } })
  await act(async () => { fireEvent.click(view.getByRole('button', { name: '이어서 요청' })) })
}
async function begin(view: ReturnType<typeof render>, plan = requestLine.text) {
  fireEvent.click(view.getByTestId('pb-plan-open'))
  const selector = await view.findByLabelText('내 런타임')
  const submit = view.getByRole('button', { name: '연결 제안받기' })
  fireEvent.change(view.getByLabelText('작업 계획서'), { target: { value: plan } })
  expect(submit.hasAttribute('disabled')).toBe(true)
  fireEvent.change(selector, { target: { value: runtime.id } })
  await act(async () => { fireEvent.click(submit) })
  return submit
}

beforeEach(() => {
  bumpSessionEpoch()
  authSession.value = signed
})
afterEach(() => {
  cleanup()
  resetAuthStateForTests()
  vi.restoreAllMocks()
})

describe('planning a patch', () => {
  it('projects through the server, applies only on request, and saves on the original revision', async () => {
    const { planner, view: viewDraft } = inputs()
    const savePatch = vi.fn(async () => ok({ kind: 'saved' as const, patch: { ...candidate, revision: 'second' } }))
    const transport: PatchbayTransport = {
      ...defaultPatchbayTransport, planner, viewDraft, savePatch, loadSnapshot: async () => ok(snapshot),
    }
    const view = render(h(PatchbayRack, { isAdmin: false, canWrite: true, transport, initialSnapshot: snapshot }))
    await begin(view)
    const apply = await view.findByRole('button', { name: '초안에 반영' })
    expect(planner.ask).toHaveBeenCalledWith(signed.accountId,
      { runtimeId: runtime.id, patchId: 'work', plan: '제출할 때 리뷰 담당자에게 전달',
        draftToml: renderPatchToml(saved), expectedRevision: 'first' }, expect.anything())
    expect(viewDraft).toHaveBeenCalledWith('work', proposal.toml, expect.anything())
    expect(view.queryByTestId('patchbay-unsaved-tag')).toBeNull()
    expect(within(view.getByRole('dialog')).queryByRole('note')).toBeNull()
    expect(savePatch).not.toHaveBeenCalled()
    fireEvent.click(apply)
    expect(view.queryByRole('dialog')).toBeNull()
    expect(view.getByTestId('patchbay-unsaved-tag')).toBeTruthy()
    expect(savePatch).not.toHaveBeenCalled()
    fireEvent.click(view.getByTestId('patchbay-save-btn'))
    await waitFor(() => expect(savePatch).toHaveBeenCalledWith('work', proposal.toml, false, 'first'))
  })

  it('keeps just the second addition, rehearses it, and saves only that checked selection', async () => {
    const done = { ...cable, id: 'done', fromJack: outJack('domain:tasks', 'task_done') }
    const pair = { ...saved, cables: [cable, done] }
    const selected = { ...saved, cables: [done] }
    const single = renderPatchToml(selected)
    const line = { id: '1.2', text: '완료도 알려 주세요.' }
    const { planner } = inputs(async () => ok({
      ...proposal, added: [cable.id, done.id], toml: renderPatchToml(pair),
      examples: [...proposal.examples, { from: done.fromJack, context: 'task' as const }],
      evidence: { lines: [requestLine, line], links: [...proposal.evidence.links, { id: done.id, sources: [line.id] }] },
    }))
    const review = vi.fn<PatchPlanner['review']>(async (_, request) => ok({
      toml: single, added: [done.id], removed: [], activationBlocked: null,
      sample: request.sample && { ...request.sample, effects: [{ kind: 'wake' as const, cables: [done.id] }] },
    }))
    const savePatch = vi.fn(async () => ok({ kind: 'saved' as const, patch: { ...selected, revision: 'second' } }))
    const transport: PatchbayTransport = {
      ...defaultPatchbayTransport, savePatch, planner: { ...planner, review }, loadSnapshot: async () => ok(snapshot),
      viewDraft: async (_, toml) => ok({ kind: 'viewed', patch: toml === single ? selected : pair }),
    }
    const view = render(h(PatchbayRack, { isAdmin: false, canWrite: true, transport, initialSnapshot: snapshot }))
    await begin(view, [requestLine.text, line.text].join('\n'))
    fireEvent.click(view.getByRole('button', { name: /계획 대조/ }))
    const sheet = within(view.getByRole('dialog'))
    fireEvent.click(sheet.getByRole('button', { name: '전체 해제' }))
    expect(sheet.getByRole('button', { name: '선택 검사' })).toHaveProperty('disabled', true)
    expect(sheet.getByRole('button', { name: '사건 시험' })).toHaveProperty('disabled', true)
    fireEvent.click(sheet.getByRole('checkbox', { name: /작업 완료/ }))
    fireEvent.click(sheet.getByRole('button', { name: '사건 시험' }))
    expect(review).not.toHaveBeenCalled()
    expect(sheet.getByRole('button', { name: '시험하기' })).toHaveProperty('disabled', true)
    expect(sheet.getByRole('option', { name: /작업 제출.*직접 연결 없음/ })).toHaveProperty('value', cable.fromJack)
    fireEvent.change(sheet.getByLabelText('시험할 사건'), { target: { value: done.fromJack } })
    expect(sheet.queryByRole('button', { name: '초안에 반영' })).toBeNull()
    await act(async () => { fireEvent.click(sheet.getByRole('button', { name: '시험하기' })) })
    expect(review).toHaveBeenCalledExactlyOnceWith(signed.accountId, {
      patchId: 'work', draftToml: renderPatchToml(saved), selectionToml: single,
      runtimeId: runtime.id, expectedRevision: saved.revision,
      sample: { from: done.fromJack, actor: null, goalId: null },
    }, expect.anything())
    const result = within(sheet.getByRole('region', { name: '가상 사건 결과' }))
    expect(result.getByText(/작업 완료.*review/)).toBeTruthy()
    expect(result.queryByText(/작업 제출/)).toBeNull()
    expect(view.queryByTestId('patchbay-unsaved-tag')).toBeNull()
    expect(planner.ask).toHaveBeenCalledTimes(1)
    fireEvent.click(sheet.getByRole('button', { name: '초안에 반영' }))
    expect(view.getByTestId('patchbay-unsaved-tag')).toBeTruthy()
    expect(savePatch).not.toHaveBeenCalled()
    fireEvent.click(view.getByTestId('patchbay-save-btn'))
    await waitFor(() => expect(savePatch).toHaveBeenCalledExactlyOnceWith('work', single, false, saved.revision))
  })

  it('keeps an original route when its removal is unchecked and discards a cancelled review', async () => {
    const old = { ...cable, id: 'old', fromJack: outJack('domain:tasks', 'task_created') }
    const original = { ...saved, cables: [old] }
    const keep = { ...original, cables: [old, cable] }
    const props = inputs(async () => ok({
      ...proposal, removed: [old.id],
      evidence: { lines: [requestLine], links: [...proposal.evidence.links, { id: old.id, sources: [requestLine.id] }] },
    }))
    const review = vi.fn<PatchPlanner['review']>(async (_, request) => ok({
      toml: request.selectionToml, added: [cable.id], removed: [], sample: null, activationBlocked: null,
    }))
    const view = render(h(PatchPlanAction, {
      ...props, draft: { ...original, editBase: { current: original } }, stored: original,
      planner: { ...props.planner, review },
      view: async (_: string, toml: string) => ok({ kind: 'viewed' as const, patch: toml === proposal.toml ? candidate : keep }),
    }))
    await begin(view)
    fireEvent.click(view.getByRole('button', { name: /계획 대조/ }))
    fireEvent.click(view.getByRole('checkbox', { name: /제거/ }))
    await act(async () => { fireEvent.click(view.getByRole('button', { name: '선택 검사' })) })
    expect(review.mock.calls[0]?.[1].selectionToml).toBe(renderPatchToml(keep))
    fireEvent.click(view.getByRole('button', { name: '다시 선택' }))
    expect(view.getByRole('checkbox', { name: /제거/ })).toHaveProperty('checked', false)
    fireEvent.click(view.getByRole('button', { name: '선택 취소' }))
    expect(props.apply).not.toHaveBeenCalled()
    fireEvent.click(view.getByRole('button', { name: '초안에 반영' }))
    expect(props.apply).toHaveBeenCalledWith(expect.objectContaining({ cables: [cable] }))
  })

  it('reuses an uncited line as editable input and never sends it automatically', async () => {
    const omitted = { id: '1.2', text: '누가 반려를 확인하나요?' }
    const props = inputs(async () => ok({
      ...proposal, evidence: { ...proposal.evidence, lines: [requestLine, omitted] },
    }))
    const view = render(h(PatchPlanAction, props))
    await begin(view, [requestLine.text, omitted.text].join('\n'))
    fireEvent.click(view.getByRole('button', { name: /계획 대조/ }))
    fireEvent.click(view.getByText(/인용 안 된 원문/))
    fireEvent.click(view.getByRole('button', { name: '수정 요청에 담기' }))
    expect(view.getByLabelText('답변 또는 수정 요청')).toHaveProperty('value', omitted.text)
    expect(view.getByRole('button', { name: '초안에 반영' })).toHaveProperty('disabled', true)
    expect(props.planner.ask).toHaveBeenCalledTimes(1)
    expect(props.planner.review).not.toHaveBeenCalled()
  })

  it.each(['changed route', 'unknown cable', 'wrong event', 'missing trial'] as const)(
    'refuses a review for a different selection or event (%s)', async fault => {
      const props = inputs()
      const other = { ...candidate, cables: [{ ...cable, excludeActor: true }] }
      const verify: PatchPlanner['review'] = async () => ok({
        ...proposal, toml: fault === 'changed route' ? renderPatchToml(other) : proposal.toml,
        sample: fault === 'missing trial' ? null : {
          from: fault === 'wrong event' ? outJack('domain:tasks', 'task_done') : cable.fromJack,
          actor: null, goalId: null, effects: [{ kind: 'wake', cables: [fault === 'unknown cable' ? 'bad' : cable.id] }],
        },
      })
      const view = render(h(PatchPlanAction, {
        ...props, planner: { ...props.planner, review: verify },
        view: async (_: string, toml: string) => ok({ kind: 'viewed' as const, patch: toml === proposal.toml ? candidate : other }),
      }))
      await begin(view)
      fireEvent.click(view.getByRole('button', { name: /계획 대조/ }))
      fireEvent.click(view.getByRole('button', { name: '사건 시험' }))
      fireEvent.change(view.getByLabelText('시험할 사건'), { target: { value: cable.fromJack } })
      await act(async () => { fireEvent.click(view.getByRole('button', { name: '시험하기' })) })
      expect(view.getByRole('alert')).toBeTruthy()
      expect(view.queryByRole('button', { name: '초안에 반영' })).toBeNull()
      fireEvent.click(view.getByRole('button', { name: '다시 선택' }))
      expect(view.getByRole('checkbox')).toHaveProperty('checked', true)
      expect(props.apply).not.toHaveBeenCalled()
    })

  it('sends a workspace verdict producer without making that Keeper the reviewer', async () => {
    const from = outJack('domain:verifier', 'verdict_approved')
    const patch = { ...saved, cables: [{ ...cable, fromJack: from }] }
    const edit: Proposal = { ...proposal, toml: renderPatchToml(patch), examples: [{ from, context: 'verdict' }] }
    const props = inputs(async () => ok(edit))
    const review = vi.fn<PatchPlanner['review']>(async (_, request) => ok({
      ...edit, sample: request.sample && { ...request.sample, effects: [{ kind: 'wake' as const, cables: [cable.id] }] },
    }))
    const view = render(h(PatchPlanAction, {
      ...props, planner: { ...props.planner, review }, view: async () => ok({ kind: 'viewed' as const, patch }),
    }))
    await begin(view)
    const click = (name: string | RegExp) => fireEvent.click(view.getByRole('button', { name }))
    click(/계획 대조/)
    click('사건 시험')
    fireEvent.change(view.getByLabelText('시험할 사건'), { target: { value: from } })
    fireEvent.change(view.getByLabelText('작업한 Keeper'), { target: { value: 'review' } })
    await act(async () => { click('시험하기') })
    expect(review.mock.calls[0]?.[1].sample).toEqual({ from, actor: null, producer: 'review', goalId: null })
    expect(view.getByRole('region', { name: '가상 사건 결과' })).toBeTruthy()
    click('다른 사건')
    fireEvent.change(view.getByLabelText('작업한 Keeper'), { target: { value: '' } })
    await act(async () => { click('시험하기') })
    expect(review.mock.calls[1]?.[1].sample).toEqual({ from, actor: null, goalId: null })
  })

  it('rehearses a personal approval with a named tool, rejecting results for a different tool', async () => {
    const from = outJack('keeper:review', 'approval_requested')
    const patch = { ...saved, cables: [{ ...cable, fromJack: from, whenFilter: 'tool:masc_claim' }] }
    const edit: Proposal = { ...proposal, toml: renderPatchToml(patch), examples: [{ from, context: 'approval' }] }
    const props = inputs(async () => ok(edit))
    const review = vi.fn<PatchPlanner['review']>(async (_, request) => ok({
      ...edit, sample: request.sample && {
        ...request.sample, effects: [], skipped: [{ cable: cable.id, reason: 'tool_mismatch' as const }],
      },
    }))
    review.mockResolvedValueOnce(ok({
      ...edit, sample: { from, actor: null, goalId: null, toolName: 'masc_claim', effects: [] },
    }))
    const view = render(h(PatchPlanAction, {
      ...props, planner: { ...props.planner, review }, view: async () => ok({ kind: 'viewed' as const, patch }),
    }))
    await begin(view)
    const click = (name: string | RegExp) => fireEvent.click(view.getByRole('button', { name }))
    click(/계획 대조/)
    click('사건 시험')
    fireEvent.change(view.getByLabelText('시험할 사건'), { target: { value: from } })
    expect(view.queryByLabelText('사건 작성자')).toBeNull()
    fireEvent.change(view.getByLabelText('승인 요청 도구'), { target: { value: 'masc_transition' } })
    await act(async () => { click('시험하기') })
    expect(review.mock.calls[0]?.[1].sample).toEqual({ from, actor: null, toolName: 'masc_transition', goalId: null })
    expect(view.queryByRole('button', { name: '초안에 반영' })).toBeNull()
    expect(view.getByRole('alert')).toBeTruthy()
    await act(async () => { click('시험하기') })
    const answer = view.getByRole('region', { name: '가상 사건 결과' })
    expect(answer.textContent).toContain('masc_transition')
    expect(answer.querySelector('[data-skip="tool_mismatch"]')?.textContent).toContain('masc_claim')
    expect(props.apply).not.toHaveBeenCalled()
  })

  it('keeps conditions when repeating a trial but never sends them in a plain check', async () => {
    const props = inputs()
    const review = vi.fn<PatchPlanner['review']>(async (_, request) => ok({
      ...proposal, sample: request.sample && { ...request.sample, effects: [] },
    }))
    const view = render(h(PatchPlanAction, { ...props, planner: { ...props.planner, review } }))
    await begin(view)
    const click = (name: string | RegExp) => fireEvent.click(view.getByRole('button', { name }))
    click(/계획 대조/)
    click('사건 시험')
    fireEvent.change(view.getByLabelText('시험할 사건'), { target: { value: cable.fromJack } })
    fireEvent.change(view.getByLabelText('사건 작성자'), { target: { value: 'review' } })
    await act(async () => { click('시험하기') })
    expect(review.mock.calls[0]?.[1].sample).toEqual({ from: cable.fromJack, actor: 'review', goalId: null })
    click('다른 사건')
    expect(view.getByLabelText('사건 작성자')).toHaveProperty('value', 'review')
    expect(view.queryByRole('button', { name: '초안에 반영' })).toBeNull()
    click('다시 선택')
    expect(review).toHaveBeenCalledTimes(1)
    await act(async () => { click('선택 검사') })
    expect(review.mock.calls[1]?.[1]).toEqual({ ...review.mock.calls[0]?.[1], sample: null })
    expect(view.queryByRole('region', { name: '가상 사건 결과' })).toBeNull()
    expect(props.planner.ask).toHaveBeenCalledTimes(1)
    expect(props.apply).not.toHaveBeenCalled()
  })

  it('distinguishes a trial blocked at activation from one with no deliveries', async () => {
    const props = inputs()
    const review = vi.fn<PatchPlanner['review']>(async () => ok({
      ...proposal, activationBlocked: 'activation unavailable', sample: null,
    }))
    const view = render(h(PatchPlanAction, { ...props, planner: { ...props.planner, review } }))
    await begin(view)
    fireEvent.click(view.getByRole('button', { name: /계획 대조/ }))
    fireEvent.click(view.getByRole('button', { name: '사건 시험' }))
    fireEvent.change(view.getByLabelText('시험할 사건'), { target: { value: cable.fromJack } })
    await act(async () => { fireEvent.click(view.getByRole('button', { name: '시험하기' })) })
    expect(review.mock.calls[0]?.[1].sample?.from).toBe(cable.fromJack)
    expect(view.getByRole('alert').textContent).toContain('activation unavailable')
    expect(view.queryByRole('region', { name: '가상 사건 결과' })).toBeNull()
    expect(view.queryByRole('button', { name: '다른 사건' })).toBeNull()
    expect(props.apply).not.toHaveBeenCalled()
    fireEvent.click(view.getByRole('button', { name: '초안에 반영' }))
    expect(props.apply).toHaveBeenCalledExactlyOnceWith(expect.objectContaining({ enabled: false, cables: [cable] }))
  })

  it('discards a late trial if the writer has returned to the connection list', async () => {
    const props = inputs()
    let finish!: (answer: ReviewedSelection) => void
    const pending = new Promise<ReviewedSelection>(resolve => { finish = resolve })
    const review = vi.fn<PatchPlanner['review']>(async () => ok(await pending))
    const view = render(h(PatchPlanAction, { ...props, planner: { ...props.planner, review } }))
    await begin(view)
    fireEvent.click(view.getByRole('button', { name: /계획 대조/ }))
    fireEvent.click(view.getByRole('button', { name: '사건 시험' }))
    fireEvent.change(view.getByLabelText('시험할 사건'), { target: { value: cable.fromJack } })
    fireEvent.click(view.getByRole('button', { name: '시험하기' }))
    fireEvent.click(view.getByRole('button', { name: '다시 선택' }))
    expect(review.mock.calls[0]?.[2].aborted).toBe(true)
    fireEvent.click(view.getByRole('checkbox'))
    await act(async () => {
      finish({ ...proposal, sample: { from: cable.fromJack, actor: null, goalId: null, effects: [] } })
      await pending
    })
    expect(view.getByRole('checkbox')).toHaveProperty('checked', false)
    expect(view.queryByRole('button', { name: '초안에 반영' })).toBeNull()
    expect(props.view).toHaveBeenCalledTimes(1)
    expect(props.apply).not.toHaveBeenCalled()
  })

  it('aborts a pending selection when the stored revision changes', async () => {
    const props = inputs()
    let finish!: (answer: ReviewedSelection) => void
    const pending = new Promise<ReviewedSelection>(resolve => { finish = resolve })
    const review = vi.fn<PatchPlanner['review']>(async () => ok(await pending))
    const scene = { ...props, planner: { ...props.planner, review } }
    const view = render(h(PatchPlanAction, scene))
    await begin(view)
    fireEvent.click(view.getByRole('button', { name: /계획 대조/ }))
    fireEvent.click(view.getByRole('button', { name: '선택 검사' }))
    view.rerender(h(PatchPlanAction, { ...scene, stored: { ...saved, revision: 'new' } }))
    expect(review.mock.calls[0]?.[2].aborted).toBe(true)
    await act(async () => { finish({ ...proposal, sample: null }); await pending })
    expect(view.queryByRole('button', { name: '초안에 반영' })).toBeNull()
    expect(props.view).toHaveBeenCalledTimes(1)
    expect(props.apply).not.toHaveBeenCalled()
  })

  it('rejects ungrounded lines, unrelated carryover and unknown routing results', () => {
    for (const link of [{ id: cable.id, sources: ['not-in-plan'] }, { id: cable.id, previousId: cable.id }]) {
      expect(reviewedConnections(saved, candidate, {
        ...proposal, evidence: { lines: [requestLine], links: [link] },
      }).ok).toBe(false)
    }
    expect(() => readReviewedSelection({
      kind: 'checked', toml: proposal.toml, added: [cable.id], removed: [], activation_blocked: null,
      sample: { from: cable.fromJack, actor: null, goal_id: null, effects: [{ kind: 'unknown', cables: [cable.id] }] },
    })).toThrow()
  })

  it('starts an unsaved, switched-off document on an empty rack', async () => {
    const base = inputs()
    const props = { ...base, draft: null, stored: null, taken: [],
      view: async (id: string) => ok({ kind: 'viewed' as const, patch: { ...candidate, id } }) }
    const view = render(h(PatchPlanAction, props))
    await begin(view)
    fireEvent.click(await view.findByRole('button', { name: '초안에 반영' }))
    expect(props.planner.ask).toHaveBeenCalledWith(signed.accountId, expect.objectContaining({ expectedRevision: null }), expect.anything())
    expect(props.apply).toHaveBeenCalledWith(expect.objectContaining({ enabled: false, cables: [cable] }))
    fireEvent.click(view.getByTestId('pb-plan-open'))
    await view.findByLabelText('내 런타임')
    expect(view.getByLabelText('작업 계획서')).toHaveProperty('value', '')
  })

  it('resumes the new id and plan after Escape and requires a fresh runtime choice', async () => {
    const props = { ...inputs(), draft: null, stored: null, taken: [] }
    const view = render(h(PatchPlanAction, props))
    const open = view.getByTestId('pb-plan-open')
    fireEvent.click(open)
    const select = await view.findByLabelText('내 런타임')
    fireEvent.change(select, { target: { value: runtime.id } })
    fireEvent.change(view.getByLabelText('새 패치 ID'), { target: { value: 'new-review' } })
    fireEvent.change(view.getByLabelText('작업 계획서'), { target: { value: '검수 요청\n담당자에게 전달' } })
    fireEvent(view.getByRole('dialog'), new Event('cancel', { cancelable: true }))
    expect(view.queryByRole('dialog')).toBeNull()

    fireEvent.click(open)
    const next = await view.findByLabelText('내 런타임')
    expect(view.getByLabelText('새 패치 ID')).toHaveProperty('value', 'new-review')
    expect(view.getByLabelText('작업 계획서')).toHaveProperty('value', '검수 요청\n담당자에게 전달')
    const submit = view.getByRole('button', { name: '연결 제안받기' })
    expect(submit).toHaveProperty('disabled', true)
    expect(props.planner.ask).not.toHaveBeenCalled()
    fireEvent.change(next, { target: { value: runtime.id } })
    expect(submit).toHaveProperty('disabled', false)
    expect(props.planner.ask).not.toHaveBeenCalled()
  })

  it('keeps the input when closed during a request and ignores its late result after reopening', async () => {
    let finish!: (answer: PlanAnswer) => void
    const pending = new Promise<PlanAnswer>((resolve) => { finish = resolve })
    const props = inputs(async () => ok(await pending))
    const view = render(h(PatchPlanAction, props))
    await begin(view)
    fireEvent.click(view.getByRole('button', { name: '닫기' }))
    fireEvent.click(view.getByTestId('pb-plan-open'))
    await view.findByLabelText('내 런타임')
    await act(async () => { finish(proposal); await pending })
    expect(view.getByLabelText('작업 계획서')).toHaveProperty('value', '제출할 때 리뷰 담당자에게 전달')
    expect(props.planner.ask).toHaveBeenCalledTimes(1)
    expect(props.view).not.toHaveBeenCalled()
    expect(props.apply).not.toHaveBeenCalled()
  })

  it('lets the writer clear the plan on the rack without making a patch edit', async () => {
    const { planner, view: viewDraft } = inputs()
    const savePatch = vi.fn()
    const transport = { ...defaultPatchbayTransport, planner, viewDraft, savePatch, loadSnapshot: async () => ok(snapshot) }
    const view = render(h(PatchbayRack, { isAdmin: false, canWrite: true, transport, initialSnapshot: snapshot }))
    const open = async () => {
      fireEvent.click(view.getByTestId('pb-plan-open'))
      await view.findByLabelText('내 런타임')
      return view.getByLabelText('작업 계획서')
    }
    const close = () => fireEvent.click(within(view.getByRole('dialog')).getByRole('button', { name: '닫기' }))
    fireEvent.change(await open(), { target: { value: '검수 요청' } })
    close()
    const resumed = await open()
    expect(resumed).toHaveProperty('value', '검수 요청')
    fireEvent.change(resumed, { target: { value: '' } })
    close()
    expect(await open()).toHaveProperty('value', '')
    expect(view.queryByTestId('patchbay-unsaved-tag')).toBeNull()
    expect(planner.ask).not.toHaveBeenCalled()
    expect(savePatch).not.toHaveBeenCalled()
  })

  it('keeps the plan when a live refresh follows another copy of the same saved edit', async () => {
    const props = inputs()
    const view = render(h(PatchPlanAction, props))
    fireEvent.click(view.getByTestId('pb-plan-open'))
    fireEvent.change(await view.findByLabelText('내 런타임'), { target: { value: runtime.id } })
    fireEvent.change(view.getByLabelText('작업 계획서'), { target: { value: '검수 요청' } })
    fireEvent.click(view.getByRole('button', { name: '닫기' }))
    const listed = { ...saved }
    view.rerender(h(PatchPlanAction, { ...props, draft: clonePatch(listed), stored: listed }))
    fireEvent.click(view.getByTestId('pb-plan-open'))
    expect(await view.findByLabelText('내 런타임')).toHaveProperty('value', '')
    expect(view.getByLabelText('작업 계획서')).toHaveProperty('value', '검수 요청')
    expect(props.planner.ask).not.toHaveBeenCalled()
    expect(props.apply).not.toHaveBeenCalled()
  })

  it.each(['owner', 'operator', 'read-only'] as const)('forgets the plan when a refresh changes %s even if the revision is identical', async (change) => {
    const props = inputs()
    const view = render(h(PatchPlanAction, props))
    fireEvent.click(view.getByTestId('pb-plan-open'))
    await view.findByLabelText('내 런타임')
    fireEvent.change(view.getByLabelText('작업 계획서'), { target: { value: '검수 요청' } })
    fireEvent.click(view.getByRole('button', { name: '닫기' }))
    const listed: PatchbayPatch = {
      ...saved, operatorAuthority: change === 'operator',
      access: { editable: change !== 'read-only', deletable: false, owner: change === 'owner' ? { id: 'other', mine: false } : null },
    }
    view.rerender(h(PatchPlanAction, { ...props, draft: clonePatch(listed), stored: listed }))
    // Returning to the old authority must not bring the discarded text back.
    view.rerender(h(PatchPlanAction, props))
    fireEvent.click(view.getByTestId('pb-plan-open'))
    await view.findByLabelText('내 런타임')
    expect(view.getByLabelText('작업 계획서')).toHaveProperty('value', '')
    expect(props.planner.ask).not.toHaveBeenCalled()
  })

  it.each(['session', 'editor', 'revision'] as const)('drops paused input on a change of %s', async (change) => {
    const props = inputs()
    const view = render(h(PatchPlanAction, props))
    fireEvent.click(view.getByTestId('pb-plan-open'))
    await view.findByLabelText('내 런타임')
    fireEvent.change(view.getByLabelText('작업 계획서'), { target: { value: '검수 요청' } })
    fireEvent.click(view.getByRole('button', { name: '닫기' }))
    if (change === 'session') {
      act(() => { bumpSessionEpoch() })
      view.rerender(h(PatchPlanAction, { ...props, epoch: currentSessionEpoch() }))
    } else if (change === 'editor') {
      view.rerender(h(PatchPlanAction, { ...props, draft: { ...editor, cables: [cable] } }))
    } else {
      view.rerender(h(PatchPlanAction, { ...props, stored: { ...saved, revision: 'next' } }))
    }
    fireEvent.click(view.getByTestId('pb-plan-open'))
    await view.findByLabelText('내 런타임')
    expect(view.getByLabelText('작업 계획서')).toHaveProperty('value', '')
    expect(props.planner.ask).not.toHaveBeenCalled()
  })

  it('does not ask for a new id that is invalid or already in use', async () => {
    const props = { ...inputs(), draft: null, stored: null, taken: ['held'] }
    const view = render(h(PatchPlanAction, props))
    fireEvent.click(view.getByTestId('pb-plan-open'))
    const runtimeSelect = await view.findByLabelText('내 런타임')
    fireEvent.change(view.getByLabelText('작업 계획서'), { target: { value: '작업 검토' } })
    fireEvent.change(runtimeSelect, { target: { value: runtime.id } })
    const id = view.getByLabelText('새 패치 ID')
    const button = view.getByRole('button', { name: '연결 제안받기' })
    for (const invalid of ['held', 'review--queue', 'review-', 'x'.repeat(65)]) {
      fireEvent.change(id, { target: { value: invalid } })
      expect(button.hasAttribute('disabled')).toBe(true)
      fireEvent.click(button)
    }
    expect(props.planner.ask).not.toHaveBeenCalled()
    fireEvent.change(id, { target: { value: 'review-queue' } })
    expect(button.hasAttribute('disabled')).toBe(false)
  })

  it('keeps the words of a new plan when its id is taken and blocks sending until it is changed', async () => {
    const props = { ...inputs(), draft: null, stored: null, taken: ['held'] }
    const view = render(h(PatchPlanAction, props))
    fireEvent.click(view.getByTestId('pb-plan-open'))
    await view.findByLabelText('내 런타임')
    fireEvent.change(view.getByLabelText('새 패치 ID'), { target: { value: 'held' } })
    fireEvent.change(view.getByLabelText('작업 계획서'), { target: { value: '검수 요청' } })
    fireEvent(view.getByRole('dialog'), new Event('cancel', { cancelable: true }))
    fireEvent.click(view.getByTestId('pb-plan-open'))
    fireEvent.change(await view.findByLabelText('내 런타임'), { target: { value: runtime.id } })
    expect(view.getByLabelText('작업 계획서')).toHaveProperty('value', '검수 요청')
    const submit = view.getByRole('button', { name: '연결 제안받기' })
    expect(submit).toHaveProperty('disabled', true)
    fireEvent.click(submit)
    expect(props.planner.ask).not.toHaveBeenCalled()
    fireEvent.change(view.getByLabelText('새 패치 ID'), { target: { value: 'available' } })
    await act(async () => { fireEvent.click(submit) })
    expect(props.planner.ask).toHaveBeenCalledWith(props.account,
      expect.objectContaining({ patchId: 'available', plan: '검수 요청', expectedRevision: null }), expect.anything())
  })

  it('requires an explicit new choice after the account becomes eligible', async () => {
    const props = inputs()
    let eligible = false
    const choices: PatchPlanner['choices'] = async () => ok([
      { ...runtime, availability: eligible ? 'available' : 'unsupported' },
    ])
    const view = render(h(PatchPlanAction, { ...props, planner: { ...props.planner, choices } }))
    fireEvent.click(view.getByTestId('pb-plan-open'))
    const selector = await view.findByLabelText('내 런타임')
    const submit = view.getByRole('button', { name: '연결 제안받기' })
    fireEvent.change(view.getByLabelText('작업 계획서'), { target: { value: '제출 작업 검토' } })
    fireEvent.change(selector, { target: { value: runtime.id } })
    fireEvent.click(submit)
    expect(props.planner.ask).not.toHaveBeenCalled()
    eligible = true
    await act(async () => { fireEvent.click(view.getByRole('button', { name: '런타임 다시 읽기' })) })
    expect(submit.hasAttribute('disabled')).toBe(true)
    fireEvent.change(await view.findByLabelText('내 런타임'), { target: { value: runtime.id } })
    const selected = view.getByText(runtime.id).closest('details')!
    const summary = within(selected).getByText('선택한 런타임 ID 확인')
    const reveal = vi.spyOn(selected, 'scrollIntoView')
    expect(selected.open).toBe(false)
    fireEvent.click(summary)
    expect(selected.open).toBe(true)
    expect(reveal).toHaveBeenCalledExactlyOnceWith({ block: 'nearest', inline: 'nearest' })
    fireEvent.click(summary)
    expect(selected.open).toBe(false)
    expect(reveal).toHaveBeenCalledTimes(1)
    expect(props.planner.ask).not.toHaveBeenCalled()
    await act(async () => { fireEvent.click(submit) })
    expect(props.planner.ask).toHaveBeenCalledExactlyOnceWith(
      signed.accountId, expect.objectContaining({ runtimeId: runtime.id, plan: '제출 작업 검토' }), expect.anything())
  })

  it('shows gate behaviour from the checked cable even if the model describes waiting', async () => {
    const gated = { ...saved, cables: [{ ...cable, gate: 'approval_clear' }] }
    const props = inputs(async () => ok({
      ...proposal, toml: renderPatchToml(gated), explanation: '승인이 끝날 때까지 기다립니다.',
    }))
    const view = render(h(PatchPlanAction, {
      ...props, view: async () => ok({ kind: 'viewed' as const, patch: gated }),
    }))
    await begin(view)
    await view.findByRole('button', { name: '초안에 반영' })
    expect(within(view.getByRole('dialog')).getByRole('note')).toBeTruthy()
    expect(view.queryByText(saved.revision!)).toBeNull()
    fireEvent.click(view.getByRole('button', { name: /대화 기록/ }))
    const history = within(view.getByRole('region', { name: '대화 기록' }))
    expect(history.getByText(saved.revision!)).toBeTruthy()
    expect(history.getByText(runtime.id)).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: '검토로 돌아가기' }))
    expect(props.apply).not.toHaveBeenCalled()
    fireEvent.click(view.getByRole('button', { name: '초안에 반영' }))
    expect(props.apply).toHaveBeenCalledWith(expect.objectContaining({ cables: gated.cables }))
  })

  it('keeps the question in view and answers on the original version without sending other context', async () => {
    const question = '어느 팀인가요?'
    const props = inputs(async (_, request) => request.followUp ? ok(proposal) : ok({ kind: 'reply', message: question }))
    const view = render(h(PatchPlanAction, props))
    await begin(view)
    await view.findByText(question)
    expect(props.view).not.toHaveBeenCalled()
    expect(props.apply).not.toHaveBeenCalled()
    expect(view.queryByRole('button', { name: '초안에 반영' })).toBeNull()
    fireEvent.change(view.getByLabelText('답변 또는 수정 요청'), { target: { value: '검수팀입니다.' } })
    expect(view.getByText(question)).toBeTruthy()
    await act(async () => { fireEvent.click(view.getByRole('button', { name: '이어서 요청' })) })
    expect(props.planner.ask).toHaveBeenLastCalledWith(signed.accountId, {
      runtimeId: runtime.id, patchId: saved.id, plan: '검수팀입니다.', draftToml: renderPatchToml(saved),
      expectedRevision: saved.revision,
      followUp: { history: [{ request: '제출할 때 리뷰 담당자에게 전달', answer: question }], proposalToml: null },
    }, expect.anything())
    fireEvent.click(await view.findByRole('button', { name: '초안에 반영' }))
    expect(props.apply).toHaveBeenCalledWith(expect.objectContaining({ cables: [cable] }))
  })

  it('continues a checked proposal through a clarification, then applies only the cumulative edit', async () => {
    const nextCable = { ...cable, id: 'done', fromJack: outJack('domain:tasks', 'task_done') }
    const both = { ...candidate, cables: [cable, nextCable] }
    const updated = { ...proposal, added: [cable.id, nextCable.id], note: null, toml: renderPatchToml(both),
      evidence: {
        lines: [requestLine, { id: '2.1', text: '완료할 때도 알려줘' }, { id: '3.1', text: '같은 사람에게' }],
        links: [{ id: cable.id, previousId: cable.id }, { id: nextCable.id, sources: ['2.1', '3.1'] }],
      },
      sincePrevious: { added: [nextCable.id], removed: [] } }
    const question = '완료되면 어느 분에게 알릴까요?'
    const props = inputs(async (_, request) => {
      if (!request.followUp) return ok(proposal)
      if (request.plan === '완료할 때도 알려줘') return ok({ kind: 'reply', message: question })
      return ok(updated)
    })
    const viewDraft = async (_: string, toml: string) =>
      ok({ kind: 'viewed' as const, patch: toml === updated.toml ? both : candidate })
    const savePatch = vi.fn(async () => ok({ kind: 'saved' as const, patch: { ...both, revision: 'second' } }))
    const transport: PatchbayTransport = {
      ...defaultPatchbayTransport, planner: props.planner, viewDraft, savePatch, loadSnapshot: async () => ok(snapshot),
    }
    const view = render(h(PatchbayRack, { isAdmin: false, canWrite: true, transport, initialSnapshot: snapshot }))
    await begin(view)
    expect(view.getByText(proposal.note!)).toBeTruthy()
    await requestRevision(view, '완료할 때도 알려줘')
    expect(view.queryByRole('button', { name: '초안에 반영' })).toBeNull()
    await requestRevision(view, '같은 사람에게')
    expect(props.planner.ask).toHaveBeenLastCalledWith(signed.accountId, {
      runtimeId: runtime.id, patchId: saved.id, plan: '같은 사람에게',
      draftToml: renderPatchToml(saved), expectedRevision: saved.revision,
      followUp: { history: [
        { request: '제출할 때 리뷰 담당자에게 전달', answer: proposal.explanation + '\n\n' + proposal.note },
        { request: '완료할 때도 알려줘', answer: question },
      ], proposalToml: proposal.toml },
    }, expect.anything())
    expect(view.queryByTestId('patchbay-unsaved-tag')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: /이번 수정 보기/ }))
    const step = within(view.getByRole('region', { name: '직전 제안과 비교' }))
    expect(step.getByText(nextCable.fromJack, { exact: false })).toBeTruthy()
    expect(step.queryByText(cable.fromJack, { exact: false })).toBeNull()
    expect(view.queryByRole('button', { name: '초안에 반영' })).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '전체 변경 검토' }))
    expect(props.planner.ask).toHaveBeenCalledTimes(3)
    fireEvent.click(await view.findByRole('button', { name: '초안에 반영' }))
    expect(view.getByTestId('patchbay-unsaved-tag')).toBeTruthy()
    expect(savePatch).not.toHaveBeenCalled()
    fireEvent.click(view.getByTestId('patchbay-save-btn'))
    await waitFor(() => expect(savePatch).toHaveBeenCalledWith(saved.id, updated.toml, false, saved.revision))
  })

  it('starts from the editor after a full reversal, including across a later clarification', async () => {
    const reset = readPlanAnswer({ kind: 'restored', message: '원래대로 되돌렸습니다.' })
    const replies: PlanAnswer[] = [proposal, reset, { kind: 'reply', message: '어느 그룹인가요?' }]
    const props = inputs(async () => ok(replies.shift() ?? proposal))
    const view = render(h(PatchPlanAction, props))
    await begin(view)
    await requestRevision(view, '모두 취소해 줘')
    expect(view.queryByRole('button', { name: '초안에 반영' })).toBeNull()
    expect(props.apply).not.toHaveBeenCalled()
    fireEvent.click(view.getByRole('button', { name: '직전 제안 보기' }))
    expect(view.getByRole('button', { name: '초안에 반영' })).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: '최신으로 돌아가기' }))
    await requestRevision(view, '다른 그룹에 보내 줘')
    await requestRevision(view, '리뷰 그룹')
    for (const [, request] of vi.mocked(props.planner.ask).mock.calls.slice(2)) {
      expect(request.followUp?.proposalToml).toBeNull()
      expect(request.followUp?.history[1]?.request).toBe('모두 취소해 줘')
      expect(request.draftToml).toBe(renderPatchToml(editor))
    }
    expect(props.planner.ask).toHaveBeenCalledTimes(4)
    expect(props.apply).not.toHaveBeenCalled()
  })

  it('refuses a reset without a pending suggestion and keeps the request', async () => {
    const props = inputs(async () => ok({ kind: 'restored', message: '취소' }))
    const view = render(h(PatchPlanAction, props))
    await begin(view)
    expect(view.getByRole('alert')).toBeTruthy()
    expect(view.getByLabelText('작업 계획서')).toHaveProperty('value', requestLine.text)
    expect(props.apply).not.toHaveBeenCalled()
    expect(() => readPlanAnswer({ kind: 'restored', message: '취소', toml: proposal.toml })).toThrow()
  })

  it('restarts from an earlier suggestion without another call or a hidden later question', async () => {
    const props = inputs(async (_, request) => request.followUp
      ? ok({ kind: 'reply', message: '나중 질문' }) : ok(proposal))
    const view = render(h(PatchPlanAction, props))
    await begin(view)
    fireEvent.change(view.getByLabelText('답변 또는 수정 요청'), { target: { value: '추가 요청' } })
    await act(async () => { fireEvent.click(view.getByRole('button', { name: '이어서 요청' })) })
    fireEvent.click(view.getByRole('button', { name: /대화 기록/ }))
    expect(view.getByText(saved.revision!)).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: '이 제안 보기' }))
    expect(view.queryByText('나중 질문')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '최신으로 돌아가기' }))
    expect(view.getByText('나중 질문')).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: '직전 제안 보기' }))
    expect(props.planner.ask).toHaveBeenCalledTimes(2)
    expect(view.getByText(proposal.note!)).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: '초안에 반영' }))
    expect(props.apply).toHaveBeenCalledWith(expect.objectContaining({ cables: [cable] }))
  })

  it('shows a displaced provisional connection and can recover the latest one after a failed branch', async () => {
    const replacement = { ...cable, fromJack: outJack('domain:tasks', 'task_done') }
    const revised = { ...candidate, cables: [replacement] }
    const toml = renderPatchToml(revised)
    const response = readPlanAnswer({
      kind: 'proposed', toml, added: [replacement.id], removed: [],
      examples: [{ from: replacement.fromJack, context: 'task' }],
      evidence: { lines: [requestLine, { id: '2.1', text: '완료만' }], links: [{ id: replacement.id, sources: ['2.1'] }] },
      since_previous: { added: [replacement.id], removed: [cable.id] },
      explanation: '완료 때만 전달합니다.', note: null, activation_blocked: null,
    })
    const props = inputs(async (_, request) => {
      if (!request.followUp) return ok(proposal)
      if (request.plan === '완료만') return ok(response)
      return err({ kind: 'network' as const, status: null, code: null, message: '응답 유실', retryable: true })
    })
    const view = render(h(PatchPlanAction, { ...props, view: async (_: string, value: string) =>
      ok({ kind: 'viewed' as const, patch: value === toml ? revised : candidate }) }))
    await begin(view)
    await requestRevision(view, '완료만')
    const step = within(view.getByRole('region', { name: '직전 제안과 비교' }))
    expect(step.getByText(cable.fromJack, { exact: false }).closest('li')?.dataset.change).toBe('remove')
    expect(step.getByText(replacement.fromJack, { exact: false }).closest('li')?.dataset.change).toBe('add')
    expect(view.queryByRole('button', { name: '초안에 반영' })).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '직전 제안 보기' }))
    expect(view.queryByText(replacement.fromJack, { exact: false })).toBeNull()
    await requestRevision(view, '다른 담당자로')
    expect(props.planner.ask).toHaveBeenLastCalledWith(signed.accountId, expect.objectContaining({
      plan: '다른 담당자로', followUp: {
        history: [{ request: '제출할 때 리뷰 담당자에게 전달', answer: proposal.explanation + '\n\n' + proposal.note }],
        proposalToml: proposal.toml,
      },
    }), expect.anything())
    fireEvent.click(view.getByRole('button', { name: '최신으로 돌아가기' }))
    const correction = view.getByLabelText('답변 또는 수정 요청')
    expect(correction).toHaveProperty('value', '다른 담당자로')
    expect(view.getByRole('button', { name: '초안에 반영' })).toHaveProperty('disabled', true)
    fireEvent.change(correction, { target: { value: '' } })
    fireEvent.click(view.getByRole('button', { name: '초안에 반영' }))
    expect(props.apply).toHaveBeenCalledExactlyOnceWith(expect.objectContaining({ cables: [replacement] }))
    expect(props.planner.ask).toHaveBeenCalledTimes(3)
  })

  it('discards a later exchange only after the selected earlier proposal gets another answer', async () => {
    const props = inputs(async (_, request) => request.followUp
      ? ok({ kind: 'reply', message: '확인 ' + request.plan }) : ok(proposal))
    const view = render(h(PatchPlanAction, props))
    await begin(view)
    await requestRevision(view, '제외할 요청')
    fireEvent.click(view.getByRole('button', { name: '직전 제안 보기' }))
    await requestRevision(view, '새 질문')
    expect(view.queryByRole('button', { name: '최신으로 돌아가기' })).toBeNull()
    await requestRevision(view, '다음 질문')
    expect(props.planner.ask).toHaveBeenLastCalledWith(signed.accountId, expect.objectContaining({
      followUp: {
        history: [
          { request: '제출할 때 리뷰 담당자에게 전달', answer: proposal.explanation + '\n\n' + proposal.note },
          { request: '새 질문', answer: '확인 새 질문' },
        ],
        proposalToml: proposal.toml,
      },
    }), expect.anything())
    expect(props.apply).not.toHaveBeenCalled()
  })

  it.each([null, { added: ['unknown'], removed: [cable.id] }, { added: [], removed: [cable.id] }])(
    'holds the last checked edit when the reported difference cannot be resolved (%j)', async sincePrevious => {
      const props = inputs(async (_, request) => request.followUp ? ok({ ...proposal, sincePrevious }) : ok(proposal))
      const view = render(h(PatchPlanAction, props))
      await begin(view)
      await requestRevision(view, '확인할 변경')
      expect(view.getByRole('alert')).toBeTruthy()
      expect(view.getByLabelText('답변 또는 수정 요청')).toHaveProperty('value', '확인할 변경')
      expect(view.getByRole('button', { name: '초안에 반영' })).toHaveProperty('disabled', true)
      expect(props.apply).not.toHaveBeenCalled()
    })

  it('retains the last checked wiring and the unsent correction when a revision fails validation', async () => {
    const cannotApply = { ...proposal, added: ['not-proposed'] }
    const props = inputs(async (_, request) => ok(request.followUp ? cannotApply : proposal))
    const view = render(h(PatchPlanAction, props))
    await begin(view)
    const input = view.getByLabelText('답변 또는 수정 요청')
    const apply = view.getByRole('button', { name: '초안에 반영' })
    fireEvent.change(input, { target: { value: '전달 시점을 바꿔줘' } })
    await act(async () => { fireEvent.click(view.getByRole('button', { name: '이어서 요청' })) })
    expect(view.getByRole('alert')).toBeTruthy()
    expect(input).toHaveProperty('value', '전달 시점을 바꿔줘')
    expect(apply).toHaveProperty('disabled', true)
    expect(view.getByText(proposal.note!)).toBeTruthy()
    expect(props.apply).not.toHaveBeenCalled()
    fireEvent.change(input, { target: { value: '' } })
    fireEvent.click(apply)
    expect(props.apply).toHaveBeenCalledWith(expect.objectContaining({ cables: [cable] }))
  })

  it.each(['close', 'restart'])('carries only the writer’s words across %s and requires a new runtime choice', async mode => {
    const props = inputs()
    const view = render(h(PatchPlanAction, props))
    await begin(view)
    fireEvent.change(view.getByLabelText('답변 또는 수정 요청'), { target: { value: '두 번째 요청' } })
    await act(async () => { fireEvent.click(view.getByRole('button', { name: '이어서 요청' })) })
    if (mode === 'close') {
      fireEvent.change(view.getByLabelText('답변 또는 수정 요청'), { target: { value: '보내지 않은 글' } })
      fireEvent.click(view.getByRole('button', { name: '닫기' }))
      fireEvent.click(view.getByRole('button', { name: 'AI 계획 이어쓰기' }))
    } else {
      fireEvent.click(view.getByRole('button', { name: /대화 기록/ }))
      fireEvent.click(view.getByRole('button', { name: '내 글만 다시 편집' }))
    }
    const selector = await view.findByLabelText('내 런타임')
    expect(selector).toHaveProperty('value', '')
    const expected = '제출할 때 리뷰 담당자에게 전달\n\n두 번째 요청' + (mode === 'close' ? '\n\n보내지 않은 글' : '')
    expect(view.getByLabelText('작업 계획서')).toHaveProperty('value', expected)
    expect(view.queryByText(proposal.note!)).toBeNull()
    fireEvent.change(selector, { target: { value: runtime.id } })
    await act(async () => { fireEvent.click(view.getByRole('button', { name: '연결 제안받기' })) })
    expect(props.planner.ask).toHaveBeenLastCalledWith(signed.accountId, {
      runtimeId: runtime.id, patchId: saved.id, plan: expected,
      draftToml: renderPatchToml(saved), expectedRevision: saved.revision,
    }, expect.anything())
  })

  it('keeps history separate from apply and retains an unfinished correction across a round trip', async () => {
    const props = inputs()
    const view = render(h(PatchPlanAction, props))
    await begin(view)
    const type = (value: string) => fireEvent.change(view.getByLabelText('답변 또는 수정 요청'), { target: { value } })
    type('반려 조건도 확인해 줘')
    await act(async () => { fireEvent.click(view.getByRole('button', { name: '이어서 요청' })) })
    type('보내기 전')
    fireEvent.click(view.getByRole('button', { name: /대화 기록/ }))
    expect(view.queryByRole('button', { name: '초안에 반영' })).toBeNull()
    expect(view.getByRole('button', { name: '이 제안 보기' })).toHaveProperty('disabled', true)
    fireEvent.click(view.getByRole('button', { name: '검토로 돌아가기' }))
    expect(view.getByLabelText('답변 또는 수정 요청')).toHaveProperty('value', '보내기 전')
    expect(props.planner.ask).toHaveBeenCalledTimes(2)
    expect(props.apply).not.toHaveBeenCalled()
  })

  it.each(['authorization', 'revision', 'projection'] as const)(
    'discards a suggestion on a reported change of %s before the rack refreshes', async cause => {
      const failure = err({
        kind: cause === 'revision' ? 'conflict_cas' as const : 'forbidden' as const,
        status: cause === 'revision' ? 409 : 403, code: null, retryable: false, message: '권한 또는 버전 변경',
      })
      const props = inputs(async (_, request) => request.followUp && cause !== 'projection' ? failure : ok(proposal))
      const view = render(h(PatchPlanAction, props))
      await begin(view)
      if (cause === 'projection') view.rerender(h(PatchPlanAction, { ...props, view: async () => failure }))
      fireEvent.change(view.getByLabelText('답변 또는 수정 요청'), { target: { value: '반려할 때도 알려 줘' } })
      await act(async () => { fireEvent.click(view.getByRole('button', { name: '이어서 요청' })) })
      expect(view.queryByRole('button', { name: '초안에 반영' })).toBeNull()
      expect(view.queryByRole('button', { name: /대화 기록/ })).toBeNull()
      expect(view.getByLabelText('작업 계획서')).toHaveProperty('value', '제출할 때 리뷰 담당자에게 전달\n\n반려할 때도 알려 줘')
      const selector = await view.findByLabelText('내 런타임')
      expect(selector).toHaveProperty('value', '')
      if (cause === 'revision') fireEvent.change(selector, { target: { value: runtime.id } })
      expect(view.getByRole('button', { name: '연결 제안받기' })).toHaveProperty('disabled', true)
      expect(props.apply).not.toHaveBeenCalled()
    },
  )

  it('allows a different id after a create conflict without sending the old conversation', async () => {
    const props = { ...inputs(async () => err({
      kind: 'conflict_cas' as const, status: 409, code: null, message: '이미 있는 패치', retryable: false,
    })), draft: null, stored: null }
    const view = render(h(PatchPlanAction, props))
    await begin(view)
    fireEvent.change(await view.findByLabelText('내 런타임'), { target: { value: runtime.id } })
    const submit = view.getByRole('button', { name: '연결 제안받기' })
    expect(submit).toHaveProperty('disabled', true)
    fireEvent.change(view.getByLabelText('새 패치 ID'), { target: { value: 'fresh' } })
    await act(async () => { fireEvent.click(submit) })
    expect(props.planner.ask).toHaveBeenLastCalledWith(signed.accountId, {
      patchId: 'fresh', expectedRevision: null, runtimeId: runtime.id,
      plan: '제출할 때 리뷰 담당자에게 전달', draftToml: renderPatchToml(createEmptyPatch('fresh')),
    }, expect.anything())
  })

  it('withholds approval after another editor saves the file', async () => {
    const props = inputs()
    const view = render(h(PatchPlanAction, props))
    await begin(view)
    await view.findByRole('button', { name: '초안에 반영' })
    view.rerender(h(PatchPlanAction, { ...props, stored: { ...saved, revision: 'another' } }))
    const apply = view.getByRole('button', { name: '초안에 반영' })
    expect(apply.hasAttribute('disabled')).toBe(true)
    fireEvent.click(apply)
    expect(props.apply).not.toHaveBeenCalled()
  })

  it('does not apply or reuse a plan after the listed owner changes without a document edit', async () => {
    const props = inputs()
    const view = render(h(PatchPlanAction, props))
    await begin(view)
    await view.findByRole('button', { name: '초안에 반영' })
    const listed = { ...saved, access: { editable: true, deletable: false, owner: { id: 'other', mine: false } } }
    view.rerender(h(PatchPlanAction, { ...props, stored: listed }))
    const apply = view.getByRole('button', { name: '초안에 반영' })
    expect(apply).toHaveProperty('disabled', true)
    fireEvent.click(apply)
    expect(props.apply).not.toHaveBeenCalled()
    fireEvent.click(view.getByRole('button', { name: '닫기' }))
    fireEvent.click(view.getByTestId('pb-plan-open'))
    const selector = await view.findByLabelText('내 런타임')
    expect(view.getByLabelText('작업 계획서')).toHaveProperty('value', '')
    fireEvent.change(selector, { target: { value: runtime.id } })
    fireEvent.change(view.getByLabelText('작업 계획서'), { target: { value: '새 연결' } })
    const submit = view.getByRole('button', { name: '연결 제안받기' })
    expect(submit).toHaveProperty('disabled', true)
    fireEvent.click(submit)
    expect(props.planner.ask).toHaveBeenCalledTimes(1)
  })

  it('prevents duplicate spending and discards a delayed answer across a login change', async () => {
    let finish!: (answer: PlanAnswer) => void
    const pending = new Promise<PlanAnswer>((resolve) => { finish = resolve })
    const props = inputs(async () => ok(await pending))
    const view = render(h(PatchPlanAction, props))
    const submit = await begin(view)
    fireEvent.click(submit)
    expect(props.planner.ask).toHaveBeenCalledTimes(1)
    act(() => { bumpSessionEpoch() })
    await act(async () => { finish(proposal); await pending })
    expect(view.queryByRole('dialog')).toBeNull()
    expect(props.view).not.toHaveBeenCalled()
    expect(props.apply).not.toHaveBeenCalled()
  })

  it('leaves local authority and unrelated edits with the editor and refuses hidden changes', () => {
    const origin = { ...editor, description: 'keep', clearedOutsideText: true }
    const answer = reviewedConnections(origin, { ...candidate, operatorAuthority: true }, proposal)
    expect(answer.ok && answer.value.patch).toMatchObject({
      description: 'keep', clearedOutsideText: true, operatorAuthority: false, cables: [cable],
    })
    expect(answer.ok && answer.value.patch.editBase).toBe(origin.editBase)
    expect(reviewedConnections(origin, { ...candidate, enabled: true }, proposal).ok).toBe(false)
    expect(reviewedConnections({ ...saved, enabled: true }, { ...candidate, enabled: true },
      { ...proposal, activationBlocked: 'conflict' }).ok).toBe(false)
    expect(reviewedConnections(origin, candidate, { ...proposal, added: ['elsewhere'] }).ok).toBe(false)
    const extra = { ...cable, id: 'different', gate: 'approval_clear' }
    expect(reviewedConnections(candidate,
      { ...candidate, cables: [{ ...cable, wake: 'CARRY' }, extra] }, { ...proposal, added: [extra.id] }).ok).toBe(false)
    const remove = reviewedConnections(candidate, editor, { ...proposal, added: [], removed: [cable.id] })
    expect(remove.ok && remove.value.removed).toEqual([cable])
  })

  it('reads the selected goal without copying its review or evidence', () => {
    const goal = { id: 'goal-7', title: '검토', procedure: '제출 때 전달', measureText: '검토 완료', lastReviewNote: '비공개' }
    expect(goalPlan(goal)).toBe('검토 (goal-7)\n\n검토 완료\n\n제출 때 전달')
  })

  it('rejects ambiguous runtime identities, partial data and contradictory changes', () => {
    const row = { runtime_id: 'me', model: 'model', availability: 'available' }
    expect(() => readPlanRuntimes({ runtimes: [row, row] })).toThrow()
    expect(() => readPlanRuntimes({ runtimes: [{ ...row, availability: 'maybe' }] })).toThrow()
    const wire = { ...proposal, activation_blocked: null, since_previous: null }
    expect(() => readPlanAnswer({ ...wire, removed: [cable.id] })).toThrow()
    expect(() => readPlanAnswer({ ...wire, since_previous: { added: [], removed: [cable.id, cable.id] } })).toThrow()
    expect(() => readPlanAnswer({ ...wire, since_previous: { added: [], removed: [] } })).toThrow()
    expect(() => readPlanAnswer({ ...proposal })).toThrow()
    expect(readPlanAnswer({ kind: 'reply', message: '확인' })).toEqual({ kind: 'reply', message: '확인' })
  })

  it('keeps PatchbayWebhooksDrawer open when Escape dismisses PlanSheet above it and ignores IME Escape', async () => {
    const onDrawerClose = vi.fn()
    const props = inputs()
    const view = render(h('div', null,
      h(PatchbayWebhooksDrawer, {
        open: true,
        declarations: [],
        loading: false,
        error: null,
        selectedInstallationId: null,
        onSelectInstallation: vi.fn(),
        onClose: onDrawerClose,
        onRefreshAll: vi.fn(),
      }),
      h(PatchPlanAction, props),
    ))

    await act(async () => { fireEvent.click(view.getByTestId('pb-plan-open')) })
    const dialog = view.getByRole('dialog', { name: 'AI로 연결' })
    expect(dialog.tagName).toBe('DIALOG')
    expect(dialog.hasAttribute('open')).toBe(true)
    expect(dialog.getAttribute('aria-modal')).toBe('true')

    // Korean IME Escape (isComposing and legacy keyCode 229) must close neither PlanSheet nor the drawer.
    const imeEsc = createEvent.keyDown(dialog, { key: 'Escape', isComposing: true })
    await act(async () => { fireEvent(dialog, imeEsc) })
    const legacyImeEsc = createEvent.keyDown(dialog, { key: 'Escape', keyCode: 229 })
    await act(async () => { fireEvent(dialog, legacyImeEsc) })
    expect(view.queryByRole('dialog', { name: 'AI로 연결' })).not.toBeNull()
    expect(onDrawerClose).not.toHaveBeenCalled()

    // Normal Escape closes only PlanSheet and stops propagation so PatchbayWebhooksDrawer stays open.
    await act(async () => { fireEvent.keyDown(dialog, { key: 'Escape' }) })
    expect(view.queryByRole('dialog', { name: 'AI로 연결' })).toBeNull()
    expect(onDrawerClose).not.toHaveBeenCalled()

    // Next Escape with no foreground modal dialog closes PatchbayWebhooksDrawer.
    await act(async () => { fireEvent.keyDown(document.body, { key: 'Escape' }) })
    expect(onDrawerClose).toHaveBeenCalledTimes(1)
  })
})
