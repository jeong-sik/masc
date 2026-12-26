// The board shows what the design studio of its installation keeps, and its keys are its own.

import { cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, beforeEach, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { html } from '../../lib/html'
import { designBoardPath, designQuestionLink } from '../../routes/paths'
import { resetRouterForTests } from '../../routes/router'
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
