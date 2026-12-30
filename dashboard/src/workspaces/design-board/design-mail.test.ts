// A word that a person leaves on a draft reaches the Keeper that drew it, once, with the address of what it is about.

import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import answers from '../../api/fixtures/design-studio-answers.json'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { html } from '../../lib/html'
import { designDraftLink, designQuestionLink, keeperPath } from '../../routes/paths'
import { resetRouterForTests } from '../../routes/router'
import { resetShellStateForTests } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { aDraft, aRound, designStudio, type KeptDesign } from '../../test-support/design-worker'
import { keeperChats } from '../../test-support/keeper-chats'
import { isLaneAddonsRelayUrl } from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { DesignBoard } from './design-board'

const shots = [{ frame: '390', width: 390, height: 900, picture: '4'.repeat(64), glance: '4'.repeat(64) }]
// The button on the drafts puts its pin at y=450, and the sample heading is higher up.
const elements = answers.elements.elements.map(box => ({ ...box, y: box.y + 410 }))
const [around, heading] = elements

let board: string
let count = 0
let bread: KeptDesign
let studio: ReturnType<typeof designStudio>
let chats: ReturnType<typeof keeperChats>
/** What becomes of a request to a Keeper's chat on its way. */
let way: (url: string, init?: RequestInit) => Response | undefined
/** What the studio says to a request instead of its own answer. */
let instead: (body: string) => unknown
/** The requests that get there, and whose answer does not come back. */
let loses: (body: string) => boolean

beforeEach(() => {
  // The board stays open while the page is. Each test has a studio of its own.
  board = `mail-${count += 1}`
  vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockReturnValue(new DOMRect(0, 0, 390, 900))
  bread = {
    design: 'slow-bread', brief: '동네 빵집', owner: 'bakery', readers: ['miller'], frames: ['390'],
    drafts: [aDraft(4, shots, { who: 'miller' })], rounds: [],
  }
  studio = designStudio({
    designs: [bread], installation: board,
    between: async (_, body) => {
      const said = instead(JSON.stringify(body))
      return said === undefined ? undefined : Response.json(said)
    },
  })
  chats = keeperChats()
  way = (url, init) => chats.fetch(url, init)
  instead = body => (body.includes('"kind":"elements"') ? { status: 'confirmed', result: { ...answers.elements, elements } } : undefined)
  loses = () => false
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (isLaneAddonsRelayUrl(url)) return Response.json(studio.addons())
    const said = way(url, init) ?? await studio.fetch(url, init) ?? Response.json({})
    if (loses(String(init?.body))) throw new TypeError('Failed to fetch')
    return said
  }))
  authSession.value = makeSignedInSession()
})

afterEach(() => {
  cleanup()
  localStorage.clear()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
  resourceCache.clearAll()
  resetRouterForTests()
  resetAuthStateForTests()
  resetShellStateForTests()
})

const openAt = (link: string) => {
  resetRouterForTests(link)
  render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${board} />`)
}
const openDraft = () => openAt(designDraftLink(board, bread.design, 4))
const press = async (name: string) => { fireEvent.click(await screen.findByRole('button', { name })) }
const leave = async (say: string) => {
  await press('그림에 말 남기기')
  await screen.findByRole('region', { name: '요소 속성' })
  await press(say)
}
const sent = () => [...chats.kept.values()]
const isPost = (url: string) => url.endsWith('/chat/stream')
const pending = () => Object.keys(localStorage).filter(key => key.startsWith('dashboard:design-pins:'))
const conversation = () => screen.findByRole('link', { name: '대화 보기' })

it('goes at once to the Keeper that drew the draft, about the element that was picked there', async () => {
  openDraft()
  await press('그림에 말 남기기')
  await press('화면')
  await press('더 크게')
  await waitFor(() => expect(sent()).toMatchObject([{ keeper: 'miller', message: expect.stringContaining('더 크게') }]))
  expect(sent()[0]?.message).toContain(`slow-bread/4#${around!.mark}`)
  expect(bread.pins).toMatchObject([{ picked: around!.mark }])

  // The word is still about that element for whoever opens it, and leads to the conversation.
  await press('남긴 말: 더 크게')
  expect((await conversation()).getAttribute('href')).toBe(`#${keeperPath('miller', 'chat')}`)
  await screen.findByRole('button', { name: '화면', pressed: true })
  await press('그만두기')

  // The same words at the same place, about the heading there, are other words.
  await leave('더 크게')
  await waitFor(() => expect(sent()).toHaveLength(2))
  expect(bread.pins?.map(({ picked }) => picked)).toEqual([around!.mark, heading!.mark])
})

it.each([404, 403])('goes along with the answer when the conversation lookup returns %i', async (status) => {
  const lookups = vi.fn()
  way = (url, init) => {
    if (url.includes('/chat/operations/')) {
      lookups()
      return Response.json({ error: { message: 'conversation operation unavailable' } }, { status })
    }
    return chats.fetch(url, init)
  }
  bread.rounds = [aRound('slow-bread', 3, { 4: shots }, [4])]
  openAt(designQuestionLink(board, { design: 'slow-bread', round: 3 }))
  await press('그림에 말 남기기')
  await press('요소 속성')
  await press('화면')
  await press('더 크게')
  await waitFor(() => expect(pending()).toEqual([]))
  await press('남긴 말: 더 크게')
  await screen.findByText(/답을 맡기면 함께 갑니다/)
  await press('그만두기')
  await press('이대로 좋습니다')
  await press('맡기기')

  await waitFor(() => expect(studio.answers).toHaveLength(1))
  const words = studio.answers[0]?.answers.find(({ question_id }) => question_id === 'words')?.response.text
  expect(words).toContain(`slow-bread/4#${around!.mark}`)
  expect(words).toContain('더 크게')
  expect(lookups).toHaveBeenCalled()
  expect(sent()).toEqual([])
})

it.each([
  { state: 'Queued', readable: true, brings: false },
  // It was seen to go before the person lost the way into that conversation.
  { state: 'Queued', readable: false, brings: false },
  // Nobody has heard of it, and it still lies on the picture.
  { state: 'Cancelled', readable: true, brings: true },
] as const)('brings a word with the answer unless its message does: $state, readable $readable', async ({ state, readable, brings }) => {
  openDraft()
  await leave('더 크게')
  await waitFor(() => expect(sent()).toHaveLength(1))
  sent()[0]!.state = state
  const round = aRound('slow-bread', 3, { 4: shots }, [4], { at: bread.pins![0]!.at })
  bread.rounds = [round]
  way = (url, init) => (!readable && url.includes('/chat/operations/')
    ? Response.json({ error: 'forbidden' }, { status: 403 }) : chats.fetch(url, init))

  cleanup()
  openAt(designQuestionLink(board, round))
  await press('남긴 말: 더 크게')
  await screen.findByText(brings ? /답을 맡기면 함께 갑니다/ : /miller에게 보냈습니다/)
  await press('그만두기')
  await press('이대로 좋습니다')
  await press('맡기기')

  await waitFor(() => expect(studio.answers).toHaveLength(1))
  expect(JSON.stringify(studio.answers[0]).includes('더 크게')).toBe(brings)
  expect(sent()).toHaveLength(1)
})

it('holds the answer back while nobody can say whether the message of a word still goes', async () => {
  openDraft()
  await leave('더 크게')
  await waitFor(() => expect(sent()).toHaveLength(1))
  const round = aRound('slow-bread', 3, { 4: shots }, [4], { at: bread.pins![0]!.at })
  bread.rounds = [round]
  // Somebody took it out of the queue meanwhile, and this page last saw it wait there.
  sent()[0]!.state = 'Cancelled'
  way = (url, init) => (url.includes('/chat/operations/')
    ? Response.json({ error: 'unavailable' }, { status: 503 }) : chats.fetch(url, init))

  cleanup()
  openAt(designQuestionLink(board, round))
  await press('이대로 좋습니다')
  await press('맡기기')

  await screen.findByText(/miller에게 보낸 말을 확인하지 못했습니다/)
  expect(studio.answers).toEqual([])
})

it('goes only with the answer when nothing had said here that the studio has it', async () => {
  const round = aRound('slow-bread', 3, { 4: shots }, [4])
  bread.rounds = [round]
  loses = body => body.includes('"kind":"pin"')
  openAt(designQuestionLink(board, round))
  await press('그림에 말 남기기')
  await screen.findByRole('button', { name: '요소 속성' })
  await press('더 크게')
  await press('남긴 말: 더 크게')
  await screen.findByText(/아직 남기지 못했습니다/)
  await press('그만두기')
  await press('이대로 좋습니다')
  await press('맡기기')

  await waitFor(() => expect(studio.answers).toHaveLength(1))
  expect(JSON.stringify(studio.answers[0])).toContain('더 크게')
  // Nothing is left here that would send it once more when the person comes back.
  await waitFor(() => expect(pending()).toEqual([]))
  expect(sent()).toEqual([])
})

it('holds the answer back until all that was left on the picture is read', async () => {
  const round = aRound('slow-bread', 3, { 4: shots }, [4])
  bread.rounds = [round]
  bread.pins = [{ id: 1, draft: 4, frame: '390', x: 195, y: 40, say: '더 크게', at: round.at + 60 }]
  const before = instead
  instead = body => (body.includes('"kind":"design"')
    ? { status: 'failed_before_effect', result: { code: 'unavailable', message: '기록을 열지 못했습니다.' } } : before(body))
  openAt(designQuestionLink(board, round))
  await press('이대로 좋습니다')
  await press('맡기기')
  await screen.findByText(/기록을 열지 못했습니다/)
  expect(studio.answers).toEqual([])

  instead = before
  await press('맡기기')
  await waitFor(() => expect(studio.answers).toHaveLength(1))
  expect(JSON.stringify(studio.answers[0])).toContain('더 크게')
})

it('goes on saying that an answer may be there when the next try cannot read what was left', async () => {
  const round = aRound('slow-bread', 3, { 4: shots }, [4])
  bread.rounds = [round]
  loses = body => body.includes('"ask_id"')
  openAt(designQuestionLink(board, round))
  await press('이대로 좋습니다')
  await press('맡기기')
  await screen.findByText(/답이 갔는지 확인하지 못했습니다/)

  const before = instead
  let reads = 0
  instead = (body) => {
    if (!body.includes('"kind":"design"')) return before(body)
    reads += 1
    return { status: 'failed_before_effect', result: { code: 'unavailable', message: '기록을 열지 못했습니다.' } }
  }
  await press('맡기기')
  await waitFor(() => expect(reads).toBeGreaterThan(0))
  await screen.findByText(/답이 갔는지 확인하지 못했습니다/)
  expect(studio.answers).toHaveLength(1)
})

it('shows what another Keeper said there once the person has answered, and never sends it as a word of theirs', async () => {
  const round = aRound('slow-bread', 3, { 4: shots }, [4])
  bread.rounds = [round]
  const place = { draft: 4, frame: '390', x: 195, y: 40, at: round.at + 60 }
  bread.pins = [{ ...place, id: 1, say: '더 크게' }, { ...place, id: 2, say: '가격이 먼저 보입니다', who: 'flour' }]
  const about: string[] = []
  way = (url, init) => {
    if (`${url} ${String(init?.body)}`.includes('design-word.slow-bread.2.')) about.push(url)
    return chats.fetch(url, init)
  }
  openAt(designQuestionLink(board, round))
  await screen.findByRole('button', { name: '남긴 말: 더 크게' })
  expect(screen.queryByRole('button', { name: /가격이 먼저 보입니다/ })).toBeNull()
  await press('이대로 좋습니다')
  await press('맡기기')

  fireEvent.click(await screen.findByRole('button', { name: /flour.*가격이 먼저 보입니다/ }))
  const answer = JSON.stringify(studio.answers[0])
  expect([answer.includes('더 크게'), answer.includes('가격이 먼저 보입니다')]).toEqual([true, false])
  await press('빼기')
  await waitFor(() => expect(bread.pins?.map(({ id }) => id)).toEqual([1]))
  expect(about).toEqual([])
})

it('sends a word that was left before the board did so, when the person asks for it', async () => {
  bread.pins = [{
    id: 1, draft: 4, frame: '390', picture: shots[0]!.picture, x: 195, y: 40, say: '다시 쓸 수 있는 부품으로',
    mark: heading!.mark, on: 'h1 "느린빵"', at: 1_798_000_100,
  }]
  openDraft()
  await press('남긴 말: 다시 쓸 수 있는 부품으로')
  const button = await screen.findByRole('button', { name: /miller/ })
  expect(sent()).toEqual([])
  fireEvent.click(button)

  await conversation()
  expect(sent()).toMatchObject([{ keeper: 'miller', message: expect.stringContaining(`slow-bread/4#${heading!.mark}`) }])
})

it('goes to the one whose design it is when the Keeper that drew the draft may not see it any more', async () => {
  bread.readers = []
  openDraft()
  await leave('더 크게')
  await waitFor(() => expect(sent()).toMatchObject([{ keeper: 'bakery' }]))
})

it('stays on the picture when the Keeper does not take it, and is the same message when it is sent again', async () => {
  const bodies: unknown[] = []
  let takes = false
  way = (url, init) => {
    if (isPost(url)) bodies.push(JSON.parse(String(init?.body)))
    return isPost(url) && !takes
      ? Response.json({ error: { code: 'keeper_not_started', message: '이 Keeper는 꺼져 있습니다.' } }, { status: 409 })
      : chats.fetch(url, init)
  }
  openDraft()
  await leave('더 크게')
  await press('남긴 말: 더 크게')
  await screen.findByText(/이 Keeper는 꺼져 있습니다/)
  takes = true
  fireEvent.click(await screen.findByRole('button', { name: /miller/ }))

  await conversation()
  expect(bodies).toHaveLength(2)
  expect(bodies[1]).toEqual(bodies[0])
  expect(studio.calls.filter(({ kind }) => kind === 'pin')).toHaveLength(1)
})

it('is not sent again when only the answer to it was lost', async () => {
  let posts = 0
  way = (url, init) => {
    const answer = chats.fetch(url, init)
    if (!isPost(url)) return answer
    posts += 1
    throw new TypeError('Failed to fetch')
  }
  openDraft()
  await leave('더 크게')
  await press('남긴 말: 더 크게')
  await conversation()
  expect([posts, sent().length]).toEqual([1, 1])
  await waitFor(() => expect(pending()).toEqual([]))
})

it('waits in this browser while nobody can say whether it arrived, and goes when the person is back', async () => {
  way = (url) => {
    if (url.includes('/chat/')) throw new TypeError('Failed to fetch')
    return undefined
  }
  openDraft()
  await leave('더 크게')
  await waitFor(() => expect(bread.pins).toHaveLength(1))
  await press('남긴 말: 더 크게')
  await screen.findByRole('button', { name: /miller/ })
  expect(pending()).toHaveLength(1)
  cleanup()

  way = (url, init) => chats.fetch(url, init)
  openDraft()
  await waitFor(() => expect(sent()).toHaveLength(1))
  await waitFor(() => expect(pending()).toEqual([]))
  expect(bread.pins).toHaveLength(1)
})

it('takes the message out of the queue together with the word, as long as the Keeper has not begun', async () => {
  openDraft()
  for (const [say, state] of [['더 크게', 'Queued'], ['더 작게', 'Running']] as const) {
    await leave(say)
    await waitFor(() => expect(sent().at(-1)?.message).toContain(say))
    sent().at(-1)!.state = state
    await press(`남긴 말: ${say}`)
    await conversation()
    await press('빼기')
    await waitFor(() => expect(screen.queryByRole('button', { name: `남긴 말: ${say}` })).toBeNull())
  }
  await waitFor(() => expect(sent().map(({ state }) => state)).toEqual(['Cancelled', 'Running']))
  expect(bread.pins).toEqual([])
})
