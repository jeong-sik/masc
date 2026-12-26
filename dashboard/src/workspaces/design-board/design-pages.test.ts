// The studio answers in pages. When a later one cannot be read, the screen says so, and reads again when asked.

import { cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { html } from '../../lib/html'
import { designAskLink, designQuestionLink, designStoryLink } from '../../routes/paths'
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
const asked = aRound('slow-bread', 1, { 1: shot(1), 2: shot(2) }, [2, 1])

let board: string
let count = 0
let bread: KeptDesign
let between: Between

beforeEach(() => {
  // The board stays open while the page is. Each test has a studio of its own.
  board = `pages-${count += 1}`
  between = () => undefined
  bread = {
    design: 'slow-bread', brief: '동네 빵집', owner: 'bakery', frames: ['390'],
    drafts: [aDraft(2, shot(2), { from: 1 }), aDraft(1, shot(1))], rounds: [asked],
  }
  const studio = designStudio({ designs: [bread], installation: board, between: (path, body) => between(path, body) })
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    return isLaneAddonsRelayUrl(url) ? Response.json(studio.addons()) : await studio.fetch(url, init) ?? Response.json({})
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

/** Of these answers only the first page arrives, and it has nothing but this. */
function loseAllBut(kind: 'board' | 'design', page: object): void {
  between = (_, body) => {
    const action = (body.arguments as { readonly action?: { readonly kind: string; readonly offset?: number } } | undefined)?.action
    if (action?.kind !== kind) return undefined
    return action.offset === undefined
      ? Promise.resolve(Response.json({ status: 'confirmed', result: { ...page, next_offset: 1 } }))
      : Promise.reject(new TypeError('Failed to fetch'))
  }
}
const lastDraft = () => ({ ...bread, lang: 'ko', readers: [], drafts: bread.drafts.slice(0, 1), rounds: [], pins: [], releases: [] })

function openAt(link: string) {
  resetRouterForTests(link)
  return render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${board} />`)
}
/** Says why, and offers another try. That one gets everything. */
async function readAgain(): Promise<void> {
  expect((await screen.findByRole('alert')).textContent).toContain('이어지지 않았습니다')
  between = () => undefined
  fireEvent.click(screen.getByRole('button', { name: '다시 읽기' }))
}

it('shows the drafts that were read beside the reason why the others are missing', async () => {
  loseAllBut('design', lastDraft())
  openAt(designStoryLink(board, 'slow-bread'))
  await screen.findByRole('heading', { name: '시안 2' })
  await readAgain()

  await screen.findByRole('heading', { name: '시안 1' })
  expect(screen.queryByRole('alert')).toBeNull()
})

it('finds a question on a later page of the design', async () => {
  bread.rounds = [{ ...asked, withdrawn: '둘 다 다시 그리겠습니다' }]
  loseAllBut('design', lastDraft())
  openAt(designQuestionLink(board, asked))
  await readAgain()

  await screen.findByText('둘 다 다시 그리겠습니다')
})

it('finds a question that a link names by its id on a later page of what waits', async () => {
  loseAllBut('board', { waiting: [], cards: {}, designs: [] })
  openAt(designAskLink(board, asked.ask))
  await readAgain()

  await screen.findByRole('button', { name: '1번, 이것' })
})
