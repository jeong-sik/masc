import { act, cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { makeAccount, makeExample, makeJob, makeKeeper, makeOffer, makeOrder, makeService, makeStep } from '../../test-support/model-settings'
import { setAccount } from './account-edits'
import { addSteps, withoutWrong } from './chain-edits'
import { goToOrder } from './connect/to-orders'
import type { Edit } from './edit'
import { setJob, setSeat } from './job-edits'
import type { ModelSettings, ModelStep } from './model-types'
import { Body } from './models-body'
import { modelsLine } from './models-read'
import { ModelsContext, useModelsView } from './models-view'
import { newOrder, removeOrder, renameOrder, setContextCap } from './order-edits'
import { replaceModel } from './replace-edit'
import type { SaveAnswer } from './save'
import { draftOf } from './step-draft'
import { assignKeepers, emptiedWords, useAsSpare } from './who-uses-edits'

const { server } = await vi.hoisted(async () => {
  const { fakeLineServer } = await import('../../test-support/model-line')
  const { makeExample: makeFirst } = await import('../../test-support/model-settings')
  return { server: fakeLineServer(makeFirst()) }
})
vi.mock('./models-read', async () => {
  const { createSaveLine } = await import('./save-line')
  return { modelsLine: createSaveLine(server), modelsRead: { refresh: () => server.reread() } }
})

const [sol, terra, luna] = ['sol', 'terra', 'luna'].map((model) => makeStep('codex', model))
if (!sol || !terra || !luna) throw new Error('no steps')
/** One service that lists its models, two orders in use, and one that nobody uses. */
const at = (revision: string, over: Partial<ModelSettings> = {}): ModelSettings => makeExample({
  revision,
  services: [
    makeService('codex', [makeAccount('a', 0)], { offers: ['sol', 'terra', 'luna'].map((model) => makeOffer(model)) }),
    makeService('off', [makeAccount('b', 0, { enabled: false })]),
  ],
  orders: [makeOrder('main', [sol, terra]), makeOrder('review', [terra]), makeOrder('old', [sol])],
  jobs: [makeJob('librarian_memory', [terra])],
  media: [{ seat: 'READS_IMAGES', step: null, answersNow: null, picked: { model: 'terra', effort: null, account: 'a' } }],
  ...over,
})
const first = at('r1')

function Scene({ mayChange = true, linkedJob, linkedAccount }: { readonly mayChange?: boolean; readonly linkedJob?: string; readonly linkedAccount?: string }) {
  const view = useModelsView({ stored: server.held.value, now: 0, mayChange, isBehind: false, onNavigate: () => {} })
  return html`<section className="mdl"><${ModelsContext.Provider} value=${view}><${Body} linkedJob=${linkedJob} linkedAccount=${linkedAccount} /><//></section>`
}
const open = () => render(html`<${Scene} />`)
const press = (button: HTMLElement) => act(async () => { fireEvent.click(button) })
const notes = () => screen.queryAllByTestId('models-note').map((note) => note.textContent ?? '')
const card = (name: string) => {
  const found = screen.getAllByTestId('models-order').find((entry) => within(entry).queryByRole('heading', { name }))
  if (!found) throw new Error(`no order ${name}`)
  return found
}
const editor = () => screen.getByTestId('models-step-editor')
async function openStep(order: string, model: string) {
  const chip = within(card(order)).getAllByTestId('models-step').find((entry) => entry.textContent?.includes(model))
  if (!chip) throw new Error(`no step ${model}`)
  await press(chip)
}
const chooseEffort = (effort: string) => press(within(editor()).getByRole('radio', { name: effort }))
const pickModel = (model: string) => press(within(editor()).getByRole('option', { name: new RegExp(`^${model}`) }))
const saveButton = () => within(editor()).getByRole('button', { name: /^저장/ })
const saveForm = () => press(saveButton())
const effortSent = () => server.sent.map(({ changes }) => JSON.stringify(changes).match(/"effort":"(\w+)"/)?.[1])
const effortRefused: SaveAnswer = { kind: 'refused', refusals: [{ code: 'effort_not_taken', place: { kind: 'order', name: 'main', step: 1 }, takes: ['low'] }] }

beforeEach(() => {
  modelsLine.clear()
  server.begin(first)
})
afterEach(cleanup)

const added = draftOf(first, luna)
it.each<[string, Edit, Partial<ModelSettings>?]>([
  ['the limit for all orders', setContextCap(20_000)],
  ['a Keeper', assignKeepers(['reviewer'], 'main')],
  ['the spare order', useAsSpare('review')],
  ['a model that is replaced everywhere', replaceModel(first, terra, added, {})],
  ['the steps of an order', addSteps({ kind: 'order', name: 'main' }, [added])],
  ['an order nobody uses', removeOrder(first, 'old', null)],
  ['an order that is gone', renameOrder(first, 'gone', 'back')],
  ['a new order', newOrder(first, { name: 'quick', drafts: [added], window: null, everybody: true })],
  ['an account of a service that is off', setAccount(makeAccount('b', 0, { enabled: false }), { kind: 'enabled', enabled: true })],
  ['what reads images', setSeat('reads_images', null, added)],
  ['a job, before the first order', setJob('librarian_memory', { kind: 'enabled', enabled: true }), {
    orders: [], defaultOrder: null, keepers: [makeKeeper('planner', null)], jobs: [makeJob('librarian_memory', [], { enabled: false, lacks: 'MODEL' })],
  }],
])('says once that a change made without a form was not saved, until the person closes it: %s', async (_, edit, over) => {
  server.begin(at('r1', over))
  open()
  server.next(() => ({ kind: 'failed', message: 'network' }))
  await act(() => modelsLine.save(edit))
  expect(notes()).toHaveLength(1)
  cleanup()
  open()
  expect(notes()).toHaveLength(1)
  await press(within(screen.getByTestId('models-note')).getByRole('button', { name: '닫기' }))
  expect(notes()).toEqual([])
})

it('keeps a refused form open with what was chosen, and closes it once it is saved', async () => {
  open()
  await openStep('main', 'terra')
  await chooseEffort('high')
  server.next(() => effortRefused)
  await saveForm()
  expect(notes()).toHaveLength(1)
  expect(within(editor()).getByRole<HTMLInputElement>('radio', { name: 'high' }).getAttribute('aria-checked')).toBe('true')
  expect(within(card('main')).getAllByTestId('models-step').map((chip) => chip.textContent).join()).not.toContain('high')

  await chooseEffort('low')
  server.saves(at('r2', { orders: [makeOrder('main', [sol, { ...terra, effort: 'low' }])] }))
  await saveForm()
  expect([screen.queryByTestId('models-step-editor'), notes(), effortSent()]).toEqual([null, [], ['high', 'low']])
})

it.each<[string, readonly string[], string | null, string | undefined]>([
  ['one that takes no effort', ['plain'], 'high', undefined],
  ['one that takes it', ['strong'], null, 'high'],
  ['one that takes no effort, then one that takes it', ['plain', 'strong'], null, 'high'],
  ['one that takes others, then one that takes it', ['soft', 'strong'], null, 'high'],
])('says that the effort of a step goes only when it is saved without it: %s', async (_, models, lost, sent) => {
  const offers = [makeOffer('sol'), makeOffer('plain', { efforts: [] }), makeOffer('soft', { efforts: ['low'] }), makeOffer('strong', { efforts: ['low', 'high'] })]
  server.begin(at('r1', {
    services: [makeService('codex', [makeAccount('a', 0)], { offers })],
    orders: [makeOrder('main', [{ ...sol, effort: 'high' }])], jobs: [], media: [],
  }))
  open()
  await openStep('main', 'sol')
  for (const model of models) await pickModel(model)
  expect(within(editor()).queryByText(/그 설정은 빠집니다/)?.textContent?.match(/\((.+)\)/)?.[1] ?? null).toBe(lost)
  server.saves(at('r2'))
  await saveForm()
  expect(effortSent()).toEqual([sent])
})

it('keeps the effort a person chose through a model that does not take it', async () => {
  const offers = [makeOffer('sol'), makeOffer('plain', { efforts: [] }), makeOffer('strong', { efforts: ['low', 'high'] })]
  server.begin(at('r1', {
    services: [makeService('codex', [makeAccount('a', 0)], { offers })],
    orders: [makeOrder('main', [{ ...sol, effort: 'high' }])], jobs: [], media: [],
  }))
  open()
  await openStep('main', 'sol')
  await pickModel('strong')
  await chooseEffort('low')
  await pickModel('plain')
  expect(within(editor()).getByText(/그 설정은 빠집니다/).textContent).toContain('(low)')
  await pickModel('strong')
  server.saves(at('r2'))
  await saveForm()
  expect(effortSent()).toEqual(['low'])
})

it('gives each reason of a refused change once, and saves it without the model that cannot be there', async () => {
  open()
  server.next(() => ({
    kind: 'refused',
    refusals: [
      { code: 'cannot_judge', place: { kind: 'job', name: 'librarian_memory', step: 1 } },
      { code: 'answer_form_unstated', place: { kind: 'job', name: 'librarian_memory', step: 1 } },
    ],
  }))
  const both = addSteps({ kind: 'job', name: 'librarian_memory' }, [{ ...added, described: { window: 20_000, tools: true } }, draftOf(first, sol)])
  await act(() => modelsLine.save(both))
  expect(notes()[0]?.match(/2번 luna/g)).toHaveLength(2)
  server.saves(at('r2', { jobs: [makeJob('librarian_memory', [terra, sol])] }))
  await press(screen.getByRole('button', { name: '이 모델 빼고 저장' }))
  expect(notes()).toEqual([])
  expect(server.sent[1]?.changes).toMatchObject([{ change: 'set_job', steps: [{ model: 'terra' }, { model: 'sol' }] }])
  // Taken back, it is told as the one that was added.
  expect(modelsLine.told.value?.edit.deed).toEqual(addSteps({ kind: 'job', name: 'librarian_memory' }, [draftOf(first, sol)]).deed)
})

it('takes back an order that was made without the refused model as making it, not as adding to it', () => {
  const stored = at('r1')
  const edit = newOrder(stored, { name: 'terra', drafts: [draftOf(stored, sol), { ...added, described: { window: 20_000, tools: true } }], window: null, everybody: true })
  const refusals = [{ code: 'cannot_judge', place: { kind: 'order', name: 'terra', step: 1 } }] as const
  const left = withoutWrong({ edit, why: { kind: 'refused', refusals, sent: edit.draw(stored) } }, stored)
  expect(left?.count).toBe(1)
  expect(left?.edit.deed).toEqual(edit.deed)
})

it('asks for each number a job needs as it is refused for it, and sends all of them with the change', async () => {
  const accounts = [makeAccount('a', 0), makeAccount('b', 1, { maxConcurrent: 4 })]
  server.begin(at('r1', { services: [
    makeService('codex', accounts, { offers: [makeOffer('sol'), makeOffer('terra')] }),
    makeService('claude', [makeAccount('c', 0)], { offers: [makeOffer('nova')] }),
  ] }))
  const job = { kind: 'job', name: 'librarian_memory', step: 0 } as const
  open()
  await press(within(screen.getByTestId('models-job')).getByTestId('models-step'))
  await chooseEffort('high')
  server.next(() => ({ kind: 'refused', refusals: [{ code: 'count_missing', account: 'a', place: job }] }))
  await saveForm()
  expect(within(editor()).getByLabelText<HTMLInputElement>('동시 호출 제한').value).toBe('4')
  server.next(() => ({ kind: 'refused', refusals: [{ code: 'limit_missing', job: job.name }] }))
  await saveForm()
  fireEvent.change(within(editor()).getByLabelText('출력 길이'), { target: { value: '9000' } })
  server.next(() => ({ kind: 'refused', refusals: [{ code: 'cannot_judge', place: job }] }))
  await saveForm()
  expect(server.sent[2]?.changes).toMatchObject([{ steps: [{ effort: 'high' }] }, { account: 'a', max_concurrent: 4 }, { max_output_tokens: 9000 }])
  // Another model does not call that account, so its number stays as it is.
  await pickModel('nova')
  server.saves(at('r2'))
  await saveForm()
  expect(server.sent[3]?.changes).toMatchObject([{ steps: [{ model: 'nova' }] }, { max_output_tokens: 9000 }])
})

it('folds the jobs somebody does, and leaves one in sight that was put right there', async () => {
  const answersNow = { step: 0, account: 'a' }
  const jobs = (over: Parameters<typeof makeJob>[2]) => [
    makeJob('stuck', [terra], { answersNow, ...over }),
    makeJob('without_model', [], { lacks: 'MODEL' }),
    makeJob('misfit', [{ ...terra, refusal: 'no such effort' }], { answersNow }),
    makeJob('well', [terra], { answersNow }),
    makeJob('off', [], { enabled: false, lacks: 'MODEL' }),
  ]
  server.begin(at('r1', { jobs: jobs({ answersNow: null, lacks: 'OUTPUT_LIMIT' }) }))
  open()
  const inSight = () => screen.getAllByTestId('models-job').map((row) => !row.hidden)
  expect(inSight()).toEqual([true, true, true, false, false])
  act(() => { server.held.value = server.now = at('r2', { jobs: jobs({}) }) })
  expect(inSight()).toEqual([true, true, true, false, false])
  await press(screen.getByRole('button', { name: /^다른 작업 .*보기/ }))
  expect(inSight()).toEqual([true, true, true, true, true])
})

it('says whom a job that is off would call, and takes a model for it without turning it on', async () => {
  server.begin(at('r1', { media: [], jobs: [makeJob('off', [sol, terra], { enabled: false, followsDefault: true })] }))
  open()
  await press(screen.getByRole('button', { name: /모두 보기$/ }))
  const row = screen.getByTestId('models-job')
  expect(row.textContent).toContain('켜면 「main」 순서를 따릅니다.')
  await press(within(row).getByRole('button', { name: /따로 정하기$/ }))
  await pickModel('luna')
  await saveForm()
  expect(server.sent.map(({ changes }) => changes)).toMatchObject([[{ change: 'set_job', job: 'off', steps: [{ model: 'luna' }, { model: 'terra' }] }]])
  expect(JSON.stringify(server.sent)).not.toContain('"enabled"')
})

it('gives a job that is off its default order back without turning it on', async () => {
  server.begin(at('r1', { media: [], jobs: [makeJob('off', [luna], { enabled: false })] }))
  open()
  await press(screen.getByRole('button', { name: /모두 보기$/ }))
  await press(screen.getByRole('button', { name: '「off」 작업 고치기' }))
  expect(screen.queryByRole('menuitem', { name: '끄기' })).toBeNull()
  await press(screen.getByRole('menuitem', { name: '「main」 순서 따르기' }))
  expect(server.sent.map(({ changes }) => changes)).toEqual([[{ change: 'set_job', job: 'off', steps: null }]])
})

it('shows only the job whose name is pressed, with the focus on it', async () => {
  const scrolled = vi.spyOn(Element.prototype, 'scrollIntoView').mockImplementation(() => {})
  const answersNow = { step: 0, account: 'a' }
  server.begin(at('r1', { jobs: [
    makeJob('quiz/author', [terra], { answersNow }),
    makeJob('quiz/grade', [terra], { answersNow, description: 'Grades the answer' }),
  ] }))
  open()
  await press(screen.getByRole('button', { name: 'Grades the answer quiz/grade' }))
  const rows = screen.getAllByTestId('models-job')
  expect(rows.map((row) => !row.hidden)).toEqual([false, true])
  expect(document.activeElement).toBe(screen.getByRole('heading', { name: 'quiz/grade' }))
  scrolled.mockRestore()
})

it('keeps in sight each job that is on and that nobody does, but not one that only waits for the default order', () => {
  const inSight = () => screen.getAllByTestId('models-job').map((row) => !row.hidden)
  const jobs = [
    makeJob('follows', [sol, terra], { followsDefault: true }),
    makeJob('own', [terra]),
    makeJob('off', [terra], { enabled: false }),
  ]
  // Nobody in the default order answers.
  server.begin(at('r1', { orders: [makeOrder('main', [sol, terra], { answersNow: null })], jobs }))
  open()
  expect(inSight()).toEqual([false, true, false])
  cleanup()
  // The order answers, and the job that goes by it does not.
  server.begin(at('r2', { jobs }))
  open()
  expect(inSight()).toEqual([true, true, false])
})

it('keeps in sight a seat for images whose one model rests, and folds it once that answers', () => {
  const media = (answersNow: { step: number; account: string } | null) => [
    { seat: 'READS_IMAGES' as const, step: null, answersNow: null, picked: { model: 'terra', effort: null, account: 'a' } },
    { seat: 'MAKES_IMAGES' as const, step: terra, answersNow, picked: null },
  ]
  const inSight = () => screen.getAllByTestId('models-seat').map((row) => !row.hidden)
  server.begin(at('r1', { media: media(null) }))
  open()
  expect(inSight()).toEqual([false, true])
  cleanup()
  server.begin(at('r1', { media: media({ step: 0, account: 'a' }) }))
  open()
  expect(inSight()).toEqual([false, false])
})

it('names the model MASC finds for images while nobody chose one', () => {
  const picked = { model: 'terra', effort: 'high', account: 'a' }
  const media = (over: object) => (['READS_IMAGES', 'MAKES_IMAGES'] as const).map((seat) => ({ seat, step: null, answersNow: null, picked: null, ...(seat === 'READS_IMAGES' ? over : {}) }))
  const named = () => screen.getAllByTestId('models-seat').map((row) => row.textContent.includes('terra high'))
  const nobody = () => screen.getAllByTestId('models-seat').map((row) => row.textContent.includes('호출할 수 있는 모델이 없습니다'))
  server.begin(at('r1', { media: media({ picked }) }))
  open()
  expect(named()).toEqual([true, false])
  cleanup()
  server.begin(at('r1', { media: media({}) }))
  open()
  expect(nobody()).toEqual([true, true])
  expect(screen.getAllByTestId('models-seat').map((row) => !row.hidden)).toEqual([true, false])
  cleanup()
  // A server that runs no settings has not looked for one.
  server.begin(at('r1', { running: false, refusal: 'no such effort', media: media({}) }))
  open()
  expect(nobody()).toEqual([false, false])
})

it('names what makes images while the chosen model is away, and says whether a job is stopped', () => {
  const seen = (picked: { model: string; effort: null; account: string } | null, answersNow: { step: number; account: string } | null = null) => {
    server.begin(at('r1', {
      jobs: [makeJob('well', [terra], { answersNow: { step: 0, account: 'a' } })],
      media: [{ seat: 'MAKES_IMAGES', step: terra, answersNow, picked }],
    }))
    open()
    const said = document.querySelector('.mdl-jobs')?.textContent ?? ''
    cleanup()
    return [said.includes('luna'), said.includes('대신 호출하는 모델이 없습니다'), said.includes('멈춘 작업은 없습니다')]
  }
  expect(seen({ model: 'luna', effort: null, account: 'a' })).toEqual([true, false, true])
  expect(seen(null)).toEqual([false, true, false])
  expect(seen(null, { step: 0, account: 'a' })).toEqual([false, false, true])
})

it('says nothing of who stands in while another model waits to be saved', async () => {
  server.begin(at('r1', { media: [{ seat: 'MAKES_IMAGES', step: terra, answersNow: null, picked: { model: 'sol', effort: null, account: 'a' } }] }))
  open()
  const said = () => document.querySelector('.mdl-jobs')?.textContent?.includes('대신 호출하는')
  expect(said()).toBe(true)
  server.next(() => new Promise(() => {}))
  await act(async () => { void modelsLine.save(setSeat('makes_images', draftOf(first, terra), added)) })
  expect(screen.getByTestId('models-seat').textContent).toContain('luna')
  expect(said()).toBe(false)
})

it('leads past the orders to the internal jobs', async () => {
  const scrolled = vi.spyOn(Element.prototype, 'scrollIntoView').mockImplementation(() => {})
  server.begin(at('r1', { jobs: [makeJob('well', [terra], { answersNow: { step: 0, account: 'a' } })] }))
  open()
  await press(screen.getByRole('button', { name: /^내부 작업/ }))
  expect(scrolled.mock.contexts).toEqual([screen.getByRole('heading', { name: '내부 작업' })])
  expect(document.activeElement).toBe(screen.getByRole('heading', { name: '내부 작업' }))
  scrolled.mockRestore()
})

it('leads from the top of the screen to a job that nobody does', async () => {
  const scrolled = vi.spyOn(Element.prototype, 'scrollIntoView').mockImplementation(() => {})
  const answersNow = { step: 0, account: 'a' }
  server.begin(at('r1', { jobs: [makeJob('well', [terra], { answersNow }), makeJob('stuck', [terra])] }))
  open()
  await press(screen.getByRole('button', { name: /^내부 작업 1개/ }))
  const row = screen.getAllByTestId('models-job')[1]
  expect(scrolled.mock.contexts).toEqual([row])
  expect(row?.contains(document.activeElement)).toBe(true)
  scrolled.mockRestore()
})

it('follows a link to a disabled job once and leaves focus where the user moved it on refresh', async () => {
  const scrolled = vi.spyOn(Element.prototype, 'scrollIntoView').mockImplementation(() => {})
  const outline = makeJob('atlas/outline', [terra], { enabled: false })
  const check = makeJob('atlas/check', [terra], { enabled: false })
  try {
    server.begin(at('r1', { jobs: [outline, check] }))
    render(html`<${Scene} linkedJob=${check.name} />`)
    const title = screen.getByRole('heading', { name: check.name })
    expect(scrolled.mock.contexts).toEqual([title])
    expect(document.activeElement).toBe(title)

    await press(screen.getByRole('button', { name: outline.name }))
    const here = screen.getByRole('heading', { name: outline.name })
    expect(document.activeElement).toBe(here)
    scrolled.mockClear()
    act(() => { server.held.value = server.now = at('r2', { jobs: [outline] }) })
    expect(title.isConnected).toBe(false)
    act(() => { server.held.value = server.now = at('r3', { jobs: [outline, check] }) })
    expect(screen.getByRole('heading', { name: check.name })).not.toBe(title)
    expect(document.activeElement).toBe(here)
    expect(scrolled).not.toHaveBeenCalled()
  } finally {
    scrolled.mockRestore()
  }
})

it('shows the account that a link leads to, also one of a service nothing uses', () => {
  const scrolled = vi.spyOn(Element.prototype, 'scrollIntoView').mockImplementation(() => {})
  server.begin(first)
  render(html`<${Scene} linkedAccount="b" />`)
  const row = screen.getAllByTestId('models-account').find((entry) => entry.dataset.account === 'b')
  expect(row?.dataset.linked).toBe('true')
  expect(scrolled.mock.contexts).toEqual([row])
  expect(row?.contains(document.activeElement)).toBe(true)
  scrolled.mockRestore()
})

it('repairs a file that names an order it does not have with one save, which serves everybody with the first order', async () => {
  const keepers = [makeKeeper('planner', null, { followsDefault: true }), makeKeeper('reviewer', null, { followsDefault: false })]
  server.begin(at('r1', { running: false, refusal: 'no order is called "main"', orders: [], defaultOrder: null, keepers }))
  open()
  await press(screen.getByRole('button', { name: '새 순서' }))
  await pickModel('sol')
  expect(within(editor()).queryByRole('button', { name: /모든 Keeper에 적용$/ })).toBeNull()
  expect(editor().textContent).toContain('Keeper 2명이 모두 이 순서를 씁니다.')
  expect(editor().textContent).toContain('따로 정한 Keeper 1명의 배정이 풀립니다.')
  server.saves(at('r2'))
  await press(within(editor()).getByRole('button', { name: /^만들기/ }))
  expect(server.sent.map(({ changes }) => changes)).toMatchObject([[
    { change: 'set_order', order: 'main', steps: [{ service: 'codex', model: 'sol' }] },
    { change: 'set_default', order: 'main' },
    { change: 'assign', keepers: ['reviewer'], order: null },
  ]])
})

it('takes out the step that is open, wherever and however somebody left it meanwhile, and saves nothing once it is gone', async () => {
  const elsewhere = (revision: string, steps: readonly ModelStep[]) =>
    act(() => { server.held.value = server.now = at(revision, { orders: [makeOrder('main', steps)] }) })
  const takeOut = () => within(editor()).queryByRole('button', { name: '제거' })
  open()
  await openStep('main', 'terra')
  elsewhere('r2', [luna, sol, { ...terra, effort: 'low' }])
  server.saves(at('r3', { orders: [makeOrder('main', [luna, sol])] }))
  const out = takeOut()
  if (!out) throw new Error('nothing to press')
  await press(out)
  expect(server.sent[0]?.changes).toMatchObject([{ change: 'set_order', steps: [{ model: 'luna' }, { model: 'sol' }] }])

  await openStep('main', 'sol')
  await chooseEffort('high')
  elsewhere('r4', [luna, terra])
  expect([takeOut(), saveButton().hasAttribute('disabled')]).toEqual([null, true])
})

it('offers to save a step only while something of it is changed: a move is saved with the press', async () => {
  open()
  const acts = () => within(editor()).getAllByRole('button', { name: /^(닫기|취소|저장)/ }).map((button) => button.textContent?.slice(0, 2))
  await openStep('main', 'terra')
  expect(acts()).toEqual(['닫기'])
  const asItWas = within(editor()).getByRole('radio', { checked: true })
  await chooseEffort('high')
  expect(acts()).toEqual(['취소', '저장'])
  await press(asItWas)
  expect(acts()).toEqual(['닫기'])
  server.saves(at('r2', { orders: [makeOrder('main', [terra, sol])] }))
  await press(within(editor()).getByRole('button', { name: '한 칸 앞으로' }))
  expect([server.sent.length, acts()]).toEqual([1, ['닫기']])
})

it('keeps the way back in the head of the screen once the line about the save is closed, under what it takes back', async () => {
  open()
  const cap = setContextCap(20_000)
  const back = () => screen.queryByRole('button', { name: `되돌리기: ${cap.deed.ko}` })
  expect(back()).toBeNull()
  server.saves(at('r2', { contextCap: 20_000 }), ['back'])
  await act(() => modelsLine.save(cap))
  await press(within(screen.getByTestId('models-undo')).getByRole('button', { name: '닫기' }))
  expect(screen.queryByTestId('models-undo')).toBeNull()
  server.saves(at('r3'))
  await act(async () => { fireEvent.keyDown(document.body, { key: 'u', code: 'KeyU' }) })
  expect([server.sent.at(-1)?.changes, back(), screen.queryByTestId('models-undo') !== null]).toEqual([['back'], null, true])

  server.saves(at('r4', { contextCap: 20_000 }), ['back again'])
  await act(() => modelsLine.save(cap))
  await press(within(screen.getByTestId('models-undo')).getByRole('button', { name: '닫기' }))
  const button = back()
  if (!button) throw new Error('no way back')
  server.saves(at('r5'))
  await press(button)
  expect([server.sent.at(-1)?.changes, back()]).toEqual([['back again'], null])
})

it('goes further back with the same button, which keeps the focus, and again with Shift+U', async () => {
  open()
  for (const [revision, cap, undo] of [['r2', 20_000, 'to 400k'], ['r3', 30_000, 'to 20k']] as const) {
    server.saves(at(revision, { contextCap: cap }), [undo])
    await act(() => modelsLine.save(setContextCap(cap)))
  }
  const back = within(screen.getByTestId('models-undo')).getByRole('button', { name: /^되돌리기/ })
  back.focus()
  server.saves(at('r4', { contextCap: 20_000 }), ['to 30k'])
  await press(back)
  server.saves(at('r5'), ['again to 20k'])
  await press(back)
  expect([server.sent.slice(2).map(({ changes }) => changes), document.activeElement]).toEqual([[['to 20k'], ['to 400k']], back])
  server.saves(at('r6', { contextCap: 20_000 }), ['to 400k'])
  await act(async () => { fireEvent.keyDown(document.body, { key: 'ㅕ', code: 'KeyU', shiftKey: true }) })
  expect(server.sent.at(-1)?.changes).toEqual(['again to 20k'])
})

it('takes a save back over what somebody else has changed only with the button that says so', async () => {
  open()
  const cap = setContextCap(20_000)
  server.saves(at('r2', { contextCap: 20_000 }), ['back'])
  await act(() => modelsLine.save(cap))
  const u = (repeat: boolean) => act(async () => { fireEvent.keyDown(document.body, { key: 'u', code: 'KeyU', repeat }) })
  // A key that is held down is not one press after the other.
  await u(true)
  expect(server.sent).toHaveLength(1)
  await act(async () => { server.held.value = server.now = at('r3', { contextCap: 30_000 }) })
  const line = screen.getByTestId('models-undo')
  await press(within(line).getByRole('button', { name: /^되돌리기/ }))
  await u(false)
  await press(screen.getByRole('button', { name: `되돌리기: ${cap.deed.ko}` }))
  const anyway = within(line).getByRole('button', { name: '그래도 되돌리기' })
  // The second click of a double one on Undo falls on what stands there by then.
  await act(async () => { fireEvent.click(anyway, { detail: 2 }) })
  expect(server.sent).toHaveLength(1)
  server.saves(at('r4'))
  await act(async () => { fireEvent.click(anyway, { detail: 1 }) })
  expect(server.sent.at(-1)?.changes).toEqual(['back'])
})

it('leaves U to a dialog or a menu that is open over the screen', async () => {
  const { container } = open()
  server.saves(at('r2', { contextCap: 20_000 }), ['back'])
  await act(() => modelsLine.save(setContextCap(20_000)))
  const u = (on: Element) => act(async () => { fireEvent.keyDown(on, { key: 'u', code: 'KeyU' }) })
  await press(within(card('main')).getByRole('button', { name: /고치기$/ }))
  const [entry] = screen.getAllByRole('menuitem')
  if (!entry) throw new Error('no menu')
  await u(entry)
  await act(async () => { fireEvent.keyDown(entry, { key: 'Escape' }) })
  const dialog = container.appendChild(document.createElement('div'))
  dialog.setAttribute('role', 'dialog')
  dialog.setAttribute('aria-modal', 'true')
  await u(document.body)
  expect(server.sent).toHaveLength(1)
  dialog.remove()
  server.saves(at('r3'))
  await u(document.body)
  expect(server.sent).toHaveLength(2)
})

it('offers to save a job that is set apart as it opens, with the model it had from the default order', async () => {
  server.begin(at('r1', { jobs: [makeJob('librarian_memory', [sol, terra], { followsDefault: true })] }))
  open()
  await press(screen.getByRole('button', { name: /따로 정하기$/ }))
  await press(within(screen.getByTestId('models-step-editor')).getByRole('button', { name: /^저장/ }))
  expect(server.sent).toHaveLength(1)
})

it('offers the default order to a job of an Add-on that the settings have no table for', async () => {
  const jobs = [makeJob('quiz/author', [], { lacks: 'TABLE' })]
  // The first order brings it no model, so it is not one of the jobs that wait for that order.
  server.begin(at('r1', { orders: [], defaultOrder: null, keepers: [], jobs }))
  open()
  expect(screen.getByTestId('models-job').hidden).toBe(false)
  cleanup()
  server.begin(at('r2', { jobs }))
  open()
  await press(screen.getByRole('button', { name: '「quiz/author」 작업 고치기' }))
  server.saves(at('r3', { jobs: [makeJob('quiz/author', [sol, terra], { followsDefault: true })] }))
  await press(screen.getByRole('menuitem', { name: '「main」 순서 따르기' }))
  expect(server.sent.map(({ changes }) => changes)).toEqual([[{ change: 'set_job', job: 'quiz/author', steps: null }]])
})

it('says which order nobody uses any more once its last Keeper has left', async () => {
  open()
  const both = at('r1', { keepers: [makeKeeper('planner', 'review'), makeKeeper('reviewer', 'review')] })
  const move = assignKeepers(['reviewer'], 'main')
  expect(emptiedWords(both, move)).toEqual([])
  const [left] = emptiedWords(first, move)
  if (!left) throw new Error('nothing is told')
  expect(left.ko).toContain('review')
  server.saves(at('r2'))
  await act(() => modelsLine.save(move))
  expect(screen.getByTestId('models-undo').textContent).toContain(left.ko)
})

it('picks the model the keys were at, though the list has changed meanwhile', async () => {
  open()
  await openStep('main', 'terra')
  const search = within(editor()).getByRole('combobox')
  fireEvent.keyDown(search, { key: 'ArrowDown' })
  const offers = ['nova', 'sol', 'terra', 'luna'].map((model) => makeOffer(model))
  act(() => { server.held.value = at('r2', { services: [makeService('codex', [makeAccount('a', 0)], { offers })] }) })
  fireEvent.keyDown(search, { key: 'Enter' })
  expect(within(editor()).getByRole('option', { selected: true }).textContent).toContain('luna')
})

it.each([
  ['the service loses the offer', 'a', ['sol', 'terra'], 200_000],
  ['the account changes', 'other', ['sol', 'terra', 'luna'], 200_000],
  ['the context limit changes', 'a', ['sol', 'terra', 'luna'], 64_000],
] as const)('requires a new keyboard choice after %s, even if the original settings return', async (_, account, names, size) => {
  open()
  await openStep('main', 'terra')
  const search = within(editor()).getByRole('combobox')
  const key = (key: string) => fireEvent.keyDown(search, { key })
  key('ArrowDown')
  const target = () => within(editor()).getByRole('option', { name: /^luna/ })
  expect(search.getAttribute('aria-activedescendant')).toBe(target().id)
  const offers = names.map((model) => makeOffer(model, model === 'luna' ? { window: size } : {}))
  act(() => { server.held.value = at('r2', { services: [makeService('codex', [makeAccount(account, 0)], { offers })] }) })
  expect(search.hasAttribute('aria-activedescendant')).toBe(false)
  act(() => { server.held.value = first })
  key('Enter')
  expect(search.hasAttribute('aria-activedescendant')).toBe(false)
  expect(target().getAttribute('aria-selected')).toBe('false')
  expect(server.sent).toHaveLength(0)
  key('ArrowDown')
  key('ArrowDown')
  key('ArrowDown')
  key('Enter')
  expect(target().getAttribute('aria-selected')).toBe('true')
})

it('shows the models of a job that is off: they may have to be changed before it can be turned on', async () => {
  server.begin(at('r1', { jobs: [makeJob('librarian_memory', [terra], { enabled: false })] }))
  open()
  server.next(() => ({ kind: 'refused', refusals: [{ code: 'cannot_judge', place: { kind: 'job', name: 'librarian_memory', step: 0 } }] }))
  await press(screen.getByRole('button', { name: /^작업 .*보기/ }))
  await press(screen.getByRole('button', { name: /작업 켜기/ }))
  expect([notes().length, within(screen.getByTestId('models-job')).getAllByTestId('models-step').length]).toEqual([1, 1])
})

it('lets nothing else be changed while a change is out', async () => {
  open()
  await openStep('main', 'terra')
  await chooseEffort('high')
  const land = server.holds()
  await saveForm()
  await press(within(card('review')).getByRole('button', { name: /^reviewer/ }))
  await press(within(screen.getByTestId('models-keeper-reason')).getByRole('button', { name: 'main' }))
  await press(screen.getByRole('button', { name: '「review」 순서 고치기' }))
  await press(screen.getByRole('menuitem', { name: /^예비 순서로 지정/ }))
  await saveForm()
  expect([server.sent.length, saveButton().getAttribute('aria-disabled')]).toEqual([1, 'true'])
  // Nor what was sent: the form closes with it.
  await chooseEffort('low')
  expect(within(editor()).getByRole('radio', { name: 'high' }).getAttribute('aria-checked')).toBe('true')
  await act(async () => land(effortRefused))
  expect(notes()).toHaveLength(1)
})

it('keeps a form open and shut while nobody can say whether it was saved, and closes it once the settings have it', async () => {
  open()
  await openStep('main', 'terra')
  await chooseEffort('high')
  server.isAway = true
  server.next(() => ({ kind: 'failed', message: 'network' }))
  await saveForm()
  await saveForm()
  expect([server.sent.length, saveButton().getAttribute('aria-disabled')]).toEqual([1, 'true'])
  server.now = at('r2', { orders: [makeOrder('main', [sol, { ...terra, effort: 'high' }])] })
  await act(async () => server.comesBack())
  expect([screen.queryByTestId('models-step-editor'), notes()]).toEqual([null, []])
})

it('keeps what is open in a card when its last Keeper leaves, and when one comes to it', async () => {
  const everybodyOn = (revision: string, order: string) => act(() => {
    server.held.value = server.now = at(revision, { defaultOrder: order, keepers: [makeKeeper('planner', order, { followsDefault: true })] })
  })
  open()
  await openStep('review', 'terra')
  await chooseEffort('high')
  for (const [revision, order] of [['r2', 'main'], ['r3', 'review'], ['r4', 'main']] as const) {
    everybodyOn(revision, order)
    expect(within(editor()).getByRole('radio', { name: 'high' }).getAttribute('aria-checked')).toBe('true')
  }
})

it('keeps the focus by the order that was removed', async () => {
  open()
  await press(screen.getByRole('button', { name: /^쓰는 Keeper가 없는 순서/ }))
  const menu = within(card('old')).getByRole('button', { name: '「old」 순서 고치기' })
  menu.focus()
  await press(menu)
  const remove = screen.getByRole('menuitem', { name: /^삭제/ })
  expect(server.sent).toHaveLength(0)
  server.saves(at('r2', { orders: [makeOrder('main', [sol, terra]), makeOrder('review', [terra])] }))
  await press(remove)
  expect(server.sent.map(({ changes }) => changes)).toEqual([[{ change: 'remove_order', order: 'old' }]])
  expect(document.activeElement).toBe(screen.getByRole('button', { name: '새 순서' }))
})

it('removes the orders nobody uses with one press, and none that is used or was not looked for', async () => {
  const orders = ['main', 'review', 'old', 'older', 'judged'].map((name) => makeOrder(name, [sol]))
  const patches = [{ id: 'judge', name: 'Judge', orders: ['judged'], followsDefault: false }]
  server.begin(at('r1', { orders, patches }))
  open()
  await typeSought('older')
  expect(screen.queryByRole('button', { name: /모두 삭제/ })).toBeNull()
  await typeSought('')
  server.saves(at('r2', { orders: orders.filter(({ name }) => !name.startsWith('old')), patches }))
  await press(screen.getByRole('button', { name: '2개 모두 삭제' }))
  expect(server.sent.map(({ changes }) => changes)).toEqual([[{ change: 'remove_order', order: 'older' }, { change: 'remove_order', order: 'old' }]])
  expect([ordersInSight(), screen.queryByRole('button', { name: /모두 삭제/ })]).toEqual([['main', 'review', 'judged'], null])
})

it('moves the Keepers of an order that is removed to one nobody uses, which is folded away until it is asked for', async () => {
  open()
  await press(within(card('review')).getByRole('button', { name: '「review」 순서 고치기' }))
  await press(screen.getByRole('menuitem', { name: /^삭제/ }))
  const question = within(screen.getByRole('group', { name: '「review」 순서 삭제' }))
  expect(question.getAllByRole('button').map((button) => button.textContent?.trim())).toEqual(['main', '쓰는 Keeper가 없는 순서 1개 보기', '그만두기'])
  await press(question.getByRole('button', { name: /^쓰는 Keeper가 없는 순서/ }))
  await press(question.getByRole('button', { name: 'old' }))
  expect(server.sent.map(({ changes }) => changes)).toEqual([[
    { change: 'assign', keepers: ['reviewer'], order: 'old' }, { change: 'remove_order', order: 'review' },
  ]])
})

it('shows the orders to choose from when nobody uses any of them', async () => {
  server.begin(at('r1', { orders: [makeOrder('main', [sol]), makeOrder('old', [sol])], keepers: [makeKeeper('planner', 'main', { followsDefault: true })] }))
  open()
  await press(within(card('main')).getByRole('button', { name: /^planner/ }))
  expect(within(screen.getByTestId('models-keeper-reason')).getByRole('button', { name: 'old' })).toBeTruthy()
})

it('leads to an order that is folded away by the button of the list, not by one a Keeper is moved with', async () => {
  open()
  await press(within(card('main')).getByRole('button', { name: /^planner/ }))
  goToOrder('old')
  expect(document.activeElement).toBe(screen.getAllByRole('button', { name: /^쓰는 Keeper가 없는 순서/ }).at(-1))
})

it('counts the accounts of a step that opens, and names them where it does not', () => {
  const ready = { enabled: true, standing: { state: 'VERIFIED', cause: null, until: null } } as const
  const both = { ...sol, ownAccounts: ['a', 'b'], calls: [{ account: 'a', ...ready }, { account: 'b', ...ready }] }
  server.begin(at('r1', { orders: [makeOrder('main', [both, terra], { answersNow: null })], services: [makeService('codex', [makeAccount('a', 0), makeAccount('b', 1)])] }))
  const line = () => within(card('main')).getAllByTestId('models-step')[0]?.querySelector('.mdl-step-line')?.textContent
  open()
  const counted = line()
  cleanup()
  render(html`<${Scene} mayChange=${false} />`)
  expect([counted, line()]).toMatchObject([expect.stringContaining('계정 2개'), expect.stringContaining('a, b')])
})

it('says how many Keepers lose a choice of their own to an order for everybody, before it is pressed and once it is saved', async () => {
  open()
  const everybody = async () => {
    await press(within(card('review')).getByRole('button', { name: '「review」 순서 고치기' }))
    return screen.getByRole('menuitem', { name: /^모든 Keeper에 적용/ })
  }
  await press(screen.getByRole('button', { name: '모든 Keeper의 모델 정하기' }))
  await pickModel('sol')
  expect(editor().textContent).toContain('따로 정한 Keeper 1명의 배정이 풀립니다.')
  const entry = await everybody()
  expect(entry.textContent).toContain('따로 정한 Keeper 1명의 배정이 풀립니다.')
  expect(server.sent).toEqual([])
  server.saves(at('r2', { defaultOrder: 'review', keepers: ['planner', 'reviewer'].map((name) => makeKeeper(name, 'review', { followsDefault: true })) }))
  await press(entry)
  expect(server.sent[0]?.changes).toEqual([{ change: 'set_default', order: 'review' }, { change: 'assign', keepers: ['reviewer'], order: null }])
  expect(screen.getByTestId('models-undo').textContent).toContain('따로 정했던 Keeper 1명의 배정은 풀렸습니다.')
  cleanup()
  server.begin(at('r1', { spareOrder: 'review', keepers: [makeKeeper('planner', 'main', { followsDefault: true })] }))
  open()
  expect((await everybody()).textContent).not.toContain('배정이 풀립니다')
})

it.each<[string, Partial<ModelSettings>]>([
  ['no account', { services: [] }],
  ['an account', {}],
])('says why the server refuses a file with no order in it, and has the two buttons that repair it: %s', (_, over) => {
  const refusal = 'runtime.toml: [runtime].default: no order is called "main"; the file declares none'
  server.begin(at('r1', { running: false, refusal, orders: [], defaultOrder: null, keepers: [makeKeeper('planner', null, { followsDefault: true })], ...over }))
  open()
  expect(screen.getByText(refusal)).toBeTruthy()
  expect(screen.queryByTestId('models-new-order')).toBeNull()
  for (const name of ['새 순서', '모델 계정 연결']) expect(screen.getByRole('button', { name })).toBeTruthy()
})

it('has the file read in with one press, once what the server refused in it is corrected', async () => {
  server.begin(at('r1', { running: false, refusal: 'no order is called "main"' }))
  open()
  server.now = at('r1', { running: false, changedRevision: 'corrected' })
  server.saves(at('r2'))
  await press(screen.getByRole('button', { name: /다시 불러오기/ }))
  expect([server.sent, server.held.value.revision]).toEqual([[{ revision: 'corrected', changes: [] }], 'r2'])
})

it('says with the same press why the server does not take in what was corrected', async () => {
  server.begin(at('r1', { running: false, refusal: 'no order is called "main"' }))
  open()
  server.now = at('r1', { running: false, changedRevision: 'corrected' })
  server.next(() => ({ kind: 'turned_down', message: 'line 3' }))
  await press(screen.getByRole('button', { name: /다시 불러오기/ }))
  expect(screen.getAllByRole('alert').some((alert) => alert.textContent?.includes('line 3'))).toBe(true)
})

it('only reads again for somebody who may not change the settings', async () => {
  server.begin(at('r1', { running: false, refusal: 'no order is called "main"' }))
  render(html`<${Scene} mayChange=${false} />`)
  server.now = at('r1', { running: false, changedRevision: 'corrected' })
  await press(screen.getByRole('button', { name: /다시 불러오기/ }))
  expect([server.sent, server.held.value.changedRevision]).toEqual([[], 'corrected'])
})

it('has a corrected file read in by a server that waits for it, before the first order too', async () => {
  server.begin(at('r1', { running: false, changedRevision: 'corrected', orders: [], defaultOrder: null }))
  open()
  server.saves(at('r2', { orders: [], defaultOrder: null }))
  const [readIn] = screen.getAllByRole('button', { name: '지금 불러오기' })
  if (!readIn) throw new Error('nothing to read it in with')
  await press(readIn)
  expect([server.sent, screen.queryByRole('button', { name: '지금 불러오기' })]).toMatchObject([[{ changes: [] }], null])
})

it('saves what is chosen in an open form, and takes the last save back, once a changed file is read in', async () => {
  open()
  server.saves(at('r2', { contextCap: 20_000 }), ['back'])
  await act(() => modelsLine.save(setContextCap(20_000)))
  await openStep('main', 'terra')
  await chooseEffort('high')
  server.next(() => {
    server.now = at('r2', { contextCap: 20_000, changedRevision: 'by-hand' })
    return { kind: 'moved_on' }
  })
  await saveForm()
  const undo = () => within(screen.getByTestId('models-undo')).getByRole('button', { name: /되돌리기/ })
  await press(undo())
  await saveForm()
  expect([server.sent.length, saveButton().getAttribute('aria-disabled')]).toEqual([2, 'true'])

  server.saves(at('r3', { contextCap: 20_000 }))
  const [readAgain] = screen.getAllByRole('button', { name: '다시 불러오기' })
  if (!readAgain) throw new Error('nothing to read again with')
  await act(async () => {
    fireEvent.click(readAgain)
    fireEvent.click(readAgain)
  })
  expect(server.sent).toHaveLength(3)
  server.saves(at('r4', { contextCap: 400_000 }))
  await press(undo())
  server.saves(at('r5', { orders: [makeOrder('main', [sol, { ...terra, effort: 'high' }])] }))
  await saveForm()
  expect([server.sent[3]?.changes, effortSent().at(-1), screen.queryByTestId('models-step-editor')]).toEqual([['back'], 'high', null])
})

it('shows what an Add-on says of its own job', () => {
  server.begin(at('r1', { jobs: [makeJob('quiz/grade', [luna], { description: 'Grades the answer' }), makeJob('quiz/author', [luna])] }))
  open()
  expect(screen.getAllByTestId('models-job').map((row) => row.textContent?.includes('Grades the answer'))).toEqual([true, false])
})

const typeSought = (value: string) => act(async () => { fireEvent.change(screen.getByRole('searchbox'), { target: { value } }) })
const ordersInSight = () => screen.getAllByTestId('models-order').filter(({ hidden }) => !hidden).map(({ dataset }) => dataset.order)

it('shows what has the words that are looked for, also of what is folded away, and leaves open what was open', async () => {
  const scrolled = vi.spyOn(Element.prototype, 'scrollIntoView').mockImplementation(() => {})
  server.begin(at('r1', { services: [makeService('codex', [makeAccount('a', 0), makeAccount('b', 1, { login: 'me@example.com' })], { offers: [makeOffer('terra')] })] }))
  open()
  await openStep('review', 'terra')
  await chooseEffort('high')
  await typeSought('SOL')
  expect(ordersInSight()).toEqual(['main'])
  await typeSought('old')
  expect(ordersInSight()).toEqual(['old'])
  await typeSought('review terra')
  expect(ordersInSight()).toEqual(['review'])
  await typeSought('example.com')
  expect([ordersInSight(), screen.getAllByTestId('models-account').map(({ hidden }) => hidden)]).toEqual([[], [true, false]])

  act(() => goToOrder('review'))
  expect([ordersInSight(), card('review').contains(document.activeElement)]).toEqual([['main', 'review'], true])
  expect(within(editor()).getByRole('radio', { name: 'high' }).getAttribute('aria-checked')).toBe('true')
  scrolled.mockRestore()
})

it('counts a patch among those that use an order, leads to it, and says when a removal leaves it without one', async () => {
  const judged = { id: 'review-loop', name: 'Judge of tool calls', orders: ['old'], followsDefault: false }
  server.begin(at('r1', { patches: [judged, { id: 'panel', name: 'Council', orders: [], followsDefault: true }] }))
  open()
  expect(ordersInSight()).toEqual(['main', 'review', 'old'])
  const patchesOn = (order: string) => within(card(order)).queryAllByRole('link').map((link) => link.getAttribute('href'))
  expect(['main', 'review', 'old'].map(patchesOn)).toEqual([['#/lanes?view=patchbay&patch=panel'], [], ['#/lanes?view=patchbay&patch=review-loop']])
  await typeSought('judge')
  expect(ordersInSight()).toEqual(['old'])

  server.saves(at('r2', { orders: [makeOrder('main', [sol, terra]), makeOrder('review', [terra])], patches: [judged] }))
  await press(within(card('old')).getByRole('button', { name: '「old」 순서 고치기' }))
  await press(screen.getByRole('menuitem', { name: /^삭제/ }))
  expect(server.sent.map(({ changes }) => changes)).toEqual([[{ change: 'remove_order', order: 'old' }]])
  expect(screen.getByTestId('models-undo').textContent).toContain(judged.name)
})

it('opens the Keeper that has the words with Enter, though the card names others first', async () => {
  const scrolled = vi.spyOn(Element.prototype, 'scrollIntoView').mockImplementation(() => {})
  const names = Array.from({ length: 12 }, (_, index) => `keeper-${index}`)
  server.begin(at('r1', { keepers: [...names, 'last'].map((name) => makeKeeper(name, 'main')) }))
  open()
  expect(within(card('main')).queryByRole('button', { name: /^last/ })).toBeNull()
  await typeSought('last')
  await act(async () => { fireEvent.keyDown(screen.getByRole('searchbox'), { key: 'Enter' }) })
  const last = within(card('main')).getByRole('button', { name: /^last/ })
  expect([document.activeElement, screen.getByTestId('models-keeper-reason').getAttribute('aria-label')]).toEqual([last, 'last'])
  scrolled.mockRestore()
})

it('keeps what was found in sight while a person changes it, until other words are typed', async () => {
  open()
  await typeSought('sol')
  await openStep('main', 'sol')
  await pickModel('luna')
  server.saves(at('r2', { orders: [makeOrder('main', [luna, terra]), makeOrder('review', [terra]), makeOrder('old', [sol])] }))
  await saveForm()
  expect(ordersInSight()).toEqual(['main'])
  await typeSought('sol ')
  expect(ordersInSight()).toEqual(['old'])
})
