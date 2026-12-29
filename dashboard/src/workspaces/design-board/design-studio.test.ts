// The board finds the worker of its installation, and lets go of it only when the installation is taken away.

import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { observerConnected, rereadMountedViews, resetObserverStateForTests } from '../../core/observer'
import { html } from '../../lib/html'
import { designBoardPath, designQuestionLink } from '../../routes/paths'
import { resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { aDraft, aRound, designStudio, type KeptDesign } from '../../test-support/design-worker'
import { isLaneAddonsRelayUrl } from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { readLaneAddons } from '../runtime/addon-address'
import { studyEvents } from '../runtime/study.test-fixture'
import { LANE_ADDONS_CACHE_KEY } from '../runtime/types'
import type { Draft } from './design-answers'
import { DesignBoard } from './design-board'

const originalFetch = globalThis.fetch
const drafts = [2, 1].map(n =>
  aDraft(n, [{ frame: '390', width: 390, height: 900, picture: String(n).repeat(64), glance: String(n).repeat(64) }]))
const asked = (round: number, question: string) =>
  aRound('slow-bread', round, Object.fromEntries(drafts.map(({ n, shots }) => [n, shots])), [1, 2], { question })
const kindOf = (call: Record<string, unknown>) => (call.arguments as { readonly action: { readonly kind: string } }).action.kind

let board: string
let count = 0
let bread: KeptDesign
let studio: ReturnType<typeof designStudio>
/** How often the board was read, by the worker that ran then or by none. */
let readings: number
/** How often the list of plugins was read. */
let lists: number
/** The list of plugins is not here before this is over. */
let beforeList: Promise<void> | undefined
/** The list of plugins cannot be read. */
let unlisted: boolean
/** The host does not say what it asks before this is over. */
let beforeAsks: Promise<undefined> | undefined

beforeEach(() => {
  // The board stays open while the page is. Each test has a studio of its own.
  board = `installation-${count += 1}`
  readings = 0
  lists = 0
  beforeList = undefined
  unlisted = false
  beforeAsks = undefined
  bread = {
    design: 'slow-bread', brief: '동네 빵집', owner: 'bakery', frames: ['390'], drafts,
    rounds: [asked(1, '어느 쪽이 가게 앞 같으세요?')],
  }
  studio = designStudio({
    designs: [bread], installation: board,
    between: (path, body) => {
      if (path.endsWith('/operator') && kindOf(body) === 'board') readings += 1
      return path.endsWith('/asks') ? beforeAsks : undefined
    },
  })
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (isLaneAddonsRelayUrl(url)) {
      lists += 1
      await beforeList
      if (unlisted) throw new TypeError('Failed to fetch')
      return Response.json(studio.addons())
    }
    return await studio.fetch(url, init) ?? Response.json({})
  }) as typeof fetch
  authSession.value = makeSignedInSession()
})

afterEach(() => {
  cleanup()
  localStorage.clear()
  resourceCache.clearAll()
  resetRouterForTests()
  resetObserverStateForTests()
  resetAuthStateForTests()
  globalThis.fetch = originalFetch
})

function openBoard(link = designBoardPath(board)) {
  resetRouterForTests(link)
  render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${board} />`)
}
const listAgain = () => act(async () => { await readLaneAddons('manual') })

it('finds the worker when its start invalidates the plugin list', async () => {
  studio.stop('starting')
  openBoard()
  await waitFor(() => expect(resourceCache.peek(LANE_ADDONS_CACHE_KEY)?.kind).toBe('value'))
  await screen.findByText('디자인 스튜디오를 찾고 있습니다.')

  studio.restart()
  act(() => { resourceCache.invalidateTopic('lane_addon') })
  await screen.findByText('어느 쪽이 가게 앞 같으세요?')
})

it('shows the board, and what changes there, before the list of plugins is here', async () => {
  let list = () => {}
  beforeList = new Promise((done) => { list = done })
  const { notice, close } = studyEvents()
  try {
    await waitFor(() => expect(observerConnected.value).toBe(true))
    openBoard()
    await screen.findByText('어느 쪽이 가게 앞 같으세요?')
    bread.rounds = [asked(2, '글자는 어느 쪽이 편하세요?'), ...bread.rounds]
    await notice({ dataset: 'lane_addons', instance_id: 'studio-1' })
    await screen.findByText('글자는 어느 쪽이 편하세요?')
    expect(resourceCache.peek(LANE_ADDONS_CACHE_KEY)?.kind).toBe('loading')

    list()
    await waitFor(() => expect(resourceCache.peek(LANE_ADDONS_CACHE_KEY)?.kind).toBe('value'))
    expect(screen.queryByText('글자는 어느 쪽이 편하세요?')).not.toBeNull()
  } finally {
    await close()
  }
})

it('says why there is no board as soon as the list of plugins is here', async () => {
  let list = () => {}
  beforeList = new Promise((done) => { list = done })
  studio.stop('gone')
  openBoard()
  await screen.findByText('디자인 스튜디오를 찾고 있습니다.')

  list()
  expect((await screen.findByRole('alert')).textContent).toBe('디자인 스튜디오가 켜져 있지 않습니다.')
  expect(readings).toBe(1)
  expect(lists).toBe(1)
})

it('reads the list of plugins again when a worker began, and not whenever a plugin writes something down', async () => {
  const { notice, close } = studyEvents()
  try {
    await waitFor(() => expect(observerConnected.value).toBe(true))
    openBoard()
    await screen.findByText('어느 쪽이 가게 앞 같으세요?')
    await waitFor(() => expect(resourceCache.peek(LANE_ADDONS_CACHE_KEY)?.kind).toBe('value'))
    const listed = lists
    bread.rounds = [asked(2, '글자는 어느 쪽이 편하세요?'), ...bread.rounds]
    await notice({ dataset: 'lane_addons', instance_id: 'studio-1' })
    await screen.findByText('글자는 어느 쪽이 편하세요?')
    const read = readings
    await notice({ dataset: 'lane_addons', instance_id: 'another-plugin' })
    expect(readings).toBe(read)

    // What the new worker did before the board knew it, and what it does from then on.
    studio.restart()
    bread.rounds = [asked(3, '간판은 어느 쪽이 좋으세요?'), ...bread.rounds]
    await notice({ type: 'lane_addon_exports_changed' })
    await screen.findByText('간판은 어느 쪽이 좋으세요?')
    bread.rounds = [asked(4, '색은 어느 쪽이 맞으세요?'), ...bread.rounds]
    await notice({ dataset: 'lane_addons', instance_id: 'studio-2' })
    await screen.findByText('색은 어느 쪽이 맞으세요?')
    expect(lists).toBe(listed + 1)
  } finally {
    await close()
  }
})

it.each<[string, Partial<Draft>]>([
  ['is still being drawn', { state: 'drawing' }],
  ['has a promise that cannot be judged', { promises: [{ text: 'sizes <= 4', verdict: 'not_comparable', say: '' }] }],
])('shows the question that waits when the last draft %s', async (_what, last) => {
  studio = designStudio({ designs: [{ ...bread, drafts: [aDraft(3, [], last), ...drafts] }], installation: board })
  openBoard()
  await screen.findByText('어느 쪽이 가게 앞 같으세요?')
})

it('stays while the worker is only starting again, closes when uninstalled, and opens after reinstalling', async () => {
  openBoard()
  await screen.findByText('어느 쪽이 가게 앞 같으세요?')

  studio.stop('starting')
  await listAgain()
  expect(screen.queryByText('어느 쪽이 가게 앞 같으세요?')).not.toBeNull()

  studio.stop('gone')
  const read = readings
  await listAgain()
  expect(screen.getByRole('alert').textContent).toBe('디자인 스튜디오가 켜져 있지 않습니다.')
  expect(screen.getByRole('link', { name: '플러그인 보기' })).toBeTruthy()
  expect(screen.queryByText('어느 쪽이 가게 앞 같으세요?')).toBeNull()
  expect(readings).toBe(read)

  studio.restart()
  await listAgain()
  await screen.findByText('어느 쪽이 가게 앞 같으세요?')
})

it('hands in nothing once the installation is taken away, and keeps what was marked', async () => {
  let say = () => {}
  beforeAsks = new Promise((done) => { say = () => done(undefined) })
  const question = designQuestionLink(board, { design: 'slow-bread', round: 1 })
  openBoard(question)
  fireEvent.click(await screen.findByRole('button', { name: '1번, 이것' }))
  fireEvent.click(await screen.findByRole('button', { name: '맡기기' }))

  // The answer waits for what the host asks. The plugin is uninstalled meanwhile.
  studio.stop('gone')
  await listAgain()
  expect(screen.queryByRole('button', { name: /맡기/ })).toBeNull()
  say()

  studio.restart()
  await listAgain()
  expect((await screen.findByRole('button', { name: '1번, 이것' })).getAttribute('aria-pressed')).toBe('true')
  expect(studio.answers).toEqual([])
})

it('goes on following the studio when the list of plugins cannot be read for a while', async () => {
  const { notice, close } = studyEvents()
  try {
    await waitFor(() => expect(observerConnected.value).toBe(true))
    openBoard()
    await screen.findByText('어느 쪽이 가게 앞 같으세요?')

    // Another worker takes over and says so while the list still names the one before. Then the list cannot be read.
    studio.restart()
    bread.rounds = [asked(2, '글자는 어느 쪽이 편하세요?'), ...bread.rounds]
    await notice({ dataset: 'lane_addons', instance_id: 'studio-2' })
    unlisted = true
    await listAgain()
    await screen.findByText('글자는 어느 쪽이 편하세요?')

    bread.rounds = [asked(3, '간판은 어느 쪽이 좋으세요?'), ...bread.rounds]
    await notice({ dataset: 'lane_addons', instance_id: 'studio-2' })
    await screen.findByText('간판은 어느 쪽이 좋으세요?')

    bread.rounds = [asked(4, '색은 어느 쪽이 좋으세요?'), ...bread.rounds]
    act(rereadMountedViews)
    await screen.findByText('색은 어느 쪽이 좋으세요?')
  } finally {
    await close()
  }
})

it('asks for a picture that failed once more when somebody comes back to it', async () => {
  const { shots } = drafts.at(-1)!
  const sha = shots[0]!.picture
  studio = designStudio({
    designs: [{ ...bread, drafts: drafts.slice(-1), rounds: [aRound('slow-bread', 1, { 1: shots }, [1])] }], installation: board,
  })
  const times = () => studio.calls.filter(call => JSON.stringify(call).includes(sha)).length
  const question = designQuestionLink(board, { design: 'slow-bread', round: 1 })
  openBoard(question)
  await screen.findAllByText(/그런 그림이 없습니다/)
  cleanup()
  const before = times()

  openBoard(question)
  await waitFor(() => expect(times()).toBeGreaterThan(before))
})
