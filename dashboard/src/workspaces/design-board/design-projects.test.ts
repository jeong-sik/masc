// Designs that belong together lie in one project. A person puts them there, and sees in it what they share.

import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { html } from '../../lib/html'
import {
  designBoardPath, designDraftLink, designGatherLink, designProjectLink, designQuestionLink, designStoryLink,
} from '../../routes/paths'
import { navigate, resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { aDraft, aRound, designStudio, type Between, type KeptDesign } from '../../test-support/design-worker'
import { isLaneAddonsRelayUrl } from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import type { MeasuredElement, Shot } from './design-answers'
import { DesignBoard } from './design-board'
import { boxOf } from './design-project'

const originalFetch = globalThis.fetch
const BAKERY = '동네 빵집', SLOW = '느린 빵집', MARKET = '야시장'
const shots = (n: number): readonly Shot[] =>
  [{ frame: '390', width: 390, height: 900, picture: String(n).repeat(64), glance: String(n).repeat(64) }]

let board: string
let count = 0
let between: Between
let sign: KeptDesign, bread: KeptDesign, day: KeptDesign, desk: KeptDesign

beforeEach(() => {
  // The board stays open while the page is. Each test has a studio of its own.
  board = `projects-${count += 1}`
  between = () => undefined
  const design = (name: string, n: number, more: Partial<KeptDesign> = {}): KeptDesign =>
    ({ design: name, brief: '', owner: 'bakery', frames: ['390'], drafts: [aDraft(1, shots(n))], rounds: [], ...more })
  sign = design('shop-sign', 1)
  bread = design('slow-bread', 2)
  day = design('bread-day', 3, { wears: 'slow-bread' })
  desk = design('order-desk', 4, { wears: 'bread-day' })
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

function openAt(link: string, shared?: Parameters<typeof designStudio>[0]['shared']) {
  const studio = designStudio({
    designs: [sign, bread, day, desk], installation: board, between: (path, body) => between(path, body), shared,
  })
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    return isLaneAddonsRelayUrl(url) ? Response.json(studio.addons()) : await studio.fetch(url, init) ?? Response.json({})
  }) as typeof fetch
  authSession.value = makeSignedInSession()
  resetRouterForTests(link)
  render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${board} />`)
}

/** The places that somebody can go to from here. */
const ways = () => screen.getAllByRole('link').map(link => link.getAttribute('href')?.slice(1))
const story = ({ design }: KeptDesign) => designStoryLink(board, design)
const box = ({ design }: KeptDesign) => screen.getByRole<HTMLInputElement>('checkbox', { name: new RegExp(design) })
const picked = () => [sign, bread, day, desk].filter(design => box(design).checked)
const call = (name: string) =>
  fireEvent.change(screen.getByRole('textbox', { name: /프로젝트 이름/ }), { target: { value: name } })
const keep = () => fireEvent.click(screen.getByRole('button', { name: /묶기|저장|풀기/ }))
/** A change goes out, and no answer to it comes back. */
const loseChanges = (arrives = () => {}): Between => (_, body) => {
  const action = (body.arguments as { readonly action?: { readonly kind: string } } | undefined)?.action
  if (action?.kind !== 'arrange') return undefined
  arrives()
  return Promise.reject(new TypeError('Failed to fetch'))
}

it('has one folder for a project on the table, and a search looks into it', async () => {
  bread.project = day.project = BAKERY
  openAt(designBoardPath(board))
  await screen.findByText(BAKERY)
  expect(ways()).toEqual(expect.arrayContaining([designProjectLink(board, BAKERY), story(sign), story(desk)]))
  expect(ways()).not.toContain(story(day))

  fireEvent.change(screen.getByRole('searchbox'), { target: { value: day.design } })
  expect(ways()).toContain(story(day))
})

it('has picked the designs whose foundations come from each other, and puts together what stays picked', async () => {
  openAt(designGatherLink(board))
  await screen.findByRole('checkbox', { name: /shop-sign/ })
  expect(picked()).toEqual([bread, day, desk])

  fireEvent.click(box(desk))
  fireEvent.click(box(sign))
  call(` ${BAKERY} `)
  keep()
  await screen.findByRole('heading', { name: BAKERY })
  await waitFor(() => expect(ways()).toEqual(expect.arrayContaining([sign, bread, day].map(story))))
  expect(ways()).not.toContain(story(desk))
})

it('gives a project another name and takes a design out of it in one go', async () => {
  bread.project = day.project = desk.project = BAKERY
  openAt(designGatherLink(board, BAKERY))
  await screen.findByRole('checkbox', { name: /shop-sign/ })
  expect(picked()).toEqual([bread, day, desk])

  fireEvent.click(box(desk))
  call(SLOW)
  keep()
  await screen.findByRole('heading', { name: SLOW })
  await waitFor(() => expect(ways()).toEqual(expect.arrayContaining([bread, day].map(story))))
  expect([sign, bread, day, desk].map(({ project }) => project)).toEqual([undefined, SLOW, SLOW, undefined])
})

it('takes a design over from another project, and that one does not show it any more', async () => {
  bread.project = BAKERY
  sign.project = desk.project = MARKET
  const go = (path: string) => { act(() => { navigate(path) }) }
  openAt(designProjectLink(board, MARKET))
  await waitFor(() => expect(ways()).toContain(story(sign)))
  go(designGatherLink(board, BAKERY))
  fireEvent.click(await screen.findByRole('checkbox', { name: /shop-sign/ }))
  keep()
  await screen.findByRole('heading', { name: BAKERY })

  go(designProjectLink(board, MARKET))
  await waitFor(() => expect(ways()).toContain(story(desk)))
  expect(ways()).not.toContain(story(sign))
})

it('ends a project in which nothing is left, and its designs lie on the table again', async () => {
  bread.project = BAKERY
  openAt(designGatherLink(board, BAKERY))
  fireEvent.click(await screen.findByRole('checkbox', { name: /slow-bread/ }))
  keep()
  await screen.findByRole('heading', { name: '볼 것' })
  expect(ways()).toContain(story(bread))
  expect(ways()).not.toContain(designProjectLink(board, BAKERY))
})

it('says that a change did not arrive, and what was picked is there for another try', async () => {
  between = loseChanges()
  openAt(designGatherLink(board))
  await screen.findByRole('checkbox', { name: /shop-sign/ })
  fireEvent.click(box(desk))
  call(BAKERY)
  keep()
  await screen.findByRole('alert')
  expect(picked()).toEqual([bread, day])

  between = () => undefined
  keep()
  await screen.findByRole('heading', { name: BAKERY })
  expect([bread, day, desk].map(({ project }) => project)).toEqual([BAKERY, BAKERY, undefined])
})

it('still says so when the answer to a new name was lost, and nothing is left under the old one', async () => {
  bread.project = day.project = BAKERY
  between = loseChanges(() => { bread.project = day.project = SLOW })
  openAt(designGatherLink(board, BAKERY))
  await screen.findByRole('checkbox', { name: /slow-bread/ })
  call(SLOW)
  keep()
  await waitFor(() => expect(screen.queryByRole('checkbox')).toBeNull())
  expect(screen.getByRole('alert')).toBeTruthy()
  expect(ways()).toContain(designBoardPath(board))
})

it('leads from a project to what waits in it, to its designs and to where a part is, and from a design back', async () => {
  bread.project = day.project = BAKERY
  const asked = aRound(bread.design, 1, { 1: shots(2) }, [1])
  bread.rounds = [asked]
  // A person chose the second one, and the Keeper has drawn another since.
  day.drafts = [aDraft(3, shots(5), { from: 1 }), aDraft(2, shots(6), { from: 1 }), aDraft(1, shots(3))]
  day.rounds = [aRound(day.design, 1, { 1: shots(3), 2: shots(6) }, [1, 2], {
    answer: { answer: 'this', draft: 2, because: [], words: '', who: 'operator', at: 1_798_000_100 },
  })]
  openAt(designProjectLink(board, BAKERY), () => ({
    foundations: [{ name: 'oven', about: null, designs: [bread.design, day.design], state: 'drawn', shots: shots(7) }],
    // The design that was made first stands first here, and on the page the one that was drawn last.
    parts: [{ name: 'bread-row', designs: [day.design, bread.design], alike: false }, { name: 'day-tag', designs: [day.design], alike: true }],
  }))
  await screen.findByText('bread-row')
  expect(screen.getByText('oven')).toBeTruthy()
  await waitFor(() => expect(ways()).toEqual(expect.arrayContaining([
    designQuestionLink(board, asked), story(bread), story(day),
    designDraftLink(board, bread.design, 1, { frame: '390' }), designDraftLink(board, day.design, 2, { frame: '390' }),
  ])))
  expect(ways()).not.toContain(story(desk))

  act(() => { navigate(designStoryLink(board, day.design)) })
  await screen.findByRole('heading', { name: '시안 3' })
  expect(ways()).toContain(designProjectLink(board, BAKERY))
})

it('cuts a part out where a page has it first, all of it that the page shows', () => {
  const lies = (mark: string, x: number, y: number, width: number, height: number, part?: string): MeasuredElement =>
    ({ mark, tag: 'div', label: '', x, y, width, height, part })
  const page = { width: 390, height: 900 }
  const elements = [
    lies('e1', 0, 0, 390, 900),
    // Two outermost elements of one part share a mark, and the second goes beyond the page.
    lies('e2', 16, 100, 170, 80, 'bread-row'), lies('e2', 204, 100, 200, 90, 'bread-row'),
    lies('e3', 16, 300, 100, 50, 'bread-row'),
    lies('e4', 16, 950, 100, 50, 'order-card'),
  ]
  expect(boxOf(elements, 'bread-row', page)).toEqual({ x: 16, y: 100, width: 374, height: 90 })
  expect(boxOf(elements, 'order-card', page)).toBeUndefined()
  expect(boxOf(elements, 'shop-sign', page)).toBeUndefined()
})
