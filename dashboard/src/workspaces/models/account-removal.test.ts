import { act, cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import type { BilingualCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { makeAccount, makeCall, makeExample, makeJob, makeKeeper, makeOrder, makeService, makeStep } from '../../test-support/model-settings'
import type { ProviderCredentialSource } from '../runtime/types'
import { disconnectAccount, moveAccount, setAccount } from './account-edits'
import type { ModelSettings } from './model-types'
import { Body } from './models-body'
import { modelsLine } from './models-read'
import { ModelsContext, useModelsView } from './models-view'
import { setContextCap } from './order-edits'
import type { RefusedPlace } from './refusals'
import { keyLeft, type SaveAnswer } from './save'
import { staysWords } from './what-stays'

const { server } = await vi.hoisted(async () => {
  const { fakeLineServer } = await import('../../test-support/model-line')
  const { makeExample: makeFirst } = await import('../../test-support/model-settings')
  return { server: fakeLineServer(makeFirst()) }
})
vi.mock('./models-read', async () => {
  const { createSaveLine } = await import('./save-line')
  return { modelsLine: createSaveLine(server), modelsRead: { refresh: () => Promise.resolve() }, rereadSettings: server.reread }
})

const sol = makeStep('codex', 'sol', { calls: [makeCall('work', null)] })
const glm = makeStep('glm', 'glm', { calls: [makeCall('coding', null)] })
/** An account that alone answers the first step of `main`. */
const at = (revision: string, over: Partial<ModelSettings> = {}): ModelSettings => makeExample({
  revision,
  services: [makeService('codex', [makeAccount('work', 0)]), makeService('glm', [makeAccount('coding', 0)], { kind: 'API' })],
  orders: [makeOrder('main', [sol, glm])],
  ...over,
})

function Scene() {
  const view = useModelsView({ stored: server.held.value, now: 0, mayChange: true, isBehind: false, onNavigate: () => {} })
  return html`<section className="mdl"><${ModelsContext.Provider} value=${view}><${Body} /><//></section>`
}
const press = (button: HTMLElement) => act(async () => { fireEvent.click(button) })

beforeEach(async () => {
  modelsLine.clear()
  server.begin(at('r1'))
  render(html`<${Scene} />`)
})
afterEach(cleanup)

/** Opens the question at the account. */
async function opened() {
  const row = screen.getAllByTestId('models-account').find((entry) => entry.dataset.account === 'work')
  if (!row) throw new Error('no row')
  await press(within(row).getByRole('button', { name: /계정 고치기/ }))
  await press(screen.getByRole('menuitem', { name: /^연결 끊기/ }))
  return within(screen.getByTestId('models-account-removal'))
}

const disconnect = (form: Awaited<ReturnType<typeof opened>>) => press(form.getByRole('button', { name: /^연결 끊기/ }))
const sent = () => server.sent.flatMap(({ changes }) => changes)
const nobodyAnswers = (...places: RefusedPlace[]) => (): SaveAnswer =>
  ({ kind: 'refused', refusals: places.map((place) => ({ code: 'nobody_answers', place })) })

it('says which steps go with an account before it is pressed, takes them in one press, and says so', async () => {
  const form = await opened()
  expect(form.getByTestId('models-account-lost').textContent).toContain('「main」 순서 1번 sol')
  server.saves(at('r2', { services: [], orders: [makeOrder('main', [glm])] }))
  await disconnect(form)
  expect(sent()).toEqual([{ change: 'disconnect_account', account: 'work', with_steps: [{ order: 'main', step: 0 }] }])
  expect(modelsLine.undo.value?.edit.says.ko).toContain('「main」 순서에서 sol 모델을 뺐습니다.')
})

it('takes no step that somebody added after the person has seen which ones go', async () => {
  const form = await opened()
  server.next((): SaveAnswer => {
    server.now = at('r2', { orders: [makeOrder('main', [sol, glm]), makeOrder('review', [sol, glm])] })
    return { kind: 'moved_on' }
  })
  await disconnect(form)
  // It was sent on the settings the person saw, and on no others. What would go by now is there to read.
  expect(server.sent.map(({ revision }) => revision)).toEqual(['r1'])
  expect(within(form.getByTestId('models-account-lost')).getAllByRole('listitem')).toHaveLength(2)
})

it('leaves an image seat alone that another account of the service takes over', async () => {
  // Of a seat only the account it calls now is told.
  const two = makeService('codex', [makeAccount('work', 0), makeAccount('home', 1)])
  act(() => { server.held.value = server.now = at('r1', { services: [two], orders: [makeOrder('main', [glm])], media: [{ seat: 'READS_IMAGES', step: sol }] }) })
  const form = await opened()
  expect(form.queryByTestId('models-account-lost')).toBeNull()
})

it('takes no step the person was not shown: it shows every one the server names, and no press for the list before counts for it', async () => {
  // Nothing in the settings says that the step of `main` goes too: the account is kept for the steps that name it.
  const named = makeStep('codex', 'terra', { ownAccounts: ['work'] })
  act(() => { server.held.value = server.now = at('r1', { services: [makeService('codex', [makeAccount('work', null)])], orders: [makeOrder('main', [sol, glm]), makeOrder('deep', [glm, named])] }) })
  const form = await opened()
  const button = () => form.getByRole('button', { name: /^연결 끊기/ })
  const shown = () => form.getByTestId('models-account-lost').textContent
  expect(shown()).not.toContain('「main」')
  server.next(nobodyAnswers({ kind: 'order', name: 'main', step: 0 }, { kind: 'order', name: 'deep', step: 1 }))
  button().focus()
  await disconnect(form)
  expect(sent()).toEqual([{ change: 'disconnect_account', account: 'work', with_steps: [{ order: 'deep', step: 1 }] }])
  expect([shown()?.includes('「main」 순서 1번'), shown()?.includes('「deep」 순서 2번')]).toEqual([true, true])
  // Neither Enter once more nor the second click of a double one is an answer to it.
  expect(document.activeElement).not.toBe(button())
  await act(async () => { fireEvent.click(button(), { detail: 2 }) })
  expect(server.sent).toHaveLength(1)
  await disconnect(form)
  expect(sent().at(-1)).toMatchObject({ with_steps: [{ order: 'main', step: 0 }, { order: 'deep', step: 1 }] })
})

it('names the job that could call nothing any more, instead of asking for the same steps again', async () => {
  act(() => { server.held.value = server.now = at('r1', { orders: [makeOrder('main', [glm])], jobs: [makeJob('librarian_exact', [sol, glm])] }) })
  const form = await opened()
  server.next(nobodyAnswers({ kind: 'job', name: 'librarian_exact', step: null }))
  await disconnect(form)
  expect(screen.getAllByRole('alert').map(({ textContent }) => textContent).join()).toContain('부를 수 있는 모델이 하나도 안 남습니다')
})

it('says that a key or a login stays only where it is known to', () => {
  const read = (credential_source: ProviderCredentialSource, credential_state: 'configured' | 'missing' = 'configured') =>
    staysWords({ name: 'work', label: 'work', login: null }, 'key', [{ providers: [{ id: 'work', display_name: 'work' }], credential_source, credential_state }])?.words.ko ?? null
  expect(read({ kind: 'env', name: 'WORK_KEY' })).toBe('키는 환경 변수 WORK_KEY에 남아 있습니다.')
  // One that is written in the settings goes with the account, and one that is not there cannot stay.
  expect([read({ kind: 'provider_row', provider: 'work' }), read({ kind: 'env', name: 'WORK_KEY' }, 'missing')]).toEqual([null, null])
  expect([staysWords({ name: 'work', label: 'work', login: 'a@example.test' }, 'login', [])?.words.ko, staysWords({ name: 'work', label: 'work', login: null }, 'login', [])]).toEqual(['로그인은 이 컴퓨터에 남아 있습니다.', null])
})

it('calls the file a client keeps its own login in a login, and no key', () => {
  const file = { providers: [{ id: 'work', display_name: 'work' }], credential_source: { kind: 'file', path: '/client/login' }, credential_state: 'configured' } as const
  expect(staysWords({ name: 'work', label: 'work', login: null }, 'login', [file])).toEqual({ words: { ko: '로그인은 이 컴퓨터에 남아 있습니다.', en: 'Its login is still on this computer.' }, told: 'here' })
})

it.each<[string, readonly BilingualCopy[] | null]>([
  ['the answer of the server', [keyLeft('work')]],
  ['the screen, when that answer is lost', null],
])('says once that a key in a file stays, from %s', async (_, warnings) => {
  const work = makeAccount('work', 0)
  const key = staysWords(work, 'key', [{ providers: [{ id: 'work', display_name: 'work' }], credential_source: { kind: 'file', path: '/keys/work' }, credential_state: 'configured' }])
  server.next((): SaveAnswer => {
    server.now = at('r2', { services: [makeService('codex', [])], orders: [makeOrder('main', [glm])] })
    return warnings ? { kind: 'saved', revision: 'r2', undo: null, warnings } : { kind: 'failed', message: 'network' }
  })
  await act(() => modelsLine.save(disconnectAccount(work, { on: 'r1', places: [] }, key)))
  expect(screen.getByTestId('models-undo').textContent?.split('키는 이 컴퓨터에 남아 있습니다')).toHaveLength(2)
})

it('takes an account that is gone already for disconnected, and keeps the way back of the save before', async () => {
  server.saves(at('r1', { contextCap: 20_000 }), ['back'])
  await act(() => modelsLine.save(setContextCap(20_000)))
  const form = await opened()
  server.next((): SaveAnswer => {
    server.now = at('r2', { services: [makeService('glm', [makeAccount('coding', 0)], { kind: 'API' })], orders: [makeOrder('main', [glm])] })
    return { kind: 'moved_on' }
  })
  await disconnect(form)
  expect(server.sent).toHaveLength(2)
  expect(modelsLine.unsaved.value).toBeNull()
  expect(screen.getByTestId('models-undo').textContent).toContain('이미 연결이 끊겨 있습니다')
  expect(screen.getByRole('button', { name: /^되돌리기: / })).toBeTruthy()
})

it('does not ask whether to take back what was done to an account that is gone by now, but says so', async () => {
  const [work, home] = [makeAccount('work', 0), makeAccount('home', 1)]
  const both = makeService('codex', [work, home])
  const has = (revision: string, ...accounts: ReturnType<typeof makeAccount>[]) => at(revision, { services: [makeService('codex', accounts)], orders: [makeOrder('main', [sol])] })
  const swapped = [{ ...home, place: 0 }, { ...work, place: 1 }]
  for (const [edit, after] of [
    [setAccount(home, { kind: 'enabled', enabled: false }), [work, { ...home, enabled: false }]],
    [moveAccount(both, work, 1), swapped],
  ] as const) {
    act(() => server.begin(has('r1', work, home)))
    server.saves(has('r2', ...after), ['back'])
    await act(() => modelsLine.save(edit))
    act(() => { server.held.value = server.now = has('r3', work) })
    await act(async () => { fireEvent.keyDown(document.body, { key: 'u', code: 'KeyU' }) })
    expect(server.sent).toHaveLength(1)
    expect(screen.getByTestId('models-undo').textContent).toContain('「home」 계정은 이미 연결이 끊겨 있습니다.')
    expect(screen.queryByRole('button', { name: /되돌리기/ })).toBeNull()
  }
})

it('does not say that nothing calls an account while a Keeper is on no order', async () => {
  const idle = { orders: [makeOrder('main', [glm])] }
  act(() => { server.held.value = server.now = at('r1', idle) })
  const form = await opened()
  const says = () => screen.getByTestId('models-account-removal').textContent
  const nobody = says()
  await press(form.getByRole('button', { name: '그대로 두기' }))
  act(() => { server.held.value = server.now = at('r1', { ...idle, keepers: [makeKeeper('writer', null, { outsideOrders: true })] }) })
  await opened()
  expect(says()).not.toBe(nobody)
})
