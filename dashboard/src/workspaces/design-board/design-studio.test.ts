// The board finds the worker of its installation, and lets go of it only when the installation is taken away.

import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { rereadMountedViews } from '../../core/observer'
import { html } from '../../lib/html'
import { designBoardPath, designQuestionLink } from '../../routes/paths'
import { resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { aDraft, aRound, designStudio, type KeptDesign } from '../../test-support/design-worker'
import { isLaneAddonsRelayUrl } from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { readLaneAddons } from '../runtime/addon-address'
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
/** The worker that each reading of the board was meant for. */
let meantFor: unknown[]
/** The list of plugins cannot be read. */
let unlisted: boolean
/** The host does not say what it asks before this is over. */
let beforeAsks: Promise<undefined> | undefined

beforeEach(() => {
  // The board stays open while the page is. Each test has a studio of its own.
  board = `installation-${count += 1}`
  meantFor = []
  unlisted = false
  beforeAsks = undefined
  bread = {
    design: 'slow-bread', brief: '동네 빵집', owner: 'bakery', frames: ['390'], drafts,
    rounds: [asked(1, '어느 쪽이 가게 앞 같으세요?')],
  }
  studio = designStudio({
    designs: [bread], installation: board,
    between: (path, body) => {
      if (path.endsWith('/operator') && kindOf(body) === 'board') meantFor.push(body.expected_incarnation)
      return path.endsWith('/asks') ? beforeAsks : undefined
    },
  })
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (isLaneAddonsRelayUrl(url)) {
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
  expect(new Set(meantFor)).toEqual(new Set(['2']))
})

it.each<[string, Partial<Draft>]>([
  ['was never drawn', { state: 'never_drawn', why: 'Keeper가 이 시안을 다시 보면 그립니다.' }],
  ['has a promise that cannot be judged', { promises: [{ text: 'sizes <= 4', verdict: 'not_comparable', say: '' }] }],
])('shows the question that waits when the last draft %s', async (_what, last) => {
  studio = designStudio({ designs: [{ ...bread, drafts: [aDraft(3, [], last), ...drafts] }], installation: board })
  openBoard()
  await screen.findByText('어느 쪽이 가게 앞 같으세요?')
})

it('stays while the worker is only starting again, closes when uninstalled, and reads only the new worker after reinstalling', async () => {
  openBoard()
  await screen.findByText('어느 쪽이 가게 앞 같으세요?')

  studio.stop('starting')
  await listAgain()
  expect(screen.queryByText('어느 쪽이 가게 앞 같으세요?')).not.toBeNull()

  meantFor.length = 0
  studio.stop('gone')
  await listAgain()
  expect(screen.getByRole('alert').textContent).toBe('디자인 스튜디오가 켜져 있지 않습니다.')
  expect(screen.getByRole('link', { name: '플러그인 보기' })).toBeTruthy()
  expect(screen.queryByText('어느 쪽이 가게 앞 같으세요?')).toBeNull()
  expect(meantFor).toEqual([])

  studio.restart()
  await listAgain()
  await screen.findByText('어느 쪽이 가게 앞 같으세요?')
  expect(new Set(meantFor)).toEqual(new Set(['2']))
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
  openBoard()
  await screen.findByText('어느 쪽이 가게 앞 같으세요?')
  unlisted = true
  await listAgain()

  bread.rounds = [asked(2, '글자는 어느 쪽이 편하세요?'), ...bread.rounds]
  act(rereadMountedViews)
  await screen.findByText('글자는 어느 쪽이 편하세요?')
})
