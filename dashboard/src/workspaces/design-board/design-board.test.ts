// What a person answers reaches the host's question, whole and once, and the board shows the answer that stands.

import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { bumpSessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import { designAskLink, designBoardPath, designQuestionLink } from '../../routes/paths'
import { currentRoute, resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { aDraft, aRound, designStudio, type Between, type KeptDesign } from '../../test-support/design-worker'
import { isLaneAddonsRelayUrl } from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import type { Shot } from './design-answers'
import { DesignBoard } from './design-board'

const originalFetch = globalThis.fetch
const shot = (n: number): readonly Shot[] =>
  [{ frame: '390', width: 390, height: 900, picture: String(n).repeat(64), glance: String(n).repeat(64) }]
const lotOf = (order: readonly number[]) => Object.fromEntries(order.map(n => [n, shot(n)]))

let board: string
let count = 0
let between: Between
let studio: ReturnType<typeof designStudio>

beforeEach(() => {
  // The board stays open while the page is. Each test has a studio of its own.
  board = `studio-${count += 1}`
  between = () => undefined
  const drafts = [5, 4, 3, 2, 1].map(n => aDraft(n, shot(n)))
  const bread: KeptDesign = {
    design: 'slow-bread', brief: '동네 빵집', owner: 'bakery', frames: ['390'], drafts,
    rounds: [aRound('slow-bread', 3, lotOf([4, 2, 5]), [4, 2, 5])],
  }
  studio = designStudio({ designs: [bread], installation: board, between: (path, body) => between(path, body) })
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (isLaneAddonsRelayUrl(url)) return new Response(JSON.stringify(studio.addons()), { headers: { 'Content-Type': 'application/json' } })
    return await studio.fetch(url, init) ?? new Response('{}', { headers: { 'Content-Type': 'application/json' } })
  }) as typeof fetch
  authSession.value = makeSignedInSession()
})

afterEach(() => {
  cleanup()
  localStorage.clear()
  vi.restoreAllMocks()
  resourceCache.clearAll()
  resetRouterForTests()
  resetAuthStateForTests()
  globalThis.fetch = originalFetch
})

function openAt(link: string) {
  resetRouterForTests(link)
  return render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${board} />`)
}
const openQuestion = () => openAt(designQuestionLink(board, { design: 'slow-bread', round: 3 }))
const press = async (name: string) => { fireEvent.click(await screen.findByRole('button', { name })) }
const pressed = (name: string) => screen.getByRole('button', { name }).getAttribute('aria-pressed') === 'true'
const write = (words: string) => { fireEvent.input(screen.getByLabelText('하고 싶은 말'), { target: { value: words } }) }
/** What this browser has from before. */
const keep = (marks: unknown) =>
  localStorage.setItem(`dashboard:design-board:${JSON.stringify([JSON.stringify(['default', 'acct-admin-1', board]), 'slow-bread:3'])}`, JSON.stringify(marks))

it('keeps draft words with the account that wrote them', async () => {
  openQuestion()
  await press('말로 하기')
  write('첫 계정의 초안')

  await act(async () => {
    authSession.value = makeSignedInSession({ accountId: 'acct-second' })
    bumpSessionEpoch()
  })
  await press('말로 하기')
  expect(screen.getByLabelText<HTMLTextAreaElement>('하고 싶은 말').value).toBe('')

  await act(async () => {
    authSession.value = makeSignedInSession()
    bumpSessionEpoch()
  })
  expect((await screen.findByLabelText<HTMLTextAreaElement>('하고 싶은 말')).value).toBe('첫 계정의 초안')

  // The answer of the first account arrives when the second one is at the screen again.
  let arrive: (() => void) | undefined
  between = (path) => path.endsWith('/ask-answer') ? new Promise((done) => { arrive = () => done(undefined) }) : undefined
  await press('맡기기')
  await waitFor(() => expect(arrive).toBeDefined())
  await act(async () => {
    authSession.value = makeSignedInSession({ accountId: 'acct-second' })
    bumpSessionEpoch()
  })
  await press('2번, 이것')
  await act(async () => { arrive?.() })
  expect(studio.answers).toHaveLength(1)
  expect(pressed('2번, 이것')).toBe(true)
})

it('answers every question of the host with the draft that was pressed, the reasons and the words', async () => {
  openQuestion()
  await press('2번, 이것')
  await press('색')
  write('제목은 더 작게요')
  await press('맡기기')

  await screen.findByText('2번, 이것')
  expect(studio.answers).toEqual([{
    ask_id: 'slow-bread:3',
    answers: [
      { question_id: 'which', response: { kind: 'chose', choice_ids: ['slow-bread/2'] } },
      { question_id: 'why', response: { kind: 'chose', choice_ids: ['colour'] } },
      { question_id: 'words', response: { kind: 'wrote', text: '제목은 더 작게요' } },
    ],
  }])
})

it('answers in words alone, and skips what was left open', async () => {
  openQuestion()
  await press('말로 하기')
  write('둘을 섞어 주세요')
  await press('맡기기')

  await waitFor(() => expect(studio.answers).toHaveLength(1))
  expect(studio.answers[0]?.answers).toEqual([
    { question_id: 'which', response: { kind: 'wrote', text: '둘을 섞어 주세요' } },
    { question_id: 'why', response: { kind: 'skipped' } },
    { question_id: 'words', response: { kind: 'skipped' } },
  ])
})

it('writes a sentence that lay ready into the words, which stay the person\'s to change', async () => {
  openQuestion()
  await press('다 별로입니다')
  await press('우리 것과 안 맞습니다')
  const words = screen.getByLabelText<HTMLTextAreaElement>('하고 싶은 말')
  const written = words.value
  expect(written).not.toBe('')
  await press('어디서 본 듯합니다')
  expect(words.value.startsWith(`${written}\n`)).toBe(true)
  await press('어디서 본 듯합니다')
  expect(words.value).toBe(written)
  write(`${written} 머리글은 그대로 두세요.`)
  await press('맡기기')

  await waitFor(() => expect(studio.answers).toHaveLength(1))
  expect(studio.answers[0]?.answers).toEqual([
    { question_id: 'which', response: { kind: 'chose', choice_ids: ['none'] } },
    { question_id: 'why', response: { kind: 'skipped' } },
    { question_id: 'words', response: { kind: 'wrote', text: `${written} 머리글은 그대로 두세요.` } },
  ])
})

it('says before the answer is handed in whether the Keeper will hear of it', async () => {
  openQuestion()
  await press('비슷합니다')
  await screen.findByText('맡기면 bakery에게도 전합니다.')
  cleanup()

  studio.unseen()
  resourceCache.clearAll()
  openQuestion()
  await screen.findByText(/답은 디자인 스튜디오에만 남습니다/)
})

it('says why when the answer is written down and the Keeper did not hear of it', async () => {
  between = async (path, body) => path.endsWith('/ask-answer') && Array.isArray(body.answers)
    ? Response.json({
        recorded: true, declaration_id: board, ask_id: body.ask_id, answer_count: body.answers.length,
        told: { keeper: 'bakery', delivered: false, detail: 'its queue is closed' },
      })
    : undefined
  openQuestion()
  await press('비슷합니다')
  await press('맡기기')

  expect((await screen.findByText(/its queue is closed/)).textContent).toContain('bakery')
})

it('keeps each draft with its own clip when two of them have changed places', async () => {
  vi.spyOn(HTMLElement.prototype, 'offsetWidth', 'get').mockReturnValue(808)
  vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockReturnValue(800)
  openQuestion()
  await press('3번 보기')
  await press('3번, 이것')
  await press('맡기기')

  await waitFor(() => expect(studio.answers).toHaveLength(1))
  expect(studio.answers[0]?.answers[0]?.response.choice_ids).toEqual(['slow-bread/5'])
})

it('turns to the draft of a digit before the shell takes the key for another workspace', async () => {
  const shell = vi.fn((event: KeyboardEvent) => event.defaultPrevented)
  document.addEventListener('keydown', shell)
  openQuestion()
  await screen.findByRole('button', { name: '3번 보기' })
  fireEvent.keyDown(document.body, { key: '3', code: 'Numpad3' })
  document.removeEventListener('keydown', shell)

  expect(shell).toHaveReturnedWith(true)
  expect(screen.getByRole('button', { name: '3번 보기' }).getAttribute('aria-current')).toBe('true')
})

it('keeps what is marked when the network is lost, and hands it in once more when asked', async () => {
  let sent = 0
  between = (path) => {
    if (!path.endsWith('/ask-answer')) return undefined
    sent += 1
    if (sent > 1) return undefined
    throw new TypeError('Failed to fetch')
  }
  openQuestion()
  await press('비슷합니다')
  await press('맡기기')
  await screen.findByText(/답이 갔는지 확인하지 못했습니다/)
  expect(pressed('비슷합니다')).toBe(true)

  await press('맡기기')
  await waitFor(() => expect(studio.answers).toHaveLength(1))
  expect(sent).toBe(2)
})

it('sends one answer when the button is pressed twice', async () => {
  let release = () => {}
  let sent = 0
  between = (path) => {
    if (!path.endsWith('/ask-answer')) return undefined
    sent += 1
    return new Promise(resolve => { release = () => resolve(undefined) })
  }
  openQuestion()
  await press('1번, 이것')
  const handIn = await screen.findByRole('button', { name: '맡기기' })
  act(() => { handIn.click(); handIn.click() })
  await waitFor(() => expect(sent).toBe(1))
  await act(async () => release())

  await screen.findByText('1번, 이것')
  expect(sent).toBe(1)
})

it('shows the answer that somebody else gave first, and the words that were not handed in', async () => {
  openQuestion()
  await press('1번, 이것')
  write('첫째가 따뜻합니다')
  // From another telephone.
  await studio.fetch('/api/v1/lane-addons/ask-answer', { body: JSON.stringify({
    declaration_id: board, ask_id: 'slow-bread:3', answers: [
      { question_id: 'which', response: { kind: 'chose', choice_ids: ['slow-bread/5'] } },
      { question_id: 'why', response: { kind: 'skipped' } }, { question_id: 'words', response: { kind: 'skipped' } },
    ],
  }) })
  studio.hear()
  await press('맡기기')

  await screen.findByText('3번, 이것')
  expect(screen.getByRole('button', { name: '3번 보기' }).getAttribute('aria-current')).toBe('true')
  screen.getByText('첫째가 따뜻합니다')
  expect(screen.queryByRole('button', { name: '맡기기' })).toBeNull()
})

it('hands in the answer as soon as the host knows the question', async () => {
  let known = false
  between = async (path) => path.endsWith('/asks') && !known ? Response.json({ asks: [] }) : undefined
  openQuestion()
  await press('비슷합니다')
  await press('맡기기')
  await screen.findByText(/서버가 모르는 물음/)

  known = true
  await press('맡기기')
  await waitFor(() => expect(studio.answers).toHaveLength(1))
})

it('opens with the draft in front that was marked before a reload', async () => {
  keep({ which: { kind: 'this', draft: 5 }, because: [], words: '' })
  openQuestion()

  expect((await screen.findByRole('button', { name: '3번 보기' })).getAttribute('aria-current')).toBe('true')
  expect(pressed('3번, 이것')).toBe(true)
})

it('finds after a reload what was marked before, and nothing that this question does not have', async () => {
  keep({ which: { kind: 'this', draft: 1 }, because: ['colour', 'motion'], words: '따뜻합니다' })
  openQuestion()

  expect((await screen.findByLabelText<HTMLTextAreaElement>('하고 싶은 말')).value).toBe('따뜻합니다')
  expect(pressed('색')).toBe(true)
  expect(['1번, 이것', '2번, 이것', '3번, 이것'].some(pressed)).toBe(false)
})

it('opens the question that a link names by the id of the host, and says when it is closed', async () => {
  openAt(designAskLink(board, 'slow-bread:3'))
  await screen.findByRole('button', { name: '1번, 이것' })
  expect(currentRoute.peek().query).toEqual({ design: 'slow-bread', round: '3' })
  cleanup()

  openAt(designAskLink(board, 'slow-bread:2'))
  await screen.findByText('이미 닫힌 물음입니다.')
})

it('reads the studio again when asked, after a reading that failed', async () => {
  let down = true
  between = (path) => {
    if (!down || !path.endsWith('/operator')) return undefined
    throw new TypeError('Failed to fetch')
  }
  openAt(designBoardPath(board))
  await screen.findByRole('alert')
  down = false
  fireEvent.click(screen.getByRole('button', { name: '다시 읽기' }))
  await screen.findByText('어느 쪽이 가게 앞 같으세요?')
})

it('goes on with the worker that runs after a restart', async () => {
  openAt(designBoardPath(board))
  await screen.findByRole('heading', { name: '볼 것' })
  cleanup()
  studio.restart()
  openAt(designBoardPath(board))
  await screen.findByRole('link', { name: /어느 쪽이 가게 앞 같으세요/ })
})
