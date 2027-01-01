import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests, resourceCache, sessionEpoch } from '../../core'
import { registerWorkspaceTargets, selectWorkspace } from '../../core/auth'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import {
  isLaneAddonsRelayUrl,
  laneAddonActionStatusRelayData,
  laneAddonActionStatusRelayUnavailable,
  laneAddonActionStatusVars,
  laneAddonsRelayData,
} from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { AddonWorkshop } from './addon-workshop'
import { libraryOf } from './addon-library'
import { shelfOf } from './addon-shelf'
import { readReceipt, workshopOffer, workshopRuns, type QuestionRequest } from './addon-workshop-model'
import { AddonsTab } from './addons-tab'

const scope = 'external_review_and_submit'
const schema = (permission = scope) => ({
  type: 'object', oneOf: [
    { type: 'object', additionalProperties: false, properties: { kind: { type: 'string', const: 'poll' } } },
    { type: 'object', additionalProperties: false, required: ['kind', 'topic', 'confirm'], properties: {
      kind: { type: 'string', const: 'ask' }, topic: { type: 'string', minLength: 1, maxLength: 100, description: 'How does a pulley work?' },
      confirm: { type: 'string', enum: ['decline', permission] },
    } },
  ],
})
const instance = {
  instance_id: 'studio', incarnation: 'studio', run_id: 'primary', addon_id: 'illustrator', title: 'Illustrator',
  runtime_presence: 'live', stopping: false, phase: { kind: 'attached' }, action_schema: {
    type: 'object', properties: { action: schema() },
  }, revision: 'rev', observation_seq: 4, rows_count: 0,
}
const topic = '달은 왜 한쪽만 보일까?'
const originalFetch = globalThis.fetch
const progress = { schema: 'masc.lane.workshop.v1', kind: 'closed', step: 'result', headline: 'Ready', detail: 'Completed',
  public_url: 'https://example.invalid/test/' }
const row = { lane_id: 'studio/requests', kind: 'value', observed_at: 100, subject_id: 'one',
  fields: { run: 'one', topic, workshop: progress, publication: 'published', dry: false } }
const actionPath = '/api/v1/lane-addons/actions'
const json = (value: unknown, status = 200) => new Response(JSON.stringify(value), { status,
  headers: { 'Content-Type': 'application/json' } })
const envelope = (request: QuestionRequest, state: string, result?: Record<string, unknown>) =>
  ({ ...request, incarnation: request.expected_incarnation, state, result: result ?? null })

let posts: QuestionRequest[]
let instances: Record<string, unknown>[]
let observations: Record<string, unknown>[]
let reads: URLSearchParams[]
let submit: (request: QuestionRequest) => Promise<Response>
let lookup: (request: QuestionRequest) => Promise<Response>
const refresh = vi.fn()

beforeEach(() => {
  resetAuthStateForTests()
  bumpSessionEpoch()
  resourceCache.clearAll()
  authSession.value = makeSignedInSession({ role: 'worker' })
  posts = []
  instances = [instance]
  observations = []
  reads = []
  refresh.mockClear()
  submit = async request => json(envelope(request, 'queued'))
  lookup = async request => json(laneAddonActionStatusRelayData(envelope(request, 'confirmed', { run: 'one', stage: 'opened' })))
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    const target = new URL(url, 'https://example.invalid')
    if (target.pathname.endsWith(actionPath) && init?.method === 'POST') {
      const body = JSON.parse(String(init.body)) as QuestionRequest
      posts.push(body)
      return submit(body)
    }
    const statusVars = laneAddonActionStatusVars(input, init)
    if (statusVars !== null) {
      reads.push(new URLSearchParams({ instance_id: statusVars.instanceId, request_id: statusVars.requestId }))
      const requested = posts.find(body => body.request_id === statusVars.requestId)
      return requested ? lookup(requested) : json(laneAddonActionStatusRelayUnavailable('not found'))
    }
    if (isLaneAddonsRelayUrl(url)) return json(laneAddonsRelayData({ configuration: null, rows: observations,
      coverage: observations.length ? [{ source_id: 'studio', incarnation: 'studio', complete: true }] : [], instances }))
    if (url.endsWith('/asks')) return json({ asks: [] })
    return json({})
  }) as typeof fetch
})

afterEach(() => {
  cleanup()
  resourceCache.clearAll()
  resetAuthStateForTests()
  globalThis.fetch = originalFetch
})

function form(rows: readonly unknown[] = [], permission = scope, enabled = true, coverage?: readonly unknown[]) {
  return html`<${AddonWorkshop} key=${JSON.stringify([sessionEpoch.peek(), permission])}
    enabled=${enabled} unavailable=${null} showSettings=${vi.fn()} instance=${instance}
    offer=${workshopOffer(schema(permission))} epoch=${sessionEpoch.peek()} rows=${rows} coverage=${coverage} refresh=${refresh} />`
}
function review(root: HTMLElement, text = topic) {
  const view = within(root)
  fireEvent.input(view.getByRole('textbox'), { target: { value: text } })
  fireEvent.click(view.getByRole('button', { name: /의뢰 내용 확인/ }))
}
function consent(root: HTMLElement) {
  fireEvent.click(within(root).getByRole('button', { name: /동의하고 의뢰/ }))
}

it('separates an incomplete observation from an empty history and refreshes without a new request', () => {
  const status = { source_id: instance.instance_id, incarnation: instance.instance_id, complete: true }
  const unrelated = { source_id: 'other', incarnation: 'other', complete: false }
  const view = render(form([], scope, true, [unrelated, { ...status, complete: false }]))
  fireEvent.input(view.getByRole('textbox'), { target: { value: topic } })
  fireEvent.click(view.getByRole('button', { name: '작업 목록 다시 불러오기' }))
  expect(refresh).toHaveBeenCalledTimes(1)
  expect(view.getByRole('textbox')).toHaveProperty('value', topic)
  fireEvent.click(view.getByRole('button', { name: /진행 상황/ }))
  for (const coverage of [[{ ...status, complete: false }], [], [status, status], [unrelated]]) {
    view.rerender(form([], scope, true, coverage))
    expect(view.getByText(/목록을 확인하지 못했습니다/)).toBeTruthy()
    expect(view.queryByText(/표시할 작업/)).toBeNull()
  }
  fireEvent.click(view.getByRole('button', { name: '다시 불러오기' }))
  expect(refresh).toHaveBeenCalledTimes(2)
  view.rerender(form([row], scope, true, [{ ...status, complete: false }]))
  expect(view.getByText(/마지막으로 확인한 기록/)).toBeTruthy()
  expect(view.getByText(topic)).toBeTruthy()
  view.rerender(form([], scope, true, [unrelated, status]))
  expect(view.queryByText(/목록을 확인하지 못했습니다/)).toBeNull()
  expect(view.getByText(/표시할 작업 기록이 없습니다/)).toBeTruthy()
  expect(posts).toHaveLength(0)
})

it('labels retained rows during composition, an active request and history until observation completes', async () => {
  const recent = { ...row, fields: { run: 'one', topic,
    workshop: { ...progress, kind: 'checking', step: 'review', headline: 'Reviewing the saved page' } } }
  const snapshot = (complete: boolean) => form([recent], scope, true,
    [{ source_id: instance.instance_id, incarnation: instance.instance_id, complete }])
  submit = async request => json(envelope(request, 'confirmed', { run: 'one' }))
  const view = render(snapshot(false))
  expect(view.getByText(/마지막으로 확인한 기록/)).toBeTruthy()
  expect(view.getByRole('button', { name: '진행 상황' })).toBeTruthy()
  review(view.container)
  consent(view.container)
  await view.findByText('Reviewing the saved page')
  expect(view.getByText(/마지막으로 확인한 기록/)).toBeTruthy()
  fireEvent.click(view.getByRole('button', { name: '진행 상황' }))
  expect(view.getByText(/마지막으로 확인한 기록/)).toBeTruthy()
  expect(view.queryByText(/진행·확인 대기 1건/)).toBeNull()
  view.rerender(snapshot(true))
  expect(view.queryByText(/마지막으로 확인한 기록/)).toBeNull()
  expect(view.getByText(/진행·확인 대기 1건/)).toBeTruthy()
  expect(posts).toHaveLength(1)
})

it('keeps each unfinished question accessible when newer work closes and preserves the full request', async () => {
  const intro = '손잡이가 두 개인 까닭은?'
  const text = intro + '\n\n한쪽만 움직이면 어떻게 되나요?'
  const work = (id: string, observed: number, kind: string, headline: string) => ({
    ...row, subject_id: id, observed_at: observed,
    fields: { run: id, topic: text, workshop: { ...progress, step: 'plan', kind, headline } },
  })
  const first = work('active', 90, 'checking', 'Checking sources')
  const other = work('paused', 80, 'blocked', 'Waiting for a picture')
  const screen = render(form([other, row, first]))
  expect(screen.getAllByText(intro).length).toBe(2)
  expect(screen.queryByText('Ready')).toBeNull()
  const second = screen.getByText(/Waiting for a picture/, { selector: 'summary small' }).closest('summary')!
  expect(second.closest('details')!.parentElement!.closest('details')).toBeNull()
  fireEvent.click(second)
  const sibling = within(second.closest('li')!)
  expect((await sibling.findByRole('region', { name: '진행 상황' })).dataset.state).toBe('blocked')
  const source = sibling.getByText('질문 전체', { selector: 'summary' })
  fireEvent.click(source)
  expect(source.closest('details')!.textContent).toContain(text)
  screen.rerender(form([{ ...other, observed_at: 110 }, first, row]))
  expect(screen.getByRole('status').textContent).toContain('Waiting for a picture')
  expect(screen.getByText('질문 전체', { selector: 'summary' }).closest('details')!.open).toBe(false)
  expect(posts).toHaveLength(0)
})

it('distinguishes otherwise identical progress rows across sorting and a shared ID ending', () => {
  const item = (id: string, at: number, question = topic) => ({
    ...row, subject_id: id, observed_at: at,
    fields: { run: id, topic: question, workshop: { ...progress, step: 'plan', kind: 'checking' } },
  })
  const left = item('left-00000001', 90, topic + '\n계절별로 설명해 주세요.')
  const right = item('right-00000002', 80, topic + '\n위도에 따라 비교해 주세요.')
  const unique = item('third-00000003', 70, '달의 뒷면도 밝아질까?')
  const screen = render(form([left, right, unique]))
  const numbers = () => screen.getAllByText(/작업 번호 ·/).map(n => n.textContent?.trim())
  expect(numbers()).toEqual(['작업 번호 · …00000001', '작업 번호 · …00000002'])
  screen.rerender(form([{ ...right, observed_at: 91 }, left, unique]))
  expect(numbers()).toEqual(['작업 번호 · …00000002', '작업 번호 · …00000001'])
  screen.rerender(form([left, item('other-00000001', 80), unique]))
  expect(numbers()).toEqual(['작업 번호 · left-00000001', '작업 번호 · other-00000001'])
  screen.rerender(form([left, unique]))
  expect(screen.queryByText(/작업 번호 ·/)).toBeNull()
  expect(posts).toHaveLength(0)
})

it('keeps every line of a question in the cost and submission confirmation', () => {
  const original = topic + '\n사례를 포함해 주세요.'
  const page = render(form())
  review(page.container, original)
  expect(page.getByRole('region', { name: '의뢰 확인' }).textContent).toContain(original)
  expect(posts).toHaveLength(0)
})

const library = {
  schema: 'masc.lane.library.v1', origin: 'https://wiki.example',
  items: [{ key: '@studio/gear', title: '기어', en: 'Gear', kind: 'page' },
    { key: 'worm-gear', title: '웜 기어', en: null, kind: 'planned' }],
}
const documents = { kind: 'value', lane_id: 'studio/index', observed_at: 123,
  fields: { pages: 1, planned: 1, library } }

it('keeps widget search on the selected installation and never follows an arbitrary URI', () => {
  expect(libraryOf('other', [documents])).toBeNull()
  expect(libraryOf('studio', [documents, documents])).toBeNull()
  for (const changed of [{ origin: 'javascript:void(0)' }, { origin: 'https://user@wiki.example' },
    { items: [{ ...library.items[0], key: '../elsewhere' }, library.items[1]] },
    { items: [library.items[0], library.items[0]] }]) {
    expect(libraryOf('studio', [{ ...documents, fields: { ...documents.fields, library: { ...library, ...changed } } }])).toBeNull()
  }
})

it('uses a planned title as an editable draft without paying, keeps prior text and navigates to progress', () => {
  const view = render(form([documents, row]))
  fireEvent.input(view.getByRole('textbox'), { target: { value: '다른 질문' } })
  fireEvent.click(view.getByRole('button', { name: '찾아보기' }))
  const search = view.getByRole('searchbox')
  fireEvent.input(search, { target: { value: 'GeAr' } })
  expect(view.getByRole('link', { name: '기어' }).getAttribute('href')).toBe('https://wiki.example/@studio/gear/')
  fireEvent.input(search, { target: { value: '웜' } })
  expect(view.queryByRole('link', { name: '기어' })).toBeNull()
  fireEvent.click(view.getByRole('button', { name: '웜 기어 질문 작성' }))
  expect((view.getByRole('textbox') as HTMLTextAreaElement).value).toBe('웜 기어')
  fireEvent.click(view.getByRole('button', { name: /진행 상황/ }))
  expect(view.getByText(topic)).toBeTruthy()
  fireEvent.click(view.getByRole('button', { name: '새로 만들기' }))
  fireEvent.click(view.getByRole('button', { name: /다른 질문 이어 쓰기/ }))
  expect((view.getByRole('textbox') as HTMLTextAreaElement).value).toBe('다른 질문')
  expect(posts).toHaveLength(0)
})

it('keeps a search and drafts in the same session without restoring the consent step', () => {
  const first = render(form([documents]))
  review(first.container)
  first.unmount()
  const again = render(form([documents]))
  expect((again.getByRole('textbox') as HTMLTextAreaElement).value).toBe(topic)
  expect(again.queryByRole('button', { name: /동의하고 의뢰/ })).toBeNull()
  fireEvent.click(again.getByRole('button', { name: '찾아보기' }))
  fireEvent.input(again.getByRole('searchbox'), { target: { value: 'Gear' } })
  again.unmount()
  const returned = render(form([documents]))
  expect((returned.getByRole('searchbox') as HTMLInputElement).value).toBe('Gear')
  returned.rerender(form([]))
  expect(returned.getByRole('button', { name: '목록 다시 불러오기' })).toBeTruthy()
  expect(returned.queryByRole('textbox')).toBeNull()
  returned.rerender(form([documents]))
  expect(returned.getByText(/이전 목록/)).toBeTruthy()
  expect((returned.getByRole('searchbox') as HTMLInputElement).value).toBe('Gear')
  returned.unmount()
  bumpSessionEpoch()
  const nextSession = render(form([documents]))
  expect((nextSession.getByRole('textbox') as HTMLTextAreaElement).value).toBe('')
  fireEvent.click(nextSession.getByRole('button', { name: '찾아보기' }))
  expect((nextSession.getByRole('searchbox') as HTMLInputElement).value).toBe('')
  expect(posts).toHaveLength(0)
})

const shelf = (items: readonly unknown[]) => ({ kind: 'value', lane_id: 'studio/shelf', observed_at: 123,
  fields: { shelf: { schema: 'masc.lane.workshop.shelf.v1', space: '@studio', items } } })
const publicPage = { key: '@studio/gear', title: '기어', asked: '톱니바퀴', published: true, revised: '2026-11-22' }
const waitingPage = { key: '@studio/moon', run: 'one', title: '달의 한쪽', published: false, work: 'waiting',
  worked_at: Date.UTC(2026, 11, 20) / 1000, headline: '기획안을 골라 주세요' }
const pausedPage = { run: 'long-gone', title: '무지개', published: false, work: 'paused',
  worked_at: Date.UTC(2026, 9, 2) / 1000, headline: '원안을 보관했어요' }

it('lists every page of one\'s own space from the newest, by state, with its page or its work', async () => {
  const view = render(form([documents, row, shelf([pausedPage, publicPage, waitingPage])]))
  fireEvent.click(view.getByRole('button', { name: '내 페이지' }))
  const own = within(view.getByRole('region', { name: '내 페이지' }))
  const titles = () => own.getAllByRole('listitem').map(item => item.querySelector('strong')!.textContent)
  expect(titles()).toEqual(['달의 한쪽', '기어', '무지개'])
  expect(own.getByRole('link', { name: '기어' }).getAttribute('href')).toBe('https://wiki.example/@studio/gear/')
  expect(own.getByText(/톱니바퀴/)).toBeTruthy()
  expect(own.queryByRole('link', { name: '달의 한쪽' })).toBeNull()

  fireEvent.click(own.getByRole('button', { name: /^내 답을 기다림/ }))
  expect(titles()).toEqual(['달의 한쪽'])
  fireEvent.click(own.getByText('작업 기록'))
  await own.findByText('Completed')

  fireEvent.click(own.getByRole('button', { name: /^보류/ }))
  expect(titles()).toEqual(['무지개'])
  expect(own.queryByText('작업 기록')).toBeNull()

  // What a person chose stays chosen as pages leave that state and come to it.
  view.rerender(form([documents, row, shelf([publicPage, waitingPage])]))
  expect(own.queryAllByRole('listitem')).toHaveLength(0)
  expect(own.getByRole('button', { name: /^보류/ }).getAttribute('aria-pressed')).toBe('true')
  view.rerender(form([documents, row, shelf([publicPage, { ...waitingPage, work: 'paused' }])]))
  expect(titles()).toEqual(['달의 한쪽'])
  expect(posts).toHaveLength(0)
})

it('rejects inconsistent worker entries instead of opening the same run for two pages or inventing a date', () => {
  for (const wrong of [
    { ...publicPage, run: waitingPage.run },
    { ...pausedPage, key: '@studio/other', run: waitingPage.run },
    { ...pausedPage, key: waitingPage.key },
    { ...publicPage, run: false }, { ...pausedPage, key: 1 },
    { ...publicPage, revised: '2026-02-29' }, { ...publicPage, revised: '2024-02-30' },
    { ...publicPage, revised: 'yesterday' }, { ...publicPage, worked_at: '0' },
    { ...publicPage, worked_at: Number.MAX_VALUE }, { ...pausedPage, headline: 12 },
  ]) {
    expect(shelfOf('studio', [shelf([waitingPage, wrong])])).toBe('unreadable')
  }
  expect(shelfOf('studio', [{ ...shelf([publicPage]), observed_at: Number.MAX_VALUE }])).toBe('unreadable')
  const view = render(form([documents, row, shelf([waitingPage, { ...publicPage, run: waitingPage.run }])]))
  fireEvent.click(view.getByRole('button', { name: '내 페이지' }))
  const own = within(view.getByRole('region', { name: '내 페이지' }))
  expect(own.queryByRole('listitem')).toBeNull()
  fireEvent.click(own.getByRole('button', { name: '목록 다시 불러오기' }))
  expect(refresh).toHaveBeenCalledTimes(1)

  const leapDay = { ...publicPage, revised: '2024-02-29', worked_at: null, run: null }
  const older = { ...waitingPage, revised: null, worked_at: new Date(2024, 1, 28, 23, 59).getTime() / 1000 }
  view.rerender(form([documents, row, shelf([older, leapDay])]))
  const items = within(view.getByRole('region', { name: '내 페이지' })).getAllByRole('listitem')
  expect(items.map(item => item.querySelector('strong')!.textContent)).toEqual(['기어', '달의 한쪽'])
  expect(within(items[0]!).getByText(/2월 29일/)).toBeTruthy()
  expect(within(items[1]!).getByText(/2월 28일/)).toBeTruthy()
})

it('tells a list it cannot read from a worker that offers none, also to who opens the workshop then', () => {
  for (const wrong of [{ ...waitingPage, work: 'elsewhere' }, { ...waitingPage, work: undefined }, { ...waitingPage, work: null }, { ...publicPage, key: undefined }, publicPage]) {
    expect(shelfOf('studio', [shelf([publicPage, JSON.parse(JSON.stringify(wrong))])])).toBe('unreadable')
  }
  expect(shelfOf('studio', [shelf([{ ...publicPage, work: null }])])).not.toBe('unreadable')
  expect(shelfOf('other', [shelf([publicPage])])).toBeNull()
  const view = render(form([documents]))
  expect(view.queryByRole('button', { name: '내 페이지' })).toBeNull()
  view.unmount()
  const unreadable = render(form([documents, shelf([{ ...waitingPage, work: 'elsewhere' }])]))
  fireEvent.click(unreadable.getByRole('button', { name: '내 페이지' }))
  fireEvent.click(unreadable.getByRole('button', { name: '목록 다시 불러오기' }))
  expect(refresh).toHaveBeenCalledTimes(1)
  unreadable.rerender(form([documents, shelf([publicPage])]))
  expect(unreadable.getByRole('link', { name: '기어' })).toBeTruthy()
})

it('matches an explicit question contract and removes only that branch from the general form', () => {
  expect(workshopOffer(schema('future_scope'))).toBeNull()
  const wrong = schema()
  wrong.oneOf[1]!.required = ['kind', 'topic']
  expect(workshopOffer(wrong)).toBeNull()
  expect(workshopOffer(schema())!.otherActions).toEqual({ type: 'object', oneOf: [schema().oneOf[0]] })
})

it.each([scope, 'external_review_only', 'future_scope'])('does not expose the generic form for an unsupported approval of %s', async permission => {
  const unsupported = schema(permission)
  unsupported.oneOf[1]!.properties.confirm!.enum = [permission]
  instances = [{ ...instance, action_schema: { type: 'object', properties: { action: unsupported } } }]
  const view = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
  await view.findByRole('alert')
  expect(view.queryByTestId('addon-workshop')).toBeNull()
  expect(view.queryByTestId('addon-action-form')).toBeNull()
  expect(posts).toHaveLength(0)
})

it('does not expose the generic form when a named choice is the approval', async () => {
  const again = { type: 'object', additionalProperties: false, required: ['kind', 'confirm'], properties: {
    kind: { type: 'string', const: 'again' },
    confirm: { type: 'string', oneOf: [{ type: 'string', const: scope, title: 'Review and submit' }] },
  } }
  instances = [{ ...instance, action_schema: { type: 'object', properties: { action: again } } }]
  const view = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
  await view.findByRole('alert')
  expect(view.queryByTestId('addon-action-form')).toBeNull()
})

it('keeps a delivery failure visible outside settings while another run owns the only wait', async () => {
  const deadline = Date.UTC(2030, 0, 3) / 1000
  instances = [{ ...instance, rows_count: 1, host_requests: {
    issue: { kind: 'result_delivery_failed', request_id: 'first', detail: 'private output' },
    waiting: [{ request_id: 'second', reason: { reason: 'every_slot_held', until: deadline + 60 } }],
  } }]
  observations = [{ ...row, id: 'waiting', fields: { ...row.fields, publication: null,
    workshop: { schema: progress.schema, kind: 'waiting', step: 'review', headline: 'Waiting', detail: 'Review queued',
      host_request: { request_id: 'second', deadline },
      delivery: { service: 'enabled', page: true, gate: 'passed', review: 'pending', upload: 'pending', publication: 'none' } },
  } }]
  const view = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
  const panel = await view.findByTestId('addon-workshop')
  const warning = await view.findByText(/결과의 전달을 확인하지 못했습니다/)
  expect(warning.closest('details:not([open])')).toBeNull()
  expect(view.container.textContent).not.toContain('private output')
  fireEvent.click(within(panel).getByRole('button', { name: /진행 상황/ }))
  expect(await within(panel).findByText(/기한 안에 답을 받기 어렵습니다/)).toBeTruthy()
  expect(posts).toEqual([])
})

it('requires an explicit confirmation on the real Add-ons tab and reads the same receipt after admission', async () => {
  const view = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
  const panel = await view.findByTestId('addon-workshop')
  review(panel)
  expect(posts).toHaveLength(0)
  fireEvent.click(within(panel).getByRole('button', { name: /돌아가서 수정/ }))
  expect((within(panel).getByRole('textbox') as HTMLTextAreaElement).value).toBe(topic)
  review(panel)
  consent(panel)
  await waitFor(() => expect(reads).toHaveLength(1))
  expect(posts).toHaveLength(1)
  const request = posts[0]!
  expect(request.action).toEqual({ kind: 'ask', topic, confirm: scope })
  expect(request.expected_incarnation).toBe(instance.incarnation)
  expect(Object.fromEntries(reads[0]!)).toEqual({ instance_id: request.instance_id, request_id: request.request_id })
})

it('opens the matching workshop when a rack also contains an unrelated active worker', async () => {
  instances.unshift({ ...instance, instance_id: 'notes', incarnation: 'notes', addon_id: 'notes', title: 'Notes', action_schema: null })
  const view = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
  const shortcuts = await view.findByRole('region', { name: '질문으로 시작하기' })
  const choices = within(shortcuts).getAllByRole('button')
  expect(choices).toHaveLength(1)
  fireEvent.click(choices[0]!)
  const panel = await view.findByTestId('addon-workshop')
  expect(posts).toEqual([])
  review(panel)
  consent(panel)
  await waitFor(() => expect(posts[0]?.instance_id).toBe(instance.instance_id))
})

it.each(['accepted only', 'runtime error', 'contradiction'])('looks up the original question after %s', async problem => {
  submit = async request => {
    const reply = envelope(request, 'confirmed', { run: 'one' })
    if (problem === 'runtime error') return json({ error: 'runtime failed' }, 400)
    if (problem === 'accepted only') return json(reply, 202)
    return json({ ...reply, ok: false })
  }
  const page = render(form())
  review(page.container)
  consent(page.container)
  await waitFor(() => expect(refresh).toHaveBeenCalled())
  expect(posts).toHaveLength(1)
  expect(reads.map(q => q.get('request_id'))).toEqual([posts[0]!.request_id])
})

it('uses the original request following a lost POST response and a trip away from the screen', async () => {
  let resolve!: (response: Response) => void
  submit = () => new Promise(done => { resolve = done })
  const page = render(form())
  review(page.container)
  consent(page.container)
  await waitFor(() => expect(posts).toHaveLength(1))
  page.unmount()
  const other = render(form([], 'external_review_only'))
  expect(other.getByRole('textbox')).toBeDefined()
  other.unmount()
  await act(async () => { resolve(json({}, 503)) })
  const back = render(form())
  await waitFor(() => expect(refresh).toHaveBeenCalled())
  expect(reads[0]!.get('request_id')).toBe(posts[0]!.request_id)
  expect(posts).toHaveLength(1)
  back.unmount()
  act(() => { bumpSessionEpoch() })
  expect(render(form()).getByRole('textbox')).toBeDefined()
})

it('keeps unknown outcomes accessible, reconciles only matching closed work and avoids a duplicate submission', async () => {
  submit = async request => json(envelope(request, 'outcome_unknown', { run: 'one' }))
  const page = render(form())
  review(page.container)
  consent(page.container)
  fireEvent.click(await page.findByRole('button', { name: '새 질문' }))
  review(page.container, topic.normalize('NFD'))
  consent(page.container)
  expect(posts).toHaveLength(1)
  expect(page.queryByRole('link')).toBeNull()
  page.rerender(form([row]))
  expect(page.getByRole('link').getAttribute('href')).toBe(progress.public_url)
  fireEvent.click(page.getByRole('button', { name: '새 질문' }))
  review(page.container, '회전 방향은?')
  consent(page.container)
  await waitFor(() => expect(posts).toHaveLength(2))
})

it('keeps the same local work inspectable without reconciling an unreadable submission', async () => {
  const broken = { ...row, fields: { ...row.fields, workshop: { ...progress, delivery: { upload: 'invalid' } } } }
  submit = async request => json(envelope(request, 'confirmed', { run: 'one' }))
  const view = render(form([broken]))
  review(view.container)
  consent(view.container)
  await view.findByText(/제출 범위를 확인할 수 없습니다/)
  expect(view.getByText(/업로드·게시 상태를 읽지 못했습니다/)).toBeTruthy()
  expect(view.getByText(/서버 기록과 대조할 작업 번호/).closest('details')?.textContent).toContain('one')
  expect(view.queryByRole('link')).toBeNull()
  const original = posts[0]!.request_id
  fireEvent.click(view.getByRole('button', { name: '새 질문' }))
  review(view.container)
  consent(view.container)
  expect(posts).toHaveLength(1)
  expect(view.getByText(original)).toBeTruthy()
  fireEvent.click(view.getByRole('button', { name: '진행 상황' }))
  expect(view.getByText(/업로드·게시 상태를 읽지 못했습니다/)).toBeTruthy()
  expect(posts).toHaveLength(1)
})

it('does not resolve an unknown receipt with another topic on the same run', async () => {
  submit = async request => json(envelope(request, 'outcome_unknown', { run: 'one' }))
  const page = render(form([{ ...row, fields: { ...row.fields, topic: 'another question' } }]))
  review(page.container)
  consent(page.container)
  fireEvent.click(await page.findByRole('button', { name: '새 질문' }))
  review(page.container)
  consent(page.container)
  expect(posts).toHaveLength(1)
  expect(page.queryByRole('link')).toBeNull()
  page.rerender(form([{ ...row, fields: { ...row.fields, topic: topic.normalize('NFD') } }]))
  expect(page.getByRole('link').getAttribute('href')).toBe(progress.public_url)
})

it('keeps a review-only question open when a live publication contradicts its scope', async () => {
  submit = async request => json(envelope(request, 'confirmed', { run: 'one' }))
  const page = render(form([row], 'external_review_only'))
  review(page.container)
  consent(page.container)
  fireEvent.click(await page.findByRole('button', { name: '새 질문' }))
  review(page.container)
  consent(page.container)
  expect(posts).toHaveLength(1)
  expect(page.queryByRole('link')).toBeNull()
  const request = posts[0]!
  const archived = { ...row.fields, stage: 'filed' }
  expect(readReceipt(envelope(request, 'confirmed', archived), request).state).toBe('unverified')
  const local = { ...archived, dry: true, publication: 'not_submitted' }
  expect(readReceipt(envelope(request, 'confirmed', local), request))
    .toMatchObject({ state: 'confirmed', archived: { href: null } })
  expect(readReceipt(envelope(request, 'confirmed', { ...local, topic: 'other' }), request).state).toBe('unverified')
})

it('does not reuse an old confirmation for a changed submission scope', async () => {
  const page = render(form())
  review(page.container)
  page.rerender(form([], 'external_review_only'))
  expect(page.getByRole('textbox')).toBeDefined()
  expect(posts).toHaveLength(0)
  review(page.container)
  consent(page.container)
  await waitFor(() => expect(posts[0]?.action.confirm).toBe('external_review_only'))
})

it('keeps looking up the original question when a refusal includes success or an opened run', async () => {
  submit = async request => json(envelope(request, 'failed_before_effect', { success: true, refused: 'scope_changed' }))
  lookup = async request => json(laneAddonActionStatusRelayData(envelope(request, 'failed_before_effect', { run: 'one' })))
  const page = render(form())
  review(page.container)
  consent(page.container)
  await waitFor(() => expect(reads.length).toBeGreaterThan(0))
  page.unmount()
  const back = render(form())
  await waitFor(() => expect(reads.length).toBeGreaterThan(1))
  expect(reads.every(query => query.get('request_id') === posts[0]!.request_id)).toBe(true)
  expect(back.queryByRole('button', { name: '다시 확인하기' })).toBeNull()
  expect(posts).toHaveLength(1)
})

it('recovers the rejected question without discarding a new draft or confusing request IDs', async () => {
  submit = async () => json({}, 503)
  lookup = async () => json(laneAddonActionStatusRelayUnavailable('not found'))
  const page = render(form())
  review(page.container)
  consent(page.container)
  fireEvent.click(await page.findByRole('button', { name: '새 질문' }))
  const draft = '자동차의 차동 기어는 어떻게 작동할까?'
  fireEvent.input(page.getByRole('textbox'), { target: { value: draft } })
  lookup = async request => json(laneAddonActionStatusRelayData(envelope(request, 'failed_before_effect', { refused: 'scope_changed' })))
  fireEvent.click(page.getByRole('button', { name: /기존 요청 확인/ }))
  fireEvent.click(await page.findByRole('button', { name: '다시 확인하기' }))
  expect((page.getByRole('textbox') as HTMLTextAreaElement).value).toBe(topic)
  fireEvent.click(page.getByRole('button', { name: /다른 질문 이어 쓰기/ }))
  expect((page.getByRole('textbox') as HTMLTextAreaElement).value).toBe(draft)
  expect(posts).toHaveLength(1)
})

it('loads an editable example only on an empty form and leaves the cost decision to the user', () => {
  const page = render(form())
  fireEvent.click(page.getByRole('button', { name: '예시 질문 넣기' }))
  const input = page.getByRole('textbox') as HTMLTextAreaElement
  expect(input.value).toBe('How does a pulley work?')
  expect(document.activeElement).toBe(input)
  expect(page.queryByRole('button', { name: '예시 질문 넣기' })).toBeNull()
  expect(posts).toEqual([])
})

it('returns to the unsent draft after inspecting more than one refused receipt', async () => {
  submit = async () => json({}, 503)
  lookup = async () => json(laneAddonActionStatusRelayUnavailable('not found'))
  const page = render(form())
  const questions = ['first', 'second']
  for (const question of questions) {
    review(page.container, question)
    consent(page.container)
    fireEvent.click(await page.findByRole('button', { name: '새 질문' }))
  }
  fireEvent.input(page.getByRole('textbox'), { target: { value: 'not yet sent' } })
  lookup = async request => json(laneAddonActionStatusRelayData(envelope(request, 'failed_before_effect', { refused: 'scope_changed' })))
  for (const question of questions) {
    fireEvent.click(page.getByRole('button', { name: new RegExp(`^${question}.*기존 요청 확인`) }))
    fireEvent.click(await page.findByRole('button', { name: '다시 확인하기' }))
    expect((page.getByRole('textbox') as HTMLTextAreaElement).value).toBe(question)
  }
  fireEvent.click(page.getByRole('button', { name: /다른 질문 이어 쓰기.*not yet sent/ }))
  expect((page.getByRole('textbox') as HTMLTextAreaElement).value).toBe('not yet sent')
  expect(posts.map(item => item.action.topic)).toEqual(questions)
})

it('keeps the active workspace receipt when adding a different target and drops it when the endpoint moves', async () => {
  const team = { id: 'team', label: 'Team', baseUrl: '/work/team' }
  registerWorkspaceTargets([{ id: 'default', label: 'Default' }, team])
  selectWorkspace(team.id)
  submit = async () => json({}, 503)
  lookup = async () => json(laneAddonActionStatusRelayUnavailable('not found'))
  const page = render(form())
  review(page.container)
  consent(page.container)
  await waitFor(() => expect(reads.length).toBeGreaterThan(0))
  page.unmount()
  registerWorkspaceTargets([team, { id: 'other', label: 'Other' }])
  const back = render(form())
  expect(back.queryByRole('textbox')).toBeNull()
  await waitFor(() => expect(reads.length).toBeGreaterThan(1))
  expect(reads.every(query => query.get('request_id') === posts[0]!.request_id)).toBe(true)
  back.unmount()
  registerWorkspaceTargets([{ ...team, baseUrl: '/work/new' }])
  expect(render(form()).getByRole('textbox')).toBeDefined()
  expect(posts).toHaveLength(1)
})

it('presents a failed check before its upload, including after a receipt is archived', () => {
  const request: QuestionRequest = { instance_id: 'studio', expected_incarnation: 'studio',
    request_id: 'unique', action: { kind: 'ask', topic, confirm: 'external_review_and_submit' } }
  const workshop = { ...progress, headline: 'Upload received', detail: 'Overlapping captions' }
  const fields = { ...row.fields, status: 'gate-fail', publication: 'uploaded', workshop }
  const shown = workshopRuns('studio', [{ ...row, fields }])[0]!.progress
  expect(shown.failed).toBe(true)
  expect(shown.headline).not.toBe(workshop.headline)
  expect(shown.detail).toContain(workshop.detail)
  expect(shown.href).toBeNull()
  const saved = readReceipt(envelope(request, 'confirmed', { ...fields, stage: 'filed' }), request)
  expect(saved.state === 'confirmed' && saved.archived).toEqual(shown)
  const conflict = { ...fields, status: 'review-fail', publication: 'published' }
  expect(workshopRuns('studio', [{ ...row, fields: conflict }])[0]!.progress.href).toBeNull()
  const repaired = { ...row, observed_at: 120, fields: { ...row.fields, status: 'ok' } }
  expect(workshopRuns('studio', [{ ...row, fields }, repaired])).toEqual([])
  const latest = workshopRuns('studio', [repaired])[0]!.progress
  expect(latest.failed).toBe(false)
  expect(latest.href).toBe(progress.public_url)
})

it('shows an unreadable delivery without hiding the worker headline', () => {
  const fields = {
    ...row.fields, status: 'review-fail', publication: 'uploaded',
    workshop: { ...progress, headline: 'Worker delivery headline', delivery: { upload: 'rejected' } },
  }
  const observation = { ...row, fields }
  const shown = workshopRuns('studio', [observation])[0]!.progress
  expect(shown.deliveryUnreadable).toBe(true)
  expect(shown.href).toBeNull()
  expect(shown.detail).toContain('Worker delivery headline')
  const active = { ...observation, fields: { ...fields,
    workshop: { ...fields.workshop, step: 'review', kind: 'checking' },
  } }
  const view = render(form([active]))
  expect(view.getByText('업로드·게시 상태를 읽지 못했습니다.')).toBeDefined()
})

it.each(['confirmed', 'outcome_unknown'] as const)('checks delivery scope even if a %s receipt cannot render progress', state => {
  const request: QuestionRequest = { instance_id: 'studio', expected_incarnation: 'studio',
    request_id: 'unique', action: { kind: 'ask', topic, confirm: 'external_review_only' } }
  for (const delivery of [{ service: 'enabled' }, { upload: 'unconfirmed' }, { publication: 'published' }, null, {}]) {
    const result = { run: 'one', dry: true, workshop: { delivery } }
    expect(readReceipt(envelope(request, state, result), request).state).toBe('unverified')
  }
  expect(readReceipt(envelope(request, state, { run: 'one' }), request).state)
    .toBe(state === 'confirmed' ? 'confirmed' : 'unknown')
})

it('never adopts an unrelated or ambiguous observation or an unconfirmed job link', () => {
  expect(workshopRuns('other', [row])).toEqual([])
  expect(workshopRuns('studio', [row, row])).toEqual([])
  expect(workshopRuns('studio', [{ ...row, subject_id: 'two' }])).toEqual([])
  expect(workshopRuns('studio', [row])[0]!.progress.href).toBe(progress.public_url)
  for (const fields of [{ ...row.fields, dry: true }, { ...row.fields, dry: undefined }, { ...row.fields, publication: 'uploaded' },
    { ...row.fields, workshop: { ...progress, public_url: 'javascript:alert(0)' } }]) {
    expect(workshopRuns('studio', [{ ...row, fields }])[0]!.progress.href).toBeNull()
  }
  const request: QuestionRequest = { instance_id: 'studio', expected_incarnation: 'studio',
    request_id: 'unique', action: { kind: 'ask', topic, confirm: scope } }
  const valid = envelope(request, 'confirmed', { run: 'one' })
  for (const changes of [{ request_id: 'another' }, { incarnation: 'old' }, { instance_id: 'other' },
    { error: 'failed' }, { success: false }, { ok: false }, { state: 'queued' },
    { result: { run: 'one', request_id: 'other' } }, { result: { run: 'one', reused: 'false' } },
    { result: { run: ' one' } }, { result: { run: 'one', refused: 'scope_changed' } },
    { result: { run: 'one', ok: false } }, { result: { run: 'one', error: 'failed' } },
    { state: 'new-state' }, { action: { ...request.action, topic: 'something else' } }, { result: {} }]) {
    expect(readReceipt({ ...valid, ...changes }, request).state).toBe('unverified')
  }
})
