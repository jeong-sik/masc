// The story of a design shows what the studio keeps of it, as it was at the time.

import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { html } from '../../lib/html'
import { designDraftLink, designQuestionLink, designStoryLink } from '../../routes/paths'
import { resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { aDraft, aRound, designStudio, sha256, type Between, type KeptDesign, type KeptFile } from '../../test-support/design-worker'
import { isKeepersRosterGqlUrl, makeKeepersRosterGqlEnvelope } from '../../test-support/keepers-graphql'
import { isLaneAddonsRelayUrl } from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import type { Shot } from './design-answers'
import { DesignBoard } from './design-board'

const originalFetch = globalThis.fetch
const START = 1_798_000_000
const shot = (n: number): readonly Shot[] =>
  [{ frame: '390', width: 390, height: 900, picture: String(n).repeat(64), glance: String(n).repeat(64) }]

let board: string
let count = 0
let bread: KeptDesign
let between: Between
const files = new Map<string, KeptFile>()
const keepers = [{ name: 'bakery' }, { name: 'flour' }, { name: 'minas-own', ownership: { kind: 'person', owner_account_id: 'acct-mina' } }]

beforeEach(() => {
  // The board stays open while the page is. Each test has a studio of its own.
  board = `story-${count += 1}`
  between = () => undefined
  bread = {
    design: 'slow-bread', brief: '동네 빵집', owner: 'bakery', frames: ['390'],
    drafts: [aDraft(2, shot(2), { from: 1, at: START + 60 }), aDraft(1, shot(1), { at: START })], rounds: [],
  }
  const studio = designStudio({ designs: [bread], files, installation: board, piece: 40, between: (path, body) => between(path, body) })
  const reply = (body: unknown) => new Response(JSON.stringify(body), { headers: { 'Content-Type': 'application/json' } })
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (isLaneAddonsRelayUrl(url)) return reply(studio.addons())
    if (isKeepersRosterGqlUrl(url, init)) return reply(makeKeepersRosterGqlEnvelope({ keepers }))
    return await studio.fetch(url, init) ?? reply({})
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
async function openStory(): Promise<HTMLElement> {
  openAt(designStoryLink(board, 'slow-bread'))
  await screen.findByRole('heading', { name: '시안 1' })
  return screen.getByRole('list', { name: '내력, 새것부터' })
}
const openQuestion = () => openAt(designQuestionLink(board, { design: 'slow-bread', round: 1 }))
const press = async (name: string) => { fireEvent.click(await screen.findByRole('button', { name })) }
/** What is marked on each of the two drafts. */
const marked = () => ['시안 1', '시안 2'].map(name =>
  within(screen.getByRole('figure', { name })).queryAllByRole('img', { name: /군데$/ }).map(one => one.getAttribute('aria-label')))

it('says of a release who had chosen its draft when it went out, whatever was chosen later', async () => {
  bread.releases = [{ version: '1.0.0', draft: 2, kind: 'first', at: START + 90, who: 'bakery', chosen: null, tar: 'a'.repeat(64), bytes: 10 }]
  bread.rounds = [aRound('slow-bread', 1, { 1: shot(1), 2: shot(2) }, [2, 1], {
    at: START + 120, answer: { answer: 'this', draft: 2, because: ['colour'], words: '이 색으로 합시다', who: 'mina', at: START + 180 },
  })]
  const story = await openStory()

  expect(Array.from(story.children, item => item.querySelector('h2, strong')?.textContent))
    .toEqual(['어느 쪽이 가게 앞 같으세요?', '1.0.0', '시안 2', '시안 1'])
  expect(story.children[0]?.textContent).toContain('이 색으로 합시다')
  expect(story.children[1]?.textContent).toContain('고른 사람 없음')
})

it('shows only remarks confirmed by the studio in the story', async () => {
  vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockReturnValue(new DOMRect(0, 0, 390, 900))
  bread.rounds = [aRound('slow-bread', 1, { 1: shot(1), 2: shot(2) }, [2, 1])]
  bread.pins = [{ id: 1, draft: 2, frame: '390', x: 10, y: 20, say: '스튜디오가 받은 말', on: '받음', at: START }]
  between = (_, body) => (JSON.stringify(body).includes('"kind":"pin"') ? Promise.reject(new TypeError('Failed to fetch')) : undefined)
  openQuestion()
  await press('그림에 말 남기기')
  await press('빼 주세요')
  await press('남긴 말: 빼 주세요')
  await screen.findByText(/아직 남기지 못했습니다/)
  cleanup()

  const story = await openStory()
  expect(story.textContent).toContain('스튜디오가 받은 말')
  expect(story.textContent).not.toContain('빼 주세요')
})

it('says of a question that the answer was handed in, until the studio has it', async () => {
  bread.rounds = [aRound('slow-bread', 1, { 1: shot(1), 2: shot(2) }, [2, 1])]
  openQuestion()
  await press('1번, 이것')
  await press('맡기기')
  await screen.findByText('1번, 이것')
  cleanup()

  const story = await openStory()
  expect(story.textContent).toContain('답을 맡겼습니다.')
  expect(screen.queryByRole('link', { name: '고르러 가기' })).toBeNull()
})

it('has what was said of a draft at the same place of the one that was made from it', async () => {
  vi.spyOn(HTMLElement.prototype, 'offsetWidth', 'get').mockReturnValue(808)
  vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockReturnValue(800)
  bread.pins = [{ id: 1, draft: 1, frame: '390', x: 120, y: 340, say: '더 크게', at: START + 30 }]
  openAt(designDraftLink(board, 'slow-bread', 2))

  const word = await screen.findByRole('button', { name: /^앞 시안에 남긴 말: 더 크게/ })
  expect(word.closest('figure')?.getAttribute('aria-label')).toBe('시안 2')
  expect([word.style.left, word.style.top]).toEqual(['120px', '340px'])
})

it('marks the places of a fault on the draft and on the one before, in the frame that has them', async () => {
  vi.spyOn(HTMLElement.prototype, 'offsetWidth', 'get').mockReturnValue(808)
  vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockReturnValue(800)
  const both = (n: number) => shot(n).flatMap(narrow => [narrow, { ...narrow, frame: '1440', width: 1440 }])
  const spot = { x: 120, y: 340, width: 60, height: 20 }
  bread.drafts = [
    aDraft(2, both(2), {
      from: 1, at: START + 60,
      flaws: [{ check: 'contrast', at: { 390: [spot] } }, { check: 'cut', at: { 1440: [spot] } }, { check: 'blank', at: {} }],
    }),
    aDraft(1, both(1), { at: START, flaws: [{ check: 'contrast', at: { 390: [spot, { ...spot, y: 500 }] } }] }),
  ]
  openAt(designDraftLink(board, 'slow-bread', 2))
  await press('자세히')
  expect(marked()).toEqual([[], []])

  await press('흐린 글자 1군데')
  expect(marked()).toEqual([['흐린 글자 2군데'], ['흐린 글자 1군데']])

  await press('끊긴 낱말 넓은 화면')
  expect(marked()).toEqual([[], ['끊긴 낱말 1군데']])
  expect(screen.getByRole('button', { name: '넓은 화면' }).getAttribute('aria-pressed')).toBe('true')
  expect(screen.queryByRole('button', { name: /^빈 화면/ })).toBeNull()

  await press('끊긴 낱말 1군데')
  expect(marked()).toEqual([[], []])
})

it('marks what became of a draft on both, what is gone on the one before alone, and asks for it once', async () => {
  vi.spyOn(HTMLElement.prototype, 'offsetWidth', 'get').mockReturnValue(808)
  vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockReturnValue(800)
  const spot = { x: 120, y: 340, width: 60, height: 20 }
  bread.since = { 2: { changed: { 390: { was: [spot], is: [spot, { ...spot, y: 500 }] } }, unasked: { 390: { was: [spot], is: [] } } } }
  let asked = 0
  between = (_, body) => { if (JSON.stringify(body).includes('"kind":"since"')) asked += 1; return undefined }
  openAt(designDraftLink(board, 'slow-bread', 2))
  await press('자세히')

  await press('고쳐서 바뀐 곳 2군데')
  expect(marked()).toEqual([['고쳐서 바뀐 곳 1군데'], ['고쳐서 바뀐 곳 2군데']])
  await press('뜻밖에 바뀐 곳 1군데')
  expect(marked()).toEqual([['뜻밖에 바뀐 곳 1군데'], []])

  await press('접기')
  await press('자세히')
  await screen.findByRole('button', { name: '고쳐서 바뀐 곳 2군데' })
  expect(asked).toBe(1)
})

it('says why a draft could not be compared, and tries once more when asked', async () => {
  openAt(designDraftLink(board, 'slow-bread', 2))
  await press('자세히')
  await screen.findByText(/앞 시안의 그림이 없습니다/)

  bread.since = { 2: { changed: {}, unasked: {} } }
  await press('접기')
  await press('자세히')
  await screen.findByText('따로 표시할 곳이 없습니다.')
})

it('takes to the next draft only the words that the studio has', async () => {
  vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockReturnValue(new DOMRect(0, 0, 390, 900))
  between = (_, body) => (JSON.stringify(body).includes('빼 주세요')
    ? Promise.resolve(Response.json({ status: 'failed_before_effect', result: { code: 'refused', message: '여기에는 남길 수 없습니다.' } }))
    : undefined)
  openAt(designDraftLink(board, 'slow-bread', 1))
  for (const say of ['빼 주세요', '더 크게']) {
    await press('그림에 말 남기기')
    await press(say)
    await screen.findByRole('button', { name: `남긴 말: ${say}` })
  }
  await press('남긴 말: 빼 주세요')
  await screen.findByText(/여기에는 남길 수 없습니다/)
  cleanup()

  openAt(designDraftLink(board, 'slow-bread', 2))
  await screen.findByRole('button', { name: /^앞 시안에 남긴 말: 더 크게/ })
  expect(screen.queryByRole('button', { name: /^앞 시안에 남긴 말: 빼 주세요/ })).toBeNull()
  expect(screen.getByRole('button', { name: '남긴 말: 빼 주세요' }).dataset.way).toBe('refused')
})

it('saves a release under its name when all of its bytes are here', async () => {
  const bytes = Uint8Array.from({ length: 100 }, (_, index) => index)
  const tar = await sha256(bytes)
  files.set(tar, { type: 'application/x-tar', bytes })
  bread.releases = [{ version: '1.0.0', draft: 2, kind: 'first', at: START + 90, who: 'bakery', chosen: null, tar, bytes: bytes.length }]
  const kept: Blob[] = []
  const saved: string[] = []
  vi.spyOn(URL, 'createObjectURL').mockImplementation((file) => { kept.push(file as Blob); return 'blob:release' })
  vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(function (this: HTMLAnchorElement) { saved.push(this.download) })
  await openStory()
  fireEvent.click(screen.getByRole('button', { name: '내려받기' }))

  await waitFor(() => expect(saved).toEqual(['slow-bread-1.0.0.tar']))
  expect([...new Uint8Array(await kept[0]!.arrayBuffer())]).toEqual([...bytes])
})

it('lets another Keeper in, and out again, and names no personal one', async () => {
  await openStory()
  fireEvent.click(screen.getByRole('button', { name: 'Keeper 들이기' }))
  const flour = await screen.findByRole('button', { name: 'flour' })
  expect(screen.queryByText('minas-own')).toBeNull()
  fireEvent.click(flour)
  await waitFor(() => expect(bread.readers).toEqual(['flour']))

  const out = await screen.findByRole('button', { name: 'flour 빼기' })
  await waitFor(() => expect(out.closest('li')?.dataset.way).toBeUndefined())
  fireEvent.click(out)
  await waitFor(() => expect(bread.readers).toEqual([]))
})
