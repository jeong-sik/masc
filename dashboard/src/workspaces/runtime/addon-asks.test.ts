// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { html } from '../../lib/html'
import { resetShellStateForTests } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { RoutedScreen } from '../../test-support/routed-screen'
import { AddonsTab } from './addons-tab'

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
const originalFetch = globalThis.fetch

beforeEach(() => {
  asks = []
  answered = []
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (url === '/api/v1/lane-addons/ask-answer') {
      answered.push(JSON.parse(String(init?.body)))
      asks = asks.slice(1)
      return json({ recorded: true })
    }
    if (url === '/api/v1/lane-addons/asks') return json({ asks })
    if (url === '/api/v1/lane-addons') return json({ configuration: null, instances: [], rows: [], coverage: [] })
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

function openTab(role: 'admin' | 'worker' = 'admin') {
  authSession.value = makeSignedInSession({ role })
  return render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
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

  fireEvent.input(inCard.getByLabelText('직접 입력 (one sentence)'), { target: { value: ' Climb over ' } })
  fireEvent.click(inCard.getByRole('button', { name: 'Label str' }))
  fireEvent.click(inCard.getByRole('button', { name: 'Label dex' }))
  fireEvent.click(inCard.getByRole('button', { name: 'Label rope' }))
  fireEvent.click(inCard.getByRole('button', { name: 'Label lamp' }))
  expect(card.textContent).toContain('답하지 않은 질문이 1개 있습니다.')
  expect(send.disabled).toBe(true)

  fireEvent.click(inCard.getAllByRole('button', { name: '이 질문 건너뛰기' }).at(-1)!)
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

it('keeps the answers of two installations that ask under one id apart', async () => {
  asks = [ask('table-a', 'A', [question('act')]), ask('table-b', 'B', [question('act')])]
  const view = openTab()
  const [a, b] = await waitFor(() => {
    const cards = view.getAllByTestId('lane-addon-ask')
    expect(cards).toHaveLength(2)
    return cards
  })
  const field = (card: HTMLElement) => within(card).getByRole<HTMLInputElement>('textbox')
  fireEvent.input(field(a!), { target: { value: 'Run' } })
  expect(field(a!).value).toBe('Run')
  expect(field(b!).value).toBe('')
})

it('shows a question to a session that may not answer it', async () => {
  asks = [ask('table', 'The gate', [question('ability', { choices: [choice('str')] })])]
  const view = openTab('worker')
  const card = await view.findByTestId('lane-addon-ask')
  expect(within(card).getByRole('button', { name: 'Label str' }).matches(':disabled')).toBe(true)
  expect(within(card).queryByRole('button', { name: '질문 응답 제출' })).toBeNull()
  expect(card.textContent).toContain('관리자 전용')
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
