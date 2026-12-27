// A word left at a place of a picture reaches the studio once, at that place, and as the word of the person who left it.

import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { bumpSessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import { designQuestionLink } from '../../routes/paths'
import { resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { aDraft, aRound, designStudio, type Between } from '../../test-support/design-worker'
import { isLaneAddonsRelayUrl } from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import type { Shot } from './design-answers'
import { DesignBoard } from './design-board'

const originalFetch = globalThis.fetch
const shot = (n: number): readonly Shot[] =>
  [{ frame: '390', width: 390, height: 900, picture: String(n).repeat(64), glance: String(n).repeat(64) }]

let board: string
let count = 0
let between: Between
let studio: ReturnType<typeof designStudio>
/** The pages have a size on the screen. */
let drawn: boolean

beforeEach(() => {
  // The board stays open while the page is. Each test has a studio of its own.
  board = `pins-${count += 1}`
  between = () => undefined
  drawn = true
  // A page is drawn at half its size, and its first 100 pixels are scrolled away.
  vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
    if (!drawn) return new DOMRect()
    return this.classList.contains('db-page') ? new DOMRect(100, -100, 195, 450) : new DOMRect(0, 0, 800, 600)
  })
  studio = designStudio({
    designs: [{
      design: 'slow-bread', brief: '동네 빵집', owner: 'bakery', frames: ['390'],
      drafts: [aDraft(4, shot(4)), aDraft(2, shot(2))], rounds: [aRound('slow-bread', 3, { 2: shot(2), 4: shot(4) }, [4, 2])],
    }],
    installation: board,
    between: (path, body) => between(path, body),
  })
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

const openQuestion = () => {
  resetRouterForTests(designQuestionLink(board, { design: 'slow-bread', round: 3 }))
  return render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${board} />`)
}
const press = async (name: string) => { fireEvent.click(await screen.findByRole('button', { name })) }
const signIn = (accountId: string) => act(async () => { authSession.value = makeSignedInSession({ accountId }); bumpSessionEpoch() })

const sentPins = () => studio.calls.filter(({ kind }) => kind === 'pin')
const kindOf = (body: Record<string, unknown>) => (body.arguments as { action?: { kind: string } } | undefined)?.action?.kind

it('leaves a word at its place of the page, in the pixels of the page and not of the screen', async () => {
  openQuestion()
  await press('그림에 말 남기기')
  await press('더 크게')

  await screen.findByRole('button', { name: '남긴 말: 더 크게' })
  await waitFor(() => expect(sentPins()).toEqual([
    { kind: 'pin', design: 'slow-bread', draft: 4, frame: '390', x: 195, y: 550, say: '더 크게' },
  ]))
})

it('puts a pin where no other one covers its words', async () => {
  openQuestion()
  for (const say of ['더 크게', '더 작게', '빼 주세요']) {
    await press('그림에 말 남기기')
    await press(say)
    await screen.findByRole('button', { name: `남긴 말: ${say}` })
  }
  await waitFor(() => expect(sentPins()).toHaveLength(3))
  // The page is drawn at half its size, so 48 pixels of the screen are 96 of the page.
  expect(sentPins().map(({ x, y }) => [x, y])).toEqual([[195, 550], [195, 646], [195, 454]])
})

it('puts no pin on a page without a size, and one on it when it has one', async () => {
  drawn = false
  openQuestion()
  await press('그림에 말 남기기')
  expect(screen.queryByRole('button', { name: '더 크게' })).toBeNull()

  drawn = true
  await press('그림에 말 남기기')
  await press('더 크게')
  await waitFor(() => expect(sentPins()).toMatchObject([{ draft: 4, x: 195, y: 550 }]))
})

it('looks whether a word is there before it is sent once more', async () => {
  let lost = false
  between = async (path, body) => {
    if (lost || kindOf(body) !== 'pin') return undefined
    lost = true
    // The studio writes it down, and its answer never arrives.
    await studio.fetch(path, { body: JSON.stringify(body) })
    throw new TypeError('Failed to fetch')
  }
  openQuestion()
  await press('그림에 말 남기기')
  await press('빼 주세요')
  await press('남긴 말: 빼 주세요')
  await screen.findByText(/아직 남기지 못했습니다/)
  await press('다시 보내기')

  await screen.findByText('「매일 아침 7시」')
  expect(sentPins()).toHaveLength(1)
})

it('keeps the word that did not get there for the person who left it, and sends it when they are back', async () => {
  const kept = () => Object.keys(localStorage).filter(key => key.startsWith('dashboard:design-pins:'))
  between = (_, body) => (kindOf(body) === 'pin' ? Promise.reject(new TypeError('Failed to fetch')) : undefined)
  await signIn('mina')
  openQuestion()
  await press('그림에 말 남기기')
  await press('답답합니다')
  await press('남긴 말: 답답합니다')
  await screen.findByText(/아직 남기지 못했습니다/)
  expect(kept()).toHaveLength(1)

  between = () => undefined
  await signIn('jun')
  await screen.findByRole('button', { name: '그림에 말 남기기' })
  expect(screen.queryByRole('button', { name: '남긴 말: 답답합니다' })).toBeNull()
  expect(sentPins()).toEqual([])

  await signIn('mina')
  await waitFor(() => expect(sentPins()).toMatchObject([{ draft: 4, x: 195, y: 550, say: '답답합니다' }]))
  await waitFor(() => expect(kept()).toEqual([]))
})
