// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests, resourceCache, sessionEpoch } from '../../core'
import { html } from '../../lib/html'
import { effectiveHitlSourceStatus, inboxPendingCount, pendingAddonAsks, resetShellStateForTests } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { RoutedScreen } from '../../test-support/routed-screen'
import { isLaneAddonsRelayUrl, laneAddonsRelayData } from '../../test-support/lane-addons-graphql'
import { AddonsTab } from './addons-tab'
import { StudyHost } from '../../shell/study-host'
import { currentQuestion, sendRound, studyWindow } from './study-session'
import { addonAsks, readLaneAddonAsks } from './addon-asks-read'
import { AddonAskCard } from './addon-asks'
import { DecisionPreview } from './addon-workshop'
import { workshopOffer, workshopRuns } from './addon-workshop-model'
import { instance, progress, run, schema } from './addon-workshop.test-fixture'

/** One question as `Keeper_ask_operator_projection.ask_question_json` writes it. */
const question = (id: string, fields: Record<string, unknown> = {}) => ({
  question_id: id, header: `Header ${id}`, prompt: `Prompt ${id}`, mode: 'single', free_text: { allowed: true }, choices: [], ...fields,
})
const choice = (id: string, description: string | null = null) => ({ choice_id: id, label: `Label ${id}`, description })
const ask = (declarationId: string, title: string, questions: readonly unknown[], context: string | null = null) => ({
  declaration_id: declarationId, title, ask_id: 'round-1', asked_at: 1_700_000_000, context, questions, resolution: { state: 'open' },
})

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } })

let asks: readonly unknown[]
let answered: unknown[]
/** What the server does with an answer. */
let record: () => Promise<Response>
const originalFetch = globalThis.fetch

beforeEach(() => {
  bumpSessionEpoch()
  asks = []
  answered = []
  record = async () => {
    asks = asks.slice(1)
    const reply = answered.at(-1) as { declaration_id: string; ask_id: string; answers: readonly unknown[] }
    return json({ recorded: true, declaration_id: reply.declaration_id, ask_id: reply.ask_id, answer_count: reply.answers.length })
  }
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (url === '/api/v1/lane-addons/ask-answer') {
      answered.push(JSON.parse(String(init?.body)))
      return record()
    }
    if (url === '/api/v1/lane-addons/asks') return json({ asks })
    if (isLaneAddonsRelayUrl(url)) return json(laneAddonsRelayData({ configuration: null, instances: [], rows: [], coverage: [] }))
    if (url === '/api/v1/lane-addons/subscriptions') return json({ revision: 'e'.repeat(64), subscriptions: [] })
    if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) return json({ ok: false, error: 'not attached' }, 503)
    return json({})
  }) as typeof fetch
})

afterEach(() => {
  cleanup()
  resourceCache.clearAll()
  resetShellStateForTests()
  resetAuthStateForTests()
  globalThis.fetch = originalFetch
})

function openTab(role: 'admin' | 'worker' = 'admin', installationId?: string) {
  authSession.value = makeSignedInSession({ role })
  return render(html`<${RoutedScreen} screen=${AddonsTab} entityId=${installationId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
}

it('answers by choice, in words and by an explicit skip, and sends nothing while a question has no answer', async () => {
  asks = [ask('table', 'The gate', [
    question('act', { prompt: 'What do you do?', free_text: { allowed: true, hint: 'one sentence' } }),
    question('ability', { choices: [choice('str'), choice('dex')] }),
    question('tools', { mode: 'multi', choices: [choice('rope', 'Holds **two** people'), choice('lamp')] }),
    question('note'),
  ], 'The gate is *shut*.')]
  const view = openTab()
  const card = await view.findByTestId('lane-addon-ask')
  const inCard = within(card)
  const send = inCard.getByRole<HTMLButtonElement>('button', { name: '질문 응답 제출' })

  // The reason the Add-on asks, the questions and what each choice means are all on the card.
  expect(card.textContent).toContain('The gate is shut.')
  expect(card.textContent).toContain('What do you do?')
  expect(card.textContent).toContain('Holds two people')
  expect(card.textContent).toContain('답하지 않은 질문이 4개 있습니다.')
  expect(send.disabled).toBe(true)

  // Each question names its own controls: the fields and the skips of a card read alike.
  const first = within(inCard.getByRole('group', { name: 'What do you do?' }))
  const words = first.getByLabelText('직접 입력 (one sentence)')
  expect(document.getElementById(words.getAttribute('aria-describedby')!)?.textContent?.trim()).toBe('What do you do?')
  expect(first.queryByText('단일 선택')).toBeNull()
  fireEvent.input(words, { target: { value: ' Climb over ' } })
  fireEvent.click(inCard.getByRole('button', { name: 'Label str' }))
  fireEvent.click(inCard.getByRole('button', { name: 'Label dex' }))
  fireEvent.click(inCard.getByRole('button', { name: 'Label rope' }))
  fireEvent.click(inCard.getByRole('button', { name: 'Label lamp' }))
  expect(card.textContent).toContain('답하지 않은 질문이 1개 있습니다.')
  expect(send.disabled).toBe(true)

  fireEvent.click(within(inCard.getByRole('group', { name: 'Prompt note' })).getByRole('button', { name: '이 질문 건너뛰기' }))
  expect(send.disabled).toBe(false)
  await act(async () => { fireEvent.click(send) })
  expect(answered).toEqual([{
    declaration_id: 'table', ask_id: 'round-1',
    answers: [
      { question_id: 'act', response: { kind: 'wrote', text: 'Climb over' } },
      { question_id: 'ability', response: { kind: 'chose', choice_ids: ['dex'] } },
      { question_id: 'tools', response: { kind: 'chose', choice_ids: ['rope', 'lamp'] } },
      { question_id: 'note', response: { kind: 'skipped' } },
    ],
  }])
  await waitFor(() => expect(view.queryByTestId('lane-addon-ask')).toBeNull())
})

it.each([
  { last: 'words', steps: ['choose', 'write'], response: { kind: 'wrote', text: 'Both hands' }, shown: ['false', 'Both hands'] },
  { last: 'choice', steps: ['write', 'choose'], response: { kind: 'chose', choice_ids: ['str'] }, shown: ['true', ''] },
])('answers with the $last when that came last: an Add-on acts on one of the two', async ({ steps, response, shown }) => {
  asks = [ask('table', 'The gate', [question('ability', { choices: [choice('str')] })])]
  const view = openTab()
  const inCard = within(await view.findByTestId('lane-addon-ask'))
  const strength = inCard.getByRole('button', { name: 'Label str' })
  const words = inCard.getByRole<HTMLTextAreaElement>('textbox', { name: /직접 입력/ })
  for (const step of steps) {
    if (step === 'choose') fireEvent.click(strength)
    else fireEvent.input(words, { target: { value: 'Both hands' } })
  }
  expect([strength.getAttribute('aria-pressed'), words.value]).toEqual(shown)
  await act(async () => { fireEvent.click(inCard.getByRole('button', { name: '질문 응답 제출' })) })
  expect(answered).toMatchObject([{ answers: [{ question_id: 'ability', response }] }])
})

it('says before the answer whether it goes to the Keeper too, and afterwards when it did not get there', async () => {
  const forKeeper = (name: string, called: boolean) => ({
    ...ask(`table-${name}`, 'The gate', [question('ability', { choices: [choice('str')] })]), keeper: { name, called },
  })
  asks = [forKeeper('alpha', true), forKeeper('beta', false)]
  record = async () => {
    asks = asks.slice(1)
    return json({ recorded: true, declaration_id: 'table-alpha', ask_id: 'round-1', answer_count: 1, told: { keeper: 'alpha', delivered: false, detail: 'its queue is closed' } })
  }
  const view = openTab()
  const cards = await view.findAllByTestId('lane-addon-ask')
  const goesTo = cards.map((card) => within(card).getByTestId('lane-addon-ask-keeper').textContent)
  expect(goesTo[0]).toContain('alpha 에게도')
  expect(goesTo[1]).toContain('Add-on 에만')

  fireEvent.click(within(cards[0]!).getByRole('button', { name: 'Label str' }))
  await act(async () => { fireEvent.click(within(cards[0]!).getByRole('button', { name: '질문 응답 제출' })) })
  const alert = await view.findByText(/its queue is closed/)
  expect(alert.textContent).toContain('alpha')
  await waitFor(() => expect(view.getAllByTestId('lane-addon-ask')).toHaveLength(1))
})

it('takes the answer to a question whose installation is gone, at the address of that installation', async () => {
  const waiting = (id: string) => ask(id, 'The gate', [question('ability', { choices: [choice('str')] })])
  asks = [waiting('gone'), waiting('table')]
  const view = openTab('admin', 'gone')
  const inCard = within(await view.findByTestId('lane-addon-ask'))
  // A phone shows one of the two panes: the one with the question.
  expect(view.container.querySelector('.md-split')?.getAttribute('data-pane')).toBe('detail')
  fireEvent.click(inCard.getByRole('button', { name: 'Label str' }))
  await act(async () => { fireEvent.click(inCard.getByRole('button', { name: '질문 응답 제출' })) })
  expect(answered).toMatchObject([{ declaration_id: 'gone' }])
  await waitFor(() => expect(view.queryByTestId('lane-addon-ask')).toBeNull())
})

it('keeps the answers of two installations that ask under one id apart', async () => {
  asks = [ask('table-a', 'A', [question('act')]), ask('table-b', 'B', [question('act')])]
  const view = openTab()
  const [a, b] = await waitFor(() => {
    const cards = view.getAllByTestId('lane-addon-ask')
    expect(cards).toHaveLength(2)
    return cards
  })
  const field = (card: HTMLElement) => within(card).getByRole<HTMLTextAreaElement>('textbox')
  fireEvent.input(field(a!), { target: { value: 'Run' } })
  expect(field(a!).value).toBe('Run')
  expect(field(b!).value).toBe('')
})

it('takes nothing while an answer is on its way, and keeps it when the server refuses it', async () => {
  asks = [ask('table', 'The gate', [question('ability', { choices: [choice('str')] }), question('act')])]
  let refuse: () => void = () => {}
  record = () => new Promise((resolve) => { refuse = () => resolve(json({ error: 'the store is busy' }, 500)) })
  const view = openTab()
  const inCard = within(await view.findByTestId('lane-addon-ask'))
  const controls = () => [...inCard.getAllByRole<HTMLButtonElement>('button'), ...inCard.getAllByRole<HTMLTextAreaElement>('textbox')]
  const pressed = () => inCard.getByRole('button', { name: 'Label str' }).getAttribute('aria-pressed')
  const words = () => within(inCard.getByRole('group', { name: 'Prompt act' })).getByRole<HTMLTextAreaElement>('textbox')
  fireEvent.click(inCard.getByRole('button', { name: 'Label str' }))
  fireEvent.input(words(), { target: { value: 'Run' } })
  fireEvent.click(inCard.getByRole('button', { name: '질문 응답 제출' }))
  expect(controls().every((control) => control.disabled)).toBe(true)

  await act(async () => { refuse() })
  await view.findByText(/Add-on 질문 응답 실패/)
  expect(controls().some((control) => control.disabled)).toBe(false)
  expect([pressed(), words().value, answered.length]).toEqual(['true', 'Run', 1])
})

it('keeps the last queue count through a retryable failure and retires it when access is refused', async () => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  asks = [ask('table', 'The gate', [question('act')])]
  await readLaneAddonAsks('mount')
  const first = pendingAddonAsks.value[0]!
  expect(currentQuestion(first)).toBeDefined()
  const failing = (status: number) =>
    readLaneAddonAsks('manual', { fetchImpl: async () => json({ message: 'unavailable' }, status) })
  await failing(503)
  expect(effectiveHitlSourceStatus.value.addon_asks.kind).toBe('failed')
  expect(inboxPendingCount.value).toBe(1)
  expect(currentQuestion(first)).toBeUndefined()
  await readLaneAddonAsks('manual')
  expect(effectiveHitlSourceStatus.value.addon_asks.kind).toBe('ok')
  expect(currentQuestion(first)).toBeDefined()
  await failing(403)
  expect(inboxPendingCount.value).toBe(0)
  expect(pendingAddonAsks.value).toEqual([])
})

it('reads a question once across the rack and shell and drops it from the queue after recording', async () => {
  asks = [ask('table', 'The gate', [question('act')])]
  const reads = () => vi.mocked(globalThis.fetch).mock.calls.filter(([input]) => String(input) === '/api/v1/lane-addons/asks')
  const view = openTab()
  const host = render(html`<${StudyHost} />`)
  const card = within(await view.findByTestId('lane-addon-ask'))
  expect(await within(host.container).findByRole('button', { name: '답하기' })).toBeTruthy()
  expect(reads()).toHaveLength(1)
  expect(inboxPendingCount.value).toBe(1)
  expect(pendingAddonAsks.value[0]?.declaration_id).toBe('table')
  fireEvent.input(card.getByRole('textbox'), { target: { value: 'Leave' } })
  fireEvent.click(card.getByRole('button', { name: '질문 응답 제출' }))
  await waitFor(() => expect(inboxPendingCount.value).toBe(0))
  expect(reads()).toHaveLength(2)
  expect(pendingAddonAsks.value).toHaveLength(0)
  expect(view.queryByTestId('lane-addon-ask')).toBeNull()
  expect(within(host.container).queryByRole('button')).toBeNull()
})

it('shares a draft and one submission with the dialog even when the account changes mid-request', async () => {
  asks = [ask('table', '한 설치', [question('act')])]
  let finish!: (response: Response) => void
  record = () => new Promise((resolve) => { finish = resolve })
  const view = openTab()
  const card = within(await view.findByTestId('lane-addon-ask'))
  fireEvent.input(card.getByRole('textbox'), { target: { value: '남은 작업' } })
  const host = render(html`<${StudyHost} />`)
  fireEvent.click(await host.findByRole('button', { name: '이어 답하기' }))
  const dialog = within(await host.findByRole('dialog'))
  expect(dialog.getByRole<HTMLTextAreaElement>('textbox').value).toBe('남은 작업')
  const send = (scope: typeof card) => scope.getByRole<HTMLButtonElement>('button', { name: '질문 응답 제출' })
  fireEvent.click(send(dialog))
  expect(send(card).disabled).toBe(true)
  fireEvent.click(send(card))
  expect(answered).toHaveLength(1)
  act(() => {
    authSession.value = makeSignedInSession({ accountId: 'another-admin' })
    bumpSessionEpoch()
  })
  await act(async () => {
    finish(json({ recorded: true, declaration_id: 'table', ask_id: 'round-1', answer_count: 1 }))
  })
  expect(studyWindow.peek()).toBeNull()
  await waitFor(() => expect(within(view.getByTestId('lane-addon-ask')).getByRole<HTMLTextAreaElement>('textbox').value).toBe(''))
  expect(answered).toHaveLength(1)
})

const guide = { ...ask('guide', '검토할 글', [question('act')]), addon_id: instance.addon_id }

function workshopPreview(sequence = progress.controls.sequence) {
  const waiting = { ...run, fields: { ...run.fields, publication: null,
    workshop: { ...progress, kind: 'waiting', ask_id: 'round-1', delivery: { ...progress.delivery, upload: 'pending' },
      controls: { ...progress.controls, sequence }, journal: { ...progress.journal, sequence } } } }
  const [decision] = workshopRuns(instance.instance_id, [waiting])
  if (!decision) throw new Error('Expected a workshop run')
  const target = {
    epoch: sessionEpoch.peek(), enabled: true, offer: workshopOffer(schema), refresh: vi.fn(),
    instance: { ...instance, configuration: { id: 'guide', revision: 'rev' } },
  }
  return html`<${DecisionPreview} target=${target} run=${decision} />`
}

function openRevision() {
  const panel = workshopPreview()
  const preview = render(panel)
  fireEvent.click(preview.getByRole('button', { name: '수정 요청' }))
  const revision = within(preview.getByRole('region', { name: '수정 요청' }))
  fireEvent.input(revision.getByRole('textbox'), { target: { value: '그림을 크게' } })
  const revise = revision.getByRole<HTMLButtonElement>('button', { name: /비용·제출 동의하고 수정 요청/ })
  return { preview, revise, panel }
}

async function prepareWorkshopDecision() {
  asks = [{ ...guide, answer_instance_id: instance.instance_id }, ask('other', '다른 글', [question('act')])]
  const view = openTab()
  const [first, other] = await view.findAllByTestId('lane-addon-ask')
  if (!first || !other) throw new Error('Expected both installations')
  const card = within(first)
  fireEvent.input(card.getByRole('textbox'), { target: { value: '검토한 초안' } })
  const observed = addonAsks.peek()
  if (observed.kind !== 'value') throw new Error('Expected open questions')
  const pending = observed.data.asks.find(row => row.declaration_id === 'guide' && row.ask_id === 'round-1')
  if (!pending) throw new Error('Missing the publication decision')
  return { card, other, view, ...openRevision(), pending }
}

it('does not revise a workshop while an answer for the same decision is in flight', async () => {
  const { card, revise } = await prepareWorkshopDecision()
  let refuse!: () => void
  record = () => new Promise(resolve => { refuse = () => resolve(json({ error: 'store busy' }, 503)) })
  const revisions = () => vi.mocked(globalThis.fetch).mock.calls.filter(([url, init]) =>
    String(url) === '/api/v1/lane-addons/actions' && init?.method === 'POST')
  fireEvent.click(card.getByRole('button', { name: '질문 응답 제출' }))
  expect(answered).toHaveLength(1)
  expect(revise.disabled).toBe(true)
  fireEvent.click(revise)
  expect(revisions()).toHaveLength(0)
  await act(async () => { refuse() })
  await waitFor(() => expect(revise.disabled).toBe(false))
  await act(async () => { fireEvent.click(revise) })
  expect(revisions()).toHaveLength(1)
  expect(answered).toHaveLength(1)
})

it.each(['queued', 'running', 'outcome_unknown', 'confirmed', 'failed_before_effect'])(
  'shares a pending revision with the dialog for just that installation (%s)', async state => {
    const { card, other, preview, revise, pending } = await prepareWorkshopDecision()
    const fetch = globalThis.fetch
    let finish!: () => void
    globalThis.fetch = async (input, init) => {
      if (String(input) !== '/api/v1/lane-addons/actions' || init?.method !== 'POST') return fetch(input, init)
      const request = JSON.parse(String(init.body))
      return new Promise<Response>(resolve => {
        finish = () => resolve(json({ ...request, incarnation: instance.incarnation, state, result: { run: run.subject_id } }))
      })
    }
    fireEvent.click(revise)
    const action = { name: '질문 응답 제출' }
    expect(card.queryByRole('button', action)).toBeNull()
    expect(within(other).getByRole('button', action)).toBeDefined()
    preview.unmount()
    const host = render(html`<${StudyHost} />`)
    fireEvent.click(await host.findByRole('button', { name: '이어 답하기' }))
    const dialog = within(await host.findByRole('dialog'))
    expect(dialog.queryByRole('button', action)).toBeNull()
    const link = { name: '작업실에서 확인' }
    expect(dialog.getByRole('link', link).getAttribute('href')).toBe('#/lanes/addons/guide')
    // A click dispatched from an older render must also stop at the submission boundary.
    await sendRound(pending)
    expect(answered).toEqual([])
    await act(async () => { finish() })
    expect(dialog.getByRole<HTMLTextAreaElement>('textbox').value).toBe('검토한 초안')
    if (state === 'failed_before_effect') {
      expect(dialog.queryByRole('link', link)).toBeNull()
      fireEvent.click(await dialog.findByRole('button', action))
      await waitFor(() => expect(answered).toMatchObject([{ declaration_id: 'guide', ask_id: 'round-1' }]))
    } else {
      expect(dialog.queryByRole('button', action)).toBeNull()
      await sendRound(pending)
      const destination = dialog.getByRole('link', link)
      destination.addEventListener('click', event => event.preventDefault(), { once: true })
      fireEvent.click(destination)
      expect(studyWindow.peek()).toBeNull()
      expect(answered).toEqual([])
    }
  },
)

it.each(['outcome_unknown', 'failed_before_effect'])(
  'recovers an earlier request without locking a later decision when %s arrives late', async state => {
    const { card, preview, revise } = await prepareWorkshopDecision()
    const fetch = globalThis.fetch
    const sent: string[] = []
    let finish!: () => void
    globalThis.fetch = async (input, init) => {
      if (String(input) !== '/api/v1/lane-addons/actions' || init?.method !== 'POST') return fetch(input, init)
      const request = JSON.parse(String(init.body))
      sent.push(request.request_id)
      return new Promise<Response>(resolve => {
        finish = () => resolve(json({ ...request, incarnation: instance.incarnation, state }))
      })
    }
    const action = { name: '질문 응답 제출' }
    fireEvent.click(revise)
    expect(card.queryByRole('button', action)).toBeNull()
    preview.rerender(workshopPreview(progress.controls.sequence + 1))
    await card.findByRole('button', action)
    await act(async () => { finish() })
    const editor = within(preview.container)
    if (state === 'failed_before_effect') {
      fireEvent.click(await editor.findByRole('button', { name: '작성한 요청 다시 열기' }))
      expect(editor.getByRole<HTMLTextAreaElement>('textbox').value).toBe('그림을 크게')
    } else {
      expect(await editor.findByRole('button', { name: '결과만 다시 조회' })).toBeDefined()
      expect(editor.queryByRole('button', { name: '수정 요청' })).toBeNull()
    }
    expect(sent).toHaveLength(1)
    fireEvent.click(card.getByRole('button', action))
    await waitFor(() => expect(answered).toMatchObject([{ declaration_id: 'guide', ask_id: 'round-1' }]))
    expect(sent).toHaveLength(1)
  },
)

it.each(['queued', 'confirmed'])('waits for the replacement to publish before unlocking a %s decision', async state => {
  const { card, other, preview, revise, pending, panel, view } = await prepareWorkshopDecision()
  const fetch = globalThis.fetch
  globalThis.fetch = async (input, init) => {
    if (String(input) !== '/api/v1/lane-addons/actions' || init?.method !== 'POST') return fetch(input, init)
    const request = JSON.parse(String(init.body))
    return json({ ...request, incarnation: instance.incarnation, state, result: { run: run.subject_id } })
  }
  await act(async () => { fireEvent.click(revise) })
  preview.unmount()
  const embedded = render(html`<${AddonAskCard} ask=${pending} canAnswer=${true} preview=${panel} />`)
  const embeddedCard = within(embedded.container)
  expect(embeddedCard.getByText(/작업실에 보낸 요청이 있어/)).toBeTruthy()
  expect(embeddedCard.queryByRole('link', { name: '작업실에서 확인' })).toBeNull()
  embedded.unmount()

  // No workshop is mounted. Keep the dialog open through a failed read and a restart.
  const host = render(html`<${StudyHost} />`)
  fireEvent.click(await host.findByRole('button', { name: '이어 답하기' }))
  const dialog = within(await host.findByRole('dialog'))
  const action = { name: '질문 응답 제출' }
  const refresh = async (answerWorker: string | undefined) => {
    asks = [{ ...guide, answer_instance_id: answerWorker }, asks[1]]
    await act(async () => { await readLaneAddonAsks('manual') })
  }
  await refresh(instance.instance_id)
  expect(within(other).getByRole('button', action)).toBeDefined()
  expect(card.queryByRole('button', action)).toBeNull()
  await act(async () => {
    await readLaneAddonAsks('manual', { fetchImpl: async () => json({ message: 'offline' }, 503) })
  })
  await refresh(undefined)
  expect(dialog.queryByRole('button', action)).toBeNull()
  await sendRound(pending)
  expect(answered).toEqual([])
  await refresh('replacement')
  const [restored] = within(view.container).getAllByTestId('lane-addon-ask')
  if (!restored) throw new Error('Expected the installation card after the restart')
  for (const scope of [within(restored), dialog]) {
    expect(scope.getByRole<HTMLTextAreaElement>('textbox').value).toBe('검토한 초안')
    expect(scope.getByRole<HTMLButtonElement>('button', action).disabled).toBe(false)
  }
  await act(async () => { fireEvent.click(dialog.getByRole('button', action)) })
  expect(answered).toMatchObject([{ declaration_id: 'guide', ask_id: 'round-1' }])
})

it('locks a revision from its run when the ask list is unavailable and ignores an older read', async () => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  const { preview, revise } = openRevision()
  let finish!: () => void
  const earlier = readLaneAddonAsks('manual', { fetchImpl: () => new Promise<Response>(resolve => {
    finish = () => resolve(json({ asks: [{ ...guide, answer_instance_id: 'earlier' }] }))
  }) })
  await waitFor(() => expect(finish).toBeDefined())
  await act(async () => { fireEvent.click(revise) })
  preview.unmount()
  finish()
  await earlier
  const host = render(html`<${StudyHost} />`)
  fireEvent.click(await host.findByRole('button', { name: '답하기' }))
  const dialog = within(await host.findByRole('dialog'))
  expect(dialog.getByRole('link', { name: '작업실에서 확인' })).toBeTruthy()
  asks = [{ ...guide, answer_instance_id: instance.instance_id }]
  await act(async () => { await readLaneAddonAsks('manual') })
  expect(dialog.queryByRole('button', { name: '질문 응답 제출' })).toBeNull()
  expect(dialog.getByRole<HTMLTextAreaElement>('textbox').disabled).toBe(true)
})

it('forgets what one session put down when another takes over', async () => {
  asks = [ask('table', 'The gate', [question('act')])]
  const view = openTab()
  const words = async () => within(await view.findByTestId('lane-addon-ask')).getByRole<HTMLTextAreaElement>('textbox')
  fireEvent.input(await words(), { target: { value: 'Run' } })
  expect((await words()).value).toBe('Run')
  await act(async () => {
    authSession.value = makeSignedInSession({ accountId: 'acct-admin-2' })
    bumpSessionEpoch()
  })
  await waitFor(async () => expect((await words()).value).toBe(''))
})

it('lets a member read a shared question in the rack without sending or opening a draft', async () => {
  asks = [ask('table', 'The gate', [question('ability', { choices: [choice('str')] })])]
  const view = openTab('worker')
  const card = within(await view.findByTestId('lane-addon-ask'))
  expect(card.getByRole('group', { name: 'Prompt ability' })).toBeTruthy()
  const button = card.getByRole<HTMLButtonElement>('button', { name: 'Label str' })
  expect(button.disabled).toBe(true)
  fireEvent.click(button)
  expect(card.queryByRole('button', { name: '질문 응답 제출' })).toBeNull()
  expect(studyWindow.value).toBeNull()
  expect(answered).toEqual([])
})

it.each([
  ['no question id', { question_id: undefined }, 'question_id'],
  ['an answer mode this build does not know', { mode: 'ranked' }, 'ranked'],
  ['a choice with no id', { choices: [{ label: 'Go', description: null }] }, 'choice_id'],
])('reports a question that came with %s', async (_case, fields, named) => {
  asks = [ask('table', 'The gate', [question('act', fields)])]
  const view = openTab()
  const alert = await view.findByText(/Add-on 질문 조회 실패/)
  expect(alert.textContent).toContain(named)
  expect(view.queryByTestId('lane-addon-ask')).toBeNull()
})
