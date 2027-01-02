import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests, resourceCache } from '../../core'
import { selectWorkspace } from '../../core/auth'
import { html } from '../../lib/html'
import { designBoardPath, designDraftLink, designProjectLink, keeperPath } from '../../routes/paths'
import { navigate, resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { aDraft, designStudio, type KeptDesign } from '../../test-support/design-worker'
import { graphqlOperation } from '../../test-support/graphql-request'
import { chatFrame, chatResponse, runStarted } from '../../test-support/keeper-run-frames'
import { isKeepersRosterGqlUrl, makeKeepersRosterGqlEnvelope } from '../../test-support/keepers-graphql'
import { isLaneAddonsRelayUrl } from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { enqueueKeeperChat } from '../keepers/chat-submit'
import { readLaneAddons } from '../runtime/addon-address'
import { DesignBoard } from './design-board'

const goalId = 'league-2027'
const title = '주말 리그'
const brief = '다음 경기의 장소와 중계를 보여 주세요.'
const press = async (name: string) => fireEvent.click(await screen.findByRole('button', { name }))
const text = () => screen.getByRole<HTMLTextAreaElement>('textbox', { name: /어떤 화면/ })
const goal = () => screen.getByRole<HTMLSelectElement>('combobox', { name: /관련 Goal/ })
const keeper = () => screen.getByRole<HTMLSelectElement>('combobox', { name: '받는 Keeper' })
const send = () => screen.getByRole<HTMLButtonElement>('button', { name: '요청 보내기' })
const choose = (picker: HTMLSelectElement, value: string) => fireEvent.change(picker, { target: { value } })
const write = (value: string) => fireEvent.input(text(), { target: { value } })
const linked = {
  __typename: 'GoalsSnapshot', pendingApprovalsTotal: 0,
  goals: [{
    id: btoa('Goal:' + goalId), goalId, title, phase: { kind: 'EXECUTING', resumePhase: null },
    updatedAt: '2026-12-27T09:00:00Z', linkedTaskSummary: {
      __typename: 'GoalLinkedTasksCounted', total: 3, done: 1, awaitingVerification: 0, keeperNames: ['court', 'private', 'gone'],
    },
    pendingApprovalCount: 0,
  }],
}

let installation: string
let studio: ReturnType<typeof designStudio>
let serial = 0
let goals: unknown
let roster: Record<string, unknown>[]
let reads: string[]
let messages: Record<string, unknown>[]
let answer: (body: Record<string, unknown>) => Response

beforeEach(() => {
  installation = 'brief-' + ++serial
  studio = designStudio({ installation, designs: [] })
  goals = linked
  roster = [
    { name: 'artist', ownership: 'operator' }, { name: 'court', ownership: 'operator' },
    { name: 'private', ownership: { kind: 'person', owner_account_id: 'another' } },
  ]
  reads = []
  messages = []
  authSession.value = makeSignedInSession()
  answer = body => chatResponse([chatFrame(runStarted({ operationId: String(body.request_id), state: 'Queued', queuedCount: 1 }))])
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (isLaneAddonsRelayUrl(url)) return Response.json(studio.addons())
    if (graphqlOperation(input, init) === 'PulseGoalsQuery') {
      reads.push('goals')
      return Response.json({ data: { goals } })
    }
    if (isKeepersRosterGqlUrl(url, init)) {
      reads.push('keepers')
      return Response.json(makeKeepersRosterGqlEnvelope({ keepers: roster }))
    }
    if (new URL(url, 'https://dashboard.invalid').pathname === '/api/v1/keepers/chat/stream') {
      const body = JSON.parse(String(init?.body)) as Record<string, unknown>
      messages.push(body)
      return answer(body)
    }
    return await studio.fetch(url, init) ?? Response.json({})
  }))
})

afterEach(() => {
  cleanup()
  resourceCache.clearAll()
  resetRouterForTests()
  resetAuthStateForTests()
  vi.unstubAllGlobals()
})

function open(link = designBoardPath(installation)) {
  resetRouterForTests(link)
  render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${installation} />`)
}

async function start() {
  open()
  await press('새 디자인 요청')
  await screen.findByRole('option', { name: 'artist' })
}

it('starts on an empty board with no Goal and no draft, and sends only after choosing a recipient', async () => {
  open()
  await screen.findByText('기다리는 물음이 없습니다.')
  expect(reads).toEqual([])
  expect(screen.queryByRole('textbox')).toBeNull()
  await press('새 디자인 요청')
  await screen.findByRole('option', { name: 'artist' })
  expect(keeper().value).toBe('')
  write(brief)
  expect(send().disabled).toBe(true)
  choose(keeper(), 'artist')
  write('   ')
  expect(send().disabled).toBe(true)
  write(brief)
  expect(messages).toHaveLength(0)
  const button = send()
  fireEvent.click(button)
  fireEvent.click(button)
  await screen.findByText(/서버가 접수했습니다/)
  expect(messages).toHaveLength(1)
  expect(messages[0]).toMatchObject({ name: 'artist', message: expect.stringContaining(brief) })
  expect(messages[0]?.message).not.toContain(goalId)
  expect(messages[0]).not.toHaveProperty('admission_intent')
  expect(screen.getByRole('link', { name: '대화 보기' }).getAttribute('href')).toBe('#' + keeperPath('artist', 'chat'))
  expect(studio.calls.every(call => call.kind === 'board')).toBe(true)
  expect(studio.answers).toHaveLength(0)
})

it('keeps a component request, its recipient and the receipt apart from the new screen', async () => {
  await start()
  write(brief)
  choose(keeper(), 'court')
  await press('기본 컴포넌트')
  const prompt = '카드와 복사 버튼의 완료 상태'
  expect(keeper().value).toBe('')
  expect(send().disabled).toBe(true)
  fireEvent.input(screen.getByRole('textbox', { name: /어떤 컴포넌트/ }), { target: { value: prompt } })
  choose(keeper(), 'artist')
  await press('새 화면')
  expect(text().value).toBe(brief)
  expect(keeper().value).toBe('court')
  await press('기본 컴포넌트')
  expect(messages).toEqual([])
  fireEvent.click(send())
  await screen.findByText(/서버가 접수했습니다/)
  expect(messages).toHaveLength(1)
  expect(messages[0]?.name).toBe('artist')
  for (const instruction of [prompt, 'foundation', 'parts', '견본']) expect(messages[0]?.message).toContain(instruction)
  expect(messages[0]?.message).not.toContain(brief)
  await press('새 화면')
  expect(text().value).toBe(brief)
  await press('기본 컴포넌트')
  await screen.findByText(/서버가 접수했습니다/)
  expect(messages).toHaveLength(1)
})

it('keeps reference attachments separate between a new screen and basic components', async () => {
  await start()
  write(brief)
  choose(keeper(), 'court')
  await press('참고 화면 붙이기')
  fireEvent.input(screen.getByLabelText('원본 링크'), { target: { value: 'https://example.org/screen' } })
  await press('가져오기')
  await screen.findByRole('button', { name: '참고 화면 변경' })
  expect(screen.getByRole('link', { name: '원본 열기' }).getAttribute('href')).toBe('https://example.org/screen')

  await press('참고 화면 변경')
  expect(screen.getByRole('group', { name: '참고 화면 가져오기' })).toBeTruthy()
  await press('기본 컴포넌트')
  expect(screen.queryByRole('group', { name: '참고 화면 가져오기' })).toBeNull()
  expect(screen.getByRole('button', { name: '참고 화면 붙이기' }).getAttribute('aria-expanded')).toBe('false')
  expect(screen.queryByRole('link', { name: '원본 열기' })).toBeNull()

  fireEvent.input(screen.getByRole('textbox', { name: /어떤 컴포넌트/ }), { target: { value: '버튼 견본' } })
  choose(keeper(), 'artist')
  await press('참고 화면 붙이기')
  expect(screen.getByLabelText<HTMLInputElement>('원본 링크').value).toBe('')
  fireEvent.input(screen.getByLabelText('원본 링크'), { target: { value: 'https://example.org/parts' } })
  await press('가져오기')
  await screen.findByRole('button', { name: '참고 화면 변경' })
  expect(screen.getByRole('link', { name: '원본 열기' }).getAttribute('href')).toBe('https://example.org/parts')

  await press('새 화면')
  expect(screen.getByRole('link', { name: '원본 열기' }).getAttribute('href')).toBe('https://example.org/screen')

  await press('기본 컴포넌트')
  fireEvent.click(send())
  await screen.findByText(/서버가 접수했습니다/)
  expect(messages).toHaveLength(1)
  expect(messages[0]?.name).toBe('artist')
  expect(messages[0]?.message).toContain('https://example.org/parts')
  expect(messages[0]?.message).not.toContain('https://example.org/screen')
})

it('opens the existing revision on an explicit version and sends only its selected notes to the owner', async () => {
  const pin = { id: 2, draft: 1, frame: '390', at: 1, say: '버튼 위치', x: 24, y: 45 }
  studio = designStudio({ installation, designs: [{
    design: 'poster', owner: 'artist', frames: ['390'], brief: '봄 소식', drafts: [aDraft(3, []), aDraft(1, [])],
    rounds: [], pins: [pin, { ...pin, id: 3, draft: 3, say: '다른 시안 메모' }],
  }] })
  await start()
  choose(keeper(), 'court')
  await press('기존 시안 변경')
  expect(screen.queryByRole('button', { name: '수정 요청 보내기' })).toBeNull()
  choose(screen.getByRole<HTMLSelectElement>('combobox', { name: '디자인' }), 'poster')
  await screen.findByRole('option', { name: '시안 1' })
  const select = () => screen.getByRole<HTMLSelectElement>('combobox', { name: '기준 시안' })
  expect(select().value).toBe('')
  choose(select(), '1')
  expect(screen.getByRole('link', { name: '시안 1 보기' }).getAttribute('href'))
    .toBe('#' + designDraftLink(installation, 'poster', 1))
  expect(screen.queryByText(/다른 시안 메모/)).toBeNull()
  const edit = '검색 아래에 놓아 주세요.'
  fireEvent.input(screen.getByLabelText('수정할 내용'), { target: { value: edit } })
  const share = () => screen.getByRole<HTMLButtonElement>('button', { name: '수정 요청 보내기' })
  expect(keeper().value).toBe('')
  expect(share().disabled).toBe(true)
  fireEvent.click(share())
  expect(messages).toEqual([])
  await waitFor(() => expect(screen.getByRole<HTMLOptionElement>('option', { name: /artist/ }).disabled).toBe(false))
  choose(keeper(), 'artist')
  expect(share().disabled).toBe(false)
  choose(select(), '3')
  expect(screen.getByRole<HTMLTextAreaElement>('textbox').value).toBe('')
  expect(keeper().value).toBe('')
  expect(share().disabled).toBe(true)
  choose(select(), '1')
  await press('요청 접기')
  await press('새 디자인 요청')
  expect(screen.getByRole<HTMLTextAreaElement>('textbox').value).toBe(edit)
  expect(keeper().value).toBe('artist')
  expect(messages).toEqual([])
  await press('수정 요청 보내기')
  await screen.findByText(/서버가 접수했습니다/)
  expect(messages).toHaveLength(1)
  expect(messages[0]?.name).toBe('artist')
  for (const included of ['poster/1', edit, pin.say]) expect(messages[0]?.message).toContain(included)
  expect(messages[0]?.message).not.toContain('다른 시안 메모')
  expect(studio.answers).toEqual([])
})

const project = '동네 빵집'
const inProject = (design: string, readers?: readonly string[]): KeptDesign =>
  ({ design, project, owner: 'artist', readers, frames: ['390'], brief: '봄 소식', drafts: [aDraft(1, [])], rounds: [] })
const go = (link: string) => { act(() => { navigate(link) }) }
const isToldOf = (name: string) => screen.queryAllByRole('status').some(said => said.textContent?.includes(name))
const unheard = () => Response.json({ status: 'unconfirmed' })

it('tells the Keeper to go on from a project when it is asked there, and keeps that brief apart from the others', async () => {
  studio = designStudio({ installation, designs: [inProject('poster')] })
  open(designProjectLink(installation, project))
  await press('새 디자인 요청')
  await screen.findByRole('option', { name: 'artist' })
  write(brief)
  choose(keeper(), 'artist')
  go(designBoardPath(installation))
  await press('새 디자인 요청')
  expect(text().value).toBe('')

  go(designProjectLink(installation, project))
  await press('새 디자인 요청')
  expect(text().value).toBe(brief)
  fireEvent.click(send())
  await screen.findByText(/서버가 접수했습니다/)
  expect(messages).toHaveLength(1)
  for (const part of [brief, 'design_read ' + JSON.stringify({ project })]) expect(messages[0]?.message).toContain(part)
})

it('lets a Keeper in to all that a project has before it is asked to draw there, and asks nothing where that fails', async () => {
  const designs = [inProject('poster'), inProject('leaflet', ['court'])]
  const cannot = { status: 'failed_before_effect', result: { code: 'unavailable', message: '저장하지 못했습니다.' } }
  let fails = true
  studio = designStudio({ installation, designs, between: (_, body) =>
    fails && JSON.stringify(body).includes('"kind":"let_in"') ? Promise.resolve(Response.json(cannot)) : undefined })
  const inside = () => designs.map(({ readers = [] }) => readers.includes('court'))
  const then: boolean[][] = []
  const accept = answer
  answer = body => { then.push(inside()); return messages.length === 1 ? chatResponse([]) : accept(body) }

  open(designProjectLink(installation, project))
  await press('새 디자인 요청')
  await screen.findByRole('option', { name: 'artist' })
  write(brief)
  choose(keeper(), 'artist')
  expect(isToldOf('artist')).toBe(false)
  choose(keeper(), 'court')
  expect(isToldOf('court')).toBe(true)
  fireEvent.click(send())
  expect((await screen.findByRole('alert')).textContent).toContain(cannot.result.message)
  expect([messages.length, inside()]).toEqual([0, [false, true]])
  expect(text().value).toBe(brief)

  fails = false
  fireEvent.click(send())
  const again = await screen.findByRole('button', { name: '같은 요청 다시 보내기' })
  expect(then).toEqual([[true, true]])
  expect(isToldOf('court')).toBe(true)
  fireEvent.click(again)
  await screen.findByText(/서버가 접수했습니다/)
  expect(messages).toMatchObject([{ name: 'court' }, { name: 'court' }])
})

it('tells of a Keeper that came in once that can be read, where nothing was heard of it and nothing was sent', async () => {
  studio = designStudio({ installation, designs: [inProject('poster'), inProject('leaflet')] })
  const does = studio.fetch.bind(studio)
  let isHeard = true
  vi.spyOn(studio, 'fetch').mockImplementation(async (url, init) => {
    if (String(init?.body).includes('"kind":"let_in"')) isHeard = false
    const done = await does(url, init)
    return isHeard || done === undefined ? done : unheard()
  })
  open(designProjectLink(installation, project))
  await press('새 디자인 요청')
  await screen.findByRole('option', { name: 'artist' })
  write(brief)
  choose(keeper(), 'court')
  fireEvent.click(send())
  await waitFor(() => expect(screen.getAllByRole('alert').some(said => said.textContent?.includes('court'))).toBe(true))
  expect(messages).toEqual([])
  // Nobody knows who is inside by now, so whoever is asked would be let in.
  choose(keeper(), 'artist')
  expect([isToldOf('artist'), isToldOf('court')]).toEqual([true, false])

  isHeard = true
  await press('다시 읽기')
  await waitFor(() => expect([isToldOf('artist'), isToldOf('court')]).toEqual([false, true]))
  expect(text().value).toBe(brief)
})

it('lets a Keeper in where a project could not be read again, and still asks the personal one that was there', async () => {
  roster.push({ name: 'mine', ownership: { kind: 'person', owner_account_id: makeSignedInSession().accountId } })
  const designs = [inProject('poster', ['court', 'mine'])]
  let isDown = false
  studio = designStudio({ installation, designs, between: (_, body) =>
    isDown && JSON.stringify(body).includes('"kind":"project"') ? Promise.resolve(unheard()) : undefined })
  open(designProjectLink(installation, project))
  await screen.findByRole('button', { name: '새 디자인 요청' })
  go(designBoardPath(installation))
  designs.push(inProject('leaflet'))
  isDown = true
  go(designProjectLink(installation, project))
  await screen.findByRole('button', { name: '다시 읽기' })
  await press('새 디자인 요청')
  await screen.findByRole('option', { name: 'court' })
  write(brief)
  choose(keeper(), 'mine')
  expect([send().disabled, isToldOf('mine')]).toEqual([false, false])
  choose(keeper(), 'court')
  expect(isToldOf('court')).toBe(true)
  fireEvent.click(send())
  await screen.findByText(/서버가 접수했습니다/)
  expect(designs.map(({ readers }) => readers)).toEqual([['court', 'mine'], ['court']])
})

it('offers accessible Goal assignees first, keeps other designers available and asks for a new choice', async () => {
  studio = designStudio({ installation, designs: [{
    design: 'poster', owner: 'artist', frames: ['390'], brief: '봄 소식', drafts: [aDraft(1, [])], rounds: [],
  }] })
  await start()
  await screen.findByRole('option', { name: /주말 리그/ })
  write(brief)
  choose(keeper(), 'artist')
  choose(goal(), goalId)
  expect(keeper().value).toBe('')
  expect(send().disabled).toBe(true)
  expect(Array.from(keeper().options, option => option.value)).toEqual(['', 'court', 'artist'])
  expect(screen.getByRole('link', { name: /Goal 보기/ }).getAttribute('href')).toBe('#/work/goals/' + goalId)
  choose(keeper(), 'court')
  fireEvent.click(send())
  await screen.findByText(/서버가 접수했습니다/)
  expect(messages).toHaveLength(1)
  expect(messages[0]?.name).toBe('court')
  for (const part of [goalId, title, brief]) expect(messages[0]?.message).toContain(part)
  expect(studio.calls.every(call => call.kind === 'board')).toBe(true)
})

it.each([
  { __typename: 'GoalLinkedTasksUncounted', detail: 'tasks offline' },
  { __typename: 'GoalLinkedTasksCounted', total: 3, done: 1, awaitingVerification: 0, keeperNames: null },
])('preserves a brief when Goal membership is unknown ($__typename)', async (summary) => {
  goals = { ...linked, goals: linked.goals.map(row => ({ ...row, linkedTaskSummary: summary })) }
  await start()
  await screen.findByRole('option', { name: /주말 리그/ })
  choose(goal(), goalId)
  write(brief)
  await screen.findByText(/참여한 Keeper를 확인하지 못했습니다/)
  expect(keeper().value).toBe('')
  expect(send().disabled).toBe(true)
  expect(screen.queryByRole('group', { name: 'Goal에 연결된 작업 담당' })).toBeNull()
  expect(Array.from(keeper().options, option => option.value)).toEqual(['', 'artist', 'court'])
  goals = linked
  await press('Goal 다시 읽기')
  await screen.findByRole('group', { name: 'Goal에 연결된 작업 담당' })
  expect(goal().value).toBe(goalId)
  expect(text().value).toBe(brief)
  expect(keeper().value).toBe('')
  expect(Array.from(keeper().options, option => option.value)).toEqual(['', 'court', 'artist'])
  expect(messages).toEqual([])
})

it('can still send when the Goal links are unavailable and reuses the request after a lost response', async () => {
  goals = { __typename: 'GoalTaskLinksUnavailable', detail: 'backlog offline' }
  const accept = answer
  answer = body => messages.length === 1 ? chatResponse([]) : accept(body)
  await start()
  await screen.findByText(/Goal을 확인하지 못했습니다/)
  write(brief)
  choose(keeper(), 'court')
  fireEvent.click(send())
  await screen.findByText(/접수 여부를 확인하지 못했습니다/)
  await press('요청 접기')
  await press('새 디자인 요청')
  await press('같은 요청 다시 보내기')
  await screen.findByText(/서버가 접수했습니다/)
  expect(messages).toHaveLength(2)
  expect(messages[1]).toEqual(messages[0])
  expect(messages[0]?.message).not.toContain(goalId)
  await press('새 요청 쓰기')
  expect(text().value).toBe('')
  expect(keeper().value).toBe('')
})

it.each(['account', 'workspace'])('keeps a folded brief out of the next %s', async change => {
  await start()
  await screen.findByRole('option', { name: /주말 리그/ })
  write(brief)
  choose(goal(), goalId)
  choose(keeper(), 'court')
  await press('요청 접기')
  await press('새 디자인 요청')
  expect(text().value).toBe(brief)
  await act(async () => {
    if (change === 'workspace') {
      expect(selectWorkspace('second-studio')).toBe(true)
    } else {
      authSession.value = makeSignedInSession({ accountId: 'another' })
      bumpSessionEpoch()
    }
  })
  await press('새 디자인 요청')
  await screen.findByRole('option', { name: 'court' })
  await screen.findByRole('option', { name: /주말 리그/ })
  expect(text().value).toBe('')
  expect(goal().value).toBe('')
  expect(keeper().value).toBe('')
  expect(messages).toHaveLength(0)
})

it('leaves ordinary Keeper chat usable after removal, without invoking a studio or looking up Goals', async () => {
  open()
  await screen.findByRole('button', { name: '새 디자인 요청' })
  studio.stop('gone')
  await act(async () => { await readLaneAddons('manual') })
  await screen.findByRole('link', { name: '플러그인 보기' })
  expect(screen.queryByRole('button', { name: '새 디자인 요청' })).toBeNull()
  const calls = studio.calls.length
  const result = await enqueueKeeperChat({
    keeper: 'court', operationId: 'op-chat-alone', mode: { kind: 'queue' }, message: '경기 시간 알려 줘',
  })
  expect(result.accepted).toBe(true)
  expect(messages).toMatchObject([{ name: 'court', message: '경기 시간 알려 줘' }])
  expect(studio.calls).toHaveLength(calls)
  expect(reads).toEqual([])
})
