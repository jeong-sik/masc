// @vitest-environment jsdom

import { act, fireEvent, render, waitFor, within } from '@testing-library/react'
import { expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch } from '../../core'
import { html } from '../../lib/html'
import { effectiveHitlSourceStatus, inboxPendingCount, pendingAddonAsks } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { StudyHost } from '../../shell/study-host'
import { currentQuestion, studyWindow } from './study-session'
import { address } from './study.test-fixture'
import { readLaneAddonAsks } from './addon-asks-read'
import { AddonAskCard } from './addon-asks'
import { ask, choice, json, openTab, question, setupAskServer } from './addon-asks.test-fixture'

const server = setupAskServer()

it.each(['card', 'quiz'])('preserves focus through refresh but never jumps to a stale %s', async kind => {
  const worker = address.instance_id
  const addon = kind === 'quiz' ? 'operator-quiz' : 'reading'
  const current = ask('reading', 'Reading invitation', [question('read')])
  const target = kind === 'quiz' ? { study: address } : { addon_id: addon, answer_instance_id: worker }
  server.asks = [{ ...current, declaration_id: 'elsewhere' }, { ...current, ...target }]
  server.rack = {
    configuration: { directory: 'addons', complete: true, issues: [], declarations: [{
      id: 'reading', source_path: 'reading.toml', enabled: true, instance_id: worker, title: 'Reading',
      desired_revision: 'first', applied_revision: 'first', application: { kind: 'applied', instance_id: worker },
    }] },
    instances: [{
      instance_id: worker, addon_id: addon, title: 'Reading', revision: 'first', incarnation: 'current',
      configuration: { id: 'reading', revision: 'first' }, runtime_presence: 'live', phase: { kind: 'attached' },
      stopping: false, run_id: 'desk', observation_seq: 1, rows_count: 0, action_schema: null,
      host_requests: { waiting_complete: true, waiting: [{ request_id: current.ask_id, reason: { reason: 'awaiting_operator' } }] },
    }],
  }
  const view = openTab('admin', 'reading')
  const queue = await view.findByRole('region', { name: 'Add-on 요청' })
  fireEvent.click(queue.querySelector('summary')!)
  const jump = await within(queue).findByRole('button', { name: /질문으로 이동/ })
  const panel = within(view.getByTestId('lane-addon-asks-panel'))
  const card = kind === 'quiz' ? panel.getByRole('heading', { name: /Reading invitation/ }) : panel.getByTestId('lane-addon-ask')
  const refresh = async (focused: HTMLElement) => {
    let finish!: (response: Response) => void
    const pending = new Promise<Response>(resolve => { finish = resolve })
    let read!: ReturnType<typeof readLaneAddonAsks>
    await act(async () => { read = readLaneAddonAsks('manual', { fetchImpl: () => pending }) })
    expect(jump.getAttribute('aria-disabled')).toBe('true')
    expect(document.activeElement).toBe(focused)
    if (focused === jump) fireEvent.click(jump)
    expect(document.activeElement).toBe(focused)
    await act(async () => { finish(json({ asks: server.asks })); await read })
    expect(document.activeElement).toBe(focused)
    expect(jump.getAttribute('aria-disabled')).toBe('false')
  }
  jump.focus()
  await refresh(jump)
  fireEvent.click(jump)
  expect(document.activeElement).toBe(card)
  expect(jump.getAttribute('aria-controls')).toBe(card.id)
  await refresh(card)
  expect(studyWindow.peek()).toBeNull()
  await act(async () => { await readLaneAddonAsks('manual', { fetchImpl: async () => json({}, 503) }) })
  expect(view.queryByRole('button', { name: /질문으로 이동/, hidden: true })).toBeNull()
  expect(server.answered).toHaveLength(0)
})

it('asks for planning consent only for the explicit option and preserves a written reply as text', async () => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  server.asks = [ask('studio', 'Decision', [question('visibility', { choices: ['public', 'private', 'compare'].map(id => choice(id)) })])]
  await readLaneAddonAsks('mount')
  const current = pendingAddonAsks.value[0]!
  const view = render(html`<${AddonAskCard} ask=${current} canAnswer=${true} reply="directions" />`)
  const card = within(view.getByTestId('lane-addon-ask'))
  const button = (name: string) => card.getByRole<HTMLButtonElement>('button', { name })
  fireEvent.click(button('Label compare'))
  expect(button('기획 비용에 동의하고 두 안 받기').disabled).toBe(false)
  fireEvent.click(button('Label public'))
  expect(button('공개 요청 보내기').disabled).toBe(false)
  fireEvent.click(button('이 질문 건너뛰기'))
  expect(button('선택 미루고 닫기').disabled).toBe(false)
  fireEvent.click(button('건너뛰기 선택됨'))
  const text = '공개하기 전에 다른 안도 궁금해요'
  fireEvent.input(view.getByRole('textbox'), { target: { value: text } })
  expect(button('Label public').getAttribute('aria-pressed')).toBe('false')
  expect(server.answered).toHaveLength(0)
  await act(async () => { fireEvent.click(button('의견만 저장하고 닫기')) })
  expect(server.answered).toEqual([{ declaration_id: 'studio', ask_id: 'round-1',
    answers: [{ question_id: 'visibility', response: { kind: 'wrote', text } }] }])
})

it('answers by choice, in words and by an explicit skip, and sends nothing while a question has no answer', async () => {
  server.asks = [ask('table', 'The gate', [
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
  expect(server.answered).toEqual([{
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
  server.asks = [ask('table', 'The gate', [question('ability', { choices: [choice('str')] })])]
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
  expect(server.answered).toMatchObject([{ answers: [{ question_id: 'ability', response }] }])
})

it('says before the answer whether it goes to the Keeper too, and afterwards when it did not get there', async () => {
  const forKeeper = (name: string, called: boolean) => ({
    ...ask(`table-${name}`, 'The gate', [question('ability', { choices: [choice('str')] })]), keeper: { name, called },
  })
  server.asks = [forKeeper('alpha', true), forKeeper('beta', false)]
  server.record = async () => {
    server.asks = server.asks.slice(1)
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
  server.asks = [waiting('gone'), waiting('table')]
  const view = openTab('admin', 'gone')
  const inCard = within(await view.findByTestId('lane-addon-ask'))
  // A phone shows one of the two panes: the one with the question.
  expect(view.container.querySelector('.md-split')?.getAttribute('data-pane')).toBe('detail')
  fireEvent.click(inCard.getByRole('button', { name: 'Label str' }))
  await act(async () => { fireEvent.click(inCard.getByRole('button', { name: '질문 응답 제출' })) })
  expect(server.answered).toMatchObject([{ declaration_id: 'gone' }])
  await waitFor(() => expect(view.queryByTestId('lane-addon-ask')).toBeNull())
})

it('keeps the answers of two installations that ask under one id apart', async () => {
  server.asks = [ask('table-a', 'A', [question('act')]), ask('table-b', 'B', [question('act')])]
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
  server.asks = [ask('table', 'The gate', [question('ability', { choices: [choice('str')] }), question('act')])]
  let refuse: () => void = () => {}
  server.record = () => new Promise((resolve) => { refuse = () => resolve(json({ error: 'the store is busy' }, 500)) })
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
  expect([pressed(), words().value, server.answered.length]).toEqual(['true', 'Run', 1])
})

it('keeps the last queue count through a retryable failure and retires it when access is refused', async () => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  server.asks = [ask('table', 'The gate', [question('act')])]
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
  server.asks = [ask('table', 'The gate', [question('act')])]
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
  server.asks = [ask('table', '한 설치', [question('act')])]
  let finish!: (response: Response) => void
  server.record = () => new Promise((resolve) => { finish = resolve })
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
  expect(server.answered).toHaveLength(1)
  act(() => {
    authSession.value = makeSignedInSession({ accountId: 'another-admin' })
    bumpSessionEpoch()
  })
  await act(async () => {
    finish(json({ recorded: true, declaration_id: 'table', ask_id: 'round-1', answer_count: 1 }))
  })
  expect(studyWindow.peek()).toBeNull()
  await waitFor(() => expect(within(view.getByTestId('lane-addon-ask')).getByRole<HTMLTextAreaElement>('textbox').value).toBe(''))
  expect(server.answered).toHaveLength(1)
})

it('forgets what one session put down when another takes over', async () => {
  server.asks = [ask('table', 'The gate', [question('act')])]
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
  server.asks = [ask('table', 'The gate', [question('ability', { choices: [choice('str')] })])]
  const view = openTab('worker')
  const card = within(await view.findByTestId('lane-addon-ask'))
  expect(card.getByRole('group', { name: 'Prompt ability' })).toBeTruthy()
  const button = card.getByRole<HTMLButtonElement>('button', { name: 'Label str' })
  expect(button.disabled).toBe(true)
  fireEvent.click(button)
  expect(card.queryByRole('button', { name: '질문 응답 제출' })).toBeNull()
  expect(studyWindow.value).toBeNull()
  expect(server.answered).toEqual([])
})

it.each([
  ['no question id', { question_id: undefined }, 'question_id'],
  ['an answer mode this build does not know', { mode: 'ranked' }, 'ranked'],
  ['a choice with no id', { choices: [{ label: 'Go', description: null }] }, 'choice_id'],
])('reports a question that came with %s', async (_case, fields, named) => {
  server.asks = [ask('table', 'The gate', [question('act', fields)])]
  const view = openTab()
  const alert = await view.findByText(/Add-on 질문 조회 실패/)
  expect(alert.textContent).toContain(named)
  expect(view.queryByTestId('lane-addon-ask')).toBeNull()
})
