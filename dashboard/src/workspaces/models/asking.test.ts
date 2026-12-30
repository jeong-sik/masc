import { act, cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { makeAccount, makeCall, makeExample, makeOrder, makeService, makeStep } from '../../test-support/model-settings'
import type { AnswerTo, CheckEnd, CheckedStep } from './connect/check-steps'
import { stepsToAsk } from './asking'
import { Body } from './models-body'
import { modelsLine } from './models-read'
import { ModelsContext, useModelsView } from './models-view'

const { server, questions } = await vi.hoisted(async () => {
  const { fakeLineServer } = await import('../../test-support/model-line')
  const { makeExample: makeFirst } = await import('../../test-support/model-settings')
  const out: { readonly revision: string; readonly signal: AbortSignal; readonly answer: (answer: AnswerTo) => void; readonly end: (end: CheckEnd) => void }[] = []
  return { server: fakeLineServer(makeFirst()), questions: out }
})
vi.mock('./models-read', async () => {
  const { createSaveLine } = await import('./save-line')
  return { modelsLine: createSaveLine(server), modelsRead: { refresh: () => Promise.resolve() } }
})
vi.mock('./connect/check-steps', () => ({
  checkSteps: (_: readonly CheckedStep[], { onAnswer, revision, signal }: { readonly revision: string; readonly signal: AbortSignal; readonly onAnswer: (answer: AnswerTo) => void }) =>
    new Promise<CheckEnd>((end) => { questions.push({ answer: onAnswer, end, revision, signal }) }),
}))

function Scene() {
  const view = useModelsView({ stored: server.held.value, now: 0, mayChange: true, isBehind: false, onNavigate: () => {} })
  return html`<section className="mdl"><${ModelsContext.Provider} value=${view}><${Body} /><//></section>`
}
const press = (button: HTMLElement) => act(async () => {
  button.focus()
  fireEvent.click(button)
})
const answered = (seconds: number): AnswerTo => ({ at: 0, answer: { kind: 'answered', account: 'work', model: null, seconds } })
const menu = () => within(screen.getByTestId('models-account')).getByRole('button', { name: /계정 고치기/ })
async function ask() {
  await press(menu())
  await press(screen.getByRole('menuitem', { name: /^연결 테스트/ }))
}

beforeEach(async () => {
  questions.length = 0
  modelsLine.clear()
  server.begin(makeExample({
    revision: 'r1', services: [makeService('codex', [makeAccount('work', 0)])], orders: [makeOrder('main', [makeStep('codex', 'sol', { calls: [makeCall('work', null)] })])],
  }))
  render(html`<${Scene} />`)
})
afterEach(cleanup)

it('does not give a new question the late answer of the one before it', async () => {
  await ask()
  await press(screen.getByRole('button', { name: '그만두기' }))
  await ask()
  await act(async () => {
    questions[0]?.answer(answered(9.9))
    questions[0]?.end({ kind: 'over' })
  })
  expect(screen.getByTestId('models-answers').textContent).not.toContain('9.9')
  expect(screen.getByRole('button', { name: '그만두기' })).toBeTruthy()
})

it('takes the first enabled call from the order actually saved', () => {
  const order = makeOrder('main', [makeStep('codex', 'sol', {
    calls: [makeCall('closed', null, false), makeCall('work', null), makeCall('backup', null)],
  })])
  expect(stepsToAsk(order)[0]?.firstAccount).toBe('work')
})

it('ends the original check when settings change and ignores its late answer', async () => {
  await ask()
  const original = questions[0]
  expect(original?.revision).toBe('r1')
  await act(async () => { server.held.value = { ...server.held.value, revision: 'r2' } })
  expect(original?.signal.aborted).toBe(true)
  await act(async () => {
    original?.answer(answered(1.8))
    original?.end({ kind: 'over' })
  })
  expect(screen.queryByTestId('models-answers')).toBeNull()
  await ask()
  expect(questions[1]?.revision).toBe('r2')
})

it('asks no second time while the answer is still to come', async () => {
  await ask()
  await ask()
  expect(questions).toHaveLength(1)
})

it('keeps the focus at the account whose answer is closed', async () => {
  await ask()
  await act(async () => {
    questions[0]?.answer(answered(1.8))
    questions[0]?.end({ kind: 'over' })
  })
  await press(screen.getByRole('button', { name: '결과 닫기' }))
  expect(document.activeElement).toBe(menu())
})
